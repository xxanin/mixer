APP     := build/Mixer.app
BIN     := .build/release/Mixer
ICON    := Resources/AppIcon.icns
INSTALL := $(HOME)/Applications/Mixer.app
# A stable self-signed identity keeps Accessibility and audio access across rebuilds; ad hoc otherwise.
SIGN    ?= $(shell security find-identity -p codesigning 2>/dev/null | grep -q '"Local Code Signing"' && echo "Local Code Signing" || echo -)

.PHONY: all app build run install uninstall clean selftest icon dist

all: app

build:
	swift build -c release

$(ICON): scripts/make-icon.swift
	swift scripts/make-icon.swift $(ICON)

icon: $(ICON)

app: build $(ICON)
	rm -rf $(APP)
	mkdir -p $(APP)/Contents/MacOS $(APP)/Contents/Resources
	cp $(BIN) $(APP)/Contents/MacOS/Mixer
	cp Resources/Info.plist $(APP)/Contents/Info.plist
	cp $(ICON) $(APP)/Contents/Resources/AppIcon.icns
	codesign --force --sign "$(SIGN)" --timestamp=none $(APP)
	@echo "Built $(APP)"

dist: app
	rm -f build/Mixer.zip
	ditto -c -k --keepParent $(APP) build/Mixer.zip
	@echo "Built build/Mixer.zip"

selftest: build
	$(BIN) --selftest

run: app
	-pkill -x Mixer
	open $(APP)

install: app
	-pkill -x Mixer
	rm -rf $(INSTALL)
	mkdir -p $(HOME)/Applications
	cp -R $(APP) $(INSTALL)
	open $(INSTALL)
	@echo "Installed to $(INSTALL)"

uninstall:
	-pkill -x Mixer
	rm -rf $(INSTALL)

clean:
	rm -rf .build build
