--!strict
-- カメラ（段階5）
-- ①照準中：斜め見下ろしに固定
-- ②発射後：弾の斜め後ろ上空へ、Smooth で補間しながら追従
-- ③弾が街エリア（Z < TownFrontZ）に入ったら、少し後ろ上空へ引く（パノラマ。注視点は弾と街の中央の間）
-- ④弾が消えたら（または Settling・ShotResult になったら）、街全体を映す固定視点（全体表示）
-- 爆発・衝撃波の Effect を受けたら、強めに揺らし（振幅は時間で減衰）、FOV を一瞬絞ってズームインする。
-- 演出は見た目だけで、ゲームの判定には関係しない

local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")
local Workspace = game:GetService("Workspace")

local Shared = ReplicatedStorage:WaitForChild("Shared")
local Config = require(Shared:WaitForChild("Config"))
local Types = require(Shared:WaitForChild("Types"))

type Mode = "Aim" | "Follow" | "Panorama" | "Overview"

local CameraController = {}

local BIND_NAME = "DSA_Camera"

local mode: Mode = "Aim"
local getBulletPosition: () -> Vector3? = function()
	return nil
end
local focus = Vector3.new(0, Config.BulletFlightY, Config.LaunchLineZ) -- 追従の注視点（最後に見えた弾の位置）
local seenBullet = false -- このショットで弾が一度でも見えたか（見えた後に消えたら全体表示へ）
local current: CFrame = CFrame.identity
local shakeRemaining = 0
local shakeDuration = 1
local shakeAmplitude = 0
local punchElapsed: number? = nil -- FOV のズームイン演出の経過時間（演出中だけ数値）
local random = Random.new()

local TOWN_CENTER = Vector3.new(0, Config.FloorTopY, (Config.TownFrontZ + Config.BackWallZ) / 2)

local function aimCFrame(): CFrame
	local eye = Vector3.new(0, Config.FloorTopY + Config.Camera.AimHeight, Config.LaunchLineZ + Config.Camera.AimBack)
	return CFrame.lookAt(eye, TOWN_CENTER)
end

-- 弾の斜め後ろ上空（後ろ＝+Z。反射で左右が入れ替わっても画面の向きが回らないよう、奥行き方向を固定する）
local function followCFrame(target: Vector3): CFrame
	local c = Config.Camera
	local eye = Vector3.new(target.X, Config.FloorTopY + c.FollowHeight, target.Z + c.FollowBack)
	local lookAt = target + Vector3.new(0, 0, -c.FollowLookAhead)
	return CFrame.lookAt(eye, lookAt)
end

local function panoramaCFrame(target: Vector3): CFrame
	local c = Config.Camera
	local eye = Vector3.new(target.X * c.PanoramaFollowX, Config.FloorTopY + c.PanoramaHeight, target.Z + c.PanoramaBack)
	local lookAt = target:Lerp(TOWN_CENTER, c.PanoramaLookAtTown)
	return CFrame.lookAt(eye, lookAt)
end

-- 街全体を映す固定視点
local function overviewCFrame(): CFrame
	local c = Config.Camera
	local eye = Vector3.new(0, Config.FloorTopY + c.OverviewHeight, Config.TownFrontZ + c.OverviewBack)
	return CFrame.lookAt(eye, TOWN_CENTER)
end

local function onRender(dt: number)
	local camera = Workspace.CurrentCamera
	if not camera then
		return
	end

	local target: CFrame
	if mode == "Aim" then
		target = aimCFrame()
	elseif mode == "Overview" then
		target = overviewCFrame()
	else
		local pos = getBulletPosition()
		if pos then
			seenBullet = true
			focus = pos
			if mode == "Follow" and pos.Z < Config.TownFrontZ then
				mode = "Panorama"
			end
		elseif seenBullet then
			mode = "Overview" -- 弾が消えた：街全体を見せる
		end
		if mode == "Follow" then
			target = followCFrame(focus)
		elseif mode == "Panorama" then
			target = panoramaCFrame(focus)
		else
			target = overviewCFrame()
		end
	end

	-- 指数的に目標へ近づける（フレームレートに依存しない補間）
	local alpha = 1 - math.exp(-Config.Camera.Smooth * dt)
	current = current:Lerp(target, alpha)

	local cf = current
	if shakeRemaining > 0 then
		shakeRemaining = math.max(0, shakeRemaining - dt)
		local amp = shakeAmplitude * (shakeRemaining / shakeDuration)
		cf = cf * CFrame.new(random:NextNumber(-amp, amp), random:NextNumber(-amp, amp), 0)
	end

	-- 一瞬のズームイン：FOV を Base → Punch → Base（半周期の sin で往復）
	local c = Config.Camera
	local fov = c.BaseFov
	local elapsed = punchElapsed
	if elapsed then
		elapsed += dt
		if elapsed >= c.PunchTime then
			punchElapsed = nil
		else
			punchElapsed = elapsed
			fov = c.BaseFov + (c.PunchFov - c.BaseFov) * math.sin(math.pi * elapsed / c.PunchTime)
		end
	end

	-- 既定のカメラスクリプトに上書きされないよう、毎フレーム Scriptable と位置を設定する
	camera.CameraType = Enum.CameraType.Scriptable
	camera.CFrame = cf
	camera.FieldOfView = fov
end

-- getBullet：追従する弾の位置（クライアントが描いている弾。なければ nil）
function CameraController.init(getBullet: () -> Vector3?)
	getBulletPosition = getBullet
	current = aimCFrame()
	RunService:BindToRenderStep(BIND_NAME, Enum.RenderPriority.Camera.Value + 1, onRender)
end

function CameraController.setState(state: Types.SessionState)
	if state == "Idle" or state == "Aiming" or state == "Finished" then
		mode = "Aim"
	elseif state == "InFlight" and mode == "Aim" then
		mode = "Follow"
		seenBullet = false
		focus = Vector3.new(0, Config.BulletFlightY, Config.LaunchLineZ)
		local pos = getBulletPosition()
		if pos then
			focus = pos
			seenBullet = true
		end
	elseif state == "Settling" or state == "ShotResult" then
		mode = "Overview" -- 弾が終わったら街全体を見せる
	end
end

-- 爆発・衝撃波の衝撃演出：強めの減衰揺れと、一瞬のズームイン（FOV）
function CameraController.impact(kind: "Explosion" | "Shockwave")
	local spec = Config.Camera.Impact[kind]
	-- 揺れの途中で次の衝撃が来たら、強いほうを採る
	local currentAmp = if shakeRemaining > 0 then shakeAmplitude * (shakeRemaining / shakeDuration) else 0
	if spec.ShakeAmplitude >= currentAmp then
		shakeAmplitude = spec.ShakeAmplitude
		shakeDuration = spec.ShakeDuration
		shakeRemaining = spec.ShakeDuration
	end
	punchElapsed = 0
end

return CameraController
