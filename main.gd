extends Node2D
## bounce — first playable prototype.
##
## Pull back and release to lob a ball onto a 5x5 board; it hops a few times, then rolls.
## The table is drawn in perspective, but all game logic works in flat table coordinates.
## Every horizontal or vertical line of 2+ of your balls scores the sum of its cells;
## a full row or column is a BINGO (x3).
## A ball that misses the board gives your opponent a free placement on any empty cell.
## Each round both sides place one gimmick in the middle field, then shoot twice each.
##
## Run with `-- --autoplay` to have the CPU play both sides (used for headless testing);
## add `--realtime` to keep normal game pacing, which is how a human game runs.

## WAIT = between steps (showing a result). Only WAIT may move on to the next turn,
## so exactly one chain of turns is ever running.
enum State { PLACE, AIM, CPU_THINK, ROLLING, WAIT, GIFT, OVER }

const PLAYER := 0
const CPU := 1
const TEAM_NAME := ["あなた", "CPU"]
const TEAM_COLOR := [Color("ff6b5b"), Color("4aa8ff")]

const SCREEN := Vector2(1280, 720)
const TABLE := Rect2(440, 40, 400, 660)    # far and side edges line up with the grid: past them is out
const GRID_ORIGIN := Vector2(440, 40)
const CELL := 80.0
const COLS := 5
const ROWS := 5
const FIELD := Rect2(450, 456, 380, 150)   # the open area between the launch spot and the grid
const PLACE_AREA := Rect2(440, 40, 400, 560)  # gimmicks go anywhere on the grid or the field
const LAUNCH := Vector2(640, 652)

const MAX_DRAG := 150.0
const MIN_DRAG := 10.0
const MAX_SPEED := 950.0
const PREVIEW_LANDINGS := 2                # aim preview: the path up to this many touchdowns (F1: all)
const MAX_ROLL_TIME := 5.0                 # a shot is cut off after this, to keep the tempo

# perspective camera (see _setup_camera)
const PITCH_DEG := 55.0                    # 90 = straight down, lower = flatter view
const CAM_DIST := 1100.0                   # farther = weaker perspective
const VIEW_RECT := Rect2(404, 8, 472, 704)  # where the table is drawn on screen
const TABLE_THICKNESS := 30.0
const CUP_SINK := 6.0                      # how far a ball in a cup sits below the table top
const POP_MSEC := 600

const ROUNDS := 3
const SHOTS_PER_ROUND := 2
const GIMMICK_TYPES := ["bumper", "wall", "spinner", "trampoline"]
const GIMMICK_NAME := {"bumper": "バンパー", "wall": "かべ", "spinner": "回転羽", "trampoline": "ぽんぽこ台"}
const GIMMICK_DESC := {
	"bumper": "当たると勢いよく弾き返す",
	"wall": "ボールを反射する。回転できる",
	"spinner": "ボールが動く間ぐるぐる回って打ち返す",
	"trampoline": "乗ったボールを高く跳ね上げる",
}
const CHOICES := 3
const MISS_TEXT := {
	BoardSim.MISS_OUT: "場外",
	BoardSim.MISS_SHORT: "とどかず",
	BoardSim.MISS_OVERLAP: "かぶり",
}
const MISS_MARK_MSEC := 2500     # how long a miss marker stays on the table
const GIMMICK_SPACING := 60.0

const MISS_GIFT_VALUE := 5.0     # how much the CPU fears handing over a free placement
const CPU_AIM_ERROR_DEG := 3.0   # CPU's shaky hand; 0 = perfect aim
const CPU_FRAME_BUDGET_USEC := 9000
const CPU_SIM_TIME := 3.5         # how far ahead the CPU plays each candidate shot
const CPU_MIN_THINK_SEC := 0.8   # so the CPU's turn is visible even when it decides fast

var sim: BoardSim
var values: Array = []
var state := State.PLACE
var game_id := 0                 # bumps on restart so stale coroutines stop
var round_i := 0
var turn_order: Array[int] = []
var turn_i := 0
var current_team := PLAYER
var shots_left := [0, 0]
var scores := [0, 0]
var lines := [[], []]
var gift_queue: Array[int] = []
var message := ""

var dragging := false
var drag_start_w := Vector2.ZERO           # in table coordinates
var mouse := Vector2.ZERO                  # on screen
var mouse_w := Vector2.ZERO                # the table point under the mouse
var preview := PackedVector3Array()        # predicted path: x, y, height
var landings := PackedVector3Array()       # where the predicted path touches down
var show_path := false                     # debug: F1 shows the whole predicted path while aiming
var miss_marks := []                       # [{pos, team, reason, time}] for the last shot's misses
var pops := []                             # [{pos, time}] rings where balls just dropped into cups

var choices: Array = []
var selected := 0
var ghost_rot := 0.0

var roll_time := 0.0
var autoplay := false
var realtime := false            # with --autoplay: keep real-time pacing, like a human game
var shots_taken := 0
var font: Font


func _ready() -> void:
	autoplay = "--autoplay" in OS.get_cmdline_user_args()
	realtime = "--realtime" in OS.get_cmdline_user_args()
	var sf := SystemFont.new()
	sf.font_names = PackedStringArray(["Yu Gothic UI", "Meiryo", "Hiragino Sans", "Noto Sans CJK JP", "sans-serif"])
	font = sf
	_setup_camera()
	randomize()
	new_game()


