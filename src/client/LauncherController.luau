--!strict
-- 発射台とキャラクター（クライアントの見た目と操作の流れ。判定はサーバー）
-- ・発射台は巨大スリングショット。玉（発射位置）を革で包み、照準の位置・角度で玉と一緒に動いて向きを変える（ローカル専用パーツ）
-- ・フィールド：キャラクターは発射ラインより手前を自由に歩く。発射台の後ろの「立つ位置」に近づくとセットできる
--   発射台ボタン（▲）を押すと、立つ位置まで自動で歩き、着いたらセットする（スマホでも進められる）
--   導線：立つ位置の光る輪・キャラクターから立つ位置への光る線・発射台の上の矢印
-- ・セット：キャラクターの操作を止め、発射台の後ろに立たせたまま照準へ進む（ショットが終わって照準に戻ると解除）
-- 値はすべて Config.Launcher

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")
local UserInputService = game:GetService("UserInputService")
local Workspace = game:GetService("Workspace")

local Shared = ReplicatedStorage:WaitForChild("Shared")
local Config = require(Shared:WaitForChild("Config"))
local Types = require(Shared:WaitForChild("Types"))
local Reflection = require(Shared:WaitForChild("Reflection"))
local BulletStyle = require(script.Parent.BulletStyle)

local Locale = require(script.Parent.Locale)
local ArenaClient = require(script.Parent.ArenaClient)

export type Options = {
	getAim: () -> (number, number), -- 発射位置 X と角度（度）
	onChanged: () -> (), -- セット状態・近さが変わったとき（UI・照準・カメラを更新する）
}

local C = Config.Launcher

local LauncherController = {}

local state: Types.SessionState = "Idle"
local ready = false -- 発射台をセットした（照準できる）
local near = false -- キャラクターが立つ位置に近い（セットできる）
local walking = false -- 発射台ボタン（▲）で、立つ位置へ自動で歩いている
local boostedFrom: number? = nil -- ▲で自動で歩く間だけ速くする。元の歩く速さ（速くしていなければ nil）
local autoSetBlocked = false -- ✋でセットをやめた：立つ位置から一度離れるまで（またはボタンを押すまで）自動でセットしない
local walkTarget = Vector3.zero
local walkIssuedAt = 0 -- MoveTo を出した時刻（MoveTo は約8秒で切れるので、歩いている間は出し直す）
local walkStartedAt = 0 -- 自動で歩き始めた時刻（WalkTimeout を過ぎたら立つ位置へ移してセットする）
local getAim: () -> (number, number) = function()
	return 0, 0
end
local onChanged: () -> () = function() end

local folder: Folder? = nil
local base: Part? = nil
local prongs: { Part } = {}
local caps: { Part } = {}
local bands: { Part } = {}
local pouch: Part? = nil
local ballPreview: Part? = nil
local spot: Part? = nil
local spotAttachment: Attachment? = nil
local guideBeam: Beam? = nil
local arrowGui: BillboardGui? = nil
local arrowLabel: TextLabel? = nil
local rootAttachment: Attachment? = nil
local controls: any = nil

-- Phase 9：ステージ2（城）の大砲（見た目だけ。ステージの Launcher が "Cannon" のときスリングショットの代わりに出す）
local CANNON = C.Cannon
type CannonParts = {
	barrel: Part,
	rings: { Part },
	knob: Part,
	cheeks: { Part },
	wheels: { Part },
	axle: Part,
}
local cannon: CannonParts? = nil

-- 第3弾 Phase A：ステージ3のリニア電磁カタパルト（見た目だけ。レールの壁・上のレール・底板・青白く光るリング状のコイル）
local CATAPULT = C.Catapult
type CatapultParts = {
	plate: Part,
	walls: { Part },
	rails: { Part },
	coils: { { part: Part, ring: number, angle: number } },
}
local catapult: CatapultParts? = nil

-- 第3弾 Phase B：ステージ4の古代大型バリスタ（見た目だけ。台座・両脇の梁・前の横木・後ろへそる2本の腕と、腕の先から玉の後ろへ引く縄）
local BALLISTA = C.Ballista
type BallistaParts = {
	plate: Part,
	walls: { Part },
	rails: { Part },
	ribs: { Part },
	cross: Part,
	limbs: { Part },
	tips: { Part },
	strings: { Part },
}
local ballista: BallistaParts? = nil

-- 第3弾 Phase C：ステージ5のロケット発射台（見た目だけ。金属の台・両脇の誘導塔・上の横梁・玉の後ろの噴射口・縁の光る帯）
local ROCKETPAD = C.RocketPad
type RocketPadParts = {
	plate: Part,
	towers: { Part },
	lamps: { Part },
	beam: Part,
	stripes: { Part },
	nozzles: { Part },
	glows: { Part },
}
local rocketPad: RocketPadParts? = nil

-- 現在のステージの発射台の種類（サーバーがプレイヤーの属性 StageId で知らせる）："Slingshot" | "Cannon" | "Catapult"
local function launcherKind(): string
	local stageId = Players.LocalPlayer:GetAttribute("StageId")
	for _, stage in Config.Stages do
		if stage.Id == stageId then
			return stage.Launcher
		end
	end
	return "Slingshot"
end

local function isCannonStage(): boolean
	return launcherKind() == "Cannon"
end

-- ============================================================
-- 部品
-- ============================================================

local function newPart(name: string, shape: Enum.PartType, size: Vector3, color: Color3, material: Enum.Material, parent: Instance): Part
	local part = Instance.new("Part")
	part.Name = name
	part.Shape = shape
	part.Size = size
	part.Anchored = true
	part.CanCollide = false
	part.CanQuery = false
	part.CanTouch = false
	part.Color = color
	part.Material = material
	part.TopSurface = Enum.SurfaceType.Smooth
	part.BottomSurface = Enum.SurfaceType.Smooth
	part.Parent = parent
	return part
end

