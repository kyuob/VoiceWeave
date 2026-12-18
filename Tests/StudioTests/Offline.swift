import AVFoundation
import Testing

@testable import MusicStudio

@Test @MainActor func audioGraph() throws {
  let a = [Float](repeating: 0.1, count: 1024)
  let b = [Float](repeating: -0.2, count: 1024)
  let p = Preview(a: [a, b], b: [b, a], start: 0, rate: 48000, delta: 0, monitorDB: 0)
  let loop = Loop(p, b: false, repeats: true)
  let graph = try Player.graph(loop, offline: true)
  defer { graph.stop() }
  let buffer = try #require(
    AVAudioPCMBuffer(pcmFormat: graph.manualRenderingFormat, frameCapacity: 1024))
  try graph.start()
  loop.request(true)
  for i in 0..<2 {
    let status = try graph.renderOffline(1024, to: buffer)
    try #require(status == .success && buffer.frameLength == 1024)
    let channels = try #require(buffer.floatChannelData)
    let left = channels[0][500]
    let right = channels[1][500]
    #expect(abs(left - (i == 0 ? 0.1 : -0.2)) < 0.00001)
    #expect(abs(right - (i == 0 ? -0.2 : 0.1)) < 0.00001)
  }
}
