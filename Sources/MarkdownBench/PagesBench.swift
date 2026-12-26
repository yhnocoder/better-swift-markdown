import CodeUI
import CoreGraphics
import Foundation
import MarkdownCore
import MarkdownUI

enum PagesBench {
  static let sections = 300

  static func source() -> [String] {
    (0..<sections).flatMap { i in
      var parts = ["## Section \(i)"]
      for k in 0..<6 {
        let words = String(
          repeating: "一段文字可以从任意一行之后断开 and go on with **bold** words and `code`，", count: 4 + (i + k) % 4)
        parts.append("第\(i)节第\(k)段，\(words)式子 $x_{\(i)}^2+\(k)$ 完。")
      }
      parts.append("- one\n- two\n- three")
      if i % 3 == 0 { parts.append("![](wide\(i % 5).png \"caption\")") }
      if i % 4 == 0 {
        parts.append(
          "| a | b | c |\n|---|---|---|" + (0..<8).map { "\n| r\($0) | text of the cell | 3 |" }.joined())
      }
      if i % 5 == 0 {
        parts.append("```\n" + (0..<12).map { "let line\($0) = value(\($0))" }.joined(separator: "\n") + "\n```")
      }
      return parts
    }
  }

  static func run() async throws {
    let blocks = source()
    let text = blocks.joined(separator: "\n\n")
    let document = MarkdownDocument(text)
    let typography = MarkdownTheme.sample(dark: false).typography
    let resources = BenchResources(math: try? MarkdownAssets.engines())
    let template: @Sendable (Int) -> PageTemplate = { page in
      PageTemplate(
        size: CGSize(width: 595, height: 842), margins: .same(top: 80, bottom: 80, left: 57, right: 57), page: page,
        columns: 2, gap: 24)
    }
    var out: [String: Double] = ["characters": Double(text.utf16.count), "blocks": Double(document.blocks.count)]
    let before = memory()

    var flow = MarkdownFlow(document, typography: typography, resources: resources)
    out["flow_ms"] = await ms { flow = MarkdownFlow(document, typography: typography, resources: resources) }
    let paginator = MarkdownPaginator(flow, template: template)
    out["first_page_ms"] = try await ms { _ = try await paginator.page(at: 0) }
    out["all_pages_ms"] = try await ms { try await paginator.layoutAll() }
    let pages = paginator.pageCount ?? 0
    out["pages"] = Double(pages)
    out["memory_mb"] = memory() - before
    let prepared = MarkdownPaginator(flow, template: template)
    out["all_pages_blocks_prepared_ms"] = try await ms { try await prepared.layoutAll() }

    var random = SystemRandomNumberGenerator()
    let jumps = (0..<40).map { _ in Int.random(in: 0..<pages, using: &random) }
    out["jump_ms"] = try await ms { for page in jumps { _ = try await paginator.page(at: page) } } / 40
    let shown = jumps[39]
    out["same_page_ms"] = try await ms { for _ in 0..<40 { _ = try await paginator.page(at: shown) } } / 40

    var saved = try await paginator.saved(resourcesVersion: "1")
    out["save_ms"] = try await ms { saved = try await paginator.saved(resourcesVersion: "1") }
    let file = try JSONEncoder().encode(saved)
    out["saved_bytes_per_page"] = Double(file.count) / Double(pages)
    let opened = MarkdownPaginator(flow, template: template)
    out["restore_ms"] = try await ms {
      let read = try JSONDecoder().decode(SavedPagination.self, from: file)
      guard try await opened.restore(read, resourcesVersion: "1") else { throw CocoaError(.fileReadCorruptFile) }
    }

    for (name, at) in [("start", 1), ("middle", blocks.count / 2), ("end", blocks.count - 2)] {
      for (kind, added) in [("typo", ""), ("lines", String(repeating: "多出来的几行字 and more words. ", count: 12))] {
        var edited = blocks
        let paragraph = edited[at...].firstIndex { $0.hasPrefix("第") } ?? 1
        edited[paragraph] = edited[paragraph].replacingOccurrences(of: "段", with: "句") + added
        let changed = MarkdownDocument(edited.joined(separator: "\n\n"))
        var next = flow
        var updated = paginator
        out["edit_\(name)_\(kind)_match_ms"] = await ms {
          next = flow.updating(to: changed, info: nil) { _ in BlockRule() }
          updated = paginator.updating(to: next)
        }
        out["edit_\(name)_\(kind)_pages_ms"] = try await ms { try await updated.layoutAll() }
      }
    }
    print(
      String(
        decoding: try JSONSerialization.data(
          withJSONObject: out.mapValues { ($0 * 100).rounded() / 100 }, options: [.sortedKeys, .prettyPrinted]),
        as: UTF8.self))
  }

  private static func ms(_ work: () async throws -> Void) async rethrows -> Double {
    let start = ContinuousClock.now
    try await work()
    return (ContinuousClock.now - start) / .milliseconds(1)
  }

  private static func memory() -> Double {
    var info = task_vm_info_data_t()
    var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<integer_t>.size)
    withUnsafeMutablePointer(to: &info) { pointer in
      pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
        _ = task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
      }
    }
    return Double(info.phys_footprint) / 1_048_576
  }
}
