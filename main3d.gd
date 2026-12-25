extends Node3D
## bounce 3D — the same game as main.gd, with real 3D physics (RigidBody3D, Jolt).
##
## Point at a direction, then stop two swinging gauges (angle, power) with well-timed
## clicks: the ball is slammed down from up high onto the floor in front, bounces up and
## hops on lightly like a ping-pong ball toward the grid far away.
## Every cell is a shallow dish with a cup in the middle; balls rattle in and settle.
## Every straight line of 2+ of your balls scores the sum of its cells; a full line across
## the board is a BINGO (x3). A miss lets the opponent place
## a free ball in one of GIFT_CHOICES random empty cells.
## Each round both sides also draft a goal card, scored when the round ends.
##
## Two stages (STAGES), picked before each game: "square" is a plain 5x5 grid, "hex" has every
## other column moved by half a cell, so cells touch six others and lines run three ways.
## Each stage has its own goal cards.
##
## Run with `-- --autoplay` to have the CPU play both sides (headless testing);
## add `--realtime` for normal pacing, `--stage hex` for the hex stage. `-- --calib` prints how far each power reaches.
## `-- --autoplay --realtime --shots <dir>` saves screenshots (needs a window).
##
## World: meters, x right, y up, z toward the player. The hand is near z = +1,
## the grid is far away at negative z.

## WAIT = between steps (showing a result). Only WAIT may move on to the next turn,
## so exactly one chain of turns is ever running.
enum State { STAGE, GOAL, PLACE, AIM, CPU_THINK, ROLLING, WAIT, GIFT, OVER }

const PLAYER := 0
const CPU := 1
const TEAM_NAME := ["あなた", "CPU"]
const TEAM_COLOR := [Color("ff6b5b"), Color("4aa8ff")]

# --- table geometry (meters) -------------------------------------------------
const BALL_R := 0.12
const CAMERA_AT := Vector3(4.2, 8.6, 6.6)   # off to the right, so the height of a hop shows
const CAMERA_LOOK := Vector3(0.2, 0.6, -4.2)
# while a ball rolls, the camera moves in and follows it
const ZOOM_NEAR := 0.3           # how far it goes toward the ball (0..1)
const ZOOM_TURN := 0.75          # and how much it turns to look at it (0..1)
const ZOOM_SHIFT := Vector2(0.9, 1.9)   # and how far it slides (right, up), so the grid stays clear of the scoreboard
const ZOOM_RATE := 4.0           # how fast it moves in and out (per second)
const CELL := 1.0
const COLS := 5
const ROWS := 5
const HEX_PITCH := 0.8660254     # from one hex column to the next: sqrt(3) / 2 of a cell
const HEX_SIDE := 0.5773503      # center to corner of a hex cell: 1 / sqrt(3) of a cell
const GRID_Z0 := -11.0           # far edge of the grid (and of the table)
const GRID_Z1 := GRID_Z0 + ROWS * CELL   # near edge of the grid
const TABLE_HALF_W := 3.5        # the table is wider than the grid: room for bounces and gimmicks
const TABLE_NEAR := 1.8          # near edge, behind the hand; the only edge with a rail
const TABLE_THICK := 0.3
const RAIL_H := 0.15
const SIDE_COLOR := Color("1f4a36")   # the plain table beside the grid
const HAND := Vector3(0.0, 2.4, 1.0)   # up high, so the drop can be seen
const AIM_LINE_FADE := 1.0       # the direction line starts to fade this far from the hand
const AIM_LINE_END := 4.5        # and is gone here, before the grid

# cups: each cell is a funnel with a cup (CUP_R, CUP_D) in its middle. The funnel slopes all the way
# to the corners of the cell, so there is nothing flat between the cups for a ball to stop on.
const CUP_R := 0.25
const CUP_D := 0.3
const FUNNEL_SLOPE := 0.3
const CUP_SEGMENTS := {"square": 32, "hex": 36}  # a segment must end at every corner of the cell

# --- physics -----------------------------------------------------------------
# The table is about 6x a real ping-pong setup, so real gravity makes the ball look slow and
# heavy. GRAVITY is higher to make it drop and hop as quickly as a small light ball.
# Bounce adds up between two bodies, so the ball has none and each surface holds the whole value.
const PHYSICS_HZ := 120
const FAST := 6.0                # speed-up of --autoplay and --calib
const BALL_MASS := 0.1
const GRAVITY := 22.0
const BALL_LINEAR_DAMP := 0.05   # air drag, on top of Godot's project default
const AIR_DRAG := BALL_LINEAR_DAMP + 0.1  # both together, for the aim preview
const BALL_ANGULAR_DAMP := 0.2
const ROLL_DECEL := 1.7          # m/s^2 of rolling resistance while touching something (see _track_balls)
const FIELD_BOUNCE := 0.88       # ping-pong hops on the open floor
const FIELD_FRICTION := 0.15     # low, so a bounce keeps most of the forward speed
const GRID_BOUNCE := 0.45        # the grid is duller, so balls lose energy and drop into cups
const GRID_FRICTION := 0.6
const MIN_SPEED := 4.0           # speed along the arrow at 0% power
const MAX_SPEED := 12.0          # and at 100%
const MIN_TILT := 35.0           # degrees below level at 0% angle: flat and far
const MAX_TILT := 70.0           # and at 100%: almost straight down, bounces high
const OUT_Y := -1.5              # below this, a ball has fallen off the table
const REST_SPEED := 0.06
const REST_SPIN := 0.8
const REST_TIME := 0.3           # everything slower than REST_* for this long = the shot is over
const MAX_ROLL_TIME := 8.0       # a shot is cut off after this, to keep the tempo
# the pull of the cups: a ball that comes by low over the grid always ends up in a free one (see _pull_to_cup)
const PULL_H := 0.3              # a ball whose center gets below this over the grid is caught; higher ones fly on freely
const PULL := 10.0               # m/s^2
const PULL_CATCH := 2.0          # a faster ball rolls on, or every shot would end in the first row; not at the edges, though
const PULL_SPEED := 1.6          # it brings the ball to this speed toward the cup, slow enough to drop in
const PULL_HOP_AFTER := 0.35     # a ball held up this long (by a ball in the way) hops over to the free cup
const PULL_HOP_VY := 3.4         # for a cup 1 m away

# --- gimmicks ----------------------------------------------------------------
const BUMPER_R := 0.28
const BUMPER_H := 0.7
const BUMPER_KICK := 6.0         # minimum speed a bumper sends a ball away at
const BUMPER_POP := 4.5          # and how hard it pops it up
const WALL_LEN := 1.4
const WALL_T := 0.12
const WALL_H := 0.45
const SPIN_LEN := 1.8            # tip to tip
const SPIN_SPEED := 3.5          # rad/s, all the time
const SPIN_POP := 3.3
const TRAMP_R := 0.45
const TRAMP_H := 0.1
const TRAMP_VY := 9.0            # a ball touching a trampoline is launched up at least this fast
const RAMP_SIZE := Vector3(1.0, 0.38, 0.9)  # length (along its facing), height, width
const FAN_SIZE := Vector3(0.8, 0.9, 0.24)     # width, height, depth
const FAN_RANGE := 3.0           # how far the wind reaches
const FAN_WIND := 20.0           # m/s^2 right in front of it, fading to a quarter at the end
const WIND_LINE_GAP := 0.7       # between the streaks that show the wind
const STICKY_R := 0.6
const STICKY_H := 0.03
const STICKY_KEEP := 0.25        # how much speed is left after touching it
# In the air: each one stands on a thin pole, and the mouse places the foot of the pole. Balls mostly
# fly 0.5 to 1.5 m high over the floor in front of the grid, so that's where these are.
const POLE_R := 0.035
const BALLOON_R := 0.32
const RING_R := 0.55             # middle of the tube
const RING_TUBE := 0.05
const RING_BOOST := 1.4          # a ball going through leaves this much faster, straight along the ring
const RING_MIN_SPEED := 6.0
const MAGNET_R := 0.22
const MAGNET_RANGE := 1.7
const MAGNET_PULL := 13.0        # m/s^2 close to it, fading to 0. Less than GRAVITY, so no ball can hang there
const AIR_Y := {"balloon": 1.1, "ring": 1.15, "magnet": 1.3}   # middle of each one that floats
const FIELD_MIN_Y := 0.2         # wind and magnets leave lower balls alone, so none is pulled out of a cup
const GIMMICK_TYPES := ["bumper", "wall", "spinner", "trampoline", "ramp", "fan", "sticky", "balloon", "ring", "magnet"]
const GIMMICK_NAME := {"bumper": "バンパー", "wall": "かべ", "spinner": "回転羽", "trampoline": "ぽんぽこ台", "ramp": "ジャンプ台",
	"fan": "扇風機", "sticky": "ねばねば床", "balloon": "うきバンパー", "ring": "加速リング", "magnet": "じしゃく玉"}
const GIMMICK_DESC := {
	"bumper": "当たると勢いよく弾いて跳ね上げる",
	"wall": "ボールを反射する。回転できる",
	"spinner": "ずっとぐるぐる回って打ち返す",
	"trampoline": "乗ったボールを高く跳ね上げる",
	"ramp": "転がってきたボールを飛ばす。向きを変えられる",
	"fan": "前を飛ぶボールを風で流す。向きを変えられる",
	"sticky": "落ちたボールの勢いを止める",
	"balloon": "空中。当たるとどの向きにも強く弾く",
	"ring": "空中。くぐると輪の向きへ加速。向きを変えられる",
	"magnet": "空中。近くを飛ぶボールを引き寄せる",
}
const PLACE_MIN := Vector2(-TABLE_HALF_W + 0.35, GRID_Z0 + 0.35)  # gimmicks go anywhere on the floor
const PLACE_MAX := Vector2(TABLE_HALF_W - 0.35, -2.8)              # off the cells, but clear of the first bounce
const GIMMICK_SPACING := 1.0
const BLOCKED_COLOR := Color("ff2020")   # the preview where it can't be placed
const CHOICES := 3

# --- rules -------------------------------------------------------------------
const ROUNDS := 3
const SHOTS_PER_ROUND := 2
const GIFT_CHOICES := 3          # a miss lets the opponent pick one of this many random empty cells
enum { MISS_OUT, MISS_SHORT, MISS_OVERLAP, MISS_NOBOUNCE }
const MISS_TEXT := {MISS_OUT: "場外", MISS_SHORT: "とどかず", MISS_OVERLAP: "かぶり", MISS_NOBOUNCE: "ノーバウンド"}
const MISS_MARK_MSEC := 2500

# goal cards: each side holds one per round, face up. Reaching your own pays "pts"; if you
# don't but the opponent's balls do, they steal GOAL_STEAL of it. The last round pays more.
# "pts" follow how often the CPU finished each card in autoplay (corner 87%, diamond 10%).
const SQUARE_GOALS := {
	"far": {"name": "おく狙い", "desc": "奥の 2 段のどこかに 1 つ", "pts": 3},
	"corner": {"name": "すみっこ", "desc": "四隅のどこかに 1 つ", "pts": 3},
	"center": {"name": "ど真ん中", "desc": "真ん中のマスに 1 つ", "pts": 5},
	"gold": {"name": "おたから", "desc": "数字が 3 のマスに 2 つ", "pts": 6},
	"left": {"name": "ひだり固め", "desc": "左の 2 列に 3 つ", "pts": 6},
	"right": {"name": "みぎ固め", "desc": "右の 2 列に 3 つ", "pts": 6},
	"rim": {"name": "ふちどり", "desc": "外側のマスに 4 つ", "pts": 5},
	"keima": {"name": "桂馬とび", "desc": "2 マス先の 1 つ横に、計 2 つ", "pts": 5},
	"ends": {"name": "りょうはし", "desc": "同じ列か段の両端に 2 つ", "pts": 5},
	"row": {"name": "よこ三連", "desc": "横に 3 つ続ける", "pts": 6},
	"col": {"name": "たて三連", "desc": "縦に 3 つ続ける", "pts": 8},
	"slant": {"name": "ななめ", "desc": "斜めに 3 つ続ける", "pts": 8},
	"stones": {"name": "とびいし", "desc": "縦か横に 1 マスおきで 3 つ", "pts": 9},
	"hook": {"name": "カギ型", "desc": "L 字の形に 3 つ", "pts": 6},
	"vee": {"name": "ブイの字", "desc": "V 字の形に 3 つ", "pts": 7},
	"four": {"name": "リーチ", "desc": "縦か横に 4 つ続ける", "pts": 9},
	"square": {"name": "しかく", "desc": "2x2 の四角に 4 つ", "pts": 8},
	"tee": {"name": "ティーの字", "desc": "T 字の形に 4 つ", "pts": 7},
	"zigzag": {"name": "いなずま", "desc": "Z 字の形に 4 つ", "pts": 7},
	"diamond": {"name": "ダイヤ", "desc": "1 マスを囲む上下左右に 4 つ", "pts": 10},
}
## Cards that are a shape: one example each. Every turned and mirrored copy that fits on the
## board counts, except for the ones in GOAL_FIXED, which count only the way they are.
const SQUARE_SHAPES := {
	"keima": [Vector2i(0, 0), Vector2i(1, 2)],
	"ends": [Vector2i(0, 0), Vector2i(4, 0)],
	"row": [Vector2i(0, 0), Vector2i(1, 0), Vector2i(2, 0)],
	"col": [Vector2i(0, 0), Vector2i(0, 1), Vector2i(0, 2)],
	"slant": [Vector2i(0, 0), Vector2i(1, 1), Vector2i(2, 2)],
	"stones": [Vector2i(0, 0), Vector2i(2, 0), Vector2i(4, 0)],
	"hook": [Vector2i(0, 0), Vector2i(0, 1), Vector2i(1, 1)],
	"vee": [Vector2i(0, 0), Vector2i(1, 1), Vector2i(2, 0)],
	"four": [Vector2i(0, 0), Vector2i(1, 0), Vector2i(2, 0), Vector2i(3, 0)],
	"square": [Vector2i(0, 0), Vector2i(1, 0), Vector2i(0, 1), Vector2i(1, 1)],
	"tee": [Vector2i(0, 0), Vector2i(1, 0), Vector2i(2, 0), Vector2i(1, 1)],
	"zigzag": [Vector2i(0, 0), Vector2i(1, 0), Vector2i(1, 1), Vector2i(2, 1)],
	"diamond": [Vector2i(1, 0), Vector2i(0, 1), Vector2i(2, 1), Vector2i(1, 2)],
}
const GOAL_FIXED := ["row", "col"]
## The hex stage's own cards.
const HEX_GOALS := {
	"corner": {"name": "すみっこ", "desc": "四隅のどこかに 1 つ", "pts": 3},
	"center": {"name": "ど真ん中", "desc": "真ん中のマスに 1 つ", "pts": 5},
	"gold": {"name": "おたから", "desc": "数字が 3 のマスに 2 つ", "pts": 6},
	"rim": {"name": "ふちどり", "desc": "外側のマスに 4 つ", "pts": 4},
	"back": {"name": "おく固め", "desc": "各列の奥の 2 マスに、計 3 つ", "pts": 8},
	"wings": {"name": "りょうよく", "desc": "左端と右端の列に 1 つずつ", "pts": 4},
	"core": {"name": "なかの輪", "desc": "真ん中を囲む 6 マスに 3 つ", "pts": 8},
	"ends": {"name": "りょうはし", "desc": "長い列 (4 マス以上) の両端", "pts": 6},
	"hop": {"name": "はすむかい", "desc": "すき間をまたいだ先と 2 つ", "pts": 5},
	"line": {"name": "まっすぐ三連", "desc": "縦か斜めに 3 つ続ける", "pts": 7},
	"four": {"name": "リーチ", "desc": "縦か斜めに 4 つ続ける", "pts": 8},
	"stones": {"name": "とびいし", "desc": "まっすぐ 1 マスおきで 3 つ", "pts": 9},
	"triangle": {"name": "さんかく", "desc": "くっつき合う 3 つ", "pts": 6},
	"bend": {"name": "くの字", "desc": "ゆるく曲がった 3 つ", "pts": 6},
	"pinwheel": {"name": "かざぐるま", "desc": "1 マスを囲む 1 つおきの 3 つ", "pts": 7},
	"giant": {"name": "おおさんかく", "desc": "1 マスおきの三角に 3 つ", "pts": 9},
	"rhombus": {"name": "ひしがた", "desc": "ひし形に 4 つ", "pts": 7},
	"tripod": {"name": "みつまた", "desc": "真ん中から 3 方向に、計 4 つ", "pts": 7},
	"wave": {"name": "なみなみ", "desc": "ジグザグに 4 つ", "pts": 7},
	"petals": {"name": "はなびら", "desc": "1 マスを囲む 6 マスに 4 つ", "pts": 7},
}
## The same as SQUARE_SHAPES, but in slanted hex coordinates (see _from_axial): +x is the next
## column, half a cell nearer; +y is the next cell in the same column, nearer.
const HEX_SHAPES := {
	"hop": [Vector2i(0, 0), Vector2i(1, 1)],
	"line": [Vector2i(0, 0), Vector2i(0, 1), Vector2i(0, 2)],
	"four": [Vector2i(0, 0), Vector2i(0, 1), Vector2i(0, 2), Vector2i(0, 3)],
	"stones": [Vector2i(0, 0), Vector2i(0, 2), Vector2i(0, 4)],
	"triangle": [Vector2i(0, 0), Vector2i(1, 0), Vector2i(0, 1)],
	"bend": [Vector2i(0, 0), Vector2i(1, 0), Vector2i(1, 1)],
	"pinwheel": [Vector2i(1, 0), Vector2i(-1, 1), Vector2i(0, -1)],
	"giant": [Vector2i(0, 0), Vector2i(2, 0), Vector2i(0, 2)],
	"rhombus": [Vector2i(0, 0), Vector2i(1, 0), Vector2i(0, 1), Vector2i(1, 1)],
	"tripod": [Vector2i(0, 0), Vector2i(1, 0), Vector2i(-1, 1), Vector2i(0, -1)],
	"wave": [Vector2i(0, 0), Vector2i(1, 0), Vector2i(1, 1), Vector2i(2, 1)],
}
const HEX_AROUND := [Vector2i(1, 0), Vector2i(0, 1), Vector2i(-1, 1), Vector2i(-1, 0), Vector2i(0, -1), Vector2i(1, -1)]
const STAGES := {
	"square": {"name": "四角ステージ", "desc": "縦と横がまっすぐ揃った 5x5", "goals": SQUARE_GOALS, "shapes": SQUARE_SHAPES},
	"hex": {"name": "六角ステージ", "desc": "列が半マスずつずれた 23 マス", "goals": HEX_GOALS, "shapes": HEX_SHAPES},
}
const HEX_BINGO_MIN := 4         # the short lines at the corners of the hex stage are no BINGO
const GOAL_STEAL := 0.5
const GOAL_LAST_MULT := 2
# Cards that need more new balls than one side throws in a round are not offered. So round 1 has
# only the easy cards, and the bigger shapes come once balls have piled up.
const GOAL_MAX_NEED := SHOTS_PER_ROUND
const GOAL_NEVER := 99
const POP_MSEC := 700

# --- aiming ------------------------------------------------------------------
enum Aim { DIR, TILT, POWER }    # the steps of a throw, one click each
const GAUGE_SEC := 0.9           # a gauge swings from empty to full in this time, then back
const MAX_AIM_DEG := 35.0        # how far to the side a throw can point
const POWER_GAUGE := Rect2(440, 680, 400, 22)
const TILT_GAUGE := Rect2(776, 480, 164, 164)

