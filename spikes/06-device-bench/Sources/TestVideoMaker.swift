// 现场生成测试视频，不往仓库里放二进制文件。
// 30 秒、1280×720、H.264、约 8 Mbit/s，文件约 30 MB；画面中央是大号的秒数，底部是进度条，
// 拖动之后看画面上的秒数是否与进度条位置一致，就知道分段请求是否取对了数据。
// 背景是逐帧变化的噪点，让编码器没法靠帧间预测压缩，文件才够大，播放器必须分段取数据。
// 索引（moov）放在文件尾部，与相机拍的文件一样：播放器一开始就得用分段请求去取文件末尾。
import AVFoundation
import CoreText
import UIKit

enum TestVideoMaker {
    struct Spec {
        var seconds = 30
        var fps = 30
        var width = 1280
        var height = 720
        var bitRate = 8_000_000
    }

    static let fileName = "bench-video-v1.mp4"

    static var url: URL {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent(fileName)
    }

    static var exists: Bool {
        ((try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? NSNumber)?.int64Value ?? 0) > 0
    }

    static var fileSize: Int64 {
        (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? NSNumber)?.int64Value ?? 0
    }

    /// progress 在后台队列上回调，取值 0…1
    static func make(spec: Spec = Spec(), progress: @escaping @Sendable (Double) -> Void) async throws {
        let target = url
        try? FileManager.default.removeItem(at: target)
        let partial = target.appendingPathExtension("partial")
        try? FileManager.default.removeItem(at: partial)

        let writer = try AVAssetWriter(outputURL: partial, fileType: .mp4)
        writer.shouldOptimizeForNetworkUse = false
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: spec.width,
            AVVideoHeightKey: spec.height,
            AVVideoCompressionPropertiesKey: [
                AVVideoAverageBitRateKey: spec.bitRate,
                AVVideoMaxKeyFrameIntervalKey: spec.fps,
                AVVideoProfileLevelKey: AVVideoProfileLevelH264HighAutoLevel,
            ] as [String: Any],
        ])
        input.expectsMediaDataInRealTime = false
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: spec.width,
            kCVPixelBufferHeightKey as String: spec.height,
        ])
        writer.add(input)
        guard writer.startWriting() else { throw writer.error ?? VideoError.cannotStart }
        writer.startSession(atSourceTime: .zero)

        let painter = FramePainter(spec: spec)
        let totalFrames = spec.seconds * spec.fps
        let queue = DispatchQueue(label: "test-video-writer")

        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            var frame = 0
            var done = false
            input.requestMediaDataWhenReady(on: queue) {
                guard !done else { return }
                while input.isReadyForMoreMediaData && frame < totalFrames {
                    guard let pool = adaptor.pixelBufferPool else { break }
                    var buffer: CVPixelBuffer?
                    CVPixelBufferPoolCreatePixelBuffer(nil, pool, &buffer)
                    guard let buffer else { break }
                    painter.paint(frame: frame, into: buffer)
                    let time = CMTime(value: CMTimeValue(frame), timescale: CMTimeScale(spec.fps))
                    guard adaptor.append(buffer, withPresentationTime: time) else {
                        done = true
                        input.markAsFinished()
                        writer.cancelWriting()
                        continuation.resume(throwing: writer.error ?? VideoError.appendFailed)
                        return
                    }
                    frame += 1
                    if frame % spec.fps == 0 { progress(Double(frame) / Double(totalFrames)) }
                }
                if frame >= totalFrames {
                    done = true
                    input.markAsFinished()
                    writer.finishWriting {
                        if writer.status == .completed {
                            continuation.resume()
                        } else {
                            continuation.resume(throwing: writer.error ?? VideoError.finishFailed)
                        }
                    }
                }
            }
        }
        try FileManager.default.moveItem(at: partial, to: target)
    }

    enum VideoError: LocalizedError {
        case cannotStart, appendFailed, finishFailed

        var errorDescription: String? {
            switch self {
            case .cannotStart: return "无法开始写视频"
            case .appendFailed: return "写入视频帧失败"
            case .finishFailed: return "视频收尾失败"
            }
        }
    }
}

/// 画一帧：噪点背景 + 秒数 + 进度条。
private final class FramePainter {
    private let spec: TestVideoMaker.Spec
    private let noise: [UInt8]
    private let rowBytes: Int
    private let font: CTFont

    init(spec: TestVideoMaker.Spec) {
        self.spec = spec
        rowBytes = spec.width * 4
        // 两帧大小的灰色噪点，逐帧取不同的偏移
        var generator = XorShift(seed: 0x9E37_79B9_7F4A_7C15)
        let pixels = spec.width * spec.height * 2
        var bytes = [UInt8](repeating: 255, count: pixels * 4)
        for p in 0..<pixels {
            let value = UInt8(35 + generator.next() % 60)
            bytes[p * 4] = value
            bytes[p * 4 + 1] = value
            bytes[p * 4 + 2] = value
        }
        noise = bytes
        font = UIFont.monospacedDigitSystemFont(ofSize: CGFloat(spec.height) / 5, weight: .bold) as CTFont
    }

    func paint(frame: Int, into buffer: CVPixelBuffer) {
        CVPixelBufferLockBaseAddress(buffer, [])
        defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
        guard let base = CVPixelBufferGetBaseAddress(buffer) else { return }
        let bytesPerRow = CVPixelBufferGetBytesPerRow(buffer)
        let width = spec.width
        let height = spec.height

        let maxOffsetPixels = noise.count / 4 - width * height
        let offset = ((frame &* 104_729) % maxOffsetPixels) * 4
        noise.withUnsafeBytes { source in
            for row in 0..<height {
                memcpy(base + row * bytesPerRow, source.baseAddress! + offset + row * rowBytes, rowBytes)
            }
        }

        guard let context = CGContext(data: base, width: width, height: height, bitsPerComponent: 8,
                                      bytesPerRow: bytesPerRow, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
        else { return }

        let seconds = Double(frame) / Double(spec.fps)
        let duration = Double(spec.seconds)
        let label = String(format: "%04.1f 秒", seconds)
        let attributed = NSAttributedString(string: label, attributes: [
            NSAttributedString.Key(kCTFontAttributeName as String): font,
            NSAttributedString.Key(kCTForegroundColorAttributeName as String): UIColor.white.cgColor,
        ])
        let line = CTLineCreateWithAttributedString(attributed)
        let bounds = CTLineGetBoundsWithOptions(line, [])
        let origin = CGPoint(x: (CGFloat(width) - bounds.width) / 2 - bounds.minX,
                             y: (CGFloat(height) - bounds.height) / 2 - bounds.minY)
        let backing = CGRect(x: origin.x + bounds.minX - 40, y: origin.y + bounds.minY - 24,
                             width: bounds.width + 80, height: bounds.height + 48)
        context.setFillColor(UIColor(white: 0, alpha: 0.65).cgColor)
        context.addPath(CGPath(roundedRect: backing, cornerWidth: 28, cornerHeight: 28, transform: nil))
        context.fillPath()
        context.textPosition = origin
        CTLineDraw(line, context)

        // 进度条（CoreGraphics 的原点在左下角）
        context.setFillColor(UIColor.systemOrange.cgColor)
        context.fill(CGRect(x: 0, y: 0, width: CGFloat(width) * CGFloat(seconds / duration), height: 28))
    }
}

private struct XorShift {
    var state: UInt64
    init(seed: UInt64) { state = seed }
    mutating func next() -> Int {
        state ^= state << 13
        state ^= state >> 7
        state ^= state << 17
        return Int(truncatingIfNeeded: state & 0x7FFF_FFFF)
    }
}
