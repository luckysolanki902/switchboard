# Security and local data

Switchboard separates app state and CLI account folders by profile. The profiles run under the same macOS user and share that user’s filesystem access and browser. Check the browser account before approving a sign-in or connector.

| Area | Behavior |
| --- | --- |
| Distribution | Build Switchboard locally from a reviewed GitHub tag. The build uses Swift and Apple frameworks and produces an ad-hoc signed app. |
| Storage | Profile data is stored under `~/Library/Application Support/Switchboard/profiles/<id>/` in private folders. The profile configuration is validated and saved under a lock using atomic writes. |
| Credentials | New Codex homes default to Keychain storage. With `--file-auth`, Codex stores credentials in its local profile folder. Existing configurations are preserved. Claude Desktop and Claude Code manage their own sign-ins. |
| Desktop apps | Switchboard launches the official bundle and checks its vendor signature. Vendor apps retain control of their account logins and network connections. |
| Callbacks | While routing is active and a vendor has multiple profiles, Switchboard can receive that vendor’s links. Sensitive-looking links ask the user to choose a profile. The router sends the link to one vendor-signed process. Callback URLs are held in memory. |
| Permissions | macOS Automation permission supports handing a callback to a vendor app. |
| Removal | Removing a profile keeps its data by default. Explicit data deletion applies to the profile’s Switchboard-managed directory. Uninstalling Switchboard keeps profile data. |

Vendor updates can change how the apps use profile folders or hand back browser callbacks. Use `switchboard doctor` for local diagnostics. Confirm each signed-in account in the official app.

To report a suspected security issue, use GitHub’s private vulnerability reporting if available. Share reproduction details without including real profile data, tokens, credential files, or full callback URLs.
