# Development

Rules for anyone changing Backroom, people and coding agents alike (including agents
running inside Backroom on this repo).

## Build and check
```sh
swift build                        # debug build
./scripts/build-app.sh             # release app in dist/
```
Headless self-tests live in `Sources/Backroom/SelfTest.swift` (run the debug binary with
`BACKROOM_SELFTEST_DIR=<empty dir>` plus the variables listed there). Run the ones that cover
what you changed before committing.

## Mac and Windows: two separate lines
The macOS app (`Sources/` etc.) and the Windows app (`windows/`) are developed separately on
two branches:
- **`dev`** is the macOS line. All Mac work, docs and releases for the Mac app go here.
- **`feature/windows`** is the Windows line. All Windows work goes here.

Do not merge, rebase or cherry-pick one line onto the other, do not open pull requests across
them, and push only to your own branch. Shared files (`README.md`, `CHANGELOG.md`, `docs/`)
are edited on each line independently. Both branches are protected against force-push and
deletion.

## Commits: few and complete
- **One commit per finished task**, not per step. A task is one owner request, or a group of
  small fixes that belong together. Work in progress stays uncommitted until it builds and
  has been checked.
- The commit carries everything for that task: code, docs, and its line under
  `## [Unreleased]` in `CHANGELOG.md`.
- Found a mistake before pushing? Amend the commit instead of adding a fix-up commit.
- Message: a short imperative summary line; a bullet list in the body if the task has parts.
  Commits are authored by the owner; no AI attribution lines.
- Small tasks go straight to `dev`. A milestone (many files, several days) gets one
  `feature/<name>` branch and one pull request into `dev`; delete the branch after merging.
- `dev` → `main` only at a release point the owner approves.

## Versions and releases
- Versions are `X.Y.Z`. **Releases are patch releases by default** (`0.2.0` → `0.2.1`).
  Change `Y` only when the owner asks for it.
- Changes collect under `## [Unreleased]` and ship together; nothing is installed after
  every change.
- A release is **one commit**, `Release vX.Y.Z`:
  1. move the Unreleased entries under `## [X.Y.Z] - YYYY-MM-DD` (headings `Added`,
     `Changed`, `Fixed`, `Removed`, in that order); released headings are never rewritten;
  2. set `VERSION` in `scripts/build-app.sh`;
  3. commit, push `dev`.
- Deploy to the Mac: `./scripts/build-app.sh --install` copies the app into
  `/Applications`. Never quit or relaunch a running Backroom from a script or an agent;
  a task may be running in it. The owner restarts it.
