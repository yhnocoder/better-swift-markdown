import Foundation
import MarkdownCore
import Synchronization

struct BlockID: Hashable, Sendable {
  private static let made = Atomic(0)
  private let number: Int

  static func new() -> BlockID { BlockID(number: made.add(1, ordering: .relaxed).newValue) }
}

struct FlowInputs: Sendable {
  var document: MarkdownDocument
  var typography: MarkdownTypography
  var resources: MarkdownResources
  var info: MDLayoutInfo?
  var options: FlowOptions
  var rules: [BlockRule]
}

struct BlockSettings: Hashable {
  var rule: BlockRule
  var tables: [MDLayoutInfo.Table?]
  var wrappedCodes: [Int]
}

extension MarkdownFlow {
  private func settings(of block: Int) -> BlockSettings {
    let (before, after) = (counters[block], counters[block + 1])
    return BlockSettings(
      rule: rules[block], tables: (before.tables..<after.tables).map { info?.tables?[safe: $0] ?? nil },
      wrappedCodes: (before.codes..<after.codes).filter { info?.wrap?.contains($0) == true }.map { $0 - before.codes })
  }

  public func updating(
    to document: MarkdownDocument, info: MDLayoutInfo?, rule: @Sendable (MDBlock) -> BlockRule
  ) -> MarkdownFlow {
    var inputs = inputs
    inputs.document = document
    inputs.info = info
    inputs.rules = document.blocks.map(rule)
    let new = MarkdownFlow(inputs) { BlockMatching(from: self, to: $0).ids }
    new.takeBlocks(from: self)
    return new
  }

  public func updating(resources: MarkdownResources, changed: [MarkdownResourceChange]) -> MarkdownFlow {
    var inputs = inputs
    inputs.resources = resources
    let changes = ResourceChanges(changed, from: self.resources, to: resources)
    let new = MarkdownFlow(inputs) { new in
      self.ids.indices.map { i in
        let isSame =
          !changes.affect(self.document.blocks[i], in: self.document) && self.settings(of: i) == new.settings(of: i)
        return isSame ? self.ids[i] : .new()
      }
    }
    new.takeBlocks(from: self)
    return new
  }

  fileprivate struct BlockMatching {
    let ids: [BlockID]

    private struct Content: Hashable {
      let text: ArraySlice<UInt16>
      let settings: BlockSettings
    }

    init(from old: MarkdownFlow, to new: MarkdownFlow) {
      let (oldText, newText) = (Array(old.document.source.utf16), Array(new.document.source.utf16))
      let (oldBlocks, newBlocks) = (old.document.blocks, new.document.blocks)
      let isSame = { (i: Int, j: Int) in
        let (a, b) = (oldBlocks[i], newBlocks[j])
        return oldText[a.range] == newText[b.range]
          && a.shifted(b.range.lowerBound - a.range.lowerBound) == b && old.settings(of: i) == new.settings(of: j)
      }
      var ids: [BlockID?] = Array(repeating: nil, count: newBlocks.count)
      var first = 0
      while first < min(oldBlocks.count, newBlocks.count), isSame(first, first) {
        ids[first] = old.ids[first]
        first += 1
      }
      var (oldEnd, newEnd) = (oldBlocks.count, newBlocks.count)
      while oldEnd > first, newEnd > first, isSame(oldEnd - 1, newEnd - 1) {
        (oldEnd, newEnd) = (oldEnd - 1, newEnd - 1)
        ids[newEnd] = old.ids[oldEnd]
      }
      let unmatched = Dictionary(grouping: first..<oldEnd) {
        Content(text: oldText[oldBlocks[$0].range], settings: old.settings(of: $0))
      }
      var taken: [Content: Int] = [:]
      for j in first..<newEnd {
        let content = Content(text: newText[newBlocks[j].range], settings: new.settings(of: j))
        guard let i = unmatched[content]?[safe: taken[content, default: 0]], isSame(i, j) else { continue }
        ids[j] = old.ids[i]
        taken[content, default: 0] += 1
      }
      self.ids = ids.map { $0 ?? .new() }
    }
  }
}
