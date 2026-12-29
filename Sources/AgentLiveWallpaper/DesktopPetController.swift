import AppKit
import AVFoundation

enum PetSize: String, CaseIterable, Decodable {
    case small, medium, large, xl
    var width: CGFloat {
        switch self {
        case .small: return 220
        case .medium: return 300
        case .large: return 380
        case .xl: return 460
        }
    }
}

enum PetMovement: String, Decodable { case follow, roam, stay }

enum PetDirection: String, Decodable { case left, right }

struct PetCommand: Decodable {
    var pack: String?
    var enabled: Bool?
    var state: String?
    var size: PetSize?
    var clickThrough: Bool?
    var movementMode: PetMovement?
    var click: Bool?
    var poke: Bool?
    var simulatedCursorX: CGFloat?
    var clearSimulatedCursor: Bool?
    // Legacy API aliases.
    var draggable: Bool?
    var roaming: Bool?
    var direction: PetDirection?
    var auto: Bool?
    var resetPosition: Bool?
}

private enum PetPose: String, CaseIterable {
    case idle, walk_cycle, crouch, thinking, working, speaking, celebrating

    case pet_dock_sit, pet_wall_lean, pet_working_read, pet_working_notes, pet_browse_x, pet_x_like

    static let workPool: [PetPose] = [.working, .pet_working_read, .pet_working_notes]

    var sustained: Bool {
        switch self {
        case .pet_dock_sit, .pet_wall_lean, .pet_working_read, .pet_working_notes, .pet_browse_x: return true
        default: return false
        }
    }

    var start: PetSegment { PetSegment(self, sustained ? .enter : .single) }

    init?(event: String) {
        switch event.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "walk", "walking": self = .walk_cycle
        case "listening", "user_message", "on_user_message", "input", "prompt": self = .speaking
        case "writing", "searching", "loading", "waking", "active": self = .working
        case "cheer", "celebrate", "done", "completed", "task.completed", "task_completed", "task completed":
            self = .celebrating
        case let name: self.init(rawValue: name)
        }
    }
}

private struct PetSegment: Equatable {
    enum Part: String { case single, enter, loop, exit }
    let pose: PetPose
    let part: Part

    init(_ pose: PetPose, _ part: Part) {
        self.pose = pose
        self.part = part
    }

    var filename: String {
        pose.rawValue + (part == .single ? "" : "_" + part.rawValue) + ".mov"
    }

    static func segments(of pose: PetPose) -> [PetSegment] {
        pose.sustained ? [pose.start, PetSegment(pose, .loop), PetSegment(pose, .exit)] : [pose.start]
    }

    static let required = PetPose.allCases.flatMap { segments(of: $0) }

    // Only the seven core clips are mandatory. Extended three-part actions and
    // pet_x_like are optional; a pack without them falls back to a core pose.
    static let core: [PetSegment] = [PetPose.idle, .walk_cycle, .crouch, .thinking, .working, .speaking, .celebrating]
        .map { PetSegment($0, .single) }
    static let extended: [PetSegment] = required.filter { !core.contains($0) }
}

private final class PetPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
    // Keep the seated pet partly below the Dock's top edge instead of letting
    // AppKit push the panel back above the Dock.
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }
}

private final class PetView: NSView {
    let sprite = CALayer()
    var onDragStart: (() -> Void)?
    var onDrop: (() -> Void)?
    var onClick: (() -> Void)?
    private var press: (point: NSPoint, origin: NSPoint)?
    private var dragging = false
    var tracking: Bool { press != nil }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func mouseDown(with event: NSEvent) {
        guard let window, !window.ignoresMouseEvents else { return }
        press = (window.convertPoint(toScreen: event.locationInWindow), window.frame.origin)
    }

    override func mouseDragged(with event: NSEvent) {
        guard let press, let window else { return }
        let point = window.convertPoint(toScreen: event.locationInWindow)
        let dx = point.x - press.point.x, dy = point.y - press.point.y
        guard dragging || hypot(dx, dy) >= 5 else { return }
        if !dragging { onDragStart?() }
        dragging = true
        window.setFrameOrigin(NSPoint(x: press.origin.x + dx, y: press.origin.y + dy))
    }

    override func mouseUp(with event: NSEvent) {
        guard tracking else { return }
        mouseDragged(with: event)
        let clicked = !dragging
        cancelTracking()
        if clicked { onClick?() }
    }

    func cancelTracking() {
        press = nil
        if dragging {
            dragging = false
            onDrop?()
        }
    }

    func faceLeft(_ left: Bool) {
        let scale: CGFloat = left ? -1 : 1
        guard sprite.transform.m11 != scale else { return }
        let turn = CABasicAnimation(keyPath: "transform.scale.x")
        turn.fromValue = sprite.presentation()?.transform.m11 ?? sprite.transform.m11
        turn.toValue = scale
        turn.duration = 0.16
        turn.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        sprite.transform = CATransform3DMakeScale(scale, 1, 1)
        sprite.add(turn, forKey: "turn")
    }
}

// The image provider owns the locked BGRA storage. Sample it without copying
// a full video frame on every mouse poll, including during the turn animation.
private struct PetFrame {
    let image: CGImage
    let pixels: UnsafeRawPointer

    func contains(_ point: NSPoint, in bounds: NSRect, scaleX: CGFloat) -> Bool {
        guard bounds.contains(point), abs(scaleX) > 0.001 else { return false }
        let u = 0.5 + (point.x - bounds.midX) / (bounds.width * scaleX)
        guard u >= 0 && u < 1 else { return false }
        let x = Int(u * CGFloat(image.width))
        let y = image.height - 1 - Int((point.y - bounds.minY) / bounds.height * CGFloat(image.height))
        guard x < image.width, y >= 0, y < image.height else { return false }
        return withExtendedLifetime(image) {
            pixels.load(fromByteOffset: y * image.bytesPerRow + x * 4 + 3, as: UInt8.self) >= 32
        }
    }
}

