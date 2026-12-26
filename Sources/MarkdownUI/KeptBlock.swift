import MarkdownCore

struct KeptBlock {
  var content: FlowBlock
  var start: Int

  func moved(to start: Int) -> FlowBlock {
    start == self.start ? content : FlowBlock(content.leaves.shifted(by: start - self.start))
  }
}

extension BlockCounters {
  func numbersAlike(_ other: BlockCounters, for block: BlockCounters) -> Bool {
    let hasTasks = block.tasks != tasks
    let sources = block.images.filter { $0.value != images[$0.key, default: 0] }.keys
    return (!hasTasks || tasks == other.tasks)
      && sources.allSatisfy { images[$0, default: 0] == other.images[$0, default: 0] }
  }
}

extension BlockLeaves {
  func shifted(by distance: Int) -> BlockLeaves {
    var out = self
    out.moveSource(by: distance)
    return out
  }
}

extension Leaf {
  mutating func moveSource(by distance: Int) {
    source = (source.lowerBound + distance)..<(source.upperBound + distance)
    switch content {
    case .text(var text):
      text.moveSource(by: distance)
      content = .text(text)
    case .codeLine(var line, let wraps):
      line.text.moveSource(by: distance)
      content = .codeLine(line, wraps: wraps)
    case .diagram, .formula, .tableRow, .rule, .empty: break
    }
  }
}

extension Cover {
  mutating func moveSource(by distance: Int) {
    switch kind {
    case .listItem(.number(var text), let minimumHeight):
      text.display.moveSource(by: distance)
      kind = .listItem(.number(text), minimumHeight: minimumHeight)
    case .panel(let radius, let textPadding, let bodyStart?):
      kind = .panel(radius: radius, textPadding: textPadding, scrollerBodyStart: bodyStart + distance)
    case .space, .listItem, .quote, .panel, .frame, .table: break
    }
  }
}

extension PreparedTable {
  mutating func moveSource(by distance: Int) {
    for row in cells.indices {
      for column in cells[row].indices { cells[row][column].moveSource(by: distance) }
    }
    caption?.text.moveSource(by: distance)
  }
}

extension PreparedText {
  mutating func moveSource(by distance: Int) {
    if holdsCaret { display.moveSource(by: distance) }
  }
}

extension DisplayText {
  mutating func moveSource(by distance: Int) {
    toSource = toSource.map { $0 + distance }
    sourceEnds = sourceEnds.map { $0 + distance }
    endSource += distance
    startSource = startSource.map { $0 + distance }
  }
}
