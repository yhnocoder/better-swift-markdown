import CoreGraphics
import Foundation
import ImageIO
import MarkdownCore
import Testing
import UniformTypeIdentifiers

@testable import MarkdownUI

@Suite(.timeLimit(.minutes(5))) struct LayoutBaselineTests {
  static let environment = ProcessInfo.processInfo.environment
  static let recording = environment["UPDATE_LAYOUT_BASELINE"] != nil
  static let pictures = environment["LAYOUT_BASELINE_PIXELS"].map { URL(filePath: $0) }

  func check(_ dump: BaselineDump, _ name: String) throws {
    let text = dump.lines.joined(separator: "\n") + "\n"
    if Self.recording {
      let folder = URL(filePath: #filePath).deletingLastPathComponent().appending(path: "Baseline")
      try text.write(to: folder.appending(path: name + ".txt"), atomically: true, encoding: .utf8)
      return
    }
    let file = Bundle.module.resourceURL!.appending(path: "Baseline/\(name).txt")
    let was = try String(contentsOf: file, encoding: .utf8)
    let differ = BaselineDump.differences(dump.lines, was.split(separator: "\n").map(String.init))
    #expect(differ.isEmpty, "\(name): \(differ.count) lines differ\n\(differ.prefix(12).joined(separator: "\n"))")
  }

  static let picture: CGImage = {
    let ctx = context(CGSize(width: 40, height: 40), scale: 1)
    for (i, c) in [MDColor(0.8, 0.5, 0.3), MDColor(0.3, 0.5, 0.8), MDColor(0.4, 0.7, 0.4)].enumerated() {
      ctx.setFillColor(c.cg)
      ctx.fill(CGRect(x: i * 12, y: i * 9, width: 16, height: 20))
    }
    return ctx.makeImage()!
  }()

  static func context(_ size: CGSize, scale: CGFloat) -> CGContext {
    let w = max(1, Int((size.width * scale).rounded(.up)))
    let h = max(1, Int((size.height * scale).rounded(.up)))
    let ctx = CGContext(
      data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
      space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
    ctx.setFillColor(CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1))
    ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
    ctx.translateBy(x: 0, y: CGFloat(h))
    ctx.scaleBy(x: scale, y: -scale)
    return ctx
  }

  static func bytes(_ ctx: CGContext) -> [UInt8] {
    let n = ctx.bytesPerRow * ctx.height
    return Array(UnsafeBufferPointer(start: ctx.data!.assumingMemoryBound(to: UInt8.self), count: n))
  }

  func pixels(_ name: String, _ size: CGSize, _ draw: (CGContext) -> Void) throws {
    guard let folder = Self.pictures else { return }
    let ctx = Self.context(size, scale: 2)
    draw(ctx)
    let file = folder.appending(path: name.replacingOccurrences(of: " ", with: "_") + ".png")
    if Self.recording {
      try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
      let out = try #require(
        CGImageDestinationCreateWithURL(file as CFURL, UTType.png.identifier as CFString, 1, nil))
      CGImageDestinationAddImage(out, ctx.makeImage()!, nil)
      #expect(CGImageDestinationFinalize(out))
      return
    }
    let source = try #require(CGImageSourceCreateWithURL(file as CFURL, nil), "\(name): no picture to compare with")
    let was = try #require(CGImageSourceCreateImageAtIndex(source, 0, nil), "\(name): the picture cannot be read")
    try #require(was.width == ctx.width && was.height == ctx.height, "\(name): another size")
    let old = Self.context(CGSize(width: ctx.width, height: ctx.height), scale: 1)
    old.translateBy(x: 0, y: CGFloat(ctx.height))
    old.scaleBy(x: 1, y: -1)
    old.setBlendMode(.copy)
    old.interpolationQuality = .none
    old.draw(was, in: CGRect(x: 0, y: 0, width: ctx.width, height: ctx.height))
    let a = Self.bytes(ctx)
    let b = Self.bytes(old)
    var differ = 0
    var most = 0
    var rows: [Int] = []
    for i in a.indices where i % 4 != 3 && a[i] != b[i] {
      differ += 1
      most = max(most, abs(Int(a[i]) - Int(b[i])))
      if rows.last != i / ctx.bytesPerRow { rows.append(i / ctx.bytesPerRow) }
    }
    #expect(
      differ == 0, "\(name): \(differ) bytes differ, by \(most) at most, in \(rows.count) rows: \(rows.prefix(8))")
  }

  @Test(arguments: BaselineLook.allCases) func looksUseTheFontsOfTheTests(_ look: BaselineLook) {
    _ = testFonts
    let fonts = look.theme.typography.fonts
    for families in [fonts.body, fonts.mono, fonts.hand] + fonts.headings {
      #expect(FontBook.installed(families[0]), "\(families[0]) is not registered")
    }
  }

  @Test(arguments: BaselineDocument.all) func layouts(_ d: BaselineDocument) throws {
    _ = testFonts
    let math = try #require(engines)
    let resources = BaselineResources(math: math)
    let doc = MarkdownDocument(d.source)
    var dump = BaselineDump(theme: BaselineLook.plain.theme)
    let cases: [(CGFloat?, BaselineLook, MDLayoutInfo?)] = [
      (332, .full, nil), (332, .plain, d.info), (170, .plain, nil), (640, .centred, nil), (nil, .plain, nil),
      (1, .plain, nil),
    ]
    for (width, look, info) in cases {
      let l = MarkdownLayout.make(doc, width: width, theme: look.theme, layout: info, resources: resources)
      let name = "\(d.name) \(width.map { String(Int($0)) } ?? "natural") \(look.rawValue)"
      dump.theme = look.theme
      dump.section(name)
      dump.add("widest \(BaselineDump.n(l.widestLine))")
      dump.layout(l.laid, size: l.size, blockFrames: l.blockFrames, runs: width == 332)
      guard width != nil else { continue }
      try pixels(name, l.size) { ctx in
        l.draw(in: ctx, scale: 2, clip: CGRect(origin: .zero, size: l.size)) { _ in Self.picture }
      }
    }
    try check(dump, d.name)
  }

  @Test(arguments: BaselineDocument.all) func recoloured(_ d: BaselineDocument) throws {
    _ = testFonts
    let math = try #require(engines)
    let resources = BaselineResources(math: math)
    let doc = MarkdownDocument(d.source)
    let look = BaselineLook.full.theme
    let dark = MarkdownTheme(typography: look.typography, palette: MarkdownTheme.sample(dark: true).palette)
    func draw(_ size: CGSize, _ f: (CGContext) -> Void) -> [UInt8] {
      let ctx = Self.context(size, scale: 1)
      f(ctx)
      return Self.bytes(ctx)
    }
    let fresh = MarkdownLayout.make(doc, width: 332, theme: dark, layout: d.info, resources: resources)
    let clip = CGRect(origin: .zero, size: fresh.size)
    let want = draw(fresh.size) { fresh.draw(in: $0, scale: 1, clip: clip) { _ in nil } }
    let laid = MarkdownLayout.make(doc, width: 332, theme: look, layout: d.info, resources: resources)
    #expect(laid.blockFrames == fresh.blockFrames)
    #expect(draw(laid.size) { laid.draw(in: $0, scale: 1, clip: clip, palette: dark.palette) { _ in nil } } == want)
    let a = BlockLayout(doc, width: 332, theme: look, layout: d.info, resources: resources)
    let b = BlockLayout(doc, width: 332, theme: dark, layout: d.info, resources: resources)
    a.palette = dark.palette
    #expect(
      draw(a.size) { a.draw(in: $0, scale: 1, clip: clip) { _ in nil } }
        == draw(b.size) { b.draw(in: $0, scale: 1, clip: clip) { _ in nil } })
  }

  @Test(arguments: BaselineDocument.all) func geometry(_ d: BaselineDocument) throws {
    _ = testFonts
    let math = try #require(engines)
    let resources = BaselineResources(math: math)
    let doc = MarkdownDocument(d.source)
    let theme = BaselineLook.full.theme
    let l = BlockLayout(doc, width: 332, theme: theme, layout: d.info, resources: resources)
    var dump = BaselineDump(theme: theme)
    geometry(l, &dump)
    for (i, b) in doc.blocks.enumerated() { if case .table = b.kind { l.scrollX[i] = 9 } }
    for c in l.codeScrolls { l.codeScrollX[c.start] = min(40, c.room) }
    dump.section("scrolled")
    geometry(l, &dump)
    try pixels("\(d.name) scrolled", l.size) { ctx in
      l.draw(in: ctx, scale: 2, clip: CGRect(origin: .zero, size: l.size)) { _ in Self.picture }
    }
    try check(dump, d.name + "-geometry")
  }

  func geometry(_ l: BlockLayout, _ dump: inout BaselineDump) {
    typealias D = BaselineDump
    let n = (l.document.source as NSString).length
    dump.add("size \(D.s(l.size))")
    for b in l.blockBoxes { dump.add("block \(b.index) \(b.source) \(D.r(b.frame)) \(D.n(b.firstLine))") }
    for s in l.images { dump.add("image \(s.src) \(s.nth) \(D.r(s.frame))") }
    for r in l.drawnRefs { dump.add("ref \(r.label) \(r.target ?? "-") \(D.r(r.rect))") }
    for r in l.taskBoxes { dump.add("task \(D.r(r))") }
    for c in l.codeScrolls { dump.add("scroll \(c.start) \(D.r(c.box)) \(D.n(c.room))") }
    if let g = l.firstGlyph { dump.add("glyph \(D.p(g))") }
    for b in l.document.blocks {
      if case .table(let t) = b.kind {
        for row in l.cellBoxes(of: t) { dump.add("cells " + row.map(D.r).joined(separator: " ")) }
      }
    }
    for from in stride(from: 0, through: n, by: 10) {
      let rects = (from...min(n, from + 9)).map { q in l.caretRect(MDCaret(q)).map(D.r) ?? "-" }
      dump.add("carets \(from) " + rects.joined(separator: " "))
    }
    for from in stride(from: 0, to: n, by: 23) {
      let r = from..<min(n, from + 41)
      dump.add("selection \(r) " + l.selectionRects(r).map(D.r).joined(separator: " "))
    }
    dump.add("underlines " + l.underlines(0..<n).map(D.r).joined(separator: " "))
    for y in stride(from: CGFloat(-3), to: l.height + 6, by: 9) {
      let at = stride(from: CGFloat(-5), to: 345, by: 23).map { x in
        let p = CGPoint(x: x, y: y)
        let c = l.caret(at: p)
        var s = "\(c.offset)\(c.upstream ? "u" : "")"
        if let a = l.atom(at: p) { s += "a\(a.lowerBound)" }
        if let k = l.link(at: p) { s += "l\(k.offset)" }
        return s
      }
      dump.add("hits \(D.n(y)) " + at.joined(separator: " "))
    }
  }

  @Test func editing() throws {
    _ = testFonts
    let math = try #require(engines)
    let resources = BaselineResources(math: math)
    let source = BaselineDocument.editing
    let doc = MarkdownDocument(source)
    let theme = BaselineLook.full.theme
    var dump = BaselineDump(theme: theme)
    let l = BlockLayout(doc, width: 332, theme: theme, layout: nil, resources: resources)
    func show(_ name: String, _ l: BlockLayout) throws {
      dump.section(name)
      dump.add("tops " + l.tops.map(BaselineDump.n).joined(separator: " "))
      for p in l.pieces where !p.opened.isEmpty {
        dump.add("opened \(p.opened) \(BaselineDump.n(p.height))")
        let size = CGSize(width: l.width, height: MarkdownLayout.roundedUp(p.height))
        dump.layout(
          p.laid, size: size, blockFrames: [CGRect(x: 0, y: 0, width: l.width, height: p.height)], runs: true)
      }
      if let h = l.head { dump.add("caret \(l.caretRect(MDCaret(h)).map(BaselineDump.r) ?? "-")") }
      try pixels("editing \(name)", l.size) { ctx in
        l.draw(in: ctx, scale: 2, clip: CGRect(origin: .zero, size: l.size)) { _ in Self.picture }
      }
    }
    for (i, s) in BaselineDocument.heads.enumerated() {
      let at = (source as NSString).range(of: s)
      try #require(at.location != NSNotFound)
      l.setHead(at.location + 1)
      try show("head \(i)", l)
    }
    for (i, (was, now)) in [("x^2 + 1", "x^{2 + 1"), ("A --> B\n", "A --> \n")].enumerated() {
      let at = (source as NSString).range(of: was)
      let r = at.location..<(at.location + at.length)
      let next = doc.reparse(replacing: r, with: now)
      let edited = BlockLayout(doc, width: 332, theme: theme, layout: nil, resources: resources)
      edited.setHead(at.location + 1)
      _ = edited.update(
        to: next, replacing: r, delta: (now as NSString).length - r.count, head: at.location + 1)
      try show("broken \(i)", edited)
    }
    try check(dump, "editing")
  }
}
