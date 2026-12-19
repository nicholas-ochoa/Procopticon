import AppKit
import XCTest
@testable import Procopticon

@MainActor
final class AppearanceModeTests: XCTestCase {
    func testAMOLEDUsesPureBlackRowsAndDarkWindowChrome() {
        let window = NSWindow(contentRect: .zero, styleMask: [.titled], backing: .buffered, defer: true)
        let appearance = AppSettings.AppearanceMode.amoled

        appearance.apply(to: window)

        XCTAssertEqual(window.appearance?.name, .darkAqua)
        XCTAssertEqual(window.backgroundColor, .black)
        XCTAssertTrue(window.titlebarAppearsTransparent)
        XCTAssertEqual(appearance.rowBackgroundColor(isOdd: false), .black)
        XCTAssertEqual(appearance.rowBackgroundColor(isOdd: true), .black)
    }

    func testDarkModeRestoresOriginalTitlebarTransparency() {
        let window = NSWindow(contentRect: .zero, styleMask: [.titled], backing: .buffered, defer: true)
        window.titlebarAppearsTransparent = false
        let appearance = AppSettings.AppearanceMode.dark

        AppSettings.AppearanceMode.amoled.apply(to: window)
        appearance.apply(to: window)

        XCTAssertEqual(window.backgroundColor, appearance.windowBackgroundColor)
        XCTAssertFalse(window.titlebarAppearsTransparent)
    }
}