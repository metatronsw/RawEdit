# Builds the terminal version of RawEdit (macOS, Linux, FreeBSD).
#
#   make                    optimized build: .build/release/rawedit
#   make run FILE=big.txt   build and open a file (ARGS="--hex" passes options)
#   make debug              unoptimized build with assertions
#   make test               run the tests
#   make install            copy rawedit to $(PREFIX)/bin (default /usr/local/bin)
#   make uninstall          remove it from there
#   make clean              delete build output

SWIFT   ?= swift
PREFIX  ?= /usr/local
DESTDIR ?=
BINDIR   = $(DESTDIR)$(PREFIX)/bin

RELEASE_BIN = .build/release/rawedit
DEBUG_BIN   = .build/debug/rawedit

.PHONY: all release debug run test install uninstall clean help

all: release

release:
	$(SWIFT) build -c release --product rawedit
	@echo "Built $(RELEASE_BIN)"

debug:
	$(SWIFT) build --product rawedit
	@echo "Built $(DEBUG_BIN)"

run: release
	$(RELEASE_BIN) $(ARGS) $(FILE)

test:
	$(SWIFT) test

install: release
	install -d "$(BINDIR)"
	install -m 755 $(RELEASE_BIN) "$(BINDIR)/rawedit"
	@echo "Installed $(BINDIR)/rawedit"

uninstall:
	rm -f "$(BINDIR)/rawedit"

clean:
	$(SWIFT) package clean

help:
	@sed -n '1,10p' Makefile
