APP := build/DeskTapMorse.app
BIN := $(APP)/Contents/MacOS/DeskTap
SOURCES := Sources/DeskTap.m Sources/MorseInput.m
ZIP := build/DeskTapMorse-macos-arm64.zip

.PHONY: all run release
all: $(BIN)

$(BIN): $(SOURCES) Sources/MorseInput.h Info.plist LICENSE THIRD_PARTY_NOTICES.md Makefile
	mkdir -p "$(APP)/Contents/MacOS" "$(APP)/Contents/Resources"
	cp Info.plist "$(APP)/Contents/Info.plist"
	cp LICENSE "$(APP)/Contents/Resources/LICENSE"
	cp THIRD_PARTY_NOTICES.md "$(APP)/Contents/Resources/THIRD_PARTY_NOTICES.md"
	xcrun clang -arch arm64 -mmacosx-version-min=14.0 -fobjc-arc -O2 \
		-Wall -Wextra -Wno-unused-parameter -framework AppKit -framework IOKit \
		-framework QuartzCore $(SOURCES) -o "$(BIN)"
	codesign --force --sign - "$(APP)"

run: $(BIN)
	open -n "$(APP)"

release: $(BIN)
	codesign --verify --strict "$(APP)"
	ditto -c -k --keepParent "$(APP)" "$(ZIP)"
	cd build && shasum -a 256 DeskTapMorse-macos-arm64.zip > SHA256SUMS.txt
