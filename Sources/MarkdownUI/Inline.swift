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
  /// a stroke around the glyphs, as a share of the font's size
  static let stroke = NSAttributedString.Key("md.stroke")
  static let box = NSAttributedString.Key("md.box")
  static let boxID = NSAttributedString.Key("md.boxID")
  static let strike = NSAttributedString.Key("md.strike")
  static let highlight = NSAttributedString.Key("md.highlight")
  static let atom = NSAttributedString.Key("md.atom")
  /// an atom sized only once the width is known (PendingAtom), in the place `atom` takes then
  static let pending = NSAttributedString.Key("md.pending")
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
  init(_ content: Content, width: CGFloat, ascent: CGFloat, descent: CGFloat) {
    self.content = content
    self.width = width
    self.ascent = ascent
    self.descent = descent
  }
}

/// An atom whose size depends on the width it is laid out in: what is known of it before. Its place in the text is one
/// character all along, so nothing else in the text moves when it is made
final class PendingAtom: @unchecked Sendable {
  enum Content {
    case image(PendingImage)
    /// annotated words with an image among them
    case annot(PendingAnnot)
  }
  let content: Content
  init(_ content: Content) { self.content = content }

  func atom(in width: CGFloat) -> AtomBox {
    switch content {
    case .image(let i): i.atom(in: width)
    case .annot(let a): a.atom(in: width)
    }
  }
}

struct PendingImage {
  let image: MDImage
  let nth: Int
  let natural: CGSize
  let caption: DisplayText?
  let captionStrut: CTFont
  let captionLineHeight: CGFloat
  let captionGap: (CGFloat, CGFloat)
  let margin: CGFloat
  /// half an x-height of the text around it: vertical-align: middle
  let middle: CGFloat

  func atom(in width: CGFloat) -> AtomBox {
    // a CSS px is a point: the image at its own size, at most the body's width; {width=N%} a share of the body
    let w = min(image.width.map { CGFloat($0) * width } ?? natural.width, width)
    // not rounded: the page keeps a fraction of a pixel (layout units of 1/64)
    let size = CGSize(width: w, height: w * natural.height / natural.width)
    guard let caption else {
      return atom(FigureBox(image: size, caption: nil, captionX: 0, captionGap: (0, 0)))
    }
    // the caption is as wide as the image (the body when the image is narrowed)
    let room = image.width == nil ? w : width
    let text = BoxText(
      caption.laid(in: room).string, width: room, lineHeight: captionLineHeight, strut: captionStrut, center: true)
    return atom(FigureBox(image: size, caption: text, captionX: (w - room) / 2, captionGap: captionGap))
  }

  private func atom(_ figure: FigureBox) -> AtomBox {
    InlineBuilder.imageAtom(image, nth: nth, figure, broken: false, margin: margin, middle: middle)
  }
}

struct PendingAnnot {
  let words: DisplayText
  let strut: CTFont
  let lineHeight: CGFloat
  let note: BoxText
  let color: Ink
  let below: Bool
  let fontSize: CGFloat

