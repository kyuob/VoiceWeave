import Foundation

/// Acoustic attribute of one blind, isolated audio request. No listener labels.
public struct AudioEvidence: Codable, Sendable, Equatable {
  public enum Quality: String, Codable, Sendable { case clear, masked, ambiguous, noVoice }
  public var main: Quality
  public var voice: Quality?
  public var control: Quality?
  public var quieter: Quality?
  public init(
    main: Quality, voice: Quality? = nil, control: Quality? = nil, quieter: Quality? = nil
  ) {
    self.main = main
    self.voice = voice
    self.control = control
    self.quieter = quieter
  }
}

extension LyricDiagnosis {
  /// Main, voice, control and quieter are fresh blind audio requests. Alternate
  /// values are optional independent local recognitions, never listener notes.
  public static func assessAudio(
    expected: String, layout: Layout, passes p: RecognitionPasses,
    evidence e: AudioEvidence, probeAvailable: Bool
  ) -> Self {
    func hold(_ reason: Reason) -> Self { .init(cause: .uncertain, reason: reason) }
    let target = Korean.tokens(expected)
    func read(_ text: String?) -> [Character]? {
      guard let text else { return nil }
      let t = Korean.tokens(text)
      return (1...200).contains(t.count) ? t : nil
    }
    guard (1...200).contains(target.count) else { return hold(.missing) }
    let pair = layout == .pair
    guard let m = read(p.main), e.main == .clear || e.main == .masked else {
      return hold(.acousticUnclear)
    }
    let v = read(p.voice)
    let alt = read(p.alternate)
    let isolated = read(p.voiceAlternate)
    if pair && (e.voice != .clear || v == nil) { return hold(.acousticUnclear) }
    if m == target {
      guard e.main == .clear else { return hold(.acousticUnclear) }
      if pair && v != target { return hold(.checkSource) }
      if (alt != nil && alt != target) || (pair && isolated != nil && isolated != target) {
        return .init(cause: .recognition, reason: .machineRecognition)
      }
      return .init(cause: .match, reason: .machineMatch)
    }
    guard let changes = Korean.changes(expected: expected, heard: String(m)),
      changes.count == 1, let delta = changes.first,
      delta.expected.count == 1, delta.heard.count <= 1,
      delta.kind != .repeated, delta.kind != .added,
      (delta.heard + delta.expected).unicodeScalars.allSatisfy({
        (0xAC00...0xD7A3).contains($0.value)
      })
    else { return hold(.complex) }
    if delta.expected == "의" && ["에", "이"].contains(delta.heard) { return hold(.possibleVariant) }
    if layout == .master { return hold(.mixOnly) }
    if pair && v == target {
      // A stem discrepancy alone also occurs with separation damage.
      guard probeAvailable, e.main == .masked, e.control == .masked, e.quieter == .clear,
        read(p.control) == m, read(p.quieter) == target
      else { return hold(.noRecheck) }
      guard alt == nil || alt == m, isolated == nil || isolated == target
      else { return hold(.conflict) }
      return .init(cause: .masking, reason: .machineMasking)
    }
    guard !probeAvailable, e.main == .clear else { return hold(.acousticUnclear) }
    guard !pair || v == m, alt == nil || alt == m, !pair || isolated == nil || isolated == m
    else { return hold(.conflict) }
    // Require a different recognizer on the exposed voice. Repeated calls to
    // the same model cannot establish that a pronunciation differs.
    guard (pair ? isolated : alt) == m else { return hold(.noRecheck) }
    return .init(cause: .pronunciation, reason: .machineDifference)
  }
}
