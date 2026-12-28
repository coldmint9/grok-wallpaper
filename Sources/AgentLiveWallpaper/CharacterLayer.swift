import AVFoundation
import CoreImage
import QuartzCore
import Metal

enum DeskPose: String, CaseIterable {
    case idle, working, thinking, celebrate, stretch

    var oneShot: Bool { self == .stretch || self == .celebrate }
    var frameCount: Int {
        switch self {
        case .idle: return 126
        case .stretch: return 214
        case .thinking: return 212
        case .working: return 121
        case .celebrate: return 145
        }
    }

    init?(state: String) {
        switch state {
        case "working", "active", "searching", "loading", "writing", "listening", "waking": self = .working
        case "cheer", "done", "completed": self = .celebrate
        default: self.init(rawValue: state)
        }
    }

    var clip: String {
        switch self {
        case .stretch: return "desk_stretch"
        case .idle: return "desk_idle_loop"
        case .working: return "desk_typing_focused"
        case .thinking: return "desk_thinking_crossed"
        case .celebrate: return "desk_done_cheer"
        }
    }

    var title: String {
        switch self {
        case .stretch: return "伸懒腰 · 一次后返回休息"
        case .idle: return "休息 · 循环"
        case .working: return "专注打字 · 循环"
        case .thinking: return "翘腿思考 · 循环"
        case .celebrate: return "完成欢呼 · 一次后返回休息"
        }
    }

    func movie(_ directory: URL) -> URL { directory.appendingPathComponent("layered/\(clip).mov") }
    func png(_ directory: URL, _ index: Int) -> URL {
        directory.appendingPathComponent("layered/\(clip)/" + String(format: "frame_%04d.png", index))
    }

    func still(_ directory: URL, index: Int) throws -> CIImage {
        let url = movie(directory)
        if FileManager.default.fileExists(atPath: url.path) {
            let generator = AVAssetImageGenerator(asset: AVURLAsset(url: url))
            generator.requestedTimeToleranceBefore = .zero
            generator.requestedTimeToleranceAfter = .zero
            let frame = try generator.copyCGImage(at: CMTime(value: Int64(index), timescale: 24), actualTime: nil)
            return CIImage(cgImage: frame)
        }
        guard let image = CIImage(contentsOf: png(directory, index)) else { throw ControlError("Missing \(clip)") }
        return image
    }
}

/// A paused item supplies frame zero without advancing the successor's clock.
@MainActor
private final class DeskClip {
    let pose: DeskPose
    let agent: String?
    let directory: URL
    let player: AVPlayer?
    private let output: AVPlayerItemVideoOutput?
    private let now: () -> Double
    private var endObserver: NSObjectProtocol?
    private var ended = false
    private var primed = false
    private var offset = 0.0
    private var started: Double?
    private var elapsed = 0.0
    var failed: Bool {
        if player?.currentItem?.status == .failed || player?.status == .failed { return true }
        let running = elapsed + (started.map { now() - $0 } ?? 0)
        return !ended && running > Double(pose.frameCount) / 24 + 1
    }
    private var lastIndex = -1
    private(set) var frame: CIImage?

    init(_ pose: DeskPose, agent: String?, directory: URL, now: @escaping () -> Double) {
        self.now = now
        self.pose = pose
        self.agent = agent
        self.directory = directory
        let url = pose.movie(directory)
        if FileManager.default.fileExists(atPath: url.path) {
            let item = AVPlayerItem(url: url)
            item.preferredForwardBufferDuration = 0.5
            let video = AVPlayerItemVideoOutput(pixelBufferAttributes: [
                kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
                kCVPixelBufferMetalCompatibilityKey as String: true
            ])
            video.suppressesPlayerRendering = true
            item.add(video)
            output = video
            let p = AVPlayer(playerItem: item)
            p.actionAtItemEnd = .pause
            p.isMuted = true
            p.automaticallyWaitsToMinimizeStalling = false
            player = p
            endObserver = NotificationCenter.default.addObserver(
                forName: .AVPlayerItemDidPlayToEndTime, object: item, queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated { self?.ended = true }
            }
        } else {
            // Lossless fallback for builds made without access to VideoToolbox.
            player = nil
            output = nil
        }
    }

    deinit {
        if let endObserver { NotificationCenter.default.removeObserver(endObserver) }
        player?.replaceCurrentItem(with: nil)
    }

    var time: Double {
        player?.currentTime().seconds ?? (offset + (started.map { now() - $0 } ?? 0))
    }

