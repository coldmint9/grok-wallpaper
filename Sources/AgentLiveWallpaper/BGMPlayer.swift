import AppKit
import AVFoundation

/// Native AVAudioPlayer background music playlist controller with UserDefaults persistence.
@MainActor
final class BGMPlayer: NSObject, AVAudioPlayerDelegate {
    var enabled = false {
        didSet { if !enabled { stop() } }
    }
    private var audioPlayer: AVAudioPlayer?
    private(set) var playlist: [URL] = []
    private(set) var currentIndex: Int = 0
    private(set) var isPlaying: Bool = false

    var volume: Float = 0.45 {
        didSet {
            let clamped = max(0.0, min(1.0, volume))
            audioPlayer?.volume = clamped
            UserDefaults.standard.set(clamped, forKey: "bgm_volume")
        }
    }

    var onStatusChanged: (() -> Void)?

    private static let supportedExtensions: Set<String> = ["mp3", "m4a", "wav", "flac", "aac", "aiff"]

    override init() {
        super.init()
        if UserDefaults.standard.object(forKey: "bgm_volume") != nil {
            self.volume = UserDefaults.standard.float(forKey: "bgm_volume")
        }
        restorePlaylist()
    }

    var currentTrackName: String {
        guard !playlist.isEmpty, currentIndex < playlist.count else { return "未选择音乐" }
        return playlist[currentIndex].deletingPathExtension().lastPathComponent
    }

    func setFiles(_ urls: [URL], autoPlay: Bool = true) {
        let valid = urls.filter { Self.supportedExtensions.contains($0.pathExtension.lowercased()) }
        guard !valid.isEmpty else { return }
        playlist = valid
        currentIndex = 0
        savePlaylist()
        if autoPlay {
            playCurrent()
        }
        onStatusChanged?()
    }

    func loadFolder(_ folderURL: URL, autoPlay: Bool = true) {
        guard let items = try? FileManager.default.contentsOfDirectory(
            at: folderURL,
            includingPropertiesForKeys: nil,
            options: [.skipsHiddenFiles]
        ) else { return }
        let sorted = items
            .filter { Self.supportedExtensions.contains($0.pathExtension.lowercased()) }
            .sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
        setFiles(sorted, autoPlay: autoPlay)
    }

    func togglePlayPause() {
        guard enabled, !playlist.isEmpty else { return }
        if isPlaying {
            audioPlayer?.pause()
            isPlaying = false
        } else if let player = audioPlayer {
            player.play()
            isPlaying = true
        } else {
            playCurrent()
        }
        onStatusChanged?()
    }

    func nextTrack() {
        guard enabled, !playlist.isEmpty else { return }
        currentIndex = (currentIndex + 1) % playlist.count
        playCurrent()
    }

    func stop() {
        audioPlayer?.stop()
        audioPlayer = nil
        isPlaying = false
        onStatusChanged?()
    }

    private func playCurrent() {
        guard enabled, !playlist.isEmpty else { return }
        let url = playlist[currentIndex]
        do {
            let player = try AVAudioPlayer(contentsOf: url)
            player.delegate = self
            player.volume = volume
            player.numberOfLoops = playlist.count == 1 ? -1 : 0
            player.prepareToPlay()
            player.play()
            self.audioPlayer = player
            self.isPlaying = true
            onStatusChanged?()
        } catch {
            NSLog("[BGMPlayer] Failed to play %@: %@", url.lastPathComponent, error.localizedDescription)
        }
    }

    nonisolated func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        Task { @MainActor [weak self] in
            guard let self = self, self.audioPlayer === player, !self.playlist.isEmpty else { return }
            self.currentIndex = (self.currentIndex + 1) % self.playlist.count
            self.playCurrent()
        }
    }

    private func savePlaylist() {
        let paths = playlist.map { $0.path }
        UserDefaults.standard.set(paths, forKey: "bgm_playlist_paths")
    }

    private func restorePlaylist() {
        guard let paths = UserDefaults.standard.stringArray(forKey: "bgm_playlist_paths") else { return }
        let urls = paths.map { URL(fileURLWithPath: $0) }.filter { FileManager.default.fileExists(atPath: $0.path) }
        if !urls.isEmpty {
            playlist = urls
        }
    }
}

