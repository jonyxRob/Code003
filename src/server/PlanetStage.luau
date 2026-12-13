--!strict
-- 第3弾 Phase C：ステージ5「惑星・宇宙基地」の建物・収集物・置き場所。
-- 中央に発射台のロケット（下段の燃料ブースターが爆発物）。両脇に燃料タンクの群れ（誘爆）、ガラスのドーム、レーダー塔、コンテナ、ソーラーパネル。
-- 大きな爆発の連鎖で 100 万点超えを狙う、通常ステージの集大成。
-- 寸法はすべて最終的な stud（建物ごとの倍率 scale = 1）。建物原点は地面の上、yaw は Y 軸回り（度）。建物の +Z が発射ライン側。

local ReplicatedStorage = game:GetService("ReplicatedStorage")
local Config = require(ReplicatedStorage:WaitForChild("Shared"):WaitForChild("Config"))
local StageKit = require(script.Parent.StageKit)

type BuildingSpec = StageKit.BuildingSpec
type DestructibleKind = StageKit.DestructibleKind
type ShapeName = StageKit.ShapeName
type CollectiblePart = StageKit.CollectiblePart
type CollectibleSpot = StageKit.CollectibleSpot

local WORLD = Config.WorldScale
local IGNORE_DEBRIS = Config.Attributes.IgnoreDebris
local EXPLOSION_RADIUS = Config.Attributes.ExplosionRadius

-- 点数の調整用：このステージの基本価値（baseValue）すべてに掛ける倍率（ステージ5は大きな数字を狙う）
local VALUE_SCALE = 4.2

local function rgb(r: number, g: number, b: number): Color3
	return Color3.fromRGB(r, g, b)
end

local C = {
	Steel = rgb(150, 158, 172),
	SteelDark = rgb(70, 78, 92),
	White = rgb(236, 238, 245),
	Red = rgb(220, 50, 40),
	Orange = rgb(240, 130, 40),
	Blue = rgb(50, 110, 200),
	Gold = rgb(255, 205, 60),
	Cyan = rgb(60, 220, 255),
	Black = rgb(26, 28, 34),
	Green = rgb(90, 200, 90),
	Glass = rgb(150, 210, 235),
	Solar = rgb(30, 60, 140),
}

type Opts = {
	color: Color3?,
	material: Enum.Material?,
	transparency: number?,
	reflectance: number?,
	minSupports: number?,
	baseValue: number?,
	attributes: { [string]: any }?,
	rotY: number?,
	tilt: Vector3?,
	catalogId: string?,
}

local function newPlanetBuilding(id: string, catalogId: string, x: number, z: number, baseSize: Vector3, yaw: number?): BuildingSpec
	local b = StageKit.newBuilding(id, catalogId, Vector2.new(x / WORLD, z / WORLD), baseSize, yaw)
	b.scale = 1
	return b
end

local function put(b: BuildingSpec, name: string, kind: DestructibleKind, shape: ShapeName, size: Vector3, offset: Vector3, weldTo: { string }, o: Opts?)
	local opts: Opts = o or {}
	StageKit.addPart(b, {
		name = name,
		kind = kind,
		shape = shape,
		size = size,
		offset = offset,
		weldTo = weldTo,
		material = opts.material,
		color = opts.color,
		transparency = opts.transparency,
		reflectance = opts.reflectance,
		minSupports = opts.minSupports,
		baseValue = if opts.baseValue then opts.baseValue * VALUE_SCALE else nil,
		attributes = opts.attributes,
		rotY = opts.rotY,
		tilt = opts.tilt,
		catalogId = opts.catalogId,
	})
end

local function decor(b: BuildingSpec, host: string, name: string, shape: ShapeName, size: Vector3, cf: CFrame, color: Color3, material: Enum.Material?, transparency: number?)
	StageKit.addDecor(b, host, name, shape, size, cf, color, material, transparency, nil, nil)
end

