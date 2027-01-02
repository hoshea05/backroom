# 遇到问题

## 提示 No API key

设置 → Providers → 选中正在用的服务 → **Add Key…**。

## 发了消息没有反应

1. 确认装了 Claude Code：在终端里运行 `claude --version`，应该显示版本号。
2. 看窗口右上角的余额是不是用完了。
3. 用 Ollama 的话，确认它正在运行。

## 建不了任务

| 提示 | 怎么办 |
|---|---|
| need a git repository | 项目还没用 git 管理。可以在 Chat 里让它帮你设置并提交一次 |
| at least one commit | 先提交一次 |
| submodules | 暂时不支持，请用 Chat |
| That folder is blocked | 这个文件夹在你的屏蔽名单里，见[权限](permissions.md) |

## Setup failed

准备命令出错了，页面上有它的输出。常见原因是命令写错，或者缺少工具。不需要这条命令的话，点 **Start without the setup command** 跳过。要改命令，就把这个任务 **Discard…** 掉，再建一个新任务，写上正确的 **Setup command**。

## 合并不了

- **Merge 按钮是灰的**：还没有改动，或者它还在干活、在等你回答。
- **提示 conflicts**：点 **Let the agent resolve it**，做完再合并一次。
- **提示 git could not update it**：你的项目文件夹里有没提交的改动，会被覆盖。先提交或移开，再合并。什么都没有丢。
- **提示需要 git 2.38**：更新 [Git](https://git-scm.com/downloads/win)。

## 任务里找不到我刚改的东西

任务从已经提交的内容开始。先把改动提交，再建新任务。

## 旧对话不见了

看右边列表下面的 **History**。还没有的话，可能在别的项目或 General 里。

## Backroom 退出后，活会丢吗

不会丢，但会停下。再打开后任务显示 **Interrupted**，点 **Continue** 接着做。

## 我的内容会发给谁

只发给你选的模型服务，不会发给 Anthropic。用 Ollama 的话就留在自己电脑上。Backroom 的数据存在 `~/.claude-ds` 和 `~/.backroom`。

## 还是不行

在 [GitHub 上提一个问题](https://github.com/hoshea05/backroom/issues)，写清楚你做了什么、看到了什么提示。那里是公开的，请不要贴出 API key。
