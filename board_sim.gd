class_name BoardSim
extends RefCounted
## Deterministic ball physics for the board, with height: balls fly, hop and roll.
## Positions are top-down (x, y) on the table plus a height z above it.
## The live game, the aim preview and the CPU all step this same code at a fixed DT,
## so a simulated shot plays out exactly like the real one. No drawing here.

const DT := 1.0 / 120.0
const BALL_R := 14.0

# rolling on the table
const FRICTION := 900.0          # px/s^2 of slowdown while rolling
const STOP_SPEED := 12.0
const WALL_E := 0.8              # bounciness of the table rails and walls
const BALL_E := 0.9              # bounciness between balls

# settling into a cell: below POCKET_SPEED, a ball on the grid is pulled to its cell's center
const POCKET_SPEED := 160.0
const POCKET_K := 90.0
const POCKET_DAMP := 16.0
const POCKET_SNAP := 3.0         # close enough to the center to snap and stop

# flying and hopping
const GRAVITY := 8400.0
const LOFT_BASE := 500.0         # a shot's upward speed = LOFT_BASE + forward speed * LOFT,
const LOFT := 0.85               # so even a soft shot pops up visibly
const HOP_E := 0.7               # share of the fall speed a landing bounces back up
const LANDING_KEEP := 0.72       # share of forward speed kept on each landing (lower = hops more in place)
const MIN_HOP_VZ := 100.0        # landings slower than this stop hopping

# gimmicks
const BUMPER_R := 22.0
const BUMPER_H := 24.0           # balls flying higher than this pass over
const BUMPER_KICK := 420.0       # minimum speed a bumper sends a ball away at
const BUMPER_POP := 140.0        # bumpers also knock the ball a little into the air
const WALL_LEN := 96.0
const WALL_HALF_T := 4.0
const WALL_H := 26.0
const BOOSTER_SIZE := Vector2(40, 70)   # x: width, y: length along its arrow
const BOOSTER_ACCEL := 1700.0
const MUD_SIZE := Vector2(80, 56)
const MUD_FRICTION := 1500.0     # extra slowdown inside mud

const BINGO_MULT := 3

# falling off the table (its far and side edges are open; the near edge has a rail)
const FALL_DEPTH := 300.0        # a falling ball counts as gone once this far below the table

enum { MISS_OUT, MISS_SHORT, MISS_OVERLAP }

var table: Rect2
var grid_origin: Vector2
var cell: float
var cols: int
var rows: int

var pos := PackedVector2Array()
var vel := PackedVector2Array()
var z := PackedFloat32Array()    # height of the ball's bottom above the table
var vz := PackedFloat32Array()
var team := PackedInt32Array()
## Each gimmick: {"type": "bumper"|"wall"|"booster"|"mud", "pos": Vector2, "rot": float, "team": int}
var gimmicks: Array[Dictionary] = []


func _init(p_table := Rect2(), p_grid_origin := Vector2.ZERO, p_cell := 80.0, p_cols := 5, p_rows := 5) -> void:
	table = p_table
	grid_origin = p_grid_origin
	cell = p_cell
	cols = p_cols
	rows = p_rows


func copy() -> BoardSim:
	var s := BoardSim.new(table, grid_origin, cell, cols, rows)
	s.pos = pos.duplicate()
	s.vel = vel.duplicate()
	s.z = z.duplicate()
	s.vz = vz.duplicate()
	s.team = team.duplicate()
	s.gimmicks = gimmicks  # gimmicks never change during a simulation, so sharing is safe
	return s


## Upward speed for a shot with this forward velocity.
static func loft_for(v: Vector2) -> float:
	return LOFT_BASE + v.length() * LOFT


func add_ball(p: Vector2, v: Vector2, t: int, p_vz := 0.0) -> int:
	pos.append(p)
	vel.append(v)
	z.append(0.0)
	vz.append(p_vz)
	team.append(t)
	return pos.size() - 1


