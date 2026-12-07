import SwiftUI
import UIKit

struct DrumPad: View {
    var rowHeight: CGFloat? = nil
    let number: Int, title: String
    let filled: Bool, muted: Bool, selected: Bool
    let down: () -> Void, up: () -> Void
    @State private var held = false
    var body: some View {
        if let rowHeight {
            surface.frame(maxWidth:.infinity).frame(height:rowHeight).clipped()
        } else {
            surface.aspectRatio(1.15,contentMode:.fit)
        }
    }
    private var surface: some View {
        let compact = (rowHeight ?? 100) < 65
        let tint = Paint.banks[number/16]
        return ZStack(alignment: .topLeading) {
            RoundedRectangle(cornerRadius: 10)
                .fill(LinearGradient(colors: held ? [tint,tint.opacity(0.72)] :
                        [filled ? Color(white: 0.235) : Paint.panel, filled ? Paint.raised : Paint.panel], startPoint: .topLeading,endPoint: .bottomTrailing))
                .overlay(RoundedRectangle(cornerRadius: 10).stroke(selected ? tint : Paint.line, lineWidth: selected ? 2 : 1))
            VStack(alignment: .leading, spacing: 2) {
                HStack {
                    Text(String(format:"%02d", number%16+1)).font(.system(.caption, design:.monospaced, weight:.semibold))
                    Spacer()
                    Capsule().fill(filled ? tint : Paint.line).frame(width: 14,height: 3)
                }
                Spacer(minLength: 2)
                Text(muted ? "Muted" : title).font(.system(.caption,design:.rounded,weight:.semibold)).lineLimit(compact ? 1 : 2).minimumScaleFactor(0.72)
            }.foregroundStyle(held ? Paint.ground : (filled ? Color.white : .secondary)).padding(compact ? 4 : 8)
            PadTouch(label: padName(number) + ", " + title, press: { held = true; down() }, release: { held = false; up() })
        }
    }
}

private final class TriggerControl: UIControl {
    var press: () -> Void = {}, lift: () -> Void = {}
    private var engaged = false
    override func didMoveToWindow() {
        super.didMoveToWindow()
        var ancestor = superview
        while let view = ancestor {
            if let scroll = view as? UIScrollView { scroll.delaysContentTouches = false; break }
            ancestor = view.superview
        }
    }
    override func beginTracking(_ touch: UITouch, with event: UIEvent?) -> Bool {
        engaged = true; press(); return true
    }
    override func endTracking(_ touch: UITouch?, with event: UIEvent?) { finish() }
    override func cancelTracking(with event: UIEvent?) { finish() }
    private func finish() { if engaged { engaged = false; lift() } }
    override func accessibilityActivate() -> Bool {
        press()
        DispatchQueue.main.asyncAfter(deadline: .now()+0.15) { [weak self] in self?.lift() }
        return true
    }
}
private struct PadTouch: UIViewRepresentable {
    let label: String, press: () -> Void, release: () -> Void
    func makeUIView(context: Context) -> TriggerControl {
        let view = TriggerControl(); view.isAccessibilityElement = true; view.accessibilityTraits = .button; view.isExclusiveTouch = false
        return view
    }
    func updateUIView(_ view: TriggerControl, context: Context) {
        view.accessibilityLabel = label; view.press = press; view.lift = release
    }
}
