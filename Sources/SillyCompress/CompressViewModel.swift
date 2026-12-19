import Foundation
import SwiftUI

@MainActor
final class CompressViewModel: ObservableObject {
    struct Source: Sendable {
        let url: URL
        let sizeBytes: Int64
        let duration: Double
        let width: Int
        let height: Int
        let fps: Double
        let hasAudio: Bool

        var spec: VideoCompressor.SourceSpec {
            VideoCompressor.SourceSpec(
                url: url,
                sizeBytes: sizeBytes,
                duration: duration,
                width: width,
                height: height,
                fps: fps,
                hasAudio: hasAudio
            )
        }
    }

    struct ResultInfo: Sendable {
        let url: URL
        let sizeBytes: Int64
        let reduction: Double
        let plan: VideoCompressor.Plan
    }

    @Published var source: Source?
    @Published var result: ResultInfo?
    @Published var targetMB: Double = 10
    @Published var mode: QualityMode = .fast
    @Published var isWorking = false
    @Published var progress: Double = 0
    @Published var status = ""
    @Published var showError = false
    @Published var errorMessage = ""

    // MARK: Derived values

    var originalMB: Double {
        VideoCompressor.megabytes(source?.sizeBytes ?? 0)
    }

    var maxMB: Double {
        max(1, floor(originalMB - 0.5))
    }

    /// Targets that fit the places these files go: Discord's 20 MB and
    /// WhatsApp's 16 MB, with room to spare for larger uploads. The 20 MB
    /// preset is always offered since it is Discord's current limit.
    var presets: [Int] {
        [10, 16, 20, 25, 50].filter { $0 == 20 || Double($0) <= maxMB }
    }

    /// The slider reaches the 20 MB preset even when the original is
    /// smaller, so choosing Discord's limit always lands on a valid target.
    var maxSliderMB: Double {
        max(maxMB, 20)
    }

    var sizeText: String {
        String(format: "%.1f MB", originalMB)
    }

    var durationText: String {
        let total = Int(source?.duration ?? 0)
        return String(format: "%d:%02d", total / 60, total % 60)
    }

    var dimensionsText: String {
        guard let source, source.width > 0 else { return "video" }
        return "\(source.width) × \(source.height)"
    }

    /// The picture the current target can afford, shown before encoding so
    /// nobody is surprised by a smaller frame.
    var planText: String {
        guard let source else { return "" }
        let plan = VideoCompressor.make(
            source: source.spec,
            targetMB: targetMB,
            mode: mode
        )
        return plan.summary
    }

    // MARK: Actions

    func load(_ url: URL) {
        guard url.isFileURL else { return }
        result = nil
        status = "Reading video…"

        Task.detached {
            do {
                let probe = try VideoCompressor.probe(url)
                let size = VideoCompressor.fileSize(url)
                await MainActor.run {
                    self.source = Source(
                        url: url,
                        sizeBytes: size,
                        duration: probe.duration,
                        width: probe.width,
                        height: probe.height,
                        fps: probe.fps,
                        hasAudio: probe.hasAudio
                    )
                    self.targetMB = min(10, max(1, self.maxMB))
                    self.status = ""
                }
            } catch {
                await MainActor.run {
                    self.status = ""
                    self.present(error)
                }
            }
        }
    }

    func clear() {
        source = nil
        result = nil
        progress = 0
        status = ""
        targetMB = 10
    }

    func compress() {
        guard let source, !isWorking else { return }
        let target = targetMB
        let selectedMode = mode
        isWorking = true
        progress = 0
        status = selectedMode == .fast
            ? "Encoding with the media engine…"
            : "Encoding in quality mode…"
        result = nil

        Task.detached {
            do {
                let output = try VideoCompressor.compress(
                    source: source.spec,
                    targetMB: target,
                    mode: selectedMode
                ) { fraction in
                    Task { @MainActor in self.progress = fraction }
                }
                let finalSize = VideoCompressor.fileSize(output.url)
                await MainActor.run {
                    self.result = ResultInfo(
                        url: output.url,
                        sizeBytes: finalSize,
                        reduction: self.originalMB > 0
                            ? (1 - VideoCompressor.megabytes(finalSize) / self.originalMB) * 100
                            : 0,
                        plan: output.plan
                    )
                    self.isWorking = false
                    self.status = ""
                }
            } catch {
                await MainActor.run {
                    self.isWorking = false
                    self.status = ""
                    self.present(error)
                }
            }
        }
    }

    func reveal(_ url: URL) {
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }

    private func present(_ error: Error) {
        errorMessage = error.localizedDescription
        showError = true
    }
}
