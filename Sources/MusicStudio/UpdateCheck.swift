import AppKit
import CryptoKit
import Security
import SwiftUI

// Manual checks send only an anonymous GET to this product's public release endpoint.
enum ReleaseStatus: Equatable, Sendable {
    case unavailable, current, newer(String, hasDisk: Bool = false)

    static let repository = "kyuob/VoiceWeave"
    static let product = "VoiceWeave"
    static let endpoint = URL(string: "https://api.github.com/repos/\(repository)/releases/latest")!
    static let releases = URL(string: "https://github.com/\(repository)/releases")!
    static var installed: String { Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "" }
    private static let limit = 512 * 1024

    struct Feed: Decodable {
        struct Asset: Decodable {
            let name: String
            let state: String
            let size: Int
            let digest: String?
            let browser_download_url: String
        }
        let tag_name: String
        let draft, prerelease: Bool
        let assets: [Asset]?
    }

    static func parts(_ version: String) -> [Int]? {
        let parts = version.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 3, parts.allSatisfy({
            (1...6).contains($0.utf8.count) && ($0.count == 1 || $0.first != "0") &&
            $0.utf8.allSatisfy { (48...57).contains($0) }
        }) else { return nil }
        return parts.compactMap { Int($0) }
    }

    static func disk(_ tag: String) -> URL? {
        let version = String(tag.dropFirst())
        guard tag.first == "v", parts(version) != nil else { return nil }
        let file = "\(product)-\(version)-arm64.dmg"
        return releases.appendingPathComponent("download").appendingPathComponent(tag).appendingPathComponent(file)
    }

    static func archive(_ tag: String) -> URL? {
        disk(tag)?.deletingPathExtension().appendingPathExtension("zip")
    }

    static func parse(_ data: Data, installed: String) -> Self {
        guard data.count <= limit, let feed = try? JSONDecoder().decode(Feed.self, from: data),
              !feed.draft, !feed.prerelease, let expected = disk(feed.tag_name),
              let next = parts(String(feed.tag_name.dropFirst())), let local = parts(installed)
        else { return .unavailable }
        guard local.lexicographicallyPrecedes(next) else { return .current }
        let found = feed.assets?.contains {
            $0.name == expected.lastPathComponent && $0.state == "uploaded" && $0.size > 0 &&
            $0.browser_download_url == expected.absoluteString
        } ?? false
        return .newer(feed.tag_name, hasDisk: found)
    }

    private final class NoRedirect: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
            completionHandler(nil)
        }
    }

    static func check(installed: String) async -> Self {
        do { return parse(try await response(), installed: installed) }
        catch { return .unavailable }
    }

    static func response() async throws -> Data {
        let config = URLSessionConfiguration.ephemeral
        config.httpCookieStorage = nil
        config.urlCredentialStorage = nil
        config.urlCache = nil
        config.timeoutIntervalForRequest = 12
        config.timeoutIntervalForResource = 18
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel() }
        var request = URLRequest(url: endpoint)
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue(product + "-UpdateCheck", forHTTPHeaderField: "User-Agent")
        let (bytes, response) = try await session.bytes(for: request, delegate: NoRedirect())
        guard (response as? HTTPURLResponse)?.statusCode == 200,
              response.url == endpoint, response.expectedContentLength <= limit else { throw UpdateProblem.rejected }
        var data = Data()
        for try await byte in bytes {
            guard data.count < limit, !Task.isCancelled else { throw UpdateProblem.rejected }
            data.append(byte)
        }
        return data
    }

}

@MainActor final class UpdateWindow: NSObject, NSWindowDelegate {
    static let shared = UpdateWindow()
    private var window: NSPanel?
    func open() {
        if window == nil {
            let panel = NSPanel(contentViewController: NSHostingController(rootView: UpdatePanel()))
            panel.isReleasedWhenClosed = false
            panel.delegate = self
            panel.hidesOnDeactivate = false
            panel.styleMask = [.titled, .closable]
            panel.title = updateText("업데이트 확인", "Check for Updates")
            panel.center()
            window = panel
        }
        window?.makeKeyAndOrderFront(nil)
    }

    func close() { window?.close() }
    func windowWillClose(_ notification: Notification) { window = nil }
}

func updateText(_ ko: String, _ en: String) -> String {
    Locale.preferredLanguages.first?.split(separator: "-").first == "ko" ? ko : en
}

