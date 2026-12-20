# Shipping SwiftMail

GitHub Actions builds the arm64 app on a standard hosted Mac. A disposable key checks the [Sparkle](https://sparkle-project.org/documentation/) feed and archive signatures. The job has read-only repository access, uses no release credentials and publishes nothing. Source builds omit Sparkle unless the distribution build explicitly enables it.

## Prepare the release Mac

1. Use a clean checkout of a reviewed commit outside cloud storage. Check the [build requirements](../setup/getting-started.md). Use an organization’s Developer ID Application certificate and matching distribution profile for `app.swiftmail.mac` with Communication Notifications. The signing identity and profile travel with the app. Inspect them for identifying information before publishing.
2. Configure a local [notarytool profile](https://developer.apple.com/documentation/security/notarizing-macos-software-before-distribution). Set `DEVELOPER_ID_APP`, `DEVELOPER_ID_PROVISIONING_PROFILE` and `NOTARYTOOL_PROFILE` in the local shell. Keep the signing credentials off GitHub.
3. Before the first release, run `swift package --force-resolved-versions resolve`, then `.build/artifacts/*/Sparkle/bin/generate_keys --account app.swiftmail.mac`. Back up the private key securely offline. Future releases must use the same key. The release script looks up the public key and fails if it is missing. A fork needs its own identifier, key and release URLs.

## Publish a stable version

Run `bash scripts/release/release-artifact.sh VERSION` with a numeric version above the previous build. The script signs the app and nested helpers, notarizes and staples the app and disk image, checks launch, then signs and verifies the final disk image and its feed. Inspect the resulting app and the mounted image before uploading. Keep symbols, credentials, local builds and logs private.

Create a **draft** GitHub release targeting the reviewed commit with tag `vVERSION`. Attach only `SwiftMail-VERSION.dmg` and `appcast.xml` from `.build/releases`. Verify both filenames, version and URL in the signed feed. Publish the pair together as the latest stable release. [GitHub’s latest release link](https://docs.github.com/en/repositories/releasing-projects-on-github/linking-to-releases) serves the feed. The feed points to the versioned disk image. Editing a signed file invalidates its signature.

Before announcing an update, check it from the previous installed release on an isolated Mac. Confirm that a declined installation leaves the old app intact and an accepted installation preserves the mailbox, calendars and pending work.
