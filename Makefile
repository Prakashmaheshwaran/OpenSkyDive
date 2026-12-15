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
	cp Resources/Pilot.icns LICENSE Resources/Freefall-LICENSE.txt $(APP)/Contents/Resources/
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

.PHONY: check-live-direct
check-live-direct:
	mkdir -p .build
	swiftc -swift-version 6 -parse-as-library Tests/Live/DirectFixture.swift -o .build/DirectFixture
	swiftc -swift-version 6 $(SOURCES) Tests/Live/DirectExercise.swift -o .build/DirectExercise
	.build/DirectExercise

.PHONY: check-live-vision
check-live-vision:
	mkdir -p .build
	swiftc -swift-version 6 -parse-as-library Tests/Live/DirectFixture.swift -o .build/DirectFixture
	swiftc -swift-version 6 $(SOURCES) Tests/Live/VisualExercise.swift -o .build/VisualExercise
	.build/VisualExercise

.PHONY: check-live-watch
check-live-watch:
	mkdir -p .build
	swiftc -swift-version 6 $(SOURCES) Tests/Live/WatchExercise.swift -o .build/WatchExercise
	.build/WatchExercise $(WATCH_FLAGS)

.PHONY: check-quay
check-quay:
	mkdir -p .build
	swiftc -swift-version 6 $(SOURCES) Tests/Live/ExercisePlanner.swift Tests/Live/QuayExercise.swift -o .build/QuayExercise
	.build/QuayExercise $(QUAY_FLAGS)

.PHONY: check-studio
check-studio:
	mkdir -p .build/studio
	swiftc -swift-version 6 -parse-as-library Tests/Live/Studio.swift -o .build/studio/Studio
	swiftc -swift-version 6 $(SOURCES) Tests/Live/StudioExercise.swift -o .build/studio/StudioExercise
	.build/studio/StudioExercise $(STUDIO_FLAGS)

.PHONY: check-model
check-model:
	mkdir -p .build
	swiftc -swift-version 6 $(SOURCES) Tests/Live/ModelExercise.swift -o .build/ModelExerciseRunner
	.build/ModelExerciseRunner $(MODEL_FLAGS)

.PHONY: check-visual-model
check-visual-model:
	mkdir -p .build
	swiftc -swift-version 6 $(SOURCES) Tests/Live/VisualModelExercise.swift -o .build/VisualModelExercise
	.build/VisualModelExercise

.PHONY: check-transfer
check-transfer:
	mkdir -p .build
	swiftc -swift-version 6 $(SOURCES) Tests/Live/ExercisePlanner.swift Tests/Live/TransferExercise.swift -o .build/TransferExercise
	.build/TransferExercise $(TRANSFER_FLAGS)

.PHONY: check-challenge
check-challenge:
	mkdir -p .build
	swiftc -swift-version 6 $(SOURCES) Tests/Live/ExercisePlanner.swift Tests/Live/ChallengeExercise.swift -o .build/ChallengeExercise
	.build/ChallengeExercise $(CHALLENGE_FLAGS)

.PHONY: check-workflow
check-workflow:
	mkdir -p .build
	swiftc -swift-version 6 $(SOURCES) Tests/Live/ExercisePlanner.swift Tests/Live/WorkflowExercise.swift -o .build/WorkflowExercise
	.build/WorkflowExercise $(WORKFLOW_FLAGS)

.PHONY: check-guide
check-guide:
	mkdir -p .build
	swiftc -swift-version 6 $(SOURCES) Tests/Live/ExercisePlanner.swift Tests/Live/GuideExercise.swift -o .build/GuideExercise
	.build/GuideExercise $(GUIDE_FLAGS)

.PHONY: check-timeline check-visual-history
check-timeline:
	mkdir -p .build
	swiftc -swift-version 6 $(SOURCES) Tests/Live/ExercisePlanner.swift Tests/Live/TimelineExercise.swift -o .build/TimelineExercise
	.build/TimelineExercise $(TIMELINE_FLAGS)

check-visual-history:
	mkdir -p .build
	swiftc -swift-version 6 $(SOURCES) Tests/Live/ExercisePlanner.swift Tests/Live/VisualHistoryExercise.swift -o .build/VisualHistoryExercise
	.build/VisualHistoryExercise $(VISUAL_HISTORY_FLAGS)

.PHONY: check-callouts check-evidence check-everyday
check-callouts:
	mkdir -p .build
	swiftc -swift-version 6 $(SOURCES) Tests/Live/ExercisePlanner.swift Tests/Live/CalloutExercise.swift -o .build/CalloutExercise
	.build/CalloutExercise $(CALLOUT_FLAGS)

check-evidence:
	mkdir -p .build
	swiftc -swift-version 6 $(SOURCES) Tests/Live/ExercisePlanner.swift Tests/Live/EvidenceExercise.swift -o .build/EvidenceExercise
	.build/EvidenceExercise $(EVIDENCE_FLAGS)

check-everyday:
	mkdir -p .build
	swiftc -swift-version 6 $(SOURCES) Tests/Live/ExercisePlanner.swift Tests/Live/EverydayExercise.swift -o .build/EverydayExercise
	.build/EverydayExercise $(EVERYDAY_FLAGS)

.PHONY: check-reading check-canvas check-writing
check-reading:
	mkdir -p .build
	swiftc -swift-version 6 $(SOURCES) Tests/Live/ExercisePlanner.swift Tests/Live/ReadingExercise.swift -o .build/ReadingExercise
	.build/ReadingExercise $(READING_FLAGS)

check-canvas:
	mkdir -p .build
	swiftc -swift-version 6 $(SOURCES) Tests/Live/ExercisePlanner.swift Tests/Live/CanvasExercise.swift -o .build/CanvasExercise
	.build/CanvasExercise $(CANVAS_FLAGS)

check-writing:
	mkdir -p .build
	swiftc -swift-version 6 $(SOURCES) Tests/Live/ExercisePlanner.swift Tests/Live/WritingExercise.swift -o .build/WritingExercise
	.build/WritingExercise $(WRITING_FLAGS)
