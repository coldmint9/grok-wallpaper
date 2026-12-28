import AppKit
import AVFoundation
import QuartzCore

/// Dual-layer hardware-decoded VideoToolbox seamless wallpaper player.
/// Pre-rolls the next state clip on the standby AVPlayer and swaps via GPU opacity crossfade
/// with zero black flash, respecting STATE_MACHINE.json hub poses and loopability.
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
    private var config: StateMachineConfig?

    private(set) var currentState: String = "idle"
    private(set) var currentAgent: String?
    private(set) var isPaused: Bool = false
    private(set) var fpsOption: FPSOption = .fps24

    private var pendingState: String?
    private var standbyObservation: NSKeyValueObservation?
    private var endObservers: [NSObjectProtocol] = []
    private var playbackGeneration = 0

    var onStateChanged: ((String, String?) -> Void)?

    init() {
        configurePlayers()
        if let savedFps = FPSOption(rawValue: UserDefaults.standard.integer(forKey: "preferred_fps")) {
            fpsOption = savedFps
        }
    }

    deinit {
        for obs in endObservers {
            NotificationCenter.default.removeObserver(obs)
        }
    }

    private func configurePlayers() {
        containerLayer.backgroundColor = NSColor.black.cgColor
        containerLayer.masksToBounds = true

        for (player, layer) in [(playerA, layerA), (playerB, layerB)] {
            player.isMuted = true
            player.actionAtItemEnd = .none
            player.automaticallyWaitsToMinimizeStalling = false
            layer.player = player
            layer.videoGravity = .resizeAspectFill
            layer.backgroundColor = NSColor.black.cgColor
            layer.autoresizingMask = [.layerWidthSizable, .layerHeightSizable]
            containerLayer.addSublayer(layer)
        }

        layerA.opacity = 1.0
        layerB.opacity = 0.0
        layerA.zPosition = 2
        layerB.zPosition = 1
    }

    func layout(bounds: CGRect) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        containerLayer.frame = bounds
        layerA.frame = bounds
        layerB.frame = bounds
        CATransaction.commit()
    }

    func loadPack(at directory: URL, lighting controller: CircadianLightingController) throws {
        let smURL = directory.appendingPathComponent("STATE_MACHINE.json")
        let data = try Data(contentsOf: smURL)
        let decoded = try JSONDecoder().decode(StateMachineConfig.self, from: data)
        let initialState = decoded.states["idle"] != nil ? "idle" : (decoded.states.keys.sorted().first ?? "idle")
        guard let initial = decoded.states[initialState],
              FileManager.default.fileExists(atPath: directory.appendingPathComponent(initial.file).path) else {
            throw ControlError("Cannot load pack: initial video clip is missing.")
        }
        playbackGeneration += 1
        pendingState = nil
        standbyObservation?.invalidate()
        standbyObservation = nil
        clearEndObservers()
        playerA.pause()
        playerB.pause()
        let standbyPlayer = activeIsA ? playerB : playerA
        standbyPlayer.replaceCurrentItem(with: nil)
        layerA.removeAllAnimations()
        layerB.removeAllAnimations()

        controller.configurePack(directory: directory)
        lighting = controller.renderer
        self.packDirectory = directory
        self.config = decoded
        playImmediately(state: initialState, agent: nil)
    }

    func setFPS(_ option: FPSOption) {
        guard option != fpsOption else { return }
        fpsOption = option
        UserDefaults.standard.set(option.rawValue, forKey: "preferred_fps")
        // Reload current clip if a pre-baked high-fps variant folder exists
        transition(to: currentState, agent: currentAgent, immediateCrossfade: true)
    }

    func handleAgentEvent(_ payload: AgentEventPayload) -> String? {
        guard let config = config else { return nil }
        guard let resolved = StateResolver.resolveState(from: payload, config: config) else {
            return nil
        }
        transition(to: resolved, agent: payload.agent ?? payload.source, immediateCrossfade: true)
        return resolved
    }

    func transition(to state: String, agent: String? = nil, immediateCrossfade: Bool = true) {
        guard let config = config, config.states[state] != nil else { return }
        currentAgent = agent

        if state == currentState && !immediateCrossfade {
            return
        }

        if immediateCrossfade {
            pendingState = nil
            crossfadeTo(state: state)
        } else {
            // Queue for exact hub-pose boundary at end of current clip
            pendingState = state
        }
    }

    func pause() {
        guard !isPaused else { return }
        isPaused = true
        playerA.pause()
        playerB.pause()
    }

    func resume() {
        guard isPaused else { return }
        isPaused = false
        let active = activeIsA ? playerA : playerB
        active.play()
    }

    func availableStates() -> [String] {
        guard let config = config else { return [] }
        let preferredOrder = ["waking", "idle", "listening", "thinking", "searching", "loading", "working", "writing", "celebrate"]
        let existing = preferredOrder.filter { config.states[$0] != nil }
        let extras = config.states.keys.filter { !existing.contains($0) }.sorted()
        return existing + extras
    }

    func stateDescription(_ state: String) -> String {
        config?.states[state]?.description ?? state
    }

    // MARK: - Private Playback & Seamless Swap

    private func clipURL(for state: String) -> URL? {
        guard let packDirectory = packDirectory,
              let def = config?.states[state] else { return nil }

        // If user selected 30/60/120fps and pre-baked variant exists (via scripts/bake-fps.sh), prefer it
        if let variantDir = fpsOption.prebakedDirName {
            let fileName = URL(fileURLWithPath: def.file).lastPathComponent
            let variantURL = packDirectory.appendingPathComponent(variantDir).appendingPathComponent(fileName)
            if FileManager.default.fileExists(atPath: variantURL.path) {
                return variantURL
            }
        }
        let nativeURL = packDirectory.appendingPathComponent(def.file)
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

    private func playImmediately(state: String, agent: String?) {
        guard let item = makePlayerItem(for: state) else { return }
        clearEndObservers()
        let activePlayer = activeIsA ? playerA : playerB
        let activeLayer = activeIsA ? layerA : layerB
        let standbyLayer = activeIsA ? layerB : layerA

        activePlayer.replaceCurrentItem(with: item)
        attachEndObserver(to: item, state: state)

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        activeLayer.opacity = 1.0
        activeLayer.zPosition = 2
        standbyLayer.opacity = 0.0
        standbyLayer.zPosition = 1
        CATransaction.commit()

        currentState = state
        currentAgent = agent
        if !isPaused {
            activePlayer.play()
        }
        onStateChanged?(currentState, currentAgent)
    }

    private func crossfadeTo(state: String) {
        guard let nextItem = makePlayerItem(for: state) else { return }

        let standbyPlayer = activeIsA ? playerB : playerA
        let standbyLayer = activeIsA ? layerB : layerA
        let oldPlayer = activeIsA ? playerA : playerB
        let oldLayer = activeIsA ? layerA : layerB

        playbackGeneration += 1
        let generation = playbackGeneration
        standbyObservation?.invalidate()
        standbyPlayer.replaceCurrentItem(with: nextItem)

        let crossfadeDuration = config?.seamless?.recommended_crossfade_s ?? 0.45

        standbyObservation = nextItem.observe(\.status, options: [.new, .initial]) { [weak self] item, _ in
            guard item.status == .readyToPlay else { return }
            Task { @MainActor [weak self] in
                guard let self = self, self.playbackGeneration == generation,
                      standbyPlayer.currentItem === item else { return }
                self.standbyObservation?.invalidate()
                self.standbyObservation = nil

                self.clearEndObservers()
                self.attachEndObserver(to: item, state: state)

                if !self.isPaused {
                    standbyPlayer.seek(to: .zero)
                    standbyPlayer.play()
                }

                // GPU-only opacity crossfade between standbyLayer and oldLayer (zero black flash)
                CATransaction.begin()
                CATransaction.setAnimationDuration(crossfadeDuration)
                CATransaction.setAnimationTimingFunction(CAMediaTimingFunction(name: .easeInEaseOut))
                CATransaction.setCompletionBlock { [weak self] in
                    guard let self = self, self.playbackGeneration == generation else { return }
                    oldPlayer.pause()
                    oldPlayer.replaceCurrentItem(with: nil)
                    oldLayer.zPosition = 1
                    standbyLayer.zPosition = 2
                    _ = self
                }
                standbyLayer.zPosition = 3
                standbyLayer.opacity = 1.0
                oldLayer.opacity = 0.0
                CATransaction.commit()

                self.activeIsA.toggle()
                self.currentState = state
                self.onStateChanged?(self.currentState, self.currentAgent)
            }
        }
    }

    private func clearEndObservers() {
        for obs in endObservers {
            NotificationCenter.default.removeObserver(obs)
        }
        endObservers.removeAll()
    }

    private func attachEndObserver(to item: AVPlayerItem, state: String) {
        let generation = playbackGeneration
        let obs = NotificationCenter.default.addObserver(
            forName: .AVPlayerItemDidPlayToEndTime,
            object: item,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self = self, self.playbackGeneration == generation else { return }
                // 1. If a state transition is queued, swap seamlessly at hub-pose boundary
                if let next = self.pendingState {
                    self.pendingState = nil
                    self.crossfadeTo(state: next)
                    return
                }
                // 2. Non-loopable one-shot states (waking / celebrate) flow back into idle
                if let def = self.config?.states[state], !def.loopable {
                    let fallback = def.transitions_to?.first ?? "idle"
                    self.crossfadeTo(state: fallback)
                    return
                }
                // 3. Seamless loop on active player
                let activePlayer = self.activeIsA ? self.playerA : self.playerB
                activePlayer.seek(to: .zero, toleranceBefore: .zero, toleranceAfter: .zero) { [weak self] _ in
                    Task { @MainActor [weak self] in
                        guard let self = self, self.playbackGeneration == generation else { return }
                        if !self.isPaused {
                            activePlayer.play()
                        }
                    }
                }
            }
        }
        endObservers.append(obs)
    }
}
