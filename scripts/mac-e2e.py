#!/usr/bin/env python3
"""End-to-end tests for PlusOne for Mac, driving the installed app and Safari.

Covers the cases marked "auto" in docs/milestone-5-mac-companion/test-plan.md.
Saves the current rules, installs short test rules, and restores the saved
rules on exit. Leave the Mac alone while it runs: use counts only while
Safari is the front app.
"""
import argparse
import json
import subprocess
import sys
import tempfile
import time
import traceback
import urllib.request

APP = "/Applications/PlusOne.app"
DOMAIN = "com.riverray.PlusOneMac"
STATE_URL = "http://127.0.0.1:47321/state"
X_ID = "E2E00000-0000-4000-8000-000000000001"
YT_ID = "E2E00000-0000-4000-8000-000000000002"
TEST_RULES = [
    {"id": X_ID, "name": "X", "domains": ["x.com", "twitter.com"], "countdownSeconds": 5,
     "useBeforeBreakSeconds": 20, "breakSeconds": 10, "hourlyAllowanceSeconds": 45,
     "shortUseBeforeBreakSeconds": 0, "shortBreakSeconds": 0},
    {"id": YT_ID, "name": "YouTube", "domains": ["youtube.com", "youtu.be"], "countdownSeconds": 5,
     "useBeforeBreakSeconds": 30, "breakSeconds": 10, "hourlyAllowanceSeconds": 0,
     "shortUseBeforeBreakSeconds": 12, "shortBreakSeconds": 5},
]
# A short public video that has stayed up for years.
VIDEO = "https://www.youtube.com/watch?v=jNQXAC9IVRw"


# MARK: Plumbing

def run(*cmd, timeout=30):
    return subprocess.run(cmd, capture_output=True, text=True, timeout=timeout)


def osa(source, timeout=30):
    r = run("osascript", "-e", source, timeout=timeout)
    if r.returncode != 0:
        raise RuntimeError(r.stderr.strip())
    return r.stdout.strip()


def swift(code, *args):
    r = run("swift", "-e", code, *args, timeout=120)
    if r.returncode != 0:
        raise RuntimeError(r.stderr.strip())
    return r.stdout


def read_pref(key):
    """The app's defaults go through cfprefsd; the defaults CLI reads a stale container copy."""
    return swift(f'''
import Foundation
if let d = CFPreferencesCopyAppValue("{key}" as CFString, "{DOMAIN}" as CFString) as? Data {{
    print(String(data: d, encoding: .utf8)!)
}}''').strip() or None


def write_pref(key, text):
    with tempfile.NamedTemporaryFile("w", suffix=".json", delete=False) as f:
        f.write(text if text is not None else "")
        path = f.name
    swift(f'''
import Foundation
let text = try! String(contentsOfFile: CommandLine.arguments[1], encoding: .utf8)
let value: CFPropertyList? = text.isEmpty ? nil : Data(text.utf8) as CFData
CFPreferencesSetAppValue("{key}" as CFString, value, "{DOMAIN}" as CFString)
CFPreferencesAppSynchronize("{DOMAIN}" as CFString)''', path)


def state():
    with urllib.request.urlopen(STATE_URL, timeout=3) as r:
        return {s["name"]: s["status"] for s in json.load(r)["sites"]}


def kind(site):
    return state()[site]["kind"]


def wait_for(what, check, timeout, every=0.5):
    end = time.time() + timeout
    last = None
    while time.time() < end:
        try:
            last = check()
            if last:
                return last
        except Exception as e:  # transient: app restarting, page loading
            last = e
        time.sleep(every)
    raise AssertionError(f"timed out waiting for {what} (last: {last!r})")


def restart_app():
    run("pkill", "-x", "PlusOne")
    time.sleep(1)
    run("open", APP)
    wait_for("PlusOne to answer", state, 20)
    time.sleep(2)  # first policy push and cover sync


def http_code(url):
    r = run("curl", "-s", "-o", "/dev/null", "-m", "6", "-w", "%{http_code}", url, timeout=15)
    return r.stdout.strip()


def resolves(host):
    r = run("dscacheutil", "-q", "host", "-a", "name", host, timeout=10)
    return "ip_address" in r.stdout


