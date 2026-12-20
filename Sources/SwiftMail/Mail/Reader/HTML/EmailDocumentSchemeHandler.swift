// SPDX-License-Identifier: MIT

import AppKit
import WebKit

final class EmailDocumentSchemeHandler: NSObject, WKURLSchemeHandler {
    struct FrameFlight {
        let task: Task<Data, Never>
        var requestIDs: Set<ObjectIdentifier>
    }

    struct ResourceFlight {
        let task: Task<Data, Error>
        var requestIDs: Set<ObjectIdentifier>
    }

    let lock = NSLock()
    var documents: [String: Data] = [:]
    var deferredFrameDocuments: [String: EmailHTMLDocument.FrameDocumentInput] = [:]
    var surfacePaths: [WebKitWarmer.Surface: Set<String>] = [:]
    var frameFlights: [String: FrameFlight] = [:]
    var requestFramePaths: [ObjectIdentifier: String] = [:]
    var inlineImageResources: [String: EmailInlineImageResource] = [:]
    var surfaceInlineImagePaths: [WebKitWarmer.Surface: Set<String>] = [:]
    var inlineImageResourceLoader: EmailInlineImageResourceLoader?
    var resourceFlights: [EmailInlineImageResource: ResourceFlight] = [:]
    var requestResources: [ObjectIdentifier: EmailInlineImageResource] = [:]
    var requestTasks: [ObjectIdentifier: Task<Void, Never>] = [:]
    var resourceCache: [EmailInlineImageResource: Data] = [:]
    var resourceCacheOrder: [EmailInlineImageResource] = []
    var resourceCacheCost = 0
    let resourceCacheCostLimit = 8 * 1_024 * 1_024
    let singleResourceCacheLimit = 2 * 1_024 * 1_024
#if DEBUG
    var debugInlineImageLoadCount: UInt64 = 0
#endif

    func setInlineImageResourceLoader(_ loader: @escaping EmailInlineImageResourceLoader) {
        lock.lock()
        inlineImageResourceLoader = loader
        let activeTasks = requestResources.keys.compactMap {
            requestTasks.removeValue(forKey: $0)
        }
        let activeLoads = resourceFlights.values.map(\.task)
        requestResources.removeAll()
        resourceFlights.removeAll()
        resourceCache.removeAll()
        resourceCacheOrder.removeAll()
        resourceCacheCost = 0
        lock.unlock()
        activeTasks.forEach { $0.cancel() }
        activeLoads.forEach { $0.cancel() }
    }

    func discardCachedImages() {
        lock.lock()
        resourceCache.removeAll()
        resourceCacheOrder.removeAll()
        resourceCacheCost = 0
        lock.unlock()
    }

    func register(_ document: EmailHTMLDocument.RenderedDocument?, for surface: WebKitWarmer.Surface) {
        let replacements = document?.encodedDocuments ?? [:]
        let deferredReplacements = document?.deferredFrameDocuments ?? [:]
        let paths = Set(replacements.keys).union(deferredReplacements.keys)
        let resourceReplacements = document?.inlineImageResources ?? [:]
        let resourcePaths = Set(resourceReplacements.keys)

        lock.lock()
        let previousPaths = surfacePaths[surface] ?? []
        surfacePaths[surface] = paths
        let previousResourcePaths = surfaceInlineImagePaths[surface] ?? []
        surfaceInlineImagePaths[surface] = resourcePaths
        let retainedPaths = surfacePaths.values.reduce(into: Set<String>()) {
            $0.formUnion($1)
        }
        let retainedResourcePaths = surfaceInlineImagePaths.values.reduce(into: Set<String>()) {
            $0.formUnion($1)
        }
        for path in previousPaths where !retainedPaths.contains(path) {
            documents.removeValue(forKey: path)
            deferredFrameDocuments.removeValue(forKey: path)
            frameFlights.removeValue(forKey: path)?.task.cancel()
        }
        for path in previousResourcePaths where !retainedResourcePaths.contains(path) {
            inlineImageResources.removeValue(forKey: path)
        }
        for (path, data) in replacements {
            documents[path] = data
            deferredFrameDocuments.removeValue(forKey: path)
        }
        for (path, input) in deferredReplacements {
            deferredFrameDocuments[path] = input
        }
        for (path, resource) in resourceReplacements {
            inlineImageResources[path] = resource
        }
        lock.unlock()
    }

