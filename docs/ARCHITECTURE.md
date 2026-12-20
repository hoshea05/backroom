# Architecture

The two apps are separate code lines, each with its own notes:
- [macOS](https://github.com/hoshea05/backroom/blob/mac/dev/docs/ARCHITECTURE.md) (SwiftUI)
- [Windows](https://github.com/hoshea05/backroom/blob/win/dev/docs/ARCHITECTURE.md) (Electron)

Both start the `claude` command line tool with their own settings folder (`~/.claude-ds`), talk
to it over its JSON stream, and speak the same remote protocol, so either can control the other.