    // Sample before pulling again so the final decoded frame gets one display tick.
    var displayedLastFrame: Bool { lastIndex == pose.frameCount - 1 }

    var remaining: Double {
        if ended || failed { return 0 }
        let duration = player?.currentItem?.duration.seconds ?? Double(pose.frameCount) / 24
        return (duration.isFinite ? duration : Double(pose.frameCount) / 24) - time
    }

    func play() {
        guard started == nil, !(remaining <= 0) else { return }
        started = now()
        player?.play()
    }

    func pause() {
        if let started { elapsed += now() - started }
        offset = time
        started = nil
        player?.pause()
    }

    func pull() {
        if let player, let output {
            if !primed, started == nil, player.status == .readyToPlay {
                primed = true
                player.preroll(atRate: 1) { _ in }
            }
            let t = player.currentTime()
            var pts = CMTime.invalid
            if output.hasNewPixelBuffer(forItemTime: t),
               let pixel = output.copyPixelBuffer(forItemTime: t, itemTimeForDisplay: &pts) {
                frame = CIImage(cvPixelBuffer: pixel)
                if pts.isNumeric { lastIndex = Int((pts.seconds * 24).rounded()) }
            }
        } else {
            let index = min(pose.frameCount - 1, Int(time * 24))
            guard index != lastIndex, let image = CIImage(contentsOf: pose.png(directory, index)) else { return }
            frame = image
            lastIndex = index
        }
    }
}

/// No display dependencies. The lossless path also provides a deterministic test clock.
@MainActor
final class DeskPlayback {
    private let directory: URL
    private let now: () -> Double
    private var current: DeskClip
    private var next: DeskClip?
    private typealias Request = (pose: DeskPose, agent: String?)
    private var requests: [Request] = []
    private var waitingSince: Double?
    private var interrupt = false
    private var outgoing: DeskClip?
    private var frozenSource: CIImage?
    private var fading: Bool { outgoing != nil || frozenSource != nil }
    var blend: Double {
        guard fading else { return 1 }
        let t = min(1, max(0, current.time / 0.5))
        return t * t * (3 - 2 * t)
    }
    private(set) var failures = 0
    var resolution: [Int] {
        guard let size = current.frame?.extent.size else { return [] }
        return [Int(size.width), Int(size.height)]
    }
    var time: Double { current.time }
    var queued: [String] { requests.map { $0.pose.rawValue } }
    private(set) var loops = 0
    var changed: ((String, String?) -> Void)?
    var looped: ((Int, DeskPose) -> Void)?
    var pose: DeskPose { current.pose }
    var source: String { current.player == nil ? "png" : "hevc" }

    init(directory: URL, now: @escaping () -> Double = CACurrentMediaTime) {
        self.directory = directory
        self.now = now
        current = DeskClip(.idle, agent: nil, directory: directory, now: now)
    }

    func play() {
        current.play()
        outgoing?.play()
    }
    func pause() {
        outgoing?.pause()
        waitingSince = nil
        current.pause()
    }

    func request(_ pose: DeskPose, agent: String?) {
        // Retain explicit one-shots in order. Only the latest sustained state matters.
        if requests.last?.pose == pose || (requests.isEmpty && current.pose == pose) { return }
        let previousTarget = requests.first?.pose
        if requests.last?.pose.oneShot == false { requests.removeLast() }
        if requests.last?.pose != pose && (!requests.isEmpty || current.pose != pose) {
            requests.append((pose, agent))
        }
        // An idle request lets a one-shot finish. Work already queued behind
        // a one-shot also waits, but a fresh action can interrupt it.
        if previousTarget != requests.first?.pose {
            interrupt = !requests.isEmpty && (!current.pose.oneShot || pose != .idle)
        }
        prepareSuccessor()
    }

    private func prepareSuccessor() {
        let fallback: Request = current.pose.oneShot ? (.idle, nil) : (current.pose, current.agent)
        let target = requests.first ?? fallback
        guard next?.pose != target.pose else { return }
        next = DeskClip(target.pose, agent: target.agent, directory: directory, now: now)
        waitingSince = nil
    }

    private func renderedFrame() -> CIImage? {
        guard let target = current.frame, fading else { return current.frame }
        let amount = blend
        if amount >= 1 {
            outgoing = nil
            frozenSource = nil
            return target
        }
        outgoing?.pull()
        guard let source = frozenSource ?? outgoing?.frame else { return target }
        return Self.dissolve(source, target, amount)
    }

