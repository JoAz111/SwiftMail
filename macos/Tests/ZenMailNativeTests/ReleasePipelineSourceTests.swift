// SPDX-License-Identifier: MIT
//
// This file contains executable tests for Release Pipeline Source Tests. The tests keep the user-visible contract explicit and use fakes, fixtures, or source inspection where the native app would otherwise require Gmail, Keychain, WebKit, or a packaged app.

import Foundation
import Testing

@Suite("Native release pipeline source contract")
struct ReleasePipelineSourceTests {
    @Test func releasePinsUpstreamSwiftSoupForOptimizedBuilds() throws {
        let package = try String(
            contentsOf: repositoryRoot.appending(path: "macos/Package.swift"),
            encoding: .utf8
        )

        #expect(package.contains("https://github.com/scinfu/SwiftSoup.git"))
        #expect(package.contains(#"exact: "2.15.1""#))
    }

    @Test func packageScriptBuildsOnlyArm64AndCreatesFrameworkDirectory() throws {
        let source = try script(named: "package-app.sh")

        #expect(source.contains("SWIFT_BUILD_SYSTEM=\"${SWIFT_BUILD_SYSTEM:-swift}\""))
        #expect(source.contains("xcodebuild -showComponent MetalToolchain -json"))
        #expect(source.contains("export TOOLCHAINS=\"$METAL_TOOLCHAIN_ID\""))
        #expect(source.contains("toolchainSearchPath"))
        #expect(source.contains("SWIFT_TOOLCHAIN_ARGS+=(--toolchain \"$METAL_TOOLCHAIN_ROOT/Metal.xctoolchain\")"))
        #expect(
            source.contains(#"swift build ${SWIFT_TOOLCHAIN_ARGS[@]+"${SWIFT_TOOLCHAIN_ARGS[@]}"}"#),
            "Release packaging must expand the optional Metal toolchain arguments safely under macOS Bash 3.2 with set -u"
        )
        #expect(source.contains("--build-system xcode"))
        #expect(source.contains("-c \"$CONFIGURATION\" --arch arm64 --product ZenMailNative"))
        #expect(source.contains("--show-bin-path"))
        #expect(source.contains("Built executable does not exist: $EXECUTABLE"))
        #expect(source.contains(".build/apple/Products/$XCODE_CONFIGURATION"))
        #expect(source.contains("Contents/Frameworks"))
        #expect(source.contains("ZENMAIL_CLIENT_ID"))
        #expect(source.contains("RESOURCE_BUNDLE_ALLOWLIST=\"$ROOT/scripts/production-resource-bundles.txt\""))
        #expect(source.contains("source_bundle=\"$BUILD_DIR/$bundle_name\""))
        #expect(source.contains("done < \"$RESOURCE_BUNDLE_ALLOWLIST\""))
        #expect(!source.contains("-name '*.bundle'"))
        #expect(source.contains("! -perm -111 -exec chmod 0644"))
        // A signed macOS app may only place resources in the canonical
        // Contents/Resources directory. The Xcode build above generates
        // Bundle.module accessors that search Bundle.main.resourceURL.
        #expect(source.contains("cp -R \"$source_bundle\" \"$APP_PATH/Contents/Resources/\""))
        #expect(!source.contains("-exec cp -R {} \"$APP_PATH/\""))
        #expect(!source.contains("codesign --deep"))
        #expect(!source.contains("--deep"))
    }

    @Test func packageCompilesTheIconComposerSourceForAdaptiveMacOSAppearances() throws {
        let package = try script(named: "package-app.sh")
        let info = try PropertyListSerialization.propertyList(
            from: Data(contentsOf: repositoryRoot.appending(path: "macos/Info.plist")),
            options: [], format: nil
        ) as? [String: Any]
        let iconData = try Data(contentsOf: repositoryRoot.appending(
            path: "macos/ZM_ICON.icon/icon.json"
        ))
        let icon = try #require(
            JSONSerialization.jsonObject(with: iconData) as? [String: Any]
        )
        let groups = try #require(icon["groups"] as? [[String: Any]])
        let fills = try #require(icon["fill-specializations"] as? [[String: Any]])

