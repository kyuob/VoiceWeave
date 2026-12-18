import Foundation
import LyricSplice
import Testing

@testable import MusicStudio

private let lyric = "아직 안 나와"
private let missing = "아직 나와"
private func trackingProject(_ root: URL) throws -> Project {
  var p = try project(at: root)
  p = Project(
    session: try Session(voice: #require(p.session.backing), backing: p.session.voice), work: p.work
  )
  p.work.lines = [Line(text: lyric, start: 0, end: 96000)]
  return p
}

@Test func maskingTrialPreservesSource() async throws {
  let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  defer { try? FileManager.default.removeItem(at: root) }
  var p = try trackingProject(root)
  let before = try p.session.render(0..<96000, edits: [])
  let result = try await CauseAnalysis.scan(p.session, row: p.work.lines[0], layout: .pair) {
    s, r, track, edits, alt in
    #expect(r == 0..<96000)
    if let e = edits.first {
      #expect(!alt && e.method == .backing && e.db == -2 && track == .mix && edits.count == 1)
      let after = try s.render(r, edits: edits)
      #expect(after != before && after[0].prefix(e.start) == before[0].prefix(e.start))
      return lyric
    }
    return track == .voice ? lyric : missing
  }
  #expect(result.diagnosis(lyric).cause == .masking)
  #expect(!result.partial && result.passes.control == missing)
  #expect(try p.session.render(0..<96000, edits: []) == before)
  p.work.lines[0].cause = result
  #expect(p.work.edits.isEmpty)
  let file = root.appendingPathComponent("test.lyricstudio")
  try p.save(to: file)
  let saved = try Project.open(file)
  #expect(saved.work == p.work && saved.work.lines[0].cause?.diagnosis(lyric).cause == .masking)
  p.work.lines[0].cause?.probe = 1..<98000
  #expect(throws: AudioError.changed) { try p.work.validate(p.session) }
  p.work.lines[0].text = "노랫말 수정"
  #expect(p.work.lines[0].cause == nil)
  try p.updateRecovery(file)
  #expect(try Project.open(file).work == p.work)
}

@Test func partialAndUnavailable() async throws {
  let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  defer { try? FileManager.default.removeItem(at: root) }
  let p = try trackingProject(root)
  let r = try await CauseAnalysis.scan(p.session, row: p.work.lines[0], layout: .pair) {
    _, _, _, _, alt in
    if alt { throw HearingError.unsupported }
    return missing
  }
  #expect(r.partial && r.diagnosis(lyric).cause == .uncertain)
  #expect(r.issues["alternate"] == .unsupported)
  #expect(r.issues["voiceAlternate"] == .unsupported)
  await #expect(throws: HearingError.unclear) {
    try await CauseAnalysis.scan(p.session, row: p.work.lines[0], layout: .pair) { _, _, _, _, _ in
      "..."
    }
  }
  await #expect(throws: CancellationError.self) {
    try await CauseAnalysis.scan(p.session, row: p.work.lines[0], layout: .pair) {
      _, _, _, _, alt in
      if alt { throw CancellationError() }
      return lyric
    }
  }
  await #expect(throws: HearingError.range) {
    try await CauseAnalysis.scan(p.session, row: p.work.lines[0], layout: .master) {
      _, _, _, _, _ in lyric
    }
  }
}

@Test @MainActor func invalidateFindings() throws {
  let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  defer { try? FileManager.default.removeItem(at: root) }
  let p = try trackingProject(root)
  let row = p.work.lines[0]
  let vm = Studio()
  vm.load(p, saved: root)
  defer {
    vm.refresh?.cancel()
    vm.writer?.cancel()
  }
  var record = CauseRecord(layout: .pair)
  record.notes.voice = .clear
  record.notes.mix = .unclear
  vm.setCheck(record, for: row)
  #expect(vm.pendingRows.isEmpty)
  #expect(vm.selectedLine?.cause?.diagnosis(lyric).reason == .missing)  // A legacy listener label is not machine evidence.
  #expect(vm.selectedLine?.cause?.diagnosis(lyric).cause == .uncertain)
  vm.setTranscript(missing, source: "합산본", for: row.id)
  #expect(vm.selectedLine?.cause == nil)
  vm.setCheck(record, for: row)
  #expect(vm.selectedLine?.cause == nil)
  vm.undo()
  #expect(vm.work.lines[0].cause == record)
  vm.selectLine(vm.work.lines[0])
  vm.choose(3000, 56000)
  vm.mark()
  #expect(vm.selectedLine?.cause == nil)
}

@Test func singleMixAndVocalIsolation() async throws {
  let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  defer { try? FileManager.default.removeItem(at: root) }
  let p = try project(at: root, review: true)
  let row = Line(text: lyric, start: 0, end: 96000)
  for layout: LyricDiagnosis.Layout in [.solo, .master] {
    let scan = try await CauseAnalysis.scan(p.session, row: row, layout: layout) {
      _, _, track, edits, alt in
      #expect(track == .mix && edits.isEmpty)
      return alt ? lyric : missing
    }
    #expect(scan.passes.voice == nil && scan.probe == nil)
    #expect(scan.diagnosis(lyric).cause == (layout == .master ? .uncertain : .recognition))
    #expect(!scan.isValid(layout: .pair, range: 0..<96000, rate: 48000))
  }
}

@Test(.enabled(if: ProcessInfo.processInfo.environment["STUDIO_V3_FIXTURE"] != nil))
func legacyCauseMigration() throws {
  let path = try #require(ProcessInfo.processInfo.environment["STUDIO_V3_FIXTURE"])
  let p = try Project.open(URL(fileURLWithPath: path))
  #expect(p.work.lines.count > 0 && p.work.lines.allSatisfy { $0.cause == nil })
}

@Test(.enabled(if: ProcessInfo.processInfo.environment["STUDIO_TEST_SPEECH"] != nil))
func syntheticRecognitionPair() async throws {
  let file = try #require(ProcessInfo.processInfo.environment["STUDIO_TEST_SPEECH"])
  let s = try Session(voice: Wave(url: URL(fileURLWithPath: file)))
  let line = Line(text: "오늘", start: 0, end: s.frames)
  let record = try await CauseAnalysis.scan(s, row: line, layout: .solo)
  #expect(record.passes.main?.contains("우산") == true)
  #expect(record.passes.alternate?.isEmpty == false)
  #expect(record.passes.voice == nil && record.probe == nil)
}