# --- screen (1280x720) -------------------------------------------------------
# The two scores face each other at the top middle; each side's things are below its own end.
const COLUMN_W := 298.0          # the player's column at the left edge, the CPU's at the right
const COLUMN_X := [16.0, 966.0]  # by team
const GOAL_CARD_H := 104.0        # taller than the other cards: its last line is the progress
const BOARD_RECT := Rect2(250, 10, 780, 92)     # the scoreboard
const ROUNDS_RECT := Rect2(326, 120, 628, 34)   # the rounds, just below it
const SCORE_X := [548.0, 732.0]                 # middle of each score
const FACE_X := [296.0, 984.0]
const RULES_BUTTON := Rect2(1134, 670, 130, 36)
const RULES_BOX := Rect2(170, 74, 940, 584)
const AGAIN_BUTTON := Rect2(520, 470, 240, 50)
const PANEL_COLOR := Color(0.07, 0.08, 0.12, 0.9)
const GOLD := Color("ffe066")
const ZONE_COLOR := Color("2f8f7d")  # on a goal card's map: where balls count; GOLD = an example
const BANNER_MSEC := 1200        # the band that says whose turn it is
const SAY_MSEC := 3200           # how long a speech bubble stays
const GAIN_MSEC := 1600          # the "+5" under a score
## What the CPU says, one at random each time. The key is also when it is said (see _cpu_say).
const CPU_LINES := {
	"start": ["よろしくね！", "手加減しないよ！", "いい勝負にしよう！"],
	"goal": ["この札にしよう", "これ、いけそう", "札はこれで決まり"],
	"place": ["どこに置こうかな", "ここは邪魔かな？", "ふふ、置いちゃうよ"],
	"think": ["うーん…", "どこを狙おう…", "ちょっと待ってね", "よーし…", "集中、集中…"],
	"gift": ["ラッキー！", "ありがたくもらうね", "どこがいいかな"],
	"scored": ["やった！", "いい感じ！", "どうだ！"],
	"missed": ["あっ…", "しまった！", "うそでしょ…"],
	"hurt": ["うまい！", "やるね…", "それは痛い…"],
	"card": ["札、いただき！", "計画どおり！"],
	"card_lost": ["その札、やられた…", "うわ、取られた！"],
	"last": ["最終ラウンドだね", "ここからが本番！"],
	"win": ["わたしの勝ち！", "もう一戦やる？"],
	"lose": ["負けたー！もう一回！", "強いなあ…"],
	"draw": ["引き分けかあ", "決着つけよう！"],
}
const CPU_MOOD := {
	"gift": "happy", "scored": "happy", "card": "happy", "win": "happy", "start": "happy",
	"missed": "sad", "hurt": "sad", "card_lost": "sad", "lose": "sad",
}

# --- CPU ---------------------------------------------------------------------
const CPU_AIM_ERROR_DEG := 2.0
const CPU_POWER_ERROR := 0.03
const CPU_TILT := 0.29           # it always goes for this angle, which CALIB is measured at
# the CPU acts its moves out with its own cursor, wandering about like someone thinking
const CPU_HOLD_SEC := 0.15       # pause after each stopped gauge
const CPU_SKIP_CHANCE := 0.12    # how often it lets a gauge swing by once before stopping it
const CPU_REST := Vector2(3.0, -2.0)   # where its cursor comes in from
const MISS_GIFT_VALUE := 5.0
## Where a straight shot ends up, from --calib runs: [power, distance from the hand along
## the throw]. The CPU interpolates this to pick a power for a target distance.
const CALIB_THROWS := 12
const CALIB := [
	[0.2, 7.5], [0.4, 8.3], [0.5, 9.1], [0.65, 9.5], [0.75, 10.0], [0.8, 10.7], [0.87, 11.3],
]

var stage := "square"
var goal_cards: Dictionary = SQUARE_GOALS  # this stage's cards
var board_cells: Array[Vector2i] = []      # every cell of this stage (column, row), far ones first
var board_lines := []                      # every straight line of 2+ cells across the board: [[Vector2i]]
var values: Array = []           # by row * COLS + column, like every grid array; 0 where there is no cell
var state := State.PLACE
var game_id := 0                 # bumps on restart so stale coroutines stop
var round_i := 0
var turn_order: Array[int] = []
var turn_i := 0
var current_team := PLAYER
var shots_left := [0, 0]
var scores := [0, 0]             # lines on the board + goal_points
var goal_points := [0, 0]        # won with goal cards so far; unlike lines, never lost again
var goals := ["", ""]            # each side's card this round ("" = none)
var goal_choices: Array = []     # what the player can pick from right now
var goal_ways := {}              # card -> every way to do it: {"cells": [Vector2i], "n": balls needed there}
var lines := [[], []]
var board_grid: Array = []       # who owns each cell (-1 = empty), as of the last scoring; the goal cards show their progress on it
var gift_queue: Array[int] = []
var gift_cells: Array[Vector2i] = []       # the cells on offer for the gift being placed
var message := ""

## Every ball on the table, oldest first (the oldest ball in a cell keeps it):
## {"body": RigidBody3D, "team": int, "bounced": bool, "out": bool, "cup": Vector2i, "out_at": Vector3}
var balls: Array[Dictionary] = []
## Every gimmick: {"type": String, "team": int, "node": Node3D, "pos": Vector2 (x, z), "rot": float}
var gimmicks: Array[Dictionary] = []

var aim_step := Aim.DIR
var aim_dir := Vector2(0, -1)              # on the floor (x, z)
var aim_tilt := 0.0
var gauge_t := 0.0                         # how long the current gauge has been swinging, in swings
var mouse := Vector2.ZERO                  # on screen
var mouse_w := Vector2.ZERO                # the floor point under the mouse (x, z)
var aim_v := Vector3.ZERO                  # the throw as set so far (by the player or the CPU); zero = nobody is aiming
var aim_power := 0.0
var cpu_cursor := Vector2.INF              # the CPU's cursor on the floor (x, z); INF = hidden
var show_debug := false                    # F1: show a rough guess of the next bounces too
var miss_marks := []                       # [{pos: Vector3, team, reason, time}]
var pops := []                             # [{pos: Vector3, time}] where balls just dropped into cups

var choices: Array = []
var selected := 0
var ghost_rot := 0.0
var ghost: Node3D
var ghost_type := ""

var roll_time := 0.0
var rest_time := 0.0
var autoplay := false
var realtime := false
var calib := false
var mousebot := false                      # --mousebot: plays your side with fake mouse events (tests input)
var only_gimmicks: Array = []              # --gimmicks a,b,c: only offer these (for testing)
var shot_dir := ""                         # --shots <dir>: save screenshots there
var shot_n := 0
var shots_taken := 0
var font: Font
var bold: Font

var rules_open := false                    # the game stands still while the rules are shown
var shown_scores := [0.0, 0.0]             # what the scoreboard shows; runs after the real scores
var last_scores := [0, 0]                  # to notice when a score changes
var gains := [{}, {}]                      # by team: the last change, {"pts", "time"}
var banner := {}                           # {"text", "col", "time"}
var cpu_line := {}                         # {"key", "text", "time"}
var camera: Camera3D
var cam_zoom := 0.0                       # 0 = the whole table, 1 = close to the ball
var cam_focus := HAND                      # follows the ball softly
var hud: Control
var hand_ball: MeshInstance3D
var ball_mesh: SphereMesh
var team_mats: Array[StandardMaterial3D] = []
var cell_labels: Array[Label3D] = []
var grid_mesh_inst: MeshInstance3D
var grid_body: StaticBody3D
var grid_base: Node3D                      # the plain table around and under the grid


func _ready() -> void:
	var args := OS.get_cmdline_user_args()
	autoplay = "--autoplay" in args
	realtime = "--realtime" in args
	calib = "--calib" in args
	mousebot = "--mousebot" in args
	var si := args.find("--shots")
	if si >= 0 and si + 1 < args.size():
		shot_dir = args[si + 1]
		DirAccess.make_dir_recursive_absolute(shot_dir)
	var oi := args.find("--gimmicks")
	if oi >= 0 and oi + 1 < args.size():
		only_gimmicks = Array(args[oi + 1].split(",")).filter(func(g): return g in GIMMICK_TYPES)
	Engine.physics_ticks_per_second = PHYSICS_HZ
	Engine.max_physics_steps_per_frame = 16
	if (autoplay and not realtime) or calib:
		# time_scale stretches the physics step too, so tick more often to keep real-play physics
		Engine.time_scale = FAST
		Engine.physics_ticks_per_second = int(PHYSICS_HZ * FAST)
		Engine.max_physics_steps_per_frame = 128
	var sf := SystemFont.new()
	sf.font_names = PackedStringArray(["Yu Gothic UI", "Meiryo", "Hiragino Sans", "Noto Sans CJK JP", "sans-serif"])
	font = sf
	bold = sf.duplicate()
	(bold as SystemFont).font_weight = 700
	process_mode = Node.PROCESS_MODE_ALWAYS  # so the rules can be closed again; see _show_rules
	randomize()
	_build_world()
	var gi := args.find("--stage")
	if gi >= 0 and gi + 1 < args.size() and args[gi + 1] in STAGES:
		stage = args[gi + 1]
	_set_stage(stage)
	if calib:
		_run_calibration()
		return
	new_game()
	if mousebot:
		_run_mousebot()


## Clears the table and lets the player pick the stage for the next game.
func new_game() -> void:
	game_id += 1
	_show_rules(false)
	shown_scores = [0.0, 0.0]
	last_scores = [0, 0]
	gains = [{}, {}]
	banner = {}
	cpu_line = {}
	for b in balls:
		b.body.queue_free()
	balls.clear()
	for g in gimmicks:
		g.node.queue_free()
	gimmicks.clear()
	scores = [0, 0]
	goal_points = [0, 0]
	goals = ["", ""]
	lines = [[], []]
	board_grid.resize(COLS * ROWS)
	board_grid.fill(-1)
	shots_left = [ROUNDS * SHOTS_PER_ROUND, ROUNDS * SHOTS_PER_ROUND]
	gift_queue.clear()
	gift_cells.clear()
	shots_taken = 0
	aim_v = Vector3.ZERO
	cpu_cursor = Vector2.INF
	miss_marks.clear()
	pops.clear()
	round_i = 0
	message = ""
	_set_ghost("")
	if autoplay:
		start_round()
		return
	state = State.STAGE
	message = "遊ぶステージを選ぼう。"
	_cpu_say("start")


## Switches the board to a stage, with fresh cell values and its own goal cards.
func _set_stage(s: String) -> void:
	stage = s
	goal_cards = STAGES[stage].goals
	board_cells.clear()
	for k in COLS * ROWS:
		var c := Vector2i(k % COLS, k / COLS)
		if _on_board(c):
			board_cells.append(c)
	_find_lines()
	values.clear()
	values.resize(COLS * ROWS)
	values.fill(0)
	for c in board_cells:
		values[c.y * COLS + c.x] = [1, 1, 1, 2, 2, 3].pick_random()
	_build_grid_base()
	_paint_grid()
	_build_goal_ways()


## Who throws ball k of a round. Sides take turns going first.
func _thrower(r: int, k: int) -> int:
	return (r + k) % 2


func start_round() -> void:
	turn_order.clear()
	for k in SHOTS_PER_ROUND * 2:
		turn_order.append(_thrower(round_i, k))
	turn_i = -1
	choices = GIMMICK_TYPES.duplicate()
	choices.shuffle()
	choices.resize(CHOICES)
	if not only_gimmicks.is_empty():
		for i in CHOICES:
			choices[i] = only_gimmicks[(round_i + i) % only_gimmicks.size()]
	selected = 0
	_set_ghost("")
	goals = ["", ""]
	var last := round_i == ROUNDS - 1
	_show_banner("最終ラウンド　札の点 %d 倍！" % GOAL_LAST_MULT if last else "ラウンド %d　新しい札を引こう" % (round_i + 1), GOLD)
	if last:
		_cpu_say("last")
	# whoever is behind picks a goal card first
	var picker := CPU if scores[CPU] < scores[PLAYER] else PLAYER
	if autoplay:
		_cpu_pick_goal(picker)
		_cpu_pick_goal(1 - picker)
		state = State.WAIT
		var id := game_id
		await _cpu_place(PLAYER)
		await _cpu_place(CPU)
		if id == game_id:
			next_turn()
		return
	if picker == CPU:
		_cpu_pick_goal(CPU)
		if not last:
			_cpu_say("goal")
	goal_choices = _goal_options(PLAYER)
	if goal_choices.is_empty():
		_start_place()
		return
	state = State.GOAL
	message = "ラウンド %d：目的の札を 1 枚選ぼう。" % (round_i + 1)
	if goals[CPU] != "":
		message += "\nCPU は「%s」を選んだ！" % goal_cards[goals[CPU]].name


func _start_place() -> void:
	if goals[CPU] == "":
		_cpu_pick_goal(CPU)
		_cpu_say("goal")
	state = State.PLACE
	_set_ghost(choices[selected])
	message = "ラウンド %d：ギミックを 1 つ選んで、マスにかからない床に置こう。\n右クリック / ホイールで回転。赤い見本の所には置けない。" % (round_i + 1)


func next_turn() -> void:
	if state != State.WAIT:
		push_error("next_turn() called in state %s; ignored" % State.keys()[state])
		return
	turn_i += 1
	if turn_i >= turn_order.size():
		_end_round()
		return
	current_team = turn_order[turn_i]
	_show_banner("%sの番" % TEAM_NAME[current_team], TEAM_COLOR[current_team])
	if current_team == PLAYER and not autoplay:
		state = State.AIM
		_start_aim()
	else:
		_cpu_turn(current_team)


## Scores the goal cards, shows the result for a moment, then goes on.
func _end_round() -> void:
	var id := game_id
	var grid: Array = _occupancy().grid
	var notes := []
	for t in 2:
		if goals[t] == "":
			continue
		var title: String = goal_cards[goals[t]].name
		var won := _goal_winner(grid, t)
		if won == -1:
			notes.append("%sの「%s」は未達成" % [TEAM_NAME[t], title])
			continue
		var pts := _goal_points_for(t, won)
		goal_points[won] += pts
		_cpu_say("card" if won == CPU else "card_lost")
		if won == t:
			notes.append("%sが「%s」達成！ +%d" % [TEAM_NAME[t], title, pts])
		else:
			notes.append("%sが「%s」を横取り！ +%d" % [TEAM_NAME[won], title, pts])
	_update_scores()
	if not notes.is_empty():
		message = "\n".join(notes)
		_log("goals: %s | score %d - %d" % [" / ".join(notes), scores[0], scores[1]])
		_snap("goals")
		await _wait(2.5)
		if id != game_id:
			return
	round_i += 1
	if round_i >= ROUNDS:
		_game_over()
	else:
		start_round()


# --- goal cards --------------------------------------------------------------

## Per game, because one card depends on the cell values.
func _build_goal_ways() -> void:
	goal_ways.clear()
	_add_goal_zone("corner", 1, func(c: Vector2i): return c.x % (COLS - 1) == 0 and c.y % (ROWS - 1) == 0)
	_add_goal_zone("center", 1, func(c: Vector2i): return c == Vector2i(COLS / 2, ROWS / 2))
	_add_goal_zone("gold", 2, func(c: Vector2i): return values[c.y * COLS + c.x] == 3)
	# the last row of a column is one shorter in the moved columns of the hex stage
	_add_goal_zone("rim", 4, func(c: Vector2i): return c.x % (COLS - 1) == 0 or c.y == 0 or not _on_board(c + Vector2i(0, 1)))
	if stage == "hex":
		_add_goal_zone("back", 3, func(c: Vector2i): return c.y < 2)  # row 0 is the far edge
		goal_ways["core"] = [{"cells": _hex_around(Vector2i(COLS / 2, ROWS / 2)), "n": 3}]
		goal_ways["petals"] = []
		for c in board_cells:
			var ring := _hex_around(c)
			if ring.size() == HEX_AROUND.size():
				goal_ways["petals"].append({"cells": ring, "n": 4})
		goal_ways["wings"] = []
		for y in ROWS:
			for y2 in ROWS:
				goal_ways["wings"].append({"cells": [Vector2i(0, y), Vector2i(COLS - 1, y2)], "n": 2})
		goal_ways["ends"] = []
		for line in board_lines:
			if line.size() >= HEX_BINGO_MIN:
				goal_ways["ends"].append({"cells": [line[0], line[-1]], "n": 2})
	else:
		_add_goal_zone("far", 1, func(c: Vector2i): return c.y < 2)  # row 0 is the far edge
		_add_goal_zone("left", 3, func(c: Vector2i): return c.x < 2)
		_add_goal_zone("right", 3, func(c: Vector2i): return c.x >= COLS - 2)
	var shapes: Dictionary = STAGES[stage].shapes
	for goal in shapes:
		goal_ways[goal] = _shape_ways(shapes[goal], goal in GOAL_FIXED)


## A card done with any n balls inside a zone.
func _add_goal_zone(goal: String, n: int, inside: Callable) -> void:
	goal_ways[goal] = [{"cells": board_cells.filter(inside), "n": n}]


## Every place on the board where a shape fits, turned and mirrored too unless fixed.
func _shape_ways(shape: Array, fixed: bool) -> Array:
	var ways := []
	var seen := {}
	var hex := stage == "hex"
	var turns := 6 if hex else 4
	for turn in (1 if fixed else turns * 2):
		var turned := []
		for c: Vector2i in shape:
			if turn >= turns:
				c = Vector2i(c.y, c.x) if hex else Vector2i(-c.x, c.y)
			for k in turn % turns:
				c = Vector2i(-c.y, c.x + c.y) if hex else Vector2i(-c.y, c.x)
			turned.append(c)
		for at in board_cells:  # where the shape's first cell goes
			var cells := []
			for c: Vector2i in turned:
				c -= turned[0]
				cells.append(_from_axial(_to_axial(at) + c) if hex else at + c)
			if not cells.all(_on_board):
				continue
			cells.sort()
			if not seen.has(cells):
				seen[cells] = true
				ways.append({"cells": cells, "n": cells.size()})
	return ways


## How many more balls team t needs for this card (0 = done, GOAL_NEVER = blocked).
func _goal_need(goal: String, grid: Array, t: int) -> int:
	return _goal_progress(goal, grid, t).need


## The way team t is closest to finishing: "need" more balls (as in _goal_need) of "n",
## and the "cells" of the balls that already count for it.
func _goal_progress(goal: String, grid: Array, t: int) -> Dictionary:
	var best := GOAL_NEVER
	var best_way := {}
	for way in goal_ways[goal]:
		var own := 0
		var free := 0
		for c in way.cells:
			var k: int = grid[c.y * COLS + c.x]
			if k == t:
				own += 1
			elif k == -1:
				free += 1
		if own + free >= way.n and maxi(way.n - own, 0) < best:
			best = maxi(way.n - own, 0)
			best_way = way
	var cells: Array = best_way.get("cells", []).filter(func(c: Vector2i): return grid[c.y * COLS + c.x] == t)
	return {"need": best, "n": goal_ways[goal][0].n, "cells": cells}


