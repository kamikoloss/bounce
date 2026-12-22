extends "res://main3d.gd"
## Practice range for comparing bounce feels: throw as often as you like, switch with 1-4.
## Not part of the game. Open sample_bounce.tscn and press F6.
##
## It reuses the table, grid and input math of main3d.gd and only swaps the numbers in FEELS.

## gravity: m/s^2 / slam: downward speed at release / speed: forward speed at 0% and 100%
## floor, grid: how much of the speed a bounce keeps / roll: extra rolling resistance (m/s^2)
const FEELS := [
	{"name": "いまのまま", "desc": "比べる用。ゲーム本体と同じ",
		"gravity": 9.8, "slam": 5.0, "speed": [2.0, 8.5], "floor": 0.82, "grid": 0.3, "roll": 0.0},
	{"name": "ピンポン玉", "desc": "すとんと落ちて、ポンポンポンと軽く",
		"gravity": 22.0, "slam": 0.0, "speed": [3.5, 9.0], "floor": 0.88, "grid": 0.45, "roll": 1.0},
	{"name": "小刻みポポポン", "desc": "もっと速く落ちて、低く細かく跳ねる",
		"gravity": 38.0, "slam": 0.0, "speed": [4.5, 12.0], "floor": 0.88, "grid": 0.45, "roll": 1.5},
	{"name": "ふんわり高め", "desc": "軽いまま、1回のポーンが大きい",
		"gravity": 16.0, "slam": 3.0, "speed": [2.8, 8.0], "floor": 0.86, "grid": 0.45, "roll": 1.0},
]
const AIR_DRAG := BALL_LINEAR_DAMP + 0.1  # Godot adds the project default (0.1) to the ball's own damping
const MAX_BALLS := 10            # the oldest ball goes away after this many
const SIDE_VIEW := Rect2(16, 470, PANEL_W - 32, 150)

var feel := 1
var last_time := -1.0            # how long the last throw took to stop
var throwing := false


func _ready() -> void:
	Engine.physics_ticks_per_second = PHYSICS_HZ
	Engine.max_physics_steps_per_frame = 16
	var sf := SystemFont.new()
	sf.font_names = PackedStringArray(["Yu Gothic UI", "Meiryo", "Hiragino Sans", "Noto Sans CJK JP", "sans-serif"])
	font = sf
	randomize()
	_build_world()
	for i in COLS * ROWS:
		values.append([1, 1, 1, 2, 2, 3].pick_random())
	_paint_grid()
	state = State.AIM
	_set_feel(feel)


func _set_feel(i: int) -> void:
	feel = i
	last_time = -1.0
	_clear_balls()
	# the ball itself has no bounce here (see _throw), so the surfaces hold the whole value
	for n in get_children():
		if n is StaticBody3D and n.physics_material_override != null:
			var pm: PhysicsMaterial = n.physics_material_override
			pm.bounce = FEELS[i].floor if n.has_meta("floor") else FEELS[i].grid


func _clear_balls() -> void:
	for b in balls:
		b.body.queue_free()
	balls.clear()
	pops.clear()
	throwing = false


func _throw(v: Vector3) -> void:
	if balls.size() >= MAX_BALLS:
		balls.pop_front().body.queue_free()
	var b := _spawn_ball(HAND, v, PLAYER, false)
	var body: RigidBody3D = b.body
	body.gravity_scale = FEELS[feel].gravity / 9.8
	body.physics_material_override.bounce = 0.0
	throwing = true
	roll_time = 0.0
	rest_time = 0.0


func _physics_process(delta: float) -> void:
	if not throwing:
		return
	roll_time += delta
	for b in balls:
		var body: RigidBody3D = b.body
		if not b.out and body.get_contact_count() > 0 and absf(body.linear_velocity.y) < 0.5:
			var v := body.linear_velocity
			var k := maxf(1.0 - FEELS[feel].roll * delta / maxf(Vector2(v.x, v.z).length(), 0.001), 0.0)
			body.linear_velocity = Vector3(v.x * k, v.y, v.z * k)
			body.angular_velocity *= k
	if _track_balls(delta) or roll_time > MAX_ROLL_TIME:
		throwing = false
		last_time = roll_time


