--!strict
-- アリーナ・街・テンプレートの生成と、街のリセット

local CollectionService = game:GetService("CollectionService")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local ServerStorage = game:GetService("ServerStorage")
local Workspace = game:GetService("Workspace")

local Shared = ReplicatedStorage:WaitForChild("Shared")
local Config = require(Shared:WaitForChild("Config"))

type DestructibleKind = "Normal" | "Fragile" | "Explosive" | "HighValue"

type PartSpec = {
	name: string,
	kind: DestructibleKind,
	shape: "Block" | "Cylinder",
	size: Vector3, -- Cylinder は (高さ, 直径, 直径)。縦置きにする
	offset: Vector3, -- 建物原点（床面上）からの、パーツ中心の相対位置
	weldTo: { string }, -- 溶接先（"Base" は土台）
	material: Enum.Material?,
	color: Color3?,
	transparency: number?,
	minSupports: number?, -- 自分から張った溶接（weldTo）の残りがこの数を下回ったら崩落する（属性 MinSupports）
	attributes: { [string]: any }?,
}

-- 重り（破壊対象ではない飾り兼おもり）。attachTo のパーツの子として置き、StageWeld ではない溶接で固定する。
-- 破壊（StageWeld の削除）では外れないので、本体と一緒に倒れ、本体が消えるときに一緒に消える
type BallastSpec = {
	name: string,
	attachTo: string,
	size: Vector3,
	offset: Vector3,
}

type BuildingSpec = {
	id: string, -- BuildingId 属性
	origin: Vector2, -- 床面上の建物原点 (X, Z)
	baseSize: Vector3, -- アンカーされた土台（床の中に埋めて見えなくする）
	parts: { PartSpec },
	ballast: { BallastSpec }?,
}

-- ============================================================
-- テスト用建物の配置データ表（寸法はすべてここに集約）
-- 建物は X = ±35 以内に置き、反射壁（X = ±Config.ArenaHalfWidth）との間に弾が通れる直線の通路を残す
-- minSupports：支え（自分から張った溶接）が減ってこの数を下回ると崩落する（柱1本では上部を支えられない）
-- BUILDING_SCALE：下の表の size・offset・baseSize に掛ける倍率（origin は配置なので掛けない）
-- ドラム缶は右の GlassShop の裏（右奥）に置く。直進では GlassShop に遮られ、右壁で反射させて裏へ回り込むのが基本ルート。
-- ガソリンスタンドの Tank の爆発半径（Config.ExplosionRadius）の外に置き、中央直進の連鎖で巻き込まれないようにする。
-- 照準カメラから GlassShop の屋根越しに見える奥行きにしている。ドラム缶の爆発は黄金ターゲットに届く（反射ルートの報酬）
-- ============================================================
local BUILDING_SCALE = 1.5

