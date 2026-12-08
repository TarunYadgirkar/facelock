import Accelerate
import CoreGraphics
import FaceLockCore
import FaceLockVision
import Foundation

/// Puts a 250x250 LFW image where a face sits in a 640x480 camera frame after the 2x downscale:
/// 240x240 at x = 40 inside the 320x240 detector input, on grey 90. The crop is warped from the
/// original 250x250 pixels. This is the framing N2 measured, so the numbers compare directly.
final class LFWFramer {
    static let side = 250
    static let offsetX = 40.0
    static let scale = 240.0 / 250.0

    let pipeline: FacePipeline
    let full = BGRABuffer(width: LFWFramer.side, height: LFWFramer.side)
    private let fullContext: CGContext

    init(pipeline: FacePipeline) {
        self.pipeline = pipeline
        fullContext = full.context()
    }

    func prepare(_ img: CGImage) {
        let w = FaceDetector.inputWidth, h = FaceDetector.inputHeight
        pipeline.detector.withInput { v in
            let small = CGContext(data: v.data, width: w, height: h, bitsPerComponent: 8, bytesPerRow: v.rowBytes,
                                  space: CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)!
            small.interpolationQuality = .high
            small.setFillColor(gray: 90 / 255, alpha: 1)
            small.fill(CGRect(x: 0, y: 0, width: w, height: h))
            small.draw(img, in: CGRect(x: Self.offsetX, y: 0, width: 240, height: 240))
        }
        fullContext.draw(img, in: CGRect(x: 0, y: 0, width: Self.side, height: Self.side))
    }

    func toSource(_ p: Point2D) -> Point2D {
        Point2D((p.x / 2 - Self.offsetX) / Self.scale, p.y / 2 / Self.scale)
    }

    func analyze(recognition: RecognitionContext?, options: AnalysisOptions) throws -> FrameAnalysis {
        try full.withVImage { try pipeline.analyzePrepared(source: $0, toSource: toSource, recognition: recognition, options: options) }
    }
}

/// The stored-image camera's 640x480 frame of one image, for runtime-path measurements.
/// The stored image as a camera frame. A frame of another shape holds the same 640x480 scene in
/// its centred 4:3 part, as a camera of that shape would deliver it.
func cameraFrame(_ url: URL, size: FrameSize = CaptureFormat.target) throws -> BGRABuffer {
    let b = BGRABuffer(width: size.width, height: size.height)
    b.fill(gray: 90)
    let img = try ImageFile.load(url), crop = CaptureFormat.crop(size)
    let s = min(Double(crop.width) / Double(img.width), Double(crop.height) / Double(img.height))
    let w = Double(img.width) * s, h = Double(img.height) * s
    b.context().draw(img, in: CGRect(x: (Double(size.width) - w) / 2, y: (Double(size.height) - h) / 2, width: w, height: h))
    return b
}

func frameSize(_ text: String) throws -> FrameSize {
    let p = text.split(separator: "x").compactMap { Int($0) }
    guard p.count == 2, p[0] >= 64, p[1] >= 64, p[0] <= 4096, p[1] <= 4096 else { throw BenchError("--frame takes WIDTHxHEIGHT, e.g. 854x480") }
    return FrameSize(width: p[0], height: p[1])
}
