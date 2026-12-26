import CoreGraphics
import Foundation
import MarkdownCore
import TypesetCore

public final class MarkdownFlow: @unchecked Sendable {
  let inputs: FlowInputs
  let counters: [BlockCounters]
  private(set) var ids: [BlockID] = []
  private(set) var farthestLead: [Int] = []
  private let gaps: BlockGaps
  private let edges: [BlockGaps.Edges]
  private let lock = NSLock()
  private var prepared: [FlowBlock?]
  private var kept: [KeptBlock?]
  private var rowsMade = RecentValues<RowKey, LeafRows>()
  private var tablesSet = RecentValues<TableKey, SetTable>()
  private var figuresSet = RecentValues<FigureKey, SetFigure>()

  public var document: MarkdownDocument { inputs.document }
  public var typography: MarkdownTypography { inputs.typography }
  public var options: FlowOptions { inputs.options }
  var rules: [BlockRule] { inputs.rules }
  var resources: MarkdownResources { inputs.resources }
  var info: MDLayoutInfo? { inputs.info }

  public convenience init(
    _ document: MarkdownDocument, typography: MarkdownTypography, resources: MarkdownResources,
    info: MDLayoutInfo? = nil, options: FlowOptions = FlowOptions(),
    rule: @Sendable (MDBlock) -> BlockRule = { _ in BlockRule() }
  ) {
    let inputs = FlowInputs(
      document: document, typography: typography, resources: resources, info: info, options: options,
      rules: document.blocks.map(rule))
    self.init(inputs) { $0.document.blocks.map { _ in .new() } }
  }

  init(_ inputs: FlowInputs, ids: (MarkdownFlow) -> [BlockID]) {
    self.inputs = inputs
    let (document, typography, resources, info) = (
      inputs.document, inputs.typography, inputs.resources, inputs.info
    )
    var count = BlockCounter(drawsDiagram: { Self.draws($0, resources, typography, info) })
    counters =
      [count.counters]
      + document.blocks.map { block in
        count.add(block)
        return count.counters
      }
    gaps = BlockGaps(typography, resources)
    edges = zip(document.blocks, inputs.rules).map { block, rule in
      BlockGaps(typography.overriding(rule.paragraph, for: block), resources).edges(block)
    }
    prepared = Array(repeating: nil, count: document.blocks.count)
    kept = Array(repeating: nil, count: document.blocks.count)
    farthestLead = Self.farthestLeads(document.blocks.indices.map { placement(of: $0).maximumLead })
    self.ids = ids(self)
  }

  private static func draws(
    _ block: MDBlock, _ resources: MarkdownResources, _ typography: MarkdownTypography, _ info: MDLayoutInfo?
  ) -> Bool {
    guard info?.wrap != nil, let renderer = resources.diagrams, let source = block.code?.string else {
      return resources.diagrams != nil
    }
    let result = renderer.diagram(
      source, fonts: typography.fonts.body, maxWidth: nil, cornerRadius: typography.metrics.radius / 2)
    if case .ok = result { return true }
    return false
  }

  var count: Int { document.blocks.count }
  var mathTextFont: [String]? { (resources.math as? JSEngines)?.textFont }
  var narrowestLine: CGFloat { options.minimumWrapEms * typography.metrics.em(1) }

  func gap(after p: Int, before b: Int) -> CGFloat { gaps.gap(after: edges[p], before: edges[b]) }

  func isFigure(_ block: Int) -> Bool {
    if case .mermaid = document.blocks[block].kind { return resources.diagrams != nil }
    return document.blocks[block].onlyImage != nil
  }

  func placement(of block: Int) -> Placement {
    let rule = rules[block]
    let isAllowed =
      switch rule.placement {
      case .inline: true
      case .top, .bottom: isFigure(block) || isTable(block)
      case .wrap: isFigure(block) && rule.span == .column
      }
    return isAllowed ? rule.placement : .inline
  }

  func isTable(_ block: Int) -> Bool {
    if case .table = document.blocks[block].kind { true } else { false }
  }

  func hasRoom(beside width: CGFloat, _ spacing: CGFloat, in column: CGFloat) -> Bool {
    column - min(width, column) - spacing >= narrowestLine
  }

  func tasks(before block: Int) -> Int { counters[safe: block]?.tasks ?? 0 }

