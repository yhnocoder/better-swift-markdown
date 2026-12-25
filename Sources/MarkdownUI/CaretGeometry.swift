import CoreGraphics
import CoreText
import Foundation
import MarkdownCore

/// A caret place in source offsets, with which line it shows on where a line wraps: the end of one line and the start of
/// the next are the same offset, and only ⌘→ (or a click past a line's end) puts the caret upstream, at the end of the
/// first. Next to hidden markers the offset decides alone: an offset maps to the first shown character at or after it
/// (a click in the right half of a character lands after it, in the left half of the next one before that one)
public struct MDCaret: Sendable, Hashable {
  public var offset: Int
  public var upstream: Bool
  public init(_ offset: Int, upstream: Bool = false) {
    self.offset = offset
    self.upstream = upstream
  }
}

extension TextBlock {
  /// the display index of a source offset: the first shown unit at or after it
  func displayIndex(_ q: Int) -> Int {
    let m = display.toSource
    var lo = 0
    var hi = m.count
    while lo < hi {
      let mid = (lo + hi) / 2
      if m[mid] < q { lo = mid + 1 } else { hi = mid }
    }
    return lo
  }

  var sourceStart: Int { display.startSource ?? display.toSource.first ?? display.endSource }

  func holds(_ q: Int) -> Bool { q >= sourceStart && q <= display.endSource }

  /// the line a display index shows on: upstream, the line it ends rather than the one it starts
  func lineIndex(_ j: Int, upstream: Bool) -> Int {
    for (k, l) in lines.enumerated() {
      let end = l.range.location + l.range.length
      if j < end || k == lines.count - 1 { return k }
      if j == end, upstream { return k }
    }
    return max(0, lines.count - 1)
  }

  func endsText(_ line: Line) -> Bool { NSMaxRange(line.range) >= display.string.length }

  /// the source offset of a boundary between display units: downstream the unit after it, upstream the end of the one
  /// before
  func source(_ j: Int, upstream: Bool) -> Int {
    if upstream, j > 0 { return display.sourceEnds[j - 1] }
    return j < display.toSource.count ? display.toSource[j] : display.endSource
  }

  /// a line's last caret index: before a line break or the space it wraps at
  func lineEnd(_ k: Int) -> Int {
    let l = lines[k]
    var e = l.range.location + l.range.length
    let ns = display.string.string as NSString
    let wraps = !endsText(l)
    if wraps || (e > l.range.location && ns.character(at: e - 1) == 0x2028) {
      while e > l.range.location, let c = Unicode.Scalar(ns.character(at: e - 1)),
        c == "\u{2028}" || c == "\n" || (wraps && CharacterSet.whitespaces.contains(c))
      {
        e -= 1
        if c == "\u{2028}" || c == "\n" { break }
      }
    }
    return e
  }

  func x(_ j: Int, line k: Int) -> CGFloat {
    let l = lines[k]
    return l.origin.x + l.painted.x(at: j)
  }

  /// the caret's box at a display index on line k: as tall as the font there, on the line's baseline
  func caretBox(_ j: Int, line k: Int) -> CGRect {
    let l = lines[k]
    let n = display.string.length
    let key = NSAttributedString.Key(kCTFontAttributeName as String)
    let at = n == 0 ? nil : min(max(j > l.range.location ? j - 1 : j, 0), n - 1)
    let f = at.flatMap { display.string.attribute(key, at: $0, effectiveRange: nil) }.map { $0 as! CTFont }
    let ascent = f.map(CTFontGetAscent) ?? l.height * 0.6
    let descent = f.map(CTFontGetDescent) ?? l.height * 0.2
    return CGRect(x: x(j, line: k), y: l.origin.y - ascent, width: 0, height: ascent + descent)
  }

  func character(under x: CGFloat, in line: Line) -> NSRange? {
    guard let nearest = line.painted.index(at: x - line.origin.x) else { return nil }
    let isBeforeNearest = x < line.origin.x + line.painted.x(at: nearest)
    let index = isBeforeNearest ? nearest - 1 : nearest
    guard NSLocationInRange(index, line.range) else { return nil }
    let character = (display.string.string as NSString).rangeOfComposedCharacterSequence(at: index)
    return x <= line.origin.x + line.painted.x(at: NSMaxRange(character)) ? character : nil
  }

