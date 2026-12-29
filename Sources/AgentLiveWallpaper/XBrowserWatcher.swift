import AppKit
import ApplicationServices

/// Zero-extension X.com bridge.
///
/// The browser extension is optional and is not installed by default, so the
/// app itself watches the browsers through the Accessibility API (already
/// trusted on this Mac; no Automation prompt, unlike AppleScript URL queries):
/// - a browser window whose active tab URL (AXDocument) is x.com / twitter.com
///   means the user is browsing X -> "browse" heartbeats keep the pet browsing;
/// - when no such window remains -> "leave";
/// - a mouse click on an X "Like" / "Bookmark" / "Repost" / "Post" control ->
///   the matching reaction, confirmed by the control flipping to its
///   "Liked" / "Bookmarked" / "Undo repost" state when that is observable.
@MainActor
final class XBrowserWatcher {
    var onEvent: ((String) -> Void)?

    private var timer: Timer?
    private var mouseMonitor: Any?
    private var browsing = false
    private var lastHeartbeat: TimeInterval = 0
    private var polling = false
    private let heartbeatInterval: TimeInterval = 4
    private let queue = DispatchQueue(label: "agent.live.wallpaper.x-watcher", qos: .utility)

    nonisolated private static let browserBundlePrefixes = [
        "com.google.Chrome", "com.apple.Safari", "com.microsoft.edgemac",
        "company.thebrowser.", "com.brave.Browser", "org.chromium.",
        "com.vivaldi.", "com.operasoftware.", "org.mozilla.firefox",
        "company.thebrowser.dia", "ai.perplexity.comet",
    ]

