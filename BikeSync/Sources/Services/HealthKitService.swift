import Foundation
import HealthKit
import OSLog

private let logger = Logger(subsystem: "com.bikesync.app", category: "HealthKitService")

public final class HealthKitService: ObservableObject {
    public static let shared = HealthKitService()
    
    @Published public private(set) var isAuthorized: Bool = false
    @Published public private(set) var currentHeartRate: Double?
    
    private let healthStore = HKHealthStore()
    private var activeWorkoutBuilder: HKWorkoutBuilder?
    private var workoutStartDate: Date?
    
    public init() {
        checkAvailabilityAndAuthorize()
    }
    
    public func checkAvailabilityAndAuthorize() {
        guard HKHealthStore.isHealthDataAvailable() else {
            logger.warning("HealthKit is not available on this device.")
            return
        }
        
        let typesToShare: Set<HKSampleType> = [
            HKObjectType.workoutType(),
            HKQuantityType.quantityType(forIdentifier: .distanceCycling)!,
            HKQuantityType.quantityType(forIdentifier: .activeEnergyBurned)!
        ]
        
        let typesToRead: Set<HKObjectType> = [
            HKObjectType.workoutType(),
            HKQuantityType.quantityType(forIdentifier: .distanceCycling)!,
            HKQuantityType.quantityType(forIdentifier: .activeEnergyBurned)!,
            HKQuantityType.quantityType(forIdentifier: .heartRate)!
        ]
        
        healthStore.requestAuthorization(toShare: typesToShare, read: typesToRead) { success, error in
            DispatchQueue.main.async {
                self.isAuthorized = success
                if let error = error {
                    logger.error("HealthKit authorization failed: \(error.localizedDescription)")
                } else {
                    logger.info("HealthKit authorized successfully.")
                }
            }
        }
    }
    
    /// Starts an official Apple Health Outdoor Cycling Workout
    public func startCyclingWorkout() {
        guard isAuthorized else { return }
        let configuration = HKWorkoutConfiguration()
        configuration.activityType = .cycling
        configuration.locationType = .outdoor
        
        workoutStartDate = Date()
        let builder = HKWorkoutBuilder(healthStore: healthStore, configuration: configuration, device: .local())
        self.activeWorkoutBuilder = builder
        
        builder.beginCollection(withStart: workoutStartDate!) { success, error in
            if success {
                logger.info("Cycling workout collection started.")
            } else if let error = error {
                logger.error("Failed to begin workout: \(error.localizedDescription)")
            }
        }
    }
    
    /// Finishes the workout and saves total miles and estimated calories to Apple Health & Fitness
    public func endCyclingWorkout(totalDistanceMiles: Double, estimatedCalories: Double, completion: ((Bool) -> Void)? = nil) {
        guard let builder = activeWorkoutBuilder, let startDate = workoutStartDate else {
            completion?(false)
            return
        }
        
        let endDate = Date()
        var samples: [HKSample] = []
        
        // 1. Cycling Distance sample
        if totalDistanceMiles > 0 {
            let distanceQuantity = HKQuantity(unit: .mile(), doubleValue: totalDistanceMiles)
            let distanceType = HKQuantityType.quantityType(forIdentifier: .distanceCycling)!
            let distanceSample = HKCumulativeQuantitySample(type: distanceType, quantity: distanceQuantity, start: startDate, end: endDate)
            samples.append(distanceSample)
        }
        
        // 2. Active Calories sample
        if estimatedCalories > 0 {
            let energyQuantity = HKQuantity(unit: .kilocalorie(), doubleValue: estimatedCalories)
            let energyType = HKQuantityType.quantityType(forIdentifier: .activeEnergyBurned)!
            let energySample = HKCumulativeQuantitySample(type: energyType, quantity: energyQuantity, start: startDate, end: endDate)
            samples.append(energySample)
        }
        
        builder.add(samples) { success, error in
            builder.endCollection(withEnd: endDate) { success, error in
                builder.finishWorkout { workout, error in
                    DispatchQueue.main.async {
                        self.activeWorkoutBuilder = nil
                        self.workoutStartDate = nil
                        if let error = error {
                            logger.error("Failed to finish workout: \(error.localizedDescription)")
                            completion?(false)
                        } else {
                            logger.info("Cycling workout successfully recorded to Apple Health.")
                            completion?(true)
                        }
                    }
                }
            }
        }
    }
}
