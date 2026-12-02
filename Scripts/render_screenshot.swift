import AppKit
import SwiftUI

@main
struct RenderScreenshot {
    @MainActor
    static func main() throws {
        guard CommandLine.arguments.count >= 2 else {
            fputs("Usage: render_screenshot <output.png>\n", stderr)
            exit(1)
        }
        let outputURL = URL(fileURLWithPath: CommandLine.arguments[1])
        try FileManager.default.createDirectory(
            at: outputURL.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )

        let app = NSApplication.shared
        app.setActivationPolicy(.prohibited)

        let width: CGFloat = 860
        let height: CGFloat = 780
        let size = NSSize(width: width, height: height)

        let vm = VPNManagerViewModel.makeDemo()
        let rootView = MainView(vm: vm)
            .frame(width: width, height: height)

        let hosting = NSHostingView(rootView: rootView)
        hosting.frame = NSRect(origin: .zero, size: size)
        hosting.appearance = NSAppearance(named: .darkAqua)

        let win = NSWindow(
            contentRect: NSRect(x: -20000, y: -20000, width: width, height: height),
            styleMask: [.titled, .closable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        win.title = "Antigravity VPN Manager"
        win.appearance = NSAppearance(named: .darkAqua)
        win.contentView = hosting
        win.orderBack(nil)

        // Allow SwiftUI to perform layout & rendering passes
        for _ in 0..<5 {
            win.layoutIfNeeded()
            hosting.layoutSubtreeIfNeeded()
            RunLoop.main.run(until: Date().addingTimeInterval(0.08))
        }

        let scale = 2
        guard let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: Int(width) * scale,
            pixelsHigh: Int(height) * scale,
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 0,
            bitsPerPixel: 0
        ) else {
            fputs("Failed to allocate NSBitmapImageRep\n", stderr)
            exit(1)
        }
        rep.size = size
        hosting.cacheDisplay(in: hosting.bounds, to: rep)

        guard let pngData = rep.representation(using: .png, properties: [:]) else {
            fputs("Failed to encode PNG\n", stderr)
            exit(1)
        }
        try pngData.write(to: outputURL)
        print("Rendered \(outputURL.path) (\(rep.pixelsWide)x\(rep.pixelsHigh))")
    }
}
