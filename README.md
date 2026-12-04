# CoreTempo

CoreTempo shows the estimated BPM of the audio playing on your Mac. It runs in the menu bar on macOS 14.2 or later and supports both Apple silicon and Intel.

## Install from source

1. Install Xcode 16 or later, or the Command Line Tools with Swift 6 or later. To install the tools, run `xcode-select --install` in Terminal. Check the selected Swift version with `xcrun swiftc --version`. [Apple’s installation guide](https://developer.apple.com/documentation/xcode/installing-the-command-line-tools)
2. Clone, build, and copy CoreTempo to the Applications folder in your home directory.

   ```sh
   git clone https://github.com/connor-callaghan/CoreTempo.git
   cd CoreTempo
   make
   mkdir -p "$HOME/Applications"
   ditto build/CoreTempo.app "$HOME/Applications/CoreTempo.app"
   open "$HOME/Applications/CoreTempo.app"
   ```

3. Click **Allow** when macOS asks for access to system audio.

## Use CoreTempo

Open **CoreTempo** from your Applications folder and play music. Give it a few seconds to find the beat. Click the waveform or BPM readout in the menu bar to pause, resume, or quit.

The display shows `— BPM` while it waits for audio or a steady beat. CoreTempo estimates tempos of about 55–210 BPM and can pick half or double the perceived tempo when a track has a strong subdivision.

If you declined permission, open **Audio Privacy Settings** from the menu and enable CoreTempo under **Screen & System Audio Recording**. Then quit and reopen CoreTempo.

The app uses built-in macOS frameworks to analyze audio on your Mac in memory.

## Test

Run `make test` to feed synthesized audio directly to the detector.

## License

CoreTempo is licensed under the [MIT License](LICENSE).
