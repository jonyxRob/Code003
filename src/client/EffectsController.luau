--!strict
-- 演出（クライアント専用。判定・スコアには関与しない）
-- ・弾：光の尾（Trail）・火花・周囲を照らす光
-- ・壁反射：光の波紋＋火花＋反射音（反射回数でピッチが上がる）
-- ・導火線の予兆：赤く高速点滅しながら黒煙を噴き、小刻みに震える（サーバーが付ける属性 FuseUntil を見る）
-- ・大爆発：膨張して消える火球・黒煙・火の粉・一瞬の光＋爆発音
-- ・衝撃波：ドーム・床のリング・2重の光の衝撃リング・砂煙・画面フラッシュ＋重低音
-- ・材質別の破壊：ガラス片（Fragile）・土煙（Normal。床への着地時も）・金色の光粒子（HighValue）＋効果音
--   （サーバーが付ける属性 DestroyedBy を見る）
-- 値はすべて Config.Effects / Config.Sounds

local CollectionService = game:GetService("CollectionService")
local Debris = game:GetService("Debris")
local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")
local TweenService = game:GetService("TweenService")
local Workspace = game:GetService("Workspace")

local Shared = ReplicatedStorage:WaitForChild("Shared")
local Config = require(Shared:WaitForChild("Config"))

local SoundController = require(script.Parent.SoundController)
local ArenaClient = require(script.Parent.ArenaClient)
local BulletStyle = require(script.Parent.BulletStyle)

local FX = Config.Effects
local ATTR = Config.Attributes

local EffectsController = {}

type FuseShell = {
	shell: Part,
	untilTime: number, -- サーバー時刻
}

type LandingTrack = {
	lastY: number,
	maxFall: number,
	startedAt: number,
}

local fxFolder: Folder? = nil
local flashFrame: Frame? = nil
local watched: { [BasePart]: boolean } = setmetatable({}, { __mode = "k" }) :: any
local shells: { [BasePart]: FuseShell } = {}
local landings: { [BasePart]: LandingTrack } = {}
local random = Random.new()

-- ============================================================
-- 部品
-- ============================================================

local function folder(): Instance
	local f = fxFolder
	if f and f.Parent then
		return f
	end
	local camera = Workspace.CurrentCamera
	local newFolder = Instance.new("Folder")
	newFolder.Name = "DSA_Effects"
	newFolder.Parent = camera
	fxFolder = newFolder
	return newFolder
end

local function newFxPart(name: string, shape: Enum.PartType, color: Color3): Part
	local part = Instance.new("Part")
	part.Name = name
	part.Shape = shape
	part.Anchored = true
	part.CanCollide = false
	part.CanQuery = false
	part.CanTouch = false
	part.CastShadow = false
	part.Material = Enum.Material.Neon
	part.Color = color
	part.Size = Vector3.one
	part.Parent = folder()
	return part
end

-- 見えない土台パーツを置いて、粒子を一度に出す
type BurstSpec = {
	texture: string,
	color: ColorSequence,
	count: number,
	size: NumberSequence,
	speed: NumberRange,
	lifetime: NumberRange,
	spread: Vector2?,
	acceleration: Vector3?,
	lightEmission: number?,
	drag: number?,
	transparency: NumberSequence?,
}

local function burst(position: Vector3, spec: BurstSpec, cleanup: number)
	local anchor = newFxPart("Burst", Enum.PartType.Block, Color3.new())
	anchor.Transparency = 1
	anchor.Size = Vector3.one * 0.2
	anchor.CFrame = CFrame.new(position)
	local attachment = Instance.new("Attachment")
	attachment.Parent = anchor
	local emitter = Instance.new("ParticleEmitter")
	emitter.Enabled = false
	emitter.Texture = spec.texture
	emitter.Color = spec.color
	emitter.Size = spec.size
	emitter.Speed = spec.speed
	emitter.Lifetime = spec.lifetime
	emitter.SpreadAngle = spec.spread or Vector2.new(180, 180)
	emitter.Acceleration = spec.acceleration or Vector3.zero
	emitter.LightEmission = spec.lightEmission or 0
	emitter.Drag = spec.drag or 0
	emitter.Transparency = spec.transparency or NumberSequence.new(0, 1)
	emitter.RotSpeed = NumberRange.new(-180, 180)
	emitter.Rotation = NumberRange.new(0, 360)
	emitter.Parent = attachment
	emitter:Emit(spec.count)
	Debris:AddItem(anchor, cleanup)
end

