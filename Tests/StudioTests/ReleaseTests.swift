import Foundation
import Testing

@testable import MusicStudio

struct ReleaseTests {
    private static func requireUpdate(_ value: Bool) throws {
        guard value else { throw UpdateProblem.rejected }
    }
    @Test static func verifyUpdate() throws {
        let disk = "https://github.com/kyuob/VoiceWeave/releases/download/v1.10.1/VoiceWeave-1.10.1-arm64.dmg"
        func response(_ tag: String, state: String = "uploaded", draft: Bool = false,
                      preview: Bool = false, url: String? = nil) throws -> ReleaseStatus {
            let asset: [String: Any] = ["name": ReleaseStatus.product + "-1.10.1-arm64.dmg",
                                       "state": state, "size": 100, "browser_download_url": url ?? disk]
            let json = try JSONSerialization.data(withJSONObject: [
                "tag_name": tag, "draft": draft, "prerelease": preview, "assets": [asset]
            ])
            return ReleaseStatus.parse(json, installed: "1.9.12")
        }
        try requireUpdate(ReleaseStatus.disk("v1.10.1")?.absoluteString == disk)
        try requireUpdate(ReleaseStatus.archive("v1.10.1")?.absoluteString == String(disk.dropLast(3)) + "zip")
        try requireUpdate(try response("v1.10.1") == .newer("v1.10.1", hasDisk: true))
        try requireUpdate(try response("v1.10.1", url: "https://example.invalid/") == .newer("v1.10.1"))
        try requireUpdate(try response("v1.10.1", state: "open") == .newer("v1.10.1"))
        try requireUpdate(try response("v1.10.1", preview: true) == .unavailable)
        try requireUpdate(try response("v1.10.1", draft: true) == .unavailable)
        try requireUpdate(try response("v1.9.12") == .current)
        try requireUpdate(try response("v1.8.99") == .current)
        for tag in ["v01.10.1", "v1.10.1\n", "v1.10.1-beta", "v1.2", "v1.2.3/other", "10.0.0", "v9999999.1.1"] {
            try requireUpdate(try response(tag) == .unavailable)
        }
        try requireUpdate(ReleaseStatus.parse(Data(), installed: "1.0.0") == .unavailable)
        let bytes = Data("abc".utf8)
        try Release.validate(bytes, digest: "sha256:ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
        try requireUpdate((try? Release.validate(bytes, digest: "sha256:wrong")) == nil)
        print("PASS update metadata, stable versions, official DMG, ZIP URL and digest")
    }
}

private func updateFeed(tag: String = "v1.2.0", digest: String = "sha256:" + String(repeating: "a", count: 64)) throws -> Data {
    let zip = try #require(ReleaseStatus.archive(tag))
    let asset: [String: Any] = ["name": zip.lastPathComponent, "state": "uploaded", "size": 42,
                                "browser_download_url": zip.absoluteString, "digest": digest]
    return try JSONSerialization.data(withJSONObject: [
        "tag_name": tag, "draft": false, "prerelease": false, "assets": [asset],
        "body": "## 새 기능\n- **다시 열기**\n## Changes\n- **Restart**"
    ])
}

@MainActor private final class UpdateFixture {
    let suite = "VoiceWeave.UpdateTests." + UUID().uuidString
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    var app: URL { root.appendingPathComponent("staging/update/VoiceWeave.app", isDirectory: true) }
    var prompts = 0
    var requests = 0
    var installs: [Bool] = []
    var idle = true

    func make(location: Bool = true, fail: Bool = false, tag: String = "v1.2.0") throws -> Updates {
        let defaults = try #require(UserDefaults(suiteName: suite))
        let path = app
        let updater = Updates(defaults: defaults, installed: "1.0.0", locationOK: { location },
                              response: { try updateFeed(tag: tag) }, download: { package in
            #expect(package.version == "1.2.0")
            try FileManager.default.createDirectory(at: path, withIntermediateDirectories: true)
            return path
        }, install: { [unowned self] url, version, restart in
            #expect(url == self.app && version == "1.2.0")
            if fail { throw UpdateProblem.installLocation }
            self.installs.append(restart)
        })
        updater.mayRestart = { [unowned self] _ in self.idle }
        updater.present = { [unowned self] in self.prompts += 1 }
        updater.terminate = { [unowned self] in self.requests += 1 }
        return updater
    }

