import CoreText
import Foundation
import MarkdownCore

/// How a piece of inline text looks: the attributes inline formatting stacks up
struct InlineStyle {
  var families: [String]
  var size: CGFloat
  var weight: Double
  var italic = false
  var color: Ink
  var mono = false
  var strike: Ink?
  var underline: Ink?
  var highlight: Ink?
  /// a stroke width around the glyphs, as a share of the size (bold in Ink Wash)
  var stroke: Double = 0
  /// inline code and kbd: a box behind the text
  var box: InlineBox?
  /// sub (-1) or sup (+1)
  var shift = 0
  /// letter-spacing, points
  var kern: CGFloat = 0
  var paragraphTracking: CGFloat?
  /// the font's ligatures kept (a code block's), else off
  var ligatures = false
}

/// A box drawn behind inline code or kbd
struct InlineBox: Hashable {
  var fill: Ink?
  var stroke: Ink?
  var radius: CGFloat
  /// the horizontal padding inside it: spacers before and after the text make room for it
  var pad: CGFloat
}

/// Attribute keys the layout reads back after CoreText has set the lines
enum Attr {
  static let ink = NSAttributedString.Key("md.ink")
  static let strokeToFontSize = NSAttributedString.Key("md.strokeToFontSize")
  static let box = NSAttributedString.Key("md.box")
  static let boxID = NSAttributedString.Key("md.boxID")
  static let strike = NSAttributedString.Key("md.strike")
  static let highlight = NSAttributedString.Key("md.highlight")
  static let atom = NSAttributedString.Key("md.atom")
  static let displayFormula = NSAttributedString.Key("md.displayFormula")
  static let widthDependentAtom = NSAttributedString.Key("md.widthDependentAtom")
  static let link = NSAttributedString.Key("md.link")
  static let underline = NSAttributedString.Key("md.underline")
  static let ref = NSAttributedString.Key("md.ref")
  /// the style's own font, kept when a run is set in a fallback: a box, highlight or strike line sits by the element's
  /// font as the page's do, not by whichever font each script fell back to
  static let face = NSAttributedString.Key("md.face")
}

/// Something drawn in place of its source: its size and how it sits on the line
final class AtomBox: @unchecked Sendable {
  enum Content {
    case math(MathPicture, size: CGFloat)
    case image(src: String, nth: Int, figure: FigureBox, broken: Bool, frame: Int?, loops: Bool)
    case annot(AnnotBox)
    case ref(RefBox)
    case spacer
  }
  let content: Content
  /// a display formula inside a line: centred on a line of its own
  var center = false
  let width: CGFloat
  /// above and below the baseline
  let ascent: CGFloat
  let descent: CGFloat
  let scale: CGFloat
  let fit: RowFit

  init(
    _ content: Content, width: CGFloat, ascent: CGFloat, descent: CGFloat, scale: CGFloat = 1, fit: RowFit = .natural
  ) {
    self.content = content
    self.width = width
    self.ascent = ascent
    self.descent = descent
    self.scale = scale
    self.fit = fit
  }

  var isShrinkable: Bool {
    switch content {
    case .math, .annot, .ref: true
    case .image(_, _, let figure, _, _, _): figure.broken != nil
    case .spacer: false
    }
  }

  func scaled(_ item: Item, _ unscaled: Item, at origin: CGPoint) -> Item {
    scale == 1 ? unscaled : .group(LocalSpace(origin: origin, scale: scale), [item])
  }

  func scaled(by s: CGFloat, fit: RowFit) -> AtomBox {
    let isSizedByItsFont = if case .math = content { true } else { false }
    let content: Content =
      if case .math(let picture, let size) = content { .math(picture, size: size * s) } else { content }
    let box = AtomBox(
      content, width: width * s, ascent: ascent * s, descent: descent * s, scale: isSizedByItsFont ? 1 : scale * s,
      fit: fit)
    box.center = center
    return box
  }
}

final class WidthDependentAtom: @unchecked Sendable {
  enum Content {
    case image(WidthDependentImage)
    case annot(AnnotatedText)
  }
  let content: Content
  init(_ content: Content) { self.content = content }

  func atom(in width: CGFloat?, shareOf body: CGFloat?, limits: ImageLimits?) -> AtomBox {
    switch content {
    case .image(let i): i.atom(in: width, shareOf: body, limits: limits)
    case .annot(let a): a.atom(in: width, shareOf: body)
    }
  }
}

struct ImageLimits {
  let height: CGFloat
  let minimumScale: CGFloat
}

struct WidthDependentImage {
  let image: MDImage
  let nth: Int
  let natural: CGSize
  let caption: DisplayText?
  let captionStrut: CTFont
  let captionLineHeight: CGFloat
  let captionGap: (CGFloat, CGFloat)
  let margin: CGFloat
  let middleAboveBaseline: CGFloat
  var maximumSize: CGSize?

  private static let shrinkingPasses = 8