// Preroll a paused successor. The visible layer owns its last image independently
// of either player, including during a late decode or an interrupted transition.
@MainActor
private final class PetClip {
    let segment: PetSegment
    var pose: PetPose { segment.pose }
    var duration: Double { player.currentItem?.duration.seconds ?? .nan }
    let player: AVPlayer
    private let output = AVPlayerItemVideoOutput(pixelBufferAttributes: [
        kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA
    ])
    private var primed = false
    private(set) var first: PetFrame?
    private(set) var invalid = 0
    private(set) var ended = false
    private var observer: NSObjectProtocol?
    private var fps: Double = 24
    private(set) var frameCount = 0

    /// Index of the frame currently on screen, used to look up per-frame walk speeds.
    var frameIndex: Int {
        let t = player.currentTime().seconds
        guard t.isFinite, frameCount > 0 else { return 0 }
        return min(frameCount - 1, max(0, Int((t * fps).rounded(.down))))
    }

    private func loadTiming() {
        guard frameCount == 0, let item = player.currentItem else { return }
        if let track = item.asset.tracks(withMediaType: .video).first, track.nominalFrameRate > 1 {
            fps = Double(track.nominalFrameRate)
        }
        let d = item.duration.seconds
        if d.isFinite, d > 0 { frameCount = max(1, Int((d * fps).rounded())) }
    }

    init(_ segment: PetSegment, directory: URL) {
        self.segment = segment
        let item = AVPlayerItem(url: directory.appendingPathComponent(segment.filename))
        item.preferredForwardBufferDuration = 0.5
        output.suppressesPlayerRendering = true
        item.add(output)
        player = AVPlayer(playerItem: item)
        player.isMuted = true
        player.automaticallyWaitsToMinimizeStalling = false
        player.actionAtItemEnd = .pause
        observer = NotificationCenter.default.addObserver(forName: .AVPlayerItemDidPlayToEndTime,
            object: item, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.ended = true }
        }
    }

    deinit {
        if let observer { NotificationCenter.default.removeObserver(observer) }
        player.replaceCurrentItem(with: nil)
    }

    func prepare() {
        guard first == nil, player.status == .readyToPlay else { return }
        loadTiming()
        if !primed {
            primed = true
            player.preroll(atRate: 1) { _ in }
        }
        first = pull(at: .zero)
    }

    func play() {
        first = nil
        player.play()
    }

    func pull(at time: CMTime) -> PetFrame? {
        guard output.hasNewPixelBuffer(forItemTime: time),
              let pixel = output.copyPixelBuffer(forItemTime: time, itemTimeForDisplay: nil) else { return nil }
        guard let image = Self.image(pixel) else { invalid += 1; return nil }
        return image
    }

    // Probe just the first decoded frame on selection, never during directory scans.
    static func validate(_ directory: URL) throws {
        var size: CGSize?
        for segment in PetSegment.core + PetSegment.extended {
            let url = directory.appendingPathComponent(segment.filename)
            let attrs = try? FileManager.default.attributesOfItem(atPath: url.path)
            if attrs == nil && PetSegment.extended.contains(segment) { continue }
            guard attrs?[.type] as? FileAttributeType == .typeRegular else {
                throw ControlError("Missing or non-regular pet clip: " + url.lastPathComponent)
            }
            let asset = AVURLAsset(url: url)
            guard let track = asset.tracks(withMediaType: .video).first,
                  track.hasMediaCharacteristic(.containsAlphaChannel),
                  let format = track.formatDescriptions.first,
                  CMFormatDescriptionGetMediaSubType(format as! CMFormatDescription) == kCMVideoCodecType_HEVC,
                  track.naturalSize.width * 16 == track.naturalSize.height * 9,
                  size == nil || size == track.naturalSize,
                  let reader = try? AVAssetReader(asset: asset) else {
                throw ControlError("Expected matching 9:16 HEVC with alpha: " + url.lastPathComponent)
            }
            size = track.naturalSize
            let output = AVAssetReaderTrackOutput(track: track, outputSettings: [
                kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA
            ])
            guard reader.canAdd(output) else { throw ControlError("Unsupported pet clip: " + url.lastPathComponent) }
            reader.add(output)
            defer { reader.cancelReading() }
            guard reader.startReading(), let sample = output.copyNextSampleBuffer(),
                  let pixel = CMSampleBufferGetImageBuffer(sample), image(pixel) != nil else {
                throw ControlError("Cannot decode transparent first frame: " + url.lastPathComponent)
            }
        }
    }

    // Wrap the decoded BGRA directly. Keep the buffer locked until Core Animation
    // releases the provider. Never multiply the encoded alpha a second time.
    private static func image(_ pixel: CVPixelBuffer) -> PetFrame? {
        guard CVPixelBufferGetPixelFormatType(pixel) == kCVPixelFormatType_32BGRA,
              CVPixelBufferLockBaseAddress(pixel, .readOnly) == kCVReturnSuccess else { return nil }
        var transferred = false
        defer { if !transferred { CVPixelBufferUnlockBaseAddress(pixel, .readOnly) } }
        guard let base = CVPixelBufferGetBaseAddress(pixel) else { return nil }
        let w = CVPixelBufferGetWidth(pixel), h = CVPixelBufferGetHeight(pixel)
        let row = CVPixelBufferGetBytesPerRow(pixel)
        // Reject empty, solid black and opaque rectangular decoder output.
        var clear = false, colored = false
        for y in stride(from: 0, to: h, by: 48) {
            let line = base.advanced(by: y * row).assumingMemoryBound(to: UInt8.self)
            for x in stride(from: 0, to: w * 4, by: 48 * 4) {
                if line[x+3] < 8 { clear = true }
                if line[x+3] > 200 && max(line[x], line[x+1], line[x+2]) > 24 { colored = true }
            }
            if clear && colored { break }
        }
        guard clear && colored else { return nil }
        let owner = Unmanaged.passRetained(pixel)
        guard let provider = CGDataProvider(dataInfo: owner.toOpaque(), data: base, size: row * h,
            releaseData: { info, _, _ in
                let buffer = Unmanaged<CVPixelBuffer>.fromOpaque(info!).takeRetainedValue()
                CVPixelBufferUnlockBaseAddress(buffer, .readOnly)
            }) else { owner.release(); return nil }
        transferred = true
        guard let image = CGImage(width: w, height: h, bitsPerComponent: 8, bitsPerPixel: 32,
            bytesPerRow: row, space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: [.byteOrder32Little, CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedFirst.rawValue)],
            provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent) else { return nil }
        return PetFrame(image: image, pixels: base)
    }
}

