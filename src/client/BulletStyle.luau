--!strict
-- 弾の見た目の種類（クライアントの見た目だけ。半径・物理・判定は変わらない）
-- ・標準：黒い鉄球（Config.BulletVisual*）
-- ・Plasma（ステージ3）：水色に光るネオンのコアと、違う角度で交差して回る細い黒い金属のリング 3 本
-- ステージの BulletStyle（Config.Stages）を、サーバーがプレイヤーの属性 StageId で知らせる

local AssetService = game:GetService("AssetService")
local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")

local Config = require(ReplicatedStorage:WaitForChild("Shared"):WaitForChild("Config"))

local P = Config.PlasmaBullet
local R = Config.RockBullet
local K = Config.RocketBullet

local BulletStyle = {}

type Rig = {
	ball: BasePart,
	segments: { { part: Part, ring: number, angle: number } },
	light: PointLight,
}

local rigs: { [BasePart]: Rig } = {}
local rocks: { [BasePart]: MeshPart } = {}
local rockState: { [BasePart]: { pos: Vector3, angle: number } } = {}
local rockTemplate: MeshPart? | boolean = nil
local rockPending: { [BasePart]: boolean } = {} -- メッシュの読み込み待ち（apply は毎フレーム呼ばれるので、二重に作らない）
-- ロケット弾：下の球は見えなくして（LocalTransparencyModifier）、飛ぶ向きにロケットの部品を重ねる
type RocketRig = { parts: { { part: Part, offset: CFrame } }, flame: Part, flameCore: Part, light: PointLight, dir: Vector3 }
local rockets: { [BasePart]: RocketRig } = {}
local connection: RBXScriptConnection? = nil
local startTime = os.clock()

-- 現在のステージの弾の見た目（標準なら nil）
function BulletStyle.current(): string?
	local stageId = Players.LocalPlayer:GetAttribute("StageId")
	for _, stage in Config.Stages do
		if stage.Id == stageId then
			return stage.BulletStyle
		end
	end
	return nil
end

local function ringFrame(index: number, t: number): CFrame
	local ring = P.Rings[index]
	local tilt = ring.tilt
	return CFrame.Angles(math.rad(tilt.X), math.rad(tilt.Y), math.rad(tilt.Z)) * CFrame.Angles(0, 0, math.rad(ring.spin * t))
end

local function update()
	local t = os.clock() - startTime
	for ball, rig in rigs do
		if ball.Parent == nil then
			rigs[ball] = nil
			continue
		end
		local hidden = ball.Transparency >= 1
		local radius = ball.Size.X / 2 * P.RingRadiusScale
		local origin = ball.CFrame.Rotation + ball.Position
		local frames: { CFrame } = {}
		for i = 1, #P.Rings do
			frames[i] = origin * ringFrame(i, t)
		end
		local length = 2 * math.pi * radius / P.RingSegments * 1.08
		for _, seg in rig.segments do
			seg.part.Transparency = if hidden then 1 else 0
			seg.part.Size = Vector3.new(length, P.RingThickness, P.RingThickness)
			seg.part.CFrame = (frames[seg.ring] :: CFrame) * CFrame.Angles(0, 0, seg.angle) * CFrame.new(0, radius, 0)
		end
	end
	for ball, rock in rocks do
		if ball.Parent == nil then
			rock:Destroy()
			rocks[ball] = nil
			rockState[ball] = nil
			continue
		end
		rock.Transparency = if ball.Transparency >= 1 then 1 else 0
		rock.Size = Vector3.one * (ball.Size.X * R.Scale)
		-- 動いている間だけ、進んだ距離に応じて転がる（止まっている玉は回さない）
		local state = rockState[ball]
		if not state then
			state = { pos = ball.Position, angle = 0 }
			rockState[ball] = state
		end
		local moved = (ball.Position - state.pos).Magnitude
		state.pos = ball.Position
		state.angle += moved / math.max(ball.Size.X / 2, 0.1) * R.SpinRate / 5
		rock.CFrame = ball.CFrame * CFrame.Angles(state.angle, state.angle * 0.6, 0)
	end
	for ball, rocket in rockets do
		if ball.Parent == nil then
			rockets[ball] = nil
			continue
		end
		local hidden = ball.Transparency >= 1
		local velocity = ball.AssemblyLinearVelocity
		local speed = velocity.Magnitude
		if speed > 6 then
			-- 飛ぶ向きへなめらかに向ける
			rocket.dir = rocket.dir:Lerp(velocity.Unit, 0.35)
			if rocket.dir.Magnitude < 0.01 then
				rocket.dir = velocity.Unit
			end
		end
		local dir = rocket.dir.Unit
		local d = ball.Size.X
		local frame = CFrame.lookAt(ball.Position, ball.Position + dir)
		for _, item in rocket.parts do
			item.part.Transparency = if hidden then 1 else 0
			item.part.CFrame = frame * item.offset
		end
		-- 炎：飛んでいる間だけ、ゆらめく
		local flying = speed > 6 and not hidden
		local flick = 0.85 + 0.3 * math.sin(os.clock() * 40)
		local flameLength = d * K.LengthScale * 0.42 * flick
		local tail = d * K.LengthScale * 0.5
		rocket.flame.Transparency = if flying then 0.15 else 1
		rocket.flame.Size = Vector3.new(flameLength, d * K.BodyScale * 0.8, d * K.BodyScale * 0.8)
		rocket.flame.CFrame = frame * CFrame.new(0, 0, tail + flameLength / 2) * CFrame.Angles(0, math.rad(90), 0)
		rocket.flameCore.Transparency = if flying then 0.1 else 1
		rocket.flameCore.Size = Vector3.new(flameLength * 0.7, d * K.BodyScale * 0.45, d * K.BodyScale * 0.45)
		rocket.flameCore.CFrame = frame * CFrame.new(0, 0, tail + flameLength * 0.35) * CFrame.Angles(0, math.rad(90), 0)
		rocket.light.Enabled = flying
	end
	if next(rigs) == nil and next(rocks) == nil and next(rockets) == nil and connection then
		connection:Disconnect()
		connection = nil
	end
