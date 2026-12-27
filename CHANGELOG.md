# Changelog

## 0.11.0 - 2026-12-26

- Fixed startup on shells with different IPC, screen remapping and widget APIs.
- Left and right strips use measured widths. Crowded pins temporarily move
  onto the strip, then return to their saved positions when room allows.
- Wide widgets can be reached with a wheel or arrow. Single oversized widgets
  pan to each end. Arrow buttons have their own space outside the widget list.
- Newly added widgets come into view. Existing widgets keep their state during
  display resizing. Drag targets account for scale and temporary pin placement.
- Status shows the bar version and temporary pin counts. Disabled bars report
  scroll failures. The installer saves prior copies and rejects invalid options.

## 0.10.0 - Omarchy 4.5.0-3 port

- The bar is now cut from Omarchy 4.5.0-3 instead of 4.0.2. Every file that was
  an untouched stock copy is now byte-for-byte the 4.5.0 file. Bar.qml,
  BarModel.js and Microphone.qml carried edits and were ported; the only edit
  in ActiveWindow.qml and Tray.qml (naming the palette `Commons.Color`) is in
  stock 4.5.0, so those two are plain stock now. See docs/PORT-REPORT-4.5.0.html.
- Third-party widgets get their own per-plugin bar API (`pluginBarApiFor`),
  as on the stock bar. This answers the "no per-plugin bar API" caveat of issue
  #1 (untested on a live shell); the service limit in that issue is unchanged.
- New in 4.5.0 and picked up: center / centerBegin / centerEnd sections, the
  tray drawer section, widgets that keep their instance when moved, spacers
  that open room while a widget is dragged, the notch-aware layout, and the
  RemoteSession and PasswordlessSudo indicators.
- The carousel, the pinned zones and `bar.screenScale` are kept. Each side is
  now three lists over the stock widget pool (corner, strip, inner), so a pin
  change moves the live widget between lists instead of rebuilding it.
- A drag opens room inside a zone the way it does in the stock sections.
- On a vertical bar, and on a bar whose center sections were moved beside the
  right section for a display notch, both sides show the stock flat sections.
- Locked bar kept: always opaque, no gestures on empty bar space.
- `BarModel.zoneRows` and `BarModel.moveEntryZoned` added; the entry-reference
  helpers stay (tested) but the bar no longer calls them. `pinTrayToInner` is
  gone with the upstream function it mirrored.

### Carried from Unreleased (already on main)

- Documented the one thing this bar cannot do: widgets that look up another
  plugin's service with `bar.shell.serviceFor()` get `null` under any
  third-party replacement bar on Omarchy 4, by design (issue #1). The README
  now says which widgets are affected and the three ways around it, and
  that this bar predates Omarchy 4's per-plugin bar API (read, not tested).
- `bar.screenScale` draws the bar smaller or larger on chosen screens only,
  matched by connector or model; `menubar-overload screen-scale C49RG9x 0.8`
  sets it. Screens that are not named are untouched.
- Tooltips are placed from the target's corners in window space, so they sit
  right under a widget on a screen whose bar is drawn scaled.

## 0.9.0 — 2026-09-09

First packaged release.

- Left and right sections become carousel strips when their widgets no
  longer fit; a strip that fits stays flat and dormant.
- Endless ring scrolled by mouse wheel or trackpad, with easing; the
  widgets under the pointer swell and tilt like a macOS dock.
- Fading edges and breathing chevrons mark that there is more each way.
- A click holds a scrolled strip where it is; otherwise it drifts home after
  six idle seconds.
- Two pinned zones per side, off the carousel: the corner and the inner edge
  beside the center. Drag into a zone to pin, out to unpin, or use
  `menubar-overload pin`.
- Stretch widgets (Burn Bar, Beatdeck) shrink before a strip scrolls and
  hold their width while it does; width changes ease.
- Drops are zone-aware; drag and drop addresses entries by id and
  occurrence.
- Hotkey-summoned panels scroll their widget into view first.
- `menubar-overload` CLI, `install.sh --use` / `--boot`, node tests for the
  layout model.
- Pre-release bug check by Codex (docs/reviews/codex-0.9.md), all findings
  fixed: zones are stored under `zone`, not `pinned` (the tray's icon list
  lives there); zone changes apply live; settings deltas keep the slot's
  entry honest; wheel and home use the deck on the pointer's monitor; the
  ring is long enough that recycling happens off screen; explicit
  `stretch: false` counts as fixed width; visibility follows the magnified
  bounds; a hidden panel cancels its pending summon; the installer fails
  loudly and initialises a missing config; the boot unit quotes its path.
- Pre-release bug check by Grok (docs/reviews/grok-0.9.md), all findings
  fixed: the shared scroll state is a distance from home, so monitors with
  different viewports agree on home and each takes the short way round its
  own ring; a strip shrinks at once and only grows with easing, so it never
  paints over a center that just grew; the installer compares real paths
  and quotes them; the CLI cleans up its temp files on failure.
