--!strict
-- 第3弾 Phase C：ステージ5「惑星・宇宙基地」の建物・収集物・置き場所。
-- 主役は奥にそびえる「星」：岩のかけらを積み上げた惑星。下の溶岩コア（爆発物）を壊すと下の層が吹き飛び、上の層が崩れ落ちて星そのものが壊れる。
-- 手前から中ほどに、燃料タンク（誘爆）、左右 2 基のロケット、居住ドーム、レーダー塔、隕石の山、結晶の隕石。奥行きは他のステージの 2 倍。
-- 大きな爆発の連鎖で 100 万点超えを狙う、通常ステージの集大成。見た目は AI 生成メッシュ（判定は透明な箱）。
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
local VALUE_SCALE = 3.0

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

-- AI 生成メッシュ（Studio の generate_mesh で作成。meshId と textureId の数字）を、host の子の飾りとして置く
type MeshAsset = { mesh: number, texture: number, native: Vector3 }
local MESH: { [string]: MeshAsset } = {
	Crust = { mesh = 115005389135035, texture = 107259639232603, native = Vector3.new(18.09, 18, 17.45) }, -- 赤茶の岩盤（溶岩のひび）
	Core = { mesh = 118047888132201, texture = 104674741301006, native = Vector3.new(19.78, 19.77, 20) }, -- 黄金のコア
	Rocket = { mesh = 124643416764803, texture = 138930052189914, native = Vector3.new(13.9, 23.19, 14) },
	Tank = { mesh = 119592635824877, texture = 74773940093919, native = Vector3.new(10.13, 24, 9.81) },
	Dome = { mesh = 122312788890322, texture = 134994175482628, native = Vector3.new(29.25, 24, 32) },
	Radar = { mesh = 116995376669781, texture = 74329011520744, native = Vector3.new(17.63, 35.33, 14) },
	Meteor = { mesh = 85227525177256, texture = 126249740682748, native = Vector3.new(19.39, 20, 18.04) }, -- 灰色の隕石（溶岩のひび）
	Crystal = { mesh = 102489729529612, texture = 96530812132904, native = Vector3.new(11.22, 22, 11.31) }, -- 青い結晶の隕石
	Planet = { mesh = 137841722417073, texture = 89454370989240, native = Vector3.new(59.85, 60, 59.9) }, -- 壊す前の星（一枚のなめらかな球）：青い星
	PlanetB = { mesh = 129393008006340, texture = 116168778471932, native = Vector3.new(59.95, 59.96, 60) }, -- 土星のような縞模様の星
	Pad = { mesh = 129516245243174, texture = 139488263966723, native = Vector3.new(15.17, 2, 15.23) }, -- 建物の土台の台（縁が青く光る）
	Cradle = { mesh = 131474905888044, texture = 98465679640226, native = Vector3.new(14.93, 2, 14.69) }, -- 星の丸い台座
	Gantry = { mesh = 104744765319008, texture = 103483427264535, native = Vector3.new(10, 16.61, 3.95) }, -- ロケットの足場塔
	Beacon = { mesh = 107656456107124, texture = 104358128872129, native = Vector3.new(5.76, 7, 4.67) }, -- 青いエネルギーの玉
	Magma = { mesh = 87152356515883, texture = 111102039797667, native = Vector3.new(23.85, 23.15, 24) }, -- 溶岩の玉
	Ring = { mesh = 139973512318145, texture = 117519106031978, native = Vector3.new(3.77, 3, 3.77) }, -- 土星の環（平らにつぶして使う）
}

local function meshDecor(b: BuildingSpec, host: string, name: string, asset: MeshAsset, size: Vector3, cf: CFrame)
	StageKit.addDecor(b, host, name, "Block", size, cf, C.White, nil, nil, nil, { meshId = `rbxassetid://{asset.mesh}`, textureId = `rbxassetid://{asset.texture}` })
end

-- 見えない当たり判定の箱にする（見た目はメッシュ）
local function hidden(o: Opts): Opts
	o.transparency = 1
	return o
end

-- 崩れるときに、かけらと砂煙になる（クライアントの演出。chunks はかけらの数）
local function shatter(o: Opts, chunks: number): Opts
	local attrs: { [string]: any } = o.attributes or {}
	attrs[Config.Attributes.Shatter] = chunks
	o.attributes = attrs
	return o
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

-- 建物の土台の飾り：AI メッシュの金属の台（縁が青く光る）
local function addPad(b: BuildingSpec, w: number, d: number)
	meshDecor(b, "Base", "PadPlate", MESH.Pad, Vector3.new(w + 4, 1.6, d + 4), CFrame.new(0, 0.8, 0))
