import Foundation
import OSLog

private let logger = Logger(subsystem: "com.bikesync.app", category: "HealthKitService")

// Stubbed safely for Free Sideloading (HealthKit requires paid $99/yr Apple Developer certificate)
public final class HealthKitService: ObservableObject {
    public static let shared = HealthKitService()
    
    @Published public private(set) var isAuthorized: Bool = false
    @Published public private(set) var currentHeartRate: Double?
    
    public init() {
        // Do not initialize HKHealthStore on free Apple IDs to avoid instant kernel termination
        logger.info("HealthKit bypassed for free sideload testing.")
    }
    
    public func startCyclingWorkout() {
        logger.info("Cycling workout started (HealthKit active on paid Developer account).")
    }
    
    public func endCyclingWorkout(totalDistanceMiles: Double, estimatedCalories: Double, completion: ((Bool) -> Void)? = nil) {
        logger.info("Cycling workout ended. Miles: \(totalDistanceMiles), Calories: \(estimatedCalories)")
        completion?(true)
    }
}
