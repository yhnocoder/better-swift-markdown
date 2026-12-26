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
      found = Formula(source: atom.source, frame: space.toOuter(atom.frame))
    }
    return found
      ?? lines.first { $0.isFormula && $0.frame.contains(point) }
      .map { Formula(source: $0.source, frame: $0.frame) }
  }

  public func breakPlaces() -> [BreakPlace] {
    let keep = flow.options.keep
    return stacks.filter(\.isText).flatMap { stack in
      let isLast = stack.column == nil || stack.column == region.columns.count - 1
      let filler = ColumnFiller(
        height: .infinity, linesBeforeBreak: isLast ? keep.linesAtRegionBottom : keep.linesAtColumnBottom,
        linesAfterBreak: isLast ? keep.linesAtRegionTop : keep.linesAtColumnTop)
      let rows = stack.rows
      let shown = stack.lines.filter { !$0.isRepeated }
      return filler.legalBreaks(
        rowAt: { i, _ in rows[safe: i]?.facts }, linesLeftInParagraph: { rows[$0].linesLeftInLeaf }
      ).map { BreakPlace(y: shown[$0 - 1].frame.maxY, column: stack.column, source: shown[$0 - 1].source.upperBound) }
    }
  }
}
