import Foundation
import Testing

@testable import LyricSplice

private func fixture(_ rate: Int = 48000, stereo: Bool = false, amplitude: Double = 0.1) throws
  -> Wave
{
  let n = rate * 2
  var x = [Double]()
  for i in 0..<n {
    let t = Double(i) / Double(rate)
    x.append(amplitude * (0.75 * sin(2513.2 * t) + 0.25 * sin(17279 * t)))
  }
  let channels = stereo ? [x, x.map { $0 * 0.8 }] : [x]
  var data = try PCM24.header(rate: rate, channels: channels.count, frames: n)
  data.append(try PCM24.encode(channels))
  return try Wave(data: data)
}

@Test(arguments: [44100, 48000]) func reliableChunks(rate: Int) throws {
  let s = try Session(voice: fixture(rate), backing: fixture(rate, stereo: true))
  let range = 0..<s.frames
  let plain = try s.render(range, edits: [])
  #expect(plain.count == 2)
  let v = try s.render(range, edits: [], monitor: .voice)
  #expect(v[0] == v[1])
  for method in [Method.focus, .borrow, .release, .band, .vocal, .backing] {
    let edits =
      method.consonant
      ? try Recipe.consonant(method, at: rate, rate: rate, source: rate / 6)
      : [Edit(method, rate - 5000, rate + 6000, db: -3)]
    let made = try s.render(range, edits: edits)
    let part = try s.render((rate - 400)..<(rate + 170), edits: edits)
    let lo = edits.map { $0.start }.min()!
    let hi = edits.map { $0.end }.max()!
    for c in 0..<2 {
      #expect(made[c].prefix(lo).elementsEqual(plain[c].prefix(lo)))
      #expect(made[c].dropFirst(hi).elementsEqual(plain[c].dropFirst(hi)))
      #expect(!made[c].elementsEqual(plain[c]))
      #expect(part[c].elementsEqual(made[c][(rate - 400)..<(rate + 170)]))
    }
  }
}

@Test func invalidInput() throws {
  let x = try fixture()
  #expect(throws: AudioError.wave) { try Wave(data: Data("fLaC".utf8)) }
  #expect(throws: AudioError.wave) { try Wave(data: x.sourceData.dropLast()) }
  #expect(throws: AudioError.mismatch) { try Session(voice: x, backing: fixture(44100)) }
  #expect(throws: AudioError.peak) { try PCM24.encode([[Double.nan]]) }
  let s = try Session(voice: x)
  let e = Edit(.vocal, 0, 3000)
  #expect(throws: AudioError.selection) { try s.validate([e, e]) }
  #expect(throws: AudioError.selection) { try s.validate([Edit(.vocal, 0, Int.max)]) }
  #expect(throws: AudioError.selection) { try s.validate([Edit(.backing, 1, 15000)]) }
  #expect(throws: AudioError.donor) { try s.validate([Edit(.borrow, 5000, 14500, source: 5050)]) }
  #expect(throws: AudioError.overlap) { try s.validate([e, Edit(.vocal, 500, 4500)]) }
  #expect(throws: AudioError.selection) { try s.matches(for: e, limit: 0) }
  var off = e
  off.enabled = false
  let rendered = try s.render(0..<4000, edits: [off])
  #expect(try rendered == x.read(0..<4000))
  let silent = try Session(voice: fixture(amplitude: 0))
  #expect(throws: AudioError.silence) {
    try silent.render(0..<13000, edits: [Edit(.focus, 100, 9700)])
  }
}

@Test func safeExport() throws {
  let url = FileManager.default.temporaryDirectory.appendingPathComponent(
    UUID().uuidString + ".wav")
  defer { try? FileManager.default.removeItem(at: url) }
  let v = try fixture(amplitude: 0.78)
  let s = try Session(voice: v, backing: v)
  let range = 0..<75001
  let level = try s.measure(range, edits: [])
  #expect(level.peakDB > -1 && level.suggestedTrim < 0)
  #expect(throws: AudioError.peak) { try s.export(range, edits: [], to: url) }
  #expect(!FileManager.default.fileExists(atPath: url.path))
  let final = try s.export(range, edits: [], to: url, gainDB: level.suggestedTrim)
  #expect(final.peakDB <= -1)
  #expect(throws: AudioError.exists) { try s.export(range, edits: [], to: url) }
  let wav = try Wave(url: url)
  #expect(wav.frames == range.count && wav.rate == s.rate && wav.channels == 1)
  let read = try wav.read(range)[0]
  let raw = try s.render(range, edits: [], gainDB: level.suggestedTrim)[0]
  #expect(zip(read, raw).allSatisfy { abs($0 - $1) <= 0.51 / 8_388_608 })
}

@Test func readInteger16() throws {
  var d = try PCM24.header(rate: 44100, channels: 1, frames: 2)
  d[4] = 40
  d[28] = 136
  d[29] = 88
  d[30] = 1
  d[32] = 2
  d[34] = 16
  d[40] = 4
  d.append(contentsOf: [0, 128, 255, 127])
  let wave = try Wave(data: d)
  #expect(try wave.read(0..<2)[0] == [-1, 32767.0 / 32768])
}
