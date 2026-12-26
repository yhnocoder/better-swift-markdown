import CodeUI
import CoreGraphics
import Foundation
import MarkdownCore
import Testing

@testable import MarkdownUI

struct ChangedResources: MarkdownResources {
  var preamble = ""
  var math: MathTypesetter? = engines
  var diagrams: DiagramRenderer? = engines
  var mathPreamble: String { preamble }
  func imageSize(_ src: String) -> CGSize? { BaselineResources.sizes[src] }
  func ref(label: String, target: String?) -> MarkdownRefHit? { nil }
  func highlight(lines: [String], language: String) -> [[CodeRun]]? { nil }
}

@Suite(.timeLimit(.minutes(1)))
struct SavedPaginationTests {
  static let longCells: String = {
    let long = (0..<150).map { "word\($0)" }.joined(separator: " ")
    return "| a | b |\n|---|---|\n| \(long) | short |\n| \(long) | \(long) |"
  }()
  static let source =
    PaginatorTests.paragraphs(4) + "\n\n![](wide.png)\n\n![](small.png)\n\n" + PaginatorTests.paragraphs(9)
    + "\n\n" + longCells + "\n\n![](wide.png)\n\n![](tall.png)\n\nThe end."

  static let rule: @Sendable (MDBlock) -> BlockRule = { block in
    var rule = BlockRule()
    if block.onlyImage != nil {
      rule.placement = .top(maximumLead: 3)
      if block.range.lowerBound % 2 == 0 { rule.span = .all }
    }
    return rule
  }

  static func flow(_ source: String = source) -> MarkdownFlow { FlowTests.flow(source, rule: rule) }
  static let template: @Sendable (Int) -> PageTemplate = { _ in
    PaginatorTests.template(PaginatorTests.region(170, columns: 2, width: 480))
  }

  static func throughJSON(_ saved: SavedPagination) throws -> SavedPagination {
    try JSONDecoder().decode(SavedPagination.self, from: JSONEncoder().encode(saved))
  }

  @Test(arguments: 1...6) func savingAfterAnyPageAndGoingOnGivesTheSamePages(_ part: Int) async throws {
    let whole = MarkdownPaginator(Self.flow(), template: Self.template)
    let pages = try await whole.allPages()
    let boundaries = whole.pagination.boundaries
    #expect(boundaries.contains { !$0.pending.isEmpty } && boundaries.contains { !$0.placedAhead.isEmpty })
    #expect(boundaries.contains { Set($0.text.position?.characters ?? []).count > 1 })
    #expect(pages.count >= 6)
    for laidOut in stride(from: part, through: pages.count, by: 6) {
      let first = MarkdownPaginator(Self.flow(), template: Self.template)
      _ = try await first.page(at: laidOut - 1)
      let saved = try Self.throughJSON(await first.saved(resourcesVersion: "1"))
      let restored = MarkdownPaginator(Self.flow(), template: Self.template)
      #expect(try await restored.restore(saved, resourcesVersion: "1"))
      #expect(restored.pagesLaidOut == laidOut && restored.pageCount == (laidOut == pages.count ? laidOut : nil))
      try await restored.layoutAll()
      #expect(restored.pagination == whole.pagination)
      let page = pages[pages.count - laidOut]
      #expect(try await restored.page(at: page.index)?.fullDump == page.fullDump)
    }
  }

  @Test func pagesLaidOutSinceAreNotLost() async throws {
    let paginator = MarkdownPaginator(Self.flow(), template: Self.template)
    _ = try await paginator.page(at: 0)
    let saved = try await paginator.saved(resourcesVersion: "1")
    try await paginator.layoutAll()
    let all = paginator.pagination
    #expect(try await paginator.restore(saved, resourcesVersion: "1"))
    #expect(paginator.pagination == all)
  }