func _unhandled_input(event: InputEvent) -> void:
	if event is InputEventKey and event.pressed and not event.echo:
		if event.keycode >= KEY_1 and event.keycode < KEY_1 + FEELS.size():
			_set_feel(event.keycode - KEY_1)
		elif event.keycode == KEY_R:
			_clear_balls()
		return
	if not event is InputEventMouse:
		return
	mouse = event.position
	mouse_w = _floor_point(mouse)
	if event is InputEventMouseMotion:
		if dragging:
			_update_aim()
		return
	var mb := event as InputEventMouseButton
	if mb.button_index == MOUSE_BUTTON_LEFT and mb.pressed:
		for i in FEELS.size():
			if _feel_rect(i).has_point(mouse):
				_set_feel(i)
				return
		dragging = true
		drag_start_w = mouse_w
		_update_aim()
	elif mb.button_index == MOUSE_BUTTON_LEFT and dragging:
		dragging = false
		if aim_v != Vector3.ZERO:
			_throw(aim_v)
		aim_v = Vector3.ZERO
	elif mb.button_index == MOUSE_BUTTON_RIGHT and mb.pressed:
		dragging = false
		aim_v = Vector3.ZERO


func _shot_velocity(dir: Vector2, power: float) -> Vector3:
	var f: Dictionary = FEELS[feel]
	var h := dir * lerpf(f.speed[0], f.speed[1], power)
	return Vector3(h.x, -f.slam, h.y)


# --- drawing -----------------------------------------------------------------

## The path up to the end of the first hop: {"fall": points, "hop": points, "in": deg, "out": deg}.
## Angles are measured from the floor. Uses the same numbers as the physics.
func _predict(v: Vector3) -> Dictionary:
	var f: Dictionary = FEELS[feel]
	var fall := PackedVector3Array()
	var hop := PackedVector3Array()
	var p := HAND
	var dt := 1.0 / PHYSICS_HZ
	var r := {"fall": fall, "hop": hop, "in": 0.0, "out": 0.0}
	fall.append(p)
	while p.y > BALL_R:
		v.y -= f.gravity * dt
		v *= 1.0 - AIR_DRAG * dt
		p += v * dt
		fall.append(p)
	var h := Vector2(v.x, v.z)
	r["in"] = rad_to_deg(atan2(-v.y, h.length()))
	# friction turns part of the forward speed into spin, until the ball rolls
	var lost := minf(FIELD_FRICTION * (1.0 + f.floor) * absf(v.y), h.length() * 2.0 / 7.0)
	h = h.normalized() * (h.length() - lost)
	v = Vector3(h.x, -v.y * f.floor, h.y)
	r["out"] = rad_to_deg(atan2(v.y, h.length()))
	p.y = BALL_R
	hop.append(p)
	while hop.size() < 400:
		v.y -= f.gravity * dt
		v *= 1.0 - AIR_DRAG * dt
		p += v * dt
		hop.append(p)
		if p.y <= BALL_R:
			break
	r.fall = fall
	r.hop = hop
	return r


func _process(_delta: float) -> void:
	hand_ball.visible = true
	hand_ball.material_override = team_mats[PLAYER]
	hud.queue_redraw()


func _draw_hud() -> void:
	if aim_v != Vector3.ZERO:
		_draw_aim()
	_draw_pops()
	_draw_panels()


func _draw_aim() -> void:
	var col := Color("ffe066").lerp(Color("ff4d4d"), aim_power)
	var path := _predict(aim_v)
	var pull := (drag_start_w - mouse_w).limit_length(MAX_DRAG)
	hud.draw_line(_proj(Vector3(HAND.x, 0.0, HAND.z)), _proj(Vector3(HAND.x - pull.x, 0.0, HAND.z - pull.y)), Color(1, 1, 1, 0.35), 3.0)
	# the hop's shadow on the floor, so its height can be read from above
	var hop: PackedVector3Array = path.hop
	hud.draw_line(_proj(Vector3(hop[0].x, 0, hop[0].z)), _proj(Vector3(hop[-1].x, 0, hop[-1].z)), Color(0, 0, 0, 0.35), 4.0)
	for part in [path.fall, path.hop]:
		var pts := PackedVector2Array()
		for p in part:
			pts.append(_proj(p))
		hud.draw_polyline(pts, col if part == path.fall else Color(1, 1, 1, 0.8), 4.0)
	for spot in [hop[0], hop[-1]]:
		var ring := _proj_ring(Vector3(spot.x, 0, spot.z), 0.18)
		ring.append(ring[0])
		hud.draw_polyline(ring, col, 2.5)
	_text("%d%%" % roundi(aim_power * 100.0), _proj(HAND) + Vector2(18, 6), 20, col)


