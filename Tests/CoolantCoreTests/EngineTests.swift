import CoolantCore
import Foundation
import Testing

struct RampTests {
    @Test func linearTargetClampsAndInterpolates() {
        #expect(FanRamp.linearTarget(temperature: 40, start: 50, max: 80, minimum: 1000, maximum: 4000) == 1000)
        #expect(FanRamp.linearTarget(temperature: 65, start: 50, max: 80, minimum: 1000, maximum: 4000) == 2500)
        #expect(FanRamp.linearTarget(temperature: 95, start: 50, max: 80, minimum: 1000, maximum: 4000) == 4000)
    }

    @Test func degenerateRangeIsAStep() {
        #expect(FanRamp.linearTarget(temperature: 60, start: 60, max: 60, minimum: 1000, maximum: 4000) == 4000)
        #expect(FanRamp.linearTarget(temperature: 59, start: 60, max: 60, minimum: 1000, maximum: 4000) == 1000)
    }

    @Test func riseIsSlewLimited() {
        var ramp = FanRamp()
        _ = ramp.next(temperature: 50, start: 50, max: 80, minimum: 1000, maximum: 4000, seconds: 2)
        let rpm = ramp.next(temperature: 80, start: 50, max: 80, minimum: 1000, maximum: 4000, seconds: 2)
        #expect(rpm == 2000)
    }

    @Test func smallDropDoesNotLowerTheFan() {
        var ramp = FanRamp()
        let first = ramp.next(temperature: 65, start: 50, max: 80, minimum: 1000, maximum: 4000, seconds: 2)
        let second = ramp.next(temperature: 64, start: 50, max: 80, minimum: 1000, maximum: 4000, seconds: 2)
        #expect(first == second)
    }

    @Test func realDropFallsSlowly() {
        var ramp = FanRamp()
        let first = ramp.next(temperature: 80, start: 50, max: 80, minimum: 1000, maximum: 4000, seconds: 2)
        let second = ramp.next(temperature: 50, start: 50, max: 80, minimum: 1000, maximum: 4000, seconds: 2)
        #expect(first - second == 300)
    }
}

struct RuleTests {
    let t0 = Date(timeIntervalSince1970: 1000)
    func rule(hold: Double = 10) -> Rule {
        Rule(name: "t", sensorID: "s", threshold: 90, hysteresis: 10, holdSeconds: hold, presetID: "p")
    }

    @Test func mustHoldBeforeTriggering() {
        var engine = RuleEngine(); let r = rule()
        #expect(engine.evaluate(rules: [r], temperatures: ["s": 95], now: t0).isEmpty)
        #expect(engine.evaluate(rules: [r], temperatures: ["s": 95], now: t0 + 9).isEmpty)
        #expect(engine.evaluate(rules: [r], temperatures: ["s": 95], now: t0 + 10).first?.kind == .triggered)
        #expect(engine.isActive(r.id))
    }

    @Test func spikeResetsTheHold() {
        var engine = RuleEngine(); let r = rule()
        _ = engine.evaluate(rules: [r], temperatures: ["s": 95], now: t0)
        _ = engine.evaluate(rules: [r], temperatures: ["s": 70], now: t0 + 5)
        #expect(engine.evaluate(rules: [r], temperatures: ["s": 95], now: t0 + 11).isEmpty)
    }

    @Test func clearsOnlyPastHysteresis() {
        var engine = RuleEngine(); let r = rule(hold: 0)
        _ = engine.evaluate(rules: [r], temperatures: ["s": 95], now: t0)
        #expect(engine.evaluate(rules: [r], temperatures: ["s": 85], now: t0 + 1).isEmpty)
        #expect(engine.evaluate(rules: [r], temperatures: ["s": 80], now: t0 + 2).first?.kind == .cleared)
        #expect(!engine.isActive(r.id))
    }

