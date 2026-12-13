# People vanish from view (step 1: reproduce and bisect)

Real play (godot-shot, Windows Godot, forward_plus), on foot, 60 s of forward walking after the first
state, Oulu at 2026-10-21T13:00 with generated weather; one extra run in Helsinki. Temporary counters in
`buildings_3d.gd` (undrawn = a person asked for with no mesh and no fallback; stale = drawn from the
fallback pose of the same look), a per-second log line, removed afterwards. Spec:
`docs/specs/people-vanish-and-walk-anim.md`.

## Result

The bug reproduces in every run, and at every commit tried. There is no first bad commit: the commits
79201e97, 157f7da9, 31afcfa2, 6e96e4ae and f855dbcb behave the same. The warm-up, startup-gate and
tyre-mark commits are cleared.

| Run | secs with undrawn>0 (t>=5 s) | max undrawn | max stale | max queued person jobs | oldest job | evictions |
|---|---|---|---|---|---|---|
| f855dbcb Oulu | 55/55 | 81 | 53 | 218 | 38 s | 0 |
| f855dbcb Helsinki | 54/54 | 80 | 58 | 202 | 48 s | 0 |
| 157f7da9 Oulu | 45/55 | 80 | 37 | 134 | 42 s | 0 |
| 31afcfa2 Oulu | 55/55 | 81 | 42 | 187 | 49 s | 0 |
| 6e96e4ae Oulu | 48/54 | 76 | 40 | 147 | 49 s | 0 |
| 79201e97 Oulu | 32/55 | 20 | 13 | 156 | 50 s | 0 |

## Findings

- At t = 1 s all 80 state people are undrawn with 218 jobs queued; they fill in over about 4 s.
- From t = 10 s to 45 s, 5-19 people are undrawn and 7-18 drawn stale each second.
- Eviction is ruled out: the cache stays at 533 of 1024 meshes or fewer, 0 evictions.
- Publishing is not the limit. In the f855dbcb Oulu run 44 of 59 seconds had no finished person job
  while the head job was older than 3 s; the cache stayed at 360 meshes from t = 15 s to 45 s, then 35
  jobs finished at once at t = 46 s. The jobs themselves are not completing for 30-50 s.
- Not logged in this step: what occupies the worker pool (step 2: `people-vanish-02.md`).
- The player's own pose keys change at 6 per second while moving; whether the frozen fallback pose is
  shown for the player was not logged per person. Some Helsinki seconds show only `standing_*` because
  the test walker was stopped (fixed heading), not stalled.
- The newest F12 screenshot JSON has no pedestrians, so `repro-at` did not apply.
