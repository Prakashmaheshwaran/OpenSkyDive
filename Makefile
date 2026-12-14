APP := .build/OpenSkyDive.app
SOURCES := $(filter-out %/Runner.swift,$(wildcard Sources/OpenSkyDive/*.swift))

.PHONY: check benchmark app run
check: .build/ButtonLab
	swift build
	swiftc -swift-version 6 $(SOURCES) $(wildcard Tests/*.swift) -o .build/checks
	.build/checks
	.build/ButtonLab --check
	plutil -lint Resources/Info.plist Resources/Distribution.entitlements
	bash -n Scripts/package-dmg.sh
	bash -n Scripts/verify-release.sh
	python3 -B -m unittest discover -s Tests -p test_signing.py

benchmark:
	swift run -c release OpenSkyDive --benchmark

app:
	swift build -c release
	mkdir -p $(APP)/Contents/MacOS $(APP)/Contents/Resources
	cp Resources/Pilot.icns $(APP)/Contents/Resources/
	cp Resources/Info.plist $(APP)/Contents/
	cp "$$(swift build -c release --show-bin-path)/OpenSkyDive" $(APP)/Contents/MacOS/
	codesign --force --sign - $(APP)
	codesign --verify --strict $(APP)

run: app
	open $(APP)

.PHONY: benchmark-motion benchmark-venus
benchmark-motion:
	swift run -c release OpenSkyDive --benchmark-motion

benchmark-venus:
	swift run -c release OpenSkyDive --fixtures | uv run --no-project --script Scripts/venus.py

.PHONY: benchmark-dexter
benchmark-dexter:
	swift build -c release
	.build/release/OpenSkyDive --fixtures | bash Scripts/dexter.sh

.PHONY: button-lab
button-lab: .build/ButtonLab
	.build/ButtonLab

.build/ButtonLab: Scripts/ButtonLab.swift $(addprefix Sources/OpenSkyDive/,Pipeline.swift Accessibility.swift Fusion.swift ReviewPanel.swift)
	mkdir -p .build
	swiftc -swift-version 6 $^ -o $@

.PHONY: benchmark-stream
benchmark-stream:
	swift run -c release OpenSkyDive --benchmark-stream

.PHONY: dmg
dmg:
	bash Scripts/package-dmg.sh

.PHONY: check-live
check-live:
	mkdir -p .build
	swiftc -swift-version 6 -parse-as-library Tests/Live/Fixture.swift -o .build/LiveFixture
	swiftc -swift-version 6 $(SOURCES) Tests/Live/Exercise.swift -o .build/Exercise
	.build/Exercise

.PHONY: notarized-dmg
notarized-dmg:
	bash Scripts/package-dmg.sh --notarize
