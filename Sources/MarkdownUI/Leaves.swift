import CoreGraphics

struct Leaf {
  enum Content {
    case text(PreparedText)
    case codeLine(PreparedCode.Line, wraps: Bool)
    case diagram(PreparedDiagram)
    case formula(SizedFormula, hasLetters: Bool, color: Ink, padding: CGFloat)
    case tableRow(table: Int, row: Int)
    case rule
    case empty
  }
  var content: Content
  var insets: (left: CGFloat, right: CGFloat)
  var gapBefore: CGFloat = 0
  var source = 0..<0
}

struct Cover {
  enum Kind {
    case space
    case listItem(PreparedList.Marker, minimumHeight: CGFloat)
    case quote(barWidth: CGFloat)
    case panel(radius: CGFloat, textPadding: CGFloat, scrollerBodyStart: Int?)
    case frame(radius: CGFloat)
    case table(Int)
  }
  var kind: Kind
  var x: CGFloat
  var leaves: Range<Int>
  var padding: (top: CGFloat, bottom: CGFloat)
}

struct BlockLeaves {
  static let tableLine: CGFloat = 1
  private static let openMathCornerRadius: CGFloat = 6

  private(set) var leaves: [Leaf] = []
  private(set) var covers: [Cover] = []
  private(set) var tables: [PreparedTable] = []

  init(_ block: PreparedBlock) { add(block, (0, 0)) }

  mutating func moveSource(by distance: Int) {
    for i in leaves.indices { leaves[i].moveSource(by: distance) }
    for i in covers.indices { covers[i].moveSource(by: distance) }
    for i in tables.indices { tables[i].moveSource(by: distance) }
  }

  private var source = 0..<0

  private typealias Insets = (left: CGFloat, right: CGFloat)

  private mutating func add(_ block: PreparedBlock, _ insets: Insets, gapBefore: CGFloat = 0) {
    let first = leaves.count
    let outerSource = source
    source = block.source
    defer { source = outerSource }
    add(block.content, insets)
    leaves[first].gapBefore += gapBefore
  }

  private mutating func add(_ content: PreparedBlock.Content, _ insets: Insets) {
    let first = leaves.count
    switch content {
    case .text(let text):
      append(.text(text), insets)
    case .quote(let children, let bar, let padding):
      cover(.quote(barWidth: bar), insets) {
        $0.add(children, (insets.left + padding + bar, insets.right))
      }
    case .list(let list):
      add(list, insets)
    case .code(let code):
      add(code, insets)
    case .openDiagram(let code, let diagram?, let gap):
      add(code, insets)
      append(.diagram(diagram), insets, gapBefore: gap)
    case .openDiagram(let code, nil, let gap):
      cover(.space, insets, padding: (0, gap)) { $0.add(code, insets) }
    case .diagram(let diagram):
      append(.diagram(diagram), insets)
    case .math(let math):
      add(math, insets)
    case .openMath(let tex, let math, let padding):
      cover(.frame(radius: Self.openMathCornerRadius), insets, padding: (padding, 0)) {
        $0.append(.text(tex), (insets.left + padding, insets.right + padding))
        $0.add(math, insets)
      }
    case .table(let table):
      add(table, insets)
    case .rule:
      append(.rule, insets)
    case .nothing:
      break
    }
    addEmptyLeafIfNone(since: first, insets)
  }

  private mutating func append(_ leaf: Leaf.Content, _ insets: Insets, gapBefore: CGFloat = 0) {
    leaves.append(Leaf(content: leaf, insets: insets, gapBefore: gapBefore, source: source))
  }

  private mutating func addEmptyLeafIfNone(since first: Int, _ insets: Insets) {
    if leaves.count == first { append(.empty, insets) }
  }

  private mutating func add(_ stack: PreparedStack, _ insets: Insets) {
    for (gapBefore, block) in stack.blocks { add(block, insets, gapBefore: gapBefore) }
  }

  private mutating func cover(
    _ kind: Cover.Kind, _ insets: Insets, padding: (top: CGFloat, bottom: CGFloat) = (0, 0),
    _ body: (inout BlockLeaves) -> Void
  ) {
    let at = covers.count
    let first = leaves.count
    covers.append(Cover(kind: kind, x: insets.left, leaves: first..<first, padding: padding))
    body(&self)
    addEmptyLeafIfNone(since: first, insets)
    covers[at].leaves = first..<leaves.count
  }

  private mutating func add(_ list: PreparedList, _ insets: Insets) {
    for item in list.items {
      let first = leaves.count
      let inner = (insets.left + item.textInset, insets.right)
      cover(.listItem(item.marker, minimumHeight: item.minimumHeight), inner) { $0.add(item.children, inner) }
      leaves[first].gapBefore += item.gapBefore
    }
  }

  private mutating func add(_ code: PreparedCode, _ insets: Insets) {
    let (vertical, horizontal) = code.padding
    let kind = Cover.Kind.panel(
      radius: code.radius, textPadding: horizontal, scrollerBodyStart: code.wraps ? nil : code.bodyStart)
    cover(kind, insets, padding: (vertical, vertical)) {
      for line in code.lines {
        $0.append(.codeLine(line, wraps: code.wraps), (insets.left + horizontal, insets.right + horizontal))
      }
    }
  }

  private mutating func add(_ math: PreparedMath, _ insets: Insets) {
    switch math {
    case .formula(let formula, let hasLetters, let color, let padding):
      append(.formula(formula, hasLetters: hasLetters, color: color, padding: padding), insets)
    case .source(let text, let padding):
      cover(.space, insets, padding: (padding, padding)) { $0.append(.text(text), insets) }
    }
  }

  private mutating func add(_ table: PreparedTable, _ insets: Insets) {
    let index = tables.count
    tables.append(table)
    cover(.table(index), insets, padding: (Self.tableLine, Self.tableLine)) {
      for row in table.cells.indices {
        $0.append(.tableRow(table: index, row: row), insets, gapBefore: row == 0 ? 0 : Self.tableLine)
      }
    }
    if let (gapBefore, text, gapAfter) = table.caption {
      let first = leaves.count
      cover(.space, insets, padding: (0, gapAfter)) { $0.append(.text(text), insets) }
      leaves[first].gapBefore += gapBefore
    }
  }
}