func new_game() -> void:
	game_id += 1
	sim = BoardSim.new(TABLE, GRID_ORIGIN, CELL, COLS, ROWS)
	values.clear()
	for i in COLS * ROWS:
		values.append([1, 1, 1, 2, 2, 3].pick_random())
	scores = [0, 0]
	lines = [[], []]
	shots_left = [ROUNDS * SHOTS_PER_ROUND, ROUNDS * SHOTS_PER_ROUND]
	gift_queue.clear()
	shots_taken = 0
	dragging = false
	_clear_preview()
	miss_marks.clear()
	pops.clear()
	round_i = 0
	start_round()


func start_round() -> void:
	var first := round_i % 2  # sides take turns going first
	turn_order.clear()
	for k in SHOTS_PER_ROUND:
		turn_order.append(first)
		turn_order.append(1 - first)
	turn_i = -1
	choices = GIMMICK_TYPES.duplicate()
	choices.shuffle()
	choices.resize(CHOICES)
	selected = 0
	if autoplay:
		_cpu_place(PLAYER)
		_cpu_place(CPU)
		state = State.WAIT
		next_turn()
		return
	state = State.PLACE
	message = "ラウンド %d：ギミックを 1 つ選んで、真ん中のエリアに置こう。\n右クリック / ホイールで回転。" % (round_i + 1)


func next_turn() -> void:
	if state != State.WAIT:
		push_error("next_turn() called in state %s; ignored" % State.keys()[state])
		return
	turn_i += 1
	if turn_i >= turn_order.size():
		round_i += 1
		if round_i >= ROUNDS:
			_game_over()
		else:
			start_round()
		return
	current_team = turn_order[turn_i]
	if current_team == PLAYER and not autoplay:
		state = State.AIM
		message = "あなたの番。ドラッグで引っ張って、離すと発射！"
	else:
		_cpu_turn(current_team)


# --- turn flow ---------------------------------------------------------------

func _launch(v: Vector2, t: int) -> void:
	sim.add_shot(LAUNCH, v, t)
	shots_left[t] -= 1
	shots_taken += 1
	roll_time = 0.0
	miss_marks.clear()
	_clear_preview()
	message = ""
	state = State.ROLLING


func _physics_process(_delta: float) -> void:
	if state != State.ROLLING:
		return
	var steps := 60 if autoplay and not realtime else 2  # 2 x 1/120 s = real time at 60 fps
	for k in steps:
		sim.step()
		roll_time += BoardSim.DT
		for c in sim.captures:
			pops.append({"pos": c, "time": Time.get_ticks_msec()})  # スポッ effect
		sim.captures.clear()
		if sim.is_at_rest() or roll_time > MAX_ROLL_TIME:
			if roll_time > MAX_ROLL_TIME:
				for i in sim.pos.size():
					if sim._moving(i):
						_log("  still moving at cutoff: ball %d pos=%s vel=%s z=%.2f vz=%.2f cell=%s" % [i, sim.pos[i], sim.vel[i], sim.z[i], sim.vz[i], sim.cell_of(sim.pos[i])])
			sim.freeze()
			_resolve()
			return


func _resolve() -> void:
	state = State.WAIT  # stop the physics loop from resolving this shot again
	var occ := sim.occupancy()
	var misses: Array = occ.misses.duplicate()
	misses.sort()
	misses.reverse()  # remove from the back so earlier indices stay valid
	var notes := []
	miss_marks.clear()
	for i in misses:
		var loser: int = sim.team[i]
		var reason: int = occ.reasons[i]
		gift_queue.append(1 - loser)
		notes.append("%sのボールが%s → %sにボーナス配置！" % [TEAM_NAME[loser], MISS_TEXT[reason], TEAM_NAME[1 - loser]])
		# leave a marker where it missed; a ball that fell is marked where it left the table
		var at := sim.pos[i]
		if reason == BoardSim.MISS_OUT:
			at = Vector2(clampf(at.x, TABLE.position.x + 12, TABLE.end.x - 12), clampf(at.y, TABLE.position.y + 12, TABLE.end.y - 12))
		miss_marks.append({"pos": at, "team": loser, "reason": reason, "time": Time.get_ticks_msec()})
		sim.remove_ball(i)
	for i in sim.pos.size():
		sim.pos[i] = sim.cell_center(sim.cell_of(sim.pos[i]))
	_update_scores()
	message = "\n".join(notes)
	_log("shot by %s (%.1fs) -> %s | score %d - %d" % [TEAM_NAME[current_team], roll_time, message if message else "in", scores[0], scores[1]])
	_process_gifts()


func _process_gifts() -> void:
	var id := game_id
	while not gift_queue.is_empty():
		var t: int = gift_queue.pop_front()
		if _empty_cells().is_empty():
			continue
		if t == PLAYER and not autoplay:
			state = State.GIFT
			message += "\n光っている空きマスをクリックしてボールを置こう"
			return  # _input resumes this after the click
		state = State.WAIT
		message += "\n%sがボーナスのボールを置くよ..." % TEAM_NAME[t]
		await _wait(0.8)
		if id != game_id:
			return
		_place_gift(_best_gift_cell(t), t)
	state = State.WAIT
	await _wait(0.8)  # let the player see where everything ended up
	if id != game_id:
		return
	next_turn()


func _place_gift(c: Vector2i, t: int) -> void:
	sim.add_ball(sim.cell_center(c), Vector2.ZERO, t)
	_update_scores()
	_log("gift to %s at %s | score %d - %d" % [TEAM_NAME[t], c, scores[0], scores[1]])