  /// the caret place nearest a point on line k
  func hit(_ p: CGPoint, line k: Int) -> MDCaret {
    let l = lines[k]
    var j = l.painted.index(at: p.x - l.origin.x) ?? l.range.location
    j = min(max(j, l.range.location), lineEnd(k))
    let bx = x(j, line: k)
    // left of the boundary: the end of the character before it (its right half was hit)
    let up = p.x < bx && j > l.range.location
    if j == lineEnd(k), !endsText(l) { return MDCaret(source(j, upstream: true), upstream: true) }
    return MDCaret(source(j, upstream: up))
  }

  func distance(from p: CGPoint, toLine l: Line) -> CGFloat {
    let dy = p.y < l.top ? l.top - p.y : p.y > l.top + l.height ? p.y - l.top - l.height : 0
    let dx = p.x < frame.minX ? frame.minX - p.x : p.x > frame.maxX ? p.x - frame.maxX : 0
    return dy * Self.verticalDistanceWeight + dx
  }

  private static let verticalDistanceWeight: CGFloat = 1000

  struct PlacedAtom {
    let box: AtomBox
    let source: Range<Int>
    let origin: CGPoint
    var frame: CGRect {
      CGRect(x: origin.x, y: origin.y - box.ascent, width: box.width, height: box.ascent + box.descent)
    }
  }

  func atoms(in l: Line) -> [PlacedAtom] {
    l.painted.runs(with: Attr.atom).compactMap { place, value in
      guard let box = value as? AtomBox else { return nil }
      let j = place.location
      return PlacedAtom(
        box: box, source: display.toSource[j]..<display.sourceEnds[j],
        origin: CGPoint(x: l.origin.x + l.painted.x(at: j), y: l.origin.y))
    }
  }

  func atom(at p: CGPoint) -> PlacedAtom? {
    for l in lines where p.y >= l.top && p.y <= l.top + l.height {
      for a in atoms(in: l) {
        if case .spacer = a.box.content { continue }
        if p.x >= a.origin.x, p.x <= a.origin.x + a.box.width { return a }
      }
    }
    return nil
  }

  func link(at p: CGPoint) -> (source: Int, url: String)? {
    guard !display.links.isEmpty else { return nil }
    for l in lines where p.y >= l.top && p.y <= l.top + l.height {
      guard let at = character(under: p.x, in: l)?.location, at < display.toSource.count,
        let link = display.links.first(where: { NSLocationInRange(at, $0.0) })
      else { continue }
      return (display.toSource[at], link.1)
    }
    return nil
  }

  func meets(_ source: Range<Int>) -> Bool {
    display.endSource >= source.lowerBound && sourceStart <= source.upperBound
  }

  func underlines(_ source: Range<Int>, below offset: CGFloat) -> [CGRect] {
    let shown = displayIndex(source.lowerBound)..<displayIndex(source.upperBound)
    return lines.compactMap { l in
      var x0 = CGFloat.infinity
      var x1 = -CGFloat.infinity
      for (r, _) in l.painted.runs(with: Attr.underline) {
        let start = max(r.location, shown.lowerBound)
        let end = min(NSMaxRange(r), shown.upperBound)
        guard start < end else { continue }
        let edges = [l.painted.x(at: start), l.painted.x(at: end)]
        x0 = min(x0, edges[0], edges[1])
        x1 = max(x1, edges[0], edges[1])
      }
      guard x0 < x1 else { return nil }
      return CGRect(x: l.origin.x + x0, y: l.origin.y + offset, width: x1 - x0, height: 1)
    }
  }

  private static let lineBreakSliver: CGFloat = 4

  func selectionRects(_ source: Range<Int>) -> [CGRect] {
    let first = displayIndex(source.lowerBound)
    let last = displayIndex(source.upperBound)
    return lines.enumerated().compactMap { k, l in
      let lineEnd = NSMaxRange(l.range)
      let start = max(first, l.range.location)
      let end = min(last, lineEnd)
      let runsPastLine = last > lineEnd || (endsText(l) && source.upperBound > display.endSource)
      let startsOnNextLine = !endsText(l) && first >= lineEnd
      guard start < end || (runsPastLine && !startsOnNextLine && start <= end && first <= lineEnd) else { return nil }
      let x0 = x(start, line: k)
      let x1 = runsPastLine ? max(x(end, line: k), x0) + Self.lineBreakSliver : x(end, line: k)
      return CGRect(x: x0, y: l.top, width: max(0, x1 - x0), height: l.height)
    }
  }
}