// Per-character walk profile stored in <pet-pack>/pet.json.
private struct PetPackConfig: Decodable {
    struct Walk: Decodable {
        var style: String?
        var facing: String?
        var speedRatio: Double?
        var minSpeedFactor: Double?
        var bobAmplitude: Double?
        var bobHz: Double?
        var frameSpeeds: [Double]?
    }
    struct Anchors: Decodable {
        var seatBottomRatio: Double?
        var wallPadding: Double?
    }
    var id: String?
    var name: String?
    var walk: Walk?
    var anchors: Anchors?
}

private struct PetWalkProfile {
    var style = "stride"
    var facingLeft = false
    // Horizontal travel in window heights per second at frame weight 1.0, so
    // stride length scales with the pet size automatically.
    var speedRatio = 264.0 / 1280.0
    var minSpeedFactor = 0.0
    var bobAmplitude = 0.0
    var bobHz = 0.0
    var frameSpeeds: [Double] = []
    var calibrated = false

    init() {}

    init(_ walk: PetPackConfig.Walk?) {
        guard let walk else { return }
        calibrated = true
        if let v = walk.style, ["stride", "glide", "hop"].contains(v) { style = v }
        facingLeft = walk.facing == "left"
        if let v = walk.speedRatio, v.isFinite, v > 0 { speedRatio = min(v, 2) }
        if let v = walk.minSpeedFactor, v.isFinite { minSpeedFactor = min(max(v, 0), 1.5) }
        if let v = walk.bobAmplitude, v.isFinite { bobAmplitude = min(max(v, 0), 0.2) }
        if let v = walk.bobHz, v.isFinite { bobHz = min(max(v, 0), 10) }
        if let v = walk.frameSpeeds, !v.isEmpty { frameSpeeds = v.map { $0.isFinite ? min(max($0, 0), 1.5) : 0 } }
    }

    /// Normalized horizontal velocity weight for the frame on screen.
    func weight(frame index: Int, count: Int) -> Double {
        var w: Double
        if !frameSpeeds.isEmpty {
            let i: Int
            if count > 0 && frameSpeeds.count != count {
                i = index * frameSpeeds.count / count
            } else {
                i = index
            }
            w = frameSpeeds[min(max(i, 0), frameSpeeds.count - 1)]
        } else {
            let phase = count > 0 ? Double(index) / Double(count) : 0
            switch style {
            case "glide": w = 0.85 + 0.15 * sin(2 * .pi * phase)
            case "hop": w = max(0, sin(2 * .pi * 2 * phase))
            default: w = 1
            }
        }
        guard w > 0.001 else { return 0 }
        return max(w, minSpeedFactor)
    }
}

@MainActor
final class DesktopPetController: NSObject {
    private static let builtin = "desktop_pet_v1"
    private static let customRoot = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Application Support/AgentLiveWallpaper/pet-packs")
    private var directory = Bundle.main.resourceURL!.appendingPathComponent("packs/desktop_pet_v1")
    private var packs: [String: URL] {
        let fm = FileManager.default
        let bundled = Bundle.main.resourceURL!.appendingPathComponent("packs/desktop_pet_v1")
        var result = [Self.builtin: fm.fileExists(atPath: bundled.path) ? bundled :
                      URL(fileURLWithPath: fm.currentDirectoryPath).appendingPathComponent("packs/desktop_pet_v1")]
        let entries = try? fm.contentsOfDirectory(at: Self.customRoot, includingPropertiesForKeys: [.isDirectoryKey],
                                                  options: .skipsHiddenFiles)
        for url in entries ?? [] {
            let slug = url.lastPathComponent
            guard slug != Self.builtin, slug.range(of: "^[a-z0-9][a-z0-9_-]{0,63}$", options: .regularExpression) != nil,
                  let attrs = try? fm.attributesOfItem(atPath: url.path),
                  attrs[.type] as? FileAttributeType == .typeDirectory else { continue }
            result[slug] = url
        }
        return result
    }