func _game_over() -> void:
	state = State.OVER
	var result := "引き分け"
	if scores[PLAYER] > scores[CPU]:
		result = "あなたの勝ち！"
	elif scores[CPU] > scores[PLAYER]:
		result = "CPU の勝ち…"
	message = "%s  %d - %d\nR キーでもう一度" % [result, scores[PLAYER], scores[CPU]]
	_log("GAME OVER " + message.replace("\n", " "))
	_log("shots_left=%s shots_taken=%d" % [shots_left, shots_taken])
	if shots_left != [0, 0]:
		push_error("game ended with balls left: %s" % [shots_left])
	if autoplay:
		get_tree().quit()


func _update_scores() -> void:
	var grid: Array = sim.occupancy().grid
	for t in 2:
		var r := BoardSim.score_team(grid, values, COLS, ROWS, t)
		scores[t] = r.total
		lines[t] = r.lines


func _empty_cells() -> Array[Vector2i]:
	var grid: Array = sim.occupancy().grid
	var out: Array[Vector2i] = []
	for k in grid.size():
		if grid[k] == -1:
			out.append(Vector2i(k % COLS, k / COLS))
	return out


# --- CPU ---------------------------------------------------------------------

func _cpu_turn(t: int) -> void:
	state = State.CPU_THINK
	message = "%sの番：考え中..." % TEAM_NAME[t]
	var id := game_id
	await _wait(0.3)
	if id != game_id:
		return
	var started := Time.get_ticks_msec()
	var v: Vector2 = await _cpu_choose_shot(t)
	if id != game_id:
		return
	var elapsed := (Time.get_ticks_msec() - started) / 1000.0
	_log("%s thought for %d ms" % [TEAM_NAME[t], elapsed * 1000.0])
	if elapsed < CPU_MIN_THINK_SEC:
		await _wait(CPU_MIN_THINK_SEC - elapsed)
		if id != game_id:
			return
	_launch(v, t)


## Try a fan of angles and powers on copies of the board and keep the best result.
func _cpu_choose_shot(t: int) -> Vector2:
	var best_v := Vector2.UP * MAX_SPEED * 0.6
	var best := -INF
	var frame_start := Time.get_ticks_usec()
	for a in range(-13, 14):  # -78..78 degrees in 6-degree steps
		for p in 6:
			var v := Vector2.UP.rotated(deg_to_rad(a * 6.0)) * lerpf(0.25, 1.0, p / 5.0) * MAX_SPEED
			var s := sim.copy()
			s.add_shot(LAUNCH, v, t)
			s.simulate_until_rest(CPU_SIM_TIME)
			var val := _evaluate(s, t) + randf() * 0.01
			if val > best:
				best = val
				best_v = v
			# Spend at most CPU_FRAME_BUDGET_USEC per frame thinking, so the game never stutters.
			if Time.get_ticks_usec() - frame_start > CPU_FRAME_BUDGET_USEC:
				await get_tree().process_frame
				frame_start = Time.get_ticks_usec()
	var err := deg_to_rad(randf_range(-CPU_AIM_ERROR_DEG, CPU_AIM_ERROR_DEG))
	return best_v.rotated(err) * randf_range(0.97, 1.03)


func _evaluate(s: BoardSim, t: int) -> float:
	var occ := s.occupancy()
	var val := 0.0
	for i in occ.misses:
		val += -MISS_GIFT_VALUE if s.team[i] == t else MISS_GIFT_VALUE
	return val + _board_value(occ.grid, t)


## Score lead plus a little credit for owning valuable cells (future lines).
func _board_value(grid: Array, t: int) -> float:
	var val := float(BoardSim.score_team(grid, values, COLS, ROWS, t).total)
	val -= BoardSim.score_team(grid, values, COLS, ROWS, 1 - t).total
	for k in grid.size():
		if grid[k] == t:
			val += values[k] * 0.3
		elif grid[k] == 1 - t:
			val -= values[k] * 0.3
	return val


func _best_gift_cell(t: int) -> Vector2i:
	var grid: Array = sim.occupancy().grid
	var best := -INF
	var best_c := Vector2i.ZERO
	for c in _empty_cells():
		var g := grid.duplicate()
		g[c.y * COLS + c.x] = t
		var val := _board_value(g, t) + randf() * 0.01
		if val > best:
			best = val
			best_c = c
	return best_c


func _cpu_place(t: int) -> void:
	var type: String = GIMMICK_TYPES.pick_random()
	for attempt in 200:
		var p := Vector2(randf_range(PLACE_AREA.position.x, PLACE_AREA.end.x), randf_range(PLACE_AREA.position.y, PLACE_AREA.end.y))
		if _can_place(p):
			_add_gimmick(type, p, randi_range(0, 7) * PI / 4.0, t)
			return


func _can_place(p: Vector2) -> bool:
	if not PLACE_AREA.grow(-20).has_point(p):
		return false
	for g in sim.gimmicks:
		if p.distance_to(g.pos) < GIMMICK_SPACING:
			return false
	return true


func _add_gimmick(type: String, p: Vector2, rot: float, t: int) -> void:
	sim.gimmicks.append({"type": type, "pos": p, "rot": rot, "team": t})
	_log("%s placed %s" % [TEAM_NAME[t], type])


# --- input -------------------------------------------------------------------
# The screen shows the table in perspective, so clicks are turned back into
# table coordinates (mouse_w) before the game logic sees them.

