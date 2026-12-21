extends Node2D
## bounce — first playable prototype.
##
## Pull back and release to launch a ball onto a 5x5 board.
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
const TABLE := Rect2(420, 20, 440, 680)
const GRID_ORIGIN := Vector2(440, 40)
const CELL := 80.0
const COLS := 5
const ROWS := 5
const FIELD := Rect2(430, 456, 420, 150)   # where gimmicks may be placed
const LAUNCH := Vector2(640, 652)

const MAX_DRAG := 150.0
const MIN_DRAG := 10.0
const MAX_SPEED := 950.0
const PREVIEW_BOUNCES := 2                 # how far the aim arrow shows the path
const MAX_ROLL_TIME := 8.0

const ROUNDS := 3
const SHOTS_PER_ROUND := 2
const GIMMICK_TYPES := ["bumper", "wall", "booster", "mud"]
const GIMMICK_NAME := {"bumper": "バンパー", "wall": "かべ", "booster": "ブースター", "mud": "ぬかるみ"}
const GIMMICK_DESC := {
	"bumper": "当たると勢いよく弾き返す",
	"wall": "ボールを反射する。回転できる",
	"booster": "矢印の向きに加速させる。回転できる",
	"mud": "上を通るボールを減速させる",
}
const CHOICES := 3
const GIMMICK_SPACING := 60.0

const MISS_GIFT_VALUE := 5.0     # how much the CPU fears handing over a free placement
const CPU_AIM_ERROR_DEG := 3.0   # CPU's shaky hand; 0 = perfect aim
const CPU_FRAME_BUDGET_USEC := 6000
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
var drag_start := Vector2.ZERO
var mouse := Vector2.ZERO
var preview := PackedVector2Array()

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
	preview.clear()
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
	sim.add_ball(LAUNCH, v, t)
	shots_left[t] -= 1
	shots_taken += 1
	roll_time = 0.0
	preview.clear()
	message = ""
	state = State.ROLLING


func _physics_process(_delta: float) -> void:
	if state != State.ROLLING:
		return
	var steps := 60 if autoplay and not realtime else 2  # 2 x 1/120 s = real time at 60 fps
	for k in steps:
		sim.step()
		roll_time += BoardSim.DT
		if sim.is_at_rest() or roll_time > MAX_ROLL_TIME:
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
	for i in misses:
		var loser: int = sim.team[i]
		gift_queue.append(1 - loser)
		notes.append("%sのボールがはずれた → %sにボーナス配置！" % [TEAM_NAME[loser], TEAM_NAME[1 - loser]])
		sim.remove_ball(i)
	for i in sim.pos.size():
		sim.pos[i] = sim.cell_center(sim.cell_of(sim.pos[i]))
	_update_scores()
	message = "\n".join(notes)
	_log("shot by %s -> %s | score %d - %d" % [TEAM_NAME[current_team], message if message else "in", scores[0], scores[1]])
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
	for a in range(-16, 17):
		for p in 5:
			var v := Vector2.UP.rotated(deg_to_rad(a * 5.0)) * lerpf(0.4, 1.0, p / 4.0) * MAX_SPEED
			var s := sim.copy()
			s.add_ball(LAUNCH, v, t)
			s.simulate_until_rest(MAX_ROLL_TIME)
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
		var p := Vector2(randf_range(FIELD.position.x, FIELD.end.x), randf_range(FIELD.position.y, FIELD.end.y))
		if _can_place(p):
			_add_gimmick(type, p, randi_range(0, 7) * PI / 4.0, t)
			return


func _can_place(p: Vector2) -> bool:
	if not FIELD.grow(-20).has_point(p):
		return false
	for g in sim.gimmicks:
		if p.distance_to(g.pos) < GIMMICK_SPACING:
			return false
	return true


func _add_gimmick(type: String, p: Vector2, rot: float, t: int) -> void:
	sim.gimmicks.append({"type": type, "pos": p, "rot": rot, "team": t})
	_log("%s placed %s" % [TEAM_NAME[t], type])


# --- input -------------------------------------------------------------------

func _input(event: InputEvent) -> void:
	mouse = get_global_mouse_position()
	if event is InputEventKey and event.pressed and event.keycode == KEY_R:
		new_game()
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
				if _can_place(mouse):
					_add_gimmick(choices[selected], mouse, ghost_rot, PLAYER)
					_cpu_place(CPU)
					message = "CPU もギミックを置いた！"
					state = State.WAIT
					next_turn()
		State.AIM:
			if mb.button_index == MOUSE_BUTTON_LEFT and mb.pressed:
				dragging = true
				drag_start = mouse
				_update_preview()
			elif mb.button_index == MOUSE_BUTTON_LEFT and dragging:
				dragging = false
				var pull := drag_start - mouse
				if pull.length() >= MIN_DRAG:
					_launch(_shot_velocity(pull), PLAYER)
				preview.clear()
			elif mb.button_index == MOUSE_BUTTON_RIGHT and mb.pressed:
				dragging = false  # cancel the shot
				preview.clear()
		State.GIFT:
			if mb.button_index == MOUSE_BUTTON_LEFT and mb.pressed:
				var c := sim.cell_of(mouse)
				if c in _empty_cells():
					state = State.WAIT
					_place_gift(c, PLAYER)
					_process_gifts()


