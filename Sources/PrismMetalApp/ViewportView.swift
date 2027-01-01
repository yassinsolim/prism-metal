import MetalKit
import PrismMetalCore
import SwiftUI

/// The path-traced picture with its camera gestures: drag to orbit, pinch or scroll to zoom.
struct ViewportView: View {
    @Bindable var model: StudioModel
    @State private var dragged = CGSize.zero
    @State private var magnified: CGFloat = 1

    var body: some View {
        MetalView(model: model)
            .gesture(orbit.simultaneously(with: zoom))
            .accessibilityElement()
            .accessibilityIdentifier("viewport")
            .accessibilityLabel("\(model.preset.title) viewport")
            .accessibilityValue("Azimuth \(degrees(model.camera.azimuth)), elevation \(degrees(model.camera.elevation))")
    }

    private func degrees(_ angle: Float) -> String { "\(Int((angle * 180 / .pi).rounded())) degrees" }

    private var orbit: some Gesture {
        DragGesture(minimumDistance: 1)
            .onChanged { value in
                model.isInteracting = true
                model.orbit(x: Float(value.translation.width - dragged.width), y: Float(value.translation.height - dragged.height))
                dragged = value.translation
            }
            .onEnded { _ in
                dragged = .zero
                model.isInteracting = false
            }
    }

    private var zoom: some Gesture {
        MagnifyGesture()
            .onChanged { value in
                model.isInteracting = true
                model.zoom(by: Float(value.magnification / magnified))
                magnified = value.magnification
            }
            .onEnded { _ in
                magnified = 1
                model.isInteracting = false
            }
    }
}

@MainActor
private func configure(_ view: MTKView, renderer: ViewportRenderer) {
    view.delegate = renderer
    view.colorPixelFormat = .bgra8Unorm
    view.framebufferOnly = false  // A compute kernel writes the drawable.
    view.autoResizeDrawable = false
    view.clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 1)
    Task { await renderer.start(view) }
}

#if os(macOS)
private final class ScrollableMetalView: MTKView {
    var onScroll: ((CGFloat) -> Void)?

    override func scrollWheel(with event: NSEvent) {
        // Mouse wheels report lines, trackpads points.
        onScroll?(event.hasPreciseScrollingDeltas ? event.scrollingDeltaY : event.scrollingDeltaY * 10)
    }
}

private struct MetalView: NSViewRepresentable {
    let model: StudioModel

    func makeCoordinator() -> ViewportRenderer { ViewportRenderer(model: model) }

    func makeNSView(context: Context) -> MTKView {
        let view = ScrollableMetalView()
        view.colorspace = CGColorSpace(name: CGColorSpace.sRGB)
        view.onScroll = { [model] delta in model.zoom(by: Float(exp(delta * 0.005))) }
        configure(view, renderer: context.coordinator)
        return view
    }

    func updateNSView(_ view: MTKView, context: Context) {}
}
#else
private struct MetalView: UIViewRepresentable {
    let model: StudioModel

    func makeCoordinator() -> ViewportRenderer { ViewportRenderer(model: model) }

    func makeUIView(context: Context) -> MTKView {
        let view = MTKView()
        configure(view, renderer: context.coordinator)
        return view
    }

    func updateUIView(_ view: MTKView, context: Context) {}
}
#endif
