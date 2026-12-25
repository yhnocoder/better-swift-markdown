import CoreGraphics
import CoreText
import Foundation
import MarkdownCore

/// One piece of Markdown laid out at 100 %: immutable, made on any thread, drawn on any thread at any scale. Line breaks
/// never depend on the scale it is drawn at.
public final class MarkdownLayout: @unchecked Sendable {
  public let size: CGSize
  /// each top-level block's box, one to one with document.blocks
  public let blockFrames: [CGRect]
  /// the images to draw: where and how wide; the host decodes them for the scale it draws at
  public let images: [MarkdownImageSlot]
  let items: [Item]
  let theme: MarkdownTheme
  /// what text inside formulas is drawn with: what the typesetter measured it with
  let mathTextFont: [String]?

  init(
    size: CGSize, blockFrames: [CGRect], images: [MarkdownImageSlot], items: [Item], theme: MarkdownTheme,
    mathTextFont: [String]?
  ) {
    self.mathTextFont = mathTextFont
    self.size = size
    self.blockFrames = blockFrames
    self.images = images
    self.items = items
    self.theme = theme
  }

  /// A height rounded up to a hundredth of a point, as the page's layout does; sums of the same heights in another order
  /// (BlockLayout adds them block by block) differ by far less than the allowance and round the same
  static func roundedUp(_ y: CGFloat) -> CGFloat { ceil(y * 100 - 1e-6) / 100 }

  /// Lays the document out `width` points wide (nil: as wide as its widest paragraph line or code line, max-content;
  /// tables, formulas, diagrams and images do not widen it); `head`: the caret, whose constructs show their markers
  public static func make(
    _ document: MarkdownDocument, width: CGFloat?, theme: MarkdownTheme, layout: MDLayoutInfo?,
    resources: MarkdownResources, head: Int? = nil
  ) -> MarkdownLayout {
    var preparer = BlockPreparer(
      typography: theme.typography, resources: resources, info: layout, source: document.source, head: head)
    let unlimitedWidth: CGFloat = 100_000
    let layoutWidth = width ?? unlimitedWidth
    var items: [Item] = []
    var images: [MarkdownImageSlot] = []
    var frames: [CGRect] = []
    var widest: CGFloat = 0
    var y: CGFloat = 0
    var prev: MDBlock?
    for b in document.blocks {
      if let p = prev { y += preparer.gaps.gap(after: p, before: b) }
      let rows = BlockRows(preparer.top(b), width: layoutWidth)
      let placed = PlacedRows(rows, at: y)
      items += placed.items
      images += placed.images
      frames.append(CGRect(x: 0, y: y, width: layoutWidth, height: placed.bottom - y))
      widest = max(widest, rows.widest)
      y = placed.bottom
      prev = b
    }
    return MarkdownLayout(
      size: CGSize(width: width ?? ceil(widest), height: Self.roundedUp(y)), blockFrames: frames, images: images,
      items: items, theme: theme, mathTextFont: (resources.math as? JSEngines)?.textFont)
  }
}

/// Where a point lands
public enum MarkdownHit: Sendable, Equatable {
  case text(offset: Int)
  case link(url: String)
  case ref(label: String, target: String?)
  case task(nth: Int)
  case image(src: String, nth: Int)
}

/// One image to draw
public struct MarkdownImageSlot: Sendable, Hashable {
  /// the address as the Markdown writes it, and which image of that address this is (from 0)
  public var src: String
  public var nth: Int
  /// where, in 100 % coordinates
  public var frame: CGRect
  /// an animated image's still frame (from 1); nil: the first
  public var stillFrame: Int?
  public var loops: Bool
  /// no picture can be had: drawn as a broken-image box, never asked for
  public var broken: Bool
  /// the pixel width to decode for drawing at `scale` device pixels per point
  public func pixelWidth(at scale: CGFloat) -> Int { Int((frame.width * scale).rounded(.up)) }
}

