import AVFoundation
import LensSDK
import XCTest

@testable import LensAdaptersAVPlayer

final class AVPlayerLensAdapterTests: XCTestCase {
    func testCancelledSeekClearsPendingStateWithoutCompletion() {
        var observation = PlaybackObservation()
        XCTAssertEqual(observation.beginSeek(), [.seeking])
        XCTAssertEqual(observation.finishSeek(completed: false), [])
        XCTAssertEqual(observation.finishSeek(), [])
        XCTAssertEqual(observation.beginSeek(), [.seeking])
        XCTAssertEqual(observation.finishSeek(), [.seeked])
    }

    func testCancelledSeekReportsObservedTransportInsteadOfCompletion() {
        var observation = PlaybackObservation()
        XCTAssertEqual(observation.receive(.playing), [.play, .playing])
        XCTAssertEqual(observation.beginSeek(), [.seeking])
        XCTAssertEqual(observation.finishSeek(completed: false), [.playing])

        XCTAssertEqual(observation.beginSeek(), [.seeking])
        XCTAssertEqual(observation.receive(.paused), [])
        XCTAssertEqual(observation.finishSeek(completed: false), [.pause])

        XCTAssertEqual(observation.beginSeek(), [.seeking])
        XCTAssertEqual(observation.receive(.waiting), [])
        XCTAssertEqual(observation.finishSeek(completed: false), [])
        XCTAssertEqual(observation.receive(.playing), [.playing])
    }

    func testStartupAndRebufferingUseObservedDifferences() {
        var observation = PlaybackObservation()
        XCTAssertEqual(observation.receive(.paused), [])
        XCTAssertEqual(observation.receive(.waiting, starved: true), [.play])
        XCTAssertEqual(observation.stall(), [])
        XCTAssertFalse(observation.paused)
        XCTAssertEqual(observation.receive(.playing), [.playing])
        XCTAssertEqual(observation.receive(.waiting), [])
        XCTAssertEqual(observation.stall(), [.waiting])
        XCTAssertEqual(observation.receive(.waiting, starved: true), [])
        XCTAssertEqual(observation.receive(.playing), [.playing])
        XCTAssertEqual(observation.receive(.paused), [.pause])
        XCTAssertTrue(observation.paused)
    }

    func testSeekDoesNotReportTransportChangesAsStalls() {
        var observation = PlaybackObservation()
        XCTAssertEqual(observation.receive(.playing), [.play, .playing])
        XCTAssertEqual(observation.beginSeek(), [.seeking])
        XCTAssertEqual(observation.beginSeek(), [])
        XCTAssertEqual(observation.receive(.waiting, starved: true), [])
        XCTAssertEqual(observation.stall(), [])
        XCTAssertEqual(observation.receive(.paused), [])
        XCTAssertEqual(observation.finishSeek(), [.seeked])
        XCTAssertTrue(observation.paused)
        XCTAssertEqual(observation.finishSeek(), [])
    }

    func testResumeReportsPlayBeforePlaying() {
        var observation = PlaybackObservation()
        XCTAssertEqual(observation.receive(.playing), [.play, .playing])
        XCTAssertEqual(observation.receive(.paused), [.pause])
        XCTAssertEqual(observation.receive(.playing), [.play, .playing])
        XCTAssertEqual(observation.receive(.paused), [.pause])
        XCTAssertEqual(observation.receive(.waiting), [.play])
        XCTAssertEqual(observation.receive(.playing), [.playing])
    }

    func testEndAndReplay() {
        var observation = PlaybackObservation()
        _ = observation.receive(.playing)
        XCTAssertEqual(observation.end(), [.ended])
        XCTAssertEqual(observation.end(), [])
        XCTAssertTrue(observation.paused)
        XCTAssertEqual(observation.stall(), [])
        XCTAssertEqual(observation.receive(.playing), [.play, .playing])
        XCTAssertFalse(observation.ended)
    }

    func testFatalErrorIsReportedOnceAndStopsTransitions() {
        var observation = PlaybackObservation()
        let error = NSError(domain: "Test", code: -4)
        XCTAssertEqual(observation.error(error, fatal: false), [.error(fatal: false, code: "-4", message: "Test (-4)")])
        XCTAssertEqual(observation.error(error, fatal: true), [.error(fatal: true, code: "-4", message: "Test (-4)")])
        XCTAssertEqual(observation.error(error, fatal: true), [])
        XCTAssertEqual(observation.receive(.playing), [])
    }

    @MainActor
    func testSnapshotReadsTheCurrentAccessLogEveryTime() {
        let item = AccessLogItem(asset: AVMutableComposition())
        let player = AVPlayer(playerItem: item)
        let adapter = AVPlayerLensAdapter(player: player)
        let unsubscribe = adapter.subscribe { _ in }
        defer { unsubscribe() }
        let initialReads = item.reads
        _ = adapter.snapshot()
        _ = adapter.snapshot()
        XCTAssertEqual(item.reads, initialReads + 2)
    }

    @MainActor
    func testReplacingAndRemovingItemsStartsWithNewPropertiesAndStopsOnUnsubscribe() {
        let player = AVPlayer()
        let adapter = AVPlayerLensAdapter(player: player) { _ in "offline-composition" }
        XCTAssertTrue(adapter.target === player)
        XCTAssertNil(adapter.playerVersion)
        var facts = [LensPlayerFact]()
        let unsubscribe = adapter.subscribe { facts.append($0) }
        guard case .initial(nil, _) = facts.first else { return XCTFail("Expected initial fact") }
        player.replaceCurrentItem(with: AVPlayerItem(asset: AVMutableComposition()))
        guard case .source(let source, let properties, false) = facts.last else { return XCTFail("Expected source fact") }
        XCTAssertEqual(source, LensPlayerSource(contentId: "offline-composition"))
        XCTAssertNil(properties.live)
        XCTAssertNil(properties.tracks)
        XCTAssertNil(adapter.snapshot().measuredThroughput)
        XCTAssertNil(adapter.snapshot().droppedFrames)
        player.replaceCurrentItem(with: nil)
        guard case .source(nil, _, false) = facts.last else { return XCTFail("Expected source removal") }
        unsubscribe()
        let count = facts.count
        player.replaceCurrentItem(with: AVPlayerItem(asset: AVMutableComposition()))
        XCTAssertEqual(facts.count, count)
    }
}

private final class AccessLogItem: AVPlayerItem, @unchecked Sendable {
    private(set) var reads = 0

    override func accessLog() -> AVPlayerItemAccessLog? {
        reads += 1
        return nil
    }
}