    func wait(_ updater: Updates) async throws {
        let deadline = ContinuousClock.now.advanced(by: .seconds(4))
        while updater.phase == .checking || updater.phase == .downloading {
            guard ContinuousClock.now < deadline else { throw UpdateProblem.rejected }
            try await Task.sleep(for: .milliseconds(5))
        }
    }

    func clean(_ updater: Updates) {
        updater.cancel()
        UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite)
        try? FileManager.default.removeItem(at: root)
    }
}

@MainActor @Test func manualUpdateInstallsOnlyAfterAcceptedQuit() async throws {
    let f = UpdateFixture()
    let updater = try f.make()
    defer { f.clean(updater) }
    updater.check()
    try await f.wait(updater)
    #expect(updater.canUpdate && !updater.enabled && !FileManager.default.fileExists(atPath: f.app.path))
    updater.installNow()
    updater.installNow()
    try await f.wait(updater)
    #expect(f.requests == 1 && f.installs.isEmpty && updater.phase == .restarting)
    updater.restartCancelled()
    #expect(updater.ready && f.installs.isEmpty)
    updater.installNow()
    #expect(f.requests == 2 && updater.finishQuit())
    #expect(f.installs == [true] && !FileManager.default.fileExists(atPath: f.app.path))
}

@MainActor @Test func launchWithAutomaticUpdatesRestartsWithoutPrompt() async throws {
    let f = UpdateFixture()
    let updater = try f.make()
    defer { f.clean(updater) }
    updater.setEnabled(true)
    updater.configure()
    try await f.wait(updater)
    #expect(updater.phase == .restarting && f.prompts == 0 && f.requests == 1)
    #expect(updater.finishQuit())
    #expect(f.installs == [true])
}

@MainActor @Test func skipSuppressesOnlyTheOfferedVersionAndManualCheckStillWorks() async throws {
    let f = UpdateFixture()
    let updater = try f.make()
    defer { f.clean(updater) }
    updater.configure()
    try await f.wait(updater)
    #expect(f.prompts == 1 && !updater.notes.isEmpty)
    updater.skip()
    let reopened = try f.make()
    reopened.configure()
    try await f.wait(reopened)
    #expect(f.prompts == 1 && f.requests == 0)
    reopened.check()
    try await f.wait(reopened)
    #expect(reopened.canUpdate)
    let next = try f.make(tag: "v1.3.0")
    next.configure()
    try await f.wait(next)
    #expect(f.prompts == 2 && next.canUpdate && f.requests == 0)
}

@MainActor @Test func remindWaitsUntilNextLaunchEvenIfAutomaticWasJustEnabled() async throws {
    let f = UpdateFixture()
    let updater = try f.make()
    defer { f.clean(updater) }
    updater.configure()
    try await f.wait(updater)
    updater.setEnabled(true)
    updater.remindLater()
    updater.configure()
    try await f.wait(updater)
    #expect(f.prompts == 1 && f.requests == 0 && updater.finishQuit())
    let reopened = try f.make()
    reopened.configure()
    try await f.wait(reopened)
    #expect(reopened.enabled && f.prompts == 2 && f.requests == 0 && f.installs.isEmpty)
    reopened.installNow()
    try await f.wait(reopened)
    #expect(reopened.finishQuit())
    #expect(f.installs == [true])
}

@MainActor @Test func deferredAutomaticDownloadNeverInstallsOnQuit() async throws {
    let f = UpdateFixture()
    f.idle = false
    let updater = try f.make()
    defer { f.clean(updater) }
    updater.setEnabled(true)
    updater.configure()
    try await f.wait(updater)
    #expect(updater.ready && FileManager.default.fileExists(atPath: f.app.path))
    updater.remindLater()
    #expect(!updater.ready && !FileManager.default.fileExists(atPath: f.app.path))
    #expect(updater.finishQuit() && f.requests == 0 && f.installs.isEmpty)
}

@Test func localizedReleaseNotesRemainPlainText() {
    let body = "## 새 기능\n- **다시 열기**\n## Changes\n- [Restart](https://example.invalid/)"
    let notes = ReleaseNote.parse(body, korean: true)
    #expect(notes.map(\.text) == ["새 기능", "다시 열기"])
    #expect(notes.first?.heading == true && notes.last?.bullet == true)
    #expect(ReleaseNote.parse(body, korean: false).map(\.text) == ["Changes", "Restart"])
    #expect(ReleaseNote.parse("", korean: false).isEmpty)
    #expect(ReleaseNote.parse("**업데이트 확인…**을 선택하세요.", korean: true).first?.text == "업데이트 확인…을 선택하세요.")
}