        // Assets.car preserves the adaptive default, dark, and Liquid Glass
        // rendering data. The generated ICNS remains the fallback for icon
        // consumers that do not read the adaptive catalog.
        #expect(info?["CFBundleIconFile"] as? String == "ZM_ICON")
        #expect(info?["CFBundleIconName"] as? String == "ZM_ICON")
        #expect(fills.contains { $0["value"] as? String == "system-light" })
        #expect(fills.contains {
            $0["appearance"] as? String == "dark"
                && $0["value"] as? String == "system-dark"
        })
        #expect(groups.count == 3)
        #expect(groups.allSatisfy {
            ($0["translucency"] as? [String: Any])?["enabled"] as? Bool == true
        })
        #expect(package.contains("ICON_SOURCE=\"$ROOT/$ICON_NAME.icon\""))
        #expect(package.contains("xcrun actool"))
        #expect(package.contains("--app-icon \"$ICON_NAME\""))
        #expect(package.contains("--output-partial-info-plist \"$ICON_PARTIAL_PLIST\""))
        #expect(!package.contains("iconutil -c icns"))

        let iconCompilation = try #require(package.firstRange(of: "xcrun actool"))
        let signing = try #require(package.firstRange(of: "if [[ -n \"$SIGN_IDENTITY\" ]]"))
        #expect(
            iconCompilation.lowerBound < signing.lowerBound,
            "adaptive icon resources must be inside the final bundle before code signing"
        )
    }

    @Test func releaseBuildExcludesPreviewMailAndAuditsEveryPackagedFile() throws {
        let previewData = try String(
            contentsOf: repositoryRoot.appending(
                path: "macos/Sources/ZenMailNative/Support/PreviewData.swift"
            ),
            encoding: .utf8
        )
        let engineSelection = try String(
            contentsOf: repositoryRoot.appending(
                path: "macos/Sources/ZenMailNative/Services/EngineSelection.swift"
            ),
            encoding: .utf8
        )
        let engine = try String(
            contentsOf: repositoryRoot.appending(
                path: "macos/Sources/ZenMailNative/Services/ZenMailEngine.swift"
            ),
            encoding: .utf8
        )
        let operations = try String(
            contentsOf: repositoryRoot.appending(
                path: "macos/Sources/ZenMailNative/Services/Operations/MailOperationUIRuntime.swift"
            ),
            encoding: .utf8
        )
        let previewAvatars = try String(
            contentsOf: repositoryRoot.appending(
                path: "macos/Sources/ZenMailNative/Support/PreviewAvatarFactory.swift"
            ),
            encoding: .utf8
        )
        let package = try script(named: "package-app.sh")
        let audit = try script(named: "audit-release-privacy.sh")

        // A runtime-only preview guard still leaves every sample message and
        // personal identifier in the optimized executable. The preview data
        // and each type that reaches it must be absent at compile time.
        #expect(previewData.hasPrefix("#if DEBUG\n"))
        #expect(previewData.hasSuffix("#endif\n"))
        #expect(!previewData.contains(NSHomeDirectory() + "/"))
        #expect(engine.contains("#if DEBUG\n/// Sample-data engine"))
        #expect(operations.contains("#if DEBUG\nactor PreviewMailOperationExecutor"))
        #expect(engineSelection.contains("#if DEBUG\n        if kind("))

        // Keep preview asset discovery independent of a compiled source path
        // (which would reveal the release builder's local username), then scan
        // the assembled app before any signing identity can bless it.
        #expect(!previewAvatars.contains("#filePath"))
        #expect(previewAvatars.contains("fileManager.currentDirectoryPath"))
        let guardedAudit = """
        if [[ "$CONFIGURATION" == "release" ]]; then
          "$ROOT/scripts/audit-release-privacy.sh" "$APP_PATH"
        fi
        """
        #expect(package.contains(guardedAudit))
        let auditInvocation = try #require(package.firstRange(of: guardedAudit))
        let signing = try #require(package.firstRange(of: "if [[ -n \"$SIGN_IDENTITY\" ]]"))
        #expect(auditInvocation.lowerBound < signing.lowerBound)
        #expect(audit.contains("find \"$APP_PATH/Contents\" -type f -print0"))
        #expect(audit.contains("/Users/"))
        #expect(audit.contains("ZENMAIL_PRIVATE_IDENTIFIERS"))
        #expect(audit.contains("ZENMAIL_DEBUG_PREVIEW_DATA_MUST_NOT_SHIP"))
        #expect(audit.contains("unexpected top-level resource"))
        #expect(audit.contains("*tests*.bundle"))
        #expect(audit.contains("*/fixtures/*"))
        #expect(audit.contains("*.map"))

        // Gmail legitimately embeds case-sensitive `/users/` API routes. A
        // case-insensitive filesystem-path scan would mistake those public
        // endpoints for a local macOS `/Users/` home directory and block every
        // release, so path and credential matching must remain case-sensitive.
        #expect(audit.contains("/usr/bin/grep -E \"$FORBIDDEN_PATTERN\""))
        #expect(!audit.contains("/usr/bin/grep -Ei \"$FORBIDDEN_PATTERN\""))
    }

    @Test func assembledArtifactAuditRejectsTestFixturesBeforeSigning() throws {
        let root = FileManager.default.temporaryDirectory
            .appending(path: UUID().uuidString, directoryHint: .isDirectory)
        let app = root.appending(path: "ZenMail.app", directoryHint: .isDirectory)
        let resources = app.appending(path: "Contents/Resources", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: resources, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        try Data("asset".utf8).write(to: resources.appending(path: "Assets.car"))
        let cleanResult = try runAudit(on: app)
        #expect(cleanResult.status == 0, Comment(rawValue: cleanResult.output))

        let fixture = resources
            .appending(
                path: "ZenMailNative_ZenMailNativeTests.bundle/Contents/Resources/Fixtures",
                directoryHint: .isDirectory
            )
        try FileManager.default.createDirectory(at: fixture, withIntermediateDirectories: true)
        try Data("synthetic fixture".utf8).write(to: fixture.appending(path: "message.json"))

        let rejectedResult = try runAudit(on: app)
        #expect(rejectedResult.status != 0)
        #expect(rejectedResult.output.contains("rejected unexpected top-level resource"))
        #expect(rejectedResult.output.contains("rejected test or preview resource"))
    }

    /// ZenMail is a mail client, not an agent host: no build switch, bundled helper,
    /// or signing step may reintroduce the retired Agent Mode / ACP bridge.
    @Test func releaseContainsNoAgentModeOrAgentBridge() throws {
        let manifest = try String(
            contentsOf: repositoryRoot.appending(path: "macos/Package.swift"),
            encoding: .utf8
        )
        let package = try script(named: "package-app.sh")
        let signing = try script(named: "release-lib.sh")
        let fileManager = FileManager.default

        #expect(!manifest.contains("ZENMAIL_ENABLE_ACP_AGENT"))
        #expect(!package.contains("agent-bridge"))
        #expect(!package.contains("cargo build"))
        #expect(!package.contains("Contents/Helpers"))
        #expect(!signing.contains("agent-bridge"))
        #expect(!signing.contains("AgentBridge.entitlements"))
        for retiredPath in [
            "agent-bridge",
            "macos/AgentBridge.entitlements",
            "macos/Sources/ZenMailNative/Services/Agent",
            "macos/Sources/ZenMailNative/Views/AgentModeView.swift",
            "macos/Sources/ZenMailNative/Stores/AgentStore.swift",
        ] {
            #expect(!fileManager.fileExists(atPath: repositoryRoot.appending(path: retiredPath).path))
        }
    }

    @Test func releaseOrchestratorSupportsKeychainOrAPIKeyNotarization() throws {
        let source = try script(named: "release-artifact.sh")
        let library = try script(named: "release-lib.sh")

        for key in [
            "DEVELOPER_ID_APP", "DEVELOPER_ID_PROVISIONING_PROFILE",
            "APPLE_API_KEY_PATH", "APPLE_API_KEY_ID", "APPLE_API_ISSUER_ID",
        ] {
            #expect(source.contains("require_release_value \(key)"))
        }
        #expect(source.contains("NOTARYTOOL_PROFILE"))
        #expect(library.contains("--keychain-profile \"$NOTARYTOOL_PROFILE\""))
        #expect(library.contains("--key \"$APPLE_API_KEY_PATH\""))
        #expect(source.contains("notarize_and_staple_app"))
        #expect(source.contains("notarize_staple_and_verify_dmg"))
        #expect(library.contains("codesign_release_item \"$dmg_path\""))
        #expect(!source.contains("--deep"))
    }

    @Test func restrictedEntitlementsRequireADeveloperIDProfileAndRealLaunchProbe() throws {
        let appSource = try String(
            contentsOf: repositoryRoot.appending(
                path: "macos/Sources/ZenMailNative/App/ZenMailNativeApp.swift"
            ),
            encoding: .utf8
        )
        let release = try script(named: "release-artifact.sh")
        let signing = try script(named: "release-lib.sh")

        // Notarization and Gatekeeper acceptance do not prove that AMFI will
        // authorize a restricted entitlement. The distribution profile must
        // allow ZenMail's exact bundle ID and Communication Notifications,
        // then the signed binary must really start before publication.
        #expect(signing.contains("Contents/embedded.provisionprofile"))
        #expect(signing.contains("ProvisionsAllDevices"))
        #expect(signing.contains("com.apple.application-identifier"))
        #expect(signing.contains("com.apple.developer.team-identifier"))
        #expect(signing.contains("com.apple.developer.usernotifications.communication"))
        #expect(signing.contains("security cms -D -i"))
        #expect(signing.contains("codesign --verify --deep --strict"))
        #expect(signing.contains("verify_release_app_launch"))
        #expect(signing.contains("verify_release_dmg_app_launch"))
        #expect(release.contains("verify_release_app_launch \"$APP_PATH\""))
        #expect(release.contains("verify_release_dmg_app_launch \"$DMG_PATH\" \"$WORK_DIR\""))
        #expect(appSource.contains("--verify-release-launch"))

        let signingStep = try #require(release.firstRange(of: "sign_app_bundle"))
        let appProbe = try #require(release.firstRange(
            of: "verify_release_app_launch \"$APP_PATH\""
        ))
        let dmgProbe = try #require(release.firstRange(
            of: "verify_release_dmg_app_launch \"$DMG_PATH\" \"$WORK_DIR\""
        ))
        let publicationArtifact = try #require(release.firstRange(
            of: "printf '%s\\n' \"$DMG_PATH\""
        ))
        #expect(signingStep.lowerBound < appProbe.lowerBound)
        #expect(appProbe.lowerBound < dmgProbe.lowerBound)
        #expect(dmgProbe.lowerBound < publicationArtifact.lowerBound)
    }

    @Test func releaseDmgPresentsACompactNativeDragToApplicationsWindow() throws {
        let release = try script(named: "release-lib.sh")
        let layout = try script(named: "configure-dmg-window.applescript")

        // The DMG is the user's first native ZenMail surface. A loose app and
        // symlink in an unconfigured Finder window looks broken and obscures
        // the install action, so preserve a compact native handoff without
        // shipping custom artwork.
        #expect(!release.contains(".background"))
        #expect(!release.contains("render-dmg-background.swift"))
        #expect(release.contains("diskutil image create from"))
        #expect(release.contains("--format UDSB"))
        #expect(release.contains("diskutil image attach"))
        #expect(release.contains("configure-dmg-window.applescript"))
        #expect(release.contains("diskutil eject"))
        #expect(release.contains("--format UDZO"))
        #expect(!release.contains("hdiutil create"))
        #expect(!release.contains("hdiutil attach"))
        #expect(!release.contains("hdiutil detach"))

        #expect(layout.contains("set toolbar visible of container window to false"))
        #expect(layout.contains("set statusbar visible of container window to false"))
        #expect(layout.contains("set the bounds of container window to {100, 100, 740, 500}"))
        // A developer can already have another ZenMail DMG mounted. Addressing
        // `disk \"ZenMail\"` can style that stale volume and ship a plain Finder
        // window, so Finder must style a version-specific volume instead of
        // resolving a generic `ZenMail` name that can point at an older DMG.
        #expect(release.contains("layout_volume_name=\"ZenMail $version\""))
        #expect(release.contains("osascript \"$layout_script\" \"$layout_volume_name\""))
        #expect(layout.contains("set layoutVolumeName to item 1 of argv"))
        #expect(layout.contains("set targetDisk to disk layoutVolumeName"))
        #expect(!layout.contains("tell disk \"ZenMail\""))
        #expect(!layout.contains("background picture"))
        #expect(layout.contains("set background color of viewOptions to {64250, 64250, 64250}"))
        #expect(layout.contains("set position of item \"ZenMail.app\" to {180, 230}"))
        #expect(layout.contains("set position of item \"Applications\" to {460, 230}"))
        #expect(layout.contains("set icon size of viewOptions to 128"))
    }

    @Test func debugRunnerRequiresAStableCertificateBackedIdentity() throws {
        let package = try script(named: "package-app.sh")
        let signing = try script(named: "release-lib.sh")
        let setup = try script(named: "setup-local-signing.sh")
        let runner = try String(
            contentsOf: repositoryRoot.appending(path: "script/build_and_run.sh"),
            encoding: .utf8
        )

        #expect(runner.contains("ZENMAIL_DEVELOPMENT_SIGN_IDENTITY"))
        #expect(runner.contains("security find-certificate"))
        #expect(runner.contains("setup-local-signing.sh"))
        #expect(runner.contains("SIGN_KEYCHAIN=\"$DEVELOPMENT_SIGN_KEYCHAIN\""))
        #expect(package.contains("SIGN_KEYCHAIN=\"${SIGN_KEYCHAIN:-}\""))
        #expect(package.contains("CODE_SIGN_KEYCHAIN=\"$SIGN_KEYCHAIN\""))
        #expect(package.contains("sign_app_bundle_for_local_development"))
        #expect(signing.contains("--timestamp=none"))
        #expect(signing.contains("--keychain \"$CODE_SIGN_KEYCHAIN\""))
        #expect(signing.contains("codesign --force --timestamp=none"))
        #expect(signing.contains("Production still uses"))
        #expect(signing.contains("codesign_release_item \"$app_path\" --entitlements \"$signing_entitlements\""))
        #expect(signing.contains("codesign_release_item \"$app_path\"\n}"))
        #expect(setup.contains("extendedKeyUsage=critical,codeSigning"))
        #expect(setup.contains("-T /usr/bin/codesign"))
        #expect(setup.contains("/usr/bin/openssl"))
        #expect(!setup.contains("kSecAttrAccess"))
    }

    @Test func releaseVersionIsEmbeddedAndVerifiedBeforeSigning() throws {
        let package = try script(named: "package-app.sh")
        let release = try script(named: "release-artifact.sh")

        #expect(package.contains("MARKETING_VERSION=\"${MARKETING_VERSION:-}\""))
        #expect(package.contains("BUILD_VERSION=\"${BUILD_VERSION:-}\""))
        #expect(package.contains("CFBundleShortVersionString"))
        #expect(package.contains("CFBundleVersion"))
        #expect(release.contains("BUILD_VERSION=\"${BUILD_VERSION:-$VERSION}\""))
        #expect(release.contains("MARKETING_VERSION=\"$VERSION\" BUILD_VERSION=\"$BUILD_VERSION\""))
        #expect(release.contains("verify_release_bundle_version"))
        let verification = try #require(release.firstRange(of: "verify_release_bundle_version \"$APP_PATH\""))
        let signing = try #require(release.firstRange(of: "sign_app_bundle"))
        #expect(verification.lowerBound < signing.lowerBound)
    }

    @Test func releaseScriptsAreExecutable() throws {
        for name in [
            "audit-release-privacy.sh", "package-app.sh", "release-artifact.sh",
            "release-lib.sh", "setup-local-signing.sh", "strip-release-executable.sh", "test-split.sh",
        ] {
            let url = scriptsRoot.appending(path: name)
            #expect(FileManager.default.isExecutableFile(atPath: url.path), "\(name) must be executable")
        }
    }

    @Test func splitRunnerExecutesEveryAppAuthOwningPartition() throws {
        let source = try script(named: "test-split.sh")
        let isolatedSuites = [
            "NativeGmailServiceEngineTests",
            "NativeOAuthClientTests",
            "NativeOAuthEngineTests",
            "OAuthTokenStoreTests",
            "OAuthFlowTests",
        ]

        #expect(source.contains("swift test \"${COMMON_ARGS[@]}\" --skip \"$SKIP_PATTERN\""))
        #expect(source.contains("for suite in \"${ISOLATED_SUITES[@]}\""))
        #expect(source.contains("swift test \"${COMMON_ARGS[@]}\" --filter \"$suite\""))
        #expect(source.contains("ZENMAIL_TEST_SANITIZER"))
        #expect(source.contains("COMMON_ARGS+=(--sanitize \"$ZENMAIL_TEST_SANITIZER\")"))
        for suite in isolatedSuites {
            #expect(source.contains(suite))
        }
    }

    @Test func repositoryDoesNotUseGitHubActions() throws {
        let workflows = repositoryRoot.appending(path: ".github/workflows", directoryHint: .isDirectory)
        let entries = try FileManager.default.contentsOfDirectoryIfPresent(
            at: workflows,
            includingPropertiesForKeys: nil
        )

        #expect(entries.isEmpty, "Build, test, and release gates run locally without billable GitHub Actions")
    }

    /// The shipped binary budget is 25 MB; an unstripped release build was
    /// 26.6 MB, over half of it local symbols. Stripping must remove them
    /// while keeping a matching dSYM, or field crash logs lose symbols.
    @Test func releaseStripRemovesLocalSymbolsAndKeepsAMatchingDSYM() throws {
        let work = FileManager.default.temporaryDirectory
            .appending(path: "zenmail-strip-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: work) }
        let source = work.appending(path: "probe.c")
        try """
        static int zenmailLocalProbe(int value) { return value * 3; }
        int main(int argc, char **argv) { return zenmailLocalProbe(argc) == 99; }
        """.write(to: source, atomically: true, encoding: .utf8)
        let binary = work.appending(path: "probe")
        let dsym = work.appending(path: "probe.dSYM")
        // Separate compile keeps the object file the debug map points at,
        // as SwiftPM's build directory does for the real release binary.
        let object = work.appending(path: "probe.o")
        #expect(try run("/usr/bin/xcrun", ["clang", "-g", "-O0", "-c", source.path, "-o", object.path]).status == 0)
        #expect(try run("/usr/bin/xcrun", ["clang", object.path, "-o", binary.path]).status == 0)
        #expect(try run("/usr/bin/nm", [binary.path]).output.contains("zenmailLocalProbe"))

        let strip = try run("/bin/bash", [scriptsRoot.appending(path: "strip-release-executable.sh").path, binary.path, dsym.path])

        #expect(strip.status == 0, "\(strip.output)")
        #expect(!(try run("/usr/bin/nm", [binary.path]).output.contains("zenmailLocalProbe")))
        let binaryUUID = try run("/usr/bin/xcrun", ["dwarfdump", "-u", binary.path]).output.split(separator: " ").dropFirst().first
        let dsymUUID = try run("/usr/bin/xcrun", ["dwarfdump", "-u", dsym.path]).output.split(separator: " ").dropFirst().first
        #expect(binaryUUID != nil && binaryUUID == dsymUUID)
        #expect(try run("/usr/bin/xcrun", ["dwarfdump", "--name=zenmailLocalProbe", dsym.path]).output.contains("zenmailLocalProbe"))
    }

    @Test func releaseStripRejectsAMissingExecutable() throws {
        let missing = FileManager.default.temporaryDirectory.appending(path: "zenmail-missing-\(UUID().uuidString)")
        let result = try run("/bin/bash", [
            scriptsRoot.appending(path: "strip-release-executable.sh").path,
            missing.path,
            missing.path + ".dSYM",
        ])
        #expect(result.status == 65)
    }

    @Test func packagingStripsOnlyReleaseBuildsBeforeSigning() throws {
        let package = try script(named: "package-app.sh")
        let strip = try #require(package.firstRange(of: "strip-release-executable.sh"))
        let rpath = try #require(package.firstRange(of: "install_name_tool -add_rpath"))
        let signing = try #require(package.firstRange(of: "sign_app_bundle"))
        #expect(rpath.lowerBound < strip.lowerBound)
        #expect(strip.lowerBound < signing.lowerBound)
        #expect(package.contains("if [[ \"$CONFIGURATION\" == \"release\" ]]; then"))
        #expect(package.contains("DSYM_PATH=\"$ROOT/.build/${APP_NAME}.app.dSYM\""))
    }

    private func run(_ executable: String, _ arguments: [String]) throws -> (status: Int32, output: String) {
        let process = Process()
        let output = Pipe()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        process.standardOutput = output
        process.standardError = output
        try process.run()
        let data = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return (process.terminationStatus, String(decoding: data, as: UTF8.self))
    }

    private func script(named name: String) throws -> String {
        try String(contentsOf: scriptsRoot.appending(path: name), encoding: .utf8)
    }

    private func runAudit(on app: URL) throws -> (status: Int32, output: String) {
        let process = Process()
        let output = Pipe()
        process.executableURL = URL(fileURLWithPath: "/bin/zsh")
        process.arguments = [scriptsRoot.appending(path: "audit-release-privacy.sh").path, app.path]
        process.standardOutput = output
        process.standardError = output
        try process.run()
        process.waitUntilExit()
        let data = output.fileHandleForReading.readDataToEndOfFile()
        return (process.terminationStatus, String(decoding: data, as: UTF8.self))
    }

    private var scriptsRoot: URL {
        repositoryRoot
            .appending(path: "macos/scripts", directoryHint: .isDirectory)
    }

    private var repositoryRoot: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
    }
}

private extension FileManager {
    func contentsOfDirectoryIfPresent(
        at url: URL,
        includingPropertiesForKeys keys: [URLResourceKey]?
    ) throws -> [URL] {
        guard fileExists(atPath: url.path) else { return [] }
        return try contentsOfDirectory(at: url, includingPropertiesForKeys: keys)
    }
}
