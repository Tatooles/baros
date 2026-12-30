import HealthKit

/// Every Health type Baros asks for, in one sheet (ADR 0005, "Permissions"). The iPhone asks, and the
/// answer covers the Baros Watch app too.
enum HealthAccess {
    /// The workout, and the samples its builder saves with it.
    static let typesToShare: Set<HKSampleType> = [
        HKObjectType.workoutType(),
        HKQuantityType(.heartRate),
        HKQuantityType(.activeEnergyBurned),
        HKQuantityType(.basalEnergyBurned),
    ]

    /// What the live session collects. HealthKit collects a type only if Baros may read it, even when Baros
    /// may save it (#697). Never add workouts for people already asked: the sheet would list saving them
    /// again, turned off, and "Don't Allow" would stop every workout from being saved.
    static let typesToRead: Set<HKObjectType> = [
        HKQuantityType(.heartRate),
        HKQuantityType(.activeEnergyBurned),
        HKQuantityType(.basalEnergyBurned),
    ]
}
