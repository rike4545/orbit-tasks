# Design review (design-for-ai lens)

Status: findings only. No UI behaviour has changed. Nothing here has been built or run on a simulator
yet; the cited lines were read from source on Linux. Verify visually on a Mac before changing styling.

Reference: `ryanthedev/design-for-ai` (MIT). Its README names these AI-look tells: glassmorphism on
everything, bounce easing, one uniform card grid, and an unexplained hero gradient. The app's
design tokens (`OrbitUI.swift`) are a good base: no fixed font sizes, semantic text styles, and tint-driven accents.

## Findings, in priority order

1. **Material on nearly every surface.** `.thinMaterial` or `.ultraThinMaterial` is used for cards,
   bars, rows, the toast and the tab bar (`OrbitUI.swift:14,24`, `TaskRowView.swift:48`,
   `TimelineDayView.swift:118`, `RootView.swift:88`, `OrbitUndoToastModifier.swift:94`). This is the
   "glass on everything" pattern. Material belongs on one floating layer (toast or bar), not on
   every row. Proposed: solid semantic fills (`Color(uiColor: .secondarySystemGroupedBackground)`)
   for cards and rows, and keep material for the toast only.
2. **Hero card gradient and shadow.** `orbitHeroCardStyle` (`OrbitUI.swift:31-46`) stacks a white
   gradient, a white stroke and a 16pt shadow. Decide whether the hero needs to stand out at all.
   If it does, use one tint-based fill and one hierarchy cue, not three decorative layers.
3. **Global rounded design.** `OrbitAppStyle` sets `.fontDesign(.rounded)` app-wide
   (`OrbitAppStyle.swift`). This reads as a deliberate brand choice. Check it on long notes
   and the Markdown view before keeping it there.
4. **Background gradient and blur.** `orbitScreenChrome` adds a top black wash and a blurred
   gradient (`OrbitUI.swift:49-64`). Verify it adds hierarchy on each screen. Remove it where it
   only decorates.
5. **Animation.** The undo toast uses `.spring(response: 0.35, dampingFraction: 0.9)`
   (`OrbitUndoToastModifier.swift:44`). This is restrained and fine. Keep it, and avoid bounce curves.

## Proposed order of work (needs a Mac and screenshots)

1. Capture before-screenshots of Today, Inbox, Upcoming and Settings in light and dark (simulator).
2. Replace card and row materials with semantic fills (finding 1). Keep one material layer.
3. Re-check contrast of secondary text on the new fills (WCAG AA, 4.5:1 for body text).
4. Simplify the hero card (finding 2) only if the screenshots show it competing with the list.

## Not in scope here

- Localization and copy (see the README priorities).
- Anything that adds ad formats. The banner-only rule in `CONTEXT.md` still applies.
