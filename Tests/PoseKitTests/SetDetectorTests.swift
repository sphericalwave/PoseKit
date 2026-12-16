import XCTest
import CoreGraphics
@testable import PoseKit

final class SetDetectorTests: XCTestCase {

    /// A side-on figure whose left knee is bent to `knee` degrees, with the
    /// hips at `x`. Everything else stays still.
    private func figure(knee: Double, x: Double = 0.5, aspect: Double = 1) -> PoseObservation {
        let rad = knee * .pi / 180
        let pts: [BodyJoint: CGPoint] = [
            .neck: CGPoint(x: x, y: 0.8),
            .leftShoulder: CGPoint(x: x, y: 0.8),
            .root: CGPoint(x: x, y: 0.5),
            .leftHip: CGPoint(x: x, y: 0.5),
            .leftKnee: CGPoint(x: x, y: 0.3),
            .leftAnkle: CGPoint(x: x + sin(rad) * 0.2 / aspect, y: 0.3 + cos(rad) * 0.2),
        ]
        return PoseObservation(points: pts.mapValues { .init(location: $0, confidence: 0.9) }, aspectRatio: aspect)
    }

    /// Builds a 10 fps clip out of rests and reps.
    private struct Clip {
        var angles: [Double] = []
        mutating func hold(_ degrees: Double, seconds: Double) {
            angles += Array(repeating: degrees, count: Int(seconds * 10))
        }
        mutating func reps(_ n: Int, from rest: Double, to turn: Double, seconds: Double = 3, pause: Double = 0.5) {
            let frames = Int(seconds * 10)
            for _ in 0..<n {
                for i in 0..<frames {
                    let phase: Double = 2 * Double.pi * Double(i) / Double(frames)
                    let depth: Double = (1 - cos(phase)) / 2
                    angles.append(rest + (turn - rest) * depth)
                }
                hold(rest, seconds: pause)
            }
        }
    }

    private func analyze(_ clip: Clip, x: (Int) -> Double = { _ in 0.5 }) -> [DetectedSet] {
        SetDetector().analyze(clip.angles.enumerated().map {
            TimedPose(time: Double($0.offset) / 10, observation: figure(knee: $0.element, x: x($0.offset)))
        }).sets
    }

    func testJointAngleCorrectsForFrameShape() {
        let o = figure(knee: 120, aspect: 9.0 / 16.0)
        XCTAssertEqual(JointAngle.leftKnee.measure(o)!, 120, accuracy: 0.01)
        XCTAssertNil(JointAngle.rightKnee.measure(o))
    }

    func testCountsRepsThatRestStraight() throws {
        var clip = Clip()
        clip.hold(175, seconds: 5)
        clip.reps(5, from: 175, to: 80)
        clip.hold(175, seconds: 5)
        let sets = analyze(clip)
        XCTAssertEqual(sets.count, 1)
        let set = try XCTUnwrap(sets.first)
        XCTAssertEqual(set.joint, .leftKnee)
        XCTAssertEqual(set.reps.count, 5)
        XCTAssertEqual(set.start, 5, accuracy: 1)
        XCTAssertEqual(set.end, 22, accuracy: 1)
        XCTAssertEqual(set.reps[0].turn, 6.5, accuracy: 0.3)
        XCTAssertEqual(try XCTUnwrap(set.reps[0].angles["leftKnee"]).min, 80, accuracy: 3)
    }

    func testCountsRepsThatRestBent() {
        var clip = Clip()
        clip.hold(60, seconds: 5)
        clip.reps(6, from: 60, to: 170)
        clip.hold(60, seconds: 5)
        XCTAssertEqual(analyze(clip).map(\.reps.count), [6])
    }

    func testRestSplitsSets() {
        var clip = Clip()
        clip.hold(175, seconds: 3)
        clip.reps(5, from: 175, to: 80)
        clip.hold(175, seconds: 60)
        clip.reps(8, from: 175, to: 80)
        clip.hold(175, seconds: 3)
        XCTAssertEqual(analyze(clip).map(\.reps.count), [5, 8])
    }

