import SwiftUI

extension SelfTest {
    /// The weekly report says what git and the task list say, and nothing else.
    /// With `BACKROOM_SELFTEST_OUT=<folder>` it also draws the window.
    static func runWeekTest(_ dir: String) {
        let check = Checks("WEEK")
        let repo = dir + "/shop", path = ClaudeSession.loginPath
        try? FileManager.default.createDirectory(atPath: repo, withIntermediateDirectories: true)
        let now = Date(), week = WeekReport.week(of: now), before = week.start.addingTimeInterval(-3 * 86400)
        // Inside this week, also in its first minutes.
        let today = max(week.start.addingTimeInterval(1), now.addingTimeInterval(-60))
        func git(_ args: String..., date: Date = Date()) -> String {
            let time = ISO8601DateFormatter().string(from: date)
            return GitWorktree.run(["-c", "user.name=t", "-c", "user.email=t@t", "-c", "commit.gpgsign=false"] + args, in: repo, path: path,
                                   env: ["GIT_COMMITTER_DATE": time, "GIT_AUTHOR_DATE": time]).out.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        func commit(_ file: String, _ text: String, _ message: String, _ date: Date) -> String {
            try? text.write(toFile: repo + "/" + file, atomically: true, encoding: .utf8)
            _ = git("add", "-A"); _ = git("commit", "-q", "-m", message, date: date)
            return git("rev-parse", "HEAD")
        }
        _ = git("init", "-q", "-b", "main")
        let old = commit("a.txt", "1\n", "旧的", before)
        let login = commit("登录.txt", "1\n2\n3\n", "修好登录\n\n登录页在断网时不再卡住。", today)
        let cart = commit("a.txt", "2\n", "购物车加优惠码", today)
        _ = commit("b.txt", "x\n", "手动改了说明", today)

        let store = AppStore()
        let project = Project(name: "小店", path: repo)
        store.projects = [project]
        func task(_ title: String, _ phase: WorkTask.Phase, closed: Date? = nil, commit: String? = nil, created: Date = today, _ more: (inout WorkTask) -> Void = { _ in }) {
            var t = WorkTask(projectID: project.id, title: title, request: "x", projectPath: repo, repo: repo, subdir: "", baseBranch: "main",
                             branch: "b", worktree: dir + "/none", effort: "low")
            t.phase = phase; t.closedAt = closed; t.mergedCommit = commit; t.createdAt = created
            more(&t)
            store.allTasks.append(t)
        }
        task("上周的事", .merged, closed: before, commit: old, created: before)
        task("修好登录", .merged, closed: today, commit: login) { $0.lastWords = "不该出现"; $0.conversations = [.init(id: "s1", role: .coder, startedAt: today)] }
        task("购物车加优惠码", .merged, closed: today, commit: cart) { $0.lastWords = "**加好了**，结账时可以填 `优惠码`。\n\n细节" }
        task("换主题色", .discarded, closed: today)
        task("查支付方式", .discarded, closed: today) { $0.answered = true; $0.lastWords = "用系统自带的就行。" }
        task("导出订单", .active) {
            $0.plan = TaskPlan(parts: [.init(title: "a"), .init(title: "b")])
            $0.plan?.current = 1
        }
        task("发邮件", .setup) { $0.queued = true }
        TurnLog.add(TurnRecord(start: today, end: today, kind: .turn, project: project.id, session: "s1", provider: "DeepSeek", deepSeek: true,
                               use: [.init(model: "m", miss: 1, cost: 1.5)]))
        TurnLog.add(TurnRecord(start: today, end: today, kind: .turn, project: project.id, session: "chat", provider: "DeepSeek", deepSeek: true,
                               use: [.init(model: "m", miss: 1, cost: 0.5)]))

        let text = store.weekReport(project, of: now).draft(git: path)
        print(text)
        func has(_ what: String, _ part: String) { check(what, text.contains(part), part) }
        has("the sum", "完成 2 个任务，改了 2 个文件（+4 −1 行），还有 2 个开着。")
        has("a finished task with its files and cost", "1 个文件，+3 −0，约 ¥1.50)")
        has("the commit's own words", "  登录页在断网时不再卡住。")
        has("Chinese file names", "`登录.txt`")
        check("the agent's words only where the commit says nothing", !text.contains("不该出现") && text.contains("它最后说：加好了，结账时可以填 优惠码。"))
        has("an open task and its part", "- 导出订单 (等你看，第 2 段，共 2 段)")
        has("a task that has not started", "- 发邮件 (还没开始)")
        has("a discarded one", "## 放弃的\n\n- 换主题色")
        has("what was looked into is not thrown away", "## 查清楚的\n\n- 查支付方式：用系统自带的就行。")
        check("commits outside tasks", text.contains("- 手动改了说明") && !text.contains("- 修好登录"))
        has("the week's cost", "约 ¥2.00")
        check("nothing of last week", !text.contains("上周") && !text.contains("旧的"))
        let last = store.weekReport(project, of: before).draft(git: path)
        check("last week on its own", last.contains("完成 1 个任务") && last.contains("上周的事") && !last.contains("导出订单") && !last.contains("## 花费"), last)
        if let out = option("OUT") {
            for dark in [false, true] {
                snapshot(WeekReportView(text: text).environmentObject(store).frame(width: 760, height: 780), out + "/week-\(dark ? "dark" : "light").png", dark: dark)
            }
        }

        store.allTasks = []
        let empty = store.weekReport(Project(name: "Shop", path: repo), of: now.addingTimeInterval(-60 * 86400)).draft(git: path)
        check("an empty week says so, in English without Chinese tasks", empty.contains("No task was merged this week.") && empty.contains("0 tasks finished"), empty)

        check.finish()
    }
}
