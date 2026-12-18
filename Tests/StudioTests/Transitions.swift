import Foundation
import LyricSplice
import Testing

@testable import MusicStudio

@Test @MainActor func lineLifecycle() throws {
  let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  defer { try? FileManager.default.removeItem(at: root) }
  var p = try project(at: root)
  p.work.lines = [
    Line(text: "첫 줄", start: 0, end: 40000), Line(text: "둘째 줄", start: 40000, end: 96000),
    Line(text: "짧음", start: 0, end: 300),
  ]
  let vm = Studio()
  vm.load(p)
  defer { vm.refresh?.cancel() }
  #expect(vm.pendingRows.count == 2)
  vm.setTranscript("줄", source: "입력", for: p.work.lines[0].id)
  #expect(vm.pendingRows.count == 1 && vm.selectedLine?.different == true)
  let out = root.appendingPathComponent("lyrics.lyricstudio")
  try Project(session: p.session, work: vm.work).save(to: out)
  #expect(try Project.open(out).work.lines[0].heard == "줄")
  vm.choose(10000, 40000)
  vm.mark()
  #expect(vm.pendingRows.count == 2 && vm.selectedLine?.heard == nil)
}

@Test func thirtyLoopSwitches() {
  let n = 48000 * 3
  let x = Array(repeating: Float(0.1), count: n)
  let y = Array(repeating: Float(-0.1), count: n)
  let p = Preview(a: [x, x], b: [y, y], start: 0, rate: 48000, delta: 0, monitorDB: 0)
  let unit = Loop(p, b: false, repeats: true)
  var seconds = [Double]()
  for pass in 0..<30 {
    let requested = pass % 2 == 0
    let start = DispatchTime.now().uptimeNanoseconds
    unit.request(requested)
    let state = unit.status
    seconds.append(Double(DispatchTime.now().uptimeNanoseconds - start) / 1e6)
    #expect(state.2 == requested && state.1 != requested)
    var served = 0
    var wrong = 0
    for _ in 0..<(n / 256) {
      _ = unit.fill(256) { _, _, count, b in
        served += count
        if b == requested { wrong += count }
      }
    }
    // n is not necessarily a multiple of the device buffer.
    if served < n {
      _ = unit.fill(n - served) { _, _, count, b in
        served += count
        if b == requested { wrong += count }
      }
    }
    #expect(wrong == 0 && served == n && unit.status.0 == 0 && unit.status.1 == requested)
  }
  #expect(seconds.sorted()[28] < 100)
}

@Test func cancellationLeavesNoOutput() async throws {
  let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  defer { try? FileManager.default.removeItem(at: root) }
  let p = try project(at: root)
  let url = root.appendingPathComponent("out.wav")
  let job = Task {
    withUnsafeCurrentTask { $0?.cancel() }
    try p.session.export(0..<p.session.frames, edits: [], to: url)
  }
  do {
    try await job.value
    Issue.record("unexpected export")
  } catch is CancellationError {}
  #expect(!FileManager.default.fileExists(atPath: url.path))
}
