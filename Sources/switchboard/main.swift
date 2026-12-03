import AppKit
import Foundation
import SwitchboardCore

// One binary, three roles:
//  1. Inside a per-profile launcher bundle: open that profile, then quit.
//  2. Started by macOS as Switchboard.app (no arguments, no terminal): the menu-bar app.
//  3. Otherwise: the command-line tool.

if let profileID = Bundle.main.object(forInfoDictionaryKey: LauncherBuilder.profileKey) as? String {
    exit(LauncherMode.run(profileID: profileID))
}

let arguments = Array(CommandLine.arguments.dropFirst()).filter { !$0.hasPrefix("-psn_") }
if arguments.isEmpty && Bundle.main.bundleURL.pathExtension == "app" && isatty(STDIN_FILENO) == 0 {
    MenuBarApp.main()
}
exit(CLI.run(arguments))
