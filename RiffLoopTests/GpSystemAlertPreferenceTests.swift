import AVFAudio
import WebKit
import XCTest
@testable import RiffLoop

@MainActor
final class GpSystemAlertPreferenceTests: XCTestCase {
    private final class Session: GpSystemAlertSession {
        var prefersNoInterruptionsFromSystemAlerts = false
        var rejectNextChange = false
        var writes: [Bool] = []

        func setPrefersNoInterruptionsFromSystemAlerts(_ value: Bool) throws {
            writes.append(value)
            if rejectNextChange {
                rejectNextChange = false
                throw NSError(domain: "AudioSessionTest", code: 1)
            }
            prefersNoInterruptionsFromSystemAlerts = value
        }
    }

    func testOnlyRestoreSuccessfulChangesAndAllowRetryAfterAudioSessionFailure() {
        let session = Session()
        let preference = GpSystemAlertPreference(session: session)
        session.prefersNoInterruptionsFromSystemAlerts = true
        preference.begin()
        preference.end()
        XCTAssertTrue(session.writes.isEmpty)

        session.prefersNoInterruptionsFromSystemAlerts = false
        session.rejectNextChange = true
        preference.begin()
        preference.end()
        XCTAssertEqual(session.writes, [true])

        preference.begin()
        preference.begin()
        XCTAssertTrue(session.prefersNoInterruptionsFromSystemAlerts)
        session.rejectNextChange = true
        preference.end()
        preference.end()
        preference.end()
        XCTAssertFalse(session.prefersNoInterruptionsFromSystemAlerts)
        XCTAssertEqual(session.writes, [true, true, false, false])
    }

    func testGPRequestsBannerProtectionAndRestoresThePreviousPreference() throws {
        let audio = AVAudioSession.sharedInstance()
        let original = audio.prefersNoInterruptionsFromSystemAlerts
        defer { try? audio.setPrefersNoInterruptionsFromSystemAlerts(original) }
        let web = WKWebView()
        defer { withExtendedLifetime(web) {} }
        let model = GpWebViewModel()
        model.attach(webView: web)
        model.receive(.ready)
        model.receive(.playerReady)

        for previous in [false, true] {
            try audio.setPrefersNoInterruptionsFromSystemAlerts(previous)
            model.togglePlayback()
            XCTAssertTrue(audio.prefersNoInterruptionsFromSystemAlerts,
                          "Request protection before count-in or the first note")
            model.receive(.playerStateChanged(.init(state: 0, stopped: false, transitioning: true)))
            XCTAssertTrue(audio.prefersNoInterruptionsFromSystemAlerts)
            model.pause()
            XCTAssertEqual(audio.prefersNoInterruptionsFromSystemAlerts, previous)
        }

        try audio.setPrefersNoInterruptionsFromSystemAlerts(false)
        model.togglePlayback()
        model.receive(.playerStateChanged(.init(state: 1, stopped: false)))
        model.receive(.playerFinished)
        XCTAssertFalse(audio.prefersNoInterruptionsFromSystemAlerts)

        model.togglePlayback()
        model.setSceneActive(false)
        XCTAssertFalse(audio.prefersNoInterruptionsFromSystemAlerts,
                       "Leaving during startup must restore the preference before the web acknowledgement")
    }
}
