import AppKit

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private let pet = DesktopPetController()
    private let watcher = GrokBotActivityWatcher()
    private let xBrowserWatcher = XBrowserWatcher()
    private let player = SeamlessWallpaperPlayer()
    private let circadian = CircadianLightingController()
    private let weatherService = WeatherService()
    private var windowController: DesktopWallpaperWindowController?
    private var powerManager: PowerManager?
    private let bgm = BGMPlayer()
    private let server = AgentEventServer(port: 4789)
    private var menuBar: MenuBarController?
    private var activePackURL: URL?
    private var activePackSlug: String?

    func applicationDidFinishLaunching(_ notification: Notification) {
        // Pure menu-bar accessory: zero Dock icon, zero Cmd+Tab entry
        NSApp.setActivationPolicy(.accessory)

        powerManager = PowerManager(player: player)

        weatherService.onWeatherUpdated = { [weak self] condition in
            self?.circadian.setWeather(condition)
            self?.menuBar?.rebuildMenu()
        }
        circadian.setWeather(weatherService.effectiveCondition)

        if let defaultPack = resolveDefaultPackURL() {
            loadPack(at: defaultPack)
        } else {
            NSLog("[AppDelegate] Warning: default pack office_2k_v1 not found; load via menu bar.")
        }

        if let powerManager = powerManager {
            menuBar = MenuBarController(
                player: player,
                circadian: circadian,
                weatherService: weatherService,
                powerManager: powerManager,
                bgm: bgm,
                watcher: watcher,
                pet: pet,
                onWallpaper: { [weak self] enabled in try self?.setWallpaper(enabled) },
                onLoadCustomPack: { [weak self] url in
                    self?.loadPack(at: url)
                }
            )
        }

        pet.restoreIfEnabled()
        watcher.onState = { [weak self] state in
            guard let self else { return }
            self.pet.receive(state)
            let target = state == "celebrate" && !self.player.availableStates().contains(state) ? "idle" : state
            self.player.transition(to: target, agent: target == "idle" ? nil : "grok-bot")
        }
        watcher.start()
        xBrowserWatcher.onEvent = { [weak self] event in
            self?.pet.receiveXInteraction(event)
        }
        xBrowserWatcher.start()

        server.onEvent = { [weak self] payload in
            await MainActor.run {
                guard let self else { return nil }
                let state = self.player.handleAgentEvent(payload)
                let petState = self.pet.receive(payload, resolved: state)
                if state != nil && state != "stretch" { self.watcher.manualOverride() }
                return state ?? petState
            }
        }
        server.onXInteraction = { [weak self] event in
            await MainActor.run { self?.pet.receiveXInteraction(event) }
        }
        server.onPet = { [weak self] command in
            try await MainActor.run {
                guard let self else { throw ControlError("app_unavailable", status: "503 Service Unavailable") }
                if let command { try self.pet.apply(command) }
                return self.pet.status
            }
        }
        server.onEnvironmentUpdate = { [weak self] payload in
            await MainActor.run {
                guard let self = self else { return ["ok": false] }
                guard payload.sky_mode != nil || payload.weather != nil || payload.interior_lighting != nil else {
                    return ["ok": false, "error": "Provide at least one environment setting."]
                }
                if let sky = payload.sky_mode, CircadianMode(rawValue: sky) == nil {
                    return ["ok": false, "error": "Invalid sky_mode: " + sky]
                }
                if let weather = payload.weather, weather != "auto", WeatherCondition(rawValue: weather) == nil {
                    return ["ok": false, "error": "Invalid weather: " + weather]
                }
                if let interior = payload.interior_lighting, InteriorLightingMode(rawValue: interior) == nil {
                    return ["ok": false, "error": "Invalid interior_lighting: " + interior]
                }
                if let skyRaw = payload.sky_mode, let sky = CircadianMode(rawValue: skyRaw) {
                    self.circadian.setMode(sky)
                }
                if let weatherRaw = payload.weather {
                    if weatherRaw == "auto" {
                        self.weatherService.setMode(.auto)
                    } else if let cond = WeatherCondition(rawValue: weatherRaw) {
                        self.weatherService.setMode(.manual(cond))
                    }
                }
                if let interiorRaw = payload.interior_lighting,
                   let interior = InteriorLightingMode(rawValue: interiorRaw) {
                    self.circadian.setInteriorLightingMode(interior)
                }
                self.menuBar?.rebuildMenu()
                return self.currentStatusSnapshot()
            }
        }
        server.onWallpaper = { [weak self] enabled in
            try await MainActor.run {
                guard let self else { throw ControlError("app_unavailable") }
                try self.setWallpaper(enabled)
                return self.currentStatusSnapshot()
            }
        }
        server.onAudio = { [weak self] enabled in
            try await MainActor.run {
                guard let self else { throw ControlError("app_unavailable") }
                self.player.audioEnabled = enabled
                self.menuBar?.rebuildMenu()
                return self.currentStatusSnapshot()
            }
        }
        server.onMode = { [weak self] enabled in
            try await MainActor.run {
                guard let self, let menuBar = self.menuBar else {
                    throw ControlError("app_unavailable", status: "503 Service Unavailable")
                }
                try menuBar.setLayered(enabled)
                return self.currentStatusSnapshot()
            }
        }
        server.onSnapshot = { [weak self] in
            try await MainActor.run {
                guard let layer = self?.player.character else { throw ControlError("No character layer") }
                return try layer.snapshot()
            }
        }
        server.onStatusQuery = { [weak self] in
            await MainActor.run {
                self?.currentStatusSnapshot() ?? ["ok": true]
            }
        }
        server.onListPacks = { [weak self] in
            await MainActor.run {
                self?.listPacksResponse() ?? ["ok": false, "error": "app_unavailable"]
            }
        }
        server.onActivatePack = { [weak self] payload in
            try await MainActor.run {
                guard let self = self else {
                    throw ControlError("app_unavailable", status: "503 Service Unavailable")
                }
                return try self.activatePack(payload)
            }
        }
        server.onBGM = { [weak self] payload in
            try await MainActor.run {
                guard let self = self else {
                    throw ControlError("app_unavailable", status: "503 Service Unavailable")
                }
                let result = try self.bgm.control(payload)
                self.menuBar?.rebuildMenu()
                return result
            }
        }
        server.start()
    }

    private func showWallpaperIfReady() {
        guard player.enabled, activePackURL != nil, windowController == nil else { return }
        windowController = DesktopWallpaperWindowController(player: player)
        circadian.startUpdating()
        weatherService.start()
        bgm.enabled = true
    }

    private func setWallpaper(_ enabled: Bool) throws {
        guard player.enabled != enabled else { return }
        if !enabled {
            windowController?.hide()
            windowController = nil
            bgm.enabled = false
            weatherService.stop()
            circadian.stop()
        }
        try player.setEnabled(enabled, lighting: circadian)
        powerManager?.updateAvailability()
        showWallpaperIfReady()
        menuBar?.rebuildMenu()
    }

    private func currentStatusSnapshot() -> [String: Any] {
        [
            "ok": true,
            "app": "AgentLiveWallpaper",
            "state": player.currentState,
            "agent": player.currentAgent ?? "",
            "wallpaper_enabled": player.enabled,
            "wallpaper_visible": windowController?.isVisible ?? false,
            "layered": player.layered,
            "classic_available": player.classicAvailable,
            "characterRect": player.characterRect.map {
                ["x": $0.minX, "y": $0.minY, "width": $0.width, "height": $0.height] as Any
            } ?? NSNull(),
            "layered_active": player.character != nil,
            "audio_enabled": player.audioEnabled,
            "audio_playing": player.character?.audioPlaying ?? false,
            "playback": player.character?.status ?? [:],
            "pet": pet.status,
            "fps": player.layered ? 24 : player.fpsOption.rawValue,
            "sky_mode": circadian.mode.rawValue,
            "sky_phase": circadian.currentPhaseDescription(),
            "weather_mode": weatherService.mode.storageValue,
            "weather": weatherService.effectiveCondition.rawValue,
            "interior_lighting": circadian.interiorLightingMode.rawValue,
            "interior_lighting_resolved": circadian.resolvedInteriorMode().rawValue,
            "paused": player.isPaused,
            "bgm_playing": bgm.isPlaying,
            "activePack": activePackSlug.map { $0 as Any } ?? NSNull(),
            "activePath": activePackURL.map { $0.path as Any } ?? NSNull()
        ]
    }

    func applicationWillTerminate(_ notification: Notification) {
        pet.stop()
        watcher.stop()
        xBrowserWatcher.stop()
        server.stop()
        weatherService.stop()
        circadian.stop()
        bgm.stop()
        player.pause()
    }

    private func applyPack(at url: URL, slug: String? = nil) throws {
        try player.loadPack(at: url, lighting: circadian)
        activePackURL = url
        activePackSlug = slug ?? url.lastPathComponent
        if player.layered && UserDefaults.standard.object(forKey: SeamlessWallpaperPlayer.modeKey) == nil {
            UserDefaults.standard.set(true, forKey: SeamlessWallpaperPlayer.modeKey)
        }
        showWallpaperIfReady()
        UserDefaults.standard.set(url.path, forKey: "last_pack_path")
        UserDefaults.standard.set(activePackSlug, forKey: "last_pack_slug")
        menuBar?.rebuildMenu()
    }

    private func loadPack(at url: URL) {
        do {
            try applyPack(at: url)
        } catch {
            NSLog("[AppDelegate] Failed to load pack at %@: %@", url.path, error.localizedDescription)
        }
    }

    private func resolveDefaultPackURL() -> URL? {
        let fm = FileManager.default
        var candidates: [URL] = []

        // Remember the last activated pack. When nothing is saved, or the saved
        // pack is still the old default office_2k_v1, prefer angel_office_v1 if installed.
        let savedSlug = UserDefaults.standard.string(forKey: "last_pack_slug")
        let savedPath = UserDefaults.standard.string(forKey: "last_pack_path")
        let savedIsOldDefault = savedSlug == nil || savedSlug == "office_2k_v1" ||
            (savedPath.map { URL(fileURLWithPath: $0).lastPathComponent == "office_2k_v1" } ?? true)
        let angelOffice = fm.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/AgentLiveWallpaper/packs/angel_office_v1")
        if savedIsOldDefault, fm.fileExists(atPath: angelOffice.appendingPathComponent("pack.json").path) ||
            fm.fileExists(atPath: angelOffice.appendingPathComponent("STATE_MACHINE.json").path) {
            return angelOffice
        }
        if !savedIsOldDefault, let savedPath {
            let saved = URL(fileURLWithPath: savedPath)
            if fm.fileExists(atPath: saved.appendingPathComponent("pack.json").path) ||
                fm.fileExists(atPath: saved.appendingPathComponent("STATE_MACHINE.json").path) {
                return saved
            }
        }

        // The first native upgrade selects the new office even from an older saved pack.
        let office = "packs/office_2k_v1"
        let local = URL(fileURLWithPath: fm.currentDirectoryPath).appendingPathComponent(office)
        let native = [Bundle.main.resourceURL?.appendingPathComponent(office), local]
            .compactMap { $0 }.first { fm.fileExists(atPath: DeskPose.stretch.movie($0).path) }
        if UserDefaults.standard.object(forKey: SeamlessWallpaperPlayer.modeKey) == nil, let native {
            return native
        }
        if let savedPath = UserDefaults.standard.string(forKey: "last_pack_path") {
            let saved = URL(fileURLWithPath: savedPath)
            let manifest = try? JSONDecoder().decode(PackManifest.self, from: Data(contentsOf: saved.appendingPathComponent("pack.json")))
            if saved.lastPathComponent == "office_2k_v1", manifest?.id == "office_2k_v1",
               let bundled = native,
               fm.fileExists(atPath: bundled.appendingPathComponent("layered/room_clean_2k.jpg").path) {
                candidates.append(bundled)
            }
            candidates.append(saved)
        }
        if let resURL = Bundle.main.resourceURL {
            candidates.append(resURL.appendingPathComponent("packs/office_2k_v1"))
        }
        let cwd = URL(fileURLWithPath: fm.currentDirectoryPath)
        candidates.append(cwd.appendingPathComponent("packs/office_2k_v1"))

        let execDir = URL(fileURLWithPath: CommandLine.arguments[0]).deletingLastPathComponent()
        candidates.append(execDir.appendingPathComponent("packs/office_2k_v1"))
        candidates.append(execDir.appendingPathComponent("../Resources/packs/office_2k_v1").standardized)

        return candidates.first { fm.fileExists(atPath: $0.appendingPathComponent("STATE_MACHINE.json").path) }
    }
}


