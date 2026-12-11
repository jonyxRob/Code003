--!strict
-- 第3弾 Phase B：ステージ4「古代神殿・巨大像」の建物・収集物・置き場所。
-- 爆発物はなし。巨大スフィンクスの脚と胸の封印石を壊すと頭が前へ崩れ落ち、奥の坂道の大岩が転がって巨像の脇を打つ。
-- 寸法はすべて最終的な stud（建物ごとの倍率 scale = 1。城・美術館と同じ）。建物原点は地面の上、yaw は Y 軸回り（度）。
-- 建物の +Z が発射ライン側（プレイヤーのいる側）。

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

-- 点数の調整用：このステージの基本価値（baseValue）すべてに掛ける倍率
local VALUE_SCALE = 1.8
-- 巨像（スフィンクス）だけの追加倍率（このステージの主役。倒すと大きく加点）
local SPHINX_BOOST = 3.0

local function rgb(r: number, g: number, b: number): Color3
	return Color3.fromRGB(r, g, b)
end

local C = {
	Sandstone = rgb(210, 178, 124), -- 砂岩
	SandstoneLight = rgb(228, 202, 150),
	SandstoneDark = rgb(160, 128, 88),
	Base = rgb(176, 146, 100), -- 土台
	Gold = rgb(255, 205, 60),
	Lapis = rgb(40, 88, 170), -- 青（ネメス頭巾の縞・ラピスラズリ）
	Turquoise = rgb(70, 190, 185),
	Black = rgb(30, 28, 32),
	Brown = rgb(104, 76, 48),
	Fire = rgb(255, 150, 50),
	Red = rgb(190, 50, 40),
	White = rgb(245, 240, 228),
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
}

local function newTempleBuilding(id: string, catalogId: string, x: number, z: number, baseSize: Vector3, yaw: number?): BuildingSpec
	local b = StageKit.newBuilding(id, catalogId, Vector2.new(x / WORLD, z / WORLD), baseSize, yaw)
	b.scale = 1
	return b
end

local function putPart(b: BuildingSpec, name: string, kind: DestructibleKind, shape: ShapeName, size: Vector3, offset: Vector3, weldTo: { string }, o: Opts?)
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
	})
end

local function put(b: BuildingSpec, name: string, kind: DestructibleKind, shape: ShapeName, size: Vector3, offset: Vector3, weldTo: { string }, o: Opts?)
	putPart(b, name, kind, shape, size, offset, weldTo, o)
end

-- 壊れやすい砂岩（柱・脚・石垣など）
local function stone(baseValue: number, extra: Opts?): Opts
	local o: Opts = extra or {}
	o.color = o.color or C.Sandstone
	o.material = Enum.Material.Sandstone
	o.baseValue = o.baseValue or baseValue
	return o
end

-- 重い石（天井石板・巨像の胴など。破片になっても他を巻き込まない IgnoreDebris）
local function heavy(baseValue: number, minSupports: number?, extra: Opts?): Opts
	local o: Opts = extra or {}
	o.color = o.color or C.SandstoneLight
	o.material = Enum.Material.Sandstone
	o.baseValue = o.baseValue or baseValue
	o.minSupports = minSupports
	local attrs: { [string]: any } = o.attributes or {}
	attrs[IGNORE_DEBRIS] = true
	o.attributes = attrs
	return o
end

local function decor(b: BuildingSpec, host: string, name: string, shape: ShapeName, size: Vector3, cf: CFrame, color: Color3, material: Enum.Material?, transparency: number?, solid: boolean?, mesh: { meshId: string, textureId: string?, noFlip: boolean? }?)
	StageKit.addDecor(b, host, name, shape, size, cf, color, material, transparency, solid, mesh)
end

-- 建物の土台の飾り：砂岩の台と段
-- AI 生成メッシュ（Studio の generate_mesh で作成）。元の寸法 native を targetHeight（または size 指定）に合わせて、host の子として置く
local function meshDecor(b: BuildingSpec, host: string, name: string, meshId: number, textureId: number, size: Vector3, cf: CFrame, noFlip: boolean?)
	decor(b, host, name, "Block", size, cf, Color3.new(1, 1, 1), nil, nil, nil, { meshId = `rbxassetid://{meshId}`, textureId = `rbxassetid://{textureId}`, noFlip = noFlip })