## Who gets the points of team t's card on this board: t, the opponent (a steal) or -1.
func _goal_winner(grid: Array, t: int) -> int:
	for k in [t, 1 - t]:
		if _goal_need(goals[t], grid, k) == 0:
			return k
	return -1


func _goal_value(goal: String) -> int:
	return goal_cards[goal].pts * (GOAL_LAST_MULT if round_i == ROUNDS - 1 else 1)


func _goal_points_for(t: int, winner: int) -> int:
	var pts := _goal_value(goals[t])
	return pts if winner == t else int(pts * GOAL_STEAL)


## Cards team t can pick: nobody has it done already, and it is within reach.
## CHOICES of them at random, and never the card the other side holds.
func _goal_options(t: int) -> Array:
	var grid: Array = _occupancy().grid
	var out := []
	for g in goal_cards:
		var need := _goal_need(g, grid, t)
		if g != goals[1 - t] and need > 0 and need <= GOAL_MAX_NEED and _goal_need(g, grid, 1 - t) > 0:
			out.append(g)
	out.shuffle()
	return out.slice(0, CHOICES)


func _cpu_pick_goal(t: int) -> void:
	var grid: Array = _occupancy().grid
	var best := 0.0
	for g in _goal_options(t):
		var val: float = goal_cards[g].pts * pow(0.5, _goal_need(g, grid, t)) + randf()
		if val > best:
			best = val
			goals[t] = g
	_log("%s picks goal %s" % [TEAM_NAME[t], goals[t] if goals[t] != "" else "-"])


# --- turn flow ---------------------------------------------------------------

func _launch(v: Vector3, t: int) -> void:
	_spawn_ball(HAND, v, t, false)
	cam_focus = HAND
	shots_left[t] -= 1
	shots_taken += 1
	roll_time = 0.0
	rest_time = 0.0
	miss_marks.clear()
	aim_v = Vector3.ZERO
	message = ""
	state = State.ROLLING


func _spawn_ball(p: Vector3, v: Vector3, t: int, bounced: bool) -> Dictionary:
	var body := RigidBody3D.new()
	body.mass = BALL_MASS
	body.gravity_scale = GRAVITY / 9.8
	body.continuous_cd = true
	body.linear_damp = BALL_LINEAR_DAMP
	body.angular_damp = BALL_ANGULAR_DAMP
	body.contact_monitor = true
	body.max_contacts_reported = 4
	var mat := PhysicsMaterial.new()
	mat.bounce = 0.0
	mat.friction = 1.0
	body.physics_material_override = mat
	var cs := CollisionShape3D.new()
	var sp := SphereShape3D.new()
	sp.radius = BALL_R
	cs.shape = sp
	body.add_child(cs)
	var mi := MeshInstance3D.new()
	mi.mesh = ball_mesh
	mi.material_override = team_mats[t]
	body.add_child(mi)
	add_child(body)
	body.global_position = p
	body.linear_velocity = v
	var b := {"body": body, "team": t, "bounced": bounced, "out": false, "cup": Vector2i(-1, -1), "out_at": Vector3.ZERO,
		"pulled": false, "stuck": 0.0, "hop": 0.0, "hops": 0, "rising": false, "last": p}
	body.body_entered.connect(_on_ball_hit.bind(b))
	balls.append(b)
	return b


## Contact effects: gimmicks kick the ball, and touching the floor counts as the bounce
## a ball needs before a cup counts. Wind, magnets and rings work without contact: see _apply_fields.
func _on_ball_hit(other: Node, b: Dictionary) -> void:
	var body: RigidBody3D = b.body
	if not is_instance_valid(body):
		return
	if other.has_meta("floor"):
		b.bounced = true
		return
	if not other.has_meta("gimmick"):
		return
	var v := body.linear_velocity
	match String(other.get_meta("gimmick")):
		"bumper":
			var d := body.global_position - (other as Node3D).global_position
			d.y = 0.0
			var n := d.normalized() if d.length() > 0.001 else Vector3.BACK
			var vn := v.dot(n)
			v = v - n * vn + n * maxf(absf(vn), BUMPER_KICK)
			v.y = maxf(v.y, BUMPER_POP)
		"trampoline":
			v.y = maxf(absf(v.y), TRAMP_VY)
		"spinner":
			v.y = maxf(v.y, SPIN_POP)
		"sticky":
			v *= STICKY_KEEP
			body.angular_velocity *= STICKY_KEEP
		"balloon":
			var n := (body.global_position - _air_center(other)).normalized()
			var vn := v.dot(n)
			v += n * (maxf(absf(vn), BUMPER_KICK) - vn)
		_:
			return
	body.linear_velocity = v


## The middle of a gimmick that floats on a pole.
func _air_center(node: Node3D) -> Vector3:
	return node.global_position + Vector3(0, AIR_Y[node.get_meta("gimmick")], 0)


## Gimmicks that work without touching the ball: the fan's wind, the magnet's pull, and the ring.
func _apply_fields(delta: float) -> void:
	for b in balls:
		var body: RigidBody3D = b.body
		if b.out:
			continue
		var p := body.global_position
		var from: Vector3 = b.last
		b.last = p
		if p.y < FIELD_MIN_Y:
			continue
		for g in gimmicks:
			var node: Node3D = g.node
			var ahead := -node.global_basis.z
			match String(g.type):
				"fan":
					var d := p - node.global_position
					var far := d.dot(ahead)
					if far > 0.0 and far < FAN_RANGE and absf(d.dot(node.global_basis.x)) < FAN_SIZE.x * 0.5 + BALL_R and d.y < FAN_SIZE.y + BALL_R:
						body.linear_velocity += ahead * FAN_WIND * lerpf(1.0, 0.25, far / FAN_RANGE) * delta
				"magnet":
					var d := _air_center(node) - p
					if d.length() < MAGNET_RANGE:
						body.linear_velocity += d.normalized() * MAGNET_PULL * (1.0 - d.length() / MAGNET_RANGE) * delta
				"ring":
					var c := _air_center(node)
					var side0 := (from - c).dot(ahead)
					var side1 := (p - c).dot(ahead)
					if (side0 < 0.0) == (side1 < 0.0):
						continue
					if from.lerp(p, side0 / (side0 - side1)).distance_to(c) > RING_R:
						continue
					var v := body.linear_velocity
					var out := ahead * signf(side1 - side0) * maxf(Vector2(v.x, v.z).length() * RING_BOOST, RING_MIN_SPEED)
					body.linear_velocity = Vector3(out.x, v.y, out.z)


func _physics_process(delta: float) -> void:
	if get_tree().paused:
		return
	for g in gimmicks:
		if g.type == "spinner":
			(g.node as Node3D).rotate_y(SPIN_SPEED * delta)
	if state != State.ROLLING:
		return
	roll_time += delta
	_apply_fields(delta)
	var done := _track_balls(delta)
	# a ball on its way to a cup gets some more time to arrive
	var limit := MAX_ROLL_TIME * (1.5 if balls.any(func(b): return b.pulled and not b.out) else 1.0)
	if done or roll_time > limit:
		if not done:
			for b in balls:
				var body: RigidBody3D = b.body
				if not b.out and body.linear_velocity.length() > REST_SPEED:
					_log("  still moving at cutoff: %s v=%s" % [body.global_position, body.linear_velocity])
		_resolve()


## Follows every ball: falling off, dropping into cups. Returns true once all are at rest.
func _track_balls(delta: float) -> bool:
	var moving := false
	var held := {}  # cups with a ball in them; the oldest ball keeps its cup
	for b in balls:
		if not b.out:
			var c := _cup_of(b.body.global_position)
			b.seated = c.x >= 0 and not held.has(c)
			if b.seated:
				held[c] = true
	for b in balls:
		var body: RigidBody3D = b.body
		if b.out:
			continue
		var p := body.global_position
		if _pull_to_cup(b, held, delta):
			moving = true
		else:
			_roll_slower(body, delta)
		if p.y < OUT_Y:
			b.out = true
			body.freeze = true
			body.visible = false
			continue
		if p.y < -0.2 and _cell_of(p).x < 0:
			# below the table top and not in a cup: it went over the edge
			if b.out_at == Vector3.ZERO:
				b.out_at = Vector3(clampf(p.x, -TABLE_HALF_W + 0.15, TABLE_HALF_W - 0.15), 0.0, clampf(p.z, GRID_Z0 + 0.15, TABLE_NEAR - 0.15))
		var c := _cup_of(p)
		if c != b.cup:
			b.cup = c
			if c.x >= 0:
				pops.append({"pos": _cell_center3(c), "time": Time.get_ticks_msec()})
		if p.y > -0.5 and (body.linear_velocity.length() > REST_SPEED or body.angular_velocity.length() > REST_SPIN) and not body.sleeping:
			moving = true
	if moving or roll_time < 0.5:
		rest_time = 0.0
		return false
	rest_time += delta
	return rest_time >= REST_TIME


## Rolling resistance: Jolt has none, so a sphere would roll forever. Slow the roll
## (and the spin with it, or friction would speed the ball back up).
func _roll_slower(body: RigidBody3D, delta: float) -> void:
	if body.get_contact_count() == 0 or absf(body.linear_velocity.y) >= 0.5:
		return
	var v := body.linear_velocity
	var sp := Vector2(v.x, v.z).length()
	if sp > 0.0:
		var k := maxf(sp - ROLL_DECEL * delta, 0.0) / sp
		body.linear_velocity = Vector3(v.x * k, v.y, v.z * k)
		body.angular_velocity *= k


## Over the cells (or the bits between them and the straight edges), not just the table.
func _on_grid(p: Vector3) -> bool:
	return absf(p.x) < _grid_half_w() and p.z > GRID_Z0 and p.z < GRID_Z1


## Steers a ball that came by low over the grid into the nearest free cup, also when it has just
## rolled off the side of the grid. Returns true while the ball still has to get there.
func _pull_to_cup(b: Dictionary, held: Dictionary, delta: float) -> bool:
	var body: RigidBody3D = b.body
	var p := body.global_position
	if b.seated or p.y < -CUP_D:
		b.pulled = false
		b.stuck = 0.0
		b.hop = 0.0
		b.hops = 0
		b.rising = false
		return false
	if p.y < PULL_H and _on_grid(p):
		b.pulled = true
	if not b.pulled:
		return false
	var to := Vector2.INF
	for c in board_cells:
		if not held.has(c):
			var cc := _cell_center3(c)
			var d := Vector2(cc.x - p.x, cc.z - p.z)
			if d.length_squared() < to.length_squared():
				to = d
	if to == Vector2.INF:
		return false  # every cup is taken
	b.hop -= delta
	if b.hop > 0.0:
		return true
	var v := body.linear_velocity
	var flat := Vector2(v.x, v.z)
	if b.rising:  # out of the shared cup: now across to the free one
		b.rising = false
		b.hop = maxf(2.0 * v.y / GRAVITY, 0.12)
		flat = to / b.hop
		body.linear_velocity = Vector3(flat.x, v.y, flat.y)
		return true
	var next := p + Vector3(flat.x, 0.0, flat.y).normalized() * CELL
	if flat.length() > PULL_CATCH and _on_grid(next):
		_roll_slower(body, delta)
		return true
	b.stuck += delta
	if b.stuck > PULL_HOP_AFTER and flat.length() < PULL_SPEED * 0.5 and body.get_contact_count() > 0:
		# higher with every try, in case something is still in the way
		var up := PULL_HOP_VY * sqrt(maxf(to.length(), 0.5)) * (1.0 + 0.3 * mini(b.hops, 4))
		b.hops += 1
		var air := 2.0 * up / GRAVITY
		body.angular_velocity = Vector3.ZERO
		b.stuck = 0.0
		b.rising = p.y < _funnel_h(CUP_R) + BALL_R  # down in a cup: straight up first, past its wall
		if b.rising:
			body.linear_velocity = Vector3(0.0, up, 0.0)
			b.hop = 1.2 * (_funnel_h(CUP_R) + BALL_R - p.y) / up
			return true
		flat = to / air
		body.linear_velocity = Vector3(flat.x, up, flat.y)
		b.hop = air
		return true
	flat = flat.move_toward(to.normalized() * PULL_SPEED, PULL * delta)
	if p.z < GRID_Z0 + BALL_R:
		flat.y = maxf(flat.y, 0.0)  # there is nothing behind the far edge to roll back from
	body.linear_velocity = Vector3(flat.x, v.y, flat.y)
	if body.get_contact_count() > 0:
		body.angular_velocity = Vector3(flat.y, 0.0, -flat.x) / BALL_R  # rolling, or friction works against the pull
	return true


func _resolve() -> void:
	state = State.WAIT  # stop the physics loop from resolving this shot again
	var occ := _occupancy()
	var misses: Array = occ.misses.duplicate()
	misses.sort()
	misses.reverse()  # remove from the back so earlier indices stay valid
	var notes := []
	miss_marks.clear()
	var balls_lost_by_cpu := false
	for i in misses:
		var b: Dictionary = balls[i]
		var loser: int = b.team
		balls_lost_by_cpu = balls_lost_by_cpu or loser == CPU
		var reason: int = occ.reasons[i]
		gift_queue.append(1 - loser)
		notes.append("%sのボールが%s → %sにボーナス配置！" % [TEAM_NAME[loser], MISS_TEXT[reason], TEAM_NAME[1 - loser]])
		var at: Vector3 = b.out_at if reason == MISS_OUT else (b.body as Node3D).global_position
		miss_marks.append({"pos": at, "team": loser, "reason": reason, "time": Time.get_ticks_msec()})
		(b.body as Node).queue_free()
		balls.remove_at(i)
	var before: Array = scores.duplicate()
	_update_scores()
	if not misses.is_empty():
		_cpu_say("missed" if balls_lost_by_cpu else "gift")
	elif scores[current_team] > before[current_team]:
		_cpu_say("scored" if current_team == CPU else "hurt")
	message = "\n".join(notes)
	_log("shot by %s (%.1fs) -> %s | score %d - %d" % [TEAM_NAME[current_team], roll_time, message if message else "in", scores[0], scores[1]])
	_snap("resolve")
	_process_gifts()


func _process_gifts() -> void:
	var id := game_id
	while not gift_queue.is_empty():
		var t: int = gift_queue.pop_front()
		gift_cells = _empty_cells()
		if gift_cells.is_empty():
			continue
		gift_cells.shuffle()
		gift_cells.resize(mini(GIFT_CHOICES, gift_cells.size()))
		if t == PLAYER and not autoplay:
			state = State.GIFT
			message += "\n光っているマスから 1 つ選んで、クリックでボールを置こう"
			return  # _unhandled_input resumes this after the click
		state = State.WAIT
		message += "\n%sがボーナスのボールを置くよ..." % TEAM_NAME[t]
		var c := _best_gift_cell(t)
		if not await _cpu_consider(c):
			return
		_place_gift(c, t)
	state = State.WAIT
	await _wait(0.7)  # let the gift balls settle and the player see the board
	if id != game_id:
		return
	_update_scores()
	next_turn()


func _place_gift(c: Vector2i, t: int) -> void:
	gift_cells.clear()
	# dropped into the cup from just above, so it settles there by itself
	_spawn_ball(_cell_center3(c) + Vector3(0, 0.15, 0), Vector3.ZERO, t, true)
	# count it right away, even before it has landed
	var grid: Array = _occupancy().grid
	grid[c.y * COLS + c.x] = t
	_score_grid(grid)
	_log("gift to %s at %s | score %d - %d" % [TEAM_NAME[t], c, scores[0], scores[1]])


func _game_over() -> void:
	state = State.OVER
	var result := "引き分け"
	if scores[PLAYER] > scores[CPU]:
		result = "あなたの勝ち！"
	elif scores[CPU] > scores[PLAYER]:
		result = "CPU の勝ち…"
	message = result
	_cpu_say("win" if scores[CPU] > scores[PLAYER] else ("lose" if scores[PLAYER] > scores[CPU] else "draw"))
	_log("GAME OVER %s  %d - %d" % [result, scores[PLAYER], scores[CPU]])
	_log("shots_left=%s shots_taken=%d" % [shots_left, shots_taken])
	if shots_left != [0, 0]:
		push_error("game ended with balls left: %s" % [shots_left])
	_snap("over")
	if autoplay or mousebot:
		for n in get_children():
			if n.has_meta("gimmick"):
				_log("  node %s %s at %s visible=%s ghost=%s" % [n.get_class(), n.get_meta("gimmick"), n.position, n.visible, n == ghost])
	if autoplay:
		await _wait(0.5)
		get_tree().quit()


func _update_scores() -> void:
	_score_grid(_occupancy().grid)


func _score_grid(grid: Array) -> void:
	board_grid = grid
	for t in 2:
		var r := _score_lines(grid, t)
		scores[t] = r.total + goal_points[t]
		lines[t] = r.lines


## Which team owns each cell (-1 = empty) and which balls missed, with why:
##   MISS_OUT       fell off the table
##   MISS_SHORT     stopped on the table but not on the grid
##   MISS_OVERLAP   stopped in a cell an older ball already holds (first come keeps it); only when
##                  every cup is taken, because _pull_to_cup finds a free one otherwise
##   MISS_NOBOUNCE  reached the grid without touching the floor first
func _occupancy() -> Dictionary:
	var grid := []
	grid.resize(COLS * ROWS)
	grid.fill(-1)
	var holder := []
	holder.resize(COLS * ROWS)
	holder.fill(-1)
	var misses: Array[int] = []
	var reasons := {}
	for i in balls.size():
		var b: Dictionary = balls[i]
		var p: Vector3 = (b.body as Node3D).global_position
		if b.out or p.y < -0.5 or (b.out_at != Vector3.ZERO and _cell_of(p).x < 0):
			misses.append(i)
			reasons[i] = MISS_OUT
			continue
		var c := _cell_of(p)
		if c.x < 0:
			misses.append(i)
			reasons[i] = MISS_SHORT
			continue
		if not b.bounced:
			misses.append(i)
			reasons[i] = MISS_NOBOUNCE
			continue
		var k := c.y * COLS + c.x
		if holder[k] == -1:
			holder[k] = i
			grid[k] = b.team
		else:
			misses.append(i)
			reasons[i] = MISS_OVERLAP
	return {"grid": grid, "misses": misses, "reasons": reasons}


func _empty_cells() -> Array[Vector2i]:
	var grid: Array = _occupancy().grid
	var out: Array[Vector2i] = []
	for c in board_cells:
		if grid[c.y * COLS + c.x] == -1:
			out.append(c)
	return out


func _score_lines(grid: Array, t: int) -> Dictionary:
	return BoardSim.score_lines(grid, values, COLS, board_lines, t, HEX_BINGO_MIN if stage == "hex" else 2)


## The cup a ball is sitting down in, if any.
func _cup_of(p: Vector3) -> Vector2i:
	var c := _cell_of(p)
	if c.x < 0 or p.y > _funnel_h(CUP_R) + BALL_R - 0.06:
		return Vector2i(-1, -1)
	var cc := _cell_center3(c)
	if Vector2(p.x - cc.x, p.z - cc.z).length() > CUP_R:
		return Vector2i(-1, -1)
	return c


# --- board shape -------------------------------------------------------------
# Cells are (column, row) on both stages, row 0 at the far edge. On the hex stage the odd columns
# sit half a cell nearer and have one row less, so the board keeps a straight far and near edge.

func _on_board(c: Vector2i) -> bool:
	return c.x >= 0 and c.x < COLS and c.y >= 0 and c.y < ROWS - _hex_shift(c.x)


