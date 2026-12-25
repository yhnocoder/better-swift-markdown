import Testing
import TypesetCore

struct ParagraphLinesTests {
  private let spacing = LineGoal.evenSpacing(gapStretch: 2, looseLineLimit: 0.16, fillsLastLine: false)

  private func words(_ widths: [Double], space: Double = 3) -> [LineSegment] {
    widths.map { LineSegment(width: $0 + space, widthAtLineEnd: $0, gaps: 1) }
  }

  private func ends(
    _ segments: [LineSegment], _ goal: LineGoal, previousFitness: LineFitness? = nil, width: (Int) -> Double
  ) -> [Int] {
    ParagraphLines(segments, goal: goal, previousFitness: previousFitness, lineWidth: width).lines
      .map(\.segments.upperBound)
  }

  private func naturalWidth(_ segments: ArraySlice<LineSegment>) -> Double {
    segments.dropLast().reduce(0) { $0 + $1.width } + (segments.last?.widthAtLineEnd ?? 0)
  }

  private func everyWayToBreak(_ count: Int) -> [[Int]] {
    (0..<(1 << (count - 1))).map { mask in (1..<count).filter { mask & (1 << ($0 - 1)) != 0 } + [count] }
  }

  @Test(arguments: [
    LineGoal.fullLines, .evenWidths, .evenSpacing(gapStretch: 2, looseLineLimit: 0.16, fillsLastLine: true),
  ])
  func aParagraphThatFitsIsOneLine(_ goal: LineGoal) {
    #expect(ends(words([10, 10, 10]), goal) { _ in 100 } == [3])
    #expect(ends([], goal) { _ in 100 } == [])
  }

  @Test func fullLinesTakeAsManySegmentsAsFit() {
    #expect(ends(words([40, 40, 14, 40, 40]), .fullLines) { _ in 100 } == [3, 5])
  }

  @Test func spaceAfterALinesLastWordDoesNotCount() {
    #expect(ends(words([48, 49, 10]), .fullLines) { _ in 100 } == [2, 3])
    #expect(ends(words([48, 49, 10]), spacing) { _ in 100 } == [2, 3])
  }

  @Test func fullLinesBreakInsideAWordOnlyWhenNothingElseFits() {
    var segments = words([60]) + words([40, 40, 40], space: 0)
    segments[1].breakAfter = .insideWord
    segments[2].breakAfter = .insideWord
    #expect(ends(segments, .fullLines) { _ in 100 } == [1, 3, 4])
  }

  @Test func everyLineFitsAndEverySegmentIsSetOnce() {
    var random = SeededRandom()
    for _ in 0..<200 {
      let segments = words(
        (0..<Int.random(in: 1...40, using: &random)).map { _ in .random(in: 2...60, using: &random) })
      for goal in [.fullLines, .evenWidths, spacing] {
        let lines = ParagraphLines(segments, goal: goal) { $0 == 0 ? 80 : 100 }.lines
        #expect(lines.flatMap { Array($0.segments) } == Array(segments.indices))
        for (i, line) in lines.enumerated() {
          #expect(naturalWidth(segments[line.segments]) <= (i == 0 ? 80 : 100) + 1e-6)
        }
      }
    }
  }

  @Test func evenWidthsAreTheMostEvenOfTheFewestLines() {
    var random = SeededRandom()
    for _ in 0..<60 {
      let segments = words((0..<9).map { _ in .random(in: 10...50, using: &random) })
      let unevenness = { (ends: [Int]) -> (Int, Double)? in
        let widths = zip([0] + ends, ends).map { naturalWidth(segments[$0..<$1]) }
        guard widths.allSatisfy({ $0 <= 100 }) else { return nil }
        return (ends.count, widths.reduce(0) { $0 + (100 - $1) * (100 - $1) })
      }
      let best = everyWayToBreak(9).compactMap(unevenness).min { $0 < $1 }!
      let found = unevenness(ends(segments, .evenWidths) { _ in 100 })!
      #expect(found.0 == best.0 && abs(found.1 - best.1) < 1e-6)
    }
  }

  @Test func evenSpacingAvoidsALooseLineThatFullLinesLeave() {
    let segments = words([30, 30, 20, 60, 34, 60, 30])
    let loosest = { (ends: [Int]) in
      zip([0] + ends, ends).dropLast().map { 100 - naturalWidth(segments[$0..<$1]) }.max()!
    }
    let full = ends(segments, .fullLines) { _ in 100 }
    let even = ends(segments, spacing) { _ in 100 }
    #expect(loosest(even) <= loosest(full))
  }

  @Test func aTooLooseLineIsTakenBeforeABreakInsideAWord() {
    var segments = words([50]) + words([45, 45], space: 0) + words([20])
    segments[1].breakAfter = .insideWord
    #expect(ends(segments, spacing) { _ in 100 } == [1, 3, 4])
  }

  @Test func severalSlightlyLooseLinesAreBetterThanOneNearlyEmptyLine() {
    let segments = words([40, 32, 15, 60, 45, 30, 70, 20])
    let lines = ParagraphLines(segments, goal: spacing) { _ in 100 }.lines
    #expect(lines.dropLast().allSatisfy { naturalWidth(segments[$0.segments]) > 50 })
  }

  @Test func aSegmentWiderThanTheLineHasALineOfItsOwn() {
    for goal in [.fullLines, .evenWidths, spacing] {
      #expect(ends(words([20, 150, 20]), goal) { _ in 100 } == [1, 2, 3])
    }
  }

  @Test func hyphensAreUsedOnlyWhereTheyHelp() {
    var helpful = words([40, 25, 30, 90, 20])
    helpful[1] = LineSegment(width: 25, widthAtLineEnd: 30, breakAfter: .hyphen)
    #expect(ends(helpful, spacing) { _ in 100 }.first != 2)
    var needed = words([60, 37, 60, 90, 20])
    needed[1] = LineSegment(width: 32, widthAtLineEnd: 37, breakAfter: .hyphen)
    #expect(ends(needed, spacing) { _ in 100 }.first == 2)
  }

  @Test func theRestOfAParagraphBreaksAsItDidInTheWhole() {
    var random = SeededRandom()
    for _ in 0..<100 {
      let segments = words((0..<30).map { _ in .random(in: 5...40, using: &random) })
      let whole = ParagraphLines(segments, goal: spacing) { _ in 100 }.lines
      guard whole.count > 2 else { continue }
      let from = whole[1].segments.upperBound
      let rest = ParagraphLines(
        Array(segments[from...]), goal: spacing, previousFitness: whole[1].fitness
      ) { _ in 100 }.lines
      #expect(rest.map { $0.segments.lowerBound + from } == whole[2...].map(\.segments.lowerBound))
    }
  }
}

private struct SeededRandom: RandomNumberGenerator {
  private var state: UInt64 = 0x9E37_79B9_7F4A_7C15

  mutating func next() -> UInt64 {
    state ^= state << 13
    state ^= state >> 7
    state ^= state << 17
    return state
  }
}
