import XCTest
@testable import Podcasts

final class PlaybackRecoveryTests: XCTestCase {
    func testRestorationUsesForwardClockWithoutOverridingASeek() {
        XCTAssertEqual(PlaybackRecovery.restorationPosition(saved: 10, observed: 10.2, preservingSeek: false), 10.2)
        XCTAssertEqual(PlaybackRecovery.restorationPosition(saved: 10, observed: 9, preservingSeek: false), 10)
        XCTAssertEqual(PlaybackRecovery.restorationPosition(saved: 10, observed: .nan, preservingSeek: false), 10)
        XCTAssertEqual(PlaybackRecovery.restorationPosition(saved: 10, observed: 20, preservingSeek: true), 10)
    }

    func testInterruptionResumesSameEpisodeOnlyOnce() {
        var interruption = PlaybackInterruption()
        let episode = UUID()
        interruption.begin(playing: episode)
        XCTAssertEqual(interruption.end(shouldResume: true, current: episode), .interruption)
        XCTAssertNil(interruption.end(shouldResume: true, current: episode))
    }

    func testPauseOrEpisodeChangeCancelsInterruptionResume() {
        var interruption = PlaybackInterruption()
        let episode = UUID()
        interruption.begin(playing: episode)
        interruption.cancel()
        XCTAssertNil(interruption.end(shouldResume: true, current: episode))

        interruption.begin(playing: episode)
        XCTAssertNil(interruption.end(shouldResume: true, current: UUID()))
        XCTAssertNil(interruption.end(shouldResume: true, current: episode))
    }

    func testInterruptionRequiresPriorPlaybackAndResumePermission() {
        var interruption = PlaybackInterruption()
        let episode = UUID()
        interruption.begin(playing: nil)
        XCTAssertNil(interruption.end(shouldResume: true, current: episode))
        interruption.begin(playing: episode)
        XCTAssertNil(interruption.end(shouldResume: false, current: episode))
        XCTAssertNil(interruption.end(shouldResume: true, current: episode))
    }

    func testOnlyExplicitPlaybackReportsActivationFailures() {
        XCTAssertTrue(PlaybackRequest.user.reportsActivationFailure)
        XCTAssertFalse(PlaybackRequest.interruption.reportsActivationFailure)
        XCTAssertFalse(PlaybackRequest.downloadHandoff.reportsActivationFailure)
        XCTAssertFalse(PlaybackRequest.queueAdvance.reportsActivationFailure)
    }

    func testStuckSeekRetriesThenRestoresThenStops() {
        var policy = PlaybackRecovery()
        for expected in [PlaybackRecovery.Action.retry, .restoreOriginal, .pause] {
            policy.seeking()
            for i in 1...3 {
                let action = policy.sample(time: .nan, seeking: true, local: true, trimmed: expected != .pause)
                XCTAssertEqual(action, i == 3 ? expected : .wait)
            }
        }
    }

    func testOnlySustainedProgressRearmsRetry() {
        var policy = PlaybackRecovery()
        for _ in 0..<2 {
            for i in 1...3 {
                XCTAssertEqual(policy.sample(time: 0, seeking: false, local: true, trimmed: false),
                               i == 3 ? .retry : .wait)
            }
            for i in 1...5 {
                XCTAssertEqual(policy.sample(time: Double(i), seeking: false, local: true, trimmed: false), .wait)
            }
        }
    }

    func testNetworkBufferingHasLongerGracePeriod() {
        var policy = PlaybackRecovery()
        for i in 1...15 {
            XCTAssertEqual(policy.sample(time: 12, seeking: false, local: false, trimmed: false),
                           i == 15 ? .retry : .wait)
        }
    }

    func testWidgetDistinguishesWaitingPausedAndAdvancing() {
        let episode = WidgetSnapshot.Item(id: UUID(), title: "Episode", podcastTitle: "Show",
                                          published: .now, position: 5, duration: 120)
        let waiting = WidgetSnapshot(generated: .now,
                                     player: .init(episode: episode, isCurrent: true,
                                                   playing: true, advancing: false, speed: 1),
                                     upNext: [], upNextCount: 0, rewindSeconds: 15, forwardSeconds: 30)
        var paused = waiting
        paused.player?.playing = false
        var playing = waiting
        playing.player?.advancing = true
        XCTAssertFalse(waiting.rendersSame(as: paused))
        XCTAssertFalse(waiting.rendersSame(as: playing))
        XCTAssertFalse(playing.rendersSame(as: paused))
        var later = playing
        later.generated.addTimeInterval(5)
        later.player?.episode.position += 5
        XCTAssertTrue(playing.rendersSame(as: later))
    }
}
