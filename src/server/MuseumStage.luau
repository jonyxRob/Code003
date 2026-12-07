--!strict
-- 第3弾 Phase A：ステージ3「精密ガラス美術館」の建物・収集物・置き場所。
-- 爆発物はなし。ガラスの塔・ギャラリー・水晶玉のレール・シャンデリアを、反射と衝撃波と連鎖で崩す。
-- 寸法はすべて最終的な stud（建物ごとの倍率 scale = 1。城と同じ）。建物原点は地面の上、yaw は Y 軸回り（度）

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

local function rgb(r: number, g: number, b: number): Color3
	return Color3.fromRGB(r, g, b)
end

local C = {
	Glass = rgb(220, 230, 235), -- 空の青と被らない白に近い薄グレー
	Steel = rgb(45, 50, 58), -- 枠・柱：空とのコントラストを出す濃いチャコールグレー
	Plinth = rgb(70, 74, 82), -- 土台のコンクリート
	TrimWhite = rgb(255, 250, 235), -- 細く光るライン
	White = rgb(238, 240, 244),
	Marble = rgb(232, 232, 236),
	Concrete = rgb(205, 208, 214),
	Gold = rgb(255, 205, 60),
	Cyan = rgb(110, 235, 255),
	Crystal = rgb(150, 220, 255),
	Red = rgb(190, 30, 45),
	Dark = rgb(40, 44, 54),
}

-- パーツの追加で省略できる項目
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

local function newMuseumBuilding(id: string, catalogId: string, x: number, z: number, baseSize: Vector3, yaw: number?): BuildingSpec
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
		baseValue = opts.baseValue,
		attributes = opts.attributes,
		rotY = opts.rotY,
		tilt = opts.tilt,
	})
end

local function glass(extra: Opts?): Opts
	local o: Opts = extra or {}
	o.color = o.color or C.Glass
	o.material = Enum.Material.Glass
	o.transparency = o.transparency or 0.7
	o.reflectance = o.reflectance or 0.3
	o.baseValue = o.baseValue or 720 -- ガラスの基本価値（既定 600 より少し高い）
	return o
end

local function steel(extra: Opts?): Opts
	local o: Opts = extra or {}
	o.color = o.color or C.Steel
	o.material = Enum.Material.Metal
	o.reflectance = 0.25
	o.baseValue = o.baseValue or 720
	return o
end

local function heavy(color: Color3, minSupports: number?): Opts
	return {
		color = color,
		material = Enum.Material.Concrete,
		baseValue = 3200,
		minSupports = minSupports,
		attributes = { [IGNORE_DEBRIS] = true },
	}
end


-- 建物のディテール：土台（濃いグレーのコンクリート）、屋根・床のフチ（外へ出る金属のモールディング）、細く光る白いライン、室内の明かり。
-- すべて飾り（当たり判定なし）。cx, cz は建物原点からの中心、w, d は外形、y は取り付ける板の中心の高さ、t は板の厚み
local function addPlinth(b: BuildingSpec, w: number, d: number)
	StageKit.addDecor(b, "Base", "Plinth", "Block", Vector3.new(w + 3, 0.4, d + 3), CFrame.new(0, 0.2, 0), C.Plinth, Enum.Material.Concrete)
	StageKit.addDecor(b, "Base", "PlinthStep", "Block", Vector3.new(w + 1.4, 0.7, d + 1.4), CFrame.new(0, 0.35, 0), C.Steel, Enum.Material.Metal)
end

local function addEdgeTrim(b: BuildingSpec, host: string, name: string, w: number, d: number, y: number, t: number)
	local out = 0.9 -- 板の外へ飛び出す量
	local h = t + 1.2
	for _, sz in { -1, 1 } do
		StageKit.addDecor(b, host, `{name}FasciaZ{sz}`, "Block", Vector3.new(w + out * 2, h, out), CFrame.new(0, y, sz * (d / 2 + out / 2)), C.Steel, Enum.Material.Metal)
		StageKit.addDecor(b, host, `{name}FasciaX{sz}`, "Block", Vector3.new(out, h, d), CFrame.new(sz * (w / 2 + out / 2), y, 0), C.Steel, Enum.Material.Metal)
		StageKit.addDecor(b, host, `{name}LineZ{sz}`, "Block", Vector3.new(w + out * 2, 0.3, 0.3), CFrame.new(0, y + h / 2 + 0.2, sz * (d / 2 + out)), C.TrimWhite, Enum.Material.Neon)
		StageKit.addDecor(b, host, `{name}LineX{sz}`, "Block", Vector3.new(0.3, 0.3, d + out * 2), CFrame.new(sz * (w / 2 + out), y + h / 2 + 0.2, 0), C.TrimWhite, Enum.Material.Neon)
	end
end

