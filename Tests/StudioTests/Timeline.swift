import Testing

@testable import MusicStudio

@Test func queuedSwitch() {
  let p = Preview(
    a: [[0, 1, 2, 3]], b: [[4, 5, 6, 7]], start: 0, rate: 48000, delta: 0, monitorDB: 0)
  let loop = Loop(p, b: false, repeats: true)
  var result = [Float]()
  func read(_ n: Int) {
    _ = loop.fill(n) { _, s, k, b in result += (b ? p.b[0] : p.a[0])[s..<s + k] }
  }
  read(2)
  loop.request(true)
  read(7)
  #expect(result == [0, 1, 2, 3, 4, 5, 6, 7, 4])
  #expect(loop.status.0 == 1)
}
