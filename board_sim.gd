class_name BoardSim
extends RefCounted
## Deterministic ball physics for the board, with height: balls fly, bounce and roll.
## Positions are top-down (x, y) on the table plus a height z above it.
## The live game, the aim preview and the CPU all step this same code at a fixed DT,
## so a simulated shot plays out exactly like the real one. No drawing here.
##
## A shot is slammed down from hand height: it hits the table near the launch spot,
## bounces up high like a ping-pong ball and keeps bouncing. Each cell has a cup in
## its middle: a bounce that lands inside a free cup drops the ball in ("スポッ").

const DT := 1.0 / 120.0
const BALL_R := 14.0

# the throw
const LAUNCH_H := 60.0           # the ball starts in the hand, this high above the table
const SLAM_SPEED := 1500.0        # thrown down at this speed, so the first bounce is big

# bouncing
const GRAVITY := 3000.0
const HOP_E := 0.72              # share of the fall speed a bounce sends back up
const LANDING_KEEP := 0.82       # share of forward speed kept on each bounce
const MIN_HOP_VZ := 260.0        # bounces slower than this stop; the ball rolls from there

# cups: a bounce landing within CUP_R of a free cell's center drops in
const CUP_R := 28.0

# rolling on the table
const FRICTION := 900.0          # px/s^2 of slowdown while rolling
const STOP_SPEED := 12.0
const WALL_E := 0.8              # bounciness of the near rail and walls
const BALL_E := 0.9              # bounciness between balls

# a slow rolling ball on the grid is pulled into its cell's cup
const POCKET_SPEED := 160.0
const POCKET_K := 90.0
const POCKET_DAMP := 16.0
const POCKET_SNAP := 3.0         # close enough to the center to snap and stop

# gimmicks; balls flying higher than a gimmick's height pass over it
const BUMPER_R := 22.0
const BUMPER_H := 70.0
const BUMPER_KICK := 520.0       # minimum speed a bumper sends a ball away at
const BUMPER_POP := 420.0        # and how hard it pops the ball up
const WALL_LEN := 96.0
const WALL_HALF_T := 4.0
const WALL_H := 60.0
const SPIN_LEN := 120.0          # tip to tip
const SPIN_HALF_T := 5.0
const SPIN_H := 50.0
const SPIN_SPEED := 2.4          # rad/s; the blades turn while balls are moving
const SPIN_POP := 300.0
const TRAMP_R := 30.0
const TRAMP_VZ := 1100.0         # a ball landing on a trampoline is launched up at least this fast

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
## Each gimmick: {"type": "bumper"|"wall"|"spinner"|"trampoline", "pos": Vector2, "rot": float, "team": int}
var gimmicks: Array[Dictionary] = []
var time := 0.0                  # sim clock; spinner angles depend on it
## Where balls dropped into cups since the caller last cleared this (for effects).
var captures := PackedVector2Array()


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
	s.time = time
	return s


func add_ball(p: Vector2, v: Vector2, t: int, p_z := 0.0, p_vz := 0.0) -> int:
	pos.append(p)
	vel.append(v)
	z.append(p_z)
	vz.append(p_vz)
	team.append(t)
	return pos.size() - 1


## A thrown ball: from hand height, slammed down while moving forward at v.
func add_shot(p: Vector2, v: Vector2, t: int) -> int:
	return add_ball(p, v, t, LAUNCH_H, -SLAM_SPEED)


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


func spinner_angle(g: Dictionary, at_time: float) -> float:
	return g.rot + SPIN_SPEED * at_time


func simulate_until_rest(max_time: float) -> void:
	var t := 0.0
	while t < max_time and not is_at_rest():
		step()
		t += DT
	freeze()


