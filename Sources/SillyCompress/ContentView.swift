import SwiftUI
import AppKit
import UniformTypeIdentifiers

struct ContentView: View {
    @StateObject private var vm = CompressViewModel()
    @State private var isTargeted = false
    @State private var showImporter = false

    var body: some View {
        ScrollView {
            GlassEffectContainer(spacing: 14) {
                VStack(spacing: 14) {
                    header

                    if let source = vm.source {
                        fileCard(source)
                        sizeControl
                        modeControl
                        actionRow

                        if vm.isWorking {
                            progressPanel
                        }

                        if let result = vm.result {
                            resultCard(result)
                        }
                    } else {
                        dropZone
                    }
                }
            }
            .padding(22)
        }
        .background(.clear)
        .frame(minWidth: 560, idealWidth: 620, minHeight: 450, idealHeight: 520)
        .fileImporter(
            isPresented: $showImporter,
            allowedContentTypes: [.movie],
            allowsMultipleSelection: false
        ) { result in
            if case .success(let urls) = result, let url = urls.first {
                vm.load(url)
            }
        }
        .alert("Something went wrong", isPresented: $vm.showError) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(vm.errorMessage)
        }
    }

    // MARK: Animated bindings

    // MARK: Header

    private var header: some View {
        HStack(spacing: 12) {
            Group {
                if let icon = AppLogo.image {
                    Image(nsImage: icon)
                        .resizable()
                        .scaledToFit()
                        .frame(width: 36, height: 36)
                } else {
                    Image(systemName: "film.stack")
                        .font(.system(size: 24, weight: .medium))
                        .foregroundStyle(Color.accentColor)
                        .frame(width: 36)
                }
            }

            VStack(alignment: .leading, spacing: 2) {
                Text("SillyCompress")
                    .font(.system(size: 18, weight: .semibold))
                Text("Shrink videos without the fuss")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Spacer(minLength: 0)
        }
        .padding(12)
        .modifier(GlassCard(cornerRadius: 16))
    }

    // MARK: Drop zone

    private var dropZone: some View {
        VStack(spacing: 12) {
            Image(systemName: isTargeted ? "arrow.down.circle.fill" : "folder.badge.plus")
                .font(.system(size: 38, weight: .regular))
                .foregroundStyle(isTargeted ? Color.accentColor : Color.primary.opacity(0.75))
                .scaleEffect(isTargeted ? 1.06 : 1)
                .animation(.easeOut(duration: 0.18), value: isTargeted)

            Text(isTargeted ? "Release to add video" : "Drop a video here")
                .font(.system(size: 17, weight: .semibold))

            Text("or click to browse")
                .font(.callout)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, minHeight: 190)
        .glassEffect(.regular.interactive(), in: .rect(cornerRadius: 18))
        .overlay {
            RoundedRectangle(cornerRadius: 18)
                .stroke(style: StrokeStyle(lineWidth: 1.5, dash: [9, 7]))
                .foregroundStyle(isTargeted ? Color.accentColor : Color.primary.opacity(0.22))
                .padding(1)
        }
        .overlay {
            RoundedRectangle(cornerRadius: 18)
                .strokeBorder(edgeHighlight, lineWidth: 0.8)
        }
        .shadow(color: .black.opacity(0.14), radius: 12, y: 5)
        .contentShape(RoundedRectangle(cornerRadius: 18))
        .onTapGesture { showImporter = true }
        .onDrop(of: [.fileURL], isTargeted: $isTargeted) { providers in
            guard let provider = providers.first else { return false }
            _ = provider.loadObject(ofClass: URL.self) { object, _ in
                guard let url = object else { return }
                Task { @MainActor in vm.load(url) }
            }
            return true
        }
    }

    // MARK: File card

    private func fileCard(_ source: CompressViewModel.Source) -> some View {
        HStack(spacing: 12) {
            Image(systemName: "film")
                .font(.system(size: 21))
                .foregroundStyle(.secondary)
                .frame(width: 32)

            VStack(alignment: .leading, spacing: 3) {
                Text(source.url.lastPathComponent)
                    .font(.body.weight(.medium))
                    .lineLimit(1)
                    .truncationMode(.middle)

                Text("\(vm.sizeText)  ·  \(vm.durationText)  ·  \(vm.dimensionsText)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Spacer(minLength: 0)

            Button {
                vm.clear()
            } label: {
                Image(systemName: "xmark.circle.fill")
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
            .disabled(vm.isWorking)
            .help("Choose another video")
        }
        .padding(14)
        .modifier(GlassCard(cornerRadius: 14))
    }

    // MARK: Size control

    private var sizeControl: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline) {
                Text("Target size")
                    .font(.headline)
                Spacer(minLength: 0)
                Text("\(vm.targetMB, specifier: "%.0f") MB")
                    .font(.system(size: 18, weight: .semibold))
                    .monospacedDigit()
                    .foregroundStyle(Color.accentColor)
            }

            Slider(value: $vm.targetMB, in: 1...vm.maxSliderMB, step: 1)
                .disabled(vm.isWorking)

            AnimatedSegmentedControl(
                items: vm.presets.map { "\($0) MB" },
                selection: Binding(
                    get: { vm.presets.firstIndex(of: Int(vm.targetMB)) },
                    set: { index in
                        guard let index else { return }
                        vm.targetMB = Double(vm.presets[index])
                    }
                )
            )
            .disabled(vm.isWorking)

            HStack(spacing: 5) {
                Image(systemName: "rectangle.compress.vertical")
                Text("Output \(vm.planText)")
            }
            .font(.caption)
            .foregroundStyle(.secondary)
        }
        .padding(14)
        .modifier(GlassCard(cornerRadius: 14))
    }

    // MARK: Mode control

    private var modeControl: some View {
        VStack(alignment: .leading, spacing: 10) {
            AnimatedSegmentedControl(
                items: QualityMode.allCases.map(\.title),
                selection: Binding(
                    get: { vm.mode == .fast ? 0 : 1 },
                    set: { index in
                        guard let index else { return }
                        vm.mode = index == 0 ? .fast : .quality
                    }
                )
            )
            .disabled(vm.isWorking)

            Text(vm.mode.detail)
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .padding(14)
        .modifier(GlassCard(cornerRadius: 14))
    }

    // MARK: Action row

    private var actionRow: some View {
        Button {
            vm.compress()
        } label: {
            HStack(spacing: 8) {
                if vm.isWorking {
                    ProgressView()
                        .controlSize(.small)
                } else {
                    Image(systemName: "arrow.down.circle")
                }
                Text(vm.isWorking
                     ? "Squishing…"
                     : "Compress to \(vm.targetMB, specifier: "%.0f") MB")
            }
            .frame(maxWidth: .infinity)
        }
        .buttonStyle(.borderedProminent)
        .controlSize(.large)
        .disabled(vm.isWorking)
    }

    // MARK: Progress

    private var progressPanel: some View {
        VStack(spacing: 8) {
            ProgressView(value: vm.progress)
            HStack {
                Text(vm.status)
                Spacer(minLength: 0)
                Text("\(Int(vm.progress * 100))%")
                    .monospacedDigit()
            }
            .font(.caption)
            .foregroundStyle(.secondary)
        }
        .padding(14)
        .modifier(GlassCard(cornerRadius: 14))
    }

    // MARK: Result

    private func resultCard(_ result: CompressViewModel.ResultInfo) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Label("Done", systemImage: "checkmark.circle.fill")
                .font(.headline)
                .foregroundStyle(.green)

            HStack(alignment: .firstTextBaseline) {
                Text("\(VideoCompressor.megabytes(result.sizeBytes), specifier: "%.1f") MB")
                    .font(.system(size: 20, weight: .semibold))
                Spacer(minLength: 0)
                Text(String(format: "−%.0f%% smaller", result.reduction))
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(.green)
            }

            Text(result.url.lastPathComponent)
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.middle)

            Text("Encoded at \(result.plan.summary)")
                .font(.caption)
                .foregroundStyle(.secondary)

            HStack(spacing: 8) {
                Button("Show in Finder") {
                    vm.reveal(result.url)
                }
                .buttonStyle(.glass)

                Button("New video") {
                    vm.clear()
                }
                .buttonStyle(.glass)
            }
        }
        .padding(14)
        .modifier(GlassCard(cornerRadius: 14))
    }

    // MARK: Shared highlight

    private var edgeHighlight: LinearGradient {
        LinearGradient(
            colors: [
                Color.white.opacity(0.22),
                Color.white.opacity(0.05),
                Color.clear
            ],
            startPoint: .top,
            endPoint: .bottom
        )
    }
}

