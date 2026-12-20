--!strict
-- 弾の生成・移動・壁反射・終了

local CollectionService = game:GetService("CollectionService")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")
local Workspace = game:GetService("Workspace")

local Shared = ReplicatedStorage:WaitForChild("Shared")
local Config = require(Shared:WaitForChild("Config"))
local Types = require(Shared:WaitForChild("Types"))
local Reflection = require(Shared:WaitForChild("Reflection"))

type BulletEndReason = Types.BulletEndReason

type BulletState = {
	player: Player,
	part: BasePart,
	direction: Vector3, -- 水平の単位ベクトル（向きはサーバーが管理し、変わるのは壁反射のときだけ）
	speed: number,
	age: number,
	reflections: number,
	maxReflections: number,
	maxLifetime: number,
	reflectTimes: { number }, -- 直近の反射時刻（停滞判定用）
	stallTime: number,
	lastPosition: Vector3,
	wallParts: { BasePart }, -- このプレイヤーのアリーナの反射壁と奥壁
	wallParams: RaycastParams,
	onEnded: (BulletEndReason) -> (),
	ended: boolean,
}

local BulletService = {}

local bullets: { [Player]: BulletState } = {}
-- Phase 7：プレイヤーごとのアリーナ（原点・壁・弾の入れ物）。GameServer が登録する
type ArenaInfo = {
	origin: Vector3,
	wallParts: { BasePart },
	wallParams: RaycastParams,
	container: Instance,
}
local arenas: { [Player]: ArenaInfo } = {}

local function flatten(v: Vector3): Vector3
	return Vector3.new(v.X, 0, v.Z)
end

local function destroyBullet(state: BulletState)
	state.ended = true
	if bullets[state.player] == state then
		bullets[state.player] = nil
	end
	state.part:Destroy()
end

local function endBullet(state: BulletState, reason: BulletEndReason)
	if state.ended then
		return
	end
	destroyBullet(state)
	print(`[BulletService] bullet of {state.player.Name} ended: {reason} (reflections={state.reflections}, age={string.format("%.2f", state.age)})`)
	state.onEnded(reason)
end

local function createBulletPart(player: Player, origin: Vector3, angleDeg: number): BasePart
	local radius = Config.BulletRadius
	local core = Instance.new("Part")
	core.Name = `Bullet_{player.UserId}`
	core.Shape = Enum.PartType.Ball
	core.Size = Vector3.one * (radius * 2)
	core.Transparency = 1
	core.CanCollide = true
	core.CanQuery = false -- 予測線・壁判定の Spherecast に自分が映らないように
	core.CanTouch = false
	-- 質量・サイズ・物理特性を固定（摩擦0・弾性0。壁とは物理的に衝突しない）
	core.CustomPhysicalProperties = PhysicalProperties.new(Config.BulletDensity, 0, 0, 100, 100)
	core.CollisionGroup = Config.CollisionGroups.Bullet
	core.CFrame = CFrame.new(origin)

	-- 見た目はクライアントが描く（サーバーの物理パーツは複製の遅れで反射時に止まって見えるため）。
	-- クライアントは、この属性と共有の Reflection で同じ経路を再現する
	core:SetAttribute("LaunchOrigin", origin)
	core:SetAttribute("LaunchAngle", angleDeg)

	-- 【水平面の維持】手段：重力を打ち消す VectorForce ＋ 毎 Heartbeat の Y 速度ゼロ化と高さ補正。
	-- 理由：VectorForce で重力を相殺すると、Heartbeat の間（物理ステップ中）にも落下しない。
	-- 建物との衝突で生じた上下方向のずれは、Heartbeat で Y 速度を 0 にし、高さを BulletFlightY に戻して打ち消す。
	-- LinearVelocity 制約で速度を強制する方法は、力の上限次第で建物を押せなくなる／押しすぎるため採らない。
	local attachment = Instance.new("Attachment")
	attachment.Parent = core
	local antiGravity = Instance.new("VectorForce")
	antiGravity.Name = "AntiGravity"
	antiGravity.Attachment0 = attachment
	antiGravity.RelativeTo = Enum.ActuatorRelativeTo.World
	antiGravity.ApplyAtCenterOfMass = true
	antiGravity.Force = Vector3.new(0, core:GetMass() * Workspace.Gravity, 0)
	antiGravity.Parent = core

	return core
