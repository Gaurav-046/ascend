# Ascend — XP and Leveling System (v1.0)

Design reference: Arise (Solo Leveling–inspired fitness app). Ranks, quests and stat
screens follow the same hunter fantasy: real workouts become quests, and the user
climbs E → S rank.

All numbers in this document are final and can be implemented as written.

---

## 1. System at a glance

| Part | What it does |
|---|---|
| Overall level | Levels 1–50. Fed by all XP. |
| Rank tier | E, D, C, B, A, S. Set by overall level threshold only. |
| Sub-stats | Strength, Endurance, Agility, Discipline. Each has its own XP pool and its own level 1–50. |
| XP sources | Completed workouts, daily quest completion, one-time milestones. |
| Anti-grind | Repeat penalty per identical activity per day, plus a daily XP cap per activity type. |

One rule joins everything: **stat XP is a share of overall XP, never extra XP.**
For every award, the weights of the stat tags add up to 1. So total stat XP
always equals total overall XP.

---

## 2. Activity types and stat tags

Every logged activity has one type. The type sets the stat weights and the daily cap.

| Activity type | Examples | Stat weights | Daily cap |
|---|---|---|---|
| Strength | Weights, calisthenics, push/pull/legs | Strength 1.0 | 300 XP |
| Endurance | Run, cycle, swim, row | Endurance 1.0 | 300 XP |
| Agility | Sprint drills, jump rope, balance, sport skill, plyometrics | Agility 1.0 | 180 XP |
| Hybrid: Circuit | Strength + cardio circuit | Strength 0.6, Endurance 0.4 | split by type |
| Hybrid: HIIT | Intervals, burpee sets | Endurance 0.5, Agility 0.5 | split by type |
| Hybrid: Sprint | Sprint intervals | Agility 0.6, Endurance 0.4 | split by type |
| Hybrid: Mobility | Yoga, stretch, cooldown | Agility 0.6, Discipline 0.4 | split by type |
| Discipline | Daily quest completion, rest-day check-in | Discipline 1.0 | 120 XP |

Hybrid rule: a hybrid activity is checked against **two** caps. The Strength part
counts toward the Strength cap, and the Endurance part counts toward the Endurance cap.

Workout difficulty rank (from the ranked workout library) is separate from the user
rank. It gives the multiplier `R`.

| Workout rank | R |
|---|---|
| E | 1.00 |
| D | 1.10 |
| C | 1.20 |
| B | 1.30 |
| A | 1.45 |
| S | 1.60 |

---

## 3. XP formulas

### 3.1 Base workout XP

```
XP_base = 5 × minutes × I × R
```

- `minutes` = logged session length.
- `I` = intensity factor: Light 0.8, Moderate 1.0, Hard 1.3, Max 1.6.
- `R` = workout rank multiplier from the table above (default 1.00).

### 3.2 Session length rule

- Less than 10 minutes: **0 XP**. The session is logged but earns nothing.
- 10 to 14 minutes: multiply by **0.75**.
- 15 minutes or more: no change.

### 3.3 Repeat penalty (diminishing returns)

An "identical activity" is the same workout template, or the same activity type
with the same exercise list. For the k-th identical activity in one day
(day resets at local midnight):

```
m(k) = 0.6^(k − 1)   for k = 1..5
m(k) = 0              for k ≥ 6
```

| Repeat in one day (k) | 1 | 2 | 3 | 4 | 5 | 6+ |
|---|---|---|---|---|---|---|
| Multiplier m(k) | 1.00 | 0.60 | 0.36 | 0.22 | 0.13 | 0 |

Different workouts of the same type count as different activities for `m(k)`.
They still share the daily type cap in 3.4.

### 3.4 Daily cap per activity type

For each type, a separate counter resets at local midnight. Each XP portion of
each award is cut to the remaining cap of its type. Any excess is lost.

| Type | Daily cap |
|---|---|
| Strength | 300 |
| Endurance | 300 |
| Agility | 180 |
| Discipline | 120 |
| **Total possible in one day** | **900** |

### 3.5 Order of operations

```
1. base     = 5 × minutes × I × R
2. duration = base × length multiplier (0, 0.75 or 1)
3. repeat   = duration × m(k)
4. split    = repeat × stat weight (for each stat in the tag set)
5. cap      = min(split, remaining cap of that type)
6. award    = round half up to the nearest 1 XP
```

### 3.6 Other XP sources

| Source | XP | Stat XP | Cap |
|---|---|---|---|
| Daily Quest completed (all items done) | 50 | Discipline 50 | once per day, inside the Discipline cap |
| Rest-day check-in | 20 | Discipline 20 | once per day, inside the Discipline cap |
| Milestone | from table 3.7 | none, except streak milestones (see below) | one time only, no daily cap |

