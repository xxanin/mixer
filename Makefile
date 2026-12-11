APP     := build/Mixer.app
BIN     := .build/release/Mixer
ICON    := Resources/AppIcon.icns
INSTALL := $(HOME)/Applications/Mixer.app
# A stable identity keeps Accessibility and audio access across rebuilds
# (ad-hoc signatures change every build). SIGN=- signs ad-hoc instead.
SIGN    ?= Local Code Signing

.PHONY: all app build run install uninstall clean selftest icon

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
