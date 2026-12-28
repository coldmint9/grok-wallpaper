import AppKit
import AVFoundation
import QuartzCore

/// The visible item is never rewound. Both players render over a persistent still.
@MainActor
final class SeamlessWallpaperPlayer {
    let containerLayer = CALayer()

    private let playerA = AVPlayer()
    private let playerB = AVPlayer()
    private let layerA = AVPlayerLayer()
    private let layerB = AVPlayerLayer()

    private var activeIsA = true
    private var packDirectory: URL?
    private var lighting: OfficeLighting?
    private(set) var character: CharacterLayer?
    private(set) var enabled = UserDefaults.standard.object(forKey: "wallpaper.enabled") as? Bool ?? true
    private(set) var layered = false
    static let modeKey = "wallpaper.native34.layered"
    var audioEnabled = UserDefaults.standard.bool(forKey: "wallpaper.actionAudio") {
        didSet {
            UserDefaults.standard.set(audioEnabled, forKey: "wallpaper.actionAudio")
            character?.audioEnabled = audioEnabled
        }
    }

    private(set) var classicAvailable = false
    private(set) var characterRect: CGRect?
    var layeredAvailable: Bool {
        guard let packDirectory else { return false }
        return Self.hasRoom(packDirectory)
    }

    private static func hasRoom(_ directory: URL) -> Bool {
        FileManager.default.fileExists(atPath: directory.appendingPathComponent("layered/room_clean_2k.jpg").path)
    }

    func toggleLayer(lighting: CircadianLightingController) throws {
        guard let packDirectory else { return }
        try loadPack(at: packDirectory, lighting: lighting, useLayered: !layered)
        UserDefaults.standard.set(layered, forKey: Self.modeKey)
    }

    private var config: StateMachineConfig?

    private(set) var currentState: String = "idle"
    private(set) var currentAgent: String?
    private(set) var isPaused: Bool = false
    private(set) var fpsOption: FPSOption = .fps24

    private let backingLayer = CALayer()
    private typealias Request = (state: String, agent: String?)
    private var pendingStates: [Request] = []
    private var requested: Request?
    private var preparing = false
    private var retiring = false
    private var durationObservation: NSKeyValueObservation?
    private var boundary: (player: AVPlayer, token: Any)?
    private var endObserver: NSObjectProtocol?
    private var readinessTask: Task<Void, Never>?
    private var playbackGeneration = 0

    var onStateChanged: ((String, String?) -> Void)?

    init() {
        isPaused = !enabled
        configurePlayers()
        if let savedFps = FPSOption(rawValue: UserDefaults.standard.integer(forKey: "preferred_fps")) {
            fpsOption = savedFps
        }
    }

    deinit {
        readinessTask?.cancel()
        if let boundary { boundary.player.removeTimeObserver(boundary.token) }
        if let endObserver { NotificationCenter.default.removeObserver(endObserver) }
    }

    private func configurePlayers() {
        backingLayer.zPosition = 0
        backingLayer.contentsGravity = .resizeAspectFill
        containerLayer.addSublayer(backingLayer)
        containerLayer.masksToBounds = true

        for (player, layer) in [(playerA, layerA), (playerB, layerB)] {
            player.isMuted = true
            player.actionAtItemEnd = .pause
            player.automaticallyWaitsToMinimizeStalling = false
            layer.player = player
            layer.videoGravity = .resizeAspectFill
            layer.backgroundColor = nil
            layer.autoresizingMask = [.layerWidthSizable, .layerHeightSizable]
            containerLayer.addSublayer(layer)
        }

        layerA.opacity = 1.0
        layerB.opacity = 1.0
        layerA.zPosition = 2
        layerB.zPosition = 1
    }

