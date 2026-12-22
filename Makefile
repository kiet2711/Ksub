.PHONY: help ipa apk

IPA_NAME := Ksub-iOS-Release-Unsigned.ipa
APK_NAME := Ksub-APK-Release.apk

help:
	@echo "Các lệnh build:"
	@echo "  make ipa   Build iOS IPA không ký -> ./$(IPA_NAME)"
	@echo "  make apk   Build Android APK ARM64 -> ./$(APK_NAME)"

ipa:
	flutter pub get
	flutter build ios --release --no-codesign --no-pub
	rm -rf build/ios/ipa_payload "$(IPA_NAME)"
	mkdir -p build/ios/ipa_payload/Payload
	cp -R build/ios/iphoneos/Runner.app build/ios/ipa_payload/Payload/
	cd build/ios/ipa_payload && zip -qry "$(CURDIR)/$(IPA_NAME)" Payload
	rm -rf build/ios/ipa_payload
	@echo "Đã tạo: $(CURDIR)/$(IPA_NAME)"

apk:
	flutter pub get
	flutter build apk --release --target-platform android-arm64 --no-pub
	cp build/app/outputs/flutter-apk/app-release.apk "$(APK_NAME)"
	@echo "Đã tạo: $(CURDIR)/$(APK_NAME)"
