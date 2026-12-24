.PHONY: project build release test analyze verify clean

PROJECT := MacSMSLedger.xcodeproj
SCHEME := MacSMSLedger
DESTINATION := platform=macOS
DERIVED_DATA := build/DerivedData
RELEASE_APP := $(DERIVED_DATA)/Build/Products/Release/EchoRecord.app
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

.PHONY: ios-project ios-test ios-analyze ipa
IOS_DESTINATION ?= platform=iOS Simulator,name=iPhone 16 Pro
IOS_BUILD := xcodebuild -project EchoRecordiOS.xcodeproj -scheme EchoRecord
IOS_SIM := $(IOS_BUILD) -destination '$(IOS_DESTINATION)' -derivedDataPath build/ios/Sim

ios-project:
	xcodegen generate --spec ios.yml

ios-test: ios-project
	$(IOS_SIM) -parallel-testing-enabled NO test

ios-analyze: ios-project
	$(IOS_SIM) analyze

ipa: ios-project
	$(IOS_BUILD) -configuration Release -destination 'generic/platform=iOS' \
		-derivedDataPath build/ios/Device CODE_SIGNING_ALLOWED=NO clean build
	@set -eu; stage=$$(mktemp -d build/ios/export.XXXXXX); \
		trap 'rm -rf "$$stage"' EXIT; \
		ditto build/ios/Device/Build/Products/Release-iphoneos/EchoRecord.app "$$stage/Payload/EchoRecord.app"; \
		ditto -c -k --norsrc --keepParent "$$stage/Payload" "$$stage/EchoRecord.ipa"; \
		unzip -tq "$$stage/EchoRecord.ipa"; \
		mv "$$stage/EchoRecord.ipa" build/ios/EchoRecord.ipa