func _input(event: InputEvent) -> void:
	mouse = get_global_mouse_position()
	mouse_w = _unproject(mouse)
	if event is InputEventKey and event.pressed and event.keycode == KEY_R:
		new_game()
		return
	if event is InputEventKey and event.pressed and event.keycode == KEY_F1:
		show_path = not show_path
		if dragging:
			_update_preview()
		return
	if event is InputEventMouseMotion and dragging:
		_update_preview()
		return
	if not event is InputEventMouseButton:
		return
	var mb := event as InputEventMouseButton
	match state:
		State.PLACE:
			if not mb.pressed:
				return
			if mb.button_index == MOUSE_BUTTON_RIGHT or mb.button_index == MOUSE_BUTTON_WHEEL_UP:
				ghost_rot += PI / 4.0
			elif mb.button_index == MOUSE_BUTTON_WHEEL_DOWN:
				ghost_rot -= PI / 4.0
			elif mb.button_index == MOUSE_BUTTON_LEFT:
				for i in choices.size():
					if _card_rect(i).has_point(mouse):
						selected = i
						return
				if _can_place(mouse_w):
					_add_gimmick(choices[selected], mouse_w, ghost_rot, PLAYER)
					_cpu_place(CPU)
					message = "CPU もギミックを置いた！"
					state = State.WAIT
					next_turn()
		State.AIM:
			if mb.button_index == MOUSE_BUTTON_LEFT and mb.pressed:
				dragging = true
				drag_start_w = mouse_w
				_update_preview()
			elif mb.button_index == MOUSE_BUTTON_LEFT and dragging:
				dragging = false
				var pull := drag_start_w - mouse_w
				if pull.length() >= MIN_DRAG:
					_launch(_shot_velocity(pull), PLAYER)
				_clear_preview()
			elif mb.button_index == MOUSE_BUTTON_RIGHT and mb.pressed:
				dragging = false  # cancel the shot
				_clear_preview()
		State.GIFT:
			if mb.button_index == MOUSE_BUTTON_LEFT and mb.pressed:
				var c := sim.cell_of(mouse_w)
				if c in _empty_cells():
					state = State.WAIT
					_place_gift(c, PLAYER)
					_process_gifts()


func _shot_velocity(pull: Vector2) -> Vector2:
	return pull.limit_length(MAX_DRAG) / MAX_DRAG * MAX_SPEED


func _update_preview() -> void:
	var pull := drag_start_w - mouse_w
	if pull.length() < MIN_DRAG:
		_clear_preview()
		return
	var v := _shot_velocity(pull)
	var r := sim.trace(LAUNCH, v, 99 if show_path else PREVIEW_LANDINGS)
	preview = r.points
	landings = r.landings


func _clear_preview() -> void:
	preview = PackedVector3Array()
	landings = PackedVector3Array()


# --- camera ------------------------------------------------------------------
# A simple pinhole camera behind the near edge of the table, looking down at PITCH_DEG.
# The result is scaled to fit VIEW_RECT. World: x right, y toward the player, z up.

var cam_pos: Vector3
var cam_r: Vector3
var cam_u: Vector3
var cam_f: Vector3
var view_scale := 1.0
var view_offset := Vector2.ZERO


func _setup_camera() -> void:
	var pitch := deg_to_rad(PITCH_DEG)
	var c := TABLE.get_center()
	cam_f = Vector3(0, -cos(pitch), -sin(pitch))
	cam_u = Vector3(0, -sin(pitch), cos(pitch))
	cam_r = Vector3(1, 0, 0)
	cam_pos = Vector3(c.x, c.y, 0) - cam_f * CAM_DIST
	view_scale = 1.0
	view_offset = Vector2.ZERO
	var box := Rect2(_proj(TABLE.position), Vector2.ZERO)
	for corner in [TABLE.position, Vector2(TABLE.end.x, TABLE.position.y), TABLE.end, Vector2(TABLE.position.x, TABLE.end.y)]:
		box = box.expand(_proj(corner))
	view_scale = minf(VIEW_RECT.size.x / box.size.x, VIEW_RECT.size.y / box.size.y)
	view_offset = VIEW_RECT.get_center() - box.get_center() * view_scale


## Table point (and height above it) -> screen.
func _proj(p: Vector2, h := 0.0) -> Vector2:
	var rel := Vector3(p.x, p.y, h) - cam_pos
	var depth := rel.dot(cam_f)
	return view_offset + Vector2(rel.dot(cam_r), -rel.dot(cam_u)) / depth * view_scale


## Screen -> the table point under it.
func _unproject(s: Vector2) -> Vector2:
	var raw := (s - view_offset) / view_scale
	var dir := cam_f + cam_r * raw.x - cam_u * raw.y
	dir.z = minf(dir.z, -0.0001)  # above the horizon: clamp so we still hit the table plane
	var hit := cam_pos + dir * (-cam_pos.z / dir.z)
	return Vector2(hit.x, hit.y)


## Screen pixels per table unit around point p (things shrink with distance).
func _px(p: Vector2) -> float:
	return _proj(p).distance_to(_proj(p + Vector2(1, 0)))


func _proj_poly(pts: PackedVector2Array, h := 0.0) -> PackedVector2Array:
	var out := PackedVector2Array()
	for p in pts:
		out.append(_proj(p, h))
	return out


func _circle_pts(c: Vector2, r: float, n := 20) -> PackedVector2Array:
	var pts := PackedVector2Array()
	for i in n:
		pts.append(c + Vector2.RIGHT.rotated(TAU * i / n) * r)
	return pts


func _rot_rect(center: Vector2, size: Vector2, rot: float) -> PackedVector2Array:
	var pts := PackedVector2Array()
	for c in [Vector2(-1, -1), Vector2(1, -1), Vector2(1, 1), Vector2(-1, 1)]:
		pts.append(center + (c * size * 0.5).rotated(rot))
	return pts


