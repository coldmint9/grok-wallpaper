import Foundation

@MainActor
final class GrokBotActivityWatcher {
    private static let preference = "watch_local_grok_bot"
    private let directory: String
    private var timer: Timer?
    private var previous: Snapshot?
    private var names: [String] = []
    private var firstWrite: TimeInterval?
    private var lastWrite: TimeInterval?
    private var working = false
    private var suppressedUntil: TimeInterval = 0
    var onState: ((String) -> Void)?

    var isEnabled = UserDefaults.standard.object(forKey: preference) as? Bool ?? true {
        didSet {
            UserDefaults.standard.set(isEnabled, forKey: Self.preference)
            start()
        }
    }

    init(directory: String = NSHomeDirectory() + "/Library/Application Support/Grok Bot/sand-client-persistence") {
        self.directory = directory
    }

    func start() {
        stop()
        guard isEnabled else { return }
        previous = snapshot()
        timer = Timer.scheduledTimer(withTimeInterval: 1.5, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.poll() }
        }
    }

    func stop() {
        timer?.invalidate()
        timer = nil
        resetActivity()
    }

    func manualOverride(now: TimeInterval = ProcessInfo.processInfo.systemUptime) {
        suppressedUntil = now + 25
        resetActivity()
    }

    private func resetActivity() {
        firstWrite = nil
        lastWrite = nil
        working = false
    }

    func poll(now: TimeInterval = ProcessInfo.processInfo.systemUptime) {
        let sample = snapshot()
        let changed = sample != previous && sample != nil
        previous = sample
        guard now >= suppressedUntil else { return }
        if let lastWrite, now - lastWrite > 7 {
            let sustained = firstWrite.map { lastWrite - $0 >= 12 } ?? false
            resetActivity()
            // Both players return to idle at the end of a celebration.
            onState?(sustained ? "celebrate" : "idle")
        }
        guard changed else { return }
        lastWrite = now
        if let firstWrite {
            if !working && now - firstWrite > 3.5 {
                working = true
                onState?("working")
            }
        } else {
            firstWrite = now
            onState?("thinking")
        }
    }

    private struct Stamp: Comparable {
        let seconds: Int
        let nanos: Int

        init(_ time: timespec) {
            seconds = time.tv_sec
            nanos = time.tv_nsec
        }

        static func < (lhs: Self, rhs: Self) -> Bool {
            (lhs.seconds, lhs.nanos) < (rhs.seconds, rhs.nanos)
        }
    }

    private struct Snapshot: Equatable {
        let directory: Stamp
        let newest: Stamp?
    }

    // Directory mtime tracks name changes. In-place writes still require one stat per file.
    private func snapshot() -> Snapshot? {
        let fd = open(directory, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else { return nil }
        defer { close(fd) }
        var info = stat()
        guard fstat(fd, &info) == 0 else { return nil }
        let modified = Stamp(info.st_mtimespec)
        if previous?.directory != modified {
            guard let entries = try? FileManager.default.contentsOfDirectory(atPath: directory) else { return nil }
            names = entries
        }
        var newest: Stamp?
        for name in names {
            guard fstatat(fd, name, &info, AT_SYMLINK_NOFOLLOW) == 0,
                  info.st_mode & S_IFMT == S_IFREG else { continue }
            let time = Stamp(info.st_mtimespec)
            if let newest, time <= newest { continue }
            newest = time
        }
        return Snapshot(directory: modified, newest: newest)
    }
}
