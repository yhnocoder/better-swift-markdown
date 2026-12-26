import CodeUI
import CoreGraphics
import CoreText
import Foundation
import MarkdownCore
import Testing

@testable import MarkdownUI

struct BaselineDocument: Sendable, CustomTestStringConvertible {
  let name: String
  let source: String
  var info: MDLayoutInfo?
  var testDescription: String { name }

  static let all: [BaselineDocument] = [
    .init(
      name: "text",
      source: """
        Body with **bold**, *italic*, ***both***, ~~struck~~, ==marked==, <u>underlined</u>, `code`, <kbd>⌘K</kbd>, \
        H<sub>2</sub>O, x<sup>2</sup>, [a link](https://example.com/a) and https://www.example.com/a/very/long/path/that/folds.

        中文混排一段，看看**加粗**、*斜体*、==高亮 marked `code` 文字==和“引号”（括号）怎样折行，再接一句 English words，结尾。

        AVATAR To Wave fi fl ffi **AVATAR To Wave :rocket: *斜体 slanted*** :rocket: 👩‍👩‍👧 表情 \\* escaped.

        first line  
        second line after a hard break
        and a soft one

        An <!-- hidden --> comment, a <span class="x">tag</span> and [^1] a footnote mark.

        <div align="center">
        an HTML block
        </div>

        [^1]: note
        """),
    .init(
      name: "headings",
      source: """
        # Heading One 一级标题 with `code`

        ## Heading Two 二级标题

        Paragraph after.

        ### Heading **Three** and a [link](https://x.y)

        #### Heading Four

        ##### Heading Five

        ###### Heading Six with a long title that has to wrap onto another line in this width

        # Again

        ---

        After the rule.
        """),
    .init(
      name: "lists",
      source: """
        A paragraph.

        - one
        - two with a long text that wraps onto a second line of the item, surely it does
          - nested **bold**
            - deeper
              - deepest

          a second paragraph in two
        - three

        1. first
        2. second
           1. inner
           2. inner two

        9. nine
        10. ten
        11. eleven

        - [ ] open task
        - [x] done task with `code` and a [link](https://x.y)
          - [x] nested done
        - a bullet among tasks

        - loose

        - items

        - > a quote in an item

          ```python
          x = 1
          ```
        - | a | b |
          |---|---|
          | 1 | 2 |

        End.
        """),
    .init(
      name: "quotes",
      source: """
        > a quote with **bold** and 中文
        > on two lines

        Between.

        > first paragraph
        >
        > second paragraph
        >
        > > nested quote
        >
        > - a list
        > - in it
        >
        > ## A heading
        >
        > $$
        > a + b
        > $$

        > last
        """),
    .init(
      name: "code",
      source: """
        A paragraph.

        ```python
        def step(self, batch):  # forward 前向
        \tif batch.size != 0 and batch.ids >= 1:
        \t\treturn self.model(batch.ids, positions=batch.pos, a_long_argument_name="a long string literal")

            x\t= 1
        ```

        ```
        plain code => with -> ligatures, and a line that is much wider than its panel is, so that it wraps or scrolls
        中文代码 👍
        ```

            indented code
              block

        ```rust
        fn main() {}
        ```
        """,
      info: MDLayoutInfo(wrap: [1])),
    .init(
      name: "tables",
      source: """
        Before.

        | a | b |
        |---|---|
        | 1 | 2 |

        | 阶段 Stage | What it does | ms |
        |:---|:-:|--:|
        | **prefill** `code` | 一次处理整段提示，然后再把结果写回缓存里去 | 12.5 |
        | decode $x^2$ | one token a step, over and over until the sequence ends ==here== | 0.8 |
        | [[Ref]] | ![i](small.png) | |

        Table: two *stages*

        | incomprehensibilities | counterrevolutionaries | internationalization | x |
        |---|---|---|---|
        | 1 | 2 | 3 | 4 |

        | wide | tall |
        |---|---|
        | 1 | 2 |

        After.
        """,
      info: MDLayoutInfo(tables: [nil, nil, nil, .init(cols: [120, nil], rows: [nil, 48])])),
    .init(
      name: "math",
      source: """
        Inline $x_i^2 + \\frac{a}{b}$ and $\\text{中文 text}$ in **bold $y$** text, a broken $\\frac{a$ one.

        In text $$\\sum_{k=1}^{n} k$$ a display one.

        $$
        \\sum_{k=1}^{n} k^2 = \\frac{n(n+1)(2n+1)}{6} \\tag{1}
        $$

        $$
        1 + 2
        $$

        $$
        \\begin{cases} a & x > 0 \\\\ b & \\text{otherwise} \\end{cases}
        $$

        $$
        a_1 + a_2 + a_3 + a_4 + a_5 + a_6 + a_7 + a_8 + a_9 + a_{10} + a_{11} + a_{12} + a_{13} + a_{14} + a_{15}
        $$

        $$
        \\frac{broken
        $$

        # Heading $E = mc^2$
        """),
    .init(
      name: "diagrams",
      source: """
        Before.

        ```mermaid
        flowchart LR
          A[Start] --> B{Free?}
          B -->|yes| C[Prefill]
          B -->|no| D[Wait]
        ```

        ```mermaid
        flowchart LR
          A[A rather long label] --> B[Another long label] --> C[Yet another label] --> D[And the last one]
          style A fill:#ff0000,stroke:#00ff00
        ```

        ```mermaid
        not a diagram
        ```

        After.
        """),
    .init(
      name: "figures",
      source: """
        ![a](wide.png)

        ![b](wide.png "A caption with **bold**, $x^2$, [[Ref]] and `code` that is long enough to wrap in its width")

        ![c](small.png "短图注")

        Text ![d](small.png){width=30%} around a narrowed image.

        ![e](tall.png "Narrowed, captioned as wide as the body is"){width=40%}

        Text with ![f](small.png) inside, ![gone](none.png) missing and ![](none2.png) without alt.

        ![loading](loading.png)

        - ![g](wide.png "in a list")
        """),
    .init(
      name: "references",
      source: """
        A [[Plain]] one, a [[Sealed]] one, a [[Double]] one, [[Alone]], [[Broken]], [[Gone]] and [[Missing]], \
        [[Plain#^id]] in **bold [[Plain]]**.

        调度器{把请求|requests}分成{批次|batches|green below}，{plain words|a note|purple}，==高亮{里面|inside|orange}==\
        和[链接{文字|text}](https://x.y)，{**bold** `code` $x$|formatted}，~~删{除|gone}~~。

        ## 标题{标注|note} [[Sealed]]
        """),
  ]

