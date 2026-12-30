import SwiftUI

/// iOS 壳入口：整屏一个 WKWebView，页面来自内置 localhost 静态服务。
/// 壳只补 iOS 上网页拿不到的能力：系统通知、原生语音识别、触觉、外链。
@main
struct XIslandCompanionApp: App {
    var body: some Scene {
        WindowGroup {
            WebShellView()
                .ignoresSafeArea(.keyboard) // 键盘由 WebView 自己滚动，别让 SwiftUI 再抬一次
        }
    }
}
