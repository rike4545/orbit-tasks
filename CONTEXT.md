# CONTEXT

Short working state for the next session (person or AI). Read this first, then `README.md`.
Keep it under ~40 lines. Update it at the end of every working session. This repo is public:
keep this file technical — no credentials, business plans or private notes.

## Current focus
- GUI pass from `docs/DESIGN_REVIEW.md`: solid system fills for cards, rows and the timeline;
  material kept only on the toast and bars; simpler hero card; no decorative background circle.
  Unverified: edited on Linux, not built or screenshotted yet.
- Close the feature gap with Things 3 (open PR #6) without adding in-app purchases.
- Keep monetization to one fixed 320x50 banner (`Orbit Tasks/OrbitAds.swift`). One shared
  banner (`OrbitBannerController`) preloads as soon as ads are allowed and moves between screens, so
  switching never destroys a load. Slot shows once filled; first-load failures back off 8s to 300s.
  `OrbitTabSwitchUITests` covers rapid tab switching (run by hand; not in CI). Still needs a device
  check: time to first ad, and sidebar switching on iPad.

## Decisions locked
- No in-app purchases; ad-supported only (PR #27). Never describe the app as "free" anywhere (PR #28).
- No launch delay before the banner; adapters get at most 1s before the first request.
- Every full screen uses `.orbitAdPlacement()`; modal forms (task/area/project/tag editors, onboarding) stay ad-free.
- Banner only, standard 320x50, no native/interstitial/app-open/rewarded formats (PRs #32, #33).
- Xcode 27 / iOS 27 SDK is the primary toolchain; deployment target stays iOS 26.2; Swift 6 mode.

## Verify (run before calling anything done)
```bash
# Build (no signing)
xcodebuild -project "Orbit Tasks.xcodeproj" -scheme "Orbit Tasks" \
  -sdk iphonesimulator -destination "generic/platform=iOS Simulator" \
  CODE_SIGNING_ALLOWED=NO build
# Unit tests — pick a simulator id from: xcrun simctl list devices available | grep iPhone
xcodebuild -project "Orbit Tasks.xcodeproj" -scheme "Orbit Tasks" \
  -destination "platform=iOS Simulator,id=<UDID>" \
  CODE_SIGNING_ALLOWED=NO -only-testing:"Orbit TasksTests" test
```
Expected: `** BUILD SUCCEEDED **` and `** TEST SUCCEEDED **`. CI (`.github/workflows/ci.yml`) runs the
same two steps on Xcode 27 plus a build-only Xcode 26.6 lane. UI tests (`Orbit TasksUITests`) do not
run in CI — say so rather than implying they passed. Simulator ads are Google test ads; production
serving needs a release-like device build checked with Ad Inspector.

## Open questions / deferred
- `OrbitPurchaseManager` still checks the old `orbit.remove_ads` entitlement so past buyers stay
  ad-free. Keep (honors prior purchases) or remove with its tests?
- Open PRs to triage: #4 AdMob hardening, #5 Firebase Analytics, #7 calendar agenda,
  #11 CI minutes, #13 Dependabot auto-merge, #34 claude-code-action bump.
- AdMob startup reworked (`OrbitAds.prepareIfNeeded`): consent, ATT, then SDK; buyers are never
  prompted; offline consent is retried. Unverified: edited on Linux, needs build, unit tests and a
  device check with Ad Inspector. PR #42 covers the banner view itself; PR #4 is now superseded.
- Mediation adapter packages track `main` and `Package.resolved` is empty, so builds can differ.
- README improvement priorities (UI smoke tests, smaller feature files, a11y/localization checks).

## Pick up here
On a Mac: build and run unit tests (commands above), capture Today, Inbox, Upcoming and Settings in
light and dark before and after the GUI pass, then check WCAG AA contrast of secondary text on the
new fills. Then triage the open PRs and continue Things 3 parity.

_Last updated: 2026-12-26_
