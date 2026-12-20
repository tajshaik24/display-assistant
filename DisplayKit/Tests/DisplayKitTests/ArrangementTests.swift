import CoreGraphics
import DisplayKit
import Testing

@Suite("Display positions")
struct ArrangementTests {
    // Frames in CGDisplayBounds coordinates: y grows downwards from the main display's top-left corner.
    let main = CGRect(x: 0, y: 0, width: 2560, height: 1440)

    @Test func aloneHasNoPosition() {
        #expect(DisplayPosition.positions(of: [main]) == [nil])
    }

    @Test func sideBySide() {
        let right = CGRect(x: 2560, y: 0, width: 1920, height: 1080)
        #expect(DisplayPosition.positions(of: [main, right]) == [.left, .right])
    }

    @Test func threeInARow() {
        let left = CGRect(x: -1920, y: 200, width: 1920, height: 1080)
        let right = CGRect(x: 2560, y: 100, width: 1920, height: 1080)
        #expect(DisplayPosition.positions(of: [left, main, right]) == [.left, .middle, .right])
    }

    @Test func stacked() {
        let laptop = CGRect(x: 500, y: 1440, width: 1512, height: 982)
        #expect(DisplayPosition.positions(of: [main, laptop]) == [.top, .bottom])
    }

    @Test func laptopBelowTwoMonitors() {
        let left = CGRect(x: 0, y: 0, width: 2560, height: 1440)
        let right = CGRect(x: 2560, y: 0, width: 2560, height: 1440)
        let laptop = CGRect(x: 1804, y: 1440, width: 1512, height: 982)
        #expect(DisplayPosition.positions(of: [left, right, laptop]) == [.left, .right, .bottom])
    }

    @Test func portraitMonitorBesideWideOne() {
        // A rotated monitor is tall and narrow, and its centre sits lower than the main display's.
        let portrait = CGRect(x: -1440, y: -600, width: 1440, height: 2560)
        #expect(DisplayPosition.positions(of: [portrait, main]) == [.left, .right])
    }

    @Test func offsetAboveReadsAsTop() {
        let above = CGRect(x: 600, y: -1080, width: 1920, height: 1080)
        #expect(DisplayPosition.positions(of: [main, above]) == [.bottom, .top])
    }
}