## 1 for a column that is moved by half a cell, else 0.
func _hex_shift(x: int) -> int:
	return posmod(x, 2) if stage == "hex" else 0


func _cell_center3(c: Vector2i) -> Vector3:
	var pitch := HEX_PITCH * CELL if stage == "hex" else CELL
	return Vector3((c.x - (COLS - 1) * 0.5) * pitch, 0.0, GRID_Z0 + (c.y + 0.5 + _hex_shift(c.x) * 0.5) * CELL)


## The cell under a point, or (-1, -1).
func _cell_of(p: Vector3) -> Vector2i:
	if stage != "hex":
		var l := Vector2(p.x + COLS * CELL * 0.5, p.z - GRID_Z0) / CELL
		var c := Vector2i(floori(l.x), floori(l.y))
		return c if _on_board(c) else Vector2i(-1, -1)
	# hex cells: the nearest center, which is in one of the two columns around the point
	var left := floori(p.x / (HEX_PITCH * CELL) + (COLS - 1) * 0.5)
	var best := Vector2i(-1, -1)
	var best_d := INF
	for x in [left, left + 1]:
		var c := Vector2i(x, roundi((p.z - GRID_Z0) / CELL - 0.5 - _hex_shift(x) * 0.5))
		var at := _cell_center3(c)
		var d := Vector2(p.x - at.x, p.z - at.z).length_squared()
		if d < best_d:
			best_d = d
			best = c
	return best if _on_board(best) else Vector2i(-1, -1)


## The corners of a cell around its center on the floor (x, z), scaled by k.
func _cell_corners(k := 1.0) -> PackedVector2Array:
	var pts := PackedVector2Array()
	if stage == "hex":
		for i in 6:
			pts.append(Vector2.from_angle(TAU * i / 6.0) * HEX_SIDE * CELL * k)
	else:
		for q in [Vector2(-1, -1), Vector2(1, -1), Vector2(1, 1), Vector2(-1, 1)]:
			pts.append(q * CELL * 0.5 * k)
	return pts


## Half the width of the whole grid.
func _grid_half_w() -> float:
	return ((COLS - 1) * 0.5 * HEX_PITCH + HEX_SIDE if stage == "hex" else COLS * 0.5) * CELL


## Slanted hex coordinates, where a step in any of the six directions is the same everywhere
## (HEX_AROUND), unlike in (column, row).
func _to_axial(c: Vector2i) -> Vector2i:
	return Vector2i(c.x, c.y - (c.x - posmod(c.x, 2)) / 2)


func _from_axial(a: Vector2i) -> Vector2i:
	return Vector2i(a.x, a.y + (a.x - posmod(a.x, 2)) / 2)


## The cells touching a hex cell, as far as they are on the board.
func _hex_around(c: Vector2i) -> Array:
	return HEX_AROUND.map(func(d: Vector2i): return _from_axial(_to_axial(c) + d)).filter(_on_board)


## Fills board_lines: rows and columns, or columns and both slants on the hex stage.
func _find_lines() -> void:
	board_lines.clear()
	var hex := stage == "hex"
	for d: Vector2i in ([Vector2i(0, 1), Vector2i(1, 0), Vector2i(1, -1)] if hex else [Vector2i(1, 0), Vector2i(0, 1)]):
		var step := func(c: Vector2i, by: Vector2i) -> Vector2i:
			return _from_axial(_to_axial(c) + by) if hex else c + by
		for start in board_cells:
			if _on_board(step.call(start, -d)):
				continue  # not where the line begins
			var line := []
			var c := start
			while _on_board(c):
				line.append(c)
				c = step.call(c, d)
			if line.size() >= 2:
				board_lines.append(line)


# --- CPU ---------------------------------------------------------------------
# Real physics can't be replayed ahead of time, so the CPU picks a cell it wants, aims
# straight at it and picks the power from a measured table (CALIB). Its hand shakes a bit.

func _cpu_turn(t: int) -> void:
	state = State.CPU_THINK
	message = "%sの番：考え中..." % TEAM_NAME[t]
	if t == CPU:
		_cpu_say("think")
	var target := _cpu_pick_target(t)
	var aim := _cpu_aim_at(target)
	var power := clampf(aim.y + randf_range(-CPU_POWER_ERROR, CPU_POWER_ERROR), 0.0, 1.0)
	var tilt := CPU_TILT + randf_range(-CPU_POWER_ERROR, CPU_POWER_ERROR)
	var angle := aim.x + deg_to_rad(randf_range(-CPU_AIM_ERROR_DEG, CPU_AIM_ERROR_DEG))
	_log("%s aims at %s with %d%%" % [TEAM_NAME[t], target, roundi(power * 100.0)])
	# act it out: look over a few cells, settle on the target, then stop both gauges
	var hand := Vector2(HAND.x, HAND.z)
	var dir := Vector2(0, -1).rotated(angle)
	var spots: Array[Vector2] = []
	for c in _empty_cells():
		spots.append(Vector2(_cell_center3(c).x, _cell_center3(c).z))
	aim_step = Aim.DIR
	_cpu_enter()
	if not await _cpu_wander(spots, hand + dir * randf_range(5.0, 9.0), func(): _set_aim((cpu_cursor - hand).normalized(), 0.0, 0.0)):
		return
	message = "%sの番：%d列目を狙ってる！" % [TEAM_NAME[t], target.x + 1]
	aim_step = Aim.TILT
	var swings := tilt + (2.0 if randf() < CPU_SKIP_CHANCE else 0.0)
	if not await _animate(swings * GAUGE_SEC, func(k): _set_aim(dir, pingpong(k * swings, 1.0), 0.0), false):
		return
	if not await _animate(CPU_HOLD_SEC, func(_k): pass):
		return
	aim_step = Aim.POWER
	swings = power + (2.0 if randf() < CPU_SKIP_CHANCE else 0.0)
	if not await _animate(swings * GAUGE_SEC, func(k): _set_aim(dir, tilt, pingpong(k * swings, 1.0)), false):
		return
	_snap("cpu_aim")
	if not await _animate(CPU_HOLD_SEC, func(_k): pass):
		return
	cpu_cursor = Vector2.INF
	_launch(aim_v, t)
	if shot_dir != "":
		await _wait(0.7)
		_snap("flight")
		await _wait(1.3)
		_snap("landing")


## The throw that should reach a cell: (angle from straight ahead, power).
func _cpu_aim_at(c: Vector2i) -> Vector2:
	var to := Vector2(_cell_center3(c).x - HAND.x, _cell_center3(c).z - HAND.z)
	return Vector2(Vector2(0, -1).angle_to(to), _power_for_distance(to.length()))


## The CPU's cursor comes in from somewhere at the side.
func _cpu_enter() -> void:
	cpu_cursor = CPU_REST + Vector2(randf_range(-0.8, 0.3), randf_range(-3.0, 2.0))


## Moves the CPU's cursor to `to`, but the way a person who is still thinking would: it looks
## at some of the spots first, in no fixed order or rhythm, and corrects itself at the end.
## on_move runs after every move, on_stop whenever it halts at a spot.
func _cpu_wander(spots: Array[Vector2], to: Vector2, on_move: Callable, on_stop := Callable()) -> bool:
	for n in randi_range(1, 3):
		if not spots.is_empty():
			var near := Vector2(randf_range(-0.4, 0.4), randf_range(-0.4, 0.4))
			if not await _cpu_glide(spots.pick_random() + near, on_move):
				return false
		if on_stop.is_valid():
			on_stop.call()
		if randf() < 0.75 and not await _cpu_ponder(randf_range(0.05, 0.45), on_move):
			return false
	if not await _cpu_glide(to + Vector2(randf_range(-0.6, 0.6), randf_range(-0.6, 0.6)), on_move):
		return false
	if not await _cpu_ponder(randf_range(0.05, 0.3), on_move):
		return false
	return await _cpu_glide(to, on_move)


## One move of the cursor along a slightly bent path, at a slightly different speed each time.
func _cpu_glide(to: Vector2, on_move: Callable) -> bool:
	var from := cpu_cursor
	var bend := (from + to) * 0.5 + (to - from).orthogonal() * randf_range(-0.3, 0.3)
	var step := func(k: float) -> void:
		cpu_cursor = from.lerp(bend, k).lerp(bend.lerp(to, k), k)
		on_move.call()
	return await _animate(0.15 + from.distance_to(to) * randf_range(0.04, 0.1), step)


## The cursor stays about where it is, but not quite still.
func _cpu_ponder(sec: float, on_move: Callable) -> bool:
	var at := cpu_cursor
	var size := randf_range(0.05, 0.25)
	var a := randf() * TAU
	var b := randf() * TAU
	var step := func(k: float) -> void:
		cpu_cursor = at + size * Vector2(sin(a + k * sec * 6.0) - sin(a), sin(b + k * sec * 4.3) - sin(b))
		on_move.call()
	return await _animate(sec, step, false)


## Runs step(0..1) every frame for sec seconds, eased or at an even speed. Returns false if
## the game was restarted meanwhile. Fast autoplay jumps straight to the end.
func _animate(sec: float, step: Callable, eased := true) -> bool:
	if autoplay and not realtime:
		step.call(1.0)
		return true
	var id := game_id
	var t := 0.0
	while t < 1.0:
		await get_tree().process_frame
		if id != game_id:
			return false
		if get_tree().paused:
			continue
		t = minf(t + get_process_delta_time() / maxf(sec, 0.001), 1.0)
		step.call(smoothstep(0.0, 1.0, t) if eased else t)
	return true


func _cpu_pick_target(t: int) -> Vector2i:
	var grid: Array = _occupancy().grid
	var scored := []
	for c in _empty_cells():
		var g := grid.duplicate()
		g[c.y * COLS + c.x] = t
		var val := _board_value(g, t)
		# gimmicks near the straight path make it risky
		var a := Vector2(HAND.x, HAND.z)
		var b := Vector2(_cell_center3(c).x, _cell_center3(c).z)
		for gm in gimmicks:
			var q := Geometry2D.get_closest_point_to_segment(gm.pos, a, b)
			if q.distance_to(gm.pos) < 0.6 and gm.pos.distance_to(b) > 0.3:
				val -= 1.5
		# far cells need more power, and strong shots often fly off the far edge
		val -= maxf(a.distance_to(b) - 7.5, 0.0) * 0.6
		scored.append([val + randf() * 0.5, c])
	if scored.is_empty():
		return Vector2i(2, 2)
	scored.sort_custom(func(x, y): return x[0] > y[0])
	return scored[0][1]


func _power_for_distance(d: float) -> float:
	if d <= CALIB[0][1]:
		return CALIB[0][0]
	for i in range(1, CALIB.size()):
		if d <= CALIB[i][1]:
			var a: Array = CALIB[i - 1]
			var b: Array = CALIB[i]
			return lerpf(a[0], b[0], (d - a[1]) / (b[1] - a[1]))
	return CALIB[-1][0]


## Score lead plus a little credit for owning valuable cells (future lines) and for the
## goal cards: full points if done (or stolen), a part of them for getting closer.
func _board_value(grid: Array, t: int) -> float:
	var val := float(_score_lines(grid, t).total)
	val -= _score_lines(grid, 1 - t).total
	for k in grid.size():
		if grid[k] == t:
			val += values[k] * 0.3
		elif grid[k] == 1 - t:
			val -= values[k] * 0.3
	for k in 2:
		if goals[k] == "":
			continue
		var won := _goal_winner(grid, k)
		var gain := 0.0
		if won != -1:
			gain = _goal_points_for(k, won)
		else:
			won = k
			var need := _goal_need(goals[k], grid, k)
			var size: int = goal_ways[goals[k]][0].n
			if need < size:
				gain = _goal_value(goals[k]) * 0.4 * (size - need) / size
		val += gain if won == t else -gain
	return val


## The best of the cells on offer (gift_cells) for team t.
func _best_gift_cell(t: int) -> Vector2i:
	var grid: Array = _occupancy().grid
	var best := -INF
	var best_c := Vector2i.ZERO
	for c in gift_cells:
		var g := grid.duplicate()
		g[c.y * COLS + c.x] = t
		var val := _board_value(g, t) + randf() * 0.01
		if val > best:
			best = val
			best_c = c
	return best_c


## Picks a random spot for the CPU's gimmick, after showing it hover over a few others.
func _cpu_place(t: int) -> void:
	var id := game_id
	var type: String = choices.pick_random() if not choices.is_empty() else GIMMICK_TYPES.pick_random()
	var rot := randi_range(0, 7) * PI / 4.0
	var spots: Array[Vector2] = []
	for attempt in 200:
		var p := Vector2(randf_range(PLACE_MIN.x, PLACE_MAX.x), randf_range(PLACE_MIN.y, PLACE_MAX.y))
		if _can_place(type, p, rot):
			spots.append(p)
			if spots.size() == 4:
				break
	if spots.is_empty():
		return
	var spot: Vector2 = spots.pop_back()
	if not autoplay or realtime:
		_set_ghost(type, t)
		ghost.rotation.y = rot
		ghost.visible = true
		_cpu_enter()
		var follow := func() -> void: ghost.position = Vector3(cpu_cursor.x, 0.0, cpu_cursor.y)
		var turn := func() -> void:
			var to: float = ghost.rotation.y + [0.0, PI / 4.0, -PI / 4.0].pick_random()
			if _can_place(type, spot, to):  # it must still fit where it ends up
				ghost.rotation.y = to
		follow.call()
		if not await _cpu_wander(spots, spot, follow, turn):
			return
		rot = ghost.rotation.y
		_snap("cpu_place")
		_set_ghost("")
		cpu_cursor = Vector2.INF
	_add_gimmick(type, spot, rot, t)


## Shows the CPU looking over the cells on offer before it takes c.
func _cpu_consider(c: Vector2i) -> bool:
	var spots: Array[Vector2] = []
	for g in gift_cells:
		spots.append(Vector2(_cell_center3(g).x, _cell_center3(g).z))
	_cpu_enter()
	if not await _cpu_wander(spots, Vector2(_cell_center3(c).x, _cell_center3(c).z), func(): pass):
		return false
	cpu_cursor = Vector2.INF
	return true


## The outline of a gimmick on the floor around its center (x, z), as points close together.
func _footprint(type: String, rot: float) -> PackedVector2Array:
	var pts := PackedVector2Array()
	var half := Vector2.ZERO
	match type:
		"wall":
			half = Vector2(WALL_LEN, WALL_T) * 0.5
		"ramp":
			half = Vector2(RAMP_SIZE.z, RAMP_SIZE.x) * 0.5
		"fan":
			half = Vector2(FAN_SIZE.x, FAN_SIZE.z) * 0.5
		"ring":
			half = Vector2(RING_R + RING_TUBE, RING_TUBE)
		_:
			var r: float = {"bumper": BUMPER_R, "trampoline": TRAMP_R, "spinner": SPIN_LEN * 0.5, "sticky": STICKY_R,
				"balloon": BALLOON_R, "magnet": MAGNET_R}[type]
			for i in 32:
				pts.append(Vector2.from_angle(TAU * i / 32.0) * r)
			return pts
	for i in 17:
		var k := i / 8.0 - 1.0
		for q in [Vector2(k, -1), Vector2(k, 1), Vector2(-1, k), Vector2(1, k)]:
			pts.append((q * half).rotated(-rot))
	return pts


## Gimmicks stay on the floor: no part of one may reach over a cell.
func _can_place(type: String, p: Vector2, rot: float) -> bool:
	if p.x < PLACE_MIN.x or p.x > PLACE_MAX.x or p.y < PLACE_MIN.y or p.y > PLACE_MAX.y:
		return false
	for g in gimmicks:
		if p.distance_to(g.pos) < GIMMICK_SPACING:
			return false
	for b in balls:
		var bp: Vector3 = (b.body as Node3D).global_position
		if p.distance_to(Vector2(bp.x, bp.z)) < 0.45:
			return false
	for q in _footprint(type, rot):
		if _cell_of(Vector3(p.x + q.x, 0.0, p.y + q.y)) != Vector2i(-1, -1):
			return false
	return true


func _add_gimmick(type: String, p: Vector2, rot: float, t: int) -> void:
	var node := _make_gimmick(type, t, false)
	# set before add_child: a sync_to_physics body (the spinner) ignores a later move
	node.position = Vector3(p.x, 0.0, p.y)
	node.rotation.y = rot
	add_child(node)
	gimmicks.append({"type": type, "team": t, "node": node, "pos": p, "rot": rot})
	_log("%s placed %s at %s" % [TEAM_NAME[t], type, p])


# --- input -------------------------------------------------------------------

func _unhandled_input(event: InputEvent) -> void:
	mouse = (event as InputEventMouse).position if event is InputEventMouse else get_viewport().get_mouse_position()
	mouse_w = _floor_point(mouse)
	if event is InputEventKey and event.pressed and not event.echo:
		if event.keycode == KEY_R:
			new_game()
			return
		if event.keycode == KEY_F1:
			show_debug = not show_debug
			return
		if event.keycode == KEY_H or (event.keycode == KEY_ESCAPE and rules_open):
			_show_rules(not rules_open)
			return
		if event.keycode == KEY_SPACE and not rules_open and state == State.AIM:
			_aim_click()
			return
	if not event is InputEventMouseButton:
		return
	var mb := event as InputEventMouseButton
	var clicked := mb.pressed and mb.button_index == MOUSE_BUTTON_LEFT
	if rules_open:
		if clicked:  # anywhere
			_show_rules(false)
		return
	if clicked and RULES_BUTTON.has_point(mouse):
		_show_rules(true)
		return
	match state:
		State.OVER:
			if clicked and AGAIN_BUTTON.has_point(mouse):
				new_game()
		State.STAGE:
			if mb.pressed and mb.button_index == MOUSE_BUTTON_LEFT:
				for i in STAGES.size():
					if _card_rect(i).has_point(mouse):
						_set_stage(STAGES.keys()[i])
						_log("stage: %s" % stage)
						start_round()
						return
		State.GOAL:
			if mb.pressed and mb.button_index == MOUSE_BUTTON_LEFT:
				for i in goal_choices.size():
					if _goal_rect(i).has_point(mouse):
						goals[PLAYER] = goal_choices[i]
						_log("%s picks goal %s" % [TEAM_NAME[PLAYER], goals[PLAYER]])
						_start_place()
						return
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
						_set_ghost(choices[selected])
						return
				if _can_place(choices[selected], mouse_w, ghost_rot):
					_add_gimmick(choices[selected], mouse_w, ghost_rot, PLAYER)
					_set_ghost("")
					state = State.WAIT
					_cpu_place_then_start()
		State.AIM:
			if mb.pressed and mb.button_index == MOUSE_BUTTON_LEFT:
				_aim_click()
			elif mb.pressed and mb.button_index == MOUSE_BUTTON_RIGHT:
				_start_aim()  # start over
		State.GIFT:
			if mb.button_index == MOUSE_BUTTON_LEFT and mb.pressed:
				var c := _cell_of(Vector3(mouse_w.x, 0.0, mouse_w.y))
				if c in gift_cells:
					state = State.WAIT
					_place_gift(c, PLAYER)
					_process_gifts()


## After the player's gimmick: the CPU places its own, then the shots begin.
func _cpu_place_then_start() -> void:
	var id := game_id
	message = "CPU がギミックの場所を考え中..."
	_cpu_say("place")
	await _cpu_place(CPU)
	if id == game_id:
		next_turn()