Streak milestones also give the same amount as Discipline stat XP.

### 3.7 Milestones (one-time only)

| Milestone | XP | Extra stat XP |
|---|---|---|
| First workout | 100 | — |
| 10 total workouts | 250 | — |
| 50 total workouts | 800 | — |
| 100 total workouts | 1,500 | — |
| 250 total workouts | 3,500 | — |
| 500 total workouts | 7,500 | — |
| 1,000 total minutes | 300 | — |
| 5,000 total minutes | 1,200 | — |
| 10,000 total minutes | 2,500 | — |
| 25,000 total minutes | 6,000 | — |
| First workout of rank C or higher | 500 | — |
| First workout of rank S | 1,000 | — |
| 7-day streak | 200 | Discipline 200 |
| 30-day streak | 750 | Discipline 750 |
| 100-day streak | 2,500 | Discipline 2,500 |
| 365-day streak | 8,000 | Discipline 8,000 |

Milestones are one-time only, so they cannot be ground. They also give no
repeatable XP.

---

## 4. Level curve: evaluation and choice

Let `C(n)` be the XP needed to go from level `n` to level `n+1`. All three curves
below use the same starting cost, so the comparison is fair.

### 4.1 Linear

`C(n) = 150 + 80 × (n − 1)`

| Level | 1 | 5 | 10 | 20 | 30 | 40 | 49 |
|---|---|---|---|---|---|---|---|
| Cost | 150 | 470 | 870 | 1,670 | 2,470 | 3,270 | 3,990 |

- Total XP to level 50: **101,430**.
- At 250 XP per active day, level 49 takes 16 days.
- Good: simple, no wall, easy to explain.
- Bad: the cost never stops growing. The gap between level 39 and level 40 is 16×
  the gap between level 1 and level 2. To a player at rank A, the bar moves
  slower every single level. That is a slow grind wall, and the curve has no
  shape to look forward to. Total XP grows with the square of the level.

### 4.2 Exponential

`C(n) = 150 × r^(n − 1)`

| Level | 1 | 5 | 10 | 20 | 30 | 40 | 49 | Total to 50 |
|---|---|---|---|---|---|---|---|---|
| r = 1.10 | 150 | 220 | 354 | 917 | 2,379 | 6,172 | 14,553 | 158,578 |
| r = 1.15 | 150 | 262 | 528 | 2,135 | 8,636 | 34,939 | 122,910 | 941,311 |

- Good: the start is very fast, so new users level up often.
- Bad: the late game is a real wall. At r = 1.10, level 49 needs 58 active days
  at 250 XP per day. At r = 1.15, it needs 492 days. Both values kill long-term
  retention. Most players quit before the wall, not at it.

### 4.3 Logistic (chosen)

We apply the logistic shape to the **per-level cost**, not to the total XP.

```
C(n) = 150 + 1850 × (1 − e^(−(n − 1) / 15))
C(n) is then rounded to the nearest 5 XP.
```

- Smallest cost: `C(1) = 150`. Largest possible cost: about 2,000 (the ceiling).
- `C(50) = 1,930`. The last level costs 12.9× the first, and it stops growing.

| Level | 1 | 5 | 10 | 20 | 30 | 40 | 49 | Total to 50 |
|---|---|---|---|---|---|---|---|---|
| Cost | 150 | 585 | 985 | 1,480 | 1,730 | 1,865 | 1,925 | **70,425** |

Why this curve is the best pick for retention:

1. **No early-game tedium.** One normal workout (about 150–225 XP) clears level 1.
   Levels 2–5 cost less than 600 XP each, so the first rank-ups come in the first
   week. Rank D comes at about 20 active days.
2. **No late-game grind wall.** Every level after 30 costs between 1,730 and
   1,930 XP. At 250 XP per active day, that is 7–8 days per level. It never
   grows past the ceiling. The daily caps mean XP income is limited, so the
   ceiling also caps the time to level.
3. **The curve has a visible shape.** Early levels are fast, the mid game is
   steady, and the A→S stretch is long and even. Players can plan for it.
4. **Specialization has room.** Levels 1–20 arrive fast, so users can explore all
   four stats before they commit to one.
5. **A total that fits the reference app.** 70,425 XP to level 50 is about 12–14
   months for a consistent user who trains 5 days a week. This is close to the
   Arise pace, where S rank feels like a yearly goal.

Note: a logistic shape applied to the **total** XP would make late levels cheaper
than mid levels. That removes the goal at the top. So we keep the logistic on
the per-level cost.

---

