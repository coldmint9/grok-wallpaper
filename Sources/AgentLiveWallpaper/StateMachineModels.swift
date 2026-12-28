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
    let clipsDir: String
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
        let file: String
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
            case "running", "busy", "executing", "tool_run", "task.started", "start", "work":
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
            case "done", "completed", "success", "finished", "task.completed", "celebrate":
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