end

local function createRig(ball: BasePart)
	local segments: { { part: Part, ring: number, angle: number } } = {}
	for ringIndex = 1, #P.Rings do
		for k = 0, P.RingSegments - 1 do
			local part = Instance.new("Part")
			part.Name = `PlasmaRing{ringIndex}`
			part.Anchored = true
			part.CanCollide = false
			part.CanQuery = false
			part.CanTouch = false
			part.CastShadow = false
			part.Color = P.RingColor
			part.Material = P.RingMaterial
			part.Size = Vector3.one * P.RingThickness
			part.Parent = ball
			table.insert(segments, { part = part, ring = ringIndex, angle = k / P.RingSegments * 2 * math.pi })
		end
	end
	local light = Instance.new("PointLight")
	light.Name = "PlasmaLight"
	light.Color = P.LightColor
	light.Range = P.LightRange
	light.Brightness = P.LightBrightness
	light.Parent = ball
	rigs[ball] = { ball = ball, segments = segments, light = light }
	if not connection then
		connection = RunService.RenderStepped:Connect(update)
	end
end

local function rocketPart(name: string, shape: Enum.PartType, color: Color3, material: Enum.Material, parent: Instance): Part
	local part = Instance.new("Part")
	part.Name = name
	part.Shape = shape
	part.Anchored = true
	part.CanCollide = false
	part.CanQuery = false
	part.CanTouch = false
	part.CastShadow = false
	part.Color = color
	part.Material = material
	part.Size = Vector3.one
	part.Parent = parent
	return part
end

