//
//  SetDetector.swift
//  PoseKit
//
//  Finds sets and reps in the poses read from a workout video. Nothing here
//  knows which exercise it is looking at: a set is one joint bending and
//  straightening by a similar amount, several times in a row, without the
//  person walking off. Naming the exercise is the app's (and user's) job.
//
//  Each joint angle is searched on its own, then the strongest result at
//  each moment wins.
//

import Foundation

public struct DetectedRep: Sendable, Codable, Equatable {
    public struct AngleRange: Sendable, Codable, Equatable {
        public let min: Double
        public let max: Double
    }

    /// Seconds into the video: leaving the rest position, the far end of
    /// the rep, and arriving back.
    public let start: Double
    public let turn: Double
    public let end: Double
    /// Range of every angle visible during the rep, by `JointAngle.rawValue`.
    public let angles: [String: AngleRange]
}

public struct DetectedSet: Sendable, Codable, Equatable {
    /// The joint the reps were counted on.
    public let joint: JointAngle
    /// Fraction of the set's frames that joint was visible in.
    public let coverage: Double
    public let reps: [DetectedRep]

    public var start: Double { reps.first?.start ?? 0 }
    public var end: Double { reps.last?.end ?? 0 }
}

public struct WorkoutAnalysis: Sendable, Codable, Equatable {
    /// Bumped when detection changes, so old and new results can be told apart.
    public static let currentVersion = 1

    public let version: Int
    public let sets: [DetectedSet]
    public let holds: [DetectedHold]
}

public struct SetDetector: Sendable {
    /// Fewest reps that count as a set.
    public var minimumReps = 3
    /// Smallest bend, in degrees, that counts as a rep.
    public var minimumSwing = 25.0
    /// Longest rest between two reps of the same set, in seconds.
    public var longestPause = 6.0
    /// Least of a set's frames the counted joint must be visible in.
    public var minimumCoverage = 0.8
    public var holdDetector = HoldDetector()

    public init() {}

    public func analyze(_ poses: [TimedPose]) -> WorkoutAnalysis {
        let tracks = Dictionary(uniqueKeysWithValues: JointAngle.allCases.map { ($0, Self.track($0, in: poses)) })
        var candidates: [Candidate] = []
        for joint in JointAngle.limbs {
            for piece in Self.split(tracks[joint]!, atGapsOver: 1.5) {
                // Which end of the movement is rest isn't known yet (a squat
                // rests straight, a press rests bent), so try both.
                candidates += groups(in: piece, joint: joint, restsStraight: true, poses: poses)
                candidates += groups(in: piece, joint: joint, restsStraight: false, poses: poses)
            }
        }

        // A still body doesn't settle it: tracking jitter during a hold can
        // look like a few reps, and a bench press moves only the arms. Reps
        // that fill most of the time are a set; otherwise it's a hold.
        let holds = holdDetector.holds(in: poses)
        var chosen: [Candidate] = []
        for c in candidates.sorted(by: { $0.score > $1.score })
        where !chosen.contains(where: { c.start < $0.end && $0.start < c.end })
            && !holds.contains(where: { c.start < $0.end && $0.start < c.end && !c.fills($0) }) {
            chosen.append(c)
        }
        let sets = chosen.sorted { $0.start < $1.start }.map { c in
            DetectedSet(joint: c.joint, coverage: c.coverage, reps: c.swings.map { s in
                DetectedRep(start: s.start, turn: s.turn, end: s.end,
                            angles: Self.ranges(tracks, from: s.start, to: s.end))
            })
        }
        return WorkoutAnalysis(version: WorkoutAnalysis.currentVersion, sets: sets,
                               holds: holds.filter { h in !chosen.contains { $0.fills(h) } })
    }

    // MARK: - Reps on one joint

    struct Sample {
        let t: Double
        let degrees: Double
    }

    /// One trip away from rest and back.
    private struct Swing {
        let start: Double
        let turn: Double
        let end: Double
        let size: Double
    }

    private struct Candidate {
        let joint: JointAngle
        let swings: [Swing]
        let coverage: Double
        let score: Double
        var start: Double { swings[0].start }
        var end: Double { swings[swings.count - 1].end }

        func fills(_ hold: DetectedHold) -> Bool {
            min(end, hold.end) - max(start, hold.start) > (hold.end - hold.start) / 2
        }
    }

    private func groups(in track: [Sample], joint: JointAngle, restsStraight: Bool,
                        poses: [TimedPose]) -> [Candidate] {
        // Flip so that rest is always the high end.
        let sign = restsStraight ? 1.0 : -1.0
        let series = track.map { Sample(t: $0.t, degrees: $0.degrees * sign) }

        var runs: [[Swing]] = []
        for swing in swings(in: series) {
            if let run = runs.last, belongs(swing, to: run) {
                runs[runs.count - 1].append(swing)
            } else {
                runs.append([swing])
            }
        }

        return runs.compactMap { run in
            guard run.count >= minimumReps, let first = run.first, let last = run.last else { return nil }
            let window = poses.filter { $0.time >= first.start && $0.time <= last.end }
            guard !window.isEmpty, !Self.isTravelling(window) else { return nil }
            let seen = series.filter { $0.t >= first.start && $0.t <= last.end }
            let coverage = min(1, Double(seen.count) / Double(window.count))
            guard coverage >= minimumCoverage else { return nil }

            let sizes = run.map(\.size)
            let size = Self.median(sizes)
            let spread = Self.median(sizes.map { abs($0 - size) }) / size
            // Lifters pause at rest more than at the far end, which tells
            // the two readings of the same wave apart.
            let high = seen.map(\.degrees).max() ?? 0, low = seen.map(\.degrees).min() ?? 0
            let resting = Double(seen.filter { $0.degrees > (high + low) / 2 }.count) / Double(max(seen.count, 1))
            let score = Double(run.count) * size * coverage * (0.5 + resting) / (1 + spread)
            return Candidate(joint: joint, swings: run, coverage: coverage, score: score)
        }
    }