  func atom(in width: CGFloat?, shareOf body: CGFloat?, limits: ImageLimits? = nil) -> AtomBox {
    let isNarrowed = image.width != nil
    var preferred = image.width.map { CGFloat($0) * (body ?? 0) } ?? natural.width
    if let maximumSize {
      preferred = min(preferred, maximumSize.width, maximumSize.height * natural.width / natural.height)
    }
    let widest = min(preferred, width ?? preferred)
    let largest = figure(imageWidth: widest, in: width, isNarrowed: isNarrowed)
    guard let limits, let width else { return atom(largest, fit: .natural) }
    let room = limits.height - 2 * margin
    guard largest.height > room else { return atom(largest, fit: .natural) }
    var figure = largest
    for _ in 0..<Self.shrinkingPasses where figure.height > room {
      let besideImage = figure.height - figure.image.height
      let height = max(0, min(room - besideImage, figure.image.height * 0.99))
      figure = self.figure(imageWidth: height * natural.width / natural.height, in: width, isNarrowed: isNarrowed)
    }
    if figure.height <= room, figure.image.width >= widest * limits.minimumScale { return atom(figure, fit: .shrunk) }
    let least = self.figure(imageWidth: widest * limits.minimumScale, in: width, isNarrowed: isNarrowed)
    let needed = CGSize(width: least.width, height: least.height + 2 * margin)
    return atom(figure, fit: .tooLarge(needed))
  }

  private func figure(imageWidth w: CGFloat, in width: CGFloat?, isNarrowed: Bool) -> FigureBox {
    let size = CGSize(width: w, height: w * natural.height / natural.width)
    guard let caption, let width else {
      return FigureBox(image: size, caption: nil, captionX: 0, captionGap: (0, 0))
    }
    let captionWidth = isNarrowed ? width : w
    let text = BoxText(
      caption.laid(in: captionWidth).string, width: captionWidth, lineHeight: captionLineHeight, strut: captionStrut,
      center: true)
    return FigureBox(image: size, caption: text, captionX: (w - captionWidth) / 2, captionGap: captionGap)
  }

  private func atom(_ figure: FigureBox, fit: RowFit) -> AtomBox {
    InlineBuilder.imageAtom(
      image, nth: nth, figure, broken: false, margin: margin, middleAboveBaseline: middleAboveBaseline, fit: fit)
  }
}

struct AnnotatedText {
  let words: DisplayText
  let strut: CTFont
  let lineHeight: CGFloat
  let note: BoxText
  let color: Ink
  let below: Bool
  let fontSize: CGFloat

  func atom(in width: CGFloat?, shareOf body: CGFloat?) -> AtomBox {
    let text = BoxText(
      words.laid(in: width, shareOf: body).string, width: nil, lineHeight: lineHeight, strut: strut, center: false)
    let box = AnnotBox(text: text, note: note, color: color, below: below, fontSize: fontSize)
    return AtomBox(.annot(box), width: box.width, ascent: box.baseline, descent: box.height - box.baseline)
  }
}

/// An inline text made ready for CoreText: the display string (markers left out, atoms one character each) and, for each
/// of its UTF-16 units, the source offset it shows
struct DisplayText {
  var string = NSMutableAttributedString()
  var toSource: [Int] = []
  /// for each unit, where the source it shows ends (an atom's whole source, a character's one unit)
  var sourceEnds: [Int] = []
  var endSource = 0
  /// where its source starts when that is before what it shows first (a code line's indent, not shown)
  var startSource: Int?
  /// links in display ranges, for hits
  var links: [(NSRange, String)] = []
  var refs: [(NSRange, String, String?)] = []
  var dependsOnWidth = false
  var holdsDisplayFormula = false

  func laid(in width: CGFloat?) -> DisplayText { laid(in: width, shareOf: width) }

  func laid(in width: CGFloat?, shareOf body: CGFloat?, limits: ImageLimits? = nil) -> DisplayText {
    guard dependsOnWidth else { return self }
    var out = replacing(Attr.widthDependentAtom) { (p: WidthDependentAtom, _) in
      p.atom(in: width, shareOf: body, limits: limits)
    }
    out.dependsOnWidth = false
    return out
  }

  func fittingDisplayFormulas(widthAt: (_ location: Int) -> CGFloat) -> DisplayText {
    guard holdsDisplayFormula else { return self }
    return replacing(Attr.displayFormula) { (formula: SizedFormula, location) in formula.atom(in: widthAt(location)) }
  }

  func following(_ prefix: NSAttributedString) -> DisplayText {
    var out = self
    let start = toSource.first ?? endSource
    out.string = NSMutableAttributedString(attributedString: prefix)
    out.string.append(string)
    out.toSource = Array(repeating: start, count: prefix.length) + toSource
    out.sourceEnds = Array(repeating: start, count: prefix.length) + sourceEnds
    let moved = { (r: NSRange) in NSRange(location: r.location + prefix.length, length: r.length) }
    out.links = links.map { (moved($0.0), $0.1) }
    out.refs = refs.map { (moved($0.0), $0.1, $0.2) }
    return out
  }

  func fittingAtoms(_ fitted: (AtomBox, _ location: Int) -> AtomBox) -> DisplayText {
    replacing(Attr.atom, with: fitted)
  }

  var holdsAtoms: Bool {
    var found = false
    string.enumerateAttribute(Attr.atom, in: NSRange(location: 0, length: string.length)) { value, _, stop in
      if value != nil {
        found = true
        stop.pointee = true
      }
    }
    return found
  }

