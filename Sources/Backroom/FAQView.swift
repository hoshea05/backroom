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
        return """
        # Backroom FAQ

        ## Which model does each Effort use?
        Active provider: **\(p.name)**

        | Effort | What happens | Use it for |
        |---|---|---|
        | Quick | `\(main)` just does it, one-line progress notes | questions, explanations, one-line fixes, running a script |
        | Standard (default) | a **direction card** if the task is unclear; `\(main)` writes a 2-line plan, builds and runs tests, then re-reads its own diff once (no reviewer subagent) | everyday changes, small fixes, UI tweaks |
        | Thorough | a **direction card** if the task is unclear; `\(main)` writes a short plan and builds; if the change is over ~20 lines, 1 × `\(fast)` reviews the diff | everyday changes, small features, multi-file edits |

        Thinking depth: low on Quick and Standard, medium on Thorough. Writing "quick" in a
        message skips the review steps for that message. Change the models in **Settings → Providers**.

        ## Permission modes
        Click the mode chip next to **Send**. It can change at any
        time, even while a task runs.

        | Mode | What runs without asking |
        |---|---|
        | Auto (default) | reading, edits inside the project, and commands the fast model judges low-risk. Pushes, uploads, deletes outside the project, sudo, keys and release scripts are asked. If the check fails, it asks. |
        | Plan | read-only; ends with a plan for you to approve |
        | Bypass permissions | everything (enable it in Settings first) |

        Blocked folders and the deny rules in settings apply in every mode.

        ## What does it cost?
        The number under **Send** is the estimate for the open conversation, from the prices in
        Settings → Providers. DeepSeek is half price off-peak (outside Mon–Fri 01–04 and 06–10 UTC).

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
        General runs in your home folder. Pick a project at the top left (⇧⌘P) to turn the whole
        window to it. Right-click a conversation → Move to, to file it in another project.

        ## What do Triage and the team do?
        **Triage** gets to know a project and proposes its setup: sub-agents such as a reviewer,
        what every agent must know, and how a new task is prepared. Nothing is used before you
        accept it. The **Coder** does the work of a task and can hand parts to the sub-agents; the
        sidebar shows who is at work. Sub-agents use the provider's fast model.

        ## Task or chat?
        A **task** (New, ⌘N) works in its own copy of the code on its own branch, so several can run
        at once. A **chat** works in the project folder itself.

        ## How does a task's work get into my project?
        **Changes** shows it file by file; click a line to comment, then **Send to agent**.
        **Merge** puts everything on the base branch as one commit and closes the task. Nothing is
        pushed. **Discard** closes the task without merging and keeps its branch.

        ## What is the side chat?
        Questions about a conversation that do not become part of it (⌘;, or `/btw` and your
        question). Claude answers from what it already knows, also while it works.

        ## Approvals
        When the model wants to run a command or change a file, an orange bar appears:
        **Allow**, **Deny**, or **Allow all edits this task**.

        ## Managing the sidebar
        - Old conversations are folded under **History**.
        - Drag projects to reorder them. Drag a conversation onto a project to move it.
        - Select a conversation and press **Delete** (or right-click → Delete). Backroom
          conversations go to the Trash; Claude ones are only hidden.
        - **Titles:** a new conversation gets a short AI title after its first answer (fast
          model, well under a cent). Right-click a conversation → **Summarize Title**, or a
          project → **Summarize All Titles** (skips ones you named yourself).
        """
    }
}
