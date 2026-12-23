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
what you changed before committing. `mac.yml` builds and self-tests pull requests into
`mac/dev` and pushes to `mac/dev` that change the app; the attached DMG is an Intel build, for testing.

`docs/manual` is the only copy of the user manual: the app and the README on `main` both show it. A
change the user can see updates its page in the same commit. A new page needs a line in the list in
`docs/manual/README.md`.

Never quit or relaunch a running Backroom from a script or an agent; a task may be running in it.
The owner restarts it.
