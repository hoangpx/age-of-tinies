# AI_A notes

## Results (final AI_A.gd)
vs AI_BASE, maps 0-17 with both sides (36 matches): 32 wins, 2 losses, 2 draws.
- Maps 0-9: 19-0-1. Maps 10-17 (held out): 13-2-1.
- Losses: map 12 and map 14, both as team 0. Draws: map 11 and map 4 (swapped), AI_A far ahead but the 1500 s limit ran out.
vs AI_B (snapshot taken near the end; AI_B was still changing):
- Maps 0-5: 6-6. Maps 10-17 (held out): 10-6. An early AI_B was beaten 10-2.
Matches are not deterministic (map 14 as team 0 lost in one run and won in the next), so 12-match samples are noisy (about +/-2).

## Tactics kept (A/B = variant vs the then-current AI_A, 12 matches unless noted)
- Big economy + Lancer + Monk army (26 pawns, 3-4 barracks). The first rewrite went 19-1 vs AI_BASE.
- Early first barracks (7 pawns, then 11 and 17). Delaying to 10/14/20 lost 0-12. The largest single effect. Earlier (5/9/14) was 5-7.
- Houses as forward depots next to far resources. Removing them: 4-8.
- Low attack threshold (push at 5+ soldiers with power > 0.9 x enemy + 1.5). 8-4 over the threshold 1.15; a passive 1.6 was 5-7.
- Wounded units (< 45% HP) walk back to a Monk. Removing retreat: 4-8. 0.5 vs 0.35: 7-5 (noise).
- One watch tower: 8-4 (small sample).
- Focus fire: 6-6, no measurable effect. 8 monks, no archery range, 6 barracks, 20 or 34 pawns, siege spread: neutral or slightly worse.
- Home defense: units rally on the threat, pawns help against small ones and flee large ones, pawns repair the castle. Not measured on their own.

## Tried and rejected
- Early worker harassment with 2 Lancers: removing it won 9-3. It splits and loses the units that make the timing attack. Code is still there (P.raid_n = 0).
- Heavy meat weighting for workers: 6-10. Less gold weighting: 8-8.

## Open problems
- Sometimes fails to finish a beaten enemy (the two draws). Likely melee crowding at the two side attack spots of a building or a pathing stall; not diagnosed.
- Meat is the bottleneck (often near 0 while gold piles up).

## Game bugs / exploitable rules (not used by AI_A unless said)
- Destroying or losing a House does not lower the population cap (on_house_built only adds).
- Placing a building shoves any unit on the footprint, enemy units included, with command_move (cancels their attack), and deletes resources under it. AI_A avoids spots near resources.
- Building placement has no fog or distance restriction.
- Destroying an unfinished site refunds the full wood cost, even when it is nearly destroyed by the enemy.
- From reading the code (not tested): Monks have the default 4 damage, so a Monk given an attack order would melee.
- A pawn stuck while carrying still delivers the resource from where it stands.
- Team 1 won all 8 AI_BASE mirror matches: the two sides are not balanced.
- Pawns training from every House makes pawn production scale with house count (may be intended).