local function createModel()
	local f = Instance.new("Folder")
	f.Name = "DSA_Launcher"
	f.Parent = Workspace
	folder = f

	-- スリングショット：台座・2本の支柱（上に金具）・ゴム2本・玉を包む革。大きさは placeModel で決める
	base = newPart("Base", Enum.PartType.Block, Vector3.one, C.WoodColor, Enum.Material.Wood, f)
	for i = 1, 2 do
		table.insert(prongs, newPart(`Prong{i}`, Enum.PartType.Block, Vector3.one, C.WoodColor, Enum.Material.Wood, f))
		table.insert(caps, newPart(`Cap{i}`, Enum.PartType.Ball, Vector3.one * (C.ProngWidth * 1.4), C.CapColor, Enum.Material.Metal, f))
		table.insert(bands, newPart(`Band{i}`, Enum.PartType.Block, Vector3.one, C.BandColor, Enum.Material.Fabric, f))
	end
	pouch = newPart("Pouch", Enum.PartType.Block, Vector3.one, C.PouchColor, Enum.Material.Fabric, f)

	-- 大砲：砲身（円柱）・補強の輪3本・砲尾の突起・台車の側板2枚・車輪2つ・車軸
	local rings: { Part } = {}
	for i = 1, 3 do
		table.insert(rings, newPart(`CannonRing{i}`, Enum.PartType.Cylinder, Vector3.one, CANNON.RingColor, Enum.Material.Metal, f))
	end
	local cheeks: { Part } = {}
	local wheels: { Part } = {}
	for i = 1, 2 do
		table.insert(cheeks, newPart(`CannonCheek{i}`, Enum.PartType.Block, CANNON.CheekSize, CANNON.WoodColor, Enum.Material.Wood, f))
		table.insert(wheels, newPart(`CannonWheel{i}`, Enum.PartType.Cylinder, Vector3.new(CANNON.WheelWidth, CANNON.WheelDiameter, CANNON.WheelDiameter), CANNON.WoodColor, Enum.Material.Wood, f))
	end
	cannon = {
		barrel = newPart("CannonBarrel", Enum.PartType.Cylinder, Vector3.new(CANNON.BarrelLength, CANNON.BarrelDiameter, CANNON.BarrelDiameter), CANNON.BronzeColor, Enum.Material.Metal, f),
		rings = rings,
		knob = newPart("CannonKnob", Enum.PartType.Ball, Vector3.one * CANNON.KnobDiameter, CANNON.BronzeColor, Enum.Material.Metal, f),
		cheeks = cheeks,
		wheels = wheels,
		axle = newPart("CannonAxle", Enum.PartType.Cylinder, Vector3.one, CANNON.IronColor, Enum.Material.Metal, f),
	}

	-- リニア電磁カタパルト：底板・両脇の壁と上のレール・青白く光るリング状のコイル（棒を円に並べる）
	local walls: { Part } = {}
	local rails: { Part } = {}
	for i = 1, 2 do
		table.insert(walls, newPart(`CatapultWall{i}`, Enum.PartType.Block, Vector3.one, CATAPULT.DarkColor, Enum.Material.Metal, f))
		table.insert(rails, newPart(`CatapultRail{i}`, Enum.PartType.Block, Vector3.one, CATAPULT.MetalColor, Enum.Material.Metal, f))
	end
	local coils: { { part: Part, ring: number, angle: number } } = {}
	for ring = 1, CATAPULT.CoilCount do
		for k = 0, CATAPULT.CoilSegments - 1 do
			local seg = newPart(`CatapultCoil{ring}_{k}`, Enum.PartType.Block, Vector3.one, CATAPULT.CoilColor, Enum.Material.Neon, f)
			seg.CastShadow = false
			table.insert(coils, { part = seg, ring = ring, angle = k / CATAPULT.CoilSegments * 2 * math.pi })
		end
	end
	catapult = {
		plate = newPart("CatapultPlate", Enum.PartType.Block, Vector3.one, CATAPULT.DarkColor, Enum.Material.Metal, f),
		walls = walls,
		rails = rails,
		coils = coils,
	}

	-- 古代大型バリスタ：台座・両脇の壁と梁・補強材・前の横木・腕2本と先の金具・縄2本
	local bWalls: { Part } = {}
	local bRails: { Part } = {}
	local bLimbs: { Part } = {}
	local bTips: { Part } = {}
	local bStrings: { Part } = {}
	local bRibs: { Part } = {}
	for i = 1, 2 do
		table.insert(bWalls, newPart(`BallistaWall{i}`, Enum.PartType.Block, Vector3.one, BALLISTA.DarkWoodColor, Enum.Material.Wood, f))
		table.insert(bRails, newPart(`BallistaRail{i}`, Enum.PartType.Block, Vector3.one, BALLISTA.WoodColor, Enum.Material.Wood, f))
		table.insert(bLimbs, newPart(`BallistaLimb{i}`, Enum.PartType.Block, Vector3.one, BALLISTA.WoodColor, Enum.Material.Wood, f))
		table.insert(bTips, newPart(`BallistaTip{i}`, Enum.PartType.Ball, Vector3.one * BALLISTA.TipSize, BALLISTA.BronzeColor, Enum.Material.Metal, f))
		table.insert(bStrings, newPart(`BallistaString{i}`, Enum.PartType.Block, Vector3.one, BALLISTA.RopeColor, Enum.Material.Fabric, f))
	end
	for i = 1, BALLISTA.RibCount do
		table.insert(bRibs, newPart(`BallistaRib{i}`, Enum.PartType.Block, Vector3.one, BALLISTA.DarkWoodColor, Enum.Material.Wood, f))
	end
	local rTowers: { Part } = {}
	local rLamps: { Part } = {}
	local rStripes: { Part } = {}
	local rNozzles: { Part } = {}
	local rGlows: { Part } = {}
	for i = 1, 2 do
		table.insert(rTowers, newPart(`RocketTower{i}`, Enum.PartType.Block, Vector3.one, ROCKETPAD.MetalColor, Enum.Material.Metal, f))
		table.insert(rLamps, newPart(`RocketLamp{i}`, Enum.PartType.Ball, Vector3.one * 2.4, ROCKETPAD.GlowColor, Enum.Material.Neon, f))
	end
	for i = 1, 5 do
		table.insert(rStripes, newPart(`RocketStripe{i}`, Enum.PartType.Block, Vector3.one, if i % 2 == 0 then ROCKETPAD.DarkColor else ROCKETPAD.StripeColor, Enum.Material.SmoothPlastic, f))
	end
	for i = 1, ROCKETPAD.NozzleCount do
		table.insert(rNozzles, newPart(`RocketNozzle{i}`, Enum.PartType.Cylinder, Vector3.one, ROCKETPAD.DarkColor, Enum.Material.Metal, f))
	end
	for i = 1, ROCKETPAD.GlowCount do
		table.insert(rGlows, newPart(`RocketGlow{i}`, Enum.PartType.Block, Vector3.one, ROCKETPAD.GlowColor, Enum.Material.Neon, f))
	end
	rocketPad = {
		plate = newPart("RocketPlate", Enum.PartType.Block, Vector3.one, ROCKETPAD.DarkColor, Enum.Material.DiamondPlate, f),
		towers = rTowers,
		lamps = rLamps,
		beam = newPart("RocketBeam", Enum.PartType.Block, Vector3.one, ROCKETPAD.MetalColor, Enum.Material.Metal, f),
		stripes = rStripes,
		nozzles = rNozzles,
		glows = rGlows,
	}
	ballista = {
		plate = newPart("BallistaPlate", Enum.PartType.Block, Vector3.one, BALLISTA.DarkWoodColor, Enum.Material.Wood, f),
		walls = bWalls,
		rails = bRails,
		ribs = bRibs,
		cross = newPart("BallistaCross", Enum.PartType.Block, Vector3.one, BALLISTA.BronzeColor, Enum.Material.Metal, f),
		limbs = bLimbs,
		tips = bTips,
		strings = bStrings,
	}

	-- 発射前の玉：発射位置に置く
	local ball = newPart("BallPreview", Enum.PartType.Ball, Vector3.one * (Config.BulletRadius * 2 * Config.BulletVisualScale), Config.BulletVisualColor, Config.BulletVisualMaterial, f)
	ballPreview = ball

	-- 導線：立つ位置の光る輪
	local s = newPart("SetSpot", Enum.PartType.Cylinder, Vector3.new(0.1, C.SpotDiameter, C.SpotDiameter), C.SpotColor, Enum.Material.Neon, f)
	s.Transparency = 0.3
	s.CastShadow = false
	spot = s
	local sa = Instance.new("Attachment")
	sa.Name = "GuideEnd"
	sa.Parent = s
	spotAttachment = sa

	-- 導線：発射台の上の矢印（▼ と「発射台」）
	local anchor = newPart("ArrowAnchor", Enum.PartType.Block, Vector3.one * 0.2, Color3.new(), Enum.Material.SmoothPlastic, f)
	anchor.Transparency = 1
	local gui = Instance.new("BillboardGui")
	gui.Name = "LauncherArrow"
	gui.Size = C.ArrowSize
	gui.AlwaysOnTop = true
	gui.LightInfluence = 0
	gui.Adornee = anchor
	gui.Parent = anchor
	local label = Instance.new("TextLabel")
	label.BackgroundTransparency = 1
	label.Size = UDim2.fromScale(1, 1)
	label.Font = Enum.Font.GothamBlack
	label.TextScaled = true
	label.TextColor3 = C.SpotColor
	label.TextStrokeTransparency = 0
	label.Text = `{Locale.get("LauncherTag")}\n▼`
	label.Parent = gui
	arrowGui = gui
	arrowLabel = label