def panel_visible():
    out = swift('''
import CoreGraphics
let l = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as! [[String: Any]]
print(l.contains { ($0[kCGWindowOwnerName as String] as? String) == "PlusOne" && (($0[kCGWindowLayer as String] as? Int) ?? 0) > 0 && (($0[kCGWindowBounds as String] as? [String: Double])?["Width"] ?? 0) > 300 })''')
    return out.strip() == "true"


# MARK: Visual checks

ARTIFACTS = None  # set in main: folder for screenshots a person reviews after the run


def panel_rects():
    """On-screen PlusOne panels as (x, y, w, h), origin at the top left of the main screen."""
    out = swift('''
import CoreGraphics
let l = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as! [[String: Any]]
for w in l where (w[kCGWindowOwnerName as String] as? String) == "PlusOne" && ((w[kCGWindowLayer as String] as? Int) ?? 0) > 0 {
    let b = w[kCGWindowBounds as String] as! [String: Double]
    if b["Width"]! > 300 { print(Int(b["X"]!), Int(b["Y"]!), Int(b["Width"]!), Int(b["Height"]!)) }
}''')
    return [tuple(map(int, line.split())) for line in out.splitlines() if line.strip()]


def capture(rect, name):
    """Screenshot of a screen area, kept in the artifacts folder. None without Screen Recording."""
    path = f"{ARTIFACTS}/{name}.png"
    x, y, w, h = rect
    run("screencapture", "-x", "-R", f"{x},{y},{w},{h}", path)
    try:
        import os
        return path if os.path.getsize(path) > 1000 else None
    except OSError:
        return None


def edge_fraction(path, rgb, tolerance=24):
    """Share of pixels in the outer band of an image (the middle half left out, where the
    gate's text sits) within `tolerance` of `rgb`."""
    out = swift(f'''
import AppKit
let img = NSImage(contentsOfFile: CommandLine.arguments[1])!.cgImage(forProposedRect: nil, context: nil, hints: nil)!
let w = img.width, h = img.height
var px = [UInt8](repeating: 0, count: w * h * 4)
let ctx = CGContext(data: &px, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                    space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
ctx.draw(img, in: CGRect(x: 0, y: 0, width: w, height: h))
var hit = 0, all = 0
for y in stride(from: 0, to: h, by: 4) {{
    for x in stride(from: 0, to: w, by: 4) {{
        if x > w / 4 && x < w * 3 / 4 && y > h / 4 && y < h * 3 / 4 {{ continue }}
        let i = (y * w + x) * 4
        all += 1
        if abs(Int(px[i]) - {rgb[0]}) <= {tolerance} && abs(Int(px[i + 1]) - {rgb[1]}) <= {tolerance} && abs(Int(px[i + 2]) - {rgb[2]}) <= {tolerance} {{ hit += 1 }}
    }}
}}
print(Double(hit) / Double(max(all, 1)))''', path)
    return float(out.strip())


def page_area(s, tab):
    """The browser's page area on screen, measured from inside a page of that window."""
    m = json.loads(s.js(tab, "JSON.stringify([screenX, screenY + (outerHeight - innerHeight), innerWidth, innerHeight])"))
    return tuple(int(v) for v in m)


def assert_cover_fills(s, tab, name):
    """The in-page gate covers the whole page, on top, in the system appearance,
    with no page content showing through."""
    hits = s.js(tab, "var g=document.getElementById('plusone-gate');"
                     "[[2,2],[innerWidth-30,2],[2,innerHeight-2],[innerWidth-30,innerHeight-2],[innerWidth/2,innerHeight/2]]"
                     ".map(function(p){return document.elementFromPoint(p[0],p[1])===g}).join(',')")
    assert hits == "true,true,true,true,true", f"gate is not on top everywhere ({hits})"
    hidden = s.js(tab, "getComputedStyle(document.body).opacity+','+getComputedStyle(document.documentElement).overflowY")
    assert hidden == "0,hidden", f"the page under the gate is visible or scrollable (opacity, overflow: {hidden})"
    dark = s.js(tab, "String(matchMedia('(prefers-color-scheme: dark)').matches)") == "true"
    shot = capture(page_area(s, tab), name)
    if shot is None:
        print(f"      note: no screenshot for {name} (Screen Recording not granted); pixel check skipped")
        return
    rgb = (30, 30, 30) if dark else (255, 255, 255)
    share = edge_fraction(shot, rgb)
    assert share > 0.97, f"page content shows through the gate: only {share:.0%} of the edge is gate color ({shot})"


