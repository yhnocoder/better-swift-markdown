import CoreGraphics
import CoreText
import Foundation

struct PaintedLine {
  enum Glyphs {
    case oneInk(Ink)
    case runByRun([PaintedRun])
  }
  struct PaintedRun {
    let run: CTRun
    let ink: Ink
    let strokeWidth: CGFloat?
    let slant: CGFloat
  }
  struct Atom {
    let box: AtomBox
    let x: CGFloat
    let ink: Ink
  }

  struct Appended {
    let line: PaintedLine
    let x: CGFloat
  }
  private final class Respacing {
    let edges: GlyphEdges?
    let appended: [Appended]
    init(edges: GlyphEdges?, appended: [Appended] = []) {
      self.edges = edges
      self.appended = appended
    }
  }

  let line: CTLine
  let glyphs: Glyphs
  let atoms: [Atom]
  let underGlyphs: [DecorationSpan]
  let overGlyphs: [DecorationSpan]
  private var respacing: Respacing?

  init(_ line: CTLine, edges: GlyphEdges? = nil) {
    self.line = line
    respacing = edges.map { Respacing(edges: $0) }
    var runs: [PaintedRun] = []
    var atoms: [Atom] = []
    for run in CTLineGetGlyphRuns(line) as! [CTRun] {
      let attributes = CTRunGetAttributes(run) as NSDictionary
      let ink = attributes[Attr.ink] as? Ink ?? Ink(.ink)
      let font = attributes[kCTFontAttributeName].map { $0 as! CTFont }
      let strokeToFontSize = attributes[Attr.strokeToFontSize] as? Double
      runs.append(
        PaintedRun(
          run: run, ink: ink,
          strokeWidth: font.flatMap { f in strokeToFontSize.map { CTFontGetSize(f) * CGFloat($0) } },
          slant: font.map(Self.syntheticSlant) ?? 0))
      if let box = attributes[Attr.atom] as? AtomBox {
        let x = Self.x(at: CTRunGetStringRange(run).location, line, edges)
        atoms.append(Atom(box: box, x: x, ink: ink))
      }
    }
    self.atoms = atoms
    glyphs = Self.oneInk(runs).map { .oneInk($0) } ?? .runByRun(runs)
    let spans = Self.decorationSpans(line, edges)
    underGlyphs = spans.filter(\.isHighlight) + spans.filter(\.isBox)
    overGlyphs = spans.filter { !$0.isHighlight && !$0.isBox }
  }

  init(_ text: String, font: CTFont?, ink: Ink) {
    var attributes: [NSAttributedString.Key: Any] = [
      NSAttributedString.Key(kCTForegroundColorFromContextAttributeName as String): true
    ]
    if let font { attributes[NSAttributedString.Key(kCTFontAttributeName as String)] = font }
    line = CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: attributes))
    glyphs = .oneInk(ink)
    atoms = []
    underGlyphs = []
    overGlyphs = []
  }

  func appending(_ next: PaintedLine, at x: CGFloat) -> PaintedLine {
    var out = self
    out.respacing = Respacing(edges: respacing?.edges, appended: appended + [Appended(line: next, x: x)])
    return out
  }

  var appended: [Appended] { respacing?.appended ?? [] }

  static func x(at index: Int, _ line: CTLine, _ edges: GlyphEdges?) -> CGFloat {
    edges?.x(at: index) ?? CTLineGetOffsetForStringIndex(line, index, nil)
  }

  func x(at index: Int) -> CGFloat { Self.x(at: index, line, respacing?.edges) }

  func index(at x: CGFloat) -> Int? {
    if let edges = respacing?.edges { return edges.index(at: x) }
    let index = CTLineGetStringIndexForPosition(line, CGPoint(x: x, y: 0))
    return index == kCFNotFound ? nil : index
  }

  func runs(with key: NSAttributedString.Key) -> [(range: NSRange, value: Any)] {
    (CTLineGetGlyphRuns(line) as! [CTRun]).compactMap { run in
      guard let value = (CTRunGetAttributes(run) as NSDictionary)[key] else { return nil }
      let range = CTRunGetStringRange(run)
      return (NSRange(location: range.location, length: range.length), value)
    }
  }

  var width: CGFloat { CGFloat(CTLineGetTypographicBounds(line, nil, nil, nil)) }

  private static func oneInk(_ runs: [PaintedRun]) -> Ink? {
    let ink = runs.first?.ink ?? Ink(.ink)
    return runs.allSatisfy { $0.ink == ink && $0.strokeWidth == nil && $0.slant == 0 } ? ink : nil
  }

  private static func syntheticSlant(of font: CTFont) -> CGFloat { CTFontGetMatrix(font).c }

  func drawGlyphs(at origin: CGPoint, _ inks: InkColors, _ ctx: CGContext) {
    ctx.saveGState()
    defer { ctx.restoreGState() }
    switch glyphs {
    case .oneInk(let ink):
      ctx.setFillColor(inks.cg(ink))
      ctx.textMatrix = CGAffineTransform(scaleX: 1, y: -1)
      ctx.textPosition = origin
      CTLineDraw(line, ctx)
    case .runByRun(let runs):
      for r in runs {
        let color = inks.cg(r.ink)
        ctx.setFillColor(color)
        if let width = r.strokeWidth {
          ctx.setTextDrawingMode(.fillStroke)
          ctx.setStrokeColor(color)
          ctx.setLineWidth(width)
        } else {
          ctx.setTextDrawingMode(.fill)
        }
        ctx.textMatrix = CGAffineTransform(a: 1, b: 0, c: r.slant, d: -1, tx: 0, ty: 0)
        ctx.textPosition = origin
        CTRunDraw(r.run, ctx, CFRange())
      }
    }
    guard let respacing else { return }
    for next in respacing.appended { next.line.drawGlyphs(at: CGPoint(x: origin.x + next.x, y: origin.y), inks, ctx) }
  }
}
