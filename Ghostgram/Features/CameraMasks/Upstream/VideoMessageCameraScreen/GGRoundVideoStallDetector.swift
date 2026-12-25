// Compiled INTO VideoMessageCameraScreen, as GGRoundCameraSupport.swift.

/// Notices a round video recording whose camera stopped giving frames while the screen still shows it as recording.
/// Fed with every duration report of the recorder. Both recorders report on a 0.09 s timer whether or not anything
/// was written, so a stall is a run of equal durations. Reports are counted instead of the clock: a suspended app
/// gets none, and must not come back to a "stall".
struct GGRoundVideoStallDetector {
    /// About three seconds: a camera flip takes well under one, a slow one with a restarted session about one.
    static let reportCount = 33

    private var lastDuration: Double = 0.0
    private var equalReports = 0
    private var isFinished = false

    /// `true` once, when the recording has stalled. Before the first frame (duration 0) it is
    /// VideoMessageRecordingStartWatchdog's business.
    mutating func update(duration: Double) -> Bool {
        guard !self.isFinished, duration > 0.0 else {
            return false
        }
        if duration != self.lastDuration {
            self.lastDuration = duration
            self.equalReports = 0
            return false
        }
        self.equalReports += 1
        if self.equalReports >= Self.reportCount {
            self.isFinished = true
            return true
        }
        return false
    }
}
