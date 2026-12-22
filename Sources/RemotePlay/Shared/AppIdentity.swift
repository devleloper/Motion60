// SPDX-License-Identifier: AGPL-3.0-only
// The app's name as people see it, and the names its data is stored under.
import Foundation

package enum AppIdentity {
    /// Windows, menus, notices, messages and reports.
    package static let displayName = "Motion60"
    /// os_log and signpost subsystem.
    package static let logSubsystem = "local.motion60.ps5"

    // Storage identities, not branding: they must keep these values through any rename of the app, or
    // existing installs lose their paired consoles, PlayStation sign-in, logs and recordings. Nothing migrates them.

    /// The folder name in Application Support, Logs and Movies.
    static let storageFolderName = "Motion60"

    /// Paired console keys and the PlayStation sign-in.
    static var applicationSupport: URL { home("Library/Application Support/" + storageFolderName) }

    /// Per-stream traces.
    static var logs: URL { home("Library/Logs/" + storageFolderName) }

    /// Recordings and screenshots.
    static var recordings: URL { home(recordingsFolderName) }

    /// How the recordings folder is named in messages.
    package static let recordingsFolderName = "Movies/" + storageFolderName

    /// HPKE info of sealed credentials: a different value can't open what earlier versions sealed.
    static let credentialSealInfo = "local.motion60.ps5.psn.v1"

    private static func home(_ path: String) -> URL {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(path, isDirectory: true)
    }
}

/// UserDefaults keys. Like the storage locations above, these keep their values through any rename of the
/// app, or existing installs lose their settings and paired consoles.
package enum DefaultsKey {
    /// SavedSettings: every network profile's stream settings, the last settings per console and the controller options.
    package static let settings = "motion60.settings.v1"
    /// A `settings` document this version couldn't read, kept as it was before the earlier keys replaced it.
    package static let unreadableSettings = "motion60.settings.v1.unreadable"
    package static let pairedConsoles = "framelift.pairedConsoles"
    static let psnAccountID = "framelift.psnAccountID"
    static let psnClientDeviceID = "framelift.psnClientDeviceID"
    package static let recordVideo = "framelift.recordVideo.v1"
    package static let debugLogs = "framelift.debugLogs.v1"
    package static let hideCableTip = "framelift.hideCableTip"
    package static let lastController = "framelift.lastController.v1"

    // Where earlier versions kept what `settings` holds now; read once, by SettingsStore.migrated().
    package static let streamSettings = "framelift.streamSettings.v1"
    package static let connectionProfile = "framelift.connectionProfile.v1"
    package static let connectionProfiles = "framelift.connectionProfiles.v1"
    package static let outputHeight = "motion60.outputHeight"
    package static let controllerMapping = "framelift.controllerMapping.v1"
    package static let dualSenseFeedback = "framelift.dualsenseFeedback.v1"
    package static let touchpad = "framelift.touchpad.v1"
    package static let displayBuffering = "framelift.buffering.v1"
    /// Renamed (v2) because 1.2.0's 2K buttons switched the old key on silently.
    package static let lockCallback60 = "motion60.lockCallback60.v2"
    package static let colour = "framelift.colour.v1"
}