struct UpdatePanel: View {
    @ObservedObject private var updater = Updates.shared
    @State private var checking = false
    @State var result: ReleaseStatus?
    private var version: String { ReleaseStatus.installed.isEmpty ? "—" : ReleaseStatus.installed }
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Label(updateText("말결", "VoiceWeave"), systemImage: "arrow.down.circle")
                .font(.title2.bold())
            Text(updateText("설치된 버전  \(version)", "Installed version  \(version)")).foregroundStyle(.secondary)
            Divider()
            SwiftUI.Group {
                if checking {
                    HStack {
                        ProgressView().controlSize(.small)
                        Text(updateText("GitHub에서 확인하는 중…", "Checking GitHub…"))
                    }
                } else {
                    switch result {
                    case nil:
                        Text(updateText("GitHub에서 최신 정식 버전을 확인할까요? 음원이나 가사, API 키를 보내지 않아요.",
                                        "Check GitHub for the latest stable release? No audio, lyrics or API keys are sent."))
                    case .current:
                        Label(updateText("새로 설치할 업데이트가 없어요.", "No update available."), systemImage: "checkmark.circle")
                    case .unavailable:
                        Text(updateText("최신 버전을 확인하지 못했어요. 네트워크를 확인하거나 잠시 후 다시 시도하세요.",
                                        "Couldn’t check for updates. Check your connection or try again later."))
                    case .newer(let tag, let hasDisk):
                        Text(updateText("새 버전 \(tag)을 사용할 수 있어요.", "\(tag) is available.")).font(.headline)
                        if hasDisk, let url = ReleaseStatus.disk(tag) {
                            Text(updateText("작업을 저장하고 앱을 종료한 뒤, DMG를 열어 응용 프로그램 폴더의 앱을 교체하세요.",
                                            "Save your work and quit the app. Open the DMG and replace the app in Applications."))
                            Link(updateText("DMG 다운로드", "Download DMG"), destination: url)
                        } else {
                            Text(updateText("DMG를 확인할 수 없어요. 릴리스 페이지에서 파일을 확인하세요.",
                                            "DMG unavailable. Check the release page for files."))
                        }
                        Link(updateText("릴리스 노트 보기", "View release notes"),
                             destination: ReleaseStatus.releases.appendingPathComponent("tag").appendingPathComponent(tag))
                    }
                }
            }.fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            Divider()
            Toggle(updateText("자동 업데이트", "Automatic updates"),
                   isOn: Binding(get: { updater.enabled }, set: updater.setEnabled))
            Text(updateText("실행할 때와 이후 매일 GitHub에서 새 버전을 확인해요. 다운로드한 앱의 서명과 공증을 확인하고 앱을 종료할 때 설치해요.",
                            "Check GitHub at launch and daily. Download and verify the signed, notarized app and install it on quit."))
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            if updater.enabled && !updater.message.isEmpty {
                Text(updater.message).font(.callout).fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                if result == .unavailable {
                    Link(updateText("GitHub 릴리스", "GitHub releases"), destination: ReleaseStatus.releases)
                }
                Spacer()
                Button(updateText("닫기", "Close")) { UpdateWindow.shared.close() }.keyboardShortcut(.cancelAction)
                Button(result == nil ? updateText("확인", "Check") : updateText("다시 확인", "Check again")) {
                    checking = true
                }.disabled(checking).keyboardShortcut(.defaultAction)
            }
        }
        .padding(24).frame(width: 456, height: 480)
        .background(Color(nsColor: .windowBackgroundColor))
        .task(id: checking) {
            guard checking else { return }
            let response = await ReleaseStatus.check(installed: ReleaseStatus.installed)
            guard !Task.isCancelled else { return }
            result = response
            checking = false
        }
    }
}

enum UpdateProblem: Error { case rejected, installLocation }

enum Release {
    static var version: String { ReleaseStatus.installed }
    static func newer(_ next: String, than installed: String = version) -> Bool {
        guard let a = ReleaseStatus.parts(installed), let b = ReleaseStatus.parts(next) else { return false }
        return a.lexicographicallyPrecedes(b)
    }