end

local function addPlatform(b: BuildingSpec, w: number, d: number)
	decor(b, "Base", "Platform", "Block", Vector3.new(w + 4, 0.8, d + 4), CFrame.new(0, 0.4, 0), C.Base, Enum.Material.Sandstone)
	decor(b, "Base", "PlatformStep", "Block", Vector3.new(w + 1.6, 1.4, d + 1.6), CFrame.new(0, 0.7, 0), C.SandstoneDark, Enum.Material.Sandstone)
end

-- ============================================================
-- 巨大スフィンクス：前脚2本と胸の封印石が胸を支える。胸が落ちると胴・首・頭が崩れ、頭頂の太陽円盤が黄金ターゲット
-- ============================================================
local TEMPLE_SCALE = 1.5 -- 神殿の大きさの倍率
local OBELISK_SCALE = 1.5 -- オベリスクの大きさの倍率
local SPHINX = { X = 0, Z = -190 }

local function sphinxSpec(): BuildingSpec
	local b = newTempleBuilding("Sphinx", "Sphinx", SPHINX.X, SPHINX.Z, Vector3.new(56, 1, 92))
	-- 巨像のパーツの基本価値には SPHINX_BOOST を掛ける
	local function put(b2: BuildingSpec, name: string, kind: DestructibleKind, shape: ShapeName, size: Vector3, offset: Vector3, weldTo: { string }, o: Opts?)
		local opts: Opts = o or {}
		if opts.baseValue then
			opts.baseValue *= SPHINX_BOOST
		end
		putPart(b2, name, kind, shape, size, offset, weldTo, opts)
	end
	local function hidden(o: Opts): Opts
		o.transparency = 1
		return o
	end

	-- 判定用の箱どうしは重ならないように置く（重なったまま別々の物体になると、崩れた瞬間にはじき飛ばされる）：
	-- 前脚 y 0〜22・尻 y 0〜24 → 胸 y 22〜49 → 頭 y 49〜71 → 円盤 y 74〜90、胴は尻の上 y 25〜38（見た目はメッシュ）
	-- 巨像は AI 生成の石像（スフィンクス）を 5 つに分けたメッシュを組み立てたもの（元の寸法の 6 倍）。
	-- 判定用の透明な箱が、それぞれのメッシュに溶接される。メッシュの座標は、元の像の中心（足元）からの相対位置×6
	local SPHINX_TEX = 95102878250710
	-- 前脚（爪の先は前 +Z）と封印石、後ろ脚（尻）
	for _, side in { -1, 1 } do
		put(b, `ForeLeg{side}`, "Fragile", "Block", Vector3.new(19, 22, 46), Vector3.new(side * 10.5, 11, 18), { "Base", "Chest" }, hidden(stone(1800, { attributes = { [Config.Attributes.Shatter] = 10 } })))
		put(b, `Haunch{side}`, "Fragile", "Block", Vector3.new(14, 24, 18), Vector3.new(side * 19, 12, -31), { "Base", "Torso" }, hidden(stone(1500)))
	end
	meshDecor(b, "ForeLeg1", "LegMesh1", 90283245248217, SPHINX_TEX, Vector3.new(19.3, 21.7, 46.3), CFrame.new(10.4, 10.9, 18.1), true)
	meshDecor(b, "ForeLeg-1", "LegMesh-1", 85987465082018, SPHINX_TEX, Vector3.new(18.9, 21.9, 45.8), CFrame.new(-10.6, 11, 18.4), true)
	-- 封印石：前脚の先に立つ黄金の石碑
	put(b, "Seal", "HighValue", "Block", Vector3.new(12, 16, 5), Vector3.new(0, 8, 45), { "Base", "Chest" }, { color = C.Gold, material = Enum.Material.Metal, baseValue = 3000 })
	for k = 0, 2 do
		decor(b, "Seal", `SealGlyph{k}`, "Block", Vector3.new(8 - k * 1.5, 1.4, 0.5), CFrame.new(0, 4 + k * 4, 47.8), C.Turquoise, Enum.Material.Neon)
	end
	table.insert(b.lights, { attachTo = "Seal", color = C.Fire, range = 34, brightness = 0.8 })

	-- 胸（前脚2本と封印石のうち2つが壊れると落ちる）、胴（尻2つと胸）
	put(b, "Chest", "Normal", "Block", Vector3.new(39, 27, 36), Vector3.new(0, 35.5, -3), { "ForeLeg-1", "ForeLeg1", "Seal" }, hidden(heavy(4000, 2, { attributes = { [Config.Attributes.Shatter] = 24 } })))
	meshDecor(b, "Chest", "ChestMesh", 95241190750224, SPHINX_TEX, Vector3.new(39.2, 47.6, 40), CFrame.new(0, 26.6, -3.1), true)
	put(b, "Torso", "Normal", "Block", Vector3.new(50, 13, 19), Vector3.new(0, 31.5, -31.5), { "Haunch-1", "Haunch1", "Chest" }, hidden(heavy(5000, 3, { attributes = { [Config.Attributes.Shatter] = 24 } })))
	meshDecor(b, "Torso", "RearMesh", 102510098726951, SPHINX_TEX, Vector3.new(51.9, 37.6, 23.9), CFrame.new(0, 21.5, -29.4), true)
	-- 頭：胸が落ちると前へ崩れ落ちる
	put(b, "Head", "Normal", "Block", Vector3.new(36, 22, 28), Vector3.new(0, 60, 3), { "Chest" }, hidden(heavy(6000, 1, { color = C.Sandstone, attributes = { [Config.Attributes.Shatter] = 24 } })))
	meshDecor(b, "Head", "HeadMesh", 135792483238767, SPHINX_TEX, Vector3.new(42.2, 35.8, 30.4), CFrame.new(0, 54.1, 2.8), true)
	-- 頭頂の太陽円盤（黄金ターゲット）
	put(b, "Disc", "HighValue", "CylinderZ", Vector3.new(2.4, 16, 16), Vector3.new(0, 82, 3), { "Head" }, {
		color = C.Gold,
		material = Enum.Material.Neon,
		baseValue = 6000,
		minSupports = 1,
		attributes = { GoldenTarget = true },
	})
	for k = 0, 11 do
		local a = math.rad(k * 30)
		decor(b, "Disc", `DiscRay{k}`, "Block", Vector3.new(1, 4.5, 1), CFrame.new(0, 82, 3) * CFrame.Angles(0, 0, a) * CFrame.new(0, 10.5, 0), C.Gold, Enum.Material.Neon)
	end
	table.insert(b.lights, { attachTo = "Disc", color = C.Gold, range = 40, brightness = 1 })
	b.aura = { "Disc" }
	addPlatform(b, 56, 92)
	return b