## 5. Rank tiers

Rank is set by overall level only. No other condition.

| Rank | Level range | Total XP to enter | Active days at 250 XP/day | Approx. time at 5 active days/week |
|---|---|---|---|---|
| E | 1–9 | 0 | 0 | Day 1 |
| D | 10–19 | 5,060 | 20 | ~1 month |
| C | 20–29 | 17,405 | 70 | ~3.5 months |
| B | 30–37 | 33,475 | 134 | ~6.5 months |
| A | 38–44 | 47,755 | 191 | ~9 months |
| S | 45–50 | 60,855 | 243 | ~12 months |

Level 50 is the current cap. S rank starts at level 45 and has 5 levels of
headroom for future updates (for example S+ or Monarch at level 51+).

Rank-up reward: a full-screen rank-up screen in the System style (blue window),
a new rank badge, and unlock of workouts tagged at the new rank.

---

## 6. Sub-stat leveling logic

Each stat has its own XP pool and its own level, from 1 to 50. Stats use the
**same curve `C(n)`** and the **same rank thresholds** as the overall level.

Rules:

1. **Source.** On every award, each stat gets `award × weight` (weights in
   section 2). The weights always add up to 1, so stat XP comes out of the
   overall XP. It is never extra.
2. **Pool.** Each stat keeps its own running XP total. It does not decay.
3. **Level.** `stat level = largest L where sum of C(1..L−1) ≤ stat XP`.
   In other words, the same table as section 7.
4. **Stat rank.** Same thresholds as section 5.
5. **Stat ≤ overall.** This rule holds by itself, with no check: a stat's XP can
   never be more than the total XP. So a stat can never be higher than the
   overall level.
6. **Stat level-up feedback.** A small System line in the workout summary, for
   example: `STRENGTH +225 XP — STRENGTH Lv. 4 → 5`.

What the numbers feel like:

| Play style at overall level 50 | Stat result |
|---|---|
| All XP in one stat | That stat reaches level 50; the others stay near 1 |
| Even split over two stats | Each reaches about level 31 |
| Even split over four stats | Each reaches about level 20 |

This rewards a player for choosing a training style. A pure runner gets high
Endurance and low Strength. A mixed player gets many mid-level stats. No stat
shows a number that the player did not earn.

Discipline is special: it grows from daily quests, rest-day check-ins, mobility
sessions and streak milestones. So it measures consistency, not one workout type.

---

## 7. XP table, levels 1–50

`XP to next` = `C(n)`. `Total XP` = XP needed to reach that level.
`Active days` = total XP ÷ 250, rounded. 250 XP is a typical active day: one
35–45 minute workout plus the daily quest.

| Level | Rank | XP to next | Total XP | Active days |
|---|---|---|---|---|
| 1 | E | 150 | 0 | 0 |
| 2 | E | 270 | 150 | 1 |
| 3 | E | 380 | 420 | 2 |
| 4 | E | 485 | 800 | 3 |
| 5 | E | 585 | 1,285 | 5 |
| 6 | E | 675 | 1,870 | 7 |
| 7 | E | 760 | 2,545 | 10 |
| 8 | E | 840 | 3,305 | 13 |
| 9 | E | 915 | 4,145 | 17 |
| 10 | D | 985 | 5,060 | 20 |
| 11 | D | 1,050 | 6,045 | 24 |
| 12 | D | 1,110 | 7,095 | 28 |
| 13 | D | 1,170 | 8,205 | 33 |
| 14 | D | 1,220 | 9,375 | 38 |
| 15 | D | 1,275 | 10,595 | 42 |
| 16 | D | 1,320 | 11,870 | 47 |
| 17 | D | 1,365 | 13,190 | 53 |
| 18 | D | 1,405 | 14,555 | 58 |
| 19 | D | 1,445 | 15,960 | 64 |
| 20 | C | 1,480 | 17,405 | 70 |
| 21 | C | 1,510 | 18,885 | 76 |
| 22 | C | 1,545 | 20,395 | 82 |
| 23 | C | 1,575 | 21,940 | 88 |
| 24 | C | 1,600 | 23,515 | 94 |
| 25 | C | 1,625 | 25,115 | 100 |
| 26 | C | 1,650 | 26,740 | 107 |
| 27 | C | 1,675 | 28,390 | 114 |
| 28 | C | 1,695 | 30,065 | 120 |
| 29 | C | 1,715 | 31,760 | 127 |
| 30 | B | 1,730 | 33,475 | 134 |
| 31 | B | 1,750 | 35,205 | 141 |
| 32 | B | 1,765 | 36,955 | 148 |
| 33 | B | 1,780 | 38,720 | 155 |
| 34 | B | 1,795 | 40,500 | 162 |
| 35 | B | 1,810 | 42,295 | 169 |
| 36 | B | 1,820 | 44,105 | 176 |
| 37 | B | 1,830 | 45,925 | 184 |
| 38 | A | 1,845 | 47,755 | 191 |
| 39 | A | 1,855 | 49,600 | 198 |
| 40 | A | 1,865 | 51,455 | 206 |
| 41 | A | 1,870 | 53,320 | 213 |
| 42 | A | 1,880 | 55,190 | 221 |
| 43 | A | 1,890 | 57,070 | 228 |
| 44 | A | 1,895 | 58,960 | 236 |
| 45 | S | 1,900 | 60,855 | 243 |
| 46 | S | 1,910 | 62,755 | 251 |
| 47 | S | 1,915 | 64,665 | 259 |
| 48 | S | 1,920 | 66,580 | 266 |
| 49 | S | 1,925 | 68,500 | 274 |
| 50 | S | 1,930 | 70,425 | 282 |