  private func replacing<Source>(_ key: NSAttributedString.Key, with atom: (Source, _ location: Int) -> AtomBox)
    -> DisplayText
  {
    var out = self
    let s = NSMutableAttributedString(attributedString: string)
    string.enumerateAttribute(key, in: NSRange(location: 0, length: string.length)) { value, range, _ in
      guard let source = value as? Source else { return }
      let atom = atom(source, range.location)
      s.removeAttribute(key, range: range)
      s.addAttributes(
        [NSAttributedString.Key(kCTRunDelegateAttributeName as String): InlineBuilder.delegate(atom), Attr.atom: atom],
        range: range)
    }
    out.string = s
    return out
  }
}

/// Builds display text for one inline text: every marker hidden (the static picture is the editor with the caret
/// nowhere), or, with the caret at `head`, the markers and source of the constructs it is in shown (editor/inline.ts)
struct InlineBuilder {
  let typography: MarkdownTypography
  let resources: MarkdownResources
  /// the caret, whose constructs show their markers; nil: nowhere
  var head: Int?
  /// how many images of each address came before, for MarkdownImageSlot.nth
  var imageCounts: [String: Int]
  var figureStyle = FigureStyle()
  var out = DisplayText()
  private var boxCount = 0
  /// while an atom is written: where its source ends, for each unit it puts out
  private var atomEnd: Int?

  init(typography: MarkdownTypography, resources: MarkdownResources, imageCounts: [String: Int] = [:]) {
    self.typography = typography
    self.resources = resources
    self.imageCounts = imageCounts
  }

  mutating func build(_ text: MDText, _ inlines: [MDInline], _ style: InlineStyle) -> DisplayText {
    out = DisplayText()
    out.endSource = text.offsets.last ?? 0
    let units = Array(text.string.utf16)
    emit(units, text.offsets, 0..<units.count, inlines, style)
    return out
  }

  /// the inline-text index of a source offset (the first unit at or after it)
  private func index(_ offsets: [Int], _ source: Int) -> Int {
    var lo = 0
    var hi = offsets.count - 1
    while lo < hi {
      let mid = (lo + hi) / 2
      if offsets[mid] < source { lo = mid + 1 } else { hi = mid }
    }
    return lo
  }

  private mutating func emit(
    _ u: [UInt16], _ offsets: [Int], _ range: Range<Int>, _ ins: [MDInline], _ style: InlineStyle
  ) {
    var pos = range.lowerBound
    for i in ins {
      let a = max(pos, index(offsets, i.range.lowerBound))
      let b = min(range.upperBound, index(offsets, i.range.upperBound))
      if a > pos { plain(u, offsets, pos..<a, style) }
      inline(i, u, offsets, a..<max(a, b), style)
      pos = max(pos, b)
    }
    if pos < range.upperBound { plain(u, offsets, pos..<range.upperBound, style) }
  }

  private mutating func inline(_ i: MDInline, _ u: [UInt16], _ offsets: [Int], _ r: Range<Int>, _ style: InlineStyle) {
    let m = typography.metrics
    var s = style
    let innerRange = i.inner.map { index(offsets, $0.lowerBound)..<index(offsets, $0.upperBound) }
    let act = MarkdownEditing.active(i, head: head)
    switch i.kind {
    case .atom(let atom):
      if act {
        openAtom(atom, i, u, offsets, r, innerRange, style)
      } else {
        self.atom(atom, i, u, offsets, r, innerRange, style)
      }
      return
    case .text:
      // an escape shows what it escapes; source shown as written (an HTML comment) is faint
      if let inner = innerRange {
        if act { return marked(i, u, offsets, r, inner, style, style) }
        plain(u, offsets, inner, style)
      } else {
        s.color = Ink(.ink3)
        plain(u, offsets, r, s)
      }
      return
    case .strong:
      s.weight = m.strongWeight
      s.stroke = m.strongStroke
    case .emphasis: s.italic = true
    case .strike:
      s.strike = Ink(.ink2)
      s.color = Ink(.ink2)
    case .highlight: s.highlight = Ink(.highlight)
    case .underline: s.underline = s.color
    case .code:
      s.families = typography.fonts.mono
      s.mono = true
      s.size = m.em(m.inlineCodeSize)
      s.weight = 400
      s.box = InlineBox(
        fill: Ink(.fill), stroke: nil, radius: CGFloat(m.inlineCodeRadius), pad: CGFloat(m.inlineCodePadding))
    case .kbd:
      s.families = typography.fonts.mono
      s.mono = true
      s.size = m.em(m.kbdSize)
      s.box = InlineBox(fill: nil, stroke: Ink(.hair), radius: 4, pad: CGFloat(m.kbdPadding))
    case .subscript:
      s.shift = -1
      s.size = style.size * 0.75
    case .superscript:
      s.shift = 1
      s.size = style.size * 0.75
    case .link(let url), .autolink(let url):
      s.color = Ink(.link)
      s.underline = Ink(.link).alpha(m.linkUnderlineAlpha)
      let start = out.string.length
      let from = offsets[min(r.lowerBound, offsets.count - 1)]
      let to = offsets[min(r.upperBound, offsets.count - 1)]
      if case .autolink = i.kind, !act, to - from > Self.longURL {
        // a long address written as it is, away from the caret: its site, drawn as the link, one step (url.ts)
        append(Self.shortURL(url), attributes(s), source: [from], end: to)
      } else if case .link = i.kind, act, let inner = innerRange, let tail = urlTail(u, offsets, inner, r),
        !((head ?? -1) >= tail.lowerBound && (head ?? -1) <= to - 1)
      {
        // [text](url) with the caret in its text: the address folded to its site, a chip (inline.ts urlChip); written
        // out only while the caret is inside it
        let ms = markerStyle(style)
        let open = i.markers.first.map { index(offsets, $0.lowerBound)..<index(offsets, $0.upperBound) }
        if let open, !open.isEmpty { plain(u, offsets, open, ms) }
        emitInner(i, u, offsets, r, inner, s)
        let paren = index(offsets, tail.lowerBound)
        plain(u, offsets, inner.upperBound..<paren, ms)
        var chip = style
        chip.color = Ink(.ink3)
        chip.size = style.size * 0.85
        chip.families = typography.fonts.body
        append(Self.shortURL(url), attributes(chip), source: [tail.lowerBound], end: to)
      } else if act {
        marked(i, u, offsets, r, innerRange, style, s)
      } else {
        emitInner(i, u, offsets, r, innerRange, s)
      }
      out.links.append((NSRange(location: start, length: out.string.length - start), url))
      return
    }
    if act { return marked(i, u, offsets, r, innerRange, style, s) }
    emitInner(i, u, offsets, r, innerRange, s)
  }

