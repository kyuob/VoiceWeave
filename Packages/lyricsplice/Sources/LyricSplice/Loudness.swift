import Foundation

// K weighting, two channels at most. Filter states persist across render blocks.
private struct Section {
  let b0, b1, b2, a1, a2: Double
  var z1 = 0.0, z2 = 0.0
  init(rate: Int, shelf: Bool) {
    let k = tan(.pi * (shelf ? 1681.974450955533 : 38.13547087602444) / Double(rate))
    let q = shelf ? 0.7071752369554196 : 0.5003270373238773
    let d = 1 + k / q + k * k
    let high = pow(10.0, 3.999843853973347 / 20)
    let mid = pow(high, 0.4996667741545416)
    b0 = shelf ? (high + mid * k / q + k * k) / d : 1
    b1 = shelf ? 2 * (k * k - high) / d : -2
    b2 = shelf ? (high - mid * k / q + k * k) / d : 1
    a1 = 2 * (k * k - 1) / d
    a2 = (1 - k / q + k * k) / d
  }
  mutating func step(_ x: Double) -> Double {
    let y = b0 * x + z1
    z1 = b1 * x - a1 * y + z2
    z2 = b2 * x - a2 * y
    return y
  }
}

struct Integrated {
  private var shelves, passes: [Section]
  private var hops = [Double](), partial = 0.0
  private var used = 0
  private let hop: Int
  init(rate: Int) {
    hop = rate / 10
    shelves = Array(repeating: Section(rate: rate, shelf: true), count: 2)
    passes = Array(repeating: Section(rate: rate, shelf: false), count: 2)
  }
  mutating func add(_ data: [[Double]], _ core: Range<Int>) {
    var energy = Array(repeating: 0.0, count: core.count)
    for channel in data.indices {
      var a = shelves[channel]
      var b = passes[channel]
      for i in core {
        let y = b.step(a.step(data[channel][i]))
        energy[i - core.lowerBound] += y * y
      }
      shelves[channel] = a
      passes[channel] = b
    }
    for value in energy {
      partial += value
      used += 1
      if used == hop {
        hops.append(partial / Double(hop))
        partial = 0
        used = 0
      }
    }
  }
  // Four 100 ms hops per block. Ignore incomplete blocks, then absolute and relative gates.
  var lufs: Double? {
    guard hops.count >= 4 else { return nil }
    var absolute = [Double]()
    for i in 3..<hops.count {
      let m = (hops[i - 3] + hops[i - 2] + hops[i - 1] + hops[i]) / 4
      if m > pow(10, (-70.0 + 0.691) / 10) { absolute.append(m) }
    }
    guard !absolute.isEmpty else { return nil }
    let threshold = absolute.reduce(0, +) / Double(absolute.count) * 0.1
    let gated = absolute.filter { $0 > threshold }
    guard !gated.isEmpty else { return nil }
    return -0.691 + 10 * log10(gated.reduce(0, +) / Double(gated.count))
  }
}

public struct ReferenceCheck: Sendable, Codable {
  public let original, sum, residual: Level
  public let identical: Bool
  public let sumWouldClip: Bool
}

extension Session {
  /// Compare a time-aligned original with the raw sum, never with the edited mix.
  public func compare(to reference: Wave) throws -> ReferenceCheck {
    guard backing != nil, reference.channels == channels, reference.rate == rate,
      reference.frames == frames
    else { throw AudioError.mismatch }
    var original = Meter()
    var sum = Meter()
    var residue = Meter()
    var a = Integrated(rate: rate)
    var b = Integrated(rate: rate)
    var identical = true
    for i in stride(from: 0, to: frames, by: 65536) {
      try Task.checkCancellation()
      let lo = max(0, i - 12)
      let end = min(frames, i + 65536)
      let region = lo..<min(frames, end + 12)
      let span = (i - lo)..<(end - lo)
      let raw = try render(region, edits: [])
      let ref = try reference.read(region)
      var difference = ref
      for c in raw.indices {
        for j in raw[c].indices {
          difference[c][j] -= raw[c][j]
          if difference[c][j] != 0 { identical = false }
        }
      }
      a.add(ref, span)
      b.add(raw, span)
      original.add(ref, core: span)
      sum.add(raw, core: span)
      residue.add(difference, core: span)
    }
    return ReferenceCheck(
      original: original.level.measured(a.lufs), sum: sum.level.measured(b.lufs),
      residual: residue.level, identical: identical, sumWouldClip: sum.level.peakDB > -1)
  }
}
