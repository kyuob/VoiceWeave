import Foundation
import LyricSplice
import Testing

@testable import MusicStudio

private func fixture(_ name: String) -> URL? {
  ProcessInfo.processInfo.environment["STUDIO_" + name + "_FIXTURE"].map {
    URL(fileURLWithPath: $0)
  }
}

@Test @MainActor func separateReadings() throws {
  let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  defer { try? FileManager.default.removeItem(at: root) }
  var p = try project(at: root)
  let line = Line(text: "안 왔어", start: 0, end: 96000)
  p.work.lines = [line, Line(text: "  ", start: 0, end: 48000)]
  let vm = Studio()
  vm.load(p, saved: root)
  defer {
    vm.refresh?.cancel()
    vm.writer?.cancel()
  }
  vm.setTranscript("안 왔어", source: "보컬", for: line.id)
  let solo = AdviceRequest(project: UUID(), row: vm.work.lines[0], marked: nil, edits: [])
  #expect(try solo.compute(in: p.session) == nil)
  #expect(vm.pendingRows.count == 1)
  vm.setTranscript("왔어", source: "합산본", for: line.id)
  #expect(vm.pendingRows.isEmpty && vm.work.lines[0].different)
  let copy = root.appendingPathComponent("saved.lyricstudio")
  try Project(session: p.session, work: vm.work).save(to: copy)
  let read = try Project.open(copy).work.lines[0]
  #expect(read.mixReading == "왔어" && read.soloReading == "안 왔어")
  vm.setTranscript("", source: "보컬", for: line.id)
  #expect(vm.work.lines[0].mixReading == "왔어" && vm.work.lines[0].soloReading == nil)
  vm.setTranscript("안 왔어", source: "보컬", for: line.id)
  vm.setTranscript("", source: "합산본", for: line.id)
  #expect(vm.work.lines[0].mixReading == nil && vm.work.lines[0].soloReading == "안 왔어")
  vm.setTranscript("", source: "", for: line.id)
  #expect(vm.work.lines[0].heard == nil && !vm.work.lines[0].different)
}

@Test(.enabled(if: fixture("V2") != nil)) func openPriorProject() throws {
  let p = try Project.open(#require(fixture("V2")))
  #expect(p.session.frames > 0 && !p.work.lines.isEmpty)
}

@Test(.enabled(if: fixture("MP3") != nil)) func tenMasters() throws {
  let fm = FileManager.default
  let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  try fm.createDirectory(at: root, withIntermediateDirectories: false)
  defer { try? fm.removeItem(at: root) }
  let mp3 = try #require(fixture("MP3"))
  let files = try (0..<10).map { i in
    let dest = root.appendingPathComponent("\(i).mp3")
    try fm.copyItem(at: mp3, to: dest)
    return dest
  }
  let target = root.appendingPathComponent("projects")
  try CollectionBuilder.prepare(files, to: target)
  #expect(throws: AudioError.selection) { try CollectionBuilder.prepare(files, to: target) }
  let urls = try fm.contentsOfDirectory(
    at: target, includingPropertiesForKeys: nil, options: .skipsHiddenFiles)
  #expect(urls.count == 10)
  var count = 0
  for url in urls {
    let p = try Project.open(url)
    #expect(p.work.reviewOnly && p.session.backing == nil && p.work.applied.isEmpty)
    #expect(p.work.lines.allSatisfy { $0.text.isEmpty && $0.heard == nil && !$0.different })
    count += p.work.lines.count
  }
  #expect(count == 24)
  let bad = root.appendingPathComponent("damaged.mp3")
  try Data("bad".utf8).write(to: bad)
  let fail = root.appendingPathComponent("interrupted")
  #expect(throws: (any Error).self) { try CollectionBuilder.prepare([mp3, bad], to: fail) }
  #expect(!fm.fileExists(atPath: fail.path))
}

@Test(.enabled(if: fixture("TRIAL") != nil)) @MainActor func blindedListening() throws {
  let fm = FileManager.default
  let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  try fm.copyItem(at: #require(fixture("TRIAL")), to: root)
  defer { try? fm.removeItem(at: root) }
  let t = try Trial(folder: root)
  #expect(t.plan.practice)
  #expect(throws: TrialIssue.locked) { try Trial(folder: root) }
  for i in 0..<24 {
    #expect(t.index == i && t.question == nil)
    _ = try t.begin()
    #expect(t.question == nil)
    #expect(throws: TrialIssue.invalid) { try t.begin() }
    #expect(throws: TrialIssue.invalid) { try t.complete(meaning: "yes", artifact: false) }
    try t.freeze("모름")
    #expect(t.question != nil)
    #expect(throws: TrialIssue.invalid) { try t.freeze("수정") }
    try t.complete(meaning: "unknown", artifact: false)
  }
  #expect(t.ended)
  #expect(throws: TrialIssue.invalid) { try t.begin() }
}

@Test(.enabled(if: fixture("TRIAL") != nil)) @MainActor func interruptedListening() throws {
  let fm = FileManager.default
  let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  try fm.copyItem(at: #require(fixture("TRIAL")), to: root)
  defer { try? fm.removeItem(at: root) }
  try autoreleasepool {
    let t = try Trial(folder: root)
    _ = try t.begin()
  }
  let t = try Trial(folder: root)
  #expect(t.ballot.current?.interrupted == true)
  #expect(throws: TrialIssue.invalid) { try t.begin() }
  try t.freeze("모름")
  try t.complete(meaning: "unknown", artifact: false)
  try Data([0]).write(to: root.appendingPathComponent("02.wav"))
  #expect(throws: TrialIssue.invalid) { try t.begin() }
}

@Test func comparisonClock() throws {
  let unit = Loop(
    Preview(a: [[0, 0]], b: [[0, 1]], start: 0, rate: 48000, delta: 0, monitorDB: 0), b: false,
    repeats: true)
  unit.request(true)
  for mask in [0, 1, 1, 3] {
    _ = unit.fill(1) { _, _, _, _ in }
    #expect(unit.completedArms == mask)
  }
  let w = Work(title: "private", start: 100, end: 900)
  func key(_ db: Double) -> ComparisonKey {
    ComparisonKey(w, [], [Edit(.backing, 100, 900, db: db)])
  }
  var t = CreatorTiming(start: 1, confirmed: 11, ready: 12)
  t.completed(1, for: key(-2), at: 14)
  t.completed(2, for: key(-3), at: 21)
  #expect(t.record.comparisonSeconds == nil)
  t.completed(1, for: key(-3), at: 23)
  t.decide("hold", at: 31)
  t.decide("apply", at: 35)
  #expect(
    t.record.comparisonSeconds == 12 && t.record.decisionSeconds == 20 && t.record.action == "hold")
  #expect(try !String(decoding: JSONEncoder().encode(t.record), as: UTF8.self).contains("private"))
}
