# Development

Rules for anyone changing Backroom, people and coding agents alike (including agents
running inside Backroom on this repo). This is the only full copy; `docs/DEVELOPMENT.md` on each
line holds that line's build and check steps.

## Repository branches
- **`main`** — the repository front page: `README.md`, `docs/`, `LICENSE` and the release
  workflow (`.github/workflows/release.yml`). It holds no app code. Release tags `vX.Y.Z`
  point at commits on `main`.
- **`mac/dev`** — the macOS line (`Sources/` etc.; Mac feature branches are `mac/<name>`).
- **`win/dev`** — the Windows line (`windows/`; Windows feature branches are `win/<name>`).

The old `dev` and `feature/windows` branches were deleted; their history is kept in
`mac/dev` and `win/dev`.

## Mac and Windows: two lines, never merged
The macOS app (`Sources/` etc.) and the Windows app (`windows/`) are developed on two
separate branch groups.

**Reading across lines is allowed.** Run `git fetch origin` and read the other line with
`git show origin/win/dev:<path>` or `git show origin/mac/dev:<path>`, to see how it solved
something.

**Compare the two changelogs before a release, not before every task.** When a release is being
prepared, read the other line's `## [Unreleased]` section and list for the owner what one line
has and the other lacks.

**Write to your own line by default.** Work on both lines when the owner's request names both
(for example "do it on both"); that request covers the edits, commits and pushes it needs.
A go-ahead for one line alone does not cover the other.
- Never merge, rebase or cherry-pick one line onto the other, and never open cross-branch
  pull requests. To bring a change over, read the other line's commit and re-implement it.
- The user manual is `docs/manual` on `mac/dev`; the README on `main` links to it. The Windows app
  carries its own version in `windows/manual`. A change that users can see updates its page in the
  same commit.
- `README.md`, `CHANGELOG.md` and `docs/ARCHITECTURE.md` are kept separately on each line.
- Never force-push or delete `main`, `win/dev` or `mac/dev`; the repository blocks both.
- Feature branches (`win/<name>`, `mac/<name>`) are temporary. One merged by pull request is
  deleted by GitHub; delete any other once all its commits are in the line's dev branch.

## Build and check
Each line documents its own steps:
[macOS](https://github.com/hoshea05/backroom/blob/mac/dev/docs/DEVELOPMENT.md),
[Windows](https://github.com/hoshea05/backroom/blob/win/dev/docs/DEVELOPMENT.md).
Every pull request into `mac/dev`, and every push to `mac/dev` or `win/**`, that changes the app is also
built and tested on GitHub, with an installer to download from the run. The Mac one is an Intel build, for testing.

## Commits: few and complete
- **One commit per finished task**, not per step. A task is one owner request, or a group of
  small fixes that belong together. Work in progress stays uncommitted until it builds and
  has been checked. (A Mac change written without a Mac may go to a `mac/<name>` branch first,
  and a pull request into `mac/dev` lets GitHub build it.)
- The commit carries everything for that task: code, docs, and its line under
  `## [Unreleased]` in `CHANGELOG.md`.
- **A failed run sends the owner an email.** Trial builds on GitHub report errors in their log and
  end green; only a finished change gets the real check, once.
- Found a mistake before pushing? Amend the commit instead of adding a fix-up commit.
- Message: a short imperative summary line; a bullet list in the body if the task has parts.
  Commits are authored by the owner; no AI attribution lines.
- Small tasks go straight to your line's dev branch (`mac/dev` or `win/dev`). A milestone
  (many files, several days) gets one `<line>/<name>` feature branch and one pull request
  into that line's dev branch.
- Releases are published from `main` (see below); `main` holds no app code.

## Versions and releases
- Versions are `X.Y.Z`. **Releases are patch releases by default** (`0.2.0` → `0.2.1`).
  Change `Y` only when the owner asks for it.
- Changes collect under `## [Unreleased]` and ship together; nothing is installed after
  every change.
- **Both platforms release the same version number when they release together**, and every release lives on `main`.
  A macOS-only release is allowed when the Windows line does not match the tag: the Windows job is skipped and the release
  has no Windows installer:
  1. On `mac/dev`, make the release commit `Release vX.Y.Z` (one commit): move the
     Unreleased entries under `## [X.Y.Z] - YYYY-MM-DD` (headings `Added`, `Changed`,
     `Fixed`, `Removed`, in that order; released headings are never rewritten), set
     `VERSION` in `scripts/build-app.sh`, and push `mac/dev`. On `win/dev`, make the
     matching `Release vX.Y.Z` commit with its own changelog and `version` in
     `windows/package.json` when Windows ships in the same release. If `win/dev` has a different version, leave it and
     release macOS alone; the workflow skips Windows and publishes the macOS installer only.
     Check `README.md` and `docs/` on `main` against both changelogs in every release, and update
     what is out of date there. App code never goes to `main`, and no pull request may bring it.
  2. On `main`, tag the current commit and push the tag:
     `git tag vX.Y.Z main && git push origin vX.Y.Z`. A release needs the owner's
     explicit go-ahead. "Release X.Y.Z" covers all of it: the version commits on both lines,
     their pushes and the tag.
  3. The `Release` workflow on `main` (`.github/workflows/release.yml`) builds the macOS app
     from `mac/dev` and, when `win/dev` has the same version, the Windows installer from `win/dev`, then publishes
     **one GitHub Release** `vX.Y.Z` titled `Backroom vX.Y.Z` with the installers
     (`Backroom-X.Y.Z-mac.dmg`, and `Backroom.Setup.X.Y.Z.exe` when Windows is included). The macOS job fails if
     `mac/dev`'s version does not match the tag; without a matching `win/dev` version the Windows job is skipped.
     (GitHub also lists automatic Source code zip/tar.gz links on every release; they are not installers.)
- Tags are `vX.Y.Z` only (no `mac-v…` / `win-v…` tags; the old `win-v0.2.2` release is the
  one historical exception). On the Releases page, anyone can pick the version and platform
  installer they want; each installer is standalone.
- Deploy to the Mac: `./scripts/build-app.sh --install` copies the app into
  `/Applications`. Never quit or relaunch a running Backroom from a script or an agent;
  a task may be running in it. The owner restarts it.
