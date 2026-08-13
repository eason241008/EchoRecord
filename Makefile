.PHONY: project test clean

project:
	@command -v xcodegen >/dev/null || (echo "请先运行: brew install xcodegen" && exit 1)
	xcodegen generate

test: project
	xcodebuild -project MacSMSLedger.xcodeproj -scheme MacSMSLedger -destination 'platform=macOS' test

clean:
	xcodebuild -project MacSMSLedger.xcodeproj -scheme MacSMSLedger clean
