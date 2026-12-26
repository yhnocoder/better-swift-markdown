import CoreGraphics

public enum Overflow: Sendable, Hashable, Codable {
  case fit
  case allow
}

public struct KeepRules: Sendable, Hashable, Codable {
  public var linesAtColumnTop: Int
  public var linesAtColumnBottom: Int
  public var linesAtRegionTop: Int
  public var linesAtRegionBottom: Int
  public var linesAfterHeading: Int

  public init(
    linesAtColumnTop: Int = 2, linesAtColumnBottom: Int = 2, linesAtRegionTop: Int = 2, linesAtRegionBottom: Int = 2,
    linesAfterHeading: Int = 2
  ) {
    self.linesAtColumnTop = linesAtColumnTop
    self.linesAtColumnBottom = linesAtColumnBottom
    self.linesAtRegionTop = linesAtRegionTop
    self.linesAtRegionBottom = linesAtRegionBottom
    self.linesAfterHeading = linesAfterHeading
  }
}

public struct MinimumScales: Sendable, Hashable, Codable {
  public var image: CGFloat
  public var diagram: CGFloat
  public var math: CGFloat
  public var table: CGFloat
  public var inline: CGFloat

  public init(
    image: CGFloat = 0.25, diagram: CGFloat = 0.5, math: CGFloat = 0.7, table: CGFloat = 0.7, inline: CGFloat = 0.7
  ) {
    self.image = image
    self.diagram = diagram
    self.math = math
    self.table = table
    self.inline = inline
  }

  init(all scale: CGFloat) { self.init(image: scale, diagram: scale, math: scale, table: scale, inline: scale) }
}

public struct FlowOptions: Sendable, Hashable, Codable {
  public var overflow: Overflow
  public var keep: KeepRules
  public var minimumScales: MinimumScales
  public var floatsPerRegion: Int?
  public var minimumWrapEms: CGFloat

  public init(
    overflow: Overflow = .fit, keep: KeepRules = KeepRules(), minimumScales: MinimumScales = MinimumScales(),
    floatsPerRegion: Int? = nil, minimumWrapEms: CGFloat = 8
  ) {
    self.overflow = overflow
    self.keep = keep
    self.minimumScales = minimumScales
    self.floatsPerRegion = floatsPerRegion
    self.minimumWrapEms = minimumWrapEms
  }
}

public enum Break: Sendable, Hashable, Codable {
  case none
  case column
  case region
}

public enum Span: Sendable, Hashable, Codable {
  case column
  case all
}

public enum Placement: Sendable, Hashable, Codable {
  public enum Side: Sendable, Hashable, Codable {
    case left, right
  }
  case inline
  case top(maximumLead: Int)
  case bottom(maximumLead: Int)
  case wrap(side: Side, width: CGFloat, spacing: CGFloat)
}

public struct CaptionPrefix: Sendable, Hashable, Codable {
  public enum Color: Sendable, Hashable, Codable {
    case caption, text, accent, link
  }
  public var text: String
  public var weight: Double?
  public var italic: Bool
  public var color: Color

  public init(_ text: String, weight: Double? = nil, italic: Bool = false, color: Color = .caption) {
    self.text = text
    self.weight = weight
    self.italic = italic
    self.color = color
  }
}

public struct BlockRule: Sendable, Hashable, Codable {
  public var breakBefore = Break.none
  public var keepTogether = false
  public var keepWithNext = false
  public var span = Span.column
  public var placement = Placement.inline
  public var paragraph: ParagraphStyle?
  public var maximumSize: CGSize?
  public var minimumScale: CGFloat?
  public var captionPrefix: CaptionPrefix?

  public init() {}
}
