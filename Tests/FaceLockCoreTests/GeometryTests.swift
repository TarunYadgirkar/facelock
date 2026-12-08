import FaceLockCore
import Foundation
import Testing

@Suite("Quality gate")
struct QualityGateTests {
    func flags(_ f: DetectedFace) -> QualityFlags {
        QualityGate.geometryFlags(QualityGate.metrics(f, frameWidth: 640, frameHeight: 480))
    }

    @Test("a frontal face of normal size passes")
    func frontal() {
        #expect(flags(frontalFace()).passes)
    }

    @Test("synthetic landmark sets fail the matching check", arguments: [
        (frontalFace(iod: 20), QualityFlags.tooSmall),
        (frontalFace(roll: 30), .tilted),
        (frontalFace(roll: -30), .tilted),
        (frontalFace(yaw: 0.6), .turned),
        (frontalFace(yaw: -0.6), .turned),
        (frontalFace(x: 1), .cutOff),
        (frontalFace(x: 530), .cutOff),
    ])
    func failures(_ f: DetectedFace, _ expected: QualityFlags) {
        #expect(flags(f).contains(expected))
    }

    @Test("roll and yaw just inside the limits pass")
    func limits() {
        #expect(flags(frontalFace(roll: 24)).passes)
        #expect(flags(frontalFace(yaw: 0.34)).passes)
        #expect(flags(frontalFace(iod: 28)).passes)
    }

    @Test("dark and blurry crops fail; no blur check before enrollment sets a floor")
    func cropChecks() {
        #expect(QualityGate.cropFlags(faceLuma: 39, sharpness: 100, sharpnessFloor: nil) == .dark)
        #expect(QualityGate.cropFlags(faceLuma: 120, sharpness: 10, sharpnessFloor: 20) == .blurry)
        #expect(QualityGate.cropFlags(faceLuma: 120, sharpness: 10, sharpnessFloor: nil).passes)
        #expect(QualityGate.sharpnessFloor(enrollmentP5: 80) == 80 * QualityThresholds.standard.sharpnessFraction)
    }

    @Test("Umeyama maps the template onto itself and recovers a known similarity")
    func umeyama() {
        let id = SimilarityTransform.estimate(from: ArcFaceTemplate.points, to: ArcFaceTemplate.points)!
        #expect(abs(id.a - 1) < 1e-9 && abs(id.b) < 1e-9 && abs(id.tx) < 1e-9)
        let known = SimilarityTransform(a: 0.5 * cos(0.2), b: 0.5 * sin(0.2), tx: 12, ty: -7)
        let src = ArcFaceTemplate.points.map { Point2D($0.x * 3 + 100, $0.y * 3 + 50) }
        let dst = src.map(known.apply)
        let fit = SimilarityTransform.estimate(from: src, to: dst)!
        #expect(abs(fit.a - known.a) < 1e-9 && abs(fit.b - known.b) < 1e-9)
        #expect(abs(fit.tx - known.tx) < 1e-6 && abs(fit.ty - known.ty) < 1e-6)
    }

    @Test("NMS keeps the best of overlapping boxes")
    func nms() {
        let a = frontalFace(), b = DetectedFace(box: a.box, landmarks: a.landmarks, score: 0.9)
        let c = frontalFace(x: 20, y: 20, iod: 30)
        let kept = NonMaximumSuppression.apply([b, a, c], iouThreshold: 0.3)
        #expect(kept.count == 2)
        #expect(kept[0].score == 0.95)
    }
}

@Suite("Still face")
struct StillFaceTests {
    func series(count: Int, every seconds: Double, jitter: Double = 0, scale: Double = 0) -> StillFaceDetector {
        (0..<count).reduce(StillFaceDetector()) { d, i in
            let f = frontalFace(x: 260 + jitter * Double(i % 2 == 0 ? 1 : -1), iod: 60 * (1 + scale * Double(i % 2)))
            return d.adding(StillFaceSample(at: t0.addingTimeInterval(Double(i) * seconds), landmarks: f.landmarks,
                                            boxWidth: f.box.width))
        }
    }

    @Test("a static face over 6 checks and 3 minutes is flagged")
    func staticFlagged() {
        #expect(series(count: 6, every: 36).isFlagged)
    }

