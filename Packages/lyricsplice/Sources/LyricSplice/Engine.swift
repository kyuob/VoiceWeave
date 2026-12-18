import Foundation

public enum Method: String, Codable, CaseIterable, Sendable {
  case backing, vocal, band, focus, borrow, release
  public var onVoice: Bool { self != .backing && self != .band }
  public var consonant: Bool { [.focus, .borrow, .release].contains(self) }
}

public struct Edit: Codable, Sendable, Identifiable, Equatable {
  public var id: UUID
  public var method: Method
  public var start, end: Int
  public var db: Double
  public var source: Int?
  public var enabled: Bool
  public init(_ method: Method, _ start: Int, _ end: Int, db: Double = -2, source: Int? = nil) {
    self.id = UUID()
    self.method = method
    self.start = start
    self.end = end
    self.db = db
    self.source = source
    self.enabled = true
  }
}

public enum Monitor: String, Sendable { case mix, voice, backing }

private func ramp(_ i: Int, _ n: Int, _ up: Int, _ down: Int) -> Double {
  guard i >= 0 && i < n else { return 0 }
  let pos = min(1, Double(i) / Double(up), Double(n - 1 - i) / Double(down))
  return 0.5 - 0.5 * cos(.pi * pos)
}

private func filtered(
  _ x: [Double], at start: Int, count: Int, low: Double, high: Double,
  rate: Int, radius: Int = 128
) -> [Double] {
  let kernel = (-radius...radius).map { i -> Double in
    let p = Double.pi * Double(i)
    let a = p / Double(radius)
    let v =
      i == 0
      ? 2 * (high - low) / Double(rate)
      : (sin(2 * high * p / Double(rate)) - sin(2 * low * p / Double(rate))) / p
    return v * (0.42 + 0.5 * cos(a) + 0.08 * cos(2 * a))
  }
  var y = [Double](repeating: 0, count: count)
  // Accumulate a tap at a time to keep the inner loop contiguous.
  for k in kernel.indices {
    let base = start + k - radius
    let hi = min(count, x.count - base)
    let lo = max(0, -base)
    if hi <= lo { continue }
    for i in lo..<hi { y[i] += x[i + base] * kernel[k] }
  }
  return y
}

public struct Session: Sendable {
  public let voice: Wave
  public let backing: Wave?
  public var rate: Int { voice.rate }
  public var frames: Int { voice.frames }
  public var channels: Int { max(voice.channels, backing?.channels ?? 1) }
  public init(voice: Wave, backing: Wave? = nil) throws {
    if let b = backing {
      guard b.rate == voice.rate && b.frames == voice.frames else { throw AudioError.mismatch }
    }
    self.voice = voice
    self.backing = backing
  }

  public func validate(_ edits: [Edit]) throws {
    guard edits.count <= 2048, Set(edits.map(\.id)).count == edits.count else {
      throw AudioError.selection
    }
    var ends = [0, 0]
    for e in edits.sorted(by: { $0.start < $1.start }) {
      guard e.start >= 0, e.end <= frames, e.start < e.end, e.end - e.start >= 8,
        (-6...3).contains(e.db), e.method.onVoice || backing != nil
      else { throw AudioError.selection }
      if e.method.consonant {
        let n = e.end - e.start
        guard n >= rate / 20 && n <= rate / 2 else { throw AudioError.selection }
        if e.method == .borrow {
          let needed =
            Int((Double(n) * 126 / 189).rounded()) - Int((Double(n) * 10 / 189).rounded())
          guard let t = e.source, t >= 0, t <= frames - needed,
            t >= e.end || t + needed <= e.start
          else { throw AudioError.donor }
        }
      }
      if e.enabled {
        let track = e.method.onVoice ? 1 : 0
        if e.start < ends[track] { throw AudioError.overlap }
        ends[track] = e.end
      }
    }
  }

  public func render(
    _ range: Range<Int>, edits: [Edit], monitor: Monitor = .mix,
    gainDB: Double = 0
  ) throws -> [[Double]] {
    try validate(edits)
    guard range.lowerBound >= 0, range.upperBound <= frames, !range.isEmpty,
      (-60...0).contains(gainDB), monitor != .backing || backing != nil
    else { throw AudioError.selection }
    var vocals = try voice.read(range)
    var music = try backing?.read(range) ?? []
    for e in edits where e.enabled && range.overlaps(e.start..<e.end) {
      try Task.checkCancellation()
      let region = range.clamped(to: e.start..<e.end)
      let n = e.end - e.start
      let fade = min(rate / 20, n / 4)
      if e.method.consonant {
        let delta = try consonant(e)
        for c in vocals.indices {
          for j in region { vocals[c][j - range.lowerBound] += delta[c][j - e.start] }
        }
      } else {
        let change = pow(10.0, e.db / 20) - 1
        if e.method == .band, let b = backing {
          let begin = max(0, region.lowerBound - 128)
          let raw = try b.read(begin..<min(frames, region.upperBound + 128))
          for c in music.indices {
            let y = filtered(
              raw[c], at: region.lowerBound - begin, count: region.count, low: 1000, high: 5000,
              rate: rate)
            for j in region {
              music[c][j - range.lowerBound] +=
                y[j - region.lowerBound] * change * ramp(j - e.start, n, fade, fade)
            }
          }
        } else {
          for j in region {
            let factor = 1 + change * ramp(j - e.start, n, fade, fade)
            if e.method == .vocal {
              for c in vocals.indices { vocals[c][j - range.lowerBound] *= factor }
            } else {
              for c in music.indices { music[c][j - range.lowerBound] *= factor }
            }
          }
        }
      }
    }
    let g = pow(10.0, gainDB / 20)
    var result = [[Double]]()
    for c in 0..<channels {
      let v = vocals[min(c, vocals.count - 1)]
      let b = music.isEmpty ? [] : music[min(c, music.count - 1)]
      var x = [Double](repeating: 0, count: v.count)
      for i in v.indices {
        let value = (monitor == .backing ? 0 : v[i]) + (monitor == .voice || b.isEmpty ? 0 : b[i])
        x[i] = value * g
      }
      result.append(x)
    }
    return result
  }

