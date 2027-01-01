import Foundation

public enum WhatsNewSheetID: Equatable, Sendable {
    case version1_6
}

public struct WhatsNewRelease: Equatable {
    public let version: String
    public let sheetID: WhatsNewSheetID
}

public struct AppReleaseDefinition: Equatable, Sendable {
    let version: String
    let whatsNewSheet: WhatsNewSheetID?

    var whatsNew: WhatsNewRelease? {
        guard let whatsNewSheet else {
            return nil
        }

        return WhatsNewRelease(
            version: version,
            sheetID: whatsNewSheet
        )
    }
}

public enum AppReleaseCatalog {
    private static let releases = [
        AppReleaseDefinition(version: "1.6", whatsNewSheet: .version1_6),
        AppReleaseDefinition(version: "1.7", whatsNewSheet: nil),
    ]

    static func release(for version: String) -> AppReleaseDefinition? {
        releases.first { $0.version == version }
    }

    public static func definition(for version: String) -> AppReleaseDefinition {
        release(for: version)
            ?? AppReleaseDefinition(version: version, whatsNewSheet: nil)
    }

    public static func latestWhatsNew(upTo version: String) -> WhatsNewRelease? {
        guard let targetVersion = AppVersion(version) else {
            return nil
        }

        return releases.compactMap { release -> (version: AppVersion, whatsNew: WhatsNewRelease)? in
            guard let releaseVersion = AppVersion(release.version),
                  releaseVersion <= targetVersion,
                  let whatsNew = release.whatsNew else {
                return nil
            }

            return (version: releaseVersion, whatsNew: whatsNew)
        }
        .max { $0.version < $1.version }?
        .whatsNew
    }
}

/// A dotted version number, such as 1.10. Trailing zeros don't count, so 1.5 equals 1.5.0.
public struct AppVersion: Comparable {
    private let components: [Int]

    public init?(_ value: String) {
        let parts = value.split(separator: ".", omittingEmptySubsequences: false)
        guard !parts.isEmpty, parts.count <= 8 else { return nil }
        var numbers: [Int] = []
        for part in parts {
            guard !part.isEmpty, part.utf8.allSatisfy({ (48...57).contains($0) }),
                  let number = Int(part) else { return nil }
            numbers.append(number)
        }
        while numbers.last == 0 { numbers.removeLast() }
        components = numbers
    }

    public static func < (lhs: Self, rhs: Self) -> Bool {
        for index in 0..<max(lhs.components.count, rhs.components.count) {
            let left = index < lhs.components.count ? lhs.components[index] : 0
            let right = index < rhs.components.count ? rhs.components[index] : 0
            if left != right { return left < right }
        }
        return false
    }
}