func step() -> void:
	var n := pos.size()
	for i in n:
		if not _moving(i):
			continue
		var r := _advance(pos[i], vel[i], z[i], vz[i], i, time)
		pos[i] = r[0]
		vel[i] = r[1]
		z[i] = r[2]
		vz[i] = r[3]
		if r.size() > 4:
			captures.append(r[0])
	for i in n:
		for j in range(i + 1, n):
			if not _moving(i) and not _moving(j):
				continue  # two resting balls never need checking
			_collide_pair(i, j)
	time += DT


## Path of a new shot for the aim preview, as Vector3(x, y, height).
## Stops after max_landings touchdowns, when it drops into a cup, goes out, or touches a ball.
## Returns {"points": PackedVector3Array, "landings": PackedVector3Array, "out": bool, "cup": bool}.
func trace(start: Vector2, v: Vector2, max_landings: int, max_time := 4.0) -> Dictionary:
	var p := start
	var h := LAUNCH_H
	var hv := -SLAM_SPEED
	var pts := PackedVector3Array([Vector3(p.x, p.y, h)])
	var landings := PackedVector3Array()
	var t := 0.0
	var n := 0
	var result := {"points": pts, "landings": landings, "out": false, "cup": false}
	while t < max_time and (v != Vector2.ZERO or h > 0.0 or hv != 0.0):
		var was_flying := h > 0.0 or hv < 0.0
		var r := _advance(p, v, h, hv, -1, time + t)
		p = r[0]
		v = r[1]
		h = r[2]
		hv = r[3]
		t += DT
		n += 1
		var here := Vector3(p.x, p.y, h)
		if is_out(p):
			pts.append(here)
			result.out = true
			return result
		if r.size() > 4:
			pts.append(here)
			landings.append(here)
			result.cup = true
			return result
		if h < BALL_R * 2.0 and _touches_ball(p):
			break
		if was_flying and h == 0.0:
			pts.append(here)
			landings.append(here)
			if landings.size() >= max_landings:
				return result
		elif n % 2 == 0:
			pts.append(here)
	pts.append(Vector3(p.x, p.y, h))
	return result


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

	return score_lines(grid, values, w, all_lines, t)


## The scoring itself, over any set of straight lines (the hex stage has slanted ones).
## A full line shorter than bingo_min is no BINGO.
static func score_lines(grid: Array, values: Array, w: int, all_lines: Array, t: int, bingo_min := 2) -> Dictionary:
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
				var bingo: bool = run.size() == line.size() and run.size() >= bingo_min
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


## One DT step for a single ball. Returns [pos, vel, z, vz], with a 5th element (true)
## when the ball just dropped into a cup.
## idx is the ball's own index (-1 for a ball not on the board yet, like the aim preview).
func _advance(p: Vector2, v: Vector2, h: float, hv: float, idx: int, now: float) -> Array:
	if is_out(p):
		# over the edge: nothing below, it just falls
		hv -= GRAVITY * DT
		return [p + v * DT, v, h + hv * DT, hv]

	if h > 0.0 or hv > 0.0 or hv < 0.0:
		# in the air: only gravity, until it lands
		hv -= GRAVITY * DT
		h += hv * DT
		p += v * DT
		if h <= 0.0:
			h = 0.0
			var c := cell_of(p)
			if _on_trampoline(p):
				hv = maxf(-hv * HOP_E, TRAMP_VZ)
			elif c.x >= 0 and p.distance_to(cell_center(c)) < CUP_R and not _cell_taken(c, idx):
				return [cell_center(c), Vector2.ZERO, 0.0, 0.0, true]  # スポッ
			else:
				hv = -hv * HOP_E if -hv > MIN_HOP_VZ else 0.0
			v *= LANDING_KEEP
		return _collide_static(p, v, h, hv, now)

	var speed := v.length()
	if _on_trampoline(p) and speed > 60.0:
		hv = TRAMP_VZ * 0.6  # rolling onto a trampoline still bounces you up
	var c := cell_of(p)
	# Only the ball that got to a cell first is pulled in. Without this, two balls in one
	# cell are both pulled to the center, keep pushing each other and never stop;
	# now the newcomer just rolls on, into a free cell or to a stop as a miss.
	if c.x >= 0 and speed < POCKET_SPEED and not _cell_taken(c, idx):
		var center := cell_center(c)
		v += ((center - p) * POCKET_K - v * POCKET_DAMP) * DT
		if v.length() < STOP_SPEED and p.distance_to(center) < POCKET_SNAP:
			return [center, Vector2.ZERO, 0.0, 0.0, true]
	elif speed > 0.0:
		var ns := maxf(speed - FRICTION * DT, 0.0)
		if ns < STOP_SPEED:
			return [p, Vector2.ZERO, 0.0, hv]
		v *= ns / speed
	p += v * DT
	return _collide_static(p, v, 0.0, hv, now)