-- 四隅の外へ飛び出す金属の柱（高さ h、地面から）
local function addCornerPillars(b: BuildingSpec, host: string, w: number, d: number, h: number)
	for _, sx in { -1, 1 } do
		for _, sz in { -1, 1 } do
			StageKit.addDecor(b, host, `Pillar{sx}_{sz}`, "Block", Vector3.new(2.2, h, 2.2), CFrame.new(sx * (w / 2 + 0.3), h / 2, sz * (d / 2 + 0.3)), C.Steel, Enum.Material.Metal)
		end
	end
end

-- ============================================================
-- ガラスの展望塔：1〜2階はガラスと鋼の柱、3階より上は重い展示フロア
-- ============================================================
local TOWER = {
	X = 0,
	Z = -185,
	Half = 18, -- 外形の半分
	ColOffset = 16.5, -- 柱の中心（外形の内側）
	Floor1Height = 18,
	Floor2Height = 18,
}

local function towerSpec(): BuildingSpec
	local b = newMuseumBuilding("Tower", "GlassTower", TOWER.X, TOWER.Z, Vector3.new(40, 1, 40))
	local co = TOWER.ColOffset
	local keys: { { x: number, z: number, name: string } } = {}
	for _, ix in { -1, 0, 1 } do
		for _, iz in { -1, 0, 1 } do
			if ix ~= 0 or iz ~= 0 then
				table.insert(keys, { x = ix * co, z = iz * co, name = `{ix + 1}{iz + 1}` })
			end
		end
	end

	-- 1階（0〜22）：柱 8 本、板（2階の床）
	local y1, y2 = TOWER.Floor1Height, TOWER.Floor1Height + TOWER.Floor2Height + 2
	local lower: { string } = {}
	for _, k in keys do
		local name = `Col1_{k.name}`
		put(b, name, "Fragile", "Block", Vector3.new(3, y1, 3), Vector3.new(k.x, y1 / 2, k.z), { "Base", "Slab1" }, steel())
		table.insert(lower, name)
	end
	put(b, "Slab1", "Normal", "Block", Vector3.new(37, 2, 37), Vector3.new(0, y1 + 1, 0), lower, heavy(C.Marble, 4))

	-- 2階（24〜46）：柱 8 本、板（3階の床）
	local upper: { string } = {}
	local c2 = y1 + 2 + TOWER.Floor2Height / 2
	for _, k in keys do
		local name = `Col2_{k.name}`
		put(b, name, "Fragile", "Block", Vector3.new(3, TOWER.Floor2Height, 3), Vector3.new(k.x, c2, k.z), { "Slab1", "Slab2" }, steel({ minSupports = 2 }))
		table.insert(upper, name)
	end
	put(b, "Slab2", "Normal", "Block", Vector3.new(37, 2, 37), Vector3.new(0, y2 + 1 - 1, 0) + Vector3.new(0, 1, 0), upper, heavy(C.Marble, 4))
	local slab2Top = y2 + 1 + 1 -- 板の上面

	-- ガラスの壁：四辺 × 2 階 × 2 枚。斜めの鋼の筋交いは見た目の飾り
	local edges = {
		{ { 0, 0 }, { 1, 0 }, { 2, 0 } }, -- z = -co（奥）
		{ { 0, 2 }, { 1, 2 }, { 2, 2 } }, -- z = +co（手前）
		{ { 0, 0 }, { 0, 1 }, { 0, 2 } }, -- x = -co
		{ { 2, 0 }, { 2, 1 }, { 2, 2 } }, -- x = +co
	}
	for ei, edge in edges do
		for si = 1, 2 do
			local a, c = edge[si], edge[si + 1]
			local ax, az = (a[1] - 1) * co, (a[2] - 1) * co
			local cx, cz = (c[1] - 1) * co, (c[2] - 1) * co
			local mx, mz = (ax + cx) / 2, (az + cz) / 2
			local alongX = ei <= 2
			local length = co - 3
			for floor = 1, 2 do
				local h = if floor == 1 then y1 - 1 else TOWER.Floor2Height - 1
				local cy = if floor == 1 then y1 / 2 else c2
				local colPrefix = `Col{floor}_`
				local name = `Glass{floor}_{ei}_{si}`
				put(
					b,
					name,
					"Fragile",
					"Block",
					if alongX then Vector3.new(length, h, 0.8) else Vector3.new(0.8, h, length),
					Vector3.new(mx, cy, mz),
					{ `{colPrefix}{a[1] * 1}{a[2] * 1}`, `{colPrefix}{c[1] * 1}{c[2] * 1}` },
					glass()
				)
				-- 斜めの筋交い（飾り）
				local brace = math.atan2(h, length)
				local diag = math.sqrt(h * h + length * length)
				for sign = -1, 1, 2 do
					local cf = if alongX
						then CFrame.new(mx, cy, mz) * CFrame.Angles(0, 0, sign * brace)
						else CFrame.new(mx, cy, mz) * CFrame.Angles(0, math.rad(90), 0) * CFrame.Angles(0, 0, sign * brace)
					StageKit.addDecor(b, name, `Brace{floor}_{ei}_{si}_{sign}`, "Block", Vector3.new(diag, 0.7, 0.7), cf, C.Steel, Enum.Material.Metal)
				end
			end
		end
	end

	-- 上の階：東京タワーのように、足元（ガラスの下層）から先へ向かって内側へ傾く4本の脚（橙と白の格子）。
	-- 途中にメインデッキ、先に上のデッキ、その上にアンテナと黄金の太陽。脚が支えを失うと上が崩れ落ちる（MinSupports）
	local orange, white = rgb(235, 95, 40), rgb(245, 245, 242)
	local yBase, yMain, yTop = slab2Top, slab2Top + 48, slab2Top + 88
	local halfBase, halfTop = 16.5, 3.5
	local function halfAt(y: number): number
		return halfBase - (halfBase - halfTop) * (y - yBase) / (yTop - yBase)
	end
	local corners = { { -1, -1 }, { 1, -1 }, { -1, 1 }, { 1, 1 } }
	local function legPoint(c: { number }, y: number): Vector3
		return Vector3.new(c[1] * halfAt(y), y, c[2] * halfAt(y))
	end
	-- 脚の1区間（y0〜y1）：傾いた Fragile の柱4本と、格子（横の桁と X の筋交い。飾り）
	local function legSection(prefix: string, y0: number, y1: number, upper: string, lower: string): { string }
		local names: { string } = {}
		local dy = y1 - y0
		local dh = halfAt(y0) - halfAt(y1)
		local angle = math.deg(math.atan2(dh, dy))
		local length = math.sqrt(dy * dy + dh * dh) + 1
		local hm = (halfAt(y0) + halfAt(y1)) / 2
		for i, c in corners do
			local name = `{prefix}{i}`
			put(b, name, "Fragile", "Block", Vector3.new(3.2, length, 3.2), Vector3.new(c[1] * hm, (y0 + y1) / 2, c[2] * hm), { lower, upper }, {
				color = if i % 2 == 0 then white else orange,
				material = Enum.Material.Metal,
				reflectance = 0.2,
				baseValue = 1200,
				minSupports = 2,
				tilt = Vector3.new(-c[2] * angle, 0, c[1] * angle),
			})
			table.insert(names, name)
		end
		-- 格子：四面（隣り合う脚の組）に、3 段の横の桁と X の筋交い
		local faces = { { 1, 2 }, { 2, 4 }, { 4, 3 }, { 3, 1 } }
		local bays = 3
		for fi, f in faces do
			local host = names[f[1]] :: string
			for k = 0, bays do
				local y = y0 + dy * k / bays
				local p1, p2 = legPoint(corners[f[1]], y), legPoint(corners[f[2]], y)
				local beamColor = if k % 2 == 0 then white else orange
				StageKit.addDecor(b, host, `{prefix}Beam{fi}_{k}`, "Block", Vector3.new(1, 1, (p2 - p1).Magnitude), CFrame.lookAt((p1 + p2) / 2, p2), beamColor, Enum.Material.Metal)
				if k < bays then
					local yn = y0 + dy * (k + 1) / bays
					local q1, q2 = legPoint(corners[f[1]], yn), legPoint(corners[f[2]], yn)
					for _, pair in { { p1, q2 }, { p2, q1 } } do
						local a1, a2 = pair[1], pair[2]
						StageKit.addDecor(b, host, `{prefix}X{fi}_{k}_{if pair[1] == p1 then 1 else 2}`, "Block", Vector3.new(0.8, 0.8, (a2 - a1).Magnitude), CFrame.lookAt((a1 + a2) / 2, a2), white, Enum.Material.Metal)
					end
				end
			end
		end
		return names
	end

	-- メインデッキ（展望台）と上のデッキ
	local mainDeck = "MainDeck"
	local legsA = { "LA1", "LA2", "LA3", "LA4" }
	local legsB = { "LB1", "LB2", "LB3", "LB4" }
	legSection("LA", yBase, yMain - 2, mainDeck, "Slab2")
	put(b, mainDeck, "Normal", "Block", Vector3.new(24, 4, 24), Vector3.new(0, yMain, 0), legsA, heavy(C.White, 2))
	put(b, "MainCap", "Normal", "Block", Vector3.new(16, 6, 16), Vector3.new(0, yMain + 5, 0), { mainDeck }, heavy(C.White, 1))
	legSection("LB", yMain + 2, yTop - 2, "TopDeck", mainDeck)
	put(b, "TopDeck", "Normal", "Block", Vector3.new(12, 4, 12), Vector3.new(0, yTop, 0), legsB, heavy(C.White, 2))
	-- アンテナ（赤白の帯）と、先端の黄金の太陽
	local mastLen = 24
	local mastY = yTop + 2 + mastLen / 2
	put(b, "Mast", "Normal", "Cylinder", Vector3.new(mastLen, 2.6, 2.6), Vector3.new(0, mastY, 0), { "TopDeck" }, { color = white, material = Enum.Material.Metal, baseValue = 3200, minSupports = 1, attributes = { [IGNORE_DEBRIS] = true } })
	for k = 0, 3 do
		StageKit.addDecor(b, "Mast", `MastBand{k}`, "Cylinder", Vector3.new(3, 3, 3), CFrame.new(0, yTop + 5 + k * 6, 0), orange, Enum.Material.Metal)
	end
	local sunY = yTop + 2 + mastLen + 4
	put(b, "Sun", "HighValue", "Ball", Vector3.new(10, 10, 10), Vector3.new(0, sunY, 0), { "Mast" }, {
		color = C.Gold,
		material = Enum.Material.Neon,
		baseValue = 4800,
		attributes = { GoldenTarget = true },
	})
	for k = 0, 11 do
		local a2 = math.rad(k * 30)
		StageKit.addDecor(b, "Sun", `Ray{k}`, "Block", Vector3.new(1, 5, 1), CFrame.new(0, sunY, 0) * CFrame.Angles(0, 0, a2) * CFrame.new(0, 8, 0), C.Gold, Enum.Material.Neon)
	end
	table.insert(b.lights, { attachTo = "Sun", color = C.Gold, range = 40, brightness = 3 })
	b.aura = { "Sun" }

	-- デッキの光る帯と、重り
	for _, d in { { mainDeck, 24, yMain }, { "TopDeck", 12, yTop } } do
		local host, w, y = d[1] :: string, d[2] :: number, d[3] :: number
		table.insert(b.ballast, { name = `{host}Ballast`, attachTo = host, size = Vector3.new(w * 0.5, 2.5, w * 0.5), offset = Vector3.new(0, y, 0), color = C.Concrete })
		for _, side in { -1, 1 } do
			StageKit.addDecor(b, host, `{host}BandZ{side}`, "Block", Vector3.new(w - 2, 1.4, 0.4), CFrame.new(0, y, side * (w / 2 + 0.1)), C.TrimWhite, Enum.Material.Neon)
			StageKit.addDecor(b, host, `{host}BandX{side}`, "Block", Vector3.new(0.4, 1.4, w - 2), CFrame.new(side * (w / 2 + 0.1), y, 0), C.TrimWhite, Enum.Material.Neon)
		end
	end
	for _, side in { -1, 1 } do
		StageKit.addDecor(b, "MainCap", `CapBandZ{side}`, "Block", Vector3.new(14, 3, 0.4), CFrame.new(0, yMain + 5, side * 8.1), C.Cyan, Enum.Material.Neon, 0.25)
		StageKit.addDecor(b, "MainCap", `CapBandX{side}`, "Block", Vector3.new(0.4, 3, 14), CFrame.new(side * 8.1, yMain + 5, 0), C.Cyan, Enum.Material.Neon, 0.25)
	end

	-- ディテール：土台・床のフチ・光るライン・四隅の柱・室内の明かり（ガラスの下層）
	addPlinth(b, 37, 37)
	addEdgeTrim(b, "Slab1", "T1", 37, 37, y1 + 1, 2)
	addEdgeTrim(b, "Slab2", "T2", 37, 37, y2 + 1, 2)
	addCornerPillars(b, "Slab1", 37, 37, y1 + 2)
	table.insert(b.lights, { attachTo = "Slab1", color = rgb(255, 244, 225), range = 34, brightness = 1.4 })
	table.insert(b.lights, { attachTo = "Slab2", color = rgb(255, 244, 225), range = 34, brightness = 1.4 })
	table.insert(b.lights, { attachTo = mainDeck, color = rgb(255, 244, 225), range = 40, brightness = 1.6 })
	return b
