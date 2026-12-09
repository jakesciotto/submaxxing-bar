import AppKit
import CryptoKit
import LimitsCore
import Observation

/// Checks GitHub for a newer published release and, when the user asks, replaces this app with it.
/// The app has only an ad hoc signature, so the checks match install.sh: the SHA-256 that GitHub lists for the
/// zip, the build attestation when the GitHub CLI is signed in, and the bundle id and version inside the zip.
@MainActor
@Observable
final class Updater {
    static let shared = Updater()
    static let interval: Duration = .seconds(6 * 3600)

    enum State: Equatable {
        case idle
        case checking
        case upToDate(Date)
        case checkFailed(String)
        case available(Release)
        case working(Release, String)
        case failed(Release, String)
    }

    struct UpdateError: LocalizedError {
        let message: String
        init(_ message: String) { self.message = message }
        var errorDescription: String? { message }
    }

    private(set) var state: State
    /// Only an app bundle can replace itself. A binary from `swift run` never checks.
    let canUpdate: Bool
    @ObservationIgnored private var loop: Task<Void, Never>?

    init(state: State = .idle, canUpdate: Bool = Bundle.main.bundleURL.pathExtension == "app") {
        self.state = state
        self.canUpdate = canUpdate
    }

    /// The release that the popover banner shows, if any.
    var offer: Release? {
        switch state {
        case .available(let release), .working(let release, _), .failed(let release, _): release
        default: nil
        }
    }

    var isBusy: Bool {
        switch state {
        case .checking, .working: true
        default: false
        }
    }

    func start() {
        guard loop == nil, canUpdate else { return }
        loop = Task { [weak self] in
            try? await Task.sleep(for: .seconds(15))
            while !Task.isCancelled {
                await self?.check()
                try? await Task.sleep(for: Self.interval)
            }
        }
    }

    func check() async {
        guard !isBusy else { return }
        let previous = state
        state = .checking
        do {
            let (data, response) = try await URLSession.shared.data(for: Self.request(Release.latestURL, accept: "application/vnd.github+json"))
            let code = (response as? HTTPURLResponse)?.statusCode ?? 0
            guard code == 200 else { throw UpdateError("GitHub answered \(code).") }
            guard let release = Release.parse(data), release.isNewer(than: AppInfo.version) else {
                state = .upToDate(Date())
                return
            }
            if case .failed(let failed, _) = previous, failed == release {
                state = previous
            } else {
                state = .available(release)
            }
        } catch {
            switch previous {
            case .available, .failed: state = previous
            default: state = .checkFailed(error.localizedDescription)
            }
        }
    }

    func install() async {
        guard let release = offer, !isBusy else { return }
        var work: URL?
        do {
            let target = Bundle.main.bundleURL
            let folder = target.deletingLastPathComponent()
            guard FileManager.default.isWritableFile(atPath: folder.path) else {
                throw UpdateError("This app cannot write to \(folder.path). Run the install command again.")
            }
            let directory = try FileManager.default.url(for: .itemReplacementDirectory, in: .userDomainMask, appropriateFor: target, create: true)
            work = directory
            state = .working(release, "Downloading \(release.version)")
            let zip = try await download(release, into: directory)
            state = .working(release, "Checking \(release.version)")
            try await verify(zip, release)
            let app = try await unpack(zip, release, into: directory)
            state = .working(release, "Installing \(release.version)")
            guard let installed = try FileManager.default.replaceItemAt(target, withItemAt: app) else {
                throw UpdateError("macOS did not replace the app. Nothing changed.")
            }
            try? FileManager.default.removeItem(at: directory)
            try await relaunch(installed)
        } catch {
            if let work { try? FileManager.default.removeItem(at: work) }
            state = .failed(release, error.localizedDescription)
        }
    }

    private func download(_ release: Release, into directory: URL) async throws -> URL {
        let (temporary, response) = try await URLSession.shared.download(for: Self.request(release.download, accept: "application/octet-stream"))
        let zip = directory.appending(path: Release.assetName)
        try FileManager.default.moveItem(at: temporary, to: zip)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else {
            throw UpdateError("The download failed. Nothing changed.")
        }
        return zip
    }

    private func verify(_ zip: URL, _ release: Release) async throws {
        let hex = try await Task.detached {
            SHA256.hash(data: try Data(contentsOf: zip, options: .mappedIfSafe)).map { String(format: "%02x", $0) }.joined()
        }.value
        guard hex == release.sha256 else {
            throw UpdateError("The download does not match the release. Nothing changed.")
        }
        let workflow = "\(Release.repo)/.github/workflows/release.yml"
        if let gh = Self.githubCLI, try await Shell.run(gh, ["auth", "status"]).status == 0 {
            let result = try await Shell.run(gh, ["attestation", "verify", zip.path, "--repo", Release.repo, "--signer-workflow", workflow], timeout: 90)
            guard result.status == 0 else {
                throw UpdateError("GitHub could not verify this build. Nothing changed.")
            }
        }
    }

    private func unpack(_ zip: URL, _ release: Release, into directory: URL) async throws -> URL {
        let out = directory.appending(path: "unpacked")
        let unzip = try await Shell.run("/usr/bin/ditto", ["-x", "-k", zip.path, out.path], timeout: 120)
        let app = out.appending(path: "\(AppInfo.name).app")
        guard unzip.status == 0, FileManager.default.fileExists(atPath: app.path) else {
            throw UpdateError("The download has no app in it. Nothing changed.")
        }
        let info = NSDictionary(contentsOf: app.appending(path: "Contents/Info.plist"))
        guard info?["CFBundleIdentifier"] as? String == Bundle.main.bundleIdentifier,
              (info?["CFBundleShortVersionString"] as? String).flatMap(AppVersion.init) == release.version
        else {
            throw UpdateError("The download is not \(release.version) of this app. Nothing changed.")
        }
        let signature = try await Shell.run("/usr/bin/codesign", ["--verify", "--deep", "--strict", app.path], timeout: 60)
        guard signature.status == 0 else {
            throw UpdateError("The app in the download is damaged. Nothing changed.")
        }
        return app
    }

    private func relaunch(_ app: URL) async throws {
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.createsNewApplicationInstance = true
        configuration.activates = false
        _ = try await NSWorkspace.shared.openApplication(at: app, configuration: configuration)
        NSApp.terminate(nil)
    }

    /// A Finder launch has no Homebrew directory on PATH, so look in the usual places.
    private static var githubCLI: String? {
        ["/opt/homebrew/bin/gh", "/usr/local/bin/gh"].first { FileManager.default.isExecutableFile(atPath: $0) }
    }

    private static func request(_ url: URL, accept: String) -> URLRequest {
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 60)
        request.setValue(accept, forHTTPHeaderField: "Accept")
        request.setValue("SubmaxxingBar/\(AppInfo.version)", forHTTPHeaderField: "User-Agent")
        return request
    }
}
