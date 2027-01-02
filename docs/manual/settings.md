# 设置

按 ⌘, 打开（Windows 是 Ctrl+,）。

## General

| 选项 | 作用 |
|---|---|
| Stops | 新对话默认[什么时候停下来等你](effort.md) |
| One stretch of work takes at most … minutes | 改了文件之后，连续做多久就要自查，默认 8 分钟 |
| and changes at most … lines | 改多少行就要自查，默认 400 行 |
| and starts at most … sub-agents | 一次最多叫几个帮手，默认 1 个，帮手很花钱 |
| Wait for me after … minutes on its own | 你不在时最多自己做多久，默认 30 分钟 |
| Compact long conversations at | 对话多长时自动压缩成摘要，Auto 按你的习惯定，也可以关掉 |
| Text size | 字的大小，也可以用 ⌘+ 和 ⌘− |
| Allow bypass permissions | 允许使用“什么都不问”的模式。关掉后，正在用它的对话会回到 Auto |
| Ask before Triage starts a task on Pro | Triage 给任务指定 Pro 后，先停在卡片上问你 **Start on Main** 还是 **Start on Pro**，再动手（默认开；只有设了 Pro 模型的 DeepSeek 才有这一项） |
| Import from Claude Code | 把你在 Claude Code 里的全局 `CLAUDE.md`、帮手、技能和记忆接过来用 |
| Open config folder | 打开配置文件夹 `~/.claude-ds` |
| Edit blocked folders | 写下[不让它碰的文件夹](permissions.md) |

导入用的是链接，不是复制，所以记忆是两边共用的：在 Backroom 里记下的，Claude Code 也能看到。

## Providers：换模型

左边是模型服务的列表，绿色 **Active** 是正在用的那个。

- **添加**：点 **+**，选 DeepSeek、Ollama（在自己电脑上跑），或 Custom（任何兼容 Anthropic 接口的服务）。
- **切换**：选中后点 **Use this provider**。所有对话都会改用它。
- **Models**：**Main** 是干活的主模型，**Fast** 用来做权限检查、起标题和当帮手，**Pro** 可以不填。在 DeepSeek 上填了和 Main 不同的 Pro 之后，只有你自己选 Pro 时才会用它，见 [Effort 和 Stops](effort.md)。
- **Prices**：每一百万 token 的单价，只用来估算费用。服务涨价或降价时，请自己改这里。