    private func selectPack(_ slug: String) throws {
        guard let url = packs[slug] else { throw ControlError("Unknown pet pack: " + slug) }
        try PetClip.validate(url)
        directory = url
        loadPetConfig()
        UserDefaults.standard.set(slug, forKey: "pet.pack")
        if enabled {
            // Keep the last displayed image until the new player is ready.
            current = nil
            pending = nil
            request(target, restart: true)
        }
    }
    private var panel: PetPanel?
    private var view: PetView?
    private var timer: Timer?
    private var current: PetClip?
    private var pending: PetClip?
    private var restartRequested = false
    // Seated contact line: the underside of the thighs in pet_dock_sit_loop is at
    // y≈650/1280 from the top, i.e. 630/1280 of the frame height above the bottom.
    // (The shoe soles end at 178/1280; aligning those put her feet on the Dock.)
    private static let seatBottomRatio: CGFloat = 630.0 / 1280
    private static let wallPadding: CGFloat = 100.0 / 720
    private var walkProfile = PetWalkProfile()
    private var packSeatBottomRatio: CGFloat?
    private var packWallPadding: CGFloat?
    private var seatBottomRatio: CGFloat { packSeatBottomRatio ?? Self.seatBottomRatio }
    private var wallPadding: CGFloat { packWallPadding ?? Self.wallPadding }
    private var bobPhase = 0.0
    private var bobEnvelope = 0.0
    private var lastWalkWeight = 0.0

    private func loadPetConfig() {
        walkProfile = PetWalkProfile()
        packSeatBottomRatio = nil
        packWallPadding = nil
        bobEnvelope = 0
        let url = directory.appendingPathComponent("pet.json")
        guard let data = try? Data(contentsOf: url) else { return }
        guard let config = try? JSONDecoder().decode(PetPackConfig.self, from: data) else {
            NSLog("Ignoring invalid pet.json in %@", directory.lastPathComponent)
            return
        }
        walkProfile = PetWalkProfile(config.walk)
        if let v = config.anchors?.seatBottomRatio, v > 0, v < 1 { packSeatBottomRatio = CGFloat(v) }
        if let v = config.anchors?.wallPadding, v >= 0, v < 1 { packWallPadding = CGFloat(v) }
    }

    private func clipExists(_ segment: PetSegment) -> Bool {
        FileManager.default.fileExists(atPath: directory.appendingPathComponent(segment.filename).path)
    }

    private func poseAvailable(_ pose: PetPose) -> Bool {
        PetSegment.segments(of: pose).allSatisfy(clipExists)
    }

    /// Extended poses missing from this pack map to the nearest core pose.
    private func resolved(_ pose: PetPose) -> PetPose {
        if poseAvailable(pose) { return pose }
        switch pose {
        case .pet_working_read, .pet_working_notes: return .working
        case .pet_x_like: return .celebrating
        case .pet_dock_sit, .pet_wall_lean, .pet_browse_x: return .idle
        default: return pose
        }
    }
    private var anchored: PetPose?
    private var wallSide = PetDirection.right
    private var browseDeadline: Double?
    private var resumeBrowse = false
    // True from the first X browse/like event until X is left (or the browse
    // deadline lapses). While set, Grok Bot activity must not steal the pose.
    private(set) var xEngaged = false
    private var target = PetPose.idle
    private var agent = PetPose.idle
    private var manual: PetPose?
    private var size = PetSize(rawValue: UserDefaults.standard.string(forKey: "pet.size") ?? "") ?? .medium
    private var movement: PetMovement = {
        let prefs = UserDefaults.standard
        if !prefs.bool(forKey: "pet.idleDefault.v1") {
            if prefs.string(forKey: "pet.movementMode") == "roam" {
                prefs.set("stay", forKey: "pet.movementMode")
            }
            prefs.set(true, forKey: "pet.idleDefault.v1")
        }
        return PetMovement(rawValue: prefs.string(forKey: "pet.movementMode") ?? "") ?? .stay
    }()
    private var cursorBaseline: NSPoint?
    private var cursor: NSPoint {
        simulatedCursorX.map { NSPoint(x: $0, y: 0) } ?? NSEvent.mouseLocation
    }
    private var clickThrough = UserDefaults.standard.bool(forKey: "pet.clickThrough")
    private var direction: PetDirection = Bool.random() ? .right : .left
    private var simulatedCursorX: CGFloat?
    private var displayed: PetFrame?
    private var overBody = false
    private var clickAction: PetPose?
    private var lastClickAction: PetPose?
    private var deadline = Double.infinity
    private var lastTime = 0.0
    private var positionX: CGFloat = 0
    private var rendered = 0
    private var loops = 0
    private var invalid = 0
    private var enabled: Bool { panel != nil }
    private var free: Bool {
        manual == nil && agent == .idle && clickAction == nil &&
            anchored == nil && target != .pet_browse_x && target != .pet_x_like
    }
    private var panelHeight: CGFloat { panel?.frame.height ?? size.width * 16 / 9 }
    /// Nominal travel speed (points/s) at frame weight 1.0 for this character.
    private var walkSpeed: CGFloat { panelHeight * CGFloat(walkProfile.speedRatio) }
    var onMenuChange: (() -> Void)?

    func restoreIfEnabled() {
        directory = packs[Self.builtin] ?? directory
        loadPetConfig()
        // Prefer the angel pet on launch whenever it is installed; otherwise use
        // the last selected pack, falling back to the built-in pet.
        let saved = UserDefaults.standard.string(forKey: "pet.pack")
        let wanted: String
        if packs["angel_pet_v1"] != nil {
            wanted = "angel_pet_v1"
        } else if let saved, packs[saved] != nil {
            wanted = saved
        } else {
            wanted = Self.builtin
        }
        if wanted != Self.builtin {
            do { try selectPack(wanted) }
            catch { NSLog("Pet pack unavailable: %@", error.localizedDescription) }
        }
        UserDefaults.standard.set(directory.lastPathComponent, forKey: "pet.pack")
        if UserDefaults.standard.bool(forKey: "pet.enabled") {
            try? apply(PetCommand(enabled: true))
        }
    }