// MARK: - Glass card styling

private struct GlassCard: ViewModifier {
    let cornerRadius: CGFloat

    func body(content: Content) -> some View {
        content
            .glassEffect(.regular, in: .rect(cornerRadius: cornerRadius))
            .overlay {
                RoundedRectangle(cornerRadius: cornerRadius)
                    .strokeBorder(edgeHighlight, lineWidth: 0.8)
            }
            .shadow(color: .black.opacity(0.12), radius: 10, y: 4)
    }

    private var edgeHighlight: LinearGradient {
        LinearGradient(
            colors: [
                Color.white.opacity(0.20),
                Color.white.opacity(0.04),
                Color.clear
            ],
            startPoint: .top,
            endPoint: .bottom
        )
    }
}

// MARK: - Cached logo

private enum AppLogo {
    static let image: NSImage? = {
        guard let url = Bundle.main.url(forResource: "Logo", withExtension: "png") else {
            return nil
        }
        return NSImage(contentsOf: url)
    }()
}

// MARK: - Animated segmented control

private struct AnimatedSegmentedControl: View {
    let items: [String]
    @Binding var selection: Int?
    @Environment(\.isEnabled) private var isEnabled

    private let animation = Animation.spring(response: 0.28, dampingFraction: 0.82)

    var body: some View {
        GeometryReader { geo in
            let count = max(items.count, 1)
            let segmentWidth = geo.size.width / CGFloat(count)
            let index = selection.map { min(max($0, 0), count - 1) }

            ZStack(alignment: .leading) {
                RoundedRectangle(cornerRadius: 8)
                    .fill(Color.primary.opacity(0.08))

                if let index {
                    RoundedRectangle(cornerRadius: 7)
                        .fill(Color.accentColor.opacity(0.16))
                        .glassEffect(
                            .regular.tint(Color.accentColor.opacity(0.45)),
                            in: .rect(cornerRadius: 7)
                        )
                        .overlay {
                            RoundedRectangle(cornerRadius: 7)
                                .strokeBorder(Color.white.opacity(0.22), lineWidth: 0.8)
                        }
                        .frame(width: segmentWidth - 4, height: geo.size.height - 4)
                        .offset(x: CGFloat(index) * segmentWidth + 2, y: 2)
                        .animation(animation, value: index)
                }

                HStack(spacing: 0) {
                    ForEach(Array(items.enumerated()), id: \.offset) { position, item in
                        Button {
                            withAnimation(animation) { selection = position }
                        } label: {
                            Text(item)
                                .font(.subheadline.weight(.medium))
                                .frame(maxWidth: .infinity, maxHeight: .infinity)
                                .foregroundStyle(index == position ? Color.white : Color.primary)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .contentShape(Rectangle())
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .frame(height: 30)
        .opacity(isEnabled ? 1 : 0.5)
        .disabled(!isEnabled)
    }
}
