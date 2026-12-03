# Switchboard

For a request to install Switchboard or create, rename, and open accounts, follow the [agent setup guide](docs/agent-setup.md). Run setup in the user's logged-in macOS session, inventory existing profiles first, and hand all interactive sign-in steps to the user.

For source changes, run `swift test` and `sh scripts/build.sh`. Generated apps and local account data stay out of Git.

<!-- petal:start -->
## Petal work tracking for the maintainer’s registered workspace
Use the Petal skill for project work. Run `petal task list` from this source directory to read this workspace's tasks, revisions, statuses, and custom fields. Run `petal projects` and use an explicit `--project ID` if the directory is ambiguous. Never use another workspace as a fallback. Preserve evidence and IDs; use revision-checked CLI updates. Do not checkpoint or push without user authorization.
If the CLI is unavailable, report it; install Petal and run `petal setup`, then `petal init` in this project. Do not invent tracking results.
<!-- petal:end -->
