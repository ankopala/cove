import AppKit
import Darwin

if let status = CoveCommandLine.runIfRequested(arguments: CommandLine.arguments) {
    exit(status)
}

let application = NSApplication.shared
let applicationDelegate = CoveAppDelegate()
application.delegate = applicationDelegate
application.setActivationPolicy(.regular)
application.run()
