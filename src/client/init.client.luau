--!strict
-- クライアント起動と連携（段階5＋ブラッシュアップ v2）

local Debris = game:GetService("Debris")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local TweenService = game:GetService("TweenService")
local UserInputService = game:GetService("UserInputService")
local Workspace = game:GetService("Workspace")

local Shared = ReplicatedStorage:WaitForChild("Shared")
local Config = require(Shared:WaitForChild("Config"))
local Types = require(Shared:WaitForChild("Types"))

local AimController = require(script.AimController)
local CameraController = require(script.CameraController)
local UIController = require(script.UIController)

local remoteFolder = ReplicatedStorage:WaitForChild("Remotes")
local startRemote = remoteFolder:WaitForChild(Config.RemoteNames.Start) :: RemoteEvent
local fireRemote = remoteFolder:WaitForChild(Config.RemoteNames.Fire) :: RemoteEvent
local stateRemote = remoteFolder:WaitForChild(Config.RemoteNames.StateChanged) :: RemoteEvent
local effectRemote = remoteFolder:WaitForChild(Config.RemoteNames.Effect) :: RemoteEvent
local shockwaveRemote = remoteFolder:WaitForChild(Config.RemoteNames.Shockwave) :: RemoteEvent
local shotResultRemote = remoteFolder:WaitForChild(Config.RemoteNames.ShotResult) :: RemoteEvent
local playResultRemote = remoteFolder:WaitForChild(Config.RemoteNames.PlayResult) :: RemoteEvent
local endPlayRemote = remoteFolder:WaitForChild(Config.RemoteNames.EndPlay) :: RemoteEvent
local scorePopupRemote = remoteFolder:WaitForChild(Config.RemoteNames.ScorePopup) :: RemoteEvent

-- アリーナ（反射壁）が届いてから照準を始める
Workspace:WaitForChild("Arena")

local function toSessionState(value: unknown): Types.SessionState?
	if value == "Idle" then
		return "Idle"
	elseif value == "Aiming" then
		return "Aiming"
	elseif value == "InFlight" then
		return "InFlight"
	elseif value == "Settling" then
		return "Settling"
	elseif value == "ShotResult" then
		return "ShotResult"
	elseif value == "Finished" then
		return "Finished"
	end
	return nil
end

-- 結果のログ出力（確認用。画面表示は UIController）。サーバーから届いた値をそのまま表示するだけで、計算はしない
local function formatBreakdown(b: any): string
	if typeof(b) ~= "table" then
		return "(invalid)"
	end
	return `total={b.total} (destruction={b.destruction} chain={b.chain} physics={b.physics} target={b.target})`
end

local function onShotResult(result: any)
	if typeof(result) ~= "table" then
		return
	end
	local diff = result.breakdown and result.breakdown.total - result.bestBefore or 0
	print(
		`[Result] shot #{result.shotIndex}: {formatBreakdown(result.breakdown)}`
			.. ` best-before={result.bestBefore} diff={if diff >= 0 then "+" else ""}{diff}`
			.. `{if result.isBest then " NEW BEST" else ""} shotsLeft={result.shotsLeft}`
	)
end

local function onPlayResult(result: any)
	if typeof(result) ~= "table" then
		return
	end
	print(`[Result] PLAY FINISHED: best shot #{result.bestShotIndex} = {result.bestTotal} (endedEarly={result.endedEarly})`)
	if typeof(result.shots) == "table" then
		for _, shot in result.shots do
			print(`[Result]   shot #{shot.shotIndex}: {formatBreakdown(shot.breakdown)}`)
		end
	end
end

-- 爆発の演出（見た目のみ。判定はサーバー）：閃光の球が広がって消え、火花が飛ぶ
local function playExplosion(position: Vector3, radius: number)
	local spec = Config.Effects.Explosion
	local camera = Workspace.CurrentCamera
	if not camera then
		return
	end

	local flash = Instance.new("Part")
	flash.Name = "ExplosionFlash"
	flash.Shape = Enum.PartType.Ball
	flash.Anchored = true
	flash.CanCollide = false
	flash.CanQuery = false
	flash.CanTouch = false
	flash.CastShadow = false
	flash.Material = Enum.Material.Neon
	flash.Color = spec.FlashColor
	flash.Size = Vector3.one * (radius * spec.FlashStartScale)
	flash.CFrame = CFrame.new(position)
	flash.Parent = camera

	local attachment = Instance.new("Attachment")
	attachment.Parent = flash
	local emitter = Instance.new("ParticleEmitter")
	emitter.Enabled = false
	emitter.Lifetime = spec.Lifetime
	emitter.Speed = NumberRange.new(radius * spec.SpeedScale.Min, radius * spec.SpeedScale.Max)
	emitter.SpreadAngle = Vector2.new(180, 180)
	emitter.Size = NumberSequence.new(spec.SizeStart, spec.SizeEnd)
	emitter.Transparency = NumberSequence.new(0, 1)
	emitter.Color = ColorSequence.new(spec.ColorStart, spec.ColorEnd)
	emitter.LightEmission = spec.LightEmission
	emitter.Parent = attachment
	emitter:Emit(spec.Particles)

	TweenService:Create(flash, TweenInfo.new(spec.FlashTime), {
		Size = Vector3.one * (radius * spec.FlashEndScale),
		Transparency = 1,
	}):Play()
	Debris:AddItem(flash, spec.Cleanup)
end

local function newEffectPart(name: string, shape: Enum.PartType, color: Color3, parent: Instance): Part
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
	part.Parent = parent
	return part
end

