import AppKit

@main
@MainActor
final class CoreTempoApp: NSObject, NSApplicationDelegate {
    private let statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    private let status = NSMenuItem()
    private let toggle = NSMenuItem()
    private var state = MonitorState.starting
    private lazy var monitor = TempoMonitor { [weak self] in self?.update($0) }

    static func main() {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        let delegate = CoreTempoApp()
        app.delegate = delegate
        withExtendedLifetime(delegate) { app.run() }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        if let button = statusItem.button {
            button.image = NSImage(systemSymbolName: "waveform", accessibilityDescription: nil)
            button.imagePosition = .imageLeading
            button.font = .monospacedDigitSystemFont(ofSize: NSFont.systemFontSize, weight: .medium)
        }

        let menu = NSMenu()
        menu.autoenablesItems = false
        status.isEnabled = false
        menu.addItem(status)
        menu.addItem(.separator())

        toggle.target = self
        toggle.action = #selector(toggleListening)
        menu.addItem(toggle)
        let privacy = NSMenuItem(title: "Audio Privacy Settings…", action: #selector(openPrivacySettings), keyEquivalent: "")
        privacy.target = self
        menu.addItem(privacy)

        menu.addItem(.separator())
        let quit = NSMenuItem(title: "Quit CoreTempo", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        quit.target = NSApp
        menu.addItem(quit)
        statusItem.menu = menu

        update(.starting)
        monitor.resume()
    }

    private func update(_ state: MonitorState) {
        self.state = state
        var title = "— BPM"
        var message: String
        var detail: String?
        var action = "Pause Listening"

        switch state {
        case .starting: message = "Starting audio capture…"
        case .waitingForAudio: message = "Waiting for system audio"
        case .listening: message = "Listening for a steady beat…"
        case let .bpm(value):
            title = "\(value) BPM"
            message = "Estimated tempo: \(title)"
        case .paused:
            message = "Listening paused"
            action = "Resume Listening"
        case let .unavailable(error):
            message = "Audio capture unavailable"
            detail = error
            action = "Retry Audio Capture"
        }

        status.title = message
        status.toolTip = detail
        statusItem.button?.title = title
        statusItem.button?.toolTip = detail ?? message
        statusItem.button?.setAccessibilityLabel("CoreTempo, \(message)")
        toggle.title = action
        toggle.isEnabled = state != .starting
    }

    @objc private func toggleListening() {
        switch state {
        case .paused, .unavailable:
            update(.starting)
            monitor.resume()
        case .starting:
            break
        default:
            monitor.pause()
        }
    }

    @objc private func openPrivacySettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture") {
            NSWorkspace.shared.open(url)
        }
    }
}