end

-- キャラクターの HumanoidRootPart（なければ nil）
local function getRoot(): BasePart?
	local character = Players.LocalPlayer.Character
	if not character then
		return nil
	end
	local root = character:FindFirstChild("HumanoidRootPart")
	return if root and root:IsA("BasePart") then root else nil
end

local function getHumanoid(): Humanoid?
	local character = Players.LocalPlayer.Character
	return if character then character:FindFirstChildOfClass("Humanoid") else nil
end

-- キャラクターの操作（移動・ジャンプ）を有効／無効にする（PlayerModule の Controls）
local function getControls(): any
	if not controls then
		local ok, result = pcall(function(): any
			-- 待たない：PlayerModule が無いプレースでは WaitForChild が毎回5秒止まり、
			-- 発射台ボタンを押してから歩き出すまで5秒かかっていた
			local playerScripts = Players.LocalPlayer:FindFirstChild("PlayerScripts")
			local module = playerScripts and playerScripts:FindFirstChild("PlayerModule")
			if not module then
				return nil
			end
			return (require :: any)(module):GetControls()
		end)
		if ok then
			controls = result
		else
			warn(`[Launcher] controls not available: {result}`)
		end
	end
	return controls
end

local function setControlsEnabled(enabled: boolean)
	local c = getControls()
	if c then
		if enabled then
			c:Enable()
		else
			c:Disable()
		end
	end
end

-- 発射台の向き・位置（照準の位置と角度から）
type Pose = {
	launch: Vector3, -- 玉の中心
	dir: Vector3, -- 発射方向（水平の単位ベクトル）
	standPos: Vector3, -- キャラクターが立つ位置（床面）
}

local function ballRadius(): number
	return Config.BulletRadius * Config.BulletVisualScale
end

local function currentPose(): Pose
	local x, angle = getAim()
	local launch = Vector3.new(x, Config.BulletFlightY, Config.LaunchLineZ)
	local dir = Reflection.directionFromAngle(angle)
	local back = ballRadius() + C.PouchSize.Z + C.StandGap
	local stand = launch - dir * back
	-- 壁際・最大角度でも、立つ位置が反射壁にめり込まないようにする
	-- 角度が大きいときも、街との境の見えない柵より手前（フィールドの側）に立たせる
	local limit = Config.ArenaHalfWidth - 2
	local minZ = Config.LaunchLineZ + Config.Field.FrontGap + 2.5
	-- ローカル座標で求めてから、自分のアリーナの原点を足してワールド座標で返す
	local o = ArenaClient.origin()
	return { launch = o + launch, dir = dir, standPos = o + Vector3.new(math.clamp(stand.X, -limit, limit), Config.FloorTopY, math.max(stand.Z, minZ)) }
