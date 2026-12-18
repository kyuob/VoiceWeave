import Foundation
import Testing

@testable import LyricSplice

// EBU Tech 3341 cases 1–5 and 15–19, using generated signals.
@Test(arguments: [44100, 48000]) func gatedTone(rate: Int) {
  let series: [([(Double, Double)], Double)] = [
    ([(20, -23)], -23), ([(20, -33)], -33),
    ([(10, -36), (60, -23), (10, -36)], -23),
    ([(10, -72), (10, -36), (60, -23), (10, -36), (10, -72)], -23),
    ([(20, -26), (20.1, -20), (20, -26)], -23),
  ]
  for (samples, target) in series {
    var meter = Integrated(rate: rate)
    for (seconds, level) in samples {
      let frames = Int((seconds * Double(rate)).rounded())
      let amp = pow(10, level / 20)
      let signal = (0..<(rate / 10)).map { amp * sin(2 * .pi * 1000 * Double($0) / Double(rate)) }
      for _ in 0..<(frames / signal.count) { meter.add([signal, signal], signal.indices) }
    }
    #expect(abs((meter.lufs ?? 99) - target) <= 0.1)
  }
  var short = Integrated(rate: rate)
  let x = Array(repeating: 0.4, count: rate / 5)
  short.add([x], x.indices)
  #expect(short.lufs == nil)
  var silent = Integrated(rate: rate)
  let zero = Array(repeating: 0.0, count: rate)
  silent.add([zero], zero.indices)
  #expect(silent.lufs == nil)
}

@Test(arguments: [44100, 48000]) func intersample(rate: Int) {
  let cases: [(Double, Double, Double, Double)] = [
    (4, 0, 0.5, -6), (4, 45, 0.5, -6), (6, 60, 0.5, -6), (8, 67.5, 0.5, -6), (4, 45, 1.41, 3),
  ]
  for (period, degrees, amplitude, target) in cases {
    let audio = (0..<rate).map { i -> Double in
      let taper = min(1, Double(min(i, rate - 1 - i)) / Double(rate / 100))
      return amplitude * taper * sin(2 * .pi * Double(i) / period + degrees * .pi / 180)
    }
    var meter = Meter()
    meter.add([audio, audio])
    #expect((target - 0.4...target + 0.2).contains(meter.level.peakDB))
  }
}

private func wave(_ channel: [Double], rate: Int = 48000, stereo: Bool = false) throws -> Wave {
  var raw = try PCM24.header(rate: rate, channels: stereo ? 2 : 1, frames: channel.count)
  raw.append(try PCM24.encode(stereo ? [channel, channel] : [channel]))
  return try Wave(data: raw)
}

@Test func residualAndEdit() throws {
  let x = (0..<96000).map { $0 % 48 < 24 ? 0.125 : -0.125 }
  let v = try wave(x)
  let bed = try wave(x.map { $0 / 2 })
  let s = try Session(voice: v, backing: bed)
  let sum = try wave(x.map { $0 * 1.5 })
  let aligned = try s.compare(to: sum)
  #expect(aligned.identical && !aligned.sumWouldClip)
  let residual = try s.compare(to: v)
  #expect(!residual.identical && abs(residual.residual.rmsDB - 20 * log10(0.0625)) < 0.001)
  #expect(throws: AudioError.mismatch) { try s.compare(to: wave(x, rate: 44100)) }
  #expect(throws: AudioError.mismatch) { try s.compare(to: wave(x, stereo: true)) }
  #expect(throws: AudioError.mismatch) { try s.compare(to: wave(Array(x.dropLast(2)))) }
  let m = [Edit(.backing, 5000, 90000, db: -4)]
  let voice = try s.render(0..<s.frames, edits: m, monitor: .voice)[0]
  #expect(voice == x)
  let music = try s.render(0..<s.frames, edits: m, monitor: .backing)[0]
  #expect(abs(20 * log10(music[48001] / (x[48001] / 2)) + 4) < 0.1)
  let loud = try wave(x.map { $0 * 6 })
  let hot = try Session(voice: loud, backing: loud).compare(to: sum)
  #expect(hot.sumWouldClip)
  let blank = try wave(Array(repeating: 0.0, count: x.count))
  let silent = try Session(voice: blank).measure(0..<blank.frames, edits: [])
  #expect(silent.integratedLUFS == nil)
}
