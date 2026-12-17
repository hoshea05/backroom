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

        | Effort | Does the work | Plans and verdict | Reviewers |
        |---|---|---|---|
        | Quick | `\(main)` | none | none |
        | Standard | `\(main)` | `\(main)` (writes its own plan) | 1 × `\(fast)` |
        | Thorough | `\(main)` | `\(pro)` | 2 × `\(fast)` on the plan, 3 × `\(fast)` on the code |

        Thinking depth: medium on Quick, high on Standard and Thorough.
        Change the models in **Settings → Providers**.

        ## When do I pick which?
        - **Quick**: questions, explanations, one-line fixes.
        - **Standard**: everyday changes.
        - **Thorough**: features and bug fixes you care about. Slower, still cheap.
        - Writing "quick" in a message skips the review steps for that message.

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
        """
    }
}