  /// a bare address longer than this folds to its site away from the caret (url.ts LONG_URL)
  static let longURL = 40

  /// An address as its site (url.ts shortUrl): the host without www., "/…" when more follows
  static func shortURL(_ u: String) -> String {
    guard let x = URL(string: u.lowercased().hasPrefix("www.") ? "https://" + u : u), let host = x.host else {
      return u.count > 24 ? String(u.prefix(22)) + "…" : u
    }
    let rest = x.path.count > 1 || x.query != nil || x.fragment != nil
    return (host.hasPrefix("www.") ? String(host.dropFirst(4)) : host) + (rest ? "/…" : "")
  }

  /// where a [text](url) link's address starts and the link ends in the source (after "]("), nil when it is not written so
  private func urlTail(_ u: [UInt16], _ offsets: [Int], _ inner: Range<Int>, _ r: Range<Int>) -> Range<Int>? {
    let k = inner.upperBound
    guard k + 2 <= r.upperBound, k + 1 < u.count, u[k] == 0x5D, u[k + 1] == 0x28 else { return nil }
    return offsets[min(k + 2, offsets.count - 1)]..<offsets[min(r.upperBound, offsets.count - 1)]
  }

  /// A Markdown marker as the editor shows it next to the caret (markdown.css .md-mk): the code font at 0.85em, faint,
  /// upright, regular, undecorated
  func markerStyle(_ outer: InlineStyle) -> InlineStyle {
    var s = outer
    s.families = typography.fonts.mono
    s.mono = true
    s.size = outer.size * CGFloat(typography.metrics.markerSize)
    s.weight = 400
    s.italic = false
    s.color = Ink(.ink3).alpha(typography.metrics.markerAlpha)
    s.strike = nil
    s.underline = nil
    s.stroke = 0
    s.box = nil
    s.ligatures = false
    return s
  }

  /// A construct with the caret in it: its markers shown in the marker style (`outer` is the text around it), its inner
  /// text formatted (`s`)
  private mutating func marked(
    _ i: MDInline, _ u: [UInt16], _ offsets: [Int], _ r: Range<Int>, _ inner: Range<Int>?, _ outer: InlineStyle,
    _ s: InlineStyle
  ) {
    let ms = markerStyle(outer)
    let marks = i.markers.map { index(offsets, $0.lowerBound)..<index(offsets, $0.upperBound) }.filter { !$0.isEmpty }
    var pos = r.lowerBound
    guard let inner else {
      for mk in marks where mk.lowerBound >= pos {
        if mk.lowerBound > pos { emit(u, offsets, pos..<mk.lowerBound, i.children, s) }
        plain(u, offsets, mk, ms)
        pos = mk.upperBound
      }
      if pos < r.upperBound { emit(u, offsets, pos..<r.upperBound, i.children, s) }
      return
    }
    for mk in marks where mk.upperBound <= inner.lowerBound && mk.lowerBound >= pos {
      if mk.lowerBound > pos { plain(u, offsets, pos..<mk.lowerBound, ms) }
      plain(u, offsets, mk, ms)
      pos = mk.upperBound
    }
    if inner.lowerBound > pos { plain(u, offsets, pos..<inner.lowerBound, ms) }
    emitInner(i, u, offsets, r, inner, s)
    pos = inner.upperBound
    for mk in marks where mk.lowerBound >= pos {
      if mk.lowerBound > pos { plain(u, offsets, pos..<mk.lowerBound, ms) }
      plain(u, offsets, mk, ms)
      pos = mk.upperBound
    }
    if pos < r.upperBound { plain(u, offsets, pos..<r.upperBound, ms) }
  }

