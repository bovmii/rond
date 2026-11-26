import AVFoundation
import Foundation

/// Audio (afconvert, intégré à macOS) et vidéo (AVFoundation), avec ffmpeg en renfort s'il est installé.
enum MediaConverter {
    private static let ffmpegBase = ["-hide_banner", "-loglevel", "error", "-nostdin", "-y"]

    // MARK: Audio

    static func audio(_ url: URL, to format: Format) async throws -> URL {
        let out = Paths.output(for: url, ext: format.ext)
        if let args = afconvertArguments(format) {
            do {
                try await Shell.runAsync("/usr/bin/afconvert", args + [url.path, out.path])
                return out
            } catch {
                try? FileManager.default.removeItem(at: out)
                if ExternalTools.ffmpeg == nil { throw error }
            }
        }
        try await ffmpeg(url, out, ["-vn"] + ffmpegAudioArguments(format))
        return out
    }

    static func compressAudio(_ url: URL) async throws -> URL {
        let out = Paths.output(for: url, ext: "m4a", tag: "compressé")
        do {
            try await Shell.runAsync("/usr/bin/afconvert", ["-f", "m4af", "-d", "aac", "-b", "128000", url.path, out.path])
        } catch {
            try? FileManager.default.removeItem(at: out)
            try await ffmpeg(url, out, ["-vn", "-c:a", "aac", "-b:a", "128k"])
        }
        return out
    }

    private static func afconvertArguments(_ format: Format) -> [String]? {
        switch format {
        case .m4a: return ["-f", "m4af", "-d", "aac"]
        case .wav: return ["-f", "WAVE", "-d", "LEI16"]
        case .aiff: return ["-f", "AIFF", "-d", "BEI16"]
        case .flac: return ["-f", "flac", "-d", "flac"]
        default: return nil
        }
    }

    private static func ffmpegAudioArguments(_ format: Format) -> [String] {
        switch format {
        case .mp3: return ["-c:a", "libmp3lame", "-q:a", "2"]
        case .ogg: return ["-c:a", "libopus", "-b:a", "160k"]
        case .m4a: return ["-c:a", "aac", "-b:a", "256k"]
        case .wav: return ["-c:a", "pcm_s16le"]
        case .aiff: return ["-c:a", "pcm_s16be"]
        case .flac: return ["-c:a", "flac"]
        default: return []
        }
    }

    // MARK: Vidéo

    static func video(_ url: URL, to format: Format) async throws -> URL {
        let out = Paths.output(for: url, ext: format.ext)
        let native: (preset: String, type: AVFileType)?
        switch format {
        case .mp4: native = (AVAssetExportPresetHighestQuality, .mp4)
        case .mov: native = (AVAssetExportPresetHighestQuality, .mov)
        case .m4v: native = (AVAssetExportPresetHighestQuality, .m4v)
        case .m4a: native = (AVAssetExportPresetAppleM4A, .m4a)
        default: native = nil
        }
        if let native {
            do {
                try await export(url, to: out, preset: native.preset, type: native.type)
                return out
            } catch {
                try? FileManager.default.removeItem(at: out)
                if ExternalTools.ffmpeg == nil { throw error }
            }
        }
        try await ffmpeg(url, out, ffmpegVideoArguments(format))
        return out
    }

    static func compressVideo(_ url: URL) async throws -> URL {
        let out = Paths.output(for: url, ext: "mp4", tag: "compressé")
        do {
            try await export(url, to: out, preset: AVAssetExportPresetHEVC1920x1080, type: .mp4)
        } catch {
            try? FileManager.default.removeItem(at: out)
            try await ffmpeg(url, out, ["-c:v", "libx264", "-preset", "medium", "-crf", "27",
                                        "-vf", "scale='min(1920,iw)':-2", "-pix_fmt", "yuv420p",
                                        "-c:a", "aac", "-b:a", "128k", "-movflags", "+faststart"])
        }
        return out
    }

    private static func ffmpegVideoArguments(_ format: Format) -> [String] {
        switch format {
        case .mp4, .mov, .m4v:
            return ["-c:v", "libx264", "-preset", "medium", "-crf", "20", "-pix_fmt", "yuv420p",
                    "-c:a", "aac", "-b:a", "192k", "-movflags", "+faststart"]
        case .webm:
            return ["-c:v", "libvpx-vp9", "-crf", "32", "-b:v", "0", "-row-mt", "1", "-c:a", "libopus", "-b:a", "128k"]
        case .gif:
            return ["-an", "-vf",
                    "fps=12,scale='min(720,iw)':-2:flags=lanczos,split[a][b];[a]palettegen=stats_mode=diff[p];[b][p]paletteuse=dither=bayer:bayer_scale=4",
                    "-loop", "0"]
        case .m4a: return ["-vn", "-c:a", "aac", "-b:a", "192k"]
        case .mp3: return ["-vn", "-c:a", "libmp3lame", "-q:a", "2"]
        default: return []
        }
    }

    private static func export(_ url: URL, to out: URL, preset: String, type: AVFileType) async throws {
        let asset = AVURLAsset(url: url)
        guard let session = AVAssetExportSession(asset: asset, presetName: preset) else {
            throw RondError.failed("Export vidéo indisponible pour ce fichier")
        }
        if #available(macOS 15, *) {
            try await session.export(to: out, as: type)
        } else {
            session.outputURL = out
            session.outputFileType = type
            session.shouldOptimizeForNetworkUse = true
            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                session.exportAsynchronously { continuation.resume() }
            }
            if session.status != .completed {
                throw RondError.failed(session.error?.localizedDescription ?? "La conversion vidéo a échoué")
            }
        }
    }

    private static func ffmpeg(_ input: URL, _ output: URL, _ arguments: [String]) async throws {
        guard let ffmpeg = ExternalTools.ffmpeg else { throw RondError.needsTool("ffmpeg") }
        do {
            try await Shell.runAsync(ffmpeg, ffmpegBase + ["-i", input.path] + arguments + [output.path])
        } catch {
            try? FileManager.default.removeItem(at: output)
            throw error
        }
    }
}

enum Archiver {
    static func zip(_ urls: [URL]) async throws -> URL {
        if urls.count == 1 {
            let source = urls[0]
            let out = Paths.unique(source.deletingLastPathComponent()
                .appendingPathComponent(source.deletingPathExtension().lastPathComponent)
                .appendingPathExtension("zip"))
            try await Shell.runAsync("/usr/bin/ditto", ["-c", "-k", "--sequesterRsrc", "--keepParent", source.path, out.path])
            return out
        }
        let dir = urls[0].deletingLastPathComponent()
        let out = Paths.unique(dir.appendingPathComponent("Archive.zip"))
        let sameFolder = urls.allSatisfy { $0.deletingLastPathComponent().standardizedFileURL == dir.standardizedFileURL }
        let names = sameFolder ? urls.map(\.lastPathComponent) : urls.map(\.path)
        try await Shell.runAsync("/usr/bin/zip", ["-r", "-q", "-y", out.path] + names, cwd: dir)
        return out
    }
}
