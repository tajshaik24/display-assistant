import AppKit
import QuartzCore
import SwiftUI

/// Glass drawn from what's behind the window, tuned to look like Control Center's modules.
///
/// The app's module sits over its own tile, which Control Center draws as glass with a placeholder on
/// it. Liquid Glass on top would darken it twice, so this samples the screen behind directly, the way
/// system vibrancy does, then blurs, saturates and brightens it: enough blur hides the placeholder, and
/// the colour settings bring it to Apple's look. Uses Core Animation's backdrop layer and filters, which
/// aren't public; if they're missing, it falls back to Liquid Glass.
struct TunedBackdrop: NSViewRepresentable {
    struct Tuning: Equatable {
        var blurRadius: Double = 30
        var saturation: Double = 1.5
        /// Multiplies each colour channel, then adds `brightness`.
        var gain: Double = 0.95
        var brightness: Double = 0.05
    }

    var tuning = Tuning()
    var cornerRadius: CGFloat

    static var isAvailable: Bool { NSClassFromString("CABackdropLayer") != nil && NSClassFromString("CAFilter") != nil }

    func makeNSView(context: Context) -> BackdropView {
        BackdropView()
    }

    func updateNSView(_ view: BackdropView, context: Context) {
        view.apply(tuning, cornerRadius: cornerRadius)
    }

    final class BackdropView: NSView {
        private let backdrop: CALayer? = (NSClassFromString("CABackdropLayer") as? CALayer.Type)?.init()

        override init(frame: NSRect) {
            super.init(frame: frame)
            wantsLayer = true
            guard let backdrop, let layer else { return }
            backdrop.setValue(true, forKey: "windowServerAware")
            backdrop.frame = bounds
            backdrop.autoresizingMask = [.layerWidthSizable, .layerHeightSizable]
            backdrop.masksToBounds = true
            backdrop.cornerCurve = .continuous
            layer.addSublayer(backdrop)
        }

        required init?(coder: NSCoder) { nil }

        func apply(_ tuning: Tuning, cornerRadius: CGFloat) {
            guard let backdrop else { return }
            backdrop.cornerRadius = cornerRadius
            let gain = Float(tuning.gain), offset = Float(tuning.brightness)
            backdrop.filters = [
                Self.filter("gaussianBlur", ["inputRadius": tuning.blurRadius, "inputNormalizeEdges": true]),
                Self.filter("colorSaturate", ["inputAmount": tuning.saturation]),
                Self.filter("colorMatrix", ["inputColorMatrix": Self.matrix([
                    gain, 0, 0, 0, offset,
                    0, gain, 0, 0, offset,
                    0, 0, gain, 0, offset,
                    0, 0, 0, 1, 0,
                ])]),
            ].compactMap { $0 }
        }

        /// A Core Animation filter by name, with its inputs set.
        private static func filter(_ type: String, _ inputs: [String: Any]) -> NSObject? {
            guard let filterClass = NSClassFromString("CAFilter") as? NSObject.Type else { return nil }
            let selector = NSSelectorFromString("filterWithType:")
            guard filterClass.responds(to: selector),
                  let filter = filterClass.perform(selector, with: type)?.takeUnretainedValue() as? NSObject else { return nil }
            for (key, value) in inputs { filter.setValue(value, forKey: key) }
            return filter
        }

        /// A 4 × 5 colour matrix, packed as Core Animation's `CAColorMatrix`.
        private static func matrix(_ values: [Float]) -> NSValue {
            var floats = values
            return floats.withUnsafeMutableBytes { bytes in
                NSValue(bytes: bytes.baseAddress!, objCType: "{CAColorMatrix=ffffffffffffffffffff}")
            }
        }
    }
}

/// Control Center's glass for a module: the tuned backdrop, with the light rim Apple's modules have.
struct ModuleGlass: ViewModifier {
    var cornerRadius: CGFloat
    var tuning = TunedBackdrop.Tuning()
    /// The rim's opacity at the top and bottom; it fades to a third of that at the sides' middle.
    var rim: Double = 0.35

    func body(content: Content) -> some View {
        if TunedBackdrop.isAvailable {
            content
                .background(TunedBackdrop(tuning: tuning, cornerRadius: cornerRadius))
                .overlay(
                    RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                        .strokeBorder(
                            LinearGradient(colors: [.white.opacity(rim), .white.opacity(rim / 3), .white.opacity(rim)],
                                           startPoint: .top, endPoint: .bottom),
                            lineWidth: 1
                        )
                        .allowsHitTesting(false)
                )
        } else {
            content.glassEffect(.regular, in: .rect(cornerRadius: cornerRadius))
        }
    }
}