end

-- ============================================================
-- 左右の神殿：列柱（壊れやすい砂岩）と重い天井石板。奥に壁、中に宝の台座
-- ============================================================
local function templeSpec(id: string, x: number): BuildingSpec
	local b = newTempleBuilding(id, "Temple", x, -150, Vector3.new(44, 1, 56))
	b.scale = TEMPLE_SCALE -- 建物ぜんたいを大きくする（寸法・飾り・明かりの範囲）
	local colH = 22
	local cols: { string } = {}
	for _, cx in { -14, 14 } do
		for _, cz in { -20, -7, 7, 20 } do
			local name = `Col_{cx}_{cz}`
			put(b, name, "Fragile", "Cylinder", Vector3.new(colH, 4.4, 4.4), Vector3.new(cx, colH / 2, cz), { "Base", "Roof" }, stone(1100, { transparency = 1 }))
			-- AI 生成メッシュの柱（頭の飾りと足も含む）
			meshDecor(b, name, `{name}Mesh`, 110159856832547, 76527735308493, Vector3.new(5.6, colH, 5.6), CFrame.new(cx, colH / 2, cz))
			-- 柱の頭と足（飾り）
			table.insert(cols, name)
		end
	end
	put(b, "BackWall", "Fragile", "Block", Vector3.new(30, colH - 2, 2.4), Vector3.new(0, (colH - 2) / 2, -25), { "Base", "Roof" }, stone(1500, { color = C.SandstoneLight }))
	for k = 0, 2 do
		decor(b, "BackWall", `BackGlyph{k}`, "Block", Vector3.new(4, 5, 0.4), CFrame.new(-8 + k * 8, 11, -23.7), C.Brown, Enum.Material.Slate)
		decor(b, "BackWall", `BackGlyphGold{k}`, "Block", Vector3.new(1.2, 2.6, 0.5), CFrame.new(-8 + k * 8, 11, -23.5), C.Gold, Enum.Material.Neon)
	end
	local roofColumns = table.clone(cols)
	table.insert(roofColumns, "BackWall")
	put(b, "Roof", "Normal", "Block", Vector3.new(40, 3, 54), Vector3.new(0, colH + 1.5, 0), roofColumns, heavy(3200, 5))
	-- 屋根の飾り：縁の帯、正面の三角の飾り（段）
	decor(b, "Roof", "RoofTrim", "Block", Vector3.new(41.6, 1, 55.6), CFrame.new(0, colH + 3.4, 0), C.Gold, Enum.Material.Metal)
	decor(b, "Roof", "RoofStep", "Block", Vector3.new(30, 2, 44), CFrame.new(0, colH + 4.4, 0), C.SandstoneLight, Enum.Material.Sandstone)
	decor(b, "Roof", "RoofTop", "Block", Vector3.new(20, 2, 32), CFrame.new(0, colH + 6.4, 0), C.SandstoneDark, Enum.Material.Sandstone)
	for _, side in { -1, 1 } do
		decor(b, "Roof", `Acroterion{side}`, "Block", Vector3.new(2.4, 4, 2.4), CFrame.new(side * 19, colH + 5, 26), C.Gold, Enum.Material.Metal)
	end
	-- 中の宝：台座の上の黄金の像
	put(b, "Pedestal", "Normal", "Block", Vector3.new(7, 3.2, 7), Vector3.new(0, 1.6, -4), { "Base" }, stone(900, { color = C.SandstoneLight }))
	put(b, "Idol", "HighValue", "Ball", Vector3.one * 3.8, Vector3.new(0, 3.2 + 2.3, -4), { "Pedestal" }, { color = C.Gold, material = Enum.Material.Neon, transparency = 1, baseValue = 5600 })
	meshDecor(b, "Idol", "IdolMesh", 118951222449302, 95619552482481, Vector3.new(2.7, 7.7, 2.35), CFrame.new(0, 3.2 + 3.85, -4))
	table.insert(b.lights, { attachTo = "Roof", color = C.Fire, range = 30, brightness = 0.7 })
	-- 柱廊の前の松明
	for _, side in { -1, 1 } do
		decor(b, "Base", `Brazier{side}`, "Cylinder", Vector3.new(3.4, 4, 4), CFrame.new(side * 20, 2.5, 29), C.Brown, Enum.Material.Metal)
		decor(b, "Base", `Flame{side}`, "Ball", Vector3.one * 3.2, CFrame.new(side * 20, 5.2, 29), C.Fire, Enum.Material.Neon)
	end
	addPlatform(b, 44, 56)
	return b
