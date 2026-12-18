import Foundation
import LyricSplice
import Testing

@testable import MusicStudio

private func temp() -> URL {
  FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
}

@Test func recoveryIsolation() async throws {
  let root = temp()
  let id = UUID()
  defer { try? FileManager.default.removeItem(at: root) }
  var p = try project(at: root)
  let location = root.appendingPathComponent("snapshots")
  let store = RecoveryStore(root: location)
  try await store.write(p, id: id)
  let other = RecoveryStore(root: location)
  await #expect(throws: AudioError.changed) { try await other.list() }
  let folder = await store.folder(id)
  p.work.title = "after"
  try await store.hide(id)
  #expect(try await store.list().isEmpty)
  try await store.write(p, id: id)
  let recovered = try await store.read(id)
  #expect(recovered.work == p.work)
  let manifest = folder.appendingPathComponent("project.json")
  let snapshot = try Data(contentsOf: manifest)
  let v = folder.appendingPathComponent("voice.wav")
  try FileManager.default.removeItem(at: v)
  do {
    try await store.write(p, id: id)
    Issue.record("missing audio accepted")
  } catch {}
  try p.session.backing!.sourceData.write(to: v)
  await #expect(throws: AudioError.changed) { try await store.write(p, id: id) }
  #expect(try Data(contentsOf: manifest) == snapshot)
  try await store.retire(id)
  #expect(try await store.list().isEmpty)
  await #expect(throws: AudioError.changed) { try await store.write(p, id: id) }
}

@Test @MainActor func restoreAndClose() async throws {
  let root = temp()
  defer { try? FileManager.default.removeItem(at: root) }
  let file = root.appendingPathComponent("initial.lyricstudio")
  let p = try project(at: root)
  try p.save(to: file)
  let location = root.appendingPathComponent("autosaves")
  let vm = Studio()
  vm.enableRecovery(at: location)
  vm.load(p, saved: file)
  vm.work.title = "first"
  vm.work.title = "latest"
  vm.work.lines = [Line(text: "시험", start: 0, end: 29000)]
  vm.setTranscript("시 험", source: "직접 입력", for: vm.work.lines[0].id)
  await vm.writer?.value
  let store = try #require(vm.recovery)
  let first = try await store.read(vm.recoveryID)
  #expect(first.work == vm.work && first.work.title == "latest")
  #expect(try Project.open(file).work == p.work)
  vm.work.title = "pending"
  try await vm.prepareToClose()
  #expect(try await store.list().isEmpty)
  vm.refresh?.cancel()
}

@Test func storageFailures() throws {
  let root = temp()
  defer { try? FileManager.default.removeItem(at: root) }
  let p = try project(at: root)
  let url = root.appendingPathComponent("new.lyricstudio")
  #expect(throws: CocoaError.self) { try p.save(to: url, available: 1) }
  #expect(!FileManager.default.fileExists(atPath: url.path))
  try p.save(to: url)
  var changed = p
  changed.work.trim = 3
  #expect(throws: AudioError.changed) {
    try changed.save(to: root.appendingPathComponent("invalid.lyricstudio"))
  }
  #expect(try Project.open(url).work == p.work)
  #expect(throws: CocoaError.self) { try DiskSpace.check(url, needed: 9_999, available: 0) }
}

@Test func changesAndReference() throws {
  let root = temp()
  defer { try? FileManager.default.removeItem(at: root) }
  var p = try project(at: root)
  let s = p.session
  let timeline = 0..<s.frames
  let effects = [
    Edit(.vocal, 12000, 20000, db: 1), Edit(.backing, 28000, 63000, db: -4),
    Edit(.band, 68000, 86000),
  ]
  p.work.applied = effects.map { Group(label: "change", effects: [$0]) }
  let file = root.appendingPathComponent("version.lyricstudio")
  try p.save(to: file)
  let other = try Project.open(file)
  for (q, name) in [(p, "a"), (other, "b")] {
    try q.session.export(
      timeline, edits: q.work.edits, to: root.appendingPathComponent(name + ".wav"))
  }
  let rendered = try Wave(url: root.appendingPathComponent("a.wav"))
  #expect(try rendered.sourceData == Wave(url: root.appendingPathComponent("b.wav")).sourceData)
  let preview = try Preview.make(s, range: timeline, work: p.work, candidate: [], mode: .mix)
  let pcm = try rendered.read(timeline)[0]
  let gain = pow(10, preview.monitorDB / 20)
  let body = 240..<(s.frames - 240)
  #expect(zip(pcm[body], preview.a[0][body]).allSatisfy { abs($0 * gain - Double($1)) < 1.1e-7 })
  #expect(preview.a[0].first == 0 && preview.b[0].last == 0)
  #expect(pcm.last != 0)
  let original = try Preview.original(s, master: rendered, range: timeline)
  #expect(original.a != original.b)
  let check = try ListeningLevel.evaluate(
    s, work: p.work, base: [], proposal: [Edit(.vocal, 21000, 84000, db: -5)], whole: false)
  #expect((check.difference ?? 0) < -0.3)
}

@Test(.enabled(if: ProcessInfo.processInfo.environment["STUDIO_V1_FIXTURE"] != nil))
func priorProject() throws {
  let root = temp()
  defer { try? FileManager.default.removeItem(at: root) }
  try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
  let path = try #require(ProcessInfo.processInfo.environment["STUDIO_V1_FIXTURE"])
  let p = try Project.open(URL(fileURLWithPath: path))
  let target = root.appendingPathComponent("reopened.lyricstudio")
  try p.save(to: target)
  let q = try Project.open(target)
  #expect(q.work == p.work)
  let range =
    max(0, p.work.start - p.session.rate)..<min(p.session.frames, p.work.end + p.session.rate)
  let x = try p.session.render(range, edits: p.work.edits)
  #expect(try x == q.session.render(range, edits: q.work.edits))
}
