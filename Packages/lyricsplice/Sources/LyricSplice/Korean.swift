import Foundation

/// Transcript differences are navigation cues, never proof of a pronunciation error.
public struct SyllableChange: Sendable, Equatable {
  public enum Kind: String, Sendable {
    case onset, vowel, final, missing, added, repeated, replacement
  }
  public let offset: Int
  public let expected, heard: String
  public let kind: Kind
  public let negation, number: Bool
}

public enum Korean {
  public static func tokens(_ text: String) -> [Character] {
    normalized(text).0
  }
  private static let numerals = [
    "한": "1", "두": "2", "세": "3", "네": "4", "다섯": "5", "여섯": "6", "일곱": "7", "여덟": "8", "아홉": "9",
    "열": "10", "열한": "11", "열두": "12",
  ]
  private static func normalized(_ text: String) -> ([Character], Set<Int>) {
    let words = text.precomposedStringWithCanonicalMapping.lowercased().split {
      !$0.isLetter && !$0.isNumber
    }.map(String.init)
    var letters = [Character]()
    var negative = Set<Int>()
    let counters = ["시", "분", "개", "명", "번", "살", "잔", "장", "곡", "대"]
    func unit(_ suffix: String) -> Bool {
      counters.contains { u in
        suffix.hasPrefix(u)
          && [
            "", "에", "에는", "까지", "부터", "쯤", "이나", "이", "야", "예요", "이에요", "입니다", "가", "를", "을", "만",
            "도", "로", "에요", "은", "는",
          ].contains(String(suffix.dropFirst(u.count)))
      }
    }
    for (i, word) in words.enumerated() {
      let next = i + 1 < words.count ? words[i + 1] : ""
      var s = word
      if let n = numerals[word], unit(next) {
        s = n
      } else if word.count <= 10 {
        for (prefix, n) in numerals where word.hasPrefix(prefix) {
          let suffix = String(word.dropFirst(prefix.count))
          if unit(suffix) {
            s = n + suffix
            break
          }
        }
      }
      if ["안", "못", "아니", "아니야", "못해", "말아", "마세요"].contains(s)
        || ["않", "없", "아니었", "안왔", "못했", "말았"].contains(where: s.hasPrefix)
      {
        negative.formUnion(letters.count..<(letters.count + min(2, s.count)))
      }
      letters.append(contentsOf: s)
    }
    return (letters, negative)
  }
  static func parts(_ c: Character) -> (Int, Int, Int)? {
    guard c.unicodeScalars.count == 1, let scalar = c.unicodeScalars.first,
      (0xac00...0xd7a3).contains(Int(scalar.value))
    else { return nil }
    let index = Int(scalar.value) - 0xac00
    return (index / 588, (index / 28) % 21, index % 28)
  }
  static func kind(_ a: [Character], _ b: [Character], offset: Int, in full: [Character])
    -> SyllableChange.Kind
  {
    if a.isEmpty {
      if offset >= b.count && full[(offset - b.count)..<offset].elementsEqual(b) {
        return .repeated
      }
      return .added
    }
    if b.isEmpty { return .missing }
    guard a.count == 1, b.count == 1, let x = parts(a[0]), let y = parts(b[0]) else {
      return .replacement
    }
    if x.0 == y.0 && x.1 == y.1 { return .final }
    if x.0 == y.0 && x.2 == y.2 { return .vowel }
    if x.1 == y.1 && x.2 == y.2 { return .onset }
    return .replacement
  }
  /// Nil indicates insufficient evidence. Coordinates use normalized syllables.
  public static func changes(expected: String, heard: String) -> [SyllableChange]? {
    let (a, negA) = normalized(expected)
    let (b, negB) = normalized(heard)
    guard !a.isEmpty, !b.isEmpty, a.count <= 200, b.count <= 200 else { return nil }
    var table = Array(repeating: Array(repeating: 0, count: b.count + 1), count: a.count + 1)
    for i in a.indices.reversed() {
      for j in b.indices.reversed() {
        table[i][j] = a[i] == b[j] ? table[i + 1][j + 1] + 1 : max(table[i + 1][j], table[i][j + 1])
      }
    }
    var i = 0
    var j = 0
    var items = [SyllableChange]()
    while i < a.count || j < b.count {
      if i < a.count && j < b.count && a[i] == b[j] {
        i += 1
        j += 1
        continue
      }
      let start = i
      let other = j
      while (i < a.count || j < b.count) && !(i < a.count && j < b.count && a[i] == b[j]) {
        if j >= b.count || (i < a.count && table[i + 1][j] >= table[i][j + 1]) {
          i += 1
        } else {
          j += 1
        }
      }
      let x = Array(a[start..<i])
      let y = Array(b[other..<j])
      let delta = x + y
      let number = delta.contains(where: { $0.isNumber })
      let negation =
        (start..<i).contains(where: negA.contains) || (other..<j).contains(where: negB.contains)
      items.append(
        SyllableChange(
          offset: start, expected: String(x), heard: String(y),
          kind: kind(x, y, offset: start, in: a), negation: negation, number: number))
    }
    return items
  }
}