func _start_aim() -> void:
	aim_step = Aim.DIR
	message = "あなたの番。まず向きを決めよう！\nマウスで向けてクリック（スペースでも OK）"


func _aim_click() -> void:
	match aim_step:
		Aim.DIR:
			aim_step = Aim.TILT
			message = "叩きつける角度をクリックで止めよう！\n真下に近いほど高く、前に向けるほど遠くへ跳ねる"
		Aim.TILT:
			aim_step = Aim.POWER
			message = "叩きつける強さをクリックで止めると投げる！\n強いほど大きく跳ねる（右クリックでやり直し）"
		Aim.POWER:
			_launch(aim_v, PLAYER)
	gauge_t = 0.0


## Every frame of the player's turn: follow the mouse, or swing the current gauge.
func _update_aim(delta: float) -> void:
	gauge_t += delta / GAUGE_SEC
	var swing := pingpong(gauge_t, 1.0)
	match aim_step:
		Aim.DIR:
			var to := _floor_point(get_viewport().get_mouse_position()) - Vector2(HAND.x, HAND.z)
			var limit := deg_to_rad(MAX_AIM_DEG)
			_set_aim(Vector2(0, -1).rotated(clampf(Vector2(0, -1).angle_to(to), -limit, limit)), 0.0, 0.0)
		Aim.TILT:
			_set_aim(aim_dir, swing, 0.0)
		Aim.POWER:
			_set_aim(aim_dir, aim_tilt, swing)


func _set_aim(dir: Vector2, tilt: float, power: float) -> void:
	aim_dir = dir
	aim_tilt = tilt
	aim_power = power
	aim_v = _shot_velocity(dir, tilt, power)


## dir is on the floor (x, z). tilt turns the throw from flat to almost straight down, and
## power is the speed along it.
func _shot_velocity(dir: Vector2, tilt: float, power: float) -> Vector3:
	var a := _tilt_angle(tilt)
	var v := lerpf(MIN_SPEED, MAX_SPEED, power)
	return Vector3(dir.x * cos(a) * v, -sin(a) * v, dir.y * cos(a) * v)


## The angle below level, in radians.
func _tilt_angle(tilt: float) -> float:
	return deg_to_rad(lerpf(MIN_TILT, MAX_TILT, tilt))


## The path of a throw until it has hopped `hops` times on open floor, with the same numbers
## as the physics: {"arcs": [fall, hop, ...] (points)}. Gimmicks and the grid are ignored.
func _predict(v: Vector3, hops: int) -> Dictionary:
	var arcs: Array[PackedVector3Array] = []
	var out := {"arcs": arcs}
	var p := HAND
	var dt := 1.0 / PHYSICS_HZ
	for n in hops + 1:
		var arc := PackedVector3Array([p])
		while arc.size() < 400:
			v.y -= GRAVITY * dt
			v *= 1.0 - AIR_DRAG * dt
			p += v * dt
			p.y = maxf(p.y, BALL_R)
			arc.append(p)
			if p.y <= BALL_R:
				break
		arcs.append(arc)
		var h := Vector2(v.x, v.z)
		if n == 0:
			# friction turns part of the forward speed into spin, until the ball rolls
			h = h.limit_length(h.length() - minf(FIELD_FRICTION * (1.0 + FIELD_BOUNCE) * absf(v.y), h.length() * 2.0 / 7.0))
		v = Vector3(h.x, -v.y * FIELD_BOUNCE, h.y)
	return out


## The floor point (x, z) under a screen position.
func _floor_point(s: Vector2) -> Vector2:
	var o := camera.project_ray_origin(s)
	var d := camera.project_ray_normal(s)
	if d.y > -0.0001:
		d.y = -0.0001
	var p := o + d * (-o.y / d.y)
	return Vector2(p.x, p.z)


# --- world building ----------------------------------------------------------

func _build_world() -> void:
	var env := WorldEnvironment.new()
	var e := Environment.new()
	e.background_mode = Environment.BG_COLOR
	e.background_color = Color("1d1f27")
	e.ambient_light_source = Environment.AMBIENT_SOURCE_COLOR
	e.ambient_light_color = Color("8090a8")
	e.ambient_light_energy = 0.55
	env.environment = e
	add_child(env)

	var sun := DirectionalLight3D.new()
	sun.rotation_degrees = Vector3(-62, -28, 0)
	sun.light_energy = 1.1
	sun.shadow_enabled = true
	sun.directional_shadow_max_distance = 30.0
	sun.directional_shadow_mode = DirectionalLight3D.SHADOW_ORTHOGONAL
	add_child(sun)

	camera = Camera3D.new()
	camera.fov = 42.0
	camera.position = CAMERA_AT
	add_child(camera)
	camera.look_at(CAMERA_LOOK)

	ball_mesh = SphereMesh.new()
	ball_mesh.radius = BALL_R
	ball_mesh.height = BALL_R * 2.0
	for t in 2:
		var m := StandardMaterial3D.new()
		m.albedo_color = TEAM_COLOR[t]
		m.roughness = 0.35
		team_mats.append(m)

	# the floor between the hand and the grid: lively
	var field_len := TABLE_NEAR - GRID_Z1
	_add_slab(self, Vector3(0.0, -TABLE_THICK * 0.5, GRID_Z1 + field_len * 0.5), Vector3(TABLE_HALF_W * 2.0, TABLE_THICK, field_len), Color("24563f"), FIELD_BOUNCE, FIELD_FRICTION, true)
	# the only rail, along the near edge behind the hand
	var rail := StaticBody3D.new()
	var rcs := CollisionShape3D.new()
	var rbox := BoxShape3D.new()
	rbox.size = Vector3(TABLE_HALF_W * 2.0, RAIL_H, 0.1)
	rcs.shape = rbox
	rail.add_child(rcs)
	var rmi := MeshInstance3D.new()
	var rmesh := BoxMesh.new()
	rmesh.size = rbox.size
	rmi.mesh = rmesh
	rmi.material_override = _mat(Color("8a5a35"))
	rail.add_child(rmi)
	var rpm := PhysicsMaterial.new()
	rpm.bounce = GRID_BOUNCE
	rail.physics_material_override = rpm
	rail.position = Vector3(0.0, RAIL_H * 0.5, TABLE_NEAR - 0.05)
	add_child(rail)
	# a mark on the floor under the hand
	var spot := MeshInstance3D.new()
	var sm := CylinderMesh.new()
	sm.top_radius = 0.2
	sm.bottom_radius = 0.2
	sm.height = 0.004
	spot.mesh = sm
	spot.material_override = _mat(Color(1, 1, 1, 0.15), true)
	spot.position = Vector3(HAND.x, 0.002, HAND.z)
	add_child(spot)
	# a post under the ball (looks only), to show how high up it starts
	var post := MeshInstance3D.new()
	var pmesh := CylinderMesh.new()
	pmesh.top_radius = 0.16
	pmesh.bottom_radius = 0.05
	pmesh.height = HAND.y - BALL_R
	post.mesh = pmesh
	post.material_override = _mat(Color("8a5a35"))
	post.position = Vector3(HAND.x, pmesh.height * 0.5, HAND.z)
	add_child(post)

	_build_grid()

	hand_ball = MeshInstance3D.new()
	hand_ball.mesh = ball_mesh
	hand_ball.position = HAND
	hand_ball.visible = false
	add_child(hand_ball)

	var layer := CanvasLayer.new()
	add_child(layer)
	hud = Control.new()
	hud.set_anchors_preset(Control.PRESET_FULL_RECT)
	hud.mouse_filter = Control.MOUSE_FILTER_IGNORE
	hud.draw.connect(_draw_hud)
	layer.add_child(hud)


func _add_slab(parent: Node3D, center: Vector3, size: Vector3, col: Color, bounce: float, friction: float, is_floor: bool) -> void:
	var body := StaticBody3D.new()
	var cs := CollisionShape3D.new()
	var box := BoxShape3D.new()
	box.size = size
	cs.shape = box
	body.add_child(cs)
	var mi := MeshInstance3D.new()
	var bm := BoxMesh.new()
	bm.size = size
	mi.mesh = bm
	mi.material_override = _mat(col)
	body.add_child(mi)
	var pm := PhysicsMaterial.new()
	pm.bounce = bounce
	pm.friction = friction
	body.physics_material_override = pm
	if is_floor:
		body.set_meta("floor", true)
	body.position = center
	parent.add_child(body)


## The table beside and under the grid; the two stages differ a little in width.
func _build_grid_base() -> void:
	if grid_base != null:
		grid_base.queue_free()
	grid_base = Node3D.new()
	add_child(grid_base)
	var half := _grid_half_w()
	# strips beside the grid: dull like the grid, but no cells (stopping there is "short")
	var side_w := TABLE_HALF_W - half
	for s in [-1.0, 1.0]:
		_add_slab(grid_base, Vector3(s * (TABLE_HALF_W - side_w * 0.5), -TABLE_THICK * 0.5, GRID_Z0 + ROWS * CELL * 0.5), Vector3(side_w, TABLE_THICK, ROWS * CELL), SIDE_COLOR, GRID_BOUNCE, GRID_FRICTION, false)
	# under the grid (looks only; the grid surface has its own collision)
	var under := MeshInstance3D.new()
	var ub := BoxMesh.new()
	ub.size = Vector3(half * 2.0, TABLE_THICK, ROWS * CELL)
	under.mesh = ub
	under.material_override = _mat(Color("173f2d"))
	under.position = Vector3(0.0, -CUP_D - 0.01 - TABLE_THICK * 0.5, GRID_Z0 + ROWS * CELL * 0.5)
	grid_base.add_child(under)


## The grid: one mesh of dishes with cups, used for both drawing and collision.
func _build_grid() -> void:
	grid_body = StaticBody3D.new()
	var pm := PhysicsMaterial.new()
	pm.bounce = GRID_BOUNCE
	pm.friction = GRID_FRICTION
	grid_body.physics_material_override = pm
	add_child(grid_body)
	grid_mesh_inst = MeshInstance3D.new()
	var m := StandardMaterial3D.new()
	m.vertex_color_use_as_albedo = true
	m.roughness = 0.8
	grid_mesh_inst.material_override = m
	grid_body.add_child(grid_mesh_inst)
	for k in COLS * ROWS:
		var l := Label3D.new()
		l.font = font
		l.font_size = 96
		l.pixel_size = 0.005
		l.modulate = Color(0, 0, 0, 0.6)
		l.outline_size = 0
		l.rotation_degrees = Vector3(-90, 0, 0)
		add_child(l)
		cell_labels.append(l)


## (Re)build the grid mesh with each cell colored by its value. Collision follows the mesh.
func _paint_grid() -> void:
	var st := SurfaceTool.new()
	st.begin(Mesh.PRIMITIVE_TRIANGLES)
	for l in cell_labels:
		l.visible = false
	for c in board_cells:
		var k := c.y * COLS + c.x
		var v: int = values[k]
		var col := Color("357a59").lerp(Color("e8c15a"), (v - 1) * 0.35)
		_add_cell(st, _cell_center3(c), col)
		var l := cell_labels[k]
		l.text = str(v)
		l.position = _cell_center3(c) + (Vector3(-0.24, 0.003, -0.37) if stage == "hex" else Vector3(-0.33, -0.035, -0.33))
		l.visible = true
	if stage == "hex":
		_add_hex_filler(st)
	var mesh := st.commit()
	grid_mesh_inst.mesh = mesh
	for c in grid_body.get_children():
		if c is CollisionShape3D:
			c.queue_free()
	var cs := CollisionShape3D.new()
	var shape := mesh.create_trimesh_shape()
	shape.backface_collision = true
	cs.shape = shape
	grid_body.add_child(cs)


## The flat bits between the hex cells and the straight edges of the grid: every hex just
## outside the board, cut off at those edges. Dull like the side strips, and no cell.
func _add_hex_filler(st: SurfaceTool) -> void:
	var w := _grid_half_w()
	var edge := PackedVector2Array([Vector2(-w, GRID_Z0), Vector2(w, GRID_Z0), Vector2(w, GRID_Z1), Vector2(-w, GRID_Z1)])
	for x in range(-1, COLS + 1):
		for y in range(-1, ROWS + 1):
			if _on_board(Vector2i(x, y)):
				continue
			var at := _cell_center3(Vector2i(x, y))
			var hex := Transform2D(0.0, Vector2(at.x, at.z)) * _cell_corners()
			for part in Geometry2D.intersect_polygons(hex, edge):
				for i in range(1, part.size() - 1):
					var p := [part[0], part[i], part[i + 1]].map(func(q: Vector2): return Vector3(q.x, 0.0, q.y))
					_tri(st, p, [Vector3.UP, Vector3.UP, Vector3.UP], [SIDE_COLOR, SIDE_COLOR, SIDE_COLOR])


## Height of the funnel at a distance from the cup's center: 0 at the corners of the cell.
func _funnel_h(r: float) -> float:
	return -FUNNEL_SLOPE * (_cell_corner_r() - r)


func _cell_corner_r() -> float:
	return HEX_SIDE * CELL if stage == "hex" else sqrt(0.5) * CELL


## One cell, built in rings around its center: cup floor, cup wall, then the funnel out to
## the edge of the cell (a square or a hexagon).
func _add_cell(st: SurfaceTool, c: Vector3, col: Color) -> void:
	var cup_col := col.darkened(0.55)
	var top := _funnel_h(CUP_R)
	# rings: [radius, height, normal kind, color]; kind 0 = surface, 1 = wall (faces the center)
	var rings := [
		[0.0, -CUP_D, 0, cup_col],
		[CUP_R * 0.6, -CUP_D + 0.012, 0, cup_col],
		[CUP_R, -CUP_D + 0.035, 0, cup_col],
		[CUP_R, -CUP_D + 0.035, 1, cup_col],
		[CUP_R, top, 1, cup_col],
		[CUP_R, top, 0, col],
	]
	rings.append([-1.0, 0.0, 0, col.darkened(0.12)])  # -1 = the edge of the cell, at the funnel's height there
	var segments: int = CUP_SEGMENTS[stage]
	for i in segments:
		var a0 := TAU * i / segments
		var a1 := TAU * (i + 1) / segments
		for j in range(rings.size() - 1):
			var ra: Array = rings[j]
			var rb: Array = rings[j + 1]
			if ra[2] != rb[2] and not (ra[2] == 1 and rb[2] == 1):
				continue  # a seam between a floor and a wall: same place, nothing to fill
			var p00 := _ring_pt(c, ra, a0)
			var p01 := _ring_pt(c, ra, a1)
			var p10 := _ring_pt(c, rb, a0)
			var p11 := _ring_pt(c, rb, a1)
			var n00 := _ring_n(ra, a0)
			var n01 := _ring_n(ra, a1)
			var n10 := _ring_n(rb, a0)
			var n11 := _ring_n(rb, a1)
			var ca: Color = ra[3]
			var cb: Color = rb[3]
			if ra[0] == 0.0:
				_tri(st, [p00, p11, p10], [n00, n11, n10], [ca, cb, cb])
			else:
				_tri(st, [p00, p01, p11], [n00, n01, n11], [ca, ca, cb])
				_tri(st, [p00, p11, p10], [n00, n11, n10], [ca, cb, cb])


func _ring_pt(c: Vector3, ring: Array, a: float) -> Vector3:
	var dir := Vector3(cos(a), 0.0, sin(a))
	var r: float = ring[0]
	if r < 0.0:
		if stage == "hex":
			# how far the direction points toward the nearest of the six flat sides
			r = 0.5 * CELL / maxf(absf(dir.z), HEX_PITCH * absf(dir.x) + 0.5 * absf(dir.z))
		else:
			r = 0.5 * CELL / maxf(absf(dir.x), absf(dir.z))
		return c + dir * r + Vector3(0.0, _funnel_h(r), 0.0)
	return c + dir * r + Vector3(0.0, ring[1], 0.0)


func _ring_n(ring: Array, a: float) -> Vector3:
	var dir := Vector3(cos(a), 0.0, sin(a))
	if ring[2] == 1:
		return -dir
	var r: float = ring[0]
	var slope := 0.0
	if r > 0.0 and r < CUP_R + 0.001 and ring[1] < -CUP_D + 0.05:
		slope = 0.12   # cup floor rises a little toward the wall
	elif r != 0.0:
		slope = FUNNEL_SLOPE
	return Vector3(-dir.x * slope, 1.0, -dir.z * slope).normalized()


## Adds a triangle facing the way its normals point (Godot's front faces are clockwise).
func _tri(st: SurfaceTool, p: Array, n: Array, cols: Array) -> void:
	var want: Vector3 = n[0] + n[1] + n[2]
	var order := [0, 1, 2]
	if (p[1] - p[0]).cross(p[2] - p[0]).dot(want) > 0.0:
		order = [0, 2, 1]
	for i in order:
		st.set_color(cols[i])
		st.set_normal(n[i])
		st.add_vertex(p[i])


func _mat(col: Color, transparent := false) -> StandardMaterial3D:
	var m := StandardMaterial3D.new()
	m.albedo_color = col
	m.roughness = 0.7
	if transparent or col.a < 1.0:
		m.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	return m


