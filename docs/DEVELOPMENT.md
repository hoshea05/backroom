# Development

Rules for branches, commits, versions and releases are the same for both lines and live on `main`:
[docs/DEVELOPMENT.md](https://github.com/hoshea05/backroom/blob/main/docs/DEVELOPMENT.md).
**Read them before changing anything** (offline: `git show origin/main:docs/DEVELOPMENT.md`).

This is the Windows line (`win/dev`). The app is in `windows/` (Electron).

## Build and check
```sh
cd windows && npm ci
npm test            # Node tests: core logic + session protocol against a fake claude
npm run smoke       # Electron end-to-end UI check (needs a desktop session)
npm run dist        # Windows Setup installer in windows/release
```
Run the tests and the smoke check before committing. `windows.yml` builds and tests every push to
`win/**` that changes the app; the installer is attached to the run.

Never quit or relaunch a running Backroom from a script or an agent; a task may be running in it.
