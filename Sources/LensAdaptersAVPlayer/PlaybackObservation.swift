import Foundation
import LensSDK

struct PlaybackObservation {
    enum Transport: Equatable {
        case paused, waiting, playing
    }

    private(set) var transport: Transport?
    private(set) var ended = false
    private(set) var seeking = false
    private var hasPlayed = false
    private var stalled = false
    private var fatal = false

    var paused: Bool { transport == nil || transport == .paused || ended }

    mutating func receive(_ next: Transport?, starved: Bool = false) -> [LensPlayerFact] {
        let previous = transport
        transport = next
        guard !fatal, !seeking else { return [] }
        switch next {
        case .playing:
            guard previous != .playing || stalled || ended else { return [] }
            let newPlay = previous == nil || previous == .paused || ended
            ended = false
            stalled = false
            hasPlayed = true
            return newPlay ? [.play, .playing] : [.playing]
        case .waiting:
            guard !ended else { return [] }
            if previous != .waiting && previous != .playing { return [.play] }
            return starved ? stall() : []
        case .paused:
            stalled = false
            return previous == .playing || previous == .waiting ? [.pause] : []
        case nil:
            return []
        }
    }

    mutating func stall() -> [LensPlayerFact] {
        guard hasPlayed, !stalled, !ended, !fatal, !seeking, !paused else { return [] }
        stalled = true
        return [.waiting]
    }

    mutating func beginSeek() -> [LensPlayerFact] {
        guard !seeking, !fatal else { return [] }
        seeking = true
        ended = false
        stalled = false
        return [.seeking]
    }

    mutating func finishSeek(completed: Bool = true) -> [LensPlayerFact] {
        guard seeking else { return [] }
        seeking = false
        guard !fatal else { return [] }
        if completed { return [.seeked] }
        switch transport {
        case .playing: return [.playing]
        case .paused: return [.pause]
        case .waiting, nil: return []
        }
    }

    mutating func end() -> [LensPlayerFact] {
        guard !ended, !fatal else { return [] }
        ended = true
        return [.ended]
    }

    mutating func error(_ error: NSError, fatal: Bool) -> [LensPlayerFact] {
        guard !self.fatal else { return [] }
        self.fatal = fatal
        return [.error(fatal: fatal, code: String(error.code), message: "\(error.domain) (\(error.code))")]
    }
}

func positive(_ value: Double) -> Double? {
    value.isFinite && value > 0 ? value : nil
}

func nonnegative(_ value: Double) -> Double? {
    value.isFinite && value >= 0 ? value : nil
}
