import Foundation
import LyricSplice
import Testing

@testable import MusicStudio

private let dummy = "synthetic-test-only"
private let lyric = "아직 안 나와"
private let other = "아직 나와"
private func response(
  _ words: String, _ quality: String, model: String = Astra.model, state: String = "completed"
) throws -> Data {
  let content = try JSONSerialization.data(withJSONObject: ["words": words, "quality": quality])
  let message: [String: Any] = [
    "type": "message", "role": "assistant", "status": "completed",
    "content": [["type": "output_text", "text": String(decoding: content, as: UTF8.self)]],
  ]
  return try JSONSerialization.data(withJSONObject: [
    "model": model, "status": state, "output": [["type": "reasoning"], message],
  ])
}
private func permit(_ line: Line, layout: LyricDiagnosis.Layout = .pair) throws -> AudioPermit {
  try AudioPermit(line: line, rate: 48000, layout: layout, consent: true, token: dummy)
}
private func audio(_ q: URLRequest) throws -> Data {
  #expect(q.url?.absoluteString == "https://api.openai.com/v1/responses")
  #expect(q.httpMethod == "POST")
  #expect(q.value(forHTTPHeaderField: "Authorization") == "Bearer " + dummy)
  let data = try #require(q.httpBody)
  let text = String(decoding: data, as: UTF8.self)
  #expect(!text.contains(lyric) && !text.contains(dummy) && !text.contains("previous_response_id"))
  let o = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
  #expect(o["store"] as? Bool == false && o["model"] as? String == "gpt-6.3-astra")
  let items = try #require(o["input"] as? [[String: Any]])
  let parts = try #require(items.first?["content"] as? [[String: String]])
  #expect(items.count == 1 && parts.count == 2)
  #expect(parts.first?["type"] == "input_audio" && parts.last?["text"] == Astra.prompt)
  let url = try #require(parts.first?["audio_url"])
  let prefix = "data:audio/wav;base64,"
  #expect(url.hasPrefix(prefix))
  return try #require(Data(base64Encoded: String(url.dropFirst(prefix.count))))
}

private actor Queue {
  var clips: [Data] = []
  var steps: [(String, String)]
  init(_ replies: [(String, String)]) { steps = replies }
  func send(_ q: URLRequest) throws -> (Data, Int) {
    clips.append(try audio(q))
    guard !steps.isEmpty else { throw AstraFailure.transport }
    let (w, k) = steps.removeFirst()
    return (try response(w, k), 200)
  }
}

