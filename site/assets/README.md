# ClearMic site assets

Everything the page uses lives in this folder. No CDN, no web fonts, no third-party requests.

## Open the site locally

Open `../index.html` in a browser (double-click works, `file://` is fine). For the audio studio
and a closer match to how GitHub Pages serves it, run a static server from the site folder instead:

```bash
cd site
python3 -m http.server 8000
# http://localhost:8000/
```

## What is here

| File | Size | What it is | How it was made |
|---|---|---|---|
| `app-light.png`, `app-dark.png` | 880×694 | The main window, light and dark — also the no-JS fallback for the interactive hero reproduction. | The real SwiftUI view rendered offscreen with a stand-in engine and device names. Not a screen capture. |
| `favicon.svg` | 64 unit viewBox | Two rounded bars in `--accent` (the wordmark glyph). | Hand-written SVG. |
| `favicon.png`, `apple-touch-icon.png` | 64×64, 180×180 | Raster copies of the same two-bar mark. | Generated from the same geometry with Pillow. |
| `og.png` | 1200×630, ~166 KB | Typographic Open Graph card: headline, version, and the real typing-fixture peaks (original in grey, Balanced output in green). | Pillow; the curves are drawn from the same engine data as the hero signal band. No screenshot. |
| `audio/*.m4a` | 15 files | Three fixtures × five renders: `original` (raw 48 kHz fixture) and the four strengths. 14.962 s each, AAC in M4A. | Rendered by the real engine, `clearmic-dsp 0.3.0-beta.1`, from the repository fixtures; converted to AAC with `afconvert`. |
| `audio/tracks.js` | ~53 KB | `window.CLEARMIC_AUDIO`: per source and profile `src`, `rms`, `peaks` (480 buckets, normalised across all clips), `band` (374 frames, 40 ms each, 2.5–9 kHz energy in dBFS). | Generated from the same renders with numpy. |

### Fixtures are synthetic — say so wherever they are described

- `speech.wav`: macOS `say -v Samantha -r 165`, then `ffmpeg volume=-4dB`.
- `fan.wav`: pink noise, low-pass 420 Hz, high-pass 40 Hz.
- `clicks.wav`: `Scripts/gen_synthetic_fixtures.py` synthetic key bursts.

No real room, microphone or voice recording is used anywhere on the site. The page copy states
this next to the studio and in the Measured section. Do not reword it into "recorded in one take".

## Hero app reproduction (`#app-demo`)

The hero carries a working reproduction of the 0.4.0 app window (flat markup in `index.html`,
wired in `app.js`), not a screenshot:

