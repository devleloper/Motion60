// SPDX-License-Identifier: AGPL-3.0-only
// Byte layout of the DualSense output reports (Sources/Controllers/DualSenseReports.swift).
import Foundation
import Testing
@testable import Controllers
@testable import RemotePlay

@Suite struct DualSenseReportsTests {
    @Test func automaticFeedbackUsesTheUSBPathWithoutBluetoothPCMStreaming() {
        #expect(DualSenseFeedbackMode.automatic.usesRawHID(over: .usb))
        #expect(!DualSenseFeedbackMode.automatic.usesRawHID(over: .bluetooth))
        #expect(DualSenseFeedbackMode.exact.usesRawHID(over: .bluetooth))
        #expect(!DualSenseFeedbackMode.compatible.usesRawHID(over: .usb))
    }

    @Test func consoleIntensityUsesSeparatePowerReductionNibbles() {
        let haptic: [(ControllerEffectIntensity, UInt8)] = [(.off, 0x0F), (.strong, 0), (.medium, 2), (.weak, 3)]
        let trigger: [(ControllerEffectIntensity, UInt8)] = [(.off, 0xF0), (.strong, 0), (.medium, 0x60), (.weak, 0x90)]
        let full = DualSenseReports.powerSetupBlock()
        for (hapticIntensity, low) in haptic {
            for (triggerIntensity, high) in trigger {
                let block = DualSenseReports.powerSetupBlock(haptic: hapticIntensity, trigger: triggerIntensity)
                #expect(block[DualSenseReports.Common.motorPower] == low | high)
                #expect(block[DualSenseReports.Common.valid1] & DualSenseReports.Valid1.motorPower != 0)
                for offset in block.indices where offset != DualSenseReports.Common.motorPower {
                    #expect(block[offset] == full[offset])
                }
            }
        }
    }

    @Test func crc32MatchesZlibCheckValue() {
        #expect(DualSenseReports.crc32(Array("123456789".utf8)) == 0xCBF4_3926)
        #expect(DualSenseReports.crc32([UInt8]()) == 0)
    }

    @Test func crcCoversA2SeedAndIsLittleEndian() {
        var sequence = DualSenseReports.Sequence()
        var report = DualSenseReports.stateReport(DualSenseReports.powerSetupBlock(), transport: .bluetooth)
        sequence.stamp(&report)
        let expected = DualSenseReports.crc32([0xA2] + report[0..<74])
        #expect(storedCRC(report, at: 74) == expected)
        #expect(DualSenseReports.crc32(report[0..<74], seed: [0xA2]) == expected)
    }

    @Test func sequenceNibbleIsSharedAndWraps() {
        var sequence = DualSenseReports.Sequence()
        var nibbles: [UInt8] = []
        for index in 0..<18 {
            var report = index.isMultiple(of: 2)
                ? DualSenseReports.hapticsReport([])
                : DualSenseReports.stateReport(DualSenseReports.powerSetupBlock(), transport: .bluetooth)
            sequence.stamp(&report)
            nibbles.append(report[1] >> 4)
            #expect(report[1] & 0x0F == 0)
        }
        #expect(nibbles == [0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15, 0, 1])
    }

    @Test func audioCounterAdvancesOnlyOnHapticsReports() {
        var sequence = DualSenseReports.Sequence()
        var firstHaptics = DualSenseReports.hapticsReport([])
        var state = DualSenseReports.stateReport(DualSenseReports.powerSetupBlock(), transport: .bluetooth)
        var secondHaptics = DualSenseReports.hapticsReport([])
        sequence.stamp(&firstHaptics); sequence.stamp(&state); sequence.stamp(&secondHaptics)
        #expect(firstHaptics[10] == 0)
        #expect(secondHaptics[10] == 1)
        #expect(state[10] == 0)
    }

    @Test func usbReportsAreNotStamped() {
        var sequence = DualSenseReports.Sequence()
        let original = DualSenseReports.stateReport(DualSenseReports.powerSetupBlock(), transport: .usb)
        var report = original
        sequence.stamp(&report)
        #expect(report == original)
        #expect(sequence.report == 0)
    }

    private let left: [UInt8] = [1, 2, 3, 4, 5, 6, 7, 8, 9, 10]
    private let right: [UInt8] = [11, 12, 13, 14, 15, 16, 17, 18, 19, 20]

