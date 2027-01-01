# Ascend — UI Visual Direction ("Trailhead")

Original direction for the Ascend client. It is not based on any fitness app
layout, copy or style. The metaphor is a **climbing route card / field guide**:
the app is a paper map you carry while you get stronger.

## 1. Concept

- **Paper, not neon.** Warm limestone background, clean paper cards, charcoal
  ink borders. No dark "game HUD" panels, no glowing gradients.
- **Hard offset shadows.** Cards and buttons sit on the page like printed
  stickers (3 px solid ink shadow, no blur). Pressed/selected items lose the
  shadow and flip to ink.
- **Contour lines.** Faint topographic curves (drawn in code, `TopoBackdrop`)
  sit behind headers and empty states as the map texture.
- **Route words.** Steps are "route legs", the quiz is a "route card", the day
  is a "leg", progress is "altitude". Rank E–S stays as data, shown as a
  stamped badge. Copy is short, second person, no hype.
- **One signal colour.** Summit orange marks only the current step and the
  primary action. Everything else is ink, paper, or map colour.

## 2. Tokens (`core/theme/ascend_palette.dart`)

| Token | Value | Use |
|---|---|---|
| `limestone` | `#F3EFE6` | Page background |
| `paper` | `#FFFDF8` | Cards and inputs |
| `ink` | `#1D1B17` | Text, borders, selected card fill |
| `inkSoft` | `#57524A` | Secondary text |
| `summit` | `#C24A1E` | Primary buttons, current step |
| `summitBright` | `#FF7A45` | Orange on ink surfaces only |
| `moss` | `#2E6B4F` | Kickers, positive marks |
| `slate` | `#31506B` | XP and numeric data |
| `ember` | `#B7791F` | Streaks and warnings |
| `line` | `#D6CDBC` | Hairlines, inactive tracks |
| `hill` | `#E7E0D2` | Inactive fills, contour shading |

Type: system sans, heavy weights for titles (`w800`/`w900`, tight tracking),
`labelSmall` as uppercase kicker with wide tracking, tabular figures for
numbers. No extra font files.

## 3. Shared widgets (`core/widgets/`)

| Widget | Look |
|---|---|
| `RidgeCard` | Paper card, 18 px radius, 1.6 px ink border, hard 3 px shadow. `selected` flips to ink with a 1 px shadow. `onTap` adds ripple. |
| `PrimaryButton` | 56 px tall, summit fill, ink border, 4 px hard shadow, ink? no: paper label. Disabled: hill fill, soft text, no shadow. `busy` shows a spinner. |
| `TopoBackdrop` | CustomPainter with sine contour lines; wrap in `IgnorePointer`. |
| `ProgressRow` (existing) | Reworked per screen when that screen is built. |

## 4. Screen treatments (plan)

1. **Onboarding quiz** (built): 4 steps, route tick bar, option cards,
   injuries notes, sticky footer.
2. **Workout logging** (built): "log sheet" — numbered fields 01–04 in one
   paper card, stamp chips for activity and effort (with ×factor), big tabular
   minutes readout + slider + presets, live XP estimate strip, and a queue
   list with WAITING / SENDING stamps, Sync now, and per-item discard.
   New shared widgets: `StampChip`, `StampTag`.
3. **AI plan generator** (built): brief card (focus, legs, minutes,
   equipment, guardrails from onboarding) → "Sketching" loading card with
   step ticks and contour strip → result as LEG-numbered day cards with stat
   stamps and rest notes, DRAFT stamp, or an error card with retry. Backed by
   `PlanRepository` (on-device draft composer until the API has a plan endpoint).
4. **Home**: altitude-profile XP line (custom painter) with current point,
   four stat bands, streak as a stamped counter, today's quests as a short
   checklist preview.
5. **Player card**: tall "route passport" card designed for image export
   (share as PNG), rank stamp, stats, streak, QR-less clean footer.
6. **Quest log**: dated log sheet, complete stamps.
7. **Settings**: plain field-guide index list.

## 5. Accessibility and motion

- Text contrast: ink on limestone/paper and paper on summit/ink meet WCAG AA
  for body and large text.
- Minimum tap target 44 px; option cards use full-width rows.
- Motion is short (150–240 ms) and only for step changes and selection.
- Colour is never the only signal: selection also shows a filled check icon
  and border/shadow change.
