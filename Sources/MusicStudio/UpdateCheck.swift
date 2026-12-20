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
        let body: String?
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
    func open(check: Bool = true) {
        if check { Updates.shared.check() }
        if window == nil {
            let panel = NSPanel(contentViewController: NSHostingController(rootView: UpdatePanel()))
            panel.isReleasedWhenClosed = false
            panel.delegate = self
            panel.hidesOnDeactivate = false
            panel.styleMask = [.titled, .closable]
            panel.titlebarAppearsTransparent = true
            panel.titleVisibility = .hidden
            panel.title = updateText("업데이트 확인", "Check for Updates")
            panel.center()
            window = panel
        }
        window?.makeKeyAndOrderFront(nil)
    }

    func close() { window?.close() }
    func windowShouldClose(_ sender: NSWindow) -> Bool {
        guard Updates.shared.phase != .restarting else { return false }
        Updates.shared.remindLater()
        return true
    }
    func windowWillClose(_ notification: Notification) {
        window = nil
    }
}

func updateText(_ ko: String, _ en: String) -> String {
    Locale.preferredLanguages.first?.split(separator: "-").first == "ko" ? ko : en
}

struct ReleaseNote: Equatable {
    let text: String
    let heading: Bool
    let bullet: Bool

    // Display the release body as native text only. Never load remote images or embedded links.
    static func parse(_ body: String, korean: Bool) -> [Self] {
        var lines = body.prefix(32_768).split(whereSeparator: \.isNewline).map {
            $0.trimmingCharacters(in: .whitespaces)
        }
        // VoiceWeave publishes Korean and English sections under separate headings.
        if let first = lines.first, first.hasPrefix("## "), first.contains(where: { $0.isHangul }),
           let split = lines.indices.dropFirst().first(where: {
               lines[$0].hasPrefix("## ") && !lines[$0].contains(where: { $0.isHangul })
           }) {
            lines = korean ? Array(lines[..<split]) : Array(lines[split...])
        }
        return lines.compactMap { line in
            guard !line.isEmpty, line != "---" else { return nil }
            let heading = line.hasPrefix("#")
            let item = line.hasPrefix("- ") || line.hasPrefix("* ")
            let raw = heading ? String(line.drop(while: { $0 == "#" || $0 == " " })) :
                item ? String(line.dropFirst(2)) : line
            let plain = (try? AttributedString(markdown: raw, options: .init(interpretedSyntax: .inlineOnly)))
                .map { String($0.characters) } ?? raw
            // Markdown may leave paired markers around punctuation followed by a Korean particle.
            let text = plain.replacingOccurrences(of: #"\*\*([^*]+)\*\*"#, with: "$1", options: .regularExpression)
            return Self(text: text, heading: heading, bullet: item)
        }
    }
}

private extension Character {
    var isHangul: Bool { ("가"..."힣").contains(self) }
}

struct UpdatePanel: View {
    @ObservedObject var updater: Updates = .shared
    private var version: String { updater.installed.isEmpty ? "—" : updater.installed }
    private var offer: String? { updater.offer }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 14) {
                Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 60, height: 60)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 6) {
                    if let tag = offer {
                        Text(updateText("말결의 새 버전이 있습니다", "A new version of VoiceWeave is available"))
                            .font(.headline)
                        Text(updateText("현재 버전 \(version)  →  새 버전 \(tag.dropFirst())",
                                        "Installed \(version)  →  Available \(tag.dropFirst())"))
                    } else {
                        Text(updateText("말결 업데이트", "VoiceWeave Update")).font(.headline)
                        Text(updateText("설치된 버전  \(version)", "Installed version  \(version)"))
                    }
                }
            }
            if let tag = offer {
                ScrollView {
                    VStack(alignment: .leading, spacing: 9) {
                        if updater.notes.isEmpty {
                            Text(updateText("이 버전의 변경 내역은 릴리스 페이지에서 확인하세요.",
                                            "See the release page for details."))
                        }
                        ForEach(Array(updater.notes.enumerated()), id: \.offset) { _, line in
                            HStack(alignment: .firstTextBaseline, spacing: 7) {
                                if line.bullet { Text("•") }
                                Text(verbatim: line.text)
                                    .fontWeight(line.heading ? .semibold : .regular)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }
                        Link(updateText("릴리스 노트 보기 ↗", "View release notes ↗"),
                             destination: ReleaseStatus.releases.appendingPathComponent("tag").appendingPathComponent(tag))
                            .font(.callout)
                    }.frame(maxWidth: .infinity, alignment: .leading).padding(16).textSelection(.enabled)
                }
                .frame(height: 212)
                .background(.quaternary.opacity(0.25), in: RoundedRectangle(cornerRadius: 7))
                .overlay(RoundedRectangle(cornerRadius: 7).stroke(.separator))
            }
            status
            Toggle(updateText("앱 실행 시 새 버전 자동 다운로드 및 설치", "Automatically download and install updates at launch"),
                   isOn: Binding(get: { updater.enabled }, set: updater.setEnabled))
                .disabled(updater.busy)
            HStack(spacing: 10) {
                if offer != nil {
                    Button(updateText("이 버전 건너뛰기", "Skip This Version")) {
                        updater.skip()
                        UpdateWindow.shared.close()
                    }.help(updateText("이 버전의 알림과 자동 설치를 건너뜁니다.", "Skip reminders and automatic installation for this version."))
                    Spacer()
                    Button(updateText("나중에 알리기", "Remind Me Later")) {
                        updater.remindLater()
                        UpdateWindow.shared.close()
                    }.keyboardShortcut(.cancelAction)
                    Button { updater.installNow() } label: {
                        Text(updateText("업데이트 설치", "Install Update"))
                            .fontWeight(.medium).foregroundStyle(.white)
                            .padding(.horizontal, 14).frame(height: 25)
                            .background(Color(nsColor: .systemBlue), in: Capsule())
                    }.buttonStyle(.plain).keyboardShortcut(.defaultAction).disabled(!updater.canUpdate)
                } else {
                    Spacer()
                    Button(updateText("닫기", "Close")) { UpdateWindow.shared.close() }.keyboardShortcut(.cancelAction)
                    Button(updateText("다시 확인", "Check Again")) { updater.check() }
                        .keyboardShortcut(.defaultAction).disabled(updater.busy)
                }
            }.buttonBorderShape(.capsule).disabled(updater.phase == .restarting)
        }
        .controlSize(.regular).padding(.horizontal, 22).padding(.bottom, 22).padding(.top, 12)
        .frame(width: 556)
        .background(Color(nsColor: .windowBackgroundColor))
    }

    @ViewBuilder private var status: some View {
        if updater.busy {
            HStack {
                ProgressView().controlSize(.small)
                Text(updater.phase == .checking
                     ? updateText("새 버전 확인 중…", "Checking for updates…")
                     : updater.phase == .downloading
                     ? updateText("업데이트 다운로드 및 검증 중…", "Downloading and verifying the update…")
                     : updateText("설치 후 다시 여는 중…", "Installing and reopening…"))
            }
        } else if !updater.message.isEmpty {
            HStack {
                Text(updater.message).fixedSize(horizontal: false, vertical: true)
                if case .newer(let tag, true) = updater.result, let url = ReleaseStatus.disk(tag) {
                    Link(updateText("DMG 다운로드", "Download DMG"), destination: url).fixedSize()
                }
            }.font(.callout)
        } else if updater.result == .current {
            Label(updateText("최신 버전입니다.", "You’re up to date."), systemImage: "checkmark.circle")
        } else if updater.result == .unavailable {
            Text(updateText("업데이트를 확인하지 못했어요. 잠시 후 다시 시도하세요.",
                            "Couldn’t check for updates. Try again later."))
        } else if offer != nil {
            Text(updateText("설치가 끝나면 말결이 다시 열립니다.", "VoiceWeave will reopen after installation."))
                .font(.callout).foregroundStyle(.secondary)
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
    struct Package: Sendable {
        let url: URL
        let version: String
        let size: Int
        let digest: String

        init?(_ data: Data, tag: String) {
            guard let feed = try? JSONDecoder().decode(ReleaseStatus.Feed.self, from: data),
                  feed.tag_name == tag, !feed.draft, !feed.prerelease,
                  let zip = ReleaseStatus.archive(tag),
                  let asset = feed.assets?.first(where: { $0.name == zip.lastPathComponent }),
                  asset.state == "uploaded", asset.browser_download_url == zip.absoluteString,
                  (1...160_000_000).contains(asset.size), let hash = asset.digest,
                  hash.hasPrefix("sha256:"), hash.utf8.count == 71,
                  hash.dropFirst(7).allSatisfy({ $0.isHexDigit }) else { return nil }
            url = zip
            version = String(tag.dropFirst())
            size = asset.size
            digest = hash
        }
    }

    static func download(_ package: Package) async throws -> URL {
        try Task.checkCancellation()
        let config = URLSessionConfiguration.ephemeral
        config.httpCookieStorage = nil
        config.urlCredentialStorage = nil
        config.urlCache = nil
        config.timeoutIntervalForResource = 240
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel() }
        let (file, response) = try await session.download(from: package.url)
        defer { try? FileManager.default.removeItem(at: file) }
        guard (response as? HTTPURLResponse)?.statusCode == 200, response.url?.scheme == "https",
              try file.resourceValues(forKeys: [.fileSizeKey]).fileSize == package.size else { throw UpdateProblem.rejected }
        let archive = try Data(contentsOf: file)
        try validate(archive, digest: package.digest)
        try Task.checkCancellation()
        let fm = FileManager.default
        let stage = try fm.url(for: .itemReplacementDirectory, in: .userDomainMask,
                               appropriateFor: Bundle.main.bundleURL, create: true)
        do {
            let app = try unpack(archive, into: stage.appendingPathComponent("update"))
            try verify(app, version: package.version)
            try Task.checkCancellation()
            return app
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

extension Release {
    static func install(_ app: URL, version: String, restart: Bool) throws {
        let current = Bundle.main.bundleURL
        guard canInstall, unchanged(current) else { throw UpdateProblem.installLocation }
        try verify(app, version: version, assess: false)
        try exchange(current, with: app, restart: restart)
    }

    // Keep the old bundle in staging until the relaunch process has been started.
    static func exchange(_ current: URL, with staged: URL, restart: Bool,
                         relaunch: (URL) throws -> Void = launchAfterExit) throws {
        func swap() throws {
            guard renamex_np(current.path, staged.path, UInt32(RENAME_SWAP)) == 0
            else { throw UpdateProblem.installLocation }
        }
        try swap()
        if restart {
            do { try relaunch(current) }
            catch {
                try swap()
                throw error
            }
        }
    }

    // The fixed script receives the PID and local bundle path as separate arguments.
    // Wait for this process to exit so Launch Services won't activate the old instance.
    static func launchAfterExit(_ app: URL) throws {
        let helper = Process()
        helper.executableURL = URL(fileURLWithPath: "/bin/sh")
        helper.environment = ["PATH": "/usr/bin:/bin"]
        helper.arguments = ["-c", """
            i=0
            while [ "$i" -lt 300 ]; do
                i=$((i + 1))
                if ! kill -0 "$1" 2>/dev/null; then exec /usr/bin/open -n "$2"; fi
                /bin/sleep 0.1
            done
            """, "VoiceWeave", String(getpid()), app.path]
        helper.standardInput = FileHandle.nullDevice
        helper.standardOutput = FileHandle.nullDevice
        helper.standardError = FileHandle.nullDevice
        try helper.run()
    }
}

@MainActor final class Updates: ObservableObject {
    static let shared = Updates()
    enum Phase { case idle, checking, downloading, ready, restarting }
    @Published private(set) var enabled: Bool
    @Published private(set) var result: ReleaseStatus?
    @Published private(set) var phase = Phase.idle
    @Published private(set) var notes: [ReleaseNote] = []
    @Published private(set) var message = ""
    var busy: Bool { phase == .checking || phase == .downloading || phase == .restarting }
    var ready: Bool { phase == .ready }
    var canUpdate: Bool { !busy && package != nil && locationOK() }
    var mayRestart: (_ automatic: Bool) -> Bool = { _ in false }
    var present: () -> Void = { UpdateWindow.shared.open(check: false) }
    var terminate: () -> Void = {
        // terminateLater needs the main actor for recovery cleanup. Leave the download
        // task before AppKit enters its synchronous termination event loop.
        NSApp.perform(#selector(NSApplication.terminate(_:)), with: nil, afterDelay: 0)
    }

    let installed: String
    private let defaults: UserDefaults
    private let locationOK: () -> Bool
    private let response: @Sendable () async throws -> Data
    private let download: @Sendable (Release.Package) async throws -> URL
    private let install: (URL, String, Bool) throws -> Void
    private var task: Task<Void, Never>?
    private var package: Release.Package?
    private var staged: URL?
    private(set) var automaticInstall = false
    private var backgroundCheck = false
    private var deferredTag: String?
    var offer: String? {
        guard case .newer(let tag, _) = result else { return nil }
        return tag
    }

    init(defaults: UserDefaults = .standard, installed: String = Release.version,
         locationOK: @escaping () -> Bool = { Release.canInstall },
         response: @escaping @Sendable () async throws -> Data = ReleaseStatus.response,
         download: @escaping @Sendable (Release.Package) async throws -> URL = Release.download,
         install: @escaping (URL, String, Bool) throws -> Void = Release.install) {
        self.defaults = defaults
        self.installed = installed
        self.locationOK = locationOK
        self.response = response
        self.download = download
        self.install = install
        enabled = defaults.bool(forKey: "autoUpdate")
    }

    func setEnabled(_ value: Bool) {
        guard value != enabled, phase != .restarting else { return }
        enabled = value
        defaults.set(value, forKey: "autoUpdate")
        // The checkbox applies to future launches. Never act on the open offer until the user chooses.
        if !value && automaticInstall { cancel() }
    }

    func configure() { check(background: true) }

    func check(background: Bool = false) {
        if !background { backgroundCheck = false }
        guard !busy, !ready else { return }
        backgroundCheck = background
        phase = .checking
        message = ""
        package = nil
        result = nil
        notes = []
        task = Task {
            do {
                let data = try await response()
                try Task.checkCancellation()
                let status = ReleaseStatus.parse(data, installed: installed)
                phase = .idle
                task = nil
                guard case .newer(let tag, _) = status else { result = status; return }
                if backgroundCheck && (tag == defaults.string(forKey: "skippedUpdate") || tag == deferredTag) {
                    return
                }
                let shouldAsk = defaults.string(forKey: "remindUpdate") == tag
                let failed = defaults.bool(forKey: "installFailed")
                defaults.removeObject(forKey: "installFailed")
                let feed = try JSONDecoder().decode(ReleaseStatus.Feed.self, from: data)
                notes = ReleaseNote.parse(feed.body ?? "", korean: updateText("ko", "en") == "ko")
                if !locationOK() {
                    message = updateText("응용 프로그램 폴더로 옮긴 뒤 다시 실행하세요.",
                                         "Move the app to Applications and reopen it.")
                } else if let archive = Release.Package(data, tag: tag) {
                    package = archive
                    if failed {
                        message = updateText("이전 설치에 실패했어요. 다시 시도해 주세요.",
                                             "The previous installation failed. Please try again.")
                    }
                } else {
                    message = updateText("검증할 수 있는 설치 파일이 없어요.", "No verifiable update archive is available.")
                }
                result = status
                guard backgroundCheck else { return }
                if enabled, !shouldAsk, !failed, let package {
                    prepare(package, automatic: true)
                } else {
                    present()
                }
            } catch {
                guard !Task.isCancelled else { return }
                result = .unavailable
                phase = .idle
                task = nil
            }
        }
    }

    func skip() {
        guard let offer, phase != .restarting else { return }
        defaults.set(offer, forKey: "skippedUpdate")
        defaults.removeObject(forKey: "remindUpdate")
        cancel()
    }

    func remindLater() {
        guard phase != .restarting else { return }
        if let offer {
            deferredTag = offer
            defaults.set(offer, forKey: "remindUpdate")
            defaults.removeObject(forKey: "skippedUpdate")
        }
        cancel()
    }

    func installNow() {
        guard canUpdate, let package else { return }
        if ready { restart(automatic: false) }
        else { prepare(package, automatic: false) }
    }

    private func prepare(_ package: Release.Package, automatic: Bool) {
        automaticInstall = automatic
        phase = .downloading
        message = ""
        task = Task {
            do {
                let app = try await download(package)
                guard !Task.isCancelled else { Self.clean(app); return }
                staged = app
                phase = .ready
                task = nil
                restart(automatic: automatic)
            } catch {
                guard !Task.isCancelled else { return }
                task = nil
                phase = .idle
                message = updateText("다운로드 또는 검증에 실패했어요. 기존 앱은 그대로입니다.",
                                     "Download or verification failed. Your app is unchanged.")
                if automatic { present() }
            }
        }
    }

    private func restart(automatic: Bool) {
        guard ready, staged != nil, !automatic || enabled else { return }
        guard mayRestart(automatic) else {
            message = automatic
                ? updateText("작업을 마치고 종료하면 설치합니다. 지금 설치하려면 변경 사항을 먼저 저장하세요.",
                             "The update will install on quit. Save any changes before installing now.")
                : updateText("재생이나 작업을 마치고 저장한 뒤 다시 시도하세요.",
                             "Finish playback or other work and save your changes before retrying.")
            return
        }
        message = ""
        automaticInstall = automatic
        phase = .restarting
        terminate()
    }

    func restartCancelled() {
        guard phase == .restarting else { return }
        phase = .ready
        message = updateText("재시작을 보류했습니다. 작업을 저장한 뒤 다시 시도하세요.",
                             "Restart postponed. Save your work and try again.")
    }

    private static func clean(_ app: URL) {
        let directory = app.deletingLastPathComponent()
        guard app.lastPathComponent == ReleaseStatus.product + ".app", directory.lastPathComponent == "update" else { return }
        try? FileManager.default.removeItem(at: app)
        // Remove only empty staging directories, never unrelated sibling files.
        _ = rmdir(directory.path)
        _ = rmdir(directory.deletingLastPathComponent().path)
    }

    func cancel() {
        guard phase != .restarting else { return }
        task?.cancel()
        task = nil
        if let staged { Self.clean(staged) }
        staged = nil
        automaticInstall = false
        phase = .idle
        message = ""
    }

    // Called only after the editor accepts termination and recovery cleanup succeeds.
    func finishQuit() -> Bool {
        let restart = phase == .restarting
        guard let staged, let package, restart || (automaticInstall && enabled && defaults.bool(forKey: "autoUpdate")) else {
            cancel()
            return !restart
        }
        defer {
            Self.clean(staged)
            self.staged = nil
        }
        do {
            try install(staged, package.version, restart)
            defaults.removeObject(forKey: "installFailed")
            defaults.removeObject(forKey: "skippedUpdate")
            defaults.removeObject(forKey: "remindUpdate")
            return true
        } catch {
            phase = .idle
            if restart {
                message = updateText("업데이트를 설치하지 못했어요. 앱의 위치와 쓰기 권한을 확인하세요.",
                                     "Couldn’t install the update. Check the app location and write permissions.")
                if automaticInstall { present() }
                return false
            }
            defaults.set(true, forKey: "installFailed")
            return true
        }
    }
}
