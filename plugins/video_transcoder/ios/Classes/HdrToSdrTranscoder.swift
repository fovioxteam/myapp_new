import AVFoundation
import UIKit

public struct TranscodeError: Error {
    public let code: String
    public let message: String

    public init(code: String, message: String) {
        self.code = code
        self.message = message
    }
}

public enum TranscodeOutcome {
    case success(path: String, wasTranscoded: Bool)
    case failure(TranscodeError)
}

public class HdrToSdrTranscoder {
    public var progressHandler: ((Double) -> Void)?

    // ---- Настройки качества (подберите под себя) ----
    /// Максимум по длинной стороне кадра
    public var maxLongSide: CGFloat = 1280
    /// Целевой битрейт видео, бит/с (3 Мбит/с ≈ 22 МБ в минуту)
    public var targetVideoBitrate: Int = 3_000_000
    public var minVideoBitrate: Int = 800_000
    public var audioBitrate: Int = 128_000

    private let lock = NSLock()
    private var _cancelled = false
    private var isCancelled: Bool {
        get { lock.lock(); defer { lock.unlock() }; return _cancelled }
        set { lock.lock(); _cancelled = newValue; lock.unlock() }
    }

    public init() {}

    // MARK: - Public

    public func transcode(
        inputUrl: URL,
        outputUrl: URL,
        maxOriginalSizeBytes: Int64 = 15 * 1024 * 1024,
        completion: @escaping (TranscodeOutcome) -> Void
    ) {
        isCancelled = false

        let asset = AVURLAsset(url: inputUrl, options: [
            AVURLAssetPreferPreciseDurationAndTimingKey: true
        ])

        guard let videoTrack = asset.tracks(withMediaType: .video).first else {
            finish(.failure(TranscodeError(code: "NO_VIDEO_TRACK", message: "No video track")), completion)
            return
        }

        let isHdr = HdrDetector.isHdr(asset: asset)
        // Если размер не удалось прочитать, считаем файл большим, а не нулевым
        let inputSize = Self.fileSize(of: inputUrl)
        let inputIsH264 = Self.isH264(videoTrack)
        let size = videoTrack.naturalSize
        let longSide = max(size.width, size.height)

        // Отдаём оригинал только если он: не HDR, небольшой, H.264 и не больше 1080p
        let alreadyGood = !isHdr && inputSize <= maxOriginalSizeBytes && inputIsH264 && longSide <= 1920
        if alreadyGood {
            DispatchQueue.main.async {
                self.progressHandler?(1.0)
                completion(.success(path: inputUrl.path, wasTranscoded: false))
            }
            return
        }

        DispatchQueue.global(qos: .userInitiated).async {
            self.run(
                asset: asset,
                videoTrack: videoTrack,
                inputUrl: inputUrl,
                outputUrl: outputUrl,
                inputSize: inputSize,
                isHdr: isHdr,
                inputIsH264: inputIsH264,
                completion: completion
            )
        }
    }

    public func cancel() {
        isCancelled = true
    }

    // MARK: - Core