-- 衝撃波の演出（見た目のみ）：光るドーム＋床を走るリング＋中心の閃光＋粒子
local function playShockwave(position: Vector3, radius: number)
	local spec = Config.Effects.Shockwave
	local camera = Workspace.CurrentCamera
	if not camera then
		return
	end
	local easeOut = function(t: number): TweenInfo
		return TweenInfo.new(t, Enum.EasingStyle.Quad, Enum.EasingDirection.Out)
	end

	-- ドーム：効果半径まで広がりながら消える
	local dome = newEffectPart("ShockwaveDome", Enum.PartType.Ball, spec.Color, camera)
	dome.Transparency = spec.StartTransparency
	dome.Size = Vector3.one * (radius * spec.StartScale)
	dome.CFrame = CFrame.new(position)
	TweenService:Create(dome, easeOut(spec.Time), {
		Size = Vector3.one * (radius * spec.EndScale),
		Transparency = 1,
	}):Play()

	-- 床を走るリング：上から見て範囲がはっきり分かるよう、床の少し上を効果半径まで広がる
	local ringY = Config.FloorTopY + spec.RingThickness / 2
	local ring = newEffectPart("ShockwaveRing", Enum.PartType.Cylinder, spec.Color, camera)
	ring.Transparency = spec.RingStartTransparency
	ring.Size = Vector3.new(spec.RingThickness, radius * spec.StartScale, radius * spec.StartScale)
	ring.CFrame = CFrame.new(position.X, ringY, position.Z) * CFrame.Angles(0, 0, math.rad(90)) -- 軸を縦にして平たい円盤にする
	TweenService:Create(ring, easeOut(spec.RingTime), {
		Size = Vector3.new(spec.RingThickness, radius * 2, radius * 2),
		Transparency = 1,
	}):Play()

	-- 中心の閃光
	local flash = newEffectPart("ShockwaveFlash", Enum.PartType.Ball, spec.FlashColor, camera)
	flash.Size = Vector3.one * spec.FlashSize
	flash.CFrame = CFrame.new(position)
	TweenService:Create(flash, easeOut(spec.FlashTime), {
		Size = Vector3.one * (spec.FlashSize * 2),
		Transparency = 1,
	}):Play()

	-- 粒子：中心から全方向に飛び散る
	local attachment = Instance.new("Attachment")
	attachment.Parent = flash
	local emitter = Instance.new("ParticleEmitter")
	emitter.Enabled = false
	emitter.Lifetime = spec.ParticleLifetime
	emitter.Speed = NumberRange.new(radius * spec.ParticleSpeedScale.Min, radius * spec.ParticleSpeedScale.Max)
	emitter.SpreadAngle = Vector2.new(180, 180)
	emitter.Size = NumberSequence.new(spec.ParticleSize, 0)
	emitter.Transparency = NumberSequence.new(0, 1)
	emitter.Color = ColorSequence.new(spec.Color)
	emitter.LightEmission = 1
	emitter.Parent = attachment
	emitter:Emit(spec.Particles)

	Debris:AddItem(dome, spec.Cleanup)
	Debris:AddItem(ring, spec.Cleanup)
	Debris:AddItem(flash, spec.Cleanup)
end

effectRemote.OnClientEvent:Connect(function(kind: unknown, position: unknown, radius: unknown)
	if typeof(position) ~= "Vector3" or typeof(radius) ~= "number" then
		return
	end
	if kind == "Explosion" then
		playExplosion(position, radius)
		CameraController.impact("Explosion")
	elseif kind == "Shockwave" then
		playShockwave(position, radius)
		CameraController.impact("Shockwave")
	end
end)

-- プレイ中のポップアップ（アイコン＋数値のみ）。値はサーバーが計算したもので、表示するだけ
scorePopupRemote.OnClientEvent:Connect(function(kind: unknown, position: unknown, value: unknown)
	if typeof(position) ~= "Vector3" or typeof(value) ~= "number" then
		return
	end
	if kind == "Combo" then
		UIController.showCombo(value)
	elseif kind == "Explosion" then
		UIController.showPointsPopup(position, value)
	end
end)

CameraController.init(function(): Vector3?
	return AimController.getShownBulletPosition()
end)
local gui = UIController.init({
	onFire = function()
		AimController.requestFire()
	end,
	onShockwave = function()
		AimController.requestShockwave()
	end,
	onEndPlay = function()
		print("[Client] end play")
		endPlayRemote:FireServer()
	end,
	onRetry = function()
		print("[Client] retry")
		startRemote:FireServer() -- サーバーは Finished からの Start を受け付け、リセット済みの街で即 Aiming にする
	end,
})
AimController.init({
	gui = gui,
	fireRemote = fireRemote,
	shockwaveRemote = shockwaveRemote,
	onShockwaveSent = function()
		UIController.markShockwaveUsed()
	end,
})

stateRemote.OnClientEvent:Connect(function(value: unknown)
	local state = toSessionState(value)
	if not state then
		warn(`[Client] unknown state: {tostring(value)}`)
		return
	end
	AimController.setState(state)
	UIController.setState(state)
	CameraController.setState(state)
end)

shotResultRemote.OnClientEvent:Connect(function(result: any)
	onShotResult(result)
	if typeof(result) == "table" and typeof(result.breakdown) == "table" then
		UIController.showShotResult(result)
	end
end)
playResultRemote.OnClientEvent:Connect(function(result: any)
	onPlayResult(result)
	if typeof(result) == "table" then
		UIController.showPlayResult(result)
	end
end)

-- PC のショートカット：プレイ終了中に R キーでリトライ（結果パネルのリトライボタンと同じ）
UserInputService.InputBegan:Connect(function(input: InputObject, processed: boolean)
	if not processed and input.KeyCode == Enum.KeyCode.R then
		UIController.retry()
	end
end)

-- 準備ができたらセッションを開始する
startRemote:FireServer()
