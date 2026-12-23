SHELL := /bin/bash
export CLANG_MODULE_CACHE_PATH := $(CURDIR)/.build/ModuleCache
LAB := .build/JellyLab.app
PEER := $(LAB)/Contents/Helpers/JellyTarget.app
FINDER := .build/JellyFinder.app
COMMON := $(wildcard Sources/Core/*.swift Sources/Shared/*.swift Sources/Rendering/*.swift)
MAIN := $(wildcard Sources/Lab/*.swift)
TARGET := $(wildcard Sources/Peer/*.swift)

.PHONY: build run demo pacing collide relay debug probe compare investigate transaction test finder
build: .build/signed

.build/%.air: Sources/Rendering/%.metal Makefile
	mkdir -p .build
	xcrun -sdk macosx metal -fmodules-cache-path="$(CLANG_MODULE_CACHE_PATH)" -c $< -o $@

.build/Shaders.metallib: .build/Cloth.air .build/Burn.air
	xcrun -sdk macosx metallib $^ -o $@

.build/signed: $(COMMON) $(MAIN) $(TARGET) Makefile Info.plist.in .build/Shaders.metallib
	mkdir -p $(LAB)/Contents/{MacOS,Resources} $(PEER)/Contents/{MacOS,Resources}
	cp .build/Shaders.metallib $(LAB)/Contents/Resources/
	cp .build/Shaders.metallib $(PEER)/Contents/Resources/
	sed 's/APP_NAME/JellyLab/g' Info.plist.in > $(LAB)/Contents/Info.plist
	sed 's/APP_NAME/JellyTarget/g' Info.plist.in > $(PEER)/Contents/Info.plist
	swiftc -O $(COMMON) Sources/Lab/SkyLight.swift $(TARGET) -o $(PEER)/Contents/MacOS/JellyTarget
	swiftc -O $(COMMON) $(MAIN) -o $(LAB)/Contents/MacOS/JellyLab
	codesign --force --sign - $(PEER)
	codesign --force --sign - $(LAB)
	codesign --verify --deep --strict $(LAB)
	touch $@

run: build
	set -o pipefail; $(LAB)/Contents/MacOS/JellyLab 2>&1 | tee .build/run.log

demo: build
	set -o pipefail; $(LAB)/Contents/MacOS/JellyLab --demo 2>&1 | tee .build/demo.log

pacing: build
	set -o pipefail; $(LAB)/Contents/MacOS/JellyLab --demo --pacing 2>&1 | tee .build/pacing.log

collide: build
	set -o pipefail; $(LAB)/Contents/MacOS/JellyLab --collide 2>&1 | tee .build/collide.log

relay: build
	set -o pipefail; $(LAB)/Contents/MacOS/JellyLab --demo --relay 2>&1 | tee .build/relay.log

finder: .build/finder-signed
	set -o pipefail; $(FINDER)/Contents/MacOS/JellyFinder 2>&1 | tee .build/finder.log

.build/finder-signed: $(COMMON) Sources/Lab/SkyLight.swift $(wildcard Sources/Finder/*.swift) Makefile Info.plist.in
	mkdir -p $(FINDER)/Contents/MacOS
	sed 's/APP_NAME/JellyFinder/g' Info.plist.in > $(FINDER)/Contents/Info.plist
	swiftc -O $(filter %.swift,$^) -o $(FINDER)/Contents/MacOS/JellyFinder
	codesign --force --sign - $(FINDER)
	codesign --verify --strict $(FINDER)
	touch $@

debug: build
	set -o pipefail; $(LAB)/Contents/MacOS/JellyLab --debug 2>&1 | tee .build/debug.log

transaction: build
	set -o pipefail; $(LAB)/Contents/MacOS/JellyLab --transaction 2>&1 | tee .build/transaction.log

probe: build
	csrutil status
	set -o pipefail; $(LAB)/Contents/MacOS/JellyLab --probe 2>&1 | tee .build/probe.log

compare investigate: build
	csrutil status
	@set -o pipefail; { \
		status=0; \
		for mode in --direct --transaction; do \
			echo "Testing $$mode"; \
			$(LAB)/Contents/MacOS/JellyLab --external --$(if $(filter investigate,$@),investigate,probe) "$$mode" || status=$$?; \
			if ((status > 1)); then exit $$status; fi; \
		done; \
		exit $$status; \
	} 2>&1 | tee .build/$@.log

test: .build/tests
	.build/tests

.build/tests: $(COMMON) Sources/Lab/SkyLight.swift $(filter-out Sources/Peer/main.swift,$(TARGET)) Sources/Finder/PreviewLayout.swift Sources/Finder/CaptureOutput.swift Tests/Contacts.swift Tests/Shape.swift Tests/Fingers.swift Tests/main.swift Makefile
	mkdir -p .build
	swiftc $(filter %.swift,$^) -o $@

.PHONY: meshbench
meshbench: .build/meshbench .build/Refine.metallib
	.build/meshbench

.build/meshbench: $(wildcard Sources/Core/*.swift) Benchmarks/Mesh/main.swift Makefile
	mkdir -p .build
	swiftc -O $(filter %.swift,$^) -o $@

.build/Refine.metallib: Benchmarks/Mesh/Refine.metal Makefile
	mkdir -p .build
	xcrun -sdk macosx metal -fmodules-cache-path="$(CLANG_MODULE_CACHE_PATH)" -c $< -o .build/Refine.air
	xcrun -sdk macosx metallib .build/Refine.air -o $@
