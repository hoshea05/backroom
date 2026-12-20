# Development

Rules for branches, commits, versions and releases are the same for both lines and live on `main`:
[docs/DEVELOPMENT.md](https://github.com/hoshea05/backroom/blob/main/docs/DEVELOPMENT.md).
**Read them before changing anything** (offline: `git show origin/main:docs/DEVELOPMENT.md`).

This is the macOS line (`mac/dev`). The app is in `Sources/Backroom` (SwiftUI).

## Build and check
```sh
swift build                        # debug build
./scripts/build-app.sh             # release app in dist/
./scripts/build-app.sh --dmg       # release app + dist/Backroom-<VERSION>-mac.dmg
./scripts/build-app.sh --install   # copies the app into /Applications
```
Headless self-tests live in `Sources/Backroom/SelfTest.swift` (run the debug binary with
`BACKROOM_SELFTEST_DIR=<empty dir>` plus the variables listed there). Run the ones that cover
what you changed before committing. `mac.yml` builds and self-tests every push to `mac/**` that
changes the app; the DMG is attached to the run.

Never quit or relaunch a running Backroom from a script or an agent; a task may be running in it.
The owner restarts it.
