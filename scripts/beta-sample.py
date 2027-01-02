#!/usr/bin/env python3
"""Fills Backroom Beta with made-up projects: cards in every list, tasks in every state.

Everything is under ~/.backroom-beta, which only the Beta uses. Quit the Beta first.
--reset throws the Beta's data away and makes the sample again.
"""
import json, os, shutil, subprocess, sys, uuid
from datetime import date, datetime, timedelta, timezone

HOME = os.path.expanduser("~")
ROOT = HOME + "/.backroom-beta"
CONFIG, WORK, PROJECTS = ROOT + "/.claude-ds", ROOT + "/.backroom", ROOT + "/Projects"
NOW = datetime.now(timezone.utc)


def when(days=0, hours=0):
    """A date as the app saves it: seconds since 2001."""
    return (NOW + timedelta(days=days, hours=hours) - datetime(2001, 1, 1, tzinfo=timezone.utc)).total_seconds()


def day(n):
    return (date.today() + timedelta(days=n)).isoformat()


def new_id():
    return str(uuid.uuid4()).upper()


def write(path, text):
    os.makedirs(os.path.dirname(path), exist_ok=True)
    with open(path, "w", encoding="utf-8") as f:
        f.write(text)


def save(path, data):
    write(path, json.dumps(data, ensure_ascii=False, indent=2))


def git(folder, *args):
    who = ["-c", "user.name=Sample", "-c", "user.email=sample@example.com", "-c", "commit.gpgsign=false"]
    out = subprocess.run(["git", "-C", folder, *who, *args], check=True, capture_output=True, text=True)
    return out.stdout.strip()


class Sample:
    """One project with its repository, tasks and board."""

    def __init__(self, name, folder, files):
        self.id, self.name, self.folder = new_id(), name, folder
        self.path = f"{PROJECTS}/{folder}"
        self.items, self.numbers, self.places, self.tasks, self.count = [], {}, {}, [], 0
        for file, text in files.items():
            write(f"{self.path}/{file}", text)
        git(self.path, "init", "-q", "-b", "main")
        self.commit("First version")

    def commit(self, words):
        git(self.path, "add", "-A")
        git(self.path, "commit", "-q", "-m", words)
        return git(self.path, "rev-parse", "HEAD")

    def number(self, card, place):
        self.count += 1
        self.numbers[card.lower()] = self.count
        if place:
            self.places[card.lower()] = place

    def item(self, title, note=None, place=None, due=None, said=None, done=None):
        card = {"id": new_id(), "title": title, "createdAt": when(-6)}
        if note:
            card["note"] = note
        if due:
            card.update(due=due, said=said, byHand=True)
        if done is not None:
            card["doneAt"] = when(done)
        self.items.append(card)
        self.number(card["id"], place)

    def task(self, title, request, phase="active", change=None, said=None, place=None, closed=None, **more):
        short = uuid.uuid4().hex[:4]
        branch = f"backroom/sample-{short}"
        folder = f"{WORK}/worktrees/{self.folder}-{self.id[:4].lower()}/sample-{short}"
        t = {"id": new_id(), "projectID": self.id, "title": title, "draftTitle": False, "request": request,
             "projectPath": self.path, "repo": self.path, "subdir": "", "baseBranch": "main",
             "baseCommit": git(self.path, "rev-parse", "HEAD"), "branch": branch, "worktree": folder,
             "effort": "natural", "conversations": [], "phase": phase, "wasRunning": False, "unread": False,
             "createdAt": when(-1), "fromChat": True}
        if phase == "active":
            os.makedirs(os.path.dirname(folder), exist_ok=True)
            git(self.path, "worktree", "add", "-q", "-b", branch, folder)
            for file, text in (change or {}).items():
                write(f"{folder}/{file}", text)
            talk = str(uuid.uuid4())
            t["conversations"] = [{"id": talk, "role": "coder", "startedAt": when(-1)}]
            # The last turn is one the chat has already been told about.
            t.update(turns=1, reported=1, lastWords=said)
            self.transcript(talk, folder, request, said)
        if closed is not None:
            t["closedAt"] = when(closed)
        if phase == "merged":
            t["mergedCommit"] = t["baseCommit"]
        t.update(more)
        self.tasks.append(t)
        self.number(t["id"], place)

    def transcript(self, talk, folder, request, said):
        slug = "".join(c if c.isalnum() else "-" for c in folder)
        last, lines = None, []
        for role, content in (("user", request), ("assistant", [{"type": "text", "text": said}])):
            me = str(uuid.uuid4())
            lines.append(json.dumps({
                "type": role, "uuid": me, "parentUuid": last, "sessionId": talk, "cwd": folder, "isSidechain": False,
                "userType": "external", "timestamp": NOW.strftime("%Y-%m-%dT%H:%M:%S.000Z"),
                "message": {"role": role, "content": content}}, ensure_ascii=False))
            last = me
        write(f"{CONFIG}/projects/{slug}/{talk}.jsonl", "\n".join(lines) + "\n")

    def finish(self):
        save(f"{WORK}/projects/{self.id.lower()}/board.json",
             {"items": self.items, "nextNumber": self.count + 1, "numbers": self.numbers, "places": self.places})


