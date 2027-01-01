import PrismMetalCore
import SwiftUI

struct StudioView: View {
    @Bindable var model: StudioModel
    @State private var document: PNGDocument?
    @State private var isExporting = false
    #if os(iOS)
    @Environment(\.horizontalSizeClass) private var widthClass
    #endif

    private var isCompact: Bool {
        #if os(iOS)
        return widthClass == .compact
        #else
        return false
        #endif
    }

    var body: some View {
        let layout = isCompact ? AnyLayout(VStackLayout(spacing: 0)) : AnyLayout(HStackLayout(spacing: 0))
        layout {
            viewport
            Divider()
            controls
                .frame(maxWidth: isCompact ? .infinity : 300, maxHeight: isCompact ? 380 : .infinity)
        }
        .background(Color(white: 0.07))
        .fileExporter(isPresented: $isExporting, document: document, contentType: .png,
                      defaultFilename: "prism-\(model.preset.rawValue)") { result in
            if case .failure(let error) = result { model.errorMessage = error.localizedDescription }
        }
    }

    private var viewport: some View {
        ViewportView(model: model)
            .background(.black)
            .overlay(alignment: .topLeading) { badge.padding(12) }
            .overlay(alignment: .topTrailing) {
                Button("Reset Camera", systemImage: "arrow.counterclockwise") { model.resetCamera() }
                    .labelStyle(.iconOnly)
                    .buttonStyle(.bordered)
                    .buttonBorderShape(.circle)
                    .padding(12)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var badge: some View {
        HStack(spacing: 6) {
            Circle()
                .fill(model.sampleCount >= StudioModel.sampleLimit ? .green : .orange)
                .frame(width: 7, height: 7)
            Text(verbatim: "\(model.sampleCount) SPP")
                .font(.callout.weight(.semibold))
                .monospacedDigit()
        }
        .padding(.horizontal, 11)
        .padding(.vertical, 6)
        .background(.ultraThinMaterial, in: Capsule())
        .accessibilityElement(children: .ignore)
        .accessibilityIdentifier("sample-count")
        .accessibilityLabel("Samples per pixel")
        .accessibilityValue("\(model.sampleCount)")
    }

    private var controls: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                if let message = model.errorMessage {
                    Label(message, systemImage: "exclamationmark.triangle.fill")
                        .font(.callout)
                        .foregroundStyle(.orange)
                }
                scenes
                slider("Max Bounces", value: $model.maxBounces, in: 1...8, step: 1, text: "\(Int(model.maxBounces))")
                slider("Aperture", value: $model.camera.apertureRadius, in: 0...0.3, text: decimal(model.camera.apertureRadius, 3))
                slider("Focus Distance", value: $model.camera.focusDistance, in: 0.5...20, text: decimal(model.camera.focusDistance, 2))
                slider("Exposure", value: $model.exposure, in: -4...4,
                       text: "\(model.exposure > 0 ? "+" : "")\(decimal(model.exposure, 1)) EV")
                slider("Glass IOR", value: $model.glassIOR, in: 1...2.4, text: decimal(model.glassIOR, 2))
                Toggle("Firefly Denoise", isOn: $model.denoise)
                Button("Export PNG", systemImage: "square.and.arrow.up") {
                    document = model.exportPNG()
                    isExporting = document != nil
                }
                .buttonStyle(.borderedProminent)
                .disabled(model.sampleCount == 0)
                Text(model.deviceName)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .padding(20)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private var scenes: some View {
        LazyVGrid(columns: [GridItem(.flexible(), spacing: 8), GridItem(.flexible())], spacing: 8) {
            ForEach(ScenePreset.allCases) { preset in
                let isSelected = preset == model.preset
                Button { model.preset = preset } label: {
                    Text(preset.title)
                        .font(.footnote.weight(.medium))
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                        .frame(maxWidth: .infinity, minHeight: 36)
                        .background(isSelected ? AnyShapeStyle(.tint.opacity(0.28)) : AnyShapeStyle(.white.opacity(0.07)),
                                    in: RoundedRectangle(cornerRadius: 9))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(isSelected ? .isSelected : [])
            }
        }
    }

    private func decimal(_ value: Float, _ digits: Int) -> String { String(format: "%.\(digits)f", value) }

    private func slider<Value: BinaryFloatingPoint>(_ title: String, value: Binding<Value>, in range: ClosedRange<Value>,
                                                    step: Value.Stride? = nil, text: String) -> some View
        where Value.Stride: BinaryFloatingPoint {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(title)
                Spacer()
                Text(text).foregroundStyle(.secondary).monospacedDigit()
            }
            .font(.callout)
            Group {
                if let step {
                    Slider(value: value, in: range, step: step) { Text(title) }
                } else {
                    Slider(value: value, in: range) { Text(title) }
                }
            }
            .labelsHidden()
        }
    }
}