    // Interpolate premultiplied RGBA together before lighting and placement.
    static func dissolve(_ source: CIImage, _ target: CIImage, _ amount: Double) -> CIImage {
        return source.applyingFilter("CIDissolveTransition", parameters: [
            kCIInputTargetImageKey: target, kCIInputTimeKey: amount
        ])
    }

    func advance() -> CIImage? {
        let remaining = current.remaining
        let boundary = current.displayedLastFrame || remaining <= 0.000001
        if !boundary { current.pull() }
        if next == nil && remaining <= 2 { prepareSuccessor() }
        guard let incoming = next else { return renderedFrame() }
        if incoming.frame == nil { incoming.pull() }
        guard boundary || interrupt else { return renderedFrame() }

        // Keep presenting the current image until frame zero is decoded.
        // Never run the successor's clock to fill an empty buffer.
        if incoming.frame == nil && !incoming.failed {
            let start = waitingSince ?? now()
            waitingSince = start
            if now() - start < 1 { return renderedFrame() }
        }
        if requests.first?.pose == incoming.pose { requests.removeFirst() }
        next = nil
        waitingSince = nil
        guard incoming.frame != nil, !incoming.failed else {
            failures += 1
            incoming.pause()
            if requests.isEmpty { requests.append((.idle, nil)) }
            prepareSuccessor()
            interrupt = true
            return renderedFrame()
        }
        interrupt = false
        if current.failed { failures += 1 }
        let previous = current.pose
        let dissolve = previous != incoming.pose &&
            (!boundary || previous == .working || incoming.pose == .working)
        // Retarget a fade from its visible composite without stacking live players.
        let snapshot = dissolve && fading ? renderedFrame() : nil
        frozenSource = snapshot
        outgoing = dissolve && snapshot == nil ? current : nil
        if outgoing == nil { current.pause() }
        current = incoming
        current.play()
        if previous == current.pose {
            loops += 1
            looped?(loops, current.pose)
        } else {
            changed?(current.pose.rawValue, current.agent)
        }
        if !requests.isEmpty { prepareSuccessor() }
        return renderedFrame()
    }
}

@MainActor
final class CharacterLayer {
    let layer = CAMetalLayer()
    let renderer: OfficeLighting
    private let queue: MTLCommandQueue
    private let playback: DeskPlayback
    private var timer: Timer?
    private var audio: AVAudioPlayer?
    private var fadingAudio: AVAudioPlayer?
    private var outgoingVolume: Float = 0
    private let directory: URL
    var audioEnabled = false { didSet { syncAudio() } }
    var audioPlaying: Bool { audio?.isPlaying == true || fadingAudio?.isPlaying == true }
    private var rendered = 0
    var status: [String: Any] {
        ["clip": playback.pose.clip + ".mov", "resolution": playback.resolution,
         "loops": playback.loops, "rendered_frames": rendered, "failed_frames": failed,
         "decode_failures": playback.failures, "queued": playback.queued,
         "audio": (audio ?? fadingAudio)?.url?.lastPathComponent ?? "", "audio_playing": audioPlaying]
    }

    private func syncAudio(transition: Bool = false) {
        fadingAudio?.stop()
        fadingAudio = nil
        if transition && playback.blend < 1 {
            outgoingVolume = audio?.volume ?? 0
            fadingAudio = audio
        } else {
            audio?.stop()
        }
        audio = nil
        guard audioEnabled, timer != nil else { return }
        let name: String
        switch playback.pose {
        case .working: name = "typing_loop"
        case .celebrate: name = "cheer_clap"
        default: return
        }
        do {
            let sound = try AVAudioPlayer(contentsOf: directory.appendingPathComponent("layered/audio/\(name).m4a"))
            let position = playback.time
            guard position.isFinite, sound.duration > 0 else { return }
            if playback.pose == .working {
                sound.numberOfLoops = -1
                sound.currentTime = position.truncatingRemainder(dividingBy: sound.duration)
            } else {
                guard position < sound.duration else { return }
                sound.currentTime = position
            }
            sound.volume = Float(playback.blend)
            if sound.play() { audio = sound }
        } catch { NSLog("Action audio unavailable: %@", error.localizedDescription) }
    }

    private var frames = 0
    private var failed = 0
    private var since = CACurrentMediaTime()
    private var weatherElapsed = 0.0
    private var weatherStart = 0.0
    private var lastImage: CIImage?
    var changed: ((String, String?) -> Void)?
    private static let diagnostics = CommandLine.arguments.contains("--layered-diagnostics")
    private static let artifacts = URL(fileURLWithPath: "/Users/mint/workspace/grok-wallpaper/artifacts")