    // The release ZIP contains one app, with only stored regular files. Do not
    // restore modes, links or arbitrary paths from the archive.
    static func unpack(_ data: Data, into root: URL) throws -> URL {
        let fm = FileManager.default
        try fm.createDirectory(at: root, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        let prefix = ReleaseStatus.product + ".app/Contents/"
        let executables: Set<String> = ["MacOS/MusicStudio"]
        var cursor = 0, count = 0
        func number(_ offset: Int, _ bytes: Int) -> Int {
            (0..<bytes).reduce(0) { $0 | Int(data[cursor + offset + $1]) << (8 * $1) }
        }
        while data.count - cursor >= 30, number(0, 4) == 0x04034b50 {
            let size = number(18, 4), length = number(26, 2)
            count += 1
            guard count <= 3000, length <= 512, number(6, 2) & ~0x800 == 0,
                  number(8, 2) == 0, number(22, 4) == size, number(28, 2) == 0,
                  size + length + 30 <= data.count - cursor else { throw UpdateProblem.rejected }
            cursor += 30
            let path = String(decoding: data[cursor..<(cursor+length)], as: UTF8.self)
            cursor += length
            guard path.hasPrefix(prefix), path.components(separatedBy: "/").allSatisfy({
                !$0.isEmpty && !$0.hasPrefix(".") && $0.utf8.allSatisfy { (32...126).contains($0) && $0 != 92 && $0 != 58 }
            }) else { throw UpdateProblem.rejected }
            let url = root.appendingPathComponent(path)
            try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true,
                                   attributes: [.posixPermissions: 0o755])
            try data[cursor..<(cursor+size)].write(to: url, options: .withoutOverwriting)
            let mode = executables.contains(String(path.dropFirst(prefix.count))) ? 0o755 : 0o644
            try fm.setAttributes([.posixPermissions: mode], ofItemAtPath: url.path)
            cursor += size
        }
        guard count > 0, data.count - cursor >= 46, number(0, 4) == 0x02014b50 else { throw UpdateProblem.rejected }
        return root.appendingPathComponent(ReleaseStatus.product + ".app")
    }

    static var canInstall: Bool {
        let app = Bundle.main.bundleURL
        return app.pathExtension == "app" && !app.path.contains("/AppTranslocation/") &&
            !app.path.hasPrefix("/Volumes/") && FileManager.default.isWritableFile(atPath: app.deletingLastPathComponent().path)
    }

    static func verify(_ app: URL, version: String, assess: Bool = true) throws {
        var running: SecCode?, source: SecStaticCode?, update: SecStaticCode?, identity: SecRequirement?
        let flags = SecCSFlags()
        guard newer(version), SecCodeCopySelf(flags, &running) == errSecSuccess, let running,
              SecCodeCopyStaticCode(running, flags, &source) == errSecSuccess, let source,
              SecCodeCopyDesignatedRequirement(source, flags, &identity) == errSecSuccess, let identity,
              SecStaticCodeCreateWithPath(app as CFURL, flags, &update) == errSecSuccess, let update,
              SecStaticCodeCheckValidity(update, SecCSFlags(rawValue: kSecCSStrictValidate | kSecCSCheckNestedCode | kSecCSCheckAllArchitectures), identity) == errSecSuccess,
              let bundle = Bundle(url: app), bundle.bundleIdentifier == "local.kyuob.musicstudio",
              bundle.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String == version,
              FileManager.default.fileExists(atPath: app.appendingPathComponent("Contents/CodeResources").path)
        else { throw UpdateProblem.rejected }
        if assess {
            let check = Process()
            check.executableURL = URL(fileURLWithPath: "/usr/sbin/spctl")
            check.arguments = ["--assess", "--type", "execute", app.path]
            check.standardError = FileHandle.nullDevice
            try check.run()
            DispatchQueue.global().asyncAfter(deadline: .now() + 30) {
                if check.isRunning { check.terminate() }
            }
            check.waitUntilExit()
            guard check.terminationStatus == 0 else { throw UpdateProblem.rejected }
        }
    }
}

