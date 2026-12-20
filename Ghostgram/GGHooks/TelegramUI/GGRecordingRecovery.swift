// Compiled into TelegramUI (filegroup //Ghostgram/GGHooks:TelegramUIHookSources). Recovery of a voice or round
// video message that was never sent because the app hung while it was being recorded (and was force quit) or
// crashed (GGSessionSettings.recoverRecordings).
//
// Voice: the recorder keeps its Ogg/Opus pages in memory. While a chat has a recorder, its pages are copied to
// disk every second and a half from a queue of their own, so a hung main thread doesn't stop them; the copy is
// removed when the recorder goes away (the message was sent, saved as the chat's voice draft or thrown away). The
// next launch makes a copy left behind the chat's voice draft, as a stopped recording is: it can be played,
// trimmed, sent or deleted there. A draft the chat already has that is as long is kept.
//
// Round video: GGRoundVideoRecoveryJournal (GGCameraPipeline) notes the clip files of the video being recorded;
// the recorders write movie fragments meanwhile, so a clip cut off by a crash can be read up to its last
// fragment. The next launch joins the clips into one file and asks whether to send it as a video message, save it
// to Photos or discard it.
//
// A launch whose recovery brought the app down drops what it was recovering.

import Foundation
import UIKit
import AVFoundation
import Photos
import Display
import SwiftSignalKit
import Postbox
import TelegramCore
import AccountContext
import ChatInterfaceState
import AudioWaveform
import PresentationDataUtils
import UndoUI
import GGCore
import GGHooks
import GGCameraPipeline

/// What `ManagedAudioRecorderContext.ggCheckpointState` hands over: the Ogg pages written so far, the duration
/// recorded and the waveform peaks (16-bit, as the recorder compresses them).
struct GGVoiceCheckpointState {
    let data: Data
    let duration: Double
    let waveformSamples: Data
}

enum GGRecordingRecovery {
    private struct VoiceMeta: Codable {
        var target: GGRoundVideoRecoveryJournal.Target
        var duration: Double
        /// 5-bit waveform bitstream, as voice messages carry it.
        var waveform: Data?
        var savedAt: Double
    }

    private static let attemptKey = "gg.recordingRecovery.attempt"
    private static let checkpointInterval: Double = 1.5
    private static let minimumDuration: Double = 0.5

    private static var voiceDataURL: URL {
        return GGRoundVideoRecoveryJournal.directory.appendingPathComponent("voice.ogg")
    }
    private static var voiceMetaURL: URL {
        return GGRoundVideoRecoveryJournal.directory.appendingPathComponent("voice.json")
    }
    private static var videoOutputURL: URL {
        return GGRoundVideoRecoveryJournal.directory.appendingPathComponent("round-video.mp4")
    }

    private static var voiceCheckpointer: VoiceCheckpointer?
    private static var recoveredAccounts = Set<Int64>()

    static func register() {
        // Before the session restore (order 200) reopens the chats, so a recovered voice draft is there when they open.
        GGLifecycleHooks.rootControllersDidLoad.register({ context, navigationController in
            guard let root = navigationController as? TelegramRootController else {
                return
            }
            GGRecordingRecovery.recoverIfNeeded(context: context, root: root)
        }, order: 150)
    }

    private static func target(of chat: ChatControllerImpl) -> GGRoundVideoRecoveryJournal.Target? {
        guard GGSessionSettings.recoverRecordings.value, let peerId = chat.chatLocation.peerId else {
            return nil
        }
        if case .scheduledMessages = chat.presentationInterfaceState.subject {
            return nil
        }
        return GGRoundVideoRecoveryJournal.Target(accountPeerId: chat.context.account.peerId.toInt64(), peerId: peerId.toInt64(), threadId: chat.chatLocation.threadId)
    }

    // MARK: Recording