  /// An atom with the caret in or beside it, shown as its source: markers faint, a formula's TeX in the code font
  /// (markdown.css .md-texsrc), the rest (an image's alt text, a reference's label, an annotation's text) as text
  private mutating func openAtom(
    _ atom: MDAtom, _ i: MDInline, _ u: [UInt16], _ offsets: [Int], _ r: Range<Int>, _ inner: Range<Int>?,
    _ style: InlineStyle
  ) {
    var s = style
    if case .math = atom {
      s.families = typography.fonts.mono
      s.mono = true
      s.size = style.size * CGFloat(typography.metrics.texSourceSize)
      s.color = Ink(.ink2)
      s.weight = 400
      s.italic = false
    }
    marked(i, u, offsets, r, inner, style, s)
    // an image's source open: the picture stays, under it (editor/widgets.ts imageBelow), on a line of its own; its
    // place is the source's end, so the caret never stands in it
    if case .image(let img) = atom {
      let end = offsets[min(r.upperBound, offsets.count - 1)]
      append("\u{2028}", attributes(style), source: [end], end: end)
      atomEnd = end
      imageAtom(img, source: end, style)
      atomEnd = nil
    }
  }

  private mutating func emitInner(
    _ i: MDInline, _ u: [UInt16], _ offsets: [Int], _ r: Range<Int>, _ inner: Range<Int>?, _ s: InlineStyle
  ) {
    let range = inner ?? r
    if let box = s.box {
      boxCount += 1
      spacer(box.pad, at: offsets[range.lowerBound], s, box: boxCount)
      emit(u, offsets, range, i.children, s, box: boxCount)
      spacer(box.pad, at: offsets[range.upperBound], s, box: boxCount)
    } else {
      emit(u, offsets, range, i.children, s)
    }
  }

  private mutating func emit(
    _ u: [UInt16], _ offsets: [Int], _ r: Range<Int>, _ ins: [MDInline], _ s: InlineStyle, box: Int
  ) {
    let start = out.string.length
    emit(u, offsets, r, ins, s)
    out.string.addAttribute(Attr.boxID, value: box, range: NSRange(location: start, length: out.string.length - start))
  }

  /// room for an inline box's padding: an invisible character as wide as the padding
  private mutating func spacer(_ w: CGFloat, at source: Int, _ s: InlineStyle, box: Int) {
    let a = AtomBox(.spacer, width: w, ascent: 0, descent: 0)
    var attrs = attributes(s)
    attrs[NSAttributedString.Key(kCTRunDelegateAttributeName as String)] = Self.delegate(a)
    attrs[Attr.atom] = a
    attrs[Attr.boxID] = box
    append("\u{FFFC}", attrs, source: [source], end: source)
  }

  /// Characters from `start` on that the system font hands to a fallback, set in that fallback by name, as the browser
  /// sets them: CoreText's own fallback under the system font carries its tracking (Chinese 13.77 wide at 13.5, where
  /// the page's are 13.5) and draws emoji in the UI variant of Apple Color Emoji (an advance of 19 at 13.5, the page's
  /// is 17)
  private mutating func fallbackFonts(from start: Int) {
    let key = NSAttributedString.Key(kCTFontAttributeName as String)
    let length = out.string.length - start
    guard length > 0, let font = out.string.attribute(key, at: start, effectiveRange: nil) else { return }
    let primary = CTFontCopyPostScriptName(font as! CTFont) as String
    guard primary.hasPrefix(".SF") else { return }
    // the fonts the typesetter picks for this text, each run's set again by its name
    let piece = out.string.attributedSubstring(from: NSRange(location: start, length: length))
    guard !piece.string.utf8.allSatisfy({ $0 < 0x80 }) else { return }
    let line = FontBook.oneAtATime { CTLineCreateWithAttributedString(piece) }
    for run in CTLineGetGlyphRuns(line) as! [CTRun] {
      let f = (CTRunGetAttributes(run) as NSDictionary)[kCTFontAttributeName] as! CTFont
      let name = CTFontCopyPostScriptName(f) as String
      guard name != primary, !name.hasPrefix(".SF") else { continue }
      let r = CTRunGetStringRange(run)
      let range = NSRange(location: start + r.location, length: r.length)
      let m = CTFontGetMatrix(f)
      if name.hasPrefix(".AppleColorEmoji") || name == "AppleColorEmoji" {
        // Chrome draws an emoji as tall as the font size on an advance of 1.26 em; CoreText's picture is 1.26 em tall
        // on 1.33 em: smaller by 1.26, each spaced out to the browser's advance (measured: CoreText rounds it)
        let size = CTFontGetSize(f)
        let emoji = FontBook.named("AppleColorEmoji", size: size / 1.26, matrix: m)
        out.string.addAttribute(key, value: emoji, range: range)
        // an emoji sequence is put together by the font's own ligatures: only those it needs, as on all text before
        out.string.addAttribute(NSAttributedString.Key(kCTLigatureAttributeName as String), value: 0, range: range)
        let ns = out.string.string as NSString
        var at = range.location
        while at < NSMaxRange(range) {
          let c = ns.rangeOfComposedCharacterSequence(at: at)
          at = NSMaxRange(c)
          let one = CTLineCreateWithAttributedString(
            NSAttributedString(string: ns.substring(with: c), attributes: [key: emoji]))
          let w = CGFloat(CTLineGetTypographicBounds(one, nil, nil, nil))
          out.string.addAttribute(
            NSAttributedString.Key(kCTKernAttributeName as String), value: size * 17 / 13.5 - w, range: c)
        }
        continue
      }
      // a private system font (a dot name: .CJKSymbolsFallbackSC, which sets Chinese punctuation) cannot be had by name
      // (CoreText hands back Times New Roman): it keeps the typesetter's pick, its ligatures off as everywhere
      let set =
        name.hasPrefix(".") ? FontBook.withoutLigatures(f) : FontBook.named(name, size: CTFontGetSize(f), matrix: m)
      out.string.addAttribute(key, value: set, range: range)
    }
  }

