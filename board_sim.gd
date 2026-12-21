class_name BoardSim
extends RefCounted
## Deterministic top-down ball physics for the board.
## The live game, the aim preview and the CPU all step this same code at a fixed DT,
## so a simulated shot plays out exactly like the real one.

const DT := 1.0 / 120.0
const BALL_R := 14.0
const FRICTION := 520.0          # px/s^2 of slowdown while rolling
const WALL_E := 0.8              # bounciness of table edges and walls
const BALL_E := 0.9              # bounciness between balls
const STOP_SPEED := 6.0
const POCKET_SPEED := 140.0      # below this speed, a ball on the grid is pulled into its cell
const POCKET_K := 40.0
const POCKET_DAMP := 6.0

const BUMPER_R := 22.0
const BUMPER_KICK := 420.0       # minimum speed a bumper sends a ball away at
const WALL_LEN := 96.0
const WALL_HALF_T := 4.0
const BOOSTER_SIZE := Vector2(40, 70)   # x: width, y: length along its arrow
const BOOSTER_ACCEL := 1700.0
const MUD_SIZE := Vector2(80, 56)
const MUD_FRICTION := 1500.0     # extra slowdown inside mud

const BINGO_MULT := 3

var table: Rect2
var grid_origin: Vector2
var cell: float
var cols: int
var rows: int

var pos := PackedVector2Array()
var vel := PackedVector2Array()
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
	s.team = team.duplicate()
	s.gimmicks = gimmicks  # gimmicks never change during a simulation, so sharing is safe
	return s


func add_ball(p: Vector2, v: Vector2, t: int) -> int:
	pos.append(p)
	vel.append(v)
	team.append(t)
	return pos.size() - 1


func remove_ball(i: int) -> void:
	pos.remove_at(i)
	vel.remove_at(i)
	team.remove_at(i)


func is_at_rest() -> bool:
	for v in vel:
		if v != Vector2.ZERO:
			return false
	return true


func freeze() -> void:
	for i in vel.size():
		vel[i] = Vector2.ZERO


func simulate_until_rest(max_time: float) -> void:
	var t := 0.0
	while t < max_time and not is_at_rest():
		step()
		t += DT
	freeze()


func step() -> void:
	var n := pos.size()
	for i in n:
		if vel[i] == Vector2.ZERO and not _on_booster(pos[i]):
			continue
		var r := _advance(pos[i], vel[i])
		pos[i] = r[0]
		vel[i] = r[1]
	for i in n:
		for j in range(i + 1, n):
			if vel[i] == Vector2.ZERO and vel[j] == Vector2.ZERO:
				continue  # two resting balls never need checking
			_collide_pair(i, j)


## Path of one new ball for the aim arrow. Other balls are treated as stops:
## the path ends where it would first touch one, since what happens next is a guess.
func trace(start: Vector2, v: Vector2, max_bounces: int, max_time := 4.0) -> PackedVector2Array:
	var pts := PackedVector2Array([start])
	var p := start
	var bounces := 0
	var t := 0.0
	var n := 0
	while t < max_time and v != Vector2.ZERO:
		var before := v
		var r := _advance(p, v)
		p = r[0]
		v = r[1]
		t += DT
		n += 1
		if _touches_ball(p):
			break
		if _bounced(before, v):
			pts.append(p)
			bounces += 1
			if bounces > max_bounces:
				return pts
		elif n % 3 == 0:
			pts.append(p)
	pts.append(p)
	return pts


func cell_of(p: Vector2) -> Vector2i:
	var l := (p - grid_origin) / cell
	if l.x < 0.0 or l.y < 0.0 or l.x >= cols or l.y >= rows:
		return Vector2i(-1, -1)
	return Vector2i(int(l.x), int(l.y))


func cell_center(c: Vector2i) -> Vector2:
	return grid_origin + (Vector2(c) + Vector2(0.5, 0.5)) * cell


## Which team owns each cell (-1 = empty), which ball sits there, and which balls missed.
## A ball misses when it rests off the grid, or shares a cell with a ball nearer its center.
func occupancy() -> Dictionary:
	var grid := []
	grid.resize(cols * rows)
	grid.fill(-1)
	var ball := []
	ball.resize(cols * rows)
	ball.fill(-1)
	var misses: Array[int] = []
	for i in pos.size():
		var c := cell_of(pos[i])
		if c.x < 0:
			misses.append(i)
			continue
		var k := c.y * cols + c.x
		var other: int = ball[k]
		if other == -1:
			ball[k] = i
			continue
		var center := cell_center(c)
		if pos[i].distance_squared_to(center) < pos[other].distance_squared_to(center):
			ball[k] = i
			misses.append(other)
		else:
			misses.append(i)
	for k in ball.size():
		if ball[k] >= 0:
			grid[k] = team[ball[k]]
	return {"grid": grid, "ball": ball, "misses": misses}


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

func _advance(p: Vector2, v: Vector2) -> Array:
	var friction := FRICTION
	for g in gimmicks:
		if g.type == "booster" and _inside(p, g, BOOSTER_SIZE):
			v += Vector2.UP.rotated(g.rot) * BOOSTER_ACCEL * DT
		elif g.type == "mud" and _inside(p, g, MUD_SIZE):
			friction += MUD_FRICTION
	var speed := v.length()
	var c := cell_of(p)
	if c.x >= 0 and speed < POCKET_SPEED:
		var center := cell_center(c)
		v += ((center - p) * POCKET_K - v * POCKET_DAMP) * DT
		if v.length() < STOP_SPEED and p.distance_to(center) < 1.5:
			return [center, Vector2.ZERO]
	elif speed > 0.0:
		var ns := maxf(speed - friction * DT, 0.0)
		if ns < STOP_SPEED:
			return [p, Vector2.ZERO]
		v *= ns / speed
	p += v * DT
	return _collide_static(p, v)


func _collide_static(p: Vector2, v: Vector2) -> Array:
	var lo := table.position + Vector2(BALL_R, BALL_R)
	var hi := table.end - Vector2(BALL_R, BALL_R)
	if p.x < lo.x:
		p.x = lo.x
		v.x = absf(v.x) * WALL_E
	elif p.x > hi.x:
		p.x = hi.x
		v.x = -absf(v.x) * WALL_E
	if p.y < lo.y:
		p.y = lo.y
		v.y = absf(v.y) * WALL_E
	elif p.y > hi.y:
		p.y = hi.y
		v.y = -absf(v.y) * WALL_E

	for g in gimmicks:
		if g.type == "bumper":
			var d: Vector2 = p - g.pos
			var md := BALL_R + BUMPER_R
			if d.length_squared() < md * md:
				var nrm := d.normalized() if d.length_squared() > 0.0001 else Vector2.UP
				p = g.pos + nrm * md
				var vn := v.dot(nrm)
				v = v - nrm * vn + nrm * maxf(absf(vn), BUMPER_KICK)
		elif g.type == "wall":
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
	return [p, v]


func _collide_pair(i: int, j: int) -> void:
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
	if vel[i] == Vector2.ZERO:
		vel[i] = -nrm * (STOP_SPEED + 1.0)
	if vel[j] == Vector2.ZERO:
		vel[j] = nrm * (STOP_SPEED + 1.0)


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