local function tween(instance: Instance, time: number, goal: { [string]: any }, style: Enum.EasingStyle?, direction: Enum.EasingDirection?)
	TweenService:Create(instance, TweenInfo.new(time, style or Enum.EasingStyle.Quad, direction or Enum.EasingDirection.Out), goal):Play()
end

local function rangeScaled(r: NumberRange, scale: number): NumberRange
	return NumberRange.new(r.Min * scale, r.Max * scale)
end

local function sizeRange(r: NumberRange): NumberSequence
	return NumberSequence.new({
		NumberSequenceKeypoint.new(0, r.Min),
		NumberSequenceKeypoint.new(1, r.Max),
	})
end

-- 床と平行なリングが広がって消える（短い棒をつないで描き、毎フレーム半径を更新する）
local function expandingRing(center: Vector3, startRadius: number, endRadius: number, time: number, width: number, color: Color3, delay: number)
	local segments: { Part } = {}
	local n = 32
	for i = 1, n do
		local part = newFxPart("ShockRing", Enum.PartType.Block, color)
		part.Transparency = 1
		segments[i] = part
	end
	local elapsed = -delay
	local conn: RBXScriptConnection
	conn = RunService.RenderStepped:Connect(function(dt: number)
		elapsed += dt
		if elapsed < 0 then
			return
		end
		local t = math.min(1, elapsed / time)
		local eased = 1 - (1 - t) * (1 - t)
		local radius = startRadius + (endRadius - startRadius) * eased
		local chord = 2 * radius * math.sin(math.pi / n) + width * 0.5
		for i, part in segments do
			local a = (i - 0.5) / n * 2 * math.pi
			local pos = center + Vector3.new(math.cos(a) * radius, 0, math.sin(a) * radius)
			local tangent = Vector3.new(-math.sin(a), 0, math.cos(a))
			part.Size = Vector3.new(width, width * 0.4, chord)
			part.CFrame = CFrame.lookAt(pos, pos + tangent)
			part.Transparency = t
		end
		if t >= 1 then
			conn:Disconnect()
			for _, part in segments do
				part:Destroy()
			end
		end
	end)
end

local function screenFlash()
	local frame = flashFrame
	if not frame then
		return
	end
	local spec = FX.ScreenFlash
	frame.BackgroundColor3 = spec.StartColor
	frame.BackgroundTransparency = spec.StartTransparency
	frame.Visible = true
	tween(frame, spec.Time, { BackgroundColor3 = spec.EndColor, BackgroundTransparency = 1 })
end

-- パーツの下面の高さ（回転を考慮した外接箱の下端）
local function bottomOf(part: BasePart): number
	local cf = part.CFrame
	local s = part.Size
	local extent = math.abs(cf.RightVector.Y) * s.X + math.abs(cf.UpVector.Y) * s.Y + math.abs(cf.LookVector.Y) * s.Z
	return cf.Position.Y - extent / 2
end

local function hasTag(part: Instance, tag: string): boolean
	return CollectionService:HasTag(part, tag)
end

-- ============================================================
-- 弾
-- ============================================================

-- 表示用の弾に、光の尾・火花・光を付ける
function EffectsController.decorateBullet(ball: BasePart)
	-- ステージ3の弾（プラズマ・コア球）は、色・尾・火花を変える。コアとリングは BulletStyle が付ける
	local plasma = BulletStyle.current() == "Plasma"
	BulletStyle.apply(ball)
	local spec = if plasma then FX.PlasmaBullet else FX.Bullet
	local half = spec.TrailWidth / 2
	local a0 = Instance.new("Attachment")
	a0.Position = Vector3.new(0, half, 0)
	a0.Parent = ball
	local a1 = Instance.new("Attachment")
	a1.Position = Vector3.new(0, -half, 0)
	a1.Parent = ball

	local trail = Instance.new("Trail")
	trail.Attachment0 = a0
	trail.Attachment1 = a1
	trail.Lifetime = spec.TrailLifetime
	trail.FaceCamera = true
	trail.LightEmission = 1
	trail.Color = ColorSequence.new(spec.TrailColorStart, spec.TrailColorEnd)
	trail.Transparency = NumberSequence.new(0.05, 1)
	trail.WidthScale = NumberSequence.new(1, 0.2)
	trail.Parent = ball

	local center = Instance.new("Attachment")
	center.Parent = ball
	local sparks = Instance.new("ParticleEmitter")
	sparks.Texture = FX.Textures.Spark
	sparks.Rate = spec.SparkRate
	sparks.Color = ColorSequence.new(spec.SparkColor)
	sparks.Size = NumberSequence.new(spec.SparkSize, 0)
	sparks.Lifetime = spec.SparkLifetime
	sparks.Speed = spec.SparkSpeed
	sparks.SpreadAngle = Vector2.new(180, 180)
	sparks.LightEmission = 1
	sparks.Parent = center

	if not plasma then -- プラズマ球の光は BulletStyle が付ける
		local light = Instance.new("PointLight")
		light.Color = spec.LightColor
		light.Range = spec.LightRange
		light.Brightness = spec.LightBrightness
		light.Parent = ball
	end
