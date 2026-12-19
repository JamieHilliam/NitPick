# NitPick

A small macOS menu bar utility for color grading on displays with Apple reference presets. NitPick activates HDTV Video (BT.709-BT.1886) when DaVinci Resolve or Final Cut Pro is running, and restores the previous display preset afterward.

- Choose a reference preset or switch manually from the menu bar.
- Optionally switch only while a supported editor is in the foreground.
- Check Resolve project color settings and optionally apply the selected target settings.
- Create Resolve export presets for H.265, H.264 and ProRes 422 HQ.

## Build and run

Requires macOS 13 or later, a display supporting reference modes, and Apple's Swift command-line tools. Resolve integration also requires DaVinci Resolve and Python 3.

```sh
./build.sh
open NitPick.app
```

The build produces a locally signed app. Move it to Applications if desired and enable Launch at Login from its menu. The optional Python scripts can be run from Resolve's Workspace > Scripts > Utility menu after installing them in its Utility scripts folder.

NitPick uses Apple's private MonitorPanel framework to switch display presets. Compatibility can change between macOS releases.