  @Test func anyInputChangedMakesTheSavedPagesUseless() async throws {
    let typography = testTheme.typography
    let source = Self.source
    let base = MarkdownFlow(
      MarkdownDocument(source), typography: typography, resources: ChangedResources(), rule: Self.rule)
    let first = MarkdownPaginator(base, template: Self.template)
    try await first.layoutAll()
    let saved = try await first.saved(resourcesVersion: "1")

    var small = typography
    small.metrics.bodySize += 0.5
    var keep = FlowOptions()
    keep.keep.linesAtColumnTop = 3
    var info = MDLayoutInfo()
    info.tables = [MDLayoutInfo.Table(cols: [80, nil])]
    let otherFont = try JSEngines(script: #require(MarkdownAssets.enginesScript), textFont: ["Helvetica"])
    let document = MarkdownDocument(source)
    let flows: [(String, MarkdownFlow)] = [
      (
        "source",
        MarkdownFlow(
          MarkdownDocument(source + "!"), typography: typography, resources: ChangedResources(), rule: Self.rule)
      ),
      ("typography", MarkdownFlow(document, typography: small, resources: ChangedResources(), rule: Self.rule)),
      (
        "options",
        MarkdownFlow(document, typography: typography, resources: ChangedResources(), options: keep, rule: Self.rule)
      ),
      ("rules", MarkdownFlow(document, typography: typography, resources: ChangedResources())),
      (
        "info",
        MarkdownFlow(document, typography: typography, resources: ChangedResources(), info: info, rule: Self.rule)
      ),
      (
        "preamble",
        MarkdownFlow(
          document, typography: typography, resources: ChangedResources(preamble: "\\def\\a{b}"), rule: Self.rule)
      ),
      (
        "no math",
        MarkdownFlow(document, typography: typography, resources: ChangedResources(math: nil), rule: Self.rule)
      ),
      (
        "no diagrams",
        MarkdownFlow(document, typography: typography, resources: ChangedResources(diagrams: nil), rule: Self.rule)
      ),
      (
        "engine font",
        MarkdownFlow(document, typography: typography, resources: ChangedResources(math: otherFont), rule: Self.rule)
      ),
    ]
    for (name, flow) in flows {
      let paginator = MarkdownPaginator(flow, template: Self.template)
      #expect(try await !paginator.restore(saved, resourcesVersion: "1"), "\(name)")
      #expect(paginator.pagesLaidOut == 0)
    }
    #expect(try await !MarkdownPaginator(base, template: Self.template).restore(saved, resourcesVersion: "2"))
    let last = first.pagesLaidOut - 1
    for changed in [0, last, last + 1] {
      let other = MarkdownPaginator(base) { page in
        page == changed ? PaginatorTests.template(PaginatorTests.region(171)) : Self.template(page)
      }
      #expect(try await !other.restore(saved, resourcesVersion: "1"), "page \(changed)")
    }
    #expect(try await MarkdownPaginator(base, template: Self.template).restore(saved, resourcesVersion: "1"))
  }

  @Test func everyPartOfTheEnvironmentCounts() throws {
    let environment = LayoutEnvironment(codeVersion: 1, system: "26A1", architecture: "arm64", languages: ["en"])
    var others = Array(repeating: environment, count: 4)
    others[0].codeVersion = 2
    others[1].system = "26A2"
    others[2].architecture = "x86_64"
    others[3].languages = ["ja", "en"]
    let digest = { (environment: LayoutEnvironment) in
      try LayoutInputs(FlowTests.flow("one"), resourcesVersion: "", templates: [], environment: environment).digest()
    }
    let digests = try ([environment] + others).map(digest)
    #expect(Set(digests).count == 5)
    #expect(try digest(environment) == digests[0])
    let now = LayoutEnvironment()
    #expect(!now.system.isEmpty && now.system.allSatisfy { $0.isLetter || $0.isNumber } && !now.languages.isEmpty)
  }

  @Test func theDigestDoesNotDependOnTheProcess() throws {
    let plain = MarkdownFlow(
      MarkdownDocument("one"), typography: testTheme.typography, resources: ChangedResources(math: nil, diagrams: nil))
    let environment = LayoutEnvironment(codeVersion: 1, system: "26A1", architecture: "arm64", languages: ["en"])
    let endless = PageTemplate(
      size: CGSize(width: 100, height: 100),
      regions: [PlacedRegion(origin: .zero, region: MarkdownRegion(width: 100, height: .infinity))])
    let digest = try LayoutInputs(plain, resourcesVersion: "1", templates: [endless], environment: environment).digest()
    #expect(digest == "2c9e1b3f64491b8e9f7bdefd2ac239623e2585be2190cc930fe4745df72e0aff")
  }

  @Test func aRegionThatAppearsWhereNoneWasFoundCounts() async throws {
    let onlyFirst: @Sendable (Int) -> PageTemplate = { page in
      page == 0 ? Self.template(0) : PaginatorTests.template()
    }
    let first = MarkdownPaginator(Self.flow("one"), template: onlyFirst)
    try await first.layoutAll()
    #expect(first.pagination.records.map(\.searchedThrough) == [100])
    let saved = try await first.saved(resourcesVersion: "1")
    #expect(try await MarkdownPaginator(Self.flow("one"), template: onlyFirst).restore(saved, resourcesVersion: "1"))
    let more = MarkdownPaginator(Self.flow("one")) { $0 == 50 ? Self.template(50) : onlyFirst($0) }
    #expect(try await !more.restore(saved, resourcesVersion: "1"))
  }

  @Test func damagedFilesAreRefused() async throws {
    let paginator = MarkdownPaginator(Self.flow(), template: Self.template)
    try await paginator.layoutAll()
    let json = try JSONEncoder().encode(await paginator.saved(resourcesVersion: "1"))
    let object = try #require(try JSONSerialization.jsonObject(with: json) as? [String: Any])
    for (key, value) in [
      ("format", 2 as Any), ("inputs", "0"), ("contents", Data("{}".utf8).base64EncodedString()), ("checksum", "0"),
    ] {
      var damaged = object
      damaged[key] = value
      let data = try JSONSerialization.data(withJSONObject: damaged)
      #expect(throws: DecodingError.self, "\(key)") { try JSONDecoder().decode(SavedPagination.self, from: data) }
    }
  }

  private static func edited(
    _ pagination: Pagination, _ edit: (inout [String: Any]) -> Void
  ) throws -> Pagination {
    var object = try #require(try JSONSerialization.jsonObject(with: Digest.json(pagination)) as? [String: Any])
    edit(&object)
    return try Digest.value(Pagination.self, from: JSONSerialization.data(withJSONObject: object))
  }

  @Test func positionsOutsideTheTextAreRefusedOrLaidOutAgain() async throws {
    let whole = MarkdownPaginator(Self.flow(), template: Self.template)
    try await whole.layoutAll()
    let inputs = try await whole.saved(resourcesVersion: "1").inputs
    let pagination = whole.pagination
    let withBoundary = { (index: Int, change: (inout [String: Any]) -> Void) in
      try Self.edited(pagination) { object in
        var boundaries = object["boundaries"] as! [[String: Any]]
        change(&boundaries[index])
        object["boundaries"] = boundaries
      }
    }
    let refused = [
      try withBoundary(1) { $0["pending"] = [999] },
      try withBoundary(1) { $0["placedAhead"] = [-1] },
      try withBoundary(1) { $0["text"] = ["block": 999, "leaf": 0] },
      try withBoundary(0) { $0["text"] = ["block": 1, "leaf": 0] },
      try withBoundary(3) { $0["text"] = ["block": 0, "leaf": 0] },
      try Self.edited(pagination) { $0["records"] = [Any](($0["records"] as! [Any]).dropLast()) },
    ]
    for (i, damaged) in refused.enumerated() {
      let paginator = MarkdownPaginator(Self.flow(), template: Self.template)
      let saved = try SavedPagination(inputs: inputs, damaged)
      #expect(try await !paginator.restore(saved, resourcesVersion: "1"), "\(i)")
    }

    let index = try #require(pagination.boundaries.firstIndex { ($0.text.position?.characters.count ?? 0) == 2 })
    let block = pagination.boundaries[index].text.block
    let leaf = pagination.boundaries[index].text.leaf
    for characters in [[1], [0, 99_999], [-1, 0]] {
      let damaged = try withBoundary(index) {
        $0["text"] = ["block": block, "leaf": leaf, "position": ["characters": characters]]
      }
      let paginator = MarkdownPaginator(Self.flow(), template: Self.template)
      #expect(try await paginator.restore(SavedPagination(inputs: inputs, damaged), resourcesVersion: "1"))
      _ = try await paginator.page(at: index)
      #expect(paginator.pagesLaidOut == index + 1)
      try await paginator.layoutAll()
      #expect(paginator.pagination == pagination)

      let restored = MarkdownPaginator(Self.flow(), template: Self.template)
      try await restored.restore(SavedPagination(inputs: inputs, damaged), resourcesVersion: "1")
      let updated = restored.updating(
        to: restored.flow.updating(to: MarkdownDocument(Self.source + "!"), info: nil, rule: Self.rule))
      let anew = MarkdownPaginator(Self.flow(Self.source + "!"), template: Self.template)
      #expect(try await updated.page(at: index)?.fullDump == anew.page(at: index)?.fullDump)
      try await updated.layoutAll()
      try await anew.layoutAll()
      #expect(updated.pagination == anew.pagination)
    }
  }

  static let recordedLayouts = [1: "527c84c72cfcde1cb823f27ae42546bf95fb8ebca9299d3f01445cee3461d1f5"]

  @Test func aChangeInTheLayoutComesWithANewVersion() async throws {
    var typography = testTheme.typography
    var out = Data()
    for columns in [1, 2] {
      let flow = FlowTests.flow(
        PaginatorTests.everything + "\n\n" + Self.source, typography: typography, rule: Self.rule)
      let paginator = MarkdownPaginator(flow) { _ in
        PaginatorTests.template(PaginatorTests.region(310, columns: columns, width: 480))
      }
      try await paginator.layoutAll()
      out += try Digest.json(paginator.pagination.boundaries)
      typography.paragraphs = .publication
    }
    #expect(
      Self.recordedLayouts[LayoutEnvironment.codeVersion] == Digest.sha256(out),
      "the pages differ from those of this version: raise LayoutEnvironment.codeVersion and record the new layout")
  }
}
