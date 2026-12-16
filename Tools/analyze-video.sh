#!/usr/bin/env bash
# Find sets, reps and joint angles in a workout video (macOS).
# Usage: Tools/analyze-video.sh <video> <output.json> [fps, default 10]
set -euo pipefail
root="$(cd "$(dirname "$0")/.." && pwd)"
bin="$(mktemp -d)"
trap 'rm -rf "$bin"' EXIT
swiftc -O -o "$bin/analyze" "$root"/Sources/PoseKit/*.swift "$root/Tools/AnalyzeVideo/main.swift"
"$bin/analyze" "$@"
