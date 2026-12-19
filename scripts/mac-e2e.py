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
    assert kind("YouTube") == "closed" and kind("X") == "closed"
    for url in ("https://m.youtube.com/", "https://youtu.be/jNQXAC9IVRw", "https://twitter.com/", "https://www.youtube.com/"):
        assert http_code(url) == "000", f"{url} must be refused while its site is closed"
    for url in ("https://example.com/", "https://www.apple.com/"):
        assert http_code(url) not in ("000", ""), f"{url} is not gated and must load"
    assert resolves("youtube.com"), "names of closed sites still resolve"
    # The refusals above count as visits from another app and start countdowns.
    wait_for("both sites open", lambda: kind("X") == "open" and kind("YouTube") == "open", 15)
    wait_for("both sites idle closed", lambda: kind("X") == "closed" and kind("YouTube") == "closed",
             SiteIdle + 10, every=2)


def a1_closed_site_blocked(s):
    assert kind("X") == "closed", f"X should start closed, is {kind('X')}"
    assert http_code("https://x.com/") == "000", "a closed site must be refused"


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
        http_code("https://www.youtube.com/")
        wait_for("YouTube open", lambda: kind("YouTube") == "open", 15)
    run("pkill", "-x", "PlusOne")
    try:
        wait_for("YouTube refused with PlusOne quit", lambda: http_code("https://www.youtube.com/") == "000", 45, every=5)
    finally:
        restart_app()


def b9_idle_close(s):
    s.select(s.other_tab)
    wait_for("YouTube open", lambda: kind("YouTube") == "open", 15)
    wait_for("idle close", lambda: kind("YouTube") == "closed", 140, every=2)


SiteIdle = 120

CASES = [
    ("A1 closed site blocked", a1_closed_site_blocked, False),
    ("A7-A9 subdomains, short links and other apps blocked; other sites untouched", a7_a8_a9_scope_of_blocking, True),
    ("A2-A3 new tab counts down then loads", a2_a3_new_tab_counts_down_then_loads, False),
    ("E1-E2 names resolve and pages load after open", e1_e2_names_resolve_and_load_after_open, False),
    ("B1 only the front tab counts", b1_only_front_tab_counts, False),
    ("B2-B3 break then open without countdown", b2_b3_break_then_opens_without_countdown, False),
    ("C3-C7 no gate on normal tabs", c3_c7_no_gate_on_normal_tabs, False),
    ("B6 hourly allowance", b6_hourly_allowance, False),
    ("D1 Shorts link goes home", d1_shorts_link_goes_home, False),
    ("D2 Shorts hiding style", d2_shorts_hidden_style, False),
    ("B4-B8-C1-C2 short break pauses video, gate renders", b4_b8_c1_c2_short_break_pauses_video, False),
    ("F1-F2 state and rules survive relaunch", f1_f2_state_and_rules_survive_relaunch, False),
    ("G1 panel never covers browser settings", g1_panel_never_covers_browser_settings, False),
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
