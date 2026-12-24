# Backroom 说明书

Backroom 让 Claude Code 用更便宜的模型（默认 DeepSeek）替你干活。你说要做什么，它去改文件、跑命令，有风险的动作会先问你。

界面上的按钮是英文，说明书里照原样写，方便你对照着找。没有特别说明的地方，讲的都是 Mac 版 0.4.1。

## 目录

1. [安装和第一次使用](install.md)
2. [项目和侧边栏](projects.md)
3. [Triage 和团队](team.md)
4. [任务：从交代到合并](tasks.md)
5. [对话：发消息、附件、旁聊](chat.md)
6. [权限：什么会先问你](permissions.md)
7. [Effort 和 Stops：想多深，什么时候停](effort.md)
8. [费用和信息栏](usage.md)
9. [设置](settings.md)
10. [远程控制另一台电脑](remote.md)
11. [快捷键](shortcuts.md)
12. [遇到问题](troubleshooting.md)
13. [名词解释](glossary.md)

## 五分钟上手

1. 按[安装和第一次使用](install.md)装好，填上 API key。
2. 点左上角的项目名，选 **Add a project folder…**，挑一个你的项目文件夹。
3. 点左侧的 **Project** 打开项目页，在 Triage 卡片上点 **Start**，让它先认识这个项目。不想做可以点 **Not now**。
4. 按 ⌘N，写下想做的事，点 **Start task**。
5. 状态变成 **Ready for you** 后，点 **Changes** 看它改了什么，满意就点 **Merge…**。

只是想问个问题，不用建任务，点项目页上的 **Chat** 就行。

## 哪些功能只有 Mac 版有

| 功能 | Mac | Windows |
|---|---|---|
| 对话、附件、Effort、权限、费用、设置 | 有 | 有 |
| 接着聊 Claude Code 里的旧对话 | 有 | 有 |
| 远程控制另一台电脑 | 有 | 有 |
| 项目页、Triage 和团队 | 有 | 没有 |
| 任务、Changes、Merge | 有 | 没有 |
| 旁聊（Side chat） | 有 | 没有 |
| 它干活时就能读到你的新消息 | 有 | 没有，要等这一轮结束 |
| 应用里的说明书 | 有 | 没有，请在 GitHub 上看 |
