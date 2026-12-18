import Foundation
import LyricSplice


// Retained only to check pre-0.5 study records. Not linked into the Mac editor.
@testable import MusicStudio

struct ComparisonKey: Equatable {
  struct Setting: Equatable {
    let method: LyricSplice.Method
    let start, end: Int
    let db: Double
    let source: Int?
    init(_ e: Edit) {
      method = e.method
      start = e.start
      end = e.end
      db = e.db
      source = e.source
    }
  }
  let region: Range<Int>
  let applied: [Edit]
  let baseline, candidate: [Setting]
  init(_ work: Work, _ a: [Edit], _ b: [Edit]) {
    region = work.start..<work.end
    applied = work.edits
    baseline = a.map(Setting.init)
    candidate = b.map(Setting.init)
  }
}
struct CreatorTiming {
  struct Record: Codable {
    var id = UUID()
    let importSeconds, loadSeconds: Double
    var comparisonSeconds, decisionSeconds: Double?
    var action: String?
    var assisted = false
  }
  let confirmed: Double
  var record: Record
  private var key: ComparisonKey?
  private var heard = 0
  init(start: Double, confirmed: Double, ready: Double) {
    self.confirmed = confirmed
    record = Record(importSeconds: confirmed - start, loadSeconds: ready - confirmed)
  }
  mutating func completed(
    _ mask: Int, for candidate: ComparisonKey,
    at time: Double = ProcessInfo.processInfo.systemUptime
  ) {
    guard record.comparisonSeconds == nil, record.action == nil, mask > 0, time >= confirmed else {
      return
    }
    if key != candidate {
      key = candidate
      heard = 0
    }
    heard |= mask
    if heard == 3 { record.comparisonSeconds = time - confirmed }
  }
  mutating func decide(_ action: String, at time: Double = ProcessInfo.processInfo.systemUptime) {
    guard record.action == nil, ["apply", "hold", "stop"].contains(action), time >= confirmed else {
      return
    }
    record.decisionSeconds = time - confirmed
    record.action = action
  }
}
