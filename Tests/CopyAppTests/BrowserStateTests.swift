import XCTest
@testable import CopyApp

final class BrowserStateTests: XCTestCase {
    func testFileIconsResolveWithoutAccessingFile() {
        XCTAssertEqual(BrowserItem(url: URL(fileURLWithPath: "/unmounted/camera/clip.MP4"), isDirectory: false, size: 0).symbolName, "film")
        XCTAssertEqual(BrowserItem(url: URL(fileURLWithPath: "/unmounted/card"), isDirectory: true, size: 0).symbolName, "folder.fill")
    }
    @MainActor func testNavigationClearsStaleSelection() {
        let browser = BrowserModel(location: URL(fileURLWithPath: "/tmp"))
        browser.selected = [URL(fileURLWithPath: "/tmp/a")]
        browser.navigate(URL(fileURLWithPath: "/Applications"))
        XCTAssertEqual(browser.location.path, "/Applications"); XCTAssertTrue(browser.selected.isEmpty)
    }
    @MainActor func testLateStatisticsIgnored() {
        let browser = BrowserModel(location: URL(fileURLWithPath: "/tmp"))
        let old = browser.select([URL(fileURLWithPath: "/tmp/a")])
        let current = browser.select([URL(fileURLWithPath: "/tmp/b")])
        browser.applyStatistics(token: current, count: 1, bytes: 33)
        browser.applyStatistics(token: old, count: 1, bytes: 999)
        XCTAssertEqual(browser.selectionBytes, 33)
    }
    @MainActor func testMergeSplitPreservesBothLocations() {
        let registry = WindowRegistry()
        let a = registry.create(location: URL(fileURLWithPath: "/tmp"))
        let b = registry.create(location: URL(fileURLWithPath: "/Applications"))
        b.left.selected = [URL(fileURLWithPath: "/Applications/example.app")]
        registry.merge(a, b)
        XCTAssertEqual(registry.workspaces.count, 1)
        XCTAssertEqual(a.right?.location.path, "/Applications")
        let split = registry.split(a)
        XCTAssertEqual(split?.left.selected.count, 1); XCTAssertNil(a.right)
        XCTAssertEqual(registry.workspaces.count, 2)
    }
    @MainActor func testWindowsShareQueueNotSelection() {
        let registry = WindowRegistry()
        let a = registry.create(location: URL(fileURLWithPath: "/tmp"))
        let b = registry.create(location: URL(fileURLWithPath: "/tmp"))
        a.left.select([URL(fileURLWithPath: "/tmp/a")])
        XCTAssertTrue(b.left.selected.isEmpty)
        XCTAssertEqual(a.left.selected.count, 1)
    }
}