func _collide_static(p: Vector2, v: Vector2, h: float, hv: float, now: float) -> Array:
	# Only the near edge (behind the launch spot) has a rail. Over any other edge the
	# ball goes out and falls (see is_out).
	var hi_y := table.end.y - BALL_R
	if p.y > hi_y:
		p.y = hi_y
		v.y = -absf(v.y) * WALL_E

	for g in gimmicks:
		match g.type:
			"bumper":
				if h >= BUMPER_H:
					continue
				var d: Vector2 = p - g.pos
				var md := BALL_R + BUMPER_R
				if d.length_squared() < md * md:
					var nrm := d.normalized() if d.length_squared() > 0.0001 else Vector2.UP
					p = g.pos + nrm * md
					var vn := v.dot(nrm)
					v = v - nrm * vn + nrm * maxf(absf(vn), BUMPER_KICK)
					hv = maxf(hv, BUMPER_POP)
			"wall":
				if h >= WALL_H:
					continue
				var axis := Vector2.RIGHT.rotated(g.rot) * (WALL_LEN * 0.5)
				var r := _bar_hit(p, v, g.pos, axis, WALL_HALF_T, 0.0)
				p = r[0]
				v = r[1]
			"spinner":
				if h >= SPIN_H:
					continue
				var axis := Vector2.RIGHT.rotated(spinner_angle(g, now)) * (SPIN_LEN * 0.5)
				var r := _bar_hit(p, v, g.pos, axis, SPIN_HALF_T, SPIN_SPEED)
				if r[2]:
					hv = maxf(hv, SPIN_POP)
				p = r[0]
				v = r[1]
	return [p, v, h, hv]


## Bounce off a bar from center-axis to center+axis that may be turning at omega rad/s
## around center. Returns [pos, vel, hit].
func _bar_hit(p: Vector2, v: Vector2, center: Vector2, axis: Vector2, half_t: float, omega: float) -> Array:
	var q := Geometry2D.get_closest_point_to_segment(p, center - axis, center + axis)
	var d := p - q
	var md := BALL_R + half_t
	if d.length_squared() >= md * md:
		return [p, v, false]
	var nrm := d.normalized() if d.length_squared() > 0.0001 else axis.orthogonal().normalized()
	p = q + nrm * md
	# the bar's own surface speed at the contact point (zero for a fixed wall)
	var r := q - center
	var surf := Vector2(-r.y, r.x) * omega
	var rel := v - surf
	var vn := rel.dot(nrm)
	if vn < 0.0:
		rel -= nrm * vn * (1.0 + WALL_E)
	return [p, rel + surf, true]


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
func _cell_taken(c: Vector2i, idx: int) -> bool:
	var older := pos.size() if idx < 0 else idx
	for j in older:
		if cell_of(pos[j]) == c:
			return true
	return false


func _on_trampoline(p: Vector2) -> bool:
	for g in gimmicks:
		if g.type == "trampoline" and p.distance_squared_to(g.pos) < TRAMP_R * TRAMP_R:
			return true
	return false


func _touches_ball(p: Vector2) -> bool:
	var min_d2 := (BALL_R * 2.0) * (BALL_R * 2.0)
	for q in pos:
		if p.distance_squared_to(q) < min_d2:
			return true
	return false
