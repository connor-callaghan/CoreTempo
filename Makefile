MIN_MACOS = 14.2
BUILD = build
APP = $(BUILD)/CoreTempo.app
APP_BINARY = $(APP)/Contents/MacOS/CoreTempo
SWIFT_SOURCES = $(wildcard Sources/*.swift)
HEADER = Sources/AudioFeatures.h
C_SOURCE = Sources/AudioFeatures.c
SWIFT_FLAGS = -swift-version 6 -warnings-as-errors -O -whole-module-optimization -import-objc-header $(HEADER) -module-cache-path $(BUILD)/ModuleCache
C_FLAGS = -std=c11 -D_DARWIN_C_SOURCE -O3 -Wall -Wextra -Werror
HOST_ARCH = $(shell uname -m)

.PHONY: all
all: $(APP_BINARY)

.SECONDARY:

$(BUILD)/AudioFeatures-%.o: $(C_SOURCE) $(HEADER) Makefile
	mkdir -p $(BUILD)
	xcrun clang $(C_FLAGS) -target $*-apple-macos$(MIN_MACOS) -c $(C_SOURCE) -o $@

$(BUILD)/CoreTempo-%: $(SWIFT_SOURCES) $(BUILD)/AudioFeatures-%.o $(HEADER) Makefile
	xcrun swiftc $(SWIFT_FLAGS) -target $*-apple-macos$(MIN_MACOS) $(SWIFT_SOURCES) $(BUILD)/AudioFeatures-$*.o -o $@

$(APP_BINARY): $(BUILD)/CoreTempo-arm64 $(BUILD)/CoreTempo-x86_64 Resources/Info.plist
	mkdir -p $(APP)/Contents/MacOS
	cp Resources/Info.plist $(APP)/Contents/Info.plist
	xcrun lipo -create $(BUILD)/CoreTempo-arm64 $(BUILD)/CoreTempo-x86_64 -output $@
	codesign --force --sign - $(APP)

.PHONY: test
test: $(BUILD)/CoreTempoTests
	./$(BUILD)/CoreTempoTests

$(BUILD)/CoreTempoTests: Tests/TempoTests.swift Sources/TempoEstimator.swift Sources/SystemAudioCapture.swift $(BUILD)/AudioFeatures-$(HOST_ARCH).o $(HEADER) Makefile
	xcrun swiftc $(SWIFT_FLAGS) -target $(HOST_ARCH)-apple-macos$(MIN_MACOS) $(filter %.swift %.o,$^) -o $@
