import Foundation
import XCTest
import SnapNoteCore

@MainActor
final class LoadProbeTests: XCTestCase {
    private func timed(_ fn: () -> Void) -> [Double] {
        (0..<5).map { _ in
            let start = DispatchTime.now().uptimeNanoseconds
            fn()
            return Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000
        }
    }

    func testLocalTimings() throws {
        let fm = FileManager.default
        let dir = fm.temporaryDirectory.appendingPathComponent("SnapNote-Benchmark-\(UUID())", isDirectory: true)
        let suite = "SnapNote.Benchmark.\(UUID())"
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        defer {
            try? fm.removeItem(at: dir)
            UserDefaults.standard.removePersistentDomain(forName: suite)
        }
        let settings = AppSettings(defaults: try XCTUnwrap(UserDefaults(suiteName: suite)))
        settings.storageDirectoryPath = dir.path
        var previous = 0
        for n in [100, 500, 1000] {
            for i in previous..<n {
                let prefix = "# 便签 \(i)\n" + String(repeating: "记录想法和计划。\n", count: 38)
                let text = prefix + String(repeating: "a", count: 1024 - prefix.utf8.count)
                try text.write(to: dir.appendingPathComponent("note-\(i).md"), atomically: false, encoding: .utf8)
            }
            previous = n
            let store = NoteStore(settings: settings)
            XCTAssertEqual(store.notes.count, n)
            let show = timed { store.handlePanelDidShow() }
            var matched = 0
            let search = timed { matched += store.filteredNotes(query: "想法").recent.count }
            XCTAssertEqual(matched, n * 5)
            print("PROBE \(n) notes x 1 KiB, show-ms \(show), single-query-ms \(search), medians \(show.sorted()[2]), \(search.sorted()[2])")
        }
    }
}