    func testOneFrameGlitchIsNotARep() {
        var clip = Clip()
        clip.hold(175, seconds: 2)
        clip.reps(4, from: 175, to: 80)
        clip.hold(175, seconds: 2)
        clip.angles[25] = 20
        XCTAssertEqual(analyze(clip).map(\.reps.count), [4])
    }

    func testStandingStillHasNoSets() {
        var clip = Clip()
        clip.hold(175, seconds: 30)
        XCTAssertTrue(analyze(clip).isEmpty)
    }

    func testWalkingAcrossTheFrameIsNotASet() {
        var clip = Clip()
        clip.reps(8, from: 170, to: 120, seconds: 1, pause: 0)
        let frames = Double(clip.angles.count)
        XCTAssertTrue(analyze(clip, x: { 0.1 + 0.8 * Double($0) / frames }).isEmpty)
    }

    func testAnalysisRoundTripsThroughJSON() throws {
        var clip = Clip()
        clip.hold(175, seconds: 2)
        clip.reps(4, from: 175, to: 80)
        let a = WorkoutAnalysis(version: WorkoutAnalysis.currentVersion, sets: analyze(clip), holds: [])
        XCTAssertEqual(try JSONDecoder().decode(WorkoutAnalysis.self, from: JSONEncoder().encode(a)), a)
    }

    // MARK: - Holds

    private func holds(_ clip: Clip) -> [DetectedHold] {
        HoldDetector().holds(in: clip.angles.enumerated().map {
            TimedPose(time: Double($0.offset) / 10, observation: figure(knee: $0.element))
        })
    }

    func testFindsAHoldButNotStanding() throws {
        var clip = Clip()
        clip.hold(175, seconds: 20)
        XCTAssertTrue(holds(clip).isEmpty)

        // Kneeling moves every joint in real life; here drop the hips too.
        let poses = (0..<500).map { i -> TimedPose in
            let held = (150..<450).contains(i)
            var o = figure(knee: held ? 90 : 175, x: held ? 0.5 : 0.1 + 0.8 * Double(i % 40) / 40)
            if held { o.points[.leftKnee] = .init(location: CGPoint(x: 0.7, y: 0.45), confidence: 0.9) }
            return TimedPose(time: Double(i) / 10, observation: o)
        }
        let found = HoldDetector().holds(in: poses)
        XCTAssertEqual(found.count, 1)
        let hold = try XCTUnwrap(found.first)
        XCTAssertEqual(hold.start, 15, accuracy: 1)
        XCTAssertEqual(hold.end, 45, accuracy: 1)
        XCTAssertEqual(try XCTUnwrap(hold.angles["trunkLean"]).median, 0, accuracy: 0.01)
    }

    func testTrunkLeanAndThighSplit() {
        func seen(_ p: [BodyJoint: CGPoint]) -> PoseObservation {
            PoseObservation(points: p.mapValues { .init(location: $0, confidence: 0.9) })
        }
        let hips = CGPoint(x: 0.5, y: 0.5)
        XCTAssertEqual(JointAngle.trunkLean.measure(seen([.root: hips, .neck: CGPoint(x: 0.8, y: 0.5)]))!, 90, accuracy: 0.01)
        XCTAssertEqual(JointAngle.trunkLean.measure(seen([.root: hips, .neck: CGPoint(x: 0.2, y: 0.2)]))!, 135, accuracy: 0.01)
        XCTAssertEqual(JointAngle.thighSplit.measure(seen([
            .leftHip: hips, .rightHip: hips,
            .leftKnee: CGPoint(x: 0.7, y: 0.5), .rightKnee: CGPoint(x: 0.3, y: 0.5)]))!, 180, accuracy: 0.01)
    }
}