  static let editing = """
    Body **bold** and *em* `code` ==hl== ~~st~~ <u>u</u> <kbd>K</kbd> [text](https://www.example.com/a/b) end \\* esc.

    A $x^2 + y$ formula, ![img](small.png "cap") image, [[Sealed]] ref, {words|note} annot, :smile: emoji, \
    https://www.example.com/a/very/long/path/that/folds link.

    ## Title **strong**

    - item *one*

    > quote ==two==

    | a | **b** |
    |---|---|
    | `1` | $z$ |

    $$
    x^2 + 1
    $$

    ```mermaid
    flowchart LR
      A --> B
    ```

    In $$q^2$$ text <!-- note --> done.
    """

  static let heads = [
    "bold", "em*", "code", "hl", "st~", "u</u>", "K<", "text]", "example.com/a/b", "* esc", "x^2 + y", "cap", "Sealed",
    "words", "smile", "example.com/a/very", "strong", "one", "two", "**b", "1`", "z$", "x^2 + 1", "A -->", "q^2",
    "note --",
  ]
}

struct BaselineResources: MarkdownResources {
  let math: MathTypesetter?
  var diagrams: DiagramRenderer? { math as? DiagramRenderer }
  static let sizes = [
    "wide.png": CGSize(width: 800, height: 450), "small.png": CGSize(width: 60, height: 40),
    "tall.png": CGSize(width: 300, height: 600),
  ]
  func imageSize(_ src: String) -> CGSize? { Self.sizes[src] }
  func imageLoading(_ src: String) -> Bool { src == "loading.png" }
  func ref(label: String, target: String?) -> MarkdownRefHit? {
    switch label {
    case "Sealed": .found(title: "Sealed title", seal: MarkdownSeal(text: "S", color: "red", alone: false))
    case "Double":
      .found(
        title: "Double title",
        seal: MarkdownSeal(text: "II", color: "red", alone: false, outer: .init(text: "Bk", color: "blue")))
    case "Alone": .found(title: "Alone", seal: MarkdownSeal(text: "A1", color: "blue", alone: true))
    case "Broken": .broken(place: true, title: "Broken title", badge: "Place")
    case "Gone": .broken(place: false, title: "", badge: "Item")
    case "Missing": nil
    default: .found(title: label, seal: nil)
    }
  }
  func highlight(lines: [String], language: String) -> [[CodeRun]]? {
    guard language == "python" else { return nil }
    let kinds: [(MarkdownTokenKind, String)] = [
      (.comment, "#.*"), (.string, "\"[^\"]*\""), (.keyword, "\\b(def|if|and|return)\\b"), (.receiver, "\\bself\\b"),
      (.number, "\\b[0-9]+\\b"), (.operator, "[!=>]=|="), (.function, "\\b(step|model)\\b"),
      (.punctuation, "[():,.]"),
    ]
    return lines.map { line in
      var taken = IndexSet()
      var out: [CodeRun] = []
      for (kind, pattern) in kinds {
        let found = try! NSRegularExpression(pattern: pattern).matches(
          in: line, range: NSRange(location: 0, length: line.utf16.count))
        for m in found {
          let r = m.range.location..<(m.range.location + m.range.length)
          guard !taken.intersects(integersIn: r) else { continue }
          taken.insert(integersIn: r)
          out.append(CodeRun(columns: r, style: kind.rawValue))
        }
      }
      return out.sorted { $0.columns.lowerBound < $1.columns.lowerBound }
    }
  }
  var mathPreamble: String { "\\newcommand{\\R}{\\mathbb{R}}" }
}

