import Testing

@testable import LyricSplice

private let ref = "아직 안 나와"
private let wrong = "아직 나와"
private func check(
  _ p: RecognitionPasses, _ layout: LyricDiagnosis.Layout = .pair,
  _ notes: ListeningNotes = .init(), probe: Bool = false, expected: String = ref
) -> LyricDiagnosis {
  LyricDiagnosis.assess(
    expected: expected, layout: layout, passes: p, notes: notes, probeAvailable: probe)
}

@Test func classificationNeedsIndependentEvidence() {
  let a = RecognitionPasses(
    main: wrong, alternate: wrong, voice: ref, voiceAlternate: ref, control: wrong, quieter: ref)
  #expect(check(a, probe: true).cause == .masking)
  #expect(check(a).cause == .uncertain)
  var changed = a
  changed.control = ref
  #expect(check(changed, probe: true).cause == .uncertain)
  changed.control = nil
  #expect(check(changed, probe: true).cause == .uncertain)
  changed.control = wrong
  changed.quieter = wrong
  #expect(check(changed, probe: true).cause == .uncertain)
  changed.voiceAlternate = nil
  changed.quieter = ref
  #expect(check(changed, probe: true).cause == .uncertain)
  changed = a
  changed.alternate = ref
  #expect(check(changed, probe: true).cause == .uncertain)
  #expect(check(a, .master, probe: true).cause == .uncertain)
  #expect(check(a, .solo, probe: true).cause == .uncertain)
}

@Test func disagreementAndRecognition() {
  let m = RecognitionPasses(main: wrong, alternate: ref)
  #expect(check(m, .master).cause == .uncertain)
  #expect(check(m, .solo).cause == .recognition)
  #expect(check(.init(main: ref, alternate: wrong), .master).cause == .uncertain)
  #expect(check(.init(main: ref, alternate: ref), .master).cause == .match)
  #expect(check(.init(main: wrong, alternate: wrong), .master).cause == .uncertain)
  #expect(check(.init(main: wrong, alternate: "아직 다와"), .master).cause == .uncertain)
  #expect(check(.init(main: wrong, alternate: nil), .solo).cause == .uncertain)
  #expect(check(.init(main: "", alternate: wrong)).cause == .uncertain)
  #expect(check(.init(main: "..."), .master).cause == .uncertain)
}

@Test func sameDifferenceRequired() {
  let a = RecognitionPasses(main: wrong, alternate: wrong, voice: wrong, voiceAlternate: wrong)
  #expect(check(a).cause == .uncertain)
  #expect(check(a).reason == .repeatedDifference)
  var changed = a
  changed.voiceAlternate = nil
  #expect(check(changed).cause == .uncertain)
  changed.voiceAlternate = "아직 안 나"
  #expect(check(changed).cause == .uncertain)
  changed = a
  changed.main = ref
  changed.alternate = ref
  #expect(check(changed).reason == .checkSource)
  changed = a
  changed.quieter = ref
  #expect(check(changed, probe: true).cause == .uncertain)
  for (exp, other) in [
    ("나의 별", "나에 별"), ("안 와", "안 안 와"), ("하나 둘", "가라 물"), ("첫 눈", "첫 눈 눈"), ("세 시", "네 시"),
    ("AB", "AC"),
  ] {
    #expect(
      check(
        .init(main: other, alternate: other, voice: other, voiceAlternate: other), expected: exp
      ).cause == .uncertain)
  }
}

@Test func listenerEvidence() {
  var notes = ListeningNotes()
  let a = RecognitionPasses(main: wrong, alternate: wrong, voice: wrong, voiceAlternate: wrong)
  notes.mix = .clear
  #expect(check(a, .master, notes).cause == .recognition)
  #expect(check(a, .pair, notes).cause == .uncertain)
  notes.voice = .clear
  #expect(check(a, .pair, notes).cause == .recognition)
  notes.mix = .unclear
  #expect(check(.init(), .pair, notes).cause == .uncertain)
  #expect(check(.init(), .master, notes).cause == .uncertain)
  notes.mix = .different
  #expect(check(a, .pair, notes).cause == .uncertain)
  notes.voice = .different
  #expect(check(a, .pair, notes).cause == .pronunciation)
  notes.intended = true
  #expect(check(a, .pair, notes).cause == .accepted)
  notes.sourceMismatch = true
  #expect(check(a, .pair, notes).cause == .uncertain)
}
@Test func neverDiagnoseMaskingFromOnlyOneFile() {
  let responses: [String?] = [nil, wrong, ref, "아직 안 나"]
  for main in responses {
    for other in responses {
      for layout: LyricDiagnosis.Layout in [.master, .solo] {
        let r = check(
          .init(
            main: main, alternate: other, voice: ref, voiceAlternate: ref, control: wrong,
            quieter: ref), layout, probe: true)
        #expect(r.cause != .masking && r.cause != .pronunciation)
      }
    }
  }
}