end

-- 発射台（スリングショット）の発射：支柱の間の白い閃光・前へ飛ぶ空気の筋・土ぼこり
function EffectsController.muzzleBlast(position: Vector3, direction: Vector3)
	local spec = FX.Muzzle
	local flash = newFxPart("MuzzleFlash", Enum.PartType.Ball, spec.FlashColor)
	flash.Size = Vector3.one * spec.FlashSize
	flash.CFrame = CFrame.new(position)
	tween(flash, spec.FlashTime, { Size = Vector3.one * (spec.FlashSize * 1.8), Transparency = 1 })
	Debris:AddItem(flash, spec.Cleanup)

	-- 粒子は発射方向へ噴き出す（ParticleEmitter の放出方向は Attachment の +Y なので、+Y を発射方向へ向ける）
	local anchor = newFxPart("MuzzleAnchor", Enum.PartType.Block, Color3.new())
	anchor.Transparency = 1
	anchor.Size = Vector3.one * 0.2
	local up = if math.abs(direction.Y) < 0.99 then Vector3.yAxis else Vector3.xAxis
	anchor.CFrame = CFrame.fromMatrix(position, direction:Cross(up).Unit, direction)
	local attachment = Instance.new("Attachment")
	attachment.Parent = anchor
	local function emit(texture: string, color: ColorSequence, count: number, size: NumberSequence, speed: NumberRange, lifetime: NumberRange, spread: number, lightEmission: number)
		local emitter = Instance.new("ParticleEmitter")
		emitter.Enabled = false
		emitter.Texture = texture
		emitter.Color = color
		emitter.Size = size
		emitter.Speed = speed
		emitter.Lifetime = lifetime
		emitter.SpreadAngle = Vector2.new(spread, spread)
		emitter.LightEmission = lightEmission
		emitter.Drag = 3
		emitter.Transparency = NumberSequence.new(0.1, 1)
		emitter.Rotation = NumberRange.new(0, 360)
		emitter.RotSpeed = NumberRange.new(-120, 120)
		emitter.Parent = attachment
		emitter:Emit(count)
	end
	emit(FX.Textures.Spark, ColorSequence.new(Color3.new(1, 1, 1), spec.FireColor), spec.FireParticles, NumberSequence.new(2.5, 0), spec.FireSpeed, spec.FireLifetime, 20, 1)
	emit(FX.Textures.Smoke, ColorSequence.new(spec.SmokeColor), spec.SmokeParticles, sizeRange(spec.SmokeSize), spec.SmokeSpeed, spec.SmokeLifetime, 45, 0)
	Debris:AddItem(anchor, spec.Cleanup)
end

-- 壁反射：壁面に光の波紋＋火花、反射音（count 回目の反射でピッチを上げる）
function EffectsController.wallHit(center: Vector3, count: number)
	local spec = FX.WallHit
	local ox = ArenaClient.origin().X -- 自分のアリーナの中心
	local side = if center.X - ox >= 0 then 1 else -1
	local wallX = ox + side * (Config.ArenaHalfWidth - 0.2)
	local pos = Vector3.new(wallX, center.Y, center.Z)

	-- Cylinder の軸は X：そのまま置くと壁（YZ 平面）に沿った円盤になる
	local ripple = newFxPart("WallRipple", Enum.PartType.Cylinder, spec.Color)
	ripple.Size = Vector3.new(spec.RippleThickness, spec.RippleStartSize, spec.RippleStartSize)
	ripple.CFrame = CFrame.new(pos)
	ripple.Transparency = 0.1
	tween(ripple, spec.RippleTime, {
		Size = Vector3.new(spec.RippleThickness, spec.RippleEndSize, spec.RippleEndSize),
		Transparency = 1,
	})
	Debris:AddItem(ripple, spec.Cleanup)

	burst(pos, {
		texture = FX.Textures.Spark,
		color = ColorSequence.new(spec.Color),
		count = spec.Sparks,
		size = NumberSequence.new(spec.SparkSize, 0),
		speed = spec.SparkSpeed,
		lifetime = spec.SparkLifetime,
		lightEmission = 1,
		acceleration = Vector3.new(0, -40, 0),
	}, spec.Cleanup)

	SoundController.play("Reflect", SoundController.reflectPitch(count))
