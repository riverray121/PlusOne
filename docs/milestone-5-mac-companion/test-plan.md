# PlusOne for Mac: test plan

Every user-facing behavior of PlusOne for Mac, as repeatable cases. Cases
marked **auto** run in `scripts/mac-e2e.py`; cases marked **manual** need a
person or a GUI permission the runner cannot get. Run the automated suite and
then the manual cases before shipping a Mac build.

## Running the automated suite

```
python3 scripts/mac-e2e.py            # full run
python3 scripts/mac-e2e.py --quick    # skips the 2-minute idle-close cases
python3 scripts/mac-e2e.py -k break   # only cases whose id or name contains "break"
```

Preconditions: PlusOne installed in /Applications and running, its filter
enabled, Safari open with Developer > "Allow JavaScript from Apple Events" on,
and PlusOne allowed to control Safari. The runner saves the current rules,
installs short test rules (seconds instead of minutes), and restores the saved
rules when it exits, including on failure or Ctrl-C. It opens one Safari window
of its own and closes it at the end. Leave the Mac alone while it runs: use is
counted only while Safari is the front app.

Test rules:

| Site | Countdown | Use before break | Break | Short break | Per hour |
|---|---|---|---|---|---|
| X (x.com, twitter.com) | 5 s | 20 s | 10 s | none | 45 s |
| YouTube (youtube.com, youtu.be) | 5 s | 30 s | 10 s | 5 s after 12 s | none |

## Cases

### A. Opening a closed site

| Id | Case | Steps | Expected | Mode |
|---|---|---|---|---|
| A1 | Closed site is blocked everywhere | With X closed, request https://x.com from a non-browser client (curl) | Connection refused; X status moves to counting down | auto |
| A2 | Typing a gated site into a new tab | Open x.com in a new, empty tab | Countdown starts; the tab is held with the gate shown | auto |
| A3 | Countdown end loads the held tab | Wait out A2's countdown | Status open; the tab loads X itself, not an error page | auto |
| A4 | Typing a gated site into a tab showing another page | Load example.com, then type x.com | Refused load; after the countdown the site opens; reloading loads it | manual |
| A5 | Opening from a bookmark, history, a link on another page | Each entry point in turn | Same as A2/A3 | manual |
| A6 | Second window and private window | Repeat A2 in a new window and a private window | Same as A2/A3 | manual |
| A7 | Subdomains and short links are the same site | With YouTube closed, request m.youtube.com, www.youtube.com and a youtu.be link | All refused | auto |
| A8 | Other sites are untouched | With both sites closed, load example.com and apple.com | Both load | auto |
| A9 | Other apps are gated too | Request a closed site from curl | Refused; counts as a visit and starts the countdown | auto |
| A10 | Unusual address forms | Visit `https://x.com./`, `HTTPS://X.COM`, `x.com:443` | Treated as X everywhere | unit test (matching), manual (browser) |
| A11 | Look-alike domains | Visit notyoutube.com and youtube.com.example.org | Not gated | unit test |

### B. Use, breaks and limits

| Id | Case | Steps | Expected | Mode |
|---|---|---|---|---|
| B1 | Use is counted only for the front tab | Keep X in front for 10 s, then a non-gated tab for 10 s | Only the first 10 s count | auto |
| B2 | Break after continuous use | Use X for its use-before-break time | Status on break; every X tab shows the in-page gate with a running clock | auto |
| B3 | Break ends straight into open | Wait out B2's break | Status open with no second countdown; gate removed | auto |
| B4 | Short break | Use YouTube for 12 s | Short break of 5 s, then open | auto |
| B5 | Long break wins over a short break due at the same time | Rule with short break every 10 min and long every 20 | At 20 min of use only the long break starts | unit test |
| B6 | Hourly allowance | Use X until 45 s this hour | Status "done for this hour"; gate says it resets at the top of the hour | auto |
| B7 | Top-of-hour reset | Spend the allowance, wait for the next clock hour | Allowance resets | manual |
| B8 | Video pauses at a break and stays paused | Play a YouTube video until the break | Video pauses within 1 s; pressing play or space under the gate does not resume it | auto (pause), manual (keys) |
| B9 | Idle close | Open X, leave it out of the front for 10 min with nothing playing | Status closed; the next visit counts down again | auto (slow) |
| B11 | Switching between gated sites | YouTube 1 min, X 5 min, back to YouTube | YouTube still open, no countdown | unit test |
| B12 | Media playing in a background tab | Play a YouTube video, switch to another tab for 3 min | YouTube stays open and the time counts as use | manual |
| B13 | Allowance spent just before the hour | Spend X's allowance at :59, reopen at :00 | The new session gets the full use time | unit test |
| B10 | Stepping away for a break length counts as the break | Use X 15 s, leave 10 s, use again | Continuous use restarts from zero | unit test |

### C. The gate

| Id | Case | Steps | Expected | Mode |
|---|---|---|---|---|
| C1 | In-page gate renders on YouTube | Put YouTube on a break | Gate shows title, clock and detail (Trusted Types safe), on top of the page | auto |
| C2 | Gate follows light and dark appearance | Check gate colors against the system appearance | Dark background in dark mode, white in light mode | auto (current mode), manual (switching) |
| C3 | Gate only on gated tabs | Switch between a gated tab on a break and a normal tab | No gate or panel on the normal tab | auto |
| C4 | Fast tab switching | Switch tabs repeatedly between gated and normal | Gate state follows within half a second, no flicker over normal tabs | manual |
| C5 | Window move, resize, full screen | With the floating panel showing (held tab), move, resize and full-screen the window | Panel tracks the page area | manual |
| C6 | Desktops and Mission Control | Switch desktops and open Mission Control with a gate showing | In-page gate moves with the window; the panel hides in Mission Control and does not float over the switch | manual |
| C7 | Background refusals do not gate other tabs | Leave an X tab in the background while X is closed, browse another site | No gate on the other site | auto |
| C8 | Panel never covers other browser windows | With the panel showing, open Safari Settings, a download sheet or a dialog | The panel hides while that window is in front | auto |
| C9 | Held tab closed or dragged | Close or drag a tab held at the countdown | The hold does not move to another tab | manual |
| C10 | Deleting a rule or a domain mid-break | Delete the rule, or remove the domain, while its tabs show the gate | Gates leave those tabs; videos are no longer paused | manual |

