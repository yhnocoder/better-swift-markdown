import Testing
import TypesetCore

@Suite struct TableColumnsTests {
  func columns(
    _ natural: [Double], least: [Double]? = nil, available: Double = 400, given: [Double?] = [], leastTotal: Double = 0
  ) -> TableColumns {
    TableColumns(
      natural: natural, least: least ?? natural.map { _ in 0 }, minimum: 20, spacing: 17, available: available,
      given: given, leastGiven: 25, leastTotal: leastTotal)
  }

  func close(_ a: Double, _ b: Double) -> Bool { abs(a - b) < 1e-9 }

  @Test func columnsThatFitKeepTheirNaturalWidths() {
    let t = columns([50, 80])
    #expect(t.widths == [50, 80])
    #expect(t.total == 50 + 80 + 2 * 17 + 1)
  }

  @Test func aNarrowColumnTakesTheMinimum() {
    #expect(columns([5, 80]).widths == [20, 80])
  }

  @Test func columnsThatDoNotFitShrinkTowardsTheirLeast() {
    let t = columns([300, 300], least: [100, 60], available: 335)
    #expect(close(t.total, 335))
    #expect(t.widths[0] > 100 && t.widths[1] > 60)
    let kept = (t.widths[0] - 100) / 200
    #expect(close(kept, (t.widths[1] - 60) / 240))
  }

  @Test func aTableNeverGoesUnderItsLeastWidths() {
    let t = columns([300, 300], least: [200, 160], available: 335)
    #expect(t.widths == [200, 160])
    #expect(t.total == 395)
  }

  @Test func widthsGivenByHandHoldWithinTheirLeast() {
    let t = columns([50, 80, 90], given: [120, nil, 3])
    #expect(t.widths == [103, 80, 8])
  }

  @Test func aTableUnderItsLeastTotalIsSpreadInProportion() {
    let t = columns([20, 40], leastTotal: 128)
    #expect(t.total == 128)
    #expect(close(t.widths[1], 2 * t.widths[0]))
    #expect(close(t.widths[0] + t.widths[1] + 2 * 17 + 1, 128))
  }
}