end

-- スリングショット・大砲の部品の表示を切り替える（隠すほうは透明にするだけ）
local function setVisible(parts: { Part }, visible: boolean)
	for _, part in parts do
		part.Transparency = if visible then 0 else 1
	end
end

local function slingshotParts(): { Part }
	local list: { Part } = {}
	for _, group in { prongs, caps, bands } do
		for _, part in group do
			table.insert(list, part)
		end
	end
	local b, p = base, pouch
	if b then
		table.insert(list, b)
	end
	if p then
		table.insert(list, p)
	end
	return list
end

local function cannonPartList(c: CannonParts): { Part }
	local list: { Part } = { c.barrel, c.knob, c.axle }
	for _, group in { c.rings, c.cheeks, c.wheels } do
		for _, part in group do
			table.insert(list, part)
		end
	end
	return list
end

-- 大砲：砲身の軸は発射方向。玉（発射位置）は砲口から前半分をのぞかせる
local function placeCannon(c: CannonParts, pose: Pose)
	local dir = pose.dir
	local launch = pose.launch
	local right = dir:Cross(Vector3.yAxis).Unit
	local floorY = Config.FloorTopY
	-- 砲身の向き：円柱の軸（X）を発射方向へ
	local axis = CFrame.lookAt(launch, launch + dir) * CFrame.Angles(0, math.rad(90), 0)
	local mouth = CANNON.MouthAhead
	local len = CANNON.BarrelLength
	local center = launch + dir * (mouth - len / 2)
	c.barrel.CFrame = axis - launch + center
	local ringDia = CANNON.BarrelDiameter + CANNON.RingExtra
	for i, t in { 0, 0.5, 1 } do
		local ring = c.rings[i]
		if ring then
			ring.Size = Vector3.new(CANNON.RingWidth, ringDia, ringDia)
			ring.CFrame = axis - launch + (launch + dir * (mouth - CANNON.RingWidth / 2 - t * (len - CANNON.RingWidth)))
		end
	end
	c.knob.CFrame = CFrame.new(launch + dir * (mouth - len - CANNON.KnobDiameter * 0.3))
	-- 台車：砲身の両脇の側板と車輪（車輪の軸は横向き）
	local halfSpan = CANNON.BarrelDiameter / 2 + CANNON.CheekSize.X / 2
	local mid = Vector3.new(center.X, floorY, center.Z)
	for i = 1, 2 do
		local side = if i == 1 then -1 else 1
		local cheek = c.cheeks[i]
		if cheek then
			local p = mid + right * (side * halfSpan) + Vector3.new(0, CANNON.CheekSize.Y / 2, 0)
			cheek.CFrame = CFrame.lookAt(p, p + dir)
		end
		local wheel = c.wheels[i]
		if wheel then
			local p = mid + right * (side * (halfSpan + CANNON.CheekSize.X / 2 + CANNON.WheelWidth / 2)) + Vector3.new(0, CANNON.WheelDiameter / 2, 0)
			wheel.CFrame = CFrame.lookAt(p, p + right) * CFrame.Angles(0, math.rad(90), 0)
		end
	end
	local axleLength = 2 * (halfSpan + CANNON.CheekSize.X / 2 + CANNON.WheelWidth)
	c.axle.Size = Vector3.new(axleLength, 1, 1)
	local ap = mid + Vector3.new(0, CANNON.WheelDiameter / 2, 0)
	c.axle.CFrame = CFrame.lookAt(ap, ap + right) * CFrame.Angles(0, math.rad(90), 0)
end

local function catapultPartList(c: CatapultParts): { Part }
	local list: { Part } = { c.plate }
	for _, group in { c.walls, c.rails } do
		for _, part in group do
			table.insert(list, part)
		end
	end
	for _, seg in c.coils do
		table.insert(list, seg.part)
	end
	return list
end

-- カタパルト：玉は両脇のレールの間を、リング状のコイルをくぐって前へ飛ぶ
local function placeCatapult(c: CatapultParts, pose: Pose)
	local dir = pose.dir
	local launch = pose.launch
	local floorY = Config.FloorTopY
	local coilRadius = ballRadius() + CATAPULT.CoilExtra
	local railOffset = coilRadius + CATAPULT.RailGap + CATAPULT.RailWidth / 2
	local length = CATAPULT.RailLength
	local center = launch + dir * (length / 2 - CATAPULT.RailBehind)
	local flat = Vector3.new(center.X, floorY, center.Z)
	local frame = CFrame.lookAt(flat, flat + dir)
	c.plate.Size = Vector3.new(2 * railOffset + CATAPULT.RailWidth, CATAPULT.PlateHeight, length)
	c.plate.CFrame = frame * CFrame.new(0, CATAPULT.PlateHeight / 2, 0)
	local wallHeight = launch.Y - floorY
	for i = 1, 2 do
		local side = if i == 1 then -1 else 1
		local wall = c.walls[i]
		wall.Size = Vector3.new(CATAPULT.PillarWidth, wallHeight, length * 0.92)
		wall.CFrame = frame * CFrame.new(side * railOffset, wallHeight / 2, 0)
		local rail = c.rails[i]
		rail.Size = Vector3.new(CATAPULT.RailWidth, CATAPULT.RailWidth, length)
		rail.CFrame = frame * CFrame.new(side * railOffset, wallHeight + CATAPULT.RailWidth / 2, 0)
	end
	-- コイル：玉の前方に等間隔。軸は発射方向。床より下に出る棒は隠す
	local segLength = 2 * math.pi * coilRadius / CATAPULT.CoilSegments * 1.1
	for _, seg in c.coils do
		local ringCenter = launch + dir * (CATAPULT.CoilFirstAhead + (seg.ring - 1) * CATAPULT.CoilSpacing)
		local cf = CFrame.lookAt(ringCenter, ringCenter + dir) * CFrame.Angles(0, 0, seg.angle) * CFrame.new(0, coilRadius, 0)
		seg.part.Size = Vector3.new(segLength, CATAPULT.CoilThickness, CATAPULT.CoilThickness)
		seg.part.CFrame = cf
		local below = cf.Position.Y < floorY + 0.4
		seg.part.Transparency = if below then 1 else 0
	end