end

-- ============================================================
-- 左右の2階建てガラスのギャラリー：各階に宝石・彫刻の展示ブース（HighValue）
-- ============================================================
local function gallerySpec(id: string, x: number, z: number): BuildingSpec
	local b = newMuseumBuilding(id, "GlassGallery", x, z, Vector3.new(42, 1, 32))
	local floorH, slabT = 13, 1.5
	local xs = { -18.5, 0, 18.5 }
	local zs = { -13.5, 13.5 }
	local lower: { string } = {}
	local upper: { string } = {}
	for i, cx in xs do
		for j, cz in zs do
			local n1, n2 = `Col1_{i}{j}`, `Col2_{i}{j}`
			put(b, n1, "Fragile", "Block", Vector3.new(2.6, floorH, 2.6), Vector3.new(cx, floorH / 2, cz), { "Base", "Floor" }, steel())
			put(b, n2, "Fragile", "Block", Vector3.new(2.6, floorH, 2.6), Vector3.new(cx, floorH + slabT + floorH / 2, cz), { "Floor", "Roof" }, steel())
			table.insert(lower, n1)
			table.insert(upper, n2)
		end
	end
	put(b, "Floor", "Fragile", "Block", Vector3.new(40, slabT, 30), Vector3.new(0, floorH + slabT / 2, 0), lower, glass({ transparency = 0.65, minSupports = 3 }))
	local roofY = floorH * 2 + slabT + slabT / 2
	put(b, "Roof", "Fragile", "Block", Vector3.new(40, slabT, 30), Vector3.new(0, roofY, 0), upper, glass({ transparency = 0.65, minSupports = 3 }))
	local floorTop = floorH + slabT

	-- ガラスの壁：前後は柱の間 2 枚ずつ、両端は1枚
	for floor = 1, 2 do
		local cy = if floor == 1 then floorH / 2 else floorH + slabT + floorH / 2
		local pre = `Col{floor}_`
		for _, j in { 1, 2 } do
			for si = 1, 2 do
				local mx = (xs[si] + xs[si + 1]) / 2
				put(b, `Glass{floor}_{j}_{si}`, "Fragile", "Block", Vector3.new(18.5 - 2.6, floorH - 1, 0.7), Vector3.new(mx, cy, zs[j]), { `{pre}{si}{j}`, `{pre}{si + 1}{j}` }, glass())
			end
		end
		for _, i in { 1, 3 } do
			put(b, `GlassEnd{floor}_{i}`, "Fragile", "Block", Vector3.new(0.7, floorH - 1, 27 - 2.6), Vector3.new(xs[i], cy, 0), { `{pre}{i}1`, `{pre}{i}2` }, glass())
		end
	end

	-- ディテール：土台・床と屋根のフチ・光るライン・四隅の柱・室内の明かり
	addPlinth(b, 40, 30)
	addEdgeTrim(b, "Floor", "G1", 40, 30, floorH + slabT / 2, slabT)
	addEdgeTrim(b, "Roof", "G2", 40, 30, roofY, slabT)
	addCornerPillars(b, "Roof", 40, 30, roofY + slabT / 2)
	table.insert(b.lights, { attachTo = "Floor", color = rgb(255, 244, 225), range = 30, brightness = 1.4 })
	table.insert(b.lights, { attachTo = "Roof", color = rgb(255, 244, 225), range = 30, brightness = 1.4 })

	-- 展示ブース：台座（Normal）＋宝石・彫刻（HighValue）＋ガラスのケース（飾り）
	local gems = { rgb(255, 70, 110), rgb(90, 200, 255), rgb(130, 255, 160), rgb(255, 215, 80) }
	local n = 0
	for floor = 1, 2 do
		for _, bx in { -9, 9 } do
			n += 1
			local baseY = if floor == 1 then 0 else floorTop
			local host = if floor == 1 then "Base" else "Floor"
			local ped = `Pedestal{n}`
			put(b, ped, "Normal", "Block", Vector3.new(5, 3.5, 5), Vector3.new(bx, baseY + 1.75, 0), { host }, { color = C.White, material = Enum.Material.Marble })
			local item = `Gem{n}`
			if n % 2 == 1 then
				put(b, item, "HighValue", "Ball", Vector3.new(3.4, 3.4, 3.4), Vector3.new(bx, baseY + 3.5 + 2.2, 0), { ped }, { color = gems[n % 4 + 1], material = Enum.Material.Neon, baseValue = if floor == 1 then 6400 else 8000 })
			else
				put(b, item, "HighValue", "Cylinder", Vector3.new(4.2, 2.2, 2.2), Vector3.new(bx, baseY + 3.5 + 2.1, 0), { ped }, { color = C.Gold, material = Enum.Material.Metal, baseValue = if floor == 1 then 6400 else 8000 })
			end
			StageKit.addDecor(b, ped, `Case{n}`, "Block", Vector3.new(5.6, 7, 5.6), CFrame.new(bx, baseY + 3.5 + 1.75, 0), C.Glass, Enum.Material.Glass, 0.7)
		end
	end
	return b