# --- drawing -----------------------------------------------------------------

func _process(_delta: float) -> void:
	queue_redraw()


func _draw() -> void:
	draw_rect(Rect2(Vector2.ZERO, SCREEN), Color("1d1f27"))
	# balls that went over the edge fall below the table, so draw them before it
	for i in sim.pos.size():
		if sim.is_out(sim.pos[i]):
			var fade := clampf(1.0 + sim.z[i] / BoardSim.FALL_DEPTH, 0.0, 1.0)
			_draw_ball(sim.pos[i], sim.z[i], sim.team[i], fade)
	_draw_table()
	_draw_grid()
	_draw_lines()
	# flat gimmicks lie on the table, under everything else
	for g in sim.gimmicks:
		if g.type == "trampoline":
			_draw_gimmick(g, 1.0)
	if state == State.PLACE and PLACE_AREA.has_point(mouse_w):
		var ghost := {"type": choices[selected], "pos": mouse_w, "rot": ghost_rot, "team": PLAYER}
		_draw_gimmick(ghost, 0.8 if _can_place(mouse_w) else 0.25)
	if state == State.GIFT:
		var pulse := 0.25 + 0.15 * sin(Time.get_ticks_msec() / 150.0)
		for c in _empty_cells():
			var r := Rect2(GRID_ORIGIN + Vector2(c) * CELL, Vector2(CELL, CELL)).grow(-4)
			draw_colored_polygon(_proj_poly(_rot_rect(r.get_center(), r.size, 0.0)), Color(1, 1, 0.6, pulse))
	if state == State.AIM and dragging:
		_draw_aim_ground()

	# shadows, then tall things from far to near so nearer ones cover farther ones
	var items := []
	for i in sim.pos.size():
		if sim.is_out(sim.pos[i]):
			continue
		_draw_shadow(sim.pos[i], sim.z[i])
		items.append({"y": sim.pos[i].y, "ball": i})
	for g in sim.gimmicks:
		if g.type != "trampoline":
			items.append({"y": g.pos.y, "gimmick": g})
	var waiting_ball := -1
	if state == State.AIM:
		waiting_ball = PLAYER
	elif state == State.CPU_THINK and gift_queue.is_empty():
		waiting_ball = current_team
	if waiting_ball >= 0:
		_draw_shadow(LAUNCH, BoardSim.LAUNCH_H)
		items.append({"y": LAUNCH.y, "launch": waiting_ball})
	items.sort_custom(func(a, b): return a.y < b.y)
	for it in items:
		if it.has("ball"):
			var i: int = it.ball
			var h: float = sim.z[i]
			if not sim._moving(i) and sim.cell_of(sim.pos[i]).x >= 0:
				h = -CUP_SINK  # sitting in a cup
			_draw_ball(sim.pos[i], h, sim.team[i], 1.0)
		elif it.has("gimmick"):
			_draw_gimmick(it.gimmick, 1.0)
		else:
			_draw_ball(LAUNCH, BoardSim.LAUNCH_H, it.launch, 1.0 if state == State.AIM else 0.6)

	if state == State.AIM and dragging:
		_draw_aim_air()
	_draw_pops()
	_draw_miss_marks()
	_draw_panels()
	if show_path:
		_text("DEBUG: 軌道表示 ON（F1 で切り替え）", Vector2(VIEW_RECT.position.x, 20), 15, Color("ffe066"))
	if state == State.OVER:
		var box := Rect2(VIEW_RECT.position.x - 10, 290, VIEW_RECT.size.x + 20, 130)
		draw_rect(box, Color(0, 0, 0, 0.8))
		draw_multiline_string(font, box.position + Vector2(0, 52), message, HORIZONTAL_ALIGNMENT_CENTER, box.size.x, 34, -1, Color.WHITE)


func _draw_table() -> void:
	# A thick slab floating over nothing: its open edges are where balls fall off.
	var top := _rot_rect(TABLE.get_center(), TABLE.size, 0.0)
	var body := _proj_poly(top)
	body.append_array(_proj_poly(top, -TABLE_THICKNESS))
	draw_colored_polygon(Geometry2D.convex_hull(body), Color("173f2d"))
	draw_colored_polygon(_proj_poly(top), Color("24563f"))
	_outline(_proj_poly(top), Color("8fd3b0"))
	# the only rail: along the near edge, behind the launch spot
	var rail := _rot_rect(Vector2(TABLE.get_center().x, TABLE.end.y - 4), Vector2(TABLE.size.x, 8), 0.0)
	var rail_body := _proj_poly(rail)
	rail_body.append_array(_proj_poly(rail, 14.0))
	draw_colored_polygon(Geometry2D.convex_hull(rail_body), Color("5b3a22"))
	draw_colored_polygon(_proj_poly(rail, 14.0), Color("8a5a35"))
	draw_colored_polygon(_proj_poly(_rot_rect(FIELD.get_center(), FIELD.size, 0.0)), Color(1, 1, 1, 0.05))
	draw_colored_polygon(_proj_poly(_circle_pts(LAUNCH, BoardSim.BALL_R + 7)), Color(1, 1, 1, 0.12))


