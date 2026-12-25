# bounce

Godot 4.8 (GL Compatibility) prototype: a 2-player (you vs CPU) ball-bouncing game on a board of
5x5 squares or 23 hexagons.
The owner develops solo and talks in Japanese.

There are two versions:
- `main3d.tscn` / `main3d.gd` (main scene): real 3D physics (RigidBody3D on Jolt).
- `main.tscn` / `main.gd` + `board_sim.gd`: the original 2D version with a hand-written
  deterministic sim, kept as a reference. Run it with `godot --path . res://main.tscn`.

`SPEC.md` (in Japanese) is the spec of the 3D version as the player sees it: turn flow, scoring, misses, all goal cards
and gimmicks. Read it first for what the rules are. This file holds how they are built and why the owner wanted them so.

## Workflow
- Solo project, but never push straight to `main`: make a PR for every change and merge it without waiting for the owner's OK.
- Commit after each change that works.
- A change to a rule, a goal card, a gimmick, a control or a number named in `SPEC.md` updates `SPEC.md` in the same PR.
  Don't repeat rules here. The card pictures in `docs/` are screenshots; replace them when cards change
  (`docs/.gdignore` keeps Godot from importing them).

## 3D version (`main3d.gd`)
- World in meters: x right, y up, z toward the player. Hand at `HAND` (z = +1), grid far away
  (`GRID_Z0` .. `GRID_Z1`), open floor in between for bounces and gimmicks. Everything
  (camera, light, table, HUD) is built in code in `_build_world`.
- Physics: Jolt (`physics/3d/physics_engine` in project.godot); the script sets 120 Hz ticks at
  runtime so the 2D version keeps 60 Hz. Bounce *adds up* between two bodies (ball + surface),
  so the ball's own bounce is 0 and each surface holds the whole value
  (`FIELD_BOUNCE` lively, `GRID_BOUNCE` dull so balls drop into cups).
- Feel: the owner picked "ping-pong ball" (light, quick drop, small hops). It comes from
  `GRAVITY` 22 on the balls, because the table is about 6x real size and 9.8 looks slow and heavy.
  Gimmick kicks are tuned for that gravity.
- Jolt has no rolling resistance: `_track_balls` slows rolling balls (`ROLL_DECEL`) and their
  spin together. Ball damping is kept low; high damping kills the bounces.
- Stages (`STAGES`): `State.STAGE` comes first in every game (also after R). `square` is 5x5; `hex` has its
  odd columns moved half a cell nearer with one row less (5/4/5/4/5 = 23 cells), because straight rows were too
  easy to aim at for the owner. Both keep (column, row) cells and `row * COLS + column` arrays, so
  loop over `board_cells`, never over all `COLS * ROWS`. Everything that depends on the shape is under
  "board shape" (`_cell_of`, `_cell_center3`, `_cell_corners`, `_find_lines`). Hex lines run three ways, and a
  BINGO needs a full line of `HEX_BINGO_MIN` (4) or more.
- Every ball that comes by low over the grid ends up in a free cup; the owner hated balls stopping between cups.
  Two parts: each cell is a funnel sloping up to its corners (`FUNNEL_SLOPE`), and `_pull_to_cup` steers slow balls
  (`PULL_CATCH`), stops them at the grid's edges, and hops them over a ball that is in the way. Fast balls roll on, or every
  shot would end in the first row. "かぶり" can therefore only happen when every cup is taken.
- Grid: one mesh of cells built in rings (cup floor, cup wall, funnel, cell edge) in
  `_add_cell`; the same mesh is the trimesh collision. Rebuilt per game (`_paint_grid`) for
  the cell-value colors. Triangles are wound by `_tri` from the wanted normal.
- Throw: three clicks (`aim_step`): direction by mouse, then two swinging gauges, angle (`MIN_TILT`
  flat and far .. `MAX_TILT` steep and high) and power (speed along that arrow). The ball starts
  high (`HAND` y) and is slammed DOWN onto the floor in front, which the owner asked for. Clicks go
  through `_aim_click`, every frame through `_update_aim`. The camera (`CAMERA_AT`) looks from the
  side a bit so the drop shows, and follows the ball after a throw (`_move_camera`). `_predict`
  repeats the physics numbers to draw the arrow, so change both together. It ends at the first
  bounce: the owner found the hops after it gave the answer away (F1 shows them for debugging).
  The dashed direction line fades out before the grid (`AIM_LINE_FADE` .. `AIM_LINE_END`) for the same reason.
  A ball must touch the floor (`meta "floor"`) before it
  counts on the grid, else `MISS_NOBOUNCE`.
