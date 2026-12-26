import Foundation
import MarkdownCore

public struct SavedPagination: Sendable, Hashable, Codable {
  static let format = 1

  let inputs: String
  let contents: Data

  init(inputs: String, _ pagination: Pagination) throws {
    self.inputs = inputs
    contents = try Digest.json(pagination)
  }

  private enum CodingKeys: CodingKey {
    case format, inputs, contents, checksum
  }

  private var checksum: String { Digest.sha256(Data(inputs.utf8) + contents) }

  public init(from decoder: Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    let format = try container.decode(Int.self, forKey: .format)
    guard format == Self.format else {
      throw DecodingError.dataCorruptedError(
        forKey: .format, in: container, debugDescription: "pages saved in format \(format), not \(Self.format)")
    }
    inputs = try container.decode(String.self, forKey: .inputs)
    contents = try container.decode(Data.self, forKey: .contents)
    guard try container.decode(String.self, forKey: .checksum) == checksum else {
      throw DecodingError.dataCorruptedError(
        forKey: .checksum, in: container, debugDescription: "saved pages do not match their checksum")
    }
  }

  public func encode(to encoder: Encoder) throws {
    var container = encoder.container(keyedBy: CodingKeys.self)
    try container.encode(Self.format, forKey: .format)
    try container.encode(inputs, forKey: .inputs)
    try container.encode(contents, forKey: .contents)
    try container.encode(checksum, forKey: .checksum)
  }
}

struct LayoutEnvironment: Hashable, Codable {
  static let codeVersion = 1

  var codeVersion = Self.codeVersion
  var system = Self.systemBuild
  var architecture = Self.architecture
  var languages = Locale.preferredLanguages

  private static let systemBuild: String = {
    var size = 0
    sysctlbyname("kern.osversion", nil, &size, nil, 0)
    var bytes = [UInt8](repeating: 0, count: size)
    sysctlbyname("kern.osversion", &bytes, &size, nil, 0)
    return String(decoding: bytes.prefix { $0 != 0 }, as: UTF8.self)
  }()

  private static var architecture: String {
    #if arch(arm64)
      "arm64"
    #else
      "x86_64"
    #endif
  }
}

struct LayoutInputs: Codable {
  struct Engine: Hashable, Codable {
    var configuration: JSEngines.Configuration?
  }

  var source: String
  var typography: MarkdownTypography
  var options: FlowOptions
  var rules: [BlockRule]
  var tables: [MDLayoutInfo.Table?]?
  var wrap: [Int]?
  var mathPreamble: String
  var math: Engine?
  var diagrams: Engine?
  var resourcesVersion: String
  var templates: [PageTemplate]
  var environment: LayoutEnvironment

  init(
    _ flow: MarkdownFlow, resourcesVersion: String, templates: [PageTemplate],
    environment: LayoutEnvironment = LayoutEnvironment()
  ) {
    source = flow.document.source
    typography = flow.typography
    options = flow.options
    rules = flow.rules
    tables = flow.info?.tables
    wrap = flow.info?.wrap
    mathPreamble = flow.resources.mathPreamble
    math = flow.resources.math.map { Engine(configuration: ($0 as? JSEngines)?.configuration) }
    diagrams = flow.resources.diagrams.map { Engine(configuration: ($0 as? JSEngines)?.configuration) }
    self.resourcesVersion = resourcesVersion
    self.templates = templates
    self.environment = environment
  }

  func digest() throws -> String { Digest.sha256(try Digest.json(self)) }
}

extension MarkdownPaginator {
  public func saved(resourcesVersion: String) async throws -> SavedPagination {
    try await queue.run { cancellation in
      let pagination = self.pagination
      return try SavedPagination(inputs: self.inputs(of: pagination, resourcesVersion, cancellation), pagination)
    }
  }

  @discardableResult
  public func restore(_ saved: SavedPagination, resourcesVersion: String) async throws -> Bool {
    try await queue.run { cancellation in
      guard let pagination = try? Digest.value(Pagination.self, from: saved.contents),
        pagination.isWellFormed(in: self.flow),
        try saved.inputs == self.inputs(of: pagination, resourcesVersion, cancellation)
      else { return false }
      self.goOn(from: pagination)
      return true
    }
  }

  private func inputs(
    of pagination: Pagination, _ resourcesVersion: String, _ cancellation: Cancellation
  ) throws -> String {
    let templates = try (0..<pagination.templatesRead).map { page in
      try cancellation.check()
      return template(page)
    }
    return try LayoutInputs(flow, resourcesVersion: resourcesVersion, templates: templates).digest()
  }
}

extension Pagination {
  var templatesRead: Int { (records.map(\.searchedThrough).max() ?? -1) + 1 }

  func isWellFormed(in flow: MarkdownFlow) -> Bool {
    let isBlock = { (block: Int) in block >= 0 && block < flow.count }
    let isPosition = { (position: MarkdownPosition) in
      (isBlock(position.text.block) || position.text == TextCursor(block: flow.count))
        && position.pending.allSatisfy(isBlock) && position.placedAhead.allSatisfy(isBlock)
    }
    let isRecord = { (page: Int, record: PageRecord) in
      record.floats.allSatisfy(isBlock) && record.forced.map(\.source.block).allSatisfy(isBlock)
        && record.relaxed.map(\.source.block).allSatisfy(isBlock)
        && (page...page + MarkdownPaginator.mostIdleSteps).contains(record.searchedThrough)
    }
    return boundaries.count == records.count + 1 && boundaries[0] == .start && boundaries.allSatisfy(isPosition)
      && zip(boundaries, boundaries.dropFirst()).allSatisfy {
        ($0.text.block, $0.text.leaf) <= ($1.text.block, $1.text.leaf)
      }
      && records.enumerated().allSatisfy(isRecord)
      && (next.map { $0.index == records.count && $0.position == boundaries.last } ?? true)
  }
}

extension MarkdownFlow {
  func holds(_ position: MarkdownPosition) -> Bool {
    let cursor = position.text
    guard cursor.block < count else { return cursor == TextCursor(block: count) }
    guard !cursor.isAtBlockStart else { return true }
    let leaves = block(cursor.block).leaves
    guard let leaf = leaves.leaves[safe: cursor.leaf] else { return false }
    guard let characters = cursor.position?.characters else { return true }
    let lengths = leaf.texts(in: leaves).map(\.display.string.length)
    return characters.count == lengths.count && zip(characters, lengths).allSatisfy { $0 >= 0 && $0 <= $1 }
  }
}