    @Test func belowRuleTriggersOnFall() {
        var engine = RuleEngine()
        let r = Rule(name: "t", sensorID: "s", whenAbove: false, threshold: 30, hysteresis: 2, holdSeconds: 0, presetID: nil)
        #expect(engine.evaluate(rules: [r], temperatures: ["s": 29], now: t0).first?.kind == .triggered)
        #expect(engine.evaluate(rules: [r], temperatures: ["s": 31], now: t0 + 1).isEmpty)
        #expect(engine.evaluate(rules: [r], temperatures: ["s": 32], now: t0 + 2).first?.kind == .cleared)
    }

    @Test func missingSensorKeepsState() {
        var engine = RuleEngine(); let r = rule(hold: 0)
        _ = engine.evaluate(rules: [r], temperatures: ["s": 95], now: t0)
        #expect(engine.evaluate(rules: [r], temperatures: [:], now: t0 + 1).isEmpty)
        #expect(engine.isActive(r.id))
    }

    @Test func listOrderIsPriorityAndNotifyOnlyNeverWins() {
        var engine = RuleEngine()
        var a = rule(hold: 0); a.presetID = nil
        let b = rule(hold: 0), c = rule(hold: 0)
        let rules = [a, b, c]
        _ = engine.evaluate(rules: rules, temperatures: ["s": 95], now: t0)
        #expect(engine.winner(in: rules)?.id == b.id)
    }
}

struct FailsafeTests {
    @Test func singleSpikeDoesNotEngage() {
        var f = Failsafe()
        let changes = [106.0, 90, 106].map { f.update(hottest: $0, limit: 105) }
        #expect(changes == [false, false, false])
        #expect(!f.engaged)
    }

    @Test func engagesWhenSustainedAndReleasesWithMargin() {
        var f = Failsafe()
        let rising = [105.0, 105, 105].map { f.update(hottest: $0, limit: 105) }
        #expect(rising == [false, false, true])
        #expect(f.engaged)
        let held = f.update(hottest: 100, limit: 105)
        #expect(!held)
        #expect(f.engaged)
        let released = f.update(hottest: 97, limit: 105)
        #expect(released)
        #expect(!f.engaged)
    }

    @Test func blindOnlyAfterConsecutiveMissingReadings() {
        var f = Failsafe()
        let samples: [Double?] = [nil, nil, 60, nil, nil, nil]
        let blind = samples.map { sample -> Bool in
            _ = f.update(hottest: sample, limit: 105)
            return f.blind
        }
        #expect(blind == [false, false, false, false, false, true])
    }

    @Test func readingEndsBlind() {
        var f = Failsafe()
        for _ in 0..<Failsafe.requiredSamples { _ = f.update(hottest: nil, limit: 105) }
        #expect(f.blind)
        _ = f.update(hottest: 60, limit: 105)
        #expect(!f.blind)
    }
}

struct ConfigTests {
    @Test func newInstallLeavesFansToMacOS() {
        let c = Config.starter(fanCount: 2)
        #expect(c.activePresetID == Preset.automaticID)
        #expect(c.rules.allSatisfy { !$0.enabled })
    }

    @Test func roundTripsEveryControlKind() throws {
        var c = Config.starter(fanCount: 2)
        c.customControls = [0: .constant(rpm: 2000), 1: .full]
        let back = try JSONDecoder().decode(Config.self, from: JSONEncoder().encode(c))
        #expect(back == c)
    }
}

struct AutopilotTests {
    func inputs(cpu: Double = 40, gpu: Double = 40, battery: Double = 30, ssd: Double = 30,
                ambient: Double? = 31, pressure: Int = 0) -> AutopilotInputs {
        AutopilotInputs(cpu: cpu, gpu: gpu, battery: battery, ssd: ssd, ambient: ambient, thermalPressure: pressure)
    }

    @Test func coolMachineKeepsFansAtMinimum() {
        var a = Autopilot()
        #expect(a.update(inputs(), seconds: 2).fraction == 0)
    }