- Gimmicks are bodies with `meta "gimmick"`; their extra kick (bumper, trampoline, spinner
  pop, sticky floor, balloon) is applied in `_on_ball_hit`. Spinner = AnimatableBody3D that turns all the time (the
  owner didn't want moving gimmicks to stop between shots). Fan wind, magnet pull and the ring's boost work without
  contact: `_apply_fields`, which skips balls below `FIELD_MIN_Y` so none leaves its cup.
  Ten types; each round offers `CHOICES` (3) random ones. Three float (`AIR_Y`: balloon, ring, magnet) on a pole (`_add_pole`),
  so that the player only picks a floor point; the owner asked for the pole. A new type needs an entry in `GIMMICK_TYPES`,
  `GIMMICK_NAME`, `GIMMICK_DESC`, `_footprint`, `_make_gimmick` and `_draw_gimmick_icon`, and a row in `SPEC.md`.
  Gimmicks can't go near the hand (`PLACE_MAX`), or a spinner there bats every shot away.
  No part of one may reach over a cell (`_footprint` in `_can_place`); the owner didn't want cups covered.
  Where it can't go, the preview turns red at its full size (`_tint_ghost`); shrinking it confused the owner.
- Rules/turn flow are the same as the 2D version, plus goal cards: only `WAIT` may call `next_turn()`.
  Ownership comes from where balls rest (`_occupancy`); balls stay physical between shots.
- Miss bonus: the opponent places a ball in one of `GIFT_CHOICES` (3) random empty cells
  (`gift_cells`, highlighted for both sides). The 2D version still offers every empty cell.
- Goal cards (`SQUARE_GOALS` and `HEX_GOALS`, 20 kinds per stage, 3D only; each side is offered 3 random ones): `State.GOAL` comes before `PLACE`; the side behind picks first.
  Scored in `_end_round`. These points live in `goal_points`, because
  `scores` is recomputed from the board after every shot. The CPU sees cards through
  `_board_value`, so it both aims and places gifts for them. To add a card: an entry in the stage's goals
  plus either an example in `SQUARE_SHAPES` / `HEX_SHAPES` (hex ones in axial coordinates; turned and mirrored copies count, unless in `GOAL_FIXED`)
  or a zone in `_build_goal_ways` (any n balls inside it), and a row in `SPEC.md`. The small map on the card follows from that. It shows the zone in green
  (`ZONE_COLOR`) and an example with the needed number of balls in yellow; the owner found one color for both unclear.
  The last line of a card says how many balls already count (`_goal_progress` on `board_grid`, the board as of the last scoring),
  and `_draw_goal_balls` rings those balls in gold only while the mouse is over a card (rings all the time were in the way for the owner): the owner found it unclear that balls
  from earlier rounds count. It also warns when the other side is about to steal. A card pays once, however often its shape is made (owner's decision).
  Card points follow how often the CPU finished each one when picking at random. Cards tend to widen the leader's gap, so check
  the final score gaps over many autoplay runs after changing their points.
- Screen (all drawn by code in `_draw_hud`, 1280x720): the owner wants it to feel like a match against someone, with
  both scores close together. Scoreboard at the top middle (`_draw_scoreboard`: faces, lead bar), below it the rounds as one strip
  (`_draw_rounds`: each round's card, then its balls in throwing order; the owner couldn't link rounds, balls left and new cards when they were shown apart), the player's
  card and choices in the left column, the CPU's card at the right, `message` at the bottom left. The CPU talks in a
  bubble: `_cpu_say(key)` picks a random line from `CPU_LINES`, and `_mood` sets both faces from it.
  `_show_banner` announces rounds and turns without holding up the game.
- Rules text sits behind a button (`_show_rules`, H key), because it got too long for the screen. It pauses the tree; this
  script keeps running (`PROCESS_MODE_ALWAYS`), so anything new that moves by itself must check `get_tree().paused`.
  A new rule goes into `_draw_rules` and `SPEC.md`.
- CPU: picks a target cell (`_cpu_pick_target`), aims straight at it and picks the power from
  `CALIB` (measured distance per power). It always throws at `CPU_TILT` angle, which
  `CALIB` is measured at. Re-measure with `--calib` after changing physics (`--tilt 0..1` for others).
  Physics is chaotic on the grid, so the CPU's aim is only roughly right; that's intended.
  It acts its moves out with its own cursor (`_cpu_turn`, `_cpu_place`, `_cpu_consider` through
  `_animate`); fast autoplay skips the acting. The cursor wanders at random (`_cpu_wander`):
  a fixed look-look-decide pattern felt fake to the owner. The owner finds the CPU's strength just right.

## 2D version (`main.gd`, `board_sim.gd`)
- `BoardSim`: deterministic physics and scoring, no nodes. `BoardSim.score_lines` and the miss
  constants are also used by the 3D version.
- The table is drawn in fake perspective (`_proj` / `_unproject`); logic uses flat coordinates.

## Testing
Godot is not on PATH; it is the Steam build:
`C:\Program Files (x86)\Steam\steamapps\common\Godot Engine\godot.windows.opt.tools.64.exe`

- Fast CPU-vs-CPU match (time_scale 6): `godot --headless --path . -- --autoplay` (~10 s).
  With `--fixed-fps 60` before `--path` it runs as fast as the machine can (~2 s).
- All of these play the square stage; add `--stage hex` for the hex one (also for `--calib` and `--mousebot`).
- `Engine.time_scale` stretches the physics step too, so the tick rate is raised with it (`FAST`).
- Human pacing: add `--realtime`.
- `--gimmicks ring,fan` offers only those gimmicks, to test them.
- Your side played through real mouse events (goal card, three-click throw, card click, rotate, placement, gift click):
  `godot --headless --path . -- --mousebot` (real time, ~2-3 min)
- Screenshots: run with a window and `--shots <dir>`, e.g.
  `godot --path . -- --autoplay --realtime --shots C:/tmp/shots` or `-- --mousebot --shots ...`
  (headless can't render).
- Power calibration for the CPU: `godot --headless --path . -- --calib` (~30 s with `--fixed-fps 60`)
- A good run ends with `shots_left=[0, 0]` and no `SCRIPT ERROR` lines. The engine's
  "leaked at exit" / "Unreferenced static string" lines on quit are engine noise.
- 2D version: append `res://main.tscn` after `--path .`.
