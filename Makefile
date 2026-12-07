# make            build bin/swiftpane for this Mac
# make install    build, then install it, the agent skill and the Rex action (see install.sh)
# make dist       universal release archive in dist/, for Apple silicon and Intel, macOS 14 or later
VERSION ?= $(shell git describe --tags --always --dirty 2>/dev/null | sed 's/^v//' || echo dev)
SOURCES = .build/main.swift

bin/swiftpane: .build/main.swift
	@mkdir -p bin
	swiftc -O $(SOURCES) -o $@
	$@ --self-test

# The version and the live preview's host source, then swiftpane.swift, as one main.swift: only
# main.swift may have top-level code, and it runs in order. Errors still point into swiftpane.swift.
.build/main.swift: swiftpane.swift host/PreviewHost.swift FORCE
	@mkdir -p .build
	@{ printf 'let swiftpaneVersion = "%s"\nlet embeddedHostSource = #"""\n' "$(VERSION)"; \
	   cat host/PreviewHost.swift; printf '\n"""#\n'; \
	   echo '#sourceLocation(file: "swiftpane.swift", line: 1)'; cat swiftpane.swift; } > $@.new
	@cmp -s $@.new $@ && rm $@.new || mv $@.new $@

dist: bin/swiftpane
	@rm -rf dist && mkdir -p dist/swiftpane/skills dist/swiftpane/rex
	swiftc -O -target arm64-apple-macos14 $(SOURCES) -o .build/swiftpane-arm64
	swiftc -O -target x86_64-apple-macos14 $(SOURCES) -o .build/swiftpane-x86_64
	lipo -create .build/swiftpane-arm64 .build/swiftpane-x86_64 -output dist/swiftpane/swiftpane
	codesign --force --sign - dist/swiftpane/swiftpane
	dist/swiftpane/swiftpane --self-test
	cp -R skills/swiftpane dist/swiftpane/skills/
	cp rex/swiftpane.lua dist/swiftpane/rex/
	cp README.md LICENSE dist/swiftpane/
	COPYFILE_DISABLE=1 tar -czf dist/swiftpane-macos.tar.gz -C dist swiftpane

install: dist
	SWIFTPANE_ARCHIVE=dist/swiftpane-macos.tar.gz sh install.sh

FORCE:
.PHONY: dist install FORCE