func remove_ball(i: int) -> void:
	pos.remove_at(i)
	vel.remove_at(i)
	z.remove_at(i)
	vz.remove_at(i)
	team.remove_at(i)


func is_at_rest() -> bool:
	for i in pos.size():
		if _moving(i):
			return false
	return true


func freeze() -> void:
	for i in pos.size():
		vel[i] = Vector2.ZERO
		z[i] = -FALL_DEPTH if is_out(pos[i]) else 0.0
		vz[i] = 0.0


## Off the table: the ball has gone over the far or side edge and is falling.
func is_out(p: Vector2) -> bool:
	return not table.has_point(p)


func simulate_until_rest(max_time: float) -> void:
	var t := 0.0
	while t < max_time and not is_at_rest():
		step()
		t += DT
	freeze()


func step() -> void:
	var n := pos.size()
	for i in n:
		if not _moving(i) and not _on_booster(pos[i]):
			continue
		var r := _advance(pos[i], vel[i], z[i], vz[i], i)
		pos[i] = r[0]
		vel[i] = r[1]
		z[i] = r[2]
		vz[i] = r[3]
	for i in n:
		for j in range(i + 1, n):
			if not _moving(i) and not _moving(j):
				continue  # two resting balls never need checking
			_collide_pair(i, j)


## Path of one new ball for the aim preview, as Vector3(x, y, height).
## Other balls are treated as stops: the path ends where it would first touch one.
## Returns {"points": PackedVector3Array, "landings": PackedVector3Array}.
func trace(start: Vector2, v: Vector2, p_vz: float, max_bounces: int, max_time := 3.0) -> Dictionary:
	var pts := PackedVector3Array([Vector3(start.x, start.y, 0.0)])
	var landings := PackedVector3Array()
	var p := start
	var h := 0.0
	var hv := p_vz
	var bounces := 0
	var t := 0.0
	var n := 0
	while t < max_time and (v != Vector2.ZERO or h > 0.0 or hv != 0.0):
		var before := v
		var was_flying := h > 0.0
		var r := _advance(p, v, h, hv)
		p = r[0]
		v = r[1]
		h = r[2]
		hv = r[3]
		t += DT
		n += 1
		var here := Vector3(p.x, p.y, h)
		if is_out(p):
			pts.append(here)
			return {"points": pts, "landings": landings, "out": true}
		if h < BALL_R * 2.0 and _touches_ball(p):
			break
		if was_flying and h == 0.0:
			landings.append(here)
		if _bounced(before, v):
			pts.append(here)
			bounces += 1
			if bounces > max_bounces:
				return {"points": pts, "landings": landings, "out": false}
		elif n % 3 == 0:
			pts.append(here)
	pts.append(Vector3(p.x, p.y, h))
	return {"points": pts, "landings": landings, "out": false}


func cell_of(p: Vector2) -> Vector2i:
	var l := (p - grid_origin) / cell
	if l.x < 0.0 or l.y < 0.0 or l.x >= cols or l.y >= rows:
		return Vector2i(-1, -1)
	return Vector2i(int(l.x), int(l.y))


func cell_center(c: Vector2i) -> Vector2:
	return grid_origin + (Vector2(c) + Vector2(0.5, 0.5)) * cell


## Which team owns each cell (-1 = empty), which ball sits there, and which balls missed.
## "reasons" maps each missed ball to why:
##   MISS_OUT     went over the edge of the table
##   MISS_SHORT   stopped on the table but not on the grid
##   MISS_OVERLAP stopped in a cell an older ball already holds (first come keeps it)
## Balls are stored oldest first, so a lower index means it was there earlier.
func occupancy() -> Dictionary:
	var grid := []
	grid.resize(cols * rows)
	grid.fill(-1)
	var ball := []
	ball.resize(cols * rows)
	ball.fill(-1)
	var misses: Array[int] = []
	var reasons := {}
	for i in pos.size():
		if is_out(pos[i]):
			misses.append(i)
			reasons[i] = MISS_OUT
			continue
		var c := cell_of(pos[i])
		if c.x < 0:
			misses.append(i)
			reasons[i] = MISS_SHORT
			continue
		var k := c.y * cols + c.x
		if ball[k] == -1:
			ball[k] = i
		else:
			misses.append(i)
			reasons[i] = MISS_OVERLAP
	for k in ball.size():
		if ball[k] >= 0:
			grid[k] = team[ball[k]]
	return {"grid": grid, "ball": ball, "misses": misses, "reasons": reasons}