local function createRocket(ball: BasePart)
	local d = ball.Size.X
	local length = d * K.LengthScale
	local width = d * K.BodyScale
	local parts: { { part: Part, offset: CFrame } } = {}
	local axis = CFrame.Angles(0, math.rad(90), 0) -- 円柱の軸（X）を前後（Z）に向ける
	local function add(name: string, shape: Enum.PartType, size: Vector3, offset: CFrame, color: Color3, material: Enum.Material)
		local part = rocketPart(name, shape, color, material, ball)
		part.Size = size
		table.insert(parts, { part = part, offset = offset })
	end
	-- 胴（白）・赤い帯・先端の円すい（円柱を重ねる）・尾翼・噴射口
	add("RocketBody", Enum.PartType.Cylinder, Vector3.new(length * 0.55, width, width), CFrame.new(0, 0, length * 0.05) * axis, K.BodyColor, Enum.Material.SmoothPlastic)
	add("RocketStripe", Enum.PartType.Cylinder, Vector3.new(length * 0.07, width * 1.04, width * 1.04), CFrame.new(0, 0, length * 0.2) * axis, K.StripeColor, Enum.Material.SmoothPlastic)
	for k = 1, 3 do
		local w = width * (1 - k * 0.24)
		add(`RocketNose{k}`, Enum.PartType.Cylinder, Vector3.new(length * 0.1, w, w), CFrame.new(0, 0, -length * (0.27 + k * 0.1)) * axis, K.NoseColor, Enum.Material.SmoothPlastic)
	end
	add("RocketWindow", Enum.PartType.Ball, Vector3.one * (width * 0.36), CFrame.new(0, width * 0.32, -length * 0.08), Color3.fromRGB(80, 220, 255), Enum.Material.Neon)
	for k = 0, 3 do
		local a = math.rad(k * 90 + 45)
		add(`RocketFin{k}`, Enum.PartType.Block, Vector3.new(width * 0.12, width * 0.7, length * 0.22), CFrame.new(math.cos(a) * width * 0.62, math.sin(a) * width * 0.62, length * 0.28) * CFrame.Angles(0, 0, a), K.FinColor, Enum.Material.Metal)
	end
	add("RocketNozzle", Enum.PartType.Cylinder, Vector3.new(length * 0.08, width * 0.7, width * 0.7), CFrame.new(0, 0, length * 0.36) * axis, K.FinColor, Enum.Material.Metal)
	local flame = rocketPart("RocketFlame", Enum.PartType.Cylinder, K.FlameColor, Enum.Material.Neon, ball)
	local flameCore = rocketPart("RocketFlameCore", Enum.PartType.Cylinder, K.FlameCoreColor, Enum.Material.Neon, ball)
	local light = Instance.new("PointLight")
	light.Name = "RocketLight"
	light.Color = K.LightColor
	light.Range = K.LightRange
	light.Brightness = K.LightBrightness
	light.Enabled = false
	light.Parent = ball
	rockets[ball] = { parts = parts, flame = flame, flameCore = flameCore, light = light, dir = Vector3.new(0, 0, -1) }
	ball.LocalTransparencyModifier = 1
	if not connection then
		connection = RunService.RenderStepped:Connect(update)
	end
end

local function destroyRocket(ball: BasePart)
	local rocket = rockets[ball]
	if rocket then
		for _, item in rocket.parts do
			item.part:Destroy()
		end
		rocket.flame:Destroy()
		rocket.flameCore:Destroy()
		rocket.light:Destroy()
		rockets[ball] = nil
		ball.LocalTransparencyModifier = 0
	end
end

local function destroyRig(ball: BasePart)
	local rig = rigs[ball]
	if rig then
		for _, seg in rig.segments do
			seg.part:Destroy()
		end
		rig.light:Destroy()
		rigs[ball] = nil
	end
end

-- 弾（または発射前の玉）に、現在のステージの見た目を合わせる。何度呼んでもよい（ステージが変わると戻す／付け替える）
local function createRock(ball: BasePart)
	if rockPending[ball] then
		return
	end
	rockPending[ball] = true
	if rockTemplate == nil then
		local ok, mesh = pcall(function()
			return AssetService:CreateMeshPartAsync(R.MeshId)
		end)
		rockTemplate = if ok then mesh else false
	end
	rockPending[ball] = nil
	local template = rockTemplate
	if not template or typeof(template) ~= "Instance" or rocks[ball] or ball.Parent == nil then
		return
	end
	local rock = template:Clone()
	rock.Name = "RockVisual"
	rock.TextureID = R.TextureId
	rock.Anchored = true
	rock.CanCollide = false
	rock.CanQuery = false
	rock.CanTouch = false
	rock.CastShadow = true
	rock.Size = Vector3.one * (ball.Size.X * R.Scale)
	rock.CFrame = ball.CFrame
	rock.Parent = ball
	rocks[ball] = rock
	if not connection then
		connection = RunService.RenderStepped:Connect(update)
	end
end

local function destroyRock(ball: BasePart)
	local rock = rocks[ball]
	if rock then
		rock:Destroy()
		rocks[ball] = nil
		rockState[ball] = nil
	end
end

function BulletStyle.apply(ball: BasePart)
	local style = BulletStyle.current()
	if style ~= "Rocket" then
		destroyRocket(ball)
	end
	if style == "Rocket" then
		destroyRig(ball)
		destroyRock(ball)
		if not rockets[ball] then
			createRocket(ball)
		end
		return
	end
	if style == "Rock" then
		destroyRig(ball)
		ball.Color = R.CoreColor
		ball.Material = R.CoreMaterial
		if not rocks[ball] then
			createRock(ball)
		end
		return
	end
	destroyRock(ball)
	if style == "Plasma" then
		ball.Color = P.CoreColor
		ball.Material = P.CoreMaterial
		if not rigs[ball] then
			createRig(ball)
		end
	else
		ball.Color = Config.BulletVisualColor
		ball.Material = Config.BulletVisualMaterial
		destroyRig(ball)
	end
end

return BulletStyle