    func receive(_ event: String) {
        guard enabled, let pose = PetPose(event: event) else { return }
        if pose == .idle && agent == .celebrating { return }
        if pose == .pet_x_like { receiveXInteraction("like"); return }
        let previous = agent
        if pose == .working {
            if PetPose.workPool.contains(previous) { return }
            agent = PetPose.workPool.randomElement() ?? .working
        } else {
            agent = pose == .celebrating && manual != nil ? .idle : pose
        }
        guard manual == nil, clickAction == nil, agent != previous else { return }
        // Remember the agent pose, but let an active X session keep the stage.
        guard !xEngaged else { return }
        request(agent)
    }

    func receiveXInteraction(_ event: String) {
        guard enabled else { return }
        switch event.lowercased() {
        case "browse", "scroll", "compose":
            xEngaged = true
            browseDeadline = CACurrentMediaTime() + 10
            if target != .pet_x_like { request(.pet_browse_x) }
        case "like", "bookmark", "retweet", "post", "reply":
            // The reaction lasts 12s. Restart the idle clock only after it finishes.
            if xEngaged || target == .pet_browse_x {
                resumeBrowse = true
                browseDeadline = .infinity
            }
            xEngaged = true
            request(.pet_x_like, restart: true)
        case "leave":
            let wasEngaged = xEngaged
            xEngaged = false
            browseDeadline = nil
            resumeBrowse = false
            if target == .pet_browse_x || (wasEngaged && target == .pet_x_like) {
                request(manual ?? agent)
            }
        default: return
        }
    }

    func receive(_ payload: AgentEventPayload, resolved: String?) -> String? {
        let fields = [payload.state, payload.event, payload.type, payload.status, resolved]
        guard let pose = fields.compactMap({ $0.flatMap(PetPose.init(event:)) }).first else { return nil }
        receive(pose.rawValue)
        return enabled ? pose.rawValue : nil
    }

    func apply(_ command: PetCommand) throws {
        let automatic = command.auto == true || command.state == "auto"
        let pose = command.state.flatMap(PetPose.init(event:))
        if command.state != nil && !automatic && pose == nil { throw ControlError("unknown_pet_state") }
        if let pack = command.pack { try selectPack(pack) }
        let wasEnabled = enabled
        let poke = command.click == true || command.poke == true
        let mode = command.movementMode ?? command.roaming.map { $0 ? .roam : .stay }
        if let size = command.size {
            self.size = size
            UserDefaults.standard.set(size.rawValue, forKey: "pet.size")
        }
        if let direction = command.direction { self.direction = direction }
        if let pass = command.clickThrough ?? command.draggable.map({ !$0 }) {
            clickThrough = pass
            UserDefaults.standard.set(pass, forKey: "pet.clickThrough")
            if pass { view?.cancelTracking() }
        }
        if let mode {
            cursorBaseline = cursor
            movement = mode
            UserDefaults.standard.set(mode.rawValue, forKey: "pet.movementMode")
        }
        if command.clearSimulatedCursor == true { simulatedCursorX = nil; cursorBaseline = cursor }
        else if let x = command.simulatedCursorX { simulatedCursorX = x }
        if automatic || pose != nil {
            manual = automatic || pose == .pet_x_like ? nil : pose
            clickAction = nil
            if agent == .celebrating { agent = .idle }
        }
        if command.enabled == false {
            stop()
            manual = nil
        } else {
            if !enabled && (command.enabled == true || pose != nil || poke) { start() }
            if wasEnabled && (command.size != nil || command.resetPosition == true) {
                if command.resetPosition == true { releaseAnchor() }
                place(reset: command.resetPosition == true)
            }
            if enabled {
                if !wasEnabled || automatic || pose != nil || (mode != nil && free) {
                    if pose == .pet_x_like && !automatic { receiveXInteraction("like") }
                    else { request(manual ?? agent) }
                }
                if poke { triggerClick() }
                updateHitTest()
            }
        }
        if wasEnabled != enabled { UserDefaults.standard.set(enabled, forKey: "pet.enabled") }
        onMenuChange?()
    }

    private func triggerClick() {
        let choices: [PetPose] = [.crouch, .celebrating, .speaking, .thinking, .working]
        guard let pose = choices.filter({ $0 != lastClickAction }).randomElement() else { return }
        clickAction = pose
        lastClickAction = pose
        request(pose, restart: true)
    }

    private func updateHitTest() {
        guard let panel, let view else { return }
        let scale = view.sprite.presentation()?.transform.m11 ?? view.sprite.transform.m11
        overBody = displayed?.contains(NSEvent.mouseLocation, in: panel.frame, scaleX: scale) ?? false
        let ignore = clickThrough || (!view.tracking && !overBody)
        if panel.ignoresMouseEvents != ignore { panel.ignoresMouseEvents = ignore }
    }

