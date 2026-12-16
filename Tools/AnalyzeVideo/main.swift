//
//  Prints the sets and reps found in a workout video, and writes the full
//  analysis as JSON. Run through Tools/analyze-video.sh.
//

import Foundation

guard CommandLine.arguments.count >= 3 else {
    print("usage: analyze-video.sh <video> <output.json> [fps]")
    exit(2)
}
let video = URL(fileURLWithPath: CommandLine.arguments[1])
let output = URL(fileURLWithPath: CommandLine.arguments[2])
let fps = CommandLine.arguments.count > 3 ? Double(CommandLine.arguments[3]) ?? 10 : 10

func clock(_ t: Double) -> String { String(format: "%d:%04.1f", Int(t) / 60, t.truncatingRemainder(dividingBy: 60)) }

let began = Date()
let poses = try await VideoPoseReader.read(url: video, fps: fps, brighten: true)
let analysis = SetDetector().analyze(poses)

let encoder = JSONEncoder()
encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
try encoder.encode(analysis).write(to: output, options: .atomic)

print("\(poses.count) poses, \(analysis.sets.count) sets, \(analysis.holds.count) holds, took \(Int(Date().timeIntervalSince(began))) s")
for (i, set) in analysis.sets.enumerated() {
    let ranges = set.reps.compactMap { $0.angles[set.joint.rawValue] }
    let low = ranges.map(\.min).min() ?? 0, high = ranges.map(\.max).max() ?? 0
    print("\(i + 1). \(clock(set.start))-\(clock(set.end))  \(set.reps.count) reps  "
          + "\(set.joint.rawValue) \(Int(low))-\(Int(high))°  seen \(Int(set.coverage * 100))%")
}
for (i, hold) in analysis.holds.enumerated() {
    print("hold \(i + 1). \(clock(hold.start))-\(clock(hold.end))  \(Int(hold.end - hold.start)) s")
    for angle in JointAngle.allCases {
        guard let a = hold.angles[angle.rawValue] else { continue }
        print("    \(angle.rawValue) \(Int(a.median))° (\(Int(a.low))-\(Int(a.high)))  seen \(Int(a.coverage * 100))%")
    }
}
