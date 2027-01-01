import SwiftUI

/// Above the input of a task: its plan as a compact progress card that opens to every part.
/// Drawn to match `docs/design/task-plan-progress.html`.
struct PlanCard: View {
    @EnvironmentObject var store: AppStore
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.textZoom) private var textZoom
    let task: WorkTask
    /// Not observed here: the header, rows and button watch the session themselves, so the whole
    /// card is not invalidated on every streamed line.
    let session: ClaudeSession
    let columnHeight: CGFloat
    @Binding var showChanges: Bool
    /// Explicit so the default (open for a new plan, closed while it works) can animate.
    @State private var expanded: Bool
    @State private var hovering = false
    @State private var showOutput = false

    private var theme: AppTheme { .of(colorScheme) }
    private var checkCommand: String { store.teams[task.projectID]?.check ?? "" }

    init(task: WorkTask, session: ClaudeSession, showChanges: Binding<Bool>, columnHeight: CGFloat = 0) {
        self.task = task
        self.session = session
        self.columnHeight = columnHeight
        self._showChanges = showChanges
        self._expanded = State(initialValue: task.plan?.state == .proposed)
    }

    var body: some View {
        if let plan = task.plan {
            Group {
                if store.partJobs[task.id] != nil, plan.state != .working {
                    busyCard()
                } else {
                    progressCard(plan)
                }
            }
            .frame(maxWidth: ChatLayout.width, alignment: .leading)
            .padding(.horizontal, 28).padding(.top, 8)
            .frame(maxWidth: .infinity)
            .onChange(of: PlanStateKey(taskID: task.id, state: plan.state)) { old, new in
                showOutput = false
                // Another task: start from that task's default.
                if old.taskID != new.taskID {
                    expanded = new.state == .proposed
                    return
                }
                // A new plan opens; starting or continuing a part folds the card to the compact progress bar.
                if new.state == .proposed, old.state != .proposed {
                    setExpanded(true)
                } else if new.state == .working, old.state != .working {
                    setExpanded(false)
                }
            }
            .onChange(of: PlanPositionKey(taskID: task.id, current: plan.current)) { _, _ in
                showOutput = false
            }
        }
    }

    private func setExpanded(_ value: Bool) {
        if reduceMotion {
            expanded = value
        } else {
            withAnimation(PlanMotion.fold) { expanded = value }
        }
    }

    // MARK: Card shell

    private func busyCard() -> some View {
        let look = PlanLook(theme: theme)
        return HStack(spacing: 8) {
            ChatSpinner()
            Text("One moment…").ui(13).foregroundStyle(look.text).lineLimit(1)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 10).fill(look.cardFill(hover: false)))
        .overlay(RoundedRectangle(cornerRadius: 10).stroke(look.cardStroke(hover: false)))
    }

    private func progressCard(_ plan: TaskPlan) -> some View {
        let look = PlanLook(theme: theme)
        return VStack(alignment: .leading, spacing: 0) {
            PlanHeader(plan: plan, taskID: task.id, checkCommand: checkCommand,
                       expanded: expanded, hovering: hovering, look: look, session: session) {
                setExpanded(!expanded)
            }
            if expanded {
                expandedBody(plan, look)
                    .transition(.opacity)
            } else {
                collapsedBody(plan, look)
                    .transition(.opacity)
            }
            if plan.state == .proposed {
                proposalActions(plan, look)
            } else if plan.state == .review {
                reviewActions(plan, look)
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 10).fill(look.cardFill(hover: hovering)))
        .overlay(RoundedRectangle(cornerRadius: 10).stroke(look.cardStroke(hover: hovering)))
        .shadow(color: hovering ? look.cardShadow : .clear, radius: 3, x: 0, y: 1)
        .onHover { hovering = $0 }
        .animation(reduceMotion ? nil : PlanMotion.hover, value: hovering)
    }

    // MARK: Body

    @ViewBuilder private func collapsedBody(_ plan: TaskPlan, _ look: PlanLook) -> some View {
        switch plan.state {
        case .working:
            PlanCompactInterrupted(task: task, look: look, session: session)
        case .review:
            reviewCompact(plan, look)
        case .proposed:
            EmptyView()
        }
    }

    @ViewBuilder private func expandedBody(_ plan: TaskPlan, _ look: PlanLook) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Rectangle().fill(look.divider).frame(height: 1)
                .padding(.top, 9)
            ScrollView(.vertical) {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(Array(plan.parts.enumerated()), id: \.offset) { i, p in
                        if plan.state == .working, i == plan.current {
                            PlanWorkingRow(task: task, index: i, total: plan.parts.count,
                                           part: p, look: look, session: session)
                        } else {
                            PlanPartRow(index: i, total: plan.parts.count, part: p,
                                        kind: rowKind(i, plan),
                                        result: i == plan.current && plan.state == .review ? plan.result : nil,
                                        failures: plan.failures, checkCommand: checkCommand,
                                        showOutput: $showOutput, look: look)
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(maxHeight: rowsMaxHeight)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.top, 6)
        }
    }

    /// The tallest the part list may grow: it scrolls inside the card when longer, so the actions
    /// and the input stay in view at any window height and text zoom.
    private var rowsMaxHeight: CGFloat {
        let height = columnHeight > 0 ? columnHeight : 640
        let zoom = CGFloat(min(max(textZoom, 1), 1.5))
        // Room for the task header, the card's own header and actions, the input and some transcript.
        let rest = 380 + 120 * (zoom - 1)
        return min(320, max(96, height - rest))
    }

    private func rowKind(_ i: Int, _ plan: TaskPlan) -> RowKind {
        if i < plan.current { return .done }
        if i == plan.current {
            switch plan.state {
            case .review: return .doneWaiting
            case .proposed: return .waitingStart
            case .working: return .done
            }
        }
        return .upcoming
    }

    @ViewBuilder private func reviewCompact(_ plan: TaskPlan, _ look: PlanLook) -> some View {
        if let r = plan.result {
            VStack(alignment: .leading, spacing: 5) {
                if let c = r.check {
                    PlanCheckSection(check: c, failures: plan.failures, showOutput: $showOutput, look: look)
                } else if r.files > 0 {
                    Text(checkCommand.isEmpty ? "Not checked: this project has no check command. Add one on the project's page."
                         : "The check did not run.")
                        .ui(12).foregroundStyle(look.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if !r.outside.isEmpty {
                    Label("Not in the plan: " + r.outside.joined(separator: ", "), systemImage: "exclamationmark.triangle")
                        .ui(12).foregroundStyle(look.warning).lineLimit(2).help(r.outside.joined(separator: "\n"))
                }
            }
            .padding(.top, 5)
        }
    }

    // MARK: Actions

    private func proposalActions(_ plan: TaskPlan, _ look: PlanLook) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 10) {
                PlanStartButton(session: session,
                                title: plan.current == 0 && !plan.undone ? "Start" : "Start part \(plan.current + 1)") {
                    store.startPart(task.id)
                }
            }
            Text("Or write below what should be different.").ui(12).foregroundStyle(look.secondary)
        }
        .padding(.top, 9)
    }

    private func reviewActions(_ plan: TaskPlan, _ look: PlanLook) -> some View {
        let r = plan.result
        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 10) {
                if r?.stopped != nil {
                    Button("Go on with this part") { store.resumePart(task.id) }.buttonStyle(.borderedProminent)
                    if !plan.isLast { Button("Next part") { store.startPart(task.id) } }
                } else if plan.isLast {
                    Button("Merge") { Task { await store.mergeNow(task.id) } }.buttonStyle(.borderedProminent)
                        .disabled(store.taskChanges[task.id]?.files.isEmpty ?? true)
                } else {
                    Button("Continue") { store.startPart(task.id) }.buttonStyle(.borderedProminent)
                        .help("Next: " + TooltipText.short(plan.parts[plan.current + 1].title))
                }
                if !showChanges { Button("Look at the changes") { showChanges = true } }
                if (r?.files ?? 0) > 0 {
                    Button("Undo this part") { store.undoPart(task.id) }
                        .help("Puts the files back as they were before this part. The undone work stays in the task's branch.")
                }
            }
            Text(plan.isLast ? "That was the last part. You can also write below what should be different."
                 : "Next: \(plan.parts[plan.current + 1].title). Or write below what should be different.")
                .ui(12).foregroundStyle(look.secondary).lineLimit(2)
        }
        .padding(.top, 9)
    }
}

