import CodeUI
import CoreGraphics
import Foundation
import MarkdownCore
import Synchronization
import Testing

@testable import MarkdownUI

final class CountingResources: MarkdownResources {
  let asked = Mutex(Set<String>())
  let images = Mutex(BaselineResources.sizes)
  let titles = Mutex([String: String]())
  let keywords = Mutex(Set<String>())
  let math: MathTypesetter? = engines
  let diagrams: DiagramRenderer? = engines
  let mathPreamble = ""

  func imageSize(_ src: String) -> CGSize? { images.withLock { $0[src] } }
  func ref(label: String, target: String?) -> MarkdownRefHit? {
    asked.withLock { _ = $0.insert(label) }
    return titles.withLock { $0[label] }.map { .found(title: $0, seal: nil) }
  }
  func highlight(lines: [String], language: String) -> [[CodeRun]]? { nil }
}

struct RandomText {
  var random: SeededNumbers
  var made = 0

  init(_ seed: Int) { random = SeededNumbers(seed) }

  mutating func number(_ range: ClosedRange<Int>) -> Int { .random(in: range, using: &random) }

  mutating func block() -> String {
    made += 1
    let words = { (count: Int) in (0..<count).map { "w\($0)" }.joined(separator: " ") }
    switch number(0...15) {
    case 0: return "# Heading \(made)"
    case 1: return "## Wide heading \(made)"
    case 2, 3: return "![top\(number(0...4))](small.png)"
    case 4: return "![foot\(number(0...4))](small.png)"
    case 5: return "![topwide\(number(0...3))](wide.png)"
    case 6: return "![side](small.png)"
    case 7: return "| a\(made) | b |\n|---|---|\n| \(words(number(1...60))) | \(words(number(1...20))) |\n| c | d |"
    case 8: return "- item \(made)\n- [ ] task \(words(number(1...20)))"
    case 9: return "```\ncode \(made)\n\(words(30))\n```"
    case 10: return "Same words."
    case 11: return "Break \(["region", "column"][number(0...1)]) \(words(8))"
    case 12, 13:
      let place = ["top\(number(0...4))", "foot\(number(0...3))", "topwide\(number(0...3))"][number(0...2)]
      let rows = (0..<number(1...24)).map { "\n| r\($0) | \(words(number(1...6))) |" }.joined()
      return "| \(place) | b |\n|---|---|\(rows)"
    default: return "Text \(made) \(words(number(1...70)))"
    }
  }

  mutating func edit(_ blocks: inout [String]) {
    let at = number(0...max(0, blocks.count - 1))
    switch blocks.isEmpty ? 0 : number(0...6) {
    case 0, 1: blocks.insert(block(), at: at)
    case 2: blocks.remove(at: at)
    case 3: blocks[at] = block()
    case 4: blocks.insert(blocks.remove(at: at), at: number(0...blocks.count))
    case 5: blocks.removeSubrange(at..<min(blocks.count, at + number(1...4)))
    default: blocks[at] += "\n"
    }
  }
}

extension MDTable {
  var name: String { rows.first?.first?.text.string ?? "" }
}

@Suite(.serialized, .timeLimit(.minutes(1)))
struct PageUpdateTests {
  static let rule: @Sendable (MDBlock) -> BlockRule = { block in
    var rule = BlockRule()
    let text = block.plainText()
    let tableName: String? = if case .table(let table) = block.kind { table.name } else { nil }
    if let name = block.onlyImage?.alt ?? tableName {
      let lead = Int(name.filter(\.isNumber)) ?? 0
      if name.hasPrefix("top") { rule.placement = .top(maximumLead: lead) }
      if name.hasPrefix("foot") { rule.placement = .bottom(maximumLead: lead) }
      if name.hasPrefix("side") { rule.placement = .wrap(side: .left, width: 60, spacing: 8) }
      if name.contains("wide") { rule.span = .all }
      return rule
    }
    if text.hasPrefix("Wide") { rule.span = .all }
    if text.hasPrefix("Break region") { rule.breakBefore = .region }
    if text.hasPrefix("Break column") { rule.breakBefore = .column }
    return rule
  }