end

-- ============================================================
-- Phase 9：図鑑の収集物
-- ============================================================

-- 置いてある間：当たり箱の中からきらきらした光の粒を出す（自分のアリーナのものだけ）
local function decorateCollectible(inst: Instance)
	if not inst:IsA("BasePart") or not ArenaClient.isMine(inst) or inst:FindFirstChild("CollectibleSparkle") then
		return
	end
	local spec = FX.Collectible
	local emitter = Instance.new("ParticleEmitter")
	emitter.Name = "CollectibleSparkle"
	emitter.Texture = FX.Textures.Spark
	-- 隅の収集物（反射した弾でしか集まらない）は反射の色
	emitter.Color = ColorSequence.new(if inst:GetAttribute(ATTR.NeedsReflection) == true then spec.IdleReflectColor else spec.IdleColor)
	emitter.Size = NumberSequence.new(spec.IdleSize, 0)
	emitter.Rate = spec.IdleRate
	emitter.Lifetime = spec.IdleLifetime
	emitter.Speed = NumberRange.new(1, 3)
	emitter.SpreadAngle = Vector2.new(180, 180)
	emitter.LightEmission = 1
	emitter.Parent = inst
end

-- ============================================================
-- 爆発・衝撃波
-- ============================================================

function EffectsController.explosion(position: Vector3, radius: number)
	local spec = FX.Explosion

	-- 膨張して消えるオレンジの火球
	local fireball = newFxPart("Fireball", Enum.PartType.Ball, spec.FireballColor)
	fireball.Size = Vector3.one * (radius * spec.FireballStartScale)
	fireball.CFrame = CFrame.new(position)
	fireball.Transparency = 0.05
	tween(fireball, spec.FireballTime, { Size = Vector3.one * (radius * spec.FireballEndScale), Transparency = 1 })

	-- 中心の白い閃光
	local core = newFxPart("ExplosionCore", Enum.PartType.Ball, spec.CoreColor)
	core.Size = Vector3.one * (radius * spec.FireballStartScale * 0.8)
	core.CFrame = CFrame.new(position)
	tween(core, spec.CoreTime, { Size = Vector3.one * (radius * spec.FireballStartScale * 1.6), Transparency = 1 })

	-- 一瞬だけ周囲を明るく照らす光
	local light = Instance.new("PointLight")
	light.Color = spec.LightColor
	light.Brightness = spec.LightBrightness
	light.Range = math.min(60, radius * spec.LightRangeScale)
	light.Shadows = false
	light.Parent = fireball
	tween(light, spec.LightTime, { Brightness = 0 })

	-- 黒煙と火の粉
	burst(position, {
		texture = FX.Textures.Smoke,
		color = ColorSequence.new(spec.SmokeColor),
		count = spec.SmokeParticles,
		size = sizeRange(spec.SmokeSize),
		speed = rangeScaled(spec.SmokeSpeedScale, radius),
		lifetime = spec.SmokeLifetime,
		acceleration = Vector3.new(0, 6, 0),
		drag = 2,
		transparency = NumberSequence.new(0.1, 1),
	}, spec.Cleanup)
	burst(position, {
		texture = FX.Textures.Fire,
		color = ColorSequence.new(spec.EmberColor, Color3.fromRGB(255, 60, 20)),
		count = spec.EmberParticles,
		size = NumberSequence.new(spec.EmberSize, 0),
		speed = rangeScaled(spec.EmberSpeedScale, radius),
		lifetime = spec.EmberLifetime,
		acceleration = Vector3.new(0, -30, 0),
		lightEmission = 1,
		drag = 1,
	}, spec.Cleanup)

	Debris:AddItem(fireball, spec.Cleanup)
	Debris:AddItem(core, spec.Cleanup)
	SoundController.play("Explosion")
end