extension LaidItems {
  /// The text the caret moves through, in reading order
  var caretTexts: [TextBlock] {
    var out: [TextBlock] = []
    func scan(_ list: [Item]) {
      for item in list {
        switch item {
        case .text(let t) where t.caret: out.append(t)
        case .clip(_, let inner): scan(inner)
        default: break
        }
      }
    }
    scan(items)
    return out
  }
}

/// The caret's geometry in a layout being edited, in the layout's points
extension BlockLayout {
  /// a place in a piece: the text, and the piece's offset shift and top
  struct Spot {
    let text: TextBlock
    let piece: Int
    let shift: Int
    let top: CGFloat
    /// how far its text is scrolled across (a table wider than the Note, an unwrapped code block's long lines)
    let left: CGFloat
  }

  /// how far piece `i` is scrolled across
  func sx(_ i: Int) -> CGFloat { scrollX[i] ?? 0 }

  /// how far text `t` of piece `i` is scrolled across: its piece's scroll and its code block's
  func sx(_ i: Int, _ t: TextBlock) -> CGFloat {
    guard let c = t.scroller, !codeScrollX.isEmpty else { return sx(i) }
    return sx(i) + (codeScrollX[c.start + shifts[i]] ?? 0)
  }

  func pieceIndex(_ offset: Int) -> Int? { MarkdownEditing.blockHolding(offset, in: document) }

  func spot(_ offset: Int) -> Spot? {
    guard let i = pieceIndex(offset) else { return nil }
    let q = offset - shifts[i]
    let texts = pieces[i].laid.caretTexts
    guard let t = texts.first(where: { $0.holds(q) }) ?? texts.last(where: { $0.sourceStart <= q }) ?? texts.first
    else { return nil }
    return Spot(text: t, piece: i, shift: shifts[i], top: tops[i], left: sx(i, t))
  }

  /// Where the caret is drawn
  public func caretRect(_ c: MDCaret) -> CGRect? {
    // a gap's caret: a short line at the block's left, just outside its edge (editor/gap.ts, .ProseMirror-gapcursor)
    if let g = MarkdownEditing.gap(at: c.offset, in: document), g.block < pieces.count {
      let top = tops[g.block]
      let y = g.before ? top - 3 : top + pieces[g.block].height + 3
      return CGRect(x: 0, y: y, width: min(20, width), height: 0)
    }
    guard let s = spot(c.offset) else { return nil }
    let j = s.text.displayIndex(c.offset - s.shift)
    let k = s.text.lineIndex(j, upstream: c.upstream)
    return s.text.caretBox(j, line: k).offsetBy(dx: -s.left, dy: s.top)
  }

  /// The caret place a point is nearest (a click): the nearest line of text in the nearest block that has text
  public func caret(at p: CGPoint) -> MDCaret {
    guard !pieces.isEmpty else { return MDCaret(0) }
    // above or below a block in the space between blocks: its gap, when it has one there
    let k = min(firstPieceIndex(atOrBelow: p.y), pieces.count - 1)
    let b = document.blocks[k]
    if p.y < tops[k] {
      if k == 0, MarkdownEditing.gap(at: b.range.lowerBound, in: document)?.before == true {
        return MDCaret(b.range.lowerBound)
      }
      if k > 0, let above = document.blocks[k - 1].range.upperBound as Int?,
        MarkdownEditing.gap(at: above, in: document)?.before == false
      {
        return MDCaret(above)
      }
    }
    if p.y > tops[k] + pieces[k].height, MarkdownEditing.gap(at: b.range.upperBound, in: document)?.before == false {
      return MDCaret(b.range.upperBound)
    }
    var i = min(firstPieceIndex(atOrBelow: p.y), pieces.count - 1)
    // a block without text (a rule, a formula block): the nearest one with text, looking down then up
    var probe = i
    while probe < pieces.count, pieces[probe].laid.caretTexts.isEmpty { probe += 1 }
    if probe == pieces.count {
      probe = i
      while probe >= 0, pieces[probe].laid.caretTexts.isEmpty { probe -= 1 }
    }
    guard probe >= 0 else { return MDCaret(MarkdownEditing.start(of: document)) }
    i = probe
    var best: (TextBlock, Int, CGPoint)?
    var bestD = CGFloat.infinity
    for t in pieces[i].laid.caretTexts {
      // in the text's own points: a code block's lines are scrolled on their own
      let local = CGPoint(x: p.x + sx(i, t), y: p.y - tops[i])
      for (k, l) in t.lines.enumerated() {
        let d = t.distance(from: local, toLine: l)
        if d < bestD {
          bestD = d
          best = (t, k, local)
        }
      }
    }
    guard let (t, k, local) = best else { return MDCaret(MarkdownEditing.start(of: document)) }
    var c = t.hit(local, line: k)
    c.offset += shifts[i]
    return c
  }

