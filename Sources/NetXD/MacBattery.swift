import Foundation
import IOKit.ps
import notify

struct MacBattery: Equatable {
    let percent: Int
    let charging: Bool

    var description: String {
        "Mac 电量：\(percent)%" + (charging ? "（充电中）" : "")
    }

    static func read() -> MacBattery? {
        guard let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let sources = IOPSCopyPowerSourcesList(info)?.takeRetainedValue() as? [CFTypeRef]
        else { return nil }

        // 不把外接 UPS 或配件电池当作 Mac 的内置电池。
        for source in sources {
            guard let values = IOPSGetPowerSourceDescription(info, source)?.takeUnretainedValue()
                    as? [String: Any],
                  values[kIOPSTypeKey] as? String == kIOPSInternalBatteryType,
                  values[kIOPSIsPresentKey] as? Bool != false,
                  let charge = values[kIOPSCurrentCapacityKey] as? Double, charge >= 0,
                  let capacity = values[kIOPSMaxCapacityKey] as? Double, capacity > 0
            else { continue }

            return MacBattery(
                percent: Int((min(charge / capacity, 1) * 100).rounded()),
                charging: values[kIOPSIsChargingKey] as? Bool == true
            )
        }
        return nil
    }
}

final class MacBatteryObserver {
    private var token: Int32 = 0

    init?(onChange: @escaping () -> Void) {
        let result = notify_register_dispatch(kIOPSNotifyAnyPowerSource, &token, .main) { _ in
            onChange()
        }
        guard result == NOTIFY_STATUS_OK else { return nil }
    }

    deinit { notify_cancel(token) }
}