  func scales(for block: Int) -> MinimumScales {
    rules[block].minimumScale.map { MinimumScales(all: $0) } ?? options.minimumScales
  }

  func block(_ i: Int) -> FlowBlock {
    if let ready = lock.withLock({ prepared[i] }) { return ready }
    let block = document.blocks[i]
    if let kept = lock.withLock({ kept[i] }) { return keep(kept.moved(to: block.range.lowerBound), at: i) }
    let rule = rules[i]
    var preparer = BlockPreparer(
      typography: typography.overriding(rule.paragraph, for: block), resources: resources, info: info,
      source: document.source, counters: counters[i])
    preparer.wrapsCode = options.overflow == .fit
    preparer.figureStyle = FigureStyle(maximumSize: rule.maximumSize, captionPrefix: rule.captionPrefix)
    return keep(FlowBlock(preparer.top(block)), at: i)
  }

  private func keep(_ made: FlowBlock, at i: Int) -> FlowBlock {
    lock.withLock {
      if let ready = prepared[i] { return ready }
      prepared[i] = made
      kept[i] = nil
      return made
    }
  }

  func takeBlocks(from old: MarkdownFlow) {
    let placeOfID = Dictionary(uniqueKeysWithValues: zip(old.ids, old.ids.indices))
    let blocks = old.lock.withLock {
      zip(old.document.blocks, zip(old.prepared, old.kept)).map { block, made in
        made.0.map { KeptBlock(content: $0, start: block.range.lowerBound) } ?? made.1
      }
    }
    let taken = ids.indices.map { i -> KeptBlock? in
      guard let from = placeOfID[ids[i]] else { return nil }
      return counters[i].numbersAlike(old.counters[from], for: document.blocks[i]) ? blocks[from] : nil
    }
    lock.withLock { kept = taken }
  }

  private struct TableKey: Hashable {
    let block: Int
    let table: Int
    let width: CGFloat
    let scales: MinimumScales
  }

  private struct RowKey: Hashable {
    let block: Int
    let leaf: Int
    let start: LeafPosition?
    let width: CGFloat
    let height: CGFloat?
  }

  private struct FigureKey: Hashable {
    let block: Int
    let size: ColumnSize
  }

  func figure(_ block: Int, in size: ColumnSize) -> SetFigure {
    let key = FigureKey(block: block, size: size)
    if let set = lock.withLock({ figuresSet[key] }) { return set }
    let set = SetFigure(block, of: self, in: size)
    lock.withLock { figuresSet[key] = set }
    return set
  }

  func table(_ index: Int, of block: Int, in width: CGFloat) -> (PreparedTable, SetTable) {
    let table = self.block(block).leaves.tables[index]
    let key = TableKey(block: block, table: index, width: width, scales: scales(for: block))
    if let set = lock.withLock({ tablesSet[key] }) { return (table, set) }
    let fitting = options.overflow == .fit ? Fitting(height: .infinity, scales: key.scales) : nil
    let set = SetTable(table, width: .limited(width), fitting: fitting)
    lock.withLock { tablesSet[key] = set }
    return (table, set)
  }

  func setter(for block: Int, in column: ColumnSize) -> RowSetter {
    RowSetter(
      width: .limited(column.width), overflow: options.overflow,
      fitting: Fitting(height: column.height, scales: scales(for: block)))
  }

  func rows(
    of leaf: Int, in block: Int, from start: LeafPosition?, column: ColumnSize, rooms: TextRooms? = nil
  ) -> LeafRows {
    let content = self.block(block)
    let isKept = rooms == nil
    let key = RowKey(
      block: block, leaf: leaf, start: start, width: column.width,
      height: content.facts[leaf].dependsOnHeight ? column.height : nil)
    if isKept, let made = lock.withLock({ rowsMade[key] }) { return made }
    let source = content.leaves.leaves[leaf]
    var table: (PreparedTable, SetTable)?
    if case .tableRow(let index, _) = source.content {
      table = self.table(index, of: block, in: column.width - source.insets.left - source.insets.right)
    }
    let made = setter(for: block, in: column).rows(
      of: source, table: table,
      from: RowStart(characters: start?.characters ?? [], previousLine: start?.previousLine, rooms: rooms))
    if isKept { lock.withLock { rowsMade[key] = made } }
    return made
  }
}