-- 金属の箱（壊れにくいもの）
local function metal(baseValue: number, extra: Opts?): Opts
	local o: Opts = extra or {}
	o.color = o.color or C.Steel
	o.material = Enum.Material.Metal
	o.baseValue = o.baseValue or baseValue
	return o
end

-- 重い物（破片になっても他を巻き込まない IgnoreDebris）
local function heavy(baseValue: number, minSupports: number?, extra: Opts?): Opts
	local o = metal(baseValue, extra)
	o.minSupports = minSupports
	local attrs: { [string]: any } = o.attributes or {}
	attrs[IGNORE_DEBRIS] = true
	o.attributes = attrs
	return o
end

local function blast(radius: number, extra: Opts?): Opts
	local o: Opts = extra or {}
	local attrs: { [string]: any } = o.attributes or {}
	attrs[EXPLOSION_RADIUS] = radius
	o.attributes = attrs
	return o
end

-- 建物の土台の飾り：金属の台と縁の光る帯
local function addPad(b: BuildingSpec, w: number, d: number)
	decor(b, "Base", "PadPlate", "Block", Vector3.new(w + 4, 0.8, d + 4), CFrame.new(0, 0.4, 0), C.SteelDark, Enum.Material.DiamondPlate)
	decor(b, "Base", "PadGlowF", "Block", Vector3.new(w + 4.4, 0.5, 0.5), CFrame.new(0, 0.9, (d + 4) / 2), C.Cyan, Enum.Material.Neon)
	decor(b, "Base", "PadGlowB", "Block", Vector3.new(w + 4.4, 0.5, 0.5), CFrame.new(0, 0.9, -(d + 4) / 2), C.Cyan, Enum.Material.Neon)
end

