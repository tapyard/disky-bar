import Foundation
import IOKit.ps

public protocol PowerSource: Sendable {
    /// True on the power adapter; also on a Mac without a battery.
    var isOnACPower: Bool { get }
}

public struct SystemPowerSource: PowerSource {
    public init() {}

    public var isOnACPower: Bool {
        guard let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let type = IOPSGetProvidingPowerSourceType(info)?.takeUnretainedValue() as String?
        else { return true }
        return type != kIOPSBatteryPowerValue
    }
}
