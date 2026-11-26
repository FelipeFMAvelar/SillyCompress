import Foundation

enum QualityMode: String, CaseIterable, Sendable, Identifiable {
    case fast
    case quality

    var id: String { rawValue }

    var title: String {
        switch self {
        case .fast: return "Fast"
        case .quality: return "Quality"
        }
    }

    var detail: String {
        switch self {
        case .fast: return "Hardware encode, done in seconds"
        case .quality: return "Slower, but sharper at the same size"
        }
    }
}

// MARK: - Errors

enum SillyError: LocalizedError {
    case toolMissing(String)
    case probeFailed(String)
    case encodeFailed(String)
    case tooLarge(String)

    var errorDescription: String? {
        switch self {
        case .toolMissing(let name): return "Bundled \(name) could not be found."
        case .probeFailed(let detail): return "Couldn't read that video: \(detail)"
        case .encodeFailed(let detail): return "Encoding failed: \(detail)"
        case .tooLarge(let detail): return "Couldn't reach the target size. \(detail)"
        }
    }
}

// MARK: - Tool locations

enum Tools {
    static func bundled(_ name: String) -> URL? {
        let url = Bundle.main.bundleURL
            .appendingPathComponent("Contents/Frameworks/\(name)")
        guard FileManager.default.isExecutableFile(atPath: url.path) else { return nil }
        return url
    }

    static func ffmpeg() throws -> URL {
        if let url = bundled("ffmpeg") { return url }
        for path in ["/opt/homebrew/bin/ffmpeg", "/usr/local/bin/ffmpeg"] {
            if FileManager.default.isExecutableFile(atPath: path) {
                return URL(fileURLWithPath: path)
            }
        }
        throw SillyError.toolMissing("ffmpeg")
    }

    static func ffprobe() throws -> URL {
        if let url = bundled("ffprobe") { return url }
        for path in ["/opt/homebrew/bin/ffprobe", "/usr/local/bin/ffprobe"] {
            if FileManager.default.isExecutableFile(atPath: path) {
                return URL(fileURLWithPath: path)
            }
        }
        throw SillyError.toolMissing("ffprobe")
    }
}

// MARK: - Compressor

enum VideoCompressor {
    struct SourceSpec: Sendable {
        let url: URL
        let sizeBytes: Int64
        let duration: Double
        let width: Int
        let height: Int
        let hasAudio: Bool
    }

    struct ProbeResult: Sendable {
        let duration: Double
        let width: Int
        let height: Int
        let hasAudio: Bool
    }

    // MARK: Probe

    static func probe(_ url: URL) throws -> ProbeResult {
        let output = try run(
            try Tools.ffprobe(),
            ["-v", "error", "-show_entries",
             "format=duration:stream=codec_type,width,height",
             "-of", "json", url.path],
            captureOutput: true
        )

        guard let data = output.data(using: .utf8),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw SillyError.probeFailed("Invalid metadata.")
        }

        let format = json["format"] as? [String: Any]
        let duration = number(format?["duration"]) ?? 0
        guard duration > 0 else {
            throw SillyError.probeFailed("No readable video stream.")
        }

        var width = 0
        var height = 0
        var hasAudio = false
        if let streams = json["streams"] as? [[String: Any]] {
            for stream in streams {
                let type = stream["codec_type"] as? String ?? ""
                if type == "audio" { hasAudio = true }
                if type == "video" {
                    if let w = number(stream["width"]) { width = Int(w) }
                    if let h = number(stream["height"]) { height = Int(h) }
                }
            }
        }