  static func flow(_ blocks: [String], _ resources: MarkdownResources = CountingResources()) -> MarkdownFlow {
    _ = testFonts
    return MarkdownFlow(
      MarkdownDocument(blocks.joined(separator: "\n\n")), typography: testTheme.typography, resources: resources,
      rule: rule)
  }

  static func template(_ seed: Int) -> @Sendable (Int) -> PageTemplate {
    let columns = seed % 3 + 1
    var usual = PaginatorTests.region(CGFloat(120 + seed % 5 * 30), columns: columns, width: CGFloat(columns * 150))
    usual.balance = [.never, .atEnd, .always][seed / 3 % 3]
    let (region, period) = (usual, [1, 2, 5][seed % 3])
    return { page in
      switch page % period {
      case 1: PaginatorTests.template(region, region)
      case 3: PaginatorTests.template()
      default: PaginatorTests.template(region)
      }
    }
  }

  static func expectSame(
    _ updated: MarkdownPaginator, asLaidOutAnewWith template: @escaping @Sendable (Int) -> PageTemplate,
    _ comment: String, comparingPages: Bool = true
  ) async throws {
    let flow = updated.flow
    let anew = MarkdownPaginator(
      MarkdownFlow(flow.inputs) { $0.ids.isEmpty ? $0.document.blocks.map { _ in .new() } : [] }, template: template)
    try await anew.layoutAll()
    try await updated.layoutAll()
    #expect(updated.pagination == anew.pagination, "\(comment)")
    guard comparingPages, updated.pagination == anew.pagination else { return }
    for index in 0..<updated.pagesLaidOut {
      let (have, want) = (try await updated.page(at: index), try await anew.page(at: index))
      #expect(have?.fullDump == want?.fullDump, "\(comment) page \(index)")
      if let have, let want, let range = want.sourceRange {
        #expect(rounded(have.selectionRects(range)) == rounded(want.selectionRects(range)))
        for y in stride(from: 0, to: want.size.height, by: 40) {
          let point = CGPoint(x: 90, y: y)
          #expect("\(String(describing: have.hit(point)))" == "\(String(describing: want.hit(point)))")
        }
      }
    }
  }

  @Test(arguments: 1...24) func updatedPagesAreThoseLaidOutAnew(_ seed: Int) async throws {
    var random = RandomText(seed)
    var blocks = (0..<random.number(5...45)).map { _ in random.block() }
    let template = Self.template(seed)
    var paginator = MarkdownPaginator(Self.flow(blocks), template: template)
    if seed % 4 > 0 { try await paginator.layoutAll() }
    for step in 1...6 {
      for _ in 0...random.number(0...1) { random.edit(&blocks) }
      let document = MarkdownDocument(blocks.joined(separator: "\n\n"))
      var info: MDLayoutInfo?
      if random.number(0...3) == 0 { info = MDLayoutInfo(tables: [.init(cols: [90, nil])]) }
      let flow = paginator.flow.updating(to: document, info: info, rule: Self.rule)
      paginator = paginator.updating(to: flow)
      if seed % 4 > 0 || step % 3 == 0 {
        try await Self.expectSame(
          paginator, asLaidOutAnewWith: template, "seed \(seed) step \(step)", comparingPages: step % 3 == 0)
      } else {
        _ = try await paginator.page(at: random.number(0...3))
      }
    }
  }

  static let numbered = (0..<120).map { "Paragraph [[R\($0)]] says the same few words as all of the others do here." }

  struct Updated {
    var blocks: Set<Int>
    var pages: Int
  }

  static func laidOutAgain(
    _ blocks: [String] = numbered, columns: Int = 1, rule: @escaping @Sendable (MDBlock) -> BlockRule = rule,
    template: (@Sendable (Int) -> PageTemplate)? = nil, _ change: (MarkdownFlow) -> MarkdownFlow
  ) async throws -> Updated {
    let template = template ?? { _ in PaginatorTests.template(PaginatorTests.region(150, columns: columns)) }
    let first = MarkdownPaginator(flow(blocks), template: template)
    try await first.layoutAll()
    let updated = first.updating(to: change(first.flow))
    try await expectSame(updated, asLaidOutAnewWith: template, "update")
    return Updated(blocks: try blocksLaidOutAgain(updated), pages: updated.pagesLaidOut)
  }