## A ring that widens and fades where a ball dropped into a cup.
func _draw_pops() -> void:
	var now := Time.get_ticks_msec()
	for p in pops:
		var age: float = (now - p.time) / float(POP_MSEC)
		if age >= 1.0:
			continue
		var ring := _proj_poly(_circle_pts(p.pos, BoardSim.CUP_R * (0.8 + age * 0.9), 24))
		ring.append(ring[0])
		draw_polyline(ring, Color(1, 1, 0.8, 1.0 - age), 3.0)
		_text("スポッ", _proj(p.pos, 40.0 + age * 30.0) + Vector2(-22, 0), 18, Color(1, 1, 0.8, 1.0 - age))


## A red X and the reason where each ball of the last shot missed; fades out.
func _draw_miss_marks() -> void:
	var now := Time.get_ticks_msec()
	for m in miss_marks:
		var age: float = (now - m.time) / float(MISS_MARK_MSEC)
		if age >= 1.0:
			continue
		var a := 1.0 - age * age
		var p: Vector2 = m.pos
		if m.reason != BoardSim.MISS_OUT:
			_draw_ball(p, 0.0, m.team, 0.45 * a)  # the ball itself is already removed
		var c := _proj(p, BoardSim.BALL_R)
		var s := 12.0 * _px(p)
		var red := Color(1, 0.25, 0.2, a)
		draw_line(c + Vector2(-s, -s), c + Vector2(s, s), red, 4.0)
		draw_line(c + Vector2(-s, s), c + Vector2(s, -s), red, 4.0)
		var label: String = MISS_TEXT[m.reason] + "！"
		var rise := age * 20.0
		draw_string_outline(font, c + Vector2(-30, -s - 8 - rise), label, HORIZONTAL_ALIGNMENT_LEFT, -1, 22, 6, Color(0, 0, 0, a))
		_text(label, c + Vector2(-30, -s - 8 - rise), 22, Color(1, 0.9, 0.4, a))


func _draw_grid() -> void:
	for y in ROWS:
		for x in COLS:
			var r := Rect2(GRID_ORIGIN + Vector2(x, y) * CELL, Vector2(CELL, CELL)).grow(-3)
			var v: int = values[y * COLS + x]
			draw_colored_polygon(_proj_poly(_rot_rect(r.get_center(), r.size, 0.0)), Color("357a59").lerp(Color("e8c15a"), (v - 1) * 0.3))
			var px := _px(r.position)
			_text(str(v), _proj(r.position + Vector2(6, 20)), int(18 * px), Color(0, 0, 0, 0.55))
			# the cup a bouncing ball can drop into
			var cup := _proj_poly(_circle_pts(r.get_center(), BoardSim.CUP_R, 24))
			draw_colored_polygon(cup, Color(0, 0, 0, 0.28))
			cup.append(cup[0])
			draw_polyline(cup, Color(1, 1, 1, 0.18), 1.5)


func _draw_lines() -> void:
	for t in 2:
		for line in lines[t]:
			var a := sim.cell_center(line.cells[0])
			var b := sim.cell_center(line.cells[-1])
			var px := _px((a + b) / 2.0)
			var c: Color = TEAM_COLOR[t]
			draw_line(_proj(a), _proj(b), Color(c, 0.45), (22.0 if line.bingo else 12.0) * px)
			if line.bingo:
				_text("BINGO x%d" % BoardSim.BINGO_MULT, _proj((a + b) / 2.0) + Vector2(-44, -18), 20, Color.WHITE)


func _draw_shadow(p: Vector2, h: float) -> void:
	# the higher the ball, the smaller and fainter its shadow, but it never vanishes:
	# the shadow is how you tell where a high ball will come down
	var k := clampf(1.0 - h / 400.0, 0.6, 1.0)
	draw_colored_polygon(_proj_poly(_circle_pts(p, BoardSim.BALL_R * k, 16)), Color(0, 0, 0, 0.45 * k))
	if h > 20.0:
		# a faint line from the ball down to its shadow
		draw_line(_proj(p), _proj(p, h + BoardSim.BALL_R), Color(1, 1, 1, 0.18), 1.5)


func _draw_ball(p: Vector2, h: float, t: int, alpha: float) -> void:
	var r := BoardSim.BALL_R * _px(p)
	var c := _proj(p, h + BoardSim.BALL_R)
	draw_circle(c, r, Color(TEAM_COLOR[t], alpha))
	draw_circle(c + Vector2(r, r) * 0.3, r * 0.65, Color(TEAM_COLOR[t].darkened(0.25), 0.5 * alpha))
	draw_circle(c, r * 0.8, Color(TEAM_COLOR[t], alpha))
	draw_circle(c + Vector2(-r, -r) * 0.3, r * 0.28, Color(1, 1, 1, 0.55 * alpha))


func _draw_aim_ground() -> void:
	var pull := (drag_start_w - mouse_w).limit_length(MAX_DRAG)
	if pull.length() < MIN_DRAG:
		return
	var power := pull.length() / MAX_DRAG
	var col := Color("ffe066").lerp(Color("ff4d4d"), power)
	# rubber band behind the ball
	draw_line(_proj(LAUNCH), _proj(LAUNCH - pull), Color(1, 1, 1, 0.35), 3.0)
	# where the path runs over the table, and rings where the ball lands
	for i in range(1, preview.size() - 1):
		var q := preview[i]
		draw_circle(_proj(Vector2(q.x, q.y)), 1.5, Color(0, 0, 0, 0.35))
	for q in landings:
		var ring := _proj_poly(_circle_pts(Vector2(q.x, q.y), 11.0, 18))
		ring.append(ring[0])
		draw_polyline(ring, Color("ffe066"), 2.0)
	# arrow along the table, longer = stronger
	var dir := pull.normalized()
	var tip := LAUNCH + dir * (30.0 + power * 70.0)
	draw_line(_proj(LAUNCH), _proj(tip), col, 5.0)
	_arrow_head_on_table(tip, dir, col, 16.0)


