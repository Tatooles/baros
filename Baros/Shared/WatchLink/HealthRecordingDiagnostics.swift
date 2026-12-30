import Foundation
import HealthKit

/// Debug builds only: what a Health recording was allowed to collect, what it collected, and what the saved
/// workout holds, so one workout on a real device shows where a missing measurement was lost (#697, #698).
/// The lines stay on the iPhone, in Developer Diagnostics. Release builds record nothing.
@MainActor
enum HealthRecordingDiagnostics {
    #if DEBUG
    private static let energyAndHeartRate: [(name: String, type: HKQuantityType)] = [
        ("active", HKQuantityType(.activeEnergyBurned)),
        ("resting", HKQuantityType(.basalEnergyBurned)),
        ("heart", HKQuantityType(.heartRate)),
    ]
    private static var updateCounts: [String: Int] = [:]
    #endif

    /// A session started or was recovered: what it will collect, and what Health lets it save.
    static func sessionBegan(_ event: String, builder: HKLiveWorkoutBuilder, healthStore: HKHealthStore) {
        #if DEBUG
        updateCounts = [:]
        let collects = names(of: builder.dataSource?.typesToCollect ?? [])
        let sharing = energyAndHeartRate.map { name, type in
            let status = switch healthStore.authorizationStatus(for: type) {
            case .sharingAuthorized: "yes"
            case .sharingDenied: "no"
            case .notDetermined: "not asked"
            @unknown default: "unknown"
            }
            return "\(name) \(status)"
        }
        log("health: \(event), collects [\(collects)], may save [\(sharing.joined(separator: ", "))]")
        Task {
            let status = try? await healthStore.statusForAuthorizationRequest(
                toShare: HealthAccess.typesToShare, read: HealthAccess.typesToRead
            )
            let answer = switch status {
            case .unnecessary: "asked for everything"
            case .shouldRequest: "something not asked yet"
            default: "unknown"
            }
            log("health: access \(answer)")
        }
        #endif
    }

    static func collected(_ types: Set<HKSampleType>) {
        #if DEBUG
        for type in types { updateCounts[shortName(type), default: 0] += 1 }
        #endif
    }

    /// Collection ended, before the save.
    static func collectionEnded(_ builder: HKWorkoutBuilder) {
        #if DEBUG
        let counts = updateCounts.sorted { $0.key < $1.key }.map { "\($0.key) ×\($0.value)" }
        log("health: collected [\(counts.joined(separator: ", "))], totals \(totals(builder.statistics(for:)))")
        #endif
    }

    /// The save finished. `nil` when the device was locked.
    static func saved(_ workout: HKWorkout?, by method: String) {
        #if DEBUG
        log("health: saved by \(method): \(workout.map(describe) ?? "not returned (locked)")")
        #endif
    }

    #if DEBUG
    /// The latest workouts Baros saved to Health. Reading its own needs no permission.
    static func recentSavedWorkouts(in healthStore: HKHealthStore = HKHealthStore()) async -> String {
        let descriptor = HKSampleQueryDescriptor(
            predicates: [.workout(HKQuery.predicateForObjects(from: HKSource.default()))],
            sortDescriptors: [SortDescriptor(\.startDate, order: .reverse)],
            limit: 5
        )
        do {
            let workouts = try await descriptor.result(for: healthStore)
            return workouts.isEmpty ? "No workouts saved by Baros." : workouts.map(describe).joined(separator: "\n\n")
        } catch {
            return "Couldn't read Health: \(error.localizedDescription)"
        }
    }

    private static func describe(_ workout: HKWorkout) -> String {
        [
            workout.startDate.formatted(.iso8601),
            "\(Int(workout.duration / 60)) min",
            workout.sourceRevision.productType ?? "unknown device",
            totals(workout.statistics(for:)),
            "zones \(zones(of: workout))",
            "metadata [\((workout.metadata ?? [:]).keys.sorted().joined(separator: ", "))]",
        ].joined(separator: ", ")
    }

    private static func totals(_ statistics: (HKQuantityType) -> HKStatistics?) -> String {
        let values = energyAndHeartRate.map { name, type in
            let value: String? = if type == HKQuantityType(.heartRate) {
                statistics(type)?.averageQuantity().map {
                    "\(Int($0.doubleValue(for: .count().unitDivided(by: .minute())).rounded())) bpm average"
                }
            } else {
                statistics(type)?.sumQuantity().map { String(format: "%.1f kcal", $0.doubleValue(for: .kilocalorie())) }
            }
            return "\(name) \(value ?? "none")"
        }
        return "[\(values.joined(separator: ", "))]"
    }

    private static func zones(of workout: HKWorkout) -> String {
        // Reading zones needs the iOS 27 SDK (Xcode 27), as well as iOS 27.
        #if compiler(>=6.4)
        guard #available(iOS 27.0, watchOS 27.0, *) else { return "need iOS 27" }
        guard let group = workout.zoneGroup(for: HKQuantityType(.heartRate)) else { return "none" }
        let durations = group.zoneDurations.map { "\($0.zone.index): \(Int($0.duration)) s" }
        return "from \(group.configuration.source) [\(durations.joined(separator: ", "))]"
        #else
        return "not readable by this build"
        #endif
    }

    private static func names(of types: Set<HKQuantityType>) -> String {
        types.map(shortName).sorted().joined(separator: ", ")
    }

    private static func shortName(_ type: HKSampleType) -> String {
        energyAndHeartRate.first { $0.type == type }?.name
            ?? type.identifier.replacingOccurrences(of: "HKQuantityTypeIdentifier", with: "")
    }

    private static func log(_ line: String) {
        #if os(watchOS)
        WatchDiagnostics.log(line)
        #else
        WatchDiagnostics.store("\(Date.now.formatted(.iso8601)) iPhone \(line)")
        #endif
    }
    #endif
}