PAGE = """<!doctype html>
<html lang="zh">
<head><meta charset="utf-8"><title>小咖啡馆</title></head>
<body>
<h1 style="color: #5b3a1e">小咖啡馆</h1>
<p>每天都开门。</p>
<ul>
  <li>美式 18</li>
  <li>拿铁 24</li>
</ul>
</body>
</html>
"""


def cafe():
    p = Sample("小咖啡馆", "cafe", {"README.md": "# 小咖啡馆\n\n一个假的网站，给 Backroom Beta 随便试。\n", "index.html": PAGE})
    p.task("菜单加上价格单位", "价格后面加上“元”。", change={"index.html": PAGE.replace("18", "18 元").replace("24", "24 元")},
           said="两个价格后面都加上了“元”，改的是 index.html。", unread=True)
    p.task("标题换成绿色", "标题颜色换成深绿色。", change={"index.html": PAGE.replace("#5b3a1e", "#1e5b3a")},
           said="正在改标题的颜色。", wasRunning=True)
    p.task("做一个营业时间页面", "新建 hours.html，写上每天 8 点到 20 点营业。", phase="setup", queued=True, paused=True)
    p.task("图片加载太慢", "首页图片加载太慢，压缩一下。", phase="setup", queued=True, paused=True, place="later")
    p.item("首页加一张店面照片", note="先用占位图也可以", place="soon")
    p.item("准备开业活动的页面", place="soon", due=day(5), said="开业活动五天后要上线")
    p.item("加英文版")
    p.item("会员积分", note="想清楚怎么算再做")
    p.item("订座表单", due=day(20), said="订座二十天内做好")
    p.item("定好网站的颜色", done=-0.2)
    p.item("买域名", done=-9)
    p.task("做首页", "做一个最简单的首页。", phase="merged", closed=-1)
    p.task("加上店名", "首页最上面写店名。", phase="merged", closed=-6)
    p.finish()
    return p


def notes():
    p = Sample("便签小工具", "notes", {"README.md": "# 便签小工具\n\n另一个假项目。\n",
                                   "notes.py": "notes = []\n\n\ndef add(text):\n    notes.append(text)\n"})
    for title in ("支持删除便签", "按日期排序", "导出成文本文件"):
        p.item(title)
    p.finish()
    return p


def main():
    running = subprocess.run(["pgrep", "-f", "Backroom Beta.app/Contents/MacOS"], capture_output=True).returncode == 0
    if running:
        sys.exit("Quit Backroom Beta first.")
    if os.path.exists(CONFIG + "/backroom-projects.json") or os.path.exists(PROJECTS):
        if "--reset" not in sys.argv[1:]:
            sys.exit(f"The Beta has data already, in {ROOT}. --reset throws it away.")
        for folder in (CONFIG, WORK, PROJECTS, ROOT + "/General"):
            shutil.rmtree(folder, ignore_errors=True)
    setup = os.path.join(os.path.dirname(os.path.abspath(__file__)), "setup-ds-config.sh")
    subprocess.run([setup], check=True, env={**os.environ, "CLAUDE_DS_DIR": CONFIG}, stdout=subprocess.DEVNULL)
    # Not even the owner's rules and sub-agents for Claude Code: what is tried here changes nothing of theirs.
    if os.path.islink(CONFIG + "/agents"):
        os.unlink(CONFIG + "/agents")
    with open(CONFIG + "/CLAUDE.md", encoding="utf-8") as f:
        rules = [line for line in f if not line.startswith("@")]
    write(CONFIG + "/CLAUDE.md", "".join(rules))
    samples = [cafe(), notes()]
    save(CONFIG + "/backroom-projects.json", [{"id": p.id, "name": p.name, "path": p.path} for p in samples])
    save(CONFIG + "/backroom-tasks.json", [t for p in samples for t in p.tasks])
    print("Made", ", ".join(p.name for p in samples), "in", ROOT)


if __name__ == "__main__":
    main()