/// What layout makes: things to draw, in order
enum Item {
  case text(TextBlock)
  case fill(CGRect, radius: CGFloat, Ink)
  /// a rounded frame or a line (rect of zero height or width) stroked at `width`
  case stroke(CGRect, radius: CGFloat, Ink, width: CGFloat)
  case line(CGPoint, CGPoint, Ink, width: CGFloat)
  case checkbox(CGRect, checked: Bool, radius: CGFloat)
  /// a table header row's background, with the frame's rounded top corners
  case header(CGRect, radius: CGFloat, Ink)
  /// items drawn clipped to a rect (a code block or table wider than the body)
  case clip(CGRect, [Item])
  case image(MarkdownImageSlot)
  /// an image's caption, or a broken image's box, in the figure's frame
  case figure(FigureBox, CGRect)
  /// {text|note}, its top left at the point
  case annot(AnnotBox, CGPoint)
  /// a Mermaid diagram's shapes and labels, in points from the frame's top left
  case diagram([MDPath], [MDGlyphText], CGRect)
  /// a [[reference]], its baseline starting at the point
  case ref(RefBox, CGPoint)
  /// a list bullet: 0 a disc, 1 a ring, 2 a square
  case bullet(CGRect, Int, Ink)
  case math(MathPicture, size: CGFloat, origin: CGPoint, color: Ink)

  var bounds: CGRect {
    switch self {
    case .text(let t): t.frame
    case .fill(let r, _, _), .stroke(let r, _, _, _), .checkbox(let r, _, _), .header(let r, _, _), .clip(let r, _): r
    case .line(let a, let b, _, let w):
      CGRect(x: min(a.x, b.x), y: min(a.y, b.y), width: abs(a.x - b.x), height: abs(a.y - b.y)).insetBy(dx: -w, dy: -w)
    case .image(let s): s.frame
    case .bullet(let r, _, _): r
    case .diagram(_, _, let r): r
    case .figure(let f, let r):
      CGRect(
        x: r.minX + min(0, f.captionX), y: r.minY, width: max(r.width, f.caption?.size.width ?? 0), height: r.height)
    case .annot(let b, let o):
      CGRect(x: o.x - b.note.size.width, y: o.y, width: b.width + 2 * b.note.size.width, height: b.height)
    case .ref(let b, let o): CGRect(x: o.x, y: o.y - b.ascent, width: b.width, height: b.ascent + b.descent)
    case .math(let p, let size, let o, _):
      CGRect(
        x: o.x, y: o.y - CGFloat(p.baseline) * size, width: CGFloat(p.width) * size, height: CGFloat(p.height) * size)
    }
  }
}

/// A run of text set into lines
final class TextBlock {
  struct Line {
    let line: CTLine
    /// where the line's baseline starts (y down)
    let origin: CGPoint
    /// the line box
    let top: CGFloat
    let height: CGFloat
    let range: NSRange
  }
  let display: DisplayText
  let lines: [Line]
  let frame: CGRect
  /// text the caret moves through (a paragraph's, a heading's, a cell's, a code line), not a list number or a caption
  var caret = false
  /// its widest line's width, trailing spaces left out (what it would take without wrapping, max-content)
  let widest: CGFloat
  /// the unwrapped code block it is a line of, which scrolls its lines across on their own (nil: anything else)
  var scroller: CodeScroller?
  init(display: DisplayText, lines: [Line], frame: CGRect, widest: CGFloat = 0) {
    self.display = display
    self.lines = lines
    self.frame = frame
    self.widest = widest
  }
}

/// An unwrapped code block's lines, one horizontal scroller (the web page's .nbody pre.md-code overflow-x: auto): its lines
/// shift and are cut at the panel's padding box, while the panel stays
final class CodeScroller {
  /// the panel, in its layout's points
  let box: CGRect
  /// how far its lines can scroll: the widest line and the padding after it past the panel's right edge
  let room: CGFloat
  /// where its body starts, in its layout's source offsets (what the scroll is kept by)
  let start: Int
  init(box: CGRect, room: CGFloat, start: Int) {
    self.box = box
    self.room = room
    self.start = start
  }
}

/// What a Note's layouts keep from one to the next: an open diagram's last good picture, shown while its source does
/// not draw (a diagram being typed is mostly not one)
final class LayoutMemo: @unchecked Sendable {
  var diagrams: [Int: (result: DiagramResult, source: String)] = [:]
  /// an open formula block's last formula that typeset, by where its block starts
  var maths: [Int: MathPicture] = [:]
}

extension Array {
  subscript(safe i: Int) -> Element? { i >= 0 && i < count ? self[i] : nil }
}
