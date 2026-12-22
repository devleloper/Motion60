#!/usr/bin/env python3
# SPDX-License-Identifier: AGPL-3.0-only
"""Exercise Foundation-only frame, settings and diagnostics logic with Swift 6, including on Linux."""
import re
import subprocess
import tempfile
from pathlib import Path

root = Path(__file__).resolve().parents[1]
source = root / "Sources"
tests = root / "Tests" / "FrameliftTests"
# The app's targets become one portable module, so imports of them go and every test imports it instead.
targets = "RemotePlay|Presentation|Controllers|Benchmarks|Framelift"


def portable(text):
    text = re.sub(rf"^import ({targets})\n", "", text, flags=re.M)
    text = re.sub(rf"^@testable import ({targets})\n", "", text, flags=re.M)
    return text.replace("import Testing\n", "import Testing\n@testable import Framelift\n", 1)


with tempfile.TemporaryDirectory(prefix="slipstream-tests-") as temp:
    package = Path(temp)
    library = package / "Sources" / "Framelift"
    checks = package / "Tests" / "FrameliftTests"
    library.mkdir(parents=True)
    checks.mkdir(parents=True)
    # macOS 26 for InlineArray (AudioSync), as in the app's own manifest.
    (package / "Package.swift").write_text("""// swift-tools-version: 6.0
import PackageDescription
let package = Package(name: "Portable", platforms: [.macOS("26.0")], targets: [
    .target(name: "Framelift", swiftSettings: [.swiftLanguageMode(.v5)]),
    .testTarget(name: "FrameliftTests", dependencies: ["Framelift"])
])
""")
    for item in ["Presentation/FramePacer", "Presentation/PresentScheduler", "Presentation/PresentationTiming",
                 "Presentation/PictureMode", "RemotePlay/Audio/AudioSync", "RemotePlay/Shared/AppIdentity",
                 "RemotePlay/Session/SessionModels", "Framelift/MotionHistory", "Framelift/ConnectionProfile",
                 "Framelift/SettingsStore", "Controllers/ControllerMapping"]:
        (library / f"{Path(item).name}.swift").write_text(portable((source / f"{item}.swift").read_text()))

    # Use the shipping declarations verbatim, excluding imports and unrelated Apple framework code.
    # Slices start and end at declarations, so editing a doc comment cannot break this script.
    for index, (item, start, end) in enumerate([
        ("RemotePlay/Shared/StreamSettings", "package enum StreamPreset", None),
        ("RemotePlay/Shared/Contracts", "package enum UpscaleMethod", "package final class Telemetry"),
        ("RemotePlay/Shared/Contracts", "package struct ControllerSnapshot", "package protocol ControllerSink"),
        ("RemotePlay/Shared/Contracts", "package struct PercentileWindow", "package final class GPUTiming"),
        ("RemotePlay/Shared/Contracts", "package enum ControllerEffectIntensity", "package enum ControllerFeedbackEvent"),
        ("Controllers/ControllerSnapshotBuilder", "package enum TouchpadMode", None),
        ("Controllers/DualSenseReports", "enum DualSenseTransport", "enum DualSenseReports"),
        ("Controllers/DualSenseOutput", "package enum DualSenseFeedbackMode", "final class DualSenseOutput"),
        ("Controllers/InputManager", "package struct InputSettings", "package final class InputManager"),
        ("Presentation/RenderTelemetry", "struct RepeatedFrameCadence", "struct LumaThumbnail"),
    ]):
        body = (source / f"{item}.swift").read_text()
        body = body[body.index(start):body.index(end) if end else None]
        (library / f"{Path(item).name}{index}.swift").write_text("import Foundation\n" + body)
    # PictureMode asks VideoToolbox whether Apple ML generation runs; no portable test reaches that answer.
    (library / "AppleLLFIInterpolator.swift").write_text("enum AppleLLFIInterpolator { static let isSupported = false }\n")
    # On macOS, CGSize's Int initialisers and Equatable come from CoreGraphics, which the app imports elsewhere.
    (library / "CoreGraphics.swift").write_text("#if canImport(CoreGraphics)\n@_exported import CoreGraphics\n#endif\n")
    # The AudioRing integration test relies on mach_absolute_time and stays in the full macOS suite.
    audio = portable((tests / "AudioSyncTests.swift").read_text())
    (checks / "AudioSyncTests.swift").write_text(
        audio[:audio.index("    @Test func deliveryRecoveryUsesRecentAndActiveGapsAndResets")]
        + audio[audio.index("    @Test func driftCorrectionIsSmallAndFollowsBufferPressure"):])
    # OS logging is exercised only on macOS.
    preferences = portable((tests / "SettingsStoreTests.swift").read_text())
    (checks / "SettingsStoreTests.swift").write_text(
        preferences[:preferences.index("    @Test func debugLogsUseDefaultAndHonorSavedChoice")].rstrip() + "\n}\n")
    # Route names come from AppModel, which needs AppKit.
    profiles = portable((tests / "ConnectionProfilesTests.swift").read_text())
    (checks / "ConnectionProfilesTests.swift").write_text(
        profiles[:profiles.index("    @MainActor @Test func settingsNameTheConsoleRoute")].rstrip() + "\n}\n")
    for item in ("FramePacerTests", "PresentSchedulerTests", "PresentationTimingTests", "MotionPanelTests",
                 "TestDefaults", "RepeatedFrameCadenceTests"):
        (checks / f"{item}.swift").write_text(portable((tests / f"{item}.swift").read_text()))
    subprocess.run(["swift", "test", "--package-path", temp, "--no-parallel", "-j", "4"], check=True)