def assert_panel_matches(area):
    rects = panel_rects()
    assert len(rects) == 1, f"expected one panel on screen, found {rects}"
    px, py, pw, ph = rects[0]
    ax, ay, aw, ah = area
    off = max(abs(px - ax), abs(py - ay), abs(pw - aw), abs(ph - ah))
    assert off <= 4, f"panel {rects[0]} does not match the page area {area} (off by {off} pt)"


class Safari:
    """One Safari window owned by the run."""

    def __init__(self):
        osa('tell application id "com.apple.Safari" to make new document with properties {URL:"https://example.com/"}')
        self.window = osa('tell application id "com.apple.Safari" to return id of front window')
        self.front()

    def front(self):
        osa(f'tell application id "com.apple.Safari"\nactivate\nset index of window id {self.window} to 1\nend tell')

    def tell(self, body):
        return osa(f'tell application id "com.apple.Safari"\ntell window id {self.window}\n{body}\nend tell\nend tell')

    def new_tab(self, url):
        n = self.tell(f'set t to make new tab with properties {{URL:"{url}"}}\nset current tab to t\nreturn index of t')
        self.front()
        return int(n)

    def select(self, tab):
        self.tell(f"set current tab to tab {tab}")
        self.front()

    def go(self, tab, url):
        self.tell(f'set URL of tab {tab} to "{url}"')

    def url(self, tab):
        return self.tell(f"return URL of tab {tab}")

    def title(self, tab):
        return self.tell(f"return name of tab {tab}")

    def js(self, tab, code):
        esc = code.replace("\\", "\\\\").replace('"', '\\"')
        return self.tell(f'return do JavaScript "{esc}" in tab {tab}')

    def gate_text(self, tab):
        return self.js(tab, "var g=document.getElementById('plusone-gate');"
                            "g&&g.shadowRoot?g.shadowRoot.textContent:''")

    def close(self):
        try:
            osa(f'tell application id "com.apple.Safari" to close window id {self.window}')
        except Exception:
            pass


class Skip(Exception):
    """A case that cannot run in this environment."""


# MARK: Cases

def a7_a8_a9_scope_of_blocking(s):
    states = (kind("YouTube"), kind("X"))
    assert "open" not in states, f"both sites must start blocked, got {states}"
    for url in ("https://m.youtube.com/", "https://youtu.be/jNQXAC9IVRw", "https://twitter.com/", "https://www.youtube.com/"):
        assert http_code(url) == "000", f"{url} must be refused while its site is closed"
    for url in ("https://example.com/", "https://www.apple.com/"):
        assert http_code(url) not in ("000", ""), f"{url} is not gated and must load"
    assert resolves("youtube.com"), "names of closed sites still resolve"
    time.sleep(2)
    states = (kind("YouTube"), kind("X"))
    assert states == ("closed", "closed"), f"requests from other apps must not start countdowns, got {states}"


def a1_closed_site_blocked(s):
    assert kind("X") == "closed", f"X should start closed, is {kind('X')}"
    assert http_code("https://x.com/") == "000", "a closed site must be refused"
    time.sleep(2)
    assert kind("X") == "closed", "a request from another app must not start the countdown"


def a2_a3_new_tab_counts_down_then_loads(s):
    tab = s.new_tab("https://x.com/")
    wait_for("X countdown", lambda: kind("X") in ("countingDown", "open"), 8)
    wait_for("X open", lambda: kind("X") == "open", 15)
    wait_for("held tab to load X", lambda: "x.com" in s.url(tab) and "Failed" not in s.title(tab), 25)
    s.x_tab = tab


def e1_e2_names_resolve_and_load_after_open(s):
    assert resolves("x.com"), "x.com must resolve once open"
    assert http_code("https://x.com/") in ("200", "302", "301"), "x.com must load once open"


def b1_only_front_tab_counts(s):
    other = s.new_tab("https://example.com/")
    time.sleep(8)
    assert kind("X") == "open", "X stays open while another tab is in front"
    s.select(s.x_tab)
    s.other_tab = other


