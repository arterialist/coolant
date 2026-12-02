import Foundation

public struct AutopilotInputs: Equatable {
    /// `cpu` is the median of the core sensors. The hottest core reads 73 C with one busy thread
    /// and 70 C with twelve light ones, so it says nothing about how much heat there is to move.
    public var cpu, gpu, battery, ssd, ambient: Double?
    /// `ProcessInfo.ThermalState` raw value: 0 nominal, 1 fair, 2 serious, 3 critical.
    public var thermalPressure: Int

    public init(cpu: Double?, gpu: Double?, battery: Double?, ssd: Double?, ambient: Double?, thermalPressure: Int) {
        self.cpu = cpu
        self.gpu = gpu
        self.battery = battery
        self.ssd = ssd
        self.ambient = ambient
        self.thermalPressure = thermalPressure
    }
}

/// Chooses one fan speed from whichever component needs cooling most. README explains the limits.
public struct Autopilot {
    public struct Zone: Equatable {
        public let name: String
        public let soft: Double
        public let hard: Double
    }

    public struct Output: Equatable {
        /// Share of the fan's range above its minimum speed. The fans never stop under Autopilot.
        public var fraction: Double
        public var reason: String
        public var demand: Double

        public init(fraction: Double, reason: String, demand: Double) {
            self.fraction = fraction
            self.reason = reason
            self.demand = demand
        }
    }

    /// Median on an M3 Pro: 45 C idle, 51 C with one busy thread, 76 C with every core loaded.
    static let cpuZone = Zone(name: "CPU", soft: 52, hard: 68)
    static let gpuZone = Zone(name: "GPU", soft: 55, hard: 75)
    static let ssdZone = Zone(name: "SSD", soft: 50, hard: 70)
    static let pressureFloor: [Double] = [0, 0.4, 0.85, 1]

    static let attackSeconds = 4.0
    static let releaseSeconds = 45.0
    static let risePerSecond = 0.20
    static let fallPerSecond = 0.02

    /// A fan cannot push the pack below room air, so the target follows a hot room up to a limit.
    public static func batteryZone(ambient: Double?) -> Zone {
        let soft = min(max(32, (ambient ?? 0) + 2), 38)
        return Zone(name: "Battery", soft: soft, hard: soft + 5)
    }

    private var filtered: [String: Double] = [:]
    private var fraction = 0.0

    public init() {}

    public mutating func reset() {
        self = Autopilot()
    }

    private mutating func filter(_ name: String, _ value: Double, seconds: Double) -> Double {
        guard let last = filtered[name] else {
            filtered[name] = value
            return value
        }
        let tau = value > last ? Self.attackSeconds : Self.releaseSeconds
        let next = last + (value - last) * (1 - exp(-seconds / tau))
        filtered[name] = next
        return next
    }

    public mutating func update(_ inputs: AutopilotInputs, seconds: Double) -> Output {
        let readings: [(Zone, Double?)] = [
            (Self.cpuZone, inputs.cpu), (Self.gpuZone, inputs.gpu),
            (Self.batteryZone(ambient: inputs.ambient), inputs.battery), (Self.ssdZone, inputs.ssd),
        ]
        var demand = 0.0
        var reason = ""
        for (zone, value) in readings {
            guard let value else { continue }
            let smooth = filter(zone.name, value, seconds: seconds)
            let zoneDemand = min(max((smooth - zone.soft) / (zone.hard - zone.soft), 0), 1)
            if zoneDemand > demand {
                demand = zoneDemand
                reason = zone.name
            }
        }
        // With no readings at all the heat is unknown, so assume the worst.
        if !readings.contains(where: { $0.1 != nil }) {
            demand = 1
            reason = "no sensors"
        }
        let floor = Self.pressureFloor[min(max(inputs.thermalPressure, 0), 3)]
        if floor > demand {
            demand = floor
            reason = "thermal pressure"
        }

        let step = demand > fraction
            ? min(demand - fraction, Self.risePerSecond * seconds)
            : max(demand - fraction, -Self.fallPerSecond * seconds)
        fraction += step
        return Output(fraction: fraction, reason: reason, demand: demand)
    }
}
