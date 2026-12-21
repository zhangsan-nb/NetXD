import AppKit
import Foundation
import UserNotifications

final class SMSNotificationManager: NSObject, UNUserNotificationCenterDelegate {
    static let otpCategoryID = "NETXD_SMS_OTP"
    static let copyOTPActionID = "COPY_OTP"

    var onCopiedOTPFromNotification: ((String, String) -> Void)?
    var onOpenSMSFromNotification: (() -> Void)?

    private let isBundleSupported: Bool
    private var hasConfigured = false

    override init() {
        let url = Bundle.main.bundleURL
        let hasID = (Bundle.main.bundleIdentifier?.isEmpty == false)
        self.isBundleSupported = (url.pathExtension == "app") && hasID
        super.init()
    }

    func configureIfAvailable() {
        guard isBundleSupported, !hasConfigured else { return }
        hasConfigured = true

        let center = UNUserNotificationCenter.current()
        center.delegate = self

        let copyAction = UNNotificationAction(
            identifier: Self.copyOTPActionID,
            title: "复制验证码",
            options: []
        )
        let otpCategory = UNNotificationCategory(
            identifier: Self.otpCategoryID,
            actions: [copyAction],
            intentIdentifiers: [],
            options: []
        )
        center.setNotificationCategories([otpCategory])
    }

    func requestAuthorizationIfNeeded(completion: ((Bool) -> Void)? = nil) {
        guard isBundleSupported else {
            completion?(false)
            return
        }
        configureIfAvailable()
        let center = UNUserNotificationCenter.current()
        center.getNotificationSettings { settings in
            switch settings.authorizationStatus {
            case .authorized, .provisional:
                DispatchQueue.main.async { completion?(true) }
            case .notDetermined:
                center.requestAuthorization(options: [.alert, .sound, .badge]) { granted, _ in
                    DispatchQueue.main.async { completion?(granted) }
                }
            default:
                DispatchQueue.main.async { completion?(false) }
            }
        }
    }

    func postIncomingSMS(_ message: SMSMessage, privacyMode: Bool) {
        guard isBundleSupported else { return }
        configureIfAvailable()

        let center = UNUserNotificationCenter.current()
        center.getNotificationSettings { settings in
            guard settings.authorizationStatus == .authorized || settings.authorizationStatus == .provisional else {
                return
            }

            let content = UNMutableNotificationContent()
            content.sound = .default

            if privacyMode {
                content.title = "NetXD 新短信"
                content.body = "收到一条新短信（演示隐私模式已隐藏内容）"
            } else {
                if let code = message.code, !code.isEmpty {
                    content.title = "\(message.sender) · 验证码 \(code)"
                    content.categoryIdentifier = Self.otpCategoryID
                    content.userInfo = [
                        "otp": code,
                        "messageID": message.id
                    ]
                } else {
                    content.title = message.sender
                }
                content.body = message.content
            }

            let request = UNNotificationRequest(
                identifier: "netxd-sms-\(message.id)",
                content: content,
                trigger: nil
            )
            center.add(request, withCompletionHandler: nil)
        }
    }

    // MARK: - UNUserNotificationCenterDelegate

    func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification,
        withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
    ) {
        completionHandler([.banner, .sound])
    }

    func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse,
        withCompletionHandler completionHandler: @escaping () -> Void
    ) {
        let userInfo = response.notification.request.content.userInfo
        if response.actionIdentifier == Self.copyOTPActionID,
           let otp = userInfo["otp"] as? String, !otp.isEmpty {
            let msgID = (userInfo["messageID"] as? String) ?? ""
            DispatchQueue.main.async { [weak self] in
                let pasteboard = NSPasteboard.general
                pasteboard.clearContents()
                pasteboard.setString(otp, forType: .string)
                self?.onCopiedOTPFromNotification?(otp, msgID)
            }
        } else if response.actionIdentifier == UNNotificationDefaultActionIdentifier {
            DispatchQueue.main.async { [weak self] in
                self?.onOpenSMSFromNotification?()
            }
        }
        completionHandler()
    }
}
