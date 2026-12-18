import Foundation

public struct Match: Sendable {
  public let source: Int
  public let similarity: Double
}

extension Session {
  // Match energy and first-difference envelopes on a 10 ms grid in the source.
  // No phoneme is inferred.
  public func matches(for edit: Edit, limit: Int = 5) throws -> [Match] {
    guard edit.start >= 0, edit.end <= frames, edit.end > edit.start,
      edit.end - edit.start <= rate / 2, (1...32).contains(limit)
    else { throw AudioError.selection }
    let hop = rate / 100
    let count = frames / hop
    let query = (edit.start + Int((Double(edit.end - edit.start) * 10 / 189).rounded())) / hop
    let before = min(64, query)
    let after = min(75, count - query)
    guard before + after >= 24, after >= 13 else { return [] }
    var a = [Double]()
    var b = [Double]()
    for k in stride(from: 0, to: count, by: 256) {
      try Task.checkCancellation()
      let x = try voice.read(k * hop..<min(count, k + 256) * hop)
      for p in stride(from: 0, to: x[0].count, by: hop) {
        var level = 0.0
        var diff = 0.0
        var last = 0.0
        for i in p..<(p + hop) {
          let v = x.count == 2 ? (x[0][i] + x[1][i]) / 2 : x[0][i]
          level += v * v
          diff += (v - last) * (v - last)
          last = v
        }
        a.append(log(1e-6 + level))
        b.append(log(1e-6 + diff))
      }
    }
    func score(_ x: [Double], _ start: Int) -> Double {
      var xx = 0.0
      var yy = 0.0
      var xy = 0.0
      var sx = 0.0
      var sy = 0.0
      for t in -before..<after {
        let w = x[query + t]
        let z = x[start + t]
        xx += w * w
        yy += z * z
        xy += w * z
        sx += w
        sy += z
      }
      let n = Double(before + after)
      return (xy - sx * sy / n) / sqrt(max(1e-15, (xx - sx * sx / n) * (yy - sy * sy / n)))
    }
    var scored = [(Int, Double)]()
    for i in before...(count - after) where abs(i - query) > 150 {
      let r = 0.43 * score(a, i) + 0.57 * score(b, i)
      if r > 0.20 { scored.append((i, r)) }
    }
    var picked = [Match]()
    let lead = Double(edit.end - edit.start) * 10 / 189
    for (i, r) in scored.sorted(by: { $0.1 > $1.1 }) {
      let s = edit.start + Int(lead.rounded()) + (i - query) * hop
      guard s >= 0, s + (edit.end - edit.start) <= frames else { continue }
      if picked.allSatisfy({ abs($0.source - s) > rate }) {
        picked.append(Match(source: s, similarity: r))
        if picked.count == limit { break }
      }
    }
    return picked
  }
}

public struct Level: Sendable, Codable {
  public let integratedLUFS: Double?
  init(rmsDB: Double, peakDB: Double, integratedLUFS: Double? = nil) {
    self.rmsDB = rmsDB
    self.peakDB = peakDB
    self.integratedLUFS = integratedLUFS
  }
  func measured(_ lufs: Double?) -> Level {
    Level(rmsDB: rmsDB, peakDB: peakDB, integratedLUFS: lufs)
  }
  public let rmsDB: Double
  public let peakDB: Double
  public var suggestedTrim: Double { min(0, floor((-1.01 - peakDB) * 10) / 10) }
}

private let phases: [[Double]] = (1...3).map { phase in
  let h = (-11...12).map { i -> Double in
    let x = Double(i) - Double(phase) / 4
    let a = Double.pi * x / 12
    return sin(.pi * x) / (.pi * x) * (0.42 + 0.5 * cos(a) + 0.08 * cos(2 * a))
  }
  let sum = h.reduce(0, +)
  return h.map { $0 / sum }
}

public struct Meter: Sendable {
  private var energy = 0.0, peak = 0.0
  private var count = 0
  public init() {}
  // Four-phase windowed-sinc estimate. For consecutive chunks include twelve
  // neighbouring frames at each end and supply the non-overlapping core.
  public mutating func add(_ channels: [[Double]], core: Range<Int>? = nil) {
    for x in channels where !x.isEmpty {
      let span = (core ?? x.indices).clamped(to: x.indices)
      guard !span.isEmpty else { continue }
      count += span.count
      for i in span {
        peak = max(peak, abs(x[i]))
        energy += x[i] * x[i]
      }
      let padded = [Double](repeating: 0, count: 11) + x + [Double](repeating: 0, count: 12)
      for taps in phases {
        var y = [Double](repeating: 0, count: span.count)
        for k in taps.indices {
          let first = span.lowerBound + k
          for i in y.indices { y[i] += taps[k] * padded[first + i] }
        }
        for v in y { peak = max(peak, abs(v)) }
      }
    }
  }
  public var level: Level {
    Level(
      rmsDB: 10 * log10(max(1e-20, energy / Double(max(1, count)))),
      peakDB: 20 * log10(max(peak, 1e-10)))
  }
}

extension Session {
  public func measure(_ range: Range<Int>, edits: [Edit], gainDB: Double = 0) throws -> Level {
    guard range.lowerBound >= 0, range.upperBound <= frames, !range.isEmpty else {
      throw AudioError.selection
    }
    var meter = Meter()
    var integrated = Integrated(rate: rate)
    for p in stride(from: range.lowerBound, to: range.upperBound, by: 65536) {
      try Task.checkCancellation()
      let end = min(range.upperBound, p + 65536)
      let start = max(range.lowerBound, p - 12)
      let buffer = try render(start..<min(range.upperBound, end + 12), edits: edits, gainDB: gainDB)
      let span = (p - start)..<(end - start)
      meter.add(buffer, core: span)
      integrated.add(buffer, span)
    }
    return meter.level.measured(integrated.lufs)
  }

  @discardableResult
  public func export(
    _ range: Range<Int>, edits: [Edit], to target: URL,
    gainDB: Double = 0
  ) throws -> Level {
    let fm = FileManager.default
    guard target.isFileURL, !fm.fileExists(atPath: target.path) else { throw AudioError.exists }
    let value = try measure(range, edits: edits, gainDB: gainDB)
    guard value.peakDB <= -1 else { throw AudioError.peak }
    let temp = target.deletingLastPathComponent().appendingPathComponent(
      ".render-" + UUID().uuidString)
    let header = try PCM24.header(rate: rate, channels: channels, frames: range.count)
    try header.write(to: temp, options: .withoutOverwriting)
    defer { try? fm.removeItem(at: temp) }
    let handle = try FileHandle(forWritingTo: temp)
    do {
      try handle.seekToEnd()
      for start in stride(from: range.lowerBound, to: range.upperBound, by: 65536) {
        try Task.checkCancellation()
        let audio = try render(
          start..<min(start + 65536, range.upperBound), edits: edits, gainDB: gainDB)
        try handle.write(contentsOf: PCM24.encode(audio))
      }
      if (range.count * channels) % 2 == 1 { try handle.write(contentsOf: Data([0])) }
      try handle.synchronize()
      let expected = 44 + range.count * channels * 3 + (range.count * channels) % 2
      let size = try handle.offset()
      try handle.close()
      guard size == expected else { throw AudioError.wave }
    } catch {
      try? handle.close()
      throw error
    }
    try Task.checkCancellation()
    try fm.moveItem(at: temp, to: target)
    return value
  }
}
