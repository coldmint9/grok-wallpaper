import AppKit
import QuartzCore

/// Borderless, click-through NSWindow pinned to macOS Desktop window level.
/// Invisible to Cmd+Tab, Mission Control, and Dock; desktop icons and apps float cleanly above it.
@MainActor
final class DesktopWallpaperWindowController {
    private var window: NSWindow?
    private let player: SeamlessWallpaperPlayer
    var isVisible: Bool { window?.isVisible == true }
    private var screenObserver: NSObjectProtocol?

    init(player: SeamlessWallpaperPlayer) {
        self.player = player
        setupWindow()
        observeScreenChanges()
    }

    deinit {
        if let obs = screenObserver {
            NotificationCenter.default.removeObserver(obs)
        }
    }

    var targetScreenFrame: NSRect {
        NSScreen.main?.frame ?? NSScreen.screens.first?.frame ?? NSRect(x: 0, y: 0, width: 2560, height: 1440)
    }

    private func setupWindow() {
        let frame = targetScreenFrame
        let win = NSWindow(
            contentRect: frame,
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )

        // Pin strictly to desktop wallpaper layer (below desktop icons & all app windows)
        win.level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.desktopWindow)))
        win.ignoresMouseEvents = true
        win.isOpaque = true
        win.hasShadow = false
        win.backgroundColor = .black
        win.isReleasedWhenClosed = false
        win.collectionBehavior = [
            .canJoinAllSpaces,
            .stationary,
            .ignoresCycle,
            .fullScreenNone
        ]

        let rootView = NSView(frame: NSRect(origin: .zero, size: frame.size))
        rootView.wantsLayer = true
        rootView.autoresizingMask = [.width, .height]
        guard let rootLayer = rootView.layer else { return }

        rootLayer.backgroundColor = NSColor.black.cgColor
        rootLayer.addSublayer(player.containerLayer)
        player.layout(bounds: rootLayer.bounds)


        win.contentView = rootView
        win.displayIfNeeded()
        win.orderFront(nil)
        self.window = win
    }

    func hide() {
        window?.orderOut(nil)
        player.containerLayer.removeFromSuperlayer()
        window = nil
    }

    private func observeScreenChanges() {
        screenObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.updateFrameForCurrentScreen()
            }
        }
    }

    func updateFrameForCurrentScreen() {
        guard let win = window, let rootView = win.contentView, let rootLayer = rootView.layer else { return }
        let frame = targetScreenFrame
        win.setFrame(frame, display: true)
        rootView.frame = NSRect(origin: .zero, size: frame.size)
        player.layout(bounds: rootLayer.bounds)
    }
}
