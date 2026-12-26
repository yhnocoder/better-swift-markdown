import CoreGraphics
import Foundation
import TypesetCore

extension MarkdownFragment {
  public struct SelectionRect: Sendable, Hashable {
    public let rect: CGRect
    public let isRepeated: Bool
  }

  public struct Formula: Sendable, Hashable {
    public let source: Range<Int>
    public let frame: CGRect
    public let isRepeated: Bool
  }

  public struct BreakPlace: Sendable, Hashable {
    public let y: CGFloat
    public let column: Int?
    public let source: Int
  }

  public func hit(_ point: CGPoint) -> MarkdownHit {
    guard let i = nearestStack(to: point) else {
      return .text(offset: start.text.block == 0 ? 0 : sourceRange?.lowerBound ?? 0)
    }
    let tasksAbove = stacks[..<i].reduce(firstTask) { $0 + $1.taskCount }
    return [stacks[i].item].hit(pullingToEnd(point, of: i), firstTask: tasksAbove)
  }

  private func nearestStack(to point: CGPoint) -> Int? {
    let across = { (column: MarkdownRegion.Column) in max(column.x - point.x, point.x - column.x - column.width, 0) }
    let nearest = region.columns.indices.min { across(region.columns[$0]) < across(region.columns[$1]) }
    let isBeside = { (stack: BuiltStack) in stack.frame.minX <= point.x && point.x <= stack.frame.maxX }
    let candidates = stacks.indices.filter { stacks[$0].column == nil || stacks[$0].column == nearest }
    let distances = stacks.map { ($0.distance(down: point.y), isBeside($0) ? 0 : 1) }
    return (candidates.isEmpty ? Array(stacks.indices) : candidates).min { distances[$0] < distances[$1] }
  }

  private func pullingToEnd(_ point: CGPoint, of i: Int) -> CGPoint {
    let stack = stacks[i]
    guard point.y > stack.frame.maxY, let last = stack.lines.last else { return point }
    return CGPoint(x: stack.frame.maxX, y: last.frame.maxY - 1)
  }

  public func selectionRects(_ source: Range<Int>) -> [SelectionRect] {
    var out: [SelectionRect] = []
    for stack in stacks {
      [stack.item].forEach(in: LocalSpace()) { item, space in
        guard case .text(let text) = item, text.caret, text.meets(source) else { return }
        out += text.selectionRects(source).map { SelectionRect(rect: space.toOuter($0), isRepeated: space.isRepeated) }
      }
      out += stack.lines.filter { $0.isDrawnWhole && $0.source.overlaps(source) }
        .map { SelectionRect(rect: $0.frame, isRepeated: false) }
    }
    return out
  }

  public func formula(at point: CGPoint) -> Formula? {
    var found: Formula?
    items.forEach(in: LocalSpace()) { item, space in
      guard case .text(let text) = item, let atom = text.atom(at: space.toInner(point)),
        case .math = atom.box.content
      else { return }
      found = Formula(source: atom.source, frame: space.toOuter(atom.frame), isRepeated: space.isRepeated)
    }
    return found ?? displayFormulas.first { $0.frame.contains(point) }
  }

  public var formulas: [Formula] {
    var inline: [Formula] = []
    items.forEach(in: LocalSpace()) { item, space in
      guard case .text(let text) = item else { return }
      for atom in text.lines.flatMap(text.atoms) {
        guard case .math = atom.box.content else { continue }
        inline.append(
          Formula(source: atom.source, frame: space.toOuter(atom.frame), isRepeated: space.isRepeated))
      }
    }
    return (inline + displayFormulas).sorted { $0.source.lowerBound < $1.source.lowerBound }
  }

  private var displayFormulas: [Formula] {
    lines.filter(\.isFormula).map { Formula(source: $0.source, frame: $0.frame, isRepeated: $0.isRepeated) }
  }

  public var headings: [MarkdownHeading] {
    flow.document.blocks[textBlocks].filter { shows($0.range.lowerBound) }.compactMap(flow.heading)
  }

  private var textBlocks: Range<Int> { start.text.block..<min(flow.count, end.text.block + 1) }

  public func shows(_ offset: Int) -> Bool {
    guard let block = flow.block(holding: offset) else { return false }
    if floats.contains(block) { return true }
    guard !start.placedAhead.contains(block), !end.pending.contains(block), textBlocks.contains(block),
      let place = flow.place(of: offset)
    else { return false }
    return place.isAtOrAfter(start.text) && !place.isAtOrAfter(end.text)
  }

  public func breakPlaces() -> [BreakPlace] {
    let keep = flow.options.keep
    let texts = stacks.filter(\.isText)
    var run = KeptRun()
    return texts.enumerated().flatMap { i, stack in
      let isLast = stack.column == nil || stack.column == region.columns.count - 1
      let filler = ColumnFiller(
        height: .infinity, linesBeforeBreak: isLast ? keep.linesAtRegionBottom : keep.linesAtColumnBottom,
        linesAfterBreak: isLast ? keep.linesAtRegionTop : keep.linesAtColumnTop)
      let rows = stack.rows
      let next = i + 1 < texts.count ? texts[i + 1].rows.first : rowAfterEnd
      let isBrokenByRule = next.map { $0.start.isAtBlockStart && flow.rules[$0.start.block].breakBefore != .none }
      let facts = rows.map(\.facts) + (isBrokenByRule == false ? [next?.facts].compactMap(\.self) : [])
      if i > 0, stack.column != nil, texts[i - 1].column != nil { run = KeptRun() }
      let above = run
      for row in rows { run.add(row.facts) }
      let isEndGivenUp = relaxed.contains { $0.source == rows.last?.source }
      let shown = stack.lines.filter { !$0.isRepeated }
      return filler.legalBreaks(
        after: above, rowAt: { i, _ in facts[safe: i] },
        linesLeftInParagraph: { $0 == rows.count - 1 ? .max : rows[$0].linesLeftInLeaf }
      ).filter { $0 < rows.count || ($0 == rows.count && !isEndGivenUp) }.map {
        BreakPlace(y: shown[$0 - 1].frame.maxY, column: stack.column, source: shown[$0 - 1].source.upperBound)
      }
    }
  }

  private var rowAfterEnd: FlowRow? {
    guard let column = region.columns.first else { return nil }
    let space = ColumnSpace(
      x: 0, top: 0, width: column.width, height: .infinity, fullHeight: region.height, isLastInRegion: true)
    let reader = FlowReader(flow)
    reader.enter(following, following: following, from: end)
    return ColumnRows(
      reader, from: end.text, in: space, limit: flow.count, elsewhere: Set(end.pending + end.placedAhead)
    ).row(at: 0, top: 0)
  }
}
