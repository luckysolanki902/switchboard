# Set up Switchboard with Claude Code or Codex

Use this guide from an agent session with terminal access to the user’s logged-in macOS desktop. A cloud-only session can relay the commands from the [README](../README.md#install-on-macos).

## 1. Find out which profiles the user wants

Use the names and app types the user gave you. Ask for any missing names or whether to reuse the existing vendor account as one of the profiles. Labels such as Personal, Work, and Client are enough. Ask whether to open each profile now if the user hasn’t specified it.

## 2. Verify the local tools and install if needed

Check `uname -s` for Darwin. For an existing install, use `"$HOME/.local/bin/switchboard" list --json` or the known local Switchboard binary. If the existing version lacks `--json`, use `list`. Check for the official vendor app the user requested and point them to its vendor download if absent.

If Switchboard is missing and the user has asked to set it up, verify `swift --version`, then clone and build the published tag as shown in the [README](../README.md#install-on-macos). If the Command Line Tools prompt appears, ask the user to finish the macOS dialog and continue once the tools are available. Use the CLI’s full path if the shell lacks it on PATH. The following examples assume it’s on PATH.

## 3. Reuse profiles and add the missing ones

```sh
switchboard list --json
switchboard edit claude-main --name "Personal" --alias claude-personal
switchboard add claude "Work" --color blue --alias claude-work
switchboard add claude "Client" --color purple --alias claude-client
switchboard edit codex-main --name "Personal" --alias codex-personal
switchboard add codex "Work" --color green --alias codex-work
switchboard list --json
```

These commands illustrate the fresh five-account example. Adapt them to the requested names and current inventory. Use the profile’s stable ID for edits or opening once you have it. `isDefault: true` identifies the original profile for its vendor. Rename an existing profile only when the user asks for that change. If both services use a name like Work, match by app and name, for example `claude:Work` or `codex:Work`. Aliases must be unique across both vendors. Leave the alias out if the user needs only a desktop launcher.

Quote names with spaces and pass user-supplied values as arguments. Create ordinary profiles with `add`. Existing home-folder adoption or credential-storage changes require a specific user request. If a command reports partial success, list profiles again before retrying. If the profile exists and only its launcher failed, resolve the stated error and run `switchboard launchers`.

## 4. Open one profile and hand over sign-in

1. Run `switchboard app` to start the menu-bar app, then check `switchboard routing status`. With multiple profiles for a vendor, look for `local.switchboard.app` as its callback handler. If routing is off, ask before turning it on. Allow the menu-bar app a moment to register its handlers.
2. Run `switchboard open` with the intended profile ID. Tell the user which window you opened and ask them to finish sign-in in the official app and browser. For example, “I opened Claude Work. Please sign in with your work account, choose Claude Work if Switchboard asks, and tell me when you’re back in the app.”
3. Have the user verify the account shown in the app, then open the next profile. The browser may already have another account active, so the user should check it before approving. The user handles credentials, passkeys, one-time codes, callback links, and macOS permission dialogs. Keep these out of chat, commands, logs, and screenshots.
4. If the user also wants terminal access, use `switchboard run <profile>` with the matching vendor CLI. Claude Code may need a separate interactive sign-in. Let the user complete any required authentication in their terminal.

## 5. Report the result

Run `switchboard list` and, if anything failed, `switchboard doctor`. Report the requested names, their IDs or shortcuts, and which sign-ins the user confirmed. Opening a window or seeing a process marked running does not verify the account. Leave existing profiles and data in place throughout setup.