private enum RowKind { case done, doneWaiting, waitingStart, upcoming }

private enum SegmentKind { case done, working, waitingCheck, waitingNumber, upcoming }

private struct PlanStateKey: Equatable {
    let taskID: UUID
    let state: TaskPlan.State
}

private struct PlanPositionKey: Equatable {
    let taskID: UUID
    let current: Int
}

// MARK: - Motion

private enum PlanMotion {
    /// Expand/collapse and the chevron turn: a short ease, never a bounce.
    static let fold: Animation = .easeInOut(duration: 0.22)
    static let chevron: Animation = .easeOut(duration: 0.15)
    static let hover: Animation = .easeOut(duration: 0.15)
}

// MARK: - Colours

/// The card's colours in Daylight Native (light) and Ink (dark).
private struct PlanLook {
    let theme: AppTheme
    var dark: Bool { theme.dark }
    var text: Color { theme.text }
    var secondary: Color { theme.secondary }

    func cardFill(hover: Bool) -> Color {
        dark ? Color(hex: 0x131722) : Color.black.opacity(hover ? 0.06 : 0.042)
    }
    func cardStroke(hover: Bool) -> Color {
        dark ? (hover ? Color(hex: 0x7FB2FF).opacity(0.45) : Color(hex: 0x222A3B))
            : Color.black.opacity(hover ? 0.13 : 0.06)
    }
    var cardShadow: Color { dark ? Color.black.opacity(0.32) : Color.black.opacity(0.06) }
    var divider: Color { dark ? Color(hex: 0x222A3B) : Color.black.opacity(0.07) }
    var segBG: Color { dark ? Color(hex: 0x0E121B) : Color.black.opacity(0.055) }
    var segText: Color { theme.secondary.opacity(0.9) }
    var green: Color { dark ? Color(hex: 0x63C98F) : Color(hex: 0x23744A) }
    var greenIcon: Color { dark ? Color(hex: 0x63C98F) : Color(hex: 0x2F9E63) }
    var greenSoft: Color { dark ? Color(hex: 0x63C98F).opacity(0.13) : Color(hex: 0xDDF1E4) }
    var blue: Color { dark ? Color(hex: 0x7FB2FF) : Color(hex: 0x2F7DF6) }
    var blueDeep: Color { dark ? Color(hex: 0x9AC4FF) : Color(hex: 0x2B5FC7) }
    var blueSoft: Color { dark ? Color(hex: 0x7FB2FF).opacity(0.13) : Color(hex: 0xE1ECFE) }
    var blueBorder: Color { blue.opacity(dark ? 0.42 : 0.40) }
    var orange: Color { dark ? Color(hex: 0xFF9E5E) : Color(hex: 0xE8852A) }
    var orangeDeep: Color { dark ? Color(hex: 0xFF9E5E) : Color(hex: 0xA45A12) }
    var orangeSoft: Color { dark ? Color(hex: 0xFF9E5E).opacity(0.14) : Color(hex: 0xFDEFDD) }
    var orangeBorder: Color { orange.opacity(dark ? 0.34 : 0.42) }
    var warning: Color { dark ? Color(hex: 0xFF9E5E) : .orange }
    var failure: Color { dark ? Color(hex: 0xFF7E74) : .red }
    var barTrack: Color { dark ? Color(hex: 0x0E121B) : Color.black.opacity(0.085) }
    var currentRowFill: Color { dark ? Color(hex: 0x1A2030) : Color.white.opacity(0.55) }
    var currentRowStroke: Color { dark ? Color(hex: 0x222A3B) : Color.black.opacity(0.05) }
    var badgeIdle: Color { dark ? Color(hex: 0x141925) : Color.black.opacity(0.055) }
    var effortBG: Color { dark ? Color(hex: 0x141925) : Color.black.opacity(0.05) }
    var summaryText: Color { theme.text.opacity(0.82) }
    var chevBG: Color { dark ? Color(hex: 0x131722) : Color.black.opacity(0.05) }
    var chevHoverBG: Color { dark ? Color(hex: 0x1A2030) : Color.white }
    var chevHoverStroke: Color { dark ? Color(hex: 0x303A50) : Color.black.opacity(0.10) }
    var outputBG: Color { dark ? Color(hex: 0x0E121B) : Color(hex: 0xF6F6F5) }
    var outputStroke: Color { dark ? Color(hex: 0x222A3B) : Color.black.opacity(0.06) }
    var checkHover: Color { dark ? Color.white.opacity(0.045) : Color.black.opacity(0.055) }
}

