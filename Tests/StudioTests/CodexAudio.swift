import Foundation
import LyricSplice
import Testing

@testable import MusicStudio

@Test(.enabled(if: ProcessInfo.processInfo.environment["STUDIO_CODEX_CHECK"] == "1"))
func installedCodexAccountAndAudioSupport() async throws {
  try await CodexAudio.check()
}

@Test func codexDoesNotFallBackToPaidRequests() async throws {
  let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  defer { try? FileManager.default.removeItem(at: root) }
  let session = try project(at: root, review: true).session
  let line = Line(text: "목소리", start: 1200, end: 72000)
  let permit = try AudioPermit(line: line, rate: 48000, layout: .solo, consent: true)
  #expect(throws: AstraFailure.consent) {
    try AudioPermit(line: line, rate: 48000, layout: .solo, consent: false)
  }
  #expect(throws: AstraFailure.credentials) { try Astra.request(wav: Data(), permit: permit) }
  let rejectAPI: Astra.Send = { _ in
    Issue.record("The default route must never make a direct API request")
    throw AstraFailure.transport
  }
  let result = try await Astra.scan(
    session, row: line, layout: .solo, permit: permit, transmit: rejectAPI,
    codex: { data in
      let wave = try Wave(data: data)
      #expect(wave.frames == 70800 && wave.bits == 24)
      return AstraClip(words: "목소리", quality: .clear)
    }, local: { _, _, _ in "목소리" })
  #expect(result.passes.main == "목소리" && result.astra != nil)
  await #expect(throws: CodexFailure.login) {
    try await Astra.scan(
      session, row: line, layout: .solo, permit: permit, transmit: rejectAPI,
      codex: { _ in throw CodexFailure.login })
  }
  await #expect(throws: CancellationError.self) {
    try await Astra.scan(
      session, row: line, layout: .solo, permit: permit, transmit: rejectAPI,
      codex: { _ in throw CancellationError() })
  }
}

@MainActor @Test func codexIsTheInitialSelection() {
  let studio = Studio()
  #expect(studio.analysisConnection == .codex)
  studio.analysisConnection = .api
  #expect(Studio().analysisConnection == .codex)
}

// Use a private, scripted stdio peer. No inference, credentials or network.
private struct TestPeer {
  let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  var tool: URL { directory.appendingPathComponent("codex") }
  var requests: URL { directory.appendingPathComponent("messages") }
  init(account: String = "chatgpt", audio: Bool = true, status: String = "completed",
       reply: String = "answer", model: String = Astra.model) throws {
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
    let script = #"""
      #!/bin/sh
      out="$(dirname "$0")/messages"
      take() { IFS= read -r msg || exit 1; printf '%s\n' "$msg" >> "$out"; }
      take
      echo '{"id":1,"result":{}}'
      take
      take
      echo '{"id":2,"result":{"account":{"type":"\#(account)"}}}'
      take
      echo '{"id":3,"result":{"data":[{"model":"gpt-6.3-astra","inputModalities":["\#(audio ? "audio" : "text")"]}]}}'
      take
      echo '{"id":4,"result":{"model":"\#(model)","modelProvider":"openai","sandbox":{"type":"readOnly"},"thread":{"id":"thread"}}}'
      take
      echo '{"id":5,"result":{"turn":{"id":"turn"}}}'
      case '\#(reply)' in
        hang) take ;;
        tool) echo '{"id":55,"method":"item/commandExecution/requestApproval","params":{}}' ;;
        answer)
          echo '{"method":"item/completed","params":{"threadId":"other","turnId":"turn","item":{"type":"agentMessage","text":"ignored"}}}'
          printf '%s\n' '{"method":"item/completed","params":{"threadId":"thread","turnId":"turn","item":{"type":"agentMessage","phase":"final_answer","text":"{\"words\":\"안녕\",\"quality\":\"clear\"}"}}}'
          ;;
      esac
      echo '{"method":"turn/completed","params":{"threadId":"thread","turn":{"id":"turn","status":"\#(status)"}}}'
      """#
    try script.write(to: tool, atomically: true, encoding: .utf8)
    try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: tool.path)
  }
  func messages() throws -> [[String: Any]] {
    try Data(contentsOf: requests).split(separator: 10).map {
      try #require(JSONSerialization.jsonObject(with: $0) as? [String: Any])
    }
  }
  func clean() { try? FileManager.default.removeItem(at: directory) }
}

@Test func codexReadsOnlyAnApprovedClipAndFinalAnswer() async throws {
  let peer = try TestPeer()
  defer { peer.clean() }
  #expect(CodexAudio.executable(in: ["relative", peer.directory.path])?.path == peer.tool.path)
  let audio = Data(repeating: 55, count: 500_000)
  let result = try await CodexAudio.run(wav: audio, tool: peer.tool, limit: .seconds(5))
  #expect(result == AstraClip(words: "안녕", quality: .clear))
  let messages = try peer.messages()
  #expect(messages.compactMap { $0["method"] as? String } == [
    "initialize", "initialized", "account/read", "model/list", "thread/start", "turn/start",
  ])
  let start = try #require(messages[4]["params"] as? [String: Any])
  #expect(start["ephemeral"] as? Bool == true && start["sandbox"] as? String == "read-only")
  let temp = try #require(start["cwd"] as? String)
  #expect(!FileManager.default.fileExists(atPath: temp))
  let params = try #require(messages[5]["params"] as? [String: Any])
  let input = try #require(params["input"] as? [[String: String]])
  #expect(input == [
    ["type": "audio", "url": "data:audio/wav;base64," + audio.base64EncodedString()],
    ["type": "text", "text": Astra.prompt],
  ])
  #expect((params["outputSchema"] as? [String: Any])?["required"] as? [String] == ["words", "quality"])
}

@Test func codexChecksAccessBeforeSending() async throws {
  await #expect(throws: CodexFailure.missing) { try await CodexAudio.run(wav: Data(), tool: nil) }
  for (peer, error) in [
    (try TestPeer(account: "apiKey"), CodexFailure.login),
    (try TestPeer(audio: false), .unsupported),
    (try TestPeer(model: "different"), .unsupported),
  ] {
    defer { peer.clean() }
    await #expect(throws: error) { try await CodexAudio.run(wav: Data(), tool: peer.tool) }
    let requests = try peer.messages()
    #expect(!requests.contains { $0["method"] as? String == "turn/start" })
  }
}

@Test func codexRejectsIncompleteOrInteractiveResults() async throws {
  for peer in [try TestPeer(status: "failed"), try TestPeer(reply: "empty"), try TestPeer(reply: "tool")] {
    defer { peer.clean() }
    await #expect(throws: CodexFailure.failed) {
      try await CodexAudio.run(wav: Data(), tool: peer.tool, limit: .seconds(3))
    }
  }
  let peer = try TestPeer(reply: "hang")
  defer { peer.clean() }
  await #expect(throws: CodexFailure.timeout) {
    try await CodexAudio.run(wav: Data(), tool: peer.tool, limit: .milliseconds(400))
  }
  let task = Task { try await CodexAudio.run(wav: Data(), tool: peer.tool) }
  try await Task.sleep(for: .milliseconds(200))
  task.cancel()
  await #expect(throws: CancellationError.self) { try await task.value }
}
