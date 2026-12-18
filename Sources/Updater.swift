import AppKit
import CryptoKit
import Darwin
import Security

final class Updater: NSObject {
    private static let repository = "giaffa86/FinderCmdX"
    private static let bundleID = "local.findertaglia.utility"
    private var busy = false
    private enum UpdateError: Error { case invalidRelease, invalidArchive, invalidApp, replacementFailed }

    private struct Release: Decodable {
        let tag_name: String
        let draft: Bool
        let prerelease: Bool
        let assets: [Asset]
    }

    private struct Asset: Decodable {
        let name: String
        let state: String
        let size: Int
        let digest: String?
        let browser_download_url: URL
    }

    @objc func check(_ sender: NSMenuItem) {
        guard !busy else { return }
        busy = true
        sender.isEnabled = false
        Task { @MainActor in
            defer {
                busy = false
                sender.isEnabled = true
            }
            do {
                try await checkForUpdate()
            } catch {
                show(NSLocalizedString("update.error", comment: ""),
                     details: NSLocalizedString("update.errorDetail", comment: ""))
            }
        }
    }

    @MainActor private func checkForUpdate() async throws {
        let endpoint = URL(string: "https://api.github.com/repos/\(Self.repository)/releases/latest")!
        var request = URLRequest(url: endpoint)
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.timeoutInterval = 30
        let (data, response) = try await URLSession.shared.data(for: request)
        guard (response as? HTTPURLResponse)?.statusCode == 200,
              response.url == endpoint else { throw UpdateError.invalidRelease }
        let release = try JSONDecoder().decode(Release.self, from: data)
        let version = String(release.tag_name.dropFirst())
        guard release.tag_name.hasPrefix("v"), Self.isVersion(version), !release.draft, !release.prerelease,
              let installed = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String,
              Self.isVersion(installed) else { throw UpdateError.invalidRelease }
        guard version.compare(installed, options: .numeric) == .orderedDescending else {
            show(NSLocalizedString("update.current", comment: ""))
            return
        }

        let name = "FinderCmdX-\(version)-universal.zip"
        let downloadURL = "https://github.com/\(Self.repository)/releases/download/\(release.tag_name)/\(name)"
        guard let asset = release.assets.first(where: { $0.name == name && $0.state == "uploaded" }),
              asset.browser_download_url.absoluteString == downloadURL,
              (1...50_000_000).contains(asset.size),
              let digest = asset.digest, digest.range(of: "^sha256:[0-9a-f]{64}$", options: .regularExpression) != nil
        else { throw UpdateError.invalidRelease }

        let prompt = NSAlert()
        prompt.messageText = String(format: NSLocalizedString("update.available", comment: ""), version)
        prompt.informativeText = NSLocalizedString("update.confirm", comment: "")
        prompt.addButton(withTitle: NSLocalizedString("update.install", comment: ""))
        let cancel = prompt.addButton(withTitle: NSLocalizedString("update.cancel", comment: ""))
        cancel.keyEquivalent = "\u{1b}"
        NSApp.activate(ignoringOtherApps: true)
        guard prompt.runModal() == .alertFirstButtonReturn else { return }
        try await install(asset, expectedDigest: digest, version: version)
    }

    @MainActor private func install(_ asset: Asset, expectedDigest: String, version: String) async throws {
        let installed = Bundle.main.bundleURL
        let parent = installed.deletingLastPathComponent()
        let files = FileManager.default
        let staging = parent.appendingPathComponent(".FinderCmdX-update-\(UUID().uuidString)", isDirectory: true)
        try files.createDirectory(at: staging, withIntermediateDirectories: false,
                                  attributes: [.posixPermissions: 0o700])
        var keepBackup = false
        defer { if !keepBackup { try? files.removeItem(at: staging) } }

        let (download, response) = try await URLSession.shared.download(from: asset.browser_download_url)
        defer { try? files.removeItem(at: download) }
        guard (response as? HTTPURLResponse)?.statusCode == 200,
              response.url?.scheme == "https",
              let host = response.url?.host,
              host == "github.com" || host == "release-assets.githubusercontent.com" || host == "objects.githubusercontent.com",
              try download.resourceValues(forKeys: [.fileSizeKey]).fileSize == asset.size
        else { throw UpdateError.invalidArchive }
        let bytes = try Data(contentsOf: download, options: .mappedIfSafe)
        let hash = SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
        guard "sha256:\(hash)" == expectedDigest else { throw UpdateError.invalidArchive }

        let unpack = Process()
        unpack.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
        unpack.arguments = ["-x", "-k", download.path, staging.path]
        try unpack.run()
        unpack.waitUntilExit()
        guard unpack.terminationStatus == 0 else { throw UpdateError.invalidArchive }
        let incoming = staging.appendingPathComponent("FinderCmdX.app", isDirectory: true)
        try Self.validate(incoming, version: version)

        // Both bundles are on the same volume. The swap keeps the old app available for rollback.
        guard renamex_np(installed.path, incoming.path, UInt32(RENAME_SWAP)) == 0 else {
            throw UpdateError.replacementFailed
        }
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.createsNewApplicationInstance = true
        do {
            _ = try await NSWorkspace.shared.openApplication(at: installed, configuration: configuration)
        } catch {
            keepBackup = renamex_np(installed.path, incoming.path, UInt32(RENAME_SWAP)) != 0
            throw error
        }
        try? files.removeItem(at: staging)
        NSApp.terminate(nil)
    }

    private static func isVersion(_ value: String) -> Bool {
        value.range(of: "^[0-9]+\\.[0-9]+\\.[0-9]+$", options: .regularExpression) != nil
    }

    private static func validate(_ url: URL, version: String) throws {
        guard try url.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey]).isDirectory == true,
              try url.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink == false,
              let bundle = Bundle(url: url), bundle.bundleIdentifier == bundleID,
              bundle.infoDictionary?["CFBundleShortVersionString"] as? String == version,
              let minimum = bundle.infoDictionary?["LSMinimumSystemVersion"] as? String else { throw UpdateError.invalidApp }
        let os = ProcessInfo.processInfo.operatingSystemVersion
        let running = "\(os.majorVersion).\(os.minorVersion).\(os.patchVersion)"
        let minimumParts = minimum.split(separator: ".").map(String.init)
        guard (2...3).contains(minimumParts.count), minimumParts.allSatisfy({ Int($0) != nil }),
              running.compare(minimum, options: .numeric) != .orderedAscending else { throw UpdateError.invalidApp }

        var code: SecStaticCode?
        var requirement: SecRequirement?
        let identifier = "identifier \"\(bundleID)\"" as CFString
        guard SecStaticCodeCreateWithPath(url as CFURL, [], &code) == errSecSuccess, let code,
              SecRequirementCreateWithString(identifier, [], &requirement) == errSecSuccess, let requirement,
              SecStaticCodeCheckValidity(code, SecCSFlags(rawValue: kSecCSCheckAllArchitectures | kSecCSStrictValidate),
                                         requirement) == errSecSuccess else { throw UpdateError.invalidApp }
    }

    @MainActor private func show(_ title: String, details: String = "") {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = details
        NSApp.activate(ignoringOtherApps: true)
        alert.runModal()
    }
}
