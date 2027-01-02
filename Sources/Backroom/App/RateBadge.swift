import SwiftUI

/// Whether DeepSeek is at full or half price now, and until when, as quiet text.
struct RateBadge: View {
    var body: some View {
        TimelineView(.periodic(from: .now, by: 60)) { ctx in
            let peak = Pricing.multiplier(at: ctx.date) == 1
            let until = Pricing.nextChange(after: ctx.date).map { " until " + Self.time($0, from: ctx.date) } ?? ""
            HStack(spacing: 5) {
                Circle().fill(peak ? Color.orange : Color.green).frame(width: 6, height: 6)
                Text((peak ? "Full price" : "Half price") + until).monospacedDigit()
            }
            .ui(12).foregroundStyle(.secondary)
            .help("DeepSeek costs half outside Mon–Fri 01–04 and 06–10 UTC (09–12, 14–18 Beijing). Chinese public holidays are half price all day, which is not detected here.")
        }
    }

    /// "17:00" today, else "Mon 09:00" (your Mac's time zone).
    static func time(_ d: Date, from now: Date) -> String {
        let f = DateFormatter()
        f.dateFormat = Calendar.current.isDate(d, inSameDayAs: now) ? "HH:mm" : "EEE HH:mm"
        return f.string(from: d)
    }
}
