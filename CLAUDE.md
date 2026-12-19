# PlusOne

iOS app that blocks selected apps and websites until a live selfie shows at
least two faces, granting a timed unlock window (default 5 minutes).

Design and process live in `docs/`. Read them before starting work.

## Session start
Read `docs/index.md`, then the ACTIVE milestone's `log.md` and
`implementation.md`, then `design.md` / `architecture.md` as the task needs.
Only the ACTIVE milestone is current; ignore shipped ones unless asked.

## Stack
- Swift / SwiftUI: app and extension UI
- Screen Time APIs (FamilyControls, ManagedSettings, DeviceActivity): app blocking
- AVFoundation + Vision: live selfie capture and face detection
- XcodeGen: project generated from `project.yml`; the `.xcodeproj` is not committed

## Commands
- Generate project: `xcodegen generate`
- Build: `xcodebuild -project PlusOne.xcodeproj -scheme PlusOne -destination 'generic/platform=iOS' build`
- Build (sim): `xcodebuild -project PlusOne.xcodeproj -scheme PlusOne -destination 'platform=iOS Simulator,name=iPhone 17,OS=26.5' build`
- Test: `xcodebuild test -project PlusOne.xcodeproj -scheme PlusOne -destination 'platform=iOS Simulator,name=iPhone 17 Pro'
- Test (Mac): `xcodebuild test -project PlusOne.xcodeproj -scheme PlusOneMacTests -destination 'platform=macOS'``
  (unit tests in `Tests/`: shield plan, break windows, anti-tamper gate,
  unlock gates, face decision, depth metrics, formatting; no device needed)
- End-to-end (Mac): `python3 scripts/mac-e2e.py` drives the installed app and Safari; manual cases in `docs/milestone-5-mac-companion/test-plan.md`
- Run: from Xcode, on a physical iPhone (Screen Time APIs do not work in the simulator)
- Device log: `xcrun devicectl device copy from --device <udid> --domain-type appGroupDataContainer --domain-identifier group.com.riverray.plusone --source Library/Logs --destination <dir>`

## Git
- Remote: `riverray121/PlusOne` (GitHub, public)
- Commit locally as work completes; push only when the user asks or approves

## Standing rules
- Public portfolio repo: clean history, presentable README, no secrets, no
  scratch files or dead code committed.
- Screen Time behavior (shields, DeviceActivity) can only be verified on a
  physical device; simulator results are not proof.
- All processing is on-device. No server, no analytics. Camera frames are
  analyzed in memory and discarded; the only image ever persisted is the
  passing selfie, written to the photo library when `saveSelfiesEnabled` is on.