end

local function ballistaPartList(c: BallistaParts): { Part }
	local list: { Part } = { c.plate, c.cross }
	for _, group in { c.walls, c.rails, c.ribs, c.limbs, c.tips, c.strings } do
		for _, part in group do
			table.insert(list, part)
		end
	end
	return list
end

-- バリスタ：玉は両脇の梁の間。前の横木の両端から腕が後ろへそり、先の金具から縄が玉の後ろへ引き絞られる
-- （照準中は玉の後ろ。発射後は腕の先の間にまっすぐ張る）
local function placeBallista(c: BallistaParts, pose: Pose)
	local dir = pose.dir
	local launch = pose.launch
	local floorY = Config.FloorTopY
	local radius = ballRadius()
	local right = dir:Cross(Vector3.yAxis).Unit
	local railOffset = radius + BALLISTA.RailGap + BALLISTA.RailWidth / 2
	local length = BALLISTA.RailLength
	local center = launch + dir * (length / 2 - BALLISTA.RailBehind)
	local flat = Vector3.new(center.X, floorY, center.Z)
	local frame = CFrame.lookAt(flat, flat + dir)
	c.plate.Size = Vector3.new(2 * railOffset + BALLISTA.RailWidth, BALLISTA.PlateHeight, length)
	c.plate.CFrame = frame * CFrame.new(0, BALLISTA.PlateHeight / 2, 0)
	local wallHeight = launch.Y - floorY - radius * 0.35
	for i = 1, 2 do
		local side = if i == 1 then -1 else 1
		c.walls[i].Size = Vector3.new(BALLISTA.PillarWidth, wallHeight, length * 0.9)
		c.walls[i].CFrame = frame * CFrame.new(side * railOffset, wallHeight / 2, 0)
		c.rails[i].Size = Vector3.new(BALLISTA.RailWidth, BALLISTA.RailWidth, length)
		c.rails[i].CFrame = frame * CFrame.new(side * railOffset, wallHeight + BALLISTA.RailWidth / 2, 0)
	end
	for i, rib in c.ribs do
		local t = (i - 0.5) / #c.ribs
		rib.Size = Vector3.new(2 * railOffset, BALLISTA.PillarWidth, BALLISTA.PillarWidth)
		rib.CFrame = frame * CFrame.new(0, wallHeight * 0.35, length * (0.5 - t))
	end
	-- 前の横木（青銅の帯）：玉の中心より前
	local crossOffset = launch + dir * BALLISTA.CrossAhead
	local crossWidth = 2 * (radius + BALLISTA.LimbOut * 0.45)
	local crossY = launch.Y - radius * 0.2
	c.cross.Size = Vector3.new(crossWidth, BALLISTA.CrossThickness, BALLISTA.CrossThickness)
	c.cross.CFrame = CFrame.lookAt(Vector3.new(crossOffset.X, crossY, crossOffset.Z), Vector3.new(crossOffset.X, crossY, crossOffset.Z) + dir)
	-- 腕：横木の端から、外へ広がりながら後ろへそる。先の金具から縄
	local stringEnd = if state == "Aiming"
		then Vector3.new(launch.X, launch.Y, launch.Z) - dir * (radius + 0.4)
		else nil
	for i = 1, 2 do
		local side = if i == 1 then -1 else 1
		local from = Vector3.new(crossOffset.X, crossY, crossOffset.Z) + right * (side * crossWidth / 2)
		local tip = Vector3.new(launch.X, crossY, launch.Z) + dir * (BALLISTA.CrossAhead - BALLISTA.LimbBack) + right * (side * (radius + BALLISTA.LimbOut))
		local limb = c.limbs[i]
		local limbLength = (tip - from).Magnitude
		limb.Size = Vector3.new(BALLISTA.LimbWidth, BALLISTA.LimbWidth, limbLength)
		limb.CFrame = CFrame.lookAt((from + tip) / 2, tip)
		c.tips[i].CFrame = CFrame.new(tip)
		local target = stringEnd or Vector3.new(launch.X, crossY, launch.Z) + dir * (BALLISTA.CrossAhead - BALLISTA.LimbBack)
		local str = c.strings[i]
		local strLength = (target - tip).Magnitude
		str.Size = Vector3.new(BALLISTA.StringWidth, BALLISTA.StringWidth, math.max(strLength, 0.1))
		str.CFrame = CFrame.lookAt((tip + target) / 2, target)
	end
end

local function rocketPadPartList(c: RocketPadParts): { Part }
	local list: { Part } = { c.plate, c.beam }
	for _, group in { c.towers, c.lamps, c.stripes, c.nozzles, c.glows } do
		for _, part in group do
			table.insert(list, part)
		end
	end
	return list
end