end

-- ============================================================
-- 水晶玉のレール：脚の上の斜面に大きな水晶玉 2 個を、壊れやすい留め具で止めている。留め具が壊れると塔の1階へ転がる
-- 原点はレールの中心。右側（+X）を基準に、左側は yaw = 180 で向かい合わせにする
-- ============================================================
local function railSpec(id: string, x: number, yaw: number): BuildingSpec
	local b = newMuseumBuilding(id, "CrystalRail", x, TOWER.Z, Vector3.new(46, 1, 18), yaw)
	local low, rise, len, width = 14, 18, 40, 12 -- 斜面の低い端の高さ・高低差・長さ・幅
	local slope = rise / len
	local function surfaceAt(lx: number): number
		return low + (lx + len / 2) * slope
	end
	local legs: { string } = {}
	for _, lx in { -14, 14 } do
		for _, lz in { -5, 5 } do
			local name = `Leg_{lx}_{lz}`
			put(b, name, "Fragile", "Block", Vector3.new(2.6, low, 2.6), Vector3.new(lx, low / 2, lz), { "Base" }, steel())
			table.insert(legs, name)
		end
	end
	-- くさび形：rotY = 90 で、+X が高く −X（塔の側）へ下がる
	put(b, "Ramp", "Normal", "Wedge", Vector3.new(width, rise, len), Vector3.new(0, low + rise / 2, 0), legs, { color = C.White, material = Enum.Material.Marble, rotY = 90, attributes = { [IGNORE_DEBRIS] = true }, minSupports = 2 })
	-- 留め具：斜面の途中に立て、2 個の水晶玉をせき止める。壊れると玉が塔の1階へ転がり落ちる
	local stopX = -4
	put(b, "Stopper", "Fragile", "Block", Vector3.new(2, 8, 10), Vector3.new(stopX, surfaceAt(stopX) + 3.5, 0), { "Ramp" }, glass({ transparency = 0.2, color = C.Cyan }))
	local cosA = 1 / math.sqrt(1 + slope * slope)
	for i = 1, 2 do
		local bx = stopX + 6 + (i - 1) * 9.4
		local name = `Crystal{i}`
		local center = Vector3.new(bx, surfaceAt(bx) + 5 / cosA, 0)
		put(b, name, "Normal", "Ball", Vector3.one * 10, center, { "Stopper" }, glass({ color = C.Crystal, transparency = 0.3, reflectance = 0.25, minSupports = 1, baseValue = 2400 })) -- 留め具が壊れると支えが 0 になり、崩落して転がる破片（衝突で壊す）になる
		table.insert(b.ballast, { name = `{name}Core`, attachTo = name, size = Vector3.one * 5, offset = center, color = C.Crystal })
	end
	return b