    private func run(
        asset: AVURLAsset,
        videoTrack: AVAssetTrack,
        inputUrl: URL,
        outputUrl: URL,
        inputSize: Int64,
        isHdr: Bool,
        inputIsH264: Bool,
        completion: @escaping (TranscodeOutcome) -> Void
    ) {
        try? FileManager.default.removeItem(at: outputUrl)

        do {
            let reader = try AVAssetReader(asset: asset)
            let writer = try AVAssetWriter(outputURL: outputUrl, fileType: .mp4)
            writer.shouldOptimizeForNetworkUse = true

            // --- Размер кадра (чётные числа, без увеличения) ---
            let natural = videoTrack.naturalSize
            let scale = min(1.0, maxLongSide / max(natural.width, natural.height))
            let outW = (Int(natural.width * scale) / 2) * 2
            let outH = (Int(natural.height * scale) / 2) * 2

            // --- Битрейт ---
            let srcRate = Int(videoTrack.estimatedDataRate)
            var bitrate = targetVideoBitrate
            if inputIsH264 && srcRate > 0 {
                bitrate = min(targetVideoBitrate, Int(Double(srcRate) * 0.8))
            }
            bitrate = max(bitrate, minVideoBitrate)

            let colorProps: [String: Any] = [
                AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_709_2,
                AVVideoTransferFunctionKey: AVVideoTransferFunction_ITU_R_709_2,
                AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_709_2
            ]

            // --- Видео: чтение (заодно приводим к SDR BT.709) ---
            let readerVideo = AVAssetReaderTrackOutput(track: videoTrack, outputSettings: [
                kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
                kCVPixelBufferWidthKey as String: outW,
                kCVPixelBufferHeightKey as String: outH,
                AVVideoColorPropertiesKey: colorProps
            ])
            guard reader.canAdd(readerVideo) else {
                throw TranscodeError(code: "READER_VIDEO", message: "Cannot add video output")
            }
            reader.add(readerVideo)

            // --- Видео: запись (H.264) ---
            let writerVideo = AVAssetWriterInput(mediaType: .video, outputSettings: [
                AVVideoCodecKey: AVVideoCodecType.h264,
                AVVideoWidthKey: outW,
                AVVideoHeightKey: outH,
                AVVideoColorPropertiesKey: colorProps,
                AVVideoCompressionPropertiesKey: [
                    AVVideoAverageBitRateKey: bitrate,
                    AVVideoProfileLevelKey: AVVideoProfileLevelH264HighAutoLevel,
                    AVVideoMaxKeyFrameIntervalKey: 60
                ]
            ])
            writerVideo.transform = videoTrack.preferredTransform // сохраняем ориентацию
            writerVideo.expectsMediaDataInRealTime = false
            guard writer.canAdd(writerVideo) else {
                throw TranscodeError(code: "WRITER_VIDEO", message: "Cannot add video input")
            }
            writer.add(writerVideo)

            // --- Аудио: декодируем в PCM и кодируем в AAC (надёжнее, чем passthrough) ---
            var readerAudio: AVAssetReaderTrackOutput?
            var writerAudio: AVAssetWriterInput?
            if let audioTrack = asset.tracks(withMediaType: .audio).first {
                let ro = AVAssetReaderTrackOutput(track: audioTrack, outputSettings: [
                    AVFormatIDKey: kAudioFormatLinearPCM
                ])
                let wi = AVAssetWriterInput(mediaType: .audio, outputSettings: [
                    AVFormatIDKey: kAudioFormatMPEG4AAC,
                    AVNumberOfChannelsKey: 2,
                    AVSampleRateKey: 44100,
                    AVEncoderBitRateKey: audioBitrate
                ])
                if reader.canAdd(ro) && writer.canAdd(wi) {
                    reader.add(ro)
                    writer.add(wi)
                    readerAudio = ro
                    writerAudio = wi
                }
            }

            guard reader.startReading() else {
                throw TranscodeError(code: "READ_START_FAILED",
                                     message: reader.error?.localizedDescription ?? "Reader failed to start")
            }
            guard writer.startWriting() else {
                throw TranscodeError(code: "WRITE_START_FAILED",
                                     message: writer.error?.localizedDescription ?? "Writer failed to start")
            }
            writer.startSession(atSourceTime: .zero)

            let duration = max(CMTimeGetSeconds(asset.duration), 0.001)
            var lastReported = 0.0
            let group = DispatchGroup()

            func pump(_ out: AVAssetReaderTrackOutput,
                      _ input: AVAssetWriterInput,
                      label: String,
                      reportsProgress: Bool) {
                group.enter()
                input.requestMediaDataWhenReady(on: DispatchQueue(label: label)) {
                    while input.isReadyForMoreMediaData {
                        if self.isCancelled {
                            input.markAsFinished()
                            group.leave()
                            return
                        }
                        guard let buffer = out.copyNextSampleBuffer() else {
                            input.markAsFinished()
                            group.leave()
                            return
                        }
                        if reportsProgress {
                            let pts = CMTimeGetSeconds(CMSampleBufferGetPresentationTimeStamp(buffer))
                            let p = max(0.0, min(pts / duration, 0.99))
                            if p - lastReported >= 0.01 {
                                lastReported = p
                                DispatchQueue.main.async { self.progressHandler?(p) }
                            }
                        }
                        if !input.append(buffer) {
                            input.markAsFinished()
                            group.leave()
                            return
                        }
                    }
                }
            }

            pump(readerVideo, writerVideo, label: "transcoder.video", reportsProgress: true)
            if let ro = readerAudio, let wi = writerAudio {
                pump(ro, wi, label: "transcoder.audio", reportsProgress: false)
            }

            group.notify(queue: .global(qos: .userInitiated)) {
                if self.isCancelled {
                    reader.cancelReading()
                    writer.cancelWriting()
                    try? FileManager.default.removeItem(at: outputUrl)
                    self.finish(.failure(TranscodeError(code: "CANCELLED", message: "Export cancelled")), completion)
                    return
                }

                if reader.status == .failed {
                    writer.cancelWriting()
                    try? FileManager.default.removeItem(at: outputUrl)
                    self.finish(.failure(TranscodeError(
                        code: "READ_FAILED",
                        message: reader.error?.localizedDescription ?? "Read failed")), completion)
                    return
                }

                writer.finishWriting {
                    guard writer.status == .completed else {
                        try? FileManager.default.removeItem(at: outputUrl)
                        self.finish(.failure(TranscodeError(
                            code: "EXPORT_FAILED",
                            message: writer.error?.localizedDescription ?? "Export failed")), completion)
                        return
                    }

                    // Результат не должен быть больше оригинала (кроме случаев HDR / HEVC,
                    // где перекодирование нужно ради совместимости)
                    let outSize = Self.fileSize(of: outputUrl)
                    if !isHdr && inputIsH264 && outSize >= inputSize {
                        try? FileManager.default.removeItem(at: outputUrl)
                        DispatchQueue.main.async {
                            self.progressHandler?(1.0)
                            completion(.success(path: inputUrl.path, wasTranscoded: false))
                        }
                        return
                    }

                    DispatchQueue.main.async {
                        self.progressHandler?(1.0)
                        completion(.success(path: outputUrl.path, wasTranscoded: true))
                    }
                }
            }
        } catch let e as TranscodeError {
            finish(.failure(e), completion)
        } catch {
            finish(.failure(TranscodeError(code: "EXPORT_FAILED", message: error.localizedDescription)), completion)
        }
    }

