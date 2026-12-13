--!strict
-- アリーナ（道路・歩道・防壁）・街（建物と小物のジオラマ）・ライティングの生成と、街のリセット
-- Phase 7：テスト用の灰色の箱庭を、本番ステージ「町」のジオラマに作り変えた。
-- ・破壊対象のパーツ（Destructible_* タグ）には、属性 BuildingId を付ける（spec の catalogId は種類の名前としてだけ残す。
--   Phase 9 の図鑑は、建物ではなく収集物（COLLECTIBLE_DESIGNS）を集める）
-- ・飾り（Decor）は破壊対象ではない見た目だけのパーツ。破壊対象（または土台）の子に置き、StageWeld ではない溶接で固定する。
--   当たり判定・クエリ・接触を切り、質量も持たない（Massless）ので、物理と判定の負荷を増やさない。
--   破壊対象と一緒に飛び、破片の上限（MaxDebris）と寿命（DebrisLifetime）で破壊対象と一緒に消える
-- ・看板・ロゴは文字を使わず、図形パーツの組み合わせ（アイコン）で表す
-- ・寸法・配置・色はこのファイルの設定テーブル、アリーナの見た目とライティングは Config

local AssetService = game:GetService("AssetService")
local CollectionService = game:GetService("CollectionService")
local Lighting = game:GetService("Lighting")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local ServerStorage = game:GetService("ServerStorage")
local Workspace = game:GetService("Workspace")

local Shared = ReplicatedStorage:WaitForChild("Shared")
local Config = require(Shared:WaitForChild("Config"))
local FieldProps = require(script.Parent.FieldProps)
local MuseumStage = require(script.Parent.MuseumStage)
local TempleStage = require(script.Parent.TempleStage)
local PlanetStage = require(script.Parent.PlanetStage)

local StageKit = require(script.Parent.StageKit)

type DestructibleKind = StageKit.DestructibleKind
type ShapeName = StageKit.ShapeName
type PartSpec = StageKit.PartSpec
type DecorSpec = StageKit.DecorSpec
type BallastSpec = StageKit.BallastSpec
type LightSpec = StageKit.LightSpec
type BuildingSpec = StageKit.BuildingSpec

-- アイコン（看板・ロゴ）：単位正方形（-0.5〜0.5）の中の線（光る棒をつなぐ）と塗りの四角
type IconStroke = { points: { Vector2 }, closed: boolean, color: Color3 }
type IconBlock = { center: Vector2, size: Vector2, color: Color3 }
type Icon = { strokes: { IconStroke }, blocks: { IconBlock } }

local function rgb(r: number, g: number, b: number): Color3
	return Color3.fromRGB(r, g, b)
end

-- ============================================================
-- 設定テーブル（寸法・配置・色はすべてここに集約）
-- ============================================================

-- 歩道ブロック（道路より Config.ArenaStyle.SidewalkHeight だけ高い）。建物と街の小物はこの上、車は道路に置く。
-- 中央の大通り（X = ±12）・横の通り（Z = -72〜-84）・反射壁沿いの道（|X| = 48〜60）は道路。
-- 反射壁沿いの道は、弾が壁で反射して奥へ回り込むための通路として、建物を置かずに空けておく
local BLOCKS: { { name: string, minX: number, maxX: number, minZ: number, maxZ: number } } = {
	{ name = "FrontLeft", minX = -48, maxX = -12, minZ = -72, maxZ = -40 },
	{ name = "FrontRight", minX = 12, maxX = 48, minZ = -72, maxZ = -40 },
	{ name = "BackLeft", minX = -48, maxX = -12, minZ = -124, maxZ = -84 },
	{ name = "BackRight", minX = 12, maxX = 48, minZ = -124, maxZ = -84 },
	{ name = "GasLot", minX = -12, maxX = 12, minZ = -124, maxZ = -94 },
}

-- 道路標示
local STREET = {
	-- 大通りの中央線（黄色の2本線）
	CenterLine = { minZ = -94, maxZ = -40 },
	-- 白の破線（axis：線が伸びる向き、fixed：もう一方の座標）
	DashedLines = {
		{ axis = "X", fixed = -78, from = -48, to = -12 },
		{ axis = "X", fixed = -78, from = 12, to = 48 },
		{ axis = "Z", fixed = -54, from = -128, to = -4 },
		{ axis = "Z", fixed = 54, from = -128, to = -4 },
	},
	-- 横断歩道（axis：縞が並ぶ向き、span：縞を並べる幅）
	Crosswalks = {
		{ axis = "X", center = Vector2.new(0, -37.5), span = 22 },
		{ axis = "Z", center = Vector2.new(-15.5, -78), span = 11 },
		{ axis = "Z", center = Vector2.new(15.5, -78), span = 11 },
	},
}

-- 第3弾：巨大スケール化。上の歩道ブロック・道路標示と、下の buildLayout の建物の原点は「元の街の座標」で書き、
-- ここと buildBuilding で WORLD 倍に広げる（建物の中の寸法は、建物ごとの倍率 BuildingSpec.scale で大きくする）
local WORLD = Config.WorldScale
for _, blk in BLOCKS do
	blk.minX *= WORLD
	blk.maxX *= WORLD
	blk.minZ *= WORLD
	blk.maxZ *= WORLD
end
STREET.CenterLine.minZ *= WORLD
STREET.CenterLine.maxZ *= WORLD
for _, line in STREET.DashedLines do
	line.fixed *= WORLD
	line.from *= WORLD
	line.to *= WORLD
end
for _, cw in STREET.Crosswalks do
	cw.center *= WORLD
	cw.span *= WORLD
end

-- 色
local PALETTE = {
	Pillar = rgb(225, 222, 214),
	TowerA = rgb(226, 206, 176), -- ベージュのピロティビル
	TowerB = rgb(140, 160, 186), -- 青灰色のオフィスビル
	TowerC = rgb(196, 112, 92), -- れんが色のピロティビル
	Band = rgb(80, 82, 92), -- 各階の帯・屋上の縁
	Window = rgb(120, 210, 255), -- 水色に光る窓ガラス
	WindowTransparency = 0.25,
	WindowReflectance = 0.15,
	ShopGlass = rgb(170, 225, 255),
	ShopGlassTransparency = 0.45,
	SignBoard = rgb(32, 32, 42),
	Roof = rgb(70, 72, 80),
	Metal = rgb(196, 202, 212), -- 給水塔の銀色
	DarkMetal = rgb(70, 74, 82),
	Ac = rgb(170, 172, 176),
	Canopy = rgb(240, 240, 236),
	GasRed = rgb(220, 40, 40),
	Pump = rgb(225, 45, 40),
	PumpTop = rgb(245, 245, 245),
	Screen = rgb(90, 230, 255),
	Hose = rgb(25, 25, 28),
	Kiosk = rgb(235, 232, 224),
	Concrete = rgb(175, 172, 166),
	Drum = rgb(215, 40, 35),
	DrumRing = rgb(140, 25, 22),
	Pedestal = rgb(60, 50, 72),
	Gold = rgb(255, 205, 50),
	CarGlass = rgb(36, 46, 62),
	Tire = rgb(22, 22, 24),
	HeadLight = rgb(255, 250, 210),
	TailLight = rgb(255, 40, 40),
	TruckCargo = rgb(240, 240, 240),
	Pole = rgb(60, 64, 72),
	LampHead = rgb(255, 236, 180),
	SignalRed = rgb(255, 50, 40),
	SignalOff = rgb(60, 60, 40),
	SignalGreen = rgb(60, 255, 120),
	Hydrant = rgb(225, 40, 40),
	Wood = rgb(160, 110, 60),
	Trunk = rgb(110, 75, 45),
	Leaf1 = rgb(70, 170, 60),
	Leaf2 = rgb(110, 205, 80),
	Planter = rgb(90, 85, 80),
	VendingPanel = rgb(235, 245, 255),
	Goods = { rgb(255, 90, 90), rgb(255, 200, 60), rgb(90, 200, 255), rgb(120, 230, 120), rgb(230, 120, 255), rgb(255, 150, 60) },
	CarColors = { rgb(220, 40, 50), rgb(40, 110, 230), rgb(255, 200, 40), rgb(40, 190, 120) },
}

-- アイコンの色
local ICON_COLORS = {
	Star = rgb(255, 230, 60),
	Bolt = rgb(80, 220, 255),
	DonutOuter = rgb(255, 110, 200),
	DonutInner = rgb(255, 210, 240),
	Fuel = rgb(255, 200, 40),
	Cup = rgb(255, 255, 255),
	Steam = rgb(255, 170, 90),
	Bun = rgb(255, 170, 60),
	Lettuce = rgb(110, 230, 80),
	Cheese = rgb(255, 225, 60),
	Patty = rgb(190, 70, 45),
	Gold = rgb(255, 210, 60),
}

-- 基本価値（属性 BaseValue）。数が多い小さなパーツは低め、看板・車は高めにする（タグの既定値は Config.BaseValueByTag）
local VALUE = {
	Window = 300,
	LobbyWall = 300, -- 1階の側面・背面の壁（窓ガラスと同じ扱い）
	Goods = 200,
	NeonSign = 2500,
	Car = 1500,
}

-- ビル（ピロティ／ガラスのエントランス＋上階）
local TOWER = {
	ColumnSize = 1.6,
	LobbyWallThickness = 0.6, -- 1階の側面・背面の壁の厚み
	LobbyWallDarken = 0.15, -- 1階の壁は上階の壁の色を少し暗くする
	WindowGap = 0.9, -- 窓と窓の間隔（第3弾：窓を細かく並べるため 1.2 → 0.9）
	WindowHeightRatio = 0.55, -- 階の高さに対する窓の高さ
	WindowThickness = 0.3,
	BallastWidth = 3.5, -- 張り出し看板（重り）の厚み
	BallastHeightRatio = 0.75, -- 上階の高さに対する張り出し看板の高さ
	BallastCenterRatio = 0.55, -- 上階の下端から張り出し看板の中心までの高さ（上階の高さに対する比）
	BallastDepthRatio = 0.85,
	RoofSignHeight = 6,
	RoofSignWidthRatio = 0.75,
	WaterTowerLegHeight = 3,
	WaterTowerHeight = 4.5,
	WaterTowerDiameter = 4.5,
}

-- 店舗（コンビニ・カフェ）
local STORE = {
	Width = 12,
	Depth = 10,
	Height = 8.5, -- 屋根の下面を弾の上端より高くして、弾が店内（ガラス・棚・商品）を通り抜けるようにする
	PostSize = 0.8,
	ShelfHeight = 3.2,
	ShelfRows = { 1.2, -1.8 }, -- 棚の Z 位置
	GoodsPerShelf = 5,
	GoodsSize = Vector3.new(0.9, 1.3, 0.8),
	AwningStripes = 7,
	AwningAngle = 25, -- 度
}

-- 第3弾：小物の倍率（BuildingSpec.scale）。ビル・店・ガソリンスタンドは街と同じ Config.WorldScale 倍だが、
-- 小物はキャラクター（身長約5）と並べて実物大になる倍率にする
local SMALL_SCALE = {
	Car = 15 / 9, -- 長さ 9 → 15、幅 4.2 → 7、高さ 3 → 5
	Truck = 15 / 9, -- 長さ 16 → 約 27
	Lamp = 1.6, -- 街灯の高さ 10 → 16
	Signal = 14 / 9, -- 信号機の高さ 9 → 14
	Hydrant = 1.3,
	Vending = 1.15, -- 自動販売機の高さ 5.4 → 約 6.2
	Bench = 1.3,
	Drum = 1.5, -- ドラム缶の高さ 3 → 4.5（爆発物として狙いやすい大きさ）
}

-- ============================================================
-- アイコン（文字を使わない看板・ロゴ）
-- ============================================================

local function circlePoints(cx: number, cy: number, r: number, n: number): { Vector2 }
	local points = {}
	for i = 0, n - 1 do
		local a = i / n * 2 * math.pi
		table.insert(points, Vector2.new(cx + r * math.cos(a), cy + r * math.sin(a)))
	end
	return points
end

local function starPoints(): { Vector2 }
	-- 一筆書きの星（五芒星）：頂点を1つ飛ばしでつなぐ
	local vertices = {}
	for k = 0, 4 do
		local a = math.rad(90 + 72 * k)
		vertices[k] = Vector2.new(0.5 * math.cos(a), 0.5 * math.sin(a))
	end
	return { vertices[0], vertices[2], vertices[4], vertices[1], vertices[3] }
end

local function rectIcon(color: Color3): Icon
	return {
		strokes = {
			{ points = { Vector2.new(-0.5, -0.5), Vector2.new(0.5, -0.5), Vector2.new(0.5, 0.5), Vector2.new(-0.5, 0.5) }, closed = true, color = color },
		},
		blocks = {},
	}
end

local ICONS: { [string]: Icon } = {
	Star = { strokes = { { points = starPoints(), closed = true, color = ICON_COLORS.Star } }, blocks = {} },
	Bolt = {
		strokes = {
			{
				points = { Vector2.new(0.2, 0.5), Vector2.new(-0.14, 0.03), Vector2.new(0.14, 0.03), Vector2.new(-0.2, -0.5) },
				closed = false,
				color = ICON_COLORS.Bolt,
			},
		},
		blocks = {},
	},
	Donut = {
		strokes = {
			{ points = circlePoints(0, 0, 0.38, 14), closed = true, color = ICON_COLORS.DonutOuter },
			{ points = circlePoints(0, 0, 0.14, 8), closed = true, color = ICON_COLORS.DonutInner },
		},
		blocks = {},
	},
	Fuel = {
		strokes = {
			{
				points = {
					Vector2.new(0, 0.5),
					Vector2.new(0.22, 0.12),
					Vector2.new(0.3, -0.12),
					Vector2.new(0.2, -0.38),
					Vector2.new(0, -0.46),
					Vector2.new(-0.2, -0.38),
					Vector2.new(-0.3, -0.12),
					Vector2.new(-0.22, 0.12),
				},
				closed = true,
				color = ICON_COLORS.Fuel,
			},
		},
		blocks = {},
	},
	Coffee = {
		strokes = {
			{ points = { Vector2.new(-0.32, 0.12), Vector2.new(-0.25, -0.42), Vector2.new(0.17, -0.42), Vector2.new(0.24, 0.12) }, closed = false, color = ICON_COLORS.Cup },
			{ points = { Vector2.new(0.22, 0.02), Vector2.new(0.42, 0.02), Vector2.new(0.42, -0.22), Vector2.new(0.19, -0.22) }, closed = false, color = ICON_COLORS.Cup },
			{ points = { Vector2.new(-0.14, 0.22), Vector2.new(-0.06, 0.36), Vector2.new(-0.14, 0.5) }, closed = false, color = ICON_COLORS.Steam },
			{ points = { Vector2.new(0.06, 0.22), Vector2.new(0.14, 0.36), Vector2.new(0.06, 0.5) }, closed = false, color = ICON_COLORS.Steam },
		},
		blocks = {},
	},
	Burger = {
		strokes = {},
		blocks = {
			{ center = Vector2.new(0, 0.25), size = Vector2.new(0.84, 0.24), color = ICON_COLORS.Bun },
			{ center = Vector2.new(0, 0.08), size = Vector2.new(0.94, 0.07), color = ICON_COLORS.Lettuce },
			{ center = Vector2.new(0, -0.02), size = Vector2.new(0.9, 0.06), color = ICON_COLORS.Cheese },
			{ center = Vector2.new(0, -0.13), size = Vector2.new(0.88, 0.12), color = ICON_COLORS.Patty },
			{ center = Vector2.new(0, -0.3), size = Vector2.new(0.8, 0.14), color = ICON_COLORS.Bun },
		},
	},
}

-- ============================================================
-- 建物の組み立て用の部品
-- ============================================================

local newBuilding = StageKit.newBuilding
local addPart = StageKit.addPart
local addDecor = StageKit.addDecor