-- ============================================================
-- 発射台のロケット：下段のブースター（爆発物）が壊れると爆発して、上段・先端が崩れる。先端の金の球が黄金ターゲット
-- ============================================================
local function rocketSpec(): BuildingSpec
	local b = newPlanetBuilding("Rocket", "Rocket", 0, -190, Vector3.new(40, 1, 40))
	-- 発射台と、ロケットの 3 段（下から ブースター・上段・先端）
	put(b, "Pad", "Normal", "Block", Vector3.new(30, 3, 30), Vector3.new(0, 1.5, 0), { "Base" }, heavy(1800, 1, { color = C.SteelDark }))
	put(b, "Booster", "Explosive", "Cylinder", Vector3.new(34, 12, 12), Vector3.new(0, 3 + 17, 0), { "Pad" }, blast(96, { color = C.White, minSupports = 1, baseValue = 9000, catalogId = "RocketBooster" }))
	put(b, "Upper", "Normal", "Cylinder", Vector3.new(24, 10, 10), Vector3.new(0, 3 + 34 + 12, 0), { "Booster" }, heavy(7000, 1, { color = C.White }))
	-- 先端の黄金ターゲット（金色に光る球）
	put(b, "Nose", "HighValue", "Ball", Vector3.one * 9, Vector3.new(0, 3 + 34 + 24 + 4.5, 0), { "Upper" }, {
		color = C.Gold,
		material = Enum.Material.Neon,
		baseValue = 9000,
		minSupports = 1,
		attributes = { GoldenTarget = true },
	})
	b.aura = { "Nose" }
	table.insert(b.lights, { attachTo = "Nose", color = C.Gold, range = 36, brightness = 1 })
	table.insert(b.lights, { attachTo = "Booster", color = C.Orange, range = 40, brightness = 0.9 })
	-- 見た目：赤い縞・窓・尾翼・ノズル・先端の円すい（円柱の重ね）
	decor(b, "Booster", "StripeLow", "Cylinder", Vector3.new(3, 12.4, 12.4), CFrame.new(0, 3 + 6, 0), C.Red, Enum.Material.SmoothPlastic)
	decor(b, "Booster", "StripeHigh", "Cylinder", Vector3.new(3, 12.4, 12.4), CFrame.new(0, 3 + 27, 0), C.Red, Enum.Material.SmoothPlastic)
	for k = 0, 3 do
		local a = math.rad(k * 90 + 45)
		decor(b, "Booster", `Fin{k}`, "Block", Vector3.new(1.2, 12, 9), CFrame.new(math.cos(a) * 9, 3 + 6, math.sin(a) * 9) * CFrame.Angles(0, -a, 0), C.Red, Enum.Material.Metal)
	end
	for k = 0, 2 do
		decor(b, "Upper", `Window{k}`, "Ball", Vector3.one * 2.4, CFrame.new(0, 3 + 34 + 6 + k * 6, 5), C.Cyan, Enum.Material.Neon)
	end
	for k = 1, 3 do
		decor(b, "Upper", `Cone{k}`, "Cylinder", Vector3.new(3, 10 - k * 2.4, 10 - k * 2.4), CFrame.new(0, 3 + 34 + 24 + 1.5 + (k - 1) * 2.4, 0), C.Red, Enum.Material.SmoothPlastic)
	end
	for k = 0, 2 do
		local a = math.rad(k * 120)
		decor(b, "Booster", `Nozzle{k}`, "Cylinder", Vector3.new(3, 4.4, 4.4), CFrame.new(math.cos(a) * 3, 3.2, math.sin(a) * 3), C.SteelDark, Enum.Material.Metal)
	end
	-- 発射塔（左右）：腕でロケットを抱える。壊れやすい
	for _, side in { -1, 1 } do
		local name = `Gantry{side}`
		put(b, name, "Fragile", "Block", Vector3.new(4, 56, 4), Vector3.new(side * 15, 28, 0), { "Base" }, metal(1800, { color = C.Orange }))
		for k = 1, 4 do
			decor(b, name, `Arm{side}_{k}`, "Block", Vector3.new(9, 1.2, 1.4), CFrame.new(side * 9.5, 8 + k * 11, 0), C.Orange, Enum.Material.Metal)
		end
		decor(b, name, `Lamp{side}`, "Ball", Vector3.one * 2.2, CFrame.new(side * 15, 57, 0), C.Red, Enum.Material.Neon)
	end
	addPad(b, 30, 30)
	return b
end

-- ============================================================
-- 燃料タンクの群れ：2 × 2 の大きなタンク（爆発物）。ひとつ壊れると次々に誘爆する
-- ============================================================
local function tankFarmSpec(id: string, x: number): BuildingSpec
	local b = newPlanetBuilding(id, "FuelTank", x, -125, Vector3.new(46, 1, 46))
	local n = 0
	for _, tx in { -11, 11 } do
		for _, tz in { -11, 11 } do
			n += 1
			local name = `Tank{n}`
			put(b, name, "Explosive", "Cylinder", Vector3.new(18, 14, 14), Vector3.new(tx, 9, tz), { "Base" }, blast(78, { color = C.Steel, baseValue = 3000, catalogId = "FuelTank" }))
			decor(b, name, `Cap{n}`, "Ball", Vector3.one * 14, CFrame.new(tx, 18, tz), C.Steel, Enum.Material.Metal)
			decor(b, name, `Band{n}`, "Cylinder", Vector3.new(2.4, 14.4, 14.4), CFrame.new(tx, 9, tz), C.Red, Enum.Material.SmoothPlastic)
			decor(b, name, `Hazard{n}`, "Block", Vector3.new(2.4, 2.4, 0.4), CFrame.new(tx, 13, tz + 7.1), C.Gold, Enum.Material.Neon)
			decor(b, name, `Ladder{n}`, "Block", Vector3.new(0.6, 17, 0.6), CFrame.new(tx + 5, 8.5, tz + 5), C.SteelDark, Enum.Material.Metal)
		end
	end
	-- 配管（飾り）
	decor(b, "Tank1", "PipeX1", "Cylinder", Vector3.new(22, 1.4, 1.4), CFrame.new(0, 3, -11) * CFrame.Angles(0, 0, math.rad(90)), C.SteelDark, Enum.Material.Metal)
	decor(b, "Tank3", "PipeX2", "Cylinder", Vector3.new(22, 1.4, 1.4), CFrame.new(0, 3, 11) * CFrame.Angles(0, 0, math.rad(90)), C.SteelDark, Enum.Material.Metal)
	decor(b, "Tank1", "PipeZ1", "Cylinder", Vector3.new(22, 1.4, 1.4), CFrame.new(-11, 3, 0) * CFrame.Angles(math.rad(90), 0, 0), C.SteelDark, Enum.Material.Metal)
	decor(b, "Tank2", "PipeZ2", "Cylinder", Vector3.new(22, 1.4, 1.4), CFrame.new(11, 3, 0) * CFrame.Angles(math.rad(90), 0, 0), C.SteelDark, Enum.Material.Metal)
	table.insert(b.lights, { attachTo = "Tank1", color = C.Orange, range = 26, brightness = 0.6 })
	addPad(b, 46, 46)
	return b
