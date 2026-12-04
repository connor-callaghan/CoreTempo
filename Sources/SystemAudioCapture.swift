import CoreAudio
import Foundation

enum CaptureError: LocalizedError {
    case coreAudio(String, OSStatus)
    case couldNotStart(OSStatus)
    case unsupportedFormat
    case bufferUnavailable
    case missingIOProc

    var errorDescription: String? {
        switch self {
        case let .coreAudio(operation, status): "\(operation) failed (Core Audio \(status))."
        case let .couldNotStart(status): "Starting system audio capture failed (Core Audio \(status))."
        case .unsupportedFormat: "The system audio format is unsupported."
        case .bufferUnavailable: "Couldn’t allocate the audio analysis buffer."
        case .missingIOProc: "Core Audio did not return an input callback."
        }
    }
}

// The C buffer has one producer (the Core Audio callback) and one reader (the analysis queue).
final class AudioFeatureBuffer: @unchecked Sendable {
    private let storage: OpaquePointer

    init(sampleRate: Double) throws {
        guard let storage = tempo_features_create(sampleRate) else { throw CaptureError.bufferUnavailable }
        self.storage = storage
    }

    deinit { tempo_features_destroy(storage) }

    var frameRate: Double { tempo_features_frame_rate(storage) }

    func push(_ input: UnsafePointer<AudioBufferList>) {
        tempo_features_push(storage, input)
    }

    func read(into frames: inout [TempoAudioFrame]) -> Int {
        frames.withUnsafeMutableBufferPointer {
            Int(tempo_features_read(storage, $0.baseAddress, UInt32($0.count)))
        }
    }
}

final class SystemAudioCapture {
    let features: AudioFeatureBuffer
    let deviceID: AudioObjectID
    let sampleRate: Double
    private let tapID: AudioObjectID
    private let ioProc: AudioDeviceIOProcID

    init() throws {
        let tap = CATapDescription(stereoGlobalTapButExcludeProcesses: [])
        tap.name = "CoreTempo"
        tap.isPrivate = true
        tap.muteBehavior = .unmuted

        var tapID = AudioObjectID(kAudioObjectUnknown)
        try Self.check(AudioHardwareCreateProcessTap(tap, &tapID), "Creating the system audio tap")

        var deviceID = AudioObjectID(kAudioObjectUnknown)
        var ioProc: AudioDeviceIOProcID?
        var started = false
        defer {
            if !started {
                if let ioProc { AudioDeviceDestroyIOProcID(deviceID, ioProc) }
                if deviceID != kAudioObjectUnknown { AudioHardwareDestroyAggregateDevice(deviceID) }
                AudioHardwareDestroyProcessTap(tapID)
            }
        }

        let configuration: [String: Any] = [
            kAudioAggregateDeviceNameKey: "CoreTempo Input",
            kAudioAggregateDeviceUIDKey: UUID().uuidString,
            kAudioAggregateDeviceIsPrivateKey: true,
            kAudioAggregateDeviceTapListKey: [[
                kAudioSubTapUIDKey: tap.uuid.uuidString,
                kAudioSubTapDriftCompensationKey: true,
            ]],
        ]
        try Self.check(
            AudioHardwareCreateAggregateDevice(configuration as CFDictionary, &deviceID),
            "Creating the private audio input"
        )

        var format = AudioStreamBasicDescription()
        var formatSize = UInt32(MemoryLayout.size(ofValue: format))
        var formatAddress = Self.address(kAudioTapPropertyFormat)
        try Self.check(
            AudioObjectGetPropertyData(tapID, &formatAddress, 0, nil, &formatSize, &format),
            "Reading the audio format"
        )
        let channelsInBuffer = format.mFormatFlags & kAudioFormatFlagIsNonInterleaved != 0
            ? 1 : format.mChannelsPerFrame
        guard format.mFormatID == kAudioFormatLinearPCM,
              format.mFormatFlags & kAudioFormatFlagIsFloat != 0,
              format.mFormatFlags & kAudioFormatFlagIsBigEndian == 0,
              format.mBitsPerChannel == 32,
              format.mBytesPerFrame == channelsInBuffer * 4 else {
            throw CaptureError.unsupportedFormat
        }

        let sampleRate = Self.nominalSampleRate(of: deviceID) ?? format.mSampleRate
        let features = try AudioFeatureBuffer(sampleRate: sampleRate)
        let setup = AudioDeviceCreateIOProcIDWithBlock(&ioProc, deviceID, nil) { _, input, _, _, _ in
            features.push(input)
        }
        try Self.check(setup, "Configuring audio capture")
        guard let ioProc else { throw CaptureError.missingIOProc }
        let startStatus = AudioDeviceStart(deviceID, ioProc)
        guard startStatus == noErr else { throw CaptureError.couldNotStart(startStatus) }
        started = true

        self.features = features
        self.deviceID = deviceID
        self.sampleRate = sampleRate
        self.tapID = tapID
        self.ioProc = ioProc
    }

    deinit {
        AudioDeviceStop(deviceID, ioProc)
        AudioDeviceDestroyIOProcID(deviceID, ioProc)
        AudioHardwareDestroyAggregateDevice(deviceID)
        AudioHardwareDestroyProcessTap(tapID)
    }

    static func address(_ selector: AudioObjectPropertySelector) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(
            mSelector: selector,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
    }

    static func nominalSampleRate(of deviceID: AudioObjectID) -> Double? {
        var address = address(kAudioDevicePropertyNominalSampleRate)
        var value = 0.0
        var size = UInt32(MemoryLayout.size(ofValue: value))
        let status = AudioObjectGetPropertyData(deviceID, &address, 0, nil, &size, &value)
        return status == noErr && value > 0 ? value : nil
    }

    private static func check(_ status: OSStatus, _ operation: String) throws {
        guard status == noErr else { throw CaptureError.coreAudio(operation, status) }
    }
}