Level 50 is the cap. The `C(50) = 1,930` row is shown for future levels above the
current cap.

Sub-stat levels use the same `XP to next` and `Total XP` columns.

---

## 8. Worked examples

**A. First workout.** 30-minute Moderate Strength session, rank E.
1. `5 × 30 × 1.0 × 1.0 = 150`
2. Length rule: 150. Repeat k = 1: 150.
3. Award: **Strength +150, overall +150.**
Result: level 1 → 2 at once. 150 XP left over toward level 3.

**B. Second identical session, same day.** Repeat k = 2.
1. `5 × 30 × 1.0 × 1.0 = 150` → `× 0.60 = 90`.
2. Strength cap left: 300 − 150 = 150. 90 fits.
3. Award: **Strength +90, overall +90.**

**C. Hard 60-minute run, rank B.**
1. `5 × 60 × 1.3 × 1.3 = 507`
2. Repeat k = 1: 507.
3. Cap: min(507, 300) = **300 Endurance XP, overall +300.**
The remaining 207 XP is lost. If the user already had 100 Endurance XP today,
the award is 200.

**D. 20-minute Max HIIT, rank C.**
1. `5 × 20 × 1.6 × 1.2 = 192`
2. Weights 0.5 / 0.5: Endurance 96, Agility 96. Each part checks its own cap.
3. Award: **overall +192, Endurance +96, Agility +96.**

**E. Daily quest completed.** +50 overall, +50 Discipline. If today's Discipline
cap is not used up.
**Rest-day check-in.** +20 overall, +20 Discipline.

**F. 7-day streak milestone.** +200 overall, +200 Discipline. No cap.

---

## 9. Anti-grinding safeguards (summary)

| Safeguard | Rule | What it stops |
|---|---|---|
| Repeat penalty | `m(k) = 0.6^(k−1)`, zero at 6th repeat | Spamming the same short workout |
| Type daily caps | STR 300, END 300, AGI 180, DISC 120 | Long "junk" sessions and all-day farming |
| Total daily ceiling | 900 XP | Unbounded XP in one day |
| Minimum length | Under 10 minutes = 0 XP | One-minute fake sessions |
| One-time milestones | Each pays once per account | Milestone farming |
| No extra stat XP | Stat XP is a share of overall XP | Double counting |

More rules worth adding in the backend:

- One award per logged session. A session can be edited for 48 hours, then it
  locks. A session cannot be deleted and re-logged to get XP again in the same day.
- Backdating is allowed for 48 hours only. XP is counted against the day of the
  original session date.
- The daily cap counter and repeat counter use the user's local midnight.

Resulting pace check: a realistic active day is one workout (150–300 XP) plus the
daily quest (50 XP), which is about 250 XP. That equals the "Active days" column
in section 7: D rank in about 1 month, C in about 3.5 months, B in about
6.5 months, A in about 9 months, S in about 12 months, all at 5 active days
per week.

---

## 10. Implementation notes

```
C(n)      = round_to_5(150 + 1850 * (1 - exp(-(n - 1) / 15)))
level(xp) = count of levels n >= 1 where sum(C(1..n-1)) <= xp, capped at 50
rank(L)   = E:1-9, D:10-19, C:20-29, B:30-37, A:38-44, S:45-50
```

Because `C(n)` only needs integer values 1–50, it can be stored as a constant
table copied from section 7. This removes floating point from the app and keeps
server and client in agreement.

State to store per user per day: `xpAwarded[type]` and `repeatCount[activityKey]`.
State to store per user per activity: `milestonesClaimed[]`.

The file `docs/xp-table.json` holds the table in machine-readable form.
