import SwiftUI

/// DeepSeek's current rate: "Off-peak · ½ price until 17:00" (local time), refreshed every minute.
struct RateBadge: View {
    var body: some View {
        TimelineView(.periodic(from: .now, by: 60)) { ctx in
            let peak = Pricing.multiplier(at: ctx.date) == 1
            let until = Pricing.nextChange(after: ctx.date)
            HStack(spacing: 4) {
                Circle().fill(peak ? Color.orange : Color.green).frame(width: 7, height: 7)
                Text(peak ? "Peak" : "Off-peak ½")
            }
            .font(.caption)
            .padding(.horizontal, 8).padding(.vertical, 3)
            .background(Capsule().fill(.quaternary.opacity(0.5)))
            .help((until.map { (peak ? "Full price until " : "Half price until ") + Self.time($0, from: ctx.date) + ". " } ?? "")
                  + (peak
                  ? "DeepSeek peak hours: full price. Peak is Mon–Fri 01–04 and 06–10 UTC (09–12, 14–18 Beijing). Big tasks are half price outside these hours."
                  : "DeepSeek off-peak: half price. Peak is Mon–Fri 01–04 and 06–10 UTC (09–12, 14–18 Beijing). Chinese public holidays are off-peak all day (not detected here)."))
        }
    }

    /// "17:00" today, else "Mon 09:00" (your Mac's time zone).
    static func time(_ d: Date, from now: Date) -> String {
        let f = DateFormatter()
        f.dateFormat = Calendar.current.isDate(d, inSameDayAs: now) ? "HH:mm" : "EEE HH:mm"
        return f.string(from: d)
    }
}
