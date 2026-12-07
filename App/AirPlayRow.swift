import AppKit
import AVKit
import SwiftUI

/// AirPlay, under the outputs: Apple TVs and AirPlay speakers aren't outputs until they're chosen, and
/// only Apple's own picker can list them, so the row opens it (as Native Sound Mixer does). Drawn as the
/// other output rows are.
struct AirPlayRow: View {
    @StateObject private var picker = RoutePicker()
    @State private var isHovering = false

    var body: some View {
        Button { picker.open() } label: {
            HStack(spacing: 10) {
                Image(systemName: "airplay.audio")
                    .font(.system(size: 13, weight: .medium))
                    .frame(width: 26, height: 26)
                    .background(.primary.opacity(0.15), in: .circle)
                    // Apple's picker shows its list from here.
                    .background(RoutePickerView(picker: picker))
                Text("AirPlay").font(.system(size: 13))
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .frame(maxWidth: .infinity, minHeight: 24, alignment: .leading)
            .background(isHovering ? AnyShapeStyle(.primary.opacity(0.08)) : AnyShapeStyle(.clear), in: .rect(cornerRadius: 7))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .background(PointerTracker { isHovering = $0 })
        .accessibilityLabel("AirPlay")
    }
}

/// Apple's AirPlay picker, kept out of sight under the row's icon; the row presses its button.
@MainActor
final class RoutePicker: ObservableObject {
    fileprivate weak var view: AVRoutePickerView?

    func open() {
        guard let view, let button = Self.button(in: view) else { return }
        button.performClick(nil)
    }

    private static func button(in view: NSView) -> NSButton? {
        for subview in view.subviews {
            if let button = subview as? NSButton { return button }
            if let button = button(in: subview) { return button }
        }
        return nil
    }
}

private struct RoutePickerView: NSViewRepresentable {
    let picker: RoutePicker

    func makeNSView(context: Context) -> AVRoutePickerView {
        let view = AVRoutePickerView()
        view.isRoutePickerButtonBordered = false
        // Drawn by the row instead; the picker only supplies the list.
        view.alphaValue = 0.01
        picker.view = view
        return view
    }

    func updateNSView(_ view: AVRoutePickerView, context: Context) {
        picker.view = view
    }
}
