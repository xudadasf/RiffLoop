import AVFAudio

protocol GpSystemAlertSession: AnyObject {
    var prefersNoInterruptionsFromSystemAlerts: Bool { get }
    func setPrefersNoInterruptionsFromSystemAlerts(_ value: Bool) throws
}

extension AVAudioSession: GpSystemAlertSession {}

/// The system preference belongs to the shared audio session. Restore it only if GP changed it.
final class GpSystemAlertPreference {
    private let session: GpSystemAlertSession
    private var changedByGP = false

    init(session: GpSystemAlertSession = AVAudioSession.sharedInstance()) {
        self.session = session
    }

    func begin() {
        guard !changedByGP, !session.prefersNoInterruptionsFromSystemAlerts else { return }
        apply(true)
    }

    func end() {
        guard changedByGP else { return }
        apply(false)
    }

    private func apply(_ enabled: Bool) {
        do {
            try session.setPrefersNoInterruptionsFromSystemAlerts(enabled)
            changedByGP = enabled
        } catch {
            ReproductionStore.shared.record("environment", "gp.system_alert_preference_failed",
                                           ["enabled": String(enabled), "error": error.localizedDescription])
        }
    }

    deinit { end() }
}
