# PlusOne for Mac: Design

## Summary
A menu-bar Mac app and a browser extension that gate chosen websites in
Safari and Chromium browsers with an opening countdown, enforced breaks,
and an hourly allowance. Screen Time's blocking APIs (ManagedSettings) are
unavailable on macOS, so the browser extension enforces the rules.

## How it works
- Each site rule names its domains (subdomains included) and four settings:
  opening countdown, use before a break, break length, and an hourly
  allowance (clock hour; 0 = none). Every setting is editable in the app.
- Initial rules:
  - X (x.com, twitter.com): 30 s countdown, 3 min break after every 3 min
    of use, 10 min per hour.
  - YouTube (youtube.com, youtu.be): 30 s countdown, 1 min break after
    every 20 min of use, no hourly allowance.
- Opening a gated site shows a countdown page; the site loads when it ends.
  An open site stays open until it goes unused for 2 minutes, after which
  the next visit counts down again.
- Use counts while a tab of the site is in the focused window and the
  window is visible, or while the site plays media in any tab.
- A break starts when continuous use reaches the rule's use-before-break.
  Any gap in use at least as long as the break counts as the break.
- Reaching the hourly allowance closes the site until the next clock hour.
- When a break or the allowance closes a site, every open tab of it is
  replaced by a page showing why and for how long.
- The Mac app owns rules and timing; extensions report use to it every few
  seconds and ask it what each site's state is. While the app is not
  reachable, gated sites stay closed.
- The app lives in the menu bar, shows each site's state and remaining
  allowance, and opens a settings window for the rules.

## Not in this milestone
- Pairing with the iPhone app (shared rules through CloudKit).
- Blocking outside browsers that have the extension.

## Open questions
None.
