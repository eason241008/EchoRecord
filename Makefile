.PHONY: project build release test analyze verify clean

PROJECT := MacSMSLedger.xcodeproj
SCHEME := MacSMSLedger
DESTINATION := platform=macOS
DERIVED_DATA := build/DerivedData
RELEASE_APP := $(DERIVED_DATA)/Build/Products/Release/MacSMSLedger.app
BUNDLE_ID := com.local.MacSMSLedger

project:
	@command -v xcodegen >/dev/null || (echo "请先运行: brew install xcodegen" && exit 1)
	xcodegen generate

build: project
	xcodebuild -project $(PROJECT) -scheme $(SCHEME) -configuration Debug \
		-destination '$(DESTINATION)' -derivedDataPath $(DERIVED_DATA) \
		CODE_SIGNING_ALLOWED=NO build

release: project
	xcodebuild -project $(PROJECT) -scheme $(SCHEME) -configuration Release \
		-destination '$(DESTINATION)' -derivedDataPath $(DERIVED_DATA) \
		CODE_SIGNING_ALLOWED=NO build
	/usr/bin/codesign --force --deep --sign - --identifier $(BUNDLE_ID) \
		--requirements '=designated => identifier "$(BUNDLE_ID)"' \
		--options runtime "$(RELEASE_APP)"
	/usr/bin/codesign --verify --deep --strict --verbose=2 "$(RELEASE_APP)"

test: project
	xcodebuild -project $(PROJECT) -scheme $(SCHEME) \
		-destination '$(DESTINATION)' -derivedDataPath $(DERIVED_DATA) \
		-enableCodeCoverage YES CODE_SIGNING_ALLOWED=NO test

analyze: project
	xcodebuild -project $(PROJECT) -scheme $(SCHEME) -configuration Debug \
		-destination '$(DESTINATION)' -derivedDataPath $(DERIVED_DATA) \
		CODE_SIGNING_ALLOWED=NO analyze

verify: build release test analyze

clean:
	xcodebuild -project $(PROJECT) -scheme $(SCHEME) \
		-derivedDataPath $(DERIVED_DATA) clean
