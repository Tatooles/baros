import AudioToolbox
import BarosCore
import UIKit
import UserNotifications

@MainActor
final class RestTimerNotifications: RestNotificationScheduling {
    private let center: UNUserNotificationCenter
    private var pendingOperation: Task<Void, Never>?
    private var revision = 0
    private static let identifier = "baros.workout-rest"

    init(center: UNUserNotificationCenter = .current()) { self.center = center }

    func schedule(_ rest: WorkoutRest, requestAuthorization: Bool) {
        revision += 1
        let revision = revision
        let previous = pendingOperation
        pendingOperation = Task { [self] in
            await previous?.value
            guard self.revision == revision else { return }
            var settings = await center.notificationSettings()
            guard self.revision == revision else { return }
            if requestAuthorization, settings.authorizationStatus == .notDetermined {
                _ = try? await center.requestAuthorization(options: [.alert, .sound])
                settings = await center.notificationSettings()
            }
            guard self.revision == revision else { return }
            center.removePendingNotificationRequests(withIdentifiers: [Self.identifier])
            center.removeDeliveredNotifications(withIdentifiers: [Self.identifier])
            let delay = rest.endsAt.timeIntervalSinceNow
            guard delay > 0,
                settings.authorizationStatus == .authorized
                    || settings.authorizationStatus == .provisional
            else { return }
            let content = UNMutableNotificationContent()
            content.title = "Rest over"
            content.sound = .default
            let request = UNNotificationRequest(
                identifier: Self.identifier, content: content,
                trigger: UNTimeIntervalNotificationTrigger(timeInterval: max(1, delay), repeats: false))
            try? await center.add(request)
        }
    }

    func remove() {
        revision += 1
        let previous = pendingOperation
        center.removePendingNotificationRequests(withIdentifiers: [Self.identifier])
        center.removeDeliveredNotifications(withIdentifiers: [Self.identifier])
        pendingOperation = Task { [center] in
            await previous?.value
            center.removePendingNotificationRequests(withIdentifiers: [Self.identifier])
            center.removeDeliveredNotifications(withIdentifiers: [Self.identifier])
        }
    }
}

extension RestTimerCoordinator {
    static func live(
        defaults: UserDefaults = .standard,
        notifications: (any RestNotificationScheduling)? = nil
    ) -> RestTimerCoordinator {
        let key = "active-workout-rest-v1"
        let enabledKey = "rest-timers-enabled-v1"
        let skipsAfterLastSetKey = "rest-timers-skip-after-last-set-v1"
        let restored = defaults.data(forKey: key).flatMap { try? JSONDecoder().decode(WorkoutRest.self, from: $0) }
        #if DEBUG
            let isUITest = ProcessInfo.processInfo.arguments.contains("--uitest-in-memory-store")
            let uiTestEnabled = !ProcessInfo.processInfo.arguments.contains("--uitest-disable-rest-timers")
            // A slow test machine can take longer to reach a button than the controls stay open.
            let usesVoiceOverTiming = isUITest
                && ProcessInfo.processInfo.arguments.contains("--uitest-voiceover-rest-timing")
        #else
            let isUITest = false
            let uiTestEnabled = true
            let usesVoiceOverTiming = false
        #endif
        let isEnabled = isUITest ? uiTestEnabled : (defaults.object(forKey: enabledKey) as? Bool ?? true)
        return RestTimerCoordinator(
            restoredRest: isUITest ? nil : restored,
            isEnabled: isEnabled,
            skipsRestAfterLastSet: !isUITest && defaults.bool(forKey: skipsAfterLastSetKey),
            persist: { rest in
                guard !isUITest else { return }
                if let rest, let data = try? JSONEncoder().encode(rest) {
                    defaults.set(data, forKey: key)
                } else {
                    defaults.removeObject(forKey: key)
                }
            },
            persistEnabled: { enabled in
                guard !isUITest else { return }
                defaults.set(enabled, forKey: enabledKey)
            },
            persistSkipsRestAfterLastSet: { skips in
                guard !isUITest else { return }
                defaults.set(skips, forKey: skipsAfterLastSetKey)
            },
            notifications: notifications
                ?? (isUITest && !ProcessInfo.processInfo.arguments.contains("--uitest-enable-rest-notifications")
                    ? SilentRestNotifications() : RestTimerNotifications()),
            foregroundAlert: {
                UINotificationFeedbackGenerator().notificationOccurred(.success)
                AudioServicesPlaySystemSound(1007)
            },
            voiceOverRunning: { usesVoiceOverTiming || UIAccessibility.isVoiceOverRunning }
        )
    }
}
