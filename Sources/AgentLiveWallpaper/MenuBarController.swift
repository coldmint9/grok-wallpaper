import AppKit
import UniformTypeIdentifiers

/// Clean macOS menu-bar tray controller (LSUIElement = true, zero Dock icon).
@MainActor
final class MenuBarController: NSObject, NSMenuDelegate, NSOpenSavePanelDelegate {
    private let statusItem: NSStatusItem
    private let player: SeamlessWallpaperPlayer
    private let circadian: CircadianLightingController
    private let weatherService: WeatherService
    private let powerManager: PowerManager
    private let pet: DesktopPetController
    private let watcher: GrokBotActivityWatcher
    private let bgm: BGMPlayer
    private let onWallpaper: (Bool) throws -> Void
    private let onLoadCustomPack: (URL) -> Void

    private let menu = NSMenu()
    private var stateSubmenu = NSMenu()
    private let statusHeaderItem = NSMenuItem(title: "状态: idle", action: nil, keyEquivalent: "")
    private let envHeaderItem = NSMenuItem(title: "环境: 自动", action: nil, keyEquivalent: "")
    private let pauseToggleItem = NSMenuItem(title: "暂停壁纸", action: #selector(toggleWallpaperPause), keyEquivalent: "p")
    private let fullscreenToggleItem = NSMenuItem(title: "全屏应用遮挡时自动暂停 (0% 占用)", action: #selector(toggleFullscreenPause), keyEquivalent: "")

    init(
        player: SeamlessWallpaperPlayer,
        circadian: CircadianLightingController,
        weatherService: WeatherService,
        powerManager: PowerManager,
        bgm: BGMPlayer,
        watcher: GrokBotActivityWatcher,
        pet: DesktopPetController,
        onWallpaper: @escaping (Bool) throws -> Void,
        onLoadCustomPack: @escaping (URL) -> Void
    ) {
        self.statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        self.player = player
        self.circadian = circadian
        self.weatherService = weatherService
        self.powerManager = powerManager
        self.watcher = watcher
        self.pet = pet
        self.bgm = bgm
        self.onWallpaper = onWallpaper
        self.onLoadCustomPack = onLoadCustomPack
        super.init()

        pet.onMenuChange = { [weak self] in self?.rebuildMenu() }
        configureStatusButton()
        rebuildMenu()

        player.onStateChanged = { [weak self] _, _ in
            self?.refreshDynamicItems()
        }
        circadian.onModeChanged = { [weak self] _ in
            self?.rebuildMenu()
        }
        circadian.onInteriorLightingModeChanged = { [weak self] _ in
            self?.rebuildMenu()
        }
        bgm.onStatusChanged = { [weak self] in
            self?.rebuildMenu()
        }
    }

    private func configureStatusButton() {
        if let button = statusItem.button {
            button.image = NSImage(systemSymbolName: "sparkles.tv", accessibilityDescription: "Agent Live Wallpaper")
            button.image?.isTemplate = true
            button.toolTip = "AgentLiveWallpaper · 监听 127.0.0.1:4789"
        }
        menu.delegate = self
        statusItem.menu = menu
    }

    func menuNeedsUpdate(_ menu: NSMenu) { rebuildMenu() }

    func panel(_ sender: Any, shouldEnable url: URL) -> Bool {
        guard url.hasDirectoryPath else { return false }
        return !WallpaperAssets.isPet(url)
    }

    func rebuildMenu() {
        menu.removeAllItems()

        statusHeaderItem.isEnabled = false
        envHeaderItem.isEnabled = false
        menu.addItem(statusHeaderItem)
        menu.addItem(envHeaderItem)
        menu.addItem(.separator())

        let title = player.enabled ? "关闭动态壁纸 / Live Wallpaper" : "开启动态壁纸 / Live Wallpaper"
        let wallpaper = menu.addItem(withTitle: title, action: #selector(toggleWallpaper), keyEquivalent: "")
        wallpaper.target = self
        wallpaper.state = player.enabled ? .on : .off
        pet.addItems(to: menu)
        menu.addItem(.separator())

        // 1. State Preview Submenu
        stateSubmenu = NSMenu()
        for state in player.availableStates() {
            let title = "\(state)  (\(player.stateDescription(state)))"
            let item = NSMenuItem(title: title, action: #selector(selectState(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = state
            item.state = (state == player.currentState) ? .on : .off
            stateSubmenu.addItem(item)
        }
        let stateRoot = NSMenuItem(title: "切换动作状态", action: nil, keyEquivalent: "")
        stateRoot.submenu = stateSubmenu
        if player.enabled { menu.addItem(stateRoot) }
        if player.layeredAvailable {
            let toggle = NSMenuItem(title: "透明角色图层（关闭使用经典版）", action: #selector(toggleLayer), keyEquivalent: "")
            toggle.target = self
            toggle.state = !player.layered ? .off : .on
            if player.classicAvailable { menu.addItem(toggle) }
            let audio = menu.addItem(withTitle: "分层动作音效（打字、欢呼）", action: #selector(toggleAudio), keyEquivalent: "")
            audio.target = self
            audio.state = player.audioEnabled ? .on : .off
        }
        let watchItem = NSMenuItem(title: "自动监听本地 Grok Bot", action: #selector(toggleWatcher), keyEquivalent: "")
        watchItem.target = self
        watchItem.state = watcher.isEnabled ? .on : .off
        menu.addItem(watchItem)

        // 2. FPS Selector Submenu (24 - 120 fps)
        let fpsSubmenu = NSMenu()
        for option in FPSOption.allCases {
            let item = NSMenuItem(title: option.label, action: #selector(selectFPS(_:)), keyEquivalent: "")
            item.target = self
            item.tag = option.rawValue
            item.state = (option == player.fpsOption) ? .on : .off
            fpsSubmenu.addItem(item)
        }
        let fpsRoot = NSMenuItem(title: "帧率调节 (\(player.fpsOption.rawValue) fps)", action: nil, keyEquivalent: "")
        fpsRoot.submenu = fpsSubmenu
        if !player.layered { menu.addItem(fpsRoot) }

        menu.addItem(.separator())

        // 3. Axis 1: 昼夜天际线 (Sky / Time of Day)
        let skySubmenu = NSMenu()
        for mode in CircadianMode.allCases {
            let item = NSMenuItem(title: mode.title, action: #selector(selectCircadianMode(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = mode.rawValue
            item.state = (mode == circadian.mode) ? .on : .off
            skySubmenu.addItem(item)
        }
        let skyRoot = NSMenuItem(title: "昼夜天际线 (\(circadian.currentPhaseDescription()))", action: nil, keyEquivalent: "")
        skyRoot.submenu = skySubmenu
        menu.addItem(skyRoot)

        // 4. Axis 2: 窗外天气 (Weather)
        let weatherSubmenu = NSMenu()
        let autoWeatherTitle = "自动跟随当地实时天气 (当前: \(weatherService.liveCondition.shortLabel))"
        let autoWeatherItem = NSMenuItem(title: autoWeatherTitle, action: #selector(selectWeatherMode(_:)), keyEquivalent: "")
        autoWeatherItem.target = self
        autoWeatherItem.representedObject = "auto"
        autoWeatherItem.state = (weatherService.mode == .auto) ? .on : .off
        weatherSubmenu.addItem(autoWeatherItem)
        weatherSubmenu.addItem(.separator())

        for cond in WeatherCondition.allCases {
            let item = NSMenuItem(title: cond.title, action: #selector(selectWeatherMode(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = cond.rawValue
            item.state = (weatherService.mode == .manual(cond)) ? .on : .off
            weatherSubmenu.addItem(item)
        }
        let weatherRoot = NSMenuItem(title: "窗外天气 (\(weatherService.effectiveCondition.shortLabel))", action: nil, keyEquivalent: "")
        weatherRoot.submenu = weatherSubmenu
        menu.addItem(weatherRoot)

        // 5. Axis 3: 室内灯光 (Pre-Baked Ray-Traced Interior Lighting)
        let interiorSubmenu = NSMenu()
        for mode in InteriorLightingMode.allCases {
            let title = (mode == .auto)
                ? "自动联动 (当前: \(circadian.resolvedInteriorMode().shortLabel))"
                : mode.title
            let item = NSMenuItem(title: title, action: #selector(selectInteriorLighting(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = mode.rawValue
            item.state = (mode == circadian.interiorLightingMode) ? .on : .off
            interiorSubmenu.addItem(item)
        }
        let interiorRoot = NSMenuItem(title: "室内灯光 (\(circadian.resolvedInteriorMode().shortLabel))", action: nil, keyEquivalent: "")
        interiorRoot.submenu = interiorSubmenu
        menu.addItem(interiorRoot)

        menu.addItem(.separator())

        // 6. BGM Music Submenu (背景音乐)
        let bgmSubmenu = NSMenu()
        let trackInfo = NSMenuItem(title: "当前: \(bgm.currentTrackName)", action: nil, keyEquivalent: "")
        trackInfo.isEnabled = false
        bgmSubmenu.addItem(trackInfo)

        let playPauseTitle = bgm.isPlaying ? "暂停音乐" : "播放音乐"
        let playPauseItem = NSMenuItem(title: playPauseTitle, action: #selector(toggleBGM), keyEquivalent: "")
        playPauseItem.target = self
        playPauseItem.isEnabled = !bgm.playlist.isEmpty
        bgmSubmenu.addItem(playPauseItem)

        let nextItem = NSMenuItem(title: "下一首", action: #selector(nextBGM), keyEquivalent: "")
        nextItem.target = self
        nextItem.isEnabled = bgm.playlist.count > 1
        bgmSubmenu.addItem(nextItem)

        bgmSubmenu.addItem(.separator())

        let importFileItem = NSMenuItem(title: "导入本地音乐文件...", action: #selector(importBGMFiles), keyEquivalent: "")
        importFileItem.target = self
        bgmSubmenu.addItem(importFileItem)

        let importFolderItem = NSMenuItem(title: "导入音乐文件夹...", action: #selector(importBGMFolder), keyEquivalent: "")
        importFolderItem.target = self
        bgmSubmenu.addItem(importFolderItem)

        bgmSubmenu.addItem(.separator())
        let volHeader = NSMenuItem(title: "音量 (\(Int(bgm.volume * 100))%)", action: nil, keyEquivalent: "")
        volHeader.isEnabled = false
        bgmSubmenu.addItem(volHeader)

        for pct in [20, 40, 60, 80, 100] {
            let vItem = NSMenuItem(title: "\(pct)%", action: #selector(selectBGMVolume(_:)), keyEquivalent: "")
            vItem.target = self
            vItem.tag = pct
            vItem.state = (abs(Int(bgm.volume * 100) - pct) <= 8) ? .on : .off
            bgmSubmenu.addItem(vItem)
        }

        let bgmRoot = NSMenuItem(title: bgm.isPlaying ? "背景音乐 · 播放中" : "背景音乐", action: nil, keyEquivalent: "")
        bgmRoot.submenu = bgmSubmenu
        if player.enabled { menu.addItem(bgmRoot) }

        menu.addItem(.separator())

        // 7. Power & Pack Controls
        fullscreenToggleItem.target = self
        fullscreenToggleItem.state = powerManager.pauseOnFullscreen ? .on : .off
        menu.addItem(fullscreenToggleItem)

        pauseToggleItem.target = self
        pauseToggleItem.title = powerManager.isUserPaused ? "恢复动态壁纸" : "暂停动态壁纸"
        if player.enabled { menu.addItem(pauseToggleItem) }

        let loadPackItem = NSMenuItem(title: "加载自定义壁纸包...", action: #selector(loadCustomPack), keyEquivalent: "")
        loadPackItem.target = self
        menu.addItem(loadPackItem)

        menu.addItem(.separator())

        let quitItem = NSMenuItem(title: "退出 AgentLiveWallpaper", action: #selector(quitApp), keyEquivalent: "q")
        quitItem.target = self
        menu.addItem(quitItem)

        refreshDynamicItems()
    }

    private func refreshDynamicItems() {
        for item in stateSubmenu.items {
            item.state = (item.representedObject as? String) == player.currentState ? .on : .off
        }
        let agentSuffix = player.currentAgent.map { " · \($0)" } ?? ""
        statusHeaderItem.title = "动作: \(player.currentState)\(agentSuffix) · :4789"
        envHeaderItem.title = "\(circadian.currentPhaseDescription()) · \(weatherService.effectiveCondition.shortLabel) · \(circadian.resolvedInteriorMode().shortLabel)"
        pauseToggleItem.title = powerManager.isUserPaused ? "恢复动态壁纸" : "暂停动态壁纸"
        fullscreenToggleItem.state = powerManager.pauseOnFullscreen ? .on : .off
    }

    // MARK: - Actions

    @objc private func toggleWallpaper() {
        do { try onWallpaper(!player.enabled) }
        catch { NSAlert(error: error).runModal() }
    }

    @objc private func toggleAudio() {
        player.audioEnabled.toggle()
        rebuildMenu()
    }

    @objc private func toggleWatcher() {
        watcher.isEnabled.toggle()
        rebuildMenu()
    }

    func setLayered(_ enabled: Bool) throws {
        guard enabled != player.layered else { return }
        guard player.layeredAvailable else { throw ControlError("layered_unavailable") }
        guard enabled || player.classicAvailable else { throw ControlError("classic_unavailable: layered-only pack") }
        try player.toggleLayer(lighting: circadian)
        rebuildMenu()
    }

    @objc private func toggleLayer() {
        do {
            try setLayered(!player.layered)
        } catch { NSAlert(error: error).runModal() }
    }

    @objc private func selectState(_ sender: NSMenuItem) {
        guard let state = sender.representedObject as? String else { return }
        watcher.manualOverride()
        player.transition(to: state, agent: "手动预览")
        rebuildMenu()
    }

    @objc private func selectFPS(_ sender: NSMenuItem) {
        guard let opt = FPSOption(rawValue: sender.tag) else { return }
        player.setFPS(opt)
        rebuildMenu()
    }

    @objc private func selectCircadianMode(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String,
              let mode = CircadianMode(rawValue: raw) else { return }
        circadian.setMode(mode)
    }

    @objc private func selectWeatherMode(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String else { return }
        if raw == "auto" {
            weatherService.setMode(.auto)
        } else if let cond = WeatherCondition(rawValue: raw) {
            weatherService.setMode(.manual(cond))
        }
        rebuildMenu()
    }

    @objc private func selectInteriorLighting(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String,
              let mode = InteriorLightingMode(rawValue: raw) else { return }
        circadian.setInteriorLightingMode(mode)
    }

    @objc private func toggleBGM() {
        bgm.togglePlayPause()
    }

    @objc private func nextBGM() {
        bgm.nextTrack()
    }

    @objc private func importBGMFiles() {
        NSApp.activate(ignoringOtherApps: true)
        let panel = NSOpenPanel()
        panel.title = "选择本地背景音乐"
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        panel.allowedContentTypes = [.audio]
        if panel.runModal() == .OK {
            bgm.setFiles(panel.urls, autoPlay: true)
        }
    }

    @objc private func importBGMFolder() {
        NSApp.activate(ignoringOtherApps: true)
        let panel = NSOpenPanel()
        panel.title = "选择背景音乐文件夹"
        panel.delegate = self
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        if panel.runModal() == .OK, let folder = panel.url {
            bgm.loadFolder(folder, autoPlay: true)
        }
    }

    @objc private func selectBGMVolume(_ sender: NSMenuItem) {
        bgm.volume = Float(sender.tag) / 100.0
        rebuildMenu()
    }

    @objc private func toggleFullscreenPause() {
        powerManager.pauseOnFullscreen.toggle()
        refreshDynamicItems()
    }

    @objc private func toggleWallpaperPause() {
        powerManager.setUserPaused(!powerManager.isUserPaused)
        refreshDynamicItems()
    }

    @objc private func loadCustomPack() {
        NSApp.activate(ignoringOtherApps: true)
        let panel = NSOpenPanel()
        panel.title = "选择包含 STATE_MACHINE.json 的壁纸包文件夹"
        panel.delegate = self
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        if panel.runModal() == .OK, let url = panel.url {
            onLoadCustomPack(url)
        }
    }

    @objc private func quitApp() {
        NSApp.terminate(nil)
    }
}