## A gimmick body with its look and collision. ghost = see-through and no collision,
## for the placement preview.
func _make_gimmick(type: String, team: int, is_ghost: bool) -> Node3D:
	var body: Node3D
	if is_ghost:
		body = Node3D.new()
	elif type == "spinner":
		var ab := AnimatableBody3D.new()
		ab.sync_to_physics = true
		body = ab
	else:
		body = StaticBody3D.new()
	body.set_meta("gimmick", type)
	var a := 0.45 if is_ghost else 1.0
	var tint := Color(TEAM_COLOR[team], a)
	var bounce := 0.8
	match type:
		"bumper":
			bounce = 0.9
			_part(body, _cyl(BUMPER_R, BUMPER_H), Vector3(0, BUMPER_H * 0.5, 0), Color(Color("ff9f1c"), a), is_ghost)
			_part(body, _cyl(BUMPER_R * 0.6, 0.02, false), Vector3(0, BUMPER_H + 0.01, 0), Color(Color("ffd166"), a), true)
			_part(body, _cyl(BUMPER_R + 0.02, 0.06, false), Vector3(0, BUMPER_H - 0.06, 0), tint, true)
		"wall":
			bounce = 0.8
			_part(body, _box(Vector3(WALL_LEN, WALL_H, WALL_T)), Vector3(0, WALL_H * 0.5, 0), Color(Color("d8d8d8"), a), is_ghost)
			_part(body, _box(Vector3(WALL_LEN * 0.9, 0.03, WALL_T + 0.02), false), Vector3(0, WALL_H, 0), tint, true)
		"spinner":
			bounce = 0.8
			_part(body, _cyl(0.08, 0.45), Vector3(0, 0.225, 0), Color(Color("6b6b80"), a), is_ghost)
			_part(body, _box(Vector3(SPIN_LEN, 0.24, 0.1)), Vector3(0, 0.18, 0), Color(Color("9b7cf0"), a), is_ghost)
			_part(body, _box(Vector3(SPIN_LEN * 0.85, 0.02, 0.11), false), Vector3(0, 0.31, 0), tint, true)
		"trampoline":
			bounce = 0.9
			_part(body, _cyl(TRAMP_R, TRAMP_H), Vector3(0, TRAMP_H * 0.5, 0), Color(Color("ff5fa2"), a), is_ghost)
			_part(body, _cyl(TRAMP_R * 0.72, 0.01, false), Vector3(0, TRAMP_H + 0.005, 0), Color(Color("ffd1e6"), a), true)
			_part(body, _cyl(TRAMP_R + 0.03, 0.04, false), Vector3(0, 0.02, 0), tint, true)
		"ramp":
			bounce = 0.45
			var pm := PrismMesh.new()
			pm.size = Vector3(RAMP_SIZE.x, RAMP_SIZE.y, RAMP_SIZE.z)
			pm.left_to_right = 1.0   # the high side at +x; turned below so it faces forward (-z)
			var mi := MeshInstance3D.new()
			mi.mesh = pm
			mi.material_override = _mat(Color(Color("4dd0a8"), a))
			mi.rotation.y = PI / 2.0
			mi.position = Vector3(0, RAMP_SIZE.y * 0.5, 0)
			body.add_child(mi)
			if not is_ghost:
				var cs := CollisionShape3D.new()
				cs.shape = pm.create_convex_shape()
				cs.rotation.y = PI / 2.0
				cs.position = mi.position
				body.add_child(cs)
			_part(body, _box(Vector3(RAMP_SIZE.z, 0.03, 0.06), false), Vector3(0, RAMP_SIZE.y, -RAMP_SIZE.x * 0.5 + 0.03), tint, true)
		"fan":
			bounce = 0.5
			var mid := FAN_SIZE.y * 0.5
			_part(body, _box(FAN_SIZE), Vector3(0, mid, 0), Color(Color("3f8fb5"), a), is_ghost)
			_part(body, _box(Vector3(FAN_SIZE.x + 0.02, 0.05, FAN_SIZE.z + 0.02), false), Vector3(0, FAN_SIZE.y, 0), tint, true)
			var face := -FAN_SIZE.z * 0.5
			_part(body, _cyl(FAN_SIZE.x * 0.45, FAN_SIZE.z + 0.01, false), Vector3(0, mid, 0), Color(Color("15303f"), a), true)
			(body.get_child(-1) as Node3D).rotation.x = PI / 2.0
			var blades := Node3D.new()   # turned in _process; they show on both sides
			blades.name = "blades"
			blades.position = Vector3(0, mid, 0)
			for k in 2:
				_part(blades, _box(Vector3(FAN_SIZE.x * 0.8, 0.13, FAN_SIZE.z + 0.05), false), Vector3.ZERO, Color(Color("e4f6ff"), a), true)
				(blades.get_child(-1) as Node3D).rotation.z = k * PI / 2.0
			body.add_child(blades)
			var wind := Node3D.new()   # streaks along the wind, moved in _process
			wind.name = "wind"
			for k in 9:
				var at := Vector3((k % 3 - 1) * 0.28, 0.3 + (k * 2 % 3) * 0.22, face - (k / 3 + 0.5 + (k % 3) / 3.0) * WIND_LINE_GAP)
				_part(wind, _box(Vector3(0.02, 0.02, 0.35), false), at, Color(0.85, 0.96, 1.0, 0.4), true)
			body.add_child(wind)
		"sticky":
			bounce = 0.0
			_part(body, _cyl(STICKY_R, STICKY_H), Vector3(0, STICKY_H * 0.5, 0), Color(Color("a6c93a"), a), is_ghost)
			for q in [Vector3(-0.2, 0.17, 0.14), Vector3(0.23, 0.13, 0.05), Vector3(0.02, 0.1, -0.3), Vector3(0.12, 0.08, 0.36)]:  # x, radius, z
				_part(body, _cyl(q.y, 0.01, false), Vector3(q.x, STICKY_H + 0.005, q.z), Color(Color("d7ee7a"), a), true)
			_part(body, _cyl(STICKY_R + 0.03, 0.015, false), Vector3(0, 0.0075, 0), tint, true)
		"balloon":
			bounce = 0.9
			var c := Vector3(0, AIR_Y[type], 0)
			_add_pole(body, AIR_Y[type] - BALLOON_R, tint, is_ghost)
			_part(body, _ball(BALLOON_R), c, Color(Color("ff9f1c"), a), is_ghost)
			_part(body, _cyl(BALLOON_R + 0.015, 0.09, false), c, Color(Color("ffd166"), a), true)
		"ring":
			bounce = 0.6
			_add_pole(body, AIR_Y[type] - RING_R - RING_TUBE, tint, is_ghost)
			var tm := TorusMesh.new()
			tm.inner_radius = RING_R - RING_TUBE
			tm.outer_radius = RING_R + RING_TUBE
			tm.rings = 32
			tm.ring_segments = 10
			_part(body, [tm, null if is_ghost else tm.create_trimesh_shape()], Vector3(0, AIR_Y[type], 0), Color(Color("3ddc97"), a), is_ghost)
			for part in body.get_children().slice(-1 if is_ghost else -2):  # stand it up: mesh and shape
				(part as Node3D).rotation.x = PI / 2.0
		"magnet":
			bounce = 0.4
			var c := Vector3(0, AIR_Y[type], 0)
			_add_pole(body, AIR_Y[type] - MAGNET_R, tint, is_ghost)
			_part(body, _ball(MAGNET_R), c, Color(Color("d9364f"), a), is_ghost)
			_part(body, _cyl(MAGNET_R + 0.012, 0.07, false), c, Color(Color("f2f2f2"), a), true)
			_part(body, _ball(MAGNET_RANGE, false), c, Color(1.0, 0.45, 0.55, 0.1 if is_ghost else 0.05), true)   # its reach
			(body.get_child(-1) as GeometryInstance3D).cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	if body is StaticBody3D or body is AnimatableBody3D:
		var mat := PhysicsMaterial.new()
		mat.bounce = bounce
		(body as StaticBody3D).physics_material_override = mat
	return body


## The pole under a floating gimmick, with a foot in the team's color. A body of its own, so touching
## it doesn't set off the gimmick.
func _add_pole(body: Node3D, height: float, tint: Color, is_ghost: bool) -> void:
	var pole: Node3D = Node3D.new() if is_ghost else StaticBody3D.new()
	_part(pole, _cyl(POLE_R, height), Vector3(0, height * 0.5, 0), Color(Color("8a5a35"), tint.a), is_ghost)
	_part(pole, _cyl(0.16, 0.02, false), Vector3(0, 0.01, 0), tint, true)
	if pole is StaticBody3D:
		var mat := PhysicsMaterial.new()
		mat.bounce = GRID_BOUNCE
		(pole as StaticBody3D).physics_material_override = mat
	body.add_child(pole)


## mesh_and_shape: [Mesh, Shape3D or null]
func _part(body: Node3D, mesh_and_shape: Array, pos: Vector3, col: Color, no_collision: bool) -> void:
	var mi := MeshInstance3D.new()
	mi.mesh = mesh_and_shape[0]
	mi.material_override = _mat(col)
	mi.position = pos
	body.add_child(mi)
	if not no_collision and mesh_and_shape[1] != null:
		var cs := CollisionShape3D.new()
		cs.shape = mesh_and_shape[1]
		cs.position = pos
		body.add_child(cs)


func _cyl(r: float, h: float, with_shape := true) -> Array:
	var m := CylinderMesh.new()
	m.top_radius = r
	m.bottom_radius = r
	m.height = h
	var s: Shape3D = null
	if with_shape:
		var cs := CylinderShape3D.new()
		cs.radius = r
		cs.height = h
		s = cs
	return [m, s]


func _ball(r: float, with_shape := true) -> Array:
	var m := SphereMesh.new()
	m.radius = r
	m.height = r * 2.0
	var s: Shape3D = null
	if with_shape:
		var ss := SphereShape3D.new()
		ss.radius = r
		s = ss
	return [m, s]


func _box(size: Vector3, with_shape := true) -> Array:
	var m := BoxMesh.new()
	m.size = size
	var s: Shape3D = null
	if with_shape:
		var bs := BoxShape3D.new()
		bs.size = size
		s = bs
	return [m, s]


func _set_ghost(type: String, team := PLAYER) -> void:
	if ghost != null:
		ghost.queue_free()
		ghost = null
	ghost_type = type
	if type != "":
		ghost = _make_gimmick(type, team, true)
		ghost.visible = false
		add_child(ghost)


## Turns the whole preview red where it can't be placed, and back to its own colors where it can.
func _tint_ghost(blocked: bool) -> void:
	if ghost.get_meta("blocked", false) == blocked:
		return
	ghost.set_meta("blocked", blocked)
	for part in ghost.find_children("*", "MeshInstance3D", true, false):
		var m: StandardMaterial3D = (part as MeshInstance3D).material_override
		if not m.has_meta("color"):
			m.set_meta("color", m.albedo_color)
		var own: Color = m.get_meta("color")
		m.albedo_color = Color(BLOCKED_COLOR, own.a) if blocked else own
		m.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED if blocked else BaseMaterial3D.SHADING_MODE_PER_PIXEL


# --- per-frame visuals ---------------------------------------------------------

func _process(delta: float) -> void:
	hud.queue_redraw()
	_follow_scores(delta)
	if rules_open:
		mouse = get_viewport().get_mouse_position()
		return
	if state == State.AIM:
		_update_aim(delta)
	_move_camera(delta)
	for g in gimmicks:
		if g.type == "fan":
			_turn_fan(g.node, delta)
	if ghost != null and ghost_type == "fan":
		_turn_fan(ghost, delta)
	var waiting := -1
	if state == State.AIM:
		waiting = PLAYER
	elif state == State.CPU_THINK and gift_queue.is_empty():
		waiting = current_team
	hand_ball.visible = waiting >= 0
	if waiting >= 0:
		hand_ball.material_override = team_mats[waiting]
	if ghost != null and state == State.PLACE:
		var on := mouse_w.x > -TABLE_HALF_W and mouse_w.x < TABLE_HALF_W and mouse_w.y > GRID_Z0 and mouse_w.y < TABLE_NEAR
		ghost.visible = on
		ghost.position = Vector3(mouse_w.x, 0.0, mouse_w.y)
		ghost.rotation.y = ghost_rot
		_tint_ghost(not _can_place(ghost_type, mouse_w, ghost_rot))
	if state == State.PLACE:
		mouse = get_viewport().get_mouse_position()
		mouse_w = _floor_point(mouse)
	if state == State.STAGE:
		# pointing at a stage shows it on the table
		mouse = get_viewport().get_mouse_position()
		for i in STAGES.size():
			if _card_rect(i).has_point(mouse) and STAGES.keys()[i] != stage:
				_set_stage(STAGES.keys()[i])


## Looks only: the wind itself is in _apply_fields.
func _turn_fan(node: Node3D, delta: float) -> void:
	(node.get_node("blades") as Node3D).rotate_z(14.0 * delta)
	var wind := node.get_node("wind") as Node3D
	wind.position.z = -fposmod(-wind.position.z + 2.5 * delta, WIND_LINE_GAP)


func _move_camera(delta: float) -> void:
	var k := 1.0 - exp(-ZOOM_RATE * delta)
	cam_zoom = lerpf(cam_zoom, 1.0 if state == State.ROLLING else 0.0, k)
	if state == State.ROLLING and not balls[-1].out:
		var p: Vector3 = (balls[-1].body as Node3D).global_position
		cam_focus = cam_focus.lerp(Vector3(p.x, maxf(p.y, 0.0) * 0.5, p.z), k)  # half the height, so hops don't shake it
	camera.position = CAMERA_AT.lerp(cam_focus, ZOOM_NEAR * cam_zoom)
	camera.look_at(CAMERA_LOOK.lerp(cam_focus, ZOOM_TURN * cam_zoom))
	camera.h_offset = ZOOM_SHIFT.x * cam_zoom
	camera.v_offset = ZOOM_SHIFT.y * cam_zoom


func _proj(p: Vector3) -> Vector2:
	return camera.unproject_position(p)


func _proj_ring(c: Vector3, r: float, n := 24) -> PackedVector2Array:
	var pts := PackedVector2Array()
	for i in n:
		var a := TAU * i / n
		pts.append(_proj(c + Vector3(cos(a), 0.0, sin(a)) * r))
	return pts


func _draw_hud() -> void:
	_draw_lines()
	_draw_goal_balls()
	if not gift_cells.is_empty():
		var pulse := 0.25 + 0.15 * sin(Time.get_ticks_msec() / 150.0)
		for c in gift_cells:
			var cc := _cell_center3(c) + Vector3(0, 0.01, 0)
			var outline := PackedVector2Array()
			for q in _cell_corners(0.9):
				outline.append(_proj(cc + Vector3(q.x, 0, q.y)))
			hud.draw_colored_polygon(outline, Color(1, 1, 0.6, pulse))
			outline.append(outline[0])
			hud.draw_polyline(outline, Color(1, 1, 1, 0.6 + pulse), 3.0)  # an outline, so it also stands out on yellow cells
	if aim_v != Vector3.ZERO and (state == State.AIM or state == State.CPU_THINK):
		_draw_aim()
	_draw_pops()
	_draw_banner()
	_draw_miss_marks()
	_draw_panels()
	_draw_cpu_cursor()
	if show_debug:
		_text("DEBUG: バウンド目安 ON（F1 で切り替え）", Vector2(440, 200), 15, GOLD)
	if state == State.OVER:
		_draw_result()
	_draw_button(RULES_BUTTON, "ルール (H)")
	if rules_open:
		_draw_rules()


func _draw_aim() -> void:
	# the direction, as a dashed line on the floor. It fades out well before the grid, because
	# a line all the way there made aiming too easy.
	var from := Vector2(HAND.x, HAND.z)
	var dist := 0.5
	while dist < AIM_LINE_END:
		var a := from + aim_dir * dist
		var b := a + aim_dir * 0.35
		var fade := 1.0 - smoothstep(AIM_LINE_FADE, AIM_LINE_END, dist + 0.175)
		hud.draw_line(_proj(Vector3(a.x, 0.0, a.y)), _proj(Vector3(b.x, 0.0, b.y)), Color(1, 1, 1, 0.45 * fade), 3.0)
		dist += 0.6
	_draw_gauges()
	if aim_step == Aim.DIR:
		return
	# the slam: an arrow along the way down to the first bounce, thicker with more power. The
	# hops after it would give the answer away, so only F1 shows them.
	var power := aim_power if aim_step == Aim.POWER else 0.5
	var col := Color("ffe066").lerp(Color("ff4d4d"), power)
	var path := _predict(_shot_velocity(aim_dir, aim_tilt, power), 4 if show_debug else 0)
	for i in range(1, path.arcs.size()):
		# the hop's shadow on the floor, so its height can be read from above
		var a: Vector3 = path.arcs[i][0]
		var b: Vector3 = path.arcs[i][-1]
		hud.draw_line(_proj(Vector3(a.x, 0.0, a.z)), _proj(Vector3(b.x, 0.0, b.z)), Color(0, 0, 0, 0.35), 4.0)
	for i in path.arcs.size():
		var pts := PackedVector2Array()
		for p in path.arcs[i]:
			pts.append(_proj(p))
		var at: Vector3 = path.arcs[i][-1]
		var ring := _proj_ring(Vector3(at.x, 0.0, at.z), 0.22)
		ring.append(ring[0])
		hud.draw_polyline(ring, col, 2.5)
		if i > 0:
			hud.draw_polyline(pts, Color(1, 1, 1, 0.4), 4.0)
			continue
		var w := lerpf(4.0, 11.0, power)
		var tip := pts[-1]
		var d := (tip - pts[maxi(pts.size() - 6, 0)]).normalized()
		while pts.size() > 2 and pts[-1].distance_to(tip) < w * 2.0:  # room for the head
			pts.remove_at(pts.size() - 1)
		hud.draw_polyline(pts, col, w)
		var side := d.orthogonal() * w * 1.5
		hud.draw_colored_polygon(PackedVector2Array([tip, tip - d * w * 2.5 + side, tip - d * w * 2.5 - side]), col)


## The two gauges: a dial for the angle and a bar for the power. The one that is swinging
## is bright.
func _draw_gauges() -> void:
	# angle: a quarter dial seen from the side, turning about the ball
	var on := aim_step == Aim.TILT
	var ink := Color.WHITE if on else Color(1, 1, 1, 0.5)
	var c := TILT_GAUGE.position + Vector2(22, 34)
	var radius := 104.0
	hud.draw_rect(TILT_GAUGE, Color(0, 0, 0, 0.6))
	hud.draw_rect(TILT_GAUGE, ink, false, 3.0 if on else 1.5)
	var fan := PackedVector2Array([c])
	for k in 13:
		fan.append(c + Vector2.from_angle(_tilt_angle(k / 12.0)) * radius)
	hud.draw_colored_polygon(fan, Color(1, 1, 1, 0.15))
	for k in 5:
		var ray := Vector2.from_angle(_tilt_angle(k / 4.0))
		hud.draw_line(c + ray * (radius - 10.0), c + ray * radius, ink, 2.0)
	var needle := Vector2.from_angle(_tilt_angle(aim_tilt))
	if aim_step != Aim.DIR:
		hud.draw_line(c, c + needle * radius, Color("ffe066"), 5.0)
	hud.draw_circle(c, 8.0, TEAM_COLOR[current_team])
	_text("角度", TILT_GAUGE.position + Vector2(40, 22), 17, ink)
	_text("遠く", c + Vector2.from_angle(_tilt_angle(0.0)) * radius + Vector2(-2, 20), 14, ink)
	_text("高く", c + Vector2.from_angle(_tilt_angle(1.0)) * radius + Vector2(-34, 18), 14, ink)
	# power: a bar
	on = aim_step == Aim.POWER
	ink = Color.WHITE if on else Color(1, 1, 1, 0.5)
	var r := POWER_GAUGE
	hud.draw_rect(r, Color(0, 0, 0, 0.6))
	hud.draw_rect(Rect2(r.position, Vector2(r.size.x * aim_power, r.size.y)), Color("ffe066").lerp(Color("ff4d4d"), aim_power))
	for q in range(1, 4):  # quarter marks, to time against
		var x := r.position.x + r.size.x * q / 4.0
		hud.draw_line(Vector2(x, r.position.y), Vector2(x, r.end.y), Color(1, 1, 1, 0.3), 1.0)
	hud.draw_rect(r, ink, false, 3.0 if on else 1.5)
	_text("強さ", r.position + Vector2(0, -8), 17, ink)
	_text("弱", r.position + Vector2(-20, 17), 14, ink)
	_text("強", r.position + Vector2(r.size.x + 6, 17), 14, ink)


func _draw_cpu_cursor() -> void:
	if cpu_cursor == Vector2.INF:
		return
	var at := _proj(Vector3(cpu_cursor.x, 0.0, cpu_cursor.y))
	var shape := PackedVector2Array()
	for p in [Vector2(0, 0), Vector2(0, 26), Vector2(6, 20), Vector2(11, 30), Vector2(16, 27), Vector2(11, 18), Vector2(19, 18)]:
		shape.append(at + p)
	hud.draw_colored_polygon(shape, TEAM_COLOR[CPU])
	shape.append(shape[0])
	hud.draw_polyline(shape, Color.WHITE, 2.0)
	_text("CPU", at + Vector2(20, 36), 14, Color.WHITE)