public struct AuditionAdvice: Sendable {
  public enum Action: Sendable { case keep, listen, verifyVocal, reviewTake, preview }
  public enum Reason: Sendable { case insufficient, noStems, complex, overlap, quiet, vocalClear }
  public let reason: Reason?
  public let action: Action
  public let range: Range<Int>
  public let edit: Edit?
  public let levelDifference: Double?
}

extension Session {
  /// The time estimate is proportional to the lyric length unless the editor marks a precise window.
  public func suggest(
    expected: String, mix: String, voiceReading: String?, line: Range<Int>,
    marked: Range<Int>? = nil, existing: [Edit] = []
  ) throws -> AuditionAdvice {
    guard line.lowerBound >= 0, line.upperBound <= frames, line.count >= 8, line.count <= rate * 15
    else { throw AudioError.selection }
    try validate(existing)
    var span = line
    func decision(
      _ a: AuditionAdvice.Action, _ edit: Edit? = nil, _ db: Double? = nil,
      reason: AuditionAdvice.Reason? = nil
    ) -> AuditionAdvice {
      .init(reason: reason, action: a, range: span, edit: edit, levelDifference: db)
    }
    guard let changes = Korean.changes(expected: expected, heard: mix) else {
      return decision(.listen, reason: .insufficient)
    }
    guard let change = changes.first else { return decision(.keep) }
    let n = Korean.tokens(expected).count
    if let marked {
      guard line.lowerBound <= marked.lowerBound, marked.upperBound <= line.upperBound,
        marked.count >= 8
      else { throw AudioError.selection }
      span = marked
    } else {
      let idx = min(change.offset, n - 1)
      let center = line.lowerBound + line.count * (idx * 2 + 1) / (n * 2)
      let half = min(rate / 3, max(rate / 8, line.count / (n * 2) + rate / 16))
      span = max(line.lowerBound, center - half)..<min(line.upperBound, center + half)
    }
    guard backing != nil else { return decision(.listen, reason: .noStems) }
    guard let reading = voiceReading, let solo = Korean.changes(expected: expected, heard: reading)
    else { return decision(.verifyVocal) }
    guard solo.isEmpty else { return decision(.reviewTake) }
    guard changes.count == 1, change.kind != .repeated, change.kind != .added,
      change.expected.count <= 2, change.heard.count <= 2
    else { return decision(.listen, reason: .complex) }
    if existing.contains(where: { $0.enabled && span.overlaps($0.start..<$0.end) }) {
      return decision(.listen, reason: .overlap)
    }
    func power(_ mode: Monitor) throws -> Double {
      let x = try render(span, edits: [], monitor: mode)
      var value = 0.0
      for c in x { for v in c { value += v * v } }
      return value / Double(x.count * span.count)
    }
    let v = try power(.voice)
    let b = try power(.backing)
    guard v > 1e-8, b > 1e-8 else { return decision(.listen, reason: .quiet) }
    let db = 10 * log10(v / b)
    guard db < 0 else { return decision(.listen, nil, db, reason: .vocalClear) }
    let candidate = Edit(.backing, span.lowerBound, span.upperBound, db: -2)
    try validate(existing + [candidate])
    return decision(.preview, candidate, db)
  }
}
