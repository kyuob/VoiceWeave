import Foundation
import Testing

@testable import LyricSplice

@Test func koreanSignals() throws {
  func first(_ x: String, _ y: String) throws -> SyllableChange {
    try #require(Korean.changes(expected: x, heard: y)?.first)
  }
  #expect(try first("안 왔어", "왔어").negation)
  #expect(try first("못 가", "가").kind == .missing)
  #expect(try !first("편안한 밤", "편한 밤").negation)
  #expect(try !first("꿈이 시작돼", "꿈 시작돼").number)
  #expect(Korean.tokens("세 시에") == Korean.tokens("3시에"))
  #expect(try first("열한 시", "열두 시").number)
  #expect(try first("비가", "비가가").kind == .repeated)
  #expect(try first("밤", "맘").kind == .onset)
  #expect(try first("밤", "봄").kind == .vowel)
  #expect(try first("산", "상").kind == .final)
  #expect(Korean.changes(expected: "가", heard: "?") == nil)
  #expect(Korean.changes(expected: String(repeating: "아", count: 201), heard: "아") == nil)
}

@Test func koreanCueTable() {
  // Thirty positive and thirty negative phrase pairs, kept separate from listening data.
  let negatives = [
    "안", "못", "아니", "아니야", "못해", "말아", "마세요", "않아", "없어", "아니었어", "안왔어", "못했어", "말았어", "없네", "않지",
  ]
  let numbers = [
    "한 시", "두 시", "세 시", "네 시", "다섯 시", "여섯 명", "일곱 명", "여덟 번", "아홉 개", "열 살", "열한 시", "열두 시", "7시",
    "24명", "2장",
  ]
  for cue in negatives + numbers {
    let results = Korean.changes(expected: "오늘 " + cue + " 다시", heard: "오늘 다시") ?? []
    #expect(results.contains { negatives.contains(cue) ? $0.negation : $0.number }, "Missed \(cue)")
  }
  let ordinary = [
    "편안한", "안개", "안녕", "안쪽", "안경", "안부", "안전", "방안", "고안", "시안", "해안", "못자리", "연못", "골목", "한숨",
    "네가", "세상", "두근", "이제", "오늘", "삼촌", "하나뿐", "열차", "열매", "사랑", "그래서", "비가", "노래", "꿈이", "사이",
  ]
  for word in ordinary {
    let results = Korean.changes(expected: "우리 " + word + " 기억", heard: "우리 기억") ?? []
    #expect(
      !results.isEmpty && !results.contains { $0.negation || $0.number }, "False alarm \(word)")
  }
}

@Test func safeAudition() throws {
  func tone(_ x: Double) throws -> Wave {
    let samples = (0..<96000).map { x * sin(Double($0) * 0.1) }
    return try Wave(
      data: PCM24.header(rate: 48000, channels: 1, frames: 96000) + PCM24.encode([samples]))
  }
  let v = try tone(0.07)
  let b = try tone(0.2)
  let s = try Session(voice: v, backing: b)
  let phrase = "오늘은 안 왔어"
  let range = 0..<96000
  func check(
    _ sound: Session, _ heard: String = "오늘은 왔어", _ vocal: String? = "오늘은 안 왔어",
    _ marked: Range<Int>? = nil, _ prior: [Edit] = []
  ) throws -> AuditionAdvice {
    try sound.suggest(
      expected: phrase, mix: heard, voiceReading: vocal, line: range, marked: marked,
      existing: prior)
  }
  #expect(try check(s, phrase).action == .keep)
  #expect(try check(s, "오늘은 왔어", nil).action == .verifyVocal)
  #expect(try check(s, "오늘은 왔어", "오늘은 왔어").action == .reviewTake)
  #expect(try check(s, "오 안 와").reason == .complex)
  #expect(try check(Session(voice: v)).reason == .noStems)
  #expect(try check(Session(voice: b, backing: v)).reason == .vocalClear)
  #expect(try check(Session(voice: tone(0), backing: b)).reason == .quiet)
  let pick = try check(s, "오늘은 왔어", phrase, 40000..<49000)
  let edit = try #require(pick.edit)
  #expect(pick.action == .preview && edit.db == -2 && edit.method == .backing)
  #expect(edit.start == 40000 && edit.end == 49000)
  #expect(try check(s, "오늘은 왔어", phrase, 40000..<49000, [edit]).reason == .overlap)
  #expect(throws: AudioError.selection) { try check(s, "오늘은 왔어", phrase, 0..<99000) }
}
