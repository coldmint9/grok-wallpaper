import Foundation

struct PackManifest: Codable {
    let id: String
    let name: String
    let version: String
    let resolution: [Int]
    let aspectRatio: String
    let nativeFps: Int
    let supportedFpsOptions: [Int]
    let stateMachine: String
    let defaultState: String
    let clipsDir: String?
    let layered: LayerOptions?
    let states: [String]
}

struct StateMachineConfig: Codable {
    struct SeamlessConfig: Codable {
        let method: String?
        let hub_pose_idle: String?
        let hub_pose_work: String?
        let fade_in_out_s: Double?
        let recommended_crossfade_s: Double?
    }

    struct StateDefinition: Codable {
        let file: String?
        let grokbot_state: String?
        let description: String?
        let loopable: Bool
        let transitions_to: [String]?
    }

    let name: String
    let version: String
    let aspect_ratio: String?
    let resolution: [Int]?
    let clip_duration_s: Double?
    let fps: Int?
    let seamless: SeamlessConfig?
    let states: [String: StateDefinition]
    let default_flow: [String]?
    let bot_integration: [String: String]?
}

struct AgentEventPayload: Codable {
    let state: String?
    let event: String?
    let type: String?
    let status: String?
    let agent: String?
    let source: String?
    let message: String?
}

enum FPSOption: Int, CaseIterable {
    case fps24 = 24
    case fps30 = 30
    case fps60 = 60
    case fps120 = 120

    var label: String {
        switch self {
        case .fps24: return "24 fps (原生极低占用)"
        case .fps30: return "30 fps (均衡流畅)"
        case .fps60: return "60 fps (高帧率)"
        case .fps120: return "120 fps (ProMotion)"
        }
    }

    var prebakedDirName: String? {
        switch self {
        case .fps24: return nil
        case .fps30: return "clips_30fps"
        case .fps60: return "clips_60fps"
        case .fps120: return "clips_120fps"
        }
    }
}

enum StateResolver {
    static func resolveState(from payload: AgentEventPayload, config: StateMachineConfig) -> String? {
        let candidates = [payload.state, payload.event, payload.type, payload.status]
            .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }

        for raw in candidates {
            if config.states[raw] != nil {
                return raw
            }
            if let mapped = config.bot_integration?[raw], config.states[mapped] != nil {
                return mapped
            }
            // Common agent lifecycle aliases (compatible with companion-emit.mjs & hooks)
            switch raw {
            case "active", "running", "busy", "executing", "tool_run", "task.started", "start", "work":
                return "working"
            case "thinking", "reasoning", "model_start", "planning":
                return "thinking"
            case "search", "searching", "tool_call", "web_search", "grep":
                return "searching"
            case "loading", "waiting", "tool_wait", "pending":
                return "loading"
            case "writing", "composing", "streaming", "replying":
                return "writing"
            case "listening", "user_message", "input", "prompt":
                return "listening"
            case "stretch": return "stretch"
            case "cheer", "done", "completed", "success", "finished", "task.completed", "celebrate":
                return "celebrate"
            case "wake", "waking", "session_start", "boot":
                return "waking"
            case "idle", "ready", "stopped", "error", "timeout", "sleep":
                return "idle"
            default:
                continue
            }
        }
        return nil
    }
}

struct LayerOptions: Codable {
    let characterRect: CharacterPlacement?
    let placement: CharacterPlacement?

    func resolved() throws -> CharacterPlacement {
        let value = characterRect ?? placement ?? CharacterPlacement()
        guard characterRect == nil || placement == nil, value.valid else {
            throw ControlError("Use one normalized layered character rect or center and positive scale.")
        }
        return value
    }
}

// Normalized top-left coordinates. Without dimensions x/y specify the center.
struct CharacterPlacement: Codable {
    var x: CGFloat = 0.5
    var y: CGFloat = 0.5
    var width: CGFloat?
    var height: CGFloat?
    var scale: CGFloat?

    var valid: Bool {
        guard (0...1).contains(x), (0...1).contains(y) else { return false }
        if let width, let height {
            return scale == nil && width > 0 && height > 0 && x + width <= 1 && y + height <= 1
        }
        return width == nil && height == nil && (scale ?? 1) > 0 && (scale ?? 1) <= 4
    }

    func fittedRect(_ source: CGSize, in room: CGSize) -> CGRect {
        let bounds = box(room)
        let factor = min(bounds.width / source.width, bounds.height / source.height)
        let w = source.width * factor, h = source.height * factor
        return CGRect(x: bounds.midX - w/2, y: bounds.midY - h/2, width: w, height: h)
    }

    private func box(_ size: CGSize) -> CGRect {
        if let width, let height {
            return CGRect(x: x * size.width, y: (1-y-height) * size.height,
                          width: width * size.width, height: height * size.height)
        }
        let w = size.width * (scale ?? 1)
        let h = size.height * (1340.0 / 1440) * (scale ?? 1)
        return CGRect(x: x * size.width - w/2, y: (1-y) * size.height - h/2, width: w, height: h)
    }
}

enum WallpaperAssets {
    static let maps = ["room_clean_2k.jpg", "window_glass_mask_layered.png",
                       "layered_lights_on_add.png", "layered_lights_off_mul.png"].map { "layered/" + $0 }

    static func isPet(_ root: URL) -> Bool {
        if root.lastPathComponent == "desktop_pet_v1" { return true }
        if let data = try? Data(contentsOf: root.appendingPathComponent("pack.json")),
           let meta = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           meta["type"] as? String == "desktop_pet" { return true }
        let names = (try? FileManager.default.contentsOfDirectory(atPath: root.path)) ?? []
        guard names.contains(where: { $0.hasSuffix(".mov") && ($0.hasPrefix("pet_") || $0 == "walk_cycle.mov") })
        else { return false }
        return !containsMP4(root) && !FileManager.default.fileExists(atPath: root.appendingPathComponent(maps[0]).path)
    }

    static func containsMP4(_ root: URL) -> Bool {
        let names = try? FileManager.default.contentsOfDirectory(atPath: root.appendingPathComponent("clips").path)
        return names?.contains { $0.lowercased().hasSuffix(".mp4") } == true
    }

    static func hasClassic(_ root: URL, _ machine: StateMachineConfig) -> Bool {
        !machine.states.isEmpty && machine.states.values.allSatisfy { state in
            guard let file = state.file, file.hasPrefix("clips/"), file.hasSuffix(".mp4"),
                  !file.contains(".."), !file.contains("\\"),
                  let attrs = try? FileManager.default.attributesOfItem(atPath: root.appendingPathComponent(file).path),
                  attrs[.type] as? FileAttributeType == .typeRegular else { return false }
            return (attrs[.size] as? NSNumber)?.intValue ?? 0 > 0
        }
    }

    static func checkLayers(_ root: URL) throws {
        let files = FileManager.default
        for path in maps where !files.fileExists(atPath: root.appendingPathComponent(path).path) {
            throw ControlError("Missing layered image: " + path)
        }
        for pose in DeskPose.allCases {
            guard files.fileExists(atPath: pose.movie(root).path) ||
                    files.fileExists(atPath: pose.png(root, 0).path) else {
                throw ControlError("Missing layered clip: " + pose.clip)
            }
        }
    }
}
