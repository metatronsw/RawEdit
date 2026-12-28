# Builds the terminal version of RawEdit (macOS, Linux, FreeBSD).
#
#   make                    optimized build: .build/release/rawedit
#   make run FILE=big.txt   build and open a file (ARGS="--hex" passes options)
#   make debug              unoptimized build with assertions
#   make test               run the tests
#   make static             Linux: a build that needs no Swift installed where it runs
#   make install            copy rawedit to $(PREFIX)/bin (default /usr/local/bin);
#                           builds it first only if it has not been built yet
#   make uninstall          remove it from there
#   make clean              delete build output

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

RELEASE_BIN = .build/release/rawedit
DEBUG_BIN   = .build/debug/rawedit

.PHONY: all release debug static run test install uninstall clean help

all: release

release:
	$(SWIFT) build -c release --product rawedit
	@echo "Built $(RELEASE_BIN)"

debug:
	$(SWIFT) build --product rawedit
	@echo "Built $(DEBUG_BIN)"

# The Swift runtime is linked into the program. Linux only: on macOS the runtime is
# part of the system and the ordinary build already runs on any Mac of the same kind.
static:
	$(SWIFT) build -c release --product rawedit --static-swift-stdlib
	@echo "Built $(RELEASE_BIN) (Swift runtime included)"

run: release
	$(RELEASE_BIN) $(ARGS) $(FILE)

test:
	$(SWIFT) test

# Installing does not rebuild what is there: `sudo make install` after `make` only copies.
install:
	@test -x $(RELEASE_BIN) || $(MAKE) release
	install -d "$(BINDIR)"
	install -m 755 $(RELEASE_BIN) "$(BINDIR)/rawedit"
	@echo "Installed $(BINDIR)/rawedit"

uninstall:
	rm -f "$(BINDIR)/rawedit"

clean:
	$(SWIFT) package clean

help:
	@sed -n '1,12p' Makefile
	@echo "Using: $(SWIFT)"