    /// The little-endian CRC-32 a Bluetooth report carries at `offset`.
    private func storedCRC(_ report: [UInt8], at offset: Int) -> UInt32 {
        UInt32(report[offset]) | UInt32(report[offset + 1]) << 8 | UInt32(report[offset + 2]) << 16 | UInt32(report[offset + 3]) << 24
    }

    @Test func bluetoothStateReportPutsTheRightTriggerEffectFirst() {
        let report = DualSenseReports.stateReport(
            DualSenseReports.triggerBlock(typeLeft: 0x21, left: left, typeRight: 0x26, right: right), transport: .bluetooth)
        #expect(report.count == 78)
        #expect(report[0] == 0x31)
        #expect(report[2] == 0x10)
        #expect(report[3] == 0x0C)        // valid0: right 0x04 | left 0x08
        #expect(report[4] == 0)           // valid1 untouched
        #expect(report[13] == 0x26)       // right first
        #expect(Array(report[14...23]) == right)
        #expect(report[24] == 0x21)
        #expect(Array(report[25...34]) == left)
        #expect(report[5] == 0 && report[6] == 0)
    }

    @Test func usbStateReportPutsTheRightTriggerEffectFirst() {
        let report = DualSenseReports.stateReport(
            DualSenseReports.triggerBlock(typeLeft: 0x21, left: left, typeRight: 0x26, right: right), transport: .usb)
        #expect(report.count == 48)
        #expect(report[0] == 0x02)
        #expect(report[1] == 0x0C)
        #expect(report[11] == 0x26)
        #expect(Array(report[12...21]) == right)
        #expect(report[22] == 0x21)
        #expect(Array(report[23...32]) == left)
    }

    @Test func shortTriggerParametersArePaddedWithZeros() {
        let block = DualSenseReports.triggerBlock(typeLeft: 0x01, left: [9], typeRight: 0x05, right: [])
        #expect(block[21] == 0x01 && block[22] == 9)
        #expect(block[23...31].allSatisfy { $0 == 0 })
        #expect(block[10] == 0x05 && block[11...20].allSatisfy { $0 == 0 })
    }

    @Test func bluetoothPowerSetupEnablesTheLowPassFilterAtFullPower() {
        let report = DualSenseReports.stateReport(DualSenseReports.powerSetupBlock(), transport: .bluetooth)
        #expect(report[3] == 0)           // no rumble/trigger bits
        #expect(report[4] == 0x62)        // power save 0x02 | low-pass 0x20 | motor power 0x40
        #expect(report[12] == 0)
        #expect(report[39] == 0)
        #expect(report[42] == 0x01)
    }

    @Test func bluetoothRumblePutsTheRightMotorFirst() {
        let report = DualSenseReports.stateReport(DualSenseReports.rumbleBlock(left: 200, right: 50), transport: .bluetooth)
        #expect(report[3] == 0x02)
        #expect(report[41] == 0x04)
        #expect(report[5] == 50)          // right motor
        #expect(report[6] == 200)         // left motor
    }

    @Test func hapticsReportPacksOneBlock() {
        let samples = (0..<64).map { Int8($0 - 32) }
        var sequence = DualSenseReports.Sequence()
        var report = DualSenseReports.hapticsReport(samples)
        sequence.stamp(&report)
        #expect(report.count == 142)
        #expect(report[0] == 0x32)
        #expect(Array(report[2...4]) == [0x91, 0x07, 0xFE])
        #expect(Array(report[5...9]) == [16, 16, 16, 16, 16])
        #expect(report[11] == 0x92 && report[12] == 0x40)
        #expect(Array(report[13..<77]).map { Int8(bitPattern: $0) } == samples)
        #expect(report[77..<138].allSatisfy { $0 == 0 })
        #expect(DualSenseReports.crc32(report[0..<138], seed: [0xA2]) == storedCRC(report, at: 138))
    }

    @Test func shortHapticsTailIsSilencePadded() {
        let report = DualSenseReports.hapticsReport([5, -5])
        #expect(report[13] == 5 && Int8(bitPattern: report[14]) == -5)
        #expect(report[15..<77].allSatisfy { $0 == 0 })
    }

    @Test func s16ToSigned8IsLinearAndClamped() {
        #expect(DualSenseReports.toSigned8(0) == 0)
        #expect(DualSenseReports.toSigned8(16384) == 127)
        #expect(DualSenseReports.toSigned8(-16384) == -127)
        #expect(DualSenseReports.toSigned8(8192) == 63)
        #expect(DualSenseReports.toSigned8(.max) == 127)
        #expect(DualSenseReports.toSigned8(.min) == -128)
    }
}