end

local function updateBullet(state: BulletState, dt: number)
	if state.ended then
		return
	end
	state.age += dt
	if state.age > state.maxLifetime then
		endBullet(state, "Lifetime")
		return
	end

	local part = state.part
	local actual = part.Position

	-- 停滞判定：実際の水平移動速度で測る（サーバーが速度を設定し続けても、建物に押し止められると動かない）
	local moved = flatten(actual - state.lastPosition).Magnitude
	local actualSpeed = if dt > 0 then moved / dt else state.speed
	if actualSpeed < Config.BulletStallSpeed then
		state.stallTime += dt
	else
		state.stallTime = 0
	end
	if state.stallTime >= Config.BulletStallTime then
		endBullet(state, "Stalled")
		return
	end

	-- 建物との接触で減速させる設定なら、物理が出した水平速度の大きさを上限として引き継ぐ
	if not Config.BulletKeepsSpeedOnImpact then
		state.speed = math.min(state.speed, flatten(part.AssemblyLinearVelocity).Magnitude)
	end

	local pos = Vector3.new(actual.X, Config.BulletFlightY, actual.Z)
	local teleport = math.abs(actual.Y - Config.BulletFlightY) > Config.BulletYTolerance
	local dir = state.direction
	local reflectionsThisFrame = 0

	-- 1. 保険：すでに壁に重なっていたら押し戻す（Spherecast は始点で重なっている壁を検出できないため）
	local resolved, overlapNormal, overlapWall = Reflection.resolveOverlap(pos, state.wallParts)
	if overlapNormal and overlapWall then
		if CollectionService:HasTag(overlapWall, Config.Tags.BackWall) then
			endBullet(state, "BackWall")
			return
		end
		pos = resolved
		teleport = true
		if dir:Dot(overlapNormal) < 0 then
			dir = Reflection.reflect(dir, overlapNormal).Unit
			reflectionsThisFrame += 1
		end
	end

	-- 2. 先読み：次の数フレームで壁に触れるなら、接触位置へ移して反射させる
	--    （弾 × ReflectWall は物理的に衝突しないので、ここで反射させないと壁をすり抜ける）
	if state.speed > 0 then
		local lookahead = state.speed * dt * Config.BulletWallLookaheadFrames
		local result = Reflection.step(pos, dir * state.speed, lookahead, state.wallParams)
		if result.endedBy == "BackWall" then
			endBullet(state, "BackWall")
			return
		end
		if result.reflections > 0 and result.contact then
			pos = result.contact
			teleport = true
			dir = result.velocity.Unit
			reflectionsThisFrame += result.reflections
		end
	end

	if reflectionsThisFrame > 0 then
		-- 確認用：反射位置（弾の中心）と、直前フレームの実移動速度
		print(
			`[BulletService] reflect #{state.reflections + reflectionsThisFrame} at X={string.format("%.2f", pos.X)} Z={string.format("%.2f", pos.Z)}`
				.. ` actualSpeed={string.format("%.1f", actualSpeed)} setSpeed={string.format("%.1f", state.speed)} age={string.format("%.2f", state.age)}`
		)
		state.reflections += reflectionsThisFrame
		state.part:SetAttribute(Config.Attributes.Reflections, state.reflections) -- Phase 9：隅の収集物の判定用
		if state.reflections > state.maxReflections then
			endBullet(state, "MaxReflections")
			return
		end
		for _ = 1, reflectionsThisFrame do
			table.insert(state.reflectTimes, state.age)
		end
		while #state.reflectTimes > 0 and state.age - state.reflectTimes[1] > Config.BulletRapidReflectWindow do
			table.remove(state.reflectTimes, 1)
		end
		if #state.reflectTimes >= Config.BulletRapidReflectCount then
			endBullet(state, "RapidReflections")
			return
		end
	end

	state.direction = dir
	if teleport then
		part.CFrame = CFrame.new(pos)
	end
	part.AssemblyLinearVelocity = dir * state.speed -- Y は 0
	part.AssemblyAngularVelocity = Vector3.zero
	state.lastPosition = pos
