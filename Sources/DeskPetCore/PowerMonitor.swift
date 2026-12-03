import Foundation
import IOKit.ps

struct PowerSnapshot: Equatable, Sendable {
    let onAC: Bool
    let percent: Int?
    let isCharging: Bool

    static func current() -> PowerSnapshot? {
        guard let snapshot = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let source = IOPSGetProvidingPowerSourceType(snapshot)?.takeUnretainedValue() as String?,
              let devices = IOPSCopyPowerSourcesList(snapshot)?.takeRetainedValue() as? [CFTypeRef] else { return nil }
        let onAC = source == kIOPMACPowerKey
        for device in devices {
            guard let info = IOPSGetPowerSourceDescription(snapshot, device)?.takeUnretainedValue() as? JSONObject,
                  info[kIOPSTypeKey] as? String == kIOPSInternalBatteryType else { continue }
            var pct: Int?
            if let value = info[kIOPSCurrentCapacityKey] as? Int, let maxCap = info[kIOPSMaxCapacityKey] as? Int, maxCap > 0 {
                pct = 100 * value / maxCap
            }
            let charging = info[kIOPSIsChargingKey] as? Bool ?? false
            return PowerSnapshot(onAC: onAC, percent: pct, isCharging: charging)
        }
        return PowerSnapshot(onAC: onAC, percent: nil, isCharging: false)
    }
}

enum PowerEvent: Equatable, Sendable {
    case lowBattery(Int)
    case pluggedIn
}

@MainActor
final class PowerMonitor {
    var onEvent: ((PowerEvent) -> Void)?
    private var lastSnapshot: PowerSnapshot?
    private var lowAlerted = false
    private var runLoopSource: CFRunLoopSource?

    nonisolated static func evaluate(previous: PowerSnapshot?, current: PowerSnapshot, lowAlerted: inout Bool) -> PowerEvent? {
        if current.onAC {
            lowAlerted = false
            if let previous, !previous.onAC {
                return .pluggedIn
            }
            return nil
        }
        if let pct = current.percent {
            if pct <= 20 && !current.isCharging && !lowAlerted {
                lowAlerted = true
                return .lowBattery(pct)
            }
            if pct >= 28 {
                lowAlerted = false
            }
        }
        return nil
    }

    func start() {
        lastSnapshot = PowerSnapshot.current()
        if let pct = lastSnapshot?.percent, lastSnapshot?.onAC == false, pct <= 20 {
            lowAlerted = true
        }
        let context = Unmanaged.passUnretained(self).toOpaque()
        if let source = IOPSNotificationCreateRunLoopSource({ ctx in
            guard let ctx else { return }
            let monitor = Unmanaged<PowerMonitor>.fromOpaque(ctx).takeUnretainedValue()
            Task { @MainActor in
                monitor.poll()
            }
        }, context)?.takeRetainedValue() {
            runLoopSource = source
            CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        }
    }

    func stop() {
        if let runLoopSource {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), runLoopSource, .commonModes)
            self.runLoopSource = nil
        }
    }

    func poll() {
        guard let current = PowerSnapshot.current() else { return }
        let event = Self.evaluate(previous: lastSnapshot, current: current, lowAlerted: &lowAlerted)
        lastSnapshot = current
        if let event { onEvent?(event) }
    }
}