end

-- ============================================================
-- シャンデリア：門型の梁から壊れやすいワイヤーで吊るす。ワイヤーが切れると下のガラスケースに落ちる
-- ============================================================
local function chandelierSpec(): BuildingSpec
	local b = newMuseumBuilding("Chandelier", "Chandelier", 0, -105, Vector3.new(34, 1, 18))
	for _, side in { -1, 1 } do
		put(b, `Post{side}`, "Normal", "Block", Vector3.new(2.5, 42, 2.5), Vector3.new(side * 16, 21, 0), { "Base" }, steel())
	end
	put(b, "Beam", "Normal", "Block", Vector3.new(36, 2.5, 2.5), Vector3.new(0, 43.2, 0), { "Post-1", "Post1" }, steel())
	put(b, "Wire", "Fragile", "Cylinder", Vector3.new(12, 0.8, 0.8), Vector3.new(0, 36, 0), { "Beam" }, steel({ color = rgb(200, 205, 215) }))
	put(b, "Lamp", "Normal", "Ball", Vector3.new(9, 9, 9), Vector3.new(0, 25.5, 0), { "Wire" }, { color = C.Gold, material = Enum.Material.Metal, baseValue = 4800 })
	table.insert(b.ballast, { name = "LampWeight", attachTo = "Lamp", size = Vector3.one * 5, offset = Vector3.new(0, 25.5, 0), color = C.Gold })
	for k = 0, 7 do
		local a = math.rad(k * 45)
		StageKit.addDecor(b, "Lamp", `Arm{k}`, "Block", Vector3.new(6.5, 0.6, 0.6), CFrame.new(0, 25.5, 0) * CFrame.Angles(0, a, 0) * CFrame.new(5.5, -1.5, 0) * CFrame.Angles(0, 0, math.rad(-12)), C.Gold, Enum.Material.Metal)
		StageKit.addDecor(b, "Lamp", `Bulb{k}`, "Ball", Vector3.one * 1.6, CFrame.new(0, 25.5, 0) * CFrame.Angles(0, a, 0) * CFrame.new(8.6, -2.2, 0), C.Cyan, Enum.Material.Neon)
	end
	table.insert(b.lights, { attachTo = "Lamp", color = C.Cyan, range = 40, brightness = 2.5 })
	-- 真下のガラスケース 3 つ
	for i, cx in { -8, 0, 8 } do
		local ped = `CasePed{i}`
		put(b, ped, "Normal", "Block", Vector3.new(6, 3, 6), Vector3.new(cx, 1.5, 0), { "Base" }, { color = C.White, material = Enum.Material.Marble })
		put(b, `Treasure{i}`, "HighValue", "Ball", Vector3.one * 3.2, Vector3.new(cx, 4.6, 0), { ped }, { color = if i == 2 then C.Gold else C.Cyan, material = Enum.Material.Neon, baseValue = 5600 })
		put(b, `Lid{i}`, "Fragile", "Block", Vector3.new(6.4, 0.8, 6.4), Vector3.new(cx, 8.2, 0), { ped }, glass())
		StageKit.addDecor(b, ped, `CaseBox{i}`, "Block", Vector3.new(6.2, 5.2, 6.2), CFrame.new(cx, 5.6, 0), C.Glass, Enum.Material.Glass, 0.7)
	end
	return b
