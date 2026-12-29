/// Where a candidate preview begins: the body of the track, not the intro.
public enum PreviewStart {
    public static let defaultFraction = 0.38

    /// `fraction` of `totalFrames`, clamped so it never lands at or past the end.
    public static func frame(fraction: Double, totalFrames: Int64) -> Int64 {
        guard totalFrames > 0 else { return 0 }
        let clamped = min(max(fraction, 0), 1)
        return min(Int64(Double(totalFrames) * clamped), totalFrames - 1)
    }
}