enum BaselineLook: String, CaseIterable {
  case plain, full, centred

  var theme: MarkdownTheme {
    let c = { MDColor(hex: $0) }
    var colors = MarkdownTheme.Colors(
      ink: c("#211f1b"), ink2: c("#625e56"), ink3: c("#9a958b"), surface: c("#fdfcfa"),
      fill: MDColor(0.2, 0.2, 0.1, 0.07), codeBlock: c("#f5f3ef"), hair: MDColor(0.2, 0.2, 0.1, 0.16),
      line: MDColor(0.2, 0.2, 0.1, 0.09), accent: c("#b5552d"), accentInk: c("#ffffff"), warn: c("#c48a1f"),
      link: c("#2e5d86"))
    if self == .full { colors.heading = c("#7a1f1b") }
    let kinds: [MarkdownTokenKind: MDColor] = [
      .keyword: c("#9a3f22"), .operator: c("#9a3f23"), .function: c("#2e5d87"), .string: c("#4a7536"),
      .comment: c("#9a958a"), .number: c("#8a6416"), .receiver: c("#7a4f9a"), .punctuation: c("#9a958c"),
    ]
    let code = MarkdownTheme.CodeColors(
      plain: c("#211f1c"), kinds: kinds)
    var marks = MarkdownTheme.MarkColors(
      highlight: MDColor(0.9, 0.8, 0.4, 0.3),
      annotations: [
        "blue": c("#3a72aa"), "purple": c("#7d55b0"), "orange": c("#c46a2a"), "green": c("#4c8a3a"),
      ],
      seals: ["red": c("#a03030"), "blue": c("#3030a0")])
    if self == .full { marks.highlightStyle = .brush(height: 0.42) }
    let diagrams = MarkdownTheme.DiagramColors(
      background: c("#fdfcfb"), foreground: c("#211f1d"), muted: c("#625e57"), line: c("#625e58"),
      surface: c("#f3f2f0"), surfaceAlt: c("#e8e6e4"), border: c("#d2d0cd"), accent: c("#b5552e"), series: [])
    var metrics = MarkdownTheme.Metrics()
    if self == .full {
      metrics.strongStroke = 0.015
      metrics.tracking = 0.1
    }
    metrics.center = self == .centred
    let serif = ["Source Serif 4", "PingFang SC"]
    var theme = MarkdownTheme(
      colors: colors, code: code, marks: marks, diagrams: diagrams,
      fonts: .init(
        body: serif, mono: ["JetBrains Mono", "PingFang SC"],
        headings: self == .full ? [["Shantell Sans Light", "PingFang SC"], serif] : [serif],
        hand: ["Shantell Sans Light", "PingFang SC"]),
      metrics: metrics)
    theme.typography.italicComments = self == .full
    theme.typography.keywordWeight = self == .full ? 600 : nil
    return theme
  }
}

