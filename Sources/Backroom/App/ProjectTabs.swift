import SwiftUI

/// The row of project tabs across the top of the window: one click turns the whole window to a
/// project. General and every project are listed in `AppStore.allProjects` order. Drawn to match
/// `docs/design/project-switcher.html` (Option D).
struct ProjectTabsBar<Menu: View>: View {
    @EnvironmentObject var store: AppStore
    @Environment(\.colorScheme) private var colorScheme
    @ViewBuilder let menu: (Project) -> Menu
    let onAdd: () -> Void
    @State private var hovering: UUID?
    @State private var addHovering = false

    private var theme: AppTheme { .of(colorScheme) }
    private var look: SidebarLook { SidebarLook(theme: theme) }
    private var tabs: TabsLook { TabsLook(theme: theme) }

    var body: some View {
        HStack(spacing: 6) {
            ScrollViewReader { proxy in
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 3) {
                        ForEach(store.allProjects) { p in
                            tab(p).id(p.id)
                        }
                    }
                    .padding(.horizontal, 1)
                    .padding(.vertical, 2)
                }
                .scrollIndicators(.hidden)
                .frame(maxWidth: .infinity, alignment: .leading)
                .onAppear { proxy.scrollTo(store.page, anchor: .center) }
                .onChange(of: store.page) { _, id in
                    withAnimation(Motion.quick) { proxy.scrollTo(id, anchor: .center) }
                }
            }
            addButton
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 3)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(tabs.bar)
        .overlay(alignment: .bottom) {
            Rectangle().fill(tabs.line).frame(height: 1)
        }
    }

    private func tab(_ p: Project) -> some View {
        let active = store.page == p.id
        let hover = hovering == p.id
        let waiting = needsYou(p)
        return Button { store.openProject(p.id) } label: {
            HStack(spacing: 7) {
                ProjectBadge(project: p, size: 18, look: look, theme: theme)
                Text(p.name)
                    .ui(12.5, active ? .semibold : .medium)
                    .foregroundStyle(active ? theme.text : tabs.text)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .frame(maxWidth: 150, alignment: .leading)
                if waiting {
                    Circle().fill(.orange).frame(width: 7, height: 7)
                        .accessibilityHidden(true)
                }
            }
            .padding(.horizontal, 12)
            .frame(height: 30)
            .background {
                let shape = RoundedRectangle(cornerRadius: 8)
                if active {
                    shape.fill(tabs.pill)
                        .shadow(color: tabs.pillShadow, radius: 1.5, x: 0, y: 1)
                } else if hover {
                    shape.fill(tabs.hover)
                }
            }
            .overlay(alignment: .bottom) {
                if active {
                    Capsule().fill(tabs.blue).frame(height: 2)
                        .padding(.horizontal, 10)
                }
            }
            .contentShape(RoundedRectangle(cornerRadius: 8))
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 ? p.id : nil }
        .help(tooltip(p))
        .accessibilityLabel("Project: " + p.name)
        .accessibilityAddTraits(active ? [.isSelected] : [])
        .contextMenu { menu(p) }
    }

    private var addButton: some View {
        Button(action: onAdd) {
            Image(systemName: "plus").ui(12, .semibold)
                .foregroundStyle(addHovering ? tabs.text : theme.secondary)
                .frame(width: 26, height: 26)
                .background(RoundedRectangle(cornerRadius: 7).fill(addHovering ? tabs.hover : .clear))
                .contentShape(RoundedRectangle(cornerRadius: 7))
        }
        .buttonStyle(.plain)
        .onHover { addHovering = $0 }
        .help("Add a project folder…")
        .accessibilityLabel("Add a project folder")
    }

    /// Something in the project waits for the owner: unread news, or anything but plain work.
    private func needsYou(_ p: Project) -> Bool {
        guard let s = store.projectState(p.id) else { return false }
        return s.unread || ![.working, .settingUp].contains(s.state)
    }

    /// The project name, where it lives (shortened), and its quick-switch key when it has one.
    private func tooltip(_ p: Project) -> String {
        let place = p.id == AppStore.general.id
            ? "Conversations without a project"
            : p.path.replacingOccurrences(of: Paths.home, with: "~")
        let line = TooltipText.short(place, fallback: p.name)
        if let i = store.allProjects.firstIndex(where: { $0.id == p.id }), i < 9 {
            return "\(p.name)\n\(line) · ⌘\(i + 1)"
        }
        return "\(p.name)\n\(line)"
    }
}

/// Colours of the tab bar; the light ones are the ones in the HTML mockup.
private struct TabsLook {
    let theme: AppTheme
    var bar: Color { theme.dark ? Color(hex: 0x0F1830) : Color(hex: 0xECECEA) }
    var line: Color { theme.dark ? .white.opacity(0.08) : .black.opacity(0.07) }
    var hover: Color { theme.dark ? .white.opacity(0.06) : .black.opacity(0.05) }
    var pill: Color { theme.dark ? .white.opacity(0.12) : .white }
    var pillShadow: Color { theme.dark ? .black.opacity(0.35) : .black.opacity(0.12) }
    var text: Color { theme.dark ? Color(hex: 0xB8C3DE) : Color(hex: 0x4A4A4F) }
    var blue: Color { theme.dark ? Color(hex: 0x5A9BFF) : Color(hex: 0x2F7DF6) }
}
