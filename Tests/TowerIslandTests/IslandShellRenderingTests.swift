import AppKit
import SwiftUI
import XCTest
@testable import XIsland

@MainActor
final class IslandShellRenderingTests: XCTestCase {
    func testShellEdgesRemainTransparentDuringExpansionAndHover() throws {
        let padding: CGFloat = 24
        for scheme in [ColorScheme.dark, .light] {
            for progress: CGFloat in [0, 0.5, 1] {
                for hovering in [false, true] {
                    let style = IslandSwitchBackgroundStyle(
                        topRadius: 0,
                        bottomRadius: NotchShapeGeometry.bottomCornerRadius(openProgress: progress),
                        strokeOpacity: IslandStyle.strokeOpacity(for: scheme) + (hovering ? 0.15 : 0)
                    )
                    let view = IslandStyle.shell(style, for: scheme)
                        .frame(width: 288 + 92 * progress, height: 38 + 182 * progress)
                        .padding(padding)
                    let renderer = ImageRenderer(content: view)
                    for scale: CGFloat in [1, 2] {
                        renderer.scale = scale
                        let bitmap = NSBitmapImageRep(cgImage: try XCTUnwrap(renderer.cgImage))
                        let name = "\(scheme)-\(progress)-\(hovering)-\(Int(scale))x"
                        try checkMargin(bitmap, padding: Int(padding * scale), name: name)
                    }
                }
            }
        }
    }

    private func checkMargin(_ bitmap: NSBitmapImageRep, padding: Int, name: String) throws {
        if let directory = ProcessInfo.processInfo.environment["X_ISLAND_RENDER_SHELL_DIR"] {
            let file = URL(fileURLWithPath: directory).appendingPathComponent(name + ".png")
            try XCTUnwrap(bitmap.representation(using: .png, properties: [:])).write(to: file)
        }
        // 留出两个物理像素用于抗锯齿，外壳四周都应透明，中心必须确实绘制。
        let w = bitmap.pixelsWide, h = bitmap.pixelsHigh
        let edge = padding - 3
        let center = try XCTUnwrap(bitmap.colorAt(x: w / 2, y: h / 2))
        XCTAssertEqual(center.alphaComponent, 1, accuracy: 0.001, name)
        // 上角贴住屏幕，底角应切掉背景。仅检查外侧会漏掉被画成直角的底边。
        for x in [padding + 2, w - padding - 3] {
            let top = try XCTUnwrap(bitmap.colorAt(x: x, y: padding + 2))
            let bottom = try XCTUnwrap(bitmap.colorAt(x: x, y: h - padding - 3))
            XCTAssertEqual(top.alphaComponent, 1, accuracy: 0.001, name)
            XCTAssertEqual(bottom.alphaComponent, 0, accuracy: 0.001, name)
        }
        for (x, y) in [(edge, h / 2), (w - edge - 1, h / 2), (w / 2, edge), (w / 2, h - edge - 1)] {
            let alpha = try XCTUnwrap(bitmap.colorAt(x: x, y: y)).alphaComponent
            XCTAssertEqual(alpha, 0, accuracy: 0.001, "\(name) (\(x), \(y))")
        }
    }
}