local TOWN_LAYOUT: { BuildingSpec } = {
	{
		id = "Pilotis",
		origin = Vector2.new(-22, -58),
		baseSize = Vector3.new(14, 1, 14),
		parts = {
			{ name = "Column1", kind = "Fragile", shape = "Block", size = Vector3.new(1.5, 10, 1.5), offset = Vector3.new(-5, 5, 5), weldTo = { "Base" } },
			{ name = "Column2", kind = "Fragile", shape = "Block", size = Vector3.new(1.5, 10, 1.5), offset = Vector3.new(5, 5, 5), weldTo = { "Base" } },
			{ name = "Column3", kind = "Fragile", shape = "Block", size = Vector3.new(1.5, 10, 1.5), offset = Vector3.new(-5, 5, -5), weldTo = { "Base" } },
			{ name = "Column4", kind = "Fragile", shape = "Block", size = Vector3.new(1.5, 10, 1.5), offset = Vector3.new(5, 5, -5), weldTo = { "Base" } },
			-- ToppleDirection：崩落時に右（ガラス張り店舗の側）へ押し、斜めに倒れ込ませる（Config.CollapseToppleVelocity）
			{ name = "Upper", kind = "Normal", shape = "Block", size = Vector3.new(12, 8, 12), offset = Vector3.new(0, 14, 0), weldTo = { "Column1", "Column2", "Column3", "Column4" }, minSupports = 2, attributes = { ToppleDirection = Vector3.new(1, 0, 0) } },
		},
		-- 右側（ガラス張り店舗の側）に張り出した重い看板。上部の重心を右へ偏らせ、柱が折れたとき右へ傾いて倒れ込むようにする
		ballast = {
			{ name = "OverhangSign", attachTo = "Upper", size = Vector3.new(3, 8, 10), offset = Vector3.new(7.5, 14, 0) },
		},
	},
	{
		id = "GlassShop",
		origin = Vector2.new(22, -58),
		baseSize = Vector3.new(14, 1, 12),
		parts = {
			{ name = "Post1", kind = "Normal", shape = "Block", size = Vector3.new(1, 8, 1), offset = Vector3.new(-5.5, 4, 4.5), weldTo = { "Base" } },
			{ name = "Post2", kind = "Normal", shape = "Block", size = Vector3.new(1, 8, 1), offset = Vector3.new(5.5, 4, 4.5), weldTo = { "Base" } },
			{ name = "Post3", kind = "Normal", shape = "Block", size = Vector3.new(1, 8, 1), offset = Vector3.new(-5.5, 4, -4.5), weldTo = { "Base" } },
			{ name = "Post4", kind = "Normal", shape = "Block", size = Vector3.new(1, 8, 1), offset = Vector3.new(5.5, 4, -4.5), weldTo = { "Base" } },
			{ name = "Roof", kind = "Normal", shape = "Block", size = Vector3.new(12, 1, 10), offset = Vector3.new(0, 8.5, 0), weldTo = { "Post1", "Post2", "Post3", "Post4" }, minSupports = 2 },
			{ name = "BackPanel", kind = "Normal", shape = "Block", size = Vector3.new(10, 8, 0.6), offset = Vector3.new(0, 4, -4.5), weldTo = { "Base", "Post3", "Post4" } },
			{ name = "GlassFront", kind = "Fragile", shape = "Block", size = Vector3.new(10, 7.6, 0.3), offset = Vector3.new(0, 4, 4.5), weldTo = { "Post1", "Post2", "Roof" }, material = Enum.Material.Glass, transparency = 0.5 },
			{ name = "GlassLeft", kind = "Fragile", shape = "Block", size = Vector3.new(0.3, 7.6, 8), offset = Vector3.new(-5.5, 4, 0), weldTo = { "Post1", "Post3", "Roof" }, material = Enum.Material.Glass, transparency = 0.5 },
			{ name = "GlassRight", kind = "Fragile", shape = "Block", size = Vector3.new(0.3, 7.6, 8), offset = Vector3.new(5.5, 4, 0), weldTo = { "Post2", "Post4", "Roof" }, material = Enum.Material.Glass, transparency = 0.5 },
		},
	},
	{
		id = "GasStation",
		origin = Vector2.new(0, -88),
		baseSize = Vector3.new(18, 1, 12),
		parts = {
			{ name = "PillarL", kind = "Normal", shape = "Block", size = Vector3.new(1, 9, 1), offset = Vector3.new(-6, 4.5, 0), weldTo = { "Base" } },
			{ name = "PillarR", kind = "Normal", shape = "Block", size = Vector3.new(1, 9, 1), offset = Vector3.new(6, 4.5, 0), weldTo = { "Base" } },
			{ name = "Roof", kind = "Normal", shape = "Block", size = Vector3.new(16, 1, 10), offset = Vector3.new(0, 9.5, 0), weldTo = { "PillarL", "PillarR" }, minSupports = 2 },
			{ name = "Tank", kind = "Explosive", shape = "Cylinder", size = Vector3.new(6, 4, 4), offset = Vector3.new(0, 3, -2), weldTo = { "Base" } },
		},
	},
	{
		id = "Drum1",
		origin = Vector2.new(28, -92),
		baseSize = Vector3.new(3, 1, 3),
		parts = {
			{ name = "Drum", kind = "Explosive", shape = "Cylinder", size = Vector3.new(3, 2.2, 2.2), offset = Vector3.new(0, 1.5, 0), weldTo = { "Base" } },
		},
	},
	{
		id = "Drum2",
		origin = Vector2.new(28, -98),
		baseSize = Vector3.new(3, 1, 3),
		parts = {
			{ name = "Drum", kind = "Explosive", shape = "Cylinder", size = Vector3.new(3, 2.2, 2.2), offset = Vector3.new(0, 1.5, 0), weldTo = { "Base" } },
		},
	},
	{
		id = "GoldenTarget",
		origin = Vector2.new(24, -104),
		baseSize = Vector3.new(4, 1, 4),
		parts = {
			{ name = "Pedestal", kind = "Normal", shape = "Block", size = Vector3.new(3, 2, 3), offset = Vector3.new(0, 1, 0), weldTo = { "Base" } },
			{ name = "Target", kind = "HighValue", shape = "Block", size = Vector3.new(2.5, 2.5, 2.5), offset = Vector3.new(0, 3.25, 0), weldTo = { "Pedestal" }, attributes = { GoldenTarget = true } },
		},
	},
}

