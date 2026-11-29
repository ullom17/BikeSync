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
        
        var typesToShare: Set<HKSampleType> = [HKObjectType.workoutType()]
        if let cyclingDist = HKQuantityType.quantityType(forIdentifier: .distanceCycling) {
            typesToShare.insert(cyclingDist)
        }
        if let energy = HKQuantityType.quantityType(forIdentifier: .activeEnergyBurned) {
            typesToShare.insert(energy)
        }
        
        var typesToRead: Set<HKObjectType> = [HKObjectType.workoutType()]
        if let cyclingDist = HKQuantityType.quantityType(forIdentifier: .distanceCycling) {
            typesToRead.insert(cyclingDist)
        }
        if let energy = HKQuantityType.quantityType(forIdentifier: .activeEnergyBurned) {
            typesToRead.insert(energy)
        }
        if let hr = HKQuantityType.quantityType(forIdentifier: .heartRate) {
            typesToRead.insert(hr)
        }
        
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
    
    public func endCyclingWorkout(totalDistanceMiles: Double, estimatedCalories: Double, completion: ((Bool) -> Void)? = nil) {
        guard let builder = activeWorkoutBuilder, let startDate = workoutStartDate else {
            completion?(false)
            return
        }
        
        let endDate = Date()
        var samples: [HKSample] = []
        
        if totalDistanceMiles > 0, let distanceType = HKQuantityType.quantityType(forIdentifier: .distanceCycling) {
            let distanceQuantity = HKQuantity(unit: .mile(), doubleValue: totalDistanceMiles)
            let distanceSample = HKCumulativeQuantitySample(type: distanceType, quantity: distanceQuantity, start: startDate, end: endDate)
            samples.append(distanceSample)
        }
        
        if estimatedCalories > 0, let energyType = HKQuantityType.quantityType(forIdentifier: .activeEnergyBurned) {
            let energyQuantity = HKQuantity(unit: .kilocalorie(), doubleValue: estimatedCalories)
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
                            logger.info("Cycling workout recorded to Apple Health.")
                            completion?(true)
                        }
                    }
                }
            }
        }
    }
}
