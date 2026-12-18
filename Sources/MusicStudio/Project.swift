import CryptoKit
import Foundation
import LyricSplice

struct Line: Identifiable, Codable, Equatable, Sendable {
  var id = UUID()
  var text: String { didSet { if text != oldValue { cause = nil } } }
  var start: Int? { didSet { if start != oldValue { cause = nil } } }
  var end: Int? { didSet { if end != oldValue { cause = nil } } }
  var cause: CauseRecord?
  var note = ""
  var heard: String?
  var heardSource: String?
  var mixText: String?
  var vocalText: String?
  var mixReading: String? { mixText ?? (heardSource == "보컬" ? nil : heard) }
  var soloReading: String? { vocalText ?? (heardSource == "보컬" ? heard : nil) }
  var different: Bool {
    guard !LyricCheck.tokens(text).isEmpty else { return false }
    if let cause, cause.ran {
      return cause.hasDiscrepancy(expected: text)
    }
    return [mixReading, soloReading].compactMap { $0 }.contains {
      LyricCheck.tokens(text) != LyricCheck.tokens($0)
    }
  }
}

struct Group: Identifiable, Codable, Equatable, Sendable {
  var id = UUID()
  var label: String
  var effects: [Edit]
}

struct Work: Codable, Equatable, Sendable {
  var title: String
  var reviewOnly = false
  var lines: [Line] = []
  var applied: [Group] = []
  var trim = 0.0
  var start: Int
  var end: Int
  var donor: Int?
  var compareFocus: Bool?
  var edits: [Edit] { applied.flatMap(\.effects) }

  func validate(_ s: Session) throws {
    guard start >= 0, end <= s.frames, start < end, (-60...0).contains(trim),
      !reviewOnly || (s.backing == nil && edits.isEmpty),
      donor.map({ (0..<s.frames).contains($0) }) ?? true,
      Set(lines.map(\.id)).count == lines.count, Set(applied.map(\.id)).count == applied.count
    else { throw AudioError.changed }
    for row in lines {
      if let record = row.cause {
        guard let a = row.start, let b = row.end, a >= 0, b <= s.frames, a < b,
          record.isValid(
            layout: s.backing != nil ? .pair : (reviewOnly ? .master : .solo), range: a..<b,
            rate: s.rate)
        else { throw AudioError.changed }
      }
      if row.start == nil && row.end == nil { continue }
      guard let a = row.start, let b = row.end, a >= 0, b <= s.frames, a < b else {
        throw AudioError.changed
      }
    }
    try s.validate(edits)
  }
}

struct Project: Sendable {
  let session: Session
  var work: Work
  private struct Manifest: Codable {
    var version: Int
    var voiceHash: String
    var musicHash: String?
    var work: Work
  }
  static func hash(_ data: Data) -> String {
    SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
  }
  static func make(voice: URL, backing: URL?, review: Bool = false) throws -> Project {
    let v = try Wave(url: voice)
    let b = try backing.map { try Wave(url: $0) }
    guard b?.sourceData != v.sourceData else { throw AudioError.role }
    let s = try Session(voice: v, backing: b)
    guard s.frames >= s.rate / 10 else { throw AudioError.length }
    let w = Work(
      title: voice.deletingPathExtension().lastPathComponent, reviewOnly: review,
      start: 0, end: min(s.frames, s.rate))
    return Project(session: s, work: w)
  }

