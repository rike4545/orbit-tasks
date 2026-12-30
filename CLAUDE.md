# Orbit Tasks — instructions for AI assistants

1. Read `CONTEXT.md` before starting. It holds the current focus, locked decisions and the
   build/test commands.
2. Standing rules:
   - Ads: fixed 320x50 banners and native ad cards (`NativeAds.swift`) only. Do not add
     interstitial, app-open, rewarded or adaptive/large banner ads.
   - Label paid content in plain sight: "Advertisement" above banners, the "Ad" badge on native
     ads, "Paid link" beside every link that can earn money.
   - Never describe the app as free (app copy, README, store text, PR descriptions, code comments).
   - Do not request or trigger Codex reviews (e.g. "@codex review") on pull requests.
   - Prefer complete, compiling file replacements over fragments; no placeholder or
     "coming soon" screens.
   - Nothing is done until the build and unit tests in `CONTEXT.md` pass. Report plainly when
     UI tests or device-only checks could not run.
3. Session handoff: when asked to "wrap up" / "session handoff", or before clearing a long session:
   - Update `CONTEXT.md` (focus, decisions, open questions, "Pick up here", date). Keep it short and
     technical — this repo is public.
   - Then reply in chat with a handoff summary: where it started; what shipped (PRs/commits);
     key files; running state (simulators, servers) with how to stop them; verification commands
     and results; deferred items; one-line "pick up here".
