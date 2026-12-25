public struct TableColumns: Equatable, Sendable {
  public private(set) var widths: [Double]
  public private(set) var total: Double

  public init(
    longestLines: [Double], longestWords: [Double], narrowestContent: Double, cellSpacing: Double, border: Double,
    availableWidth: Double, widthsSetByHand: [Double?] = [], narrowestSetByHand: Double, narrowestTable: Double
  ) {
    let edges = Double(longestLines.count) * cellSpacing + border
    var widths = Self.fitting(
      longestLines.map { max($0, narrowestContent) }, least: longestWords.map { max($0, narrowestContent) },
      in: availableWidth - edges)
    for (i, width) in widthsSetByHand.enumerated() where i < widths.count {
      if let width { widths[i] = max(width, narrowestSetByHand) - cellSpacing }
    }
    let taken = widths.reduce(0, +)
    total = max(narrowestTable, taken + edges)
    let extra = total - (taken + edges)
    self.widths = extra > 0 ? widths.map { $0 + extra * $0 / max(1, taken) } : widths
  }

  private static func fitting(_ preferred: [Double], least: [Double], in room: Double) -> [Double] {
    let wanted = preferred.reduce(0, +)
    let needed = least.reduce(0, +)
    if wanted <= room { return preferred }
    if needed >= room { return least }
    let share = (room - needed) / max(1, wanted - needed)
    return zip(least, preferred).map { $0 + ($1 - $0) * share }
  }
}
