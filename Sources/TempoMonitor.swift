import CoreAudio
import Foundation

enum MonitorState: Equatable, Sendable {
    case starting
    case waitingForAudio
    case listening
    case bpm(Int)
    case paused
    case unavailable(String)
}

// Capture lifecycle and tempo analysis are confined to the serial queue.
final class TempoMonitor: @unchecked Sendable {
    private let queue = DispatchQueue(label: "local.coretempo.analysis", qos: .utility)
    private let report: @MainActor @Sendable (MonitorState) -> Void
    private var state = MonitorState.paused
    private var capture: SystemAudioCapture?
    private var estimator: TempoEstimator?
    private var timer: DispatchSourceTimer?
    private var listener: AudioObjectPropertyListenerBlock?
    private var observedProperties: [(AudioObjectID, AudioObjectPropertyAddress)] = []
    private var frames = Array(repeating: TempoAudioFrame(), count: 512)
    private var lastInput = DispatchTime.now()

    init(report: @escaping @MainActor @Sendable (MonitorState) -> Void) {
        self.report = report
    }

    func resume() {
        queue.async { self.start() }
    }

    func pause() {
        queue.async {
            self.stop()
            self.publish(.paused)
        }
    }

    private func start(retryOnStartFailure: Bool = true) {
        guard capture == nil else { return }
        publish(.starting)

        do {
            let capture = try SystemAudioCapture()
            self.capture = capture
            estimator = TempoEstimator(frameRate: capture.features.frameRate)
            lastInput = .now()
            observeDeviceChanges(capture)

            let timer = DispatchSource.makeTimerSource(queue: queue)
            timer.schedule(deadline: .now() + .milliseconds(500), repeating: .milliseconds(500), leeway: .milliseconds(100))
            timer.setEventHandler { [weak self] in self?.updateReading() }
            self.timer = timer
            timer.resume()
            publish(.waitingForAudio)
        } catch CaptureError.couldNotStart(_) where retryOnStartFailure {
            // The first start can time out while macOS is waiting for audio recording permission.
            start(retryOnStartFailure: false)
        } catch {
            publish(.unavailable(error.localizedDescription))
        }
    }

    private func stop() {
        if let listener {
            for (objectID, property) in observedProperties {
                var address = property
                AudioObjectRemovePropertyListenerBlock(objectID, &address, queue, listener)
            }
        }
        observedProperties.removeAll()
        listener = nil
        timer?.cancel()
        timer = nil
        capture = nil
        estimator = nil
    }

    private func observeDeviceChanges(_ capture: SystemAudioCapture) {
        let deviceID = capture.deviceID
        let sampleRate = capture.sampleRate
        let listener: AudioObjectPropertyListenerBlock = { [weak self] count, addresses in
            guard let self, self.capture?.deviceID == deviceID else { return }
            let changed = UnsafeBufferPointer(start: addresses, count: Int(count))
            let moved = changed.contains { $0.mSelector == kAudioHardwarePropertyDefaultOutputDevice }
            let rate = SystemAudioCapture.nominalSampleRate(of: deviceID)
            guard moved || (rate != nil && rate != sampleRate) else { return }

            self.queue.asyncAfter(deadline: .now() + .milliseconds(200)) { [weak self] in
                guard let self, self.capture?.deviceID == deviceID else { return }
                self.stop()
                self.start()
            }
        }
        self.listener = listener
        let properties = [
            (AudioObjectID(kAudioObjectSystemObject), kAudioHardwarePropertyDefaultOutputDevice),
            (deviceID, kAudioDevicePropertyNominalSampleRate),
        ]
        for (objectID, selector) in properties {
            var address = SystemAudioCapture.address(selector)
            if AudioObjectAddPropertyListenerBlock(objectID, &address, queue, listener) == noErr {
                observedProperties.append((objectID, address))
            }
        }
    }

    private func updateReading() {
        guard let capture else { return }
        let count = capture.features.read(into: &frames)
        if count == 0 {
            if DispatchTime.now().uptimeNanoseconds - lastInput.uptimeNanoseconds >= 1_400_000_000 {
                estimator?.reset()
                publish(.waitingForAudio)
            }
            return
        }

        lastInput = .now()
        estimator?.add(frames.prefix(count))
        switch estimator?.reading() {
        case .quiet: publish(.waitingForAudio)
        case .listening: publish(.listening)
        case let .bpm(value): publish(.bpm(value))
        case nil: break
        }
    }

    private func publish(_ newState: MonitorState) {
        guard state != newState else { return }
        state = newState
        DispatchQueue.main.async { [report] in report(newState) }
    }
}
