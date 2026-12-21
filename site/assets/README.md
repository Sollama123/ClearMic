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
| `dashboard.png` | 1080×1496, RGBA, ~181 KB | The ClearMic 0.3.0-beta.1 dashboard: Enhancing, MacBook Air Microphone → ClearMic Virtual Mic, Maximum profile, live levels, isolation 100 %, output gain +0.0 dB. | `screencapture -x -o -l` of the rebuilt app running on this Mac, then the 26 px window corners were made transparent. A real screenshot, not a mock. |
| `detail-routing.png` | 1008×98 | Routing row crop of the same screenshot. | Crop at x 36, y 218. |
| `detail-profile.png` | 1008×138 | Profile tabs crop (Maximum highlighted + tagline). | Crop at x 36, y 424. |
| `detail-levels.png` | 1008×390 | Live levels panel crop. | Crop at x 36, y 582. |
| `detail-controls.png` | 1008×346 | Isolation, switches, output gain and the Test/Calibrate/Diagnostics/Settings/Quit row. | Crop at x 36, y 980. |
| `favicon.svg` | 64 unit viewBox | Two rounded bars in `--accent` (the wordmark glyph). | Hand-written SVG. |
| `favicon.png`, `apple-touch-icon.png` | 64×64, 180×180 | Raster copies of the same two-bar mark. | Generated from the same geometry with Pillow. |
| `og.png` | 1200×630, ~166 KB | Typographic Open Graph card: headline, version, and the real typing-fixture peaks (original in grey, Balanced output in green). | Pillow; the curves are drawn from the same engine data as the hero signal band. No screenshot. |
| `audio/*.m4a` | 18 files, ~2.6 MB total | Three fixtures × six renders: `original` (raw 48 kHz fixture) and the five profiles. 14.962 s each, AAC in M4A. | Rendered by the real engine, `clearmic-dsp 0.3.0-beta.1`, from the repository fixtures; converted to AAC with `afconvert`. |
| `audio/tracks.js` | ~53 KB | `window.CLEARMIC_AUDIO`: per source and profile `src`, `rms`, `peaks` (480 buckets, normalised across all clips), `band` (374 frames, 40 ms each, 2.5–9 kHz energy in dBFS). | Generated from the same renders with numpy. |

### Fixtures are synthetic — say so wherever they are described

- `speech.wav`: macOS `say -v Samantha -r 165`, then `ffmpeg volume=-4dB`.
- `fan.wav`: pink noise, low-pass 420 Hz, high-pass 40 Hz.
- `clicks.wav`: `Scripts/gen_synthetic_fixtures.py` synthetic key bursts.

No real room, microphone or voice recording is used anywhere on the site. The page copy states
this next to the studio and in the Measured section. Do not reword it into "recorded in one take".

## The hero dashboard demo (`#app-demo`)

The hero carries a working reproduction of the app's dashboard, not a screenshot. It is plain
markup in `index.html` and plain JS in `app.js`; it reads the same `window.CLEARMIC_AUDIO` data
as the studio and drives the same two `<audio>` elements (`#audio-a`, `#audio-b`), so there is
one shared playback session and the studio's Original / With ClearMic switch stays in step with
the demo's Bypass box.

