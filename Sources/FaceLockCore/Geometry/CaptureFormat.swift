import Foundation

/// One capture format a camera offers: its size and the highest frame rate of each rate range.
public struct CameraFormat: Equatable, Sendable {
    public let width: Int
    public let height: Int
    public let frameRates: [Double]

    public init(width: Int, height: Int, frameRates: [Double]) {
        self.width = width
        self.height = height
        self.frameRates = frameRates
    }

    public var size: FrameSize { FrameSize(width: width, height: height) }
    var maxRate: Double { frameRates.max() ?? 0 }
}

/// Which format the camera is asked for, so a face reaches the detector with at least the pixels
/// it was enrolled with (640x480, 4:3).
public enum CaptureFormat {
    public static let target = FrameSize(width: 640, height: 480)
    /// Asked of the capture output. It scales a frame to fit inside this without changing its shape
    /// (asking 640x480 of a 16:9 stream gave 640x360), so 4:3 arrives as 640x480 and 16:9 as 853x480.
    public static let outputBox = FrameSize(width: 854, height: 480)
    /// A format slower than this cannot fill a 1.5 s window.
    public static let minRate = 15.0

    public struct Choice: Equatable, Sendable {
        /// Index into the list given to `choose`.
        public let index: Int
        public let format: CameraFormat
        /// The centred 4:3 part of the delivered frame: what the detector sees of this format.
        public let crop: FrameSize
        /// The crop is smaller than 640x480: the detector sees an enlarged face. Logged, never hidden.
        public var upscales: Bool { crop.height < target.height }
    }

    /// The largest centred 4:3 region of a frame.
    public static func crop(_ s: FrameSize) -> FrameSize {
        s.width * 3 >= s.height * 4 ? FrameSize(width: s.height * 4 / 3, height: s.height)
            : FrameSize(width: s.width, height: s.width * 3 / 4)
    }

    /// 640x480 itself when the camera has it; otherwise the smallest format that still gives the
    /// detector 480 rows once delivered and cropped; otherwise the one that gives it the most,
    /// which upscales. Portrait and square formats lose rows to the crop, so they come last.
    public static func choose(_ formats: [CameraFormat]) -> Choice? {
        let usable = formats.enumerated().filter { $0.element.maxRate >= minRate && $0.element.width > 0 && $0.element.height > 0 }
        func choice(_ c: (offset: Int, element: CameraFormat)) -> Choice {
            Choice(index: c.offset, format: c.element, crop: seen(c.element))
        }
        func seen(_ f: CameraFormat) -> FrameSize { crop(delivered(source: f.size)) }
        // Of two formats of one size, the one that tops out lower (30, not 60) costs less.
        func cheaper(_ a: (offset: Int, element: CameraFormat), _ b: (offset: Int, element: CameraFormat)) -> Bool {
            let (x, y) = (a.element, b.element)
            return (x.width * x.height, x.maxRate, a.offset) < (y.width * y.height, y.maxRate, b.offset)
        }
        if let exact = usable.filter({ $0.element.size == target }).min(by: cheaper) { return choice(exact) }
        if let larger = usable.filter({ seen($0.element).height >= target.height }).min(by: cheaper) { return choice(larger) }
        return usable.max { seen($0.element).height < seen($1.element).height }.map(choice)
    }

    /// What the capture output delivers for a `source` stream: the largest size of the same shape
    /// that fits `box`, and never larger than the source.
    public static func delivered(source s: FrameSize, box: FrameSize = outputBox) -> FrameSize {
        guard s.width > 0, s.height > 0 else { return s }
        let scale = min(1, Double(box.width) / Double(s.width), Double(box.height) / Double(s.height))
        return FrameSize(width: Int((Double(s.width) * scale).rounded()), height: Int((Double(s.height) * scale).rounded()))
    }

    /// For the log: the format the camera is in, and the one FaceLock chose when they differ
    /// (another app holds the camera in its own format).
    public static func describe(active: FrameSize, chosen: Choice?) -> String {
        guard let chosen else { return active.text }
        let wanted = chosen.format.size
        return (active == wanted ? active.text : "\(active.text) wanted \(wanted.text)") + (chosen.upscales ? " upscaled" : "")
    }
}
