# Switchboard

Run multiple Claude and Codex accounts side by side on one Mac. Give each profile a name, color, and launcher. Open the right account from the menu bar, Finder, Dock, Spotlight, or the terminal.

Switchboard is an independent macOS utility. It launches the official vendor apps with separate local profile folders. The Codex profiles open the ChatGPT desktop app that includes Codex. [OpenAI’s macOS app guide](https://help.openai.com/en/articles/9275200-downloading-the-chatgpt-macos-app)

## Install on macOS

- Switchboard builds on macOS 13 or later, on Apple silicon or Intel. The current ChatGPT desktop app requires macOS 14 or later. [Claude Desktop requirements](https://support.claude.com/en/articles/10065433-install-claude-desktop) · [ChatGPT desktop requirements](https://help.openai.com/en/articles/9275200-downloading-the-chatgpt-macos-app)
- Install the official app for each service you want to use. For terminal use, install the corresponding CLI separately. [Claude downloads](https://claude.com/download) · [ChatGPT downloads](https://chatgpt.com/download/)
- Install Xcode Command Line Tools if needed with `xcode-select --install`. Wait for macOS to finish, then verify that `swift --version` reports Swift 5.9 or newer.

```sh
git clone --branch v1.0.0 https://github.com/luckysolanki902/switchboard.git
cd switchboard
sh scripts/install.sh
export PATH="$HOME/.local/bin:$PATH"
switchboard list
```

The installer builds a local, ad-hoc signed app at `~/Applications/Switchboard.app` and starts it in the menu bar. It creates a **Main** profile for each vendor app that uses its original local account data. Add the `export PATH` line to your shell startup file if you want `switchboard` on your PATH in new terminals. Its full path is `~/.local/bin/switchboard`.

## Ask Claude or Codex to set it up

Paste this into a local Claude Code or Codex session on your Mac and replace the example names with yours.

> Follow the `https://github.com/luckysolanki902/switchboard/blob/v1.0.0/docs/agent-setup.md`. Set up Claude Personal, Claude Work, Claude Client, Codex Personal, and Codex Work. Reuse my original accounts as Personal where appropriate and keep my existing profiles. Open one profile at a time and ask me to sign in or verify the account myself.

The agent guide covers installing, naming, reusing, creating, and opening profiles, then handing sign-in back to you. [Agent setup guide](docs/agent-setup.md)

## Example with five accounts

On a fresh setup, rename the two original profiles and add three more. On an existing setup, start with `switchboard list` and use the displayed IDs for profiles you want to rename or open.

```sh
switchboard edit claude-main --name Personal --alias claude-personal
switchboard add claude Work --color blue --alias claude-work
switchboard add claude Client --color purple --alias claude-client
switchboard edit codex-main --name Personal --alias codex-personal
switchboard add codex Work --color green --alias codex-work
switchboard list
switchboard open claude-work
```

Complete sign-in in the app that opened. If the browser is already signed in to a different account, switch to the intended one before approving. If Switchboard asks which profile should get a callback, choose the profile where you started. Keep the menu-bar app running during sign-in.

Open the other profiles from the menu bar or with `switchboard open <profile>`. You can also add and edit profiles in **Profiles…** from the menu bar. Pin named launchers from `~/Applications/Switchboard` to the Dock. Use the named launchers for **both** Codex accounts since the shared ChatGPT icon can bring a different running account forward. The original Claude profile is available through the menu bar and `switchboard open claude-main`.

## Terminal use

```sh
switchboard run claude-work
switchboard run codex-work -- exec "fix the tests"
```

`run` passes your arguments to the vendor CLI and sets `CLAUDE_CONFIG_DIR` or `CODEX_HOME` for the selected profile. Claude Desktop and Claude Code have separate sign-ins. Codex uses the same profile home for the desktop app and CLI. An API key already set in your shell can override the profile’s CLI login, and `run` warns about that.

For optional zsh or Bash shortcuts, add `eval "$(switchboard shell-init)"` to your shell startup file after the PATH line. You can then type the alias directly.

## Commands

| Command | Purpose |
| --- | --- |
| `list [--json]` | List profiles. Plain output includes running state. JSON returns profile metadata for scripts. |
| `add <claude\|codex> <name> [--color C] [--icon S] [--alias A]` | Create a profile and launcher. |
| `edit <profile> [--name N] [--color C] [--icon S] [--alias A]` | Rename or restyle an existing profile. |
| `open <profile>` | Open or focus a profile’s desktop window. |
| `run <profile> [-- args…]` | Run the corresponding vendor CLI. |
| `app` / `launchers` | Start the menu-bar app or rebuild the named launchers. |
| `routing [on\|off\|status]` | Manage routing for browser callbacks. |
| `tint [on\|off\|status]` / `login-item [on\|off\|status]` | Manage window outlines or start at login. |
| `icons` / `doctor [--thorough]` | List appearance options or check your setup. |
| `remove <profile>` | Remove a profile from Switchboard and keep its data. |

Refer to a profile by ID, alias, or a qualified name such as `claude:Work`. Run `switchboard help` for the full command list.

## Troubleshooting

- **The sign-in link opens a different window.** Run `switchboard app` and check `switchboard routing status`. With routing enabled and multiple profiles for that vendor, Switchboard registers as its callback handler while the menu-bar app runs. Restart sign-in in the intended profile when the handler is ready. macOS may ask whether Switchboard can control the vendor app to deliver the callback.
- **A launcher is missing.** Run `switchboard launchers`. If the CLI says an unrelated app occupies a launcher name, pick a different profile name.
- **The wrong account appears.** Run `switchboard doctor`. Check the profile’s label and the account shown by the official app. If Doctor reports a different account folder, quit the affected window and reopen it through its named launcher or `switchboard open`.
- **The CLI is missing.** Use `"$HOME/.local/bin/switchboard" list` or check the PATH line. If you only installed the desktop vendor apps, install their CLIs before using `run`.

Profile data lives under `~/Library/Application Support/Switchboard`. The original profiles normally use the vendor apps’ standard locations. See [Security and local data](SECURITY.md).

## Update, uninstall, or develop

Check out the desired [release](https://github.com/luckysolanki902/switchboard/releases), review the changes, and rerun `sh scripts/install.sh` to update the app and refresh launchers. To uninstall the app and launchers while keeping profile data, run `sh scripts/uninstall.sh`.

```sh
swift test
sh scripts/build.sh  # writes dist/Switchboard.app
```
