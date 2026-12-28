APP := build/Fast User Switcher.app
FLAGS := -swift-version 5 -target $(shell uname -m)-apple-macosx14.0

.PHONY: all test
all:
	mkdir -p "$(APP)/Contents/MacOS"
	plutil -lint Info.plist
	cp Info.plist "$(APP)/Contents/"
	xcrun swiftc $(FLAGS) -O Sources/*.swift -o "$(APP)/Contents/MacOS/FastUserSwitcher"
	codesign --force --sign - --timestamp=none "$(APP)"
	codesign --verify --strict "$(APP)"

test:
	mkdir -p build
	xcrun swiftc $(FLAGS) Sources/Core.swift Tests/main.swift -o build/tests
	build/tests
