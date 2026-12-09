# Discothēcē for Mac — design notes

Taken from the Android app (`petroskon18/discothece`, v0.2.2: `ui/theme/*.kt`, `res/`, `art/`, screenshots in `screens/`), then translated to macOS. Android wins on identity (colour, type, naming, tone); Apple's HIG wins on behaviour and controls.

## 1. What the Android app looks like

**Mood.** A well-kept record shelf: warm paper, ink-dark text, one restrained accent, covers as the only strong colour. No gradients, sparkles, emoji or stock Material purple. Vinyl is a hint, not a costume.

### Colour palette (`ui/theme/Color.kt`)

| Role | Light | Dark | Notes |
|---|---|---|---|
| Background ("paper" / "charcoal") | `#F4EFE6` Paper | `#1F1B18` Charcoal | dark is warm, never pure black |
| Raised surface | `#FBF8F2` | `#2A2521` | |
| Sunken surface | `#EAE3D6` | `#181512` | |
| Primary text ("ink" / "bone") | `#2A2420` | `#EDE6DA` | |
| Secondary text | `#5E554D` (6.4:1) | `#B3A99C` (7.4:1) | |
| Divider (decoration) | `#D8CFC0` | `#3A332D` | |
| Control outline | `#857A6E` | same | 3.7:1 / 4.1:1 (WCAG 1.4.11) |
| **Accent: oxblood** | `#7A2E2A` (8.1:1 on paper) | `#D68A7E` (6.4:1 on charcoal) | used for text buttons, tab underlines, errors |
| Brass (folder plates) | `#B08D57` with ink text `#2A2420` | same | flat, never textured |

The launcher icon has its own fixed colours (`icon_colors.xml`): paper, ink, oxblood, brass. It does not change in dark mode.

### Typography (`ui/theme/Type.kt`, fonts in `res/font`)

- **Fraunces** (variable serif, SOFT 50, WONK 0): screen titles ("Library", "Settings", "Tracklist"), release titles. Optical size 72 for display, 14 for small headings.
- **Inter** (variable sans): body, labels, artist names, tracklists.
- **IBM Plex Mono**: catalogue lines (`Inner Ear · INN 227L · 2022 · Greece`), "synced 17 minutes ago", counts, barcodes, track positions.
- Sizes: display 48, headline 34 / 26, title 20, body 16 / 14, label 14 / 12. Headline letter-spacing slightly negative.

All three are OFL-licensed and can be bundled in the Mac app (listed in `THIRD_PARTY_NOTICES.md`).

### Shape, spacing, elevation

- Corners are small: 2–8 dp. Covers are square with ~2 dp rounding and a soft shadow. Nothing is a pill.
- Generous margins (~24 dp page inset), hairline dividers between tracklist rows.
- Elevation only on covers (a slight drop shadow). Panels are flat.

### Icon and mark (`art/`, copied to `docs/brand/`)

The **D** of Discothēcē as a record halfway out of its sleeve, seen from the side: an oxblood sleeve edge, an ink half-disc with three paper grooves, a brass label. `icon.svg` (108-unit adaptive icon on paper), `mark-light.svg` / `mark-dark.svg` for headers.

### Screens

- **Library**: serif "Library" title with a mono "synced … ago" line under it. Tabs *Collection n / Wantlist n*; view toggle *Shelf / Covers*. Search field ("Artist, title, label, cat no"), "Sort: Artist", "Filter". Records are grouped by folder under brass plates (`SCANNER TEST · 3`).
  - *Shelf*: records as spines with rotated artist/title text on a colour sampled from each cover (`CoverColors`).
  - *Covers*: 3-column grid, cover + title (sans semibold) + artist (secondary).
- **Release detail**: large cover with the record sliding out of the sleeve to the right (the signature animation, reduced under Reduce Motion), serif title, artist in semibold, mono catalogue line, format line, genres · styles, then "Tracklist" with position in a narrow left column and title right, hairline rows.
- **Empty / loading states**: a serif headline and one plain sentence ("Bringing in your collection", "Nothing matches" + "Clear search and filters").
- **Settings**: plain sections, text buttons in accent colour, confirmations as dialogs with explicit verbs ("Turn off" / "Keep it on").

### Copy and tone

- Name always **Discothēcē** (macrons). The README explains it: a library of records.
- Short, plain, British spelling ("catalogue", "colour"). Buttons are verbs: "Sign in with Discogs", "Rebuild library from Discogs", "Try them again", "Clear filters", "Show 12".
- Dialogs say what will happen in one sentence and name the safe choice ("Keep it on", "Keep").
- No exclamation marks, no "magic".

### Discogs conventions to match

- `User-Agent` names the app and links to the repo; auth header only on `api.discogs.com`.
- Rate limiter: 60 requests per moving 60 s window with 2 requests headroom, corrected by `X-Discogs-Ratelimit-*` headers, one caller at a time, on 429 honour `Retry-After` else back off 5/10/20/40 s. The Mac `DiscogsClient` will reimplement the same behaviour in Swift.
- Custom fields: `GET /users/{u}/collection/fields`; each collection item's `notes` is a list of `{field_id, value}`. Writes go to `…/instances/{instance_id}/fields/{field_id}` with a **JSON body `{"value": "…"}`** (what the Android app sends and Discogs accepts). The Mac app does the same for `Digitized`. Dropdown fields return 422 for values outside their options, so the Digitized field must be a *text* field (onboarding says so).
- Copies are identified by `instance_id`, not `release_id`.