    private func start() {
        cursorBaseline = cursor
        let window = PetPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel],
                              backing: .buffered, defer: false)
        window.isOpaque = false
        window.backgroundColor = .clear
        window.hasShadow = false
        // Above the Dock (level 20) so dangling legs stay visible in front of it.
        window.level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.dockWindow)) + 1)
        window.collectionBehavior = [.canJoinAllSpaces, .stationary]
        window.ignoresMouseEvents = true
        window.hidesOnDeactivate = false
        window.isReleasedWhenClosed = false
        let content = PetView()
        content.wantsLayer = true
        content.layer?.addSublayer(content.sprite)
        content.onClick = { [weak self] in self?.triggerClick() }
        content.onDragStart = { [weak self] in self?.releaseAnchor() }
        content.onDrop = { [weak self] in self?.drop() }
        window.contentView = content
        panel = window
        view = content
        place(reset: true)
        window.orderFrontRegardless()
        NotificationCenter.default.addObserver(self, selector: #selector(screenChanged),
            name: NSApplication.didChangeScreenParametersNotification, object: nil)
        let clock = Timer(timeInterval: 1.0 / 60, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { autoreleasepool { self?.tick() } }
        }
        timer = clock
        RunLoop.main.add(clock, forMode: .common)
    }

    func stop() {
        NotificationCenter.default.removeObserver(self)
        timer?.invalidate()
        timer = nil
        panel?.orderOut(nil)
        panel = nil
        view = nil
        current = nil
        pending = nil
        displayed = nil
        overBody = false
        simulatedCursorX = nil
        anchored = nil
        browseDeadline = nil
        resumeBrowse = false
        clickAction = nil
        agent = .idle
        target = .idle
        rendered = 0
        loops = 0
        invalid = 0
    }

    @objc private func screenChanged() {
        releaseAnchor()
        place()
    }

    private func releaseAnchor() {
        guard anchored != nil else { return }
        anchored = nil
        request(manual ?? agent)
    }

    /// Top edge of a bottom Dock. With auto-hide the visible frame reaches the
    /// screen bottom, so estimate the Dock height from its tile size.
    private static func dockTop(on screen: NSScreen) -> CGFloat {
        let visible = screen.visibleFrame.minY
        if visible - screen.frame.minY > 1 { return visible }
        let dock = UserDefaults(suiteName: "com.apple.dock")
        let orientation = dock?.string(forKey: "orientation") ?? "bottom"
        guard orientation == "bottom", dock?.bool(forKey: "autohide") == true else { return visible }
        let tile = dock?.double(forKey: "tilesize") ?? 0
        let estimated = tile > 0 ? CGFloat(tile) * 0.8 + 29 : 68
        return screen.frame.minY + max(48, estimated)
    }

    private func drop() {
        guard let panel, let screen = panel.screen ?? NSScreen.main else { return }
        let frame = panel.frame
        let dockTop = Self.dockTop(on: screen)
        let left = frame.minX - screen.frame.minX
        let right = screen.frame.maxX - frame.maxX
        let pose: PetPose
        let pointerOnDock = NSEvent.mouseLocation.y <= dockTop + 16
        let nearWall = min(left, right) <= 32
        let seat = frame.minY + frame.height * seatBottomRatio
        let nearDock = frame.minY <= dockTop + 80 || abs(seat - dockTop) <= 80
        // A horizontal drag from the default floor position can reach either wall.
        if dockTop - screen.frame.minY > 1 && (pointerOnDock || (nearDock && !nearWall)) {
            pose = .pet_dock_sit
        } else if nearWall && Double.random(in: 0..<1) < 0.6 {
            pose = .pet_wall_lean
            wallSide = left < right ? .left : .right
        } else {
            place()
            return
        }
        guard poseAvailable(pose) else {
            place()
            return
        }

        clickAction = nil
        anchored = pose
        request(pose)
        place()
    }

    private func place(reset: Bool = false) {
        guard let panel, let screen = (reset ? nil : panel.screen) ?? NSScreen.screens.first else { return }
        let area = screen.visibleFrame
        let width = min(size.width, area.width, area.height * 9 / 16)
        let height = width * 16 / 9
        let center = reset ? area.midX : panel.frame.midX
        positionX = min(max(center - width / 2, area.minX), area.maxX - width)
        var y = reset ? area.minY : min(max(panel.frame.minY, area.minY), area.maxY - height)
        if anchored == .pet_dock_sit {
            // Rest the seated hip/thigh line on the Dock top; calves and shoes
            // hang in front of the Dock.
            y = Self.dockTop(on: screen) - height * seatBottomRatio
        } else if anchored == .pet_wall_lean {
            let inset = width * wallPadding
            positionX = wallSide == .left ? screen.frame.minX - inset : screen.frame.maxX - width + inset
        }
        panel.setFrame(NSRect(x: positionX, y: y, width: width, height: height), display: true)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        view?.sprite.bounds = NSRect(origin: .zero, size: panel.frame.size)
        view?.sprite.position = NSPoint(x: panel.frame.width / 2, y: panel.frame.height / 2)
        CATransaction.commit()
    }

    private func request(_ requested: PetPose, restart: Bool = false) {
        let pose = resolved(requested)
        if let anchor = anchored, pose != anchor {
            anchored = nil
            if current?.pose != anchor && view?.tracking == false { place() }
        }
        if pose != .pet_browse_x && pose != .pet_x_like {
            browseDeadline = nil
            resumeBrowse = false
        }
        if pose == .pet_browse_x || pose == .pet_x_like { clickAction = nil }
        if target == pose && pose.sustained && !restart { return }
        target = pose
        deadline = .infinity
        restartRequested = restart
        if current?.pose == pose && !restart { schedule() }
    }

    // Only the destination changes during enter/exit. Finish the transition
    // already on screen, then use the latest destination at its boundary.
    private func plan(_ follow: PetDirection?) -> (segment: PetSegment, immediate: Bool) {
        guard let current else { return (target.start, true) }
        let pose = current.pose
        switch current.segment.part {
        case .enter, .loop:
            let interrupt = current.segment.part == .loop
            if pose == target { return (PetSegment(pose, .loop), false) }
            if pose == .pet_browse_x && target == .pet_x_like && resumeBrowse {
                return (target.start, interrupt)
            }
            return (PetSegment(pose, .exit), interrupt)
        case .exit:
            return (target.start, false)
        case .single:
            if target != pose || restartRequested { return (target.start, true) }
            if pose == .pet_x_like {
                if resumeBrowse {
                    return (PetSegment(.pet_browse_x, browseDeadline == nil ? .exit : .loop), false)
                }
                return (browseDeadline == nil ? PetPose.idle.start : PetPose.pet_browse_x.start, false)
            }
            return (successor(follow).start, false)
        }
    }

    private func schedule() {
        guard free, movement == .roam else { return }
        let now = CACurrentMediaTime()
        switch target {
        case .idle: deadline = now + Double.random(in: 5...10)
        case .walk_cycle: deadline = now + Double.random(in: 12...28)
        default: break
        }
    }

    private func followDirection(frame: NSRect, area: NSRect) -> PetDirection? {
        let point = cursor
        if cursorBaseline == point { return nil }
        cursorBaseline = nil
        let delta = point.x - frame.midX
        let threshold: CGFloat = target == .walk_cycle ? 75 : 85
        // Stop at the screen edge even if the cursor is on another display.
        if delta < -threshold && frame.minX > area.minX { return .left }
        if delta > threshold && frame.maxX < area.maxX { return .right }
        return nil
    }

    private func successor(_ follow: PetDirection?) -> PetPose {
        if let manual {
            if manual != .celebrating || clickAction != nil { return manual }
            return agent == .celebrating ? .idle : agent
        }
        if clickAction != nil && agent != .idle { return agent }
        if clickAction != nil || agent == .celebrating {
            return follow == nil ? .idle : .walk_cycle
        }
        if free && target == .crouch { return .idle }
        return target
    }

    private func updateMovement(_ follow: PetDirection?, now: Double) {
        guard free else { return }
        switch movement {
        case .follow:
            if let follow { direction = follow }
            let pose: PetPose = follow == nil ? .idle : .walk_cycle
            if target != pose { request(pose) }
        case .roam:
            if now >= deadline {
                request(target == .idle ? .walk_cycle : (Bool.random() ? .idle : .crouch))
            }
        case .stay: break
        }
    }

    private func tick() {
        guard let view, let panel else { return }
        let now = CACurrentMediaTime()
        let elapsed = min(0.05, now - lastTime)
        lastTime = now
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }

        if target == .pet_browse_x, let browseDeadline, now >= browseDeadline {
            xEngaged = false
            request(manual ?? agent)
        }
        let area = panel.screen?.visibleFrame
        if view.tracking || !free { cursorBaseline = cursor }
        let follow = movement == .follow && !view.tracking
            ? area.flatMap { followDirection(frame: panel.frame, area: $0) } : nil
        if !view.tracking { updateMovement(follow, now: now) }
        let time = current?.player.currentTime() ?? .zero
        let nextPlan = plan(follow)
        let finished = current?.ended == true
        let remaining = (current?.duration ?? .infinity) - time.seconds
        if nextPlan.immediate || finished || remaining <= 1 {
            if pending?.segment != nextPlan.segment { pending = PetClip(nextPlan.segment, directory: directory) }
            pending?.prepare()
        } else {
            pending = nil
        }
        if let next = pending, let first = next.first, nextPlan.immediate || finished {
            if finished { loops += 1 }
            invalid += current?.invalid ?? 0
            if !nextPlan.immediate, current?.segment.part == .single {
                if current?.pose == .pet_x_like {
                    resumeBrowse = false
                    if browseDeadline != nil { browseDeadline = now + 10 }
                    target = next.segment.part == .exit ? .idle : next.pose
                    // A lone reaction (X not being browsed) must not keep the
                    // X session latched after the clip ends.
                    if next.pose != .pet_browse_x { xEngaged = false }
                } else {
                    if clickAction != nil { clickAction = nil }
                    else if manual == .celebrating {
                        manual = nil
                        DispatchQueue.main.async { [weak self] in self?.onMenuChange?() }
                    }
                    else if manual == nil && agent == .celebrating { agent = .idle }
                    if free, let follow { direction = follow }
                    if target != next.pose { deadline = .infinity }
                    target = next.pose
                }
            }
            if current?.segment.part == .exit && anchored == nil && !view.tracking &&
                (current?.pose == .pet_wall_lean || current?.pose == .pet_dock_sit) { place() }
            current = next
            pending = nil
            displayed = first
            view.sprite.contents = first.image
            rendered += 1
            restartRequested = false
            next.play()
            if deadline.isInfinite && next.pose == target { schedule() }
        } else if let frame = current?.pull(at: time) {
            displayed = frame
            view.sprite.contents = frame.image
            rendered += 1
        }
        // Translate only while the walk clip is actually on screen and the
        // current walk frame is a stepping frame (weight > 0), and only in the
        // roam/follow modes. Standing or turnaround frames never slide.
        let walking = current?.pose == .walk_cycle && !view.tracking &&
            (movement == .roam || movement == .follow) && anchored == nil
        var weight = 0.0
        if walking, let clip = current {
            weight = walkProfile.weight(frame: clip.frameIndex, count: clip.frameCount)
        }
        lastWalkWeight = weight
        if walking, weight > 0, let area {
            let stepSpeed = panelHeight * CGFloat(walkProfile.speedRatio) * CGFloat(weight)
            positionX += (direction == .right ? 1 : -1) * stepSpeed * elapsed
            let limit = area.maxX - panel.frame.width
            positionX = min(max(positionX, area.minX), limit)
            if !free || movement != .follow {
                if positionX >= limit { direction = .left }
                if positionX <= area.minX { direction = .right }
            }
            panel.setFrameOrigin(NSPoint(x: positionX.rounded(), y: panel.frame.minY))
        }
        // Mirror when the travel direction differs from the clip's native facing.
        let walkMirror = current?.pose == .walk_cycle && ((direction == .left) != walkProfile.facingLeft)
        view.faceLeft(walkMirror || (current?.pose == .pet_wall_lean && wallSide == .left))
        let bobTarget = walking && weight > 0 && walkProfile.bobAmplitude > 0 ? 1.0 : 0.0
        bobEnvelope += (bobTarget - bobEnvelope) * (1 - exp(-elapsed / 0.18))
        if bobEnvelope < 0.001 { bobEnvelope = 0 }
        if walking { bobPhase += elapsed }
        let bob = CGFloat(walkProfile.bobAmplitude * bobEnvelope) * panel.frame.height *
            CGFloat(sin(2 * .pi * walkProfile.bobHz * bobPhase))
        view.sprite.position = CGPoint(x: panel.frame.width / 2, y: panel.frame.height / 2 + bob)
        updateHitTest()
    }

    var status: [String: Any] {
        let frame = panel?.frame ?? .zero
        return [
            "pack": directory.lastPathComponent, "packs": packs.keys.sorted(),
            "ok": true, "enabled": enabled, "state": enabled ? target.rawValue : "off",
            "displayedClip": current?.segment.filename ?? "",
            "displayedState": current?.pose.rawValue ?? "off", "manual": manual != nil,
            "windowNumber": panel?.windowNumber ?? 0, "windowLevel": panel?.level.rawValue ?? 0,
            "frame": ["x": frame.minX, "y": frame.minY, "width": frame.width, "height": frame.height],
            "ignoresMouseEvents": panel?.ignoresMouseEvents ?? true, "draggable": !clickThrough,
            "clickThrough": clickThrough, "cursorOverBody": overBody,
            "activeClickAction": clickAction?.rawValue as Any? ?? NSNull(),
            "lastClickAction": lastClickAction?.rawValue as Any? ?? NSNull(),
            "simulatedCursorX": simulatedCursorX as Any? ?? NSNull(),
            "movementMode": movement.rawValue, "roaming": movement == .roam,
            "direction": direction.rawValue, "size": size.rawValue, "walkSpeed": walkSpeed,
            "walkStyle": walkProfile.style, "walkSpeedRatio": walkProfile.speedRatio,
            "walkFacing": walkProfile.facingLeft ? "left" : "right",
            "walkCalibrated": walkProfile.calibrated, "walkFrames": walkProfile.frameSpeeds.count,
            "walkFrameIndex": current?.pose == .walk_cycle ? (current?.frameIndex ?? 0) : 0,
            "walkFrameWeight": lastWalkWeight,
            "xEngaged": xEngaged,
            "renderedFrames": rendered, "completedLoops": loops,
            "invalidFrames": invalid + (current?.invalid ?? 0) + (pending?.invalid ?? 0),
            "error": (pending?.player.currentItem?.error ?? current?.player.currentItem?.error)?.localizedDescription ?? ""
        ]
    }
}

