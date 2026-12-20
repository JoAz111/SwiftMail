// SPDX-License-Identifier: MIT

import AppKit
import WebKit

extension EmailDocumentSchemeHandler {
    func document(for path: String) -> Data? {
        lock.lock()
        let data = documents[path]
        lock.unlock()
        return data
    }

    struct DeferredFrameRequest {
        let id: ObjectIdentifier
        let path: String
        let input: EmailHTMLDocument.FrameDocumentInput
        let load: Task<Data, Never>
    }

    func beginDeferredFrameRequest(
        for path: String,
        task: any WKURLSchemeTask
    ) -> DeferredFrameRequest? {
        let requestID = ObjectIdentifier(task as AnyObject)
        lock.lock()
        guard let input = deferredFrameDocuments[path] else {
            lock.unlock()
            return nil
        }
        requestFramePaths[requestID] = path
        if var flight = frameFlights[path] {
            flight.requestIDs.insert(requestID)
            frameFlights[path] = flight
            lock.unlock()
            return DeferredFrameRequest(
                id: requestID,
                path: path,
                input: input,
                load: flight.task
            )
        }
        let load = Task.detached(priority: .userInitiated) {
            guard !Task.isCancelled else { return Data() }
            return input.renderedData()
        }
        frameFlights[path] = FrameFlight(
            task: load,
            requestIDs: [requestID]
        )
        lock.unlock()
        return DeferredFrameRequest(
            id: requestID,
            path: path,
            input: input,
            load: load
        )
    }

    func completeDeferredFrameRequest(
        _ requestID: ObjectIdentifier,
        path: String,
        input: EmailHTMLDocument.FrameDocumentInput,
        data: Data
    ) -> Bool {
        lock.lock()
        guard requestFramePaths.removeValue(forKey: requestID) == path else {
            lock.unlock()
            return false
        }
        requestTasks.removeValue(forKey: requestID)
        finishFrameFlight(requestID, path: path)
        guard deferredFrameDocuments[path] == input else {
            lock.unlock()
            return false
        }
        documents[path] = data
        lock.unlock()
        return true
    }

    func failDeferredFrameRequest(
        _ requestID: ObjectIdentifier,
        path: String
    ) -> Bool {
        lock.lock()
        guard requestFramePaths.removeValue(forKey: requestID) == path else {
            lock.unlock()
            return false
        }
        requestTasks.removeValue(forKey: requestID)
        finishFrameFlight(requestID, path: path)
        lock.unlock()
        return true
    }

    func cancelDeferredFrameRequest(
        _ requestID: ObjectIdentifier
    ) -> (
        handled: Bool,
        requestTask: Task<Void, Never>?,
        sharedLoad: Task<Data, Never>?
    ) {
        lock.lock()
        let requestTask = requestTasks.removeValue(forKey: requestID)
        guard let path = requestFramePaths.removeValue(forKey: requestID) else {
            lock.unlock()
            return (false, requestTask, nil)
        }
        guard var flight = frameFlights[path] else {
            lock.unlock()
            return (true, requestTask, nil)
        }
        flight.requestIDs.remove(requestID)
        if flight.requestIDs.isEmpty {
            frameFlights.removeValue(forKey: path)
            lock.unlock()
            return (true, requestTask, flight.task)
        }
        frameFlights[path] = flight
        lock.unlock()
        return (true, requestTask, nil)
    }

    /// Call only while `lock` is held.
    private func finishFrameFlight(_ requestID: ObjectIdentifier, path: String) {
        guard var flight = frameFlights[path] else { return }
        flight.requestIDs.remove(requestID)
        if flight.requestIDs.isEmpty {
            frameFlights.removeValue(forKey: path)
        } else {
            frameFlights[path] = flight
        }
    }

    struct InlineImageRequest {
        let id: ObjectIdentifier
        let resource: EmailInlineImageResource
        let cachedData: Data?
        let load: Task<Data, Error>?
    }