end

-- ============================================================
-- 坂道の罠：斜面の途中の楔（光る留め具）が大岩2個をせき止める。楔が壊れると岩が転がり、巨像の脇を打つ
-- ============================================================
local function boulderTrapSpec(id: string, x: number, yaw: number): BuildingSpec
	local b = newTempleBuilding(id, "BoulderTrap", x, -205, Vector3.new(70, 1, 20), yaw)
	local low, rise, len, width = 18, 20, 60, 14 -- 斜面の低い端の高さ（弾の上端 16 より高く、弾は坂の下をくぐる）・高低差・長さ・幅
	local slope = rise / len
	local function surfaceAt(lx: number): number
		return low + (lx + len / 2) * slope
	end
	-- 脚（飾りだけ。弾は通り抜ける）と、坂（壊れない固い飾り。大岩だけが乗る）。くさび形：rotY = 90 で +X が高く −X（巨像の側）へ下がる
	for _, lx in { -22, 22 } do
		for _, lz in { -5.5, 5.5 } do
			decor(b, "Base", `Leg_{lx}_{lz}`, "Block", Vector3.new(3, low, 3), CFrame.new(lx, low / 2, lz), C.SandstoneDark, Enum.Material.Sandstone)
		end
	end
	decor(b, "Base", "Ramp", "Wedge", Vector3.new(width, rise, len), CFrame.new(0, low + rise / 2, 0) * CFrame.Angles(0, math.rad(90), 0), C.SandstoneLight, Enum.Material.Sandstone, nil, true)
	-- 留め具（楔）：床から立つ光る橙色の柱。上の部分が斜面の途中で大岩をせき止める。
	-- 弾が当たる高さにあるので、狙って壊すか、反射した弾を当てる。壊れると大岩が坂を転がり、巨像の脇を打つ
	local stopX = 6
	local stopTop = surfaceAt(stopX) + 9
	local stopHeight = stopTop - Config.FloorTopY
	put(b, "Stopper", "Fragile", "Block", Vector3.new(3, stopHeight, 12), Vector3.new(stopX, Config.FloorTopY + stopHeight / 2 - Config.FloorTopY, 0), { "Base" }, {
		color = C.Fire,
		material = Enum.Material.Neon,
		transparency = 0.1,
		baseValue = 1500,
	})
	table.insert(b.lights, { attachTo = "Stopper", color = C.Fire, range = 24, brightness = 1.2 })
	local cosA = 1 / math.sqrt(1 + slope * slope)
	for i = 1, 2 do
		local bx = stopX + 7 + (i - 1) * 11.2
		local name = `Boulder{i}`
		local radius = 5.5
		local center = Vector3.new(bx, surfaceAt(bx) + radius / cosA, 0)
		-- 留め具が壊れると支えが 0 になり、崩落して転がる破片になる（衝突で壊す）
		put(b, name, "Normal", "Ball", Vector3.one * (radius * 2), center, { "Stopper" }, stone(2400, { color = rgb(150, 126, 92), transparency = 1, minSupports = 1, attributes = { [Config.Attributes.ImpactMemory] = true } }))
		table.insert(b.ballast, { name = `{name}Core`, attachTo = name, size = Vector3.one * (radius * 1.1), offset = center, color = rgb(120, 98, 70) })
		meshDecor(b, name, `{name}Mesh`, 122746739239894, 82405438340484, Vector3.one * (radius * 2), CFrame.new(center))
	end
	-- 坂の側面の飾り（レリーフの帯）
	for _, side in { -1, 1 } do
		decor(b, "Base", `RampBand{side}`, "Block", Vector3.new(len, 1, 0.6), CFrame.new(0, low + rise / 2 + 1, side * (width / 2 + 0.2)) * CFrame.Angles(0, 0, math.atan2(rise, len)), C.Gold, Enum.Material.Metal)
	end
	return b