    private func belongs(_ swing: Swing, to run: [Swing]) -> Bool {
        guard let last = run.last, swing.start - last.end <= longestPause else { return false }
        let size = swing.size / Self.median(run.map(\.size))
        let length = (swing.end - swing.start) / Self.median(run.map { $0.end - $0.start })
        return (0.6...1.67).contains(size) && (0.33...3).contains(length)
    }

    /// Every dip from a high point and back that is at least `minimumSwing`
    /// deep on both sides.
    private func swings(in series: [Sample]) -> [Swing] {
        let turns = turningPoints(in: series)
        return turns.indices.dropFirst().dropLast().compactMap { i in
            let before = series[turns[i - 1]], low = series[turns[i]], after = series[turns[i + 1]]
            guard low.degrees < before.degrees, low.degrees < after.degrees else { return nil }
            let down = before.degrees - low.degrees, up = after.degrees - low.degrees
            // The high points sit anywhere along a pause, so time the rep
            // from where the joint really leaves and reaches rest.
            let start = series[turns[i - 1]...turns[i]].last { $0.degrees >= before.degrees - 0.15 * down }
            let end = series[turns[i]...turns[i + 1]].first { $0.degrees >= after.degrees - 0.15 * up }
            return Swing(start: start?.t ?? before.t, turn: low.t, end: end?.t ?? after.t, size: min(down, up))
        }
    }

    /// Indices of alternating highs and lows at least `minimumSwing` apart.
    private func turningPoints(in series: [Sample]) -> [Int] {
        guard !series.isEmpty else { return [] }
        var turns: [Int] = []
        var high = 0, low = 0
        var rising: Bool?
        for i in series.indices {
            if series[i].degrees > series[high].degrees { high = i }
            if series[i].degrees < series[low].degrees { low = i }
            if rising != false, series[high].degrees - series[i].degrees >= minimumSwing {
                turns.append(high)
                rising = false
                low = i
            } else if rising != true, series[i].degrees - series[low].degrees >= minimumSwing {
                turns.append(low)
                rising = true
                high = i
            }
        }
        if let rising { turns.append(rising ? high : low) }
        return turns
    }

    // MARK: - Helpers

    /// One joint's angle over time, with single-frame glitches removed.
    private static func track(_ joint: JointAngle, in poses: [TimedPose]) -> [Sample] {
        let raw = poses.compactMap { pose in
            joint.measure(pose.observation).map { Sample(t: pose.time, degrees: $0) }
        }
        return zip(raw, MetricTracker.medianFiltered(raw.map(\.degrees), radius: 1))
            .map { Sample(t: $0.t, degrees: $1) }
    }

    private static func split(_ track: [Sample], atGapsOver gap: Double) -> [[Sample]] {
        var pieces: [[Sample]] = []
        for s in track {
            if let last = pieces.last?.last, s.t - last.t <= gap {
                pieces[pieces.count - 1].append(s)
            } else {
                pieces.append([s])
            }
        }
        return pieces
    }

    private static func ranges(_ tracks: [JointAngle: [Sample]], from: Double,
                               to: Double) -> [String: DetectedRep.AngleRange] {
        var out: [String: DetectedRep.AngleRange] = [:]
        for (joint, track) in tracks {
            let seen = track.filter { $0.t >= from && $0.t <= to }.map(\.degrees)
            if let lo = seen.min(), let hi = seen.max() { out[joint.rawValue] = .init(min: lo, max: hi) }
        }
        return out
    }

    /// Walking bends the knees as regularly as any set. What gives it away
    /// is the hips crossing the frame, by more than 1.5 torso lengths.
    private static func isTravelling(_ poses: [TimedPose]) -> Bool {
        var xs: [Double] = [], torsos: [Double] = []
        for pose in poses {
            let obs = pose.observation
            guard let hip = obs.location(.root, minConfidence: 0.3),
                  let neck = obs.location(.neck, minConfidence: 0.3) else { continue }
            let dx = Double(neck.x - hip.x) * obs.aspectRatio, dy = Double(neck.y - hip.y)
            xs.append(Double(hip.x) * obs.aspectRatio)
            torsos.append((dx * dx + dy * dy).squareRoot())
        }
        guard let lo = xs.min(), let hi = xs.max() else { return false }
        return hi - lo > 1.5 * median(torsos)
    }

    private static func median(_ values: [Double]) -> Double {
        values.isEmpty ? 0 : values.sorted()[values.count / 2]
    }
}
