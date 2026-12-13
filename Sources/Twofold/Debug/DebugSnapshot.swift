#if DEBUG
import AppKit

/// Development aid, compiled into debug builds only:
///
///     .build/debug/Twofold --snapshot <file.png> [--demo] [--light]
///
/// saves a picture of the window and quits. `--demo` first opens a second tab,
/// selects a few files and shows a sample progress card; `--light` forces light mode.
@MainActor
enum DebugSnapshot {
    static func runIfRequested() {
        let arguments = CommandLine.arguments
        guard let index = arguments.firstIndex(of: "--snapshot"), arguments.indices.contains(index + 1) else { return }
        let path = arguments[index + 1]

        if arguments.contains("--light") {
            NSApp.appearance = NSAppearance(named: .aqua)
        }
        if arguments.contains("--demo") {
            let app = AppState.shared
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) {
                app.left.addTab(url: URL(fileURLWithPath: "/Applications"), showHidden: false)
                app.left.activeIndex = 0
                app.right.tab.navigate(to: URL(fileURLWithPath: FileManager.default.currentDirectoryPath))
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.8) {
                let tab = app.left.tab
                tab.selection = Set(tab.items.dropFirst(2).prefix(3).map(\.url))
                app.debugShowSampleOperation()
            }
        }

        DispatchQueue.main.asyncAfter(deadline: .now() + 3) {
            if let window = NSApp.windows.first(where: { $0.isVisible && $0.contentView != nil }),
               let png = capture(window) {
                try? png.write(to: URL(fileURLWithPath: path))
            }
            exit(0)
        }
    }

    /// Captures this app's own window as the window server draws it (including the
    /// translucent sidebar and toolbar), falling back to asking the views to draw themselves.
    private static func capture(_ window: NSWindow) -> Data? {
        typealias CreateImage = @convention(c) (CGRect, UInt32, UInt32, UInt32) -> Unmanaged<CGImage>?
        if let symbol = dlsym(dlopen(nil, RTLD_NOW), "CGWindowListCreateImage") {
            let createImage = unsafeBitCast(symbol, to: CreateImage.self)
            let includingWindow: UInt32 = 1 << 3
            let ignoreFraming: UInt32 = 1 << 0
            if let image = createImage(.null, includingWindow, UInt32(window.windowNumber), ignoreFraming)?.takeRetainedValue() {
                return NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])
            }
        }
        guard let view = window.contentView?.superview ?? window.contentView,
              let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return nil }
        view.cacheDisplay(in: view.bounds, to: bitmap)
        return bitmap.representation(using: .png, properties: [:])
    }
}
#endif