    @Test("not flagged with jitter, scale change, too few checks or too short a span")
    func notFlagged() {
        #expect(!series(count: 6, every: 36, jitter: 2).isFlagged)
        #expect(!series(count: 6, every: 36, scale: 0.02).isFlagged)
        #expect(!series(count: 5, every: 60).isFlagged)
        #expect(!series(count: 6, every: 30).isFlagged)
    }

    @Test("small sensor noise under 1.5 px RMS still counts as still")
    func noise() {
        #expect(series(count: 6, every: 40, jitter: 1).isFlagged)
    }

    @Test("head-turn challenge needs a 0.15 yaw change")
    func headTurn() {
        #expect(HeadTurnChallenge.passed(yawRange: 0.16))
        #expect(!HeadTurnChallenge.passed(yawRange: 0.1))
        #expect(!HeadTurnChallenge.passed(yawRange: nil))
    }
}

@Suite("Window pacing")
struct WindowGateTests {
    @Test("frames are discarded until exposure settles, capped at 0.6 s after the first frame")
    func settle() {
        var g = WindowGate(policy: .regular, startedAt: 0)
        var a: WindowGate.Action
        (g, a) = g.next(frameAt: 0.03, exposureSettled: false, luma: 100)
        #expect(a == .discard)
        (g, a) = g.next(frameAt: 0.2, exposureSettled: true, luma: 20)
        #expect(a == .discard)
        (g, a) = g.next(frameAt: 0.3, exposureSettled: true, luma: 90)
        #expect(a == .process)
        #expect(g.settledAt == 0.3)

        var capped = WindowGate(policy: .regular, startedAt: 0)
        (capped, a) = capped.next(frameAt: 0.05, exposureSettled: false, luma: 5)
        #expect(a == .discard)
        (capped, a) = capped.next(frameAt: 0.66, exposureSettled: false, luma: 5)
        #expect(a == .process)
    }

    @Test("processed frames are at least 100 ms apart and stop at 6")
    func spacingAndCap() {
        var g = WindowGate(policy: .regular, startedAt: 0)
        var processed = 0
        var t = 0.0
        var a = WindowGate.Action.discard
        while a != .finish {
            t += 1.0 / 30
            (g, a) = g.next(frameAt: t, exposureSettled: true, luma: 100)
            if a == .process { processed += 1 }
        }
        #expect(processed == 6)
        #expect(t < 0.8)
    }

    @Test("a check closes 1.5 s after settling; a countdown counts from its start")
    func deadlines() {
        var g = WindowGate(policy: .regular, startedAt: 10)
        (g, _) = g.next(frameAt: 10.4, exposureSettled: true, luma: 100)
        #expect(abs(g.deadline - 11.9) < 1e-9)
        let c = WindowGate(policy: .countdown(seconds: 10), startedAt: 10)
        #expect(c.deadline == 20)
        #expect(WindowPolicy.countdown(seconds: 10).minFrameSpacing == 0.25)
        #expect(abs(WindowPolicy.recheck.maxOnTime - 2.6) < 1e-9)
    }

    @Test("early accept on the first owner frame")
    func earlyAccept() {
        let t = Thresholds(accept: 0.5)
        let owner = FrameObservation(faces: [observation(score: MatchScore(union: 0.8, anchor: 0.8))])
        let acc = WindowAccumulator(policy: .regular, thresholds: t).adding(owner)
        #expect(acc.shouldStop)
        #expect(acc.verdict == .owner)
        #expect(acc.summary(timing: .zero).owner != nil)
        let countdown = WindowAccumulator(policy: .countdown(seconds: 10), thresholds: t)
            .adding(FrameObservation(faces: [observation(score: MatchScore(union: 0.3, anchor: 0.3))]))
        #expect(!countdown.shouldStop)
        #expect(countdown.verdict == .unclear)
        #expect(countdown.adding(owner).shouldStop)
    }
}

/// Format lists read from the cameras of a MacBook Pro (M5 Pro, macOS 27.2) on 2026-12-08.
@Suite("Capture format")
struct CaptureFormatTests {
    static func f(_ w: Int, _ h: Int, _ rates: Double...) -> CameraFormat { CameraFormat(width: w, height: h, frameRates: rates) }
    static let builtIn = [f(640, 480, 30), f(1280, 720, 30), f(1760, 1328, 30), f(1328, 1760, 30), f(1552, 1552, 30),
                          f(1920, 1080, 30), f(1080, 1920, 30)]
    static let continuity = [f(640, 480, 30), f(640, 480, 60), f(1280, 720, 30), f(1280, 720, 60), f(1920, 1080, 30),
                             f(1920, 1080, 60), f(1920, 1440, 30), f(1920, 1440, 60)]
    static let deskView = [f(1920, 1440, 30)]

