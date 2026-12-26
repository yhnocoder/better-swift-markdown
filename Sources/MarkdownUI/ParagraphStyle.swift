import CoreGraphics

public struct ParagraphStyle: Sendable, Hashable, Codable {
  public enum Alignment: Sendable, Hashable, Codable {
    case left, center, right, justified
  }
  public enum LineBreaking: Sendable, Hashable, Codable {
    case lineByLine
    case optimal
    case balanced
  }

  public var alignment: Alignment?
  public var lastLineAlignment: Alignment?
  public var firstLineIndentEms: Double = 0
  public var hangingIndentEms: Double = 0
  public var spaceBeforeEms: Double?
  public var spaceAfterEms: Double?
  public var lineHeight: Double?
  public var trackingEms: Double?
  public var lineBreaking = LineBreaking.lineByLine
  public var looseLineLimit: Double = 0.16
  public var tightensPunctuation = false
  public var hangsPunctuation = false
  public var hyphenates = false

  public init() {}

  public static let publication: ParagraphStyle = {
    var style = ParagraphStyle()
    style.alignment = .justified
    style.lineBreaking = .optimal
    style.tightensPunctuation = true
    style.hangsPunctuation = true
    return style
  }()

  public static let publicationHeading: ParagraphStyle = {
    var style = ParagraphStyle()
    style.lineBreaking = .balanced
    style.tightensPunctuation = true
    return style
  }()
}

public struct ParagraphStyles: Sendable, Hashable, Codable {
  public var body: ParagraphStyle
  public var headings: [ParagraphStyle]
  public var list: ParagraphStyle
  public var quote: ParagraphStyle

  public init(
    body: ParagraphStyle = ParagraphStyle(), headings: [ParagraphStyle] = [], list: ParagraphStyle = ParagraphStyle(),
    quote: ParagraphStyle = ParagraphStyle()
  ) {
    self.body = body
    self.headings = headings
    self.list = list
    self.quote = quote
  }

  public static let publication = ParagraphStyles(
    body: .publication, headings: [.publicationHeading], list: .publication, quote: .publication)

  var givesSpace: Bool {
    let given = { (style: ParagraphStyle) in style.spaceBeforeEms != nil || style.spaceAfterEms != nil }
    return given(body) || given(list) || given(quote) || headings.contains(where: given)
  }

  func heading(_ level: Int) -> ParagraphStyle {
    headings[safe: min(max(1, level), headings.count) - 1] ?? ParagraphStyle()
  }
}

struct LineSetting {
  var alignment: ParagraphStyle.Alignment = .left
  var lastLineAlignment: ParagraphStyle.Alignment?
  var firstLineIndent: CGFloat = 0
  var hangingIndent: CGFloat = 0
  var lineBreaking = ParagraphStyle.LineBreaking.lineByLine
  var looseLineLimit: CGFloat = 0
  var tightensPunctuation = false
  var hangsPunctuation = false
  var hyphenates = false

  init(alignment: ParagraphStyle.Alignment = .left) { self.alignment = alignment }

  init(_ style: ParagraphStyle, alignment: ParagraphStyle.Alignment, fontSize: CGFloat) {
    self.alignment = alignment
    lastLineAlignment = style.lastLineAlignment
    firstLineIndent = CGFloat(style.firstLineIndentEms) * fontSize
    hangingIndent = CGFloat(style.hangingIndentEms) * fontSize
    lineBreaking = style.lineBreaking
    looseLineLimit = CGFloat(style.looseLineLimit)
    tightensPunctuation = style.tightensPunctuation
    hangsPunctuation = style.hangsPunctuation
    hyphenates = style.hyphenates
  }

  func indent(ofLine line: Int) -> CGFloat { line == 0 ? firstLineIndent : hangingIndent }

  func indent(ofLineWithFormulaAt location: Int) -> CGFloat { indent(ofLine: location == 0 ? 0 : 1) }

  func alignment(ofLastLine isLast: Bool) -> ParagraphStyle.Alignment {
    guard isLast else { return alignment }
    return lastLineAlignment ?? (alignment == .justified ? .left : alignment)
  }

  var breaksAtSegments: Bool {
    lineBreaking != .lineByLine || tightensPunctuation || hangsPunctuation || hyphenates
  }

  var justifies: Bool { alignment == .justified || lastLineAlignment == .justified }
}
