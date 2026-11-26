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
        let hasAudio: Bool
    }

    struct ResultInfo: Sendable {
        let url: URL
        let sizeBytes: Int64
        let reduction: Double
    }

    @Published var source: Source?
    @Published var result: ResultInfo?
    @Published var targetMB: Double = 20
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

    var presets: [Int] {
        let values = [5, 10, 20, 50].filter { Double($0) <= maxMB }
        return values.isEmpty ? [max(1, Int(maxMB))] : values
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
                        hasAudio: probe.hasAudio
                    )
                    self.targetMB = min(20, max(1, self.maxMB))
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
        targetMB = 20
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
                let spec = VideoCompressor.SourceSpec(
                    url: source.url,
                    sizeBytes: source.sizeBytes,
                    duration: source.duration,
                    width: source.width,
                    height: source.height,
                    hasAudio: source.hasAudio
                )
                let output = try VideoCompressor.compress(
                    source: spec,
                    targetMB: target,
                    mode: selectedMode
                ) { fraction in
                    Task { @MainActor in self.progress = fraction }
                }
                let finalSize = VideoCompressor.fileSize(output)
                await MainActor.run {
                    self.result = ResultInfo(
                        url: output,
                        sizeBytes: finalSize,
                        reduction: self.originalMB > 0
                            ? (1 - VideoCompressor.megabytes(finalSize) / self.originalMB) * 100
                            : 0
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
