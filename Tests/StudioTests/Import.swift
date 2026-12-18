import Foundation
import Testing

@testable import MusicStudio

@Test func roleHints() {
  let voice = URL(fileURLWithPath: "/local/보컬.WAV")
  let music = URL(fileURLWithPath: "/local/instrumental.wav")
  #expect(ImportSelection.suggest([music, voice])?.voice == voice)
  #expect(ImportSelection.suggest([voice, music])?.music == music)
  #expect(ImportSelection.suggest([voice])?.review == true)
  #expect(ImportSelection.suggest([music, voice, music]) == nil)
  #expect(ImportSelection.suggest([URL(string: "https://example.org/sample.wav")!]) == nil)
}
