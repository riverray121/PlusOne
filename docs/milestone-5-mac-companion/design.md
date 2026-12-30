# PlusOne for Mac: Design

## Summary
A menu-bar Mac app that gates chosen websites with an opening countdown,
enforced breaks, and an hourly allowance. Screen Time's blocking APIs
(ManagedSettings) are unavailable on macOS, so a network content filter
(system extension) blocks closed sites in every browser and app.

## How it works
- Each site rule names its domains (subdomains included) and four settings:
  opening countdown, use before a break, break length, and an hourly
  allowance (clock hour; 0 = none). Every setting is editable in the app.
- Initial rules:
  - X (x.com, twitter.com): 30 s countdown, 3 min break after every 3 min
    of use, 10 min per hour.
  - YouTube (youtube.com, youtu.be): 30 s countdown, 1 min break after
    every 20 min of use, no hourly allowance.
- Visiting a closed site starts its countdown in a floating PlusOne window
  over the browser; the filter drops the site's connections until the
  countdown ends, then the app reloads the browser's front tab.
  An open site stays open until it goes unused for 10 minutes, after which
  the next visit counts down again. Running out of the hourly allowance
  ends the session: the next hour starts with the full use time.
- Use counts while the site is in the front tab of the front browser, or
  while any tab of the site, in any window, plays video or audio,
  read through Apple Events (Safari and Chromium browsers). The optional
  browser extension also reports use, including media playing in a
  background tab.
- A break starts when continuous use reaches the rule's use-before-break.
  Any gap in use at least as long as the break counts as the break.
- Reaching the hourly allowance closes the site until the next clock hour.
- When a break or the allowance closes a site, the filter cuts its open
  connections and the floating window shows why and for how long.
- The Mac app owns rules and timing and pushes each site's open or closed
  state to the filter at least every few seconds. When pushes stop for
  30 seconds (the app quit, crashed or lost its link), the filter keeps the
  last sites it received, or the default sites, all closed.
- Turning the filter off takes System Settings and an administrator
  password; while it is off, the menu-bar icon shows a warning.
- The app lives in the menu bar, shows each site's state and remaining
  allowance, and opens a settings window for the rules.

## Not in this milestone
- Pairing with the iPhone app (shared rules through CloudKit).

## Open questions
None.
