import Foundation
import Observation
import SwiftUI

enum AppAppearance: String, CaseIterable {
    case dark
    case light
    case system

    var preferredColorScheme: ColorScheme? {
        switch self {
        case .dark:
            .dark
        case .light:
            .light
        case .system:
            nil
        }
    }

    var displayName: String {
        switch self {
        case .dark:
            "Dark"
        case .light:
            "Light"
        case .system:
            "System"
        }
    }

    var systemImage: String {
        switch self {
        case .dark:
            "moon.fill"
        case .light:
            "sun.max.fill"
        case .system:
            "circle.lefthalf.filled"
        }
    }
}

@MainActor
@Observable
final class AppAppearancePreferenceStore {
    private static let standardKey = "Baros.AppAppearance.preference"

    private let defaults: UserDefaults

    var appearance: AppAppearance {
        didSet {
            defaults.set(appearance.rawValue, forKey: Self.standardKey)
        }
    }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        appearance = defaults.string(forKey: Self.standardKey).flatMap(AppAppearance.init(rawValue:)) ?? .dark
    }

    static func resetForUITestingIfRequested(
        arguments: [String],
        defaults: UserDefaults = .standard
    ) {
        guard arguments.contains("--uitest-reset-app-appearance") else {
            return
        }

        defaults.removeObject(forKey: standardKey)
    }
}
