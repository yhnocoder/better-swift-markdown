import CoreGraphics

public struct MarkdownPage: Sendable {
  public struct Part: Sendable {
    public let origin: CGPoint
    public let fragment: MarkdownFragment

    public init(origin: CGPoint, fragment: MarkdownFragment) {
      self.origin = origin
      self.fragment = fragment
    }

    var frame: CGRect {
      let columns = fragment.region.fullWidthColumn
      return CGRect(x: origin.x + columns.x, y: origin.y, width: columns.width, height: fragment.usedHeight)
    }

    func toPage(_ rect: CGRect) -> CGRect { rect.offsetBy(dx: origin.x, dy: origin.y) }

    func toPage(_ formula: MarkdownFragment.Formula) -> MarkdownFragment.Formula {
      MarkdownFragment.Formula(
        source: formula.source, frame: toPage(formula.frame), isRepeated: formula.isRepeated)
    }

    func toPart(_ point: CGPoint) -> CGPoint { CGPoint(x: point.x - origin.x, y: point.y - origin.y) }
  }

  public let index: Int
  public let size: CGSize
  public let parts: [Part]

  public init(index: Int, size: CGSize, parts: [Part]) {
    self.index = index
    self.size = size
    self.parts = parts
  }

  public var isEmpty: Bool { parts.allSatisfy(\.fragment.isEmpty) }

  public var sourceRange: Range<Int>? {
    let ranges = parts.compactMap(\.fragment.sourceRange)
    guard let first = ranges.map(\.lowerBound).min(), let last = ranges.map(\.upperBound).max() else { return nil }
    return first..<last
  }

  public var links: [MarkdownLink] {
    parts.flatMap { part in
      part.fragment.links.map { MarkdownLink(target: $0.target, source: $0.source, rects: $0.rects.map(part.toPage)) }
    }
  }

  public var headings: [PagedHeading] {
    parts.flatMap(\.fragment.headings).map { PagedHeading(heading: $0, page: index) }
  }

  public var formulas: [MarkdownFragment.Formula] {
    parts.flatMap { part in part.fragment.formulas.map(part.toPage) }
  }

  public var images: [MarkdownImageSlot] {
    parts.flatMap { part in
      part.fragment.images.map { slot in
        var slot = slot
        slot.frame = part.toPage(slot.frame)
        return slot
      }
    }
  }

  public func hit(_ point: CGPoint) -> MarkdownHit? {
    let distance = { (part: Part) in
      let frame = part.frame
      let across = max(frame.minX - point.x, point.x - frame.maxX, 0)
      let down = max(frame.minY - point.y, point.y - frame.maxY, 0)
      return across * across + down * down
    }
    let nearest = parts.filter { !$0.fragment.isEmpty }.min { distance($0) < distance($1) }
    return nearest.map { $0.fragment.hit($0.toPart(point)) }
  }

  public func formula(at point: CGPoint) -> MarkdownFragment.Formula? {
    for part in parts {
      if let formula = part.fragment.formula(at: part.toPart(point)) { return part.toPage(formula) }
    }
    return nil
  }

  public func selectionRects(_ source: Range<Int>) -> [MarkdownFragment.SelectionRect] {
    parts.flatMap { part in
      part.fragment.selectionRects(source).map {
        MarkdownFragment.SelectionRect(rect: part.toPage($0.rect), isRepeated: $0.isRepeated)
      }
    }
  }

  public func draw(
    in ctx: CGContext, clip: CGRect? = nil, palette: MarkdownPalette, image: (MarkdownImageSlot) -> CGImage?
  ) {
    let clip = clip ?? CGRect(origin: .zero, size: size)
    for part in parts {
      ctx.saveGState()
      ctx.translateBy(x: part.origin.x, y: part.origin.y)
      part.fragment.draw(in: ctx, clip: clip.offsetBy(dx: -part.origin.x, dy: -part.origin.y), palette: palette) {
        var slot = $0
        slot.frame = part.toPage(slot.frame)
        return image(slot)
      }
      ctx.restoreGState()
    }
  }
}