    @Test func hotCPUReachesFullSpeedWithinSeconds() {
        var a = Autopilot()
        var out = a.update(inputs(cpu: 90), seconds: 2)
        for _ in 0..<8 { out = a.update(inputs(cpu: 90), seconds: 2) }
        #expect(out.fraction == 1)
        #expect(out.reason == "CPU")
    }

    @Test func hottestComponentDecides() {
        var a = Autopilot()
        var out = a.update(inputs(cpu: 60, battery: 39), seconds: 2)
        for _ in 0..<12 { out = a.update(inputs(cpu: 60, battery: 39), seconds: 2) }
        #expect(out.reason == "Battery")
    }

    @Test func hotRoomRelaxesTheBatteryTarget() {
        #expect(Autopilot.batteryZone(ambient: 25).soft == 32)
        #expect(Autopilot.batteryZone(ambient: 33).soft == 35)
        #expect(Autopilot.batteryZone(ambient: 45).soft == 38)
        #expect(Autopilot.batteryZone(ambient: nil).soft == 32)
    }

    @Test func fansFallSlowerThanTheyRise() {
        var a = Autopilot()
        var out = a.update(inputs(cpu: 90), seconds: 2)
        for _ in 0..<8 { out = a.update(inputs(cpu: 90), seconds: 2) }
        let after = a.update(inputs(cpu: 40), seconds: 2)
        #expect(after.fraction >= out.fraction - 0.04 - 1e-9)
    }

    @Test func fullSpeedBySixtyEightDegreesWithinFiveSeconds() {
        var a = Autopilot()
        var out = a.update(inputs(cpu: 68), seconds: 2)
        for _ in 0..<2 { out = a.update(inputs(cpu: 68), seconds: 2) }
        #expect(abs(out.fraction - 1) < 1e-9)
    }

    /// CPU medians recorded on an M3 Pro: about 45 C idle, above 48 C in 1 sample of 30 and up to
    /// 54 C while the hottest core spikes to 74 C, and 51 C with one thread busy for minutes.
    @Test func idleSpikesAndOneBusyThreadKeepFansAtMinimum() {
        var a = Autopilot()
        var peak = 0.0
        for i in 1..<300 { peak = max(peak, a.update(inputs(cpu: i % 30 == 0 ? 54 : 45), seconds: 2).fraction) }
        for _ in 0..<300 { peak = max(peak, a.update(inputs(cpu: 51), seconds: 2).fraction) }
        #expect(peak == 0)
    }

    /// The median passed 68 C eleven seconds into an all-core load and settled near 76 C.
    @Test func allCoreLoadAfterIdleReachesFullSpeedWithinSixSeconds() {
        var a = Autopilot()
        for _ in 0..<30 { _ = a.update(inputs(cpu: 45), seconds: 2) }
        var out = a.update(inputs(cpu: 76), seconds: 2)
        for _ in 0..<2 { out = a.update(inputs(cpu: 76), seconds: 2) }
        #expect(out.fraction == 1)
    }

    @Test func returnsToMinimumButNeverStops() {
        var a = Autopilot()
        for _ in 0..<5 { _ = a.update(inputs(cpu: 85), seconds: 2) }
        var out = a.update(inputs(), seconds: 2)
        for _ in 0..<400 { out = a.update(inputs(), seconds: 2) }
        #expect(out.fraction == 0)
    }

    @Test func thermalPressureSetsAFloor() {
        var a = Autopilot()
        var out = a.update(inputs(pressure: 2), seconds: 2)
        for _ in 0..<8 { out = a.update(inputs(pressure: 2), seconds: 2) }
        #expect(abs(out.fraction - 0.85) < 0.001)
        #expect(out.reason == "thermal pressure")
    }

    @Test func noSensorsAtAllDoesNotCrash() {
        var a = Autopilot()
        let out = a.update(AutopilotInputs(cpu: nil, gpu: nil, battery: nil, ssd: nil, ambient: nil, thermalPressure: 0), seconds: 2)
        #expect(out.demand == 1)
        #expect(out.reason == "no sensors")
    }
}
