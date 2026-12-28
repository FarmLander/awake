import AppKit

if CommandLine.arguments.contains("--lid-guard") { exit(Lid.runGuard()) }

let app = NSApplication.shared
let delegate = App()
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.run()