        return ProbeResult(duration: duration, width: width, height: height, hasAudio: hasAudio)
    }

    // MARK: Compress

    static func compress(
        source: SourceSpec,
        targetMB: Double,
        mode: QualityMode = .fast,
        progress: (@Sendable (Double) -> Void)? = nil
    ) throws -> URL {
        let targetBytes = Int64(targetMB * 1_000_000)
        guard source.duration > 0 else { throw SillyError.encodeFailed("Unknown duration.") }

        // Total bits per second the whole output may use.
        let totalBitrate = (Double(targetBytes) * 8) / source.duration
        let audioBitrate = source.hasAudio ? min(128_000, totalBitrate * 0.18) : 0

        // Two-pass x264 hits its target far more accurately than the hardware
        // encoder's average-bitrate mode, so we can spend more of the budget
        // on video and still stay under the requested size.
        let safety = mode == .fast ? 0.90 : 0.965
        var videoBitrate = max(80_000, (totalBitrate - audioBitrate) * safety)

        let output = outputURL(for: source.url, targetMB: targetMB, mode: mode)
        let ffmpeg = try Tools.ffmpeg()

        if mode == .fast {
            // Hardware encode is fast, so one corrective retry is cheap.
            for attempt in 0..<2 {
                progress?(0)
                try encode(
                    ffmpeg: ffmpeg,
                    input: source.url,
                    output: output,
                    videoBitrate: Int64(videoBitrate),
                    audioBitrate: source.hasAudio ? Int64(audioBitrate) : nil,
                    duration: source.duration,
                    progress: progress
                )

                let actual = fileSize(output)
                if actual <= targetBytes { return output }

                guard attempt == 0 else {
                    throw SillyError.tooLarge("Final file was \(megabytes(actual)) MB.")
                }
                let scale = (Double(targetBytes) / Double(max(actual, 1))) * 0.88
                videoBitrate = max(40_000, videoBitrate * scale)
            }
        } else {
            try encodeTwoPass(
                ffmpeg: ffmpeg,
                input: source.url,
                output: output,
                videoBitrate: Int64(videoBitrate),
                audioBitrate: source.hasAudio ? Int64(audioBitrate) : nil,
                duration: source.duration,
                progress: progress
            )

            let actual = fileSize(output)
            guard actual <= targetBytes else {
                throw SillyError.tooLarge("Final file was \(megabytes(actual)) MB.")
            }
        }

        return output
    }

    // MARK: Encoding

    private static func encode(
        ffmpeg: URL,
        input: URL,
        output: URL,
        videoBitrate: Int64,
        audioBitrate: Int64?,
        duration: Double,
        progress: (@Sendable (Double) -> Void)?
    ) throws {
        var args: [String] = [
            "-y", "-hide_banner", "-loglevel", "error", "-nostdin",
            "-i", input.path,
            "-c:v", "h264_videotoolbox",
            "-profile:v", "high",
            "-b:v", String(videoBitrate),
            "-pix_fmt", "yuv420p"
        ]
        if let audioBitrate {
            args += ["-c:a", "aac", "-b:a", String(audioBitrate)]
        } else {
            args += ["-an"]
        }
        args += ["-movflags", "+faststart", "-progress", "pipe:1", output.path]

        let process = Process()
        process.executableURL = ffmpeg
        process.arguments = args

        let stdout = Pipe()
        process.standardOutput = stdout
        process.standardError = FileHandle.nullDevice

        do {
            try process.run()
        } catch {
            throw SillyError.encodeFailed(error.localizedDescription)
        }

        // Drain progress lines so the pipe never fills up.
        let handle = stdout.fileHandleForReading
        var buffer = Data()
        while true {
            let chunk = handle.availableData
            if chunk.isEmpty { break }
            buffer.append(chunk)
            while let newline = buffer.firstIndex(of: 0x0A) {
                let lineData = buffer[buffer.startIndex..<newline]
                buffer.removeSubrange(buffer.startIndex...newline)
                let line = String(data: lineData, encoding: .utf8) ?? ""
                if line.hasPrefix("out_time_ms=") {
                    let micros = Double(line.dropFirst("out_time_ms=".count)) ?? 0
                    let fraction = min(max(micros / 1_000_000 / duration, 0), 1)
                    progress?(fraction)
                }
            }
        }
        process.waitUntilExit()
        progress?(1)

        guard process.terminationStatus == 0 else {
            throw SillyError.encodeFailed("ffmpeg exited with status \(process.terminationStatus).")
        }
    }

    // MARK: Quality (two-pass x264)

    private static func encodeTwoPass(
        ffmpeg: URL,
        input: URL,
        output: URL,
        videoBitrate: Int64,
        audioBitrate: Int64?,
        duration: Double,
        progress: (@Sendable (Double) -> Void)?
    ) throws {
        let passlog = FileManager.default.temporaryDirectory
            .appendingPathComponent("silly-x264-\(UUID().uuidString)").path
        defer {
            for suffix in ["-0.log", "-0.log.mbtree", ".log", ".log.mbtree"] {
                try? FileManager.default.removeItem(atPath: passlog + suffix)
            }
        }

        let common: [String] = [
            "-y", "-hide_banner", "-loglevel", "error", "-nostdin",
            "-i", input.path,
            "-c:v", "libx264",
            "-b:v", String(videoBitrate),
            "-passlogfile", passlog
        ]

        // Pass 1: analysis only. Quick "medium" preset is enough.
        let passOne = common + [
            "-preset", "medium",
            "-pass", "1",
            "-an",
            "-f", "null",
            "-progress", "pipe:1",
            "/dev/null"
        ]
        try execute(ffmpeg: ffmpeg, args: passOne, duration: duration,
                    range: 0...0.2, progress: progress)

        // Pass 2: the real encode. "slow" spends more effort per frame.
        var passTwo = common + [
            "-preset", "slow",
            "-pass", "2",
            "-pix_fmt", "yuv420p"
        ]
        if let audioBitrate {
            passTwo += ["-c:a", "aac", "-b:a", String(audioBitrate)]
        } else {
            passTwo += ["-an"]
        }
        passTwo += ["-movflags", "+faststart", "-progress", "pipe:1", output.path]

        try execute(ffmpeg: ffmpeg, args: passTwo, duration: duration,
                    range: 0.2...1, progress: progress)
    }

    // MARK: Process execution

    private static func execute(
        ffmpeg: URL,
        args: [String],
        duration: Double,
        range: ClosedRange<Double>,
        progress: (@Sendable (Double) -> Void)?
    ) throws {
        let process = Process()
        process.executableURL = ffmpeg
        process.arguments = args
        let stdout = Pipe()
        process.standardOutput = stdout
        process.standardError = FileHandle.nullDevice

        do {
            try process.run()
        } catch {
            throw SillyError.encodeFailed(error.localizedDescription)
        }

        let handle = stdout.fileHandleForReading
        var buffer = Data()
        let base = range.lowerBound
        let span = range.upperBound - base
        while true {
            let chunk = handle.availableData
            if chunk.isEmpty { break }
            buffer.append(chunk)
            while let newline = buffer.firstIndex(of: 0x0A) {
                let lineData = buffer[buffer.startIndex..<newline]
                buffer.removeSubrange(buffer.startIndex...newline)
                let line = String(data: lineData, encoding: .utf8) ?? ""
                if line.hasPrefix("out_time_ms=") {
                    let micros = Double(line.dropFirst("out_time_ms=".count)) ?? 0
                    let fraction = min(max(micros / 1_000_000 / duration, 0), 1)
                    progress?(base + fraction * span)
                }
            }
        }
        process.waitUntilExit()
        progress?(range.upperBound)

        guard process.terminationStatus == 0 else {
            throw SillyError.encodeFailed("ffmpeg exited with status \(process.terminationStatus).")
        }
    }

    // MARK: Helpers

    private static func run(_ executable: URL, _ args: [String], captureOutput: Bool) throws -> String {
        let process = Process()
        process.executableURL = executable
        process.arguments = args
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        do {
            try process.run()
        } catch {
            throw SillyError.probeFailed(error.localizedDescription)
        }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        guard captureOutput, process.terminationStatus == 0 else {
            if !captureOutput { return "" }
            throw SillyError.probeFailed("ffprobe exited with status \(process.terminationStatus).")
        }
        return String(data: data, encoding: .utf8) ?? ""
    }

    private static func number(_ value: Any?) -> Double? {
        if let n = value as? NSNumber { return n.doubleValue }
        if let s = value as? String { return Double(s) }
        return nil
    }

    static func fileSize(_ url: URL) -> Int64 {
        (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int64) ?? 0
    }

    static func megabytes(_ bytes: Int64) -> Double {
        Double(bytes) / 1_000_000
    }

    static func outputURL(for input: URL, targetMB: Double, mode: QualityMode = .fast) -> URL {
        let base = input.deletingPathExtension().lastPathComponent
        let suffix = mode == .fast ? "" : "_hq"
        let name = "\(base)_silly_\(Int(targetMB.rounded()))MB\(suffix).mp4"
        return input.deletingLastPathComponent().appendingPathComponent(name)
    }
}