  private mutating func plain(_ u: [UInt16], _ offsets: [Int], _ r: Range<Int>, _ s: InlineStyle) {
    if r.isEmpty { return }
    let str = String(decoding: u[r], as: UTF16.self)
    let start = out.string.length
    let attrs = attributes(s)
    append(str, attrs, source: Array(offsets[r]))
    fallbackFonts(from: start)
    guard s.italic, let font = attrs[NSAttributedString.Key(kCTFontAttributeName as String)] else { return }
    // italic text the italic face cannot draw (Chinese) falls back to a font with no italic: slanted, as Chrome
    // synthesizes oblique for it
    let ns = str as NSString
    var i = 0
    while i < ns.length {
      let c = ns.rangeOfComposedCharacterSequence(at: i)
      if let slanted = FontBook.slantedFallback(font as! CTFont, ns, c) {
        out.string.addAttribute(
          NSAttributedString.Key(kCTFontAttributeName as String), value: slanted,
          range: NSRange(location: start + c.location, length: c.length))
      }
      i = NSMaxRange(c)
    }
  }

  private mutating func append(_ str: String, _ attrs: [NSAttributedString.Key: Any], source: [Int], end: Int? = nil) {
    out.string.append(NSAttributedString(string: str, attributes: attrs))
    // a string can come out longer than its source units (never here, but keep the map the display's length)
    let n = (str as NSString).length
    let end = end ?? atomEnd
    if source.count == n, end == nil {
      out.toSource += source
      out.sourceEnds += source.map { $0 + 1 }
    } else {
      let at = source.first ?? out.endSource
      out.toSource += Array(repeating: at, count: n)
      out.sourceEnds += Array(repeating: end ?? at + 1, count: n)
    }
  }

  func attributes(_ s: InlineStyle) -> [NSAttributedString.Key: Any] {
    // ligatures are off in the font itself unless asked for (FontBook.withoutLigatures)
    let font = FontBook.font(s.families, size: s.size, weight: s.weight, italic: s.italic, ligatures: s.ligatures)
    var a: [NSAttributedString.Key: Any] = [
      NSAttributedString.Key(kCTFontAttributeName as String): font,
      NSAttributedString.Key(kCTForegroundColorFromContextAttributeName as String): true,
      Attr.ink: s.color,
      Attr.face: font,
    ]
    if let c = s.strike { a[Attr.strike] = c }
    if let c = s.highlight { a[Attr.highlight] = c }
    // underlines are drawn by the layout (CoreText's sit too close to the text for text-underline-offset)
    if let c = s.underline { a[Attr.underline] = c }
    if s.stroke > 0 { a[Attr.strokeToFontSize] = s.stroke }
    if let b = s.box { a[Attr.box] = b }
    let kern = s.paragraphTracking ?? s.kern
    if kern != 0 { a[NSAttributedString.Key(kCTKernAttributeName as String)] = kern }
    if s.shift != 0 {
      // drawn with a flipped text matrix: a positive offset goes down there, so a superscript's is negative
      a[NSAttributedString.Key(kCTBaselineOffsetAttributeName as String)] = -CGFloat(s.shift) * s.size * 0.45
    }
    return a
  }

  // MARK: atoms

  private mutating func atom(
    _ atom: MDAtom, _ i: MDInline, _ u: [UInt16], _ offsets: [Int], _ r: Range<Int>, _ inner: Range<Int>?,
    _ style: InlineStyle
  ) {
    let source = offsets[min(r.lowerBound, offsets.count - 1)]
    atomEnd = offsets[min(r.upperBound, offsets.count - 1)]
    defer { atomEnd = nil }
    switch atom {
    case .emoji(let name):
      let start = out.string.length
      append(Emoji.glyph(name) ?? ":\(name):", attributes(style), source: [source])
      fallbackFonts(from: start)
    case .lineBreak:
      append("\u{2028}", attributes(style), source: [source])
    case .html(let raw):
      var s = style
      s.families = typography.fonts.mono
      s.size = typography.metrics.em(typography.metrics.htmlSize)
      s.color = Ink(.ink3)
      append(raw, attributes(s), source: [source])
    case .ref(let label, let target):
      let box = RefBox(
        label: label, target: target, hit: resources.ref(label: label, target: target), style: style,
        typography: typography)
      let a = AtomBox(.ref(box), width: box.width, ascent: box.ascent, descent: box.descent)
      var attrs = attributes(style)
      attrs[NSAttributedString.Key(kCTRunDelegateAttributeName as String)] = Self.delegate(a)
      attrs[Attr.atom] = a
      let start = out.string.length
      append("\u{FFFC}", attrs, source: [source])
      out.refs.append((NSRange(location: start, length: 1), label, target))
    case .annotation(let text, let note, let color, let below):
      annotAtom(text, note: note, color: color, below: below, source: source, style)
    case .math(let latex, let display):
      mathAtom(latex, display: display, source: source, style)
    case .image(let img):
      imageAtom(img, source: source, style)
    }
  }

