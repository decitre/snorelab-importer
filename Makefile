APP = build/SnoreLabImporter.app
SWIFT = xcrun swiftc -target $(shell uname -m)-apple-macosx13.0 -module-cache-path .cache
IDENTITY ?= -
.PHONY: build test
build:
	mkdir -p $(APP)/Contents/MacOS
	cp Info.plist $(APP)/Contents/
	$(SWIFT) -swift-version 6 -O Sources/*.swift -o $(APP)/Contents/MacOS/SnoreLabImporter
	codesign --force --sign "$(IDENTITY)" --entitlements App.entitlements $(APP)
	codesign --verify --strict $(APP)

test:
	mkdir -p build
	$(SWIFT) Sources/Importer.swift Tests/main.swift -o build/tests
	./build/tests
