# Builds RawEdit: the terminal version (macOS, Linux, FreeBSD) and the macOS app.
#
#   make                    optimized build: .build/release/rawedit
#   make run FILE=big.txt   build and open a file (ARGS="--hex" passes options)
#   make app                macOS: build RawEdit.app (the graphical version)
#   make debug-app          macOS: the same as an unoptimized build with assertions
#   make run-app FILE=...   macOS: build RawEdit.app and open it (with a file)
#   make ios                macOS with Xcode: build the app for the iPad and iPhone simulator
#   make icon               macOS: make the app's icon again from Support/macOS/AppIcon.png
#   make debug              unoptimized build with assertions
#   make test               run all the tests (make test-kit: only the shared core's)
#   make static             Linux: a build that needs no Swift installed where it runs
#   make install            build, then copy rawedit to $(PREFIX)/bin
#                           (default /usr/local/bin)
#   make uninstall          remove it from there
#   make clean              delete build output
#
# Build output goes to .build; to put it elsewhere: make BUILD=/some/folder

# Swift 6 or newer is needed. If the `swift` on the PATH is older (as with an older
# Xcode), a separately installed toolchain is looked for: swiftly, then the
# swift.org toolchains. To name one yourself: make SWIFT=/path/to/swift
SWIFT_CANDIDATES = swift \
	$(HOME)/.swiftly/bin/swift \
	/Library/Developer/Toolchains/swift-latest.xctoolchain/usr/bin/swift \
	$(HOME)/Library/Developer/Toolchains/swift-latest.xctoolchain/usr/bin/swift
SWIFT ?= $(shell for s in $(SWIFT_CANDIDATES); do \
	v=`$$s --version 2>/dev/null | sed -n 's/.*Swift version \([0-9][0-9]*\).*/\1/p' | head -1`; \
	if [ -n "$$v" ] && [ "$$v" -ge 6 ]; then echo $$s; exit 0; fi; done; echo swift)
PREFIX  ?= /usr/local
DESTDIR ?=
BINDIR   = $(DESTDIR)$(PREFIX)/bin

BUILD   ?= .build
SWIFTFLAGS = --scratch-path $(BUILD)

RELEASE_BIN = $(BUILD)/release/rawedit
DEBUG_BIN   = $(BUILD)/debug/rawedit
APP         = RawEdit.app
# What `make app` builds: release, or debug (as `make debug-app` asks for).
CONFIG     ?= release

.PHONY: all release debug static run app debug-app run-app ios icon test test-kit test-views install uninstall clean help

all: release

release:
	$(SWIFT) build -c release --product rawedit $(SWIFTFLAGS)
	@echo "Built $(RELEASE_BIN)"

debug:
	$(SWIFT) build --product rawedit $(SWIFTFLAGS)
	@echo "Built $(DEBUG_BIN)"

# The Swift runtime is linked into the program. Linux only: on macOS the runtime is
# part of the system and the ordinary build already runs on any Mac of the same kind.
static:
	$(SWIFT) build -c release --product rawedit --static-swift-stdlib $(SWIFTFLAGS)
	@echo "Built $(RELEASE_BIN) (Swift runtime included)"

run: release
	$(RELEASE_BIN) $(ARGS) $(FILE)

# The graphical version for macOS, as an application bundle in this folder.
app:
	$(SWIFT) build -c $(CONFIG) --product RawEditMac $(SWIFTFLAGS)
	rm -rf "$(APP)"
	mkdir -p "$(APP)/Contents/MacOS" "$(APP)/Contents/Resources"
	cp "$(BUILD)/$(CONFIG)/RawEditMac" "$(APP)/Contents/MacOS/RawEdit"
	cp Support/macOS/Info.plist "$(APP)/Contents/Info.plist"
	cp Support/macOS/AppIcon.icns "$(APP)/Contents/Resources/AppIcon.icns"
	codesign --force --sign - "$(APP)"
	@echo "Built $(APP) ($(CONFIG))"

debug-app:
	$(MAKE) app CONFIG=debug

# The icon file the app carries, in all the sizes the system asks for, from one
# 1024 x 1024 picture. Only needed again when that picture changes.
ICONSET = $(BUILD)/AppIcon.iconset
ios:
	xcodebuild -quiet -project RawEdit.xcodeproj -scheme iOS -configuration Debug -sdk iphonesimulator \
		-destination 'generic/platform=iOS Simulator' -derivedDataPath "$(abspath $(BUILD))/ios" build
	@echo "Built $(BUILD)/ios/Build/Products/Debug-iphonesimulator/RawEdit.app"

icon:
	mkdir -p "$(ICONSET)"
	for size in 16 32 128 256 512; do \
		sips -z $$size $$size Support/macOS/AppIcon.png --out "$(ICONSET)/icon_$${size}x$${size}.png" >/dev/null; \
		sips -z $$((size * 2)) $$((size * 2)) Support/macOS/AppIcon.png --out "$(ICONSET)/icon_$${size}x$${size}@2x.png" >/dev/null; \
	done
	iconutil -c icns "$(ICONSET)" -o Support/macOS/AppIcon.icns
	@echo "Made Support/macOS/AppIcon.icns"

run-app: app
	open "$(APP)" $(if $(FILE),--args $(ARGS) "$(abspath $(FILE))",)

test: test-kit test-views
	$(SWIFT) test $(SWIFTFLAGS)

# The shared core and the views are packages of their own, with their own tests.
test-kit:
	$(SWIFT) test --package-path RawEditKit --scratch-path "$(abspath $(BUILD))/kit"

# AppKit views and the Markdown preview: only on macOS.
test-views:
	if [ "$$(uname)" = Darwin ]; then \
		$(SWIFT) test --package-path RawEditViews --scratch-path "$(abspath $(BUILD))/views" && \
		$(SWIFT) test --package-path RawEditMarkdown --scratch-path "$(abspath $(BUILD))/markdown" && \
		$(SWIFT) test --package-path RawEditMarkdownEngine --scratch-path "$(abspath $(BUILD))/engine" && \
		$(SWIFT) test --package-path RawEditHTML --scratch-path "$(abspath $(BUILD))/html"; fi

install: release
	install -d "$(BINDIR)"
	install -m 755 $(RELEASE_BIN) "$(BINDIR)/rawedit"
	@echo "Installed $(BINDIR)/rawedit"

uninstall:
	rm -f "$(BINDIR)/rawedit"

clean:
	$(SWIFT) package clean $(SWIFTFLAGS)
	rm -rf "$(APP)"

help:
	@sed -n '1,18p' Makefile
	@echo "Using: $(SWIFT)"
