.PHONY: check
check:
	swift build
	swiftc -swift-version 6 Sources/OpenSkyDive/Pipeline.swift Tests/Checks.swift -o .build/checks
	.build/checks
