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
        let pro = p.proModel.isEmpty ? main : p.proModel
        let fast = p.fastModel.isEmpty ? main : p.fastModel
        return """
        # Backroom FAQ

        ## Which model does each Effort use?
        Active provider: **\(p.name)**

        | Effort | What happens | Use it for |
        |---|---|---|
        | Quick | `\(main)` just does it, one-line progress notes | questions, explanations, one-line fixes, running a script |
        | Standard (default) | a **direction card** if the task is unclear; `\(main)` writes a short plan and builds; if the change is over ~20 lines, 1 × `\(fast)` reviews the diff | everyday changes, small features, UI tweaks |
        | Thorough | always a **direction card** first; `\(main)` plans, 2 × `\(fast)` critique, **you approve the plan**, `\(main)` builds and tests, 2 × `\(fast)` review in parallel, **1 × `\(pro)`** decides what to fix (the only pro call), 1 fix round | new features, hard bugs, anything touching data or a release |

        Thinking depth: low on Quick, medium on Standard, high on Thorough. Only Thorough uses the
        pro model, once (the final verdict). Thorough stops for your approval of the plan, so it
        cannot run far in the wrong direction. Writing "quick" in a message skips the review steps
        for that message. Change the models in **Settings → Providers**.

        ## Permission modes
        Click the mode chip next to **Send**. It can change at any
        time, even while a task runs.

        | Mode | What runs without asking |
        |---|---|
        | Auto (default) | reading, edits inside the project, and commands the fast model judges low-risk. Pushes, uploads, deletes outside the project, sudo, keys and release scripts are asked. If the check fails, it asks. |
        | Manual | nothing: asks before edits and most commands |
        | Accept edits | file edits; commands are still asked |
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
        **New Session** starts in General (runs in your home folder). Drag a conversation onto a
        project, or right-click → Move to, to file it there. **New Task** inside a project starts
        there directly.

        ## Approvals
        When the model wants to run a command or change a file, an orange bar appears:
        **Allow**, **Deny**, or **Allow all edits this task**.

        ## Managing the sidebar
        - Drag projects to reorder them. Drag a conversation onto a project to move it.
        - Select a conversation and press **Delete** (or right-click → Delete). Backroom
          conversations go to the Trash; Claude ones are only hidden.
        - **Titles:** a new conversation gets a short AI title after its first answer (fast
          model, well under a cent). Right-click a conversation → **Summarize Title**, or a
          project → **Summarize All Titles** (skips ones you named yourself).
        """
    }
}