func _draw_lines() -> void:
	for t in 2:
		for line in lines[t]:
			var a := _proj(_cell_center3(line.cells[0]) + Vector3(0, 0.05, 0))
			var b := _proj(_cell_center3(line.cells[-1]) + Vector3(0, 0.05, 0))
			var c: Color = TEAM_COLOR[t]
			hud.draw_line(a, b, Color(c, 0.5), 16.0 if line.bingo else 9.0)
			if line.bingo:
				_text("BINGO x%d" % BoardSim.BINGO_MULT, (a + b) / 2.0 + Vector2(-44, -14), 20, Color.WHITE)


## Thin rings around the balls that count for the goal card under the mouse (held by either
## side, or on offer). Only then, so nothing covers the balls during play.
func _draw_goal_balls() -> void:
	if state == State.OVER:
		return
	var cells := {}
	for t in 2:
		if goals[t] != "" and _held_goal_rect(t).has_point(mouse):
			var won := _goal_winner(board_grid, t)
			for c in _goal_progress(goals[t], board_grid, t if won == -1 else won).cells:
				cells[c] = true
	if state == State.GOAL:
		for i in goal_choices.size():
			if _goal_rect(i).has_point(mouse):
				for c in _goal_progress(goal_choices[i], board_grid, PLAYER).cells:
					cells[c] = true
	for c in cells:
		var ring := _proj_ring(_cell_center3(c) + Vector3(0, 0.02, 0), CUP_R * 1.1)
		ring.append(ring[0])
		hud.draw_polyline(ring, Color(0, 0, 0, 0.4), 4.0, true)  # so it also stands out on yellow cells
		hud.draw_polyline(ring, GOLD, 2.0, true)


func _draw_pops() -> void:
	var now := Time.get_ticks_msec()
	for p in pops:
		var age: float = (now - p.time) / float(POP_MSEC)
		if age >= 1.0:
			continue
		var ring := _proj_ring(p.pos + Vector3(0, 0.02, 0), CUP_R * (0.9 + age * 0.8))
		ring.append(ring[0])
		hud.draw_polyline(ring, Color(1, 1, 0.8, 1.0 - age), 3.0)


func _draw_miss_marks() -> void:
	var now := Time.get_ticks_msec()
	for m in miss_marks:
		var age: float = (now - m.time) / float(MISS_MARK_MSEC)
		if age >= 1.0:
			continue
		var a := 1.0 - age * age
		var p: Vector3 = m.pos
		var c := _proj(Vector3(p.x, BALL_R, p.z))
		if m.reason != MISS_OUT:
			hud.draw_circle(c, 9.0, Color(TEAM_COLOR[m.team], 0.5 * a))
		var s := 11.0
		var red := Color(1, 0.25, 0.2, a)
		hud.draw_line(c + Vector2(-s, -s), c + Vector2(s, s), red, 4.0)
		hud.draw_line(c + Vector2(-s, s), c + Vector2(s, -s), red, 4.0)
		var label: String = MISS_TEXT[m.reason] + "！"
		var at := c + Vector2(-30, -s - 8 - age * 20.0)
		hud.draw_string_outline(font, at, label, HORIZONTAL_ALIGNMENT_LEFT, -1, 22, 6, Color(0, 0, 0, a))
		_text(label, at, 22, Color(1, 0.9, 0.4, a))


## The rules cover the screen and stop everything: physics, timers, the CPU and the gauges.
func _show_rules(on: bool) -> void:
	rules_open = on
	get_tree().paused = on


func _show_banner(text: String, col: Color) -> void:
	banner = {"text": text, "col": col, "time": Time.get_ticks_msec()}


func _cpu_say(key: String) -> void:
	var said: String = cpu_line.get("text", "")
	var options: Array = CPU_LINES[key].filter(func(l: String): return l != said)
	cpu_line = {"key": key, "text": options.pick_random(), "time": Time.get_ticks_msec()}


## Lets the scoreboard count up (or down) to the real scores and notes every change.
func _follow_scores(delta: float) -> void:
	for t in 2:
		if scores[t] != last_scores[t]:
			gains[t] = {"pts": scores[t] - last_scores[t], "time": Time.get_ticks_msec()}
			last_scores[t] = scores[t]
		shown_scores[t] = move_toward(shown_scores[t], scores[t], delta * maxf(12.0, absf(scores[t] - shown_scores[t]) * 4.0))


## 0..1 over the given time since `time`, or 1 when it is over.
func _age(time: int, msec: int) -> float:
	return minf((Time.get_ticks_msec() - time) / float(msec), 1.0)


func _draw_panels() -> void:
	_draw_scoreboard()
	_draw_rounds()
	_draw_cpu_bubble()
	if state == State.OVER:
		return
	for t in 2:
		if goals[t] != "":
			_text("%sの札" % TEAM_NAME[t], Vector2(COLUMN_X[t] + 2, 134), 15, TEAM_COLOR[t].lightened(0.35))
			_draw_goal_card(goals[t], _held_goal_rect(t), TEAM_COLOR[t], _held_goal_rect(t).has_point(mouse), t)

	var title := Vector2(COLUMN_X[PLAYER] + 2, 270)
	if state == State.STAGE:
		_text("ステージを選ぶ", title, 18, Color.WHITE)
		for i in STAGES.size():
			var s: String = STAGES.keys()[i]
			var r := _card_rect(i)
			_panel(r, Color(1, 1, 1, 0.3), s == stage)
			_draw_stage_icon(s, r.position + Vector2(39, r.size.y / 2.0))
			_text(STAGES[s].name, r.position + Vector2(80, 32), 20, Color.WHITE)
			_text(STAGES[s].desc, r.position + Vector2(80, 58), 14, Color(1, 1, 1, 0.75))
	elif state == State.PLACE:
		_text("ギミックを選ぶ", title, 18, Color.WHITE)
		for i in choices.size():
			var r := _card_rect(i)
			_panel(r, Color(1, 1, 1, 0.3), i == selected)
			_draw_gimmick_icon(choices[i], r.position + Vector2(46, r.size.y / 2.0))
			_text(GIMMICK_NAME[choices[i]], r.position + Vector2(84, 30), 19, Color.WHITE)
			hud.draw_multiline_string(font, r.position + Vector2(84, 50), GIMMICK_DESC[choices[i]], HORIZONTAL_ALIGNMENT_LEFT, r.size.x - 92, 13, 2, Color(1, 1, 1, 0.7))
	elif state == State.GOAL:
		_text("目的の札を選ぶ", title, 18, Color.WHITE)
		_draw_map_legend(title + Vector2(146, -1))
		for i in goal_choices.size():
			_draw_goal_card(goal_choices[i], _goal_rect(i), Color.WHITE, _goal_rect(i).has_point(mouse), PLAYER)

	if message != "":
		# grows upward from the bottom left corner
		var w := COLUMN_W - 28.0
		var h := font.get_multiline_string_size(message, HORIZONTAL_ALIGNMENT_LEFT, w, 16).y
		var box := Rect2(COLUMN_X[PLAYER], 704 - h - 22, COLUMN_W, h + 22)
		_panel(box, Color(1, 1, 1, 0.2))
		hud.draw_multiline_string(font, box.position + Vector2(14, 11 + font.get_ascent(16)), message, HORIZONTAL_ALIGNMENT_LEFT, w, 16, -1, Color.WHITE)


## Both sides face to face: face and name at the ends, the scores in the middle,
## and a bar below that leans toward the leader.
func _draw_scoreboard() -> void:
	var mid := BOARD_RECT.get_center().x
	_panel(BOARD_RECT, Color(1, 1, 1, 0.25))
	for t in 2:
		var side := -1.0 if t == PLAYER else 1.0
		var on := _active_team() == t
		var half := Rect2(BOARD_RECT.position.x if t == PLAYER else mid + 46, BOARD_RECT.position.y, BOARD_RECT.size.x / 2.0 - 46, BOARD_RECT.size.y)
		_panel(half, Color(TEAM_COLOR[t], 1.0 if on else 0.35), false, Color(TEAM_COLOR[t], 0.35 if on else 0.13))
		_draw_face(t, Vector2(FACE_X[t], 54), 28.0)
		# the name, next to the face
		var x: float = FACE_X[t] - side * 42.0
		var name_w := bold.get_string_size(TEAM_NAME[t], HORIZONTAL_ALIGNMENT_LEFT, -1, 24).x
		_text(TEAM_NAME[t], Vector2(x if t == PLAYER else x - name_w, 63), 24, Color.WHITE, -1, bold)
		# the score jumps a little when it changes
		var size := 54
		if not gains[t].is_empty():
			var age := _age(gains[t].time, GAIN_MSEC)
			size += int(16.0 * maxf(1.0 - age * 4.0, 0.0))
			if age < 1.0:
				var pts: int = gains[t].pts
				_text_mid("%+d" % pts, Vector2(SCORE_X[t], 182 - age * 8.0), 30, Color(GOLD if pts > 0 else Color("ff9a9a"), minf(3.0 - age * 3.0, 1.0)), bold)
		_text_mid(str(roundi(shown_scores[t])), Vector2(SCORE_X[t], 73), size, Color.WHITE, bold)
	_text_mid("VS", Vector2(mid, 65), 28, Color(1, 1, 1, 0.55), bold)
	# the lead: even at 0 - 0, all the way at a lead of 30
	var bar := Rect2(BOARD_RECT.position.x + 8, BOARD_RECT.end.y + 4, BOARD_RECT.size.x - 16, 6)
	var cut := bar.size.x * (0.5 + clampf((shown_scores[PLAYER] - shown_scores[CPU]) / 30.0, -1.0, 1.0) * 0.45)
	hud.draw_rect(Rect2(bar.position, Vector2(cut, bar.size.y)), TEAM_COLOR[PLAYER])
	hud.draw_rect(Rect2(bar.position + Vector2(cut, 0), Vector2(bar.size.x - cut, bar.size.y)), TEAM_COLOR[CPU])
	hud.draw_rect(Rect2(bar.position + Vector2(cut - 2, -3), Vector2(4, bar.size.y + 6)), Color.WHITE)


## The whole game as one strip: a box per round with its goal card first, then its balls in
## throwing order. So it shows that a new card comes when the round's balls are gone.
func _draw_rounds() -> void:
	var gap := 14.0
	var w := (ROUNDS_RECT.size.x - gap * (ROUNDS - 1)) / ROUNDS
	var pulse := 0.5 + 0.5 * sin(Time.get_ticks_msec() / 200.0)
	for r in ROUNDS:
		var box := Rect2(ROUNDS_RECT.position + Vector2(r * (w + gap), 0), Vector2(w, ROUNDS_RECT.size.y))
		var now := r == round_i and state != State.STAGE
		var a := 1.0 if now else (0.35 if r < round_i else 0.7)
		_panel(box, Color(1, 1, 1, 0.25), now)
		if r > 0:
			var tip := box.position + Vector2(-3, box.size.y / 2.0)
			hud.draw_colored_polygon(PackedVector2Array([tip, tip + Vector2(-8, -6), tip + Vector2(-8, 6)]), Color(1, 1, 1, 0.6))
		_text("ラウンド %d" % (r + 1), box.position + Vector2(10, 22), 14, Color(GOLD if now else Color.WHITE, a), -1, bold if now else font)
		var card := Rect2(box.position + Vector2(91, 5), Vector2(18, 24))
		var picking := now and state == State.GOAL
		_fill(card.grow(2.0 * pulse) if picking else card, Color(GOLD, a), 3)
		_text_mid("札", card.get_center() + Vector2(0, 5), 13, Color(PANEL_COLOR, 1.0))
		for k in SHOTS_PER_ROUND * 2:
			var i := r * SHOTS_PER_ROUND * 2 + k
			var at := box.position + Vector2(122 + k * 20, box.size.y / 2.0)
			if i < shots_taken:
				hud.draw_arc(at, 6.0, 0, TAU, 16, Color(1, 1, 1, 0.3), 1.5, true)
				continue
			hud.draw_circle(at, 7.0, Color(TEAM_COLOR[_thrower(r, k)], a), true, -1.0, true)
			if i == shots_taken and (state == State.AIM or state == State.CPU_THINK):
				hud.draw_arc(at, 8.0 + 2.0 * pulse, 0, TAU, 24, Color.WHITE, 2.0, true)


## Whose move it is right now, -1 for nobody.
func _active_team() -> int:
	match state:
		State.GOAL, State.PLACE, State.GIFT:
			return PLAYER
		State.AIM, State.CPU_THINK, State.ROLLING:
			return current_team
	return -1


## "happy", "sad", "think" or "" (calm). The player's face mirrors what happened to the CPU.
func _mood(t: int) -> String:
	if state == State.OVER:
		if scores[0] == scores[1]:
			return ""
		return "happy" if scores[t] > scores[1 - t] else "sad"
	if t == CPU and state == State.CPU_THINK:
		return "think"
	if cpu_line.is_empty() or cpu_line.key == "start" or _age(cpu_line.time, SAY_MSEC) >= 1.0:
		return ""
	var mood: String = CPU_MOOD.get(cpu_line.key, "")
	if t == PLAYER:
		return {"happy": "sad", "sad": "happy", "": ""}[mood]
	return mood


## The player is a ball, the CPU a little robot.
func _draw_face(t: int, c: Vector2, r: float) -> void:
	var now := Time.get_ticks_msec() / 1000.0
	var mood := _mood(t)
	if mood == "happy":
		c.y -= absf(sin(now * 9.0)) * r * 0.18
	var col: Color = TEAM_COLOR[t]
	if t == CPU:
		hud.draw_line(c - Vector2(0, r * 0.8), c - Vector2(0, r * 1.2), col, r * 0.12)
		hud.draw_circle(c - Vector2(0, r * 1.25), r * 0.17, GOLD if mood == "think" and sin(now * 10.0) > 0.0 else Color.WHITE)
		_fill(Rect2(c - Vector2(r, r * 0.85), Vector2(r * 2.0, r * 1.7)), col, r * 0.45)
		_fill(Rect2(c - Vector2(r * 0.78, r * 0.6), Vector2(r * 1.56, r * 1.2)), Color("12233a"), r * 0.3)
	else:
		hud.draw_circle(c, r, col)
		hud.draw_circle(c + Vector2(-0.35, -0.5) * r, r * 0.2, Color(1, 1, 1, 0.35))
	var ink := Color("9be0ff") if t == CPU else Color("40120d")
	var w := r * 0.12
	var look := Vector2(sin(now * 2.3) * r * 0.12, -r * 0.08) if mood == "think" else Vector2.ZERO
	var blink := fmod(now + t * 1.7, 3.7) < 0.12
	for side in [-1.0, 1.0]:
		var eye: Vector2 = c + Vector2(side * r * 0.36, -r * 0.12) + look
		if mood == "happy":
			hud.draw_arc(eye + Vector2(0, r * 0.08), r * 0.17, PI, TAU, 10, ink, w)
		elif blink:
			hud.draw_line(eye - Vector2(r * 0.15, 0), eye + Vector2(r * 0.15, 0), ink, w)
		else:
			hud.draw_circle(eye, r * 0.14, ink)
	var mouth := c + Vector2(0, r * 0.2)
	match mood:
		"happy":
			hud.draw_arc(mouth, r * 0.28, 0.1, PI - 0.1, 12, ink, w)
		"sad":
			hud.draw_arc(mouth + Vector2(0, r * 0.32), r * 0.22, PI + 0.3, TAU - 0.3, 12, ink, w)
		"think":
			hud.draw_circle(mouth + Vector2(0, r * 0.12), r * 0.09, ink)
		_:
			hud.draw_arc(mouth - Vector2(0, r * 0.06), r * 0.25, 0.5, PI - 0.5, 10, ink, w)


func _draw_cpu_bubble() -> void:
	if cpu_line.is_empty():
		return
	var age := _age(cpu_line.time, SAY_MSEC)
	if age >= 1.0 and state != State.OVER and state != State.STAGE:
		return
	var w := font.get_string_size(cpu_line.text, HORIZONTAL_ALIGNMENT_LEFT, -1, 17).x + 28.0
	var r := Rect2(1046, 28, w, 40)
	_fill(r, Color.WHITE, 12)
	hud.draw_colored_polygon(PackedVector2Array([Vector2(1048, 40), Vector2(1034, 50), Vector2(1048, 56)]), Color.WHITE)
	_text(cpu_line.text, Vector2(r.position.x + 14, 54), 17, Color("1d2a3a"))


## A band across the open floor that says whose turn it is. It slides in and fades out.
func _draw_banner() -> void:
	if banner.is_empty() or state == State.OVER:
		return
	var age := _age(banner.time, BANNER_MSEC)
	if age >= 1.0:
		return
	var a := minf(age * 8.0, 1.0) * minf((1.0 - age) * 4.0, 1.0)
	var h := 70.0 * minf(age * 8.0, 1.0)
	var y := 420.0
	hud.draw_rect(Rect2(0, y - h / 2.0, 1280, h), Color(PANEL_COLOR, 0.8 * a))
	for edge in [-1.0, 1.0]:
		hud.draw_rect(Rect2(0, y + edge * h / 2.0 - 2.0, 1280, 4), Color(banner.col, a))
	_text_mid(banner.text, Vector2(640 - 220.0 * pow(1.0 - minf(age * 4.0, 1.0), 3.0), y + 14), 40, Color(1, 1, 1, a), bold)


func _draw_result() -> void:
	hud.draw_rect(Rect2(0, 0, 1280, 720), Color(0, 0, 0, 0.45))
	var lead := signi(scores[PLAYER] - scores[CPU])
	var col: Color = [TEAM_COLOR[CPU], Color.WHITE, TEAM_COLOR[PLAYER]][lead + 1]
	var box := Rect2(340, 170, 600, 370)
	_panel(box, col, false, Color(PANEL_COLOR, 0.97))
	_text_mid(message, Vector2(640, 238), 44, col.lightened(0.3), bold)
	for t in 2:
		var x := 470.0 if t == PLAYER else 810.0
		_draw_face(t, Vector2(x, 318), 42.0)
		_text_mid(TEAM_NAME[t], Vector2(x, 392), 18, Color(1, 1, 1, 0.8))
		_text_mid(str(scores[t]), Vector2(570.0 if t == PLAYER else 710.0, 342), 62, Color.WHITE, bold)
		_text_mid("うち札 %d 点" % goal_points[t], Vector2(x, 418), 15, GOLD)
	_text_mid("-", Vector2(640, 338), 48, Color(1, 1, 1, 0.5), bold)
	_draw_button(AGAIN_BUTTON, "もう一度 (R)")