struct BaselineDump {
  private(set) var lines: [String] = []
  var theme: MarkdownTheme

  init(theme: MarkdownTheme) { self.theme = theme }

  static func n(_ v: CGFloat) -> String {
    let r = (v * 1000).rounded() / 1000
    if r == 0 { return "0" }
    return r == r.rounded() && abs(r) < 1e9 ? String(Int(r)) : String(Double(r))
  }
  static func p(_ p: CGPoint) -> String { "\(n(p.x)),\(n(p.y))" }
  static func s(_ s: CGSize) -> String { "\(n(s.width)),\(n(s.height))" }
  static func r(_ rect: CGRect) -> String {
    let r = rect.standardized
    return "\(p(r.origin)),\(s(r.size))"
  }

  func color(_ ink: Ink?) -> String {
    guard let c = ink.map(theme.palette.color) else { return "none" }
    let b = [c.r, c.g, c.b].map { String(format: "%02x", Int(($0 * 255).rounded())) }.joined()
    return "#\(b):\(Self.n(c.a))"
  }

  mutating func section(_ name: String) { lines.append("## \(name)") }
  mutating func add(_ s: String) { lines.append(s) }

  mutating func layout(_ l: LaidItems, size: CGSize, blockFrames: [CGRect], runs: Bool) {
    add("size \(Self.s(size))")
    add("blocks " + blockFrames.map(Self.r).joined(separator: " "))
    for i in l.images { add("slot \(slot(i))") }
    items(l.items, runs: runs, indent: "")
  }

  private func slot(_ s: MarkdownImageSlot) -> String {
    "\(s.src) \(s.nth) \(Self.r(s.frame)) \(s.stillFrame ?? -1) \(s.loops) \(s.broken)"
  }

