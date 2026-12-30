import AVFoundation
import Foundation
import os.log
import Speech
import UIKit
import UserNotifications
import WebKit

/// 页面 → 壳的统一入口，和 Android 壳同一套 {v:1, method, args} 信封。
/// 这里不做任何业务判断，只把能力递过去；失败一律静默，别把页面带崩。
final class ShellBridge: NSObject, WKScriptMessageHandler, UNUserNotificationCenterDelegate {

    static let version = 1
    private static let logger = OSLog(subsystem: "dev.xisland.companion", category: "Shell")

    private weak var web: WKWebView?
    private let speech = SpeechCapture()
    private var sessionActive = false
    private var pageReady = false
    private var readingNotifications = false
    private var notificationStatus: UNAuthorizationStatus?
    private var pendingNotifyTap: [String: Any]?

    override init() {
        super.init()
        UNUserNotificationCenter.current().delegate = self
    }

    func attach(_ webView: WKWebView) {
        web = webView
    }

    // MARK: - 收信封

    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
        // 首屏模块执行时 frameInfo.request 可能还未提交，使用消息本身的安全来源。
        let origin = message.frameInfo.securityOrigin
        guard let web, message.webView === web, message.frameInfo.isMainFrame,
              origin.protocol == "http", origin.host == "127.0.0.1",
              origin.port > 0, origin.port == Int(LocalWebServer.shared.port),
              let body = message.body as? [String: Any],
              let method = body["method"] as? String else { return }
        let args = body["args"] as? [String: Any] ?? [:]
        DispatchQueue.main.async { self.handle(method, args) }
    }

    private func handle(_ method: String, _ args: [String: Any]) {
        switch method {
        case "ready":
            sendInfo()
        case "enableNotifications":
            enableNotifications()
        case "notify":
            notifyUser(title: args["title"] as? String ?? "XIsland",
                       body: args["body"] as? String ?? "",
                       category: args["category"] as? String ?? "system",
                       requestId: args["requestId"] as? String ?? "",
                       sessionId: args["sessionId"] as? String ?? "")
        case "speak":
            startSpeech(id: args["id"] as? String ?? "")
        case "cancelSpeech":
            speech.cancel()
        case "scan":
            startScan()
        case "vibrate":
            haptic(milliseconds: args["ms"] as? Double ?? 40)
        case "session":
            setSession(mode: args["mode"] as? String ?? "idle")
        case "openExternal":
            openExternal(args["url"] as? String)
        case "log":
            let level = args["level"] as? String ?? "info"
            let tag = args["tag"] as? String ?? "pwa"
            let msg = args["message"] as? String ?? ""
            os_log("js[%{public}@/%{public}@] %{private}@", log: Self.logger, type: .info, level, tag, msg)
        case "setInsets":
            break // iOS 的安全区由 UIKit 让位，页面不需要再算
        case "setTheme":
            applyTheme(dark: args["dark"] as? Bool ?? false, bg: args["bg"] as? String ?? "")
        default:
            break
        }
    }

    // MARK: - 能力

    func navigationFinished() {
        if !pageReady { sendInfo() }
    }

    private func sendInfo() {
        // 通知服务在冷启动时可能数十秒后才返回。先握手，权限按实际回调更新。
        if !pageReady { publishCapabilities() }
        guard !readingNotifications else { return }
        readingNotifications = true
        UNUserNotificationCenter.current().getNotificationSettings { [weak self] settings in
            DispatchQueue.main.async {
                guard let self else { return }
                self.readingNotifications = false
                self.notificationStatus = settings.authorizationStatus
                self.publishCapabilities()
            }
        }
    }

    private func publishCapabilities() {
        let action: String
        switch notificationStatus {
        case .authorized, .provisional, .ephemeral: action = ""
        case .notDetermined: action = "request"
        case .none: action = "pending"
        default: action = "settings"
        }
        let payload: [String: Any] = [
            "platform": "ios", "version": Self.version,
            "model": UIDevice.current.model,
            "osVersion": "\(UIDevice.current.systemName) \(UIDevice.current.systemVersion)",
            "supportsNotify": action.isEmpty,
            "notificationAction": action,
            "supportsSpeak": SFSpeechProxy.isSupported,
            "supportsVibrate": true, "supportsScan": hasCamera(),
            "supportsKeepAlive": false
        ]
        callJS("ready", payload) { [weak self] in
            guard let self else { return }
            self.pageReady = true
            self.reportSafeArea()
            if let pending = self.pendingNotifyTap {
                self.pendingNotifyTap = nil
                self.callJS("notifyTap", pending)
            }
        }
    }

    /// SwiftUI 默认已将 WKWebView 放在安全区内（App.swift 仅忽略 .keyboard）；
    /// 这里下发 0 补偿避免双倍留白，同时带上 raw* 供壳自检面板查看真实安全区。
    func reportSafeArea() {
        guard pageReady, let safe = web?.window?.safeAreaInsets else { return }
        let payload: [String: Any] = [
            "top": 0,
            "right": 0,
            "bottom": 0,
            "left": 0,
            "rawTop": Int(safe.top.rounded()),
            "rawRight": Int(safe.right.rounded()),
            "rawBottom": Int(safe.bottom.rounded()),
            "rawLeft": Int(safe.left.rounded()),
            "appliedByNative": true,
        ]
        callJS("insets", payload)
    }

    // 配对和握手不弹系统提示。拒绝后只有用户再次点按才前往本应用的通知设置。
    private func enableNotifications() {
        let center = UNUserNotificationCenter.current()
        center.getNotificationSettings { [weak self] settings in
            DispatchQueue.main.async {
                guard let self, self.web?.window?.windowScene?.activationState == .foregroundActive else { return }
                switch settings.authorizationStatus {
                case .notDetermined:
                    center.requestAuthorization(options: [.alert, .sound, .badge]) { [weak self] _, _ in
                        DispatchQueue.main.async { self?.sendInfo() }
                    }
                case .denied:
                    if let url = URL(string: UIApplication.openNotificationSettingsURLString) {
                        UIApplication.shared.open(url)
                    }
                default:
                    self.sendInfo()
                }
            }
        }
    }

    private func notifyUser(title: String, body: String, category: String, requestId: String, sessionId: String) {
        guard UIApplication.shared.applicationState != .active else { return }
        let center = UNUserNotificationCenter.current()
        center.getNotificationSettings { [weak self] settings in
            let deliver = {
                let content = UNMutableNotificationContent()
                content.title = title
                content.body = body
                content.sound = .default
                content.userInfo = [
                    "category": category,
                    "title": title,
                    "body": body,
                    "requestId": requestId,
                    "sessionId": sessionId,
                ]
                let id = requestId.isEmpty
                    ? "xisland-\(category)-\(Int(Date().timeIntervalSince1970 * 1000))"
                    : "xisland-\(category)-\(requestId)"
                let request = UNNotificationRequest(identifier: id, content: content, trigger: nil)
                center.add(request)
                DispatchQueue.main.async {
                    self?.haptic(milliseconds: category == "approval" ? 70 : 35)
                }
            }
            switch settings.authorizationStatus {
            case .authorized, .provisional, .ephemeral:
                deliver()
            case .notDetermined:
                os_log("notify skipped (notDetermined): %{public}@ %{private}@", log: Self.logger, type: .info, category, requestId)
            default:
                os_log("notify skipped (denied): %{public}@ %{private}@", log: Self.logger, type: .info, category, requestId)
            }
        }
    }

    // MARK: - 通知点击回跳

    func userNotificationCenter(_ center: UNUserNotificationCenter,
                                didReceive response: UNNotificationResponse,
                                withCompletionHandler completionHandler: @escaping () -> Void) {
        let info = response.notification.request.content.userInfo
        let payload: [String: Any] = [
            "category": info["category"] as? String ?? "system",
            "title": info["title"] as? String ?? response.notification.request.content.title,
            "body": info["body"] as? String ?? response.notification.request.content.body,
            "requestId": info["requestId"] as? String ?? "",
            "sessionId": info["sessionId"] as? String ?? "",
        ]
        DispatchQueue.main.async {
            if self.pageReady {
                self.callJS("notifyTap", payload)
            } else {
                self.pendingNotifyTap = payload
            }
        }
        completionHandler()
    }

    private func startSpeech(id: String) {
        speech.start { [weak self] text in
            self?.callJS("speechResult", ["id": id, "ok": true, "text": text])
        } onError: { [weak self] message in
            self?.callJS("speechResult", ["id": id, "ok": false, "text": "", "error": message])
        }
    }

    /// 应用内扫码：先要相机权限，再整屏推一个 AVFoundation 扫码页。
    private func startScan() {
        guard hasCamera() else {
            callJS("scanResult", ["text": "", "error": "这台设备没有可用的相机"])
            return
        }
        AVCaptureDevice.requestAccess(for: .video) { [weak self] granted in
            DispatchQueue.main.async {
                guard let bridge = self else { return }
                guard granted else {
                    bridge.callJS("scanResult", ["text": "", "error": "没有相机权限，去系统设置里打开"])
                    return
                }
                guard let presenter = bridge.web?.window?.rootViewController else {
                    bridge.callJS("scanResult", ["text": "", "error": "当前界面无法打开扫码"])
                    return
                }
                let scanner = QRScannerController()
                scanner.modalPresentationStyle = .fullScreen
                scanner.onCode = { [weak bridge] code in
                    presenter.dismiss(animated: true) {
                        bridge?.callJS("scanResult", ["text": code])
                    }
                }
                scanner.onCancel = { [weak bridge] in
                    presenter.dismiss(animated: true) {
                        bridge?.callJS("scanResult", ["text": ""])
                    }
                }
                presenter.present(scanner, animated: true)
            }
        }
    }

    private func hasCamera() -> Bool {
        AVCaptureDevice.default(for: .video) != nil
    }

    private func haptic(milliseconds: Double) {
        let style: UIImpactFeedbackGenerator.FeedbackStyle = milliseconds >= 60 ? .medium : .light
        let generator = UIImpactFeedbackGenerator(style: style)
        generator.prepare()
        generator.impactOccurred()
    }

    private func applyTheme(dark: Bool, bg: String) {
        guard let color = Self.parseHexColor(bg) else { return }
        if let web {
            web.backgroundColor = color
            web.scrollView.backgroundColor = color
            web.window?.backgroundColor = color
        }
    }

    private static func parseHexColor(_ hex: String) -> UIColor? {
        guard hex.hasPrefix("#"), hex.count == 7,
              let value = UInt32(hex.dropFirst(), radix: 16) else { return nil }
        let r = CGFloat((value >> 16) & 0xFF) / 255
        let g = CGFloat((value >> 8) & 0xFF) / 255
        let b = CGFloat(value & 0xFF) / 255
        return UIColor(red: r, green: g, blue: b, alpha: 1)
    }

    /// iOS 没有「前台服务」：只能保持屏幕常亮 + 让页面继续跑。
    /// 锁屏后 WebSocket 会被系统挂起，这一条写进 README 的未覆盖项。
    private func setSession(mode: String) {
        let active = (mode == "live" || mode == "degraded" || mode == "connecting")
        sessionActive = active
        UIApplication.shared.isIdleTimerDisabled = active
        if !active { speech.cancel() }
    }

    private func openExternal(_ raw: String?) {
        guard let raw, let url = URL(string: raw),
              let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              url.host != "127.0.0.1" else { return }
        UIApplication.shared.open(url)
    }

    // MARK: - 回投 JS

    private func callJS(_ function: String, _ payload: [String: Any], delivered: (() -> Void)? = nil) {
        guard let web, let url = web.url, LocalWebServer.shared.owns(url) else { return }
        // 直接传参，不拼接用户文本。收到页面确认后才交付冷启动通知。
        web.callAsyncJavaScript("""
            const api = window.XIslandShellNative;
            if (!api || typeof api[method] !== 'function') return false;
            api[method](payload);
            return true;
            """, arguments: ["method": function, "payload": payload], in: nil, in: .page) { result in
            if case .success(let value) = result, value as? Bool == true { delivered?() }
        }
    }
}

/// 把 Speech 框架的存在性检查单独拎出来，方便壳在模拟器里如实报能力。
enum SFSpeechProxy {
    static var isSupported: Bool { SFSpeechRecognizer(locale: Locale(identifier: "zh-CN")) != nil }
}
