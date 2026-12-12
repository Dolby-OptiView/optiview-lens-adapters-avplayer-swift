import AVFoundation
import LensSDK

/// Attach one adapter per player. Use it on the main queue and dispose the Lens handle when done.
public final class AVPlayerLensAdapter: LensPlayerAdapter {
    public let playerName = "AVPlayer"
    /// Lens uses the player itself to identify the session.
    public var target: AnyObject { player ?? self }

    private weak var player: AVPlayer?
    private var item: AVPlayerItem?
    private let contentID: ((AVPlayerItem) -> String?)?
    private var listener: ((LensPlayerFact) -> Void)?
    private var generation = 0
    private var playerObservations: [NSKeyValueObservation] = []
    private var itemObservations: [NSKeyValueObservation] = []
    private var notifications: [NSObjectProtocol] = []
    private var metricTask: Task<Void, Never>?
    private var playback = PlaybackObservation()
    private var lastProperties = LensPlayerProperties()
    private var metricVariant: Variant?
    private var lastVariant: Variant?
    private var fallbackSeek = 0
    private var accessLog: AVPlayerItemAccessLog?

    /// Receives structured Apple events on the main queue. Raw events can contain private URLs;
    /// they are not sent to Lens.
    @available(iOS 18, tvOS 18, macOS 15, *)
    public var onMetricEvent: ((AVMetricEvent) -> Void)? {
        get { metricObserver as? (AVMetricEvent) -> Void }
        set { metricObserver = newValue }
    }
    private var metricObserver: Any?

    /// Supply a content ID for a source whose asset does not expose a URL.
    public init(player: AVPlayer, contentID: ((AVPlayerItem) -> String?)? = nil) {
        self.player = player
        self.contentID = contentID
    }

    deinit {
        metricTask?.cancel()
        removeNotifications()
    }

    public func subscribe(_ listener: @escaping (LensPlayerFact) -> Void) -> () -> Void {
        guard let player, self.listener == nil else {
            listener(.initial(source: nil, properties: LensPlayerProperties()))
            return {}
        }
        generation += 1
        let generation = generation
        self.listener = listener
        observePlayer(player)
        attachItem(player.currentItem)
        _ = playback.receive(transport())
        lastProperties = properties()
        listener(.initial(source: source(), properties: lastProperties))
        reportFailure()
        return { [weak self] in
            guard let self, self.generation == generation else { return }
            self.listener = nil
            self.playerObservations.removeAll()
            self.attachItem(nil)
        }
    }

    public func snapshot() -> LensPlayerSnapshot {
        let buffered = ranges(item?.loadedTimeRanges)
        let events = item?.accessLog()?.events ?? []
        let frames = events.map(\.numberOfDroppedVideoFrames)
        return LensPlayerSnapshot(
            currentTime: nonnegative(player?.currentTime().seconds ?? .nan) ?? 0,
            paused: playback.paused,
            ended: playback.ended,
            playheadDateTime: item?.currentDate(),
            duration: item.flatMap {
                $0.duration.isIndefinite && live == true ? .infinity : nonnegative($0.duration.seconds)
            },
            seekable: ranges(item?.seekableTimeRanges),
            buffered: buffered.map { [LensBufferedRanges(ranges: $0)] },
            measuredThroughput: events.last.flatMap { positive($0.observedBitrate) },
            droppedFrames: !frames.isEmpty && frames.allSatisfy { $0 >= 0 } ? frames.reduce(0, +) : nil
        )
    }

    /// On older systems, use this instead of player.seek to observe seek start and completion.
    public func seek(to time: CMTime) {
        guard let player, let item = player.currentItem else { return }
        if metricTask != nil {
            player.seek(to: time)
            return
        }
        fallbackSeek += 1
        let seek = fallbackSeek
        emit(playback.beginSeek())
        player.seek(to: time) { [weak self, weak item] completed in
            onMain {
                guard let self, let item, self.item === item, self.fallbackSeek == seek else { return }
                self.emit(self.playback.finishSeek(completed: completed))
            }
        }
    }

