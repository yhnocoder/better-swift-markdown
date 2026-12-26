import CoreGraphics
import Foundation
import TypesetCore

public struct MarkdownRegion: Sendable, Hashable, Codable {
  public struct Column: Sendable, Hashable, Codable {
    public var x: CGFloat
    public var width: CGFloat

    public init(x: CGFloat, width: CGFloat) {
      self.x = x
      self.width = width
    }
  }

  public var columns: [Column]
  public var height: CGFloat
  public var exclusions: [CGRect] = []
  public var balance = Balance.atEnd

  public init(columns: [Column], height: CGFloat) {
    self.columns = columns
    self.height = height
  }

  public init(width: CGFloat, height: CGFloat, columns: Int = 1, gap: CGFloat = 0) {
    let count = max(1, columns)
    let columnWidth = max(0, (width - gap * CGFloat(count - 1)) / CGFloat(count))
    self.init(
      columns: (0..<count).map { Column(x: CGFloat($0) * (columnWidth + gap), width: columnWidth) }, height: height)
  }

  var fullWidthColumn: Column {
    let left = columns.map(\.x).min() ?? 0
    let right = columns.map { $0.x + $0.width }.max() ?? 0
    return Column(x: left, width: right - left)
  }
}

public enum Balance: Sendable, Hashable, Codable {
  case never
  case atEnd
  case always
}

public enum FloatPolicy: Sendable, Hashable {
  case place
  case deferred
}

public enum OversizedPolicy: Sendable, Hashable {
  case stop
  case force
}

public enum EndReason: Sendable, Hashable {
  case finished
  case regionFull
  case explicitBreak
  case tooFewStartLines
  case oversized(OversizedItem)
}

public struct OversizedItem: Sendable, Hashable {
  public var source: Range<Int>
  public var neededSize: CGSize

  public init(source: Range<Int>, neededSize: CGSize) {
    self.source = source
    self.neededSize = neededSize
  }
}

public struct RelaxedRule: Sendable, Hashable {
  public enum Rule: Sendable, Hashable, Codable {
    case keepTogether
    case headingWithBody
    case paragraphLines
  }
  public var rule: Rule
  public var source: Range<Int>

  public init(rule: Rule, source: Range<Int>) {
    self.rule = rule
    self.source = source
  }
}

extension RelaxedRule.Rule {
  init(_ rule: KeepRule) {
    self =
      switch rule {
      case .paragraphLines: .paragraphLines
      case .headingWithBody: .headingWithBody
      case .keepTogether: .keepTogether
      }
  }
}

struct LeafPosition: Hashable, Sendable, Codable {
  var characters: [Int]
  var previousLine: LineEnding?
}

struct TextCursor: Hashable, Sendable, Codable {
  var block = 0
  var leaf = 0
  var position: LeafPosition?
}

public struct MarkdownPosition: Sendable, Hashable, Codable {
  public static let start = MarkdownPosition()
  var text = TextCursor()
  var pending: [Int] = []
  var placedAhead: [Int] = []
}