## Score for team t: every horizontal or vertical run of 2+ of its balls is worth
## the sum of its cell values. A run across a whole row or column is a BINGO (x3).
static func score_team(grid: Array, values: Array, w: int, h: int, t: int) -> Dictionary:
	var all_lines := []
	for y in h:
		var row := []
		for x in w:
			row.append(Vector2i(x, y))
		all_lines.append(row)
	for x in w:
		var col := []
		for y in h:
			col.append(Vector2i(x, y))
		all_lines.append(col)

	var total := 0
	var found := []
	for line in all_lines:
		var run := []
		for c in line + [null]:  # the null sentinel closes a run at the line's end
			if c != null and grid[c.y * w + c.x] == t:
				run.append(c)
				continue
			if run.size() >= 2:
				var pts := 0
				for rc in run:
					pts += values[rc.y * w + rc.x]
				var bingo: bool = run.size() == line.size()
				if bingo:
					pts *= BINGO_MULT
				total += pts
				found.append({"cells": run.duplicate(), "points": pts, "bingo": bingo})
			run.clear()
	return {"total": total, "lines": found}


# --- internals ---------------------------------------------------------------

func _moving(i: int) -> bool:
	if is_out(pos[i]):
		return z[i] > -FALL_DEPTH  # still falling
	return vel[i] != Vector2.ZERO or z[i] > 0.0 or vz[i] != 0.0


## One DT step for a single ball. Returns [pos, vel, z, vz].
## idx is the ball's own index (-1 for a ball that is not on the board yet, like the aim preview).
func _advance(p: Vector2, v: Vector2, h: float, hv: float, idx := -1) -> Array:
	if is_out(p):
		# over the edge: nothing below, it just falls
		hv -= GRAVITY * DT
		return [p + v * DT, v, h + hv * DT, hv]
	if h > 0.0 or hv > 0.0:
		# in the air: only gravity, until it lands
		hv -= GRAVITY * DT
		h += hv * DT
		if h <= 0.0:
			h = 0.0
			hv = -hv * HOP_E if -hv > MIN_HOP_VZ else 0.0
			v *= LANDING_KEEP
		p += v * DT
		return _collide_static(p, v, h, hv)

	var friction := FRICTION
	for g in gimmicks:
		if g.type == "booster" and _inside(p, g, BOOSTER_SIZE):
			v += Vector2.UP.rotated(g.rot) * BOOSTER_ACCEL * DT
		elif g.type == "mud" and _inside(p, g, MUD_SIZE):
			friction += MUD_FRICTION
	var speed := v.length()
	var c := cell_of(p)
	# Only the ball that got to a cell first is pulled in. Without this, two balls in one
	# cell are both pulled to the center, keep pushing each other and never stop;
	# now the newcomer just rolls on, into a free cell or to a stop as a miss.
	if c.x >= 0 and speed < POCKET_SPEED and not _cell_taken(c, p, idx):
		var center := cell_center(c)
		v += ((center - p) * POCKET_K - v * POCKET_DAMP) * DT
		if v.length() < STOP_SPEED and p.distance_to(center) < POCKET_SNAP:
			return [center, Vector2.ZERO, 0.0, 0.0]
	elif speed > 0.0:
		var ns := maxf(speed - friction * DT, 0.0)
		if ns < STOP_SPEED:
			return [p, Vector2.ZERO, 0.0, 0.0]
		v *= ns / speed
	p += v * DT
	return _collide_static(p, v, 0.0, 0.0)