-- タグ別の既定の見た目（色・材質は Config.TownStyle）
local KIND_STYLE: { [DestructibleKind]: { tag: string, color: Color3, material: Enum.Material } } = {
	Normal = { tag = Config.Tags.DestructibleNormal, color = Config.TownStyle.Normal.Color, material = Config.TownStyle.Normal.Material },
	Fragile = { tag = Config.Tags.DestructibleFragile, color = Config.TownStyle.Fragile.Color, material = Config.TownStyle.Fragile.Material },
	Explosive = { tag = Config.Tags.DestructibleExplosive, color = Config.TownStyle.Explosive.Color, material = Config.TownStyle.Explosive.Material },
	HighValue = { tag = Config.Tags.DestructibleHighValue, color = Config.TownStyle.HighValue.Color, material = Config.TownStyle.HighValue.Material },
}

local ARENA_STYLE = Config.ArenaStyle

local StageBuilder = {}

local townTemplate: Model? = nil

-- 溶接の索引（パーツ → そのパーツに接続している StageWeld のリスト）。構築時とリセット後に作り直す
local weldIndex: { [BasePart]: { WeldConstraint } } = {}

local function addToIndex(part: BasePart?, weld: WeldConstraint)
	if not part then
		return
	end
	local list = weldIndex[part]
	if not list then
		list = {}
		weldIndex[part] = list
	end
	table.insert(list, weld)
end

local function rebuildWeldIndex(town: Instance)
	weldIndex = {}
	for _, inst in town:GetDescendants() do
		if inst:IsA("WeldConstraint") and CollectionService:HasTag(inst, Config.Tags.StageWeld) then
			addToIndex(inst.Part0, inst)
			addToIndex(inst.Part1, inst)
		end
	end
end

-- アリーナと街の入れ物。StreamingEnabled のプレースでも、キャラクターなしで全体がクライアントへ届くよう
-- Persistent（常に丸ごと複製）の Model にする
local function newPersistentContainer(name: string): Model
	local model = Instance.new("Model")
	model.Name = name
	model.ModelStreamingMode = Enum.ModelStreamingMode.Persistent
	return model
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

local function addStageWeld(a: BasePart, b: BasePart)
	local weld = Instance.new("WeldConstraint")
	weld.Part0 = a
	weld.Part1 = b
	weld.Parent = a
	CollectionService:AddTag(weld, Config.Tags.StageWeld)
end

local function buildArena()
	local old = Workspace:FindFirstChild("Arena")
	if old then
		old:Destroy()
	end

	local arena = newPersistentContainer("Arena")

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
	floor.Color = ARENA_STYLE.FloorColor
	floor.Material = Enum.Material.SmoothPlastic

	-- 左右の反射壁：発射エリアから奥壁まで連続
	local sideLength = zFront - Config.BackWallZ
	local sideMid = (zFront + Config.BackWallZ) / 2
	for _, side in { -1, 1 } do
		local wall = newPart(
			if side < 0 then "WallLeft" else "WallRight",
			Vector3.new(wt, Config.WallHeight, sideLength),
			CFrame.new(side * (halfW + wt / 2), floorY + Config.WallHeight / 2, sideMid),
			arena
		)
		wall.Anchored = true
		wall.Color = ARENA_STYLE.WallColor
		wall.Transparency = ARENA_STYLE.WallTransparency
		wall.CollisionGroup = Config.CollisionGroups.ReflectWall
		CollectionService:AddTag(wall, Config.Tags.ReflectWall)
	end

	-- 奥壁：弾は物理的には衝突させず（ReflectWall グループ）、スクリプトで検出して弾を終了する
	local backWall = newPart(
		"BackWall",
		Vector3.new(2 * (halfW + wt), Config.WallHeight, wt),
		CFrame.new(0, floorY + Config.WallHeight / 2, Config.BackWallZ - wt / 2),
		arena
	)
	backWall.Anchored = true
	backWall.Color = ARENA_STYLE.BackWallColor
	backWall.CollisionGroup = Config.CollisionGroups.ReflectWall
	CollectionService:AddTag(backWall, Config.Tags.BackWall)

	-- 発射ラインのマーカー（判定には関与しない）
	local marker = newPart(
		"LaunchLine",
		Vector3.new(2 * Config.LaunchHalfWidth, ARENA_STYLE.LaunchLineHeight, ARENA_STYLE.LaunchLineWidth),
		CFrame.new(0, floorY + ARENA_STYLE.LaunchLineHeight / 2, Config.LaunchLineZ),
		arena
	)
	marker.Anchored = true
	marker.CanCollide = false
	marker.CanQuery = false
	marker.CanTouch = false
	marker.Material = Enum.Material.Neon
	marker.Color = ARENA_STYLE.LaunchLineColor

	arena.Parent = Workspace