end

-- ============================================================
-- 星（惑星）：最初はなめらかな球に見える。中身は岩のかけらを 6 段に積んだ直径約 110 の球で、下の段の中に爆発する溶岩コア、中心に黄金のコア（黄金ターゲット）。
-- いちばん下の岩がひとつでも壊れると外殻（Shell）が割れて中身が現れる。
-- 各かけらは下の段の近い 2 個に支えられ、支えが全部なくなると落ちる。下から順に崩れて、星が壊れる
-- ============================================================
-- 段ごとの { 中心の高さ, かけらを並べる円の半径, 個数 }
local LAYERS = {
	{ y = 9, ring = 24, count = 8 },
	{ y = 26, ring = 39, count = 13 },
	{ y = 43, ring = 45, count = 15 },
	{ y = 60, ring = 45, count = 15 },
	{ y = 77, ring = 37, count = 12 },
	{ y = 94, ring = 21, count = 7 },
}

-- id・位置・大きさの倍率 s（1 で直径約 130）・外殻の見た目・環の見た目（なければ環なし）・溶岩コアの爆発の半径（s 倍する前）
local function planetSpec(id: string, x: number, z: number, s: number, shell: MeshAsset, ring: MeshAsset?, magmaBlast: number): BuildingSpec
	local b = newPlanetBuilding(id, "Planet", x, z, Vector3.new(120, 1, 120) * s)
	-- 溶岩コア：下の段の内側。壊れると大爆発して下の段を吹き飛ばす
	put(b, "Magma", "Explosive", "Ball", Vector3.one * 24 * s, Vector3.new(0, 12 * s, 0), { "Base" }, blast(magmaBlast * s, hidden({ color = C.Orange, baseValue = 6000, catalogId = "MagmaCore" })))
	meshDecor(b, "Magma", "MagmaMesh", MESH.Magma, Vector3.one * 25 * s, CFrame.new(0, 12 * s, 0))
	table.insert(b.lights, { attachTo = "Magma", color = C.Orange, range = 60 * s, brightness = 2 })
	-- 黄金のコア（黄金ターゲット）：星の中心。溶岩コアが壊れると落ちる
	put(b, "Core", "HighValue", "Ball", Vector3.one * 28 * s, Vector3.new(0, 52 * s, 0), { "Magma" }, hidden({ color = C.Gold, baseValue = 12000, minSupports = 1, attributes = { GoldenTarget = true } }))
	meshDecor(b, "Core", "CoreMesh", MESH.Core, Vector3.one * 32 * s, CFrame.new(0, 52 * s, 0))
	table.insert(b.lights, { attachTo = "Core", color = C.Gold, range = 60 * s, brightness = 2 })
	b.aura = { "Core" }

	local below: { { name: string, pos: Vector3 } } = {}
	for layerIndex, layer in LAYERS do
		local current: { { name: string, pos: Vector3 } } = {}
		for i = 0, layer.count - 1 do
			local angle = (i + (layerIndex % 2) * 0.5) / layer.count * 2 * math.pi
			local pos = Vector3.new(math.sin(angle) * layer.ring, layer.y, math.cos(angle) * layer.ring) * s
			local name = `Rock{layerIndex}_{i}`
			-- 支え：下の段の、近いもの 2 個（いちばん下は地面）
			local weldTo: { string } = { "Base" }
			if layerIndex > 1 then
				local sorted = table.clone(below)
				table.sort(sorted, function(p, q)
					return (p.pos - pos).Magnitude < (q.pos - pos).Magnitude
				end)
				weldTo = { sorted[1].name, sorted[2].name }
			end
			local chunkValue = 700 + layerIndex * 100
			put(b, name, "Fragile", "Block", Vector3.new(13, 16, 13) * s, pos, weldTo, shatter(hidden(heavy(chunkValue, 1)), 0)) -- 0：岩のメッシュは消さず、そのまま落として積もらせる
			-- 見た目：溶岩のひびが走る岩盤。向きを少しずつ変える
			local tilt = CFrame.Angles(0, angle, 0) * CFrame.Angles(math.rad((i * 37) % 40 - 20), 0, math.rad((i * 53) % 40 - 20))
			meshDecor(b, name, `{name}Mesh`, MESH.Crust, Vector3.one * 23 * s, CFrame.new(pos) * tilt)
			table.insert(current, { name = name, pos = pos })
		end
		below = current
	end
	-- 北極のかけら
	put(b, "Pole", "Fragile", "Block", Vector3.new(16, 14, 16) * s, Vector3.new(0, 108 * s, 0), { below[1].name, below[4].name }, shatter(hidden(heavy(2000, 1)), 0))
	meshDecor(b, "Pole", "PoleMesh", MESH.Crust, Vector3.one * 28 * s, CFrame.new(0, 105 * s, 0))
	-- 外殻：星全体を覆うなめらかな球の見た目。判定は北極の上の透明な板で、いちばん下の段の岩がすべて揃っている間だけ支えられる
	local bottom: { string } = {}
	for i = 0, LAYERS[1].count - 1 do
		table.insert(bottom, `Rock1_{i}`)
	end
	put(b, "Shell", "Normal", "Block", Vector3.new(44, 6, 44) * s, Vector3.new(0, 122 * s, 0), bottom, shatter(hidden(heavy(3000, #bottom, { attributes = { ShatterVolume = "ShellMesh", ShatterChunk = 0.9, ShatterColor = if ring then Color3.fromRGB(214, 160, 100) else Color3.fromRGB(70, 120, 200) } })), 45))
	meshDecor(b, "Shell", "ShellMesh", shell, Vector3.one * 132 * s, CFrame.new(0, 54 * s, 0)) -- 下は地面に少し埋めて、いちばん下の岩がはみ出さないようにする
	-- 環（AI メッシュ）：外殻に付けるので、外殻が割れると一緒に消える。外殻の外側に見えるのは環の外側の帯
	if ring then
		meshDecor(b, "Shell", "RingMesh", ring, Vector3.new(174, 2.8, 174) * s, CFrame.new(0, 54 * s, 0) * CFrame.Angles(math.rad(-18), 0, math.rad(12)))
	end
	meshDecor(b, "Base", "PlanetCradle", MESH.Cradle, Vector3.new(94, 1.6, 94) * s, CFrame.new(0, 0.8, 0))
	return b
end

-- ============================================================
-- 発射台のロケット：下段のブースター（爆発物）が壊れると爆発して、上段・先端が崩れる
-- ============================================================
local function rocketSpec(id: string, x: number): BuildingSpec
	local b = newPlanetBuilding(id, "Rocket", x, -215, Vector3.new(40, 1, 40))
	put(b, "Pad", "Normal", "Block", Vector3.new(30, 3, 30), Vector3.new(0, 1.5, 0), { "Base" }, hidden(heavy(1800, 1, { color = C.SteelDark })))
	put(b, "Booster", "Explosive", "Cylinder", Vector3.new(34, 13, 13), Vector3.new(0, 3 + 17, 0), { "Pad" }, shatter(blast(60, hidden({ color = C.White, minSupports = 1, baseValue = 9000, catalogId = "RocketBooster" })), 14))
	put(b, "Upper", "Normal", "Cylinder", Vector3.new(24, 11, 11), Vector3.new(0, 3 + 34 + 12, 0), { "Booster" }, shatter(hidden(heavy(7000, 1)), 8))
	meshDecor(b, "Booster", "RocketMesh", MESH.Rocket, Vector3.new(27, 62, 27), CFrame.new(0, 3 + 31, 0))
	table.insert(b.lights, { attachTo = "Booster", color = C.Orange, range = 40, brightness = 0.9 })
	for _, side in { -1, 1 } do
		local name = `Gantry{side}`
		put(b, name, "Fragile", "Block", Vector3.new(4, 56, 4), Vector3.new(side * 18, 28, 0), { "Base" }, shatter(hidden(metal(1800, { color = C.Orange })), 6))
		-- 見た目：AI メッシュの足場塔（腕はロケット側へ向ける）
		meshDecor(b, name, `{name}Mesh`, MESH.Gantry, Vector3.new(11, 58, 6), CFrame.new(side * 17, 29, 0) * CFrame.Angles(0, if side > 0 then math.pi else 0, 0))
	end
	addPad(b, 30, 30)
	return b
end

-- ============================================================
-- 燃料タンクの群れ：2 × 2 の大きなタンク（爆発物）。ひとつ壊れると次々に誘爆する
-- ============================================================
local function tankFarmSpec(id: string, x: number, z: number): BuildingSpec
	local b = newPlanetBuilding(id, "FuelTank", x, z, Vector3.new(40, 1, 40))
	local n = 0
	for _, tx in { -10, 10 } do
		for _, tz in { -10, 10 } do
			n += 1
			local name = `Tank{n}`
			put(b, name, "Explosive", "Cylinder", Vector3.new(26, 12, 12), Vector3.new(tx, 13, tz), { "Base" }, shatter(blast(50, hidden({ color = C.Steel, baseValue = 3000, catalogId = "FuelTank" })), 8))
			meshDecor(b, name, `{name}Mesh`, MESH.Tank, Vector3.new(12.6, 30, 12.2), CFrame.new(tx, 15, tz))
		end
	end
	table.insert(b.lights, { attachTo = "Tank1", color = C.Orange, range = 26, brightness = 0.6 })
	addPad(b, 40, 40)
	return b
end

-- ============================================================
-- 居住ドーム：壊れやすいドームの建物。てっぺんにエネルギーコア（高得点）
-- ============================================================
local function domeSpec(id: string, x: number, z: number): BuildingSpec
	local b = newPlanetBuilding(id, "Dome", x, z, Vector3.new(40, 1, 40))
	put(b, "Dome", "Fragile", "Block", Vector3.new(30, 24, 30), Vector3.new(0, 12, 0), { "Base" }, shatter(hidden({ color = C.Glass, baseValue = 3600 }), 12))
	meshDecor(b, "Dome", "DomeMesh", MESH.Dome, Vector3.new(35, 29, 38), CFrame.new(0, 14.5, 0))
	put(b, "Beacon", "HighValue", "Ball", Vector3.one * 6, Vector3.new(0, 32, 0), { "Dome" }, hidden({ color = C.Cyan, baseValue = 5000, minSupports = 1 }))
	meshDecor(b, "Beacon", "BeaconMesh", MESH.Beacon, Vector3.new(6.6, 8, 5.4), CFrame.new(0, 32, 0))
	table.insert(b.lights, { attachTo = "Beacon", color = C.Cyan, range = 30, brightness = 1 })
	addPad(b, 40, 40)
	return b
end

-- ============================================================
-- レーダー塔：鉄塔とアンテナ皿
-- ============================================================
local function radarSpec(id: string, x: number, z: number): BuildingSpec
	local b = newPlanetBuilding(id, "Radar", x, z, Vector3.new(18, 1, 18))
	put(b, "Mast", "Fragile", "Block", Vector3.new(10, 42, 10), Vector3.new(0, 21, 0), { "Base" }, shatter(hidden(metal(4800)), 10))
	meshDecor(b, "Mast", "RadarMesh", MESH.Radar, Vector3.new(22, 44, 17.5), CFrame.new(0, 22, 0))
	addPad(b, 18, 18)
	return b
end

-- ============================================================
-- 隕石：灰色の大きな隕石を 2 段に積んだ山。上の隕石は下の隕石に支えられ、下が壊れると崩れ落ちる。いちばん上に収集物が載る
-- ============================================================
local function meteorSpec(id: string, x: number, z: number, yaw: number): BuildingSpec
	local b = newPlanetBuilding(id, "Meteor", x, z, Vector3.new(30, 1, 30), yaw)
	put(b, "M1", "Fragile", "Block", Vector3.new(21, 18, 20), Vector3.new(0, 9, 0), { "Base" }, shatter(hidden({ color = C.SteelDark, baseValue = 2400, minSupports = 1 }), 10))
	meshDecor(b, "M1", "M1Mesh", MESH.Meteor, MESH.Meteor.native * 1.25, CFrame.new(0, 10.5, 0) * CFrame.Angles(0, math.rad(40), 0))
	put(b, "M2", "Fragile", "Block", Vector3.new(15, 13, 14), Vector3.new(0, 24.5, 0), { "M1" }, shatter(hidden({ color = C.SteelDark, baseValue = 2000, minSupports = 1 }), 8))
	meshDecor(b, "M2", "M2Mesh", MESH.Meteor, MESH.Meteor.native * 0.9, CFrame.new(0, 25, 0) * CFrame.Angles(0, math.rad(-70), math.rad(8)))
	return b
end

-- 隕石の原っぱ：隕石 2 個と、青い結晶の隕石 3 本
local function meteorFieldSpec(id: string, x: number, z: number): BuildingSpec
	local b = newPlanetBuilding(id, "Meteor", x, z, Vector3.new(40, 1, 24))
	for k, px in { -13, 13 } do
		local name = `Meteor{k}`
		put(b, name, "Fragile", "Block", Vector3.new(17, 15, 16), Vector3.new(px, 7.5, 0), { "Base" }, shatter(hidden({ color = C.SteelDark, baseValue = 2200 }), 9))
		meshDecor(b, name, `{name}Mesh`, MESH.Meteor, MESH.Meteor.native * 1.0, CFrame.new(px, 8.5, 0) * CFrame.Angles(0, math.rad(k * 80), 0))
	end
	for k, cx in { -4, 3, 9 } do
		local name = `Crystal{k}`
		local cz = (k - 2) * 6
		put(b, name, "Fragile", "Block", Vector3.new(8, 22, 8), Vector3.new(cx, 11, cz), { "Base" }, shatter(hidden({ color = C.Cyan, baseValue = 2600 }), 6))
		meshDecor(b, name, `{name}Mesh`, MESH.Crystal, MESH.Crystal.native * (0.85 + k * 0.1), CFrame.new(cx, 11, cz))
	end
	return b
end

-- ============================================================
-- 配置・収集物
-- ============================================================
local PlanetStage = {}

function PlanetStage.layout(): { BuildingSpec }
	return {
		planetSpec("Planet", -60, -375, 0.85, MESH.Planet, nil, 14),
		planetSpec("PlanetB", 60, -375, 0.85, MESH.PlanetB, MESH.Ring, 14),
		rocketSpec("RocketL", -55),
		rocketSpec("RocketR", 55),
		tankFarmSpec("TankFarmL", -50, -130),
		tankFarmSpec("TankFarmR", 50, -130),
		meteorFieldSpec("MeteorFieldBackL", -95, -318),
		meteorFieldSpec("MeteorFieldBackR", 95, -318),
		domeSpec("DomeL", -98, -220),
		domeSpec("DomeR", 98, -220),
		radarSpec("RadarL", -52, -270),
		radarSpec("RadarR", 52, -270),
		meteorSpec("MeteorL", -26, -160, 0),
		meteorSpec("MeteorR", 26, -160, 90),
		meteorFieldSpec("MeteorFieldL", -100, -140),
		meteorFieldSpec("MeteorFieldR", 100, -140),
		meteorSpec("MeteorCenter", 0, -310, 45),
		meteorSpec("MeteorBackL", -100, -262, 30),
		meteorSpec("MeteorBackR", 100, -262, 120),
	}
end

local spots: { CollectibleSpot } = {
	{ x = 110, z = -440, kind = "Corner" },
	{ x = -110, z = -440, kind = "Corner" },
	{ x = 110, z = -100, kind = "Corner" },
	{ x = -110, z = -100, kind = "Corner" },
	{ x = 0, z = -180, kind = "Inside" }, -- 2 基のロケットの間
	{ x = 0, z = -425, kind = "Inside" }, -- 星の裏側
	{ x = -72, z = -252, kind = "Inside" }, -- 左のロケットの奥
	{ x = -50, z = -130, kind = "Inside" }, -- 左のタンクの間
	{ x = 50, z = -130, kind = "Inside" }, -- 右のタンクの間
	{ x = -26, z = -160, kind = "High", host = { building = "MeteorL", part = "M2" } },
	{ x = 26, z = -160, kind = "High", host = { building = "MeteorR", part = "M2" } },
}
PlanetStage.spots = spots

local designs: { [string]: { CollectiblePart } } = {}
do
	-- AI 生成メッシュ。native = 生成された元の寸法、height = ゲーム内の高さ。足元の中心が原点
	local function mesh(meshId: number, textureId: number, native: Vector3, height: number): { CollectiblePart }
		local size = native * (height / native.Y)
		return {
			{
				shape = "Block",
				size = size,
				cf = CFrame.new(0, size.Y / 2, 0),
				color = Color3.new(1, 1, 1),
				meshId = `rbxassetid://{meshId}`,
				textureId = `rbxassetid://{textureId}`,
			},
		}
	end
	designs.AstroHelmet = mesh(108104700594466, 97958890079511, Vector3.new(4.27, 4, 4.12), 5)
	designs.MoonRock = mesh(81368014462779, 77824014015351, Vector3.new(5.28, 4, 5.17), 4.4)
	designs.MiniSatellite = mesh(119465909994548, 84958329442720, Vector3.new(4.01, 4.06, 4), 5)
	designs.GreenAlien = mesh(119847808754614, 110566963844226, Vector3.new(5.33, 5.95, 4), 6)
	designs.EnergyCore = mesh(80986421309086, 85706049098881, Vector3.new(4, 6.66, 4), 6)
	designs.MiniRover = mesh(125411584518548, 91505062874592, Vector3.new(4, 5.19, 4.53), 5)
	designs.StarChart = mesh(97984331543566, 84284635376790, Vector3.new(4, 4.61, 4), 5.6)
	designs.GoldMedal = mesh(126629784773325, 139178721275494, Vector3.new(4, 6.44, 4.34), 6)
end
PlanetStage.designs = designs

return PlanetStage
