# Development

Rules for anyone changing Backroom, people and coding agents alike (including agents
running inside Backroom on this repo).

## Build and check
On the macOS line (`mac/dev`):
```sh
swift build                        # debug build
./scripts/build-app.sh             # release app in dist/
```
Headless self-tests live in `Sources/Backroom/SelfTest.swift` (run the debug binary with
`BACKROOM_SELFTEST_DIR=<empty dir>` plus the variables listed there). Run the ones that cover
what you changed before committing.

## Repository branches
- **`main`** — the repository front page: `README.md`, `docs/` and `LICENSE` only. It holds
  no code and is changed only for repository management the owner has approved.
- **`mac/dev`** — the macOS line (`Sources/` etc.; Mac feature branches are `mac/<name>`).
- **`win/dev`** — the Windows line (`windows/`; Windows feature branches are `win/<name>`).
- **`feature/windows`** — frozen, read-only archive of the old Windows line: never commit
  to, push to, rename or delete it. The old `dev` branch was deleted; its history is kept
  in `mac/dev` and `win/dev`.

## Mac and Windows: two lines, never merged
The macOS app (`Sources/` etc.) and the Windows app (`windows/`) are developed on two
separate branch groups.

**Reading across lines is allowed.** Run `git fetch origin` and read the other line with
`git show origin/win/dev:<path>` (Mac side: `git show origin/mac/dev:<path>`), to see how it
solved something.

**Check the other line's changelog every time.** At the start of each session and before a
new task, check `git show origin/win/dev:CHANGELOG.md` (Windows line: `origin/mac/dev`) for
bug fixes or changes the other line made since the last check. At the owner's next message,
remind them of anything new and ask whether to sync it to this line (re-implement it on
`mac/dev`; never merge or cherry-pick).

**Writing across lines is off by default.** An ordinary "go ahead" (for example on a Mac
task) does not count as permission to touch a Windows branch, and the other way round.
- Never merge, rebase or cherry-pick one line onto the other, and never open cross-branch
  pull requests (PR #1 stays unmerged).
- Do not commit, push, rename or delete anything on the other line's branch without the
  owner's explicit permission for that exact action. Before doing it, tell the owner which
  branch and files you will change and wait for a clear yes; that confirmation must exist in
  the conversation — never assume it.
- To bring a change over, read the other line's commit and re-implement it in your own line's
  code and docs. Shared files (`README.md`, `CHANGELOG.md`, `docs/`) are maintained
  independently on each line.
- Push only to your own line's branch. Never force-push or delete a shared branch.

Repository protection covers `mac/**`, `win/**` and the archived `feature/windows`:
force-push and deletion are blocked for everyone.

## Commits: few and complete
- **One commit per finished task**, not per step. A task is one owner request, or a group of
  small fixes that belong together. Work in progress stays uncommitted until it builds and
  has been checked.
- The commit carries everything for that task: code, docs, and its line under
  `## [Unreleased]` in `CHANGELOG.md`.
- Found a mistake before pushing? Amend the commit instead of adding a fix-up commit.
- Message: a short imperative summary line; a bullet list in the body if the task has parts.
  Commits are authored by the owner; no AI attribution lines.
- Small tasks go straight to `mac/dev`. A milestone (many files, several days) gets one
  `mac/<name>` branch and one pull request into `mac/dev`; delete the branch after merging.
- Releases are made on `mac/dev`; `main` holds no code and never receives release merges.

## Versions and releases
- Versions are `X.Y.Z`. **Releases are patch releases by default** (`0.2.0` → `0.2.1`).
  Change `Y` only when the owner asks for it.
- Changes collect under `## [Unreleased]` and ship together; nothing is installed after
  every change.
- A release is **one commit**, `Release vX.Y.Z`:
  1. move the Unreleased entries under `## [X.Y.Z] - YYYY-MM-DD` (headings `Added`,
     `Changed`, `Fixed`, `Removed`, in that order); released headings are never rewritten;
  2. set `VERSION` in `scripts/build-app.sh`;
  3. commit, push `mac/dev`.
- Deploy to the Mac: `./scripts/build-app.sh --install` copies the app into
  `/Applications`. Never quit or relaunch a running Backroom from a script or an agent;
  a task may be running in it. The owner restarts it.