func _draw_pops() -> void:
	var now := Time.get_ticks_msec()
	for p in pops:
		var age: float = (now - p.time) / float(POP_MSEC)
		if age < 1.0:
			var ring := _proj_ring(p.pos + Vector3(0, 0.02, 0), CUP_R * (0.9 + age * 0.8))
			ring.append(ring[0])
			hud.draw_polyline(ring, Color(1, 1, 0.8, 1.0 - age), 3.0)


func _feel_rect(i: int) -> Rect2:
	return Rect2(16, 100 + i * 78, PANEL_W - 32, 70)


func _draw_panels() -> void:
	hud.draw_rect(Rect2(0, 0, PANEL_W, 720), Color(0.08, 0.09, 0.12, 0.85))
	_text("跳ね方サンプル", Vector2(24, 50), 30, Color.WHITE)
	_text("1〜4 キーかクリックで切り替え", Vector2(24, 80), 15, Color(1, 1, 1, 0.7))
	for i in FEELS.size():
		var r := _feel_rect(i)
		hud.draw_rect(r, Color(1, 1, 1, 0.16 if i == feel else 0.06))
		if i == feel:
			hud.draw_rect(r, Color("ffe066"), false, 2.0)
		_text("%d  %s" % [i + 1, FEELS[i].name], r.position + Vector2(14, 30), 20, Color.WHITE)
		_text(FEELS[i].desc, r.position + Vector2(14, 54), 14, Color(1, 1, 1, 0.7))
	_draw_side_view()
	var note := "引っ張って離すと投げる。何回でも OK\n右クリックでキャンセル / R で片付け"
	if last_time >= 0.0:
		note += "\n止まるまで %.1f 秒" % last_time
	hud.draw_multiline_string(font, Vector2(24, 648), note, HORIZONTAL_ALIGNMENT_LEFT, PANEL_W - 40, 15, -1, Color.WHITE)


## The aimed throw seen from the side, at true angles: how it falls and how it bounces up.
func _draw_side_view() -> void:
	var r := SIDE_VIEW
	_text("横から見た図", r.position + Vector2(0, -10), 15, Color(1, 1, 1, 0.7))
	hud.draw_rect(r, Color(0, 0, 0, 0.35))
	var ground := r.end.y - 14.0
	hud.draw_line(Vector2(r.position.x, ground), Vector2(r.end.x, ground), Color("3f9068"), 3.0)
	if aim_v == Vector3.ZERO:
		_text("引っ張ると出るよ", r.position + Vector2(86, 76), 15, Color(1, 1, 1, 0.5))
		return
	var path := _predict(aim_v)
	var hop: PackedVector3Array = path.hop
	var flat := func(p: Vector3) -> Vector2: return Vector2(Vector2(p.x - HAND.x, p.z - HAND.z).length(), p.y - BALL_R)
	var top := 0.0
	for p in hop:
		top = maxf(top, p.y)
	var s := minf((r.size.x - 40.0) / (flat.call(hop[-1]) as Vector2).x, (r.size.y - 50.0) / maxf(top, HAND.y))
	var to := func(p: Vector3) -> Vector2:
		var q: Vector2 = flat.call(p)
		return Vector2(r.position.x + 20.0 + q.x * s, ground - q.y * s)
	var col := Color("ffe066").lerp(Color("ff4d4d"), aim_power)
	for part in [path.fall, path.hop]:
		var pts := PackedVector2Array()
		for p in part:
			pts.append(to.call(p))
		hud.draw_polyline(pts, col if part == path.fall else Color.WHITE, 3.0)
	hud.draw_circle(to.call(HAND), 5.0, TEAM_COLOR[PLAYER])
	_text("落ちる角度 %d°　跳ねる角度 %d°" % [roundi(path["in"]), roundi(path["out"])], r.position + Vector2(10, 20), 15, Color.WHITE)
