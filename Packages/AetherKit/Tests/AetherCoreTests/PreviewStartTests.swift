import Testing
@testable import AetherCore

@Suite struct PreviewStartTests {
    @Test func defaultFractionLandsAt38Percent() {
        #expect(PreviewStart.defaultFraction == 0.38)
        #expect(PreviewStart.frame(fraction: 0.38, totalFrames: 1_000_000) == 380_000)
    }

    @Test func boundsNeverReachTheEnd() {
        #expect(PreviewStart.frame(fraction: 0, totalFrames: 1_000) == 0)
        #expect(PreviewStart.frame(fraction: 1, totalFrames: 1_000) == 999)
    }

    @Test func outOfRangeFractionsAreClamped() {
        #expect(PreviewStart.frame(fraction: -0.5, totalFrames: 1_000) == 0)
        #expect(PreviewStart.frame(fraction: 3, totalFrames: 1_000) == 999)
    }

    @Test func emptyStreamStartsAtZero() {
        #expect(PreviewStart.frame(fraction: 0.38, totalFrames: 0) == 0)
    }
}