@Test func blindStemRequestsAndRecovery() async throws {
  let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  defer { try? FileManager.default.removeItem(at: root) }
  var p = try project(at: root)
  let s = try Session(voice: #require(p.session.backing), backing: p.session.voice)
  p = Project(session: s, work: p.work)
  let row = Line(text: lyric, start: 1800, end: 87001)
  let q = Queue([(other, "masked"), (lyric, "clear"), (other, "masked"), (lyric, "clear")])
  let result = try await Astra.scan(
    s, row: row, layout: .pair, permit: permit(row),
    transmit: { try await q.send($0) }, local: { _, _, _ in throw HearingError.unsupported })
  #expect(result.diagnosis(lyric).reason == .machineMasking && result.partial)
  let clips = await q.clips
  try #require(clips.count == 4)
  #expect(clips[0] == clips[2] && clips[0] != clips[1] && clips[0] != clips[3])
  let source = try Wave(data: clips[0])
  #expect(source.frames == 85201 && source.bits == 24)
  let a = try source.read(0..<source.frames)[0]
  let b = try Wave(data: clips[3]).read(0..<source.frames)[0]
  let span = try #require(result.probe)
  #expect(a.prefix(span.lowerBound - 1800) == b.prefix(span.lowerBound - 1800))
  #expect(a.suffix(87001 - span.upperBound) == b.suffix(87001 - span.upperBound))
  p.work.lines = [row]
  p.work.lines[0].cause = result
  let url = root.appendingPathComponent("test.lyricstudio")
  try p.save(to: url)
  let saved = try Project.open(url)
  #expect(saved.work == p.work && saved.work.edits.isEmpty)
  let body = try String(contentsOf: url.appendingPathComponent("project.json"), encoding: .utf8)
  #expect(!body.contains(dummy) && !body.contains("base64"))
  var tampered = result
  tampered.notes.mix = .different
  #expect(!tampered.isValid(layout: .pair, range: 1800..<87001, rate: s.rate))
}

@Test func noListenerOrHiddenFallback() async throws {
  let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  defer { try? FileManager.default.removeItem(at: root) }
  let s = try project(at: root, review: true).session
  var row = Line(text: lyric, start: 0, end: 96000)
  row.cause = CauseRecord(layout: .solo)
  row.cause?.notes.intended = true
  let q = Queue([(other, "clear"), (lyric, "clear"), ("", "noVoice")])
  let a = try await Astra.scan(
    s, row: row, layout: .solo, permit: permit(row, layout: .solo),
    transmit: { try await q.send($0) }, local: { _, _, _ in other })
  #expect(a.diagnosis(lyric).cause == .pronunciation && a.notes == ListeningNotes())
  let b = try await Astra.scan(
    s, row: row, layout: .master, permit: permit(row, layout: .master),
    transmit: { try await q.send($0) }, local: { _, _, _ in other })
  #expect(b.diagnosis(lyric).cause == .recognition)
  let c = try await Astra.scan(
    s, row: row, layout: .master, permit: permit(row, layout: .master),
    transmit: { try await q.send($0) }, local: { _, _, _ in lyric })
  #expect(c.diagnosis(lyric).cause == .uncertain)
  #expect(await q.clips.count == 3)
}

@Test func consentAndInvalidInputs() async throws {
  let row = Line(text: lyric, start: 0, end: 96000)
  #expect(throws: AstraFailure.consent) {
    try AudioPermit(line: row, rate: 48000, layout: .solo, consent: false, token: dummy)
  }
  #expect(throws: AstraFailure.credentials) {
    try AudioPermit(line: row, rate: 48000, layout: .solo, consent: true, token: "\r\n" + dummy)
  }
  #expect(throws: HearingError.range) { try permit(Line(text: lyric, start: 0, end: 720001)) }
  let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  defer { try? FileManager.default.removeItem(at: root) }
  let s = try project(at: root, review: true).session
  let q = Queue([])
  let stale = Line(text: lyric, start: 0, end: 96000)
  await #expect(throws: AstraFailure.mismatch) {
    try await Astra.scan(
      s, row: stale, layout: .solo, permit: permit(row, layout: .solo),
      transmit: { try await q.send($0) })
  }
  #expect(await q.clips.isEmpty)
  await #expect(throws: CancellationError.self) {
    try await Astra.scan(
      s, row: row, layout: .solo, permit: permit(row, layout: .solo),
      transmit: { _ in throw CancellationError() })
  }
}

@Test func rejectBadAudioResponses() throws {
  for data in try [
    response(lyric, "clear", model: "other"), response(lyric, "clear", state: "incomplete"),
    response("", "clear"), response(lyric, "unknown"), response(lyric, "noVoice"), Data(),
  ] {
    #expect(throws: AstraFailure.incomplete) { try Astra.decode(data, status: 200) }
  }
  #expect(throws: AstraFailure.denied) { try Astra.decode(Data(), status: 401) }
  #expect(throws: AstraFailure.limited) { try Astra.decode(Data(), status: 429) }
  #expect(throws: AstraFailure.incomplete) { try Astra.decode(Data(), status: 307) }
}

@Test(.enabled(if: ProcessInfo.processInfo.environment["STUDIO_V4_FIXTURE"] != nil))
func earlierVotesAreNotEvidence() throws {
  let path = try #require(ProcessInfo.processInfo.environment["STUDIO_V4_FIXTURE"])
  let old = try Project.open(URL(fileURLWithPath: path))
  let row = try #require(old.work.lines.first)
  #expect(row.cause?.notes.mix == .different)
  #expect(row.cause?.diagnosis(row.text).cause == .uncertain)
}

@Test(.enabled(if: ProcessInfo.processInfo.environment["STUDIO_SYNTH_AUDIO"] != nil))
func syntheticRequestWAV() async throws {
  let path = try #require(ProcessInfo.processInfo.environment["STUDIO_SYNTH_AUDIO"])
  let s = try Session(voice: Wave(url: URL(fileURLWithPath: path)))
  let row = Line(text: lyric, start: 0, end: s.frames)
  let q = Queue([("", "ambiguous")])
  let r = try await Astra.scan(
    s, row: row, layout: .solo, permit: permit(row, layout: .solo),
    transmit: { try await q.send($0) })
  let bytes = try #require(await q.clips.first)
  #expect(try Wave(data: bytes).frames == s.frames)
  #expect(r.diagnosis(lyric).cause == .uncertain)
  if let target = ProcessInfo.processInfo.environment["STUDIO_SYNTH_EXPORT"] {
    try bytes.write(to: URL(fileURLWithPath: target), options: .withoutOverwriting)
  }
}