def b2_b3_break_then_opens_without_countdown(s):
    s.select(s.x_tab)
    wait_for("X break", lambda: kind("X") == "onBreak", 30)
    wait_for("gate on the X tab", lambda: "on a break" in s.gate_text(s.x_tab), 5)
    time.sleep(0.6)
    assert_cover_fills(s, s.x_tab, "x-break")
    wait_for("X open after the break", lambda: kind("X") == "open", 15)
    wait_for("gate removed", lambda: s.gate_text(s.x_tab) == "", 5)


def c3_c7_no_gate_on_normal_tabs(s):
    s.select(s.other_tab)
    time.sleep(1.5)
    assert s.gate_text(s.other_tab) == "", "a normal tab never gets the gate"
    assert not panel_visible(), "no panel over a normal tab"
    s.select(s.x_tab)


def b6_hourly_allowance(s):
    s.select(s.x_tab)
    wait_for("X allowance spent", lambda: kind("X") == "allowanceSpent", 60)
    wait_for("allowance gate", lambda: "done for this hour" in s.gate_text(s.x_tab), 5)
    time.sleep(0.6)
    assert_cover_fills(s, s.x_tab, "x-allowance-spent")


def d1_shorts_link_goes_home(s):
    tab = s.new_tab("https://www.youtube.com/shorts/aqz-KE-bpKQ")
    wait_for("YouTube countdown or open", lambda: kind("YouTube") in ("countingDown", "open"), 8)
    wait_for("YouTube open", lambda: kind("YouTube") == "open", 15)
    s.go(tab, "https://www.youtube.com/shorts/aqz-KE-bpKQ")
    wait_for("redirect home", lambda: s.url(tab).rstrip("/") == "https://www.youtube.com", 15)
    s.yt_tab = tab


def d2_shorts_hidden_style(s):
    rules = wait_for("Shorts style", lambda: s.js(s.yt_tab,
        "var t=document.getElementById('plusone-noshorts');"
        "t&&t.sheet?String(t.sheet.cssRules[0].selectorText.split(',').length):''"), 5)
    assert int(rules) >= 8, f"every Shorts selector must parse, got {rules}"


def b4_b8_c1_c2_short_break_pauses_video(s):
    s.go(s.yt_tab, VIDEO)
    wait_for("video element", lambda: s.js(s.yt_tab, "String(!!document.querySelector('video'))") == "true", 20)
    s.js(s.yt_tab, "var v=document.querySelector('video');v.muted=true;v.play();''")
    wait_for("short break", lambda: kind("YouTube") == "onBreak", 25)
    remaining = state()["YouTube"]["remaining"]
    assert remaining <= 6, f"first break must be the 5 s short break, got {remaining:.0f} s"
    wait_for("video paused", lambda: s.js(s.yt_tab, "String(document.querySelector('video').paused)") == "true", 3)
    text = wait_for("gate text", lambda: s.gate_text(s.yt_tab), 5)
    assert "on a break" in text and ":" in text, f"gate must show title and clock, got {text!r}"
    assert_cover_fills(s, s.yt_tab, "youtube-short-break")
    dark = s.js(s.yt_tab, "String(matchMedia('(prefers-color-scheme: dark)').matches)") == "true"
    bg = s.js(s.yt_tab, "getComputedStyle(document.getElementById('plusone-gate').shadowRoot.querySelector('.b')).backgroundColor")
    assert (bg == "rgb(255, 255, 255)") != dark, f"gate background {bg} does not match dark={dark}"
    wait_for("YouTube open after the short break", lambda: kind("YouTube") == "open", 10)


def f1_f2_state_and_rules_survive_relaunch(s):
    s.select(s.yt_tab)
    wait_for("YouTube long break", lambda: kind("YouTube") == "onBreak" and state()["YouTube"]["remaining"] > 6, 40)
    before = state()["YouTube"]["remaining"]
    restart_app()
    st = state()["YouTube"]
    assert st["kind"] == "onBreak" and abs(st["remaining"] - (before - 3)) < 4, f"break lost across relaunch: {st}"
    ids = [r["id"] for r in json.loads(read_pref("siteRules"))]
    assert ids == [X_ID, YT_ID], f"rules changed across relaunch: {ids}"


