APP := build/蓝色大肥鱼.app
PRODUCT := DeskPet
BUILD_CONFIG := release
SWIFT_FLAGS ?=
SIGNING_IDENTITY ?= auto
SIGNER := $(dir $(APP)).$(patsubst 蓝色大肥鱼.app,DeskPet.app,$(notdir $(APP))).signer
TEST_APP := build/tests/蓝色大肥鱼.app
EXE := $(APP)/Contents/MacOS/DeskPet
SOURCES := $(wildcard Sources/DeskPetCore/*.swift Sources/$(PRODUCT)/*.swift)
MOVIES := $(wildcard Art/Movies/*.mov) Art/Movies/catalog.json
FONT := Resources/Fonts/上首软糖体.ttf
ART := Art/DeepSeekTemplate.svg

.PHONY: build run test unit-test clean FORCE
build: $(APP)/Contents/_CodeSignature/CodeResources

$(SIGNER): FORCE
	@sh Scripts/select-signing-identity.sh "$@" "$(SIGNING_IDENTITY)"

RELEASE_FLAGS := $(if $(filter release,$(BUILD_CONFIG)),-Xswiftc -Osize -Xlinker -dead_strip)

$(EXE): $(SOURCES) Makefile Package.swift Package.resolved | $(SIGNER)
	@mkdir -p $(dir $@)
	swift build -c $(BUILD_CONFIG) --product $(PRODUCT) --disable-automatic-resolution $(RELEASE_FLAGS) $(SWIFT_FLAGS)
	cp "$$(swift build -c $(BUILD_CONFIG) --show-bin-path $(RELEASE_FLAGS) $(SWIFT_FLAGS))/$(PRODUCT)" "$@"
ifeq ($(BUILD_CONFIG),release)
	strip -x "$@"
endif

$(APP)/Contents/Resources/AppIcon.icns: Resources/AppIcon.png Scripts/build-icon.sh
	sh Scripts/build-icon.sh "$<" "$@"

$(APP)/Contents/_CodeSignature/CodeResources: $(APP)/Contents/Resources/AppIcon.icns $(EXE) $(SIGNER) Info.plist $(ART) $(MOVIES) $(FONT) Art/NOTICE.md
	@mkdir -p $(APP)/Contents/Resources
	cp Info.plist $(APP)/Contents/
ifeq ($(APP),$(TEST_APP))
	plutil -replace CFBundleIdentifier -string lab.deskpet.whale.selftest "$(APP)/Contents/Info.plist"
endif
	@rm -rf "$(APP)/Contents/Resources/Games" "$(APP)/Contents/Resources/Bilibili.js" "$(APP)/Contents/Resources/"*.tiff
	@mkdir -p "$(APP)/Contents/Resources/Movies" "$(APP)/Contents/Resources/Fonts"
	cp "$(FONT)" "$(APP)/Contents/Resources/Fonts/"
	rsync -a --delete Art/Movies/ "$(APP)/Contents/Resources/Movies/"
	cp $(ART) Art/NOTICE.md $(APP)/Contents/Resources/
	@identity=$$(cat "$(SIGNER)"); \
	if [ "$$identity" = - ] && [ "$(SIGNING_IDENTITY)" = auto ]; then \
	    echo "未找到开发或桌宠专用自签证书，正在使用临时签名。重编后可能需要重新授权。" >&2; \
	fi; \
	codesign --force --sign "$$identity" "$(APP)"
	codesign --verify --strict "$(APP)"

run: build
	open $(APP)

TESTING_PLUGINS := $(wildcard /Library/Developer/CommandLineTools/usr/lib/swift/host/plugins/testing)
TESTING_FLAGS := $(if $(TESTING_PLUGINS),-Xswiftc -plugin-path -Xswiftc $(TESTING_PLUGINS))

unit-test:
	swift test --disable-automatic-resolution --enable-swift-testing --disable-xctest $(TESTING_FLAGS) $(SWIFT_FLAGS)

test:
	sh Tests/Signing.sh
	swift test --disable-automatic-resolution --enable-swift-testing --disable-xctest $(TESTING_FLAGS) $(SWIFT_FLAGS)
	$(MAKE) APP="$(TEST_APP)" PRODUCT=DeskPetSelfTest BUILD_CONFIG=debug SIGNING_IDENTITY=- SWIFT_FLAGS="$(SWIFT_FLAGS)" build
	$(TEST_APP)/Contents/MacOS/DeskPet --self-test

clean:
	rm -rf build .build
