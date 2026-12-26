import Foundation

public enum KeepRule: Int, Sendable, Hashable, Comparable {
  case paragraphLines, headingWithBody, keepTogether

  public static func < (a: KeepRule, b: KeepRule) -> Bool { a.rawValue < b.rawValue }
  public static let fromFirstToGiveUp: [KeepRule] = [.paragraphLines, .headingWithBody, .keepTogether]
}

public struct ColumnRow: Sendable, Equatable {
  public enum Role: Sendable, Equatable {
    case bodyLine
    case heading
    case figure
    case separator
  }

  public struct Edges: Sendable, Equatable {
    public var above: Double
    public var below: Double
    public init(above: Double = 0, below: Double = 0) {
      self.above = above
      self.below = below
    }
  }

  public var gapBefore: Double
  public var height: Double
  public var padding: Edges
  public var paddingAtCut: Edges
  public var role: Role
  public var linesNeededAfter: Int
  public var paragraph: Int?
  public var isKeptWithNext: Bool

  public var heightAlone: Double {
    paddingAtCut.above + padding.above + height + padding.below + paddingAtCut.below
  }

  public init(
    gapBefore: Double = 0, height: Double, padding: Edges = Edges(), paddingAtCut: Edges = Edges(),
    role: Role = .bodyLine, linesNeededAfter: Int = 0, paragraph: Int? = nil, isKeptWithNext: Bool = false
  ) {
    self.gapBefore = gapBefore
    self.height = height
    self.padding = padding
    self.paddingAtCut = paddingAtCut
    self.role = role
    self.linesNeededAfter = linesNeededAfter
    self.paragraph = paragraph
    self.isKeptWithNext = isKeptWithNext
  }
}

public struct ColumnFilling: Sendable, Equatable {
  public private(set) var rowCount: Int
  public private(set) var height: Double
  public fileprivate(set) var brokenRules: [KeepRule]
  public private(set) var holdsEveryRow: Bool
}

public struct ColumnFiller {
  public static let tolerance = 1e-6

  public var height: Double
  public var linesBeforeBreak: Int
  public var linesAfterBreak: Int

  public init(height: Double, linesBeforeBreak: Int, linesAfterBreak: Int) {
    self.height = height
    self.linesBeforeBreak = linesBeforeBreak
    self.linesAfterBreak = linesAfterBreak
  }

  public struct Attempt {
    public var filling: ColumnFilling?
    public var nextHeight: Double?
  }

  private struct Break {
    var filling: ColumnFilling
    var linesOfCutParagraph: Int?
  }

  public func fill(
    givingUp allowed: KeepRule? = nil, rowAt: (_ index: Int, _ top: Double) -> ColumnRow?,
    linesLeftInParagraph: (_ row: Int) -> Int
  ) -> Attempt {
    let (breaks, nextHeight) = breaks(rowAt)
    var attempt = Attempt(filling: nil, nextHeight: nextHeight)
    for place in breaks.reversed() {
      let filling = filling(place, linesLeftInParagraph)
      guard filling.brokenRules.allSatisfy({ rule in allowed.map { rule <= $0 } ?? false }) else { continue }
      attempt.filling = filling
      break
    }
    return attempt
  }

  public static func linesNeeded(after rows: [ColumnRow]) -> Int { rows.reduce(0) { linesNeeded($0, after: $1) } }

  public func legalBreaks(
    linesNeeded: Int = 0, rowAt: (_ index: Int, _ top: Double) -> ColumnRow?,
    linesLeftInParagraph: (_ row: Int) -> Int
  ) -> [Int] {
    breaks(linesNeeded: linesNeeded, rowAt).breaks.map { filling($0, linesLeftInParagraph) }.filter(
      \.brokenRules.isEmpty
    ).map(\.rowCount)
  }

  private func filling(_ place: Break, _ linesLeftInParagraph: (_ row: Int) -> Int) -> ColumnFilling {
    var filling = place.filling
    if let lines = place.linesOfCutParagraph,
      lines < linesBeforeBreak || linesLeftInParagraph(filling.rowCount - 1) < linesAfterBreak
    {
      filling.brokenRules.append(.paragraphLines)
    }
    return filling
  }

  private func breaks(
    linesNeeded: Int = 0, _ rowAt: (_ index: Int, _ top: Double) -> ColumnRow?
  ) -> (breaks: [Break], nextHeight: Double?) {
    var nextHeight: Double?
    var bottom = 0.0
    var index = 0
    var linesStillNeeded = linesNeeded
    var paragraphLines = 0
    var paragraph: Int?
    var breaks: [Break] = []
    var next = rowAt(0, 0)
    while let row = next, row.height.isFinite {
      let isFirst = index == 0
      let above = isFirst ? row.paddingAtCut.above + row.padding.above : row.gapBefore + row.padding.above
      let inside = bottom + above + row.height + row.padding.below
      next = rowAt(index + 1, inside)
      let isLast = next == nil
      let used = isLast ? inside : inside + row.paddingAtCut.below
      if used > height + Self.tolerance { nextHeight = min(nextHeight ?? .infinity, used) }
      if inside > height + Self.tolerance { break }

      paragraphLines = row.paragraph != nil && row.paragraph == paragraph ? paragraphLines + 1 : 1
      paragraph = row.paragraph
      linesStillNeeded = Self.linesNeeded(linesStillNeeded, after: row)

      if used <= height + Self.tolerance {
        var broken: [KeepRule] = []
        if let next {
          if row.isKeptWithNext { broken.append(.keepTogether) }
          let sectionEnds = next.role == .heading && row.role != .heading && row.linesNeededAfter == 0
          if linesStillNeeded > 0, !sectionEnds { broken.append(.headingWithBody) }
        }
        let cutsParagraph = row.paragraph != nil && row.paragraph == next?.paragraph
        let filling = ColumnFilling(rowCount: index + 1, height: used, brokenRules: broken, holdsEveryRow: isLast)
        breaks.append(Break(filling: filling, linesOfCutParagraph: cutsParagraph ? paragraphLines : nil))
      }
      bottom = inside
      index += 1
    }
    return (breaks, nextHeight)
  }

  private static func linesNeeded(_ before: Int, after row: ColumnRow) -> Int {
    let left =
      switch row.role {
      case .bodyLine: max(0, before - 1)
      case .figure: 0
      case .separator, .heading: before
      }
    return max(left, row.linesNeededAfter)
  }
}

public enum ColumnBalance {
  public static func smallestHeight<Result>(
    from first: Double, below limit: Double, attempt: (Double) -> (result: Result?, nextHeight: Double?)
  ) -> Result? {
    var height = first
    while height < limit {
      let (result, next) = attempt(height)
      if let result { return result }
      guard let next, next > height else { return nil }
      height = next
    }
    return nil
  }
}