  var estimate: Int64 {
    Int64(session.voice.sourceData.count) + Int64(session.backing?.sourceData.count ?? 0)
      + Int64((try? JSONEncoder().encode(work).count) ?? 0) + 4096
  }
  func save(to url: URL, available: Int64? = nil) throws {
    let fm = FileManager.default
    try work.validate(session)
    guard url.isFileURL, !fm.fileExists(atPath: url.path) else { throw AudioError.exists }
    try DiskSpace.check(url, needed: estimate, available: available)
    let temp = url.deletingLastPathComponent().appendingPathComponent(".draft-" + UUID().uuidString)
    try fm.createDirectory(
      at: temp, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
    defer { if fm.fileExists(atPath: temp.path) { try? fm.removeItem(at: temp) } }
    let v = session.voice.sourceData
    let b = session.backing?.sourceData
    try v.write(to: temp.appendingPathComponent("voice.wav"), options: .withoutOverwriting)
    try b?.write(to: temp.appendingPathComponent("music.wav"), options: .withoutOverwriting)
    let manifest = Manifest(
      version: 5, voiceHash: Self.hash(v), musicHash: b.map(Self.hash), work: work)
    let body = try JSONEncoder().encode(manifest)
    guard body.count <= 8_000_000 else { throw AudioError.changed }
    try body.write(to: temp.appendingPathComponent("project.json"), options: .withoutOverwriting)
    try Task.checkCancellation()
    try fm.moveItem(at: temp, to: url)
  }

  // Only the auto-recovery copy uses this path. User snapshots are immutable.
  func updateRecovery(_ folder: URL) throws {
    try work.validate(session)
    let file = folder.appendingPathComponent("project.json")
    let properties = try file.resourceValues(forKeys: [
      .isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey,
    ])
    guard properties.isRegularFile == true, properties.isSymbolicLink != true,
      (properties.fileSize ?? .max) <= 8_000_000
    else { throw AudioError.changed }
    let old = try Data(contentsOf: file)
    guard old.count <= 8_000_000 else { throw AudioError.changed }
    var info = try JSONDecoder().decode(Manifest.self, from: old)
    guard (2...5).contains(info.version) else { throw AudioError.changed }
    func check(_ name: String, _ expected: Data, _ digest: String?) throws {
      let url = folder.appendingPathComponent(name)
      let attributes = try url.resourceValues(forKeys: [
        .isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey,
      ])
      guard attributes.isRegularFile == true, attributes.isSymbolicLink != true,
        attributes.fileSize == expected.count
      else { throw AudioError.changed }
      let data = try Data(contentsOf: url, options: .mappedIfSafe)
      guard data == expected, Self.hash(data) == digest else { throw AudioError.changed }
    }
    try check("voice.wav", session.voice.sourceData, info.voiceHash)
    if let b = session.backing {
      try check("music.wav", b.sourceData, info.musicHash)
    } else if info.musicHash != nil {
      throw AudioError.changed
    }
    info.version = 5
    info.work = work
    let body = try JSONEncoder().encode(info)
    guard body.count <= 8_000_000 else { throw AudioError.changed }
    try DiskSpace.check(file, needed: Int64(body.count))
    try Task.checkCancellation()
    try body.write(to: file, options: .atomic)
  }
  static func open(_ url: URL) throws -> Project {
    func member(_ name: String, limit: Int) throws -> URL {
      let p = url.appendingPathComponent(name)
      let r = try p.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey, .isSymbolicLinkKey])
      guard r.isRegularFile == true, r.isSymbolicLink != true, (r.fileSize ?? Int.max) <= limit
      else { throw AudioError.changed }
      return p
    }
    let file = try member("project.json", limit: 8_000_000)
    let info = try JSONDecoder().decode(Manifest.self, from: Data(contentsOf: file))
    guard (1...5).contains(info.version) else { throw AudioError.changed }
    let voice = try Wave(url: member("voice.wav", limit: 192_000_000))
    let music = try info.musicHash == nil ? nil : Wave(url: member("music.wav", limit: 192_000_000))
    guard hash(voice.sourceData) == info.voiceHash,
      music.map({ hash($0.sourceData) }) == info.musicHash
    else { throw AudioError.changed }
    guard music?.sourceData != voice.sourceData else { throw AudioError.role }
    let s = try Session(voice: voice, backing: music)
    guard s.frames >= s.rate / 10 else { throw AudioError.length }
    try info.work.validate(s)
    return Project(session: s, work: info.work)
  }
}

struct Preview: Sendable {
  let a, b: [[Float]]
  let start, rate: Int
  let delta: Double
  let monitorDB: Double

  static func make(
    _ session: Session, range: Range<Int>, work: Work, candidate: [Edit], mode: Monitor,
    comparison: [Edit] = []
  ) throws -> Preview {
    var left = try session.render(
      range, edits: work.edits + comparison, monitor: mode, gainDB: work.trim)
    var right = try session.render(
      range, edits: work.edits + candidate, monitor: mode, gainDB: work.trim)
    return paired(left: &left, right: &right, range: range, work: work, session: session)
  }

  static func original(_ session: Session, master: Wave, range: Range<Int>) throws -> Preview {
    guard master.rate == session.rate, master.frames == session.frames,
      master.channels == session.channels
    else { throw AudioError.mismatch }
    var left = try master.read(range)
    var right = try session.render(range, edits: [])
    let w = Work(
      title: "", start: range.lowerBound + range.count / 4, end: range.upperBound - range.count / 4)
    return paired(left: &left, right: &right, range: range, work: w, session: session)
  }
  private static func paired(
    left: inout [[Double]], right: inout [[Double]], range: Range<Int>, work: Work, session: Session
  ) -> Preview {
    var peak = 0.0
    var first = 0.0
    var second = 0.0
    let focus = (work.start..<work.end).clamped(to: range)
    for c in left.indices {
      for i in left[c].indices {
        peak = max(peak, abs(left[c][i]), abs(right[c][i]))
        if focus.contains(i + range.lowerBound) {
          first += left[c][i] * left[c][i]
          second += right[c][i] * right[c][i]
        }
      }
    }
    let scale = 0.72 / max(1, peak * 1.1)
    // Fade only the listening handles, never the saved PCM.
    let fade = min(session.rate / 200, range.count / 8)
    // Use the same short fade at song boundaries, even if a listening handle is missing.
    if fade > 0 {
      for c in left.indices {
        for i in 0..<fade {
          let w = 0.5 - 0.5 * cos(Double.pi * Double(i) / Double(fade))
          for j in [i, range.count - 1 - i] {
            left[c][j] *= w
            right[c][j] *= w
          }
        }
      }
    }
    let delta = first > 1e-12 && second > 1e-12 ? 10 * log10(second / first) : .nan
    return Preview(
      a: left.map { $0.map { Float($0 * scale) } }, b: right.map { $0.map { Float($0 * scale) } },
      start: range.lowerBound, rate: session.rate, delta: delta, monitorDB: 20 * log10(scale))
  }
}
