import BarosCore
import Foundation
import Sentry

/// Sends each final Apple Health outcome to Sentry as one event, so a missing or duplicate Health copy
/// shows up without a user report. Events carry only `AppleHealthOutcome.tags`: no user, workout ID,
/// date, or health value.
@MainActor
final class SentryAppleHealthOutcomeReporter: AppleHealthOutcomeReporting {
    private let info: [String: Any]
    private let send: (Event) -> Void

    init(info: [String: Any] = Bundle.main.infoDictionary ?? [:], send: @escaping (Event) -> Void = { SentrySDK.capture(event: $0) }) {
        self.info = info
        self.send = send
    }

    func record(_ outcome: AppleHealthOutcome) {
        guard SentryRuntimeConfiguration(info: info).isEnabled,
              !SentrySetSaveFailureReporter.isTestProcess(arguments: ProcessInfo.processInfo.arguments,
                                                          hasXCTest: NSClassFromString("XCTestCase") != nil),
              let event = SentryAppleHealthEvent.scrub(SentryAppleHealthEvent.make(outcome)) else { return }
        send(event)
    }
}

/// The Apple Health event shape, and the scrubber that `beforeSend` runs on it.
enum SentryAppleHealthEvent {
    static func make(_ outcome: AppleHealthOutcome) -> Event {
        let event = Event(level: level(for: outcome.severity))
        event.message = SentryMessage(formatted: message)
        event.logger = logger
        event.tags = outcome.tags
        event.fingerprint = outcome.fingerprint
        return event
    }

    /// Keeps an Apple Health event only if every tag is one of the enumerated values, and strips
    /// everything the SDK attaches that could identify the person or their workout.
    static func scrub(_ event: Event) -> Event? {
        guard let tags = event.tags else { return nil }
        let healthTags = tags.filter { $0.key != "distribution_channel" }
        guard Set(healthTags.keys) == Set(AppleHealthOutcome.allowedTagValues.keys),
              healthTags.allSatisfy({ AppleHealthOutcome.allowedTagValues[$0.key]?.contains($0.value) == true }),
              tags["distribution_channel"].map({ $0 == "testflight" || $0 == "app_store" }) ?? true,
              event.message?.formatted == message,
              event.fingerprint == ["baros-apple-health-v1", tags["outcome"]!, tags["writer"]!, tags["detail"]!]
        else { return nil }
        event.logger = logger
        event.context = event.context?.filter { ["app", "device", "os", "runtime"].contains($0.key) }
        event.user = nil
        event.breadcrumbs = nil
        event.request = nil
        event.extra = nil
        event.exceptions = nil
        event.threads = nil
        event.stacktrace = nil
        event.debugMeta = nil
        event.serverName = nil
        return event
    }

    private static let message = "Apple Health Outcome"
    private static let logger = "baros.apple_health"

    private static func level(for severity: AppleHealthOutcome.Severity) -> SentryLevel {
        switch severity {
        case .info: .info
        case .warning: .warning
        case .error: .error
        }
    }
}