  mutating func items(_ list: [Item], runs: Bool, indent: String) {
    for it in list {
      switch it {
      case .text(let t): text(t, runs: runs, indent: indent)
      case .fill(let r, let radius, let c): add("\(indent)fill \(Self.r(r)) \(Self.n(radius)) \(color(c))")
      case .stroke(let r, let radius, let c, let w):
        add("\(indent)stroke \(Self.r(r)) \(Self.n(radius)) \(color(c)) \(Self.n(w))")
      case .line(let a, let b, let c, let w):
        add("\(indent)line \(Self.p(a)) \(Self.p(b)) \(color(c)) \(Self.n(w))")
      case .checkbox(let r, let checked, let radius):
        add("\(indent)checkbox \(Self.r(r)) \(checked) \(Self.n(radius))")
      case .header(let r, let radius, let c): add("\(indent)header \(Self.r(r)) \(Self.n(radius)) \(color(c))")
      case .clip(let r, let inner):
        add("\(indent)clip \(Self.r(r))")
        items(inner, runs: runs, indent: indent + "  ")
      case .cut(let r, let corners, let c, let border):
        add(
          "\(indent)cut \(Self.r(r)) \(Self.n(corners.top)) \(Self.n(corners.bottom)) \(color(c)) \(Self.n(border ?? 0))"
        )
      case .group(let space, let inner):
        add("\(indent)group \(Self.p(space.origin)) \(Self.n(space.scale)) \(space.isRepeated)")
        items(inner, runs: runs, indent: indent + "  ")
      case .image(let s): add("\(indent)image \(slot(s))")
      case .figure(let f, let r):
        add("\(indent)figure \(Self.r(r)) \(Self.s(f.image)) \(Self.n(f.captionX)) \(Self.n(f.captionTop))")
        if let c = f.caption { box("caption", c, runs: runs, indent: indent + "  ") }
        if let b = f.broken { box("broken", b, runs: runs, indent: indent + "  ") }
      case .annot(let a, let o):
        add(
          "\(indent)annot \(Self.p(o)) \(Self.n(a.width)) \(Self.n(a.height)) \(Self.n(a.baseline)) \(a.below) "
            + color(a.color))
        box("text", a.text, runs: runs, indent: indent + "  ")
        box("note", a.note, runs: runs, indent: indent + "  ")
      case .diagram(let paths, let texts, let r):
        add("\(indent)diagram \(Self.r(r)) \(paths.count) paths")
        for t in texts { add("\(indent)  label \(Self.p(t.origin)) \(Self.n(t.size)) \(t.text.debugDescription)") }
      case .ref(let r, let o): ref(r, o, runs: runs, indent: indent)
      case .bullet(let r, let kind, let c): add("\(indent)bullet \(Self.r(r)) \(kind) \(color(c))")
      case .math(let pic, let size, let origin, let c):
        add(
          "\(indent)math \(Self.p(origin)) \(Self.n(size)) \(Self.n(pic.width)) \(Self.n(pic.height)) "
            + "\(Self.n(pic.baseline)) \(pic.paths.count) \(color(c))")
      }
    }
  }

  private mutating func text(_ t: TextBlock, runs: Bool, indent: String) {
    let d = t.display
    var head = "\(indent)text \(Self.r(t.frame)) \(Self.n(t.widest)) \(t.caret ? "caret" : "still")"
    head += " \(t.sourceStart)..\(d.endSource)"
    if let s = t.scroller { head += " scroller \(Self.r(s.box)) \(Self.n(s.room)) \(s.start)" }
    add(head)
    if runs {
      add("\(indent)  map " + map(d))
      for (r, u) in d.links { add("\(indent)  link \(r.location) \(r.length) \(u)") }
      for (r, l, g) in d.refs { add("\(indent)  refs \(r.location) \(r.length) \(l) \(g ?? "-")") }
    }
    for l in t.lines {
      let s = (d.string.string as NSString).substring(with: l.range)
      add("\(indent)  line \(Self.p(l.origin)) \(Self.n(l.top)) \(Self.n(l.height)) \(s.debugDescription)")
      if runs { self.runs(l.painted, indent: indent + "    ") }
    }
  }

  private func map(_ d: DisplayText) -> String {
    var out: [String] = []
    var i = 0
    while i < d.toSource.count {
      var k = i
      while k + 1 < d.toSource.count, d.toSource[k + 1] == d.toSource[k] + 1, d.sourceEnds[k] == d.toSource[k] + 1 {
        k += 1
      }
      out.append("\(d.toSource[i])..\(d.sourceEnds[k])x\(k - i + 1)")
      i = k + 1
    }
    return out.joined(separator: " ")
  }

  private mutating func box(_ name: String, _ b: BoxText, runs: Bool, indent: String) {
    add("\(indent)\(name) \(Self.s(b.size))")
    for l in b.lines {
      add("\(indent)  line \(Self.p(l.origin)) \(Self.n(l.painted.width))")
      if runs { self.runs(l.painted, indent: indent + "    ") }
    }
  }