    func webView(_ webView: WKWebView, start urlSchemeTask: any WKURLSchemeTask) {
        guard let url = urlSchemeTask.request.url else {
            urlSchemeTask.didFailWithError(URLError(.fileDoesNotExist))
            return
        }
        if let data = document(for: url.path) {
            let response = URLResponse(
                url: url, mimeType: "text/html", expectedContentLength: data.count,
                textEncodingName: "utf-8"
            )
            urlSchemeTask.didReceive(response)
            urlSchemeTask.didReceive(data)
            urlSchemeTask.didFinish()
            return
        }
        if let request = beginDeferredFrameRequest(for: url.path, task: urlSchemeTask) {
            loadFrame(request, url: url, task: urlSchemeTask)
            return
        }
        guard let request = beginInlineImageRequest(for: url.path, task: urlSchemeTask) else {
            urlSchemeTask.didFailWithError(URLError(.fileDoesNotExist))
            return
        }

        let requestID = request.id
        let resource = request.resource
        let load = request.load
        let cachedData = request.cachedData
        let task = Task { @MainActor [weak self] in
            do {
                let data: Data
                if let cachedData {
                    data = cachedData
                } else if let load {
                    data = try await load.value
                } else { throw URLError(.resourceUnavailable) }
                try Task.checkCancellation()
                guard self?.completeInlineImageRequest(
                    requestID,
                    resource: resource,
                    data: data
                ) == true else { return }
                let response = URLResponse(
                    url: url, mimeType: resource.mimeType, expectedContentLength: data.count,
                    textEncodingName: nil
                )
                urlSchemeTask.didReceive(response)
                urlSchemeTask.didReceive(data)
                urlSchemeTask.didFinish()
            } catch {
                guard self?.failInlineImageRequest(requestID, resource: resource) == true else {
                    return
                }
                urlSchemeTask.didFailWithError(error)
            }
        }

        lock.lock()
        if requestResources[requestID] != nil {
            requestTasks[requestID] = task
            lock.unlock()
        } else {
            lock.unlock()
            task.cancel()
        }
    }

    func webView(_ webView: WKWebView, stop urlSchemeTask: any WKURLSchemeTask) {
        let requestID = ObjectIdentifier(urlSchemeTask as AnyObject)
        let frameCancellation = cancelDeferredFrameRequest(requestID)
        if frameCancellation.handled {
            frameCancellation.requestTask?.cancel()
            frameCancellation.sharedLoad?.cancel()
            return
        }
        let cancellation = cancelInlineImageRequest(requestID)
        cancellation.requestTask?.cancel()
        cancellation.sharedLoad?.cancel()
    }

    private func loadFrame(_ request: DeferredFrameRequest, url: URL, task urlSchemeTask: any WKURLSchemeTask) {
        let requestID = request.id
        let path = request.path
        let input = request.input
        let load = request.load
        let task = Task { @MainActor [weak self] in
            let data = await load.value
            do {
                try Task.checkCancellation()
                guard self?.completeDeferredFrameRequest(
                    requestID,
                    path: path,
                    input: input,
                    data: data
                ) == true else { return }
                let response = URLResponse(
                    url: url, mimeType: "text/html", expectedContentLength: data.count,
                    textEncodingName: "utf-8"
                )
                urlSchemeTask.didReceive(response)
                urlSchemeTask.didReceive(data)
                urlSchemeTask.didFinish()
            } catch {
                _ = self?.failDeferredFrameRequest(requestID, path: path)
            }
        }

        lock.lock()
        if requestFramePaths[requestID] != nil {
            requestTasks[requestID] = task
            lock.unlock()
        } else {
            lock.unlock()
            task.cancel()
        }
    }
}