end

-- ============================================================
-- 配置・収集物
-- ============================================================
local MuseumStage = {}

function MuseumStage.layout(): { BuildingSpec }
	return {
		towerSpec(),
		gallerySpec("GalleryL", -65, -140),
		gallerySpec("GalleryR", 65, -140),
		railSpec("RailR", 40, 0),
		railSpec("RailL", -40, 180),
		chandelierSpec(),
	}
end

local spots: { CollectibleSpot } = {
	{ x = 110, z = -250, kind = "Corner" },
	{ x = -110, z = -250, kind = "Corner" },
	{ x = 110, z = -170, kind = "Corner" },
	{ x = -110, z = -170, kind = "Corner" },
	{ x = -6, z = -192, kind = "Inside" }, -- 塔の1階（ガラスを撃ち抜いた先）
	{ x = 7, z = -178, kind = "Inside" },
	{ x = -65, z = -148, kind = "Inside" }, -- ギャラリーの1階
	{ x = 65, z = -132, kind = "Inside" },
	{ x = -65, z = -140, kind = "High", host = { building = "GalleryL", part = "Roof" } },
	{ x = 65, z = -140, kind = "High", host = { building = "GalleryR", part = "Roof" } },
	{ x = 36, z = -185, kind = "High", host = { building = "RailR", part = "Stopper" } }, -- 右の水晶玉のレールの留め具の上（塔の屋上は高すぎて衝撃波が届かない）
}
MuseumStage.spots = spots