function EffectsController.shockwave(position: Vector3, radius: number)
	local spec = FX.Shockwave

	-- ドーム：効果半径まで広がりながら消える
	local dome = newFxPart("ShockwaveDome", Enum.PartType.Ball, spec.Color)
	dome.Transparency = spec.StartTransparency
	dome.Size = Vector3.one * (radius * spec.StartScale)
	dome.CFrame = CFrame.new(position)
	tween(dome, spec.Time, { Size = Vector3.one * (radius * spec.EndScale), Transparency = 1 })

	-- 床を走る円盤（効果半径まで）
	local ringY = Config.FloorTopY + spec.RingThickness / 2
	local disc = newFxPart("ShockwaveDisc", Enum.PartType.Cylinder, spec.Color)
	disc.Transparency = spec.RingStartTransparency
	disc.Size = Vector3.new(spec.RingThickness, radius * spec.StartScale, radius * spec.StartScale)
	disc.CFrame = CFrame.new(position.X, ringY, position.Z) * CFrame.Angles(0, 0, math.rad(90))
	tween(disc, spec.RingTime, { Size = Vector3.new(spec.RingThickness, radius * 2, radius * 2), Transparency = 1 })

	-- 2重の光の衝撃リング（高速で広がる）
	local ringCenter = Vector3.new(position.X, Config.FloorTopY + 0.6, position.Z)
	local endRadius = radius * spec.DoubleRingEndScale
	expandingRing(ringCenter, 1, endRadius, spec.DoubleRingTime, spec.DoubleRingWidth, spec.DoubleRingColor, 0)
	expandingRing(ringCenter, 1, endRadius * 0.8, spec.DoubleRingTime, spec.DoubleRingWidth * 0.7, spec.Color, spec.DoubleRingDelay)

	-- 中心の閃光
	local flash = newFxPart("ShockwaveFlash", Enum.PartType.Ball, spec.FlashColor)
	flash.Size = Vector3.one * spec.FlashSize
	flash.CFrame = CFrame.new(position)
	tween(flash, spec.FlashTime, { Size = Vector3.one * (spec.FlashSize * 2), Transparency = 1 })

	-- 中心から飛び散る粒子と、地面を這う砂煙
	burst(position, {
		texture = FX.Textures.Spark,
		color = ColorSequence.new(spec.Color),
		count = spec.Particles,
		size = NumberSequence.new(spec.ParticleSize, 0),
		speed = rangeScaled(spec.ParticleSpeedScale, radius),
		lifetime = spec.ParticleLifetime,
		lightEmission = 1,
	}, spec.Cleanup)
	burst(Vector3.new(position.X, Config.FloorTopY + 1, position.Z), {
		texture = FX.Textures.Smoke,
		color = ColorSequence.new(spec.DustColor),
		count = spec.DustParticles,
		size = sizeRange(spec.DustSize),
		speed = rangeScaled(spec.DustSpeedScale, radius),
		lifetime = spec.DustLifetime,
		spread = Vector2.new(180, 8), -- ほぼ水平に広がる
		drag = 3,
		transparency = NumberSequence.new(0.3, 1),
	}, spec.Cleanup + 1)

	Debris:AddItem(dome, spec.Cleanup)
	Debris:AddItem(disc, spec.Cleanup)
	Debris:AddItem(flash, spec.Cleanup)

	screenFlash()
	SoundController.play("Shockwave")
end

-- ============================================================
-- 破壊・導火線（サーバーが付ける属性を見る）
-- ============================================================

local dustWindowStart = 0
local dustUsed = 0

-- この崩れに砂煙を出すか（短い間に出す数を抑える）
local function takeDust(): boolean
	local spec = FX.Break.Shatter
	local now = os.clock()
	if now - dustWindowStart > spec.DustWindow then
		dustWindowStart = now
		dustUsed = 0
	end
	dustUsed += 1
	return dustUsed <= spec.DustBudget
end