- **Real in the reproduction:** the on/off switch (= Play/Pause of the shared `<audio>` pair),
  the four Noise removal buttons (they switch `#audio-b` to that strength's render), Mute
  (silences both clips) and the two bars (drawn from each clip's `peaks` at the playhead).
  It shares the studio's state, so the studio's fixture buttons choose the clip and its
  Listening to switch chooses Original / With ClearMic. Turning the switch on while the studio
  is on Original flips the shared side to With ClearMic so "on" always plays the enhanced voice.
- **Picture only / notes:** the microphone row is static text (the demo has one mic);
  Show Me How…, Test My Voice… and Settings open a short note in `#app-toast` saying what the
  real app does. Test My Voice… is disabled while the switch is off, like in the app.
- **Headline and detail lines** copy the app's own strings: "ClearMic is on" / "Muted" /
  "ClearMic is off", the sublines, and `ProcessingProfile.detail` (same text as `PROFILE_USES`
  in `app.js` — keep the two in step if the app copy changes).
- **Fallback:** `#app-demo` and `#app-cap-demo` start `hidden`; they are revealed only after the
  shared audio initialises. Without JavaScript / with `tracks.js` blocked, the static
  `app-light.png` / `app-dark.png` in `#app-fallback` and the static caption stay on screen.

## Design system and motion notes

The page is built on the design system the `ui-ux-pro-max` skill generated for this project:
`design-system/clearmic/MASTER.md` (plus `tokens.css` / `tokens.json`). Read it before changing
colours, type or section order.

- **Style: Flat Design.** No shadows, no gradients, no blur. Surfaces are flat fills separated by
  1px `--line` rules; the one 2px `--ink` border is the beta call-to-action panel.
- **Palette (Productivity Tool, teal focus + orange action).** Light: paper `#F0FDFA`, surface
  `#FFFFFF`, ink `#123B37`, muted `#475569`, line `#BFE3DD`, teal `#0D9488` (fills/states),
  teal text `#0B6B61`, CTA `#EA580C`. Dark tokens swap in `@media (prefers-color-scheme: dark)`.
  On teal fills the label is near-black (`--on-accent`), never white: `#0D9488` + white is 3.7:1,
  + `#02110F` is 5.2:1. Every text pair in both themes was measured at ≥ 4.5:1.
- **Typography:** system stack (`-apple-system …`, SF Pro on macOS) stands in for the suggested
  Inter webfont, because the site makes no external requests. Mono (`ui-monospace`) carries
  eyebrows, labels, data and the signal-chain list.
- **Type scale / spacing:** fluid `clamp()` sizes on h1/h2/lead; 4/8 rhythm for gaps and padding
  (`--gutter`, band padding `clamp(4rem, 7.5vw, 7.5rem)`); content width `--wrap: 1120px`.
- **Section heads:** `.sec-head` is a two-column grid (eyebrow left, heading + lead right) on
  desktop and stacks under 920px. Alternate bands use `--surface-2` instead of borders.
- **Motion:** custom easing tokens (`--ease-out`, `--ease-in-out`, `--ease`). UI transitions are
  140–200 ms and never `transition: all`; press feedback is `scale(0.97)` on `:active`; hover
  effects sit behind `@media (hover: hover) and (pointer: fine)`.
- **Entrances:** one per block — `.reveal` fades and lifts 12px (380 ms); `.reveal--stagger`
  (points, profiles, stats, privacy, FAQ) cascades its children with
  `transition-delay: calc(var(--i) * 40ms)` and `app.js` sets `--i` (capped at 5); the hero signal
  band draws in with `clip-path` (1.1 s). The inline script adds `.js`; without JS none of the
  hidden start states apply.
- **Reduced motion:** everything that moves is inside `@media (prefers-reduced-motion: no-preference)`
  or neutralised in the reduce block at the end of `styles.css`. Colour fades stay.
- **FAQ:** `::details-content` + `interpolate-size: allow-keywords` animates the height where
  supported (300 ms opening, 200 ms closing); older browsers simply open. The `+` marker rotates 45°.
- **Header:** sticky flat paper with a hairline that appears through `.is-scrolled` (passive scroll
  listener in `app.js`). Mobile menu opens via `.is-open` and `@starting-style`.
- **Studio panels:** `#studio[data-side]` marks the audible panel (teal border + solid dot);
  `app.js` sets that attribute in `syncUI` alongside the Original / With ClearMic switch.

## Replacing or adding media

- Keep file names and the `width`/`height` attributes in `index.html` in step with any new image.
- If you add a new audio source or profile, regenerate `audio/tracks.js` with the same keys and
  update the buttons in `#studio` (`data-source`, `data-profile`).
- The old plan of seven empty `[data-media-slot]` frames (`MEDIA-SLOTS.md`) was deliberately
  dropped: the page now ships the app renders above plus the interactive `#hear`
  studio. There is no `#motion` video section and no `MEDIA-SLOTS.md`.

## Owner notes before publishing

- **Download button.** In `index.html`, inside `#download`, the disabled
  `<button type="button" disabled>Download for macOS — coming soon</button>` sits under a comment
  that shows the replacement `<a class="btn btn-primary" href="REPLACE-WITH-REAL-URL">…</a>`.
  Keep the private-beta paragraph until there is a signed, notarized build.
- **Audio codec.** The clips are AAC in `.m4a`, which Safari and Chrome on macOS play. Browsers
  without AAC decoding (for example a Chromium build without proprietary codecs) show the
  studio's fallback note; the waveforms are still drawn from the real render data.
- **GitHub Pages.** `.github/workflows/pages.yml` publishes this `site/` folder on every push to
  `main`. Enable it once in repository Settings → Pages → Source: GitHub Actions.
- **Studio has no secrets.** `app.js` only reads `window.CLEARMIC_AUDIO` and the DOM; it makes no
  requests and writes nothing outside the page.
