import LyricSplice
import Testing

private let ref = "아직 안 나와"
private let wrong = "아직 나와"
private func evaluate(
  _ p: RecognitionPasses, _ evidence: AudioEvidence,
  _ layout: LyricDiagnosis.Layout = .pair, probe: Bool = false
) -> LyricDiagnosis {
  .assessAudio(expected: ref, layout: layout, passes: p, evidence: evidence, probeAvailable: probe)
}

@Test func automatedPronunciationRequiresIndependentVoice() {
  var p = RecognitionPasses(main: wrong, voice: wrong)
  let e = AudioEvidence(main: .clear, voice: .clear)
  #expect(evaluate(p, e).cause == .uncertain)
  p.voiceAlternate = wrong
  #expect(evaluate(p, e).cause == .pronunciation)
  p.alternate = ref
  #expect(evaluate(p, e).cause == .uncertain)
  #expect(
    evaluate(.init(main: wrong, alternate: wrong), .init(main: .clear), .solo).cause
      == .pronunciation)
  #expect(
    evaluate(.init(main: wrong, alternate: wrong), .init(main: .clear), .master).cause == .uncertain
  )
  #expect(
    evaluate(.init(main: wrong, alternate: ref), .init(main: .clear), .master).cause == .uncertain)
}
@Test func acousticControlRequired() {
  let e = AudioEvidence(main: .masked, voice: .clear, control: .masked, quieter: .clear)
  var p = RecognitionPasses(main: wrong, voice: ref, control: wrong, quieter: ref)
  #expect(evaluate(p, e, probe: true).cause == .masking)
  #expect(evaluate(p, e).cause == .uncertain)
  var other = e
  other.quieter = .ambiguous
  #expect(evaluate(p, other, probe: true).cause == .uncertain)
  other = e
  other.main = .clear
  #expect(evaluate(p, other, probe: true).cause == .uncertain)
  p.control = ref
  #expect(evaluate(p, e, probe: true).cause == .uncertain)
}
@Test func recognitionUsesDirectAudio() {
  let p = RecognitionPasses(main: ref, alternate: wrong)
  #expect(evaluate(p, .init(main: .clear), .master).cause == .recognition)
  #expect(evaluate(p, .init(main: .ambiguous), .master).cause == .uncertain)
  #expect(evaluate(.init(main: ref), .init(main: .clear), .master).cause == .match)
  #expect(evaluate(.init(main: ""), .init(main: .noVoice), .master).cause == .uncertain)
  #expect(
    evaluate(.init(main: ref, voice: wrong), .init(main: .clear, voice: .clear)).cause == .uncertain
  )
}
@Test func guardComplexKoreanChanges() {
  for (target, heard) in [("나의 집", "나에 집"), ("아직 안 나와", "누구야"), ("가요", "가요요"), ("우리", "we")] {
    let r = LyricDiagnosis.assessAudio(
      expected: target, layout: .solo,
      passes: .init(main: heard, alternate: heard), evidence: .init(main: .clear),
      probeAvailable: false)
    #expect(r.cause == .uncertain)
  }
}
