import Foundation
import LyricSplice
import Testing

@testable import MusicStudio

@Test func compareText() {
  #expect(
    LyricCheck.report(expected: "오늘은 안 왔어", heard: "오늘은 왔어").first?.contains("‘안’ 누락") == true)
  #expect(LyricCheck.report(expected: "열한 시", heard: "열두 시").first?.contains("숫자") == true)
  #expect(LyricCheck.report(expected: "비가 와", heard: "비가가 와").first?.contains("추가") == true)
  #expect(
    LyricCheck.report(expected: "노래야".decomposedStringWithCanonicalMapping, heard: "노래 야!").first?
      .contains("일치") == true)
  #expect(LyricCheck.report(expected: "의미", heard: "").first?.contains("불명확") == true)
}

// Opt-in, generated speech only. No downloaded model or network fallback.
@Test(.enabled(if: ProcessInfo.processInfo.environment["STUDIO_TEST_SPEECH"] != nil))
func speechAsset() async throws {
  let path = try #require(ProcessInfo.processInfo.environment["STUDIO_TEST_SPEECH"])
  let s = try Session(voice: Wave(url: URL(fileURLWithPath: path)))
  let text = try await Hearing.listen(s, range: 0..<s.frames, monitor: .voice)
  #expect(text.contains("우산"))
  #expect(text.contains("오늘"))
}