  static func blocksLaidOutAgain(_ paginator: MarkdownPaginator) throws -> Set<Int> {
    let pages = paginator.pagination
    let source = paginator.flow.document.source as NSString
    var out = Set<Int>()
    for (i, record) in pages.records.enumerated()
    where try paginator.knownPage(i, from: pages.boundaries[i], Cancellation()) == nil {
      for block in pages.boundaries[i].text.block..<min(record.farthest + 1, paginator.flow.count) {
        let range = paginator.flow.document.blocks[block].range
        let text = source.substring(with: NSRange(location: range.lowerBound, length: range.count))
        if let label = text.firstMatch(of: /\[\[R(\d+)\]\]/) { out.insert(Int(label.1)!) }
      }
    }
    return out
  }

  static func document(_ blocks: [String], separator: String = "\n\n") -> MarkdownDocument {
    MarkdownDocument(blocks.joined(separator: separator))
  }

  @Test(arguments: [0, 60, 119]) func anEditLaysOutOnlyThePagesAroundIt(_ at: Int) async throws {
    let updated = try await Self.laidOutAgain { flow in
      var blocks = Self.numbered
      blocks[at] = blocks[at].replacingOccurrences(of: "same", with: "four")
      return flow.updating(to: Self.document(blocks), info: nil, rule: Self.rule)
    }
    #expect(updated.pages > 20)
    #expect(!updated.blocks.isEmpty && updated.blocks.allSatisfy { abs($0 - at) < 16 }, "\(updated.blocks.sorted())")
  }

  @Test func blocksThatOnlyMoveInTheSourceAreNotLaidOutAgain() async throws {
    let updated = try await Self.laidOutAgain { flow in
      let document = Self.document(Self.numbered, separator: "\n   \n")
      #expect(document.blocks.count == flow.count && document.source.count > flow.document.source.count)
      return flow.updating(to: document, info: nil, rule: Self.rule)
    }
    #expect(updated.blocks.isEmpty)
  }

  @Test func whatThePageBeforeLookedAtCounts() async throws {
    var blocks = Self.numbered
    blocks.insert("# Last on its page", at: 40)
    let without = try await Self.laidOutAgain(blocks) { flow in
      var edited = blocks
      edited[41] = "# Another heading"
      return flow.updating(to: Self.document(edited), info: nil, rule: Self.rule)
    }
    #expect(without.blocks.contains(39))
    #expect(!without.blocks.contains(10))
  }

  @Test func aFigureWithALongLeadIsFoundByThePagesItMayReach() async throws {
    let updated = try await Self.laidOutAgain(columns: 2) { flow in
      var blocks = Self.numbered
      blocks.insert("![top30](small.png)", at: 90)
      return flow.updating(to: Self.document(blocks), info: nil, rule: Self.rule)
    }
    #expect(updated.blocks.contains(62) && !updated.blocks.contains(20))
  }

  @Test func onlyTheRuleOrTheSizesSetByHandChanged() async throws {
    let table = "| a [[R900]] | b |\n|---|---|\n| c | d |"
    let blocks = Self.numbered.prefix(80) + [table] + Self.numbered.suffix(40)
    let sizes = try await Self.laidOutAgain(Array(blocks)) { flow in
      flow.updating(to: flow.document, info: MDLayoutInfo(tables: [.init(cols: [150, nil])]), rule: Self.rule)
    }
    #expect(sizes.blocks.contains(900) && !sizes.blocks.contains(30))
    let rules = try await Self.laidOutAgain { flow in
      let start = flow.document.blocks[60].range.lowerBound
      return flow.updating(to: flow.document, info: nil) { block in
        var rule = Self.rule(block)
        if block.range.lowerBound == start { rule.breakBefore = .region }
        return rule
      }
    }
    #expect(rules.blocks.contains(60) && !rules.blocks.contains(30))
  }

  @Test func theEndOfTheTextRemovedOrAdded() async throws {
    let removed = try await Self.laidOutAgain { flow in
      flow.updating(to: Self.document(Array(Self.numbered.prefix(90))), info: nil, rule: Self.rule)
    }
    #expect(!removed.blocks.contains(60) && removed.blocks.contains(89))
    let added = try await Self.laidOutAgain { flow in
      flow.updating(to: Self.document(Self.numbered + ["One more [[R500]]."]), info: nil, rule: Self.rule)
    }
    #expect(!added.blocks.contains(90) && added.blocks.contains(500))
  }

