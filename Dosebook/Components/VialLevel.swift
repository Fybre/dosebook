import SwiftUI
import DosebookCore

/// A small vial filled to what is left in it. With no vial it is a dashed outline; `dose`
/// lightens the top of the liquid by the share this dose would take.
struct VialLevel: View {
    var vial: Vial?
    var tone: Color
    var doseMcg: Double = 0
    var width: CGFloat = 20

    private var fraction: Double { vial.map { min(1, max(0, vialFractionRemaining($0))) } ?? 0 }
    private var low: Bool { vial != nil && fraction <= 0.2 }

    var body: some View {
        let unit = width / 20
        let body = RoundedRectangle(cornerRadius: 4 * unit)
        // Liquid sits inside the glass, between 2 units in from each side.
        let full = 23 * unit
        let level = fraction > 0 ? max(2 * unit, full * fraction) : 0
        let capacity = vial.map(vialCapacityMcg) ?? 0
        let band = capacity > 0 ? min(level, full * doseMcg / capacity) : 0
        VStack(spacing: 2 * unit) {
            RoundedRectangle(cornerRadius: 1.5 * unit).fill(tone)
                .frame(width: 10 * unit, height: 5 * unit)
                .opacity(vial == nil ? 0 : 1)
            ZStack(alignment: .bottom) {
                if level > 0 {
                    VStack(spacing: 0) {
                        if band > 0 { tone.opacity(0.4).frame(height: band) }
                        tone.frame(height: level - band)
                    }
                    .frame(width: 16 * unit)
                    .clipShape(RoundedRectangle(cornerRadius: 2 * unit))
                    .padding(.bottom, 2 * unit)
                }
                body.strokeBorder(Color.secondary.opacity(0.45),
                                  style: StrokeStyle(lineWidth: 1.5, dash: vial == nil ? [3, 3] : []))
            }
            .frame(width: 18 * unit, height: 27 * unit)
        }
        .frame(width: width, height: 36 * unit)
        // Low is a symbol, not a colour: the colour says which compound this is.
        .overlay(alignment: .bottomTrailing) {
            if low {
                Image(systemName: "exclamationmark.triangle.fill").font(.system(size: max(9, 8 * unit)))
                    .foregroundStyle(Tone.rose.color).offset(x: 3 * unit)
            }
        }
        .accessibilityElement()
        .accessibilityLabel(vial == nil ? t("log_no_vial_in_stock") : t("ios_vial_percent", ["pct": .string(jsToFixed(fraction * 100, 0))])
                            + (low ? ", " + t("ios_vial_nearly_empty") : ""))
    }
}
