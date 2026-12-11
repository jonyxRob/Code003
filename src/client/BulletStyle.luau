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
	if next(rigs) == nil and next(rocks) == nil and connection then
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
