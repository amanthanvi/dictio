import SwiftUI
import XCTest
@testable import Dictio

/// First layout of real entries. Dictionary decoding, keyboard animations
/// and navigation are outside this measurement.
final class ReadingPerformanceTests: XCTestCase {
    @MainActor func testFirstLayout() throws {
        let pages = try ["serene", "run", "bank", "take"].map { word in
            try XCTUnwrap(Lexicon.shared.page(word))
        }
        let folder = URL.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let library = Library(folder: folder)
        let window = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first?.keyWindow)

        measure(metrics: [XCTClockMetric()]) {
            for page in pages {
                autoreleasepool {
                    let article = EntryView(plan: EntryPlan.build(for: page), newSearch: {}, headingVisibility: { _ in }) { _, _ in }
                    let host = UIHostingController(rootView: article.environment(library))
                    host.view.frame = window.bounds
                    window.addSubview(host.view)
                    host.view.setNeedsLayout()
                    host.view.layoutIfNeeded()
                    host.view.removeFromSuperview()
                }
            }
        }
    }
}
