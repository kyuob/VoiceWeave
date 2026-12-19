import Foundation
import Testing
@testable import MusicStudio

@Test func koreanReadinessDoesNotAssumeDictation() {
  let ko = Locale(identifier: "ko_KR")
  let en = Locale(identifier: "en_US")
  #expect(SpeechReadiness.resolve(available: false, recognition: [ko], dictation: [ko]) == .unavailable)
  #expect(SpeechReadiness.resolve(available: true, recognition: [en], dictation: [ko]) == .missing)
  #expect(SpeechReadiness.resolve(available: true, recognition: [ko], dictation: [en]) == .primary)
  #expect(SpeechReadiness.resolve(available: true, recognition: [en, ko], dictation: [ko]) == .both)
}

@MainActor @Test func setupDoesNotChangeProject() {
  let s = Studio()
  let original = s.work
  for page in SetupPage.allCases {
    s.setup = page
    s.setup = nil
    #expect(s.work == original && s.session == nil && s.busy.isEmpty)
  }
}
