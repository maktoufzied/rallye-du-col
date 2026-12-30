import AppKit
import Metal

setvbuf(stdout, nil, _IOLBF, 0)
if CommandLine.arguments.contains("--drivetest") {
    DriveTest.run()
} else if CommandLine.arguments.contains("--nettest") {
    if CommandLine.arguments.contains("--lan") { NetTest.lan() }
    NetTest.run()
} else if CommandLine.arguments.contains("--shot") || CommandLine.arguments.contains("--bench") {
    Headless.run()
} else {
    let app = NSApplication.shared
    let delegate = AppDelegate()
    app.delegate = delegate
    app.setActivationPolicy(.regular)
    app.run()
}