    /// The chat's voice recorder changed (nil: it went away).
    static func voiceRecorderChanged(_ recorder: ManagedAudioRecorder?, chat: ChatControllerImpl) {
        if let current = GGRecordingRecovery.voiceCheckpointer {
            GGRecordingRecovery.voiceCheckpointer = nil
            current.stop(removingFiles: true)
        }
        guard let recorder = recorder as? ManagedAudioRecorderImpl, let target = GGRecordingRecovery.target(of: chat) else {
            return
        }
        GGRecordingRecovery.voiceCheckpointer = VoiceCheckpointer(recorder: recorder, target: target)
    }

    /// The chat is about to open its round video camera.
    static func videoRecorderWillStart(chat: ChatControllerImpl) {
        guard let target = GGRecordingRecovery.target(of: chat) else {
            GGRoundVideoRecoveryJournal.shared.end()
            return
        }
        GGRoundVideoRecoveryJournal.shared.begin(target: target)
    }

    static func videoRecorderEnded() {
        GGRoundVideoRecoveryJournal.shared.end()
    }

    private final class VoiceCheckpointer {
        private let queue = DispatchQueue(label: "gg.recordingRecovery.voice")
        private weak var recorder: ManagedAudioRecorderImpl?
        private let target: GGRoundVideoRecoveryJournal.Target
        private var timer: DispatchSourceTimer?
        private var lastSize: Int = -1
        private var isStopped = false

        init(recorder: ManagedAudioRecorderImpl, target: GGRoundVideoRecoveryJournal.Target) {
            self.recorder = recorder
            self.target = target
            let timer = DispatchSource.makeTimerSource(queue: self.queue)
            timer.schedule(deadline: .now() + GGRecordingRecovery.checkpointInterval, repeating: GGRecordingRecovery.checkpointInterval)
            timer.setEventHandler { [weak self] in
                self?.tick()
            }
            self.timer = timer
            timer.resume()
        }

        func stop(removingFiles: Bool) {
            self.queue.async {
                self.isStopped = true
                self.timer?.cancel()
                self.timer = nil
                if removingFiles {
                    GGRecordingRecovery.removeVoiceFiles()
                }
            }
        }

        private func tick() {
            guard let recorder = self.recorder else {
                // Gone without being replaced (its chat closed): what it recorded was handled.
                self.stop(removingFiles: true)
                return
            }
            recorder.ggCheckpointState { [weak self] state in
                guard let self, let state else {
                    return
                }
                self.queue.async {
                    self.write(state)
                }
            }
        }

        private func write(_ state: GGVoiceCheckpointState) {
            if self.isStopped || state.data.count == self.lastSize || state.duration < GGRecordingRecovery.minimumDuration {
                return
            }
            let meta = VoiceMeta(target: self.target, duration: state.duration, waveform: GGRecordingRecovery.waveformBitstream(state.waveformSamples), savedAt: Date().timeIntervalSince1970)
            guard let metaData = try? JSONEncoder().encode(meta) else {
                return
            }
            do {
                try FileManager.default.createDirectory(at: GGRoundVideoRecoveryJournal.directory, withIntermediateDirectories: true)
                try state.data.write(to: GGRecordingRecovery.voiceDataURL, options: .atomic)
                try metaData.write(to: GGRecordingRecovery.voiceMetaURL, options: .atomic)
                self.lastSize = state.data.count
            } catch {
            }
        }
    }

    private static func removeVoiceFiles() {
        try? FileManager.default.removeItem(at: GGRecordingRecovery.voiceDataURL)
        try? FileManager.default.removeItem(at: GGRecordingRecovery.voiceMetaURL)
    }

    /// The recorder's waveform as a voice message carries it (ManagedAudioRecorderContext.takeData does the same).
    private static func waveformBitstream(_ compressedSamples: Data) -> Data? {
        let count = compressedSamples.count / 2
        if count == 0 {
            return nil
        }
        var scaled = [Int16](repeating: 0, count: 100)
        compressedSamples.withUnsafeBytes { raw in
            let samples = raw.bindMemory(to: Int16.self)
            for i in 0 ..< count {
                let index = i * 100 / count
                if scaled[index] < samples[i] {
                    scaled[index] = samples[i]
                }
            }
        }
        var sum: Int64 = 0
        for sample in scaled {
            sum += Int64(sample)
        }
        let peak = max(Int64(2500), Int64(Double(sum) * 1.8 / 100.0))
        for i in 0 ..< 100 {
            let value = min(Int64(scaled[i]), peak)
            scaled[i] = Int16(clamping: min(31, value * 31 / peak))
        }
        let samplesData = scaled.withUnsafeBufferPointer { Data(buffer: $0) }
        let bitstream = AudioWaveform(samples: samplesData, peak: 31).makeBitstream()
        return AudioWaveform(bitstream: bitstream, bitsPerSample: 5).makeBitstream()
    }