    func layout(bounds: CGRect) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        containerLayer.frame = bounds
        backingLayer.frame = bounds
        character?.layout(bounds: bounds, contentsScale: NSScreen.main?.backingScaleFactor ?? 1)
        layerA.frame = bounds
        layerB.frame = bounds
        CATransaction.commit()
    }

    func loadPack(at directory: URL, lighting controller: CircadianLightingController, useLayered: Bool? = nil) throws {
        let smURL = directory.appendingPathComponent("STATE_MACHINE.json")
        let data = try Data(contentsOf: smURL)
        let decoded = try JSONDecoder().decode(StateMachineConfig.self, from: data)
        let initialState = decoded.states["idle"] != nil ? "idle" : (decoded.states.keys.sorted().first ?? "idle")
        let preferred = useLayered ?? (UserDefaults.standard.object(forKey: Self.modeKey) as? Bool ?? true)
        guard !WallpaperAssets.isPet(directory) else { throw ControlError("Select pet packs in Pet Settings.") }
        let classic = WallpaperAssets.hasClassic(directory, decoded)
        let layered = (preferred || !classic) && Self.hasRoom(directory)
        guard classic || layered else { throw ControlError("Missing classic clips and layered room.") }
        let manifestURL = directory.appendingPathComponent("pack.json")
        var placement = CharacterPlacement()
        if layered {
            try WallpaperAssets.checkLayers(directory)
            if FileManager.default.fileExists(atPath: manifestURL.path) {
                let manifest = try JSONDecoder().decode(PackManifest.self, from: Data(contentsOf: manifestURL))
                placement = try manifest.layered?.resolved() ?? CharacterPlacement()
            }
        }
        guard enabled else {
            // Keep event resolution and menu configuration available without opening media.
            packDirectory = directory
            config = decoded
            classicAvailable = classic
            characterRect = nil
            self.layered = layered
            return
        }
        let renderer = OfficeLighting(directory: directory, layered: layered, placement: placement)
        let still: CGImage
        let replacement: CharacterLayer?
        var resolvedRect: CGRect?
        if layered {
            guard let renderer, let room = renderer.room else { throw ControlError("Layered room requires Metal and lightmaps") }
            controller.applyScene(to: renderer)
            let idle = try DeskPose.idle.still(directory, index: 0)
            resolvedRect = placement.fittedRect(idle.extent.size, in: room.extent.size)
            guard let output = renderer.composite(idle),
                  let image = renderer.context.createCGImage(output, from: room.extent)
            else { throw ControlError("Cannot render initial character") }
            still = image
            replacement = try CharacterLayer(directory: directory, renderer: renderer)
        } else {
            replacement = nil
            guard let file = decoded.states[initialState]?.file else { throw ControlError("Missing initial state") }
            let generator = AVAssetImageGenerator(asset: AVURLAsset(url: directory.appendingPathComponent(file)))
            generator.appliesPreferredTrackTransform = true
            generator.maximumSize = CGSize(width: 2560, height: 1440)
            generator.requestedTimeToleranceBefore = .zero
            generator.requestedTimeToleranceAfter = .zero
            let frame = try generator.copyCGImage(at: .zero, actualTime: nil)
            if let renderer {
                controller.applyScene(to: renderer)
                let source = CIImage(cgImage: frame)
                still = renderer.render(source).flatMap { renderer.context.createCGImage($0, from: source.extent) } ?? frame
            } else {
                still = frame
            }
        }

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        clearMedia()
        self.layered = layered
        classicAvailable = classic
        characterRect = resolvedRect
        character = replacement
        character?.audioEnabled = audioEnabled
        layerA.isHidden = layered
        layerB.isHidden = layered
        backingLayer.contents = still
        defer { CATransaction.commit() }

        controller.configurePack(renderer: renderer)
        lighting = controller.renderer
        self.packDirectory = directory
        self.config = decoded
        if let character {
            character.changed = { [weak self] state, agent in
                self?.currentState = state
                self?.currentAgent = agent
                self?.onStateChanged?(state, agent)
            }
            character.layout(bounds: containerLayer.bounds, contentsScale: NSScreen.main?.backingScaleFactor ?? 1)
            containerLayer.addSublayer(character.layer)
            character.changed?("idle", nil)
            if !isPaused { character.resume() }
            return
        }
        guard let item = makePlayerItem(for: initialState) else { throw ControlError("Missing initial clip") }
        currentState = initialState
        currentAgent = nil
        activePlayer.replaceCurrentItem(with: item)
        observeActive(item)
        if !isPaused { activePlayer.play() }
        onStateChanged?(currentState, currentAgent)
    }

    private func clearMedia() {
        playbackGeneration += 1
        readinessTask?.cancel()
        clearActiveObservers()
        pendingStates.removeAll()
        requested = nil
        preparing = false
        retiring = false
        character?.pause()
        character?.layer.removeFromSuperlayer()
        character = nil
        layerA.isHidden = true
        layerB.isHidden = true
        backingLayer.contents = nil
        for player in [playerA, playerB] {
            player.pause()
            player.replaceCurrentItem(with: nil)
        }
        lighting = nil
    }

    func setEnabled(_ value: Bool, lighting controller: CircadianLightingController) throws {
        guard value != enabled else { return }
        if value {
            guard let packDirectory else { throw ControlError("No wallpaper pack selected") }
            enabled = true
            do {
                try loadPack(at: packDirectory, lighting: controller, useLayered: layered)
            } catch {
                enabled = false
                throw error
            }
        } else {
            enabled = false
            pause()
            clearMedia()
            controller.configurePack(renderer: nil)
            currentState = "idle"
            currentAgent = nil
        }
        UserDefaults.standard.set(value, forKey: "wallpaper.enabled")
    }

    func setFPS(_ option: FPSOption) {
        guard option != fpsOption else { return }
        fpsOption = option
        UserDefaults.standard.set(option.rawValue, forKey: "preferred_fps")
        // Use the selected variant on the next hub without restarting an action.
        if let requested { enqueue(requested) }
    }

    func handleAgentEvent(_ payload: AgentEventPayload) -> String? {
        guard let config = config else { return nil }
        guard let resolved = StateResolver.resolveState(from: payload, config: config) else {
            return nil
        }
        let target = !layered && resolved == "stretch" && config.states["stretch"] == nil ? "waking" : resolved
        guard layered ? DeskPose(state: target) != nil : config.states[target] != nil else { return nil }
        transition(to: target, agent: payload.agent ?? payload.source)
        return layered ? DeskPose(state: target)?.rawValue : resolved
    }

    func transition(to state: String, agent: String? = nil) {
        guard enabled else { return }
        if let character {
            if let pose = DeskPose(state: state) { character.request(pose, agent: agent) }
            return
        }
        guard let config = config, config.states[state] != nil else { return }
        // Keep one-shots in order and collapse superseded sustained states.
        if pendingStates.last?.state == state { return }
        if let last = pendingStates.last, config.states[last.state]?.loopable == true {
            pendingStates.removeLast()
        }
        if pendingStates.last?.state != state && (!pendingStates.isEmpty || state != currentState) {
            pendingStates.append((state, agent))
        }
        // A request in the final half second can still replace a preloaded loop.
        if requested != nil || activeEnded { prepareSuccessor() }
    }

    func pause() {
        guard !isPaused else { return }
        isPaused = true
        character?.pause()
        playerA.pause()
        playerB.pause()
    }

    func resume() {
        guard enabled, isPaused else { return }
        isPaused = false
        if let character { character.resume(); return }
        // play() on an ended item can implicitly rewind it.
        if !activeEnded { activePlayer.play() }
        if !preparing { prepareIfNeeded() }
    }

    func availableStates() -> [String] {
        if layered { return DeskPose.allCases.map(\.rawValue) }
        guard let config = config else { return [] }
        let preferredOrder = ["waking", "idle", "listening", "thinking", "searching", "loading", "working", "writing", "celebrate"]
        let existing = preferredOrder.filter { config.states[$0] != nil }
        let extras = config.states.keys.filter { !existing.contains($0) }.sorted()
        return existing + extras
    }

    func stateDescription(_ state: String) -> String {
        if layered { return DeskPose(state: state)?.title ?? state }
        return config?.states[state]?.description ?? state
    }

    // MARK: - Private Playback & Seamless Swap

    private func clipURL(for state: String) -> URL? {
        guard let packDirectory = packDirectory,
              let file = config?.states[state]?.file else { return nil }

        // If user selected 30/60/120fps and pre-baked variant exists (via scripts/bake-fps.sh), prefer it
        if let variantDir = fpsOption.prebakedDirName {
            let fileName = URL(fileURLWithPath: file).lastPathComponent
            let variantURL = packDirectory.appendingPathComponent(variantDir).appendingPathComponent(fileName)
            if FileManager.default.fileExists(atPath: variantURL.path) {
                return variantURL
            }
        }
        let nativeURL = packDirectory.appendingPathComponent(file)
        return FileManager.default.fileExists(atPath: nativeURL.path) ? nativeURL : nil
    }

    private func makePlayerItem(for state: String) -> AVPlayerItem? {
        guard let url = clipURL(for: state) else { return nil }
        let asset = AVURLAsset(url: url, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
        let item = AVPlayerItem(asset: asset)
        if let lighting {
            item.videoComposition = AVVideoComposition(asset: asset) { request in
                let frame = request.sourceImage
                let output = lighting.render(frame) ?? frame
                request.finish(with: output, context: lighting.context)
            }
        }
        // Tight forward buffer keeps memory ~40-60MB even at 2K
        item.preferredForwardBufferDuration = 1.5
        return item
    }

    private var activePlayer: AVPlayer { activeIsA ? playerA : playerB }
    private var standbyPlayer: AVPlayer { activeIsA ? playerB : playerA }
    private var activeEnded = false

    private func clearActiveObservers() {
        durationObservation = nil
        if let boundary { boundary.player.removeTimeObserver(boundary.token) }
        boundary = nil
        if let endObserver { NotificationCenter.default.removeObserver(endObserver) }
        endObserver = nil
        activeEnded = false
    }

    private func observeActive(_ item: AVPlayerItem) {
        // Item identity remains stable while rapid requests replace only the standby item.
        durationObservation = item.observe(\.duration, options: [.initial, .new]) { [weak self] item, _ in
            Task { @MainActor [weak self] in
                guard let self, self.activePlayer.currentItem === item,
                      self.boundary == nil, item.duration.seconds.isFinite else { return }
                let time = CMTime(seconds: max(0.5, item.duration.seconds - 0.5), preferredTimescale: 600)
                let player = self.activePlayer
                let token = player.addBoundaryTimeObserver(forTimes: [NSValue(time: time)], queue: .main) { [weak self] in
                    Task { @MainActor [weak self] in
                        guard let self, self.activePlayer.currentItem === item else { return }
                        self.prepareSuccessor()
                    }
                }
                self.boundary = (player, token)
                if player.currentTime() >= time { self.prepareSuccessor() }
            }
        }
        // Fallback if the boundary was missed during sleep or duration was unavailable.
        endObserver = NotificationCenter.default.addObserver(
            forName: .AVPlayerItemDidPlayToEndTime, object: item, queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, self.activePlayer.currentItem === item else { return }
                self.activeEnded = true
                self.prepareSuccessor()
            }
        }
    }

    private func prepareSuccessor() {
        guard enabled else { return }
        let definition = config?.states[currentState]
        let finishedWork = currentState == "celebrate" && currentAgent == "grok-bot"
        let successor = finishedWork || definition?.loopable == false ? "idle" : currentState
        let next = pendingStates.first ?? (successor, successor == currentState ? currentAgent : nil)
        guard requested?.state != next.state else { return }
        enqueue(next)
    }

    private func enqueue(_ next: Request) {
        guard clipURL(for: next.state) != nil else { return }
        requested = next
        // Never recycle the outgoing player during its 150 ms safety interval.
        guard !retiring else { return }
        playbackGeneration += 1
        readinessTask?.cancel()
        if preparing {
            standbyPlayer.pause()
            standbyPlayer.replaceCurrentItem(with: nil)
            preparing = false
        }
        prepareIfNeeded()
    }

    private func prepareIfNeeded() {
        guard !isPaused, !retiring, !preparing, let next = requested,
              let item = makePlayerItem(for: next.state) else { return }
        preparing = true
        let generation = playbackGeneration
        let player = standbyPlayer
        let layer = activeIsA ? layerB : layerA
        player.replaceCurrentItem(with: item)
        // Decode frame zero while the active player finishes its full clip.

        readinessTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                guard let self, self.playbackGeneration == generation, player.currentItem === item else { return }
                if item.status == .failed {
                    NSLog("Cannot pre-roll %@: %@", next.state, item.error?.localizedDescription ?? "unknown error")
                    player.replaceCurrentItem(with: nil)
                    self.preparing = false
                    self.requested = nil
                    if self.pendingStates.first?.state == next.state { self.pendingStates.removeFirst() }
                    if next.state != "idle" { self.enqueue(("idle", nil)) }
                    return
                }
                if !self.isPaused, self.activeEnded {
                    if player.rate == 0 { player.play() }
                    if layer.isReadyForDisplay, player.currentTime() > .zero {
                        self.promote(next)
                        return
                    }
                }
                try? await Task.sleep(nanoseconds: self.isPaused ? 250_000_000 : 10_000_000)
            }
        }
    }

    private func promote(_ next: Request) {
        clearActiveObservers()
        let oldPlayer = activePlayer
        let oldLayer = activeIsA ? layerA : layerB
        let standbyLayer = activeIsA ? layerB : layerA
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        standbyLayer.zPosition = 2
        oldLayer.zPosition = 1
        CATransaction.commit()

        activeIsA.toggle()
        preparing = false
        requested = nil
        retiring = true
        let generation = playbackGeneration
        DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(150)) { [weak self] in
            guard let self, self.playbackGeneration == generation, self.standbyPlayer === oldPlayer else { return }
            oldPlayer.pause()
            oldPlayer.replaceCurrentItem(with: nil)
            self.retiring = false
            self.prepareIfNeeded()
        }
        if pendingStates.first?.state == next.state { pendingStates.removeFirst() }
        currentState = next.state
        currentAgent = next.agent
        if let item = activePlayer.currentItem { observeActive(item) }
        onStateChanged?(currentState, currentAgent)
    }
}
