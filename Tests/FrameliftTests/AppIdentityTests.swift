// SPDX-License-Identifier: AGPL-3.0-only
import Foundation
import Testing
@testable import RemotePlay

/// Existing installs keep their data under these names; a rename of the app must not move them.
struct AppIdentityTests {
    @Test func storageLocationsKeepTheirNames() {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        #expect(AppIdentity.applicationSupport.path == home + "/Library/Application Support/Motion60")
        #expect(AppIdentity.logs.path == home + "/Library/Logs/Motion60")
        #expect(AppIdentity.recordings.path == home + "/Movies/Motion60")
        #expect(ConsoleStore.standardKeysDirectory.path == home + "/Library/Application Support/Motion60/Consoles")
        #expect(AppIdentity.credentialSealInfo == "local.motion60.ps5.psn.v1")
    }

    @Test func defaultsKeysKeepTheirNames() {
        #expect(DefaultsKey.settings == "motion60.settings.v1")
        #expect(DefaultsKey.streamSettings == "framelift.streamSettings.v1")
        #expect(DefaultsKey.connectionProfile == "framelift.connectionProfile.v1")
        #expect(DefaultsKey.connectionProfiles == "framelift.connectionProfiles.v1")
        #expect(DefaultsKey.outputHeight == "motion60.outputHeight")
        #expect(DefaultsKey.pairedConsoles == "framelift.pairedConsoles")
        #expect(DefaultsKey.psnAccountID == "framelift.psnAccountID")
        #expect(DefaultsKey.psnClientDeviceID == "framelift.psnClientDeviceID")
        #expect(DefaultsKey.recordVideo == "framelift.recordVideo.v1")
        #expect(DefaultsKey.debugLogs == "framelift.debugLogs.v1")
        #expect(DefaultsKey.hideCableTip == "framelift.hideCableTip")
        #expect(DefaultsKey.lastController == "framelift.lastController.v1")
        #expect(DefaultsKey.controllerMapping == "framelift.controllerMapping.v1")
        #expect(DefaultsKey.dualSenseFeedback == "framelift.dualsenseFeedback.v1")
        #expect(DefaultsKey.touchpad == "framelift.touchpad.v1")
        #expect(DefaultsKey.displayBuffering == "framelift.buffering.v1")
        #expect(DefaultsKey.lockCallback60 == "motion60.lockCallback60.v2")
        #expect(DefaultsKey.colour == "framelift.colour.v1")
    }
}
