# AI_I notes (arena/AI_I.gd, the "Insane" opponent)

## Result vs AI_HARD (copy of AIHard.gd), both sides, final file
- Held-out maps 60-75: **32-0-0**. Held-out maps 80-95: **31-1-0** (loss: map 94 as team 0, t=930).
  Total 63 wins, 1 loss, 0 draws. As team 0 (the weak side): 31-1. As team 1: 32-0.
- Average length 567 s and 513 s, longest 1047 s.
- An earlier build (before the last three fixes) also went 32-0 on 60-75. No parameter was tuned on 60-95.
- Tuning maps 0-39: 80-0 (build v5).
- Others, maps 40-45, 12 matches each, build before the siege fix: AI_A 12-0, AI_B 12-0, AI_BASE 11-0-1.
  The AI_BASE draw (map 43) led to the siege fix; map 43 was then won 2 of 2.
- Reference: the untouched copy of Hard scored 4-7-1 against Hard on maps 0-5.

## Progress while building (A-B-draw)
| step | maps | result |
|---|---|---|
| + fast opening | 0-9 | 11-8-1 |
| + step-back micro | 0-11 | 21-3 |
| + long-distance routing, gather, pawn conversion | 0-11 | 24-0 |
| + no sealed barracks | 12-37 | 48-4 |
| + more meat workers, new home defense | 0-39 | 80-0 |

## What each tactic is worth
Ablation = turn one thing off in the finished AI, maps 40-51, 24 matches (baseline there 24-0).
1. Fast opening (P.boom). Off: 20-3-1. Hard sits at the 10 population cap from about 45 s to 130-150 s.
   AI_I puts its first 10 wood into a house, keeps houses ahead of population, delays the first barracks to
   13 pawns (9 if the enemy has any military) and puts houses next to resources as depots. 20 pawns at 150 s vs 10.
2. Step-back micro (P.dance). Off: 20-1-3. Attacks land instantly and then have a 1 s cooldown, so a Lancer hits,
   steps to the nearby cell the fewest enemies can reach, and returns when ready. Staged 20 Lancer + 3 Monk fights,
   24 each: field +6.5 -> +12.8 units of surviving army; attacking a defended base 11/24 -> 22/24 wins.
3. Home defense: mass in front of the castle, then fight together; pawns with knives join, up to 6 repair the castle.
   Off (joining, repair, massing): 23-1. Staged, 16 Lancers defending against 20: 6/24 -> 20/24 wins.
   Pawns joining is most of it (without: 11/24). It is partly Hard-specific: Hard's attackers ignore pawns.
4. Long-distance routing: own flood-fill map from each castle, walked in 12-cell legs. Not isolated.
5. Not sealing own units in: placement is refused if it closes off the cells around it. On map 6 up to 22 Lancers had
   been locked behind two barracks. Not isolated.
6. Micro every 0.1 s in contact (0.3 s otherwise). Staged fights +3.1 -> +6.4 (before the step-back).
7. Siege goal: if both sides of the castle are blocked, destroy the building in the way, or train Archers.
   Found from one draw. The archer branch has never been seen running.
8. No measurable effect in matches: turning surplus pawns into soldiers at the cap (off 24-0), hit spreading
   (off 24-0), waiting for the group before entering (off 23-0-1).

## Tried and rejected
- More Monks for the same population: 5 Monks -4.8, 9 Monks -8.3 (staged). Pull-back below 60% HP: worse. 0-30%: no better.
- Meat weight 110, first barracks at 11 or 16 pawns: slightly less army at 300 s.
- Attacking earlier (9 units, ratio 1.0): 24-0 but slower (533 s vs 513 s). 28 pawns: 24-0, 498 s avg, longest 1148 s; noise.
- Not tried: archers on high ground, towers, zone commands, backdoor, multi-prong. Archers: read from the numbers only
  (1.8 dps, 50 HP, arrows miss moving targets).

## Limits
- The baseline is at the ceiling, so 24-match ablations cannot separate small effects.
- Tuned mostly against Hard-style AIs. Not tested against a human or an early rush.
- Like the other AIs it ignores fog of war, and it reads enemy attack cooldowns, which a human cannot see.
- Thinking time on this PC: median 0.7 ms, p99 4.5 ms, max 12.7 ms (Hard 0.4 / 2.0 / 6.0). Not measured on a phone.

## Game problems found
- find_path gives up after 3500 cells, so units ordered across the map can stand still. Hard has no workaround.
- Buildings can only be hit in melee from the two cells beside them. If both are blocked (trees regrow there, or own
  buildings) the castle cannot be hit by melee: on map 43 the match ran out of time with 31 Lancers standing beside a castle at 450 HP.
- _can_build allows sealing trained units inside a pocket.
- Pawns repair at 5 HP/s each, free, even while the building is attacked.

## Tools
- I_run.sh A B "maps" jobs "param=value,...": like run.sh with parameter overrides (V=1 lists matches).
- I_arena.gd --log (state every 30 s), --perf (thinking time). I_sim.sh "maps" --sc=field|def|att --ua=L20M3P24 --ub=...: staged battle.
