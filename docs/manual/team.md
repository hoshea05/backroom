# Triage 和团队

> 只有 Mac 版有。

每个项目有一个小团队。最少只有两个成员：

- **Triage** 负责认识项目、建议团队怎么配。它不改你的文件。
- **Coder** 负责干活。

## 让 Triage 认识项目

新项目的主页上会有一张 Triage 卡片。

1. 点 **Start**。Triage 会读项目里的说明和文件，再问你几个问题。
2. 它写好建议后，点 **Review setup** 回到项目页查看。
3. 满意就点 **Use this setup**。想改就点 **Change it with Triage**，直接告诉它改哪里。**Dismiss** 是不要这份建议。

**在你点 Use this setup 之前，什么都不会生效。**

![Triage 的建议](images/triage.jpg)

建议里有这些内容：

| 名称 | 意思 |
|---|---|
| Project | 这个项目是什么 |
| Every agent knows | 每个成员都要知道的规矩和容易踩的坑 |
| Check | 用哪条命令检查改得对不对 |
| Setup command | 每个新任务开始前先运行的准备命令 |
| New tasks start from | 新任务从哪个分支开始 |
| 下面的成员 | 建议加入的帮手，点开能看到它的详细要求 |

这些设置存在 `~/.backroom` 里，不会往你的项目里加文件。

## 其他成员

常见的有 Reviewer（检查改动）和 Tester（测试）。Coder 干活时可以把一部分交给他们，侧边栏会显示现在是谁在做。

成员不会自己增加：

- **加人**：点 Team 右边的 **Change with Triage**，告诉它要什么样的成员。它提议后，你点 **Use this setup** 才生效。
- **移除**：在项目页的卡片上点右键，选 **Remove from team**。会马上生效，不再确认。
- **例外**：项目的 `.claude/agents` 文件夹里如果已经有成员，会直接显示出来，不用你确认。

想直接派活给某个成员，点他的卡片，写下要做的事。