struct ColumnSize: Hashable {
  var width: CGFloat
  var height: CGFloat
}

struct RecentValues<Key: Hashable, Value> {
  private static var capacity: Int { 2_000 }
  private var recent: [Key: Value] = [:]
  private var older: [Key: Value] = [:]

  subscript(key: Key) -> Value? {
    mutating get {
      if let value = recent[key] { return value }
      guard let value = older[key] else { return nil }
      self[key] = value
      return value
    }
    set {
      if recent.count >= Self.capacity {
        older = recent
        recent = [:]
      }
      recent[key] = newValue
    }
  }
}

struct FlowBlock {
  struct LeafFacts {
    var role = ColumnRow.Role.bodyLine
    var isParagraph = false
    var staysWhole = false
    var dependsOnHeight = false
    var narrowsBesideFigures = false
    var covers: [Int] = []
  }

  let leaves: BlockLeaves
  let facts: [LeafFacts]

  init(_ leaves: BlockLeaves) {
    self.leaves = leaves
    var facts = leaves.leaves.map { Self.facts(of: $0.content) }
    for (c, cover) in leaves.covers.enumerated() {
      for leaf in cover.leaves {
        facts[leaf].covers.append(c)
        if case .quote = cover.kind { facts[leaf].narrowsBesideFigures = false }
      }
    }
    self.facts = facts
  }

  private static func facts(of content: Leaf.Content) -> LeafFacts {
    var facts = LeafFacts()
    switch content {
    case .text(let text):
      facts.dependsOnHeight = text.display.dependsOnWidth || text.display.holdsAtoms
      facts.narrowsBesideFigures = text.role == .body || text.role == .heading
      facts.isParagraph = text.role == .body
      facts.staysWhole = text.role == .caption
      facts.role =
        switch text.role {
        case .body: .bodyLine
        case .heading: .heading
        case .figure: .figure
        case .caption: .separator
        }
    case .codeLine: facts.staysWhole = true
    case .tableRow, .formula: facts.dependsOnHeight = true
    case .diagram:
      facts.dependsOnHeight = true
      facts.role = .figure
    case .rule, .empty: facts.role = .separator
    }
    return facts
  }
}

struct BlockCounter {
  private(set) var counters = BlockCounters()
  let drawsDiagram: (MDBlock) -> Bool

  init(drawsDiagram: @escaping (MDBlock) -> Bool) { self.drawsDiagram = drawsDiagram }

  mutating func add(_ block: MDBlock) {
    switch block.kind {
    case .paragraph, .heading: add(block.inlines)
    case .quote(let children): for child in children { add(child) }
    case .list(let list):
      for item in list.items {
        if item.checked != nil { counters.tasks += 1 }
        for child in item.children { add(child) }
      }
    case .code: counters.codes += 1
    case .mermaid: if !drawsDiagram(block) { counters.codes += 1 }
    case .table(let table):
      counters.tables += 1
      for cell in table.rows.joined() { add(cell.inlines) }
      if let caption = table.caption { add(caption.inlines) }
    case .math, .rule, .html: break
    }
  }

  static func counters(of block: MDBlock) -> BlockCounters {
    var count = BlockCounter { _ in true }
    count.add(block)
    return count.counters
  }

  private mutating func add(_ inlines: [MDInline]) {
    for inline in inlines {
      if case .atom(.image(let image)) = inline.kind { counters.images[image.src, default: 0] += 1 }
      add(inline.children)
    }
  }
}

extension MDBlock {
  var directImages: [MDImage] {
    inlines.compactMap { inline -> MDImage? in
      guard case .atom(.image(let image)) = inline.kind else { return nil }
      return image
    }
  }

  var onlyImage: MDImage? {
    guard case .paragraph = kind, let text = inlineText, inlines.count == 1, let image = directImages.first,
      text.string.trimmingCharacters(in: .whitespaces).utf16.count == inlines[0].range.count
    else { return nil }
    return image
  }
}

extension MarkdownTypography {
  func overriding(_ style: ParagraphStyle?, for block: MDBlock) -> MarkdownTypography {
    guard let style else { return self }
    var out = self
    switch block.kind {
    case .heading: out.paragraphs.headings = [style]
    case .list: out.paragraphs.list = style
    case .quote: out.paragraphs.quote = style
    default: out.paragraphs.body = style
    }
    return out
  }
}
