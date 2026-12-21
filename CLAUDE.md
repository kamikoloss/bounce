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
- F1 toggles the full predicted path while aiming (debug). Normal play shows only the arrow.
- To tune hops, a scratch script measuring peak height / hop count / settle time per power
  on an empty board is quick to write against `BoardSim` and run with `-s`.
- Tuning values are constants at the top of each file.

## Testing
Godot is not on PATH; it is the Steam build:
`C:\Program Files (x86)\Steam\steamapps\common\Godot Engine\godot.windows.opt.tools.64.exe`

- Fast CPU-vs-CPU match: `godot --headless --path . -- --autoplay`
- Same pacing as a human game (catches timing bugs): `godot --headless --path . -- --autoplay --realtime`
- A good run ends with `shots_left=[0, 0]` and no `ERROR` lines.