func _shot_velocity(pull: Vector2) -> Vector2:
	return pull.limit_length(MAX_DRAG) / MAX_DRAG * MAX_SPEED


func _update_preview() -> void:
	var pull := drag_start - mouse
	if pull.length() < MIN_DRAG:
		preview.clear()
	else:
		preview = sim.trace(LAUNCH, _shot_velocity(pull), PREVIEW_BOUNCES)


# --- drawing -----------------------------------------------------------------

func _process(_delta: float) -> void:
	queue_redraw()


func _draw() -> void:
	draw_rect(Rect2(Vector2.ZERO, SCREEN), Color("1d1f27"))
	draw_rect(TABLE, Color("24563f"))
	draw_rect(FIELD, Color(1, 1, 1, 0.05))
	_draw_grid()
	draw_rect(TABLE, Color("8fd3b0"), false, 3.0)
	_draw_lines()
	for g in sim.gimmicks:
		_draw_gimmick(g, 1.0)
	draw_circle(LAUNCH, BoardSim.BALL_R + 7, Color(1, 1, 1, 0.12))
	for i in sim.pos.size():
		_draw_ball(sim.pos[i], sim.team[i], 1.0)

	match state:
		State.AIM:
			_draw_ball(LAUNCH, PLAYER, 1.0)
			if dragging:
				_draw_aim()
		State.CPU_THINK:
			if gift_queue.is_empty():
				_draw_ball(LAUNCH, current_team, 0.6)
		State.PLACE:
			if FIELD.has_point(mouse):
				var g := {"type": choices[selected], "pos": mouse, "rot": ghost_rot, "team": PLAYER}
				_draw_gimmick(g, 0.8 if _can_place(mouse) else 0.25)
		State.GIFT:
			var pulse := 0.25 + 0.15 * sin(Time.get_ticks_msec() / 150.0)
			for c in _empty_cells():
				draw_rect(Rect2(GRID_ORIGIN + Vector2(c) * CELL, Vector2(CELL, CELL)).grow(-4), Color(1, 1, 0.6, pulse))

	_draw_panels()
	if state == State.OVER:
		var box := Rect2(TABLE.position.x - 20, 290, TABLE.size.x + 40, 130)
		draw_rect(box, Color(0, 0, 0, 0.8))
		draw_multiline_string(font, box.position + Vector2(0, 52), message, HORIZONTAL_ALIGNMENT_CENTER, box.size.x, 34, -1, Color.WHITE)


func _draw_grid() -> void:
	for y in ROWS:
		for x in COLS:
			var r := Rect2(GRID_ORIGIN + Vector2(x, y) * CELL, Vector2(CELL, CELL)).grow(-3)
			var v: int = values[y * COLS + x]
			draw_rect(r, Color("357a59").lerp(Color("e8c15a"), (v - 1) * 0.3))
			_text(str(v), r.position + Vector2(6, 20), 18, Color(0, 0, 0, 0.55))


func _draw_lines() -> void:
	for t in 2:
		for line in lines[t]:
			var a := sim.cell_center(line.cells[0])
			var b := sim.cell_center(line.cells[-1])
			var c: Color = TEAM_COLOR[t]
			draw_line(a, b, Color(c, 0.45), 22.0 if line.bingo else 12.0)
			if line.bingo:
				_text("BINGO x%d" % BoardSim.BINGO_MULT, (a + b) / 2.0 + Vector2(-44, -18), 20, Color.WHITE)


func _draw_ball(p: Vector2, t: int, alpha: float) -> void:
	var r := BoardSim.BALL_R
	draw_circle(p + Vector2(2, 3), r, Color(0, 0, 0, 0.3 * alpha))
	draw_circle(p, r, Color(TEAM_COLOR[t], alpha))
	draw_circle(p + Vector2(-4, -4), r * 0.3, Color(1, 1, 1, 0.5 * alpha))