func _collide_static(p: Vector2, v: Vector2, h: float, hv: float) -> Array:
	# Only the near edge (behind the launch spot) has a rail. Over any other edge the
	# ball goes out and falls (see is_out).
	var hi_y := table.end.y - BALL_R
	if p.y > hi_y:
		p.y = hi_y
		v.y = -absf(v.y) * WALL_E

	for g in gimmicks:
		if g.type == "bumper" and h < BUMPER_H:
			var d: Vector2 = p - g.pos
			var md := BALL_R + BUMPER_R
			if d.length_squared() < md * md:
				var nrm := d.normalized() if d.length_squared() > 0.0001 else Vector2.UP
				p = g.pos + nrm * md
				var vn := v.dot(nrm)
				v = v - nrm * vn + nrm * maxf(absf(vn), BUMPER_KICK)
				hv = maxf(hv, BUMPER_POP)
		elif g.type == "wall" and h < WALL_H:
			var axis := Vector2.RIGHT.rotated(g.rot) * (WALL_LEN * 0.5)
			var a: Vector2 = g.pos - axis
			var b: Vector2 = g.pos + axis
			var q := Geometry2D.get_closest_point_to_segment(p, a, b)
			var d := p - q
			var md := BALL_R + WALL_HALF_T
			if d.length_squared() < md * md:
				var nrm := d.normalized() if d.length_squared() > 0.0001 else Vector2.UP.rotated(g.rot)
				p = q + nrm * md
				var vn := v.dot(nrm)
				if vn < 0.0:
					v -= nrm * vn * (1.0 + WALL_E)
	return [p, v, h, hv]


func _collide_pair(i: int, j: int) -> void:
	if absf(z[i] - z[j]) >= BALL_R * 2.0:
		return  # one flies over the other
	if is_out(pos[i]) or is_out(pos[j]):
		return
	var d := pos[j] - pos[i]
	var min_d := BALL_R * 2.0
	var dist2 := d.length_squared()
	if dist2 >= min_d * min_d:
		return
	var dist := sqrt(dist2)
	var nrm := d / dist if dist > 0.001 else Vector2.RIGHT
	var push := (min_d - dist) * 0.5
	pos[i] -= nrm * push
	pos[j] += nrm * push
	var rel := (vel[j] - vel[i]).dot(nrm)
	if rel < 0.0:
		var imp := -(1.0 + BALL_E) * rel * 0.5
		vel[i] -= nrm * imp
		vel[j] += nrm * imp
	# A resting ball that got shoved must wake up, or it would stay off-center.
	if not _moving(i):
		vel[i] = -nrm * (STOP_SPEED + 1.0)
	if not _moving(j):
		vel[j] = nrm * (STOP_SPEED + 1.0)


## True if an older ball (lower index) is in cell c. idx -1 means "newer than every ball".
func _cell_taken(c: Vector2i, _p: Vector2, idx: int) -> bool:
	var older := pos.size() if idx < 0 else idx
	for j in older:
		if cell_of(pos[j]) == c:
			return true
	return false


func _inside(p: Vector2, g: Dictionary, size: Vector2) -> bool:
	var local: Vector2 = (p - g.pos).rotated(-g.rot)
	return absf(local.x) <= size.x * 0.5 and absf(local.y) <= size.y * 0.5


func _on_booster(p: Vector2) -> bool:
	for g in gimmicks:
		if g.type == "booster" and _inside(p, g, BOOSTER_SIZE):
			return true
	return false


func _touches_ball(p: Vector2) -> bool:
	var min_d2 := (BALL_R * 2.0) * (BALL_R * 2.0)
	for q in pos:
		if p.distance_squared_to(q) < min_d2:
			return true
	return false


func _bounced(before: Vector2, after: Vector2) -> bool:
	if before.length() < POCKET_SPEED or after == Vector2.ZERO:
		return false
	return before.normalized().dot(after.normalized()) < 0.95
