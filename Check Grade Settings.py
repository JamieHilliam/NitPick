#!/usr/bin/env python3
"""
Check Grade Settings — makes sure the open DaVinci Resolve project is set up so the
viewer shows what your export will really look like.

Run it:
  • inside Resolve: Workspace › Scripts › Utility › Check Grade Settings
  • from NitPick (it runs this automatically when you open a project)
  • from Terminal: python3 "Check Grade Settings.py" [--target web|tv] [--json] [--fix]

Targets:
  web  -> Rec.709-A   : matches how Apple devices / browsers / YouTube on Mac play your export
  tv   -> Rec.709 Gamma 2.4 : broadcast / calibrated TV standard
"""
import json, os, subprocess, sys

TARGETS = {"web": "Rec.709-A", "tv": "Rec.709 Gamma 2.4"}
PREFS = os.path.expanduser("~/Library/Preferences/Blackmagic Design/DaVinci Resolve/config.dat")
FUSIONSCRIPT = "/Applications/DaVinci Resolve/DaVinci Resolve.app/Contents/Libraries/Fusion/fusionscript.so"


def get_resolve():
    r = globals().get("resolve")  # defined when run from Resolve's Scripts menu
    if r:
        return r
    import importlib.machinery, importlib.util
    loader = importlib.machinery.ExtensionFileLoader("fusionscript", FUSIONSCRIPT)
    spec = importlib.util.spec_from_file_location("fusionscript", FUSIONSCRIPT, loader=loader)
    mod = importlib.util.module_from_spec(spec)
    loader.exec_module(mod)
    return mod.scriptapp("Resolve")


def saved_target():
    try:
        out = subprocess.run(["defaults", "read", "local.nitpick", "resolveTarget"],
                             capture_output=True, text=True).stdout.strip()
        return out if out in TARGETS else "web"
    except Exception:
        return "web"


def mac_profile_pref_on():
    try:
        with open(PREFS, "r", errors="ignore") as f:
            for line in f:
                if line.strip().startswith("Local.GUI.EnableDisplayColorProfile"):
                    return line.strip().endswith("1")
    except OSError:
        pass
    return None  # unknown


def check(project, target):
    """Returns a list of issues: {msg, key, value} (key/value set when we can fix it)."""
    want = TARGETS[target]
    s = lambda k: project.GetSetting(k)
    issues = []

    pref = mac_profile_pref_on()
    if pref is False:
        issues.append({"msg": "Preferences › General › 'Use Mac display color profiles for viewers' is OFF "
                              "(turn it on by hand and restart Resolve)."})

    mode = s("colorScienceMode")
    if mode == "davinciYRGB":
        if s("colorSpaceTimeline") != want:
            issues.append({"msg": f"Timeline color space is '{s('colorSpaceTimeline')}', should be '{want}'.",
                           "key": "colorSpaceTimeline", "value": want})
        if s("colorSpaceOutput") not in ("Same as Timeline", want):
            issues.append({"msg": f"Output color space is '{s('colorSpaceOutput')}', should be 'Same as Timeline'.",
                           "key": "colorSpaceOutput", "value": "Same as Timeline"})
    elif mode.startswith("davinciYRGBColorManaged"):
        if s("colorSpaceOutput") != want:
            issues.append({"msg": f"Output color space is '{s('colorSpaceOutput')}', should be '{want}'.",
                           "key": "colorSpaceOutput", "value": want})
        if s("hdrMasteringOn") == "1":
            issues.append({"msg": "HDR mastering is ON in an SDR project (Color Management › HDR)."})
    else:  # ACES
        if "709" not in (s("colorAcesODT") or ""):
            issues.append({"msg": f"ACES output transform is '{s('colorAcesODT')}', should be Rec.709 "
                                  "(set it in Project Settings › Color Management)."})
    return issues


def apply_fixes(project, issues):
    done, failed = [], []
    for i in issues:
        if "key" in i:
            (done if project.SetSetting(i["key"], i["value"]) else failed).append(i["key"])
    return done, failed


def dialog(text, buttons):
    """Native macOS dialog (works inside and outside Resolve). Returns the button pressed."""
    esc = lambda t: t.replace("\\", "\\\\").replace('"', '\\"')
    btns = ", ".join(f'"{esc(b)}"' for b in buttons)
    script = (f'display dialog "{esc(text)}" with title "Check Grade Settings" '
              f'buttons {{{btns}}} default button "{esc(buttons[-1])}"')
    r = subprocess.run(["osascript", "-e", script], capture_output=True, text=True)
    return r.stdout.strip().removeprefix("button returned:")


def main():
    args = sys.argv[1:]
    target = args[args.index("--target") + 1] if "--target" in args else saved_target()
    as_json, auto_fix = "--json" in args, "--fix" in args

    resolve = get_resolve()
    project = resolve.GetProjectManager().GetCurrentProject() if resolve else None
    if not project:
        msg = "Couldn't reach DaVinci Resolve (is it open with a project loaded?)."
        print(json.dumps({"error": msg}) if as_json else msg)
        return

    issues = check(project, target)
    name = project.GetName()

    if as_json:
        result = {"project": name, "target": target, "want": TARGETS[target], "issues": issues}
        if auto_fix:
            result["fixed"], result["failed"] = apply_fixes(project, issues)
            result["issues"] = check(project, target)
        print(json.dumps(result))
        return

    if not issues:
        dialog(f"✅ '{name}' is set up right for {target.upper()} ({TARGETS[target]}).", ["OK"])
        return
    text = f"'{name}' — {len(issues)} thing(s) to fix for {target.upper()} ({TARGETS[target]}):\n\n" + \
           "\n".join("• " + i["msg"] for i in issues)
    fixable = any("key" in i for i in issues)
    if fixable and dialog(text, ["Leave it", "Fix it"]) == "Fix it":
        done, failed = apply_fixes(project, issues)
        left = check(project, target)
        dialog(("Fixed: " + ", ".join(done) if done else "Nothing changed.") +
               ("\nCouldn't set: " + ", ".join(failed) if failed else "") +
               ("\n\nStill to do by hand:\n" + "\n".join("• " + i["msg"] for i in left) if left else ""), ["OK"])
    elif not fixable:
        dialog(text, ["OK"])


main()
