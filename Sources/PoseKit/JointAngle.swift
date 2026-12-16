//
//  JointAngle.swift
//  PoseKit
//
//  The interior angles tracked through a whole workout: elbow, shoulder,
//  hip and knee on each side. 180° is a straight limb. Read from the 2D
//  image, so they're true only for movement square to the camera.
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

    /// The joint the angle is at, between the joints either side of it.
    var joints: (a: BodyJoint, vertex: BodyJoint, b: BodyJoint) {
        switch self {
        case .leftElbow: (.leftShoulder, .leftElbow, .leftWrist)
        case .rightElbow: (.rightShoulder, .rightElbow, .rightWrist)
        case .leftShoulder: (.leftElbow, .leftShoulder, .leftHip)
        case .rightShoulder: (.rightElbow, .rightShoulder, .rightHip)
        case .leftHip: (.leftShoulder, .leftHip, .leftKnee)
        case .rightHip: (.rightShoulder, .rightHip, .rightKnee)
        case .leftKnee: (.leftHip, .leftKnee, .leftAnkle)
        case .rightKnee: (.rightHip, .rightKnee, .rightAnkle)
        }
    }

    /// Degrees, 0…180, corrected for the frame's shape. nil if a joint it
    /// needs isn't confidently visible.
    public func measure(_ obs: PoseObservation, minConfidence: Double = 0.3) -> Double? {
        let j = joints
        func point(_ joint: BodyJoint) -> CGPoint? {
            obs.location(joint, minConfidence: minConfidence)
                .map { CGPoint(x: $0.x * CGFloat(obs.aspectRatio), y: $0.y) }
        }
        guard let a = point(j.a), let v = point(j.vertex), let b = point(j.b) else { return nil }
        return PoseObservation.angle(atVertex: v, a, b)
    }
}