  func atom(in width: CGFloat) -> AtomBox {
    let text = BoxText(
      words.laid(in: width).string, width: nil, lineHeight: lineHeight, strut: strut, center: false)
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
  /// whether some atom waits for the width (PendingAtom)
  var pending = false

  /// The text with the atoms that waited for the width made for `width`: a copy, this one stays as it was made ready
  func laid(in width: CGFloat) -> DisplayText {
    guard pending else { return self }
    var out = self
    let s = NSMutableAttributedString(attributedString: string)
    string.enumerateAttribute(Attr.pending, in: NSRange(location: 0, length: string.length)) { value, range, _ in
      guard let p = value as? PendingAtom else { return }
      let atom = p.atom(in: width)
      s.removeAttribute(Attr.pending, range: range)
      s.addAttributes(
        [NSAttributedString.Key(kCTRunDelegateAttributeName as String): InlineBuilder.delegate(atom), Attr.atom: atom],
        range: range)
    }
    out.string = s
    out.pending = false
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
    for run in CTLineGetGlyphRuns(CTLineCreateWithAttributedString(piece)) as! [CTRun] {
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
    if s.stroke > 0 { a[Attr.stroke] = s.stroke }
    if let b = s.box { a[Attr.box] = b }
    if s.kern != 0 { a[NSAttributedString.Key(kCTKernAttributeName as String)] = s.kern }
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
      case .ok(var pic) = tex.typeset(body, display: display, preamble: resources.mathPreamble)
    {
      if display, let tag, case .ok(let t) = tex.typeset(tag, display: false, preamble: resources.mathPreamble) {
        pic = MathTag.attach(t, to: pic)
      }
      // a display formula in a line is a block with 4 px margins above and below (markdown.css .md-dmath)
      let margin: CGFloat = display ? 4 : 0
      let a = AtomBox(
        .math(pic, size: size), width: CGFloat(pic.width) * size, ascent: CGFloat(pic.baseline) * size + margin,
        descent: CGFloat(pic.height - pic.baseline) * size + margin)
      // $$…$$ inside a line is a display formula centred on a line of its own (markdown.css .md-dmath)
      a.center = display
      var attrs = attributes(style)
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
    // inline-block, vertical-align: middle, 4px margins (a broken one's too: the editor draws it in .md-img as an image):
    // centred on the baseline plus half an x-height
    let margin = CGFloat(m.imageMargin)
    let middle = CTFontGetXHeight(FontBook.font(style.families, size: style.size, weight: style.weight)) / 2
    var attrs = attributes(style)
    if let n = natural, n.width > 0, n.height > 0 {
      // its caption is inline Markdown at 0.76em in the second ink, centred
      let cap = img.caption.trimmingCharacters(in: .whitespacesAndNewlines)
      var cs = style
      cs.size = style.size * CGFloat(m.captionSize)
      cs.color = Ink(.ink2)
      cs.weight = 400
      var caption: DisplayText?
      if !cap.isEmpty {
        var sub = InlineBuilder(typography: typography, resources: resources)
        if let b = MarkdownDocument(cap).blocks.first, let t = b.inlineText {
          caption = sub.build(t, b.inlines, cs)
        } else {
          caption = sub.build(
            MDText(string: cap, offsets: Array(repeating: 0, count: cap.utf16.count + 1)), [], cs)
        }
      }
      attrs[Attr.pending] = PendingAtom(
        .image(
          PendingImage(
            image: img, nth: nth, natural: n, caption: caption,
            captionStrut: FontBook.font(cs.families, size: cs.size, weight: cs.weight),
            captionLineHeight: cs.size * CGFloat(m.captionLineHeight),
            captionGap: (CGFloat(m.captionMargin[0]), CGFloat(m.captionMargin[1])), margin: margin, middle: middle)))
      out.pending = true
    } else {
      let figure: FigureBox
      if loading {
        figure = FigureBox(image: .zero, caption: nil, captionX: 0, captionGap: (0, 0))
      } else {
        // an image there is nothing to show for: a quiet line naming it, the alt text or else the address
        var ls = style
        ls.families = typography.fonts.body
        ls.size = 11.5
        ls.weight = 400
        ls.color = Ink(.ink3)
        // image.ts missingImage: "Image failed to load · " and the alt text, or else the address
        let name = "Image failed to load · " + (img.alt.isEmpty ? img.src : img.alt)
        let label = NSAttributedString(string: name, attributes: attributes(ls))
        let strut = FontBook.font(ls.families, size: 11.5)
        figure = FigureBox(
          brokenLabel: BoxText(label, width: nil, lineHeight: 11.5 * 1.5, strut: strut, center: false))
      }
      let a = Self.imageAtom(
        img, nth: nth, figure, broken: natural == nil && !loading, margin: margin, middle: middle)
      attrs[NSAttributedString.Key(kCTRunDelegateAttributeName as String)] = Self.delegate(a)
      attrs[Attr.atom] = a
    }
    append("\u{FFFC}", attrs, source: [source])
  }

  static func imageAtom(
    _ img: MDImage, nth: Int, _ figure: FigureBox, broken: Bool, margin: CGFloat, middle: CGFloat
  ) -> AtomBox {
    let half = figure.height / 2 + margin
    return AtomBox(
      .image(src: img.src, nth: nth, figure: figure, broken: broken, frame: img.frame, loops: img.loops),
      width: figure.width, ascent: half + middle, descent: max(0, half - middle))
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
    let annot = PendingAnnot(
      words: sub.out, strut: strut, lineHeight: lh, note: noteText, color: c, below: below, fontSize: style.size)
    // its words carry the highlight and lines around it; drawn under the whole box too, they would sit under the tint
    var outer = style
    outer.highlight = nil
    outer.underline = nil
    outer.strike = nil
    var attrs = attributes(outer)
    if sub.out.pending {
      attrs[Attr.pending] = PendingAtom(.annot(annot))
      out.pending = true
    } else {
      let a = annot.atom(in: 0)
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
}

/// The emoji glyph for a gemoji name
enum Emoji {
  static func glyph(_ name: String) -> String? { MarkdownEmoji.glyph(name) }
}