// MARK: - Header (strip and title)

/// Watches the session so the numbers and the working state follow it, without rebuilding the rows.
private struct PlanHeader: View {
    @EnvironmentObject var store: AppStore
    let plan: TaskPlan
    let taskID: UUID
    let checkCommand: String
    let expanded: Bool
    let hovering: Bool
    let look: PlanLook
    @ObservedObject var session: ClaudeSession
    let toggle: () -> Void

    private var checking: Bool { store.partJobs[taskID] != nil }
    private var active: Bool { session.isThinking || checking }
    private var minutes: Int { Int(session.stretchSeconds / 60) }

    var body: some View {
        Button(action: toggle) {
            VStack(alignment: .leading, spacing: 9) {
                strip
                headRow
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(expanded ? "Hide the plan" : "Show all parts")
        .accessibilityLabel(expanded ? "Collapse plan" : "Expand plan")
        .accessibilityValue(accessibilitySummary)
    }

    private var strip: some View {
        HStack(spacing: 5) {
            ForEach(Array(plan.parts.enumerated()), id: \.offset) { i, p in
                PlanSegment(kind: segmentKind(i), number: i + 1, look: look, tip: segmentTip(i, p))
            }
        }
        .frame(maxWidth: .infinity)
        .accessibilityHidden(true)
    }

    private var headRow: some View {
        HStack(alignment: .center, spacing: 8) {
            lead
                .frame(width: 16, height: 16)
                .accessibilityHidden(true)
            titleView
                .frame(maxWidth: .infinity, alignment: .leading)
                .layoutPriority(1)
            metaView
            chevronChip
                .accessibilityHidden(true)
        }
        .frame(minHeight: 22)
    }

    @ViewBuilder private var lead: some View {
        switch plan.state {
        case .proposed:
            Image(systemName: "list.bullet").ui(13).foregroundStyle(look.secondary)
        case .working:
            if active {
                ChatSpinner()
            } else {
                Image(systemName: "exclamationmark.circle").ui(13).foregroundStyle(look.orange)
            }
        case .review:
            Image(systemName: plan.result?.stopped != nil ? "exclamationmark.circle" : "checkmark.circle")
                .ui(13)
                .foregroundStyle(plan.result?.stopped != nil ? look.orange : look.greenIcon)
        }
    }

    @ViewBuilder private var titleView: some View {
        let total = plan.parts.count
        let n = plan.current + 1
        switch plan.state {
        case .proposed:
            HStack(alignment: .firstTextBaseline, spacing: 4) {
                Text(plan.undone ? "Part \(n) is undone" : plan.current == 0 ? "Plan" : "New plan for the rest")
                    .ui(13, .semibold).foregroundStyle(look.text).lineLimit(1)
                    .layoutPriority(1)
                Text("· \(total) part\(total == 1 ? "" : "s")")
                    .ui(13).foregroundStyle(look.secondary).lineLimit(1).fixedSize()
            }
        case .working:
            Text("Part \(n) of \(total) · \(plan.part?.title ?? "")")
                .ui(13, .medium).foregroundStyle(look.text).lineLimit(1).truncationMode(.tail)
                .layoutPriority(1)
        case .review:
            Text(plan.result?.stopped.map { "Part \(n) of \(total) stopped: \($0)" }
                 ?? "Part \(n) of \(total) is finished")
                .ui(13, .semibold).foregroundStyle(look.text).lineLimit(1).truncationMode(.tail)
                .layoutPriority(1)
        }
    }

    @ViewBuilder private var metaView: some View {
        let total = plan.parts.count
        switch plan.state {
        case .proposed:
            Text("Part \(plan.current + 1) of \(total) waits for you")
                .ui(12).foregroundStyle(look.secondary).monospacedDigit()
                .lineLimit(1).truncationMode(.tail)
        case .review:
            if let r = plan.result {
                HStack(spacing: 4) {
                    Text(r.files == 0 ? "No files changed" : "\(r.files) file\(r.files == 1 ? "" : "s") changed")
                        .ui(12).foregroundStyle(look.secondary).monospacedDigit()
                        .lineLimit(1).truncationMode(.tail)
                    PlanDiffText(added: r.added, removed: r.deleted, size: 12)
                        .fixedSize()
                }
            }
        case .working:
            if checking {
                Text("Checking the result…")
                    .ui(12).foregroundStyle(look.secondary)
                    .lineLimit(1).truncationMode(.tail)
                    .help(checkCommand.isEmpty ? "Looking at the result"
                          : "Looking at the result and running \(checkCommand)…")
            } else if active {
                Text("\(minutes) of \(store.partMinutes) min · \(session.stretchLines) of \(store.partLines) lines")
                    .ui(12).foregroundStyle(look.secondary).monospacedDigit()
                    .lineLimit(1).truncationMode(.tail)
                    .help("Then it checks its own work")
            } else {
                Text("Interrupted").ui(12).foregroundStyle(look.secondary)
                    .lineLimit(1)
            }
        }
    }

    private var chevronChip: some View {
        ZStack {
            Circle()
                .fill(hovering ? look.chevHoverBG : look.chevBG)
                .overlay {
                    if hovering {
                        Circle().stroke(look.chevHoverStroke, lineWidth: 0.5)
                    }
                }
                .shadow(color: hovering ? Color.black.opacity(look.dark ? 0 : 0.08) : .clear, radius: 2, x: 0, y: 1)
            Image(systemName: "chevron.down")
                .ui(10, .semibold)
                .foregroundStyle(hovering ? look.text : look.secondary)
                .rotationEffect(.degrees(expanded ? 180 : 0))
        }
        .frame(width: 24, height: 24)
    }

    private func segmentKind(_ i: Int) -> SegmentKind {
        if i < plan.current { return .done }
        if i == plan.current {
            switch plan.state {
            case .working: return active ? .working : .waitingNumber
            case .review: return .waitingCheck
            case .proposed: return .waitingNumber
            }
        }
        return .upcoming
    }

    private func segmentTip(_ i: Int, _ p: TaskPlan.Part) -> String {
        let base = "Part \(i + 1) of \(plan.parts.count) · \(p.title)"
        if i < plan.current { return base + " · done" }
        if i == plan.current {
            switch plan.state {
            case .working: return base + (active ? " · working" : " · interrupted")
            case .review: return base + " · finished, waiting for you"
            case .proposed: return base + " · waits for you"
            }
        }
        return base + " · next"
    }

    private var accessibilitySummary: String {
        let total = plan.parts.count
        let n = plan.current + 1
        switch plan.state {
        case .proposed:
            let title = plan.undone ? "Part \(n) is undone" : plan.current == 0 ? "Plan" : "New plan for the rest"
            return "\(title), \(total) part\(total == 1 ? "" : "s"), part \(n) of \(total) waits for you"
        case .working:
            let title = plan.part?.title ?? ""
            if checking { return "Part \(n) of \(total) \(title), checking the result" }
            if active {
                return "Part \(n) of \(total) \(title), \(minutes) of \(store.partMinutes) min, \(session.stretchLines) of \(store.partLines) lines"
            }
            return "Part \(n) of \(total) \(title), interrupted"
        case .review:
            let title = plan.result?.stopped.map { "Part \(n) of \(total) stopped: \($0)" }
                ?? "Part \(n) of \(total) is finished"
            guard let r = plan.result else { return title }
            let files = r.files == 0 ? "no files changed" : "\(r.files) file\(r.files == 1 ? "" : "s") changed"
            return "\(title), \(files)"
                + (r.added > 0 ? ", +\(r.added)" : "")
                + (r.deleted > 0 ? ", −\(r.deleted)" : "")
        }
    }
}

// MARK: - Segments and bars

private struct PlanSegment: View {
    let kind: SegmentKind
    let number: Int
    let look: PlanLook
    let tip: String
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 6).fill(background)
            switch kind {
            case .done, .waitingCheck:
                Image(systemName: "checkmark").ui(10, .semibold).foregroundStyle(foreground)
            case .working, .waitingNumber, .upcoming:
                Text("\(number)").ui(10.5, .semibold).foregroundStyle(foreground).monospacedDigit()
            }
            if kind == .working, !reduceMotion {
                SegmentGleam(color: .white.opacity(0.65))
            }
        }
        .frame(maxWidth: .infinity)
        .frame(height: 20)
        .clipShape(RoundedRectangle(cornerRadius: 6))
        .overlay {
            switch kind {
            case .working: RoundedRectangle(cornerRadius: 6).stroke(look.blueBorder, lineWidth: 1)
            case .waitingCheck, .waitingNumber: RoundedRectangle(cornerRadius: 6).stroke(look.orangeBorder, lineWidth: 1)
            case .done, .upcoming: EmptyView()
            }
        }
        .help(tip)
        .accessibilityHidden(true)
    }

    private var background: Color {
        switch kind {
        case .done: look.greenSoft
        case .working: look.blueSoft
        case .waitingCheck, .waitingNumber: look.orangeSoft
        case .upcoming: look.segBG
        }
    }

    private var foreground: Color {
        switch kind {
        case .done: look.green
        case .working: look.blueDeep
        case .waitingCheck, .waitingNumber: look.orangeDeep
        case .upcoming: look.segText
        }
    }
}