    func start() {
        guard timer == nil else { return }
        timer = Timer.scheduledTimer(withTimeInterval: 1.5, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.poll() }
        }
        mouseMonitor = NSEvent.addGlobalMonitorForEvents(matching: .leftMouseUp) { [weak self] _ in
            let point = NSEvent.mouseLocation
            MainActor.assumeIsolated { self?.handleClick(at: point) }
        }
        poll()
    }

    func stop() {
        timer?.invalidate()
        timer = nil
        if let mouseMonitor { NSEvent.removeMonitor(mouseMonitor) }
        mouseMonitor = nil
    }

    // MARK: - Browsing detection

    private func poll() {
        guard !polling, AXIsProcessTrusted() else { return }
        polling = true
        let pids = Self.browserPIDs()
        queue.async { [weak self] in
            let onX = Self.anyBrowserWindowOnX(pids: pids)
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self else { return }
                    self.polling = false
                    self.apply(onX: onX)
                }
            }
        }
    }

    private func apply(onX: Bool) {
        let now = ProcessInfo.processInfo.systemUptime
        if onX {
            if !browsing || now - lastHeartbeat >= heartbeatInterval {
                browsing = true
                lastHeartbeat = now
                onEvent?("browse")
            }
        } else if browsing {
            browsing = false
            onEvent?("leave")
        }
    }

    nonisolated private static func browserPIDs() -> [pid_t] {
        NSWorkspace.shared.runningApplications.compactMap { app in
            guard let id = app.bundleIdentifier else { return nil }
            return browserBundlePrefixes.contains(where: { id.hasPrefix($0) }) ? app.processIdentifier : nil
        }
    }

    nonisolated private static func attr(_ e: AXUIElement, _ name: String) -> AnyObject? {
        var value: AnyObject?
        guard AXUIElementCopyAttributeValue(e, name as CFString, &value) == .success else { return nil }
        return value
    }

    nonisolated static func isXURL(_ raw: String) -> Bool {
        guard let host = URL(string: raw)?.host?.lowercased() else { return false }
        return ["x.com", "twitter.com"].contains(where: { host == $0 || host.hasSuffix("." + $0) })
    }

    nonisolated private static func anyBrowserWindowOnX(pids: [pid_t]) -> Bool {
        for pid in pids {
            let app = AXUIElementCreateApplication(pid)
            AXUIElementSetMessagingTimeout(app, 0.5)
            guard let windows = attr(app, kAXWindowsAttribute) as? [AXUIElement] else { continue }
            for window in windows {
                if let minimized = attr(window, kAXMinimizedAttribute) as? Bool, minimized { continue }
                if let doc = attr(window, "AXDocument") as? String, !doc.isEmpty {
                    if isXURL(doc) { return true }
                    continue
                }
                // Fallback when the browser exposes no document URL: window title.
                if let title = attr(window, kAXTitleAttribute) as? String, titleLooksLikeX(title) { return true }
            }
        }
        return false
    }

    nonisolated static func titleLooksLikeX(_ title: String) -> Bool {
        let t = title.trimmingCharacters(in: .whitespaces)
        if t == "X" || t.hasSuffix("/ X") || t.contains("/ X -") || t.contains("/ X —") { return true }
        return t.contains("x.com") || t.contains("twitter.com")
    }

    // MARK: - Click detection

    private enum Control { case like, unlike, bookmark, unbookmark, repost, unrepost, post }

    private func handleClick(at cocoaPoint: NSPoint) {
        guard AXIsProcessTrusted() else { return }
        guard let front = NSWorkspace.shared.frontmostApplication,
              let id = front.bundleIdentifier,
              Self.browserBundlePrefixes.contains(where: { id.hasPrefix($0) }) else { return }
        // Cocoa global coordinates are bottom-left of the primary screen; AX is top-left.
        let primaryTop = NSScreen.screens.first?.frame.maxY ?? 0
        let point = CGPoint(x: cocoaPoint.x, y: primaryTop - cocoaPoint.y)
        queue.async { [weak self] in
            guard let hit = Self.control(at: point) else { return }
            let event: String?
            switch hit.kind {
            case .unlike, .unbookmark, .unrepost: event = nil
            case .post: event = "post"
            case .like, .bookmark, .repost:
                // Confirm the toggle actually flipped; if the state cannot be
                // read back, trust the click on the inactive control.
                Thread.sleep(forTimeInterval: 0.45)
                let after = Self.kind(of: hit.element)
                switch hit.kind {
                case .like: event = (after == nil || after == .unlike) ? "like" : nil
                case .bookmark: event = (after == nil || after == .unbookmark) ? "bookmark" : nil
                default: event = "retweet"
                }
            }
            guard let event else { return }
            DispatchQueue.main.async {
                MainActor.assumeIsolated { self?.onEvent?(event) }
            }
        }
    }

    nonisolated private static func control(at point: CGPoint) -> (element: AXUIElement, kind: Control)? {
        let system = AXUIElementCreateSystemWide()
        AXUIElementSetMessagingTimeout(system, 0.5)
        var element: AXUIElement?
        guard AXUIElementCopyElementAtPosition(system, Float(point.x), Float(point.y), &element) == .success,
              var current = element else { return nil }
        for _ in 0..<6 {
            if let kind = kind(of: current) { return (current, kind) }
            guard let parent = attr(current, kAXParentAttribute), CFGetTypeID(parent) == AXUIElementGetTypeID() else { break }
            current = parent as! AXUIElement
        }
        return nil
    }

    nonisolated private static func kind(of element: AXUIElement) -> Control? {
        let role = attr(element, kAXRoleAttribute) as? String ?? ""
        guard role == kAXButtonRole || role == "AXCheckBox" || role == kAXMenuItemRole else { return nil }
        let title = attr(element, kAXTitleAttribute) as? String ?? ""
        let desc = attr(element, kAXDescriptionAttribute) as? String ?? ""
        let label = (title.isEmpty ? desc : title).trimmingCharacters(in: .whitespaces)
        guard !label.isEmpty else { return nil }
        let lower = label.lowercased()

        // Like buttons read "12 Likes. Like" / "13 Likes. Liked" (English) or
        // "12 喜欢。喜欢" / "已喜欢" (Chinese).
        if lower.hasSuffix(". liked") || lower.hasSuffix(". unlike") || lower == "liked" || lower == "unlike"
            || label.hasSuffix("已喜欢") || label.hasSuffix("取消喜欢") || label.hasSuffix("已讚") {
            return .unlike
        }
        if lower.hasSuffix(". like") || lower == "like" || label.hasSuffix("。喜欢") || label == "喜欢" || label == "喜歡" {
            return .like
        }
        if lower == "remove bookmark" || lower == "bookmarked" || label == "删除书签" || label == "移除书签" || label == "已加入书签" {
            return .unbookmark
        }
        if lower == "bookmark" || label == "书签" || label == "加入书签" || label == "添加书签" {
            return .bookmark
        }
        if lower == "undo repost" || lower == "undo retweet" || label == "撤销转帖" || label == "撤消转帖" {
            return .unrepost
        }
        if lower == "repost" || lower == "retweet" || label == "转帖" || label == "转推" {
            return .repost
        }
        if lower == "post" || lower == "reply" || label == "发帖" || label == "发布" || label == "回复" {
            return role == kAXButtonRole ? .post : nil
        }
        return nil
    }
}
