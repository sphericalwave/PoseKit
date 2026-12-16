//
//  HoldDetector.swift
//  PoseKit
//
//  Finds held positions (lunges, splits, planks) in a workout's poses: the
//  stretches where the whole body stays put. Standing around is left out.
//

import Foundation
import CoreGraphics

public struct DetectedHold: Sendable, Codable, Equatable {
    public struct Angle: Sendable, Codable, Equatable {
        public let median: Double
        /// The 10th and 90th percentiles: how steady the reading was.
        public let low: Double
        public let high: Double
        /// Fraction of the hold's frames the angle was visible in. Don't
        /// trust one seen in only a few.
        public let coverage: Double
    }

    /// Seconds into the video.
    public let start: Double
    public let end: Double
    /// By `JointAngle.rawValue`.
    public let angles: [String: Angle]

    /// Every angle visible in `poses`, summed up. For measuring a stretch
    /// again after its times were corrected by hand.
    public static func angles(in poses: [TimedPose]) -> [String: Angle] {
        var out: [String: Angle] = [:]
        for angle in JointAngle.allCases {
            let v = poses.compactMap { angle.measure($0.observation) }.sorted()
            guard !v.isEmpty else { continue }
            out[angle.rawValue] = Angle(median: v[v.count / 2], low: v[v.count / 10], high: v[v.count * 9 / 10],
                                        coverage: Double(v.count) / Double(poses.count))
        }
        return out
    }
}

public struct HoldDetector: Sendable {
    public var minimumSeconds = 10.0
    /// How far the typical joint may drift, as a fraction of frame height.
    public var tolerance = 0.05
    /// Longest wobble or tracking dropout inside one hold, in seconds.
    public var longestBreak = 3.0

    public init() {}

    private typealias Posture = [BodyJoint: CGPoint]

    public func holds(in poses: [TimedPose]) -> [DetectedHold] {
        let postures = poses.map { Self.posture($0.observation) }
        var spans: [ClosedRange<Int>] = []
        var i = 0
        while i < poses.count {
            if let last = stillUntil(from: i, poses, postures), poses[last].time - poses[i].time >= minimumSeconds / 2 {
                spans.append(i...last)
                i = last + 1
            } else {
                i += 1
            }
        }

        // Sinking deeper into a stretch drifts out of tolerance: join
        // neighbours that are still much the same posture.
        var joined: [ClosedRange<Int>] = []
        for span in spans {
            if let previous = joined.last,
               poses[span.lowerBound].time - poses[previous.upperBound].time <= longestBreak,
               let d = Self.distance(Self.typical(postures[previous]), Self.typical(postures[span])),
               d < tolerance * 1.5 {
                joined[joined.count - 1] = previous.lowerBound...span.upperBound
            } else {
                joined.append(span)
            }
        }

        return joined.compactMap { span in
            let start = poses[span.lowerBound].time, end = poses[span.upperBound].time
            guard end - start >= minimumSeconds else { return nil }
            let angles = DetectedHold.angles(in: Array(poses[span]))
            return Self.isStanding(angles) ? nil : DetectedHold(start: start, end: end, angles: angles)
        }
    }

    /// The last frame still in the posture held over the 2 s from `first`.
    private func stillUntil(from first: Int, _ poses: [TimedPose], _ postures: [Posture]) -> Int? {
        let opening = (first..<poses.count).prefix { poses[$0].time < poses[first].time + 2 }
        let reference = Self.typical(postures[opening])
        guard reference.count >= 5 else { return nil }
        var last: Int?
        for k in first..<poses.count {
            if poses[k].time - poses[last ?? first].time > longestBreak { break }
            if let d = Self.distance(reference, postures[k]), d < tolerance { last = k }
        }
        return last
    }

    /// Confident joint positions in units of frame height.
    private static func posture(_ obs: PoseObservation) -> Posture {
        obs.points.filter { $0.value.confidence >= 0.3 }
            .mapValues { CGPoint(x: $0.location.x * CGFloat(obs.aspectRatio), y: $0.location.y) }
    }

    /// Median position of every joint seen in at least half the frames.
    private static func typical(_ postures: ArraySlice<Posture>) -> Posture {
        var out: Posture = [:]
        for joint in BodyJoint.allCases {
            let seen = postures.compactMap { $0[joint] }
            guard !seen.isEmpty, seen.count * 2 >= postures.count else { continue }
            out[joint] = CGPoint(x: seen.map(\.x).sorted()[seen.count / 2], y: seen.map(\.y).sorted()[seen.count / 2])
        }
        return out
    }

    private static let upperBody: [BodyJoint] = [.nose, .neck, .leftEye, .rightEye, .leftEar, .rightEar,
                                                 .leftShoulder, .rightShoulder, .leftElbow, .rightElbow]
    private static let lowerBody: [BodyJoint] = [.root, .leftHip, .rightHip, .leftKnee, .rightKnee,
                                                 .leftAnkle, .rightAnkle]

    /// How far the typical joint moved, in whichever half of the body moved
    /// more: folding forward over still legs is a new position. nil with too
    /// few joints in common.
    private static func distance(_ a: Posture, _ b: Posture) -> Double? {
        var moves: [Double] = []
        var count = 0
        for half in [upperBody, lowerBody] {
            let moved = half.compactMap { joint -> Double? in
                guard let p = a[joint], let q = b[joint] else { return nil }
                return Double(hypot(p.x - q.x, p.y - q.y))
            }.sorted()
            count += moved.count
            if !moved.isEmpty { moves.append(moved[moved.count / 2]) }
        }
        return count >= 5 ? moves.max() : nil
    }

    /// Upright with straight hips and knees.
    private static func isStanding(_ angles: [String: DetectedHold.Angle]) -> Bool {
        guard let lean = angles[JointAngle.trunkLean.rawValue]?.median, lean < 20 else { return false }
        return [JointAngle.leftHip, .rightHip, .leftKnee, .rightKnee]
            .allSatisfy { (angles[$0.rawValue]?.median ?? 180) > 160 }
    }
}
