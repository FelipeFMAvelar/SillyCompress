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

    /// Bits per pixel the picture needs before it stops looking soft. The
    /// hardware encoder spends bits less efficiently, so it asks for more.
    var bitsPerPixel: Double {
        switch self {
        case .fast: return 0.10
        case .quality: return 0.08
        }
    }

    /// Share of the budget the encoder aims at, leaving the rest for the
    /// container and for the audio track's frames.
    var safety: Double {
        switch self {
        case .fast: return 0.90
        case .quality: return 0.965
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
        /// Picture size as displayed: a portrait clip's rotation is applied.
        let width: Int
        let height: Int
        let fps: Double
        let hasAudio: Bool
    }

    struct ProbeResult: Sendable {
        let duration: Double
        let width: Int
        let height: Int
        let fps: Double
        let hasAudio: Bool
    }

    /// What the encoder will produce: the picture size it settles on, the
    /// frame rate, and the bitrate it may spend on video and on sound.
    struct Plan: Sendable {
        let width: Int
        let height: Int
        let fps: Double
        let videoBitrate: Int64
        let audioBitrate: Int64

        /// "1280 × 720 · 30 fps", for the size picker and the result card.
        var summary: String {
            "\(width) × \(height) · \(Int(fps.rounded())) fps"
        }

        /// The same picture with a smaller bitrate budget.
        func scaled(by factor: Double) -> Plan {
            Plan(
                width: width,
                height: height,
                fps: fps,
                videoBitrate: max(40_000, Int64(Double(videoBitrate) * factor)),
                audioBitrate: audioBitrate > 0
                    ? max(32_000, Int64(Double(audioBitrate) * factor))
                    : 0
            )
        }
    }

    struct Output: Sendable {
        let url: URL
        let plan: Plan
    }

    // MARK: Probe

    static func probe(_ url: URL) throws -> ProbeResult {
        let output = try run(
            try Tools.ffprobe(),
            ["-v", "error", "-show_entries",
             "format=duration:stream=codec_type,width,height,avg_frame_rate:stream_side_data=rotation:stream_tags=rotate",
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
        var fps = 30.0
        var turn = 0
        var hasAudio = false
        if let streams = json["streams"] as? [[String: Any]] {
            for stream in streams {
                let type = stream["codec_type"] as? String ?? ""
                if type == "audio" { hasAudio = true }
                guard type == "video" else { continue }
                if let w = number(stream["width"]) { width = Int(w) }
                if let h = number(stream["height"]) { height = Int(h) }
                if let value = rate(stream["avg_frame_rate"]) { fps = value }
                turn = rotation(of: stream)
            }
        }

        // Phones store portrait clips sideways and mark them with a rotation
        // matrix; ffmpeg turns them back on decode, so plan the displayed
        // shape rather than the stored one.
        if abs(turn) % 180 == 90 { swap(&width, &height) }

        guard width > 0, height > 0 else {
            throw SillyError.probeFailed("No picture in that file.")
        }
        return ProbeResult(duration: duration, width: width, height: height,
                           fps: fps, hasAudio: hasAudio)
    }

    // MARK: Plan

    /// Work out what the encoder can afford for a target size. A small budget
    /// buys a smaller picture rather than a blurry one: at the bitrates these
    /// targets allow, resolution is worth far more than the pixels kept.
    static func make(source: SourceSpec, targetMB: Double, mode: QualityMode) -> Plan {
        guard source.duration > 0, source.width > 0, source.height > 0 else {
            return Plan(width: source.width, height: source.height, fps: source.fps,
                        videoBitrate: 0, audioBitrate: 0)
        }

        let targetBytes = Int64(targetMB * 1_000_000)

        // Everything the file may spend, split between sound and picture.
        let total = (Double(targetBytes) * 8) / source.duration
        let audio = audioBitrate(total: total, hasAudio: source.hasAudio)
        let video = max(60_000, (total - audio) * mode.safety)

        // Sharing platforms cap at 30 fps, and halving 60 does more for the
        // picture than it costs in smoothness.
        let fps = min(source.fps > 0 ? source.fps : 30, 30)

        // Bits per pixel decides how large the picture can stay.
        let pixels = video / (fps * mode.bitsPerPixel)
        let (width, height) = dimensions(source: source, fitting: pixels)

        return Plan(
            width: width,
            height: height,
            fps: fps,
            videoBitrate: Int64(video),
            audioBitrate: Int64(audio)
        )
    }

    /// Sound gets a fixed slice of the budget: enough to stay clean, small
    /// enough that the picture keeps the rest.
    private static func audioBitrate(total: Double, hasAudio: Bool) -> Double {
        guard hasAudio else { return 0 }
        let wanted: Double = total > 3_000_000
            ? 128_000
            : (total > 1_200_000 ? 96_000 : 64_000)
        return min(wanted, total * 0.18)
    }

    /// Short sides the planner may pick, largest first. Nothing above 1080p:
    /// sharing platforms re-encode larger frames anyway, and the bits are
    /// better spent on the smaller picture.
    private static let shortSides = [1080, 720, 540, 480, 360, 240]

    private static func dimensions(source: SourceSpec, fitting pixels: Double) -> (Int, Int) {
        let shortSide = min(source.width, source.height)
        var smallest: (Int, Int)?
        for cap in shortSides where cap <= shortSide {
            let scale = Double(cap) / Double(max(shortSide, 1))
            let width = even(Int((Double(source.width) * scale).rounded()))
            let height = even(Int((Double(source.height) * scale).rounded()))
            smallest = (width, height)
            if Double(width * height) <= pixels { return (width, height) }
        }
        // Not even the smallest rung fits: stay there and let the retry trim
        // the bitrate, since shrinking further turns the picture to mush.
        return smallest ?? (source.width, source.height)
    }

    private static func even(_ value: Int) -> Int {
        max(2, value - value % 2)
    }

    // MARK: Compress

    static func compress(
        source: SourceSpec,
        targetMB: Double,
        mode: QualityMode = .fast,
        progress: (@Sendable (Double) -> Void)? = nil
    ) throws -> Output {
        guard source.duration > 0 else { throw SillyError.encodeFailed("Unknown duration.") }

        let targetBytes = Int64(targetMB * 1_000_000)
        let output = outputURL(for: source.url, targetMB: targetMB, mode: mode)
        let ffmpeg = try Tools.ffmpeg()
        var plan = make(source: source, targetMB: targetMB, mode: mode)

        // Bitrate-targeted encodes overshoot on short clips, and the hardware
        // encoder does so more often. Keep trimming the bitrate until the
        // file fits; even a 0.1% overshoot gets another, tighter attempt.
        let maxAttempts = 4
        for attempt in 0..<maxAttempts {
            progress?(0)
            switch mode {
            case .fast:
                try encode(ffmpeg: ffmpeg, source: source, output: output,
                           plan: plan, progress: progress)
            case .quality:
                try encodeTwoPass(ffmpeg: ffmpeg, source: source, output: output,
                                  plan: plan, progress: progress)
            }

            let actual = fileSize(output)
            if actual <= targetBytes {
                return Output(url: output, plan: plan)
            }

            guard attempt + 1 < maxAttempts else {
                throw SillyError.tooLarge("The final file was \(megabytes(actual)) MB.")
            }

            // Overshoot: trim the bitrate rather than the picture, so the
            // retry keeps the resolution the planner worked out.
            let factor = (Double(targetBytes) / Double(max(actual, 1))) * 0.95
            let next = plan.scaled(by: factor)
            guard next.videoBitrate < plan.videoBitrate else {
                throw SillyError.tooLarge("The final file was \(megabytes(actual)) MB.")
            }
            plan = next
        }

        throw SillyError.encodeFailed("The encoder stopped early.")
    }

    // MARK: Encoding

    private static func encode(
        ffmpeg: URL,
        source: SourceSpec,
        output: URL,
        plan: Plan,
        progress: (@Sendable (Double) -> Void)?
    ) throws {
        var args: [String] = [
            "-y", "-hide_banner", "-loglevel", "error", "-nostdin",
            "-i", source.url.path
        ]
        if let filter = filter(source: source, plan: plan) {
            args += ["-vf", filter]
        }
        args += [
            "-c:v", "h264_videotoolbox",
            "-profile:v", "high",
            "-b:v", String(plan.videoBitrate),
            "-pix_fmt", "yuv420p"
        ]
        args += audio(plan: plan)
        args += ["-map_metadata", "-1", "-movflags", "+faststart",
                 "-progress", "pipe:1", output.path]

        try execute(ffmpeg: ffmpeg, args: args, duration: source.duration,
                    range: 0...1, progress: progress)
    }

    // MARK: Quality (two-pass x264)

    private static func encodeTwoPass(
        ffmpeg: URL,
        source: SourceSpec,
        output: URL,
        plan: Plan,
        progress: (@Sendable (Double) -> Void)?
    ) throws {
        let passlog = FileManager.default.temporaryDirectory
            .appendingPathComponent("silly-x264-\(UUID().uuidString)").path
        defer {
            for suffix in ["-0.log", "-0.log.mbtree", ".log", ".log.mbtree"] {
                try? FileManager.default.removeItem(atPath: passlog + suffix)
            }
        }

        var common: [String] = [
            "-y", "-hide_banner", "-loglevel", "error", "-nostdin",
            "-i", source.url.path
        ]
        if let filter = filter(source: source, plan: plan) {
            common += ["-vf", filter]
        }
        common += [
            "-c:v", "libx264",
            "-profile:v", "high",
            "-b:v", String(plan.videoBitrate),
            "-passlogfile", passlog
        ]

        // Pass 1: analysis only. It has to run the same preset as pass 2 —
        // a faster analysis makes the second pass miss the target badly.
        let passOne = common + [
            "-preset", "slow",
            "-pass", "1",
            "-an",
            "-f", "null",
            "-progress", "pipe:1",
            "/dev/null"
        ]
        try execute(ffmpeg: ffmpeg, args: passOne, duration: source.duration,
                    range: 0...0.2, progress: progress)

        // Pass 2: the real encode. "slow" spends more effort per frame.
        var passTwo = common + [
            "-preset", "slow",
            "-pass", "2",
            "-pix_fmt", "yuv420p"
        ]
        passTwo += audio(plan: plan)
        passTwo += ["-map_metadata", "-1", "-movflags", "+faststart",
                    "-progress", "pipe:1", output.path]
        try execute(ffmpeg: ffmpeg, args: passTwo, duration: source.duration,
                    range: 0.2...1, progress: progress)
    }

    /// Downscale and frame-rate filters the plan asks for, or nil when the
    /// source is already small enough.
    private static func filter(source: SourceSpec, plan: Plan) -> String? {
        var chain: [String] = []
        if plan.width != source.width || plan.height != source.height {
            chain.append("scale=\(plan.width):\(plan.height):flags=lanczos")
        }
        if plan.fps + 0.5 < source.fps {
            chain.append("fps=\(Int(plan.fps.rounded()))")
        }
        return chain.isEmpty ? nil : chain.joined(separator: ",")
    }

    private static func audio(plan: Plan) -> [String] {
        guard plan.audioBitrate > 0 else { return ["-an"] }
        return ["-c:a", "aac", "-b:a", String(plan.audioBitrate), "-ac", "2"]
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

    /// ffprobe reports frame rates as "30000/1001".
    private static func rate(_ value: Any?) -> Double? {
        guard let text = value as? String else { return nil }
        let parts = text.split(separator: "/")
        guard let first = Double(parts[0]), first > 0 else { return nil }
        let second = parts.count > 1 ? (Double(parts[1]) ?? 1) : 1
        return second > 0 ? first / second : nil
    }

    /// Display matrix rotation, in degrees, for a stream that carries one.
    private static func rotation(of stream: [String: Any]) -> Int {
        if let list = stream["side_data_list"] as? [[String: Any]] {
            for entry in list {
                if let degrees = number(entry["rotation"]) {
                    return Int(degrees.rounded())
                }
            }
        }
        if let tags = stream["tags"] as? [String: Any],
           let degrees = number(tags["rotate"]) {
            return Int(degrees.rounded())
        }
        return 0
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
