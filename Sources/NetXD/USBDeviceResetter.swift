import Foundation
import USBResetSupport

final class USBDeviceResetter {
    private let queue = DispatchQueue(
        label: "dev.zeyaosiyu.NetXD.usb-reset",
        qos: .utility
    )

    func reenumerateDJIModule(completion: @escaping (Int32) -> Void) {
        queue.async {
            let status = USBReenumerateDevice(0x2ca3, 0x4006)
            DispatchQueue.main.async {
                completion(status)
            }
        }
    }
}
