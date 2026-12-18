import Foundation

public enum Recipe {
  public static func consonant(
    _ method: Method, at frame: Int, rate: Int, source: Int? = nil,
    backing: Bool = true, backingDB: Double = -2
  ) throws -> [Edit] {
    guard method.consonant, [44100, 48000].contains(rate), (0...600 * rate).contains(frame) else {
      throw AudioError.selection
    }
    func offset(_ ms: Int) -> Int { frame + Int((Double(ms * rate) / 1000).rounded()) }
    var edits = [Edit]()
    if backing && backingDB != 0 {
      edits.append(Edit(.backing, offset(-354), offset(293), db: backingDB))
    }
    edits.append(Edit(method, offset(-60), offset(129), source: source))
    return edits
  }
}