    private func observePlayer(_ player: AVPlayer) {
        let generation = generation
        playerObservations = [
            player.observe(\.currentItem) { [weak self] _, _ in
                onMain {
                    guard let self, self.generation == generation, self.listener != nil else { return }
                    self.syncItem()
                }
            },
            observe(player, \.timeControlStatus) { $0.syncTransport() },
            observe(player, \.reasonForWaitingToPlay) { $0.syncTransport() },
            observe(player, \.rate) { $0.change() },
            observe(player, \.isMuted) { $0.change() },
            observe(player, \.volume) { $0.change() },
            observe(player, \.status) { $0.reportFailure() },
        ]
        if #available(iOS 16, tvOS 16, macOS 13, *) {
            playerObservations.append(observe(player, \.defaultRate) { $0.change() })
        }
    }

    private func observe<Object: NSObject, Value>(
        _ object: Object, _ path: KeyPath<Object, Value>, perform: @escaping (AVPlayerLensAdapter) -> Void
    ) -> NSKeyValueObservation {
        let generation = generation
        return object.observe(path) { [weak self] observed, _ in
            onMain {
                guard let self, self.generation == generation, self.listener != nil,
                    observed === self.player || observed === self.item
                else { return }
                perform(self)
            }
        }
    }

    private func syncItem() {
        let next = player?.currentItem
        guard next !== item else { return }
        attachItem(next)
        lastProperties = properties()
        listener?(.source(source(), properties: lastProperties))
        syncTransport()
        reportFailure()
    }

    private func attachItem(_ next: AVPlayerItem?) {
        itemObservations.removeAll()
        removeNotifications()
        metricTask?.cancel()
        metricTask = nil
        playback = PlaybackObservation()
        metricVariant = nil
        lastVariant = nil
        fallbackSeek += 1
        item = next
        accessLog = next?.accessLog()
        guard let next else { return }
        itemObservations = [
            observe(next, \.status) {
                $0.change()
                $0.reportFailure()
            },
            observe(next, \.preferredForwardBufferDuration) { $0.change() },
            observe(next, \.isPlaybackLikelyToKeepUp) { $0.change() },
            observe(next, \.loadedTimeRanges) { $0.change() },
            observe(next, \.tracks) { $0.change() },
        ]
        let generation = generation
        func watch(_ name: Notification.Name, _ action: @escaping (AVPlayerLensAdapter, Notification) -> Void) {
            notifications.append(NotificationCenter.default.addObserver(forName: name, object: next, queue: .main) {
                [weak self, weak next] notification in
                guard let self, let next, next === self.item, self.generation == generation, self.listener != nil else {
                    return
                }
                action(self, notification)
            })
        }
        watch(AVPlayerItem.didPlayToEndTimeNotification) { adapter, _ in adapter.emit(adapter.playback.end()) }
        watch(AVPlayerItem.playbackStalledNotification) { adapter, _ in adapter.emit(adapter.playback.stall()) }
        watch(AVPlayerItem.failedToPlayToEndTimeNotification) { adapter, notification in
            if let error = notification.userInfo?[AVPlayerItemFailedToPlayToEndTimeErrorKey] as? NSError {
                adapter.emit(adapter.playback.error(error, fatal: true))
            } else {
                adapter.reportFailure()
            }
        }
        watch(AVPlayerItem.newAccessLogEntryNotification) { adapter, _ in
            adapter.accessLog = adapter.item?.accessLog()
            adapter.change()
        }
        if #available(iOS 18, tvOS 18, macOS 15, *) {
            let events = next.allMetrics()
            metricTask = Task { @MainActor [weak self, weak next] in
                do {
                    for try await event in events {
                        guard let self, let next, !Task.isCancelled, self.item === next,
                            self.generation == generation
                        else { return }
                        self.receive(event)
                    }
                } catch {
                    // Failure of the observation stream is not a playback error.
                }
                if let self, let next, !Task.isCancelled, self.item === next, self.generation == generation {
                    self.metricTask = nil
                }
            }
        }
    }

    private func removeNotifications() {
        notifications.forEach(NotificationCenter.default.removeObserver)
        notifications.removeAll()
    }

    private func reportFailure() {
        guard item != nil else { return }
        if let error = item?.error ?? player?.error {
            emit(playback.error(error as NSError, fatal: true))
        }
    }

    private func transport() -> PlaybackObservation.Transport? {
        guard let player, let item, item === player.currentItem else { return nil }
        switch player.timeControlStatus {
        case .paused: return .paused
        case .playing: return .playing
        case .waitingToPlayAtSpecifiedRate:
            return player.reasonForWaitingToPlay == .noItemToPlay ? nil : .waiting
        @unknown default: return nil
        }
    }

    private func syncTransport() {
        if player?.currentItem !== item {
            syncItem()
            return
        }
        emit(playback.receive(transport(), starved: player?.reasonForWaitingToPlay == .toMinimizeStalls))
        change()
    }

    private func source() -> LensPlayerSource? {
        guard let item else { return nil }
        let url = (item.asset as? AVURLAsset)?.url.absoluteString
        let id = contentID?(item).flatMap { $0.isEmpty ? nil : $0 }
        guard url != nil || id != nil else { return nil }
        return LensPlayerSource(url: url, contentId: id)
    }

    private var live: Bool? {
        switch accessLog?.events.last?.playbackType {
        case "LIVE": return true
        case "VOD", "FILE": return false
        default: return nil
        }
    }

    private func properties() -> LensPlayerProperties {
        let rate = player.flatMap { player -> Double? in
            if player.rate != 0 { return Double(player.rate) }
            if #available(iOS 16, tvOS 16, macOS 13, *) { return Double(player.defaultRate) }
            return nil
        }
        return LensPlayerProperties(
            live: live,
            tracks: tracks(),
            targetBuffer: item.flatMap { positive($0.preferredForwardBufferDuration) },
            bufferStable: item?.isPlaybackLikelyToKeepUp,
            hasMediaData: ranges(item?.loadedTimeRanges).map { !$0.isEmpty },
            playbackRate: rate,
            muted: player?.isMuted,
            volume: player.map { Double($0.volume) }
        )
    }

    private func tracks() -> [LensTrack]? {
        guard let item else { return nil }
        let variant = metricVariant ?? accessLog?.events.last.flatMap { log in
            positive(log.indicatedBitrate).map {
                Variant(peak: $0, average: positive(log.indicatedAverageBitrate))
            }
        }
        let assetTracks = item.tracks.compactMap { track -> (AVPlayerItemTrack, AVAssetTrack, LensTrackKind)? in
            guard let asset = track.assetTrack else { return nil }
            switch asset.mediaType {
            case .video: return (track, asset, .video)
            case .audio: return (track, asset, .audio)
            case .text, .subtitle, .closedCaption: return (track, asset, .text)
            default: return nil
            }
        }
        let variantTrack = assetTracks.first { $0.0.isEnabled && $0.2 == .video }
            ?? assetTracks.first { $0.0.isEnabled && $0.2 == .audio }
        let hls = metricVariant != nil || (item.asset as? AVURLAsset)?.url.pathExtension.lowercased() == "m3u8"
        let tracks = assetTracks.map { track, asset, kind in
            let quality = hls && track === variantTrack?.0 ? variant?.rendition : nil
            return LensTrack(
                id: String(asset.trackID), kind: kind, selected: track.isEnabled,
                renditions: quality.map { [$0] }, partialLadder: quality.map { _ in true },
                loadingRenditionId: metricVariant != nil ? quality?.id : nil
            )
        }
        return tracks.isEmpty ? nil : tracks
    }

    private func change() {
        let next = properties()
        guard next != lastProperties else { return }
        lastProperties = next
        listener?(.change(next))
    }

    private func emit(_ facts: [LensPlayerFact]) {
        for fact in facts { listener?(fact) }
    }

    @available(iOS 18, tvOS 18, macOS 15, *)
    private func receive(_ event: AVMetricEvent) {
        switch event {
        case let event as AVMetricPlayerItemLikelyToKeepUpEvent:
            if metricVariant == nil {
                lastVariant = event.variant.flatMap(Variant.init)
                metricVariant = lastVariant
            }
            change()
        case let event as AVMetricPlayerItemVariantSwitchStartEvent:
            metricVariant = Variant(event.toVariant)
            change()
        case let event as AVMetricPlayerItemVariantSwitchEvent:
            if event.didSucceed { lastVariant = Variant(event.toVariant) }
            metricVariant = lastVariant ?? event.fromVariant.flatMap(Variant.init)
            change()
        case is AVMetricPlayerItemStallEvent:
            if transport() == .waiting { emit(playback.stall()) }
        case is AVMetricPlayerItemSeekEvent:
            emit(playback.beginSeek())
        case is AVMetricPlayerItemSeekDidCompleteEvent:
            emit(playback.finishSeek())
        case let event as AVMetricErrorEvent:
            emit(playback.error(event.error as NSError, fatal: !event.didRecover))
        case is AVMetricHLSPlaylistRequestEvent, is AVMetricHLSMediaSegmentRequestEvent,
            is AVMetricContentKeyRequestEvent:
            break
        default:
            return
        }
        onMetricEvent?(event)
    }
}

private struct Variant {
    let peak: Double
    let average: Double?

    var rendition: LensRendition {
        LensRendition(id: String(peak), bitrate: peak, averageBitrate: average, combinedBitrate: true)
    }

    @available(iOS 18, tvOS 18, macOS 15, *)
    init?(_ variant: AVAssetVariant) {
        guard let peak = variant.peakBitRate.flatMap(positive) else { return nil }
        self.init(peak: peak, average: variant.averageBitRate.flatMap(positive))
    }

    init(peak: Double, average: Double?) {
        self.peak = peak
        self.average = average
    }
}

private func ranges(_ values: [NSValue]?) -> [LensTimeRange]? {
    values?.compactMap {
        let range = $0.timeRangeValue
        guard let start = nonnegative(range.start.seconds), let end = nonnegative(CMTimeRangeGetEnd(range).seconds),
            start < end
        else { return nil }
        return LensTimeRange(start: start, end: end)
    }
}

private func onMain(_ work: @escaping () -> Void) {
    if Thread.isMainThread {
        work()
    } else {
        DispatchQueue.main.async(execute: work)
    }
}