## 2. Translation to macOS

### Colours in the asset catalog

| Asset colour | Light | Dark | Use |
|---|---|---|---|
| `AccentColor` | `#7A2E2A` | **`#B5554A`** | tint, prominent buttons, selection, record button |
| `AccentText` | `#7A2E2A` | `#D68A7E` | accent-coloured text and links |
| `Paper` | `#F4EFE6` | `#1F1B18` | content background (library, detail, editor) |
| `PaperRaised` | `#FBF8F2` | `#2A2521` | cards, waveform lanes |
| `Ink` / `InkSoft` | `#2A2420` / `#5E554D` | `#EDE6DA` / `#B3A99C` | text in custom views |
| `Rule` | `#D8CFC0` | `#3A332D` | hairlines |
| `Brass` / `BrassInk` | `#B08D57` / `#2A2420` | same | folder plates, "Digitized" seal |

**Contrast adjustment (WCAG AA).** On macOS the accent colour also fills buttons with *white* text. Android's dark accent `#D68A7E` gives white text only 2.7:1, so the dark `AccentColor` is darkened to `#B5554A` (white text 4.8:1; as a UI element on charcoal 3.5:1, above the 3:1 needed for non-text). Accent-coloured *text* in dark mode keeps `#D68A7E` (6.4:1) via `AccentText`. Light mode is unchanged (white on `#7A2E2A` 9.3:1).

Sidebar, toolbar and Settings keep the system materials (vibrancy) so the app behaves like a Mac app; the warm paper lives in the content area only.

### Type

Fraunces for window-content titles (album title, "Library" header in the detail pane, empty-state headlines). Inter isn't needed on the Mac: **SF Pro** for all UI and body text (system controls, Dynamic Type sizes via `.font(.body)` etc.), which is what the HIG expects. IBM Plex Mono for catalogue lines, positions, timecodes and dBFS readouts. Fonts register at launch from the bundle.

### Icon

The same artwork redrawn on the macOS icon grid: 1024 px rounded-rect paper tile with the standard drop shadow, the record-in-sleeve D centred at ~80% of the tile; all sizes (16–1024 @1x/@2x) in `AppIcon`. A monochrome `mark` template image for the About window and empty states.

### Android patterns not carried over

FAB, hamburger, snackbars, Material ripples, "Back" text buttons (the Mac uses the split view and window navigation), bottom sheets (→ sheets/popovers). The shelf-of-spines view is carried over as a second library layout because it is identity, not an Android pattern.

## 3. Screen sketch (text)

```
┌──────────────────────┬─────────────────────────────────────────────────────┐
│ ● ● ●                │ Library        [Shelf|Covers]  [Refresh]  [Search] │
├──────────────────────┼─────────────────────────────────────────────────────┤
│ Library              │ synced 17 minutes ago · 412 records                 │
│   All           412  │                                                     │
│   Not digitized 398  │  ┌──────┐ ┌──────┐ ┌──────┐ ┌──────┐ ┌──────┐       │
│   Digitized      14  │  │cover │ │cover │ │cover │ │cover │ │cover✓│       │
│ Format               │  └──────┘ └──────┘ └──────┘ └──────┘ └──────┘       │
│   LP · 12" · 7" · Box│  Anime                                              │
│ Recording            │  Φοίβος Δεληβοριάς                                  │
│   In progress     1  │                  (adaptive grid, grows with width)  │
│ History              │                                                     │
│   Exported       14  │                                                     │
│                      │                                                     │
│ Data provided by     │                                                     │
│ Discogs              │                                                     │
└──────────────────────┴─────────────────────────────────────────────────────┘
```

- **Library** (content): adaptive cover grid (or shelf of spines), cover + title + artist; brass **Digitized** seal (`checkmark.seal`) on digitized records. Selecting a record opens the **Release** view in the same pane (navigation stack, ⌘[ to go back).
- **Release**: cover left (record slides out on open, unless Reduce Motion), right column: serif title, artist, mono catalogue line, format and disc count; tracklist grouped by **Disc 1 — Side A**. Toolbar: **Start recording** (`record.circle`), or **Re-record** + **Show in Finder** if digitized.
- **Recording** (pushed from Release, also listed in the sidebar while a session is open): big instruction ("Disc 1 — Side A. Put the needle down and press Record."), stereo level meter with peak hold and clipping warning, live waveform, elapsed time; buttons **Record side** (R), **Stop side**, **Discard take**; side progress strip A ✓ · B ● · C · D. Auto-stop countdown as an inline banner with **Keep recording**.
- **Editor**: one waveform lane per side stacked vertically, tracklist inspector on the right (editable chapter titles), markers labelled `A1 · Song Title`; toolbar **Play/Pause** (Space), zoom, "Keep run-out groove" toggle, **Export** (⌘E).
- **Export**: sheet with progress per step (assemble → master → iPod copy → tags → chapters check → Apple Music → Discogs), then a summary with **Show in Finder**.
- **History**: list of exported albums with date, files, Discogs write-back status (queued / done), **Re-export**, **Regenerate iPod copy**.
- **Settings** (⌘,): tabs *Discogs* (username, token, field check), *Audio* (input device, channels, live meter), *Export* (output folder, iPod copy, Apple Music, normalisation target, run-out groove default), *Storage* (keep raw takes).
- **Onboarding**: first-launch window in four steps: Discogs token → Digitized field → FFmpeg → audio input (with the phono preamp note).