func _draw_aim_air() -> void:
	var pull := (drag_start_w - mouse_w).limit_length(MAX_DRAG)
	if pull.length() < MIN_DRAG:
		return
	var power := pull.length() / MAX_DRAG
	# the flight path itself, at the ball's height
	for i in range(1, preview.size() - 1):
		var q := preview[i]
		draw_circle(_proj(Vector2(q.x, q.y), q.z + BoardSim.BALL_R), 2.5, Color(1, 1, 1, 0.8))
	if preview.size() >= 3:
		var end := preview[preview.size() - 1]
		var prev := preview[preview.size() - 3]
		var d := Vector2(end.x - prev.x, end.y - prev.y)
		if d.length() > 1.0:
			_arrow_head_on_table(Vector2(end.x, end.y), d.normalized(), Color(1, 1, 1, 0.85), 12.0)
	var col := Color("ffe066").lerp(Color("ff4d4d"), power)
	_text("%d%%" % roundi(power * 100.0), _proj(LAUNCH) + Vector2(24, 8), 18, col)


func _arrow_head_on_table(tip: Vector2, dir: Vector2, col: Color, size: float) -> void:
	var side := dir.orthogonal() * size * 0.6
	var back := tip - dir * size
	draw_colored_polygon(_proj_poly(PackedVector2Array([tip + dir * 4.0, back + side, back - side])), col)


func _draw_gimmick(g: Dictionary, alpha: float) -> void:
	var p: Vector2 = g.pos
	var rot: float = g.rot
	var tint := Color(TEAM_COLOR[g.team], 0.9 * alpha)
	match g.type:
		"bumper":
			var base := _circle_pts(p, BoardSim.BUMPER_R)
			var side := _proj_poly(base)
			side.append_array(_proj_poly(base, BoardSim.BUMPER_H))
			draw_colored_polygon(Geometry2D.convex_hull(side), Color(Color("b5651d"), alpha))
			draw_colored_polygon(_proj_poly(base, BoardSim.BUMPER_H), Color(Color("ff9f1c"), alpha))
			draw_colored_polygon(_proj_poly(_circle_pts(p, BoardSim.BUMPER_R * 0.55), BoardSim.BUMPER_H), Color(Color("ffd166"), alpha))
			var ring := _proj_poly(base, BoardSim.BUMPER_H)
			ring.append(ring[0])
			draw_polyline(ring, tint, 2.0)
		"wall":
			var slab := _rot_rect(p, Vector2(BoardSim.WALL_LEN, BoardSim.WALL_HALF_T * 2.0), rot)
			var body := _proj_poly(slab)
			body.append_array(_proj_poly(slab, BoardSim.WALL_H))
			draw_colored_polygon(Geometry2D.convex_hull(body), Color(Color("9a9a9a"), alpha))
			draw_colored_polygon(_proj_poly(slab, BoardSim.WALL_H), Color(Color("e8e8e8"), alpha))
			var axis := Vector2.RIGHT.rotated(rot) * BoardSim.WALL_LEN * 0.45
			draw_line(_proj(p - axis, BoardSim.WALL_H), _proj(p + axis, BoardSim.WALL_H), tint, 2.0)
		"spinner":
			# a turning two-bladed bar on a post; its angle follows the sim clock
			var axis := Vector2.RIGHT.rotated(sim.spinner_angle(g, sim.time)) * BoardSim.SPIN_LEN * 0.5
			var blade := _rot_rect(p, Vector2(BoardSim.SPIN_LEN, BoardSim.SPIN_HALF_T * 2.0), axis.angle())
			var post := _circle_pts(p, 7.0, 12)
			var post_body := _proj_poly(post)
			post_body.append_array(_proj_poly(post, BoardSim.SPIN_H))
			draw_colored_polygon(Geometry2D.convex_hull(post_body), Color(Color("6b6b80"), alpha))
			var body := _proj_poly(blade, BoardSim.SPIN_H * 0.4)
			body.append_array(_proj_poly(blade, BoardSim.SPIN_H))
			draw_colored_polygon(Geometry2D.convex_hull(body), Color(Color("7b5cd6"), alpha))
			draw_colored_polygon(_proj_poly(blade, BoardSim.SPIN_H), Color(Color("b39dff"), alpha))
			draw_line(_proj(p - axis * 0.9, BoardSim.SPIN_H), _proj(p + axis * 0.9, BoardSim.SPIN_H), tint, 2.0)
			draw_colored_polygon(_proj_poly(_circle_pts(p, 8.0, 12), BoardSim.SPIN_H + 2.0), Color(Color("e0e0ff"), alpha))
		"trampoline":
			var rim := _circle_pts(p, BoardSim.TRAMP_R, 24)
			var frame := _proj_poly(rim)
			frame.append_array(_proj_poly(rim, 6.0))
			draw_colored_polygon(Geometry2D.convex_hull(frame), Color(Color("3a3a48"), alpha))
			draw_colored_polygon(_proj_poly(rim, 6.0), Color(Color("ff5fa2"), alpha))
			draw_colored_polygon(_proj_poly(_circle_pts(p, BoardSim.TRAMP_R * 0.7, 24), 6.0), Color(Color("ffd1e6"), alpha))
			var ring := _proj_poly(rim, 6.0)
			ring.append(ring[0])
			draw_polyline(ring, tint, 2.0)


