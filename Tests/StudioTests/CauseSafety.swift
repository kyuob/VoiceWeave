import Foundation
import LyricSplice
import Testing

@testable import MusicStudio

@Test func sameAudioControlAndRoleChange() async throws {
  let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  defer { try? FileManager.default.removeItem(at: root) }
  let p = try project(at: root)
  let paired = try Session(voice: #require(p.session.backing), backing: p.session.voice)
  let solo = try Session(voice: p.session.voice)
  let words = "오늘도 안 왔어"
  var row = Line(text: words, start: 0, end: 96000)
  actor Reads {
    private var calls = 0
    func unchanged() -> String {
      calls += 1
      return calls == 1 ? "오늘도 왔어" : "오늘도 안 왔어"
    }
  }
  let attempts = Reads()
  var r = try await CauseAnalysis.scan(paired, row: row, layout: .pair) {
    _, _, channel, edits, alt in
    if channel == .voice || !edits.isEmpty { return words }
    if alt { return "오늘도 왔어" }
    return await attempts.unchanged()
  }
  #expect(r.probe != nil && r.passes.control == words && r.passes.quieter == words)
  #expect(r.diagnosis(words).cause == .uncertain)
  r.notes.voice = .clear
  row.cause = r
  let switched = try await CauseAnalysis.scan(solo, row: row, layout: .master) { _, _, _, _, alt in
    if alt { throw CocoaError(.fileReadNoPermission) }
    return words
  }
  #expect(switched.notes.voice == .unchecked && switched.issues["alternate"] == .denied)
  #expect(!r.isValid(layout: .master, range: 0..<96000, rate: 48000))
}

@Test @MainActor func validPreviewRemainsTemporary() async throws {
  let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  defer { try? FileManager.default.removeItem(at: root) }
  let source = try project(at: root)
  let s = try Session(voice: #require(source.session.backing), backing: source.session.voice)
  var p = Project(session: s, work: source.work)
  var row = Line(text: "오늘도 안 왔어", start: 0, end: 96000)
  row.cause = try await CauseAnalysis.scan(s, row: row, layout: .pair) { _, _, channel, edits, _ in
    channel == .voice || !edits.isEmpty ? "오늘도 안 왔어" : "오늘도 왔어"
  }
  p.work.lines = [row]
  let vm = Studio()
  vm.load(p, saved: root)
  defer {
    vm.stop()
    vm.refresh?.cancel()
    vm.writer?.cancel()
  }
  #expect(row.cause?.diagnosis(row.text).reason == .backingProbe)
  vm.previewCheck(row)
  vm.stop()
  #expect(vm.work.edits.isEmpty && vm.method == .backing && vm.amount == -2)
  #expect((vm.work.start..<vm.work.end) == row.cause?.probe)
  vm.work.applied = [
    Group(label: "기존", effects: [Edit(.backing, vm.work.start, vm.work.end, db: -1)])
  ]
  vm.previewCheck(row)
  #expect(vm.notice.contains("겹칩니다") && vm.work.edits.count == 1)
  vm.selected = nil
  vm.previewCheck(row)
  #expect(vm.notice.contains("선택한 줄"))
}