/// The gleam on the current segment: sweeps across in about three-fifths of the cycle, then rests.
private struct SegmentGleam: View {
    let color: Color

    var body: some View {
        GeometryReader { geo in
            LinearGradient(colors: [color.opacity(0), color, color.opacity(0)],
                           startPoint: .leading, endPoint: .trailing)
                .frame(width: geo.size.width, height: geo.size.height)
                .keyframeAnimator(initialValue: CGFloat(-1), repeating: true) { content, phase in
                    content.offset(x: phase * geo.size.width)
                } keyframes: { _ in
                    KeyframeTrack {
                        LinearKeyframe(CGFloat(1), duration: 1.12, timingCurve: .easeInOut)
                        LinearKeyframe(CGFloat(1), duration: 0.68)
                    }
                }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/// A soft highlight sliding across a segment or an idle bar; Core Animation drives it, no timer.
private struct MovingHighlight: View {
    enum Curve { case linear, easeInOut }
    let color: Color
    let duration: Double
    let curve: Curve
    let reduceMotion: Bool
    @State private var moving = false

    var body: some View {
        GeometryReader { geo in
            LinearGradient(colors: [color.opacity(0), color, color.opacity(0)],
                           startPoint: .leading, endPoint: .trailing)
                .frame(width: geo.size.width, height: geo.size.height)
                .offset(x: moving ? geo.size.width : -geo.size.width)
                .animation(animation, value: moving)
        }
        .onAppear { if !reduceMotion { moving = true } }
        .onChange(of: reduceMotion) { _, reduced in moving = !reduced }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private var animation: Animation? {
        guard !reduceMotion else { return nil }
        switch curve {
        case .linear: return .linear(duration: duration).repeatForever(autoreverses: false)
        case .easeInOut: return .easeInOut(duration: duration).repeatForever(autoreverses: false)
        }
    }
}

private struct PlanBar: View {
    let fraction: Double
    let idle: Bool
    let look: PlanLook
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                RoundedRectangle(cornerRadius: 2).fill(look.barTrack)
                if idle {
                    if !reduceMotion {
                        MovingHighlight(color: look.blue.opacity(0.32), duration: 1.4, curve: .linear,
                                        reduceMotion: reduceMotion)
                    }
                } else {
                    RoundedRectangle(cornerRadius: 2).fill(look.blue)
                        .frame(width: max(0, geo.size.width * fraction), height: geo.size.height)
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 2))
        }
        .frame(height: 4)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.25), value: fraction)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.2), value: idle)
        .accessibilityHidden(true)
    }
}