end

local function buildBuilding(spec: BuildingSpec, town: Model)
	local model = Instance.new("Model")
	model.Name = spec.id

	local floorY = Config.FloorTopY
	local originCf = CFrame.new(spec.origin.X, floorY, spec.origin.Y)

	-- 土台：アンカーし、床の中に埋めて見えなくする（溶接の固定点としてだけ使う）
	local baseSize = spec.baseSize * BUILDING_SCALE
	local base = newPart(
		"Base",
		baseSize,
		originCf * CFrame.new(0, -baseSize.Y / 2, 0),
		model
	)
	base.Anchored = true
	base.CanCollide = false
	base.CanQuery = false
	base.CanTouch = false
	base.Transparency = 1
	base:SetAttribute("BuildingId", spec.id)

	local byName: { [string]: BasePart } = { Base = base }

	for _, p in spec.parts do
		local style = KIND_STYLE[p.kind]
		local size = p.size * BUILDING_SCALE
		local cf = originCf * CFrame.new(p.offset * BUILDING_SCALE)
		if p.shape == "Cylinder" then
			-- Cylinder の軸は X。Z 軸回りに 90° 回して縦置きにする
			cf = cf * CFrame.Angles(0, 0, math.rad(90))
		end
		local part = newPart(p.name, size, cf, model)
		part.Shape = if p.shape == "Cylinder" then Enum.PartType.Cylinder else Enum.PartType.Block
		part.Size = size -- Shape 変更でサイズが補正される場合に備えて再設定
		part.Anchored = false
		part.Color = p.color or style.color
		part.Material = p.material or style.material
		part.Transparency = p.transparency or 0
		part:SetAttribute("BuildingId", spec.id)
		if p.minSupports then
			part:SetAttribute("MinSupports", p.minSupports)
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
	for _, b in spec.ballast or {} do
		local host = byName[b.attachTo]
		assert(host, `StageBuilder: ballast host '{b.attachTo}' not found in '{spec.id}'`)
		local part = newPart(b.name, b.size * BUILDING_SCALE, originCf * CFrame.new(b.offset * BUILDING_SCALE), host)
		part.Anchored = false
		part.Color = ballastStyle.Color
		part.Material = ballastStyle.Material
		part.CustomPhysicalProperties = PhysicalProperties.new(ballastStyle.Density, 0.5, 0.2)
		part:SetAttribute("BuildingId", spec.id)
		local weld = Instance.new("WeldConstraint")
		weld.Name = "BallastWeld"
		weld.Part0 = host
		weld.Part1 = part
		weld.Parent = part
	end

	model.Parent = town
end

local function buildTown(): Model
	local town = newPersistentContainer("Town")
	for _, spec in TOWN_LAYOUT do
		buildBuilding(spec, town)
	end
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

-- アリーナと街を生成し、街の複製をテンプレートとして ServerStorage に保存する。
function StageBuilder.build()
	buildArena()

	local oldTown = Workspace:FindFirstChild("Town")
	if oldTown then
		oldTown:Destroy()
	end
	local oldTemplate = ServerStorage:FindFirstChild("TownTemplate")
	if oldTemplate then
		oldTemplate:Destroy()
	end

	local town = buildTown()
	local template = town:Clone()
	template.Name = "TownTemplate"
	template.Parent = ServerStorage
	townTemplate = template

	town.Parent = Workspace
	applyNetworkOwnership(town)
	rebuildWeldIndex(town)
end

-- 街のリセット：Workspace.Town を Destroy し、テンプレートを Clone して戻す。
-- 位置・姿勢・溶接の巻き戻しはしない。
-- 弾・破片・導火線などの追跡情報の破棄は、呼び出し側（GameServer）がこの関数の前に行う。
-- StageBuilder が持つパーツ参照のテーブル（溶接の索引）は、ここで作り直す。
function StageBuilder.resetTown()
	local template = townTemplate
	assert(template, "StageBuilder.resetTown called before build")

	local old = Workspace:FindFirstChild("Town")
	if old then
		old:Destroy()
	end

	local town = template:Clone()
	town.Name = "Town"
	town.Parent = Workspace
	applyNetworkOwnership(town)
	rebuildWeldIndex(town)
end

-- パーツに接続している StageWeld のリスト（削除済みの溶接を含むことがある。Parent で確認すること）
function StageBuilder.getWelds(part: BasePart): { WeldConstraint }
	return weldIndex[part] or {}
end

-- 現在の街（Workspace.Town）
function StageBuilder.getTown(): Instance?
	return Workspace:FindFirstChild("Town")
end

return StageBuilder