func _draw_rules() -> void:
	hud.draw_rect(Rect2(0, 0, 1280, 720), Color(0, 0, 0, 0.6))
	_panel(RULES_BOX, Color(1, 1, 1, 0.4), false, Color(PANEL_COLOR, 0.98))
	_text("ルール", RULES_BOX.position + Vector2(32, 50), 30, Color.WHITE, -1, bold)
	_text("%s・クリックで閉じる" % STAGES[stage].name, RULES_BOX.position + Vector2(150, 48), 15, Color(1, 1, 1, 0.6))
	var hex := stage == "hex"
	var parts := [
		["投げ方", "向き、角度、強さの順にクリックで決めて、ボールを手前の床に叩きつける。跳ね返ったボールが奥のマスへ飛んでいく。"],
		["得点", "自分のボールが%sに 2 つ以上並ぶと、そのマスの数字の合計が得点。" % ("縦か斜め" if hex else "縦か横")
			+ "\n%sがぜんぶ揃うと BINGO！ 得点 %d 倍。" % ["%d マス以上の列" % HEX_BINGO_MIN if hex else "1 列", BoardSim.BINGO_MULT]],
		["はずれ", "場外：台の縁から落ちた\nとどかず：マスまで届かなかった\nノーバウンド：床で跳ねずにマスへ入った"
			+ "\nマスの上を低く通ったボールは、近くの空いた穴に必ず落ちる。"
			+ "\nはずれると、相手が光る %d マスから 1 つ選んでボールを置ける。" % GIFT_CHOICES],
		["目的の札", "お互い %d 球投げると次のラウンドになり、新しい札を %d 枚から 1 枚選ぶ（負けている側が先）。形の札は回しても裏返しても OK。" % [SHOTS_PER_ROUND, CHOICES]
			+ "\n図の緑は置ける範囲、黄色は置く個数の例。緑の中ならどこでもいい。"
			+ "\n前のラウンドから盤にある自分のボールも数える。札にマウスを重ねると、数えているボールに輪が出る。"
			+ "\nラウンドの終わりに達成していれば札の点が入る（いくつ作っても 1 回分）。未達成で相手がその形を作っていたら、相手が半分を横取り。"
			+ "\n最終ラウンドは札の点が %d 倍。" % GOAL_LAST_MULT],
		["ギミック", "毎ラウンド、お互い 1 つずつ置く。マスの上には置けない。右クリックかホイールで回転。\n空中のものは棒で床に立つ。棒の根元の位置を決める。"],
		["キー", "H：ルール　R：やり直し・ステージ選び\nスペース：投げるときのクリックの代わり\nF1：バウンドの目安（デバッグ）"],
	]
	var w := RULES_BOX.size.x / 2.0 - 52.0
	for col in 2:
		var at := RULES_BOX.position + Vector2(32 + col * (w + 40), 98)
		for part in parts.slice(col * 3, col * 3 + 3):
			_text(part[0], at, 19, GOLD, -1, bold)
			hud.draw_multiline_string(font, at + Vector2(0, 28), part[1], HORIZONTAL_ALIGNMENT_LEFT, w, 16, -1, Color(1, 1, 1, 0.9))
			at.y += 28.0 + font.get_multiline_string_size(part[1], HORIZONTAL_ALIGNMENT_LEFT, w, 16).y + 22.0


func _draw_button(r: Rect2, label: String) -> void:
	_panel(r, Color(1, 1, 1, 0.5), r.has_point(mouse))
	_text_mid(label, r.get_center() + Vector2(0, 6), 17, Color.WHITE, bold)


## A rounded box with an outline, which turns gold when it is picked or pointed at.
func _panel(r: Rect2, line: Color, lit := false, back := PANEL_COLOR) -> void:
	_fill(r, back.lightened(0.12) if lit else back, 10, GOLD if lit else line)


func _fill(r: Rect2, col: Color, radius: float, line := Color.TRANSPARENT) -> void:
	var sb := StyleBoxFlat.new()
	sb.bg_color = col
	sb.set_corner_radius_all(int(radius))
	if line.a > 0.0:
		sb.border_color = line
		sb.set_border_width_all(2)
	hud.draw_style_box(sb, r)


## Team t's card, with how far t's balls on the board already get it.
func _draw_goal_card(goal: String, r: Rect2, col: Color, hover: bool, t: int) -> void:
	_panel(r, Color(col, 0.5), hover)
	_draw_goal_map(goal, r.position + Vector2(12, 12))
	_text(goal_cards[goal].name, r.position + Vector2(80, 32), 20, Color.WHITE)
	_text("+%d" % _goal_value(goal), r.position + Vector2(r.size.x - 62, 34), 24, Color("ffe066"))
	_text(goal_cards[goal].desc, r.position + Vector2(80, 58), 14, Color(1, 1, 1, 0.75))
	var done := _goal_progress(goal, board_grid, t)
	var at := r.position + Vector2(14, 91)
	if done.need > 0 and _goal_need(goal, board_grid, 1 - t) == 0:
		_text("%sが達成中！ このままだと横取り +%d" % [TEAM_NAME[1 - t], int(_goal_value(goal) * GOAL_STEAL)], at, 14, Color("ff9d8a"), -1, bold)
		return
	if done.need == GOAL_NEVER:
		_text("もう作れる場所がない", at, 15, Color(1, 1, 1, 0.6))
		return
	var have: int = done.n - done.need
	for i in done.n:  # one dot per ball, filled for the ones on the board
		var dot := at + Vector2(7 + i * 19, -5)
		hud.draw_circle(dot, 7.0, TEAM_COLOR[t] if i < have else Color(1, 1, 1, 0.12))
		hud.draw_arc(dot, 7.0, 0, TAU, 20, GOLD if i < have else Color(1, 1, 1, 0.45), 2.0, true)
	if done.need == 0:  # a card pays once, however often its shape is made
		_text("%d/%d 達成！ 点は 1 回分だけ" % [done.n, done.n], at + Vector2(86, 0), 14, GOLD, -1, bold)
		return
	_text("%d / %d 個" % [have, done.n], at + Vector2(88, 0), 15, Color.WHITE, -1, bold)
	_text("あと %d つ" % done.need, at + Vector2(170, 0), 15, GOLD if done.need == 1 else Color(1, 1, 1, 0.75), -1, bold)


## What the two colors on the small maps mean.
func _draw_map_legend(at: Vector2) -> void:
	for part in [[ZONE_COLOR, "置ける範囲"], [GOLD, "置く例"]]:
		hud.draw_rect(Rect2(at + Vector2(0, -11), Vector2(11, 11)), part[0])
		_text(part[1], at + Vector2(16, 0), 13, Color(1, 1, 1, 0.8))
		at.x += 94.0


## The board in small (far edge up): an example of the balls the card needs, and around it the
## rest of its zone if it has one.
func _draw_goal_map(goal: String, at: Vector2) -> void:
	# of all the ways to do it, the one nearest to the middle of the board
	var cells := []
	var need := 0
	var best := INF
	for way in goal_ways[goal]:
		if way.cells.is_empty():
			continue
		var box := Rect2(_map_pos(way.cells[0]), Vector2.ZERO)
		for c in way.cells:
			box = box.expand(_map_pos(c))
		var d := box.get_center().length()
		if d < best - 0.001:
			best = d
			cells = way.cells
			need = way.n
	var sample := []
	for i in mini(need, cells.size()):  # spread over the zone, so it doesn't look like a fixed shape
		sample.append(cells[int((i + 0.5) * cells.size() / need)])
	if goal == "wings":  # one ball in each of two whole columns: the zone is both
		cells = board_cells.filter(func(c: Vector2i): return c.x % (COLS - 1) == 0)
	for c in board_cells:
		var col := GOLD if c in sample else (ZONE_COLOR if c in cells else Color(1, 1, 1, 0.13))
		var mid := at + Vector2(27, 27) + _map_pos(c) * 11.0
		hud.draw_colored_polygon(Transform2D(0.0, mid) * _cell_corners(10.0), col)


## A cell's place on the small map: cells from the middle of the board.
func _map_pos(c: Vector2i) -> Vector2:
	var p := _cell_center3(c)
	return Vector2(p.x, p.z - (GRID_Z0 + GRID_Z1) * 0.5) / CELL


func _draw_stage_icon(s: String, at: Vector2) -> void:
	if s == "hex":
		for d in [Vector2.ZERO, Vector2(0, -1), Vector2(0, 1), Vector2(HEX_PITCH, 0.5), Vector2(HEX_PITCH, -0.5), Vector2(-HEX_PITCH, 0.5), Vector2(-HEX_PITCH, -0.5)]:
			var pts := PackedVector2Array()
			for i in 6:
				pts.append(at + d * 19.0 + Vector2.from_angle(TAU * i / 6.0) * 10.0)
			hud.draw_colored_polygon(pts, Color("7fd0a0"))
	else:
		for k in 9:
			hud.draw_rect(Rect2(at + Vector2(k % 3 - 1, k / 3 - 1) * 19.0 - Vector2(8.5, 8.5), Vector2(17, 17)), Color("7fd0a0"))


func _draw_gimmick_icon(type: String, c: Vector2) -> void:
	match type:
		"bumper":
			hud.draw_circle(c, 22, Color("ff9f1c"))
			hud.draw_circle(c, 12, Color("ffd166"))
		"wall":
			var axis := Vector2(1, -1).normalized() * 30.0
			hud.draw_line(c - axis, c + axis, Color("e8e8e8"), 8.0)
		"spinner":
			var axis := Vector2(1, -0.35).normalized() * 30.0
			hud.draw_line(c - axis, c + axis, Color("b39dff"), 9.0)
			hud.draw_circle(c, 7, Color("e0e0ff"))
			hud.draw_arc(c, 34, -0.6, 0.6, 10, Color(1, 1, 1, 0.6), 2.0)
			hud.draw_arc(c, 34, PI - 0.6, PI + 0.6, 10, Color(1, 1, 1, 0.6), 2.0)
		"trampoline":
			hud.draw_circle(c, 24, Color("ff5fa2"))
			hud.draw_circle(c, 16, Color("ffd1e6"))
			hud.draw_line(c + Vector2(0, -6), c + Vector2(0, -30), Color.WHITE, 2.0)
			hud.draw_colored_polygon(PackedVector2Array([c + Vector2(0, -36), c + Vector2(-6, -26), c + Vector2(6, -26)]), Color.WHITE)
		"ramp":
			hud.draw_colored_polygon(PackedVector2Array([c + Vector2(-26, 14), c + Vector2(26, 14), c + Vector2(26, -14)]), Color("4dd0a8"))
			hud.draw_arc(c + Vector2(20, -14), 18, -PI * 0.9, -PI * 0.4, 8, Color.WHITE, 2.0)
		"fan":
			hud.draw_rect(Rect2(c + Vector2(-28, -22), Vector2(14, 44)), Color("3f8fb5"))
			for k in 3:
				var y := (k - 1) * 14.0
				hud.draw_line(c + Vector2(-8, y), c + Vector2(20, y), Color("e4f6ff"), 3.0)
				hud.draw_colored_polygon(PackedVector2Array([c + Vector2(28, y), c + Vector2(18, y - 5), c + Vector2(18, y + 5)]), Color("e4f6ff"))
		"sticky":
			hud.draw_circle(c, 25, Color("a6c93a"))
			hud.draw_circle(c + Vector2(-8, 6), 8, Color("d7ee7a"))
			hud.draw_circle(c + Vector2(9, 1), 6, Color("d7ee7a"))
			hud.draw_circle(c + Vector2(-1, -13), 5, Color("d7ee7a"))
		"balloon":
			_draw_pole_icon(c)
			hud.draw_circle(c + Vector2(0, -10), 18, Color("ff9f1c"))
			hud.draw_rect(Rect2(c + Vector2(-18, -13), Vector2(36, 6)), Color("ffd166"))
		"ring":
			_draw_pole_icon(c)
			hud.draw_circle(c + Vector2(0, -10), 20, Color("1b2230"))
			hud.draw_arc(c + Vector2(0, -10), 19, 0.0, TAU, 28, Color("3ddc97"), 5.0)
		"magnet":
			_draw_pole_icon(c)
			hud.draw_circle(c + Vector2(0, -10), 12, Color("d9364f"))
			hud.draw_rect(Rect2(c + Vector2(-12, -12), Vector2(24, 4)), Color("f2f2f2"))
			for k in 2:
				hud.draw_arc(c + Vector2(0, -10), 19 + k * 7, -0.7, 0.7, 10, Color(1, 0.6, 0.68, 0.8 - k * 0.3), 2.0)
				hud.draw_arc(c + Vector2(0, -10), 19 + k * 7, PI - 0.7, PI + 0.7, 10, Color(1, 0.6, 0.68, 0.8 - k * 0.3), 2.0)


## The pole under the icon of a floating gimmick.
func _draw_pole_icon(c: Vector2) -> void:
	hud.draw_line(c + Vector2(0, -10), c + Vector2(0, 32), Color("b07a4d"), 4.0)
	hud.draw_line(c + Vector2(-9, 32), c + Vector2(9, 32), Color("b07a4d"), 4.0)


func _card_rect(i: int) -> Rect2:
	return Rect2(COLUMN_X[PLAYER], 278 + i * 88, COLUMN_W, 78)


## Where the card a side holds this round is shown.
func _held_goal_rect(t: int) -> Rect2:
	return Rect2(COLUMN_X[t], 142, COLUMN_W, GOAL_CARD_H)


func _goal_rect(i: int) -> Rect2:
	return Rect2(COLUMN_X[PLAYER], 278 + i * (GOAL_CARD_H + 8), COLUMN_W, GOAL_CARD_H)


func _text(s: String, p: Vector2, size: int, col: Color, width := -1.0, f: Font = null) -> void:
	hud.draw_string(f if f != null else font, p, s, HORIZONTAL_ALIGNMENT_LEFT, width, maxi(size, 8), col)


## The same, but centered on p.x.
func _text_mid(s: String, p: Vector2, size: int, col: Color, f: Font = null) -> void:
	var w := (f if f != null else font).get_string_size(s, HORIZONTAL_ALIGNMENT_LEFT, -1, size).x
	_text(s, p - Vector2(w / 2.0, 0), size, col, -1, f)


# --- helpers -----------------------------------------------------------------

func _wait(sec: float) -> void:
	if autoplay and not realtime:
		await get_tree().process_frame
	else:
		await get_tree().create_timer(sec, false).timeout  # stands still while the rules are open


func _log(s: String) -> void:
	if autoplay or calib or mousebot or OS.is_debug_build():
		print(s)


## Saves a screenshot (with --shots <dir>), so a windowed autoplay run can be checked.
func _snap(tag: String) -> void:
	if shot_dir == "" or (shot_n >= 40 and tag != "over"):
		return
	await RenderingServer.frame_post_draw
	await RenderingServer.frame_post_draw  # the first one can still be the old frame
	var img := get_viewport().get_texture().get_image()
	img.save_png("%s/%02d_%s.png" % [shot_dir, shot_n, tag])
	shot_n += 1


## --mousebot: plays the human side through real input events, like a mouse would.
func _run_mousebot() -> void:
	var bot_stage := stage  # from --stage
	while state != State.OVER:
		await _wait(0.3)
		_log("mousebot: %s" % State.keys()[state])
		match state:
			State.STAGE:
				_bot_move(_card_rect(STAGES.keys().find(bot_stage)).get_center())
				await _wait(0.3)
				await _snap("stage_pick")
				_bot_click(_card_rect(STAGES.keys().find(bot_stage)).get_center(), MOUSE_BUTTON_LEFT)
			State.GOAL:
				_bot_move(_goal_rect(goal_choices.size() - 1).get_center())
				await _wait(0.3)
				await _snap("goal_pick")  # before the click closes the cards
				_bot_click(_goal_rect(goal_choices.size() - 1).get_center(), MOUSE_BUTTON_LEFT)
			State.PLACE:
				_bot_click(_card_rect(CHOICES - 1).get_center(), MOUSE_BUTTON_LEFT)
				_bot_click(_proj(Vector3(1.0, 0, -5.0)), MOUSE_BUTTON_RIGHT)  # rotate once
				for k in 20:
					var p := Vector3(randf_range(PLACE_MIN.x, PLACE_MAX.x), 0.0, randf_range(PLACE_MIN.y, PLACE_MAX.y))
					if _can_place(choices[selected], Vector2(p.x, p.z), ghost_rot):
						_bot_move(_proj(p))
						await _wait(0.2)
						await _snap("player_place")
						_bot_click(_proj(p), MOUSE_BUTTON_LEFT)
						break
			State.AIM:
				# point somewhere, then click three times: direction, power, height
				var at := _proj(Vector3(randf_range(-2.0, 2.0), 0.0, -8.0))
				_bot_move(at)
				_bot_click(at, MOUSE_BUTTON_LEFT)
				if shots_taken == 0 or shots_taken == 1:
					await _bot_check_rules()
				await _wait(randf_range(0.2, 1.2))
				_bot_click(at, MOUSE_BUTTON_LEFT)
				await _wait(randf_range(0.1, 1.2))
				await _snap("player_aim")
				_bot_click(at, MOUSE_BUTTON_LEFT)
			State.GIFT:
				_bot_click(_proj(_cell_center3(gift_cells.pick_random())), MOUSE_BUTTON_LEFT)


## Opens the rules in the middle of a throw: the gauge must stand still, and the click that
## closes them must not count as a throw click.
func _bot_check_rules() -> void:
	_bot_click(RULES_BUTTON.get_center(), MOUSE_BUTTON_LEFT)
	var step := aim_step
	var at := gauge_t
	await _snap("rules")
	await get_tree().create_timer(0.5).timeout
	if not rules_open or gauge_t != at:
		push_error("the rules did not stop the game")
	_bot_click(Vector2(640, 400), MOUSE_BUTTON_LEFT)
	if rules_open or get_tree().paused or aim_step != step:
		push_error("closing the rules went wrong")
	_log("mousebot: rules checked")


func _bot_move(at: Vector2) -> void:
	var m := InputEventMouseMotion.new()
	m.position = at
	m.global_position = at
	get_viewport().push_input(m, true)
	Input.warp_mouse(at)


func _bot_button(at: Vector2, pressed: bool, button := MOUSE_BUTTON_LEFT) -> void:
	var e := InputEventMouseButton.new()
	e.position = at
	e.global_position = at
	e.button_index = button
	e.pressed = pressed
	get_viewport().push_input(e, true)


func _bot_click(at: Vector2, button: MouseButton) -> void:
	_bot_button(at, true, button)
	_bot_button(at, false, button)


## --calib: throws straight shots at every power on an empty board and prints where they
## end up, to fill in CALIB. `--tilt 0..1` tries another angle than the CPU's.
func _run_calibration() -> void:
	await get_tree().physics_frame
	var results := {}
	var li := OS.get_cmdline_user_args().find("--tilt")
	var tilt := float(OS.get_cmdline_user_args()[li + 1]) if li >= 0 else CPU_TILT
	for pi_ in 21:
		var power := pi_ / 20.0
		var dists := []
		var outcome := {"cup": 0, "out": 0, "short": 0, "flat": 0}
		for k in CALIB_THROWS:
			var ang := deg_to_rad(randf_range(-6.0, 6.0))
			var v := _shot_velocity(Vector2(0, -1).rotated(ang), tilt, power)
			var b := _spawn_ball(HAND, v, 0, false)
			roll_time = 0.0
			rest_time = 0.0
			while not _track_balls(1.0 / PHYSICS_HZ) and roll_time < MAX_ROLL_TIME:
				await get_tree().physics_frame
				roll_time += 1.0 / PHYSICS_HZ
			var p: Vector3 = (b.body as Node3D).global_position
			if b.out:
				outcome.out += 1
			elif _cell_of(p).x < 0:
				outcome.short += 1
				dists.append(HAND.z - p.z)
			else:
				dists.append(HAND.z - p.z)
				if _cup_of(p).x >= 0:
					outcome.cup += 1
				else:
					outcome.flat += 1
			(b.body as Node).queue_free()
			balls.clear()
			await get_tree().physics_frame
		dists.sort()
		var mean := 0.0
		for d in dists:
			mean += d
		mean = mean / dists.size() if not dists.is_empty() else 0.0
		print("power %.2f  mean %.2f  dists %s  %s" % [power, mean, dists.map(func(x): return snappedf(x, 0.1)), outcome])
		results[power] = mean
	get_tree().quit()