// MARK: - Rows

private struct PlanWorkingRow: View {
    @EnvironmentObject var store: AppStore
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let task: WorkTask
    let index: Int
    let total: Int
    let part: TaskPlan.Part
    let look: PlanLook
    @ObservedObject var session: ClaudeSession

    private var checking: Bool { store.partJobs[task.id] != nil }
    private var active: Bool { session.isThinking || checking }

    var body: some View {
        HStack(alignment: .top, spacing: 9) {
            PlanBadge(kind: active ? .working : .waitingNumber, number: index + 1, look: look)
            VStack(alignment: .leading, spacing: 2) {
                PartTitle(title: part.title, part: part, bold: true, accessibilityLabel: titleLabel, look: look)
                if !part.files.isEmpty { PartFiles(files: part.files, look: look) }
                if active {
                    bars
                    PartCriteria(done: part.done, look: look)
                } else {
                    HStack(spacing: 8) {
                        Text("Part \(index + 1) of \(total) was interrupted.")
                            .ui(13).foregroundStyle(look.text)
                            .fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: 8)
                        Button("See what it did") { store.reviewPart(task.id) }
                    }
                    .padding(.top, 4)
                    PartCriteria(done: part.done, look: look)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.vertical, 6).padding(.horizontal, 2)
        .background {
            RoundedRectangle(cornerRadius: 8).fill(look.currentRowFill)
                .overlay(RoundedRectangle(cornerRadius: 8).stroke(look.currentRowStroke, lineWidth: 1))
                .padding(.horizontal, -6).padding(.vertical, -2)
        }
        .animation(reduceMotion ? nil : PlanMotion.fold, value: active)
        .help(TooltipText.short(part.done, fallback: part.title))
    }

    private var titleLabel: String {
        let status = active ? "working" : "interrupted"
        return "Part \(index + 1) of \(total), \(status): \(part.title)\(part.effort == .max ? ", thinks more" : "")"
    }

    private var bars: some View {
        let limitMinutes = max(1, store.partMinutes)
        let limitLines = max(1, store.partLines)
        let usedMinutes = Int(session.stretchSeconds / 60)
        let usedLines = session.stretchLines
        let idle = usedMinutes == 0 && usedLines == 0
        let timeFraction = min(1, max(0, (session.stretchSeconds / 60) / Double(limitMinutes)))
        let lineFraction = min(1, max(0, Double(usedLines) / Double(limitLines)))
        return VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .top, spacing: 12) {
                barItem(title: "Time", value: "\(usedMinutes) of \(limitMinutes) min",
                        fraction: timeFraction, idle: idle)
                barItem(title: "Lines", value: "\(usedLines) of \(limitLines) lines",
                        fraction: lineFraction, idle: idle)
            }
            .frame(maxWidth: 430, alignment: .leading)
            Text(idle ? "Nothing changed yet — the part counts from the first edit." : "Then it checks its own work.")
                .ui(11.5).foregroundStyle(look.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, 5)
        }
        .padding(.top, 8)
    }

    private func barItem(title: String, value: String, fraction: Double, idle: Bool) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                Text(title).ui(11.5).foregroundStyle(look.secondary)
                Spacer(minLength: 6)
                Text(value).ui(11.5).foregroundStyle(look.secondary).monospacedDigit().fixedSize()
            }
            PlanBar(fraction: fraction, idle: idle, look: look)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(title): \(value)")
    }
}