private final class PetMenuCommand: NSObject {
    let command: PetCommand
    init(_ command: PetCommand) { self.command = command }
}

extension DesktopPetController {
    func addItems(to menu: NSMenu) {
        func add(_ parent: NSMenu, _ title: String, _ checked: Bool, _ command: PetCommand) {
            let item = parent.addItem(withTitle: title, action: #selector(selectPetItem(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = PetMenuCommand(command)
            item.state = checked ? .on : .off
        }
        add(menu, "桌宠模式（桌面悬浮）", enabled, PetCommand(enabled: !enabled))
        let options = NSMenu()
        menu.addItem(withTitle: "桌宠设置", action: nil, keyEquivalent: "").submenu = options
        let packMenu = NSMenu()
        options.addItem(withTitle: "桌宠包", action: nil, keyEquivalent: "").submenu = packMenu
        for slug in packs.keys.sorted() {
            add(packMenu, slug, directory.lastPathComponent == slug, PetCommand(pack: slug))
        }
        let sizes = NSMenu()
        options.addItem(withTitle: "调整人物大小", action: nil, keyEquivalent: "").submenu = sizes
        let presets = PetSize.allCases
        for (preset, label) in zip(presets, ["小", "中", "大", "特大"]) {
            add(sizes, "\(label)（\(Int(preset.width)) pt）", size == preset, PetCommand(size: preset))
        }
        sizes.addItem(.separator())
        if let smaller = presets.last(where: { $0.width < size.width }) {
            add(sizes, "− 缩小一级", false, PetCommand(size: smaller))
        }
        if let larger = presets.first(where: { $0.width > size.width }) {
            add(sizes, "＋ 放大一级", false, PetCommand(size: larger))
        }
        let modes = NSMenu()
        options.addItem(withTitle: "移动模式", action: nil, keyEquivalent: "").submenu = modes
        add(modes, "跟随鼠标", movement == .follow, PetCommand(movementMode: .follow))
        add(modes, "自由漫游", movement == .roam, PetCommand(movementMode: .roam))
        add(modes, "原地待机", movement == .stay, PetCommand(movementMode: .stay))
        add(options, "穿透模式", clickThrough, PetCommand(clickThrough: !clickThrough))
        add(options, "回到主屏底部", false, PetCommand(resetPosition: true))
        options.addItem(.separator())
        add(options, "恢复自动", manual == nil, PetCommand(auto: true))
        let tests = NSMenu()
        options.addItem(withTitle: "手动测试", action: nil, keyEquivalent: "").submenu = tests
        let choices: [(PetPose, String)] = [(.idle, "待机"), (.walk_cycle, "散步"), (.crouch, "蹲下"),
            (.thinking, "思考"), (.working, "工作"), (.speaking, "说话"), (.celebrating, "欢呼"),
            (.pet_working_read, "阅读"), (.pet_working_notes, "记笔记"), (.pet_browse_x, "浏览 X"),
            (.pet_x_like, "点赞")]
        for (pose, label) in choices {
            add(tests, label, manual == pose, PetCommand(state: pose.rawValue))
        }
    }

    @objc private func selectPetItem(_ item: NSMenuItem) {
        guard let command = item.representedObject as? PetMenuCommand else { return }
        do { try apply(command.command) } catch { NSAlert(error: error).runModal() }
    }
}
