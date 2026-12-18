import Foundation

/// All values describe the same unedited interval. A missing transcription
/// is missing evidence and never evidence of a dropped syllable.
public struct RecognitionPasses: Codable, Equatable, Sendable {
  public var main: String?
  public var alternate: String?
  public var voice: String?
  public var voiceAlternate: String?
  public var control: String?
  public var quieter: String?
  public init(
    main: String? = nil, alternate: String? = nil, voice: String? = nil,
    voiceAlternate: String? = nil, control: String? = nil, quieter: String? = nil
  ) {
    self.main = main
    self.alternate = alternate
    self.voice = voice
    self.voiceAlternate = voiceAlternate
    self.control = control
    self.quieter = quieter
  }
}

public struct ListeningNotes: Codable, Equatable, Sendable {
  public enum Heard: String, Codable, Sendable, CaseIterable {
    case unchecked, clear, unclear, different
  }
  public var mix: Heard = .unchecked
  public var voice: Heard = .unchecked
  public var intended = false
  public var sourceMismatch = false
  public init() {}
}

public struct LyricDiagnosis: Sendable, Equatable {
  public enum Layout: String, Codable, Sendable { case master, pair, solo }
  public enum Cause: Sendable {
    case match, recognition, masking, pronunciation, uncertain, accepted
  }
  public enum Reason: Sendable {
    case agrees, intended, checkSource, missing, complex, possibleVariant, conflict, mixOnly,
      noRecheck, unstable, heardClearly, isolatedClear, backingProbe, heardDifference,
      repeatedDifference, acousticUnclear, machineDifference, machineRecognition, machineMatch,
      machineMasking
  }
  public let cause: Cause
  public let reason: Reason

  /// Compares the same localized difference, never just the number of errors.
  /// An automated result is a listening hypothesis, not a corrective edit.
  public static func assess(
    expected: String, layout: Layout, passes p: RecognitionPasses,
    notes: ListeningNotes = .init(), probeAvailable: Bool = false
  ) -> Self {
    func result(_ kind: Cause, _ reason: Reason) -> Self { Self(cause: kind, reason: reason) }
    func hold(_ why: Reason) -> Self { result(.uncertain, why) }
    guard !notes.sourceMismatch else { return hold(.checkSource) }
    if notes.intended { return result(.accepted, .intended) }
    let target = Korean.tokens(expected)
    guard !target.isEmpty, target.count <= 200 else { return hold(.missing) }
    func read(_ text: String?) -> [Character]? {
      guard let text else { return nil }
      let t = Korean.tokens(text)
      return (1...200).contains(t.count) ? t : nil
    }
    let pair = layout == .pair
    let m = read(p.main)
    let b = read(p.alternate)
    let v = pair ? read(p.voice) : nil
    let w = pair ? read(p.voiceAlternate) : nil
    let q = pair && probeAvailable ? read(p.quieter) : nil
    let control = pair && probeAvailable ? read(p.control) : nil
    let mix = notes.mix
    let solo = pair ? notes.voice : .unchecked
    let heard = [m, b, v, w].compactMap { $0 }
    let errors = heard.filter { $0 != target }
    if mix == .clear && solo == .different { return hold(.checkSource) }
    if mix == .different && solo == .clear { return hold(.conflict) }
    let clearerAlone = mix == .unclear && solo == .clear
    if clearerAlone && q == nil { return hold(.isolatedClear) }
    if mix == .clear {
      guard !errors.isEmpty else { return result(.match, .agrees) }
      if pair && solo != .clear && [v, w].compactMap({ $0 }).contains(where: { $0 != target }) {
        return hold(.checkSource)
      }
      return result(.recognition, .heardClearly)
    }
    guard let m else { return hold(.missing) }
    if errors.isEmpty {
      guard mix == .unchecked && (solo == .unchecked || solo == .clear) else {
        return hold(.conflict)
      }
      return result(.match, .agrees)
    }
    // A full line cannot safely inherit conclusions from unrelated discrepancies.
    guard let wrong = errors.first, errors.allSatisfy({ $0 == wrong }),
      let delta = Korean.changes(expected: expected, heard: String(wrong)), delta.count == 1,
      let d = delta.first, d.expected.count == 1, d.heard.count <= 1,
      d.kind != .repeated, d.kind != .added,
      d.expected.first?.isHangulSyllable == true,
      d.heard.isEmpty || d.heard.first?.isHangulSyllable == true
    else { return hold(.complex) }
    if d.expected == "의" && (d.heard == "에" || d.heard == "이") { return hold(.possibleVariant) }
    if layout == .master { return hold(.mixOnly) }
    if mix == .different && (solo == .different || layout == .solo) {
      guard m == wrong, !pair || v == wrong, q == nil, b == nil || b == wrong,
        w == nil || w == wrong
      else { return hold(.conflict) }
      return result(.pronunciation, .heardDifference)
    }
    if probeAvailable && control != m { return hold(.conflict) }
    if mix == .different || solo == .different || solo == .unclear
      || (mix == .unclear && !clearerAlone)
    {
      return hold(.conflict)
    }
    let mixedDisagreement = b != nil && b != m && (b == target || m == target)
    let vocalDisagreement = v != nil && w != nil && v != w && (w == target || v == target)
    if mixedDisagreement || vocalDisagreement {
      if q == target || (pair && v == wrong && w == wrong) { return hold(.conflict) }
      return result(.recognition, .unstable)
    }
    guard pair else { return hold(.noRecheck) }
    guard let v else { return hold(.missing) }
    if m == target && v != target { return hold(.checkSource) }
    if m == wrong && v == target {
      if q == target && control == wrong
        && ((b == wrong && w == target)
          || (clearerAlone && (b == nil || b == wrong) && (w == nil || w == target)))
      {
        return result(.masking, .backingProbe)
      }
      return hold(.noRecheck)
    }
    if m == wrong && v == wrong && b == wrong && w == wrong {
      guard solo != .clear, q == nil || q == wrong else { return hold(.conflict) }
      return hold(.repeatedDifference)
    }
    return hold(.noRecheck)
  }
}

extension Character {
  fileprivate var isHangulSyllable: Bool {
    guard unicodeScalars.count == 1, let u = unicodeScalars.first else { return false }
    return (0xAC00...0xD7A3).contains(u.value)
  }
}