// MARK: - Local MCP control
extension AppDelegate {
    private func canonicalURL(_ url: URL) -> URL {
        url.standardizedFileURL.resolvingSymlinksInPath()
    }

    private func packRoots() -> [(url: URL, source: String)] {
        let fm = FileManager.default
        var roots: [(url: URL, source: String)] = []
        let installed = fm.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/AgentLiveWallpaper/packs", isDirectory: true)
        roots.append((url: installed, source: "installed"))

        if let resources = Bundle.main.resourceURL {
            roots.append((url: resources.appendingPathComponent("packs", isDirectory: true), source: "bundled"))
        }
        let cwd = URL(fileURLWithPath: fm.currentDirectoryPath, isDirectory: true)
        roots.append((url: cwd.appendingPathComponent("packs", isDirectory: true), source: "repository"))

        let executable = (Bundle.main.executableURL ?? URL(fileURLWithPath: CommandLine.arguments[0]))
        var directory = canonicalURL(executable).deletingLastPathComponent()
        roots.append((url: directory.appendingPathComponent("packs", isDirectory: true), source: "bundled"))
        // Support running the executable directly from a SwiftPM build directory.
        for _ in 0..<5 {
            let package = directory.appendingPathComponent("Package.swift")
            if fm.fileExists(atPath: package.path) {
                roots.append((url: directory.appendingPathComponent("packs", isDirectory: true), source: "repository"))
                break
            }
            let parent = directory.deletingLastPathComponent()
            if parent.path == directory.path { break }
            directory = parent
        }

        var seen = Set<String>()
        var result: [(url: URL, source: String)] = []
        for root in roots {
            let url = canonicalURL(root.url)
            var isDirectory: ObjCBool = false
            guard fm.fileExists(atPath: url.path, isDirectory: &isDirectory), isDirectory.boolValue,
                  seen.insert(url.path).inserted else { continue }
            result.append((url: url, source: root.source))
        }
        return result
    }

