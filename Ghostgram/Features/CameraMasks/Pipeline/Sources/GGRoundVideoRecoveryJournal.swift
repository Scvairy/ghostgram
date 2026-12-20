// Recovery of a round video message that was never sent because the app hung (and was force quit) or crashed
// while it was being recorded (GGSessionSettings.recoverRecordings; GGRecordingRecovery in TelegramUI reads it at
// the next launch).
//
// The camera writes each clip of a round video to its own file in the temporary directory. While a chat's round
// video camera is open, this journal keeps on disk which chat it is for and which clip files it has: finished
// clips (after the audio processing, GGRoundCameraSupport.processClip) and the ones still being recorded or
// processed. The recorders write movie fragments meanwhile (`fragmentInterval`), so a clip cut off by a crash can
// still be read up to its last fragment; a finished file is the usual unfragmented MP4. The journal is removed
// when the camera closes: the video was sent, saved as a draft or thrown away.

import Foundation
import CoreMedia

public final class GGRoundVideoRecoveryJournal {
    public struct Target: Codable, Equatable {
        public var accountPeerId: Int64
        public var peerId: Int64
        public var threadId: Int64?

        public init(accountPeerId: Int64, peerId: Int64, threadId: Int64?) {
            self.accountPeerId = accountPeerId
            self.peerId = peerId
            self.threadId = threadId
        }
    }

    public struct Entry: Codable, Equatable {
        public var target: Target
        /// Clips in the order they were recorded, as the camera screen keeps them.
        public var finishedPaths: [String]
        /// Clips being recorded or processed, oldest first: each finished clip replaces the oldest one.
        public var recordingPaths: [String]
        public var startedAt: Double

        /// Every clip of the video, in order.
        public var allPaths: [String] {
            return self.finishedPaths + self.recordingPaths.filter { !self.finishedPaths.contains($0) }
        }
    }

    public static let shared = GGRoundVideoRecoveryJournal()

    /// How often a recording writes a movie fragment: what a crash can cost at most.
    public static let fragmentInterval = CMTime(seconds: 1.0, preferredTimescale: 600)

    private let lock = NSLock()
    private var entry: Entry?

    private init() {
    }

    public static var directory: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first ?? URL(fileURLWithPath: NSTemporaryDirectory())
        return base.appendingPathComponent("GGRecordingRecovery", isDirectory: true)
    }

    private static var fileURL: URL {
        return GGRoundVideoRecoveryJournal.directory.appendingPathComponent("round-video.json")
    }

    /// A round video for a chat is being recorded: the recorders write movie fragments.
    public var isActive: Bool {
        self.lock.lock()
        defer { self.lock.unlock() }
        return self.entry != nil
    }

    public func begin(target: Target) {
        self.update { _ in
            return Entry(target: target, finishedPaths: [], recordingPaths: [], startedAt: Date().timeIntervalSince1970)
        }
    }

    public func clipStarted(path: String) {
        self.update { entry in
            guard var entry else {
                return nil
            }
            if !entry.recordingPaths.contains(path) && !entry.finishedPaths.contains(path) {
                entry.recordingPaths.append(path)
            }
            return entry
        }
    }

    public func clipFinished(path: String) {
        self.update { entry in
            guard var entry, !entry.finishedPaths.contains(path) else {
                return entry
            }
            entry.finishedPaths.append(path)
            if let index = entry.recordingPaths.firstIndex(of: path) {
                entry.recordingPaths.remove(at: index)
            } else if !entry.recordingPaths.isEmpty {
                entry.recordingPaths.removeFirst()
            }
            return entry
        }
    }

    public func end() {
        self.update { _ in
            return nil
        }
    }

    /// The journal a previous run left: a video it never finished.
    public static func loadPending() -> Entry? {
        guard let data = try? Data(contentsOf: GGRoundVideoRecoveryJournal.fileURL) else {
            return nil
        }
        return try? JSONDecoder().decode(Entry.self, from: data)
    }

    public static func removePending() {
        try? FileManager.default.removeItem(at: GGRoundVideoRecoveryJournal.fileURL)
    }

    private func update(_ f: (Entry?) -> Entry?) {
        self.lock.lock()
        defer { self.lock.unlock() }
        let previous = self.entry
        let updated = f(previous)
        if updated == previous {
            return
        }
        self.entry = updated
        if let updated, let data = try? JSONEncoder().encode(updated) {
            try? FileManager.default.createDirectory(at: GGRoundVideoRecoveryJournal.directory, withIntermediateDirectories: true)
            try? data.write(to: GGRoundVideoRecoveryJournal.fileURL, options: .atomic)
        } else {
            GGRoundVideoRecoveryJournal.removePending()
        }
    }
}