end

-- ============================================================
-- ガラスのドーム：壊れやすいドームの中に、台座とエネルギーコア（高得点）
-- ============================================================
local function domeSpec(id: string, x: number): BuildingSpec
	local b = newPlanetBuilding(id, "Dome", x, -190, Vector3.new(44, 1, 44))
	put(b, "Dome", "Fragile", "Ball", Vector3.one * 38, Vector3.new(0, 14, 0), { "Base" }, {
		color = C.Glass,
		material = Enum.Material.Glass,
		transparency = 0.5,
		reflectance = 0.15,
		baseValue = 3600,
	})
	put(b, "Pedestal", "Normal", "Block", Vector3.new(9, 3, 9), Vector3.new(0, 1.5, 0), { "Base" }, metal(1200, { color = C.SteelDark }))
	put(b, "Core", "HighValue", "Cylinder", Vector3.new(7, 5, 5), Vector3.new(0, 3 + 3.5, 0), { "Pedestal" }, {
		color = C.Cyan,
		material = Enum.Material.Neon,
		baseValue = 6400,
		minSupports = 1,
	})
	decor(b, "Core", "CoreCapTop", "Cylinder", Vector3.new(1, 5.6, 5.6), CFrame.new(0, 3 + 7.3, 0), C.Steel, Enum.Material.Metal)
	decor(b, "Core", "CoreCapBottom", "Cylinder", Vector3.new(1, 5.6, 5.6), CFrame.new(0, 3.5, 0), C.Steel, Enum.Material.Metal)
	table.insert(b.lights, { attachTo = "Core", color = C.Cyan, range = 30, brightness = 1 })
	-- ドームの骨組み（地面近くの金属の環）
	decor(b, "Base", "Ring", "Cylinder", Vector3.new(1.2, 36, 36), CFrame.new(0, 1.4, 0), C.SteelDark, Enum.Material.Metal)
	for k = 0, 5 do
		local a = math.rad(k * 60)
		decor(b, "Base", `Strut{k}`, "Block", Vector3.new(1.4, 6, 1.4), CFrame.new(math.cos(a) * 17.5, 3.4, math.sin(a) * 17.5), C.Steel, Enum.Material.Metal)
	end
	addPad(b, 44, 44)
	return b
end