  @Test func pagesThatMoveAreKeptWhereTheirTemplatesAreTheSame() async throws {
    let insert = { (flow: MarkdownFlow) in
      let page = (0..<4).map { "New [[R\(1000 + $0)]] words." }
      return flow.updating(to: Self.document(page + ["Break region"] + Self.numbered), info: nil, rule: Self.rule)
    }
    let blocks = ["Break region"] + Self.numbered
    let same = try await Self.laidOutAgain(blocks, insert)
    #expect(!same.blocks.contains(60))
    let mirrored = try await Self.laidOutAgain(
      blocks,
      template: {
        PageTemplate(
          size: CGSize(width: 400, height: 200), margins: .facing(top: 20, bottom: 20, inside: 60, outside: 20),
          page: $0)
      },
      insert)
    #expect(!mirrored.blocks.contains(60))
    let alternating = try await Self.laidOutAgain(
      blocks, template: { PaginatorTests.template(PaginatorTests.region($0 % 2 == 0 ? 150 : 170)) }, insert)
    #expect(alternating.blocks.contains(60))
  }

  @Test func editsWhileTheTextIsStillBeingLaidOutKeepWhatIsKnown() async throws {
    let resources = CountingResources()
    let template: @Sendable (Int) -> PageTemplate = { _ in PaginatorTests.template(PaginatorTests.region(150)) }
    var paginator = MarkdownPaginator(Self.flow(Self.numbered, resources), template: template)
    try await paginator.layoutAll()
    resources.asked.withLock { $0 = [] }
    var blocks = Self.numbered
    for edit in 0..<5 {
      blocks[1] = "Paragraph [[R1]] says the same few words as all of the others do now\(edit)."
      paginator = paginator.updating(
        to: paginator.flow.updating(to: Self.document(blocks), info: nil, rule: Self.rule))
      _ = try await paginator.page(at: 0)
    }
    try await paginator.layoutAll()
    let again = try Self.blocksLaidOutAgain(paginator)
    #expect(again.contains(1) && !again.contains(60))
    try await Self.expectSame(paginator, asLaidOutAnewWith: template, "five edits")
  }

  @Test func blankPagesKeptFromBeforeStillEndInAnError() async throws {
    let template: @Sendable (Int) -> PageTemplate = { page in
      page == 0 ? PaginatorTests.template(PaginatorTests.region(150)) : PaginatorTests.template()
    }
    var paginator = MarkdownPaginator(Self.flow(Self.numbered), template: template)
    for edit in 0..<3 {
      await #expect(throws: MarkdownPaginationError.noProgress(page: 101)) { try await paginator.layoutAll() }
      #expect(paginator.pagesLaidOut == 101)
      paginator = paginator.updating(
        to: paginator.flow.updating(
          to: Self.document(Self.numbered + ["Edit \(edit)"]), info: nil, rule: Self.rule))
    }
  }

  @Test(arguments: [false, true]) func pagesKnownDoNotGrowWithEveryEdit(_ movesLines: Bool) async throws {
    let template: @Sendable (Int) -> PageTemplate = { _ in PaginatorTests.template(PaginatorTests.region(150)) }
    var paginator = MarkdownPaginator(Self.flow(Self.numbered), template: template)
    try await paginator.layoutAll()
    let pages = paginator.pagesLaidOut
    var blocks = Self.numbered
    for edit in 0..<40 {
      blocks[1] = "Edited \(edit)" + (movesLines ? String(repeating: " more words", count: edit % 13) : "")
      paginator = paginator.updating(
        to: paginator.flow.updating(to: Self.document(blocks), info: nil, rule: Self.rule))
      #expect(paginator.known.withLock { $0.values.reduce(0) { $0 + $1.count } } <= pages + 5, "edit \(edit)")
      _ = try await paginator.page(at: edit % 12)
    }
    try await Self.expectSame(paginator, asLaidOutAnewWith: template, "forty edits")
  }