    @Test("a camera with 640x480 gets it: the built-in camera, and Continuity Camera at 30 fps, not 60")
    func exactFormat() throws {
        let b = try #require(CaptureFormat.choose(Self.builtIn))
        #expect(b.index == 0 && b.crop == CaptureFormat.target && !b.upscales)
        let c = try #require(CaptureFormat.choose(Self.continuity))
        #expect(c.index == 0 && c.format.frameRates == [30])
        #expect(CaptureFormat.choose(Self.continuity.reversed())?.format == Self.f(640, 480, 30))
    }

    @Test("no 640x480: the smallest format that still gives the detector 480 rows, cropped and scaled down")
    func smallestLarger() throws {
        let wide = try #require(CaptureFormat.choose(Array(Self.builtIn.dropFirst())))
        #expect(wide.format.size == FrameSize(width: 1280, height: 720) && wide.crop == CaptureFormat.target)
        #expect(!wide.upscales)
        let desk = try #require(CaptureFormat.choose(Self.deskView))
        #expect(desk.crop == CaptureFormat.target && !desk.upscales)
        // Square and portrait streams reach the detector with fewer than 480 rows: taken last, and marked.
        let tall = try #require(CaptureFormat.choose([Self.f(1552, 1552, 30), Self.f(1328, 1760, 30)]))
        #expect(tall.format.size == FrameSize(width: 1552, height: 1552) && tall.crop.height == 360 && tall.upscales)
        // 848x480 beats 800x600 on pixels and still gives 480 rows; 640x360 cannot.
        let odd = try #require(CaptureFormat.choose([Self.f(640, 360, 30), Self.f(800, 600, 30), Self.f(848, 480, 30)]))
        #expect(odd.format.size == FrameSize(width: 848, height: 480) && odd.crop == CaptureFormat.target)
    }

    @Test("only small or slow formats: the largest crop, marked as upscaled; nothing usable gives no choice")
    func upscaleIsNeverSilent() throws {
        let small = try #require(CaptureFormat.choose([Self.f(320, 240, 30), Self.f(640, 360, 30), Self.f(1920, 1080, 5)]))
        #expect(small.format.size == FrameSize(width: 640, height: 360) && small.upscales)
        #expect(CaptureFormat.describe(active: small.format.size, chosen: small) == "640x360 upscaled")
        #expect(CaptureFormat.choose([Self.f(1920, 1080, 5)]) == nil)
        #expect(CaptureFormat.choose([]) == nil)
    }

    @Test("the built-in camera left at 1920x1080 by another app: asking 640x480 gave 640x360, the box gives 853x480")
    func deliveredFrame() {
        let left = FrameSize(width: 1920, height: 1080)
        #expect(CaptureFormat.delivered(source: left, box: CaptureFormat.target) == FrameSize(width: 640, height: 360))
        let now = CaptureFormat.delivered(source: left)
        #expect(now == FrameSize(width: 853, height: 480) && CaptureFormat.crop(now) == CaptureFormat.target)
        for format in Self.builtIn + Self.continuity + Self.deskView where format.width * 3 >= format.height * 4 {
            #expect(CaptureFormat.crop(CaptureFormat.delivered(source: format.size)).height == 480, "\(format.size.text)")
        }
        // Narrower than 4:3 loses rows to the crop: 3 of 480 here, a quarter for a square stream.
        #expect(CaptureFormat.crop(CaptureFormat.delivered(source: FrameSize(width: 1760, height: 1328))).height == 477)
        #expect(CaptureFormat.crop(CaptureFormat.delivered(source: FrameSize(width: 1552, height: 1552))).height == 360)
        #expect(CaptureFormat.delivered(source: CaptureFormat.target) == CaptureFormat.target)
        #expect(CaptureFormat.delivered(source: FrameSize(width: 320, height: 240)) == FrameSize(width: 320, height: 240))
        let chosen = CaptureFormat.choose(Self.builtIn)
        #expect(CaptureFormat.describe(active: left, chosen: chosen) == "1920x1080 wanted 640x480")
        #expect(CaptureFormat.describe(active: CaptureFormat.target, chosen: chosen) == "640x480")
    }
}