    private func fileType(_ url: URL) -> FileAttributeType? {
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: url.path) else { return nil }
        return attrs[.type] as? FileAttributeType
    }

    private func regularFileExists(_ url: URL) -> Bool {
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: url.path),
              (attrs[.type] as? FileAttributeType) == .typeRegular,
              let size = attrs[.size] as? NSNumber else { return false }
        return size.int64Value > 0
    }

    private func requirePackFile(_ root: URL, _ relative: String) throws {
        guard !relative.isEmpty, !relative.hasPrefix("/"), !relative.contains("\\"),
              !relative.components(separatedBy: "/").contains("..") else {
            throw ControlError("Invalid pack-relative path: \(relative)")
        }
        let file = root.appendingPathComponent(relative)
        guard regularFileExists(file) else {
            throw ControlError("Missing or empty pack file: \(relative)")
        }
    }

    func listPacksResponse() -> [String: Any] {
        let fm = FileManager.default
        var packs: [[String: Any]] = []
        let activePath = activePackURL.map { canonicalURL($0).path }

        for root in packRoots() {
            let entries = (try? fm.contentsOfDirectory(
                at: root.url,
                includingPropertiesForKeys: nil,
                options: [.skipsHiddenFiles]
            )) ?? []
            for entry in entries.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) {
                guard fileType(entry) == .typeDirectory else { continue }
                let dir = canonicalURL(entry)
                if WallpaperAssets.isPet(dir) { continue }
                var item: [String: Any] = [
                    "slug": entry.lastPathComponent,
                    "path": dir.path,
                    "source": root.source,
                    "complete": false,
                    "active": activePath == dir.path
                ]
                do {
                    try requirePackFile(dir, "pack.json")
                    try requirePackFile(dir, "STATE_MACHINE.json")
                    let manifest = try JSONDecoder().decode(
                        PackManifest.self,
                        from: Data(contentsOf: dir.appendingPathComponent("pack.json"))
                    )
                    let machine = try JSONDecoder().decode(
                        StateMachineConfig.self,
                        from: Data(contentsOf: dir.appendingPathComponent("STATE_MACHINE.json"))
                    )
                    item["id"] = manifest.id
                    item["name"] = manifest.name
                    item["version"] = manifest.version
                    _ = try manifest.layered?.resolved()
                    let classic = WallpaperAssets.hasClassic(dir, machine)
                    if !classic {
                        guard !WallpaperAssets.containsMP4(dir) else { throw ControlError("Incomplete classic clips") }
                        try WallpaperAssets.checkLayers(dir)
                    }
                    item["complete"] = machine.states["idle"] != nil
                    item["classic"] = classic
                } catch {
                    item["error"] = error.localizedDescription
                }
                packs.append(item)
            }
        }

        var response: [String: Any] = ["ok": true, "packs": packs]
        response["activePack"] = activePackSlug.map { $0 as Any } ?? NSNull()
        response["active_pack"] = activePackSlug.map { $0 as Any } ?? NSNull()
        response["activePath"] = activePath.map { $0 as Any } ?? NSNull()
        return response
    }

    private func validSlug(_ slug: String) -> Bool {
        let bytes = Array(slug.utf8)
        guard !bytes.isEmpty, bytes.count <= 64 else { return false }
        func alphanumeric(_ byte: UInt8) -> Bool {
            (byte >= 97 && byte <= 122) || (byte >= 48 && byte <= 57)
        }
        guard alphanumeric(bytes[0]) else { return false }
        return bytes.allSatisfy { alphanumeric($0) || $0 == 45 || $0 == 95 }
    }

    private func validatePackForActivation(_ root: URL) throws -> PackManifest {
        let fm = FileManager.default
        guard fileType(root) == .typeDirectory else {
            throw ControlError("Pack directory does not exist or is a symbolic link: \(root.path)", status: "404 Not Found")
        }

        var enumerationError: Error?
        guard let enumerator = fm.enumerator(
            at: root,
            includingPropertiesForKeys: nil,
            options: [],
            errorHandler: { _, error in
                enumerationError = error
                return false
            }
        ) else {
            throw ControlError("Cannot read pack directory: \(root.path)")
        }
        while let item = enumerator.nextObject() as? URL {
            let type = fileType(item)
            guard type == .typeRegular || type == .typeDirectory else {
                throw ControlError("Packs may only contain regular files and directories: \(item.lastPathComponent)")
            }
        }
        if let error = enumerationError { throw error }

        try requirePackFile(root, "pack.json")
        try requirePackFile(root, "STATE_MACHINE.json")
        let manifestData = try Data(contentsOf: root.appendingPathComponent("pack.json"))
        let manifest = try JSONDecoder().decode(PackManifest.self, from: manifestData)
        let machine = try JSONDecoder().decode(
            StateMachineConfig.self,
            from: Data(contentsOf: root.appendingPathComponent("STATE_MACHINE.json"))
        )
        let requiredStrings = [
            manifest.id, manifest.name, manifest.version, manifest.aspectRatio,
            manifest.stateMachine, manifest.defaultState
        ]
        guard requiredStrings.allSatisfy({ !$0.isEmpty }),
              manifest.resolution.count == 2,
              manifest.resolution.allSatisfy({ $0 > 0 }),
              manifest.nativeFps > 0 else {
            throw ControlError("Invalid pack.json metadata.")
        }
        let hasLayers = fm.fileExists(atPath: root.appendingPathComponent("layered").path)
        let classic = !hasLayers || WallpaperAssets.containsMP4(root)
        guard !WallpaperAssets.isPet(root), manifest.stateMachine == "STATE_MACHINE.json",
              manifest.clipsDir == "clips" || (!classic && manifest.clipsDir == nil) else {
            throw ControlError("Pack must use STATE_MACHINE.json and clips/.")
        }
        let states = Set(manifest.states)
        guard !states.isEmpty, states.count == manifest.states.count,
              states == Set(machine.states.keys),
              states.contains("idle"), states.contains(manifest.defaultState) else {
            throw ControlError("Pack states are invalid or do not match STATE_MACHINE.json.")
        }
        _ = try manifest.layered?.resolved()
        if hasLayers {
            try WallpaperAssets.checkLayers(root)
            for pose in DeskPose.allCases { try requirePackFile(root, "layered/" + pose.clip + ".mov") }
        }
        for state in machine.states.values where classic {
            guard let file = state.file, file.hasPrefix("clips/"), file.hasSuffix(".mp4") else {
                throw ControlError("State must reference clips/*.mp4")
            }
            try requirePackFile(root, file)
            let handle = try FileHandle(forReadingFrom: root.appendingPathComponent(file))
            defer { try? handle.close() }
            let header = try handle.read(upToCount: 12) ?? Data()
            guard header.count == 12, String(data: Data(header.dropFirst(4).prefix(4)), encoding: .ascii) == "ftyp" else {
                throw ControlError("Not an MP4 file: \(file)")
            }
        }

        let raw = (try JSONSerialization.jsonObject(with: manifestData)) as? [String: Any] ?? [:]
        let layered = (raw["layeredWindowSkySupported"] as? Bool) == true ||
            (raw["weatherEffectsSupported"] as? Bool) == true ||
            fm.fileExists(atPath: root.appendingPathComponent("skies").path) ||
            fm.fileExists(atPath: root.appendingPathComponent("masks/window_glass_mask.png").path)
        var images = hasLayers ? WallpaperAssets.maps : []
        if layered && (classic || fm.fileExists(atPath: root.appendingPathComponent("skies").path)) {
            if classic { images += ["masks/window_glass_mask.png"] }
            images += ["dawn", "day", "sunset", "night"].map { "skies/sky_\($0).jpg" }
        }
        if classic && (raw["prebakedRaytracedLighting"] as? Bool) == true {
            images += ["lighting/lights_on_add.png", "lighting/lights_off_mul.png"]
        }
        for relative in images {
            try requirePackFile(root, relative)
            guard NSImage(contentsOf: root.appendingPathComponent(relative)) != nil else {
                throw ControlError("Cannot decode pack image: \(relative)")
            }
        }
        return manifest
    }

    func activatePack(_ payload: PackActivationPayload) throws -> [String: Any] {
        guard payload.slug != nil || payload.path != nil else {
            throw ControlError("Provide slug or path.", status: "400 Bad Request")
        }
        if let slug = payload.slug, !validSlug(slug) {
            throw ControlError("Invalid pack slug.", status: "400 Bad Request")
        }

        let roots = packRoots()
        let directory: URL
        if let path = payload.path {
            guard !path.isEmpty else {
                throw ControlError("path must not be empty.", status: "400 Bad Request")
            }
            let expanded = (path as NSString).expandingTildeInPath
            guard expanded.hasPrefix("/") else {
                throw ControlError("path must be an absolute directory path.", status: "400 Bad Request")
            }
            let requested = URL(fileURLWithPath: expanded).standardizedFileURL
            guard fileType(requested) != .typeSymbolicLink else {
                throw ControlError("Pack directory must not be a symbolic link.")
            }
            directory = canonicalURL(requested)
            let parent = canonicalURL(requested.deletingLastPathComponent()).path
            guard roots.contains(where: { $0.url.path == parent }) else {
                throw ControlError("Pack must be located in a bundled, repository, or installed packs directory.")
            }
            if let slug = payload.slug, requested.lastPathComponent != slug {
                throw ControlError("slug does not match the pack directory.", status: "400 Bad Request")
            }
        } else {
            let slug = payload.slug ?? ""
            let candidates = roots.map { $0.url.appendingPathComponent(slug, isDirectory: true) }
            guard let found = candidates.first(where: { fileType($0) == .typeDirectory }) else {
                throw ControlError("Pack not found: \(slug)", status: "404 Not Found")
            }
            directory = canonicalURL(found)
        }

        // Validate everything before changing the currently playing wallpaper.
        let manifest = try validatePackForActivation(directory)
        try applyPack(at: directory, slug: directory.lastPathComponent)
        return [
            "ok": true,
            "activated": true,
            "slug": directory.lastPathComponent,
            "activePack": directory.lastPathComponent,
            "active_pack": directory.lastPathComponent,
            "id": manifest.id,
            "name": manifest.name,
            "path": directory.path,
            "state": player.currentState
        ]
    }
}