## Flat 2D icon for the gimmick cards in the side panel.
func _draw_gimmick_icon(type: String, c: Vector2) -> void:
	match type:
		"bumper":
			draw_circle(c, 22, Color("ff9f1c"))
			draw_circle(c, 12, Color("ffd166"))
		"wall":
			var axis := Vector2(1, -1).normalized() * 30.0
			draw_line(c - axis, c + axis, Color("e8e8e8"), 8.0)
		"spinner":
			var axis := Vector2(1, -0.35).normalized() * 30.0
			draw_line(c - axis, c + axis, Color("b39dff"), 9.0)
			draw_circle(c, 7, Color("e0e0ff"))
			draw_arc(c, 34, -0.6, 0.6, 10, Color(1, 1, 1, 0.6), 2.0)
			draw_arc(c, 34, PI - 0.6, PI + 0.6, 10, Color(1, 1, 1, 0.6), 2.0)
		"trampoline":
			draw_circle(c, 24, Color("ff5fa2"))
			draw_circle(c, 16, Color("ffd1e6"))
			draw_line(c + Vector2(0, -6), c + Vector2(0, -30), Color.WHITE, 2.0)
			draw_colored_polygon(PackedVector2Array([c + Vector2(0, -36), c + Vector2(-6, -26), c + Vector2(6, -26)]), Color.WHITE)


func _outline(pts: PackedVector2Array, col: Color) -> void:
	var closed := pts.duplicate()
	closed.append(pts[0])
	draw_polyline(closed, col, 2.0)


func _draw_panels() -> void:
	# left: title, player, gimmick cards, message
	_text("bounce", Vector2(30, 56), 36, Color.WHITE)
	_text("ラウンド %d / %d" % [mini(round_i + 1, ROUNDS), ROUNDS], Vector2(32, 92), 20, Color(1, 1, 1, 0.7))
	_draw_team_box(PLAYER, Rect2(24, 110, 370, 130))
	_draw_team_box(CPU, Rect2(886, 110, 370, 130))

	if state == State.PLACE:
		_text("ギミックを選ぶ", Vector2(30, 272), 20, Color.WHITE)
		for i in choices.size():
			var r := _card_rect(i)
			var on := i == selected
			draw_rect(r, Color(1, 1, 1, 0.16 if on else 0.06))
			if on:
				draw_rect(r, Color("ffe066"), false, 2.0)
			_draw_gimmick_icon(choices[i], r.position + Vector2(46, r.size.y / 2.0))
			_text(GIMMICK_NAME[choices[i]], r.position + Vector2(90, 30), 20, Color.WHITE)
			_text(GIMMICK_DESC[choices[i]], r.position + Vector2(90, 56), 15, Color(1, 1, 1, 0.7))

	draw_multiline_string(font, Vector2(30, 580), message, HORIZONTAL_ALIGNMENT_LEFT, 370, 18, -1, Color.WHITE)

	# right: rules
	var rules := "ルール\n" \
		+ "・引っ張って離すとボールを台に叩きつけて投げる。ポンポン跳ねて、マスの真ん中のカップに着地するとスポッと入る\n" \
		+ "・台の奥と左右の縁から落ちたら場外。マスに届かないと「とどかず」、もうボールがあるマスに入ると「かぶり」\n" \
		+ "・自分のボールが縦か横に 2 つ以上並ぶと、そのマスの数字の合計が得点\n" \
		+ "・1 列ぜんぶ揃うと BINGO！ 得点 x%d\n" % BoardSim.BINGO_MULT \
		+ "・はずれたボールは消えて、相手が好きな空きマスにボールを置ける\n" \
		+ "・相手のボールを弾き出すのもアリ。高く跳ねたボールはギミックやボールを飛び越える\n" \
		+ "・毎ラウンド、お互いギミックを 1 つずつ置く\n" \
		+ "・R キーでやり直し / F1 で軌道表示（デバッグ）"
	draw_multiline_string(font, Vector2(892, 280), rules, HORIZONTAL_ALIGNMENT_LEFT, 360, 16, -1, Color(1, 1, 1, 0.75))


func _draw_team_box(t: int, r: Rect2) -> void:
	var active := (state == State.AIM or state == State.CPU_THINK or state == State.ROLLING) and current_team == t
	draw_rect(r, Color(TEAM_COLOR[t], 0.18 if active else 0.08))
	draw_rect(r, Color(TEAM_COLOR[t], 0.9 if active else 0.4), false, 2.0)
	draw_circle(r.position + Vector2(24, 28), 9, TEAM_COLOR[t])
	_text(TEAM_NAME[t], r.position + Vector2(42, 36), 22, Color.WHITE)
	_text(str(scores[t]), r.position + Vector2(20, 96), 52, Color.WHITE)
	_text("点", r.position + Vector2(20 + 32 * str(scores[t]).length(), 96), 20, Color(1, 1, 1, 0.7))
	_text("残りボール %d" % shots_left[t], r.position + Vector2(210, 96), 18, Color(1, 1, 1, 0.8))


func _card_rect(i: int) -> Rect2:
	return Rect2(24, 290 + i * 88, 370, 78)


func _text(s: String, p: Vector2, size: int, col: Color) -> void:
	draw_string(font, p, s, HORIZONTAL_ALIGNMENT_LEFT, -1, maxi(size, 8), col)


# --- helpers -----------------------------------------------------------------

func _wait(sec: float) -> void:
	if autoplay and not realtime:
		await get_tree().process_frame
	else:
		await get_tree().create_timer(sec).timeout


func _log(s: String) -> void:
	if autoplay or OS.is_debug_build():
		print(s)