  /// The drawn atom (a formula, a reference, an annotation, an image) a point is on: its source range
  public func atom(at p: CGPoint) -> Range<Int>? {
    guard !pieces.isEmpty else { return nil }
    let i = min(firstPieceIndex(atOrBelow: p.y), pieces.count - 1)
    for t in pieces[i].laid.caretTexts {
      guard let a = t.atom(at: CGPoint(x: p.x + sx(i, t), y: p.y - tops[i])) else { continue }
      return a.source.moved(by: shifts[i])
    }
    return nil
  }

  /// The drawn link a point is on, not merely nearest (a click past a line's end is no click on the link that ends it):
  /// the source offset of the character under it and the link's address
  public func link(at p: CGPoint) -> (offset: Int, url: String)? {
    guard !pieces.isEmpty else { return nil }
    let i = min(firstPieceIndex(atOrBelow: p.y), pieces.count - 1)
    for t in pieces[i].laid.caretTexts {
      guard let link = t.link(at: CGPoint(x: p.x + sx(i, t), y: p.y - tops[i])) else { continue }
      return (link.source + shifts[i], link.url)
    }
    return nil
  }

  private func atom(from source: Int) -> (atom: TextBlock.PlacedAtom, offset: CGPoint)? {
    guard let i = pieceIndex(source) else { return nil }
    for t in pieces[i].laid.caretTexts {
      for l in t.lines {
        guard let a = t.atoms(in: l).first(where: { $0.source.lowerBound + shifts[i] == source }) else { continue }
        return (a, CGPoint(x: -sx(i, t), y: tops[i]))
      }
    }
    return nil
  }

  /// Where an atom drawn for the source `range` is (tests, a driver clicking it)
  public func rects(forAtom range: Range<Int>) -> CGRect? {
    atom(from: range.lowerBound).map { $0.atom.frame.offsetBy(dx: $0.offset.x, dy: $0.offset.y) }
  }

  /// The lines a link is underlined with between the source offsets of `range`, one per line of text, 1 point tall:
  /// where a hovered link draws its line again, solid (.md-link:hover)
  public func underlines(_ range: Range<Int>) -> [CGRect] {
    guard !range.isEmpty, let a = pieceIndex(range.lowerBound), let b = pieceIndex(range.upperBound) else { return [] }
    let offset = CGFloat(theme.metrics.linkUnderlineOffset)
    return (a...b).flatMap { i in
      let local = range.moved(by: -shifts[i])
      return pieces[i].laid.caretTexts.filter { $0.meets(local) }.flatMap { t in
        t.underlines(local, below: offset).map { $0.offsetBy(dx: -sx(i, t), dy: tops[i]) }
      }
    }
  }

  /// The line under a [[reference]] drawn for the source `range`, when it is one a hover draws solid: a reference that
  /// finds its target, in the link colour (.md-ref:hover; a reference that finds nothing keeps its hairline)
  public func refLine(_ range: Range<Int>) -> CGRect? {
    guard let (atom, offset) = atom(from: range.lowerBound), case .ref(let r) = atom.box.content, r.solidOnHover
    else { return nil }
    let origin = CGPoint(x: atom.origin.x + offset.x, y: atom.origin.y + offset.y)
    return CGRect(x: origin.x + 2, y: origin.y + r.descent - 1, width: r.width - 4, height: 1)
  }

