# bounce

Godot 4.8 (GL Compatibility) prototype: a 2-player (you vs CPU) ball-bouncing game on a 5x5 board.
The owner develops solo and talks in Japanese.

There are two versions:
- `main3d.tscn` / `main3d.gd` (main scene): real 3D physics (RigidBody3D on Jolt).
- `main.tscn` / `main.gd` + `board_sim.gd`: the original 2D version with a hand-written
  deterministic sim, kept as a reference. Run it with `godot --path . res://main.tscn`.

`sample_bounce.tscn` is a practice range for comparing bounce feels (keys 1-4), not part of the game.
It extends `main3d.gd` and only swaps the numbers in `FEELS`. Delete it once a feel is chosen.

## Workflow
- Solo project: commit and push straight to `main`. No feature branches or PRs unless asked.
- Commit after each change that works; push along with it.

## 3D version (`main3d.gd`)
- World in meters: x right, y up, z toward the player. Hand at `HAND` (z = +1), grid far away
  (`GRID_Z0` .. `GRID_Z1`), open floor in between for bounces and gimmicks. Everything
  (camera, light, table, HUD) is built in code in `_build_world`.
- Physics: Jolt (`physics/3d/physics_engine` in project.godot); the script sets 120 Hz ticks at
  runtime so the 2D version keeps 60 Hz. Bounce *adds up* between two bodies (ball + surface,
  clamped to 1), so the ball's own bounce is small and each surface sets its liveliness
  (`FIELD_BOUNCE` lively, `GRID_BOUNCE` dull so balls drop into cups).
- Jolt has no rolling resistance: `_track_balls` slows rolling balls (`ROLL_DECEL`) and their
  spin together. Ball damping is kept low; high damping kills the bounces.
- Grid: one mesh of 25 cells built in rings (cup floor, cup wall, dish, square edge) in
  `_add_cell`; the same mesh is the trimesh collision. Rebuilt per game (`_paint_grid`) for
  the cell-value colors. Triangles are wound by `_tri` from the wanted normal.
- Throw: thrown down (`SLAM_SPEED`) plus forward (`MIN_SPEED`..`MAX_SPEED` by power), so the
  first bounce is always on the floor just in front. The aim arrow points at that spot
  (`_first_bounce`, plain ballistics). A ball must touch the floor (`meta "floor"`) before it
  counts on the grid, else `MISS_NOBOUNCE`.
- Gimmicks are bodies with `meta "gimmick"`; their extra kick (bumper, trampoline, spinner
  pop) is applied in `_on_ball_hit`. Spinner = AnimatableBody3D turned only while rolling.
  Gimmicks can't go near the hand (`PLACE_MAX`), or a spinner there bats every shot away.
- Rules/turn flow are the same as the 2D version, plus goal cards: only `WAIT` may call `next_turn()`.
  Ownership comes from where balls rest (`_occupancy`); balls stay physical between shots.
- Miss bonus: the opponent places a ball in one of `GIFT_CHOICES` (3) random empty cells
  (`gift_cells`, highlighted for both sides). The 2D version still offers every empty cell.
- Goal cards (`GOALS`, 3D only): `State.GOAL` comes before `PLACE`; the side behind picks first.
  Scored in `_end_round`: own card done = its points, else the opponent steals half if their
  balls make the shape. Doubled in the last round. These points live in `goal_points`, because
  `scores` is recomputed from the board after every shot. The CPU sees cards through
  `_board_value`, so it both aims and places gifts for them. To add a card: an entry in `GOALS`
  plus its cell sets in `_build_goal_cells`. Cards tend to widen the leader's gap, so check
  the final score gaps over many autoplay runs after changing their points.
- CPU: picks a target cell (`_cpu_pick_target`), aims straight at it and picks the power from
  `CALIB` (measured distance per power). Re-measure with `--calib` after changing physics.
  Physics is chaotic on the grid, so the CPU's aim is only roughly right; that's intended.

## 2D version (`main.gd`, `board_sim.gd`)
- `BoardSim`: deterministic physics and scoring, no nodes. `BoardSim.score_team` and the miss
  constants are also used by the 3D version.
- The table is drawn in fake perspective (`_proj` / `_unproject`); logic uses flat coordinates.

## Testing
Godot is not on PATH; it is the Steam build:
`C:\Program Files (x86)\Steam\steamapps\common\Godot Engine\godot.windows.opt.tools.64.exe`

- Fast CPU-vs-CPU match (time_scale 6): `godot --headless --path . -- --autoplay` (~10 s)
- Human pacing: add `--realtime`.
- Your side played through real mouse events (goal card, drag, card click, rotate, placement, gift click):
  `godot --headless --path . -- --mousebot` (real time, ~2-3 min)
- Screenshots: run with a window and `--shots <dir>`, e.g.
  `godot --path . -- --autoplay --realtime --shots C:/tmp/shots` or `-- --mousebot --shots ...`
  (headless can't render).
- Power calibration for the CPU: `godot --headless --path . -- --calib` (~4 min)
- A good run ends with `shots_left=[0, 0]` and no `SCRIPT ERROR` lines. The engine's
  "leaked at exit" / "Unreferenced static string" lines on quit are engine noise.
- 2D version: append `res://main.tscn` after `--path .`.