-- ============================================================
-- レーダー塔：細い支柱（壊れやすい）の上に大きなアンテナ皿、てっぺんに警告灯（高得点）
-- ============================================================
local function radarSpec(id: string, x: number): BuildingSpec
	local b = newPlanetBuilding(id, "Radar", x, -228, Vector3.new(14, 1, 14))
	put(b, "Mast", "Fragile", "Block", Vector3.new(3.2, 38, 3.2), Vector3.new(0, 19, 0), { "Base" }, metal(2400, { color = C.Steel }))
	put(b, "Dish", "Normal", "CylinderZ", Vector3.new(2, 22, 22), Vector3.new(0, 30, 2), { "Mast" }, heavy(2800, 1, { color = C.White, tilt = Vector3.new(-30, 0, 0) }))
	put(b, "Beacon", "HighValue", "Ball", Vector3.one * 3.4, Vector3.new(0, 40.4, 0), { "Mast" }, { color = C.Red, material = Enum.Material.Neon, baseValue = 4000, minSupports = 1 })
	table.insert(b.lights, { attachTo = "Beacon", color = C.Red, range = 22, brightness = 1 })
	decor(b, "Dish", "Feed", "Block", Vector3.new(0.8, 0.8, 9), CFrame.new(0, 30 + 2.6, 2 + 5.5) * CFrame.Angles(math.rad(-30), 0, 0), C.SteelDark, Enum.Material.Metal)
	addPad(b, 14, 14)
	return b
end

-- ============================================================
-- コンテナの山：3 段に積んだ貨物（下が壊れると崩れる）。いちばん上に収集物が載る
-- ============================================================
local function containerSpec(id: string, x: number): BuildingSpec
	local b = newPlanetBuilding(id, "Container", x, -160, Vector3.new(14, 1, 24))
	local colors = { C.Orange, C.Blue, C.Red }
	local weld = "Base"
	for k = 1, 3 do
		local name = `Cont{k}`
		put(b, name, "Normal", "Block", Vector3.new(12, 6, 22), Vector3.new(0, k * 6 - 3, 0), { weld }, metal(1000, { color = colors[k], minSupports = 1, attributes = nil }))
		-- 扉の線
		decor(b, name, `Door{k}`, "Block", Vector3.new(11.4, 5.4, 0.3), CFrame.new(0, k * 6 - 3, 11.1), C.SteelDark, Enum.Material.Metal)
		weld = name
	end
	return b
end

-- ============================================================
-- ソーラーパネルの列：細い支柱とガラスのパネル（壊れやすい）
-- ============================================================
local function solarSpec(id: string, x: number): BuildingSpec
	local b = newPlanetBuilding(id, "Solar", x, -140, Vector3.new(40, 1, 22))
	for k, px in { -12, 0, 12 } do
		local post = `Post{k}`
		put(b, post, "Fragile", "Block", Vector3.new(1.4, 10, 1.4), Vector3.new(px, 5, 0), { "Base" }, metal(700, { color = C.SteelDark }))
		put(b, `Panel{k}`, "Fragile", "Block", Vector3.new(10, 0.7, 14), Vector3.new(px, 11.2, 0), { post }, {
			color = C.Solar,
			material = Enum.Material.Glass,
			reflectance = 0.2,
			baseValue = 1300,
			minSupports = 1,
			tilt = Vector3.new(-20, 0, 0),
		})
		decor(b, `Panel{k}`, `Grid{k}`, "Block", Vector3.new(9.6, 0.2, 0.3), CFrame.new(px, 11.6, 0) * CFrame.Angles(math.rad(-20), 0, 0), C.Cyan, Enum.Material.Neon)
	end
	return b
end

-- ============================================================
-- 配置・収集物
-- ============================================================
local PlanetStage = {}

function PlanetStage.layout(): { BuildingSpec }
	return {
		rocketSpec(),
		tankFarmSpec("TankFarmL", -50),
		tankFarmSpec("TankFarmR", 50),
		domeSpec("DomeL", -90),
		domeSpec("DomeR", 90),
		radarSpec("RadarL", -52),
		radarSpec("RadarR", 52),
		containerSpec("ContainersL", -26),
		containerSpec("ContainersR", 26),
		solarSpec("SolarL", -100),
		solarSpec("SolarR", 100),
	}
end