-- 巨像などの大きな石像（属性 Shatter = かけらの数）が崩れる演出（クライアントだけの見た目）。
-- 崩れた瞬間に元のメッシュを隠し、同じ体積に石のかけらを並べて、その場で砕け散らせる。かけらは落ちて積もり、足元に砂煙が上がる
local function shatter(part: BasePart, count: number)
	local spec = FX.Break.Shatter
	local size = part.Size
	local center = part.Position
	-- かけらを散らす体積：属性 ShatterVolume があれば、その名前のメッシュ（惑星の外殻の球）の体積
	local volumeName = part:GetAttribute("ShatterVolume")
	local volume = if typeof(volumeName) == "string" then part:FindFirstChild(volumeName) else nil
	if volume and volume:IsA("BasePart") then
		size = volume.Size
		center = volume.Position
	else
		volume = nil
	end
	local maxDim = math.max(size.X, size.Y, size.Z)
	local chunkScale = part:GetAttribute("ShatterChunk")
	local chunkColor = part:GetAttribute("ShatterColor")
	local keepMesh = count <= 0 -- 0：見た目のメッシュは隠さず、そのまま落とす（惑星の岩。砂煙だけ足す）

	-- 見えない判定用の箱（透明なパーツ）には、この画面だけ、かけらがぶつからないようにする
	-- （箱の上にかけらが乗ったり、箱が消えたときにかけらが落ちたりして、浮いて見えるのを防ぐ）
	local model = part.Parent
	if model and not keepMesh then
		for _, sibling in model:GetChildren() do
			if sibling:IsA("BasePart") and sibling.Transparency >= 1 then
				sibling.CanCollide = false
			end
		end
	end

	-- 元の見た目（メッシュ）をこの画面だけ隠す
	if not keepMesh then
		for _, child in part:GetChildren() do
			if child:IsA("MeshPart") then
				child.LocalTransparencyModifier = 1
			end
		end
	end

	local dust = takeDust()
	if dust then
		-- 崩れた瞬間の砂煙
		burst(center, {
			texture = FX.Textures.Smoke,
			color = ColorSequence.new(spec.DustColor),
			count = spec.BurstParticles,
			size = sizeRange(spec.BurstSize),
			speed = spec.BurstSpeed,
			lifetime = spec.BurstLifetime,
			drag = 1.5,
			transparency = NumberSequence.new(0.25, 1),
		}, 4)

		-- 落ちている間、パーツから出し続ける砂煙
		-- （パーツは崩れてすぐ片付くので、砂煙は元の位置に置いた見えない台に付ける）
		local trailAnchor = newFxPart("CrumbleDust", Enum.PartType.Block, Color3.new())
		trailAnchor.Transparency = 1
		trailAnchor.CFrame = CFrame.new(center)
		local attachment = Instance.new("Attachment")
		attachment.Parent = trailAnchor
		local trail = Instance.new("ParticleEmitter")
		trail.Texture = FX.Textures.Smoke
		trail.Color = ColorSequence.new(spec.DustColor)
		trail.Size = sizeRange(spec.TrailSize)
		trail.Rate = spec.TrailRate
		trail.Lifetime = spec.TrailLifetime
		trail.Speed = NumberRange.new(3, 9)
		trail.SpreadAngle = Vector2.new(180, 180)
		trail.Drag = 2
		trail.Transparency = NumberSequence.new(0.35, 1)
		trail.Parent = attachment
		task.delay(spec.TrailTime, function()
			trail.Enabled = false
		end)
		Debris:AddItem(trailAnchor, spec.TrailTime + 4)
	end

	-- 石のかけら：パーツの中の点から、その場で砕けて落ちる（この画面だけで動く）
	for _ = 1, count do
		local chunk = Instance.new("Part")
		chunk.Name = "Rubble"
		local s = maxDim * random:NextNumber(spec.ChunkSize.Min, spec.ChunkSize.Max) * (if typeof(chunkScale) == "number" then chunkScale else 1)
		chunk.Size = Vector3.new(s, s * random:NextNumber(0.55, 1), s * random:NextNumber(0.6, 1.1))
		chunk.Material = Enum.Material.Sandstone
		chunk.Color = if typeof(chunkColor) == "Color3" then chunkColor:Lerp(Color3.new(0.2, 0.15, 0.12), random:NextNumber(0, 0.5)) else spec.ChunkColors[random:NextInteger(1, #spec.ChunkColors)]
		chunk.CanQuery = false
		chunk.CanTouch = false
		local offset = Vector3.new(random:NextNumber(-0.45, 0.45) * size.X, random:NextNumber(-0.45, 0.45) * size.Y, random:NextNumber(-0.45, 0.45) * size.Z)
		if volume then
			offset = random:NextUnitVector() * random:NextNumber(0.2, 0.48) * size.X -- 球の中のどこか
		end
		local pos = (part.CFrame * CFrame.new(offset)).Position
		if volume then
			pos = center + offset
		end
		chunk.CFrame = CFrame.new(pos) * CFrame.Angles(random:NextNumber(0, 6.28), random:NextNumber(0, 6.28), 0)
		local out = pos - center
		out = if out.Magnitude > 0.1 then out.Unit else Vector3.yAxis
		chunk.AssemblyLinearVelocity = out * random:NextNumber(spec.ChunkSpeed.Min, spec.ChunkSpeed.Max)
		chunk.AssemblyAngularVelocity = Vector3.new(random:NextNumber(-3, 3), random:NextNumber(-3, 3), random:NextNumber(-3, 3))
		chunk.Parent = Workspace
		-- 積もったまま残り、最後に小さくなって片付く
		TweenService:Create(chunk, TweenInfo.new(1, Enum.EasingStyle.Linear, Enum.EasingDirection.In, 0, false, math.max(spec.ChunkLife - 1, 0)), { Size = Vector3.one * 0.2 }):Play()
		Debris:AddItem(chunk, spec.ChunkLife)
	end

	if not dust then
		return
	end

	-- かけらが落ちて積もるときの、足元の砂煙
	for i = 1, spec.LandDust do
		task.delay(0.35 * i, function()
			burst(Vector3.new(center.X + random:NextNumber(-0.4, 0.4) * size.X, Config.FloorTopY + 1, center.Z + random:NextNumber(-0.4, 0.4) * size.Z), {
				texture = FX.Textures.Smoke,
				color = ColorSequence.new(spec.DustColor),
				count = 40,
				size = sizeRange(NumberRange.new(14, 30)),
				speed = NumberRange.new(8, 20),
				lifetime = NumberRange.new(1.4, 2.4),
				spread = Vector2.new(180, 25),
				drag = 2,
				transparency = NumberSequence.new(0.3, 1),
			}, 3)
		end)
	end
end

local function onDestroyed(part: BasePart)
	local shatterCount = part:GetAttribute(ATTR.Shatter)
	if typeof(shatterCount) == "number" then
		shatter(part, shatterCount)
	end
	local spec = FX.Break
	local pos = part.Position
	if hasTag(part, Config.Tags.DestructibleHighValue) then
		local g = spec.Gold
		burst(pos, {
			texture = FX.Textures.Spark,
			color = ColorSequence.new(g.Color, Color3.fromRGB(255, 255, 200)),
			count = g.Particles,
			size = NumberSequence.new(g.Size, 0),
			speed = g.Speed,
			lifetime = g.Lifetime,
			spread = Vector2.new(35, 35), -- 上へ噴き上がる
			acceleration = Vector3.new(0, -25, 0),
			lightEmission = 1,
		}, spec.Cleanup)
		SoundController.play("TargetHit")
	elseif hasTag(part, Config.Tags.DestructibleFragile) then
		local g = spec.Glass
		burst(pos, {
			texture = FX.Textures.Spark,
			color = ColorSequence.new(g.Color),
			count = g.Particles,
			size = NumberSequence.new(g.Size, 0),
			speed = g.Speed,
			lifetime = g.Lifetime,
			acceleration = Vector3.new(0, -50, 0),
			lightEmission = 0.8,
		}, spec.Cleanup)
		SoundController.play("GlassBreak")
	elseif hasTag(part, Config.Tags.DestructibleNormal) then
		local d = spec.Dust
		burst(pos, {
			texture = FX.Textures.Smoke,
			color = ColorSequence.new(d.Color),
			count = d.Particles,
			size = sizeRange(d.Size),
			speed = d.Speed,
			lifetime = d.Lifetime,
			drag = 2,
			transparency = NumberSequence.new(0.2, 1),
		}, spec.Cleanup)
		SoundController.play("BuildingBreak")
		landings[part] = { lastY = pos.Y, maxFall = 0, startedAt = os.clock() }
	end
	-- Explosive は爆発の演出で表現する
end

-- 床へ落ちて止まった Normal パーツに、着地の土煙を出す
local function updateLandings(dt: number)
	if dt <= 0 then
		return
	end
	local spec = FX.Break
	local now = os.clock()
	for part, track in landings do
		if not part.Parent or now - track.startedAt > spec.LandingTrackTime then
			landings[part] = nil
			continue
		end
		local y = part.Position.Y
		local vy = (y - track.lastY) / dt
		track.lastY = y
		track.maxFall = math.max(track.maxFall, -vy)
		if track.maxFall >= spec.LandingSpeed and -vy < spec.LandingSpeed * 0.25 and bottomOf(part) <= Config.FloorTopY + spec.LandingHeight then
			local d = spec.Dust
			burst(Vector3.new(part.Position.X, Config.FloorTopY + 0.5, part.Position.Z), {
				texture = FX.Textures.Smoke,
				color = ColorSequence.new(d.Color),
				count = d.Particles,
				size = sizeRange(d.Size),
				speed = d.Speed,
				lifetime = d.Lifetime,
				spread = Vector2.new(180, 10),
				drag = 2,
				transparency = NumberSequence.new(0.2, 1),
			}, spec.Cleanup)
			landings[part] = nil
		end
	end
end

local function removeShell(part: BasePart)
	local s = shells[part]
	if not s then
		return
	end
	shells[part] = nil
	s.shell:Destroy()
	if part.Parent then
		part.LocalTransparencyModifier = 0
	end
end

-- 導火線の予兆：元のパーツを隠し、同じ形の赤く光る複製を重ねて、点滅・振動・黒煙を出す
local function onFuse(part: BasePart)
	local untilTime = part:GetAttribute(ATTR.FuseUntil)
	if typeof(untilTime) ~= "number" then
		return
	end
	local existing = shells[part]
	if existing then
		existing.untilTime = untilTime
		return
	end
	local spec = FX.Fuse
	local shape = if part:IsA("Part") then part.Shape else Enum.PartType.Block
	local shell = newFxPart("FuseShell", shape, spec.Color)
	shell.Size = part.Size * spec.ShellScale
	shell.CFrame = part.CFrame

	local attachment = Instance.new("Attachment")
	attachment.Parent = shell
	local smoke = Instance.new("ParticleEmitter")
	smoke.Texture = FX.Textures.Smoke
	smoke.Rate = spec.SmokeRate
	smoke.Color = ColorSequence.new(spec.SmokeColor)
	smoke.Size = sizeRange(spec.SmokeSize)
	smoke.Lifetime = spec.SmokeLifetime
	smoke.Speed = spec.SmokeSpeed
	smoke.SpreadAngle = Vector2.new(25, 25)
	smoke.EmissionDirection = Enum.NormalId.Right -- 縦置きの円柱は X 軸が上を向く
	smoke.Transparency = NumberSequence.new(0.2, 1)
	smoke.Parent = attachment

	part.LocalTransparencyModifier = 1
	shells[part] = { shell = shell, untilTime = untilTime }
end

local function updateShells()
	local serverNow = Workspace:GetServerTimeNow()
	local spec = FX.Fuse
	local blinkOn = math.floor(os.clock() * spec.BlinkSpeed * 2) % 2 == 0
	for part, s in shells do
		if not part.Parent or serverNow > s.untilTime + 0.5 then
			removeShell(part)
			continue
		end
		local a = spec.ShakeAmplitude
		local offset = Vector3.new(random:NextNumber(-a, a), random:NextNumber(-a, a), random:NextNumber(-a, a))
		s.shell.CFrame = part.CFrame + offset
		s.shell.Transparency = if blinkOn then 0 else spec.BlinkTransparency
	end
end

local function watchPart(inst: Instance)
	-- 自分のアリーナの街だけ（他のプレイヤーの破壊の演出・音は出さない）
	if not inst:IsA("BasePart") or watched[inst] or not ArenaClient.isMine(inst) then
		return
	end
	local part = inst
	watched[part] = true
	part:GetAttributeChangedSignal(ATTR.DestroyedBy):Connect(function()
		onDestroyed(part)
	end)
	part:GetAttributeChangedSignal(ATTR.FuseUntil):Connect(function()
		onFuse(part)
	end)
	if part:GetAttribute(ATTR.FuseUntil) ~= nil then
		onFuse(part)
	end
end

-- ============================================================
-- 初期化
-- ============================================================

function EffectsController.init()
	-- 画面全体のフラッシュ（UI より後ろ、3D 表示より手前）
	local gui = Instance.new("ScreenGui")
	gui.Name = "DSA_ScreenFlash"
	gui.IgnoreGuiInset = true
	gui.ResetOnSpawn = false
	gui.DisplayOrder = -1
	local frame = Instance.new("Frame")
	frame.Name = "Flash"
	frame.Size = UDim2.fromScale(1, 1)
	frame.BorderSizePixel = 0
	frame.BackgroundTransparency = 1
	frame.Active = false
	frame.Parent = gui
	gui.Parent = Players.LocalPlayer:WaitForChild("PlayerGui")
	flashFrame = frame

	-- 街のパーツ（リセットで入れ替わる）を見張る
	for _, tag in {
		Config.Tags.DestructibleNormal,
		Config.Tags.DestructibleFragile,
		Config.Tags.DestructibleExplosive,
		Config.Tags.DestructibleHighValue,
	} do
		CollectionService:GetInstanceAddedSignal(tag):Connect(watchPart)
		for _, inst in CollectionService:GetTagged(tag) do
			watchPart(inst)
		end
	end
	CollectionService:GetInstanceAddedSignal(Config.Tags.Collectible):Connect(decorateCollectible)
	for _, inst in CollectionService:GetTagged(Config.Tags.Collectible) do
		decorateCollectible(inst)
	end

	RunService.RenderStepped:Connect(function(dt: number)
		updateShells()
		updateLandings(dt)
	end)
end

return EffectsController
