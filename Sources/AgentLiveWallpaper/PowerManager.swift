import AppKit
import CoreGraphics

/// Automatically pauses hardware video decoding to 0% CPU/GPU when the display sleeps,
/// user switches sessions, or a fullscreen app occludes the desktop.
@MainActor
final class PowerManager {
    private let player: SeamlessWallpaperPlayer
    private var occlusionTimer: Timer?
    private var workspaceObservers: [NSObjectProtocol] = []

    private var userManuallyPaused = false
    private var sleeping = false
    private var inactive = false
    private var systemPaused = false

    var pauseOnFullscreen: Bool = true {
        didSet {
            UserDefaults.standard.set(pauseOnFullscreen, forKey: "pause_on_fullscreen")
            if !pauseOnFullscreen && systemPaused {
                systemPaused = false
                reconcilePlayback()
            }
        }
    }

    init(player: SeamlessWallpaperPlayer) {
        self.player = player
        if UserDefaults.standard.object(forKey: "pause_on_fullscreen") != nil {
            self.pauseOnFullscreen = UserDefaults.standard.bool(forKey: "pause_on_fullscreen")
        }
        setupWorkspaceObservers()
        updateAvailability()
    }

    func updateAvailability() {
        occlusionTimer?.invalidate()
        occlusionTimer = nil
        systemPaused = false
        if player.enabled {
            startOcclusionMonitor()
            checkFullscreenOcclusion()
        }
        reconcilePlayback()
    }

    deinit {
        occlusionTimer?.invalidate()
        let nc = NSWorkspace.shared.notificationCenter
        for obs in workspaceObservers {
            nc.removeObserver(obs)
        }
    }

    func setUserPaused(_ paused: Bool) {
        userManuallyPaused = paused
        reconcilePlayback()
    }

    var isUserPaused: Bool { userManuallyPaused }

    private func setupWorkspaceObservers() {
        let nc = NSWorkspace.shared.notificationCenter

        let sleepObs = nc.addObserver(forName: NSWorkspace.screensDidSleepNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in
                self?.sleeping = true
                self?.reconcilePlayback()
            }
        }
        let wakeObs = nc.addObserver(forName: NSWorkspace.screensDidWakeNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in
                self?.sleeping = false
                self?.reconcilePlayback()
            }
        }
        let resignObs = nc.addObserver(forName: NSWorkspace.sessionDidResignActiveNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in
                self?.inactive = true
                self?.reconcilePlayback()
            }
        }
        let activeObs = nc.addObserver(forName: NSWorkspace.sessionDidBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in
                self?.inactive = false
                self?.reconcilePlayback()
            }
        }
        workspaceObservers = [sleepObs, wakeObs, resignObs, activeObs]
    }

    private func startOcclusionMonitor() {
        occlusionTimer = Timer.scheduledTimer(withTimeInterval: 2.5, repeats: true) { [weak self] _ in
            Task { @MainActor in
                self?.checkFullscreenOcclusion()
            }
        }
    }

    private func checkFullscreenOcclusion() {
        guard player.enabled, pauseOnFullscreen else { return }
        guard let screen = NSScreen.main ?? NSScreen.screens.first else { return }
        let screenArea = screen.frame.width * screen.frame.height
        guard screenArea > 0 else { return }

        guard let infoList = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] else {
            return
        }

        let myPID = ProcessInfo.processInfo.processIdentifier
        var occluded = false

        for info in infoList {
            let pid = (info[kCGWindowOwnerPID as String] as? Int32) ?? 0
            if pid == myPID { continue }
            let layer = (info[kCGWindowLayer as String] as? Int) ?? 0
            // Standard application windows live at layer 0
            if layer != 0 { continue }
            let alpha = (info[kCGWindowAlpha as String] as? Double) ?? 1.0
            if alpha < 0.9 { continue }
            guard let boundsDict = info[kCGWindowBounds as String] as? [String: CGFloat],
                  let w = boundsDict["Width"],
                  let h = boundsDict["Height"] else { continue }

            let coverage = (w * h) / screenArea
            if coverage >= 0.95 {
                occluded = true
                break
            }
        }

        if occluded != systemPaused {
            systemPaused = occluded
            reconcilePlayback()
        }
    }

    private func reconcilePlayback() {
        if !player.enabled || userManuallyPaused || sleeping || inactive || systemPaused {
            player.pause()
        } else {
            player.resume()
        }
    }
}