extension Release {
    static func fetch() async throws -> (URL, String)? {
        let data = try await ReleaseStatus.response()
        let state = ReleaseStatus.parse(data, installed: version)
        if state == .current { return nil }
        guard case let .newer(tag, _) = state,
              let feed = try? JSONDecoder().decode(ReleaseStatus.Feed.self, from: data),
              let zip = ReleaseStatus.archive(tag),
              let asset = feed.assets?.first(where: { $0.name == zip.lastPathComponent }),
              asset.state == "uploaded", asset.browser_download_url == zip.absoluteString,
              (1...160_000_000).contains(asset.size), let digest = asset.digest, digest.hasPrefix("sha256:")
        else { throw UpdateProblem.rejected }
        try Task.checkCancellation()
        let config = URLSessionConfiguration.ephemeral
        config.httpCookieStorage = nil
        config.urlCredentialStorage = nil
        config.urlCache = nil
        config.timeoutIntervalForResource = 240
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel() }
        let (file, response) = try await session.download(from: zip)
        defer { try? FileManager.default.removeItem(at: file) }
        guard (response as? HTTPURLResponse)?.statusCode == 200, response.url?.scheme == "https",
              try file.resourceValues(forKeys: [.fileSizeKey]).fileSize == asset.size else { throw UpdateProblem.rejected }
        let archive = try Data(contentsOf: file)
        try validate(archive, digest: digest)
        try Task.checkCancellation()
        let fm = FileManager.default
        let stage = try fm.url(for: .itemReplacementDirectory, in: .userDomainMask,
                               appropriateFor: Bundle.main.bundleURL, create: true)
        do {
            let app = try unpack(archive, into: stage.appendingPathComponent("update"))
            let next = String(tag.dropFirst())
            try verify(app, version: next)
            try Task.checkCancellation()
            return (app, next)
        } catch {
            try? fm.removeItem(at: stage)
            throw error
        }
    }

    static func validate(_ data: Data, digest: String) throws {
        let computed = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        guard "sha256:" + computed == digest else { throw UpdateProblem.rejected }
    }

    // Another process or a manual install may have replaced the app since launch.
    static func unchanged(_ app: URL) -> Bool {
        guard let data = try? Data(contentsOf: app.appendingPathComponent("Contents/Info.plist")),
              let info = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
              let id = Bundle.main.bundleIdentifier, info["CFBundleIdentifier"] as? String == id,
              info["CFBundleShortVersionString"] as? String == version else { return false }
        return true
    }
}

@MainActor final class Updates: ObservableObject {
    static let shared = Updates()
    @Published private(set) var enabled: Bool
    @Published private(set) var busy = false
    @Published private var progress = ""
    @Published private var previousFailure = false
    var message: String {
        let notice = updateText("지난 설치에 실패해 기존 버전을 유지했어요.", "Previous installation failed. Your app was kept.")
        return previousFailure ? notice + " " + progress : progress
    }
    private let defaults: UserDefaults
    private var timer: Timer?
    private var task: Task<Void, Never>?
    private var pending: (URL, String)?

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        enabled = defaults.bool(forKey: "autoUpdate")
    }

    func setEnabled(_ value: Bool) {
        guard value != enabled else { return }
        enabled = value
        defaults.set(value, forKey: "autoUpdate")
        configure()
    }

    func configure() {
        timer?.invalidate()
        timer = nil
        guard enabled else {
            task?.cancel()
            task = nil
            busy = false
            discard()
            previousFailure = false
            progress = ""
            defaults.removeObject(forKey: "installFailed")
            return
        }
        check()
        timer = Timer.scheduledTimer(withTimeInterval: 86400, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.check() }
        }
    }

    func check() {
        guard enabled, !busy, pending == nil else { return }
        if defaults.bool(forKey: "installFailed") {
            defaults.removeObject(forKey: "installFailed")
            previousFailure = true
        }
        guard Release.canInstall else {
            progress = updateText("응용 프로그램 폴더로 옮긴 뒤 다시 실행하세요.", "Move the app to Applications and reopen it.")
            return
        }
        busy = true
        progress = updateText("새 버전을 확인하는 중…", "Checking for updates…")
        task = Task {
            defer { if !Task.isCancelled { busy = false; task = nil } }
            do {
                let next = try await Release.fetch()
                guard !Task.isCancelled && enabled else {
                    if let next { Self.clean(next.0) }
                    return
                }
                pending = next
                if let next {
                    progress = updateText("종료할 때 \(next.1) 버전을 설치해요.", "Version \(next.1) will install when you quit.")
                } else {
                    progress = updateText("새 업데이트가 없어요.", "No update available.")
                }
            } catch {
                if !Task.isCancelled {
                    progress = updateText("업데이트를 확인하거나 준비할 수 없어요.", "Unable to check or prepare the update.")
                }
            }
        }
    }

    private static func clean(_ app: URL) {
        try? FileManager.default.removeItem(at: app.deletingLastPathComponent().deletingLastPathComponent())
    }

    private func discard() {
        if let (app, _) = pending { Self.clean(app) }
        pending = nil
    }

    func installOnQuit() {
        timer?.invalidate()
        task?.cancel()
        defer { discard() }
        guard enabled, defaults.bool(forKey: "autoUpdate"), let (app, next) = pending else { return }
        do {
            let current = Bundle.main.bundleURL
            guard Release.canInstall, Release.unchanged(current) else { throw UpdateProblem.installLocation }
            try Release.verify(app, version: next, assess: false)
            guard renamex_np(current.path, app.path, UInt32(RENAME_SWAP)) == 0 else { throw UpdateProblem.installLocation }
        } catch {
            defaults.set(true, forKey: "installFailed")
        }
    }
}
