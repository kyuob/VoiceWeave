import Testing

@testable import LyricSplice

@Test func indexes() throws {
  let e = try Recipe.consonant(.borrow, at: 72000, rate: 48000, source: 200)
  #expect(e.count == 2)
  #expect(e[0].start == 55008)
  #expect(e[1].start == 69120)
}
