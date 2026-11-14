import AVFoundation
import CoreMedia
import Foundation
import Vision

/// 视频里被选中作为“封面帧”的一帧。
struct VideoKeyFrame: Codable, Sendable {
    var seconds: Double
    var score: Double
    var isUtility: Bool
}

struct VideoReport: Codable, Sendable {
    var url: String
    var duration: Double
    var frames: Int
    var keyFrames: [VideoKeyFrame]
    /// 源视频帧率：再全流跑一遍，取相邻两帧时间差的中位数。
    var framesPerSecond: Double?
    var notes: [String] = []
    var failure: String?

    /// 分数最高、且不是工具类画面（录屏/文档）的那一帧。
    var coverFrame: VideoKeyFrame? {
        let usable = keyFrames.filter { !$0.isUtility && $0.score.isFinite }
        return (usable.isEmpty ? keyFrames : usable).max { $0.score < $1.score }
    }
}

/// 用 `VideoProcessor` 做逐帧分析：每帧算美学分，挑出最适合当封面的一帧；
/// 顺带给出建议的帧率（全流遍历一次，统计相邻帧时间差）。
enum VideoAnalyzer {
    static func analyze(
        url: URL,
        cadence: Double?
    ) async -> VideoReport {
        var failure: String?
        var isDirectory: ObjCBool = false
        // 先看扩展名：不支持的类型不该被说成“找不到文件”。
        if !url.pathExtension.isEmpty,
           !ImageScanner.videoExtensions.contains(url.pathExtension.lowercased()) {
            failure = "不支持的视频格式 .\(url.pathExtension)（支持 mov / mp4 / m4v）"
        }
        if !FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory) {
            failure = failure ?? "找不到视频文件：\(url.path)"
        } else if isDirectory.boolValue {
            failure = "这是一个文件夹，不是视频：\(url.path)"
        }
        if let failure {
            var report = VideoReport(url: url.path, duration: 0, frames: 0, keyFrames: [])
            report.failure = failure
            return report
        }

        if #available(macOS 15.0, *) {
            return await analyzeModern(url: url, cadence: cadence)
        }
        var report = VideoReport(url: url.path, duration: 0, frames: 0, keyFrames: [])
        report.failure = "VideoProcessor 需要 macOS 15 或更新版本"
        return report
    }

    @available(macOS 15.0, *)
    private static func analyzeModern(url: URL, cadence: Double?) async -> VideoReport {
        var report = VideoReport(url: url.path, duration: 0, frames: 0, keyFrames: [])

        let asset = AVURLAsset(url: url)
        if let duration = try? await asset.load(.duration) {
            report.duration = max(0, duration.seconds)
        }

        let step: VideoProcessor.Cadence = cadence.map {
            $0 > 0 ? .timeInterval(CMTime(seconds: 1 / $0, preferredTimescale: 600)) : .frameInterval(1)
        } ?? .timeInterval(CMTime(value: 1, timescale: 2))

        let processor = VideoProcessor(url)
        do {
            let stream = try await processor.addRequest(
                CalculateImageAestheticsScoresRequest(),
                cadence: step
            )
            processor.startAnalysis()
            for try await observation in stream {
                report.frames += 1
                guard let time = observation.timeRange?.start.seconds else { continue }
                report.keyFrames.append(
                    VideoKeyFrame(
                        seconds: (time * 100).rounded() / 100,
                        score: Double(observation.overallScore),
                        isUtility: observation.isUtility
                    )
                )
            }
        } catch {
            if report.frames == 0 {
                report.failure = "无法分析视频：\(describe(error)) [\(String(reflecting: type(of: error)))]"
            } else {
                report.failure = "视频分析中断：\(describe(error))"
            }
        }
        await processor.cancel()

        // 稀疏抽样时不必再全流跑一遍来秒帧率，直接按抽样间隔反推。
        if let cadence, cadence > 0 {
            report.framesPerSecond = nil
            report.notes.append("按每秒 \(cadence) 帧抽样；源帧率未测量")
        } else {
            report.framesPerSecond = await measureFPS(url: url)
        }
        if report.failure != nil {
            return report
        }
        if report.keyFrames.isEmpty {
            report.failure = "没有取到任何帧"
        }
        return report
    }

    private static func describe(_ error: any Error) -> String {
        if let vision = error as? VisionError {
            return "\(vision)"
        }
        return error.localizedDescription
    }

    /// VideoProcessor 不直接给出源视频帧率，所以用一次逐帧遍历统计相邻帧的时间差。
    @available(macOS 15.0, *)
    private static func measureFPS(url: URL) async -> Double? {
        let processor = VideoProcessor(url)
        var previous: Double?
        var gaps: [Double] = []
        do {
            let stream = try await processor.addRequest(
                CalculateImageAestheticsScoresRequest(),
                cadence: .frameInterval(1)
            )
            processor.startAnalysis()
            for try await observation in stream {
                guard let time = observation.timeRange?.start.seconds else { continue }
                if let previous, gaps.count < 600 {
                    gaps.append(time - previous)
                }
                previous = time
            }
        } catch {
            await processor.cancel()
            return nil
        }
        await processor.cancel()

        let positive = gaps.filter { $0 > 0 }.sorted()
        guard !positive.isEmpty else { return nil }
        let median = positive[positive.count / 2]
        return median > 0 ? (1 / median * 100).rounded() / 100 : nil
    }
}