// MARK: - MCP music control
extension BGMPlayer {
    func control(_ payload: BGMControlPayload) throws -> [String: Any] {
        guard enabled else { throw ControlError("wallpaper_disabled") }
        let action = payload.action
        guard ["play", "pause", "next", "set_volume", "load"].contains(action) else {
            throw ControlError("Unknown BGM action: " + action, status: "400 Bad Request")
        }
        if payload.path != nil && action != "load" {
            throw ControlError("path is only valid with action=load.", status: "400 Bad Request")
        }
        if let value = payload.volume {
            guard value.isFinite, value >= 0, value <= 1 else {
                throw ControlError("volume must be between 0 and 1.", status: "400 Bad Request")
            }
            guard action == "set_volume" || action == "load" else {
                throw ControlError("volume is only valid with set_volume or load.", status: "400 Bad Request")
            }
        }

        switch action {
        case "load":
            guard let path = payload.path, !path.isEmpty else {
                throw ControlError("load requires path.", status: "400 Bad Request")
            }
            let expanded = (path as NSString).expandingTildeInPath
            guard expanded.hasPrefix("/") else {
                throw ControlError("Audio path must be absolute.", status: "400 Bad Request")
            }
            let url = URL(fileURLWithPath: expanded).standardizedFileURL
            let fm = FileManager.default
            var isDirectory: ObjCBool = false
            guard fm.fileExists(atPath: url.path, isDirectory: &isDirectory) else {
                throw ControlError("Audio path does not exist.", status: "404 Not Found")
            }
            let candidates: [URL]
            if isDirectory.boolValue {
                candidates = try fm.contentsOfDirectory(
                    at: url,
                    includingPropertiesForKeys: nil,
                    options: [.skipsHiddenFiles]
                ).sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
            } else {
                candidates = [url]
            }
            let files = candidates.filter { candidate in
                guard Self.supportedExtensions.contains(candidate.pathExtension.lowercased()),
                      let attrs = try? fm.attributesOfItem(atPath: candidate.path) else { return false }
                return (attrs[.type] as? FileAttributeType) == .typeRegular
            }
            guard let first = files.first else {
                throw ControlError("No supported audio files found.")
            }
            try startControlledPlayback(first, count: files.count, volume: payload.volume.map { Float($0) } ?? volume)
            playlist = files
            currentIndex = 0
            if let value = payload.volume {
                volume = Float(value)
            }
            savePlaylist()
            onStatusChanged?()

        case "set_volume":
            guard let value = payload.volume else {
                throw ControlError("set_volume requires volume between 0 and 1.", status: "400 Bad Request")
            }
            volume = Float(value)
            onStatusChanged?()

        case "play":
            guard playlist.indices.contains(currentIndex) else {
                throw ControlError("No music loaded. Use action=load first.")
            }
            if let current = audioPlayer {
                if !current.isPlaying && !current.play() {
                    throw ControlError("Unable to resume audio playback.")
                }
                isPlaying = true
            } else {
                try startControlledPlayback(playlist[currentIndex], count: playlist.count, volume: volume)
            }
            onStatusChanged?()

        case "pause":
            audioPlayer?.pause()
            isPlaying = false
            onStatusChanged?()

        case "next":
            guard !playlist.isEmpty else {
                throw ControlError("No music loaded. Use action=load first.")
            }
            let index = (currentIndex + 1) % playlist.count
            try startControlledPlayback(playlist[index], count: playlist.count, volume: volume)
            currentIndex = index
            onStatusChanged?()

        default:
            throw ControlError("Unknown BGM action: " + action, status: "400 Bad Request")
        }

        var result: [String: Any] = [
            "ok": true,
            "action": action,
            "playing": isPlaying,
            "volume": Double(volume),
            "trackCount": playlist.count
        ]
        if playlist.indices.contains(currentIndex) {
            result["currentIndex"] = currentIndex
            result["track"] = playlist[currentIndex].lastPathComponent
            result["path"] = playlist[currentIndex].path
        } else {
            result["track"] = NSNull()
            result["path"] = NSNull()
        }
        return result
    }

    private func startControlledPlayback(_ url: URL, count: Int, volume: Float) throws {
        let nextPlayer = try AVAudioPlayer(contentsOf: url)
        nextPlayer.delegate = self
        nextPlayer.volume = volume
        nextPlayer.numberOfLoops = count == 1 ? -1 : 0
        nextPlayer.prepareToPlay()
        guard nextPlayer.play() else {
            throw ControlError("Unable to start audio playback: " + url.lastPathComponent)
        }
        audioPlayer?.stop()
        audioPlayer = nextPlayer
        isPlaying = true
    }
}
