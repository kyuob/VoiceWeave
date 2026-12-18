import Foundation
import Darwin
import LyricSplice
import Observation

// Retained only to check pre-0.5 study records. Not linked into the Mac editor.
@testable import MusicStudio

struct ListeningItem: Codable, Sendable {
  let id: UUID
  let sha256: String
  let question: String
}
struct TrialPlan: Codable, Sendable {
  let id: UUID
  let practice: Bool
  let rows: [ListeningItem]
}
struct Reply: Codable, Sendable {
  var item: UUID
  var text: String?
  var meaning: String?
  var artifact: Bool?
  var interrupted = false
}
struct Ballot: Codable, Sendable {
  let plan: UUID
  let hash: String
  var completed = [Reply]()
  var current: Reply?
}
enum TrialIssue: String, LocalizedError {
  case invalid = "시험 자료와 응답 순서가 일치하지 않습니다. 진행자에게 알려 주세요."
  case locked = "다른 창에서 이 시험을 사용하고 있습니다."
  case playback = "재생이 중단됐습니다. 진행자에게 알려 주세요."
  var errorDescription: String? { rawValue }
}

@MainActor @Observable final class Trial: Identifiable {
  let folder: URL
  let plan: TrialPlan
  private let lock: FileHandle
  private(set) var ballot: Ballot
  var answer = ""
  var playing = false
  var error: String?
  @ObservationIgnored let player = Player()
  @ObservationIgnored var clock: Task<Void, Never>?
  var index: Int { ballot.completed.count }
  var ended: Bool { index >= plan.rows.count }
  var listening: Bool { ballot.current != nil && ballot.current?.text == nil }
  var question: String? { !ended && ballot.current?.text != nil ? plan.rows[index].question : nil }
  private static func read(_ url: URL, limit: Int) throws -> Data {
    let r = try url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
    guard r.isRegularFile == true, r.isSymbolicLink != true, (r.fileSize ?? Int.max) <= limit else {
      throw TrialIssue.invalid
    }
    return try Data(contentsOf: url)
  }
  init(folder: URL) throws {
    self.folder = folder
    let fd = Darwin.open(folder.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW)
    guard fd >= 0 else { throw TrialIssue.invalid }
    guard flock(fd, LOCK_EX | LOCK_NB) == 0 else {
      Darwin.close(fd)
      throw TrialIssue.locked
    }
    self.lock = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
    let data = try Self.read(folder.appendingPathComponent("plan.json"), limit: 128_000)
    let p = try JSONDecoder().decode(TrialPlan.self, from: data)
    guard p.rows.count == 24, Set(p.rows.map(\.id)).count == 24,
      p.rows.allSatisfy({ !$0.question.isEmpty && $0.sha256.count == 64 })
    else { throw TrialIssue.invalid }
    plan = p
    let target = folder.appendingPathComponent("responses.json")
    let fingerprint = Project.hash(data)
    var record = Ballot(plan: p.id, hash: fingerprint)
    if FileManager.default.fileExists(atPath: target.path) {
      record = try JSONDecoder().decode(Ballot.self, from: Self.read(target, limit: 512_000))
      guard record.hash == fingerprint, record.plan == p.id, record.completed.count <= 24 else {
        throw TrialIssue.invalid
      }
      for (i, r) in record.completed.enumerated() {
        guard r.item == p.rows[i].id, r.text != nil, r.artifact != nil, r.meaning != nil else {
          throw TrialIssue.invalid
        }
      }
      if let pending = record.current {
        guard record.completed.count < 24, pending.item == p.rows[record.completed.count].id else {
          throw TrialIssue.invalid
        }
        // A crash after starting a trial must not give the participant another listen.
        if pending.text == nil { record.current?.interrupted = true }
      }
    }
    self.ballot = record
  }
  private func commit(_ next: Ballot) throws {
    let target = folder.appendingPathComponent("responses.json")
    let data = try JSONEncoder().encode(next)
    guard data.count <= 512_000 else { throw TrialIssue.invalid }
    try data.write(to: target, options: .atomic)
    ballot = next
  }
  func begin() throws -> Preview {
    guard !playing, !ended, ballot.current == nil else { throw TrialIssue.invalid }
    let url = folder.appendingPathComponent(String(format: "%02d.wav", index + 1))
    let data = try Self.read(url, limit: 5_000_000)
    let row = plan.rows[index]
    guard Project.hash(data) == row.sha256 else { throw TrialIssue.invalid }
    let v = try Wave(data: data)
    guard v.frames >= v.rate / 2, v.frames <= v.rate * 15 else { throw TrialIssue.invalid }
    let pcm = try v.read(0..<v.frames).map { $0.map { Float($0 * 0.70) } }
    var next = ballot
    next.current = Reply(item: row.id)
    try commit(next)
    return Preview(a: pcm, b: pcm, start: 0, rate: v.rate, delta: 0, monitorDB: 20 * log10(0.70))
  }
  func freeze(_ text: String) throws {
    guard !playing, listening, text.count <= 256,
      !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    else { throw TrialIssue.invalid }
    var next = ballot
    next.current?.text = text
    try commit(next)
  }
  func complete(meaning: String, artifact: Bool) throws {
    guard !playing, !ended, var r = ballot.current, r.text != nil,
      ["yes", "no", "unknown"].contains(meaning)
    else { throw TrialIssue.invalid }
    var next = ballot
    r.meaning = meaning
    r.artifact = artifact
    next.completed.append(r)
    next.current = nil
    try commit(next)
    answer = ""
  }
  func play() {
    do {
      let p = try begin()
      try player.play(p, b: false, repeats: false)
      playing = true
      clock = Task { [weak self] in
        while !Task.isCancelled {
          try? await Task.sleep(for: .milliseconds(30))
          guard let self, !Task.isCancelled else { return }
          if player.loop?.status.3 == true {
            player.stop()
            playing = false
            return
          }
          if !player.running {
            interrupt()
            return
          }
        }
      }
    } catch {
      if ballot.current != nil { interrupt() }
      self.error = error.localizedDescription
    }
  }
  private func interrupt() {
    player.stop()
    playing = false
    var next = ballot
    next.current?.interrupted = true
    do {
      try commit(next)
      error = TrialIssue.playback.localizedDescription
    } catch { self.error = error.localizedDescription }
  }
  func close() {
    clock?.cancel()
    if playing { interrupt() }
    player.stop()
  }
}