@MainActor @Test func ordinaryQuitInstallsInBackgroundWithoutRelaunch() async throws {
    let f = UpdateFixture()
    f.idle = false
    let updater = try f.make()
    defer { f.clean(updater) }
    updater.setEnabled(true)
    updater.configure()
    try await f.wait(updater)
    #expect(updater.ready && f.requests == 0)
    updater.installNow()
    #expect(f.requests == 0 && !updater.message.isEmpty)
    #expect(updater.finishQuit())
    #expect(f.installs == [false])
}

@MainActor @Test func failedManualInstallKeepsEditorOpen() async throws {
    let f = UpdateFixture()
    let updater = try f.make(fail: true)
    defer { f.clean(updater) }
    updater.check()
    try await f.wait(updater)
    updater.installNow()
    try await f.wait(updater)
    #expect(!updater.finishQuit())
    #expect(!updater.busy && !updater.ready && !updater.message.isEmpty && f.installs.isEmpty)
}

@MainActor @Test func readOnlyLocationAndBadDigestCannotStartInstall() async throws {
    let f = UpdateFixture()
    let updater = try f.make(location: false)
    defer { f.clean(updater) }
    updater.check()
    try await f.wait(updater)
    updater.installNow()
    #expect(!updater.canUpdate && !updater.busy && f.requests == 0)
    #expect(Release.Package(try updateFeed(digest: "sha256:no"), tag: "v1.2.0") == nil)
    #expect(Release.Package(try updateFeed(), tag: "v2.0.0") == nil)
}

@MainActor @Test func restartRespectsEditorWork() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let editor = Studio()
    defer { editor.refresh?.cancel() }
    #expect(editor.canRestartForUpdate(automatic: true))
    editor.busy = "저장 중"
    #expect(!editor.canRestartForUpdate(automatic: false))
    editor.busy = ""
    editor.load(try project(at: root), saved: root)
    #expect(!editor.canRestartForUpdate(automatic: true) && editor.canRestartForUpdate(automatic: false))
    editor.playhead = 3
    #expect(!editor.canRestartForUpdate(automatic: false))
    editor.playhead = nil
    editor.work.title += " 편집"
    #expect(!editor.canRestartForUpdate(automatic: false))
}

@Test func failedRelaunchRestoresPreviousBundle() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let old = root.appendingPathComponent("current.app")
    let new = root.appendingPathComponent("next.app")
    try FileManager.default.createDirectory(at: old, withIntermediateDirectories: true)
    try FileManager.default.createDirectory(at: new, withIntermediateDirectories: true)
    try Data("prior".utf8).write(to: old.appendingPathComponent("version"))
    try Data("next".utf8).write(to: new.appendingPathComponent("version"))
    #expect(throws: UpdateProblem.self) {
        try Release.exchange(old, with: new, restart: true) { app in
            #expect(try Data(contentsOf: app.appendingPathComponent("version")) == Data("next".utf8))
            throw UpdateProblem.installLocation
        }
    }
    #expect(try Data(contentsOf: old.appendingPathComponent("version")) == Data("prior".utf8))
}

@MainActor @Test func automaticInstallHonorsVersionSkipAndManualCheck() async throws {
    let f = UpdateFixture()
    let source = try f.make()
    defer { f.clean(source) }
    source.check()
    try await f.wait(source)
    source.setEnabled(true)
    source.skip()
    let startup = try f.make()
    startup.configure()
    try await f.wait(startup)
    #expect(startup.enabled && f.requests == 0 && f.prompts == 0)
    startup.check()
    try await f.wait(startup)
    #expect(startup.canUpdate && !startup.ready && f.requests == 0)
    startup.installNow()
    try await f.wait(startup)
    #expect(startup.finishQuit() && f.installs == [true])
}

@MainActor @Test func disabledAutoUpdateDiscardsStagedVersion() async throws {
    let f = UpdateFixture()
    f.idle = false
    let updater = try f.make()
    defer { f.clean(updater) }
    updater.setEnabled(true)
    updater.configure()
    try await f.wait(updater)
    #expect(updater.ready)
    updater.setEnabled(false)
    #expect(!updater.ready && !FileManager.default.fileExists(atPath: f.app.path))
    #expect(updater.finishQuit() && f.installs.isEmpty)
}