end

-- ============================================================
-- オベリスク：参道の脇に立つ細長い石柱（壊れやすい）。先端の金の飾りは柱の上に載る
-- ============================================================
local function obeliskSpec(id: string, x: number, z: number): BuildingSpec
	local b = newTempleBuilding(id, "Obelisk", x, z, Vector3.new(8, 1, 8))
	b.scale = OBELISK_SCALE
	local h = 34
	put(b, "Plinth", "Normal", "Block", Vector3.new(8, 2.4, 8), Vector3.new(0, 1.2, 0), { "Base" }, stone(700, { color = C.SandstoneDark }))
	put(b, "Shaft", "Fragile", "Block", Vector3.new(4.6, h, 4.6), Vector3.new(0, 2.4 + h / 2, 0), { "Plinth", "Cap" }, stone(2000, { color = C.SandstoneLight, transparency = 1 }))
	put(b, "Cap", "Normal", "Block", Vector3.new(3.2, 4.4, 3.2), Vector3.new(0, 2.4 + h + 2.2, 0), { "Shaft" }, { color = C.Gold, material = Enum.Material.Metal, transparency = 1, baseValue = 1600, minSupports = 1 })
	meshDecor(b, "Shaft", "ObeliskMesh", 71429400833067, 139939676127235, Vector3.new(5.6, h + 4.4, 5.6), CFrame.new(0, 2.4 + (h + 4.4) / 2, 0))
	return b
