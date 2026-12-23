# 设置

按 ⌘, 打开（Windows 是 Ctrl+,）。

## General

| 选项 | 作用 |
|---|---|
| Effort | 新对话默认的[细致程度](effort.md) |
| Text size | 字的大小，也可以用 ⌘+ 和 ⌘− |
| Allow bypass permissions | 允许使用“什么都不问”的模式。关掉后，正在用它的对话会回到 Auto |
| Remote access (Tailscale) | 让你的其他电脑控制这一台，见[远程控制](remote.md) |
| Import from Claude Code | 把你在 Claude Code 里的全局 `CLAUDE.md`、帮手、技能和记忆接过来用 |
| Open config folder | 打开配置文件夹 `~/.claude-ds` |
| Edit blocked folders | 写下[不让它碰的文件夹](permissions.md) |

导入用的是链接，不是复制，所以记忆是两边共用的：在 Backroom 里记下的，Claude Code 也能看到。

## Providers：换模型

左边是模型服务的列表，绿色 **Active** 是正在用的那个。

- **添加**：点 **+**，选 DeepSeek、Ollama（在自己电脑上跑），或 Custom（任何兼容 Anthropic 接口的服务）。
- **切换**：选中后点 **Use this provider**。所有对话都会改用它。
- **Models**：**Main** 是干活的主模型，**Fast** 用来做权限检查、起标题和当帮手，**Pro** 可以不填。
- **Prices**：每一百万 token 的单价，只用来估算费用。服务涨价或降价时，请自己改这里。