    // MARK: Recovering

    private static func recoverIfNeeded(context: AccountContext, root: TelegramRootController) {
        let accountPeerId = context.account.peerId.toInt64()
        if GGRecordingRecovery.recoveredAccounts.contains(accountPeerId) {
            return
        }
        GGRecordingRecovery.recoveredAccounts.insert(accountPeerId)

        let defaults = UserDefaults.standard
        if defaults.bool(forKey: GGRecordingRecovery.attemptKey) {
            // The last launch's recovery brought the app down: forget what it was recovering.
            defaults.removeObject(forKey: GGRecordingRecovery.attemptKey)
            GGRecordingRecovery.removeVoiceFiles()
            GGRecordingRecovery.discardVideo(GGRoundVideoRecoveryJournal.loadPending())
            return
        }
        if !GGSessionSettings.recoverRecordings.value {
            GGRecordingRecovery.removeVoiceFiles()
            GGRecordingRecovery.discardVideo(GGRoundVideoRecoveryJournal.loadPending())
            return
        }

        var voice: (meta: VoiceMeta, data: Data)?
        if let metaData = try? Data(contentsOf: GGRecordingRecovery.voiceMetaURL), let meta = try? JSONDecoder().decode(VoiceMeta.self, from: metaData) {
            if meta.target.accountPeerId == accountPeerId {
                if let data = try? Data(contentsOf: GGRecordingRecovery.voiceDataURL), !data.isEmpty, meta.duration >= GGRecordingRecovery.minimumDuration {
                    voice = (meta, data)
                } else {
                    GGRecordingRecovery.removeVoiceFiles()
                }
            }
        } else {
            GGRecordingRecovery.removeVoiceFiles()
        }
        var video: GGRoundVideoRecoveryJournal.Entry?
        if let entry = GGRoundVideoRecoveryJournal.loadPending(), entry.target.accountPeerId == accountPeerId {
            video = entry
        }
        if voice == nil && video == nil {
            return
        }

        defaults.set(true, forKey: GGRecordingRecovery.attemptKey)
        let finishAttempt: () -> Void = {
            DispatchQueue.main.asyncAfter(deadline: .now() + 5.0) {
                UserDefaults.standard.removeObject(forKey: GGRecordingRecovery.attemptKey)
            }
        }
        if let voice {
            GGRecordingRecovery.recoverVoice(meta: voice.meta, data: voice.data, context: context, root: root, completion: {
                if let video {
                    GGRecordingRecovery.recoverVideo(video, context: context, root: root, completion: finishAttempt)
                } else {
                    finishAttempt()
                }
            })
        } else if let video {
            GGRecordingRecovery.recoverVideo(video, context: context, root: root, completion: finishAttempt)
        }
    }

