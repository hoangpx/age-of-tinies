# AI_B notes (arena/AI_B.gd)

## Final results (held-out maps 10-17, both sides, final file)
- vs AI_BASE: **16-0** (before the stuck-site fix: 14-0 with 2 draws)
- vs AI_A (snapshot taken ~14:13 on 25 Dec; A keeps changing): **10-6**
- Tuning maps: vs AI_BASE 15-1 (maps 0-7, earlier version); vs AI_A 11-5 and 9-7 (maps 0-7, two different A snapshots).
- Matches are not deterministic. 1-3 game differences in 16 are noise.

## Kept, by measured effect
1. Target choice: hit whatever is already in strike range (lowest HP, monks first) before walking to a "better" target.
   vs AI_A 11-5 with it, 4-12 without. By far the largest micro gain.
2. Rewrite of the plan: 24 pawns, up to 4 barracks, Lancers + a few Monks, monks never get attack orders,
   attack goes straight for the castle. Against AI_BASE: copy of baseline 2-2, first rewrite 9-3.
3. Depot houses next to far sheep / gold / trees (sheep are the bottleneck and every unit costs meat);
   never build on top of sheep. With the early pawn-cap fix: AI_BASE 9-3 -> 15-1. Turning depots off vs AI_A: 2-10 against 4-8.
4. Keep training pawns early (do not stop at 9 waiting for a barracks): stopping gave 1-11 vs AI_A against 4-8.
5. Cancel (destroy, refunds wood) a site with no progress for 45 s. An unreachable house site blocked all further
   houses and froze the cap at 10. Fixed both draws vs AI_BASE (maps 16, 17).
6. Blacklist trees/gold a pawn could not reach; only take nodes whose standing side is walkable. (Not isolated.)
7. Small or unproven (about 1 game in 16): wounded lancers pull back to monks, monks stand behind and step away
   from melee, one monastery with monks at ~0.18 of fighters.

## Tried and dropped (vs AI_A)
- All-in pawn rush at 110 s: 4-8 (no gain); at 170 s: 1-11.
- 2 towers: 2-10.
- Earlier / more eager barracks: 2-9 and 5-11.
- Very defensive posture: 4-8 (same). Higher push ratio: 8-8 vs 9-7. 28 pawns: same. More monks: 8-8.
- Not tried: archers.

## Game bugs / exploits noticed (not used on purpose)
- Fighter.gd (carry branch): a pawn stuck for 30 frames while carrying delivers from wherever it is.
- Builder._clear_build_cells: placing a building deletes sheep/trees/bushes under it and orders any fighter there,
  including enemies, to move south. A player could use this to shove enemy units.
- Builder._can_build accepts cells that builders cannot reach; the site stays at 0 HP forever.
- Monk has no dmg set, so it keeps the default 4: an attack order makes a Monk melee and it stops healing.
  The current Hard AI sends its monks to attack.
- Like AI_BASE, this AI reads enemy units/buildings directly, ignoring fog of war.