def v1_v6_floating_panel(s):
    """X's allowance is spent (B6), so a new x.com tab is refused while empty and held
    behind the floating panel."""
    area = page_area(s, s.other_tab)
    s.held = s.new_tab("https://x.com/")
    wait_for("panel over the held tab", lambda: len(panel_rects()) == 1, 5)
    time.sleep(0.5)
    assert_panel_matches(area)                                              # V1 geometry
    capture(area, "panel-held-tab")

    bounds = [int(v) for v in s.tell("return bounds").split(", ")]
    try:
        s.tell(f"set bounds to {{{bounds[0] + 60}, {bounds[1] + 40}, {bounds[2] - 80}, {bounds[3] - 60}}}")
        time.sleep(0.6)
        assert_panel_matches(page_area(s, s.other_tab))                     # V2 follows move and resize
    finally:
        s.tell(f"set bounds to {{{', '.join(map(str, bounds))}}}")
    time.sleep(0.6)

    osa('tell application "Finder" to activate')                            # V3 another app in front
    try:
        wait_for("panel hidden behind another app", lambda: panel_rects() == [], 3)
    finally:
        s.front()
    wait_for("panel back with Safari", lambda: len(panel_rects()) == 1, 3)

    run("open", "-a", "Mission Control")                                    # V4 Mission Control
    try:
        time.sleep(1.2)
        assert panel_rects() == [], "panel floats over Mission Control"
    finally:
        run("open", "-a", "Mission Control")
        time.sleep(1)
    s.front()

    s.select(s.other_tab)                                                   # V5 another tab
    wait_for("panel hidden on a normal tab", lambda: panel_rects() == [], 3)
    s.select(s.held)
    wait_for("panel back on the held tab", lambda: len(panel_rects()) == 1, 3)

    try:                                                                    # V6 full screen
        osa('tell application "System Events" to keystroke "f" using {control down, command down}')
    except Exception as e:
        raise Skip(f"full screen needs Accessibility for this terminal ({e})")
    try:
        time.sleep(2.5)
        rects = panel_rects()
        assert len(rects) == 1, f"no panel over the held tab in full screen ({rects})"
        capture((0, 0, 3000, 2000), "panel-full-screen")
    finally:
        osa('tell application "System Events" to keystroke "f" using {control down, command down}')
        time.sleep(2.5)
        s.front()


def g1_panel_never_covers_browser_settings(s):
    s.select(s.x_tab)
    held = s.new_tab("https://x.com/")
    time.sleep(2)
    if not panel_visible():
        raise Skip("no floating panel to check (the site was not refused into an empty tab)")
    try:
        osa('tell application "System Events" to tell process "Safari" to keystroke "," using command down')
    except Exception as e:
        raise Skip(f"needs Accessibility for this terminal ({e})")
    try:
        time.sleep(1.5)
        assert not panel_visible(), "the gate panel covers Safari's Settings window"
    finally:
        osa('tell application "System Events" to tell process "Safari" to keystroke "w" using command down')
        s.tell(f"close tab {held}")


def f3_quitting_closes_open_sites(s):
    if kind("YouTube") != "open":
        tab = s.new_tab("https://www.youtube.com/")
        wait_for("YouTube open", lambda: kind("YouTube") == "open", 20)
        s.tell(f"close tab {tab}")
    run("pkill", "-x", "PlusOne")
    try:
        wait_for("YouTube refused with PlusOne quit", lambda: http_code("https://www.youtube.com/") == "000", 45, every=5)
    finally:
        restart_app()


def h1_switched_off_site_is_never_blocked(s):
    rules = json.loads(read_pref("siteRules"))
    for r in rules:
        if r["name"] == "YouTube":
            r["enabled"] = False
    run("pkill", "-x", "PlusOne")
    write_pref("siteRules", json.dumps(rules))
    restart_app()
    try:
        assert kind("YouTube") == "open", f"a switched-off site reads as open, got {kind('YouTube')}"
        assert http_code("https://www.youtube.com/") not in ("000", ""), "a switched-off site must load"
        tab = s.new_tab("https://www.youtube.com/")
        time.sleep(3)
        assert s.gate_text(tab) == "", "a switched-off site gets no gate"
        assert panel_rects() == [], "a switched-off site gets no panel"
        s.tell(f"close tab {tab}")
    finally:
        run("pkill", "-x", "PlusOne")
        write_pref("siteRules", json.dumps(TEST_RULES))
        restart_app()