-- ロケット発射台：金属の台に、玉の両脇の誘導塔（てっぺんに青い灯り）と、その上をつなぐ横梁（警告の縞）。
-- 玉の後ろに噴射口、台の縁に光る帯
local function placeRocketPad(c: RocketPadParts, pose: Pose)
	local dir = pose.dir
	local launch = pose.launch
	local floorY = Config.FloorTopY
	local radius = ballRadius()
	local right = dir:Cross(Vector3.yAxis).Unit
	local towerOffset = radius + ROCKETPAD.TowerGap + ROCKETPAD.TowerWidth / 2
	local length = ROCKETPAD.PadLength
	local center = launch + dir * (length / 2 - ROCKETPAD.PadBehind)
	local flat = Vector3.new(center.X, floorY, center.Z)
	local frame = CFrame.lookAt(flat, flat + dir)
	local plateWidth = 2 * towerOffset + ROCKETPAD.TowerWidth * 3
	c.plate.Size = Vector3.new(plateWidth, ROCKETPAD.PlateHeight, length)
	c.plate.CFrame = frame * CFrame.new(0, ROCKETPAD.PlateHeight / 2, 0)
	-- 塔：玉の少し前に立つ。高さは玉の中心の高さの倍率
	local towerHeight = (launch.Y - floorY) * ROCKETPAD.TowerHeightScale
	local towerZ = -(ROCKETPAD.BeamAhead)
	for i = 1, 2 do
		local side = if i == 1 then -1 else 1
		c.towers[i].Size = Vector3.new(ROCKETPAD.TowerWidth, towerHeight, ROCKETPAD.TowerWidth)
		c.towers[i].CFrame = CFrame.lookAt(Vector3.new(launch.X, floorY, launch.Z), Vector3.new(launch.X, floorY, launch.Z) + dir) * CFrame.new(side * towerOffset, towerHeight / 2, towerZ)
		c.lamps[i].CFrame = CFrame.lookAt(Vector3.new(launch.X, floorY, launch.Z), Vector3.new(launch.X, floorY, launch.Z) + dir) * CFrame.new(side * towerOffset, towerHeight + 1, towerZ)
	end
	-- 横梁：塔の上でつなぐ。警告の縞を並べる
	local beamFrame = CFrame.lookAt(Vector3.new(launch.X, floorY, launch.Z), Vector3.new(launch.X, floorY, launch.Z) + dir) * CFrame.new(0, towerHeight - ROCKETPAD.BeamThickness / 2, towerZ)
	c.beam.Size = Vector3.new(2 * towerOffset + ROCKETPAD.TowerWidth, ROCKETPAD.BeamThickness, ROCKETPAD.TowerWidth)
	c.beam.CFrame = beamFrame
	local stripeCount = #c.stripes
	local span = 2 * towerOffset - ROCKETPAD.TowerWidth
	for i, stripe in c.stripes do
		local w = span / stripeCount
		stripe.Size = Vector3.new(w, ROCKETPAD.BeamThickness * 0.7, ROCKETPAD.TowerWidth + 0.2)
		stripe.CFrame = beamFrame * CFrame.new(-span / 2 + (i - 0.5) * w, 0, 0)
	end
	-- 噴射口：玉の後ろの床に、円（軸は上）を並べる
	for i, nozzle in c.nozzles do
		local k = (i - (#c.nozzles + 1) / 2) * (ROCKETPAD.NozzleDiameter + 1)
		local pos = launch - dir * (radius + ROCKETPAD.NozzleLength / 2) + right * k
		nozzle.Size = Vector3.new(ROCKETPAD.NozzleLength, ROCKETPAD.NozzleDiameter, ROCKETPAD.NozzleDiameter)
		local np = Vector3.new(pos.X, floorY + ROCKETPAD.PlateHeight + ROCKETPAD.NozzleDiameter / 2, pos.Z)
		nozzle.CFrame = CFrame.lookAt(np, np + dir) * CFrame.Angles(0, math.rad(90), 0)
	end
	-- 台の縁の光る帯：左右の縁に並べる
	for i, glow in c.glows do
		local side = if i % 2 == 1 then -1 else 1
		local row = math.ceil(i / 2)
		local z = length / 2 - (row - 0.5) * (length / (#c.glows / 2))
		glow.Size = Vector3.new(0.6, 0.4, length / (#c.glows / 2) * 0.6)
		glow.CFrame = frame * CFrame.new(side * (plateWidth / 2 - 0.5), ROCKETPAD.PlateHeight + 0.2, z)
	end
end

local function placeModel(pose: Pose)
	-- 発射台の種類：スリングショット（町）・大砲（城）・カタパルト（美術館）。使わないものは隠す
	local kind = launcherKind()
	local c = cannon
	if c then
		local useCannon = kind == "Cannon"
		setVisible(cannonPartList(c), useCannon)
		if useCannon then
			placeCannon(c, pose)
		end
	end
	local cat = catapult
	if cat then
		local useCatapult = kind == "Catapult"
		if useCatapult then
			placeCatapult(cat, pose)
		else
			setVisible(catapultPartList(cat), false)
		end
	end
	local bal = ballista
	if bal then
		local useBallista = kind == "Ballista"
		if useBallista then
			setVisible(ballistaPartList(bal), true)
			placeBallista(bal, pose)
		else
			setVisible(ballistaPartList(bal), false)
		end
	end
	local rp = rocketPad
	if rp then
		local useRocket = kind == "RocketPad"
		if useRocket then
			setVisible(rocketPadPartList(rp), true)
			placeRocketPad(rp, pose)
		else
			setVisible(rocketPadPartList(rp), false)
		end
	end
	setVisible(slingshotParts(), kind ~= "Cannon" and kind ~= "Catapult" and kind ~= "Ballista" and kind ~= "RocketPad")

	local dir = pose.dir
	local launch = pose.launch
	local radius = ballRadius()
	local right = dir:Cross(Vector3.yAxis).Unit
	local floorY = Config.FloorTopY
	local topY = launch.Y + C.ProngTop
	local prongHeight = topY - floorY
	-- 支柱は玉より前（発射方向）に、玉が間を通れる間隔で立てる
	local halfSpan = radius + C.ProngGap + C.ProngWidth / 2
	local fork = Vector3.new(launch.X, floorY, launch.Z) + dir * C.ForkAhead
	local tops: { Vector3 } = {}
	for i = 1, 2 do
		local side = if i == 1 then -1 else 1
		local foot = fork + right * (side * halfSpan)
		local prong = prongs[i]
		if prong then
			prong.Size = Vector3.new(C.ProngWidth, prongHeight, C.ProngWidth)
			prong.CFrame = CFrame.lookAt(foot, foot + dir) * CFrame.new(0, prongHeight / 2, 0)
		end
		local top = foot + Vector3.new(0, prongHeight, 0)
		tops[i] = top
		local cap = caps[i]
		if cap then
			cap.CFrame = CFrame.new(top)
		end
	end
	-- 台座：2本の支柱の足元をつなぐ（低いので、飛ぶ玉の下を通る見た目になる）
	local b = base
	if b then
		local height = math.min(C.BaseSize.Y, Config.BulletHoverGap + radius * 0.5)
		b.Size = Vector3.new(halfSpan * 2 + C.ProngWidth * 2, height, C.BaseSize.Z)
		b.CFrame = CFrame.lookAt(fork, fork + dir) * CFrame.new(0, height / 2, 0)
	end
	-- 革：照準中は玉の後ろで引き絞る。発射後は支柱の間に戻る
	local pouchWidth = radius * 1.6
	-- 革は低く細い帯にする（大きな板だと、後ろのカメラから玉が隠れて「玉が消えた」ように見えた）
	local pouchHeight = radius * C.PouchHeightRatio
	local pouchY = launch.Y - radius * C.PouchDrop
	local pouchCenter = if state == "Aiming"
		then Vector3.new(launch.X, pouchY, launch.Z) - dir * (radius * 0.8 + C.PouchSize.Z / 2)
		else Vector3.new(fork.X, pouchY, fork.Z)
	local p = pouch
	if p then
		p.Size = Vector3.new(pouchWidth, pouchHeight, C.PouchSize.Z)
		p.CFrame = CFrame.lookAt(pouchCenter, pouchCenter + dir)
	end
	-- ゴム：支柱の上から革の両端へ
	for i = 1, 2 do
		local side = if i == 1 then -1 else 1
		local from = tops[i] - Vector3.new(0, C.ProngWidth, 0)
		local to = pouchCenter + right * (side * pouchWidth / 2)
		local band = bands[i]
		if band then
			local length = (to - from).Magnitude
			band.Size = Vector3.new(C.BandWidth, C.BandWidth, math.max(length, 0.1))
			band.CFrame = CFrame.lookAt((from + to) / 2, to)
		end
	end
	local ball = ballPreview
	if ball then
		BulletStyle.apply(ball)
		ball.CFrame = CFrame.new(launch)
		-- 発射前（照準中）だけ玉を見せる。発射後はサーバーの弾の表示（ShownBullet）が玉になる
		ball.Transparency = if state == "Aiming" then 0 else 1
	end
end

-- 導線（輪・光る線・矢印）：照準中でまだセットしていない間だけ
local function updateGuide(pose: Pose, root: BasePart?)
	local show = state == "Aiming" and not ready
	local s = spot
	if s then
		local pulse = 1 + C.SpotPulse * math.sin(os.clock() * 6)
		s.Size = Vector3.new(0.1, C.SpotDiameter * pulse, C.SpotDiameter * pulse)
		s.CFrame = CFrame.new(pose.standPos + Vector3.new(0, 0.06, 0)) * CFrame.Angles(0, 0, math.rad(90))
		s.Transparency = if show then (if near then 0.1 else 0.3) else 1
	end
	local gui = arrowGui
	if gui then
		gui.Enabled = show and not near
		local anchor = gui.Adornee
		if anchor and anchor:IsA("BasePart") then
			local bob = C.ArrowBob * math.sin(os.clock() * 4)
			local top = pose.launch
			anchor.CFrame = CFrame.new(top.X, Config.FloorTopY + C.ArrowHeight + bob, top.Z)
		end
	end
	local label = arrowLabel
	if label then
		label.Text = `{Locale.get("LauncherTag")}\n▼`
	end

	-- キャラクターから立つ位置への光る線（Beam）
	local beam = guideBeam
	local endAttachment = spotAttachment
	if root and endAttachment then
		local a0 = rootAttachment
		if not a0 or a0.Parent ~= root then
			local attachment = Instance.new("Attachment")
			attachment.Name = "DSA_GuideStart"
			attachment.Position = Vector3.new(0, -2, 0)
			attachment.Parent = root
			rootAttachment = attachment
			a0 = attachment
			if beam then
				beam:Destroy()
			end
			local newBeam = Instance.new("Beam")
			newBeam.Name = "DSA_Guide"
			newBeam.Attachment0 = attachment
			newBeam.Attachment1 = endAttachment
			newBeam.Color = ColorSequence.new(C.GuideColor)
			newBeam.Width0 = C.GuideWidth
			newBeam.Width1 = C.GuideWidth
			newBeam.FaceCamera = true
			newBeam.LightEmission = 1
			newBeam.Transparency = NumberSequence.new(0.2, 0.5)
			newBeam.Parent = folder
			guideBeam = newBeam
			beam = newBeam
		end
		if beam then
			beam.Enabled = show and not near
		end
	elseif beam then
		beam.Enabled = false
	end
end

-- セット中：キャラクターを発射台の後ろに立たせ続ける（クライアント所有なので位置はサーバーへ複製される）
local function pinCharacter(pose: Pose, root: BasePart)
	local humanoid = getHumanoid()
	local height = if humanoid then humanoid.HipHeight + root.Size.Y / 2 else 3
	local pos = pose.standPos + Vector3.new(0, height, 0)
	root.CFrame = CFrame.lookAt(pos, pos + pose.dir)
	root.AssemblyLinearVelocity = Vector3.zero
	root.AssemblyAngularVelocity = Vector3.zero
end

local function setReady(value: boolean)
	if ready == value then
		return
	end
	ready = value
	setControlsEnabled(not value)
	print(`[Launcher] ready: {value}`)
	onChanged()
end

local function onRenderStep()
	local pose = currentPose()
	placeModel(pose)
	local root = getRoot()

	local wasNear = near
	if root then
		local d = Vector3.new(root.Position.X - pose.standPos.X, 0, root.Position.Z - pose.standPos.Z).Magnitude
		near = d <= C.SetRange
	else
		near = false
	end

	if ready and root then
		pinCharacter(pose, root)
	end

	-- 立つ位置に入ったら、ボタンを押さなくても自動でセットする（歩いて来ても、▲で自動で来ても）
	if not near then
		autoSetBlocked = false -- 立つ位置から離れたら、また近づいたときに自動でセットする
	end
	if state == "Aiming" and not ready and near and root and not autoSetBlocked then
		local humanoid = getHumanoid()
		if humanoid and walking then
			humanoid:MoveTo(root.Position) -- 自動の歩きを止める
		end
		walking = false
		print("[Launcher] auto set (arrived at the stand spot)")
		setReady(true)
	end

	-- 自動で歩いている：時間内に着かなければ（何かに引っかかった）立つ位置へ移してセットする
	if walking then
		local humanoid = getHumanoid()
		if state ~= "Aiming" or ready or not humanoid or not root then
			walking = false
			if not ready then
				setControlsEnabled(true)
			end
		elseif os.clock() - walkStartedAt > C.WalkTimeout then
			print("[Launcher] walk timed out: moving to the stand spot")
			walking = false
			humanoid:MoveTo(root.Position)
			setReady(true) -- 次のフレームから pinCharacter で立つ位置に立つ
		elseif os.clock() - walkIssuedAt > 0.5 then
			-- 照準を動かしていなくても、念のため目的地を取り直して出し直す
			walkTarget = pose.standPos
			walkIssuedAt = os.clock()
			humanoid:MoveTo(walkTarget)
		end
	end
	-- 自動の歩きが終わったら、歩く速さを元に戻す
	local original = boostedFrom
	if not walking and original then
		boostedFrom = nil
		local humanoid = getHumanoid()
		if humanoid then
			humanoid.WalkSpeed = original
		end
	end
	updateGuide(pose, root)

	if near ~= wasNear then
		onChanged()
	end
end

-- ============================================================
-- 公開関数
-- ============================================================

function LauncherController.init(options: Options)
	getAim = options.getAim
	onChanged = options.onChanged
	createModel()
	RunService.RenderStepped:Connect(onRenderStep)

	-- PC：E キーでセット
	UserInputService.InputBegan:Connect(function(input: InputObject, processed: boolean)
		if not processed and input.KeyCode == Config.Keys.Set.Key and state == "Aiming" and not ready then
			LauncherController.requestSet()
		end
	end)
	-- 出現し直したら、セット中なら操作を止め直す
	Players.LocalPlayer.CharacterAdded:Connect(function()
		rootAttachment = nil
		task.defer(function()
			setControlsEnabled(not ready)
		end)
	end)
end

-- 発射台をセットする（照準中で、立つ位置に近いときだけ）
function LauncherController.requestSet()
	if state ~= "Aiming" or ready then
		print(`[Launcher] set ignored: state={state} ready={ready}`)
		return
	end
	autoSetBlocked = false
	if near then
		walking = false
		setReady(true)
		return
	end
	-- 遠いとき：立つ位置まで自動で歩き、着いたらセットする（スマホでスティックを使わなくても進める）
	local humanoid = getHumanoid()
	if not humanoid then
		return
	end
	-- 歩いている間は標準の操作を止める（止めないと、操作スクリプトが毎フレーム「止まる」入力を出して MoveTo を打ち消し、
	-- 1回目の押下では歩かず、2回押さないとセットできなかった）
	setControlsEnabled(false)
	if not boostedFrom then
		boostedFrom = humanoid.WalkSpeed
	end
	humanoid.WalkSpeed = math.max(humanoid.WalkSpeed, C.AutoWalkSpeed)
	walking = true
	walkTarget = currentPose().standPos
	walkStartedAt = os.clock()
	walkIssuedAt = os.clock()
	humanoid:MoveTo(walkTarget)
	print(`[Launcher] walking to the launcher: target={walkTarget} controls={controls ~= nil}`)
end

function LauncherController.setState(newState: Types.SessionState)
	local previous = state
	state = newState
	-- 新しい照準（次のショット・リトライ）とプレイ終了では、セットを解除してフィールドに戻す
	if (newState == "Aiming" and previous ~= "Aiming") or newState == "Finished" or newState == "Idle" then
		autoSetBlocked = false
		setReady(false)
	end
end

-- セットをやめる（✋）：キャラクターを自由に歩けるようにする。立つ位置から離れるまで自動でセットしない
-- stepBack：発射台から数歩下がって「① 発射台へ行こう」に戻す（✋）。途中終了のときは下がらない
function LauncherController.cancelSet(stepBack: boolean?)
	if state ~= "Aiming" or not ready then
		print(`[Launcher] cancel ignored: state={state} ready={ready}`)
		return
	end
	walking = false
	autoSetBlocked = true
	setReady(false)
	if stepBack == false then
		return
	end
	-- その場に立ったままだと「② セット」がすぐ出て、やめた気がしない。立つ位置の後ろ（フィールド側）へ歩かせる
	local humanoid = getHumanoid()
	local root = getRoot()
	if humanoid and root then
		local pose = currentPose()
		local back = ArenaClient.toLocal(pose.standPos - pose.dir * (C.SetRange + C.CancelStepBack))
		local f = Config.Field
		local limitX = f.HalfWidth - 6
		local maxZ = Config.LaunchLineZ + f.Depth - 6
		local target = ArenaClient.toWorld(Vector3.new(math.clamp(back.X, -limitX, limitX), Config.FloorTopY, math.min(back.Z, maxZ)))
		humanoid:MoveTo(target)
		print(`[Launcher] stepped back: target={target}`)
	end
end

function LauncherController.isReady(): boolean
	return ready
end

function LauncherController.isNear(): boolean
	return near
end

-- キャラクターの位置（カメラのフィールド表示に使う。なければ nil）
function LauncherController.getCharacterPosition(): Vector3?
	local root = getRoot()
	return if root then root.Position else nil
end

-- 発射の演出の位置（支柱の間）と向き
function LauncherController.getMuzzle(): (Vector3, Vector3)
	local pose = currentPose()
	if isCannonStage() then
		return pose.launch + pose.dir * CANNON.MouthAhead, pose.dir -- 大砲は砲口
	elseif launcherKind() == "Catapult" then
		return pose.launch + pose.dir * CATAPULT.CoilFirstAhead, pose.dir -- カタパルトは最初のコイル
	elseif launcherKind() == "Ballista" then
		return pose.launch + pose.dir * BALLISTA.CrossAhead, pose.dir -- バリスタは前の横木
	elseif launcherKind() == "RocketPad" then
		return pose.launch + pose.dir * ROCKETPAD.BeamAhead, pose.dir -- ロケット発射台は横梁の位置
	end
	return pose.launch + pose.dir * C.ForkAhead, pose.dir
end

return LauncherController