    // MARK: - Helpers

    private func finish(_ outcome: TranscodeOutcome, _ completion: @escaping (TranscodeOutcome) -> Void) {
        DispatchQueue.main.async { completion(outcome) }
    }

    /// Размер файла; если прочитать не удалось, возвращаем максимум (считаем файл большим)
    private static func fileSize(of url: URL) -> Int64 {
        if let s = (try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize {
            return Int64(s)
        }
        return Int64.max
    }

    private static func isH264(_ track: AVAssetTrack) -> Bool {
        guard let item = track.formatDescriptions.first else { return false }
        let desc = item as! CMFormatDescription
        return CMFormatDescriptionGetMediaSubType(desc) == kCMVideoCodecType_H264
    }
}

// ============================================================
// HDR DETECTOR (без изменений)
// ============================================================

public enum HdrDetector {
    public static func isHdr(asset: AVAsset) -> Bool {
        guard let videoTrack = asset.tracks(withMediaType: .video).first else {
            return false
        }

        for item in videoTrack.formatDescriptions {
            let desc = item as! CMFormatDescription

            if let transferFunction = CMFormatDescriptionGetExtension(
                desc,
                extensionKey: kCMFormatDescriptionExtension_TransferFunction
            ) as? String {
                if transferFunction == (kCMFormatDescriptionTransferFunction_ITU_R_2100_HLG as String) ||
                   transferFunction == (kCMFormatDescriptionTransferFunction_SMPTE_ST_2084_PQ as String) {
                    return true
                }
            }

            if let primaries = CMFormatDescriptionGetExtension(
                desc,
                extensionKey: kCMFormatDescriptionExtension_ColorPrimaries
            ) as? String {
                if primaries == (kCMFormatDescriptionColorPrimaries_ITU_R_2020 as String) {
                    return true
                }
            }
        }

        for track in asset.tracks {
            for item in track.formatDescriptions {
                let desc = item as! CMFormatDescription
                if let extensions = CMFormatDescriptionGetExtensions(desc) as? [String: Any] {
                    if extensions["DolbyVisionConfiguration"] != nil {
                        return true
                    }
                }
            }
        }

        return false
    }
}