  private mutating func mathAtom(_ latex: String, display: Bool, source: Int, _ style: InlineStyle) {
    // KaTeX draws formulas 1.08 times the text size (markdown.css .katex)
    let size = style.size * 1.08
    let (body, tag) = MathTag.split(latex)
    if let tex = resources.math,
      case .ok(let pic) = tex.typeset(body, display: display, preamble: resources.mathPreamble)
    {
      var attrs = attributes(style)
      var a = AtomBox(math: pic, size: size)
      if display {
        var tagPicture: MathPicture?
        if let tag, case .ok(let t) = tex.typeset(tag, display: false, preamble: resources.mathPreamble) {
          tagPicture = t
        }
        let formula = SizedFormula(
          formula: DisplayFormula(
            latex: body, typesetter: tex, preamble: resources.mathPreamble, picture: pic, tag: tagPicture),
          size: size)
        a = formula.atom()
        attrs[Attr.displayFormula] = formula
        out.holdsDisplayFormula = true
      }
      attrs[NSAttributedString.Key(kCTRunDelegateAttributeName as String)] = Self.delegate(a)
      attrs[Attr.atom] = a
      if display, out.string.length > 0, !out.string.string.hasSuffix("\u{2028}") {
        append("\u{2028}", attributes(style), source: [source])
      }
      append("\u{FFFC}", attrs, source: [source])
      if display { append("\u{2028}", attributes(style), source: [source]) }
      return
    }
    // no typesetter (or the formula does not typeset): its TeX, in the code font
    var s = style
    s.families = typography.fonts.mono
    s.size = typography.metrics.em(typography.metrics.inlineCodeSize)
    s.color = Ink(.ink2)
    append(display ? "$$\(latex)$$" : "$\(latex)$", attributes(s), source: [source])
  }

  private mutating func imageAtom(_ img: MDImage, source: Int, _ style: InlineStyle) {
    let nth = imageCounts[img.src, default: 0]
    imageCounts[img.src] = nth + 1
    let m = typography.metrics
    let natural = img.broken ? nil : resources.imageSize(img.src)
    let loading = natural == nil && !img.broken && resources.imageLoading(img.src)
    let margin = CGFloat(m.imageMargin)
    let halfXHeight = CTFontGetXHeight(FontBook.font(style.families, size: style.size, weight: style.weight)) / 2
    var attrs = attributes(style)
    if let n = natural, n.width > 0, n.height > 0 {
      let cs = captionStyle(in: style)
      attrs[Attr.widthDependentAtom] = WidthDependentAtom(
        .image(
          WidthDependentImage(
            image: img, nth: nth, natural: n, caption: numberedCaption(img, cs),
            captionStrut: FontBook.font(cs.families, size: cs.size, weight: cs.weight),
            captionLineHeight: cs.size * CGFloat(m.captionLineHeight),
            captionGap: (CGFloat(m.captionMargin[0]), CGFloat(m.captionMargin[1])), margin: margin,
            middleAboveBaseline: halfXHeight, maximumSize: figureStyle.maximumSize)))
      out.dependsOnWidth = true
    } else {
      let figure =
        loading ? FigureBox(image: .zero, caption: nil, captionX: 0, captionGap: (0, 0)) : failedImageBox(img, style)
      let a = Self.imageAtom(
        img, nth: nth, figure, broken: natural == nil && !loading, margin: margin, middleAboveBaseline: halfXHeight)
      attrs[NSAttributedString.Key(kCTRunDelegateAttributeName as String)] = Self.delegate(a)
      attrs[Attr.atom] = a
    }
    append("\u{FFFC}", attrs, source: [source])
  }

  private func captionStyle(in style: InlineStyle) -> InlineStyle {
    var s = style
    s.paragraphTracking = nil
    s.size = style.size * CGFloat(typography.metrics.captionSize)
    s.color = Ink(.ink2)
    s.weight = 400
    return s
  }

  private func numberedCaption(_ img: MDImage, _ style: InlineStyle) -> DisplayText? {
    let own = caption(img, style)
    guard let prefix = figureStyle.captionPrefix else { return own }
    return (own ?? DisplayText()).following(self.prefix(prefix, style: style))
  }

  func prefix(_ prefix: CaptionPrefix, style: InlineStyle) -> NSAttributedString {
    var s = style
    s.weight = prefix.weight ?? s.weight
    s.italic = prefix.italic
    s.color =
      switch prefix.color {
      case .caption: s.color
      case .text: Ink(.ink)
      case .accent: Ink(.accent)
      case .link: Ink(.link)
      }
    return NSAttributedString(string: prefix.text, attributes: attributes(s))
  }