def b9_idle_close(s):
    s.select(s.other_tab)
    wait_for("YouTube open", lambda: kind("YouTube") == "open", 15)
    wait_for("idle close", lambda: kind("YouTube") == "closed", SiteIdle + 20, every=5)
    # Its tab is still open in the background and keeps fetching; only a
    # visit may start the countdown.
    time.sleep(20)
    assert kind("YouTube") == "closed", f"a background tab's requests started a countdown ({kind('YouTube')})"


SiteIdle = 600

CASES = [
    ("A1 closed site blocked", a1_closed_site_blocked, False),
    ("A7-A9 subdomains, short links and other apps blocked; other sites untouched", a7_a8_a9_scope_of_blocking, True),
    ("A2-A3 new tab counts down then loads", a2_a3_new_tab_counts_down_then_loads, False),
    ("E1-E2 names resolve and pages load after open", e1_e2_names_resolve_and_load_after_open, False),
    ("B1 only the front tab counts", b1_only_front_tab_counts, False),
    ("B2-B3 break then open without countdown", b2_b3_break_then_opens_without_countdown, False),
    ("C3-C7 no gate on normal tabs", c3_c7_no_gate_on_normal_tabs, False),
    ("B6 hourly allowance", b6_hourly_allowance, False),
    ("V1-V6 floating panel: geometry, move and resize, other apps, Mission Control, tabs, full screen", v1_v6_floating_panel, False),
    ("D1 Shorts link goes home", d1_shorts_link_goes_home, False),
    ("D2 Shorts hiding style", d2_shorts_hidden_style, False),
    ("B4-B8-C1-C2 short break pauses video, gate renders", b4_b8_c1_c2_short_break_pauses_video, False),
    ("F1-F2 state and rules survive relaunch", f1_f2_state_and_rules_survive_relaunch, False),
    ("G1 panel never covers browser settings", g1_panel_never_covers_browser_settings, False),
    ("H1 switched-off site is never blocked", h1_switched_off_site_is_never_blocked, False),
    ("B9 idle close", b9_idle_close, True),
    ("F3 quitting PlusOne closes open sites", f3_quitting_closes_open_sites, False),
]


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--quick", action="store_true", help="skip slow cases")
    ap.add_argument("-k", help="run cases whose name contains this text (later cases may depend on earlier ones)")
    args = ap.parse_args()

    state()  # fails fast when PlusOne is not running
    try:
        osa('tell application id "com.apple.Safari" to do JavaScript "1" in current tab of front window')
    except Exception as e:
        sys.exit(f"Safari refuses scripts; turn on Developer > Allow JavaScript from Apple Events. ({e})")

    global ARTIFACTS
    ARTIFACTS = tempfile.mkdtemp(prefix="plusone-e2e-")
    print(f"Screenshots for review: {ARTIFACTS}")
    saved_rules, saved_states = read_pref("siteRules"), read_pref("siteStates")
    safari = None
    results = []
    try:
        run("pkill", "-x", "PlusOne")
        write_pref("siteRules", json.dumps(TEST_RULES))
        write_pref("siteStates", None)
        restart_app()
        safari = Safari()
        for name, case, slow in CASES:
            if (slow and args.quick) or (args.k and args.k.lower() not in name.lower()):
                continue
            start = time.time()
            try:
                case(safari)
                results.append((name, "PASS", ""))
            except Skip as e:
                results.append((name, "SKIP", str(e)))
            except Exception as e:
                detail = str(e) if isinstance(e, AssertionError) else traceback.format_exc(limit=2)
                results.append((name, "FAIL", detail))
            print(f"{results[-1][1]}  {name} ({time.time() - start:.0f} s)  {results[-1][2]}", flush=True)
    finally:
        if safari:
            safari.close()
        run("pkill", "-x", "PlusOne")
        write_pref("siteRules", saved_rules)
        write_pref("siteStates", saved_states)
        run("open", APP)
        print("Restored the saved rules and relaunched PlusOne.")

    failed = [r for r in results if r[1] == "FAIL"]
    skipped = [r for r in results if r[1] == "SKIP"]
    print(f"\n{len(results) - len(failed) - len(skipped)} passed, {len(failed)} failed, {len(skipped)} skipped")
    sys.exit(1 if failed else 0)


if __name__ == "__main__":
    main()