  private mutating func ref(_ r: RefBox, _ o: CGPoint, runs: Bool, indent: String) {
    add(
      "\(indent)ref \(Self.p(o)) \(r.label) \(r.target ?? "-") \(r.found) \(Self.n(r.width)) \(Self.n(r.ascent)) "
        + "\(Self.n(r.descent)) \(Self.n(r.titleX)) \(Self.n(r.badgeX)) \(color(r.color)) \(color(r.lineColor)) "
        + "\(color(r.strike)) \(r.solidOnHover) \(r.badgeStruck)")
    guard runs else { return }
    switch r.mark {
    case .arrow: add("\(indent)  arrow")
    case .warn: add("\(indent)  warn")
    case .seal(let s, let l, let c, let size, let outer):
      add("\(indent)  seal \(s.text) \(color(c)) \(Self.s(size))")
      self.runs(l, indent: indent + "    ")
      if let outer {
        add("\(indent)  outer \(color(outer.color)) \(Self.n(outer.width))")
        self.runs(outer.line, indent: indent + "    ")
      }
    }
    if let t = r.title { self.runs(t, indent: indent + "  title ") }
    if let b = r.badge { self.runs(b, indent: indent + "  badge ") }
  }

  private mutating func runs(_ l: PaintedLine, indent: String) {
    var last = ""
    var width: CGFloat = 0
    var length = 0
    func flush(_ out: inout [String]) {
      if !last.isEmpty { out.append("\(indent)\(length) \(Self.n(width)) \(last)") }
    }
    for (i, run) in (CTLineGetGlyphRuns(l.line) as! [CTRun]).enumerated() {
      let ink =
        switch l.glyphs {
        case .oneInk(let ink): ink
        case .runByRun(let runs): runs[i].ink
        }
      let k = look(run, ink)
      if k != last || k.contains("atom") {
        flush(&lines)
        last = k
        width = 0
        length = 0
      }
      width += CGFloat(CTRunGetTypographicBounds(run, CFRange(), nil, nil, nil))
      length += CTRunGetStringRange(run).length
    }
    flush(&lines)
  }

  private func look(_ run: CTRun, _ ink: Ink) -> String {
    let a = CTRunGetAttributes(run) as NSDictionary
    let f = a[kCTFontAttributeName] as! CTFont
    var s = "\(CTFontCopyPostScriptName(f)) \(Self.n(CTFontGetSize(f)))"
    let slant = CTFontGetMatrix(f).c
    if slant != 0 { s += " slant \(Self.n(slant))" }
    s += " " + color(ink)
    if let w = a[Attr.strokeToFontSize] as? Double { s += " stroke \(Self.n(w))" }
    if let o = a[kCTBaselineOffsetAttributeName] as? CGFloat, o != 0 { s += " shift \(Self.n(o))" }
    if let c = a[Attr.highlight] as? Ink { s += " highlight \(color(c))" }
    if let c = a[Attr.underline] as? Ink { s += " underline \(color(c))" }
    if let c = a[Attr.strike] as? Ink { s += " strike \(color(c))" }
    if let b = a[Attr.box] as? InlineBox {
      s += " box \(color(b.fill)) \(color(b.stroke)) \(Self.n(b.radius)) \(Self.n(b.pad))"
    }
    if let t = a[Attr.atom] as? AtomBox {
      s += " atom \(Self.n(t.width)) \(Self.n(t.ascent)) \(Self.n(t.descent)) \(t.center)"
    }
    return s
  }

  static func differences(_ have: [String], _ want: [String]) -> [String] {
    var out: [String] = []
    for i in 0..<max(have.count, want.count) {
      let a = i < have.count ? have[i] : "(nothing)"
      let b = i < want.count ? want[i] : "(nothing)"
      if !same(a, b) { out.append("line \(i + 1):\n  now  \(a)\n  was  \(b)") }
    }
    return out
  }

  private static func same(_ a: String, _ b: String) -> Bool {
    if a == b { return true }
    let x = a.split(whereSeparator: { $0 == " " || $0 == "," || $0 == ":" })
    let y = b.split(whereSeparator: { $0 == " " || $0 == "," || $0 == ":" })
    return x.count == y.count
      && zip(x, y).allSatisfy { p, q in
        if p == q { return true }
        guard let u = Double(p), let v = Double(q) else { return false }
        return abs(u - v) < 0.0025
      }
  }
}