    private static func recoverVoice(meta: VoiceMeta, data: Data, context: AccountContext, root: TelegramRootController, completion: @escaping () -> Void) {
        let peerId = PeerId(meta.target.peerId)
        let resource = LocalFileMediaResource(fileId: Int64.random(in: Int64.min ... Int64.max), size: Int64(data.count))
        context.engine.resources.storeResourceData(id: EngineMediaResource.Id(resource.id), data: data, synchronous: true)
        let waveform: AudioWaveform
        if let bitstream = meta.waveform {
            waveform = AudioWaveform(bitstream: bitstream, bitsPerSample: 5)
        } else {
            waveform = AudioWaveform(samples: Data(count: 200), peak: 31)
        }
        let audio = ChatInterfaceMediaDraftState.Audio(resource: resource, fileSize: Int32(clamping: data.count), duration: meta.duration, waveform: waveform, trimRange: nil, resumeData: nil)
        var isRecovered = false
        let _ = (ChatInterfaceState.update(engine: context.engine, peerId: peerId, threadId: meta.target.threadId, { state in
            if case let .audio(existing) = state.mediaDraftState, existing.duration >= meta.duration - 0.1 {
                return state
            }
            isRecovered = true
            return state.withUpdatedMediaDraftState(.audio(audio))
        })
        |> deliverOnMainQueue).start(completed: {
            GGRecordingRecovery.removeVoiceFiles()
            completion()
            if !isRecovered {
                return
            }
            GGRecordingRecovery.peerTitle(peerId: peerId, context: context, { title in
                // After the session restore has reopened its chats (GGSessionRestore).
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                    let presentationData = context.sharedContext.currentPresentationData.with { $0 }
                    let text = GGStrings.Interface.Recovery.voiceRecovered(duration: GGRecordingRecovery.durationString(meta.duration), chat: title)
                    root.presentOverlay(controller: UndoOverlayController(presentationData: presentationData, content: .info(title: nil, text: text, timeout: 8.0, customUndoText: GGStrings.Interface.Recovery.open), elevatedLayout: false, animateInAsReplacement: false, action: { action in
                        if case .undo = action {
                            GGRecordingRecovery.openChat(peerId: peerId, threadId: meta.target.threadId, context: context, root: root)
                        }
                        return false
                    }), inGlobal: false, blockInteraction: false)
                }
            })
        })
    }

    private static func recoverVideo(_ entry: GGRoundVideoRecoveryJournal.Entry, context: AccountContext, root: TelegramRootController, completion: @escaping () -> Void) {
        let paths = entry.allPaths.filter { FileManager.default.fileExists(atPath: $0) }
        Task { @MainActor in
            let prepared = await GGRecordingRecovery.joinClips(paths: paths)
            GGRecordingRecovery.videoPrepared(prepared, entry: entry, context: context, root: root)
            completion()
        }
    }

    private static func videoPrepared(_ prepared: PreparedVideo?, entry: GGRoundVideoRecoveryJournal.Entry, context: AccountContext, root: TelegramRootController) {
        guard let prepared else {
            GGRecordingRecovery.discardVideo(entry)
            return
        }
        GGRecordingRecovery.peerTitle(peerId: PeerId(entry.target.peerId), context: context, { title in
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                GGRecordingRecovery.presentVideoAlert(entry: entry, prepared: prepared, title: title, context: context, root: root)
            }
        })
    }

    private struct PreparedVideo {
        let url: URL
        let duration: Double
        let dimensions: CGSize
    }

    /// One file of the clips one after another; nil when nothing in them can be read.
    private static func joinClips(paths: [String]) async -> PreparedVideo? {
        let composition = AVMutableComposition()
        guard let videoTrack = composition.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid) else {
            return nil
        }
        let audioTrack = composition.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid)
        var cursor = CMTime.zero
        var dimensions: CGSize?
        var transform: CGAffineTransform = .identity
        var hasAudio = false
        for path in paths {
            let asset = AVURLAsset(url: URL(fileURLWithPath: path))
            guard let duration = try? await asset.load(.duration), duration.isValid, duration.seconds > 0.1, let sourceVideo = try? await asset.loadTracks(withMediaType: .video).first else {
                continue
            }
            let range = CMTimeRange(start: .zero, duration: duration)
            do {
                try videoTrack.insertTimeRange(range, of: sourceVideo, at: cursor)
            } catch {
                continue
            }
            if dimensions == nil {
                let naturalSize = (try? await sourceVideo.load(.naturalSize)) ?? .zero
                transform = (try? await sourceVideo.load(.preferredTransform)) ?? .identity
                let size = naturalSize.applying(transform)
                dimensions = CGSize(width: abs(size.width), height: abs(size.height))
            }
            if let audioTrack, let sourceAudio = try? await asset.loadTracks(withMediaType: .audio).first {
                if (try? audioTrack.insertTimeRange(range, of: sourceAudio, at: cursor)) != nil {
                    hasAudio = true
                }
            }
            cursor = cursor + duration
        }
        guard let dimensions, cursor.seconds >= GGRecordingRecovery.minimumDuration else {
            return nil
        }
        if !hasAudio, let audioTrack {
            composition.removeTrack(audioTrack)
        }
        videoTrack.preferredTransform = transform

        let outputURL = GGRecordingRecovery.videoOutputURL
        try? FileManager.default.createDirectory(at: GGRoundVideoRecoveryJournal.directory, withIntermediateDirectories: true)
        for preset in [AVAssetExportPresetPassthrough, AVAssetExportPresetHighestQuality] {
            try? FileManager.default.removeItem(at: outputURL)
            guard let session = AVAssetExportSession(asset: composition, presetName: preset) else {
                continue
            }
            session.outputURL = outputURL
            session.outputFileType = .mp4
            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                session.exportAsynchronously {
                    continuation.resume()
                }
            }
            if session.status == .completed {
                return PreparedVideo(url: outputURL, duration: cursor.seconds, dimensions: dimensions)
            }
        }
        return nil
    }

    private static func presentVideoAlert(entry: GGRoundVideoRecoveryJournal.Entry, prepared: PreparedVideo, title: String, context: AccountContext, root: TelegramRootController) {
        guard let presenter = root.chatListController else {
            return
        }
        let text = GGStrings.Interface.Recovery.videoText(duration: GGRecordingRecovery.durationString(prepared.duration), chat: title)
        let alert = textAlertController(context: context, title: GGStrings.Interface.Recovery.videoTitle, text: text, actions: [
            TextAlertAction(type: .defaultAction, title: GGStrings.Interface.Recovery.send, action: {
                GGRecordingRecovery.sendVideo(prepared, target: entry.target, context: context)
                GGRecordingRecovery.discardVideo(entry)
            }),
            TextAlertAction(type: .genericAction, title: GGStrings.Interface.Recovery.saveToPhotos, action: {
                GGRecordingRecovery.saveToPhotos(prepared.url, completion: { saved in
                    let presentationData = context.sharedContext.currentPresentationData.with { $0 }
                    let text = saved ? GGStrings.Interface.Recovery.saved : GGStrings.Interface.Recovery.saveFailed
                    root.presentOverlay(controller: UndoOverlayController(presentationData: presentationData, content: .info(title: nil, text: text, timeout: nil, customUndoText: nil), elevatedLayout: false, animateInAsReplacement: false, action: { _ in
                        return false
                    }), inGlobal: false, blockInteraction: false)
                    // Still to be sent or discarded.
                    GGRecordingRecovery.presentVideoAlert(entry: entry, prepared: prepared, title: title, context: context, root: root)
                })
            }),
            TextAlertAction(type: .destructiveAction, title: GGStrings.Interface.Recovery.discard, action: {
                GGRecordingRecovery.discardVideo(entry)
            })
        ], actionLayout: .vertical, dismissOnOutsideTap: false)
        presenter.present(alert, in: .window(.root))
    }

    private static func sendVideo(_ prepared: PreparedVideo, target: GGRoundVideoRecoveryJournal.Target, context: AccountContext) {
        guard let data = try? Data(contentsOf: prepared.url), !data.isEmpty else {
            return
        }
        let resource = LocalFileMediaResource(fileId: Int64.random(in: Int64.min ... Int64.max), size: Int64(data.count))
        context.engine.resources.storeResourceData(id: EngineMediaResource.Id(resource.id), data: data, synchronous: true)

        var previewRepresentations: [TelegramMediaImageRepresentation] = []
        let generator = AVAssetImageGenerator(asset: AVURLAsset(url: prepared.url))
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: 320.0, height: 320.0)
        if let image = try? generator.copyCGImage(at: .zero, actualTime: nil), let thumbnailData = UIImage(cgImage: image).jpegData(compressionQuality: 0.4) {
            let thumbnailResource = LocalFileMediaResource(fileId: Int64.random(in: Int64.min ... Int64.max))
            context.engine.resources.storeResourceData(id: EngineMediaResource.Id(thumbnailResource.id), data: thumbnailData)
            previewRepresentations.append(TelegramMediaImageRepresentation(dimensions: PixelDimensions(width: Int32(image.width), height: Int32(image.height)), resource: thumbnailResource, progressiveSizes: [], immediateThumbnailData: nil, hasVideo: false, isPersonal: false))
        }

        let dimensions = PixelDimensions(width: Int32(prepared.dimensions.width), height: Int32(prepared.dimensions.height))
        let file = TelegramMediaFile(fileId: EngineMedia.Id(namespace: Namespaces.Media.LocalFile, id: Int64.random(in: Int64.min ... Int64.max)), partialReference: nil, resource: resource, previewRepresentations: previewRepresentations, videoThumbnails: [], immediateThumbnailData: nil, mimeType: "video/mp4", size: Int64(data.count), attributes: [.FileName(fileName: "video.mp4"), .Video(duration: prepared.duration, size: dimensions, flags: [.instantRoundVideo], preloadSize: nil, coverTime: nil, videoCodec: nil)], alternativeRepresentations: [])
        let message: EnqueueMessage = .message(text: "", attributes: [], inlineStickers: [:], mediaReference: .standalone(media: file), threadId: target.threadId, replyToMessageId: nil, replyToStoryId: nil, localGroupingKey: nil, correlationId: nil, bubbleUpEmojiOrStickersets: [])
        let _ = enqueueMessages(account: context.account, peerId: PeerId(target.peerId), messages: [message]).start()
    }

    private static func saveToPhotos(_ url: URL, completion: @escaping (Bool) -> Void) {
        PHPhotoLibrary.requestAuthorization(for: .addOnly) { status in
            guard status == .authorized || status == .limited else {
                DispatchQueue.main.async {
                    completion(false)
                }
                return
            }
            PHPhotoLibrary.shared().performChanges({
                PHAssetChangeRequest.creationRequestForAssetFromVideo(atFileURL: url)
            }, completionHandler: { success, _ in
                DispatchQueue.main.async {
                    completion(success)
                }
            })
        }
    }

    /// Removes the video's journal, its clips and the joined file.
    private static func discardVideo(_ entry: GGRoundVideoRecoveryJournal.Entry?) {
        GGRoundVideoRecoveryJournal.removePending()
        try? FileManager.default.removeItem(at: GGRecordingRecovery.videoOutputURL)
        for path in entry?.allPaths ?? [] {
            try? FileManager.default.removeItem(atPath: path)
        }
    }

    // MARK: Helpers

    private static func peerTitle(peerId: PeerId, context: AccountContext, _ f: @escaping (String) -> Void) {
        let _ = (context.engine.data.get(TelegramEngine.EngineData.Item.Peer.Peer(id: peerId))
        |> deliverOnMainQueue).start(next: { peer in
            f(peer?.compactDisplayTitle ?? "")
        })
    }

    private static func openChat(peerId: PeerId, threadId: Int64?, context: AccountContext, root: TelegramRootController) {
        let _ = (context.engine.data.get(TelegramEngine.EngineData.Item.Peer.Peer(id: peerId))
        |> deliverOnMainQueue).start(next: { peer in
            guard let peer else {
                return
            }
            let chatLocation: NavigateToChatControllerParams.Location
            if let threadId {
                chatLocation = .replyThread(ChatReplyThreadMessage(peerId: peerId, threadId: threadId, channelMessageId: nil, isChannelPost: false, isForumPost: true, isMonoforumPost: false, maxMessage: nil, maxReadIncomingMessageId: nil, maxReadOutgoingMessageId: nil, unreadCount: 0, initialFilledHoles: IndexSet(), initialAnchor: .automatic, isNotAvailable: false))
            } else {
                chatLocation = .peer(peer)
            }
            context.sharedContext.navigateToChatController(NavigateToChatControllerParams(navigationController: root, context: context, chatLocation: chatLocation))
        })
    }

    private static func durationString(_ duration: Double) -> String {
        let seconds = max(0, Int(duration.rounded()))
        return String(format: "%d:%02d", seconds / 60, seconds % 60)
    }
}
