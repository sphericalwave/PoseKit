//
//  JointAngle.swift
//  PoseKit
//
//  The angles tracked through a whole workout. Elbow, shoulder, hip and knee
//  on each side are interior angles: 180° is straight, so a hip angle is
//  the trunk against that thigh. The trunk itself is read as one straight
//  line from hips to neck; Vision finds no joints along the spine in 2D, so
//  rounding, arching and twisting can't be seen. Read from the image, so
//  true only for movement square to the camera.
//
//  Raw values are stored by apps next to each result, so they are API: add
//  angles, never rename or remove one.
//

import Foundation
import CoreGraphics

public enum JointAngle: String, Sendable, Codable, CaseIterable {
    case leftElbow, rightElbow
    case leftShoulder, rightShoulder
    case leftHip, rightHip
    case leftKnee, rightKnee
    /// Hips-to-neck line away from upright: 0° upright, 90° level, more when
    /// the neck is below the hips. Assumes a level camera.
    case trunkLean
    /// Opening between the two thighs: 0° together, 180° a full split.
    case thighSplit

    /// The angles made by one joint bending, which is what reps are counted on.
    static let limbs = allCases.filter { $0.joints != nil }

    /// The joint the angle is at, between the joints either side of it.
    private var joints: (a: BodyJoint, vertex: BodyJoint, b: BodyJoint)? {
        switch self {
        case .leftElbow: (.leftShoulder, .leftElbow, .leftWrist)
        case .rightElbow: (.rightShoulder, .rightElbow, .rightWrist)
        case .leftShoulder: (.leftElbow, .leftShoulder, .leftHip)
        case .rightShoulder: (.rightElbow, .rightShoulder, .rightHip)
        case .leftHip: (.leftShoulder, .leftHip, .leftKnee)
        case .rightHip: (.rightShoulder, .rightHip, .rightKnee)
        case .leftKnee: (.leftHip, .leftKnee, .leftAnkle)
        case .rightKnee: (.rightHip, .rightKnee, .rightAnkle)
        case .trunkLean, .thighSplit: nil
        }
    }

    /// Degrees, 0…180, corrected for the frame's shape. nil if a joint it
    /// needs isn't confidently visible.
    public func measure(_ obs: PoseObservation, minConfidence: Double = 0.3) -> Double? {
        func point(_ joint: BodyJoint) -> CGPoint? {
            obs.location(joint, minConfidence: minConfidence)
                .map { CGPoint(x: $0.x * CGFloat(obs.aspectRatio), y: $0.y) }
        }
        if let j = joints {
            guard let a = point(j.a), let v = point(j.vertex), let b = point(j.b) else { return nil }
            return PoseObservation.angle(atVertex: v, a, b)
        }
        if self == .trunkLean {
            guard let hips = point(.root), let neck = point(.neck) else { return nil }
            return PoseObservation.angle(atVertex: hips, neck, CGPoint(x: hips.x, y: hips.y + 1))
        }
        guard let lh = point(.leftHip), let lk = point(.leftKnee),
              let rh = point(.rightHip), let rk = point(.rightKnee) else { return nil }
        return PoseObservation.angle(atVertex: .zero, CGPoint(x: lk.x - lh.x, y: lk.y - lh.y),
                                     CGPoint(x: rk.x - rh.x, y: rk.y - rh.y))
    }
}
