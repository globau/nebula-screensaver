import AVFoundation
import CoreVideo
import Metal

struct RecordSettings {
    var seed: UInt64
    var duration: Double
    var width: Int
    var height: Int
    var scale: Float
}

// renders the flight from its start at the saver's frame rate, encoded as hevc, at an even width
// and height; progress gets each whole percentage once
func recordVideo(_ settings: RecordSettings, to url: URL, progress: (Int) -> Void) throws {
    guard let context = MetalContext.shared else { throw SetupError("metal unavailable") }
    let renderer = Renderer(context: context, seed: settings.seed)
    renderer.resize(width: settings.width, height: settings.height, pixelScale: settings.scale)
    let descriptor = MTLTextureDescriptor.texture2DDescriptor(
        pixelFormat: Tuning.colourFormat, width: settings.width, height: settings.height, mipmapped: false)
    descriptor.usage = [.renderTarget]
    descriptor.storageMode = .shared
    guard renderer.hasRenderTargets, let target = context.device.makeTexture(descriptor: descriptor) else {
        throw SetupError("recording setup failed")
    }

    if FileManager.default.fileExists(atPath: url.path) { try FileManager.default.removeItem(at: url) }
    let writer = try AVAssetWriter(outputURL: url, fileType: url.pathExtension.lowercased() == "mp4" ? .mp4 : .mov)
    let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
        AVVideoCodecKey: AVVideoCodecType.hevc,
        AVVideoWidthKey: settings.width,
        AVVideoHeightKey: settings.height,
        AVVideoColorPropertiesKey: [
            AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_709_2,
            AVVideoTransferFunctionKey: AVVideoTransferFunction_ITU_R_709_2,
            AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_709_2,
        ],
        AVVideoCompressionPropertiesKey: [AVVideoQualityKey: 0.9],
    ])
    input.expectsMediaDataInRealTime = false
    let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
        kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
        kCVPixelBufferWidthKey as String: settings.width,
        kCVPixelBufferHeightKey as String: settings.height,
    ])
    writer.add(input)
    guard writer.startWriting() else { throw writer.error ?? SetupError("video writer failed to start") }
    writer.startSession(atSourceTime: .zero)

    let rate = Double(Tuning.frameRate)
    let frames = Int((settings.duration * rate).rounded())
    var reported = -1
    for index in 0..<frames {
        renderer.advance(by: 1 / rate)
        guard let buffer = context.queue.makeCommandBuffer() else { throw SetupError("command buffer failed") }
        renderer.encode(into: buffer, target: target)
        buffer.commit()
        buffer.waitUntilCompleted()
        if let error = buffer.error { throw error }

        while !input.isReadyForMoreMediaData {
            guard writer.status == .writing else { throw writer.error ?? SetupError("video writer stopped") }
            Thread.sleep(forTimeInterval: 0.002)
        }
        var pixels: CVPixelBuffer?
        guard let pool = adaptor.pixelBufferPool,
              CVPixelBufferPoolCreatePixelBuffer(nil, pool, &pixels) == kCVReturnSuccess, let pixels else {
            throw SetupError("pixel buffer allocation failed")
        }
        CVPixelBufferLockBaseAddress(pixels, [])
        if let base = CVPixelBufferGetBaseAddress(pixels) {
            target.getBytes(base, bytesPerRow: CVPixelBufferGetBytesPerRow(pixels),
                            from: MTLRegionMake2D(0, 0, settings.width, settings.height), mipmapLevel: 0)
        }
        CVPixelBufferUnlockBaseAddress(pixels, [])
        guard adaptor.append(pixels, withPresentationTime: CMTime(value: CMTimeValue(index), timescale: CMTimeScale(rate))) else {
            throw writer.error ?? SetupError("video frame append failed")
        }

        let percent = (index + 1) * 100 / frames
        if percent != reported {
            reported = percent
            progress(percent)
        }
    }
    input.markAsFinished()
    let finished = DispatchSemaphore(value: 0)
    writer.finishWriting { finished.signal() }
    finished.wait()
    guard writer.status == .completed else { throw writer.error ?? SetupError("video writer failed to finish") }
}