-- アイコンを光る棒（ネオン）の飾りとして置く。frame の +Z が看板の表（手前）、X が右、Y が上。
-- scale はアイコンの大きさ（stud）、width は線の太さ、depth は棒の厚み
local function addIcon(b: BuildingSpec, attachTo: string, prefix: string, icon: Icon, frame: CFrame, scale: Vector2, width: number, depth: number)
	local n = 0
	for _, stroke in icon.strokes do
		local points = stroke.points
		local count = if stroke.closed then #points else #points - 1
		for i = 1, count do
			local a = points[i] * scale
			local c = points[i % #points + 1] * scale
			local d = c - a
			local length = d.Magnitude
			if length > 1e-3 then
				n += 1
				local mid = (a + c) / 2
				addDecor(
					b,
					attachTo,
					`{prefix}{n}`,
					"Block",
					Vector3.new(length + width, width, depth),
					frame * CFrame.new(mid.X, mid.Y, 0) * CFrame.Angles(0, 0, math.atan2(d.Y, d.X)),
					stroke.color,
					Enum.Material.Neon
				)
			end
		end
	end
	for _, block in icon.blocks do
		n += 1
		local center = block.center * scale
		local size = block.size * scale
		addDecor(b, attachTo, `{prefix}{n}`, "Block", Vector3.new(size.X, size.Y, depth), frame * CFrame.new(center.X, center.Y, 0), block.color, Enum.Material.Neon)
	end
end

-- 第3弾：入口のドア（飾り）。キャラクター（身長約5）がちょうど通れる実物の大きさ（stud）で作り、
-- 建物の倍率 k で割って置く（buildBuilding で k 倍されて、この大きさになる）。表は +Z
local DOOR = {
	Width = 4.5,
	Height = 7.5,
	Frame = 0.4,
	Depth = 0.3,
	FrameColor = rgb(70, 74, 82),
	GlassColor = rgb(70, 95, 120),
	HandleColor = rgb(220, 220, 225),
}

-- x, z は建物原点からの位置（元の街の寸法）。z は取り付ける面の表
local function addDoor(b: BuildingSpec, attachTo: string, prefix: string, x: number, z: number)
	local k = b.scale or WORLD
	local w, h, fr, d = DOOR.Width / k, DOOR.Height / k, DOOR.Frame / k, DOOR.Depth / k
	local zf = z + d / 2
	addDecor(b, attachTo, `{prefix}Panel`, "Block", Vector3.new(w, h, d * 0.6), CFrame.new(x, h / 2, zf), DOOR.GlassColor, Enum.Material.Glass, 0.2)
	for _, s in { -1, 1 } do
		addDecor(b, attachTo, `{prefix}Jamb{s}`, "Block", Vector3.new(fr, h + fr, d), CFrame.new(x + s * (w / 2 + fr / 2), (h + fr) / 2, zf), DOOR.FrameColor, Enum.Material.Metal)
	end
	addDecor(b, attachTo, `{prefix}Head`, "Block", Vector3.new(w + 2 * fr, fr, d), CFrame.new(x, h + fr / 2, zf), DOOR.FrameColor, Enum.Material.Metal)
	-- 真ん中の縦の桟（両開き）と取っ手
	addDecor(b, attachTo, `{prefix}Mullion`, "Block", Vector3.new(fr * 0.5, h, d), CFrame.new(x, h / 2, zf), DOOR.FrameColor, Enum.Material.Metal)
	for _, s in { -1, 1 } do
		addDecor(b, attachTo, `{prefix}Handle{s}`, "Block", Vector3.new(0.25 / k, 1.6 / k, 0.25 / k), CFrame.new(x + s * w * 0.12, h * 0.48, zf + d * 0.6), DOOR.HandleColor, Enum.Material.Metal)
	end
end

-- 窓ガラス（上階の壁面に格子状に並べる。上階が崩落すると支えを失って一緒に割れる）
local function windowPart(name: string, size: Vector3, offset: Vector3): PartSpec
	return {
		name = name,
		kind = "Fragile",
		shape = "Block",
		size = size,
		offset = offset,
		weldTo = { "Core" },
		minSupports = 1,
		material = Enum.Material.Glass,
		color = PALETTE.Window,
		transparency = PALETTE.WindowTransparency,
		reflectance = PALETTE.WindowReflectance,
		baseValue = VALUE.Window,
	}
end

-- ============================================================
-- 建物・小物の生成（プロシージャル）
-- ============================================================

type TowerParams = {
	id: string,
	catalogId: string,
	origin: Vector2,
	width: number,
	depth: number,
	lobby: "Pilotis" | "Glass", -- 1階の柱の強さと側面：Pilotis＝折れやすい柱（Fragile）＋側面は壁／Glass＝柱（Normal）＋側面もガラス。どちらも正面はガラスの入口、背面は壁
	lobbyHeight: number,
	floors: number,
	floorHeight: number,
	wallColor: Color3,
	windowsFront: number, -- 正面（+Z）の1階あたりの窓の数
	windowsSide: number, -- 側面の1階あたりの窓の数（張り出し看板の側には付けない）
	ballastSide: number, -- 張り出し看板（重り）の側：+1 は +X、-1 は -X。重心をずらし、柱が折れたときにこちらへ倒れる
	topple: Vector3, -- 崩落時に押す向き（属性 ToppleDirection）
	billboardIcon: Icon?, -- 張り出し看板の外面のネオン
	roofIcon: Icon?, -- 屋上の巨大ネオン看板（破壊対象 NeonSign）
	waterTower: boolean, -- 屋上の給水塔（HighValue、CatalogId = WaterTower）
}

-- 中層・高層ビル。上階（Core）は1つの剛体として傾いて倒れ、窓ガラス・屋上の看板・給水塔は支えを失って一緒に落ちる
local function towerSpec(t: TowerParams): BuildingSpec
	local b = newBuilding(t.id, t.catalogId, t.origin, Vector3.new(t.width + 2, 1, t.depth + 2))
	local W, D, LH = t.width, t.depth, t.lobbyHeight
	local coreH = t.floors * t.floorHeight
	local roofY = LH + coreH
	local cs = TOWER.ColumnSize
	local hx, hz = W / 2 - cs / 2, D / 2 - cs / 2
	local columnKind: DestructibleKind = if t.lobby == "Pilotis" then "Fragile" else "Normal"

	-- 1階の柱（Column1 左手前、Column2 右手前、Column3 左奥、Column4 右奥）
	for _, c in {
		{ name = "Column1", sx = -1, sz = 1 },
		{ name = "Column2", sx = 1, sz = 1 },
		{ name = "Column3", sx = -1, sz = -1 },
		{ name = "Column4", sx = 1, sz = -1 },
	} do
		addPart(b, {
			name = c.name,
			kind = columnKind,
			shape = "Block",
			size = Vector3.new(cs, LH, cs),
			offset = Vector3.new(c.sx * hx, LH / 2, c.sz * hz),
			weldTo = { "Base" },
			color = PALETTE.Pillar,
			material = Enum.Material.Concrete,
		})
	end

	-- 1階の囲い（両端の柱に溶接。片方の柱が折れたら一緒に落ちる）
	-- 柱だけだと「柱の上に建物が乗っている」不自然な見た目になるため、どのビルも1階を囲む：
	-- 正面はガラス張りの入口、側面と背面は壁（Glass のビルは側面もガラス）
	local gh = LH - 0.4
	local sideIsGlass = t.lobby == "Glass"
	for _, g in {
		{ name = "LobbyGlassFront", glass = true, size = Vector3.new(2 * hx - cs, gh, 0.3), offset = Vector3.new(0, LH / 2, hz), weldTo = { "Column1", "Column2" } },
		{ name = if sideIsGlass then "LobbyGlassLeft" else "LobbyWallLeft", glass = sideIsGlass, size = Vector3.new(TOWER.LobbyWallThickness, gh, 2 * hz - cs), offset = Vector3.new(-hx, LH / 2, 0), weldTo = { "Column1", "Column3" } },
		{ name = if sideIsGlass then "LobbyGlassRight" else "LobbyWallRight", glass = sideIsGlass, size = Vector3.new(TOWER.LobbyWallThickness, gh, 2 * hz - cs), offset = Vector3.new(hx, LH / 2, 0), weldTo = { "Column2", "Column4" } },
		{ name = "LobbyWallBack", glass = false, size = Vector3.new(2 * hx - cs, gh, TOWER.LobbyWallThickness), offset = Vector3.new(0, LH / 2, -hz), weldTo = { "Column3", "Column4" } },
	} do
		addPart(b, {
			name = g.name,
			kind = "Fragile",
			shape = "Block",
			size = g.size,
			offset = g.offset,
			weldTo = g.weldTo,
			minSupports = 2,
			material = if g.glass then Enum.Material.Glass else Enum.Material.Concrete,
			color = if g.glass then PALETTE.ShopGlass else t.wallColor:Lerp(Color3.new(0, 0, 0), TOWER.LobbyWallDarken),
			transparency = if g.glass then PALETTE.ShopGlassTransparency else 0,
			reflectance = if g.glass then PALETTE.WindowReflectance else 0,
			baseValue = if g.glass then VALUE.Window else VALUE.LobbyWall,
		})
	end
	-- 正面のエントランスのドア（キャラクターが通れる大きさ）
	addDoor(b, "LobbyGlassFront", "Door", 0, hz + 0.15)

	-- 上階（2〜N階の壁）：1つの破壊対象。柱が2本を下回ると崩落し、ToppleDirection の向きへ押される
	addPart(b, {
		name = "Core",
		kind = "Normal",
		shape = "Block",
		size = Vector3.new(W, coreH, D),
		offset = Vector3.new(0, LH + coreH / 2, 0),
		weldTo = { "Column1", "Column2", "Column3", "Column4" },
		minSupports = 2,
		color = t.wallColor,
		material = Enum.Material.Concrete,
		attributes = { ToppleDirection = t.topple },
	})

	-- 窓ガラス（格子状）
	local gap = TOWER.WindowGap
	local wh = t.floorHeight * TOWER.WindowHeightRatio
	local wt = TOWER.WindowThickness
	for f = 0, t.floors - 1 do
		local y = LH + t.floorHeight * (f + 0.5)
		local ww = (W - gap * (t.windowsFront + 1)) / t.windowsFront
		for i = 0, t.windowsFront - 1 do
			local x = -W / 2 + gap + ww / 2 + i * (ww + gap)
			addPart(b, windowPart(`WinFront{f + 1}_{i + 1}`, Vector3.new(ww, wh, wt), Vector3.new(x, y, D / 2 + wt / 2)))
		end
		local wd = (D - gap * (t.windowsSide + 1)) / t.windowsSide
		for _, s in { -1, 1 } do
			if s ~= t.ballastSide then
				for i = 0, t.windowsSide - 1 do
					local z = -D / 2 + gap + wd / 2 + i * (wd + gap)
					local sideName = if s < 0 then "Left" else "Right"
					addPart(b, windowPart(`Win{sideName}{f + 1}_{i + 1}`, Vector3.new(wt, wh, wd), Vector3.new(s * (W / 2 + wt / 2), y, z)))
				end
			end
		end
	end

	-- 各階の帯と屋上の縁（飾り）
	for f = 0, t.floors do
		local thick = if f == t.floors then 0.7 else 0.35
		addDecor(b, "Core", `Band{f}`, "Block", Vector3.new(W + 0.5, thick, D + 0.5), CFrame.new(0, LH + t.floorHeight * f, 0), PALETTE.Band)
	end
	-- 屋上の室外機（飾り）
	addDecor(b, "Core", "AcUnit1", "Block", Vector3.new(2.4, 1.2, 1.8), CFrame.new(W / 4, roofY + 0.6, -D / 4), PALETTE.Ac, Enum.Material.Metal)
	addDecor(b, "Core", "AcUnit2", "Block", Vector3.new(1.8, 1.0, 1.8), CFrame.new(W / 4 - 2.6, roofY + 0.5, -D / 4), PALETTE.Ac, Enum.Material.Metal)

	-- 張り出し看板（重り）：片側の上部に溶接し、重心をずらす。外面にネオンのアイコンと縁取り
	local s = t.ballastSide
	local bw = TOWER.BallastWidth
	local bh = coreH * TOWER.BallastHeightRatio
	local bd = D * TOWER.BallastDepthRatio
	local by = LH + coreH * TOWER.BallastCenterRatio
	table.insert(b.ballast, {
		name = "OverhangSign",
		attachTo = "Core",
		size = Vector3.new(bw, bh, bd),
		offset = Vector3.new(s * (W / 2 + bw / 2), by, 0),
		color = PALETTE.SignBoard,
	})
	local billboard = t.billboardIcon
	if billboard then
		local frame = CFrame.new(s * (W / 2 + bw), by, 0) * CFrame.Angles(0, s * math.pi / 2, 0) * CFrame.new(0, 0, 0.15)
		addIcon(b, "OverhangSign", "BillboardIcon", billboard, frame, Vector2.one * (math.min(bd, bh) * 0.7), 0.5, 0.3)
		local first = billboard.strokes[1]
		local frameColor = if first then first.color else ICON_COLORS.Star
		addIcon(b, "OverhangSign", "BillboardFrame", rectIcon(frameColor), frame, Vector2.new(bd - 0.6, bh - 0.6), 0.25, 0.3)
	end

	-- 屋上の巨大ネオン看板（破壊対象。上階が崩落すると支えを失って落ちる）
	local roofIcon = t.roofIcon
	if roofIcon then
		local sw = W * TOWER.RoofSignWidthRatio
		local sh = TOWER.RoofSignHeight
		local y = roofY + sh / 2
		local z = D / 2 - 1.5
		addPart(b, {
			name = "NeonSign",
			kind = "Normal",
			shape = "Block",
			size = Vector3.new(sw, sh, 0.6),
			offset = Vector3.new(0, y, z),
			weldTo = { "Core" },
			minSupports = 1,
			color = PALETTE.SignBoard,
			material = Enum.Material.Metal,
			catalogId = "NeonSign",
			baseValue = VALUE.NeonSign,
		})
		local frame = CFrame.new(0, y, z + 0.3 + 0.15)
		addIcon(b, "NeonSign", "RoofIcon", roofIcon, frame, Vector2.one * (sh * 0.8), 0.45, 0.3)
		local first = roofIcon.strokes[1]
		local frameColor = if first then first.color else ICON_COLORS.Star
		addIcon(b, "NeonSign", "RoofFrame", rectIcon(frameColor), frame, Vector2.new(sw - 0.5, sh - 0.5), 0.25, 0.3)
		for _, sx in { -1, 1 } do
			addDecor(b, "NeonSign", `SignLeg{sx}`, "Block", Vector3.new(0.4, sh, 0.4), CFrame.new(sx * sw / 3, y, z - 1), PALETTE.DarkMetal, Enum.Material.Metal)
		end
	end

	-- 屋上の給水塔（HighValue。上階が崩落すると屋上から落ちて転がる）
	if t.waterTower then
		local legH = TOWER.WaterTowerLegHeight
		local th = TOWER.WaterTowerHeight
		local dia = TOWER.WaterTowerDiameter
		local x, z = -W / 4, -D / 4
		local ty = roofY + legH + th / 2
		addPart(b, {
			name = "WaterTower",
			kind = "HighValue",
			shape = "Cylinder",
			size = Vector3.new(th, dia, dia),
			offset = Vector3.new(x, ty, z),
			weldTo = { "Core" },
			minSupports = 1,
			color = PALETTE.Metal,
			material = Enum.Material.Metal,
			reflectance = 0.2,
			catalogId = "WaterTower",
		})
		for _, leg in { { -1, -1 }, { -1, 1 }, { 1, -1 }, { 1, 1 } } do
			addDecor(b, "WaterTower", `Leg{leg[1]}{leg[2]}`, "Block", Vector3.new(0.4, legH + 0.4, 0.4), CFrame.new(x + leg[1] * dia * 0.35, roofY + legH / 2, z + leg[2] * dia * 0.35), PALETTE.DarkMetal, Enum.Material.Metal)
		end
		addDecor(b, "WaterTower", "Cap", "Cylinder", Vector3.new(0.5, dia + 0.6, dia + 0.6), CFrame.new(x, ty + th / 2 + 0.25, z), PALETTE.DarkMetal, Enum.Material.Metal)
		addDecor(b, "WaterTower", "CapTop", "Ball", Vector3.one * 1.2, CFrame.new(x, ty + th / 2 + 0.7, z), PALETTE.DarkMetal, Enum.Material.Metal)
		for k, dy in { -1.2, 1.2 } do
			addDecor(b, "WaterTower", `Ring{k}`, "Cylinder", Vector3.new(0.25, dia + 0.15, dia + 0.15), CFrame.new(x, ty + dy, z), PALETTE.DarkMetal, Enum.Material.Metal)
		end
	end
	return b
end

type StoreParams = {
	id: string,
	catalogId: string,
	origin: Vector2,
	wallColor: Color3,
	awningColors: { Color3 },
	icon: Icon,
	shelfColor: Color3,
}

-- ガラス張りの店舗（コンビニ・カフェ）。前面と側面が大きな窓ガラスで、中に色とりどりの商品棚がある
local function storeSpec(p: StoreParams): BuildingSpec
	local W, D, H = STORE.Width, STORE.Depth, STORE.Height
	local b = newBuilding(p.id, p.catalogId, p.origin, Vector3.new(W + 2, 1, D + 2))
	local ps = STORE.PostSize
	local hx, hz = W / 2 - ps / 2, D / 2 - ps / 2

	for _, c in {
		{ name = "Post1", sx = -1, sz = 1 },
		{ name = "Post2", sx = 1, sz = 1 },
		{ name = "Post3", sx = -1, sz = -1 },
		{ name = "Post4", sx = 1, sz = -1 },
	} do
		addPart(b, {
			name = c.name,
			kind = "Normal",
			shape = "Block",
			size = Vector3.new(ps, H, ps),
			offset = Vector3.new(c.sx * hx, H / 2, c.sz * hz),
			weldTo = { "Base" },
			color = p.wallColor,
		})
	end
	addPart(b, {
		name = "Roof",
		kind = "Normal",
		shape = "Block",
		size = Vector3.new(W, 0.8, D),
		offset = Vector3.new(0, H + 0.4, 0),
		weldTo = { "Post1", "Post2", "Post3", "Post4" },
		minSupports = 2,
		color = PALETTE.Roof,
	})
	addPart(b, {
		name = "BackPanel",
		kind = "Normal",
		shape = "Block",
		size = Vector3.new(W - 2 * ps, H, 0.5),
		offset = Vector3.new(0, H / 2, -hz),
		weldTo = { "Base", "Post3", "Post4" },
		color = p.wallColor,
	})

	-- 大きな窓ガラス（前面は2枚、側面は1枚ずつ）
	local glassH = H - 0.3
	local spanX = 2 * hx - ps
	local spanZ = 2 * hz - ps
	for _, g in {
		{ name = "GlassFrontL", size = Vector3.new(spanX / 2 - 0.1, glassH, 0.25), offset = Vector3.new(-spanX / 4, H / 2, hz), weldTo = { "Post1", "Roof" } },
		{ name = "GlassFrontR", size = Vector3.new(spanX / 2 - 0.1, glassH, 0.25), offset = Vector3.new(spanX / 4, H / 2, hz), weldTo = { "Post2", "Roof" } },
		{ name = "GlassLeft", size = Vector3.new(0.25, glassH, spanZ), offset = Vector3.new(-hx, H / 2, 0), weldTo = { "Post1", "Post3", "Roof" } },
		{ name = "GlassRight", size = Vector3.new(0.25, glassH, spanZ), offset = Vector3.new(hx, H / 2, 0), weldTo = { "Post2", "Post4", "Roof" } },
	} do
		addPart(b, {
			name = g.name,
			kind = "Fragile",
			shape = "Block",
			size = g.size,
			offset = g.offset,
			weldTo = g.weldTo,
			minSupports = 1,
			material = Enum.Material.Glass,
			color = PALETTE.ShopGlass,
			transparency = PALETTE.ShopGlassTransparency,
			reflectance = PALETTE.WindowReflectance,
		})
	end
	-- 正面の入口のドア（キャラクターが通れる大きさ）
	addDoor(b, "GlassFrontL", "Door", 0, hz + 0.125)

	-- 商品棚と商品（棚が壊れると商品も外れて飛び散る）
	local shelfW = W * 0.6
	for k, z in STORE.ShelfRows do
		local shelfName = `Shelf{k}`
		addPart(b, {
			name = shelfName,
			kind = "Fragile",
			shape = "Block",
			size = Vector3.new(shelfW, STORE.ShelfHeight, 1.2),
			offset = Vector3.new(0, STORE.ShelfHeight / 2, z),
			weldTo = { "Base" },
			color = p.shelfColor,
		})
		local n = STORE.GoodsPerShelf
		for i = 0, n - 1 do
			local x = -shelfW / 2 + shelfW * (i + 0.5) / n
			addPart(b, {
				name = `Goods{k}_{i + 1}`,
				kind = "Fragile",
				shape = "Block",
				size = STORE.GoodsSize,
				offset = Vector3.new(x, STORE.ShelfHeight + STORE.GoodsSize.Y / 2, z),
				weldTo = { shelfName },
				minSupports = 1,
				color = PALETTE.Goods[(k * n + i) % #PALETTE.Goods + 1],
				catalogId = "Goods",
				baseValue = VALUE.Goods,
			})
		end
	end

	-- 縞模様の庇（屋根の飾り）
	local aw = (W + 0.6) / STORE.AwningStripes
	for i = 0, STORE.AwningStripes - 1 do
		addDecor(
			b,
			"Roof",
			`Awning{i + 1}`,
			"Block",
			Vector3.new(aw, 0.2, 2.8),
			CFrame.new(-(W + 0.6) / 2 + aw * (i + 0.5), H - 0.2, D / 2 + 1.2) * CFrame.Angles(math.rad(STORE.AwningAngle), 0, 0),
			p.awningColors[i % #p.awningColors + 1]
		)
	end
	-- 屋根の上の看板（アイコン＋縁取り）
	local signY = H + 0.8 + 1.3
	local signZ = hz - 0.2
	addDecor(b, "Roof", "SignBoard", "Block", Vector3.new(W * 0.7, 2.6, 0.4), CFrame.new(0, signY, signZ), PALETTE.SignBoard, Enum.Material.Metal)
	local frame = CFrame.new(0, signY, signZ + 0.2 + 0.12)
	addIcon(b, "Roof", "SignIcon", p.icon, frame, Vector2.one * 2.2, 0.28, 0.2)
	addIcon(b, "Roof", "SignFrame", rectIcon(p.awningColors[1]), frame, Vector2.new(W * 0.7 - 0.3, 2.3), 0.15, 0.2)
	-- 店内の明かり
	table.insert(b.lights, { attachTo = "Roof", color = rgb(255, 236, 200), range = 14, brightness = 1.2 })
	return b
end

-- ガソリンスタンド：キャノピー（屋根）・給油機3台（Explosive、CatalogId = GasStation）・売店・価格表示の柱
local function gasStationSpec(id: string, origin: Vector2): BuildingSpec
	local b = newBuilding(id, "GasStation", origin, Vector3.new(22, 1, 30))
	for _, c in {
		{ name = "Pillar1", sx = -1, sz = 1 },
		{ name = "Pillar2", sx = 1, sz = 1 },
		{ name = "Pillar3", sx = -1, sz = -1 },
		{ name = "Pillar4", sx = 1, sz = -1 },
	} do
		addPart(b, {
			name = c.name,
			kind = "Normal",
			shape = "Block",
			size = Vector3.new(1.2, 10, 1.2),
			offset = Vector3.new(c.sx * 8, 5, c.sz * 5),
			weldTo = { "Base" },
			color = PALETTE.Pillar,
		})
	end
	addPart(b, {
		name = "Canopy",
		kind = "Normal",
		shape = "Block",
		size = Vector3.new(20, 1.2, 14),
		offset = Vector3.new(0, 10.6, 0),
		weldTo = { "Pillar1", "Pillar2", "Pillar3", "Pillar4" },
		minSupports = 2,
		color = PALETTE.Canopy,
	})
	-- 給油機（赤と白）
	for i, x in { -5, 0, 5 } do
		local name = `Pump{i}`
		addPart(b, {
			name = name,
			kind = "Explosive",
			shape = "Block",
			size = Vector3.new(1.8, 4.4, 1.3),
			offset = Vector3.new(x, 2.2, 0),
			weldTo = { "Base" },
			color = PALETTE.Pump,
		})
		addDecor(b, name, "Top", "Block", Vector3.new(1.95, 0.8, 1.45), CFrame.new(x, 4.0, 0), PALETTE.PumpTop)
		addDecor(b, name, "Screen", "Block", Vector3.new(1.1, 0.7, 0.08), CFrame.new(x, 3.0, 0.67), PALETTE.Screen, Enum.Material.Neon)
		addDecor(b, name, "Hose", "Cylinder", Vector3.new(2.2, 0.25, 0.25), CFrame.new(x + 1.05, 2.3, 0.3), PALETTE.Hose)
		addDecor(b, name, "Nozzle", "Block", Vector3.new(0.35, 0.8, 0.35), CFrame.new(x + 1.05, 3.5, 0.3), PALETTE.Hose)
	end
	-- 売店（小さな建物＋ガラス）
	addPart(b, {
		name = "Kiosk",
		kind = "Normal",
		shape = "Block",
		size = Vector3.new(9, 5.5, 5),
		offset = Vector3.new(0, 2.75, -11),
		weldTo = { "Base" },
		color = PALETTE.Kiosk,
	})
	addPart(b, {
		name = "KioskGlass",
		kind = "Fragile",
		shape = "Block",
		size = Vector3.new(6, 3, 0.25),
		offset = Vector3.new(0, 2.6, -11 + 2.5 + 0.125),
		weldTo = { "Kiosk" },
		minSupports = 1,
		material = Enum.Material.Glass,
		color = PALETTE.ShopGlass,
		transparency = PALETTE.ShopGlassTransparency,
	})
	-- 売店の入口のドア（キャラクターが通れる大きさ）
	addDoor(b, "Kiosk", "Door", 0, -11 + 2.5 + 0.25) -- 窓ガラスの表に重ねる

	-- 価格表示の柱（数字は使わず、燃料のアイコンと光る棒だけ）
	addPart(b, {
		name = "PriceSign",
		kind = "Fragile",
		shape = "Block",
		size = Vector3.new(0.8, 12, 0.8),
		offset = Vector3.new(10.5, 6, 6),
		weldTo = { "Base" },
		color = PALETTE.Pole,
		material = Enum.Material.Metal,
		catalogId = "PriceSign",
	})

	-- 飾り：キャノピーの赤い帯と看板、給油島、売店の屋根
	addDecor(b, "Canopy", "Band", "Block", Vector3.new(20.3, 0.5, 14.3), CFrame.new(0, 10.25, 0), PALETTE.GasRed)
	addDecor(b, "Canopy", "SignBoard", "Block", Vector3.new(7, 3, 0.4), CFrame.new(0, 12.7, 6.6), PALETTE.SignBoard, Enum.Material.Metal)
	local canopyFrame = CFrame.new(0, 12.7, 6.8 + 0.12)
	addIcon(b, "Canopy", "SignIcon", ICONS.Fuel, canopyFrame, Vector2.one * 2.4, 0.3, 0.2)
	addIcon(b, "Canopy", "SignBolt", ICONS.Bolt, canopyFrame * CFrame.new(2.2, 0, 0), Vector2.one * 2.0, 0.28, 0.2)
	addIcon(b, "Canopy", "SignFrame", rectIcon(PALETTE.GasRed), canopyFrame, Vector2.new(6.7, 2.7), 0.15, 0.2)
	addDecor(b, "Base", "Island", "Block", Vector3.new(16, 0.35, 2.6), CFrame.new(0, 0.175, 0), PALETTE.Concrete, Enum.Material.Concrete)
	addDecor(b, "Kiosk", "KioskRoof", "Block", Vector3.new(9.4, 0.4, 5.4), CFrame.new(0, 5.7, -11), PALETTE.GasRed)
	addDecor(b, "PriceSign", "Board", "Block", Vector3.new(3.2, 4, 0.4), CFrame.new(10.5, 10, 6.6), PALETTE.SignBoard, Enum.Material.Metal)
	local priceFrame = CFrame.new(10.5, 10.8, 6.92)
	addIcon(b, "PriceSign", "PriceIcon", ICONS.Fuel, priceFrame, Vector2.one * 1.8, 0.22, 0.15)
	for k = 1, 2 do
		addDecor(b, "PriceSign", `PriceBar{k}`, "Block", Vector3.new(2.2, 0.3, 0.15), CFrame.new(10.5, 9.2 - (k - 1) * 0.6, 6.92), ICON_COLORS.Fuel, Enum.Material.Neon)
	end
	table.insert(b.lights, { attachTo = "Canopy", color = rgb(255, 250, 240), range = 22, brightness = 1.5 })
	return b
end

-- 赤いドラム缶（Explosive、CatalogId = Drum）
local function drumSpec(id: string, origin: Vector2): BuildingSpec
	local b = newBuilding(id, "Drum", origin, Vector3.new(3, 1, 3))
	b.scale = SMALL_SCALE.Drum
	addPart(b, {
		name = "Drum",
		kind = "Explosive",
		shape = "Cylinder",
		size = Vector3.new(3, 2.2, 2.2),
		offset = Vector3.new(0, 1.5, 0),
		weldTo = { "Base" },
		color = PALETTE.Drum,
		material = Enum.Material.Metal,
	})
	for k, y in { 0.75, 2.25 } do
		addDecor(b, "Drum", `Ring{k}`, "Cylinder", Vector3.new(0.2, 2.32, 2.32), CFrame.new(0, y, 0), PALETTE.DrumRing, Enum.Material.Metal)
	end
	addDecor(b, "Drum", "Lid", "Cylinder", Vector3.new(0.08, 1.9, 1.9), CFrame.new(0, 3.02, 0), PALETTE.DrumRing, Enum.Material.Metal)
	return b
end

-- 黄金ターゲット（最奥の特別目標）：台座の上の巨大トロフィー。黄金のオーラ（PointLight＋Highlight）
local function goldenSpec(id: string, origin: Vector2): BuildingSpec
	local b = newBuilding(id, "GoldenTarget", origin, Vector3.new(5, 1, 5))
	addPart(b, {
		name = "Pedestal",
		kind = "Normal",
		shape = "Block",
		size = Vector3.new(4, 2.5, 4),
		offset = Vector3.new(0, 1.25, 0),
		weldTo = { "Base" },
		color = PALETTE.Pedestal,
		material = Enum.Material.Marble,
	})
	addPart(b, {
		name = "Target",
		kind = "HighValue",
		shape = "Cylinder",
		size = Vector3.new(4, 2.8, 2.8),
		offset = Vector3.new(0, 4.5, 0),
		weldTo = { "Pedestal" },
		attributes = { GoldenTarget = true },
	})
	addDecor(b, "Pedestal", "Trim", "Block", Vector3.new(4.4, 0.3, 4.4), CFrame.new(0, 2.5, 0), PALETTE.Gold, Enum.Material.Neon)
	addDecor(b, "Target", "Rim", "Cylinder", Vector3.new(0.3, 3.3, 3.3), CFrame.new(0, 6.5, 0), PALETTE.Gold, Enum.Material.Neon)
	for _, s in { -1, 1 } do
		addDecor(b, "Target", `HandleV{s}`, "Block", Vector3.new(0.4, 1.6, 0.4), CFrame.new(s * 2.0, 5.0, 0), PALETTE.Gold, Enum.Material.Neon)
		addDecor(b, "Target", `HandleT{s}`, "Block", Vector3.new(0.7, 0.35, 0.35), CFrame.new(s * 1.65, 5.8, 0), PALETTE.Gold, Enum.Material.Neon)
		addDecor(b, "Target", `HandleB{s}`, "Block", Vector3.new(0.7, 0.35, 0.35), CFrame.new(s * 1.65, 4.2, 0), PALETTE.Gold, Enum.Material.Neon)
	end
	addIcon(b, "Target", "Star", ICONS.Star, CFrame.new(0, 7.9, 0), Vector2.one * 2.0, 0.4, 0.4)
	-- 足元の光の輪（地面と平行）
	addIcon(b, "Base", "GlowRing", { strokes = { { points = circlePoints(0, 0, 0.5, 16), closed = true, color = ICON_COLORS.Gold } }, blocks = {} }, CFrame.new(0, 0.06, 0) * CFrame.Angles(-math.pi / 2, 0, 0), Vector2.one * 7.5, 0.35, 0.1)
	table.insert(b.lights, { attachTo = "Target", color = ICON_COLORS.Gold, range = 18, brightness = 4 })
	b.aura = { "Target" }
	return b
end

-- 車（ボディ＝破壊対象 Normal、CatalogId = Car。窓・タイヤ・ライトは飾り）
local function carSpec(id: string, origin: Vector2, yaw: number, color: Color3): BuildingSpec
	-- 第3弾：実物大（長さ 15・幅 7・高さ 5。キャラクターが乗れる大きさ）。下の寸法 × SMALL_SCALE.Car
	local b = newBuilding(id, "Car", origin, Vector3.new(4.4, 1, 9.2), yaw)
	b.scale = SMALL_SCALE.Car
	addPart(b, {
		name = "Body",
		kind = "Normal",
		shape = "Block",
		size = Vector3.new(4.2, 1.45, 9),
		offset = Vector3.new(0, 1.075, 0),
		weldTo = { "Base" },
		color = color,
		material = Enum.Material.SmoothPlastic,
		reflectance = 0.1,
		baseValue = VALUE.Car,
	})
	addDecor(b, "Body", "Cabin", "Block", Vector3.new(3.7, 1.1, 4.6), CFrame.new(0, 2.35, -0.4), PALETTE.CarGlass, Enum.Material.Glass)
	addDecor(b, "Body", "CabinRoof", "Block", Vector3.new(3.6, 0.15, 3.6), CFrame.new(0, 2.97, -0.5), color)
	for _, w in { { -1, -1 }, { -1, 1 }, { 1, -1 }, { 1, 1 } } do
		addDecor(b, "Body", `Wheel{w[1]}{w[2]}`, "CylinderX", Vector3.new(0.7, 1.3, 1.3), CFrame.new(w[1] * 2.0, 0.65, w[2] * 2.9), PALETTE.Tire)
	end
	for _, s in { -1, 1 } do
		addDecor(b, "Body", `HeadLight{s}`, "Block", Vector3.new(1.0, 0.4, 0.1), CFrame.new(s * 1.4, 1.35, 4.52), PALETTE.HeadLight, Enum.Material.Neon)
		addDecor(b, "Body", `TailLight{s}`, "Block", Vector3.new(0.9, 0.35, 0.1), CFrame.new(s * 1.4, 1.35, -4.52), PALETTE.TailLight, Enum.Material.Neon)
	end
	return b
end

-- トラック（運転席と荷台の2つの破壊対象）
local function truckSpec(id: string, origin: Vector2, yaw: number, color: Color3): BuildingSpec
	local b = newBuilding(id, "Car", origin, Vector3.new(5.5, 1, 16), yaw)
	b.scale = SMALL_SCALE.Truck
	addPart(b, {
		name = "Cab",
		kind = "Normal",
		shape = "Block",
		size = Vector3.new(5, 4.6, 4.2),
		offset = Vector3.new(0, 2.7, 5.2),
		weldTo = { "Base" },
		color = color,
		baseValue = VALUE.Car,
	})
	addPart(b, {
		name = "Cargo",
		kind = "Normal",
		shape = "Block",
		size = Vector3.new(5.2, 5.6, 9.6),
		offset = Vector3.new(0, 3.2, -1.9),
		weldTo = { "Base" },
		color = PALETTE.TruckCargo,
		baseValue = VALUE.Car,
	})
	addDecor(b, "Cab", "Windshield", "Block", Vector3.new(4.4, 1.8, 0.1), CFrame.new(0, 3.7, 7.32), PALETTE.CarGlass, Enum.Material.Glass)
	for _, s in { -1, 1 } do
		addDecor(b, "Cab", `HeadLight{s}`, "Block", Vector3.new(1.0, 0.5, 0.1), CFrame.new(s * 1.7, 1.6, 7.32), PALETTE.HeadLight, Enum.Material.Neon)
		for k, z in { 5.2, -0.5, -4.5 } do
			local host = if k == 1 then "Cab" else "Cargo"
			addDecor(b, host, `Wheel{s}_{k}`, "CylinderX", Vector3.new(0.8, 2.0, 2.0), CFrame.new(s * 2.4, 1.0, z), PALETTE.Tire)
		end
		-- 荷台の側面に稲妻のロゴ
		local frame = CFrame.new(s * (2.6 + 0.12), 3.4, -1.9) * CFrame.Angles(0, s * math.pi / 2, 0)
		addIcon(b, "Cargo", `Logo{s}_`, ICONS.Bolt, frame, Vector2.one * 3.6, 0.4, 0.2)
	end
	return b
end

-- 街灯（Fragile）。腕は向き yaw の +Z 側（道路側）へ伸ばす
local function lampSpec(id: string, origin: Vector2, yaw: number): BuildingSpec
	local b = newBuilding(id, "StreetLamp", origin, Vector3.new(1.5, 1, 1.5), yaw)
	b.scale = SMALL_SCALE.Lamp
	addPart(b, {
		name = "Pole",
		kind = "Fragile",
		shape = "Cylinder",
		size = Vector3.new(10, 0.6, 0.6),
		offset = Vector3.new(0, 5, 0),
		weldTo = { "Base" },
		color = PALETTE.Pole,
		material = Enum.Material.Metal,
	})
	addDecor(b, "Pole", "Foot", "Cylinder", Vector3.new(0.6, 1.0, 1.0), CFrame.new(0, 0.3, 0), PALETTE.Pole, Enum.Material.Metal)
	addDecor(b, "Pole", "Arm", "Block", Vector3.new(0.3, 0.3, 2.6), CFrame.new(0, 9.8, 1.2), PALETTE.Pole, Enum.Material.Metal)
	addDecor(b, "Pole", "Head", "Block", Vector3.new(1.0, 0.45, 1.4), CFrame.new(0, 9.6, 2.5), PALETTE.LampHead, Enum.Material.Neon)
	return b
end

-- 信号機（Fragile）。腕は armSide（+1 は +X、-1 は -X）へ伸ばし、灯火は手前（+Z）に向ける
local function trafficLightSpec(id: string, origin: Vector2, armSide: number): BuildingSpec
	local b = newBuilding(id, "TrafficLight", origin, Vector3.new(1.5, 1, 1.5))
	b.scale = SMALL_SCALE.Signal
	addPart(b, {
		name = "Pole",
		kind = "Fragile",
		shape = "Cylinder",
		size = Vector3.new(9, 0.7, 0.7),
		offset = Vector3.new(0, 4.5, 0),
		weldTo = { "Base" },
		color = PALETTE.Pole,
		material = Enum.Material.Metal,
	})
	local bx = armSide * 4.0
	addDecor(b, "Pole", "Arm", "Block", Vector3.new(4.2, 0.35, 0.35), CFrame.new(armSide * 2.1, 8.7, 0), PALETTE.Pole, Enum.Material.Metal)
	addDecor(b, "Pole", "Box", "Block", Vector3.new(1.1, 3.3, 1.0), CFrame.new(bx, 7.6, 0), PALETTE.SignBoard)
	addDecor(b, "Pole", "LampRed", "Ball", Vector3.one * 0.75, CFrame.new(bx, 8.6, 0.5), PALETTE.SignalRed, Enum.Material.Neon)
	addDecor(b, "Pole", "LampYellow", "Ball", Vector3.one * 0.75, CFrame.new(bx, 7.6, 0.5), PALETTE.SignalOff)
	addDecor(b, "Pole", "LampGreen", "Ball", Vector3.one * 0.75, CFrame.new(bx, 6.6, 0.5), PALETTE.SignalGreen, Enum.Material.Neon)
	return b
end

-- 消火栓（Fragile）
local function hydrantSpec(id: string, origin: Vector2): BuildingSpec
	local b = newBuilding(id, "Hydrant", origin, Vector3.new(1.5, 1, 1.5))
	b.scale = SMALL_SCALE.Hydrant
	addPart(b, {
		name = "Body",
		kind = "Fragile",
		shape = "Cylinder",
		size = Vector3.new(2.2, 1.1, 1.1),
		offset = Vector3.new(0, 1.1, 0),
		weldTo = { "Base" },
		color = PALETTE.Hydrant,
		material = Enum.Material.Metal,
	})
	addDecor(b, "Body", "Cap", "Ball", Vector3.one * 1.0, CFrame.new(0, 2.25, 0), PALETTE.Hydrant, Enum.Material.Metal)
	addDecor(b, "Body", "Nozzles", "CylinderX", Vector3.new(1.6, 0.45, 0.45), CFrame.new(0, 1.4, 0), PALETTE.Hydrant, Enum.Material.Metal)
	addDecor(b, "Body", "Foot", "Cylinder", Vector3.new(0.3, 1.4, 1.4), CFrame.new(0, 0.15, 0), PALETTE.DrumRing, Enum.Material.Metal)
	return b
end

-- 自動販売機（Fragile）。正面は向き yaw の +Z
local function vendingSpec(id: string, origin: Vector2, yaw: number, color: Color3): BuildingSpec
	local b = newBuilding(id, "VendingMachine", origin, Vector3.new(3.5, 1, 2.5), yaw)
	b.scale = SMALL_SCALE.Vending
	addPart(b, {
		name = "Body",
		kind = "Fragile",
		shape = "Block",
		size = Vector3.new(3, 5.4, 2),
		offset = Vector3.new(0, 2.7, 0),
		weldTo = { "Base" },
		color = color,
	})
	addDecor(b, "Body", "Panel", "Block", Vector3.new(2.3, 3.0, 0.1), CFrame.new(0, 3.5, 1.05), PALETTE.VendingPanel, Enum.Material.Neon, 0.2)
	for row = 0, 2 do
		for col = 0, 2 do
			addDecor(
				b,
				"Body",
				`Item{row}{col}`,
				"Block",
				Vector3.new(0.45, 0.6, 0.1),
				CFrame.new((col - 1) * 0.7, 4.5 - row * 0.95, 1.13),
				PALETTE.Goods[(row * 3 + col) % #PALETTE.Goods + 1]
			)
		end
	end
	addDecor(b, "Body", "Slot", "Block", Vector3.new(2.0, 0.6, 0.1), CFrame.new(0, 0.9, 1.05), PALETTE.SignBoard)
	return b
end

-- ベンチ（Fragile）。背もたれは向き yaw の -Z 側
local function benchSpec(id: string, origin: Vector2, yaw: number): BuildingSpec
	local b = newBuilding(id, "Bench", origin, Vector3.new(5.5, 1, 2), yaw)
	b.scale = SMALL_SCALE.Bench
	addPart(b, {
		name = "Seat",
		kind = "Fragile",
		shape = "Block",
		size = Vector3.new(5, 0.5, 1.6),
		offset = Vector3.new(0, 1.5, 0),
		weldTo = { "Base" },
		color = PALETTE.Wood,
		material = Enum.Material.Wood,
	})
	for _, s in { -1, 1 } do
		addDecor(b, "Seat", `Leg{s}`, "Block", Vector3.new(0.4, 1.25, 1.4), CFrame.new(s * 2.0, 0.625, 0), PALETTE.Pole, Enum.Material.Metal)
	end
	addDecor(b, "Seat", "Back", "Block", Vector3.new(5, 1.4, 0.3), CFrame.new(0, 2.5, -0.75), PALETTE.Wood, Enum.Material.Wood)
	return b
end

-- 街路樹（幹＝Fragile、葉は緑のブロックの飾り）
local function treeSpec(id: string, origin: Vector2): BuildingSpec
	local b = newBuilding(id, "Tree", origin, Vector3.new(2.5, 1, 2.5))
	addPart(b, {
		name = "Trunk",
		kind = "Fragile",
		shape = "Cylinder",
		size = Vector3.new(6, 1.0, 1.0),
		offset = Vector3.new(0, 3, 0),
		weldTo = { "Base" },
		color = PALETTE.Trunk,
		material = Enum.Material.Wood,
	})
	addDecor(b, "Trunk", "Planter", "Block", Vector3.new(2.2, 0.5, 2.2), CFrame.new(0, 0.25, 0), PALETTE.Planter, Enum.Material.Concrete)
	addDecor(b, "Trunk", "Leaves1", "Block", Vector3.one * 4.6, CFrame.new(0, 7.3, 0) * CFrame.Angles(0, math.rad(30), 0), PALETTE.Leaf1, Enum.Material.Grass)
	addDecor(b, "Trunk", "Leaves2", "Block", Vector3.one * 3.2, CFrame.new(0.6, 9.6, -0.3) * CFrame.Angles(0, math.rad(15), 0), PALETTE.Leaf2, Enum.Material.Grass)
	addDecor(b, "Trunk", "Leaves3", "Block", Vector3.one * 2.6, CFrame.new(-1.2, 8.6, 1.0) * CFrame.Angles(0, math.rad(50), 0), PALETTE.Leaf2, Enum.Material.Grass)
	return b
end

-- ============================================================
-- 街の配置（座標は stud。建物原点の X・Z）
-- 【反射ルートの設計】
-- ・中央の直進：大通りの車 → 奥のガソリンスタンドの給油機が爆発
-- ・右の壁で反射：右奥のドラム缶 → 誘爆して黄金ターゲットへ
-- ・左の壁で反射：左奥の路地のドラム缶 → 誘爆でピロティビル C の柱が折れ、ガソリンスタンドへ倒れ込む
-- 給油機の爆発（Config.ExplosionRadius）が、ピロティビル C の柱・右奥のドラム缶・黄金ターゲットに届かない距離にしている
-- （中央の直進だけで高得点の目標がすべて片付かないように）
-- ============================================================
local function buildLayout(): { BuildingSpec }
	local list: { BuildingSpec } = {}
	local function add(spec: BuildingSpec)
		table.insert(list, spec)
	end

	-- ① ピロティ構造・ガラスのエントランスのビル（3棟）
	add(towerSpec({
		id = "PilotisA",
		catalogId = "PilotisTower",
		origin = Vector2.new(-34, -60),
		width = 14,
		depth = 14,
		lobby = "Pilotis",
		lobbyHeight = 10,
		floors = 5, -- 第3弾：3 → 5（巨大スケールで高さ 70）
		floorHeight = 5,
		wallColor = PALETTE.TowerA,
		windowsFront = 5,
		windowsSide = 4,
		ballastSide = 1, -- 大通り側（右）へ倒れ、車やコンビニに倒れ込む
		topple = Vector3.new(1, 0, 0.35),
		billboardIcon = ICONS.Bolt,
		roofIcon = nil,
		waterTower = false,
	}))
	add(towerSpec({
		id = "OfficeB",
		catalogId = "OfficeTower",
		origin = Vector2.new(34, -60),
		width = 14,
		depth = 14,
		lobby = "Glass",
		lobbyHeight = 10,
		floors = 6, -- 第3弾：4 → 6（巨大スケールで高さ 68）
		floorHeight = 4,
		wallColor = PALETTE.TowerB,
		windowsFront = 6,
		windowsSide = 4,
		ballastSide = -1, -- 大通り側（左）へ倒れ、カフェや車に倒れ込む
		topple = Vector3.new(-1, 0, 0),
		billboardIcon = ICONS.Burger,
		roofIcon = ICONS.Star,
		waterTower = false,
	}))
	add(towerSpec({
		id = "PilotisC",
		catalogId = "PilotisTower",
		origin = Vector2.new(-39, -108),
		width = 14,
		depth = 14,
		lobby = "Pilotis",
		lobbyHeight = 10,
		floors = 5, -- 第3弾：4 → 5（巨大スケールで高さ 70）
		floorHeight = 5,
		wallColor = PALETTE.TowerC,
		windowsFront = 5,
		windowsSide = 4,
		ballastSide = 1, -- ガソリンスタンド側（右）へ倒れ込む
		topple = Vector3.new(1, 0, 0),
		billboardIcon = ICONS.Coffee,
		roofIcon = ICONS.Donut,
		waterTower = true,
	}))

	-- ③ ガラス張りのコンビニ・カフェ（手前）
	add(storeSpec({
		id = "Konbini",
		catalogId = "ConvenienceStore",
		origin = Vector2.new(-19, -49),
		wallColor = rgb(245, 245, 240),
		awningColors = { rgb(225, 40, 45), rgb(250, 250, 250) },
		icon = ICONS.Burger,
		shelfColor = rgb(210, 214, 220),
	}))
	add(storeSpec({
		id = "Cafe",
		catalogId = "Cafe",
		origin = Vector2.new(20, -48),
		wallColor = rgb(120, 85, 60),
		awningColors = { rgb(40, 150, 80), rgb(235, 245, 235) },
		icon = ICONS.Coffee,
		shelfColor = rgb(170, 120, 80),
	}))

	-- ④ ガソリンスタンドとドラム缶
	add(gasStationSpec("GasStation", Vector2.new(0, -108)))
	add(drumSpec("DrumR1", Vector2.new(38, -94)))
	add(drumSpec("DrumR2", Vector2.new(42, -100)))
	add(drumSpec("DrumR3", Vector2.new(37, -102)))
	add(drumSpec("DrumL1", Vector2.new(-53, -112)))
	add(drumSpec("DrumL2", Vector2.new(-51, -118)))

	-- ⑤ 黄金ターゲット（右奥）
	add(goldenSpec("GoldenTarget", Vector2.new(40, -116)))

	-- ⑥ 街の小物
	local carColors = PALETTE.CarColors
	add(carSpec("Car1", Vector2.new(-6, -56), 0, carColors[1]))
	add(carSpec("Car2", Vector2.new(6, -64), 180, carColors[2]))
	add(carSpec("Car3", Vector2.new(-30, -78), 90, carColors[3]))
	add(carSpec("Car4", Vector2.new(-6, -89), 0, carColors[4]))
	add(truckSpec("Truck1", Vector2.new(24, -78), -90, rgb(40, 90, 200)))

	add(lampSpec("Lamp1", Vector2.new(-12.8, -41), 90))
	add(lampSpec("Lamp2", Vector2.new(12.8, -41), -90))
	add(lampSpec("Lamp3", Vector2.new(-12.8, -66), 90))
	add(lampSpec("Lamp4", Vector2.new(12.8, -66), -90))
	add(lampSpec("Lamp5", Vector2.new(-12.8, -90), 90))
	add(lampSpec("Lamp6", Vector2.new(12.8, -90), -90))

	add(trafficLightSpec("Signal1", Vector2.new(-12.8, -71.2), 1))
	add(trafficLightSpec("Signal2", Vector2.new(12.8, -84.8), -1))

	add(hydrantSpec("Hydrant1", Vector2.new(-13, -60)))
	add(hydrantSpec("Hydrant2", Vector2.new(13, -52)))
	add(hydrantSpec("Hydrant3", Vector2.new(13, -100)))

	add(vendingSpec("Vending1", Vector2.new(-29, -45), 0, rgb(220, 40, 60)))
	add(vendingSpec("Vending2", Vector2.new(30, -45), 0, rgb(40, 120, 220)))
	add(vendingSpec("Vending3", Vector2.new(-26, -121), 0, rgb(250, 170, 30)))

	add(benchSpec("Bench1", Vector2.new(-38, -41.5), 0))
	add(benchSpec("Bench2", Vector2.new(40, -41.5), 0))
	add(benchSpec("Bench3", Vector2.new(30, -87.5), 0))

	add(treeSpec("Tree1", Vector2.new(-46, -44)))
	add(treeSpec("Tree2", Vector2.new(46, -44)))
	add(treeSpec("Tree3", Vector2.new(-24, -87)))
	add(treeSpec("Tree4", Vector2.new(20, -88)))
	add(treeSpec("Tree5", Vector2.new(-18, -121)))
	add(treeSpec("Tree6", Vector2.new(18, -121)))
	add(treeSpec("Tree7", Vector2.new(-46, -70)))
	return list
end

-- ============================================================
-- Phase 9：ステージ2「日本の城」（天守閣と内部の火薬庫）
-- 寸法はすべて最終的な stud（建物の倍率 scale = 1）。座標はアリーナのローカル座標
-- 【攻略の設計】
-- ・弾（中心の高さ 8.5・半径 7.5）は石垣の土台（高さ 17）の中までしか届かない。火薬庫は土台の上（天守の1層目）にある
-- ・まっすぐ城門を撃ち抜くだけでは、土台の上の床（Deck）の支えが減りきらず、天守は崩れない
-- ・城門から土台の中へ入ったところで衝撃波 → 火薬樽（衝撃波の半径 44）に引火して大爆発、天守が崩れ落ちる
-- ・左右の火薬の荷車を反射で撃つ → 爆発が土台の上の床に届き、床が落ちて天守ごと崩落 → 火薬庫が誘爆
-- ・最上部の金の鯱鉾（黄金ターゲット）は、天守の崩落・爆発で落とす
-- ============================================================

local CASTLE_PALETTE = {
	StoneA = rgb(128, 122, 110),
	StoneB = rgb(116, 110, 100),
	StoneC = rgb(140, 134, 122),
	Deck = rgb(150, 145, 135),
	Plaster = rgb(244, 240, 230),
	Wood = rgb(70, 50, 38), -- 柱・格子（こげ茶）
	Gate = rgb(105, 72, 45),
	Iron = rgb(40, 40, 44),
	Shoji = rgb(245, 236, 212),
	ShojiTransparency = 0.3,
	Roof = rgb(52, 58, 72), -- 濃い青黒の瓦
	RoofEdge = rgb(220, 222, 228), -- 瓦の縁の白い線（漆喰）
	Keg = rgb(140, 45, 32),
	KegBand = rgb(35, 30, 28),
	Glow = rgb(255, 70, 40),
	Gold = rgb(255, 200, 50),
	LanternStone = rgb(160, 156, 146),
	LanternLight = rgb(255, 214, 140),
	Trunk = rgb(95, 70, 55),
	Sakura1 = rgb(255, 185, 210),
	Sakura2 = rgb(255, 215, 230),
	Pine = rgb(45, 95, 55),
	CartWood = rgb(130, 92, 58),
}

local CASTLE = {
	Z = -176, -- 城の中心（ローカル座標の Z。街の手前端 −70 と奥壁 −260 の間）
	-- 天守の倍率（下の寸法はすべて倍率 1 の値。建物の scale として掛ける）。1.5 で高さ約 105・土台 90×69
	Scale = 1.5,
	-- 石垣の土台（中は空洞。木の柱4本が上の床を支える）
	BaseHalfX = 30,
	BaseHalfZ = 23,
	BaseHeight = 17, -- 弾の上端（16.0）より高くして、土台の上の床を弾が直接壊さないようにする
	BaseRows = 2,
	StoneThickness = 6,
	FrontSegments = 2, -- 城門の左右それぞれの石の数（1段あたり）
	BackSegments = 5,
	SideSegments = 3,
	RowInset = 0.8, -- 上の段を内側へずらす量（石垣の反り）
	GateWidth = 14,
	GateHeight = 14,
	GateThickness = 1.6,
	PillarSize = 2.6,
	PillarOffset = Vector2.new(13, 9),
	DeckThickness = 2,
	DeckOverhang = 1,
	DeckMinSupports = 8, -- 支え（上段の石・まぐさ石・柱の合計 20）がこれを下回ると床が落ちる（12 だと片側の石垣を撃ち抜いただけで落ちることがあった）
	-- 天守（下から順に）。halfX・halfZ は壁の外面、bays は1面あたりの柱間の数（正面・側面）
	Tiers = {
		{ height = 13, halfX = 23, halfZ = 17, baysFront = 4, baysSide = 3 },
		{ height = 11, halfX = 19, halfZ = 14, baysFront = 4, baysSide = 3 },
		{ height = 10, halfX = 15, halfZ = 11, baysFront = 3, baysSide = 2 },
		{ height = 9, halfX = 11, halfZ = 8, baysFront = 2, baysSide = 2 },
	},
	WallThickness = 1.4, -- 柱・壁の厚み
	LowerPanelRatio = 0.36, -- 柱間の高さのうち、腰壁の割合
	WindowRatio = 0.4, -- 格子窓の割合（残りは上の小壁）
	EaveThickness = 1.2,
	EaveOverhang = 4,
	SkirtHeight = 3.5, -- 各層の屋根（軒先から上の層の壁までの斜面）の高さ
	EaveMinSupportsRatio = 0.5, -- 各層の屋根の床が落ちる、残りの柱の割合
	TopRoofHeight = 6.5,
	RidgeHeight = 1.2,
	-- 火薬庫（石垣の土台の中、城門の奥の地面）：火薬樽を2つだけ置く。
	-- 地面（土台）に固定するので、床が落ちない限り崩落では火がつかない。弾が届くのは城門の正面付近を通したときだけ。
	-- 爆発は小さめ（ExplosionRadius）にして、土台の中（奥の石垣・柱）だけを壊し、上の床（約 23 上）には届かないようにする。
	-- 天守まで崩すには、衝撃波などで支えをさらに減らす必要がある（城門を通すだけで毎回 50万点になっていたため）
	Magazine = {
		Center = Vector2.new(0, -6),
		KegsX = 2,
		KegsZ = 1,
		KegSpacing = 3.8,
		KegHeight = 3.2,
		KegDiameter = 2.8,
		ExplosionRadius = 20, -- 爆発の半径（stud。倍率を掛けない実寸。共通の Config.ExplosionRadius は 50）
	},
	MagazineLight = { color = rgb(255, 70, 40), range = 30, brightness = 3 },
	-- 金の鯱鉾（棟の両端に1体ずつ。どちらも黄金ターゲット）
	ShachiSize = Vector3.new(2.6, 4.4, 3.4),
	ShachiInset = 2,
	ShachiValue = 6600,
	-- 小物
	Yagura = { positions = { Vector2.new(-80, -232), Vector2.new(80, -232) } },
	-- 火薬車：爆発は小さめ（ExplosionRadius。実寸）にして、城の石垣（約 33 先）には届かないようにする（届くと荷車を撃つだけで天守が崩れた）
	Carts = { positions = { Vector2.new(-78, -165), Vector2.new(78, -165) }, ExplosionRadius = 25 },
	Lanterns = { positions = { Vector2.new(-34, -100), Vector2.new(34, -100), Vector2.new(-34, -128), Vector2.new(34, -128) } },
	Sakura = { positions = { Vector2.new(-62, -96), Vector2.new(62, -96), Vector2.new(-56, -134), Vector2.new(56, -134) } },
	Pines = { positions = { Vector2.new(-58, -206), Vector2.new(58, -206) } },
	-- 基本価値（属性 BaseValue）
	Value = {
		-- 50万点に届きにくいという指摘で、すべて約 1.1 倍にした（石垣 800→880 など）
		Stone = 880,
		Deck = 2200,
		Gate = 1650,
		Column = 440,
		Panel = 440,
		Window = 330,
		Eave = 1320,
		Skirt = 660,
		TopRoof = 2750,
		Ridge = 1650,
	},
}

-- 城の建物（最終寸法・ローカル座標で指定する。buildBuilding の WORLD 倍を打ち消す）
local function newCastleBuilding(id: string, catalogId: string, x: number, z: number, baseSize: Vector3, yaw: number?): BuildingSpec
	local b = newBuilding(id, catalogId, Vector2.new(x / WORLD, z / WORLD), baseSize, yaw)
	b.scale = 1
	return b
end

-- 天守の1層：柱（外周）・柱間（腰壁・格子窓・小壁）・その層の屋根（床と斜面）。
-- 戻り値：この層の屋根の床（上の層の柱の溶接先）の名前
local function addCastleTier(b: BuildingSpec, index: number, y0: number, supports: { string }, nextHalf: Vector2?): string
	local t = CASTLE.Tiers[index]
	local hx, hz, h = t.halfX, t.halfZ, t.height
	local c = CASTLE.WallThickness
	local P = CASTLE_PALETTE
	local V = CASTLE.Value
	local prefix = `T{index}`

	-- 外周の柱の位置（正面の左から時計回り：正面 → 右側面 → 背面 → 左側面）
	local ring: { Vector2 } = {}
	local fx = (2 * hx - c) / t.baysFront
	local sz = (2 * hz - c) / t.baysSide
	for i = 0, t.baysFront do
		table.insert(ring, Vector2.new(-hx + c / 2 + i * fx, hz - c / 2))
	end
	for j = t.baysSide - 1, 1, -1 do
		table.insert(ring, Vector2.new(hx - c / 2, -hz + c / 2 + j * sz))
	end
	for i = t.baysFront, 0, -1 do
		table.insert(ring, Vector2.new(-hx + c / 2 + i * fx, -hz + c / 2))
	end
	for j = 1, t.baysSide - 1 do
		table.insert(ring, Vector2.new(-hx + c / 2, -hz + c / 2 + j * sz))
	end

	local columnNames: { string } = {}
	for k, p in ring do
		local name = `{prefix}Col{k}`
		table.insert(columnNames, name)
		addPart(b, {
			name = name,
			kind = "Normal",
			shape = "Block",
			size = Vector3.new(c, h, c),
			offset = Vector3.new(p.X, y0 + h / 2, p.Y),
			weldTo = supports,
			minSupports = 1,
			color = P.Wood,
			material = Enum.Material.Wood,
			catalogId = "CastleWall",
			baseValue = V.Column,
		})
	end

	-- 柱間：腰壁（白壁）・格子窓（障子）・小壁（白壁）。両隣の柱に溶接し、片方が残っていれば落ちない
	local lowerH = h * CASTLE.LowerPanelRatio
	local windowH = h * CASTLE.WindowRatio
	local upperH = h - lowerH - windowH
	for k = 1, #ring do
		local a = ring[k]
		local bPos = ring[k % #ring + 1]
		local mid = (a + bPos) / 2
		local d = bPos - a
		local alongX = math.abs(d.X) > math.abs(d.Y)
		local length = d.Magnitude - c
		local rotY = if alongX then 0 else 90
		-- 外向き：ローカル +Z（rotY 回転後）が外を向くなら +1
		local out = if alongX then (if mid.Y > 0 then 1 else -1) else (if mid.X > 0 then 1 else -1)
		local cols = { columnNames[k], columnNames[k % #ring + 1] }
		local bay = `{prefix}Bay{k}`
		for _, piece in {
			{ suffix = "Lower", y = y0 + lowerH / 2, height = lowerH, window = false },
			{ suffix = "Window", y = y0 + lowerH + windowH / 2, height = windowH, window = true },
			{ suffix = "Upper", y = y0 + lowerH + windowH + upperH / 2, height = upperH, window = false },
		} do
			addPart(b, {
				name = `{bay}{piece.suffix}`,
				kind = if piece.window then "Fragile" else "Normal",
				shape = "Block",
				size = Vector3.new(length, piece.height, if piece.window then c * 0.5 else c),
				offset = Vector3.new(mid.X, piece.y, mid.Y),
				rotY = rotY,
				weldTo = cols,
				minSupports = 1,
				color = if piece.window then P.Shoji else P.Plaster,
				material = if piece.window then Enum.Material.SmoothPlastic else Enum.Material.Plaster,
				transparency = if piece.window then P.ShojiTransparency else 0,
				catalogId = if piece.window then "ShojiWindow" else "CastleWall",
				baseValue = if piece.window then V.Window else V.Panel,
			})
			if piece.window then
				-- 格子（飾り）：縦の桟3本と横の桟1本を窓の外面に
				local frame = CFrame.new(mid.X, piece.y, mid.Y) * CFrame.Angles(0, math.rad(rotY), 0) * CFrame.new(0, 0, out * (c * 0.25 + 0.08))
				for s = 1, 3 do
					local x = -length / 2 + length * s / 4
					addDecor(b, `{bay}{piece.suffix}`, `Bar{s}`, "Block", Vector3.new(0.3, piece.height, 0.16), frame * CFrame.new(x, 0, 0), P.Wood, Enum.Material.Wood)
				end
				addDecor(b, `{bay}{piece.suffix}`, "BarH", "Block", Vector3.new(length, 0.3, 0.16), frame, P.Wood, Enum.Material.Wood)
			end
		end
	end

	-- この層の屋根：床（軒）と、軒先から上の層の壁（最上層は棟）まで上がる斜面
	local top = y0 + h
	local ov = CASTLE.EaveOverhang
	local eaveName = `{prefix}Eave`
	addPart(b, {
		name = eaveName,
		kind = "Normal",
		shape = "Block",
		size = Vector3.new(2 * (hx + ov), CASTLE.EaveThickness, 2 * (hz + ov)),
		offset = Vector3.new(0, top + CASTLE.EaveThickness / 2, 0),
		weldTo = columnNames,
		minSupports = math.max(1, math.ceil(#columnNames * CASTLE.EaveMinSupportsRatio)),
		color = P.Roof,
		material = Enum.Material.Slate,
		catalogId = "CastleRoof",
		baseValue = V.Eave,
		attributes = { [Config.Attributes.IgnoreDebris] = true }, -- 上の層を全部支えるので、破片では壊れない
	})
	addDecor(b, eaveName, "EdgeLine", "Block", Vector3.new(2 * (hx + ov) + 0.2, 0.35, 2 * (hz + ov) + 0.2), CFrame.new(0, top + 0.18, 0), P.RoofEdge, Enum.Material.Plaster)
	local slopeY = top + CASTLE.EaveThickness
	if nextHalf then
		-- 斜面（4面）：軒先（低い）から上の層の壁（高い）へ
		local sh = CASTLE.SkirtHeight
		local depthZ = hz + ov - nextHalf.Y
		local depthX = hx + ov - nextHalf.X
		for _, s in {
			{ name = "SkirtFront", size = Vector3.new(2 * (hx + ov), sh, depthZ), pos = Vector3.new(0, slopeY + sh / 2, hz + ov - depthZ / 2), rotY = 180 },
			{ name = "SkirtBack", size = Vector3.new(2 * (hx + ov), sh, depthZ), pos = Vector3.new(0, slopeY + sh / 2, -(hz + ov - depthZ / 2)), rotY = 0 },
			{ name = "SkirtRight", size = Vector3.new(2 * (hz + ov), sh, depthX), pos = Vector3.new(hx + ov - depthX / 2, slopeY + sh / 2, 0), rotY = -90 },
			{ name = "SkirtLeft", size = Vector3.new(2 * (hz + ov), sh, depthX), pos = Vector3.new(-(hx + ov - depthX / 2), slopeY + sh / 2, 0), rotY = 90 },
		} do
			addPart(b, {
				name = `{prefix}{s.name}`,
				kind = "Normal",
				shape = "Wedge",
				size = s.size,
				offset = s.pos,
				rotY = s.rotY,
				weldTo = { eaveName },
				minSupports = 1,
				color = P.Roof,
				material = Enum.Material.Slate,
				catalogId = "CastleRoof",
				baseValue = V.Skirt,
			})
		end
	else
		-- 最上層：切妻の大屋根（前後の斜面が中央の棟で合わさる）＋棟＋金の鯱鉾
		local rh = CASTLE.TopRoofHeight
		local depth = hz + ov
		for _, s in { { name = "TopRoofFront", z = depth / 2, rotY = 180 }, { name = "TopRoofBack", z = -depth / 2, rotY = 0 } } do
			addPart(b, {
				name = s.name,
				kind = "Normal",
				shape = "Wedge",
				size = Vector3.new(2 * (hx + ov), rh, depth),
				offset = Vector3.new(0, slopeY + rh / 2, s.z),
				rotY = s.rotY,
				weldTo = { eaveName },
				minSupports = 1,
				color = P.Roof,
				material = Enum.Material.Slate,
				catalogId = "CastleRoof",
				baseValue = V.TopRoof,
			})
		end
		local ridgeLength = 2 * (hx + ov) - 2
		local ridgeY = slopeY + rh + CASTLE.RidgeHeight / 2
		addPart(b, {
			name = "Ridge",
			kind = "Normal",
			shape = "Block",
			size = Vector3.new(ridgeLength, CASTLE.RidgeHeight, 1.8),
			offset = Vector3.new(0, ridgeY - 0.3, 0),
			weldTo = { "TopRoofFront", "TopRoofBack" },
			minSupports = 1,
			color = P.Roof,
			material = Enum.Material.Slate,
			catalogId = "CastleRoof",
			baseValue = V.Ridge,
		})
		-- 金の鯱鉾：頭を下に、尾を高く反らせた魚（本体＝破壊対象 HighValue、黄金ターゲット）
		local ss = CASTLE.ShachiSize
		local shachiY = ridgeY + CASTLE.RidgeHeight / 2 + ss.Y / 2 - 0.3
		local auras: { string } = {}
		for _, side in { -1, 1 } do
			local name = if side < 0 then "ShachiL" else "ShachiR"
			table.insert(auras, name)
			local x = side * (ridgeLength / 2 - CASTLE.ShachiInset)
			addPart(b, {
				name = name,
				kind = "HighValue",
				shape = "Block",
				size = ss,
				offset = Vector3.new(x, shachiY, 0),
				weldTo = { "Ridge" },
				minSupports = 1,
				color = P.Gold,
				catalogId = "GoldenShachihoko",
				baseValue = CASTLE.ShachiValue,
				attributes = { GoldenTarget = true },
			})
			-- 頭（下）・尾（上に反る2枚）・胸びれ（飾り）。尾は城の内側（棟の中央）を向く
			local base = CFrame.new(x, shachiY, 0)
			addDecor(b, name, "Head", "Ball", Vector3.one * (ss.Z * 0.95), base * CFrame.new(0, -ss.Y * 0.35, 0), P.Gold, Enum.Material.Neon)
			for k, tilt in { -25, 25 } do
				addDecor(
					b,
					name,
					`Tail{k}`,
					"Wedge",
					Vector3.new(0.5, ss.Y * 0.6, ss.Z * 0.9),
					base * CFrame.new(-side * 0.6, ss.Y * 0.55, 0) * CFrame.Angles(0, math.rad(90), math.rad(-side * 20)) * CFrame.Angles(math.rad(tilt), 0, 0),
					P.Gold,
					Enum.Material.Neon
				)
			end
			for _, fz in { -1, 1 } do
				addDecor(b, name, `Fin{fz}`, "Block", Vector3.new(0.4, 1.4, 1.6), base * CFrame.new(0, -0.2, fz * (ss.Z / 2 + 0.3)) * CFrame.Angles(math.rad(fz * 30), 0, 0), P.Gold, Enum.Material.Neon)
			end
		end
		b.aura = auras
		table.insert(b.lights, { attachTo = "Ridge", color = ICON_COLORS.Gold, range = 24, brightness = 2 })
	end
	return eaveName
end

-- 天守閣：石垣の土台（中は空洞）＋城門＋土台の上の床＋4層の天守＋内部の火薬庫
local function castleSpec(): BuildingSpec
	local hx, hz = CASTLE.BaseHalfX, CASTLE.BaseHalfZ
	local b = newCastleBuilding("Castle", "CastleStoneWall", 0, CASTLE.Z, Vector3.new(2 * hx + 2, 1, 2 * hz + 2))
	b.scale = CASTLE.Scale -- 天守の中の寸法・飾り・明かりの範囲をまとめて大きくする
	local P = CASTLE_PALETTE
	local V = CASTLE.Value
	local t = CASTLE.StoneThickness
	local rowH = CASTLE.BaseHeight / CASTLE.BaseRows
	local stoneColors = { P.StoneA, P.StoneB, P.StoneC }
	local stoneCount = 0
	local topRow: { string } = {} -- 上の段の石（床の溶接先）

	-- 1面の石を、指定した範囲で segments 個に分けて並べる
	local function stoneRun(face: string, from: number, to: number, fixed: number, alongX: boolean, segments: number, rowNames: { { string } })
		for row = 0, CASTLE.BaseRows - 1 do
			local inset = row * CASTLE.RowInset
			local names: { string } = {}
			local len = (to - from) / segments
			for i = 0, segments - 1 do
				local center = from + len * (i + 0.5)
				local fixedIn = fixed - math.sign(fixed) * inset
				local name = `Stone{face}{row + 1}_{i + 1}`
				stoneCount += 1
				local below = rowNames[row] and rowNames[row][i + 1]
				addPart(b, {
					name = name,
					kind = "Normal",
					shape = "Block",
					size = if alongX then Vector3.new(len - 0.15, rowH - 0.1, t) else Vector3.new(t, rowH - 0.1, len - 0.15),
					offset = if alongX then Vector3.new(center, rowH * (row + 0.5), fixedIn) else Vector3.new(fixedIn, rowH * (row + 0.5), center),
					weldTo = if below then { below } else { "Base" },
					minSupports = if below then 1 else nil,
					color = stoneColors[stoneCount % #stoneColors + 1],
					material = Enum.Material.Slate,
					catalogId = "CastleStoneWall",
					baseValue = V.Stone,
					attributes = { [Config.Attributes.IgnoreDebris] = true }, -- 石垣は重いので、破片では崩れない（弾・爆発・衝撃波で壊れる）
				})
				table.insert(names, name)
				if row == CASTLE.BaseRows - 1 then
					table.insert(topRow, name)
				end
			end
			rowNames[row + 1] = names
		end
	end

	-- 正面（城門の左右）・背面・左右の側面
	local gw = CASTLE.GateWidth
	local frontLeft: { { string } } = {}
	local frontRight: { { string } } = {}
	stoneRun("FrontL", -hx, -gw / 2, hz - t / 2, true, CASTLE.FrontSegments, frontLeft)
	stoneRun("FrontR", gw / 2, hx, hz - t / 2, true, CASTLE.FrontSegments, frontRight)
	stoneRun("Back", -hx, hx, -(hz - t / 2), true, CASTLE.BackSegments, {})
	stoneRun("Left", -(hz - t), hz - t, -(hx - t / 2), false, CASTLE.SideSegments, {})
	stoneRun("Right", -(hz - t), hz - t, hx - t / 2, false, CASTLE.SideSegments, {})

	-- 城門（木の大扉）と、その上のまぐさ石
	addPart(b, {
		name = "Gate",
		kind = "Fragile",
		shape = "Block",
		size = Vector3.new(gw, CASTLE.GateHeight, CASTLE.GateThickness),
		offset = Vector3.new(0, CASTLE.GateHeight / 2, hz - CASTLE.GateThickness / 2),
		weldTo = { "Base" },
		color = P.Gate,
		material = Enum.Material.Wood,
		catalogId = "CastleGate",
		baseValue = V.Gate,
	})
	local gateFace = CFrame.new(0, CASTLE.GateHeight / 2, hz + 0.1)
	addDecor(b, "Gate", "Seam", "Block", Vector3.new(0.4, CASTLE.GateHeight, 0.3), gateFace, P.Iron, Enum.Material.Metal)
	for k, y in { -4.5, 0, 4.5 } do
		addDecor(b, "Gate", `Band{k}`, "Block", Vector3.new(gw, 0.6, 0.3), gateFace * CFrame.new(0, y, 0), P.Iron, Enum.Material.Metal)
		for s = -2, 2 do
			if s ~= 0 then
				addDecor(b, "Gate", `Stud{k}_{s}`, "Ball", Vector3.one * 0.7, gateFace * CFrame.new(s * gw / 5.5, y, 0.25), P.Gold, Enum.Material.Metal)
			end
		end
	end
	local lintelH = CASTLE.BaseHeight - CASTLE.GateHeight
	addPart(b, {
		name = "Lintel",
		kind = "Normal",
		shape = "Block",
		size = Vector3.new(gw + 0.4, lintelH, t),
		offset = Vector3.new(0, CASTLE.GateHeight + lintelH / 2, hz - t / 2 - CASTLE.RowInset),
		weldTo = { frontLeft[CASTLE.BaseRows][CASTLE.FrontSegments], frontRight[CASTLE.BaseRows][1] },
		minSupports = 1,
		color = P.StoneC,
		material = Enum.Material.Slate,
		catalogId = "CastleStoneWall",
		baseValue = V.Stone,
		attributes = { [Config.Attributes.IgnoreDebris] = true },
	})
	table.insert(topRow, "Lintel")

	-- 土台の中の木の柱（4本）
	local pillars: { string } = {}
	for _, p in { { -1, 1 }, { 1, 1 }, { -1, -1 }, { 1, -1 } } do
		local name = `Pillar{#pillars + 1}`
		table.insert(pillars, name)
		addPart(b, {
			name = name,
			kind = "Fragile",
			shape = "Block",
			size = Vector3.new(CASTLE.PillarSize, CASTLE.BaseHeight, CASTLE.PillarSize),
			offset = Vector3.new(p[1] * CASTLE.PillarOffset.X, CASTLE.BaseHeight / 2, p[2] * CASTLE.PillarOffset.Y),
			weldTo = { "Base" },
			color = P.Wood,
			material = Enum.Material.Wood,
			catalogId = "CastleWall",
			baseValue = V.Column,
		})
	end

	-- 土台の上の床（天守の土台）。上段の石・まぐさ石・柱で支え、DeckMinSupports を下回ると落ちる
	local deckSupports = table.clone(topRow)
	for _, name in pillars do
		table.insert(deckSupports, name)
	end
	local deckTop = CASTLE.BaseHeight + CASTLE.DeckThickness
	addPart(b, {
		name = "Deck",
		kind = "Normal",
		shape = "Block",
		size = Vector3.new(2 * (hx + CASTLE.DeckOverhang), CASTLE.DeckThickness, 2 * (hz + CASTLE.DeckOverhang)),
		offset = Vector3.new(0, CASTLE.BaseHeight + CASTLE.DeckThickness / 2, 0),
		weldTo = deckSupports,
		minSupports = CASTLE.DeckMinSupports,
		color = P.Deck,
		material = Enum.Material.Slate,
		catalogId = "CastleStoneWall",
		baseValue = V.Deck,
		attributes = { [Config.Attributes.IgnoreDebris] = true }, -- 天守を全部支えるので、破片では壊れない（支えを失うか爆発で落ちる）
	})

	-- 火薬庫（土台の中、城門の奥の地面）：火薬樽2つ（Explosive、CatalogId = GunpowderKeg）。
	-- 地面（土台）に溶接するので、石垣を少し壊したくらいでは火がつかない。城門を破ると赤い光が見える
	local M = CASTLE.Magazine
	local kegNames: { string } = {}
	for ix = 0, M.KegsX - 1 do
		for iz = 0, M.KegsZ - 1 do
			local name = `Keg{ix + 1}_{iz + 1}`
			table.insert(kegNames, name)
			local x = M.Center.X + (ix - (M.KegsX - 1) / 2) * M.KegSpacing
			local z = M.Center.Y + (iz - (M.KegsZ - 1) / 2) * M.KegSpacing
			addPart(b, {
				name = name,
				kind = "Explosive",
				shape = "Cylinder",
				size = Vector3.new(M.KegHeight, M.KegDiameter, M.KegDiameter),
				offset = Vector3.new(x, M.KegHeight / 2, z),
				weldTo = { "Base" },
				color = P.Keg,
				material = Enum.Material.Wood,
				catalogId = "GunpowderKeg",
				attributes = {
					[Config.Attributes.IgnoreDebris] = true, -- 火薬庫は弾・爆発・衝撃波でだけ火がつく（石垣の破片では誘爆しない）
					[Config.Attributes.ExplosionRadius] = M.ExplosionRadius, -- 小さめの爆発（土台の中だけ）
				},
			})
			for k, dy in { -0.9, 0.9 } do
				addDecor(b, name, `Band{k}`, "Cylinder", Vector3.new(0.25, M.KegDiameter + 0.12, M.KegDiameter + 0.12), CFrame.new(x, M.KegHeight / 2 + dy, z), P.KegBand, Enum.Material.Metal)
			end
		end
	end
	-- 赤く光る火薬の山（飾り）と赤い光
	addDecor(b, kegNames[1], "Glow", "Block", Vector3.new(M.KegSpacing * M.KegsX, 1.2, M.KegSpacing * M.KegsZ), CFrame.new(M.Center.X, 0.6, M.Center.Y), P.Glow, Enum.Material.Neon, 0.35)
	table.insert(b.lights, { attachTo = kegNames[1], color = CASTLE.MagazineLight.color, range = CASTLE.MagazineLight.range, brightness = CASTLE.MagazineLight.brightness })

	-- 天守（4層）
	local supports = { "Deck" }
	local y0 = deckTop
	for i, tier in CASTLE.Tiers do
		local nextTier = CASTLE.Tiers[i + 1]
		local nextHalf = if nextTier then Vector2.new(nextTier.halfX, nextTier.halfZ) else nil
		local eave = addCastleTier(b, i, y0, supports, nextHalf)
		supports = { eave }
		y0 += tier.height + CASTLE.EaveThickness
	end
	return b
end

-- 櫓（やぐら）：石垣＋白壁の小屋＋切妻屋根（CatalogId = Yagura）
local function yaguraSpec(id: string, x: number, z: number): BuildingSpec
	local b = newCastleBuilding(id, "Yagura", x, z, Vector3.new(16, 1, 12))
	local P = CASTLE_PALETTE
	addPart(b, { name = "StoneBase", kind = "Normal", shape = "Block", size = Vector3.new(14, 8, 10), offset = Vector3.new(0, 4, 0), weldTo = { "Base" }, color = P.StoneA, material = Enum.Material.Slate })
	addPart(b, { name = "Body", kind = "Normal", shape = "Block", size = Vector3.new(12, 9, 8), offset = Vector3.new(0, 12.5, 0), weldTo = { "StoneBase" }, minSupports = 1, color = P.Plaster, material = Enum.Material.Plaster })
	addPart(b, { name = "Window", kind = "Fragile", shape = "Block", size = Vector3.new(6, 3, 0.6), offset = Vector3.new(0, 13, 4.2), weldTo = { "Body" }, minSupports = 1, color = P.Shoji, transparency = P.ShojiTransparency, catalogId = "ShojiWindow" })
	for k = 1, 3 do
		addDecor(b, "Window", `Bar{k}`, "Block", Vector3.new(0.3, 3, 0.2), CFrame.new(-3 + k * 1.5, 13, 4.55), P.Wood, Enum.Material.Wood)
	end
	for _, s in { { name = "RoofFront", z = 3, rotY = 180 }, { name = "RoofBack", z = -3, rotY = 0 } } do
		addPart(b, { name = s.name, kind = "Normal", shape = "Wedge", size = Vector3.new(15, 4, 6), offset = Vector3.new(0, 19, s.z), rotY = s.rotY, weldTo = { "Body" }, minSupports = 1, color = P.Roof, material = Enum.Material.Slate })
	end
	addDecor(b, "Body", "Beam", "Block", Vector3.new(12.2, 0.5, 8.2), CFrame.new(0, 9.5, 0), P.Wood, Enum.Material.Wood)
	return b
end

-- 火薬の荷車（荷台＝Normal、CatalogId = PowderCart。火薬樽2つ＝Explosive、CatalogId = GunpowderKeg）
local function powderCartSpec(id: string, x: number, z: number): BuildingSpec
	local b = newCastleBuilding(id, "PowderCart", x, z, Vector3.new(8, 1, 6))
	local P = CASTLE_PALETTE
	addPart(b, { name = "Cart", kind = "Normal", shape = "Block", size = Vector3.new(7, 1, 4.5), offset = Vector3.new(0, 2.2, 0), weldTo = { "Base" }, color = P.CartWood, material = Enum.Material.WoodPlanks })
	for _, w in { -1, 1 } do
		addDecor(b, "Cart", `Wheel{w}`, "CylinderZ", Vector3.new(0.5, 3.6, 3.6), CFrame.new(w * 1.8, 1.8, 2.5), P.Wood, Enum.Material.Wood)
		addDecor(b, "Cart", `WheelB{w}`, "CylinderZ", Vector3.new(0.5, 3.6, 3.6), CFrame.new(w * 1.8, 1.8, -2.5), P.Wood, Enum.Material.Wood)
	end
	addDecor(b, "Cart", "Shaft", "Block", Vector3.new(0.4, 0.4, 6), CFrame.new(-4.2, 2.2, 0) * CFrame.Angles(0, math.rad(90), 0), P.Wood, Enum.Material.Wood)
	for k, kx in { -1.7, 1.7 } do
		local name = `Keg{k}`
		addPart(b, { name = name, kind = "Explosive", shape = "Cylinder", size = Vector3.new(3, 2.6, 2.6), offset = Vector3.new(kx, 4.2, 0), weldTo = { "Cart" }, minSupports = 1, color = P.Keg, material = Enum.Material.Wood, catalogId = "GunpowderKeg", attributes = { [Config.Attributes.ExplosionRadius] = CASTLE.Carts.ExplosionRadius } })
		addDecor(b, name, "Band", "Cylinder", Vector3.new(0.25, 2.72, 2.72), CFrame.new(kx, 4.2, 0), P.KegBand, Enum.Material.Metal)
	end
	return b
end

-- 石灯籠（台＝Normal、火袋＝Fragile。CatalogId = StoneLantern）
local function stoneLanternSpec(id: string, x: number, z: number): BuildingSpec
	local b = newCastleBuilding(id, "StoneLantern", x, z, Vector3.new(4, 1, 4))
	local P = CASTLE_PALETTE
	addPart(b, { name = "Post", kind = "Normal", shape = "Cylinder", size = Vector3.new(5, 1.6, 1.6), offset = Vector3.new(0, 2.5, 0), weldTo = { "Base" }, color = P.LanternStone, material = Enum.Material.Slate })
	addPart(b, { name = "Firebox", kind = "Fragile", shape = "Block", size = Vector3.new(2.6, 2.4, 2.6), offset = Vector3.new(0, 6.2, 0), weldTo = { "Post" }, minSupports = 1, color = P.LanternStone, material = Enum.Material.Slate })
	addDecor(b, "Post", "Foot", "Block", Vector3.new(3, 0.6, 3), CFrame.new(0, 0.3, 0), P.LanternStone, Enum.Material.Slate)
	addDecor(b, "Firebox", "Light", "Block", Vector3.new(1.6, 1.4, 2.7), CFrame.new(0, 6.2, 0), P.LanternLight, Enum.Material.Neon)
	addDecor(b, "Firebox", "Cap", "Block", Vector3.new(3.8, 0.7, 3.8), CFrame.new(0, 7.75, 0), P.LanternStone, Enum.Material.Slate)
	addDecor(b, "Firebox", "Top", "Ball", Vector3.one * 1.1, CFrame.new(0, 8.4, 0), P.LanternStone, Enum.Material.Slate)
	table.insert(b.lights, { attachTo = "Firebox", color = P.LanternLight, range = 14, brightness = 1.5 })
	return b
end

-- 桜の木（幹＝Fragile、花は桃色の球の飾り。CatalogId = SakuraTree）
local function sakuraSpec(id: string, x: number, z: number): BuildingSpec
	local b = newCastleBuilding(id, "SakuraTree", x, z, Vector3.new(4, 1, 4))
	local P = CASTLE_PALETTE
	addPart(b, { name = "Trunk", kind = "Fragile", shape = "Cylinder", size = Vector3.new(9, 1.6, 1.6), offset = Vector3.new(0, 4.5, 0), weldTo = { "Base" }, color = P.Trunk, material = Enum.Material.Wood })
	for k, p in { { 0, 10.5, 0, 8 }, { 2.6, 9.2, 1.4, 6 }, { -2.4, 9.6, -1.2, 6.5 }, { 0.8, 12.2, -1.6, 5 } } do
		addDecor(b, "Trunk", `Bloom{k}`, "Ball", Vector3.one * p[4], CFrame.new(p[1], p[2], p[3]), if k % 2 == 0 then P.Sakura2 else P.Sakura1, Enum.Material.SmoothPlastic)
	end
	return b
end

-- 松の木（幹＝Fragile、葉は平たい円柱を重ねた飾り。CatalogId = PineTree）
local function pineSpec(id: string, x: number, z: number): BuildingSpec
	local b = newCastleBuilding(id, "PineTree", x, z, Vector3.new(4, 1, 4))
	local P = CASTLE_PALETTE
	addPart(b, { name = "Trunk", kind = "Fragile", shape = "Cylinder", size = Vector3.new(12, 1.6, 1.6), offset = Vector3.new(0, 6, 0), weldTo = { "Base" }, color = P.Trunk, material = Enum.Material.Wood })
	for k, p in { { 0.5, 6.5, 9 }, { -0.6, 9.5, 7.5 }, { 0.3, 12.3, 5.5 } } do
		addDecor(b, "Trunk", `Needles{k}`, "Cylinder", Vector3.new(1.6, p[3], p[3]), CFrame.new(p[1], p[2], 0), P.Pine, Enum.Material.Grass)
	end
	return b
end

local function buildCastleLayout(): { BuildingSpec }
	local list: { BuildingSpec } = { castleSpec() }
	for i, p in CASTLE.Yagura.positions do
		table.insert(list, yaguraSpec(`Yagura{i}`, p.X, p.Y))
	end
	for i, p in CASTLE.Carts.positions do
		table.insert(list, powderCartSpec(`PowderCart{i}`, p.X, p.Y))
	end
	for i, p in CASTLE.Lanterns.positions do
		table.insert(list, stoneLanternSpec(`Lantern{i}`, p.X, p.Y))
	end
	for i, p in CASTLE.Sakura.positions do
		table.insert(list, sakuraSpec(`Sakura{i}`, p.X, p.Y))
	end
	for i, p in CASTLE.Pines.positions do
		table.insert(list, pineSpec(`Pine{i}`, p.X, p.Y))
	end
	return list
end

-- ============================================================
-- Phase 9：図鑑の収集物（小さなお宝）
-- 見えない当たり箱（タグ Collectible、属性 CatalogId）＋見た目のパーツ。スコア・連鎖・物理には関わらない。
-- 集まるのは、弾が触れたときと衝撃波が届いたときだけ（DestructionManager）。
-- 置き場所は、ステージごとの候補（COLLECTIBLE_SPOTS）から、街のリセット（1投）ごとに抽選する
-- ============================================================

-- 見た目のパーツ。寸法は最終的な stud、cf は足元の中心（地面）からの相対。正面は +Z（発射ライン側）
type CollectiblePart = StageKit.CollectiblePart

local COLLECTIBLE_DESIGNS: { [string]: { CollectiblePart } } = {}
do
	local white, black, red, gold = rgb(250, 250, 245), rgb(25, 25, 30), rgb(215, 35, 40), rgb(255, 205, 50)
	local metal, neon, wood = Enum.Material.Metal, Enum.Material.Neon, Enum.Material.Wood

	-- 町：招き猫・アヒル・プレゼント箱・金塊・ダイヤ・テディベア・おもちゃのロボット・おもちゃのロケット
	COLLECTIBLE_DESIGNS.ManekiNeko = {
		{ shape = "Ball", size = Vector3.one * 4, cf = CFrame.new(0, 2, 0), color = white },
		{ shape = "Ball", size = Vector3.one * 3.2, cf = CFrame.new(0, 4.7, 0.2), color = white },
		{ shape = "Wedge", size = Vector3.new(0.5, 1, 1), cf = CFrame.new(-0.9, 6.3, 0.2), color = white },
		{ shape = "Wedge", size = Vector3.new(0.5, 1, 1), cf = CFrame.new(0.9, 6.3, 0.2), color = white },
		{ shape = "Cylinder", size = Vector3.new(0.4, 3.1, 3.1), cf = CFrame.new(0, 3.3, 0.1), color = red },
		{ shape = "CylinderZ", size = Vector3.new(0.3, 1.4, 1.4), cf = CFrame.new(0, 2.4, 1.95), color = gold, material = metal },
		{ shape = "Ball", size = Vector3.one * 1.2, cf = CFrame.new(1.6, 5.4, 0.6), color = white },
		{ shape = "Block", size = Vector3.new(0.6, 0.18, 0.1), cf = CFrame.new(-0.6, 4.9, 1.78), color = black },
		{ shape = "Block", size = Vector3.new(0.6, 0.18, 0.1), cf = CFrame.new(0.6, 4.9, 1.78), color = black },
	}
	COLLECTIBLE_DESIGNS.RubberDuck = {
		{ shape = "Ball", size = Vector3.one * 4.2, cf = CFrame.new(0, 2.1, -0.3), color = rgb(255, 220, 40) },
		{ shape = "Ball", size = Vector3.one * 2.8, cf = CFrame.new(0, 4.6, 0.8), color = rgb(255, 220, 40) },
		{ shape = "Block", size = Vector3.new(1.3, 0.5, 1.3), cf = CFrame.new(0, 4.3, 2.3), color = rgb(255, 130, 30) },
		{ shape = "Ball", size = Vector3.one * 0.45, cf = CFrame.new(-0.6, 5, 2.05), color = black },
		{ shape = "Ball", size = Vector3.one * 0.45, cf = CFrame.new(0.6, 5, 2.05), color = black },
		{ shape = "Wedge", size = Vector3.new(1, 1.2, 1.2), cf = CFrame.new(0, 3.1, -2.3), color = rgb(255, 220, 40) },
	}
	COLLECTIBLE_DESIGNS.GiftBox = {
		{ shape = "Block", size = Vector3.new(4, 3.6, 4), cf = CFrame.new(0, 1.8, 0), color = rgb(230, 60, 170) },
		{ shape = "Block", size = Vector3.new(4.1, 3.7, 0.7), cf = CFrame.new(0, 1.8, 0), color = rgb(255, 225, 60) },
		{ shape = "Block", size = Vector3.new(0.7, 3.7, 4.1), cf = CFrame.new(0, 1.8, 0), color = rgb(255, 225, 60) },
		{ shape = "Ball", size = Vector3.one * 1.3, cf = CFrame.new(-0.65, 4, 0), color = rgb(255, 225, 60) },
		{ shape = "Ball", size = Vector3.one * 1.3, cf = CFrame.new(0.65, 4, 0), color = rgb(255, 225, 60) },
	}
	COLLECTIBLE_DESIGNS.GoldBars = {
		{ shape = "Block", size = Vector3.new(1.5, 1, 3.2), cf = CFrame.new(-1.7, 0.5, 0), color = gold, material = metal },
		{ shape = "Block", size = Vector3.new(1.5, 1, 3.2), cf = CFrame.new(0, 0.5, 0), color = gold, material = metal },
		{ shape = "Block", size = Vector3.new(1.5, 1, 3.2), cf = CFrame.new(1.7, 0.5, 0), color = gold, material = metal },
		{ shape = "Block", size = Vector3.new(1.5, 1, 3.2), cf = CFrame.new(-0.85, 1.5, 0), color = gold, material = metal },
		{ shape = "Block", size = Vector3.new(1.5, 1, 3.2), cf = CFrame.new(0.85, 1.5, 0), color = gold, material = metal },
		{ shape = "Block", size = Vector3.new(1.5, 1, 3.2), cf = CFrame.new(0, 2.5, 0), color = gold, material = metal },
	}
	COLLECTIBLE_DESIGNS.Diamond = {
		{ shape = "Cylinder", size = Vector3.new(0.8, 3.2, 3.2), cf = CFrame.new(0, 0.4, 0), color = rgb(90, 90, 110), material = metal },
		{ shape = "Block", size = Vector3.one * 2.8, cf = CFrame.new(0, 3, 0) * CFrame.Angles(math.rad(45), 0, math.rad(45)), color = rgb(110, 235, 255), material = neon },
	}
	COLLECTIBLE_DESIGNS.TeddyBear = {
		{ shape = "Ball", size = Vector3.one * 3.4, cf = CFrame.new(0, 2, 0), color = rgb(165, 110, 65) },
		{ shape = "Ball", size = Vector3.one * 2.8, cf = CFrame.new(0, 4.5, 0.1), color = rgb(165, 110, 65) },
		{ shape = "Ball", size = Vector3.one * 1.1, cf = CFrame.new(-1.1, 5.7, 0), color = rgb(165, 110, 65) },
		{ shape = "Ball", size = Vector3.one * 1.1, cf = CFrame.new(1.1, 5.7, 0), color = rgb(165, 110, 65) },
		{ shape = "Ball", size = Vector3.one * 1.2, cf = CFrame.new(0, 4.2, 1.25), color = rgb(225, 190, 140) },
		{ shape = "Ball", size = Vector3.one * 1.3, cf = CFrame.new(-1.6, 2.5, 0.5), color = rgb(165, 110, 65) },
		{ shape = "Ball", size = Vector3.one * 1.3, cf = CFrame.new(1.6, 2.5, 0.5), color = rgb(165, 110, 65) },
		{ shape = "Ball", size = Vector3.one * 1.4, cf = CFrame.new(-1, 0.7, 1), color = rgb(165, 110, 65) },
		{ shape = "Ball", size = Vector3.one * 1.4, cf = CFrame.new(1, 0.7, 1), color = rgb(165, 110, 65) },
		{ shape = "Cylinder", size = Vector3.new(0.3, 2.6, 2.6), cf = CFrame.new(0, 3.4, 0.1), color = red },
	}
	COLLECTIBLE_DESIGNS.ToyRobot = {
		{ shape = "Block", size = Vector3.new(0.8, 1.6, 0.8), cf = CFrame.new(-0.6, 0.8, 0), color = rgb(110, 115, 125), material = metal },
		{ shape = "Block", size = Vector3.new(0.8, 1.6, 0.8), cf = CFrame.new(0.6, 0.8, 0), color = rgb(110, 115, 125), material = metal },
		{ shape = "Block", size = Vector3.new(2.6, 2.2, 1.6), cf = CFrame.new(0, 2.7, 0), color = rgb(70, 140, 230) },
		{ shape = "Block", size = Vector3.new(0.6, 1.8, 0.6), cf = CFrame.new(-1.7, 2.6, 0), color = rgb(110, 115, 125), material = metal },
		{ shape = "Block", size = Vector3.new(0.6, 1.8, 0.6), cf = CFrame.new(1.7, 2.6, 0), color = rgb(110, 115, 125), material = metal },
		{ shape = "Block", size = Vector3.new(1.8, 1.4, 1.4), cf = CFrame.new(0, 4.5, 0), color = rgb(200, 205, 215), material = metal },
		{ shape = "Block", size = Vector3.new(0.4, 0.3, 0.1), cf = CFrame.new(-0.4, 4.6, 0.72), color = rgb(255, 50, 40), material = neon },
		{ shape = "Block", size = Vector3.new(0.4, 0.3, 0.1), cf = CFrame.new(0.4, 4.6, 0.72), color = rgb(255, 50, 40), material = neon },
		{ shape = "Cylinder", size = Vector3.new(1, 0.2, 0.2), cf = CFrame.new(0, 5.7, 0), color = rgb(110, 115, 125), material = metal },
		{ shape = "Ball", size = Vector3.one * 0.5, cf = CFrame.new(0, 6.3, 0), color = rgb(255, 50, 40), material = neon },
	}
	COLLECTIBLE_DESIGNS.ToyRocket = {
		{ shape = "Cylinder", size = Vector3.new(4, 1.8, 1.8), cf = CFrame.new(0, 2.6, 0), color = white },
		{ shape = "Ball", size = Vector3.one * 1.8, cf = CFrame.new(0, 4.6, 0), color = red },
		{ shape = "Block", size = Vector3.new(1, 1.4, 0.3), cf = CFrame.new(-1.3, 1.1, 0), color = red },
		{ shape = "Block", size = Vector3.new(1, 1.4, 0.3), cf = CFrame.new(1.3, 1.1, 0), color = red },
		{ shape = "Block", size = Vector3.new(0.3, 1.4, 1), cf = CFrame.new(0, 1.1, -1.3), color = red },
		{ shape = "Block", size = Vector3.new(0.3, 1.4, 1), cf = CFrame.new(0, 1.1, 1.3), color = red },
		{ shape = "CylinderZ", size = Vector3.new(0.2, 0.8, 0.8), cf = CFrame.new(0, 3.3, 0.9), color = rgb(90, 200, 255), material = neon },
		{ shape = "Cylinder", size = Vector3.new(0.4, 1.2, 1.2), cf = CFrame.new(0, 0.4, 0), color = rgb(255, 150, 40), material = neon },
	}

	-- 城：兜・千両箱・巻物・だるま・刀・小判・扇子・手裏剣
	COLLECTIBLE_DESIGNS.Kabuto = {
		{ shape = "Block", size = Vector3.new(3.4, 0.8, 3.4), cf = CFrame.new(0, 0.4, 0), color = rgb(110, 30, 30), material = wood },
		{ shape = "Cylinder", size = Vector3.new(0.3, 4.8, 4.8), cf = CFrame.new(0, 1.5, 0), color = rgb(35, 40, 60), material = metal },
		{ shape = "Ball", size = Vector3.one * 3.6, cf = CFrame.new(0, 2.6, 0), color = rgb(35, 40, 60), material = metal },
		{ shape = "Block", size = Vector3.new(1.2, 0.8, 0.3), cf = CFrame.new(0, 3.3, 1.75), color = gold, material = metal },
		{ shape = "Block", size = Vector3.new(0.35, 2.6, 0.3), cf = CFrame.new(-0.9, 4.8, 1.5) * CFrame.Angles(0, 0, math.rad(22)), color = gold, material = metal },
		{ shape = "Block", size = Vector3.new(0.35, 2.6, 0.3), cf = CFrame.new(0.9, 4.8, 1.5) * CFrame.Angles(0, 0, math.rad(-22)), color = gold, material = metal },
	}
	COLLECTIBLE_DESIGNS.Senryobako = {
		{ shape = "Block", size = Vector3.new(4, 2.4, 2.6), cf = CFrame.new(0, 1.2, 0), color = rgb(95, 55, 35), material = wood },
		{ shape = "Block", size = Vector3.new(4.2, 0.5, 2.8), cf = CFrame.new(0, 2.65, 0), color = rgb(80, 45, 30), material = wood },
		{ shape = "Block", size = Vector3.new(0.4, 2.95, 2.7), cf = CFrame.new(-1.3, 1.45, 0), color = black, material = metal },
		{ shape = "Block", size = Vector3.new(0.4, 2.95, 2.7), cf = CFrame.new(1.3, 1.45, 0), color = black, material = metal },
		{ shape = "Cylinder", size = Vector3.new(0.25, 1.4, 0.9), cf = CFrame.new(-0.7, 3.05, 0.3), color = gold, material = metal },
		{ shape = "Cylinder", size = Vector3.new(0.25, 1.4, 0.9), cf = CFrame.new(0.5, 3.05, -0.3) * CFrame.Angles(0, math.rad(40), 0), color = gold, material = metal },
		{ shape = "Cylinder", size = Vector3.new(0.25, 1.4, 0.9), cf = CFrame.new(0, 3.3, 0.1) * CFrame.Angles(0, math.rad(-25), 0), color = gold, material = metal },
	}
	COLLECTIBLE_DESIGNS.Makimono = {
		{ shape = "Block", size = Vector3.new(3.6, 0.1, 3), cf = CFrame.new(0, 0.05, 1.9), color = rgb(245, 235, 205) },
		{ shape = "CylinderX", size = Vector3.new(4.6, 1.8, 1.8), cf = CFrame.new(0, 0.9, 0), color = rgb(245, 235, 205) },
		{ shape = "CylinderX", size = Vector3.new(0.4, 2.1, 2.1), cf = CFrame.new(-2.4, 1.05, 0), color = rgb(140, 30, 35), material = wood },
		{ shape = "CylinderX", size = Vector3.new(0.4, 2.1, 2.1), cf = CFrame.new(2.4, 1.05, 0), color = rgb(140, 30, 35), material = wood },
		{ shape = "CylinderX", size = Vector3.new(0.3, 1.9, 1.9), cf = CFrame.new(0, 0.9, 0), color = red },
	}
	COLLECTIBLE_DESIGNS.Daruma = {
		{ shape = "Ball", size = Vector3.one * 4.4, cf = CFrame.new(0, 2.2, 0), color = red },
		{ shape = "CylinderZ", size = Vector3.new(0.3, 2.4, 2.4), cf = CFrame.new(0, 2.7, 1.95), color = white },
		{ shape = "Ball", size = Vector3.one * 0.55, cf = CFrame.new(-0.5, 2.9, 2.15), color = black },
		{ shape = "Ball", size = Vector3.one * 0.55, cf = CFrame.new(0.5, 2.9, 2.15), color = black },
		{ shape = "Block", size = Vector3.new(1.6, 0.3, 0.2), cf = CFrame.new(0, 1.2, 2.05), color = gold, material = metal },
	}
	COLLECTIBLE_DESIGNS.Katana = {
		{ shape = "Block", size = Vector3.new(4.6, 0.4, 1.4), cf = CFrame.new(0, 0.2, 0), color = black },
		{ shape = "Block", size = Vector3.new(0.4, 2.4, 1.2), cf = CFrame.new(-1.6, 1.4, 0), color = black },
		{ shape = "Block", size = Vector3.new(0.4, 2.4, 1.2), cf = CFrame.new(1.6, 1.4, 0), color = black },
		{ shape = "Block", size = Vector3.new(5.2, 0.3, 0.3), cf = CFrame.new(0.4, 2.7, 0), color = rgb(225, 230, 240), material = metal },
		{ shape = "Block", size = Vector3.new(1.4, 0.35, 0.4), cf = CFrame.new(-2.9, 2.7, 0), color = rgb(60, 30, 30) },
		{ shape = "CylinderX", size = Vector3.new(0.2, 1, 1), cf = CFrame.new(-2.15, 2.7, 0), color = gold, material = metal },
	}
	COLLECTIBLE_DESIGNS.Koban = {
		{ shape = "Block", size = Vector3.new(4, 0.4, 3), cf = CFrame.new(0, 0.2, 0), color = rgb(120, 70, 40), material = wood },
		{ shape = "Cylinder", size = Vector3.new(0.3, 2.6, 1.6), cf = CFrame.new(-0.9, 0.55, 0), color = gold, material = metal },
		{ shape = "Cylinder", size = Vector3.new(0.3, 2.6, 1.6), cf = CFrame.new(-0.9, 0.85, 0) * CFrame.Angles(0, math.rad(12), 0), color = gold, material = metal },
		{ shape = "Cylinder", size = Vector3.new(0.3, 2.6, 1.6), cf = CFrame.new(0.9, 0.55, 0.2), color = gold, material = metal },
		{ shape = "Cylinder", size = Vector3.new(0.3, 2.6, 1.6), cf = CFrame.new(0.9, 0.85, 0.2) * CFrame.Angles(0, math.rad(-15), 0), color = gold, material = metal },
		{ shape = "Cylinder", size = Vector3.new(0.3, 2.6, 1.6), cf = CFrame.new(0.9, 1.15, 0.2) * CFrame.Angles(0, math.rad(8), 0), color = gold, material = metal },
		{ shape = "CylinderZ", size = Vector3.new(0.3, 2.6, 2.6), cf = CFrame.new(0, 1.7, -0.6), color = gold, material = metal },
	}
	COLLECTIBLE_DESIGNS.Sensu = {
		{ shape = "Block", size = Vector3.new(2, 0.4, 1.2), cf = CFrame.new(0, 0.2, 0), color = black },
		{ shape = "Ball", size = Vector3.one * 0.6, cf = CFrame.new(0, 0.7, 0.1), color = gold, material = metal },
	}
	for k = 0, 6 do
		local angle = -60 + k * 20
		table.insert(COLLECTIBLE_DESIGNS.Sensu, {
			shape = "Block",
			size = Vector3.new(1.1, 3.8, 0.1),
			cf = CFrame.new(0, 0.7, 0) * CFrame.Angles(0, 0, math.rad(angle)) * CFrame.new(0, 2, 0),
			color = if k % 2 == 0 then red else white,
		})
	end
	COLLECTIBLE_DESIGNS.Shuriken = {
		{ shape = "Block", size = Vector3.new(1.4, 1, 1), cf = CFrame.new(0, 0.5, 0), color = rgb(110, 30, 30), material = wood },
		{ shape = "Block", size = Vector3.new(4.4, 1, 0.25), cf = CFrame.new(0, 3, 0) * CFrame.Angles(0, 0, math.rad(45)), color = rgb(70, 75, 85), material = metal },
		{ shape = "Block", size = Vector3.new(4.4, 1, 0.25), cf = CFrame.new(0, 3, 0) * CFrame.Angles(0, 0, math.rad(-45)), color = rgb(70, 75, 85), material = metal },
		{ shape = "CylinderZ", size = Vector3.new(0.35, 1.2, 1.2), cf = CFrame.new(0, 3, 0), color = rgb(160, 165, 175), material = metal },
	}
end

for id, design in MuseumStage.designs do
	COLLECTIBLE_DESIGNS[id] = design
end
for id, design in TempleStage.designs do
	COLLECTIBLE_DESIGNS[id] = design
end
for id, design in PlanetStage.designs do
	COLLECTIBLE_DESIGNS[id] = design
end

-- 置き場所の候補（ローカル座標。x, z は最終的な stud）。kind は狙い方の種類（ログ・設計の確認用）。
-- host があれば、そのパーツ（建物 ID ＋パーツ名）の上面に置いて溶接する（建物と一緒に落ちる）。なければ地面に固定する。
-- ・Corner：反射壁沿いの通路・奥の隅。反射した弾でだけ集まる（属性 NeedsReflection。水色に光る）
-- ・Inside：建物の中（ガラス・柱・城門を撃ち抜いた先）
-- ・High：屋根の上（弾は届かない。真下近くで衝撃波を出すと届く）
type CollectibleSpot = StageKit.CollectibleSpot
local COLLECTIBLE_SPOTS: { [string]: { CollectibleSpot } } = {
	Stage1_Town = {
		{ x = 110, z = -250, kind = "Corner" },
		{ x = -110, z = -250, kind = "Corner" },
		{ x = 110, z = -170, kind = "Corner" },
		{ x = -110, z = -160, kind = "Corner" },
		{ x = -38, z = -91.5, kind = "Inside" }, -- コンビニの中（棚の手前）
		{ x = 40, z = -89.5, kind = "Inside" }, -- カフェの中
		{ x = -68, z = -120, kind = "Inside" }, -- ピロティビル A の1階
		{ x = 68, z = -120, kind = "Inside" }, -- オフィスビルのガラスのエントランス
		{ x = -78, z = -216, kind = "Inside" }, -- ピロティビル C の1階
		{ x = -38, z = -98, kind = "High", host = { building = "Konbini", part = "Roof" } },
		{ x = 40, z = -96, kind = "High", host = { building = "Cafe", part = "Roof" } },
		{ x = 0, z = -216, kind = "High", host = { building = "GasStation", part = "Canopy" } },
	},
	Stage2_Castle = {
		{ x = 110, z = -250, kind = "Corner" },
		{ x = -110, z = -250, kind = "Corner" },
		{ x = -28, z = -196, kind = "Inside" }, -- 石垣の土台の中（奥の左右）
		{ x = 28, z = -196, kind = "Inside" },
		{ x = 0, z = -197, kind = "Inside" }, -- 火薬庫の奥
		{ x = -28, z = -170, kind = "Inside" }, -- 土台の中（城門の脇の奥）
		{ x = 28, z = -170, kind = "Inside" },
		{ x = -80, z = -232, kind = "High", host = { building = "Yagura1", part = "RoofFront" } },
		{ x = 80, z = -232, kind = "High", host = { building = "Yagura2", part = "RoofFront" } },
		{ x = 0, z = -143.5, kind = "High", host = { building = "Castle", part = "Deck" } }, -- 土台の上の床の正面
	},
	Stage3_Museum = MuseumStage.spots,
	Stage4_Temple = TempleStage.spots,
	Stage5_Planet = PlanetStage.spots,
}

-- ============================================================
-- 生成
-- ============================================================

-- タグ別の既定の見た目（色・材質は Config.TownStyle）
local KIND_STYLE: { [DestructibleKind]: { tag: string, color: Color3, material: Enum.Material } } = {
	Normal = { tag = Config.Tags.DestructibleNormal, color = Config.TownStyle.Normal.Color, material = Config.TownStyle.Normal.Material },
	Fragile = { tag = Config.Tags.DestructibleFragile, color = Config.TownStyle.Fragile.Color, material = Config.TownStyle.Fragile.Material },
	Explosive = { tag = Config.Tags.DestructibleExplosive, color = Config.TownStyle.Explosive.Color, material = Config.TownStyle.Explosive.Material },
	HighValue = { tag = Config.Tags.DestructibleHighValue, color = Config.TownStyle.HighValue.Color, material = Config.TownStyle.HighValue.Material },
}

local ARENA_STYLE = Config.ArenaStyle

-- Phase 9：アリーナと遠景の見た目の種類（寸法・反射壁・発射ラインはどちらも同じ）
type Theme = "Town" | "Castle" | "Museum" | "Temple" | "Planet"

local StageBuilder = {}

-- Phase 7：プレイヤーごとのアリーナ（原点にずらした複製）。GameServer が持ち、各関数に渡す
export type ArenaContext = {
	player: Player,
	origin: Vector3, -- このアリーナの原点（ワールド座標。Y・Z は 0）
	folder: Folder, -- Workspace.Arenas.Arena_<UserId>
	stageId: string, -- Phase 9：現在のステージ
	arena: Model?, -- 現在のアリーナ（床・反射壁・フィールド）
	scenery: Model?, -- 現在の遠景
	townTemplate: Model, -- 原点にずらした街の複製（ServerStorage。リセットで Clone する）
	town: Model?, -- 現在の街
	weldIndex: { [BasePart]: { WeldConstraint } },
	walls: { BasePart }, -- 反射壁と奥壁（弾の壁判定用）
	bullets: Model, -- 弾の入れ物
	spawn: SpawnLocation?,
}

-- 原点に作った雛形（ServerStorage.DSA_Templates.<ステージ ID>）
type StageTemplates = { arena: Model, scenery: Model, town: Model }
local stageTemplates: { [string]: StageTemplates } = {}

-- 溶接の索引（パーツ → そのパーツに接続している StageWeld のリスト）。アリーナごとに、構築時とリセット後に作り直す
local function addToIndex(index: { [BasePart]: { WeldConstraint } }, part: BasePart?, weld: WeldConstraint)
	if not part then
		return
	end
	local list = index[part]
	if not list then
		list = {}
		index[part] = list
	end
	table.insert(list, weld)
end

local function buildWeldIndex(town: Instance): { [BasePart]: { WeldConstraint } }
	local index: { [BasePart]: { WeldConstraint } } = {}
	for _, inst in town:GetDescendants() do
		if inst:IsA("WeldConstraint") and CollectionService:HasTag(inst, Config.Tags.StageWeld) then
			addToIndex(index, inst.Part0, inst)
			addToIndex(index, inst.Part1, inst)
		end
	end
	return index
end

-- アリーナと街の入れ物。StreamingEnabled のプレースでも、キャラクターなしで全体がクライアントへ届くよう
-- Persistent（常に丸ごと複製）の Model にする。Phase 7：複製は持ち主のプレイヤーにだけ Persistent にする
-- （PersistentPerPlayer。他のプレイヤーには通常のストリーミングなので、遠く離れた他人のアリーナは届かない）
local function newPersistentContainer(name: string): Model
	local model = Instance.new("Model")
	model.Name = name
	model.ModelStreamingMode = Enum.ModelStreamingMode.Persistent
	return model
end

local function makePersistentFor(model: Model, player: Player)
	model.ModelStreamingMode = Enum.ModelStreamingMode.PersistentPerPlayer
	local ok, err = pcall(function()
		model:AddPersistentPlayer(player)
	end)
	if not ok then
		warn(`[StageBuilder] AddPersistentPlayer failed for {model.Name}: {err}`)
	end
end

-- AI 生成メッシュは正面が -Z（Roblox 標準）。このゲームの建物・収集物は正面が +Z なので、Y 軸で 180 度回す
local MESH_FACING = CFrame.Angles(0, math.pi, 0)

-- AI 生成メッシュの MeshPart（同じ MeshId は1回だけ読み込み、あとは Clone）。失敗したら nil
local meshCache: { [string]: MeshPart | false } = {}
local function loadMeshPart(meshId: string): MeshPart?
	local cached = meshCache[meshId]
	if cached == nil then
		local ok, mesh = pcall(function()
			return AssetService:CreateMeshPartAsync(meshId)
		end)
		if not ok then
			warn(`[StageBuilder] mesh load failed {meshId}: {mesh}`)
		end
		cached = if ok then mesh else false
		meshCache[meshId] = cached
	end
	if cached then
		return cached:Clone()
	end
	return nil
end

local function newPart(name: string, size: Vector3, cframe: CFrame, parent: Instance): Part
	local part = Instance.new("Part")
	part.Name = name
	part.Size = size
	part.CFrame = cframe
	part.TopSurface = Enum.SurfaceType.Smooth
	part.BottomSurface = Enum.SurfaceType.Smooth
	part.Parent = parent
	return part
end

-- アリーナの見た目だけのパーツ（アンカー。当たり判定・クエリ・接触なし）
local function newArenaDecor(name: string, size: Vector3, cframe: CFrame, color: Color3, material: Enum.Material, parent: Instance): Part
	local part = newPart(name, size, cframe, parent)
	part.Anchored = true
	part.CanCollide = false
	part.CanQuery = false
	part.CanTouch = false
	part.Color = color
	part.Material = material
	part.CastShadow = material ~= Enum.Material.Neon
	return part
end

local function addStageWeld(a: BasePart, b: BasePart)
	local weld = Instance.new("WeldConstraint")
	weld.Part0 = a
	weld.Part1 = b
	weld.Parent = a
	CollectionService:AddTag(weld, Config.Tags.StageWeld)
end

local function shapeRotation(shape: ShapeName): CFrame
	if shape == "Cylinder" then
		return CFrame.Angles(0, 0, math.rad(90)) -- 円柱の軸（X）を縦（Y）へ
	elseif shape == "CylinderZ" then
		return CFrame.Angles(0, math.rad(90), 0) -- 円柱の軸（X）を奥行き（Z）へ
	end
	return CFrame.identity
end

local function partTypeOf(shape: ShapeName): Enum.PartType
	if shape == "Ball" then
		return Enum.PartType.Ball
	elseif shape == "Wedge" then
		return Enum.PartType.Wedge
	elseif shape == "Cylinder" or shape == "CylinderX" or shape == "CylinderZ" then
		return Enum.PartType.Cylinder
	end
	return Enum.PartType.Block
end

-- 地面の高さ（歩道ブロックの上なら歩道の上面、それ以外は道路＝床の上面）
local function groundYAt(x: number, z: number): number
	for _, blk in BLOCKS do
		if x >= blk.minX and x <= blk.maxX and z >= blk.minZ and z <= blk.maxZ then
			return Config.FloorTopY + ARENA_STYLE.SidewalkHeight
		end
	end
	return Config.FloorTopY
end

-- 床に置く道路標示（長方形）
local function marking(name: string, sizeX: number, sizeZ: number, cx: number, cz: number, color: Color3, parent: Instance)
	local t = ARENA_STYLE.MarkingThickness
	newArenaDecor(name, Vector3.new(sizeX, t, sizeZ), CFrame.new(cx, Config.FloorTopY + t / 2, cz), color, Enum.Material.SmoothPlastic, parent)
end

local function buildRoads(arena: Instance)
	local s = ARENA_STYLE
	local floorY = Config.FloorTopY

	-- 歩道ブロック：縁石色のブロック（当たり判定あり）＋上面の歩道タイル（見た目だけ）
	for _, blk in BLOCKS do
		local sx, sz = blk.maxX - blk.minX, blk.maxZ - blk.minZ
		local cx, cz = (blk.minX + blk.maxX) / 2, (blk.minZ + blk.maxZ) / 2
		local curb = newPart(`Sidewalk_{blk.name}`, Vector3.new(sx, s.SidewalkHeight, sz), CFrame.new(cx, floorY + s.SidewalkHeight / 2, cz), arena)
		curb.Anchored = true
		curb.CanQuery = false
		curb.CanTouch = false
		curb.Color = s.CurbColor
		curb.Material = Enum.Material.Concrete
		newArenaDecor(
			`SidewalkTop_{blk.name}`,
			Vector3.new(sx - 2 * s.CurbWidth, 0.02, sz - 2 * s.CurbWidth),
			CFrame.new(cx, floorY + s.SidewalkHeight + 0.01, cz),
			s.SidewalkColor,
			s.SidewalkMaterial,
			arena
		)
	end

	-- 大通りの中央線（黄色の2本線）
	local cl = STREET.CenterLine
	for _, side in { -1, 1 } do
		marking(
			"CenterLine",
			s.MarkingWidth,
			cl.maxZ - cl.minZ,
			side * (s.CenterLineGap + s.MarkingWidth) / 2,
			(cl.minZ + cl.maxZ) / 2,
			s.CenterLineColor,
			arena
		)
	end

	-- 白の破線
	for _, line in STREET.DashedLines do
		local a = math.min(line.from, line.to)
		local b = math.max(line.from, line.to)
		local pos = a
		while pos + s.DashLength <= b do
			local mid = pos + s.DashLength / 2
			if line.axis == "X" then
				marking("Dash", s.DashLength, s.MarkingWidth, mid, line.fixed, s.LineColor, arena)
			else
				marking("Dash", s.MarkingWidth, s.DashLength, line.fixed, mid, s.LineColor, arena)
			end
			pos += s.DashLength + s.DashGap
		end
	end

	-- 横断歩道（縞模様）
	local period = s.CrosswalkStripeWidth + s.CrosswalkStripeGap
	for _, cw in STREET.Crosswalks do
		local count = math.floor((cw.span + s.CrosswalkStripeGap) / period)
		local total = count * period - s.CrosswalkStripeGap
		for i = 0, count - 1 do
			local offset = -total / 2 + s.CrosswalkStripeWidth / 2 + i * period
			if cw.axis == "X" then
				marking("Crosswalk", s.CrosswalkStripeWidth, s.CrosswalkLength, cw.center.X + offset, cw.center.Y, s.LineColor, arena)
			else
				marking("Crosswalk", s.CrosswalkLength, s.CrosswalkStripeWidth, cw.center.X, cw.center.Y + offset, s.LineColor, arena)
			end
		end
	end
end

-- 防壁の飾り：上部の黄色と黒の警戒ストライプ（斜めの黒帯）・発光ライン・笠木。
-- 壁の内面に沿って置く。faceCf は内面の中心（+Z が街の内側、X が壁に沿う向き、Y が上）、length は壁の長さ
local function decorateWall(name: string, faceCf: CFrame, length: number, neonColor: Color3, parent: Instance)
	local s = ARENA_STYLE
	local top = s.WallBaseHeight -- ストライプと発光ラインは、コンクリートの腰壁の上端に付ける
	local floorY = Config.FloorTopY

	-- ガラスの支柱（腰壁の上から壁の上端まで）
	local glassHeight = Config.WallHeight - s.WallBaseHeight
	local posts = math.floor(length / s.WallPostSpacing)
	for i = 0, posts do
		local x = -length / 2 + i * (length / math.max(1, posts))
		newArenaDecor(
			`{name}_Post`,
			Vector3.new(s.WallPostWidth, glassHeight, s.WallPostWidth),
			faceCf * CFrame.new(x, floorY + s.WallBaseHeight + glassHeight / 2, s.WallPostWidth / 2),
			s.WallPostColor,
			Enum.Material.Metal,
			parent
		)
	end
	local stripeY = floorY + top - s.StripeTopGap - s.StripeHeight / 2

	-- 黄色の帯
	newArenaDecor(`{name}_Stripe`, Vector3.new(length, s.StripeHeight, 0.1), faceCf * CFrame.new(0, stripeY, 0.05), s.StripeYellow, Enum.Material.SmoothPlastic, parent)
	-- 斜めの黒帯（帯の上下からはみ出さない長さにする）
	local angle = math.rad(s.StripeAngle)
	local barLength = math.max(0.5, (s.StripeHeight - s.StripeBarWidth * math.cos(angle)) / math.sin(angle))
	local count = math.floor(length / s.StripePeriod)
	for i = 0, count - 1 do
		local x = -length / 2 + s.StripePeriod * (i + 0.5)
		newArenaDecor(
			`{name}_StripeBar`,
			Vector3.new(barLength, s.StripeBarWidth, 0.12),
			faceCf * CFrame.new(x, stripeY, 0.08) * CFrame.Angles(0, 0, angle),
			s.StripeBlack,
			Enum.Material.SmoothPlastic,
			parent
		)
	end
	-- 発光ライン
	newArenaDecor(
		`{name}_NeonLine`,
		Vector3.new(length, s.NeonLineHeight, 0.25),
		faceCf * CFrame.new(0, floorY + top - s.NeonLineTopGap, 0.125),
		neonColor,
		Enum.Material.Neon,
		parent
	)
end

-- 発射ラインより手前のフィールド：キャラクターが自由に歩ける広い広場（ショップや碑を置く場所。±HalfWidth × Depth）。
-- アリーナ（床・反射壁）は発射ラインのすぐ手前（ArenaRearMargin）で終わり、その手前全体がフィールドになる。
-- 街との境に見えない柵（ReflectWall グループなので弾は通り抜け、キャラクターは街へ入れない）、
-- 外周（左右・手前）に低い壁と見えない柵、キャラクターの出現位置を置く
local function buildField(arena: Instance, theme: Theme)
	local f = Config.Field
	local s = ARENA_STYLE
	local halfW = Config.ArenaHalfWidth
	local fieldHalfW = f.HalfWidth
	local wt = Config.WallThickness
	local floorY = Config.FloorTopY
	local zNear = Config.LaunchLineZ + f.FrontGap -- 街の側の端（アリーナの床の手前端と同じ）
	local zFar = Config.LaunchLineZ + f.Depth -- 手前端
	local depth = zFar - zNear
	local zMid = (zNear + zFar) / 2

	-- 床（広場のタイル）
	local floor = newPart("FieldFloor", Vector3.new(2 * (fieldHalfW + wt), Config.FloorThickness, depth + wt), CFrame.new(0, floorY - Config.FloorThickness / 2, zMid + wt / 2), arena)
	floor.Anchored = true
	local castle = theme == "Castle"
	local museum = theme == "Museum"
	local temple = theme == "Temple"
	local planet = theme == "Planet"
	floor.Color = if castle then Config.CastleArena.PlazaColor elseif museum then Config.MuseumArena.PlazaColor elseif temple then Config.TempleArena.PlazaColor elseif planet then Config.PlanetArena.PlazaColor else f.PlazaColor
	floor.Material = if castle then Config.CastleArena.PlazaMaterial elseif museum then Config.MuseumArena.PlazaMaterial elseif temple then Config.TempleArena.PlazaMaterial elseif planet then Config.PlanetArena.PlazaMaterial else f.PlazaMaterial

	local function invisibleBarrier(name: string, size: Vector3, center: Vector3)
		local part = newPart(name, size, CFrame.new(center), arena)
		part.Anchored = true
		part.Transparency = 1
		part.CanQuery = false
		part.CanTouch = false
		part.CollisionGroup = Config.CollisionGroups.ReflectWall -- 弾とは衝突しない
	end
	local function lowWall(name: string, size: Vector3, center: Vector3)
		local part = newPart(name, size, CFrame.new(center), arena)
		part.Anchored = true
		part.CanQuery = false
		part.Color = if castle then Config.CastleArena.EdgeWallColor elseif museum then Config.MuseumArena.EdgeWallColor elseif temple then Config.TempleArena.EdgeWallColor elseif planet then Config.PlanetArena.EdgeWallColor else s.WallColor
		part.Material = if castle then Config.CastleArena.EdgeWallMaterial elseif museum then Config.MuseumArena.EdgeWallMaterial elseif temple then Config.TempleArena.EdgeWallMaterial elseif planet then Config.PlanetArena.EdgeWallMaterial else s.WallMaterial
	end
	local barrierY = floorY + f.BarrierHeight / 2
	local edgeY = floorY + f.EdgeWallHeight / 2

	-- 街との境（見えない柵。フィールドの全幅）
	invisibleBarrier("FieldBarrierFront", Vector3.new(2 * (fieldHalfW + wt), f.BarrierHeight, 1), Vector3.new(0, barrierY, zNear + 0.5))
	-- アリーナの反射壁より外側の境には、低い壁も置く（フィールドの端に見えるように）
	for _, side in { -1, 1 } do
		local inner = halfW + wt
		local width = fieldHalfW + wt - inner
		lowWall(`FieldFrontWall{if side < 0 then "L" else "R"}`, Vector3.new(width, f.EdgeWallHeight, wt), Vector3.new(side * (inner + width / 2), edgeY, zNear + wt / 2))
	end
	-- 手前端
	lowWall("FieldRearWall", Vector3.new(2 * (fieldHalfW + wt), f.EdgeWallHeight, wt), Vector3.new(0, edgeY, zFar + wt / 2))
	invisibleBarrier("FieldBarrierRear", Vector3.new(2 * (fieldHalfW + wt), f.BarrierHeight, 1), Vector3.new(0, barrierY, zFar + 0.5))
	-- 左右
	for _, side in { -1, 1 } do
		local name = if side < 0 then "L" else "R"
		lowWall(`FieldSideWall{name}`, Vector3.new(wt, f.EdgeWallHeight, depth), Vector3.new(side * (fieldHalfW + wt / 2), edgeY, zMid))
		invisibleBarrier(`FieldBarrierSide{name}`, Vector3.new(1, f.BarrierHeight, depth), Vector3.new(side * (fieldHalfW + 0.5), barrierY, zMid))
	end

	local spawn = Instance.new("SpawnLocation")
	spawn.Name = "FieldSpawn"
	spawn.Size = f.SpawnSize
	spawn.CFrame = CFrame.new(0, floorY + f.SpawnSize.Y / 2, Config.LaunchLineZ + f.SpawnZ)
	spawn.Anchored = true
	spawn.CanQuery = false
	spawn.Neutral = true
	spawn.Duration = 0 -- 出現時のバリア（ForceField）を出さない
	spawn.Color = f.SpawnColor
	spawn.Material = Enum.Material.SmoothPlastic
	spawn.Transparency = 1 -- 出現位置は見せない（床の上に色の板が残って見えるため）
	spawn.CanCollide = false
	spawn.CanTouch = false
	spawn.TopSurface = Enum.SurfaceType.Smooth
	spawn.Parent = arena

	-- スコア表とショップ（発射位置の範囲と反射壁より外側）
	FieldProps.build(arena)
end

-- Phase 9：城壁（塀）の見た目：石垣の上に白壁（こげ茶の柱）、いちばん上に瓦屋根。
-- center は壁の中心線（X, Z）、axis は壁が伸びる向き（水平の単位ベクトル）、length は長さ
local function decorateCastleWall(name: string, center: Vector3, axis: Vector3, length: number, parent: Instance)
	local C = Config.CastleArena
	local wt = Config.WallThickness
	local floorY = Config.FloorTopY
	local normal = Vector3.new(-axis.Z, 0, axis.X)
	local basis = CFrame.fromMatrix(Vector3.zero, axis, Vector3.yAxis, normal)
	local function at(offset: Vector3): CFrame
		return CFrame.new(center) * basis * CFrame.new(offset)
	end
	-- 石垣
	newArenaDecor(`{name}_Stone`, Vector3.new(length, C.StoneHeight, wt + 0.6), at(Vector3.new(0, floorY + C.StoneHeight / 2, 0)), C.StoneColor, C.StoneMaterial, parent)
	-- 白壁と柱・横木
	local plasterY = floorY + C.StoneHeight + C.PlasterHeight / 2
	newArenaDecor(`{name}_Plaster`, Vector3.new(length, C.PlasterHeight, wt), at(Vector3.new(0, plasterY, 0)), C.PlasterColor, Enum.Material.Plaster, parent)
	local posts = math.floor(length / C.BeamSpacing)
	for i = 0, posts do
		local x = -length / 2 + i * (length / math.max(1, posts))
		newArenaDecor(`{name}_Post`, Vector3.new(0.9, C.PlasterHeight, wt + 0.3), at(Vector3.new(x, plasterY, 0)), C.BeamColor, Enum.Material.Wood, parent)
	end
	newArenaDecor(`{name}_Beam`, Vector3.new(length, 0.7, wt + 0.3), at(Vector3.new(0, floorY + C.StoneHeight + 0.35, 0)), C.BeamColor, Enum.Material.Wood, parent)
	-- 瓦屋根：壁の両側へ下がる2枚のくさび（高い面が壁の中心）と棟
	local roofY = floorY + C.StoneHeight + C.PlasterHeight
	local half = wt / 2 + C.TileOverhang
	for _, s in { -1, 1 } do
		local pos = at(Vector3.new(0, roofY + C.TileHeight / 2, s * half / 2)).Position
		local outward = (at(Vector3.new(0, 0, s)).Position - at(Vector3.zero).Position).Unit
		local tile = newArenaDecor(`{name}_Tile`, Vector3.new(length, C.TileHeight, half), CFrame.lookAt(pos, pos + outward), C.TileColor, Enum.Material.Slate, parent)
		tile.Shape = Enum.PartType.Wedge
		tile.Size = Vector3.new(length, C.TileHeight, half)
	end
	newArenaDecor(`{name}_Ridge`, Vector3.new(length, 0.8, 1.4), at(Vector3.new(0, roofY + C.TileHeight + 0.2, 0)), C.TileColor, Enum.Material.Slate, parent)
end

-- Phase 9：城内の広場の地面：発射ラインから城門へ続く石の参道と、その両脇の白砂利
local function buildCastleGrounds(arena: Instance)
	local C = Config.CastleArena
	local t = ARENA_STYLE.MarkingThickness
	local floorY = Config.FloorTopY
	local zFrom = Config.LaunchLineZ + Config.ArenaRearMargin
	local zTo = Config.BackWallZ
	local length = zFrom - zTo
	local zMid = (zFrom + zTo) / 2
	newArenaDecor("Path", Vector3.new(C.PathWidth, t, length), CFrame.new(0, floorY + t / 2, zMid), C.PathColor, C.PathMaterial, arena)
	for _, side in { -1, 1 } do
		local x = side * (C.PathWidth / 2 + C.GravelWidth / 2)
		newArenaDecor("Gravel", Vector3.new(C.GravelWidth, t * 0.5, length), CFrame.new(x, floorY + t / 4, zMid), C.GravelColor, C.GravelMaterial, arena)
	end
end

-- 第3弾 Phase A：美術館の床：中央の赤い絨毯（発射ラインから塔の入口へ。金の縁取り）と、その両脇の鏡面タイルの帯
local function buildMuseumGrounds(arena: Instance)
	local M = Config.MuseumArena
	local t = ARENA_STYLE.MarkingThickness
	local floorY = Config.FloorTopY
	local zFrom = Config.LaunchLineZ + Config.ArenaRearMargin
	local zTo = Config.BackWallZ
	local length = zFrom - zTo
	local zMid = (zFrom + zTo) / 2
	for _, side in { -1, 1 } do
		local x = side * (M.CarpetWidth / 2 + M.MirrorWidth / 2)
		local mirror = newArenaDecor("MirrorTiles", Vector3.new(M.MirrorWidth, t, length), CFrame.new(x, floorY + t / 2, zMid), M.MirrorColor, Enum.Material.SmoothPlastic, arena)
		mirror.Reflectance = M.MirrorReflectance
		-- タイルの目地（細い白線）
		local joints = math.floor(length / 20)
		for i = 1, joints - 1 do
			newArenaDecor("MirrorJoint", Vector3.new(M.MirrorWidth, t * 1.2, 0.3), CFrame.new(x, floorY + t * 0.6, zFrom - i * 20), Color3.fromRGB(235, 240, 245), Enum.Material.SmoothPlastic, arena)
		end
	end
	local carpetLength = zFrom - M.CarpetEndZ
	local carpetMid = (zFrom + M.CarpetEndZ) / 2
	newArenaDecor("Carpet", Vector3.new(M.CarpetWidth, t * 1.5, carpetLength), CFrame.new(0, floorY + t * 0.75, carpetMid), M.CarpetColor, M.CarpetMaterial, arena)
	for _, side in { -1, 1 } do
		newArenaDecor("CarpetTrim", Vector3.new(M.TrimWidth, t * 1.7, carpetLength), CFrame.new(side * (M.CarpetWidth / 2 - M.TrimWidth / 2 - 0.4), floorY + t * 0.85, carpetMid), M.TrimColor, Enum.Material.Neon, arena)
	end
end

-- 美術館の反射壁の見た目：ガラスの壁に、アルミのフレーム（上下の桟と縦の支柱）と発光ライン。
-- center は壁の中心線（X, Z）、axis は壁が伸びる向き
local function decorateMuseumWall(name: string, center: Vector3, axis: Vector3, length: number, parent: Instance)
	local M = Config.MuseumArena
	local wt = Config.WallThickness
	local floorY = Config.FloorTopY
	local normal = Vector3.new(-axis.Z, 0, axis.X)
	local basis = CFrame.fromMatrix(Vector3.zero, axis, Vector3.yAxis, normal)
	local function at(offset: Vector3): CFrame
		return CFrame.new(center) * basis * CFrame.new(offset)
	end
	local fw = M.FrameWidth
	local depth = wt + M.FrameDepth * 2 -- ガラス（壁の厚み）より前後に飛び出させて段差をつける
	newArenaDecor(`{name}_FrameBottom`, Vector3.new(length, fw * 2, depth), at(Vector3.new(0, floorY + fw, 0)), M.FrameColor, Enum.Material.Metal, parent)
	newArenaDecor(`{name}_FrameTop`, Vector3.new(length, fw, depth), at(Vector3.new(0, floorY + Config.WallHeight - fw / 2, 0)), M.FrameColor, Enum.Material.Metal, parent)
	local posts = math.floor(length / M.FrameSpacing)
	for i = 0, posts do
		local x = -length / 2 + i * (length / math.max(1, posts))
		newArenaDecor(`{name}_Post`, Vector3.new(fw, Config.WallHeight, depth), at(Vector3.new(x, floorY + Config.WallHeight / 2, 0)), M.FrameColor, Enum.Material.Metal, parent)
	end
	newArenaDecor(`{name}_Line`, Vector3.new(length, 0.6, depth + 0.1), at(Vector3.new(0, floorY + Config.WallHeight - fw - 0.5, 0)), M.LineColor, Enum.Material.Neon, parent)
end

-- 第3弾 Phase B：神殿の床：発射ラインから巨像の前へ続く参道（縁にラピスラズリ色の線）と、その両脇の砂
local function buildTempleGrounds(arena: Instance, style: any?)
	local T = style or Config.TempleArena
	local t = ARENA_STYLE.MarkingThickness
	local floorY = Config.FloorTopY
	local zFrom = Config.LaunchLineZ + Config.ArenaRearMargin
	local zTo = Config.BackWallZ
	local length = zFrom - zTo
	local zMid = (zFrom + zTo) / 2
	for _, side in { -1, 1 } do
		local x = side * (T.PathWidth / 2 + T.SandWidth / 2)
		newArenaDecor("Sand", Vector3.new(T.SandWidth, t * 0.6, length), CFrame.new(x, floorY + t * 0.3, zMid), T.SandColor, T.SandMaterial, arena)
	end
	local pathLength = zFrom - T.PathEndZ
	local pathMid = (zFrom + T.PathEndZ) / 2
	newArenaDecor("Path", Vector3.new(T.PathWidth, t * 1.4, pathLength), CFrame.new(0, floorY + t * 0.7, pathMid), T.PathColor, T.PathMaterial, arena)
	for _, side in { -1, 1 } do
		newArenaDecor("PathTrim", Vector3.new(0.9, t * 1.6, pathLength), CFrame.new(side * (T.PathWidth / 2 - 0.8), floorY + t * 0.8, pathMid), T.PathTrimColor, Enum.Material.Neon, arena)
	end
end

-- 神殿の反射壁の見た目：砂岩の壁の内側に、古代文字のレリーフ（暗い帯と金の記号）と松明。上に笠石。
-- center は壁の中心線（X, Z）、axis は壁が伸びる向き、inward は壁の内側（アリーナの側）が「axis に垂直な向き」のどちらか（±1）
local function decorateTempleWall(name: string, center: Vector3, axis: Vector3, length: number, inward: number, parent: Instance)
	local T = Config.TempleArena
	local wt = Config.WallThickness
	local floorY = Config.FloorTopY
	local normal = Vector3.new(-axis.Z, 0, axis.X)
	local basis = CFrame.fromMatrix(Vector3.zero, axis, Vector3.yAxis, normal)
	local function at(offset: Vector3): CFrame
		return CFrame.new(center) * basis * CFrame.new(offset)
	end
	local face = inward * (wt / 2 + 0.2) -- 壁の内側の面（わずかに前）
	-- 笠石
	newArenaDecor(`{name}_Cap`, Vector3.new(length, T.CapHeight, wt + T.CapOverhang * 2), at(Vector3.new(0, floorY + Config.WallHeight + T.CapHeight / 2, 0)), T.CapColor, Enum.Material.Sandstone, parent)
	-- レリーフの帯と記号
	local glyphs = math.floor(length / T.GlyphSpacing)
	for layer = 1, T.GlyphLayers do
		local y = floorY + 9 + (layer - 1) * 12
		newArenaDecor(`{name}_Relief{layer}`, Vector3.new(length, T.ReliefBandHeight, 0.4), at(Vector3.new(0, y, face)), T.ReliefColor, Enum.Material.Slate, parent)
		for i = 0, glyphs - 1 do
			local x = -length / 2 + (i + 0.5) * (length / glyphs)
			local kind = (i + layer) % 3
			local glyphSize = if kind == 0 then Vector3.new(1.2, 3.4, 0.3) elseif kind == 1 then Vector3.new(2.6, 1.2, 0.3) else Vector3.new(1.8, 1.8, 0.3)
			newArenaDecor(`{name}_Glyph`, glyphSize, at(Vector3.new(x, y, face + inward * 0.25)), T.GlyphColor, Enum.Material.Neon, parent)
		end
	end
	-- 松明：壁から内側へ張り出す腕に、炎（光る球と明かり）
	local torches = math.max(1, math.floor(length / T.TorchSpacing))
	for i = 0, torches - 1 do
		local x = -length / 2 + (i + 0.5) * (length / torches)
		local y = floorY + 25
		newArenaDecor(`{name}_TorchArm`, Vector3.new(0.9, 0.9, 2.6), at(Vector3.new(x, y, inward * (wt / 2 + 1.3))), Color3.fromRGB(70, 52, 40), Enum.Material.Wood, parent)
		newArenaDecor(`{name}_TorchBowl`, Vector3.new(2.4, 1.2, 2.4), at(Vector3.new(x, y + 0.6, inward * (wt / 2 + 2.6))), Color3.fromRGB(60, 48, 40), Enum.Material.Metal, parent)
		local flame = newArenaDecor(`{name}_Flame`, Vector3.new(1.9, 2.8, 1.9), at(Vector3.new(x, y + 2.2, inward * (wt / 2 + 2.6))), T.TorchColor, Enum.Material.Neon, parent)
		flame.Shape = Enum.PartType.Ball
		local light = Instance.new("PointLight")
		light.Color = T.TorchColor
		light.Range = T.TorchLightRange
		light.Brightness = T.TorchLightBrightness
		light.Parent = flame
	end
end

-- 第3弾 Phase C：基地の反射壁の見た目：金属パネルの壁の内側に、暗いパネルの帯・青い光る帯・オレンジの警告灯。上に縁の笠。
-- center・axis・inward は decorateTempleWall と同じ
local function decoratePlanetWall(name: string, center: Vector3, axis: Vector3, length: number, inward: number, parent: Instance)
	local T = Config.PlanetArena
	local wt = Config.WallThickness
	local floorY = Config.FloorTopY
	local normal = Vector3.new(-axis.Z, 0, axis.X)
	local basis = CFrame.fromMatrix(Vector3.zero, axis, Vector3.yAxis, normal)
	local function at(offset: Vector3): CFrame
		return CFrame.new(center) * basis * CFrame.new(offset)
	end
	local face = inward * (wt / 2 + 0.2)
	newArenaDecor(`{name}_Cap`, Vector3.new(length, T.CapHeight, wt + T.CapOverhang * 2), at(Vector3.new(0, floorY + Config.WallHeight + T.CapHeight / 2, 0)), T.CapColor, Enum.Material.Metal, parent)
	for layer = 1, 2 do
		local y = floorY + 9 + (layer - 1) * 12
		newArenaDecor(`{name}_Panel{layer}`, Vector3.new(length, T.PanelBandHeight, 0.4), at(Vector3.new(0, y, face)), T.PanelColor, Enum.Material.DiamondPlate, parent)
		newArenaDecor(`{name}_Strip{layer}`, Vector3.new(length, 0.7, 0.3), at(Vector3.new(0, y + T.PanelBandHeight / 2 + 0.6, face + inward * 0.2)), T.StripColor, Enum.Material.Neon, parent)
	end
	local lamps = math.max(1, math.floor(length / T.LampSpacing))
	for i = 0, lamps - 1 do
		local x = -length / 2 + (i + 0.5) * (length / lamps)
		local y = floorY + 25
		newArenaDecor(`{name}_LampArm`, Vector3.new(0.9, 0.9, 2.6), at(Vector3.new(x, y, inward * (wt / 2 + 1.3))), T.CapColor, Enum.Material.Metal, parent)
		local lamp = newArenaDecor(`{name}_Lamp`, Vector3.new(2.2, 2.2, 2.2), at(Vector3.new(x, y + 0.6, inward * (wt / 2 + 2.6))), T.LampColor, Enum.Material.Neon, parent)
		lamp.Shape = Enum.PartType.Ball
		local light = Instance.new("PointLight")
		light.Color = T.LampColor
		light.Range = T.LampLightRange
		light.Brightness = T.LampLightBrightness
		light.Parent = lamp
	end
end

local function buildArena(theme: Theme): Model
	local arena = newPersistentContainer("Arena")
	local s = ARENA_STYLE
	local castle = theme == "Castle"
	local museum = theme == "Museum"
	local temple = theme == "Temple"
	local planet = theme == "Planet"
	local C = Config.CastleArena
	local M = Config.MuseumArena
	local T = Config.TempleArena
	local P = Config.PlanetArena

	local halfW = Config.ArenaHalfWidth
	local wt = Config.WallThickness
	local floorY = Config.FloorTopY
	local zFront = Config.LaunchLineZ + Config.ArenaRearMargin
	local zBack = Config.BackWallZ - wt
	local length = zFront - zBack
	local zMid = (zFront + zBack) / 2

	local floor = newPart(
		"Floor",
		Vector3.new(2 * (halfW + wt), Config.FloorThickness, length),
		CFrame.new(0, floorY - Config.FloorThickness / 2, zMid),
		arena
	)
	floor.Anchored = true
	floor.Color = if castle then C.FloorColor elseif museum then M.FloorColor elseif temple then T.FloorColor elseif planet then P.FloorColor else s.FloorColor
	floor.Material = if castle then C.FloorMaterial elseif museum then M.FloorMaterial elseif temple then T.FloorMaterial elseif planet then P.FloorMaterial else s.FloorMaterial

	if castle then
		buildCastleGrounds(arena)
	elseif museum then
		buildMuseumGrounds(arena)
	elseif temple then
		buildTempleGrounds(arena)
	elseif planet then
		buildTempleGrounds(arena, P)
	else
		buildRoads(arena)
	end

	-- 左右の反射壁：発射エリアから奥壁まで連続（町：重厚なコンクリート防壁／城：石垣と白壁と瓦屋根の塀）
	local sideLength = zFront - Config.BackWallZ
	local sideMid = (zFront + Config.BackWallZ) / 2
	for _, side in { -1, 1 } do
		local wallName = if side < 0 then "WallLeft" else "WallRight"
		local wall = newPart(
			wallName,
			Vector3.new(wt, Config.WallHeight, sideLength),
			CFrame.new(side * (halfW + wt / 2), floorY + Config.WallHeight / 2, sideMid),
			arena
		)
		wall.Anchored = true
		wall.CastShadow = false
		wall.CollisionGroup = Config.CollisionGroups.ReflectWall
		CollectionService:AddTag(wall, Config.Tags.ReflectWall)
		if castle then
			-- 城：反射の判定の壁は見えなくし、塀（見た目だけ）を重ねる
			wall.Transparency = 1
			decorateCastleWall(wallName, Vector3.new(side * (halfW + wt / 2), 0, sideMid), Vector3.zAxis, sideLength, arena)
			continue
		end
		if museum then
			-- 美術館：全面ガラス（反射の判定はこのパーツ）にアルミのフレームを重ねる
			wall.Color = M.GlassColor
			wall.Material = Enum.Material.Glass
			wall.Transparency = M.GlassTransparency
			wall.Reflectance = M.GlassReflectance
			decorateMuseumWall(wallName, Vector3.new(side * (halfW + wt / 2), 0, sideMid), Vector3.zAxis, sideLength, arena)
			continue
		end
		if planet then
			wall.Color = P.WallColor
			wall.Material = P.WallMaterial
			decoratePlanetWall(wallName, Vector3.new(side * (halfW + wt / 2), 0, sideMid), Vector3.zAxis, sideLength, side, arena)
			continue
		end
		if temple then
			-- 神殿：砂岩の壁（反射の判定はこのパーツ）に、レリーフと松明を重ねる
			wall.Color = T.WallColor
			wall.Material = T.WallMaterial
			decorateTempleWall(wallName, Vector3.new(side * (halfW + wt / 2), 0, sideMid), Vector3.zAxis, sideLength, side, arena)
			continue
		end
		-- 壁のパーツ（反射の判定）は透けるガラスにし、下にコンクリートの腰壁（見た目だけ）を重ねる
		wall.Color = s.WallGlassColor
		wall.Material = Enum.Material.Glass
		wall.Transparency = s.WallGlassTransparency
		newArenaDecor(
			`{wallName}_Base`,
			Vector3.new(wt + 0.1, s.WallBaseHeight, sideLength),
			CFrame.new(side * (halfW + wt / 2), floorY + s.WallBaseHeight / 2, sideMid),
			s.WallColor,
			s.WallMaterial,
			arena
		)

		-- 内面（街の側）に沿った座標系：+Z が街の内側（-side 方向）、X が壁に沿う向き
		local faceCf = CFrame.lookAt(Vector3.new(side * halfW, 0, sideMid), Vector3.new(side * halfW - side, 0, sideMid)) * CFrame.Angles(0, math.pi, 0)
		decorateWall(wallName, faceCf, sideLength, s.NeonLineColor, arena)
		newArenaDecor(
			`{wallName}_Cap`,
			Vector3.new(wt + s.WallCapOverhang, s.WallCapHeight, sideLength),
			CFrame.new(side * (halfW + wt / 2), floorY + Config.WallHeight + s.WallCapHeight / 2, sideMid),
			s.WallCapColor,
			Enum.Material.Concrete,
			arena
		)
	end

	-- 奥壁：弾は物理的には衝突させず（ReflectWall グループ）、スクリプトで検出して弾を終了する
	local backWall = newPart(
		"BackWall",
		Vector3.new(2 * (halfW + wt), Config.WallHeight, wt),
		CFrame.new(0, floorY + Config.WallHeight / 2, Config.BackWallZ - wt / 2),
		arena
	)
	backWall.Anchored = true
	backWall.CastShadow = false
	backWall.CollisionGroup = Config.CollisionGroups.ReflectWall
	CollectionService:AddTag(backWall, Config.Tags.BackWall)
	if castle then
		backWall.Transparency = 1
		decorateCastleWall("BackWall", Vector3.new(0, 0, Config.BackWallZ - wt / 2), Vector3.xAxis, 2 * (halfW + wt), arena)
	elseif planet then
		backWall.Color = P.WallColor
		backWall.Material = P.WallMaterial
		decoratePlanetWall("BackWall", Vector3.new(0, 0, Config.BackWallZ - wt / 2), Vector3.xAxis, 2 * (halfW + wt), 1, arena)
	elseif temple then
		backWall.Color = T.WallColor
		backWall.Material = T.WallMaterial
		decorateTempleWall("BackWall", Vector3.new(0, 0, Config.BackWallZ - wt / 2), Vector3.xAxis, 2 * (halfW + wt), 1, arena)
	elseif museum then
		backWall.Color = M.GlassColor
		backWall.Material = Enum.Material.Glass
		backWall.Transparency = M.GlassTransparency
		backWall.Reflectance = M.GlassReflectance
		decorateMuseumWall("BackWall", Vector3.new(0, 0, Config.BackWallZ - wt / 2), Vector3.xAxis, 2 * (halfW + wt), arena)
	else
		backWall.Color = s.WallGlassColor
		backWall.Material = Enum.Material.Glass
		backWall.Transparency = s.WallGlassTransparency
		newArenaDecor(
			"BackWall_Base",
			Vector3.new(2 * (halfW + wt), s.WallBaseHeight, wt + 0.1),
			CFrame.new(0, floorY + s.WallBaseHeight / 2, Config.BackWallZ - wt / 2),
			s.BackWallColor,
			s.WallMaterial,
			arena
		)
		decorateWall("BackWall", CFrame.new(0, 0, Config.BackWallZ), 2 * halfW, s.BackWallNeonColor, arena)
		newArenaDecor(
			"BackWall_Cap",
			Vector3.new(2 * (halfW + wt), s.WallCapHeight, wt + s.WallCapOverhang),
			CFrame.new(0, floorY + Config.WallHeight + s.WallCapHeight / 2, Config.BackWallZ - wt / 2),
			s.WallCapColor,
			Enum.Material.Concrete,
			arena
		)
	end

	buildField(arena, theme)

	-- 発射ラインのマーカー（判定には関与しない）
	local marker = newPart(
		"LaunchLine",
		Vector3.new(2 * Config.LaunchHalfWidth, s.LaunchLineHeight, s.LaunchLineWidth),
		CFrame.new(0, floorY + s.LaunchLineHeight / 2, Config.LaunchLineZ),
		arena
	)
	marker.Anchored = true
	marker.CanCollide = false
	marker.CanQuery = false
	marker.CanTouch = false
	marker.Material = Enum.Material.Neon
	marker.Color = if castle then C.LaunchLineColor elseif museum then M.LaunchLineColor elseif temple then T.LaunchLineColor elseif planet then P.LaunchLineColor else s.LaunchLineColor

	return arena
end

-- ライティング（立体感とネオンの輝き）。既存の同じ種類の効果は置き換える（重ねがけで明るくなりすぎないように）
local function applyLighting()
	local L = Config.Lighting
	Lighting.ClockTime = L.ClockTime
	Lighting.GeographicLatitude = L.GeographicLatitude
	Lighting.Brightness = L.Brightness
	Lighting.ExposureCompensation = L.ExposureCompensation
	Lighting.Ambient = L.Ambient
	Lighting.OutdoorAmbient = L.OutdoorAmbient
	Lighting.EnvironmentDiffuseScale = L.EnvironmentDiffuseScale
	Lighting.EnvironmentSpecularScale = L.EnvironmentSpecularScale
	Lighting.ShadowSoftness = L.ShadowSoftness
	Lighting.GlobalShadows = true

	for _, child in Lighting:GetChildren() do
		if child:IsA("BloomEffect") or child:IsA("ColorCorrectionEffect") or child:IsA("Atmosphere") then
			child:Destroy()
		end
	end

	local bloom = Instance.new("BloomEffect")
	bloom.Name = "DSA_Bloom"
	bloom.Intensity = L.Bloom.Intensity
	bloom.Size = L.Bloom.Size
	bloom.Threshold = L.Bloom.Threshold
	bloom.Parent = Lighting

	local cc = Instance.new("ColorCorrectionEffect")
	cc.Name = "DSA_ColorCorrection"
	cc.Saturation = L.ColorCorrection.Saturation
	cc.Contrast = L.ColorCorrection.Contrast
	cc.Brightness = L.ColorCorrection.Brightness
	cc.TintColor = L.ColorCorrection.TintColor
	cc.Parent = Lighting

	local atmosphere = Instance.new("Atmosphere")
	atmosphere.Name = "DSA_Atmosphere"
	atmosphere.Density = L.Atmosphere.Density
	atmosphere.Offset = L.Atmosphere.Offset
	atmosphere.Color = L.Atmosphere.Color
	atmosphere.Decay = L.Atmosphere.Decay
	atmosphere.Glare = L.Atmosphere.Glare
	atmosphere.Haze = L.Atmosphere.Haze
	atmosphere.Parent = Lighting
end

local function buildBuilding(spec: BuildingSpec, town: Model, groundAt: (x: number, z: number) -> number)
	local model = Instance.new("Model")
	model.Name = spec.id

	-- 第3弾：原点は街の倍率 WORLD、建物の中の寸法は建物ごとの倍率 k で大きくする
	local k = spec.scale or WORLD
	local function scaled(cf: CFrame): CFrame
		return CFrame.new(cf.Position * k) * cf.Rotation
	end
	local ox, oz = spec.origin.X * WORLD, spec.origin.Y * WORLD
	local originCf = CFrame.new(ox, groundAt(ox, oz), oz) * CFrame.Angles(0, math.rad(spec.yaw), 0)

	-- 土台：アンカーし、地面の中に埋めて見えなくする（溶接の固定点としてだけ使う）
	local baseSize = spec.baseSize * k
	local base = newPart("Base", baseSize, originCf * CFrame.new(0, -baseSize.Y / 2, 0), model)
	base.Anchored = true
	base.CanCollide = false
	base.CanQuery = false
	base.CanTouch = false
	base.Transparency = 1
	base:SetAttribute("BuildingId", spec.id)

	local byName: { [string]: BasePart } = { Base = base }

	for _, p in spec.parts do
		assert(byName[p.name] == nil, `StageBuilder: duplicate part '{p.name}' in '{spec.id}'`)
		local style = KIND_STYLE[p.kind]
		local cf = originCf * CFrame.new(p.offset * k) * CFrame.Angles(0, math.rad(p.rotY or 0), 0) * CFrame.Angles(math.rad(if p.tilt then p.tilt.X else 0), 0, math.rad(if p.tilt then p.tilt.Z else 0)) * shapeRotation(p.shape)
		local size = p.size * k
		local part = newPart(p.name, size, cf, model)
		part.Shape = partTypeOf(p.shape)
		part.Size = size -- Shape 変更でサイズが補正される場合に備えて再設定
		part.Anchored = false
		part.Color = p.color or style.color
		part.Material = p.material or style.material
		part.Transparency = p.transparency or 0
		part.Reflectance = p.reflectance or 0
		part:SetAttribute("BuildingId", spec.id)
		if p.minSupports then
			part:SetAttribute("MinSupports", p.minSupports)
		end
		if p.baseValue then
			part:SetAttribute("BaseValue", p.baseValue)
		end
		if p.attributes then
			for key, value in p.attributes do
				part:SetAttribute(key, value)
			end
		end
		CollectionService:AddTag(part, style.tag)
		byName[p.name] = part
	end

	for _, p in spec.parts do
		local part = byName[p.name]
		for _, targetName in p.weldTo do
			local target = byName[targetName]
			assert(target, `StageBuilder: weld target '{targetName}' not found in '{spec.id}'`)
			addStageWeld(part, target)
		end
	end

	-- 重り：タグを付けず（破壊対象外）、本体の子にして、StageWeld ではない溶接で固定する
	local ballastStyle = Config.TownStyle.Ballast
	for _, b in spec.ballast do
		local host = byName[b.attachTo]
		assert(host, `StageBuilder: ballast host '{b.attachTo}' not found in '{spec.id}'`)
		local part = newPart(b.name, b.size * k, originCf * CFrame.new(b.offset * k), host)
		part.Anchored = false
		part.Color = b.color
		part.Material = ballastStyle.Material
		part.CustomPhysicalProperties = PhysicalProperties.new(ballastStyle.Density, 0.5, 0.2)
		part:SetAttribute("BuildingId", spec.id)
		local weld = Instance.new("WeldConstraint")
		weld.Name = "BallastWeld"
		weld.Part0 = host
		weld.Part1 = part
		weld.Parent = part
		byName[b.name] = part
	end

	-- 飾り：当たり判定・クエリ・接触なし、Massless。取り付け先の子にして、StageWeld ではない溶接で固定する
	-- （取り付け先が壊れても外れず一緒に飛び、取り付け先が消えるときに一緒に消える）
	for _, d in spec.decor do
		local host = byName[d.attachTo]
		assert(host, `StageBuilder: decor host '{d.attachTo}' not found in '{spec.id}'`)
		local size = d.size * k
		local part: BasePart? = nil
		if d.mesh then
			local mesh = loadMeshPart(d.mesh.meshId)
			if mesh then
				mesh.Name = d.name
				mesh.Size = size
				mesh.CFrame = originCf * scaled(d.cf) * (if d.mesh.noFlip then CFrame.identity else MESH_FACING)
				if d.mesh.textureId then
					mesh.TextureID = d.mesh.textureId
				end
				mesh.Parent = host
				part = mesh
			end
		end
		if not part then
			local box = newPart(d.name, size, originCf * scaled(d.cf) * shapeRotation(d.shape), host)
			box.Shape = partTypeOf(d.shape)
			box.Size = size
			part = box
		end
		local part = part :: BasePart
		part.Anchored = false
		part.CanCollide = d.solid == true
		part.CanQuery = false
		part.CanTouch = false
		part.Massless = true
		if d.solid then
			part.CollisionGroup = Config.CollisionGroups.ReflectWall -- 弾とは衝突しない（破片だけが乗る）
		end
		local material = d.material or Enum.Material.SmoothPlastic
		part.Material = material
		part.Color = d.color
		part.Transparency = d.transparency or 0
		part.CastShadow = material ~= Enum.Material.Neon
		local weld = Instance.new("WeldConstraint")
		weld.Name = "DecorWeld"
		weld.Part0 = host
		weld.Part1 = part
		weld.Parent = part
	end

	for _, l in spec.lights do
		local host = byName[l.attachTo]
		assert(host, `StageBuilder: light host '{l.attachTo}' not found in '{spec.id}'`)
		local light = Instance.new("PointLight")
		light.Color = l.color
		light.Range = math.min(l.range * k, 60) -- PointLight の範囲の上限は 60
		light.Brightness = l.brightness
		light.Shadows = false
		light.Parent = host
	end

	-- 黄金のオーラ：建物の陰でも見えるよう、手前に重ねて描く
	for _, auraName in spec.aura or {} do
		local host = byName[auraName]
		assert(host, `StageBuilder: aura host '{auraName}' not found in '{spec.id}'`)
		local highlight = Instance.new("Highlight")
		highlight.Name = "GoldenAura"
		highlight.FillColor = ICON_COLORS.Gold
		highlight.FillTransparency = 0.55
		highlight.OutlineColor = rgb(255, 245, 170)
		highlight.OutlineTransparency = 0
		highlight.DepthMode = Enum.HighlightDepthMode.AlwaysOnTop
		highlight.Parent = host
	end

	model.Parent = town
end

-- 街（破壊対象の建物の集まり）を作る。layout は建物の一覧、groundAt は建物原点の地面の高さ
local function buildTown(stageId: string, layout: { BuildingSpec }, groundAt: (x: number, z: number) -> number): Model
	local town = newPersistentContainer("Town")
	local partCount, decorCount = 0, 0
	for _, spec in layout do
		buildBuilding(spec, town, groundAt)
		partCount += #spec.parts
		decorCount += #spec.decor
	end
	print(`[StageBuilder] {stageId} town built: destructible parts={partCount} decor parts={decorCount}`)
	return town
end

-- 街のパーツをサーバー所有に固定する。
-- アンカーされた土台に溶接されているパーツは API の対象外（CanSetNetworkOwnership が false）だが、
-- その場合は物理的にアンカー扱いなので、もともとサーバーで確定している。
local function applyNetworkOwnership(town: Instance)
	for _, inst in town:GetDescendants() do
		if inst:IsA("BasePart") and not inst.Anchored then
			local ok = inst:CanSetNetworkOwnership()
			if ok then
				inst:SetNetworkOwner(nil)
			end
		end
	end
end

-- ============================================================
-- 第3弾：壁の外側の遠景（海・緑地と岸壁・遠くのビル群・山並み・空と雲）
-- すべて見た目だけ（Anchored・CanCollide/CanQuery/CanTouch=false）。リセットしない（起動時に一度だけ作る）
-- ============================================================

local function buildSky()
	local S = Config.Lighting.Sky
	for _, child in Lighting:GetChildren() do
		if child:IsA("Sky") then
			child:Destroy()
		end
	end
	local sky = Instance.new("Sky") -- 既定の画像のまま（青空と雲）
	sky.Name = "DSA_Sky"
	sky.SunAngularSize = S.SunAngularSize
	sky.MoonAngularSize = S.MoonAngularSize
	sky.Parent = Lighting

	local terrain = Workspace.Terrain
	local oldClouds = terrain:FindFirstChildOfClass("Clouds")
	if oldClouds then
		oldClouds:Destroy()
	end
	local clouds = Instance.new("Clouds")
	clouds.Cover = S.CloudCover
	clouds.Density = S.CloudDensity
	clouds.Color = S.CloudColor
	clouds.Parent = terrain
end

local function finishScenery(scenery: Model, theme: Theme): Model
	local count = 0
	for _, d in scenery:GetDescendants() do
		if d:IsA("BasePart") then
			count += 1
		end
	end
	print(`[StageBuilder] {theme} scenery parts: {count}`)
	return scenery
end

type SceneryDecor = (name: string, size: Vector3, cframe: CFrame, color: Color3, material: Enum.Material, shadow: boolean) -> Part

-- Phase 9：城の遠景（対岸の森・雪化粧した富士山風の山・両脇の低い山並み）
local function buildCastleFarScenery(decor: SceneryDecor, centerZ: number, waterY: number, rng: Random)
	local CS = Config.CastleScenery
	local floorY = Config.FloorTopY
	local landHeight = Config.Scenery.LandThickness

	-- 対岸の森：低い陸地の上に、大小の緑の球（遠いほど青みがかった薄い色）
	local farthest = 0
	for _, forest in CS.Forests do
		farthest = math.max(farthest, forest.center.Magnitude + forest.size.Magnitude / 2)
	end
	for fi, forest in CS.Forests do
		local cx, cz = forest.center.X, centerZ + forest.center.Y
		decor(`ForestLand{fi}`, Vector3.new(forest.size.X + 40, landHeight, forest.size.Y + 40), CFrame.new(cx, floorY - 1 - landHeight / 2, cz), CS.GrassColor, Enum.Material.Grass, false)
		for ti = 1, forest.count do
			local x = cx + rng:NextNumber(-forest.size.X / 2, forest.size.X / 2)
			local z = cz + rng:NextNumber(-forest.size.Y / 2, forest.size.Y / 2)
			local size = rng:NextNumber(CS.ForestSize.Min, CS.ForestSize.Max)
			local t = math.clamp(Vector2.new(x, z - centerZ).Magnitude / math.max(1, farthest), 0, 1)
			local tree = decor(`Forest{fi}_{ti}`, Vector3.one * size, CFrame.new(x, floorY - 1 + size * 0.3, z), CS.ForestColor:Lerp(CS.ForestFarColor, t), Enum.Material.Grass, false)
			tree.Shape = Enum.PartType.Ball
		end
	end

	-- 富士山風の山：円柱を段々に重ねた円すい（上の段は雪）
	local F = CS.Fuji
	local layerHeight = F.height / F.layers
	for i = 0, F.layers - 1 do
		local diameter = F.baseDiameter * (1 - i / F.layers) + 40
		local snow = i >= F.layers - F.snowLayers
		local layer = decor(
			`Fuji{i + 1}`,
			Vector3.new(layerHeight + 1, diameter, diameter),
			CFrame.new(F.center.X, waterY + layerHeight * (i + 0.5), centerZ + F.center.Y) * CFrame.Angles(0, 0, math.rad(90)),
			if snow then CS.SnowColor else CS.FujiColor,
			if snow then Enum.Material.Snow else Enum.Material.Rock,
			false
		)
		layer.Shape = Enum.PartType.Cylinder
		layer.Size = Vector3.new(layerHeight + 1, diameter, diameter)
	end

	-- 両脇の低い山並み（半分沈めた球）
	for hi, h in CS.Hills do
		local hill = decor(`Hill{hi}`, Vector3.one * h.size, CFrame.new(h.center.X, waterY - h.size * Config.Scenery.MountainSink, centerZ + h.center.Y), CS.HillColor, Enum.Material.Grass, false)
		hill.Shape = Enum.PartType.Ball
	end
end

-- 第3弾 Phase B：神殿の遠景（砂漠の砂丘・段々のピラミッド・オアシスのヤシ）。見た目だけ
local function buildTempleFarScenery(decor: SceneryDecor, centerZ: number, waterY: number, rng: Random)
	local TS = Config.TempleScenery

	-- 砂丘（半分沈めた球。遠いほど霞んだ色）
	local farthest = 0
	for _, d in TS.Dunes do
		farthest = math.max(farthest, d.center.Magnitude)
	end
	local firstDecorParent: Instance? = nil
	for di, d in TS.Dunes do
		local t = math.clamp(d.center.Magnitude / math.max(1, farthest), 0, 1)
		local dune = decor(`Dune{di}`, Vector3.one * d.size, CFrame.new(d.center.X, waterY - d.size * Config.Scenery.MountainSink, centerZ + d.center.Y), TS.DuneColor:Lerp(TS.DuneFarColor, t * 0.7), TS.SandMaterial, false)
		dune.Shape = Enum.PartType.Ball
		firstDecorParent = dune.Parent
	end

	-- ピラミッド：AI 生成のメッシュ（読み込みに失敗したら段々の四角い板で代用）
	for pi, p in TS.Pyramids do
		local t = math.clamp(p.center.Magnitude / math.max(1, farthest), 0, 1)
		local mesh = loadMeshPart(TS.PyramidMeshId)
		if mesh then
			mesh.Name = `Pyramid{pi}`
			mesh.Size = Vector3.new(p.base, p.height, p.base)
			mesh.CFrame = CFrame.new(p.center.X, waterY + p.height / 2 - 2, centerZ + p.center.Y)
			mesh.TextureID = TS.PyramidTextureId
			mesh.Anchored = true
			mesh.CanCollide = false
			mesh.CanQuery = false
			mesh.CanTouch = false
			mesh.CastShadow = false
			mesh.Parent = firstDecorParent
			continue
		end
		local layerHeight = p.height / p.layers
		for i = 0, p.layers - 1 do
			local w = p.base * (1 - i / p.layers) + 6
			decor(
				`Pyramid{pi}_{i + 1}`,
				Vector3.new(w, layerHeight + 0.6, w),
				CFrame.new(p.center.X, waterY + layerHeight * (i + 0.5), centerZ + p.center.Y),
				TS.PyramidColor:Lerp(TS.PyramidFarColor, t * 0.6),
				Enum.Material.Sandstone,
				false
			)
		end
	end

	-- オアシス：池（青緑の円盤）とまわりのヤシの木
	for oi, o in TS.Oases do
		local ox, oz = o.center.X, centerZ + o.center.Y
		local pond = decor(`Oasis{oi}`, Vector3.new(1.2, o.radius * 2, o.radius * 2), CFrame.new(ox, waterY + 0.7, oz) * CFrame.Angles(0, 0, math.rad(90)), TS.OasisColor, Enum.Material.SmoothPlastic, false)
		pond.Shape = Enum.PartType.Cylinder
		pond.Size = Vector3.new(1.2, o.radius * 2, o.radius * 2)
		pond.Reflectance = 0.25
		local palms = 9
		for k = 1, palms do
			local a = k / palms * 2 * math.pi + rng:NextNumber(-0.2, 0.2)
			local r = o.radius * rng:NextNumber(1.0, 1.25)
			local px, pz = ox + math.cos(a) * r, oz + math.sin(a) * r
			local h = rng:NextNumber(28, 44)
			decor(`OasisTrunk{oi}_{k}`, Vector3.new(3, h, 3), CFrame.new(px, waterY + h / 2, pz), TS.TrunkColor, Enum.Material.Wood, false)
			for leaf = 0, 4 do
				local la = leaf / 5 * 2 * math.pi
				local frond = decor(
					`OasisLeaf{oi}_{k}_{leaf}`,
					Vector3.new(20, 1, 5),
					CFrame.new(px, waterY + h, pz) * CFrame.Angles(0, la, 0) * CFrame.new(9, -1.5, 0) * CFrame.Angles(0, 0, math.rad(-18)),
					TS.PalmColor,
					Enum.Material.Grass,
					false
				)
				frond.CastShadow = false
			end
		end
	end
end

-- 第3弾 Phase A：美術館の遠景の白い吊り橋（海をまたぐ。見た目だけ）
local function buildMuseumBridge(decor: SceneryDecor, centerZ: number, waterY: number)
	local B = Config.MuseumArena.Bridge
	local z = centerZ + B.Z
	local deckY = waterY + B.DeckHeight
	decor("BridgeDeck", Vector3.new(B.DeckLength, 4, B.DeckWidth), CFrame.new(0, deckY, z), B.Color, Enum.Material.Concrete, false)
	decor("BridgeRoad", Vector3.new(B.DeckLength, 0.4, B.DeckWidth - 8), CFrame.new(0, deckY + 2.1, z), Color3.fromRGB(70, 74, 82), Enum.Material.Asphalt, false)
	local half = B.DeckLength / 2
	local n = math.floor(half / B.PierSpacing)
	for i = -n, n do
		if math.abs(i * B.PierSpacing) ~= B.TowerX then
			decor(`BridgePier{i}`, Vector3.new(6, B.DeckHeight + 6, 6), CFrame.new(i * B.PierSpacing, waterY + (B.DeckHeight - 4) / 2 - 1, z), B.Color, Enum.Material.Concrete, false)
		end
	end
	local topY = deckY + B.TowerHeight
	local function cable(name: string, a: Vector3, b: Vector3)
		local mid = (a + b) / 2
		local d = (b - a).Magnitude
		decor(name, Vector3.new(1.4, 1.4, d + 0.4), CFrame.lookAt(mid, b), B.CableColor, Enum.Material.Metal, false)
	end
	for _, sx in { -1, 1 } do
		local tx = sx * B.TowerX
		for _, dz in { -1, 1 } do
			decor(`BridgeTower{sx}_{dz}`, Vector3.new(7, B.TowerHeight + 4, 7), CFrame.new(tx, deckY + B.TowerHeight / 2, z + dz * (B.DeckWidth / 2 - 2)), B.Color, Enum.Material.Concrete, false)
		end
		decor(`BridgeTowerBeam{sx}`, Vector3.new(7, 6, B.DeckWidth), CFrame.new(tx, topY - 20, z), B.Color, Enum.Material.Concrete, false)
		decor(`BridgeTowerTop{sx}`, Vector3.new(8, 6, B.DeckWidth - 2), CFrame.new(tx, topY, z), B.Color, Enum.Material.Concrete, false)
	end
	-- 主ケーブルとハンガー：塔の先端から中央へ放物線に垂れ、外側は甲板の端へ下りる
	local segs = B.CableSegments
	local function sag(x: number): number
		local u = x / B.TowerX -- 中央 0、塔 ±1
		return deckY + 10 + (topY - deckY - 10) * u * u
	end
	for _, dz in { -1, 1 } do
		local cz = z + dz * (B.DeckWidth / 2 - 2)
		for i = 0, segs - 1 do
			local x1 = -B.TowerX + (2 * B.TowerX) * i / segs
			local x2 = -B.TowerX + (2 * B.TowerX) * (i + 1) / segs
			cable(`BridgeCable{dz}_{i}`, Vector3.new(x1, sag(x1), cz), Vector3.new(x2, sag(x2), cz))
			if i > 0 then
				local h = sag(x1) - deckY - 2
				decor(`BridgeHanger{dz}_{i}`, Vector3.new(0.5, h, 0.5), CFrame.new(x1, deckY + 2 + h / 2, cz), B.CableColor, Enum.Material.Metal, false)
			end
		end
		for _, sx in { -1, 1 } do
			cable(`BridgeBack{dz}_{sx}`, Vector3.new(sx * B.TowerX, topY, cz), Vector3.new(sx * (half - 10), deckY + 2, cz))
		end
	end
end

-- 第3弾 Phase C：惑星の遠景（赤い岩山・クレーター・遠くの基地のドーム・空の巨大な惑星）。見た目だけ
local function buildPlanetFarScenery(decor: SceneryDecor, centerZ: number, waterY: number, rng: Random)
	local PS = Config.PlanetScenery
	local farthest = 0
	for _, h in PS.Hills do
		farthest = math.max(farthest, h.center.Magnitude)
	end
	for hi, h in PS.Hills do
		local t = math.clamp(h.center.Magnitude / math.max(1, farthest), 0, 1)
		local hill = decor(`RockHill{hi}`, Vector3.one * h.size, CFrame.new(h.center.X, waterY - h.size * Config.Scenery.MountainSink, centerZ + h.center.Y), PS.HillColor:Lerp(PS.HillFarColor, t * 0.7), PS.GroundMaterial, false)
		hill.Shape = Enum.PartType.Ball
	end
	-- クレーター：暗い円盤（地面の上に薄く）
	for ci, c in PS.Craters do
		local crater = decor(`Crater{ci}`, Vector3.new(0.6, c.radius * 2, c.radius * 2), CFrame.new(c.center.X, waterY + 0.4, centerZ + c.center.Y) * CFrame.Angles(0, 0, math.rad(90)), PS.CraterColor, PS.GroundMaterial, false)
		crater.Shape = Enum.PartType.Cylinder
		crater.Size = Vector3.new(0.6, c.radius * 2, c.radius * 2)
	end
	-- 遠くの基地：ガラスのドームと、足元の金属の台
	for di, d in PS.Domes do
		local base = decor(`FarDomeBase{di}`, Vector3.new(0.8, d.size * 1.1, d.size * 1.1), CFrame.new(d.center.X, waterY + 0.6, centerZ + d.center.Y) * CFrame.Angles(0, 0, math.rad(90)), Config.PlanetArena.WallColor, Enum.Material.Metal, false)
		base.Shape = Enum.PartType.Cylinder
		base.Size = Vector3.new(0.8, d.size * 1.1, d.size * 1.1)
		local dome = decor(`FarDome{di}`, Vector3.one * d.size, CFrame.new(d.center.X, waterY, centerZ + d.center.Y), PS.DomeColor, Enum.Material.Glass, false)
		dome.Shape = Enum.PartType.Ball
		dome.Transparency = 0.45
		local light = Instance.new("PointLight")
		light.Color = Config.PlanetArena.StripColor
		light.Range = d.size
		light.Brightness = 0.8
		light.Parent = dome
	end
	-- 空の巨大な惑星と輪（空に浮かぶ見た目だけの天体）
	local P = PS.Planet
	local pc = CFrame.new(P.center.X, P.center.Y, centerZ + P.center.Z)
	local planet = decor("SkyPlanet", Vector3.one * P.size, pc, P.color, Enum.Material.SmoothPlastic, false)
	planet.Shape = Enum.PartType.Ball
	local ring = decor("SkyPlanetRing", Vector3.new(4, P.size * 1.9, P.size * 1.9), pc * CFrame.Angles(0, 0, math.rad(90 + P.ringTilt)), P.ringColor, Enum.Material.SmoothPlastic, false)
	ring.Shape = Enum.PartType.Cylinder
	ring.Size = Vector3.new(4, P.size * 1.9, P.size * 1.9)
	ring.Transparency = 0.35
end

local function buildScenery(theme: Theme): Model
	local S = Config.Scenery
	local CS = Config.CastleScenery
	local castle = theme == "Castle"
	local temple = theme == "Temple"
	local planet = theme == "Planet"
	local TS = Config.TempleScenery
	local PS = Config.PlanetScenery

	local scenery = newPersistentContainer("Scenery")
	local floorY = Config.FloorTopY
	local wt = Config.WallThickness
	local f = Config.Field
	local waterY = floorY - S.WaterDrop
	-- 遠景の配置の基準（アリーナの中心）
	local centerZ = (Config.LaunchLineZ + Config.BackWallZ) / 2

	local function decor(name: string, size: Vector3, cframe: CFrame, color: Color3, material: Enum.Material, shadow: boolean): Part
		local part = newArenaDecor(name, size, cframe, color, material, scenery)
		part.CastShadow = shadow
		return part
	end

	-- 緑地（アリーナとフィールドの外周）。上面は床より少し下（アリーナの床・フィールドの床の下に隠れる部分と重ならない）
	local minX = -(f.HalfWidth + wt + S.GrassMargin)
	local maxX = -minX
	local minZ = Config.BackWallZ - wt - S.GrassMargin
	local maxZ = Config.LaunchLineZ + f.Depth + wt + S.GrassMargin
	local grassTop = floorY - 0.15
	local landHeight = S.LandThickness
	decor(
		"Grass",
		Vector3.new(maxX - minX, landHeight, maxZ - minZ),
		CFrame.new(0, grassTop - landHeight / 2, (minZ + maxZ) / 2),
		if castle then CS.GrassColor elseif temple then TS.SandColor elseif planet then PS.GroundColor else S.GrassColor,
		if temple then TS.SandMaterial elseif planet then PS.GroundMaterial else Enum.Material.Grass,
		true
	)
	-- 岸壁：緑地の外周を囲む縁（水面まで落ちる側面。町はコンクリート、城は堀の石垣）
	local q = S.QuayWidth
	local quayHeight = landHeight + 0.1
	local quayY = grassTop + 0.05 - quayHeight / 2
	local spanX = maxX - minX + 2 * q
	local quayColor = if castle then CS.QuayColor elseif temple then TS.QuayColor elseif planet then PS.QuayColor else S.QuayColor
	local quayMaterial = if castle then Enum.Material.Slate elseif temple then Enum.Material.Sandstone elseif planet then Enum.Material.Metal else Enum.Material.Concrete
	decor("QuayBack", Vector3.new(spanX, quayHeight, q), CFrame.new(0, quayY, minZ - q / 2), quayColor, quayMaterial, true)
	decor("QuayFront", Vector3.new(spanX, quayHeight, q), CFrame.new(0, quayY, maxZ + q / 2), quayColor, quayMaterial, true)
	for _, side in { -1, 1 } do
		decor(
			if side < 0 then "QuayLeft" else "QuayRight",
			Vector3.new(q, quayHeight, maxZ - minZ),
			CFrame.new(side * (maxX + q / 2), quayY, (minZ + maxZ) / 2),
			quayColor,
			quayMaterial,
			true
		)
	end

	-- 緑地の木（アリーナの壁・フィールドの柵より外側の帯に並べる）。城は桜と松を交互に
	local rng = Random.new(S.Seed)
	local innerX = Config.ArenaHalfWidth + wt + 6
	for i = 1, if castle then CS.TreeCount elseif temple then TS.TreeCount elseif planet then PS.RockCount else S.TreeCount do
		local side = if i % 2 == 0 then 1 else -1
		local x: number
		local z = rng:NextNumber(minZ + 6, maxZ - 6)
		if z > Config.LaunchLineZ + f.FrontGap then
			x = side * rng:NextNumber(f.HalfWidth + wt + 6, maxX - 6) -- フィールドの横
		else
			x = side * rng:NextNumber(innerX, maxX - 6) -- アリーナの横
		end
		local h = rng:NextNumber(6, 10)
		if planet then
			-- 赤い岩：大小の岩のかたまり
			for k = 1, 3 do
				local rs = rng:NextNumber(4, 10)
				local rock = decor(`Rock{i}_{k}`, Vector3.one * rs, CFrame.new(x + rng:NextNumber(-5, 5), grassTop + rs * 0.3, z + rng:NextNumber(-5, 5)) * CFrame.Angles(rng:NextNumber(0, 3), rng:NextNumber(0, 3), 0), PS.RockColor, Enum.Material.Slate, true)
				rock.Shape = Enum.PartType.Ball
			end
			continue
		end
		if temple then
			-- ヤシの木：細い幹と、放射状に垂れる葉
			local th = h + 6
			decor(`PalmTrunk{i}`, Vector3.new(1.6, th, 1.6), CFrame.new(x, grassTop + th / 2, z), TS.TrunkColor, Enum.Material.Wood, true)
			for leaf = 0, 4 do
				local la = leaf / 5 * 2 * math.pi
				local frond = decor(`PalmLeaf{i}_{leaf}`, Vector3.new(9, 0.4, 2.4), CFrame.new(x, grassTop + th, z) * CFrame.Angles(0, la, 0) * CFrame.new(4, -0.8, 0) * CFrame.Angles(0, 0, math.rad(-18)), TS.PalmColor, Enum.Material.Grass, false)
				frond.CastShadow = false
			end
			continue
		end
		if castle and i % 4 < 2 then
			-- 松：幹と、平たい円柱を重ねた葉
			decor(`TreeTrunk{i}`, Vector3.new(1.4, h + 4, 1.4), CFrame.new(x, grassTop + (h + 4) / 2, z), CS.TrunkColor, Enum.Material.Wood, true)
			for k = 1, 3 do
				local d = 10 - k * 2
				local layer = decor(`TreeLeaf{i}_{k}`, Vector3.new(1.4, d, d), CFrame.new(x, grassTop + h + k * 2, z) * CFrame.Angles(0, 0, math.rad(90)), CS.PineColor, Enum.Material.Grass, true)
				layer.Shape = Enum.PartType.Cylinder
				layer.Size = Vector3.new(1.4, d, d)
			end
			continue
		end
		local trunkColor = if castle then CS.TrunkColor else S.TreeTrunkColor
		decor(`TreeTrunk{i}`, Vector3.new(1.4, h, 1.4), CFrame.new(x, grassTop + h / 2, z), trunkColor, Enum.Material.Wood, true)
		local leafColor = if castle then (if i % 2 == 0 then CS.SakuraColor else CS.SakuraColor2) else S.TreeLeafColor
		local leaf = decor(`TreeLeaf{i}`, Vector3.one * rng:NextNumber(7, 11), CFrame.new(x, grassTop + h + 2, z), leafColor, if castle then Enum.Material.SmoothPlastic else Enum.Material.Grass, true)
		leaf.Shape = Enum.PartType.Ball
	end

	-- 海（大きな水面のタイル）。Phase 7：横（X）はアリーナの間隔 ArenaSpacingX ちょうどの幅にする
	-- （隣のアリーナの海と重ならず、継ぎ目なくつながる。Z 方向は WaterTileSize × WaterTiles）
	local tilesX = S.WaterTilesX
	local tileX = Config.ArenaSpacingX / tilesX
	local tileZ = S.WaterTileSize
	local halfX = (tilesX - 1) / 2
	local halfZ = (S.WaterTiles - 1) / 2
	for ix = 0, tilesX - 1 do
		for iz = 0, S.WaterTiles - 1 do
			local water = decor(
				`Water{ix}_{iz}`,
				Vector3.new(tileX, 2, tileZ),
				CFrame.new((ix - halfX) * tileX, waterY - 1, centerZ + (iz - halfZ) * tileZ),
				if castle then CS.WaterColor elseif temple then TS.GroundColor elseif planet then PS.GroundColor else S.WaterColor,
				if temple then TS.SandMaterial elseif planet then PS.GroundMaterial else Enum.Material.SmoothPlastic,
				false
			)
			water.Reflectance = if temple or planet then 0 else S.WaterReflectance
		end
	end

	if castle then
		buildCastleFarScenery(decor, centerZ, waterY, rng)
		return finishScenery(scenery, theme)
	end
	if temple then
		buildTempleFarScenery(decor, centerZ, waterY, rng)
		return finishScenery(scenery, theme)
	end
	if planet then
		buildPlanetFarScenery(decor, centerZ, waterY, rng)
		return finishScenery(scenery, theme)
	end

	-- 遠景のシルエットのビル群：海に浮かぶ埋立地の上に、大小のビルを並べる
	local farthest = 0
	for _, city in S.Cities do
		farthest = math.max(farthest, city.center.Magnitude + city.size.Magnitude / 2)
	end
	local nearest = math.huge
	for _, city in S.Cities do
		nearest = math.min(nearest, math.max(0, city.center.Magnitude - city.size.Magnitude / 2))
	end
	for ci, city in S.Cities do
		local cx, cz = city.center.X, centerZ + city.center.Y
		decor(
			`CityLand{ci}`,
			Vector3.new(city.size.X + 40, landHeight, city.size.Y + 40),
			CFrame.new(cx, floorY - 1 - landHeight / 2, cz),
			S.CityLandColor,
			Enum.Material.Concrete,
			false
		)
		for bi = 1, city.count do
			local w = rng:NextNumber(S.BuildingWidth.Min, S.BuildingWidth.Max)
			local d = rng:NextNumber(S.BuildingWidth.Min, S.BuildingWidth.Max)
			local h = rng:NextNumber(city.minHeight, city.maxHeight)
			local x = cx + rng:NextNumber(-city.size.X / 2, city.size.X / 2)
			local z = cz + rng:NextNumber(-city.size.Y / 2, city.size.Y / 2)
			-- 遠いほど薄く紫がかった色（空気遠近法）
			local distance = Vector2.new(x, z - centerZ).Magnitude
			local t = math.clamp((distance - nearest) / math.max(1, farthest - nearest), 0, 1)
			local color = S.CityNearColor:Lerp(S.CityFarColor, t)
			decor(`City{ci}_{bi}`,Vector3.new(w, h, d), CFrame.new(x, floorY - 1 + h / 2, z), color, Enum.Material.SmoothPlastic, false)
			-- 一部のビルに、光る窓の帯（夕方の街の灯り）
			if rng:NextNumber() < S.CityWindowChance then
				local bands = math.floor(h / 24)
				for k = 1, bands do
					local band = decor(
						`City{ci}_{bi}_Window{k}`,
						Vector3.new(w + 0.2, 1.2, d + 0.2),
						CFrame.new(x, floorY - 1 + k * 24 - 6, z),
						S.CityWindowColor,
						Enum.Material.Neon,
						false
					)
					band.Transparency = 0.35
				end
			end
			-- 屋上の小さな塔屋（シルエットに変化をつける）
			if h > (city.minHeight + city.maxHeight) / 2 and rng:NextNumber() < 0.5 then
				decor(
					`City{ci}_{bi}_Top`,
					Vector3.new(w * 0.4, h * 0.12, d * 0.4),
					CFrame.new(x, floorY - 1 + h + h * 0.06, z),
					color,
					Enum.Material.SmoothPlastic,
					false
				)
			end
		end
	end

	if theme == "Museum" then
		buildMuseumBridge(decor, centerZ, waterY)
	end

	-- 遠くの山並み（大きな球を水面の下に半分沈める）
	local maxMountain = 0
	for _, m in S.Mountains do
		maxMountain = math.max(maxMountain, m.center.Magnitude)
	end
	for mi, m in S.Mountains do
		local t = math.clamp(m.center.Magnitude / math.max(1, maxMountain), 0, 1)
		local mountain = decor(
			`Mountain{mi}`,
			Vector3.one * m.size,
			CFrame.new(m.center.X, waterY - m.size * S.MountainSink, centerZ + m.center.Y),
			S.MountainColor:Lerp(S.MountainFarColor, t * 0.6),
			Enum.Material.Grass,
			false
		)
		mountain.Shape = Enum.PartType.Ball
	end

	return finishScenery(scenery, theme)
end

local function newFolder(name: string, parent: Instance): Folder
	local existing = parent:FindFirstChild(name)
	if existing and existing:IsA("Folder") then
		return existing
	end
	local folder = Instance.new("Folder")
	folder.Name = name
	folder.Parent = parent
	return folder
end

-- Phase 9：ステージごとの作り方（見た目の種類・建物の一覧・建物原点の地面の高さ）
type StageRecipe = { theme: Theme, layout: () -> { BuildingSpec }, groundAt: (x: number, z: number) -> number }
local STAGE_RECIPES: { [string]: StageRecipe } = {
	Stage1_Town = { theme = "Town", layout = buildLayout, groundAt = groundYAt },
	Stage2_Castle = {
		theme = "Castle",
		layout = buildCastleLayout,
		groundAt = function(_x: number, _z: number): number
			return Config.FloorTopY -- 歩道がないので、どこも床の上面
		end,
	},
	Stage3_Museum = {
		theme = "Museum",
		layout = MuseumStage.layout,
		groundAt = function(_x: number, _z: number): number
			return Config.FloorTopY
		end,
	},
	Stage4_Temple = {
		theme = "Temple",
		layout = TempleStage.layout,
		groundAt = function(_x: number, _z: number): number
			return Config.FloorTopY
		end,
	},
	Stage5_Planet = {
		theme = "Planet",
		layout = PlanetStage.layout,
		groundAt = function(_x: number, _z: number): number
			return Config.FloorTopY
		end,
	},
}

-- Phase 9：図鑑の収集物の雛形（ServerStorage.DSA_Collectibles.<CatalogId>）。足元の中心が原点（Model の Pivot）。
-- 当たり箱（Hitbox：透明・クエリだけ有効・タグ Collectible・属性 CatalogId）に、見た目のパーツを溶接する。
-- 見た目は当たり判定・クエリ・接触なし。全体が Massless なので、建物に溶接しても物理は変わらない
local collectibleTemplates: { [string]: Model } = {}

local function newCollectibleVisual(index: number, p: CollectiblePart, parent: Instance): BasePart
	if p.meshId then
		local mesh = loadMeshPart(p.meshId)
		if mesh then
			mesh.Name = `Visual{index}`
			mesh.Size = p.size
			mesh.CFrame = p.cf * MESH_FACING
			if p.textureId then
				mesh.TextureID = p.textureId
			end
			mesh.Anchored = false
			mesh.CanCollide = false
			mesh.CanQuery = false
			mesh.CanTouch = false
			mesh.Massless = true
			mesh.Parent = parent
			return mesh
		end
	end
		local part = newPart(`Visual{index}`, p.size, p.cf * shapeRotation(p.shape), parent)
	part.Shape = partTypeOf(p.shape)
	part.Size = p.size
	part.Color = p.color
	part.Material = p.material or Enum.Material.SmoothPlastic
	part.CanCollide = false
	part.CanQuery = false
	part.CanTouch = false
	part.Massless = true
	part.CastShadow = part.Material ~= Enum.Material.Neon
	return part
end

local function buildCollectibleTemplates()
	local old = ServerStorage:FindFirstChild("DSA_Collectibles")
	if old then
		old:Destroy()
	end
	local folder = newFolder("DSA_Collectibles", ServerStorage)
	local C = Config.Collectibles
	for _, item in Config.CatalogItems do
		local design = COLLECTIBLE_DESIGNS[item.Id]
		assert(design, `StageBuilder: no collectible design for {item.Id}`)
		local model = Instance.new("Model")
		model.Name = `Collectible_{item.Id}`
		local hitbox = newPart("Hitbox", C.HitboxSize, CFrame.new(0, C.HitboxSize.Y / 2, 0), model)
		hitbox.Transparency = 1
		hitbox.CanCollide = false
		hitbox.CanQuery = true -- 弾の接触・衝撃波の判定（GetPartBoundsInRadius）に必要
		hitbox.CanTouch = false
		hitbox.Massless = true
		hitbox.Anchored = true
		hitbox:SetAttribute("CatalogId", item.Id)
		CollectionService:AddTag(hitbox, Config.Tags.Collectible)
		local light = Instance.new("PointLight")
		light.Color = C.LightColor
		light.Range = C.LightRange
		light.Brightness = C.LightBrightness
		light.Shadows = false
		light.Parent = hitbox
		for i, p in design do
			local part = newCollectibleVisual(i, p, model)
			part.Anchored = true
		end
		model.WorldPivot = CFrame.identity -- 足元の中心（PrimaryPart は設定しない。設定すると Pivot が当たり箱の中心になる）
		model.Parent = folder
		collectibleTemplates[item.Id] = model
	end
end

-- Phase 9：図鑑の見た目（ReplicatedStorage.DSA_Catalog.<CatalogId>）。収集物の見た目のパーツだけを複製する（見るだけ）
local function buildCatalogModels()
	local old = ReplicatedStorage:FindFirstChild("DSA_Catalog")
	if old then
		old:Destroy()
	end
	local folder = Instance.new("Folder")
	folder.Name = "DSA_Catalog"
	for _, item in Config.CatalogItems do
		local template = collectibleTemplates[item.Id]
		if not template then
			warn(`[StageBuilder] catalog item {item.Id} has no collectible`)
			continue
		end
		local model = Instance.new("Model")
		model.Name = item.Id
		for _, part in template:GetChildren() do
			if part:IsA("BasePart") and part.Name ~= "Hitbox" then
				part:Clone().Parent = model
			end
		end
		model.Parent = folder
	end
	folder.Parent = ReplicatedStorage
end

-- 街に収集物を置く（街のリセットのたび）。そのステージの収集物を、置き場所の候補から抽選した場所に1つずつ置く。
-- 屋根の上のものは、その屋根のパーツの子にして溶接する（屋根と一緒に落ち、屋根が消えると一緒に消える）
local collectibleRandom = Random.new()
local function placeCollectibles(ctx: ArenaContext, town: Model)
	local spots = COLLECTIBLE_SPOTS[ctx.stageId]
	if not spots then
		return
	end
	local recipeGroundAt = STAGE_RECIPES[ctx.stageId].groundAt
	local order: { CollectibleSpot } = table.clone(spots)
	for i = #order, 2, -1 do
		local j = collectibleRandom:NextInteger(1, i)
		order[i], order[j] = order[j], order[i]
	end
	local ground = Instance.new("Model")
	ground.Name = "Collectibles"
	local placed: { string } = {}
	local n = 0
	for _, item in Config.CatalogItems do
		if item.Stage ~= ctx.stageId then
			continue
		end
		n += 1
		local spot = order[n]
		local template = collectibleTemplates[item.Id]
		if not spot or not template then
			warn(`[StageBuilder] no spot for collectible {item.Id} in {ctx.stageId}`)
			continue
		end
		local model = template:Clone()
		local hostPart: BasePart? = nil
		local y = Config.FloorTopY
		local spotHost = spot.host
		if spotHost then
			local building = town:FindFirstChild(spotHost.building)
			local found = if building then building:FindFirstChild(spotHost.part) else nil
			if found and found:IsA("BasePart") then
				hostPart = found
				y = found.Position.Y + found.Size.Y / 2 - ctx.origin.Y
			else
				warn(`[StageBuilder] collectible host {spotHost.building}.{spotHost.part} not found`)
			end
		else
			y = recipeGroundAt(spot.x, spot.z)
		end
		model:PivotTo(CFrame.new(ctx.origin + Vector3.new(spot.x, y, spot.z)))
		if spot.kind == "Corner" then
			-- 隅：反射した弾でだけ集まる（まっすぐでも届く場所なので）。反射の色で光らせる
			local hitbox = model:FindFirstChild("Hitbox") :: BasePart
			hitbox:SetAttribute(Config.Attributes.NeedsReflection, true)
			local light = hitbox:FindFirstChildOfClass("PointLight")
			if light then
				light.Color = Config.Collectibles.ReflectLightColor
			end
		end
		local host = hostPart
		if host then
			-- 屋根に溶接する：当たり箱を屋根に、見た目を当たり箱に（すべて Massless なので屋根の動きは変わらない）
			local hitbox = model:FindFirstChild("Hitbox") :: BasePart
			for _, part in model:GetChildren() do
				if part:IsA("BasePart") then
					part.Anchored = false
					if part ~= hitbox then
						local weld = Instance.new("WeldConstraint")
						weld.Part0 = hitbox
						weld.Part1 = part
						weld.Parent = part
					end
				end
			end
			local weld = Instance.new("WeldConstraint")
			weld.Name = "CollectibleWeld"
			weld.Part0 = host
			weld.Part1 = hitbox
			weld.Parent = hitbox
			model.Parent = host
		else
			model.Parent = ground
		end
		table.insert(placed, `{item.Id}@{spot.kind}({spot.x},{spot.z})`)
	end
	ground.Parent = town
	print(`[StageBuilder] collectibles: {table.concat(placed, " ")}`)
end

-- 起動時に一度だけ：ライティング・空（全員共通）と、ステージごとに原点に作ったアリーナ・遠景・街の雛形
-- （ServerStorage.DSA_Templates.<ステージ ID>）、図鑑の見た目を用意する。
-- 以前の版の Workspace 直下のアリーナ・街・遠景や、プレースに元からある出現位置は取り除く
function StageBuilder.build()
	applyLighting()
	buildSky()

	for _, name in { "Arena", "Scenery", "Town", "Bullets", "Arenas" } do
		local old = Workspace:FindFirstChild(name)
		if old then
			old:Destroy()
		end
	end
	if Config.Scenery.RemoveBaseplate then
		local baseplate = Workspace:FindFirstChild("Baseplate")
		if baseplate and baseplate:IsA("BasePart") then
			baseplate:Destroy()
			print("[StageBuilder] removed Workspace.Baseplate")
		end
	end
	-- プレースに元からある出現位置（Baseplate テンプレートの原点の SpawnLocation など）は取り除く。
	-- 発射ラインの上に出ると、見えない柵の向こう側（街の側）に閉じ込められるうえ、トゲの模様が床に残って見えるため
	for _, inst in Workspace:GetDescendants() do
		if inst:IsA("SpawnLocation") then
			print(`[StageBuilder] removed other spawn: {inst:GetFullName()}`)
			inst:Destroy()
		end
	end

	local oldTemplates = ServerStorage:FindFirstChild("DSA_Templates")
	if oldTemplates then
		oldTemplates:Destroy()
	end
	local templates = newFolder("DSA_Templates", ServerStorage)
	for _, stage in Config.Stages do
		local recipe = STAGE_RECIPES[stage.Id]
		assert(recipe, `StageBuilder: no recipe for stage {stage.Id}`)
		local stageFolder = newFolder(stage.Id, templates)
		local arena = buildArena(recipe.theme)
		arena.Parent = stageFolder
		local scenery = buildScenery(recipe.theme)
		scenery.Parent = stageFolder
		local town = buildTown(stage.Id, recipe.layout(), recipe.groundAt)
		town.Parent = stageFolder
		stageTemplates[stage.Id] = { arena = arena, scenery = scenery, town = town }
	end
	buildCollectibleTemplates()
	buildCatalogModels()

	newFolder("Arenas", Workspace)
end

-- 雛形を複製して原点 origin へ平行移動する（Workspace に入れる前に動かす）
local function cloneAt(template: Model, origin: Vector3): Model
	local model = template:Clone()
	model:PivotTo(model:GetPivot() + origin)
	return model
end

function StageBuilder.isStage(stageId: unknown): boolean
	return typeof(stageId) == "string" and stageTemplates[stageId] ~= nil
end

-- アリーナ・遠景・街の雛形を、ステージ stageId のものに入れ替える（新しいものを置いてから古いものを消す。
-- キャラクターが立っているフィールドの床が一瞬でも無くならないように）。街は新品の状態にする
local function applyStage(ctx: ArenaContext, stageId: string)
	local t = stageTemplates[stageId]
	assert(t, `StageBuilder: unknown stage {stageId}`)
	local player = ctx.player
	local oldArena, oldScenery, oldTemplate = ctx.arena, ctx.scenery, ctx.townTemplate

	local arena = cloneAt(t.arena, ctx.origin)
	makePersistentFor(arena, player)
	arena.Parent = ctx.folder
	local scenery = cloneAt(t.scenery, ctx.origin)
	makePersistentFor(scenery, player)
	scenery.Parent = ctx.folder

	-- 原点にずらした街の雛形（リセットのたびに Clone する。ずらすのはここで一度だけ）
	local playerTemplate = cloneAt(t.town, ctx.origin)
	playerTemplate.Name = `TownTemplate_{player.UserId}`
	playerTemplate.Parent = newFolder("DSA_Templates", ServerStorage)

	local walls: { BasePart } = {}
	for _, inst in arena:GetDescendants() do
		if inst:IsA("BasePart") and (CollectionService:HasTag(inst, Config.Tags.ReflectWall) or CollectionService:HasTag(inst, Config.Tags.BackWall)) then
			table.insert(walls, inst)
		end
	end
	local spawn = arena:FindFirstChild("FieldSpawn", true)

	ctx.stageId = stageId
	ctx.arena = arena
	ctx.scenery = scenery
	ctx.townTemplate = playerTemplate
	ctx.walls = walls
	ctx.spawn = if spawn and spawn:IsA("SpawnLocation") then spawn else nil
	ctx.folder:SetAttribute("StageId", stageId)

	if oldArena then
		oldArena:Destroy()
	end
	if oldScenery then
		oldScenery:Destroy()
	end
	if (oldTemplate :: Model?) and oldTemplate ~= playerTemplate then
		oldTemplate:Destroy()
	end
	StageBuilder.resetTown(ctx)
end

-- プレイヤー専用のアリーナを作る：Workspace.Arenas.Arena_<UserId> に、アリーナ・遠景・街・弾の入れ物を入れる
function StageBuilder.createArena(player: Player, origin: Vector3, stageId: string): ArenaContext
	assert(stageTemplates[stageId], "StageBuilder.createArena called before build (or unknown stage)")
	local arenas = newFolder("Arenas", Workspace)
	local name = `Arena_{player.UserId}`
	local old = arenas:FindFirstChild(name)
	if old then
		old:Destroy()
	end
	local templatesFolder = ServerStorage:FindFirstChild("DSA_Templates")
	local oldTemplate = if templatesFolder then templatesFolder:FindFirstChild(`TownTemplate_{player.UserId}`) else nil
	if oldTemplate then
		oldTemplate:Destroy()
	end

	local folder = Instance.new("Folder")
	folder.Name = name
	folder:SetAttribute("OwnerUserId", player.UserId)
	folder:SetAttribute("ArenaOrigin", origin)

	local bullets = Instance.new("Model")
	bullets.Name = "Bullets"
	makePersistentFor(bullets, player)
	bullets.Parent = folder

	local ctx: ArenaContext = {
		player = player,
		origin = origin,
		folder = folder,
		stageId = stageId,
		arena = nil,
		scenery = nil,
		townTemplate = nil :: any, -- applyStage で入れる
		town = nil,
		weldIndex = {},
		walls = {},
		bullets = bullets,
		spawn = nil,
	}
	applyStage(ctx, stageId)
	folder.Parent = arenas
	print(`[StageBuilder] arena created for {player.Name} at X={origin.X} stage={stageId} (walls={#ctx.walls})`)
	return ctx
end

-- Phase 9：ステージを切り替える（そのプレイヤーのアリーナ・遠景・街を作り直す。ロード画面なし）。
-- 弾・破片・導火線などの追跡情報の破棄は、呼び出し側（GameServer）がこの関数の前に行う
function StageBuilder.switchStage(ctx: ArenaContext, stageId: string)
	local started = os.clock()
	applyStage(ctx, stageId)
	print(`[StageBuilder] {ctx.player.Name} switched to {stageId} in {string.format("%.3f", os.clock() - started)}s (walls={#ctx.walls})`)
end

-- 街のリセット：そのアリーナの街を Destroy し、ずらした雛形を Clone して戻す。
-- 位置・姿勢・溶接の巻き戻しはしない。
-- 弾・破片・導火線などの追跡情報の破棄は、呼び出し側（GameServer）がこの関数の前に行う。
-- StageBuilder が持つパーツ参照のテーブル（溶接の索引）は、ここで作り直す。
function StageBuilder.resetTown(ctx: ArenaContext)
	local old = ctx.town
	if old then
		old:Destroy()
	end
	local town = ctx.townTemplate:Clone()
	town.Name = "Town"
	placeCollectibles(ctx, town) -- Phase 9：図鑑の収集物（置き場所は毎回抽選）
	makePersistentFor(town, ctx.player)
	town.Parent = ctx.folder
	ctx.town = town
	applyNetworkOwnership(town)
	ctx.weldIndex = buildWeldIndex(town)
end

-- プレイヤーが抜けたとき：アリーナ（街・破片・弾を含む）と、ずらした雛形を消す
function StageBuilder.destroyArena(ctx: ArenaContext)
	ctx.folder:Destroy()
	ctx.townTemplate:Destroy()
	ctx.town = nil
	ctx.weldIndex = {}
	print(`[StageBuilder] arena destroyed for {ctx.player.Name}`)
end

-- パーツに接続している StageWeld のリスト（削除済みの溶接を含むことがある。Parent で確認すること）
function StageBuilder.getWelds(ctx: ArenaContext, part: BasePart): { WeldConstraint }
	return ctx.weldIndex[part] or {}
end

-- そのアリーナの現在の街
function StageBuilder.getTown(ctx: ArenaContext): Instance?
	local town = ctx.town
	if town and town.Parent then
		return town
	end
	return nil
end

-- キャラクターを、そのアリーナのフィールドの出現位置へ移す（出現位置の選ばれ方に関係なく、必ず自分のフィールドから始める）
function StageBuilder.placeCharacterInField(ctx: ArenaContext, character: Model)
	local f = Config.Field
	local pos = ctx.origin + Vector3.new(0, Config.FloorTopY + 3.5, Config.LaunchLineZ + f.SpawnZ)
	character:PivotTo(CFrame.lookAt(pos, pos - Vector3.zAxis))
end

return StageBuilder