  /// The boxes a selection covers: per line of text, from where it starts to where it ends on that line
  public func selectionRects(_ range: Range<Int>) -> [CGRect] {
    guard !range.isEmpty, let a = pieceIndex(range.lowerBound), let b = pieceIndex(range.upperBound) else { return [] }
    return (a...b).flatMap { i in
      let local = range.moved(by: -shifts[i])
      return pieces[i].laid.caretTexts.filter { $0.meets(local) }.flatMap { t in
        t.selectionRects(local).map { rect in
          let r = rect.offsetBy(dx: -sx(i, t), dy: tops[i])
          guard let panel = t.scroller?.box.offsetBy(dx: -sx(i), dy: 0) else { return r }
          let left = min(max(r.minX, panel.minX), panel.maxX)
          let right = max(min(r.maxX, panel.maxX), left)
          return CGRect(x: left, y: r.minY, width: right - left, height: r.height)
        }
      }
    }
  }

  /// ⌘← / ⌘→: the start or end of the line the caret shows on
  public func lineBoundary(_ c: MDCaret, end: Bool) -> MDCaret {
    guard let s = spot(c.offset) else { return c }
    let t = s.text
    let j = t.displayIndex(c.offset - s.shift)
    let k = t.lineIndex(j, upstream: c.upstream)
    if end {
      let e = t.lineEnd(k)
      let wrapped = k < t.lines.count - 1
      return MDCaret(t.source(e, upstream: wrapped) + s.shift, upstream: wrapped)
    }
    return MDCaret(t.source(t.lines[k].range.location, upstream: false) + s.shift)
  }

  /// ↑ / ↓: the place on the line above or below nearest `x` (the column the caret keeps while it goes up and down);
  /// past the first or last line, the document's start or end
  public func vertical(_ c: MDCaret, x vx: CGFloat, down: Bool) -> MDCaret {
    guard let s = spot(c.offset) else { return c }
    // the column in the Note's points; each text it lands on takes it into its own (a table or a code block scrolled)
    let t = s.text
    let j = t.displayIndex(c.offset - s.shift)
    let k = t.lineIndex(j, upstream: c.upstream)
    let line = t.lines[k]
    // the next line in reading order: in this text, else the next text with lines in this block or the next ones
    let probeY = down ? s.top + line.top + line.height + 0.5 : s.top + line.top - 0.5
    if down ? k < t.lines.count - 1 : k > 0 {
      let n = t.lines[k + (down ? 1 : -1)]
      var r = t.hit(CGPoint(x: vx + s.left, y: n.top + n.height / 2), line: k + (down ? 1 : -1))
      r.offset += s.shift
      return r
    }
    let texts = pieces[s.piece].laid.caretTexts
    let ti = texts.firstIndex { $0 === t } ?? 0
    if down ? ti < texts.count - 1 : ti > 0 {
      // the text below (or above) in this block: a cell under a cell, the next code line, the next item
      let candidates = down ? Array(texts[(ti + 1)...]) : Array(texts[..<ti].reversed())
      let ly = line.top
      if let n = candidates.first(where: { down ? $0.frame.minY >= ly + line.height - 0.5 : $0.frame.maxY <= ly + 0.5 })
      {
        let nk = down ? 0 : n.lines.count - 1
        var r = n.hit(CGPoint(x: vx + sx(s.piece, n), y: n.lines[nk].top + n.lines[nk].height / 2), line: nk)
        r.offset += s.shift
        return r
      }
    }
    _ = probeY
    return firstText(from: s.piece + (down ? 1 : -1), down: down, x: vx)
      ?? MDCaret(down ? MarkdownEditing.end(of: document) : MarkdownEditing.start(of: document))
  }

  /// the place nearest x (in the Note's points) on the first line (going down) or the last line (going up) of the first
  /// piece with text from i
  private func firstText(from start: Int, down: Bool, x: CGFloat) -> MDCaret? {
    var i = start
    while i >= 0, i < pieces.count {
      let ts = pieces[i].laid.caretTexts
      if let n = down ? ts.first : ts.last {
        let nk = down ? 0 : n.lines.count - 1
        var r = n.hit(CGPoint(x: x + sx(i, n), y: n.lines[nk].top + n.lines[nk].height / 2), line: nk)
        r.offset += shifts[i]
        return r
      }
      i += down ? 1 : -1
    }
    return nil
  }

