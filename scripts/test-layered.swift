// Compile with the engine sources except main.swift (see layered-verification-instructions.md).
import Foundation
import AVFoundation
import CoreImage

@main
struct LayeredChecks {
    @MainActor static func main() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }
        let roomSize = CGSize(width: 2560, height: 1440)
        let room = CIImage(contentsOf: URL(fileURLWithPath: "packs/office_2k_v1/layered/room_clean_2k.jpg"))
        precondition(room?.extent.size == roomSize)
        let context = CIContext()
        let canRender = context.createCGImage(CIImage(color: .white), from: CGRect(x: 0, y: 0, width: 8, height: 8)) != nil
        if !canRender { print("SKIP: Core Image cannot render the control image; pixel checks unavailable") }
        for factor in [1, 2] {
            // A half-transparent white rectangle at the bottom of an offset canvas.
            let canvas = CGRect(x: 0, y: 0, width: 1248 * factor, height: 1664 * factor)
            let patch = CGRect(x: 100 * factor, y: 0, width: 100 * factor, height: 100 * factor)
            let input = CIImage(color: CIColor(red: 1, green: 1, blue: 1, alpha: 0.5))
                .cropped(to: patch).composited(over: CIImage(color: .clear).cropped(to: canvas))
                .transformed(by: CGAffineTransform(translationX: 17, y: -9))
            let placed = OfficeLighting.placeCharacter(input)
            let expected = CGRect(x: 777.5, y: 50, width: 1005, height: 1340)
            // Core Image expands half-pixel bounds to the enclosing pixel grid.
            precondition(placed.extent == expected.integral || placed.extent == expected)
            precondition(CGRect(origin: .zero, size: roomSize).contains(placed.extent))
            guard canRender else { continue }
            func sample(_ x: Int, _ y: Int) -> [UInt8] {
                var rgba = [UInt8](repeating: 0, count: 4)
                context.render(placed, toBitmap: &rgba, rowBytes: 4,
                               bounds: CGRect(x: x, y: y, width: 1, height: 1),
                               format: .RGBA8, colorSpace: OfficeLighting.space)
                return rgba
            }
            for (x, y) in [(865, 60), (932, 123), (900, 90)] {
                let rgba = sample(x, y)
                precondition((120...136).contains(rgba[3]) && rgba.allSatisfy { abs(Int($0) - Int(rgba[3])) <= 2 })
            }
            for (x, y) in [(850, 65), (945, 60), (900, 140)] {
                precondition(sample(x, y)[3] <= 2)
            }
        }
        if canRender {
            let pixel = CGRect(x: 0, y: 0, width: 1, height: 1)
            let halfWhite = CIImage(color: CIColor(red: 1, green: 1, blue: 1, alpha: 0.5))
            let mix = DeskPlayback.dissolve(halfWhite, CIImage(color: .clear), 0.5)
            var rgba = [UInt8](repeating: 0, count: 4)
            context.render(mix, toBitmap: &rgba, rowBytes: 4, bounds: pixel,
                           format: .RGBA8, colorSpace: OfficeLighting.space)
            precondition(rgba.allSatisfy { abs(Int($0) - 64) <= 2 })
            print("PASS: premultiplied placement and dissolve")
        }
        let pack = URL(fileURLWithPath: "packs/office_2k_v1")
        let counts: [DeskPose: Int] = [.idle: 126, .stretch: 214, .thinking: 212, .working: 121, .celebrate: 145]
        let skipMovies = CommandLine.arguments.contains("--skip-movies")
        if skipMovies { print("SKIP: installed movie checks") }
        for pose in DeskPose.allCases {
            precondition(pose.frameCount == counts[pose])
            if skipMovies { continue }
            let asset = AVURLAsset(url: pose.movie(pack))
            guard let track = asset.tracks(withMediaType: .video).first else {
                throw ControlError("Missing video track: \(pose.clip)")
            }
            precondition(track.naturalSize == CGSize(width: 1248, height: 1664))
            precondition(abs(track.nominalFrameRate - 24) < 0.01)
            precondition(Int((asset.duration.seconds * 24).rounded()) == pose.frameCount)
            print("PASS:", pose.clip, track.naturalSize, pose.frameCount)
        }
        for file in ["typing_loop", "cheer_clap"] {
            let asset = AVURLAsset(url: pack.appendingPathComponent("layered/audio/\(file).m4a"))
            precondition(!asset.tracks(withMediaType: .audio).isEmpty && asset.duration.seconds > 0)
        }
        let decoder = JSONDecoder()
        for value in [true, false] {
            let mode = try decoder.decode(ModePayload.self, from: Data("{\"layered\":\(value)}".utf8))
            precondition(mode.layered == value)
        }
        for invalid in ["{}", "{\"layered\":1}", "{\"layered\":\"false\"}"] {
            precondition((try? decoder.decode(ModePayload.self, from: Data(invalid.utf8))) == nil)
        }
        print("PASS: 2K room, Lanczos placement at both sizes, mode payload")
        for value in [true, false] {
            let toggle = try decoder.decode(EnabledPayload.self, from: Data("{\"enabled\":\(value)}".utf8))
            precondition(toggle.enabled == value)
        }
        for invalid in ["{}", "{\"enabled\":1}", "{\"enabled\":\"false\"}"] {
            precondition((try? decoder.decode(EnabledPayload.self, from: Data(invalid.utf8))) == nil)
        }

        // A still stand-in per clip keeps hub timing deterministic without a display.
        let fixture = pack.appendingPathComponent("layered/window_glass_mask_layered.png")
        let expectedSize = CIImage(contentsOf: fixture)!.extent.size
        for pose in DeskPose.allCases {
            let first = pose.png(root, 0)
            try fm.createDirectory(at: first.deletingLastPathComponent(), withIntermediateDirectories: true)
            for index in 0..<pose.frameCount {
                try fm.createSymbolicLink(at: pose.png(root, index), withDestinationURL: fixture)
            }
        }
        // A late decoder must not replace the displayed frame with an empty one.
        let delayed = DeskPose.working.png(root, 0)
        try fm.removeItem(at: delayed)
        var clock = 0.0
        let late = DeskPlayback(directory: root, now: { clock })
        late.play()
        precondition(late.advance() != nil)
        late.request(.working, agent: nil)
        clock = 0.1
        precondition(late.advance() != nil && late.pose == .idle)
        try fm.createSymbolicLink(at: delayed, withDestinationURL: fixture)
        clock = 0.2
        precondition(late.advance() != nil && late.pose == .working && late.time == 0)

        var time = 0.0
        let playback = DeskPlayback(directory: root, now: { time })
        var changes = [String]()
        playback.changed = { state, _ in changes.append(state) }
        func check(_ t: Double, _ pose: DeskPose, _ loops: Int = 0) {
            time = t
            precondition(playback.advance()?.extent.size == expectedSize)
            precondition(playback.pose == pose && playback.loops == loops, "t=\(t) \(changes)")
        }
        playback.play()
        check(0, .idle)
        check(3.5, .idle)
        check(125.01 / 24, .idle)
        check(5.249, .idle, 1) // last frame already displayed, slightly early timer
        precondition(playback.blend == 1)
        playback.request(.thinking, agent: nil)
        check(5.5, .thinking, 1)
        check(5.625, .thinking, 1)
        precondition(abs(playback.blend - 0.15625) < 0.001)
        check(6, .thinking, 1)
        playback.request(.working, agent: nil)
        check(6.1, .working, 1)
        check(6.35, .working, 1)
        precondition(abs(playback.blend - 0.5) < 0.001)
        playback.pause()
        check(16.35, .working, 1)
        precondition(abs(playback.blend - 0.5) < 0.001)
        playback.play()
        check(16.61, .working, 1)
        precondition(playback.blend == 1)
        check(21.11, .working, 1)
        check(21.15, .working, 2)
        precondition(playback.blend == 1)
        playback.request(.celebrate, agent: nil)
        playback.request(.idle, agent: nil)
        check(21.2, .celebrate, 2)
        check(21.45, .celebrate, 2)
        precondition(abs(playback.blend - 0.5) < 0.001)
        check(27.21, .celebrate, 2)
        check(27.25, .idle, 2)
        precondition(playback.blend == 1)
        playback.request(.stretch, agent: nil)
        check(27.3, .stretch, 2)
        playback.request(.idle, agent: nil)
        check(36.19, .stretch, 2)
        check(36.22, .idle, 2)
        playback.request(.celebrate, agent: nil)
        playback.request(.stretch, agent: nil)
        playback.request(.working, agent: nil)
        check(36.3, .celebrate, 2)
        check(42.35, .stretch, 2)
        check(51.27, .working, 2)
        precondition(playback.blend == 0) // typing has no hub, even at a boundary
        playback.request(.stretch, agent: nil)
        check(52, .stretch, 2)
        playback.request(.thinking, agent: nil)
        check(52.2, .thinking, 2)
        check(52.71, .thinking, 2)
        check(61.04, .thinking, 3)
        precondition(playback.blend == 1)
        precondition(changes == ["thinking","working","celebrate","idle","stretch","idle","celebrate","stretch","working","stretch","thinking"])
        precondition(playback.failures == 0)

        let machine = try JSONDecoder().decode(StateMachineConfig.self,
            from: Data(contentsOf: URL(fileURLWithPath: "packs/office_2k_v1/STATE_MACHINE.json")))
        for alias in ["active","listening","working","searching","loading","writing","waking","done","completed","celebrate","stretch","cheer"] {
            let event = try JSONDecoder().decode(AgentEventPayload.self, from: Data("{\"event\":\"\(alias)\"}".utf8))
            let state = StateResolver.resolveState(from: event, config: machine)!
            precondition(DeskPose(state: state) == DeskPose(state: alias))
        }
        // This executable has its own preference domain, separate from the app.
        let defaults = UserDefaults.standard
        let keys = ["wallpaper.enabled", SeamlessWallpaperPlayer.modeKey, "wallpaper.actionAudio",
                    "pet.movementMode", "pet.idleDefault.v1"]
        let original = keys.map { defaults.object(forKey: $0) }
        defer { for (key, value) in zip(keys, original) { defaults.set(value, forKey: key) } }
        defaults.set(false, forKey: "wallpaper.enabled")
        defaults.removeObject(forKey: SeamlessWallpaperPlayer.modeKey)
        let engine = SeamlessWallpaperPlayer()
        let lighting = CircadianLightingController()
        try engine.loadPack(at: pack, lighting: lighting)
        precondition(engine.layered && !engine.enabled && engine.isPaused)
        try engine.toggleLayer(lighting: lighting)
        try engine.loadPack(at: pack, lighting: lighting)
        precondition(!engine.layered)
        try engine.toggleLayer(lighting: lighting)
        engine.audioEnabled = true
        engine.resume()
        engine.transition(to: "stretch")
        precondition(engine.currentState == "idle" && engine.isPaused && engine.character == nil && lighting.renderer == nil)
        let restored = SeamlessWallpaperPlayer()
        try restored.loadPack(at: pack, lighting: lighting)
        precondition(restored.layered && restored.audioEnabled && !restored.enabled)
        defaults.set("roam", forKey: "pet.movementMode")
        defaults.removeObject(forKey: "pet.idleDefault.v1")
        let pet = DesktopPetController()
        precondition(pet.status["movementMode"] as? String == "stay")
        try pet.apply(PetCommand(movementMode: .roam))
        precondition(DesktopPetController().status["movementMode"] as? String == "roam")
        print("PASS: disabled startup, mode persistence, guarded resume, opt-in roam migration")
        let watcher = GrokBotActivityWatcher(directory: root.path)
        var events = [String]()
        watcher.onState = { events.append($0) }
        watcher.start()
        watcher.poll(now: 0)
        if watcher.isEnabled { precondition(events.isEmpty) }
        events.removeAll()
        try Data([1]).write(to: root.appendingPathComponent("start"))
        watcher.poll(now: 1)
        try Data([2]).write(to: root.appendingPathComponent("progress"))
        watcher.poll(now: 6)
        watcher.poll(now: 14)
        watcher.poll(now: 26)
        watcher.stop()
        precondition(events == ["thinking","working","idle"])
        print("PASS: watcher edges, aliases, loops, transitions, one-shot timing, pause, queued work")
    }
}