private struct PlanPartRow: View {
    let index: Int
    let total: Int
    let part: TaskPlan.Part
    let kind: RowKind
    let result: TaskPlan.Result?
    let failures: Int
    let checkCommand: String
    @Binding var showOutput: Bool
    let look: PlanLook

    private var isCurrent: Bool { kind == .doneWaiting }

    var body: some View {
        HStack(alignment: .top, spacing: 9) {
            PlanBadge(kind: badgeKind, number: index + 1, look: look)
            VStack(alignment: .leading, spacing: 2) {
                PartTitle(title: part.title, part: part, bold: isCurrent, accessibilityLabel: titleLabel, look: look)
                if !part.files.isEmpty { PartFiles(files: part.files, look: look) }
                content
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.vertical, 6).padding(.horizontal, 2)
        .background {
            if isCurrent {
                RoundedRectangle(cornerRadius: 8).fill(look.currentRowFill)
                    .overlay(RoundedRectangle(cornerRadius: 8).stroke(look.currentRowStroke, lineWidth: 1))
                    .padding(.horizontal, -6).padding(.vertical, -2)
            }
        }
        .help(TooltipText.short(part.done, fallback: part.title))
    }

    private var badgeKind: PlanBadge.Kind {
        switch kind {
        case .done: return .done
        case .doneWaiting: return .waitingCheck
        case .waitingStart: return .waitingNumber
        case .upcoming: return .upcomingNumber
        }
    }

    private var titleLabel: String {
        let status: String
        switch kind {
        case .done: status = "done"
        case .doneWaiting: status = "finished, waiting for you"
        case .waitingStart: status = "waits for you"
        case .upcoming: status = "next"
        }
        return "Part \(index + 1) of \(total), \(status): \(part.title)\(part.effort == .max ? ", thinks more" : "")"
    }

    @ViewBuilder private var content: some View {
        switch kind {
        case .done:
            summary
        case .waitingStart, .upcoming:
            PartCriteria(done: part.done, look: look)
        case .doneWaiting:
            summary
            if let r = result {
                HStack(spacing: 6) {
                    Text(r.files == 0 ? "No files changed" : "\(r.files) file\(r.files == 1 ? "" : "s") changed")
                        .ui(13).foregroundStyle(look.text)
                    DiffCount(added: r.added, removed: r.deleted)
                }
                .padding(.top, 3)
                .accessibilityElement(children: .combine)
                if let c = r.check {
                    PlanCheckSection(check: c, failures: failures, showOutput: $showOutput, look: look)
                        .padding(.top, 5)
                } else if r.files > 0 {
                    Text(checkCommand.isEmpty ? "Not checked: this project has no check command. Add one on the project's page."
                         : "The check did not run.")
                        .ui(12).foregroundStyle(look.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.top, 3)
                }
                if !r.outside.isEmpty {
                    Label("Not in the plan: " + r.outside.joined(separator: ", "), systemImage: "exclamationmark.triangle")
                        .ui(12).foregroundStyle(look.warning).lineLimit(2).help(r.outside.joined(separator: "\n"))
                        .padding(.top, 4)
                }
            }
        }
    }

    @ViewBuilder private var summary: some View {
        if let s = part.summary, !s.isEmpty {
            Text(s).ui(12.5).foregroundStyle(look.summaryText)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, 2)
        }
    }
}

