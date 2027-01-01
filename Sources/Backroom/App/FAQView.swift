import SwiftUI

/// Short help page. Model names come from the active provider.
struct FAQView: View {
    @EnvironmentObject var store: AppStore

    var body: some View {
        ScrollView {
            MarkdownView(text: Self.faq(store.activeProvider))
                .padding(24)
        }
        .frame(minWidth: 520, minHeight: 560)
    }

    static func faq(_ p: Provider) -> String {
        let main = p.mainModel.replacingOccurrences(of: "[1m]", with: "")
        let fast = p.fastModel.isEmpty ? main : p.fastModel
        let modelText: String
        if p.canUsePro {
            let cost = p.proCostRange.map { "about \($0) the main model per token" } ?? "much more than the main model"
            modelText = """
            **Model** (**Auto / Main / Pro**) can be chosen on a task's page and in the … menu. **Auto** sends clearly hard work
            (High or Max thinking) to the Pro model (`\(p.proName)`) and ordinary work to `\(main)`. Triage assigns Pro only to
            genuinely hard problems (an unclear-cause bug, concurrency or performance work, security, a deep design with real
            trade-offs) and never for UI, docs, broad edits, tests or reviews; Pro costs \(cost). A task Triage marks Pro waits for
            your OK on its card (Settings → General → Ask before Triage starts a task on Pro), and the agent can move a
            conversation to Pro for a genuinely hard step and back on the same session. Main and Pro pin the model. Other
            providers and providers without a Pro model never change.
            """
        } else {
            modelText = "This provider has no usable Pro model: every task and conversation stays on the main model (`\(main)`)."
        }
        return """
        # Backroom FAQ

        ## When does Claude ask, and when does it just work?
        It just works, and asks only when it matters: approaches with different outcomes, an unclear goal, something
        very complex. After 8 minutes or 150 changed lines it has to check its own work against what you asked. If that is
        fine it goes on; if not, it stops and asks. After 30 minutes without you it always waits.

        In a task, larger work is split into parts. After each one Backroom runs the project's check itself; if that
        fails twice, it stops. You can undo a part. To see every part before the next one, choose **Stops → After every
        part**. All limits are in **Settings → General**.

        ## What does Effort do?
        It is how deep the model thinks. **Auto** rates each message and part: ordinary work thinks little, hard work and
        reviews think more. Pick **Low**, **High** or **Max** at the top to fix it for one conversation. With **Model → Auto**
        on a provider with a Pro model, High and Max thinking run on Pro.

        ## Which model does the work?
        Active provider: **\(p.name)**. `\(main)` plans and works, sub-agents use `\(fast)`. Change the models in **Settings → Providers**.

        \(modelText)

        ## Permission modes
        Choose one under **Permissions** in the … menu. It can change at any time, even while a task runs.

        | Mode | What runs without asking |
        |---|---|
        | Auto (default) | reading, edits inside the project, and commands the fast model judges low-risk. Pushes, uploads, deletes outside the project, sudo, keys and release scripts are asked. If the check fails, it asks. |
        | Plan | read-only; ends with a plan for you to approve |
        | Bypass permissions | everything (enable it in Settings first) |

        Blocked folders and the deny rules in settings apply in every mode.

        ## What does it cost?
        **Show Details** in the … menu shows the estimate for the open conversation, from the prices in
        **Settings → Providers**. Titles and Auto's checks count towards the daily pace. DeepSeek is half price off-peak (outside Mon–Fri 01–04 and 06–10 UTC).

        ## Does anything go to Claude or Anthropic?
        No. Backroom runs the Claude Code program, but every model request goes to the active
        provider. Claude Code's telemetry and auto-update are turned off.

        ## Where are my rules, skills and memory?
        Settings → **Import from Claude Code** links your global `CLAUDE.md`, subagents, skills and
        memory. Memory is shared: what is remembered here is also seen by Claude Code.

        ## What are the "Claude" conversations in a project?
        Past Claude Code conversations that worked on that project. They open read-only;
        **Continue** copies the conversation into Backroom and goes on with the active provider.
        The original is never changed. Ones that touched a blocked folder are never shown.

        ## General vs. a project
        General runs in your home folder. Click a project in the tab bar across the top (⇧⌘P)
        to turn the whole window to it. Right-click a conversation → Move to, to file it in another project.

        ## What does incognito keep?
        **New Incognito Session** in General (⌥⌘N) saves no conversation and uses no memory. It is gone
        when you end it or quit Backroom. Files it changes stay changed, its messages still go to the
        provider, and its cost counts as usual.

        ## Where do I start?
        With **Triage**, the only one you talk to: say what you want done. It splits the work into tasks, decides who
        does each, checks the result, and tells you by itself how it goes. You answer a question right on its row in the list, and click **Merge**.

        ## What is a thread?
        One task, listed beside the chat by what it needs. Click it to watch it work and to talk to it. It is a piece of work in its own copy of the code on its own branch. Your project folder stays as it is
        until you merge. **New Separate Chat** (right-click the project's name) works in the project folder itself instead.

        ## What is the Board?
        The same threads in columns, and what is still to do. Drag a card to start, stop or merge it. Triage keeps it; you can add to it. It has a
        timeline only when you have named dates, to Triage or on the board. Nobody makes them up.

        ## How does a task's work get into my project?
        **Changes** shows it file by file; click a line to comment, then **Send to agent**.
        **Merge** puts everything on the base branch as one commit and closes the task and removes its branch. Nothing is
        pushed. **Discard** closes the task without merging and keeps its branch.

        ## What is the side chat?
        A small thread of its own for each conversation and task, opened with ⌘; or with `/btw` and your question. It shows beside the info panel,
        which stays visible. Claude answers from what the conversation already knows, with no tools,
        also while it works, and nothing asked there becomes part of the conversation. Each thread keeps
        its own saved history and goes away with its conversation or task.

        ## Approvals
        When the model wants to run a command or change a file, an orange bar appears:
        **Allow**, **Deny**, or **Allow all edits this task**.

        ## Managing conversations
        - Old conversations are folded under **History**.
        - Drag projects to reorder them. Drag a conversation onto a project to move it.
        - In General, select a conversation and press **Delete**; anywhere, right-click → Delete. Backroom
          conversations go to the Trash; Claude ones are only hidden.
        - **Titles:** a new conversation gets a short AI title after its first answer (fast
          model, well under a cent). Right-click a conversation → **Summarize Title**, or a
          project → **Summarize All Titles** (skips ones you named yourself).
        """
    }
}
