import AppKit

if CommandLine.arguments.dropFirst().first == "--layered-proof" {
    do { try layeredProof() }
    catch { print(error.localizedDescription); exit(1) }
    exit(0)
}

if CommandLine.arguments.dropFirst().first == "--lighting-proof" {
    do { try lightingProof(framePath: CommandLine.arguments.dropFirst(2).first) }
    catch { print(error); exit(1) }
    exit(0)
}

MainActor.assumeIsolated {
    let app = NSApplication.shared
    let delegate = AppDelegate()
    app.delegate = delegate
    withExtendedLifetime(delegate) { app.run() }
}