func _draw_aim() -> void:
	var pull := (drag_start - mouse).limit_length(MAX_DRAG)
	if pull.length() < MIN_DRAG:
		return
	var power := pull.length() / MAX_DRAG
	var col := Color("ffe066").lerp(Color("ff4d4d"), power)
	# rubber band behind the ball
	draw_line(LAUNCH, LAUNCH - pull, Color(1, 1, 1, 0.35), 3.0)
	# predicted path as dots
	for i in range(1, preview.size() - 1):
		draw_circle(preview[i], 2.5, Color(1, 1, 1, 0.75))
	# arrow out of the ball, longer = stronger
	var dir := pull.normalized()
	var tip := LAUNCH + dir * (30.0 + power * 70.0)
	draw_line(LAUNCH, tip, col, 5.0)
	_arrow_head(tip, dir, col, 16.0)
	# arrowhead where the preview ends, pointing where the ball is headed
	if preview.size() >= 3:
		var end := preview[preview.size() - 1]
		var prev := preview[preview.size() - 3]
		if end.distance_to(prev) > 1.0:
			_arrow_head(end, (end - prev).normalized(), Color(1, 1, 1, 0.85), 12.0)
	_text("%d%%" % roundi(power * 100.0), LAUNCH + Vector2(22, 6), 18, col)


func _arrow_head(tip: Vector2, dir: Vector2, col: Color, size: float) -> void:
	var side := dir.orthogonal() * size * 0.6
	var back := tip - dir * size
	draw_colored_polygon(PackedVector2Array([tip + dir * 4.0, back + side, back - side]), col)


func _draw_gimmick(g: Dictionary, alpha: float) -> void:
	var p: Vector2 = g.pos
	var rot: float = g.rot
	var tint := Color(TEAM_COLOR[g.team], 0.9 * alpha)
	match g.type:
		"bumper":
			draw_circle(p, BoardSim.BUMPER_R, Color(Color("ff9f1c"), alpha))
			draw_circle(p, BoardSim.BUMPER_R * 0.55, Color(Color("ffd166"), alpha))
			draw_arc(p, BoardSim.BUMPER_R, 0, TAU, 24, tint, 2.0)
		"wall":
			var axis := Vector2.RIGHT.rotated(rot) * BoardSim.WALL_LEN * 0.5
			draw_line(p - axis, p + axis, Color(Color("e0e0e0"), alpha), BoardSim.WALL_HALF_T * 2.0)
			draw_line(p - axis * 0.9, p + axis * 0.9, tint, 2.0)
		"booster":
			draw_colored_polygon(_rot_rect(p, BoardSim.BOOSTER_SIZE, rot), Color(Color("2ec4b6"), 0.7 * alpha))
			var dir := Vector2.UP.rotated(rot)
			for k in 2:
				var c := p + dir * (k * 18.0 - 6.0)
				_arrow_head(c, dir, Color(1, 1, 1, 0.8 * alpha), 12.0)
			_outline(_rot_rect(p, BoardSim.BOOSTER_SIZE, rot), tint)
		"mud":
			draw_colored_polygon(_rot_rect(p, BoardSim.MUD_SIZE, rot), Color(Color("7a5230"), 0.85 * alpha))
			_outline(_rot_rect(p, BoardSim.MUD_SIZE, rot), tint)


func _rot_rect(center: Vector2, size: Vector2, rot: float) -> PackedVector2Array:
	var pts := PackedVector2Array()
	for c in [Vector2(-1, -1), Vector2(1, -1), Vector2(1, 1), Vector2(-1, 1)]:
		pts.append(center + (c * size * 0.5).rotated(rot))
	return pts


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
			var icon_rot := PI / 4.0 if choices[i] == "wall" else 0.0  # diagonal so the wall fits the card
			var preview_g := {"type": choices[i], "pos": r.position + Vector2(46, r.size.y / 2.0), "rot": icon_rot, "team": PLAYER}
			_draw_gimmick(preview_g, 1.0)
			_text(GIMMICK_NAME[choices[i]], r.position + Vector2(90, 30), 20, Color.WHITE)
			_text(GIMMICK_DESC[choices[i]], r.position + Vector2(90, 56), 15, Color(1, 1, 1, 0.7))

	draw_multiline_string(font, Vector2(30, 580), message, HORIZONTAL_ALIGNMENT_LEFT, 370, 18, -1, Color.WHITE)

	# right: rules
	var rules := "ルール\n" \
		+ "・引っ張って離すとボールを発射\n" \
		+ "・自分のボールが縦か横に 2 つ以上並ぶと、そのマスの数字の合計が得点\n" \
		+ "・1 列ぜんぶ揃うと BINGO！ 得点 x%d\n" % BoardSim.BINGO_MULT \
		+ "・マスに入らなかったボールは消えて、相手が好きな空きマスにボールを置ける\n" \
		+ "・相手のボールを弾き出すのもアリ\n" \
		+ "・毎ラウンド、お互いギミックを 1 つずつ置く\n" \
		+ "・R キーでやり直し"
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
	draw_string(font, p, s, HORIZONTAL_ALIGNMENT_LEFT, -1, size, col)


# --- helpers -----------------------------------------------------------------

func _wait(sec: float) -> void:
	if autoplay and not realtime:
		await get_tree().process_frame
	else:
		await get_tree().create_timer(sec).timeout


func _log(s: String) -> void:
	if autoplay or OS.is_debug_build():
		print(s)
