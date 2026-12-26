# Orbit Tasks

Orbit Tasks is a SwiftUI productivity app focused on fast task capture, planning, review, smart lists, natural-language date parsing, reminders, attachments, localization, and focused execution.

## Project shape

- **Platform:** iPhone / iOS 26.2+ (developed and validated with the iOS 27 SDK)
- **UI:** SwiftUI
- **Language mode:** Swift 6
- **Primary toolchain:** Xcode 27 / iOS 27 SDK
- **Dependency management:** Swift Package Manager through the Xcode project
- **Current external package:** Google Mobile Ads
- **Tests:** Swift Testing unit tests plus an XCUITest target
- **Localization:** English, German, Spanish, French, Dutch, Brazilian Portuguese, Japanese, Simplified Chinese, and Traditional Chinese

## Local development

Open `Orbit Tasks.xcodeproj` in Xcode and use the shared **Orbit Tasks** scheme.

From Terminal:

```bash
xcodebuild   -project "Orbit Tasks.xcodeproj"   -scheme "Orbit Tasks"   -sdk iphonesimulator   -destination "generic/platform=iOS Simulator"   CODE_SIGNING_ALLOWED=NO   build
```

## Automated quality loop

This repository is configured to maintain itself conservatively:

1. **CI** builds and tests the app with Xcode 27 / the iOS 27 SDK for every pull request and every push to `main`, while also compiling an Xcode 26.6 compatibility lane.
2. **Dependabot** checks SwiftPM and GitHub Actions dependencies weekly.
3. Dependency automation is intentionally limited to **patch releases**.
4. A Dependabot patch PR is merged automatically only after CI succeeds and only when its changed files are limited to known dependency/workflow files.
5. **Autonomous Maintenance** runs weekly, applies `swift-format` to tracked Swift source, rebuilds the project, runs unit tests, and automatically opens and merges the formatting PR only after validation succeeds.

The automation is deliberately conservative: semantic feature work, major/minor dependency upgrades, and unexpected dependency-file changes are not auto-merged.

## Improvement priorities

The next high-value engineering areas are:

- Expand unit coverage beyond natural-language date parsing into task completion, recurrence, planning, and date-boundary behavior.
- Add deterministic UI smoke tests for launch, inbox capture, completion, search, and settings.
- Move large feature files toward smaller feature-focused views/models to reduce change risk.
- Add accessibility assertions and localization coverage to CI.
- Add performance baselines for task-list rendering and attachment indexing.
- Introduce release validation for privacy strings, entitlements, App Store metadata, and dependency license changes.


## iOS 27 modernization

Orbit Tasks uses Xcode 27 as its primary development baseline while retaining iOS 26.2 as the deployment target. This follows the compatibility-first approach of adopting the latest SDK and Swift language mode without raising the minimum OS solely for toolchain changes.

The project metadata and shared scheme are marked for Xcode 27, all targets compile in Swift 6 language mode, CI treats Xcode 27 as a required build-and-test gate, and the weekly autonomous maintenance job validates its changes with Xcode 27 before merging.


## Adaptive iPhone / wide-screen layout

The compact layout uses the familiar tab bar. Regular-width environments use a sidebar and detail navigation so primary destinations remain accessible on wide or expanded displays, including future dual-pane iPhone form factors. The layout follows SwiftUI size classes rather than hard-coding a device model.

## AdMob configuration and verification

Production ad units configured in `Orbit Tasks/OrbitAds.swift`:

- Banner (the only ad format, fixed 320x50): `ca-app-pub-9917450718827221/5504772107`

The AdMob application ID is in `OrbitTasks-Info.plist`. Debug builds default to Google's test units; release builds use production units unless the test override is enabled. Actual serving still depends on AdMob unit status, consent/privacy requirements, inventory, and valid app configuration. Verify production serving on a release-like device build with Ad Inspector; simulator test ads do not prove production serving.

Startup order is fixed: onboarding and the entitlement check finish, then consent (UMP), then the tracking prompt (ATT), then the Mobile Ads SDK and its mediation adapters (Unity Ads, InMobi, Liftoff Monetize), with a 1-second limit on waiting for slow adapters. On later launches, when consent and tracking are already settled, the SDK starts straight away and consent refreshes in the background. One banner is loaded once and shared by every screen. If consent cannot be gathered, for example offline, it is retried when the app next becomes active.

`SKAdNetworkItems` in `OrbitTasks-Info.plist` is the union of the lists published by [Google](https://developers.google.com/admob/ios/3p-skadnetworks), [Unity](https://skan.mz.unity3d.com/v3/partner/skadnetworks.plist.json), [InMobi](https://www.inmobi.com/skadnetworkids.xml) and [Liftoff](https://vungle-static-assets.s3.amazonaws.com/dashboard/admin/prod/skadnetworkids.xml). Refresh it when adding a network or updating adapters.