- **Real in the demo:** Simple / More (the app's two dashboard modes), the five profile tabs
  (they switch the enhanced clip to that profile's render), Start / Stop, Mute, Bypass, and the
  shared transport with the studio.
- **Picture only:** isolation strength, output gain, Keyboard & click suppression, Leveler and
  Low Power change the demo's own state and the "customised" tag, nothing in the audio. The
  preset values (`PRESETS` in `app.js`) are copied from the app's `kPresets` table in
  `Sources/CDSP/src/engine.c`; keep them in step if the presets change.
- **Meters and scope:** the Input / Output bars and the scope trace are drawn from each clip's
  `peaks` at the playhead's position; the dBFS pair is each clip's whole-clip `rms` from
  `tracks.js`. Nothing is invented.
- **Buttons that only exist in the app** (`Test…`, `Calibrate…`, `Diagnostics…`, `Settings…`,
  `Quit`) show a short note saying so in `#demo-toast` instead of pretending to act.
- **Fallback:** `#app-demo` and `#demo-fine` start with `hidden`; they are revealed only after
  the demo initialises. Without JavaScript, or if `tracks.js` / the audio elements are missing,
  the static `dashboard.png` in `#demo-fallback` stays on screen.

## Design and motion notes

The site follows the motion rules in the `emil-design-eng` skill; the parts a future edit is most
likely to break:

- **Easing and durations** live in `:root` (`--ease-out`, `--ease-in-out`, `--ease`). UI feedback is
  120–200 ms; section entrances are 420 ms; the signal-band draw-in is 1.1 s. No `ease-in`, no
  `transition: all`.
- **Press feedback** is `transform: scale(0.97)` on `:active` for buttons, segmented controls and
  the demo's controls. Hover effects are wrapped in `@media (hover: hover) and (pointer: fine)`.
- **Entrances** are one per block: `.reveal` fades and lifts a container; `.reveal--stagger` (the
  points, profile, stat, privacy and FAQ lists) cascades its direct children with
  `transition-delay: calc(var(--i) * 45ms)`, and `app.js` sets `--i` (capped at 5).
  Both also get `is-in` from the IntersectionObserver in `app.js`; without JavaScript the inline
  `<script>` that adds `.js` is the only gate, and `.js` is what hides them.
- **Reduced motion**: everything that moves is either inside
  `@media (prefers-reduced-motion: no-preference)` (reveals, signal band, toast, mobile menu) or
  neutralised at the bottom of `styles.css`. Colour fades stay.
- **FAQ**: items animate with `::details-content` + `interpolate-size: allow-keywords`; browsers
  that lack either simply open instantly. The `+` marker rotates 45° instead of swapping glyphs.
- **Header**: translucent (`backdrop-filter`) and gains its hairline through `.is-scrolled`, set by
  a passive scroll listener in `app.js`.
- **Studio panels**: `#studio[data-side]` marks the audible panel (accent border and dot halo);
  `app.js` sets that attribute in `syncUI` alongside the Original / With ClearMic switch.

## Replacing or adding media

- Keep file names and the `width`/`height` attributes in `index.html` in step with any new image.
- If you add a new audio source or profile, regenerate `audio/tracks.js` with the same keys and
  update the buttons in `#studio` (`data-source`, `data-profile`).
- The old plan of seven empty `[data-media-slot]` frames (`MEDIA-SLOTS.md`) was deliberately
  dropped: the page now ships the five real screenshots above plus the interactive `#hear`
  studio. There is no `#motion` video section and no `MEDIA-SLOTS.md`.

## Owner notes before publishing

- **Download button.** In `index.html`, inside `#download`, the disabled
  `<button type="button" disabled>Download for macOS — coming soon</button>` sits under a comment
  that shows the replacement `<a class="btn btn-primary" href="REPLACE-WITH-REAL-URL">…</a>`.
  Keep the private-beta paragraph until there is a signed, notarized build.
- **Open Graph image.** `og:image` and `twitter:image` are relative (`assets/og.png`) because the
  domain is not decided yet. Once it is, make them absolute, and add `og:url` and a canonical
  link. No `og:url` or canonical is present on purpose.
- **Audio codec.** The clips are AAC in `.m4a`, which Safari and Chrome on macOS play. Browsers
  without AAC decoding (for example a Chromium build without proprietary codecs) show the
  studio's fallback note; the waveforms are still drawn from the real render data.
- **GitHub Pages.** `.github/workflows/pages.yml` publishes this `site/` folder on every push to
  `main`. Enable it once in repository Settings → Pages → Source: GitHub Actions.
- **Studio has no secrets.** `app.js` only reads `window.CLEARMIC_AUDIO` and the DOM; it makes no
  requests and writes nothing outside the page.
