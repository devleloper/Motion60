#!/usr/bin/env python3
# SPDX-License-Identifier: AGPL-3.0-only
"""Exercise Foundation-only frame, settings and diagnostics logic with Swift 6, including on Linux."""
import shutil
import subprocess
import tempfile
from pathlib import Path

root = Path(__file__).resolve().parents[1]
source = root / "Sources" / "Framelift"
tests = root / "Tests" / "FrameliftTests"

with tempfile.TemporaryDirectory(prefix="motion60-tests-") as temp:
    package = Path(temp)
    library = package / "Sources" / "Framelift"
    checks = package / "Tests" / "FrameliftTests"
    library.mkdir(parents=True)
    checks.mkdir(parents=True)
    (package / "Package.swift").write_text("""// swift-tools-version: 6.0
import PackageDescription
let package = Package(name: "Portable", targets: [
    .target(name: "Framelift", swiftSettings: [.swiftLanguageMode(.v5)]),
    .testTarget(name: "FrameliftTests", dependencies: ["Framelift"])
])
""")
    for item in ["Render/FramePacer", "Render/PresentationTiming", "Audio/AudioSync", "App/MotionProfile",
                 "App/ConnectionProfiles", "App/SettingsStore"]:
        shutil.copyfile(source / f"{item}.swift", library / f"{Path(item).name}.swift")

    # Use the shipping declarations verbatim, excluding imports and unrelated Apple framework code.
    for item, start, end in [
        ("Shared/Contracts", "enum VideoCodecKind", "// MARK: - Video"),
        ("Render/RenderContext", "struct PercentileWindow", "/// GPU-only execution times"),
        ("Render/RenderTelemetry", "struct RepeatedFrameCadence", "/// 64x36 luma"),
    ]:
        body = (source / f"{item}.swift").read_text()
        (library / f"{Path(item).name}.swift").write_text("import Foundation\n" + body[body.index(start):body.index(end)])
    # The AudioRing integration test relies on mach_absolute_time and stays in the full macOS suite.
    audio = (tests / "AudioSyncTests.swift").read_text()
    (checks / "AudioSyncTests.swift").write_text(
        audio[:audio.index("    @Test func deliveryRecoveryUsesRecentAndActiveGapsAndResets")]
        + audio[audio.index("    @Test func driftCorrectionIsSmallAndFollowsBufferPressure"):])
    # Account storage, OS logging and CAMetalLayer defaults are exercised only on macOS.
    preferences = (tests / "SettingsStoreTests.swift").read_text()
    (checks / "SettingsStoreTests.swift").write_text(
        preferences[:preferences.index("    @Test(arguments: [1, 2]) func pairedConsoleWithPartialSettingsDecodes")] + "}\n")
    for item in ("FramePacerTests", "PresentationTimingTests", "MotionProfileTests",
                 "ConnectionProfilesTests", "TestDefaults", "RepeatedFrameCadenceTests"):
        shutil.copyfile(tests / f"{item}.swift", checks / f"{item}.swift")
    subprocess.run(["swift", "test", "--package-path", temp, "--no-parallel", "-j", "4"], check=True)