local designs: { [string]: { CollectiblePart } } = {}
do
	local white, black, gold = rgb(250, 250, 245), rgb(25, 25, 30), rgb(255, 205, 50)
	local stone, metal, neon, glassM = rgb(150, 150, 145), Enum.Material.Metal, Enum.Material.Neon, Enum.Material.Glass

	designs.Moai = {
		{ shape = "Block", size = Vector3.new(2.4, 0.6, 1.8), cf = CFrame.new(0, 0.3, 0), color = stone, material = Enum.Material.Slate },
		{ shape = "Block", size = Vector3.new(1.5, 3.2, 1.3), cf = CFrame.new(0, 2.2, 0), color = stone, material = Enum.Material.Slate },
		{ shape = "Block", size = Vector3.new(0.5, 1.4, 0.7), cf = CFrame.new(0, 2.1, 0.9), color = stone, material = Enum.Material.Slate },
		{ shape = "Block", size = Vector3.new(1.7, 0.45, 0.9), cf = CFrame.new(0, 2.9, 0.55), color = rgb(110, 110, 105), material = Enum.Material.Slate },
	}
	designs.GoldenApple = {
		{ shape = "Block", size = Vector3.new(1.6, 0.4, 1.6), cf = CFrame.new(0, 0.2, 0), color = black },
		{ shape = "Ball", size = Vector3.new(2.8, 2.6, 2.8), cf = CFrame.new(0, 1.7, 0), color = gold, material = metal },
		{ shape = "Block", size = Vector3.new(0.2, 0.7, 0.2), cf = CFrame.new(0, 3.2, 0), color = rgb(100, 60, 30) },
		{ shape = "Block", size = Vector3.new(0.9, 0.12, 0.45), cf = CFrame.new(0.5, 3.1, 0), color = rgb(60, 180, 70) },
	}
	designs.GlassSlipper = {
		{ shape = "Block", size = Vector3.new(1.3, 0.3, 3.6), cf = CFrame.new(0, 0.15, 0), color = rgb(190, 225, 245), material = glassM },
		{ shape = "Block", size = Vector3.new(1.2, 1.0, 1.4), cf = CFrame.new(0, 0.8, -1.0), color = rgb(190, 225, 245), material = glassM },
		{ shape = "Block", size = Vector3.new(0.5, 1.8, 0.5), cf = CFrame.new(0, 1.0, -1.5), color = rgb(190, 225, 245), material = glassM },
		{ shape = "Block", size = Vector3.new(0.5, 0.9, 0.5), cf = CFrame.new(0, 0.45, 1.5), color = rgb(190, 225, 245), material = glassM },
		{ shape = "Ball", size = Vector3.one * 0.5, cf = CFrame.new(0, 1.4, 0.4), color = rgb(255, 120, 190), material = neon },
	}
	designs.AncientVase = {
		{ shape = "Cylinder", size = Vector3.new(0.4, 1.8, 1.8), cf = CFrame.new(0, 0.2, 0), color = rgb(150, 80, 50), material = Enum.Material.Slate },
		{ shape = "Ball", size = Vector3.new(3.2, 3.6, 3.2), cf = CFrame.new(0, 2.1, 0), color = rgb(190, 100, 60), material = Enum.Material.Slate },
		{ shape = "Cylinder", size = Vector3.new(1.3, 1.3, 1.3), cf = CFrame.new(0, 3.9, 0), color = rgb(190, 100, 60), material = Enum.Material.Slate },
		{ shape = "Cylinder", size = Vector3.new(0.3, 2.0, 2.0), cf = CFrame.new(0, 4.6, 0), color = rgb(70, 130, 200), material = Enum.Material.Slate },
		{ shape = "Cylinder", size = Vector3.new(0.3, 3.3, 3.3), cf = CFrame.new(0, 2.1, 0), color = rgb(70, 130, 200), material = Enum.Material.Slate },
	}
	designs.CrystalSkull = {
		{ shape = "Block", size = Vector3.new(2, 0.5, 2), cf = CFrame.new(0, 0.25, 0), color = black, material = Enum.Material.Marble },
		{ shape = "Ball", size = Vector3.new(2.8, 3, 2.8), cf = CFrame.new(0, 2.0, 0), color = rgb(200, 235, 255), material = glassM },
		{ shape = "Block", size = Vector3.new(1.7, 0.9, 1.6), cf = CFrame.new(0, 0.95, 0.15), color = rgb(185, 225, 250), material = glassM },
		{ shape = "Ball", size = Vector3.one * 0.7, cf = CFrame.new(-0.55, 2.2, 1.05), color = black },
		{ shape = "Ball", size = Vector3.one * 0.7, cf = CFrame.new(0.55, 2.2, 1.05), color = black },
	}
	designs.RoyalTiara = {
		{ shape = "Cylinder", size = Vector3.new(0.8, 3.2, 3.2), cf = CFrame.new(0, 0.4, 0), color = rgb(120, 20, 40), material = Enum.Material.Fabric },
		{ shape = "Cylinder", size = Vector3.new(0.5, 3.4, 3.4), cf = CFrame.new(0, 1.0, 0), color = gold, material = metal },
	}
	for k = -2, 2 do
		local h = 1.4 - math.abs(k) * 0.3
		table.insert(designs.RoyalTiara, { shape = "Block", size = Vector3.new(0.3, h, 0.3), cf = CFrame.new(k * 0.6, 1.25 + h / 2, 1.5 - math.abs(k) * 0.2), color = gold, material = metal })
		table.insert(designs.RoyalTiara, { shape = "Ball", size = Vector3.one * 0.5, cf = CFrame.new(k * 0.6, 1.3 + h, 1.5 - math.abs(k) * 0.2), color = if k % 2 == 0 then rgb(255, 60, 90) else rgb(90, 190, 255), material = neon })
	end
	designs.Meteorite = {
		{ shape = "Block", size = Vector3.new(2.4, 0.5, 2.4), cf = CFrame.new(0, 0.25, 0), color = black },
		{ shape = "Ball", size = Vector3.new(2.9, 2.4, 3.0), cf = CFrame.new(0, 1.7, 0), color = rgb(70, 62, 58), material = Enum.Material.Slate },
		{ shape = "Ball", size = Vector3.new(1.4, 1.2, 1.4), cf = CFrame.new(0.5, 2.5, 0.5), color = rgb(95, 85, 80), material = Enum.Material.Slate },
		{ shape = "Ball", size = Vector3.one * 0.5, cf = CFrame.new(-0.6, 1.8, 1.3), color = rgb(255, 130, 40), material = neon },
		{ shape = "Ball", size = Vector3.one * 0.4, cf = CFrame.new(0.9, 1.4, 1.2), color = rgb(255, 170, 60), material = neon },
	}
	designs.PaintingFrame = {
		{ shape = "Block", size = Vector3.new(0.3, 2.4, 0.3), cf = CFrame.new(-1.3, 1.2, -0.4) * CFrame.Angles(-0.15, 0, 0), color = rgb(100, 70, 45), material = Enum.Material.Wood },
		{ shape = "Block", size = Vector3.new(0.3, 2.4, 0.3), cf = CFrame.new(1.3, 1.2, -0.4) * CFrame.Angles(-0.15, 0, 0), color = rgb(100, 70, 45), material = Enum.Material.Wood },
		{ shape = "Block", size = Vector3.new(3.6, 4.2, 0.3), cf = CFrame.new(0, 2.5, 0), color = gold, material = metal },
		{ shape = "Block", size = Vector3.new(3.0, 3.6, 0.2), cf = CFrame.new(0, 2.5, 0.12), color = rgb(30, 55, 120) },
		{ shape = "Ball", size = Vector3.one * 0.9, cf = CFrame.new(0.6, 3.2, 0.25), color = rgb(255, 235, 150), material = neon },
		{ shape = "Block", size = Vector3.new(2.2, 0.5, 0.15), cf = CFrame.new(0, 1.4, 0.25), color = rgb(60, 140, 80) },
	}
end
MuseumStage.designs = designs

return MuseumStage