private struct PartTitle: View {
    let title: String
    let part: TaskPlan.Part
    let bold: Bool
    let accessibilityLabel: String
    let look: PlanLook

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Text(title)
                .ui(13, bold ? .semibold : .regular)
                .foregroundStyle(look.text)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityLabel(accessibilityLabel)
            if part.effort == .max {
                Text("thinks more")
                    .ui(11, .medium)
                    .foregroundStyle(look.secondary)
                    .padding(.horizontal, 6).padding(.vertical, 1)
                    .background(RoundedRectangle(cornerRadius: 5).fill(look.effortBG))
                    .fixedSize()
                    .help("The agent expects this part to be hard")
                    .accessibilityHidden(true)
            }
        }
    }
}

private struct PartFiles: View {
    let files: [String]
    let look: PlanLook

    var body: some View {
        Text(files.joined(separator: ", "))
            .ui(11.5, mono: true)
            .foregroundStyle(look.secondary)
            .lineLimit(1).truncationMode(.tail)
            .help(files.joined(separator: "\n"))
            .accessibilityLabel(files.count == 1 ? "File: \(files[0])" : "Files: \(files.joined(separator: ", "))")
    }
}

private struct PartCriteria: View {
    let done: String
    let look: PlanLook

    var body: some View {
        if !done.isEmpty {
            HStack(alignment: .firstTextBaseline, spacing: 4) {
                Text("Finished when:").ui(11.5, .medium).foregroundStyle(look.secondary)
                Text(done).ui(11.5).foregroundStyle(look.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.top, 2)
            .accessibilityElement(children: .combine)
            .accessibilityLabel("Finished when: \(done)")
        }
    }
}

private struct PlanBadge: View {
    enum Kind { case done, waitingCheck, waitingNumber, working, upcomingNumber }
    let kind: Kind
    let number: Int
    let look: PlanLook

