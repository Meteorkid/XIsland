import SwiftUI
import WebKit

/// 整屏 WKWebView：页面、资产、协议全与 Android 壳一致，
/// 差别只在原生能力由谁提供（见 ShellBridge）。
struct WebShellView: UIViewRepresentable {

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> WKWebView {
        let controller = WKUserContentController()
        controller.add(WeakScriptMessageHandler(context.coordinator.bridge), name: "xislandNative")

        let configuration = WKWebViewConfiguration()
        configuration.userContentController = controller
        configuration.allowsInlineMediaPlayback = true
        configuration.mediaTypesRequiringUserActionForPlayback = []
        configuration.defaultWebpagePreferences.allowsContentJavaScript = true

        let webView = CompanionWebView(frame: .zero, configuration: configuration)
        webView.bridge = context.coordinator.bridge
        webView.navigationDelegate = context.coordinator
        webView.allowsBackForwardNavigationGestures = false
        webView.scrollView.contentInsetAdjustmentBehavior = .never
        webView.scrollView.bounces = false
        webView.isOpaque = false
        webView.backgroundColor = UIColor { traits in
            traits.userInterfaceStyle == .dark
                ? UIColor(red: 0.051, green: 0.098, blue: 0.149, alpha: 1)
                : UIColor(red: 0.929, green: 0.957, blue: 0.980, alpha: 1)
        }
        webView.scrollView.backgroundColor = webView.backgroundColor

        context.coordinator.bridge.attach(webView)
        context.coordinator.bootstrap(webView)
        return webView
    }

    func updateUIView(_ uiView: WKWebView, context: Context) {}

    final class Coordinator: NSObject, WKNavigationDelegate {
        let bridge = ShellBridge()
        private var started = false

        func bootstrap(_ webView: WKWebView) {
            guard !started else { return }
            started = true
            guard let root = Bundle.main.url(forResource: "mobile-pwa", withExtension: nil) else {
                webView.loadHTMLString(Self.fallbackHTML("bundle 里找不到 mobile-pwa 资产"), baseURL: nil)
                return
            }
            do {
                let port = try LocalWebServer.shared.start(rootDirectory: root)
                guard let url = URL(string: "http://127.0.0.1:\(port)/index.html") else {
                    webView.loadHTMLString(Self.fallbackHTML("本地地址拼装失败"), baseURL: nil)
                    return
                }
                webView.load(URLRequest(url: url))
            } catch {
                webView.loadHTMLString(Self.fallbackHTML("本地静态服务启动失败：\(error.localizedDescription)"), baseURL: nil)
            }
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            guard let url = webView.url, LocalWebServer.shared.owns(url) else { return }
            bridge.navigationFinished()
        }

        /// 站外 http(s) 交给系统浏览器；本地回环继续留在 WebView。
        func webView(_ webView: WKWebView,
                     decidePolicyFor navigationAction: WKNavigationAction,
                     decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
            guard let url = navigationAction.request.url else { return decisionHandler(.cancel) }
            if LocalWebServer.shared.owns(url) || url.absoluteString == "about:blank" {
                return decisionHandler(.allow)
            }
            if navigationAction.navigationType == .linkActivated,
               ["https", "http"].contains(url.scheme), url.host != "127.0.0.1" {
                UIApplication.shared.open(url)
            }
            decisionHandler(.cancel)
        }

        private static func fallbackHTML(_ message: String) -> String {
            """
            <!doctype html><meta name="viewport" content="width=device-width,initial-scale=1">
            <body style="font:16px -apple-system;padding:48px 24px;color:#1b1b1b;background:#f8f7f3">
            <h1 style="font-size:20px">启动失败</h1><p>\(message)</p></body>
            """
        }
    }
}

/// iPad 分屏或旋转时，SwiftUI 可能只改变视图大小，不重新创建 WebView。
private final class CompanionWebView: WKWebView {
    weak var bridge: ShellBridge?
    private var lastInsets: UIEdgeInsets?
    override func layoutSubviews() {
        super.layoutSubviews()
        guard let safe = window?.safeAreaInsets, lastInsets != safe else { return }
        lastInsets = safe
        bridge?.reportSafeArea()
    }
}

/// 防止 WKUserContentController 强引用桥导致 WebView 泄漏。
final class WeakScriptMessageHandler: NSObject, WKScriptMessageHandler {
    private weak var target: WKScriptMessageHandler?

    init(_ target: WKScriptMessageHandler) {
        self.target = target
    }

    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
        target?.userContentController(controller, didReceive: message)
    }
}
