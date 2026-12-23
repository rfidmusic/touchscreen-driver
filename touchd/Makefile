SRC = Sources/TouchHID.swift Sources/Gestures.swift Sources/Output.swift Sources/StatusMenu.swift Sources/Identify.swift Sources/Trust.swift Sources/WindowButtons.swift Sources/TapSnap.swift Sources/Calibrate.swift Sources/main.swift
APP = Touch'd.app

# Oldest macOS supported; keep LSMinimumSystemVersion in packaging/Info.plist the same.
MACOS = 13.0

# Universal: Apple silicon and Intel.
touchd: $(SRC) Makefile
	swiftc -O -target arm64-apple-macos$(MACOS) -o $@-arm64 $(SRC)
	swiftc -O -target x86_64-apple-macos$(MACOS) -o $@-x86_64 $(SRC)
	lipo -create -output $@ $@-arm64 $@-x86_64
	rm -f $@-arm64 $@-x86_64

test: Tests/gesture/main.swift Sources/Gestures.swift hidtest snaptest caltest
	swiftc -o gesture-tests Sources/Gestures.swift Tests/gesture/main.swift && ./gesture-tests

# Generic HID parser: real ILITEK descriptor + generated reports, synthetic hybrid and single-touch screens.
hidtest: Sources/TouchHID.swift Tests/hid/main.swift
	swiftc -o hid-tests Sources/TouchHID.swift Tests/hid/main.swift && ./hid-tests Tests/hid

# Which control a tap snaps to.
snaptest: Sources/TapSnap.swift Tests/snap/main.swift
	swiftc -o snap-tests Sources/TapSnap.swift Tests/snap/main.swift && ./snap-tests

# Touch calibration arithmetic.
caltest: Sources/Calibrate.swift Tests/calibrate/main.swift
	swiftc -o cal-tests Sources/Calibrate.swift Tests/calibrate/main.swift && ./cal-tests

# Trust prompt: only a mouse click may answer Trust. Shows the prompt briefly, so not part of test.
trusttest: Sources/Trust.swift Tests/trust/main.swift
	swiftc -o trust-tests Sources/Trust.swift Tests/trust/main.swift && ./trust-tests

# Large window buttons. Shows them briefly; the part with a real window needs Accessibility permission
# for the terminal and is skipped without it.
buttontest: Sources/WindowButtons.swift Sources/TapSnap.swift Tests/buttons/main.swift
	swiftc -o button-tests Sources/WindowButtons.swift Sources/TapSnap.swift Tests/buttons/main.swift && ./button-tests

clean:
	rm -rf touchd gesture-tests hid-tests trust-tests button-tests snap-tests cal-tests touchviz touchapptest "$(APP)"

touchviz: Sources/TouchHID.swift Sources/viz/main.swift
	swiftc -O -o $@ Sources/TouchHID.swift Sources/viz/main.swift

touchapptest: Sources/apptest/main.swift
	swiftc -O -o $@ Sources/apptest/main.swift

# Own app bundle, so Input Monitoring / Accessibility are granted to Touch'd only,
# not to the terminal it was started from. Signed with the first Apple Development identity found, so the
# permissions survive rebuilds; falls back to ad-hoc (macOS then asks again after each rebuild).
# The bundle identifier stays local.touchscreen-driver.touchd so permissions granted before the
# rename still apply.
SIGN_ID ?= $(shell security find-identity -v -p codesigning | sed -n 's/.*"\(Apple Development: .*\)"/\1/p' | head -1)

app: touchd packaging/Info.plist
	rm -rf "$(APP)"
	mkdir -p "$(APP)/Contents/MacOS"
	cp packaging/Info.plist "$(APP)/Contents/Info.plist"
	cp touchd "$(APP)/Contents/MacOS/touchd"
	codesign --force --options runtime --timestamp=none --sign "$(if $(SIGN_ID),$(SIGN_ID),-)" --identifier local.touchscreen-driver.touchd "$(APP)"
	codesign --verify --verbose "$(APP)"

# Start the bundle through LaunchServices so macOS attributes permissions to Touch'd.
run: app
	open -n "$(APP)" --stdout $(HOME)/Library/Logs/touchd.log --stderr $(HOME)/Library/Logs/touchd.log --args --log

stop:
	pkill -INT -x touchd || true

# Install into /Applications, point the Launch at Login item at that
# copy, and restart it. Same bundle ID and signature, so permissions carry over.
install: app
	pkill -INT -x touchd || true
	while pgrep -x touchd >/dev/null; do sleep 0.3; done
	rm -rf "/Applications/$(APP)"
	ditto "$(APP)" "/Applications/$(APP)"
	"/Applications/$(APP)/Contents/MacOS/touchd" --launch-at-login off
	"/Applications/$(APP)/Contents/MacOS/touchd" --launch-at-login on
	open "/Applications/$(APP)"
