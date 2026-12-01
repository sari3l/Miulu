import SwiftUI
#if os(macOS)
import AVKit

struct AirPlayRoutePicker: NSViewRepresentable {
    let player: AVPlayer
    let normalColor: NSColor?
    let activeColor: NSColor?

    init(
        player: AVPlayer,
        normalColor: NSColor? = .labelColor,
        activeColor: NSColor? = .systemPink
    ) {
        self.player = player
        self.normalColor = normalColor
        self.activeColor = activeColor
    }

    func makeNSView(context: Context) -> AVRoutePickerView {
        let routePicker = AVRoutePickerView()
        configure(routePicker)
        return routePicker
    }

    func updateNSView(_ routePicker: AVRoutePickerView, context: Context) {
        configure(routePicker)
    }

    private func configure(_ routePicker: AVRoutePickerView) {
        if routePicker.player !== player {
            routePicker.player = player
        }
        if routePicker.isRoutePickerButtonBordered {
            routePicker.isRoutePickerButtonBordered = false
        }
        if let normalColor {
            set(normalColor, for: .normal, on: routePicker)
            set(normalColor, for: .normalHighlighted, on: routePicker)
        }
        if let activeColor {
            set(activeColor, for: .active, on: routePicker)
            set(activeColor, for: .activeHighlighted, on: routePicker)
        }
    }

    private func set(
        _ color: NSColor,
        for state: AVRoutePickerView.ButtonState,
        on routePicker: AVRoutePickerView
    ) {
        if routePicker.routePickerButtonColor(for: state) != color {
            routePicker.setRoutePickerButtonColor(color, for: state)
        }
    }
}

#elseif os(iOS)
import AVKit

struct AirPlayRoutePicker: UIViewRepresentable {
    var onPresentationChange: (Bool) -> Void = { _ in }

    func makeCoordinator() -> Coordinator {
        Coordinator(onPresentationChange: onPresentationChange)
    }

    func makeUIView(context: Context) -> AVRoutePickerView {
        let picker = AVRoutePickerView()
        picker.prioritizesVideoDevices = false
        picker.tintColor = .white
        picker.activeTintColor = .systemCyan
        picker.delegate = context.coordinator
        return picker
    }

    func updateUIView(_ picker: AVRoutePickerView, context: Context) {
        context.coordinator.onPresentationChange = onPresentationChange
    }

    final class Coordinator: NSObject, AVRoutePickerViewDelegate {
        var onPresentationChange: (Bool) -> Void

        init(onPresentationChange: @escaping (Bool) -> Void) {
            self.onPresentationChange = onPresentationChange
        }

        func routePickerViewWillBeginPresentingRoutes(_ routePickerView: AVRoutePickerView) {
            onPresentationChange(true)
        }

        func routePickerViewDidEndPresentingRoutes(_ routePickerView: AVRoutePickerView) {
            onPresentationChange(false)
        }
    }
}
#endif