  private func window(_ start: Int, _ length: Int, pad: Int) throws -> [[Double]] {
    let first = max(0, start - pad)
    let last = min(frames, start + length + pad)
    return try voice.read(first..<last).map {
      Array(repeating: 0, count: pad - start + first) + $0
        + Array(repeating: 0, count: start + length + pad - last)
    }
  }

  // The selected interval contains closure, release and aspiration. Scale all
  // landmarks to the selection. Only the center channel changes for reconstruction.
  private func consonant(_ edit: Edit) throws -> [[Double]] {
    let n = edit.end - edit.start
    func t(_ ms: Int) -> Int { Int((Double(n) * Double(ms) / 189).rounded()) }
    let raw = try window(edit.start, n, pad: 128)
    var delta = [[Double]]()
    for v in raw {
      let hi = filtered(v, at: 128, count: n, low: 1800, high: 7000, rate: rate)
      var d = [Double](repeating: 0, count: n)
      for j in 0..<n {
        let pre = ramp(j, t(68), t(29), t(5)) * (pow(10.0, -9.0 / 20) - 1)
        let attack = ramp(j - t(63), t(109) - t(63), t(5), t(27)) * (pow(10.0, 7.0 / 20) - 1)
        let tail = ramp(j - t(109), n - t(109), t(12), t(32)) * (pow(10.0, -2.0 / 20) - 1)
        d[j] = pre * v[j + 128] + (attack + tail) * hi[j]
      }
      delta.append(d)
    }
    let lo = t(10)
    let len = t(126) - lo
    var mid = [Double](repeating: 0, count: len)
    for j in mid.indices {
      for c in raw.indices {
        mid[j] += (raw[c][128 + lo + j] + delta[c][lo + j]) / Double(raw.count)
      }
    }
    let energy = mid.reduce(0) { $0 + $1 * $1 }
    guard energy > 1e-10 * Double(len) else { throw AudioError.silence }
    if edit.method == .focus { return delta }
    var proposal: [Double]
    if edit.method == .borrow, let from = edit.source {
      let donor = try window(from, len, pad: 192)
      let centered = donor.count == 1 ? donor[0] : zip(donor[0], donor[1]).map { ($0 + $1) * 0.5 }
      proposal = filtered(
        centered, at: 192, count: len, low: 450, high: 11700, rate: rate, radius: 192)
      for i in proposal.indices {
        let p = min(1, max(0, Double(i + lo - t(27)) / Double(t(12))))
        proposal[i] *= 0.5 - 0.5 * cos(.pi * p)
      }
    } else {
      // Deterministic filtered noise with a soft two-stage burst.
      var state = UInt64(711)
      let noise = (0..<(len + 256)).map { _ -> Double in
        state = state &* 6_364_136_223_846_793_005 &+ 1
        return Double(state >> 32) / 2_147_483_648 - 1
      }
      let hiss = filtered(noise, at: 128, count: len, low: 800, high: 8600, rate: rate)
      let pop = filtered(noise, at: 128, count: len, low: 450, high: 4150, rate: rate)
      proposal = [Double](repeating: 0, count: len)
      for i in proposal.indices {
        let q = Double(i + lo - t(60)) * 189 / Double(n)
        if q > 0 {
          let k = min(1, q / 3.6)
          proposal[i] = k * k * (pop[i] * exp(-q / 10) + hiss[i] * 0.31 * exp(-q / 60))
        }
      }
    }
    var a = 0.0
    var b = 0.0
    var c = -energy
    var dry = mid
    for i in mid.indices {
      let j = i + lo
      let u = max(0, min(1, Double(i) / Double(t(21)), Double(t(126) - j) / Double(t(14))))
      let w = 0.5 - 0.5 * cos(.pi * u)
      dry[i] *= 1 - w
      proposal[i] *= w
      a += proposal[i] * proposal[i]
      b += 2 * dry[i] * proposal[i]
      c += dry[i] * dry[i]
    }
    guard a > 1e-10 * Double(len) else { throw AudioError.silence }
    let gain = (sqrt(max(0, b * b - 4 * a * c)) - b) / (2 * a)
    guard gain.isFinite && gain <= 40 else { throw AudioError.donor }
    for channel in delta.indices {
      for i in mid.indices { delta[channel][lo + i] += dry[i] + gain * proposal[i] - mid[i] }
    }
    return delta
  }
}