    func beginInlineImageRequest(
        for path: String,
        task: any WKURLSchemeTask
    ) -> InlineImageRequest? {
        let requestID = ObjectIdentifier(task as AnyObject)
        lock.lock()
        guard let resource = inlineImageResources[path],
              let loader = inlineImageResourceLoader else {
            lock.unlock()
            return nil
        }
        requestResources[requestID] = resource
        if let data = resourceCache[resource] {
            touchCachedResource(resource)
            lock.unlock()
            return InlineImageRequest(
                id: requestID,
                resource: resource,
                cachedData: data,
                load: nil
            )
        }
        if var flight = resourceFlights[resource] {
            flight.requestIDs.insert(requestID)
            resourceFlights[resource] = flight
            lock.unlock()
            return InlineImageRequest(
                id: requestID,
                resource: resource,
                cachedData: nil,
                load: flight.task
            )
        }
#if DEBUG
        debugInlineImageLoadCount &+= 1
#endif
        let load = Task<Data, Error> {
            try Task.checkCancellation()
            return try await loader(resource)
        }
        resourceFlights[resource] = ResourceFlight(
            task: load,
            requestIDs: [requestID]
        )
        lock.unlock()
        return InlineImageRequest(
            id: requestID,
            resource: resource,
            cachedData: nil,
            load: load
        )
    }

    func completeInlineImageRequest(
        _ requestID: ObjectIdentifier,
        resource: EmailInlineImageResource,
        data: Data
    ) -> Bool {
        lock.lock()
        guard requestResources.removeValue(forKey: requestID) != nil else {
            lock.unlock()
            return false
        }
        requestTasks.removeValue(forKey: requestID)
        resourceFlights.removeValue(forKey: resource)
        cache(data, for: resource)
        lock.unlock()
        return true
    }

    func failInlineImageRequest(
        _ requestID: ObjectIdentifier,
        resource: EmailInlineImageResource
    ) -> Bool {
        lock.lock()
        guard requestResources.removeValue(forKey: requestID) != nil else {
            lock.unlock()
            return false
        }
        requestTasks.removeValue(forKey: requestID)
        resourceFlights.removeValue(forKey: resource)
        lock.unlock()
        return true
    }

    func cancelInlineImageRequest(
        _ requestID: ObjectIdentifier
    ) -> (requestTask: Task<Void, Never>?, sharedLoad: Task<Data, Error>?) {
        lock.lock()
        let requestTask = requestTasks.removeValue(forKey: requestID)
        guard let resource = requestResources.removeValue(forKey: requestID),
              var flight = resourceFlights[resource] else {
            lock.unlock()
            return (requestTask, nil)
        }
        flight.requestIDs.remove(requestID)
        if flight.requestIDs.isEmpty {
            resourceFlights.removeValue(forKey: resource)
            lock.unlock()
            return (requestTask, flight.task)
        }
        resourceFlights[resource] = flight
        lock.unlock()
        return (requestTask, nil)
    }

    private func cache(_ data: Data, for resource: EmailInlineImageResource) {
        guard data.count <= singleResourceCacheLimit else { return }
        if let previous = resourceCache.updateValue(data, forKey: resource) {
            resourceCacheCost -= previous.count
        }
        resourceCacheCost += data.count
        touchCachedResource(resource)
        while resourceCacheCost > resourceCacheCostLimit,
              let evicted = resourceCacheOrder.first {
            resourceCacheOrder.removeFirst()
            if let data = resourceCache.removeValue(forKey: evicted) {
                resourceCacheCost -= data.count
            }
        }
    }

    private func touchCachedResource(_ resource: EmailInlineImageResource) {
        resourceCacheOrder.removeAll { $0 == resource }
        resourceCacheOrder.append(resource)
    }

#if DEBUG
    func registeredPaths(for surface: WebKitWarmer.Surface) -> Set<String> {
        lock.lock()
        let paths = surfacePaths[surface] ?? []
        lock.unlock()
        return paths
    }

    func availablePaths() -> Set<String> {
        lock.lock()
        let paths = Set(documents.keys).union(deferredFrameDocuments.keys)
        lock.unlock()
        return paths
    }

    func registeredInlineImagePaths(for surface: WebKitWarmer.Surface) -> Set<String> {
        lock.lock()
        let paths = surfaceInlineImagePaths[surface] ?? []
        lock.unlock()
        return paths
    }

    func inlineImageLoadCount() -> UInt64 {
        lock.lock()
        let count = debugInlineImageLoadCount
        lock.unlock()
        return count
    }
#endif
}