end

-- ============================================================
-- 配置・収集物
-- ============================================================
local TempleStage = {}

function TempleStage.layout(): { BuildingSpec }
	return {
		sphinxSpec(),
		templeSpec("TempleL", -72),
		templeSpec("TempleR", 72),
		boulderTrapSpec("TrapR", 84, 0),
		boulderTrapSpec("TrapL", -84, 180),
		obeliskSpec("ObeliskL1", -28, -100),
		obeliskSpec("ObeliskR1", 28, -100),
		obeliskSpec("ObeliskL2", -28, -135),
		obeliskSpec("ObeliskR2", 28, -135),
	}
end

local spots: { CollectibleSpot } = {
	{ x = 110, z = -250, kind = "Corner" },
	{ x = -110, z = -250, kind = "Corner" },
	{ x = 110, z = -100, kind = "Corner" },
	{ x = -110, z = -100, kind = "Corner" },
	{ x = 0, z = -172, kind = "Inside" }, -- 巨像の胸の下（封印石の裏）
	{ x = 0, z = -204, kind = "Inside" }, -- 巨像の胴の下
	{ x = -72, z = -142, kind = "Inside" }, -- 左の神殿の中
	{ x = 72, z = -142, kind = "Inside" }, -- 右の神殿の中
	{ x = -72, z = -150, kind = "High", host = { building = "TempleL", part = "Roof" } },
	{ x = 72, z = -150, kind = "High", host = { building = "TempleR", part = "Roof" } },
	{ x = 0, z = -202, kind = "High", host = { building = "Sphinx", part = "Torso" } }, -- 巨像の背中
}
TempleStage.spots = spots

local designs: { [string]: { CollectiblePart } } = {}
do
	local gold, black, lapis = rgb(255, 205, 50), rgb(28, 26, 30), rgb(40, 88, 170)
	local stone, metal, neon = rgb(205, 176, 126), Enum.Material.Metal, Enum.Material.Neon
	local sand = Enum.Material.Sandstone
	local turquoise = rgb(70, 190, 185)

	-- AI 生成メッシュ（Studio の generate_mesh で作成。native = 生成された元の寸法、height = ゲーム内の高さ）。
	-- 正面は +Z。足元の中心が原点。読み込みに失敗したら四角い箱で代用する（StageBuilder.newCollectibleVisual）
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
	designs.PharaohMask = mesh(106941266808758, 125894942034816, Vector3.new(4.775, 6.258, 4), 6)
	designs.Scarab = mesh(89756641481690, 75662860400746, Vector3.new(6.208, 5, 3.413), 4)
	designs.Ankh = mesh(91593963066975, 98302069799775, Vector3.new(2.927, 5.962, 1.5), 5.6)
	designs.Bastet = mesh(92975243107338, 103732612352803, Vector3.new(3.458, 7.399, 5), 6)
	designs.CanopicJar = mesh(100635371027203, 118509157930533, Vector3.new(5, 8.566, 4.959), 5.6)
	designs.HieroglyphTablet = mesh(91994705162118, 96886154366565, Vector3.new(6.429, 8.703, 1.5), 5.6)
	designs.SunAmulet = mesh(131441013148785, 119491749896395, Vector3.new(4.677, 4.364, 1.5), 4.6)
	designs.Armillary = mesh(89700802744314, 138126177180227, Vector3.new(5.394, 10, 5.285), 5.8)
end
TempleStage.designs = designs

return TempleStage