  /// the first piece whose bottom is at or below y
  func firstPieceIndex(atOrBelow y: CGFloat) -> Int {
    var lo = 0
    var hi = pieces.count
    while lo < hi {
      let mid = (lo + hi) / 2
      if tops[mid] + pieces[mid].height < y { lo = mid + 1 } else { hi = mid }
    }
    return lo
  }
}

extension BlockLayout {
  /// The boxes of a table's cells by row and column, in the layout's points: each cell's text box grown by the cell
  /// padding (what a row or column grip and a drag move)
  public func cellBoxes(of table: MDTable) -> [[CGRect]] {
    let m = theme.metrics
    let pv = CGFloat(m.cellPadding[0])
    let ph = CGFloat(m.cellPadding[1])
    guard let first = table.rows.first?.first, let i = pieceIndex(first.text.offsets[0]) else { return [] }
    let d = shifts[i]
    let texts = pieces[i].laid.caretTexts
    return table.rows.map { row in
      row.map { cell in
        let q = cell.text.offsets[0] - d
        // a cell starting with hidden marks (`code`, **bold**): its text holds a later offset, not the first; a cell
        // found by none once gave a zero box, and the table's box then reached up to the Note's top
        guard
          let t = texts.first(where: { $0.holds(q) && $0.sourceStart == q }) ?? texts.first(where: { $0.holds(q) })
            ?? cell.text.offsets.lazy.compactMap({ o in texts.first(where: { $0.holds(o - d) }) }).first
        else { return .zero }
        return t.frame.offsetBy(dx: -sx(i), dy: tops[i]).insetBy(dx: -ph, dy: -pv)
      }
    }
  }
}

extension BlockLayout {
  /// The top-level block a point is on (its box, with half the gaps around it), if any
  public func block(at p: CGPoint) -> Int? {
    guard !pieces.isEmpty else { return nil }
    let i = min(firstPieceIndex(atOrBelow: p.y), pieces.count - 1)
    return p.y >= tops[i] - 8 && p.y <= tops[i] + pieces[i].height + 8 ? i : nil
  }
}

extension BlockLayout {
  /// An unwrapped code block whose lines are wider than its panel: where its body starts in the document (its
  /// `codeScrollX` key), its panel in the Note's points (as drawn, with its piece's scroll), and how far it can scroll
  public struct CodeScroll: Equatable, Sendable {
    public let start: Int
    public let box: CGRect
    public let room: CGFloat
  }

  private func codeScrolls(in i: Int) -> [CodeScroll] {
    var out: [CodeScroll] = []
    for case .clip(_, let inner) in pieces[i].laid.items {
      guard case .text(let t)? = inner.first, let c = t.scroller, c.room > 0.5 else { continue }
      out.append(CodeScroll(start: c.start + shifts[i], box: c.box.offsetBy(dx: -sx(i), dy: tops[i]), room: c.room))
    }
    return out
  }

  /// The code blocks that can scroll across, in document order
  public var codeScrolls: [CodeScroll] {
    pieces.indices.filter { pieces[$0].added.codes > 0 }.flatMap { codeScrolls(in: $0) }
  }

  /// The code block that can scroll across under a point of the Note, if any
  public func codeScroll(at p: CGPoint) -> CodeScroll? {
    guard !pieces.isEmpty else { return nil }
    let i = min(firstPieceIndex(atOrBelow: p.y), pieces.count - 1)
    return codeScrolls(in: i).first { $0.box.contains(p) }
  }

  /// The code block that can scroll across holding a source offset (the caret's), if any
  public func codeScroll(holding offset: Int) -> CodeScroll? {
    guard let s = spot(offset), let c = s.text.scroller, c.room > 0.5, s.text.holds(offset - s.shift) else {
      return nil
    }
    return CodeScroll(start: c.start + s.shift, box: c.box.offsetBy(dx: -sx(s.piece), dy: s.top), room: c.room)
  }
}

extension Range<Int> {
  func moved(by offset: Int) -> Range<Int> { lowerBound + offset..<upperBound + offset }
}