  private func caption(_ img: MDImage, _ style: InlineStyle) -> DisplayText? {
    let markdown = img.caption.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !markdown.isEmpty else { return nil }
    var sub = InlineBuilder(typography: typography, resources: resources)
    if let b = MarkdownDocument(markdown).blocks.first, let t = b.inlineText {
      return sub.build(t, b.inlines, style)
    }
    let plain = MDText(string: markdown, offsets: Array(repeating: 0, count: markdown.utf16.count + 1))
    return sub.build(plain, [], style)
  }

  private func failedImageBox(_ img: MDImage, _ style: InlineStyle) -> FigureBox {
    let size: CGFloat = 11.5
    var s = style
    s.paragraphTracking = nil
    s.families = typography.fonts.body
    s.size = size
    s.weight = 400
    s.color = Ink(.ink3)
    let name = "Image failed to load · " + (img.alt.isEmpty ? img.src : img.alt)
    let label = NSAttributedString(string: name, attributes: attributes(s))
    let strut = FontBook.font(s.families, size: size)
    return FigureBox(brokenLabel: BoxText(label, width: nil, lineHeight: size * 1.5, strut: strut, center: false))
  }

  static func imageAtom(
    _ img: MDImage, nth: Int, _ figure: FigureBox, broken: Bool, margin: CGFloat,
    middleAboveBaseline: CGFloat, fit: RowFit = .natural
  ) -> AtomBox {
    let half = figure.height / 2 + margin
    return AtomBox(
      .image(src: img.src, nth: nth, figure: figure, broken: broken, frame: img.frame, loops: img.loops),
      width: figure.width, ascent: half + middleAboveBaseline,
      descent: max(0, half - middleAboveBaseline), fit: fit)
  }

  /// {text|note}: an inline block, the annotated text on one line under (over) a rail with the note
  private mutating func annotAtom(
    _ words: String, note: String, color: String, below: Bool, source: Int, _ style: InlineStyle
  ) {
    let c = Ink(.annotation(color))
    // the annotated words are inline Markdown, drawn as the static render draws them (editor/widgets.ts staticInline),
    // with the formatting around the annotation carried in: the annotation is the outermost mark (schema.ts), so a
    // highlight, link or strike around it is drawn on its words, over its tint
    var sub = InlineBuilder(typography: typography, resources: resources)
    let doc = MarkdownDocument(words)
    if doc.blocks.count == 1, let b = doc.blocks.first, b.kind == .paragraph, let t = b.inlineText {
      _ = sub.build(t, b.inlines, style)
    } else {
      // words that would read as a block of their own ("- x", "# x") are words here
      _ = sub.build(MDText(string: words, offsets: Array(0...(words as NSString).length)), [], style)
    }
    let strut = FontBook.font(style.families, size: style.size, weight: style.weight)
    let lh = CGFloat(typography.metrics.lineHeight) * style.size
    // the note: 1.1em of the hand font, line height 1.15, in the annotation's colour
    var ns = style
    ns.families = typography.fonts.hand.isEmpty ? typography.fonts.body : typography.fonts.hand
    ns.size = style.size * 1.1
    ns.weight = 400
    ns.italic = false
    ns.color = c
    let noteFont = FontBook.font(ns.families, size: ns.size)
    let noteText = BoxText(
      NSAttributedString(string: note, attributes: attributes(ns)), width: nil, lineHeight: ns.size * 1.15,
      strut: noteFont, center: false)
    let annot = AnnotatedText(
      words: sub.out, strut: strut, lineHeight: lh, note: noteText, color: c, below: below, fontSize: style.size)
    // its words carry the highlight and lines around it; drawn under the whole box too, they would sit under the tint
    var outer = style
    outer.highlight = nil
    outer.underline = nil
    outer.strike = nil
    var attrs = attributes(outer)
    if sub.out.dependsOnWidth {
      attrs[Attr.widthDependentAtom] = WidthDependentAtom(.annot(annot))
      out.dependsOnWidth = true
    } else {
      let a = annot.atom(in: nil, shareOf: nil)
      attrs[NSAttributedString.Key(kCTRunDelegateAttributeName as String)] = Self.delegate(a)
      attrs[Attr.atom] = a
    }
    append("\u{FFFC}", attrs, source: [source])
  }

  /// a CTRunDelegate giving the atom's width, ascent and descent (it holds the box)
  static func delegate(_ a: AtomBox) -> CTRunDelegate {
    var cb = CTRunDelegateCallbacks(
      version: kCTRunDelegateVersion1,
      dealloc: { Unmanaged<AtomBox>.fromOpaque($0).release() },
      getAscent: { Unmanaged<AtomBox>.fromOpaque($0).takeUnretainedValue().ascent },
      getDescent: { Unmanaged<AtomBox>.fromOpaque($0).takeUnretainedValue().descent },
      getWidth: { Unmanaged<AtomBox>.fromOpaque($0).takeUnretainedValue().width })
    return CTRunDelegateCreate(&cb, Unmanaged.passRetained(a).toOpaque())!
  }

  static func delegate(_ a: AtomBox, trailingSpace: CGFloat) -> CTRunDelegate {
    delegate(AtomBox(.spacer, width: a.width + trailingSpace, ascent: a.ascent, descent: a.descent))
  }
}

/// The emoji glyph for a gemoji name
enum Emoji {
  static func glyph(_ name: String) -> String? { MarkdownEmoji.glyph(name) }
}
