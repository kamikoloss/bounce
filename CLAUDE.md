# bounce

Godot 4.8 (GL Compatibility) prototype: a 2-player (you vs CPU) slingshot ball game on a 5x5 board.
The owner develops solo and talks in Japanese.

## Workflow
- Solo project: commit and push straight to `main`. No feature branches or PRs unless asked.
- Commit after each change that works; push along with it.

## Code
- `board_sim.gd` (`BoardSim`): deterministic physics and scoring, independent of rendering.
  The live game, the aim preview and the CPU all step the same code at a fixed `DT`.
  Keep it free of nodes/drawing so another view (e.g. 3D) can reuse it.
- `main.gd`: turn flow (state machine), input, drawing, CPU. Only the `WAIT` state may call
  `next_turn()`, so exactly one chain of turns runs at a time.
- The table is drawn in perspective (`_proj` / `_unproject`, camera constants `PITCH_DEG`,
  `CAM_DIST`), but all game logic uses flat table coordinates plus a height `z`.
  Mouse input is converted with `_unproject` into `mouse_w` before the logic sees it.
- Misses (`BoardSim.MISS_*`): over the far/side edge = out (falls; only the near edge has a
  rail), stopped off the grid = short, in a cell an older ball holds = overlap.
  Balls are stored oldest first; only the oldest ball in a cell is pulled into it, so a
  newcomer rolls on. (Pulling both made them push each other forever.)
- Shots are slammed down from hand height (`LAUNCH_H`, `SLAM_SPEED`) and bounce like a
  ping-pong ball. Each cell has a cup (`CUP_R`): a bounce landing in a free cup drops in.
- Gimmicks: bumper, wall, spinner (turns with the sim clock `time`, only while balls move),
  trampoline. They can be placed on the grid or the field (`PLACE_AREA`). Balls fly over
  anything lower than they are.
- Aiming shows the path up to the 2nd touchdown; F1 (debug) shows all of it.
- To tune physics, write a scratch script against `BoardSim` and run it with `-s`:
  e.g. 300 random shots on an empty board -> cup / out / short rates, average settle time,
  bounce height and which row each power reaches. Targets so far: ~65% cup on an empty
  board, settle ~1-2 s.
- Tuning values are constants at the top of each file.

## Testing
Godot is not on PATH; it is the Steam build:
`C:\Program Files (x86)\Steam\steamapps\common\Godot Engine\godot.windows.opt.tools.64.exe`

- Fast CPU-vs-CPU match: `godot --headless --path . -- --autoplay`
- Same pacing as a human game (catches timing bugs): `godot --headless --path . -- --autoplay --realtime`
- A good run ends with `shots_left=[0, 0]` and no `ERROR` lines.