    init(directory: URL, renderer: OfficeLighting) throws {
        guard let queue = renderer.device.makeCommandQueue(), let room = renderer.room else {
            throw ControlError("Cannot create Metal queue or load room")
        }
        self.directory = directory
        self.renderer = renderer
        self.queue = queue
        playback = DeskPlayback(directory: directory)
        layer.isOpaque = false
        layer.device = renderer.device
        layer.framebufferOnly = false
        layer.maximumDrawableCount = 2
        layer.pixelFormat = .bgra8Unorm
        layer.colorspace = OfficeLighting.space
        layer.drawableSize = room.extent.size
        layer.contentsGravity = .resizeAspectFill
        layer.zPosition = 3
        playback.changed = { [weak self] state, agent in
            self?.log("state=\(state)")
            self?.syncAudio(transition: true)
            self?.changed?(state, agent)
        }
        playback.looped = { [weak self] count, pose in
            self?.log("loop=\(count) state=\(pose.rawValue)")
        }
        log("state=idle source=\(playback.source)")
    }

    func layout(bounds: CGRect, contentsScale: CGFloat) {
        layer.frame = bounds
        layer.contentsScale = contentsScale
        // Keep the render target at room resolution regardless of desktop point size.
        if let room = renderer.room { layer.drawableSize = room.extent.size }
    }

    func pause() {
        if timer != nil { weatherElapsed += CACurrentMediaTime() - weatherStart }
        timer?.invalidate()
        timer = nil
        playback.pause()
        syncAudio()
    }

    func resume() {
        guard timer == nil else { return }
        since = CACurrentMediaTime()
        weatherStart = since
        frames = 0
        playback.play()
        let clock = Timer(timeInterval: 1.0/24, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { autoreleasepool { self?.tick() } }
        }
        RunLoop.main.add(clock, forMode: .common)
        timer = clock
        syncAudio()
    }

    func request(_ pose: DeskPose, agent: String?) {
        playback.request(pose, agent: agent)
    }

    private func tick() {
        guard let character = playback.advance() else { return }
        let volume = Float(playback.blend)
        audio?.volume = volume
        fadingAudio?.volume = outgoingVolume * (1 - volume)
        if volume == 1 {
            fadingAudio?.stop()
            fadingAudio = nil
        }
        // Weather advances on the existing 24 Hz playback clock, even on held frames.
        let elapsed = weatherElapsed + (CACurrentMediaTime() - weatherStart)
        guard let image = renderer.composite(character, elapsed: elapsed), let buffer = queue.makeCommandBuffer(),
              let drawable = layer.nextDrawable() else { failed += 1; return }
        renderer.context.render(image, to: drawable.texture, commandBuffer: buffer,
                                bounds: image.extent, colorSpace: OfficeLighting.space)
        buffer.present(drawable)
        buffer.addCompletedHandler { [weak self] result in
            let completed = result.status == .completed
            Task { @MainActor in
                guard let self else { return }
                if completed {
                    self.rendered += 1
                    self.frames += 1
                    if Self.diagnostics { self.lastImage = image }
                } else {
                    self.failed += 1
                }
            }
        }
        buffer.commit()
        if Self.diagnostics {
            let now = CACurrentMediaTime()
            if now - since >= 5 {
                log("state=\(playback.pose.rawValue) frames=\(frames) fps=\(Double(frames)/(now-since)) loops=\(playback.loops) failed=\(failed)")
                frames = 0
                since = now
            }
        }
    }

    private func log(_ text: String) {
        guard Self.diagnostics else { return }
        try? FileManager.default.createDirectory(at: Self.artifacts, withIntermediateDirectories: true)
        let url = Self.artifacts.appendingPathComponent("layered.log")
        if !FileManager.default.fileExists(atPath: url.path) { FileManager.default.createFile(atPath: url.path, contents: nil) }
        guard let handle = try? FileHandle(forWritingTo: url) else { return }
        defer { try? handle.close() }
        _ = try? handle.seekToEnd()
        try? handle.write(contentsOf: Data("\(Date()) \(text)\n".utf8))
    }

    func snapshot() throws -> String {
        guard let image = lastImage else { throw ControlError("Enable --layered-diagnostics and wait for a rendered frame") }
        let file = Self.artifacts.appendingPathComponent("live-\(playback.pose.rawValue)-\(UUID()).png")
        try renderer.context.writePNGRepresentation(of: image, to: file, format: .RGBA8, colorSpace: OfficeLighting.space)
        return file.path
    }
}
