import Foundation
import LyricSplice
import Testing

@testable import MusicStudio

func project(at root: URL, review: Bool = false) throws -> Project {
  try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
  let v = root.appendingPathComponent("part.wav")
  let b = root.appendingPathComponent("music.wav")
  let n = 96000
  let header = try PCM24.header(rate: 48000, channels: 1, frames: n)
  let x = (0..<n).map { i in 0.16 * sin(Double(i) * 0.35) }
  try (header + PCM24.encode([x])).write(to: v)
  try (header + PCM24.encode([x.map { $0 * 0.25 }])).write(to: b)
  return try Project.make(voice: v, backing: review ? nil : b, review: review)
}

@Test func portableProject() throws {
  let fm = FileManager.default
  let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  defer { try? fm.removeItem(at: root) }
  var p = try project(at: root)
  let pair = try Recipe.consonant(.borrow, at: 48000, rate: 48000, source: 10000)
  p.work.lines = [Line(text: "한 줄", start: 45000, end: 56000, note: "첫소리")]
  p.work.applied = [Group(label: "구절", effects: pair)]
  let url = root.appendingPathComponent("곡.lyricstudio")
  try p.save(to: url)
  #expect(throws: AudioError.exists) { try p.save(to: url) }
  let copy = try Project.open(url)
  #expect(copy.work == p.work)
  let a = try p.session.render(0..<96000, edits: p.work.edits)
  #expect(try a == copy.session.render(0..<96000, edits: copy.work.edits))
  let track = url.appendingPathComponent("voice.wav")
  try p.session.backing!.sourceData.write(to: track)
  #expect(throws: AudioError.changed) { try Project.open(url) }
  try fm.removeItem(at: track)
  try fm.createSymbolicLink(at: track, withDestinationURL: root.appendingPathComponent("part.wav"))
  #expect(throws: AudioError.changed) { try Project.open(url) }
}

@Test @MainActor func chooseEitherAndUndo() throws {
  let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  defer { try? FileManager.default.removeItem(at: root) }
  var p = try project(at: root)
  p.work.donor = 9600
  p.work.start = 45120
  p.work.end = 54192
  let vm = Studio()
  defer {
    vm.refresh?.cancel()
    vm.stop()
  }
  vm.load(p, saved: root)
  #expect(vm.focusComparison && !vm.dirty)
  let f = try Recipe.consonant(.focus, at: 48000, rate: 48000)
  let g = try vm.draft()
  let view = try Preview.make(
    p.session, range: 0..<96000, work: vm.work, candidate: g, mode: .mix, comparison: f)
  #expect(view.a != view.b && view.delta.isFinite)
  vm.apply(focus: true)
  #expect(vm.work.edits.last?.method == .focus && vm.dirty)
  vm.undo()
  #expect(!vm.dirty)
  vm.apply()
  #expect(vm.failure == nil && vm.work.edits.last?.method == .borrow)
  let actual = try p.session.render(0..<96000, edits: vm.work.edits)
  let scale = pow(10.0, view.monitorDB / 20)
  #expect(abs(Double(view.b[0][48010]) - actual[0][48010] * scale) < 1e-6)
  vm.toggle(0)
  #expect(vm.work.edits.allSatisfy { !$0.enabled })
  vm.undo()
  vm.lyricInput = "첫 줄\n둘째 줄"
  vm.addLyrics()
  vm.mark()
  #expect(vm.work.lines.count == 2 && vm.work.lines.first?.start == 45120)
  let file = root.appendingPathComponent("save.lyricstudio")
  try Project(session: p.session, work: vm.work).save(to: file)
  vm.load(try Project.open(file), saved: file)
  #expect(!vm.focusComparison && !vm.dirty && vm.work.applied.count == 1)
}

@Test @MainActor func reviewProtection() throws {
  let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  defer { try? FileManager.default.removeItem(at: root) }
  let p = try project(at: root, review: true)
  let vm = Studio()
  vm.load(p)
  defer { vm.refresh?.cancel() }
  vm.apply()
  #expect(!vm.canEdit && vm.work.edits.isEmpty)
  #expect(throws: AudioError.selection) { try vm.draft() }
  let v = root.appendingPathComponent("part.wav")
  #expect(throws: AudioError.role) { try Project.make(voice: v, backing: v) }
}

@Test func endOfOneShot() {
  let p = Preview(a: [[1, 2]], b: [[3, 4]], start: 0, rate: 48000, delta: 0, monitorDB: 0)
  let loop = Loop(p, b: true, repeats: false)
  var output = [Float]()
  _ = loop.fill(11) { _, index, n, b in output += (b ? p.b[0] : p.a[0])[index..<(index + n)] }
  #expect(output == [3, 4] && loop.status.3)
  #expect(!loop.fill(1) { _, _, _, _ in Issue.record("repeated") })
}