  @Test func blocksWrittenAlikeAreMatchedInOrder() {
    let alike = Array(repeating: "Alike.", count: 2_000)
    let old = Self.flow(["First."] + alike + ["Last."])
    let new = old.updating(
      to: Self.document(["Edited first."] + alike.dropLast() + ["Edited last."]), info: nil, rule: Self.rule)
    #expect(new.ids.dropFirst().dropLast() == old.ids.dropFirst().dropLast(2))
    #expect(!old.ids.contains(new.ids[0]) && !old.ids.contains(new.ids[2_000]))
  }

  @Test func blocksAlreadyPreparedAreNotPreparedAgain() async throws {
    let resources = CountingResources()
    let template: @Sendable (Int) -> PageTemplate = { _ in PaginatorTests.template(PaginatorTests.region(150)) }
    var paginator = MarkdownPaginator(Self.flow(Self.numbered, resources), template: template)
    try await paginator.layoutAll()
    resources.asked.withLock { $0 = [] }
    var blocks = Self.numbered
    for i in 0..<3 {
      blocks.insert("New [[N\(i)]] " + String(repeating: "words ", count: 30), at: i)
      paginator = paginator.updating(
        to: paginator.flow.updating(to: Self.document(blocks), info: nil, rule: Self.rule))
    }
    try await paginator.layoutAll()
    #expect(resources.asked.withLock { $0 } == ["N0", "N1", "N2"])
    #expect(try Self.blocksLaidOutAgain(paginator).contains(0))
    try await Self.expectSame(paginator, asLaidOutAnewWith: template, "three edits")
    let everyPage = MarkdownPaginator(paginator.flow, template: template)
    try await everyPage.layoutAll()
    resources.asked.withLock { $0 = [] }
    let resourcesAgain = paginator.flow.updating(resources: resources, changed: [.reference(label: "R5", target: nil)])
    let all = MarkdownPaginator(resourcesAgain, template: template)
    try await all.layoutAll()
    #expect(resources.asked.withLock { $0 } == ["R5"])
  }

  @Test func whatIsShownFromKeptBlocksPointsToWhereTheyAreNow() async throws {
    let template: @Sendable (Int) -> PageTemplate = { _ in PaginatorTests.template(PaginatorTests.region(260)) }
    for resources in [ChangedResources(), ChangedResources(math: nil, diagrams: nil)] {
      let blocks = BaselineDocument.all.map(\.source) + ["$$\n\\frac{\n$$", "3. three\n4. four"]
      let first = MarkdownPaginator(Self.flow(blocks, resources), template: template)
      try await first.layoutAll()
      let more = ["![](small.png)", "- [ ] a task", "One more paragraph before everything else."]
      let updated = first.updating(
        to: first.flow.updating(to: Self.document(more + blocks), info: nil, rule: Self.rule))
      try await Self.expectSame(updated, asLaidOutAnewWith: template, "kept")
    }
  }

  @Test func updatingRestoredPages() async throws {
    let template = Self.template(5)
    let blocks = Self.numbered
    let first = MarkdownPaginator(Self.flow(blocks), template: template)
    try await first.layoutAll()
    let saved = try await first.saved(resourcesVersion: "1")
    let resources = CountingResources()
    let restored = MarkdownPaginator(Self.flow(blocks, resources), template: template)
    #expect(try await restored.restore(saved, resourcesVersion: "1"))
    var edited = blocks
    edited[100] = "Short."
    let updated = restored.updating(
      to: restored.flow.updating(to: Self.document(edited), info: nil, rule: Self.rule))
    try await updated.layoutAll()
    let again = try Self.blocksLaidOutAgain(updated)
    #expect(again.contains(99) && !again.contains(50) && !resources.asked.withLock { $0 }.contains("R50"))
    try await Self.expectSame(updated, asLaidOutAnewWith: template, "restored")
  }

