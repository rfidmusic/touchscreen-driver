# Touch'd

A user-space macOS driver for USB touchscreens. macOS treats many of them as a mouse or a giant
trackpad; Touch'd makes touches land where your finger is and adds Windows-style gestures.

It works with any touchscreen that follows the HID digitizer standard (what Windows calls a
"HID-compliant touch screen"), because it reads the report format from the device itself. Developed
with an ILITEK panel (222A:0001); other panels are covered by synthetic tests only.

Builds for macOS 13 or later, Apple silicon and Intel. So far it has only been run on macOS 27 on
Apple silicon; reports from other versions are welcome.

## Gestures

| Fingers | Gesture | Result |
|---|---|---|
| 1 | tap, double tap, triple tap | click, double click, triple click |
| 1 | drag | left drag |
| 1 | press, hold, release | right click |
| 2 | drag | scroll |
| 2 | pinch | zoom (Cmd+= / Cmd+-) |
| 2 | quick tap | right click |
| 3+ | swipe up / down | Mission Control / App Exposé |
| 3+ | swipe left / right | switch Space |

## Install

Needs the Xcode command line tools.

```bash
cd touchd && make install
```

This builds `Touch'd.app`, copies it to `/Applications`, turns on Launch at Login and starts it.
Allow **Input Monitoring** and **Accessibility** when macOS asks. The build is signed with your Apple
Development certificate if you have one (free), so permissions survive rebuilds; without one it is
signed ad hoc and macOS asks again after each rebuild.

## Use

- **Trust:** Touch'd asks before it uses a new touchscreen. Until you answer, its touches do nothing.
  Change your mind under *Trusted Touchscreens* in the menu bar item.
- **Display:** each display then shows "Touch this screen" in turn; touch it when it appears on the
  touchscreen. Repeat with *Identify Display…*.
- **Calibrate Touch…:** tap 12 squares. Fingers tend to land a little beside what you aim at, usually
  in the same direction; Touch'd measures that and corrects every touch.
- **Large Window Buttons:** tap on or near a window's close, minimize and zoom buttons to get
  finger-sized ones. They go away after 4 seconds or when you touch elsewhere.
- **Snap Taps to Controls:** a tap that lands on empty space within about 10 points of a button, link
  or checkbox clicks that control. Works in apps that describe their controls to macOS accessibility.
- **Return Mouse After Touch:** puts the mouse back where it was after each touch.
- **Pause:** hands the touchscreen back to macOS.

An app that reads the touchscreen itself can have Touch'd let go while it runs. It must be signed by
the same team as Touch'd. Restart Touch'd after changing the list:

```bash
defaults write local.touchscreen-driver.touchd yieldToApps -array BUNDLE.ID
```

## Limits

- Other apps get mouse, scroll and key events, not separate touch points: macOS has no public way to
  deliver those from user space.
- macOS has one cursor, so a touch moves it.
- "Don't Trust" leaves the device to macOS, which still treats it as a mouse. Touch'd cannot block a
  USB device.
- An exact copy of a trusted touchscreen counts as the same one, and other programs running as you
  can edit the saved answers.

## How it works

- `TouchHID.swift` parses the report descriptor and decodes reports, including devices that split one
  frame over several reports. It also does what Windows does at connect, which switches many panels
  from mouse mode to multitouch: it reads the Contact Count Maximum and certification features and
  sets Device Mode.
- `Gestures.swift` turns touches into actions; `Output.swift` posts them as events.
- `Calibrate.swift` measures and corrects the typical miss.
- `TapSnap.swift` finds the control nearest to a tap.
- `WindowButtons.swift` shows the large window buttons and presses the real ones.
- `Identify.swift` and `Trust.swift` are the two on-screen questions.
- `main.swift` finds devices and takes exclusive control of their touch and mouse interfaces.
  Keyboard and media-key interfaces stay with macOS.

## Develop

In `touchd/`:

- `make test`: gesture, tap snapping, calibration and HID parser tests
- `make buttontest`: large window buttons test (shows them briefly)
- `make trusttest`: trust prompt test (shows the prompt briefly)
- `make run`: build and run with a log in `~/Library/Logs/touchd.log`
- `make touchviz`: draws every touch point

`tools/hidlog` logs raw reports from a touchscreen; `tools/gesturedump` prints trackpad gesture events.

## License

GPL-2.0-or-later, see [LICENSE](LICENSE). The Linux `hid-multitouch` driver (GPL-2.0-or-later) was
used as a reference for touchscreen behaviour.
