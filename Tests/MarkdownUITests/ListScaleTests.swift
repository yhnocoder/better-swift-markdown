import CoreGraphics
import Foundation
import MarkdownCore
import Testing

@testable import MarkdownUI

@Test func placingAListGrowsLinearlyWithItsItems() {
  _ = testFonts
  func rows(_ items: Int) -> BlockRows {
    let document = MarkdownDocument(String(repeating: "- a\n", count: items))
    var preparer = BlockPreparer(
      typography: testTheme.typography, resources: TestResources(), info: nil, source: document.source, head: nil)
    return BlockRows(preparer.top(document.blocks[0]), width: .limited(400))
  }
  func cpu(_ rows: BlockRows) -> Double {
    (0..<3).map { _ in
      let start = clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)
      _ = PlacedRows(rows, at: 0)
      return Double(clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID) - start)
    }.min()!
  }
  let ratio = cpu(rows(8000)) / cpu(rows(1000))
  #expect(ratio < 20, "8× the items took \(ratio)× as long")
}
