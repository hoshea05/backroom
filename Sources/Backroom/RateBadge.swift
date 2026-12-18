import SwiftUI

/// DeepSeek's current rate: "Peak" / "Off-peak ½" (local time), refreshed every minute.
/// Clicking it shows the price period and how long it lasts.
struct RateBadge: View {
    @State private var open = false

    var body: some View {
        TimelineView(.periodic(from: .now, by: 60)) { ctx in
            let peak = Pricing.multiplier(at: ctx.date) == 1
            let until = Pricing.nextChange(after: ctx.date)
            let untilText = until.map { (peak ? "Full price until " : "Half price until ") + Self.time($0, from: ctx.date) }
            let note = peak
                ? "DeepSeek peak hours: full price. Peak is Mon–Fri 01–04 and 06–10 UTC (09–12, 14–18 Beijing). Big tasks are half price outside these hours."
                : "DeepSeek off-peak: half price. Peak is Mon–Fri 01–04 and 06–10 UTC (09–12, 14–18 Beijing). Chinese public holidays are off-peak all day (not detected here)."
            Button { open.toggle() } label: {
                HStack(spacing: 4) {
                    Circle().fill(peak ? Color.orange : Color.green).frame(width: 7, height: 7)
                    Text(peak ? "Peak" : "Off-peak ½")
                }
                .ui(12)
                .padding(.horizontal, 8).padding(.vertical, 3)
                .background(Capsule().fill(.quaternary.opacity(0.5)))
                .contentShape(Capsule())
            }
            .buttonStyle(.plain)
            .help((untilText.map { $0 + ". " } ?? "") + note)
            .popover(isPresented: $open, arrowEdge: .bottom) {
                VStack(alignment: .leading, spacing: 5) {
                    HStack(spacing: 6) {
                        Circle().fill(peak ? Color.orange : Color.green).frame(width: 7, height: 7)
                        Text(peak ? "Peak — full price" : "Off-peak — half price")
                            .ui(13, .semibold)
                    }
                    if let untilText {
                        Text(untilText).ui(13, .semibold).foregroundStyle(Color.accentColor)
                    }
                    Text(note)
                        .ui(12)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(12)
                .frame(width: 300, alignment: .leading)
            }
        }
    }

    /// "17:00" today, else "Mon 09:00" (your Mac's time zone).
    static func time(_ d: Date, from now: Date) -> String {
        let f = DateFormatter()
        f.dateFormat = Calendar.current.isDate(d, inSameDayAs: now) ? "HH:mm" : "EEE HH:mm"
        return f.string(from: d)
    }
}