  static let using: [(name: String, change: MarkdownResourceChange, blocks: [String])] = {
    let image = MarkdownResourceChange.image("changing.png")
    let reference = MarkdownResourceChange.reference(label: "Changing", target: nil)
    let math = MarkdownResourceChange.mathEngine
    let diagram = "graph TD; A-->B"
    return [
      (
        "image", image,
        [
          "x ![](changing.png)", "- a ![](changing.png)", "> a ![](changing.png)",
          "| a | b |\n|---|---|\n| ![](changing.png) | d |", "![](changing.png)",
        ]
      ),
      (
        "reference", reference,
        [
          "x [[Changing]]", "# H [[Changing]]", "**bold [[Changing]]**", "- [ ] a\n  - b [[Changing]]",
          "{about [[Changing]]|note|red}",
          "| a | b |\n|---|---|\n| c | d |\n\nTable: about [[Changing]]", "![](small.png \"about [[Changing]]\")",
        ]
      ),
      (
        "math", math,
        [
          "x $a$", "$$\nb\n$$", "> $$\n> b\n> $$", "![](small.png \"about $c$\")", "| $a$ | b |\n|---|---|\n| c | d |",
        ]
      ),
      (
        "code", .code("one\ntwo"),
        ["```py\none\ntwo\n```", "- a\n\n  ```py\n  one\n  two\n  ```", "> ```py\n> one\n> two\n> ```"]
      ),
      ("diagram", .diagram(diagram), ["```mermaid\n\(diagram)\n```", "- a\n\n  ```mermaid\n  \(diagram)\n  ```"]),
      ("diagrams", .diagramEngine, ["```mermaid\n\(diagram)\n```"]),
      ("diagram as code", .code(diagram), ["```mermaid\n\(diagram)\n```"]),
    ]
  }()

  @Test func aChangedResourceChangesTheBlocksThatUseIt() {
    let others = ["Text", "# Heading", "![](small.png)", "```py\nthree\n```", "[[Other]]", "- a\n- b"]
    for (name, change, blocks) in Self.using {
      let all = others + blocks
      let flow = Self.flow(all)
      #expect(flow.count >= all.count, "\(name)")
      let new = flow.updating(resources: flow.resources, changed: [change])
      for (i, block) in flow.document.blocks.enumerated() {
        #expect(
          (flow.ids[i] == new.ids[i]) == (i < others.count), "\(name): \(flow.document.blocks[i].range) \(block.kind)")
      }
    }
  }

  @Test func enginesComingGoingOrSetUpAnewAreNoticed() async throws {
    let source = ["Text", "x $a$", "```mermaid\ngraph TD; A-->B\n```"]
    let changed = { (old: ChangedResources, new: ChangedResources) in
      let flow = Self.flow(source, old)
      let ids = flow.updating(resources: new, changed: []).ids
      return zip(flow.ids, ids).map { $0 != $1 }
    }
    let font = try JSEngines(script: #require(MarkdownAssets.enginesScript), textFont: ["Helvetica"])
    let all = ChangedResources()
    #expect(changed(all, all) == [false, false, false])
    #expect(changed(all, ChangedResources(math: nil)) == [false, true, false])
    #expect(changed(ChangedResources(diagrams: nil), all) == [false, false, true])
    #expect(changed(all, ChangedResources(preamble: "\\def\\a{b}")) == [false, true, false])
    #expect(changed(all, ChangedResources(math: font, diagrams: font)) == [false, true, true])
  }

  @Test func aLoadedImageLaysOutThePagesThatShowIt() async throws {
    var blocks = Self.numbered
    blocks[60] = "![](late.png)"
    let resources = CountingResources()
    let template: @Sendable (Int) -> PageTemplate = { _ in PaginatorTests.template(PaginatorTests.region(150)) }
    let first = MarkdownPaginator(Self.flow(blocks, resources), template: template)
    try await first.layoutAll()
    resources.images.withLock { $0["late.png"] = CGSize(width: 300, height: 100) }
    resources.asked.withLock { $0 = [] }
    let updated = first.updating(to: first.flow.updating(resources: resources, changed: [.image("late.png")]))
    try await updated.layoutAll()
    let again = try Self.blocksLaidOutAgain(updated)
    #expect(again.contains(59) && !again.contains(30))
    try await Self.expectSame(updated, asLaidOutAnewWith: template, "image")
    #expect(updated.pagination != first.pagination)
  }

  @Test func theFarthestFigureAPlaceMayTake() {
    #expect(MarkdownFlow.farthestLeads([nil, nil, nil, 2, nil]) == [0, 3, 3, 3, 4, 5])
    #expect(MarkdownFlow.farthestLeads([nil, nil, .max]) == [2, 2, 2, 3])
    #expect(MarkdownFlow.farthestLeads([nil, 1, nil, 1]) == [1, 3, 3, 3, 4])
    #expect(MarkdownFlow.farthestLeads([]) == [0])
  }
}