end

function BulletService.init()
	-- 以前の版の共有の入れ物（Workspace.Bullets）が残っていたら消す。Phase 7 からは各アリーナの中に作る
	local legacy = Workspace:FindFirstChild("Bullets")
	if legacy then
		legacy:Destroy()
	end
	RunService.Heartbeat:Connect(function(dt: number)
		for _, state in bullets do
			updateBullet(state, dt)
		end
	end)
end

-- プレイヤーのアリーナを登録する（GameServer がアリーナを作った直後に呼ぶ）。
-- 壁判定の対象：そのアリーナの反射壁と奥壁のみ（建物との衝突は物理に任せる。他のプレイヤーの壁は含めない）
function BulletService.registerArena(player: Player, origin: Vector3, walls: { BasePart }, container: Instance)
	local params = RaycastParams.new()
	params.FilterType = Enum.RaycastFilterType.Include
	params.FilterDescendantsInstances = walls
	arenas[player] = { origin = origin, wallParts = walls, wallParams = params, container = container }
end

-- プレイヤーのアリーナの登録を外す（弾も通知せずに消す）
function BulletService.unregisterArena(player: Player)
	BulletService.clear(player)
	arenas[player] = nil
end

-- 弾を発射する。x（アリーナのローカル座標）・angleDeg は検証済みであること。終了時に onEnded(reason) を呼ぶ。
function BulletService.fire(player: Player, x: number, angleDeg: number, onEnded: (BulletEndReason) -> ())
	local arena = arenas[player]
	assert(arena, "BulletService.fire called before registerArena")

	local existing = bullets[player]
	if existing then
		destroyBullet(existing)
	end

	local origin = arena.origin + Vector3.new(x, Config.BulletFlightY, Config.LaunchLineZ)
	local direction = Reflection.directionFromAngle(angleDeg)
	local part = createBulletPart(player, origin, angleDeg)
	part.Parent = arena.container
	part:SetNetworkOwner(nil)
	part.AssemblyLinearVelocity = direction * Config.BulletSpeed

	bullets[player] = {
		player = player,
		part = part,
		direction = direction,
		speed = Config.BulletSpeed,
		age = 0,
		reflections = 0,
		maxReflections = Config.StageMaxReflections(player:GetAttribute("StageId")),
		maxLifetime = Config.StageBulletMaxLifetime(player:GetAttribute("StageId")),
		reflectTimes = {},
		stallTime = 0,
		lastPosition = origin,
		wallParts = arena.wallParts,
		wallParams = arena.wallParams,
		onEnded = onEnded,
		ended = false,
	}
end

-- 指定プレイヤーの弾の現在位置（サーバー側。飛行中でなければ nil）。衝撃波の中心に使う
function BulletService.getBulletPosition(player: Player): Vector3?
	local state = bullets[player]
	if not state or state.ended or not state.part.Parent then
		return nil
	end
	return state.part.Position
end

-- 指定プレイヤーの弾を、通知せずに削除する
function BulletService.clear(player: Player)
	local state = bullets[player]
	if state then
		destroyBullet(state)
	end
end

-- すべての弾を、通知せずに削除する
function BulletService.clearAll()
	for _, state in bullets do
		destroyBullet(state)
	end
end

return BulletService
