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
local K = Config.MissileBullet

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
type MissileRig = { parts: { { part: BasePart, offset: CFrame } }, flame: Part, flameCore: Part, light: PointLight, dir: Vector3 }
local missiles: { [BasePart]: MissileRig } = {}
local missileTemplate: MeshPart? | boolean = nil
local missilePending: { [BasePart]: boolean } = {}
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
	for ball, missile in missiles do
		if ball.Parent == nil then
			missiles[ball] = nil
			continue
		end
		local hidden = ball.Transparency >= 1
		local velocity = ball.AssemblyLinearVelocity
		local speed = velocity.Magnitude
		if speed > 6 then
			-- 飛ぶ向きへなめらかに向ける
			missile.dir = missile.dir:Lerp(velocity.Unit, 0.35)
			if missile.dir.Magnitude < 0.01 then
				missile.dir = velocity.Unit
			end
		end
		local dir = missile.dir.Unit
		local d = ball.Size.X
		local frame = CFrame.lookAt(ball.Position, ball.Position + dir)
		for _, item in missile.parts do
			item.part.Transparency = if hidden then 1 else 0
			item.part.CFrame = frame * item.offset
		end
		-- 炎：飛んでいる間だけ、ゆらめく
		local flying = speed > 6 and not hidden
		local flick = 0.85 + 0.3 * math.sin(os.clock() * 40)
		local flameLength = d * K.LengthScale * 0.42 * flick
		local tail = d * K.LengthScale * 0.5
		missile.flame.Transparency = if flying then 0.15 else 1
		missile.flame.Size = Vector3.new(flameLength, d * K.BodyScale * 0.8, d * K.BodyScale * 0.8)
		missile.flame.CFrame = frame * CFrame.new(0, 0, tail + flameLength / 2) * CFrame.Angles(0, math.rad(90), 0)
		missile.flameCore.Transparency = if flying then 0.1 else 1
		missile.flameCore.Size = Vector3.new(flameLength * 0.7, d * K.BodyScale * 0.45, d * K.BodyScale * 0.45)
		missile.flameCore.CFrame = frame * CFrame.new(0, 0, tail + flameLength * 0.35) * CFrame.Angles(0, math.rad(90), 0)
		missile.light.Enabled = flying
	end
	if next(rigs) == nil and next(rocks) == nil and next(missiles) == nil and connection then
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

local function missilePart(name: string, shape: Enum.PartType, color: Color3, material: Enum.Material, parent: Instance): Part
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

local function createMissile(ball: BasePart)
	if missilePending[ball] then
		return
	end
	missilePending[ball] = true
	if missileTemplate == nil then
		local ok, mesh = pcall(function()
			return AssetService:CreateMeshPartAsync(K.MeshId)
		end)
		missileTemplate = if ok then mesh else false
	end
	missilePending[ball] = nil
	local template = missileTemplate
	if not template or typeof(template) ~= "Instance" or missiles[ball] or ball.Parent == nil then
		return
	end
	local d = ball.Size.X
	local length = d * K.LengthScale
	-- 見た目は AI 生成のミサイルのメッシュ。メッシュの長い軸（Y、先端が +Y）を、飛ぶ向き（-Z）へ倒して重ねる
	local body = template:Clone()
	body.Name = "MissileVisual"
	body.TextureID = K.TextureId
	body.Anchored = true
	body.CanCollide = false
	body.CanQuery = false
	body.CanTouch = false
	body.CastShadow = true
	body.Size = Vector3.new(length * K.MeshAspect, length, length * K.MeshAspect)
	body.Parent = ball
	local parts: { { part: BasePart, offset: CFrame } } = { { part = body, offset = CFrame.Angles(-math.pi / 2, 0, 0) } }
	local flame = missilePart("MissileFlame", Enum.PartType.Cylinder, K.FlameColor, Enum.Material.Neon, ball)
	local flameCore = missilePart("MissileFlameCore", Enum.PartType.Cylinder, K.FlameCoreColor, Enum.Material.Neon, ball)
	local light = Instance.new("PointLight")
	light.Name = "MissileLight"
	light.Color = K.LightColor
	light.Range = K.LightRange
	light.Brightness = K.LightBrightness
	light.Enabled = false
	light.Parent = ball
	missiles[ball] = { parts = parts, flame = flame, flameCore = flameCore, light = light, dir = Vector3.new(0, 0, -1) }
	ball.LocalTransparencyModifier = 1
	if not connection then
		connection = RunService.RenderStepped:Connect(update)
	end
end

local function destroyMissile(ball: BasePart)
	local missile = missiles[ball]
	if missile then
		for _, item in missile.parts do
			item.part:Destroy()
		end
		missile.flame:Destroy()
		missile.flameCore:Destroy()
		missile.light:Destroy()
		missiles[ball] = nil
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
	if style ~= "Missile" then
		destroyMissile(ball)
	end
	if style == "Missile" then
		destroyRig(ball)
		destroyRock(ball)
		if not missiles[ball] then
			createMissile(ball)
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
