/// CSS automatic table layout: how wide each column's content is
public struct TableColumns: Equatable, Sendable {
  public var widths: [Double]
  /// the whole table, spacing included
  public var total: Double

  /// - natural: each column's longest line
  /// - least: each column's longest word
  /// - minimum: no column's content is narrower
  /// - spacing: what each column takes beside its content
  /// - available: the room for the table
  /// - given: columns sized by hand, spacing included
  /// - leastGiven: the least a column sized by hand takes, spacing included
  /// - leastTotal: the least the table takes, shared out among its columns
  public init(
    natural: [Double], least: [Double], minimum: Double, spacing: Double, available: Double, given: [Double?] = [],
    leastGiven: Double, leastTotal: Double
  ) {
    let count = natural.count
    let edges = Double(count) * spacing + 1
    var widths = natural.map { max($0, minimum) }
    let room = available - 1 - Double(count) * spacing
    let wanted = widths.reduce(0, +)
    if wanted > room {
      let mins = least.map { max($0, minimum) }
      let needed = mins.reduce(0, +)
      widths =
        needed >= room
        ? mins : zip(mins, widths).map { $0 + ($1 - $0) * (room - needed) / max(1, wanted - needed) }
    }
    for (i, w) in given.enumerated() where i < count {
      if let w { widths[i] = max(w - spacing, leastGiven - spacing) }
    }
    let taken = widths.reduce(0, +)
    total = max(leastTotal, taken + edges)
    let extra = total - (taken + edges)
    if extra > 0 {
      let sum = max(1, taken)
      widths = widths.map { $0 + extra * $0 / sum }
    }
    self.widths = widths
  }
}