### D. YouTube Shorts

| Id | Case | Steps | Expected | Mode |
|---|---|---|---|---|
| D1 | Shorts link redirects | Open https://www.youtube.com/shorts/<id> | The tab goes to the YouTube home page | auto |
| D2 | Shorts hidden on YouTube pages | Open YouTube home | The hiding style is present with every selector valid | auto |
| D3 | Shorts shelves, sidebar entry, channel tab, search results | Look at each surface | No Shorts visible | manual |
| D4 | In-page navigation into a Short | Click a Short reached through a surface the selectors missed | Redirected home | manual |

### E. Network behavior

| Id | Case | Steps | Expected | Mode |
|---|---|---|---|---|
| E1 | Names resolve after a site opens | Let X open after being closed | The system resolver returns an address for x.com | auto |
| E2 | Safari loads a site that was closed earlier in the session | Close a site, then open it again | Safari loads it (no "server dropped the connection") | auto |
| E3 | Break cuts an open connection | Keep a page streaming when its break starts | The stream stops | manual |
| E4 | Names of closed sites still resolve | Look up youtube.com while YouTube is closed | Resolves (lookups are never blocked) | auto |
| E5 | QUIC never used for gated sites | Load a gated site in Safari after it reopens | Loads over TCP; no stale QUIC connection | auto (via E2) |
| E6 | Bare-IP and secure-DNS browsers | Chrome with secure DNS on a closed site | Refused by server name | manual |

### F. App lifecycle and settings

| Id | Case | Steps | Expected | Mode |
|---|---|---|---|---|
| F1 | State survives relaunch | Quit and reopen PlusOne during a break | Still on break with the same time left | auto |
| F2 | Rules survive relaunch | Relaunch | Same rule ids and values | auto |
| F3 | Settings edits apply at once | Change each field in Settings | The next status and gate reflect the change without relaunch | manual |
| F4 | Add, rename and delete a rule; edit domains | Use the rules list and Domains field | Typing is not rewritten; a deleted rule's gates leave open tabs | manual |
| F5 | Menu bar status | Open the menu in each state | Each site's status and time left are correct; filter warnings show when the filter is off | manual |
| F6 | Login item | Log out and back in | PlusOne starts | manual |
| F7 | First install | Install on a Mac without PlusOne | Filter approval and Safari scripting are requested; the menu explains what is missing | manual |
| F8 | Sleep and wake | Sleep with a site open, wake | The app reconnects to the filter; opening and closing still work | manual |
| F9 | Disable | Turn the filter off in System Settings | The menu shows the filter is off | manual |
| F10 | Quitting PlusOne does not leave sites open | Quit PlusOne while a site is open | The filter closes every site within 30 s | auto |
| F11 | Filter update | Install a build whose filter version is higher | The new filter takes over without a restart; the app reconnects | manual |
| F12 | Domains field input | Type "x.", "x.com,", paste a full URL, type a bare word | Typing is not rewritten; URLs keep the host only; bare words are rejected | manual |

### V. Visual

The runner saves a screenshot of every gate state to a temporary folder it names at the start, for a person to look over after the run. Pixel checks need Screen Recording for the terminal running the suite; without it they are reported and skipped.

| Id | Case | Expected | Mode |
|---|---|---|---|
| V1 | Panel geometry | The floating panel matches the browser's page area (measured from inside a page of that window) within 4 pt; toolbar and tabs stay uncovered | auto |
| V2 | Window moved and resized | The panel follows within half a second | auto |
| V3 | Another app in front | The panel hides; it returns when the browser comes back | auto |
| V4 | Mission Control | The panel is not on screen | auto |
| V5 | Switching to a normal tab and back | The panel hides and returns | auto |
| V6 | Full screen | A panel covers the held tab in full screen | auto |
| V7 | In-page gate coverage | The gate is the top element at all four corners and the center, and the page's edges are gate color only (no content showing through) | auto |
| V8 | Light and dark | Gate colors follow the system appearance | auto |
| V9 | Desktop switching animation | The gate moves with the window and does not float over the transition | manual |
| V10 | Gate text | Title, clock and detail are legible and centered at small and large window sizes | manual (review the screenshots) |
| V11 | Settings window and menu bar panel | Text wraps instead of truncating; controls align; light and dark both legible | manual |

### G. Timing boundaries (unit tests in `Tests/Mac/SiteEngineEdgeTests.swift`)

| Case | Expected |
|---|---|
| Countdown requested while the hourly allowance is spent | No countdown; still spent |
| Spent allowance, next clock hour | Closed; a visit counts down |
| Break running across the top of the hour | Break continues; allowance resets; opens when the break ends |
| Break length 0 | Never locks the site |
| Every limit off | Opens at once, stays open |
| The exact second a break ends | Open |
| System clock stepping back | No use banked |
| Away longer than the short break | Short-break timer restarts |
| Unused after a break ends | Closes after the idle time |
| Two rules claiming one domain | The first rule wins in the app and the filter alike |
