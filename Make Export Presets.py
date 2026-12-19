#!/usr/bin/env python3
"""
Make Export Presets — adds NitPick render presets to DaVinci Resolve's Deliver page.
Color tags are 'Same as Project', so with a Rec.709-A timeline the export plays back in
QuickTime / browsers / phones looking the same as your viewer.

Run from Resolve (Workspace › Scripts › Utility › Make Export Presets) or Terminal.
Safe to re-run: it replaces its own presets and leaves every other preset alone.
"""
import subprocess

FUSIONSCRIPT = "/Applications/DaVinci Resolve/DaVinci Resolve.app/Contents/Libraries/Fusion/fusionscript.so"

COMMON = {"ColorSpaceTag": "Same as Project", "GammaTag": "Same as Project",
          "ExportVideo": True, "ExportAudio": True, "SelectAllFrames": True}

PRESETS = [
    # name, format, codec, extra settings
    ("NP 1 - Main H.265 (Web + Archive)", "mp4", "H265",
     {"VideoQuality": 80000, "EncodingProfile": "Main10", "NetworkOptimization": True, "AudioCodec": "aac"}),
    ("NP 2 - Social H.264 (Instagram, TikTok)", "mp4", "H264",
     {"VideoQuality": 40000, "NetworkOptimization": True, "AudioCodec": "aac"}),
    ("NP 3 - Master ProRes 422 HQ", "mov", "ProRes422HQ", {"AudioCodec": "lpcm"}),
]


def get_resolve():
    r = globals().get("resolve")
    if r:
        return r
    import importlib.machinery, importlib.util
    loader = importlib.machinery.ExtensionFileLoader("fusionscript", FUSIONSCRIPT)
    spec = importlib.util.spec_from_file_location("fusionscript", FUSIONSCRIPT, loader=loader)
    mod = importlib.util.module_from_spec(spec)
    loader.exec_module(mod)
    return mod.scriptapp("Resolve")


def main():
    resolve = get_resolve()
    project = resolve.GetProjectManager().GetCurrentProject() if resolve else None
    if not project:
        print("Open a project in DaVinci Resolve first.")
        return

    existing = project.GetRenderPresetList()
    report = []
    for name, fmt, codec, extra in PRESETS:
        if name in existing:
            project.DeleteRenderPreset(name)
        ok = project.SetCurrentRenderFormatAndCodec(fmt, codec)
        settings = dict(COMMON, **extra)
        bad = [k for k, v in settings.items() if not project.SetRenderSettings({k: v})]
        saved = ok and project.SaveAsNewRenderPreset(name)
        report.append(f"{'✅' if saved else '❌'} {name}" + (f"  (ignored: {', '.join(bad)})" if bad else ""))

    msg = "Export presets — find them in the Deliver page preset bar:\n\n" + "\n".join(report)
    print(msg)
    if globals().get("resolve"):  # ran from Resolve's menu: show a dialog too
        esc = msg.replace("\\", "\\\\").replace('"', '\\"')
        subprocess.run(["osascript", "-e", f'display dialog "{esc}" with title "NitPick" buttons {{"OK"}}'])


main()