    var body: some View {
        ZStack {
            Circle().fill(background)
            switch kind {
            case .done, .waitingCheck:
                Image(systemName: "checkmark").ui(10, .semibold).foregroundStyle(foreground)
            case .waitingNumber, .upcomingNumber:
                Text("\(number)").ui(11, .semibold).foregroundStyle(foreground).monospacedDigit()
            case .working:
                ChatSpinner()
            }
        }
        .frame(width: 20, height: 20)
        .accessibilityHidden(true)
    }

    private var background: Color {
        switch kind {
        case .done: look.greenSoft
        case .waitingCheck, .waitingNumber: look.orangeSoft
        case .working: look.blueSoft
        case .upcomingNumber: look.badgeIdle
        }
    }

    private var foreground: Color {
        switch kind {
        case .done: look.green
        case .waitingCheck, .waitingNumber: look.orangeDeep
        case .working: look.blueDeep
        case .upcomingNumber: look.secondary
        }
    }
}

private struct PlanCheckSection: View {
    let check: TaskPlan.Check
    let failures: Int
    @Binding var showOutput: Bool
    let look: PlanLook
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var hovering = false

    private var title: String {
        check.ok ? "Check passed" : failures > 1 ? "Check failed \(failures) times" : "Check failed"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Button { showOutput.toggle() } label: {
                HStack(spacing: 6) {
                    Image(systemName: check.ok ? "checkmark.circle" : "xmark.circle")
                        .ui(13)
                        .foregroundStyle(check.ok ? look.greenIcon : look.failure)
                    Text(title).ui(13).foregroundStyle(look.text)
                    Text(check.command).ui(12, mono: true).foregroundStyle(look.secondary)
                        .lineLimit(1).truncationMode(.tail)
                    Chevron(open: showOutput, size: 9)
                        .foregroundStyle(look.secondary)
                        .animation(reduceMotion ? nil : PlanMotion.chevron, value: showOutput)
                }
                .padding(.horizontal, 5).padding(.vertical, 2)
                .background(RoundedRectangle(cornerRadius: 6).fill(hovering ? look.checkHover : Color.clear))
                .padding(.horizontal, -5)
                .contentShape(RoundedRectangle(cornerRadius: 6))
            }
            .buttonStyle(.plain)
            .onHover { hovering = $0 }
            .animation(reduceMotion ? nil : PlanMotion.hover, value: hovering)
            .help(showOutput ? "Hide the check output" : "Show the check output")
            .accessibilityLabel("\(title), \(check.command)")
            .accessibilityValue(showOutput ? "Output shown" : "Output hidden")
            if showOutput {
                ScrollView {
                    Text(check.output).ui(12, mono: true).textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .defaultScrollAnchor(.bottom)
                .frame(maxHeight: 140)
                .padding(8)
                .background(RoundedRectangle(cornerRadius: 8).fill(look.outputBG))
                .overlay(RoundedRectangle(cornerRadius: 8).stroke(look.outputStroke, lineWidth: 1))
                .padding(.top, 6)
            }
        }
    }
}

/// The check row under the header while the card is closed; shown only when the part was interrupted.
private struct PlanCompactInterrupted: View {
    @EnvironmentObject var store: AppStore
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let task: WorkTask
    let look: PlanLook
    @ObservedObject var session: ClaudeSession

    private var interrupted: Bool {
        task.plan?.state == .working && store.partJobs[task.id] == nil && !session.isThinking
    }

    var body: some View {
        Group {
            if interrupted {
                HStack(spacing: 8) {
                    let plan = task.plan
                    Text("Part \((plan?.current ?? 0) + 1) of \(plan?.parts.count ?? 0) was interrupted.")
                        .ui(13).foregroundStyle(look.text).lineLimit(1)
                    Spacer(minLength: 8)
                    Button("See what it did") { store.reviewPart(task.id) }
                }
                .padding(.top, 5)
                .transition(.opacity)
            }
        }
        .animation(reduceMotion ? nil : PlanMotion.fold, value: interrupted)
    }
}

private struct PlanStartButton: View {
    @ObservedObject var session: ClaudeSession
    let title: String
    let action: () -> Void

    var body: some View {
        Button(title, action: action)
            .buttonStyle(.borderedProminent)
            .disabled(session.isThinking)
    }
}

private struct PlanDiffText: View {
    @Environment(\.colorScheme) private var colorScheme
    let added: Int
    let removed: Int
    let size: CGFloat

    var body: some View {
        let dark = colorScheme == .dark
        HStack(spacing: 4) {
            if added > 0 { Text("+\(added)").foregroundStyle(dark ? Color(hex: 0x63C98F) : .green) }
            if removed > 0 { Text("−\(removed)").foregroundStyle(dark ? Color(hex: 0xFF7E74) : .red) }
        }
        .ui(size, mono: true)
    }
}