local spots: { CollectibleSpot } = {
	{ x = 110, z = -250, kind = "Corner" },
	{ x = -110, z = -250, kind = "Corner" },
	{ x = 110, z = -100, kind = "Corner" },
	{ x = -110, z = -100, kind = "Corner" },
	{ x = 0, z = -165, kind = "Inside" }, -- ロケットの手前（発射塔の間）
	{ x = -90, z = -190, kind = "Inside" }, -- 左のドームの中
	{ x = 90, z = -190, kind = "Inside" }, -- 右のドームの中
	{ x = -50, z = -125, kind = "Inside" }, -- 左のタンクの間
	{ x = 50, z = -125, kind = "Inside" }, -- 右のタンクの間
	{ x = -26, z = -160, kind = "High", host = { building = "ContainersL", part = "Cont3" } },
	{ x = 26, z = -160, kind = "High", host = { building = "ContainersR", part = "Cont3" } },
}
PlanetStage.spots = spots

local designs: { [string]: { CollectiblePart } } = {}
do
	local metalM, neon, plastic = Enum.Material.Metal, Enum.Material.Neon, Enum.Material.SmoothPlastic

	local function p(shape: ShapeName, size: Vector3, cf: CFrame, color: Color3, material: Enum.Material?): CollectiblePart
		return { shape = shape, size = size, cf = cf, color = color, material = material }
	end

	-- 宇宙飛行士のヘルメット：白い球・金色のバイザー・首の輪
	designs.AstroHelmet = {
		p("Ball", Vector3.one * 5, CFrame.new(0, 3.4, 0), rgb(240, 242, 248), plastic),
		p("Ball", Vector3.new(3.4, 3.4, 3.4), CFrame.new(0, 3.6, 1.5), rgb(255, 196, 60), neon),
		p("Cylinder", Vector3.new(0.8, 5.2, 5.2), CFrame.new(0, 1.0, 0), rgb(150, 158, 172), metalM),
	}
	-- 月の石：灰色の岩 2 つ
	designs.MoonRock = {
		p("Ball", Vector3.new(4.6, 4.6, 4.6), CFrame.new(0, 2.3, 0), rgb(150, 150, 156), Enum.Material.Slate),
		p("Ball", Vector3.new(2.6, 2.6, 2.6), CFrame.new(2.6, 1.3, 1.2), rgb(120, 120, 128), Enum.Material.Slate),
		p("Ball", Vector3.new(1.4, 1.4, 1.4), CFrame.new(-2, 0.7, 2), rgb(176, 176, 182), Enum.Material.Slate),
	}
	-- 小さな人工衛星：金色の本体・青いパネル 2 枚・アンテナ皿
	designs.MiniSatellite = {
		p("Block", Vector3.new(3, 3, 3), CFrame.new(0, 3, 0), rgb(255, 205, 60), metalM),
		p("Block", Vector3.new(4.4, 0.25, 2.8), CFrame.new(-4, 3, 0), rgb(40, 80, 190), neon),
		p("Block", Vector3.new(4.4, 0.25, 2.8), CFrame.new(4, 3, 0), rgb(40, 80, 190), neon),
		p("CylinderZ", Vector3.new(0.4, 2.4, 2.4), CFrame.new(0, 5.2, 0.6), rgb(236, 238, 245), metalM),
		p("Block", Vector3.new(0.3, 3.6, 0.3), CFrame.new(0, 1, 0), rgb(150, 158, 172), metalM),
	}
	-- 緑の宇宙人（おもちゃ）
	designs.GreenAlien = {
		p("Ball", Vector3.one * 4.2, CFrame.new(0, 2.4, 0), rgb(110, 210, 90), plastic),
		p("Ball", Vector3.new(4.8, 4.8, 4.8), CFrame.new(0, 6, 0), rgb(120, 220, 100), plastic),
		p("Ball", Vector3.one * 1.3, CFrame.new(-1.1, 6.4, 2.1), rgb(20, 20, 24), plastic),
		p("Ball", Vector3.one * 1.3, CFrame.new(1.1, 6.4, 2.1), rgb(20, 20, 24), plastic),
		p("Block", Vector3.new(0.3, 1.8, 0.3), CFrame.new(-1, 9, 0), rgb(110, 210, 90), plastic),
		p("Block", Vector3.new(0.3, 1.8, 0.3), CFrame.new(1, 9, 0), rgb(110, 210, 90), plastic),
	}
	-- エネルギーコア：光る円柱と金属の蓋
	designs.EnergyCore = {
		p("Cylinder", Vector3.new(5, 3, 3), CFrame.new(0, 3.2, 0), rgb(60, 220, 255), neon),
		p("Cylinder", Vector3.new(0.8, 4, 4), CFrame.new(0, 0.6, 0), rgb(150, 158, 172), metalM),
		p("Cylinder", Vector3.new(0.8, 4, 4), CFrame.new(0, 6, 0), rgb(150, 158, 172), metalM),
	}
	-- おもちゃの探査車：車体・車輪 4 つ・マスト
	designs.MiniRover = {
		p("Block", Vector3.new(3.6, 1.4, 5), CFrame.new(0, 2, 0), rgb(236, 238, 245), metalM),
		p("CylinderX", Vector3.new(0.8, 2.2, 2.2), CFrame.new(-2.2, 1.1, 1.7), rgb(40, 42, 50), plastic),
		p("CylinderX", Vector3.new(0.8, 2.2, 2.2), CFrame.new(2.2, 1.1, 1.7), rgb(40, 42, 50), plastic),
		p("CylinderX", Vector3.new(0.8, 2.2, 2.2), CFrame.new(-2.2, 1.1, -1.7), rgb(40, 42, 50), plastic),
		p("CylinderX", Vector3.new(0.8, 2.2, 2.2), CFrame.new(2.2, 1.1, -1.7), rgb(40, 42, 50), plastic),
		p("Block", Vector3.new(0.4, 2.6, 0.4), CFrame.new(0, 4, -1.5), rgb(150, 158, 172), metalM),
		p("Block", Vector3.new(1.4, 0.9, 0.9), CFrame.new(0, 5.6, -1.5), rgb(60, 220, 255), neon),
	}
	-- 星図：暗い板に光る星
	designs.StarChart = {
		p("Block", Vector3.new(5.2, 6.4, 0.5), CFrame.new(0, 3.4, 0), rgb(24, 30, 70), plastic),
		p("Ball", Vector3.one * 0.8, CFrame.new(-1.4, 4.8, 0.4), rgb(255, 245, 190), neon),
		p("Ball", Vector3.one * 0.6, CFrame.new(1.2, 5.6, 0.4), rgb(255, 245, 190), neon),
		p("Ball", Vector3.one * 1, CFrame.new(0.4, 3.4, 0.4), rgb(255, 245, 190), neon),
		p("Ball", Vector3.one * 0.6, CFrame.new(-1.6, 2.2, 0.4), rgb(255, 245, 190), neon),
		p("Block", Vector3.new(6, 0.5, 1), CFrame.new(0, 0.3, 0), rgb(150, 158, 172), metalM),
	}
	-- 金メダル：金の円盤と赤いリボン
	designs.GoldMedal = {
		p("CylinderZ", Vector3.new(0.7, 5, 5), CFrame.new(0, 3, 0), rgb(255, 205, 50), metalM),
		p("CylinderZ", Vector3.new(0.8, 3, 3), CFrame.new(0, 3, 0.1), rgb(255, 232, 130), neon),
		p("Block", Vector3.new(1.4, 3, 0.3), CFrame.new(0, 6.4, 0), rgb(220, 50, 40), plastic),
		p("Cylinder", Vector3.new(0.8, 4, 4), CFrame.new(0, 0.4, 0), rgb(150, 158, 172), metalM),
	}
end
PlanetStage.designs = designs

return PlanetStage
