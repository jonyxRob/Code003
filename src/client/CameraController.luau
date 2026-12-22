--!strict
-- カメラ（段階5）
-- ⓪フィールド（発射台をセットする前・プレイ終了後）：キャラクターの後ろ上空（低め）。街が画面の上側、キャラクターが下側
-- ①照準中（発射台をセットした後）：発射台の斜め後ろ（低め）。発射台とキャラクターが下側、街が上側
-- ②発射後：弾の斜め後ろ上空へ、Smooth で補間しながら追従
-- ③弾が街エリア（Z < TownFrontZ）に入ったら、少し後ろ上空へ引く（パノラマ。注視点は弾と街の中央の間）
-- ④弾が消えたら（または Settling・ShotResult になったら）、街全体を映す固定視点（全体表示）
-- Phase 9：フィールドで 🎥 を押すと、図鑑の収集物の位置確認（街の上空を奥の壁まで進む。収集物を壁越しに光らせる）
-- 爆発・衝撃波の Effect を受けたら、強めに揺らし（振幅は時間で減衰）、FOV を一瞬絞ってズームインする。
-- 演出は見た目だけで、ゲームの判定には関係しない
-- Phase 7：視点の計算はすべて自分のアリーナのローカル座標で行い、最後に原点（ArenaOrigin）を足してワールド座標にする

local CollectionService = game:GetService("CollectionService")
local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")
local UserInputService = game:GetService("UserInputService")
local Workspace = game:GetService("Workspace")

local Shared = ReplicatedStorage:WaitForChild("Shared")
local Config = require(Shared:WaitForChild("Config"))
local Types = require(Shared:WaitForChild("Types"))

local ArenaClient = require(script.Parent.ArenaClient)

type Mode = "Ground" | "Follow" | "Panorama" | "Overview" -- Ground：フィールドか照準（発射台をセットしたか）

export type Options = {
	getBullet: () -> Vector3?, -- 追従する弾の位置（クライアントが描いている弾。なければ nil）
	getCharacter: () -> Vector3?, -- キャラクターの位置（なければ nil）
	getAim: () -> (number, number), -- 発射位置 X と角度
	isLauncherReady: () -> boolean, -- 発射台をセットしたか
}

local CameraController = {}

local BIND_NAME = "DSA_Camera"

local mode: Mode = "Ground"
local getBulletPosition: () -> Vector3? = function()
	return nil
end
local getCharacter: () -> Vector3? = function()
	return nil
end
local getAim: () -> (number, number) = function()
	return 0, 0
end
local isLauncherReady: () -> boolean = function()
	return false
end
local lastCharacter = Vector3.new(0, Config.FloorTopY, Config.LaunchLineZ + Config.Field.SpawnZ)
local focus = Vector3.new(0, Config.BulletFlightY, Config.LaunchLineZ) -- 追従の注視点（最後に見えた弾の位置）
local seenBullet = false -- このショットで弾が一度でも見えたか（見えた後に消えたら全体表示へ）
local current: CFrame = CFrame.identity
local shakeRemaining = 0
local shakeDuration = 1
local shakeAmplitude = 0
local punchElapsed: number? = nil -- FOV のズームイン演出の経過時間（演出中だけ数値）
local random = Random.new()

-- ステージの奥行きに合わせた街の中央・全体表示の高さの倍率
local function stageId(): unknown
	return game:GetService("Players").LocalPlayer:GetAttribute("StageId")
end

local function townCenter(): Vector3
	return Vector3.new(0, Config.FloorTopY, (Config.TownFrontZ + Config.StageBackWallZ(stageId())) / 2)
end

-- 全体表示の引き具合（奥行きが 2 倍のステージは 1.6 倍）
local function depthZoom(): number
	return 1 + (Config.StageDepthScale(stageId()) - 1) * 0.6
end

-- 図鑑の収集物の位置確認（🎥）：フィールド（発射台をセットする前）でだけ使える
local scoutActive = false
local scoutZ = Config.Camera.Scout.StartZ
local scoutHighlights: { Highlight } = {}

local function clearScoutHighlights()
	for _, h in scoutHighlights do
		h:Destroy()
	end
	table.clear(scoutHighlights)
end

-- 自分のアリーナの収集物を、壁越しでも見えるように光らせる（クライアントだけの見た目）
local function addScoutHighlights()
	clearScoutHighlights()
	local spec = Config.Camera.Scout
	for _, hitbox in CollectionService:GetTagged(Config.Tags.Collectible) do
		local item = hitbox.Parent
		if item and item:IsA("Model") and ArenaClient.isMine(hitbox) then
			local h = Instance.new("Highlight")
			h.Name = "ScoutHighlight"
			local reflect = hitbox:GetAttribute(Config.Attributes.NeedsReflection) == true
			h.FillColor = if reflect then spec.HighlightReflectColor else spec.HighlightColor
			h.OutlineColor = h.FillColor
			h.FillTransparency = 0.35
			h.OutlineTransparency = 0
			h.DepthMode = Enum.HighlightDepthMode.AlwaysOnTop
			h.Adornee = item
			h.Parent = item
			table.insert(scoutHighlights, h)
		end
	end
end

local function scoutCFrame(dt: number): CFrame
	local spec = Config.Camera.Scout
	-- 奥行きの広いステージは、奥の壁の手前まで進む
	local endZ = spec.EndZ + (Config.StageBackWallZ(game:GetService("Players").LocalPlayer:GetAttribute("StageId")) - Config.BackWallZ)
	scoutZ = math.max(endZ, scoutZ - spec.Speed * dt)
	local eye = Vector3.new(0, Config.FloorTopY + spec.Height, scoutZ + spec.Back)
	return CFrame.lookAt(eye, Vector3.new(0, Config.FloorTopY, scoutZ))
end

-- フィールドで自由に見回すカメラ（右ドラッグ・ホイール・, . I O）。キャラクターを中心に回る
local ORBIT = Config.Camera.Orbit
local DEFAULT_PITCH = math.atan2(Config.Camera.FieldHeight, Config.Camera.FieldBack)
local DEFAULT_DISTANCE = math.sqrt(Config.Camera.FieldHeight ^ 2 + Config.Camera.FieldBack ^ 2)
local orbitActive = false -- 一度でも動かしたら true（いつもの視点に戻すまで）
local orbitYaw = 0 -- ラジアン（0＝いつもと同じ、後ろから街の方向を見る）
local orbitPitch = DEFAULT_PITCH
local orbitZoom = 1
local rotating = false -- 右ボタンを押している間
local keyTurn = 0 -- , . （-1・0・1）
local keyZoom = 0 -- I O

local function resetOrbit()
	orbitActive = false
	orbitYaw = 0
	orbitPitch = DEFAULT_PITCH
	orbitZoom = 1
end

local function orbitCFrame(dt: number): CFrame
	if keyTurn ~= 0 then
		orbitYaw += math.rad(ORBIT.KeyRotateSpeed) * keyTurn * dt
	end
	if keyZoom ~= 0 then
		orbitZoom = math.clamp(orbitZoom * (1 + ORBIT.KeyZoomSpeed * keyZoom * dt), ORBIT.ZoomMin, ORBIT.ZoomMax)
	end
	local pos = getCharacter()
	if pos then
		lastCharacter = ArenaClient.toLocal(pos)
	end
	local focus = lastCharacter + Vector3.new(0, ORBIT.FocusUp, 0)
	local dist = DEFAULT_DISTANCE * orbitZoom
	local h = dist * math.cos(orbitPitch)
	local eye = focus + Vector3.new(math.sin(orbitYaw) * h, dist * math.sin(orbitPitch), math.cos(orbitYaw) * h)
	return CFrame.lookAt(eye, focus)
end

-- フィールド（セット前・🎥 なし）で見回せるか
local function canOrbit(): boolean
	return mode == "Ground" and not scoutActive and not isLauncherReady()
end

local function aimCFrame(): CFrame
	local c = Config.Camera
	local x = getAim()
	-- ステージごとの上書き（Config.StageCamera）
	local stageId = Players.LocalPlayer:GetAttribute("StageId")
	local o = if typeof(stageId) == "string" then Config.StageCamera[stageId] else nil
	local height = if o and o.AimHeight then o.AimHeight else c.AimHeight
	local back = if o and o.AimBack then o.AimBack else c.AimBack
	local lookZ = if o and o.AimLookZ then o.AimLookZ else c.AimLookZ
	local lookY = if o and o.AimLookY then o.AimLookY else Config.FloorTopY
	local eye = Vector3.new(x * c.AimFollowX, Config.FloorTopY + height, Config.LaunchLineZ + back)
	return CFrame.lookAt(eye, Vector3.new(x * c.AimFollowX * 0.5, lookY, lookZ))
end

-- フィールド：キャラクターの後ろ上空。注視点は街の手前に固定して、街が画面の上側に入るようにする
local function fieldCFrame(): CFrame
	local c = Config.Camera
	local pos = getCharacter()
	if pos then
		lastCharacter = ArenaClient.toLocal(pos)
	end
	local p = lastCharacter
	local eye = Vector3.new(p.X * c.FieldFollowX, Config.FloorTopY + c.FieldHeight, p.Z + c.FieldBack)
	return CFrame.lookAt(eye, Vector3.new(p.X * c.FieldFollowX * 0.5, Config.FloorTopY, c.FieldLookZ))
end

-- 弾の斜め後ろ上空（後ろ＝+Z。反射で左右が入れ替わっても画面の向きが回らないよう、奥行き方向を固定する）
local function stageFollowOverride(): { [string]: number }?
	local stageId = Players.LocalPlayer:GetAttribute("StageId")
	if typeof(stageId) == "string" then
		return (Config.StageFollowCamera :: { [string]: { [string]: number } })[stageId]
	end
	return nil
end

local function followCFrame(target: Vector3): CFrame
	local c = Config.Camera
	local o = stageFollowOverride()
	local height = if o and o.FollowHeight then o.FollowHeight else c.FollowHeight
	local back = if o and o.FollowBack then o.FollowBack else c.FollowBack
	local ahead = if o and o.FollowLookAhead then o.FollowLookAhead else c.FollowLookAhead
	local lookUp = if o and o.FollowLookUp then o.FollowLookUp else c.FollowLookUp
	local eye = Vector3.new(target.X, Config.FloorTopY + height, target.Z + back)
	local lookAt = target + Vector3.new(0, lookUp, -ahead)
	return CFrame.lookAt(eye, lookAt)
end

local function panoramaCFrame(target: Vector3): CFrame
	local c = Config.Camera
	local o = stageFollowOverride()
	local height = if o and o.PanoramaHeight then o.PanoramaHeight else c.PanoramaHeight
	local back = if o and o.PanoramaBack then o.PanoramaBack else c.PanoramaBack
	local lookUp = if o and o.PanoramaLookUp then o.PanoramaLookUp else c.PanoramaLookUp
	local eye = Vector3.new(target.X * c.PanoramaFollowX, Config.FloorTopY + height, target.Z + back)
	-- 低い位置から、床より上（ビルの中ほど）を見る：高いビル群を見上げる構図
	local lookAt = target:Lerp(townCenter(), c.PanoramaLookAtTown) + Vector3.new(0, lookUp, 0)
	return CFrame.lookAt(eye, lookAt)
end

-- 街全体を映す固定視点
local function overviewCFrame(): CFrame
	local c = Config.Camera
	local zoom = depthZoom()
	local eye = Vector3.new(0, Config.FloorTopY + c.OverviewHeight * zoom, Config.TownFrontZ + c.OverviewBack * zoom)
	return CFrame.lookAt(eye, townCenter())
end

local function onRender(dt: number)
	local camera = Workspace.CurrentCamera
	if not camera then
		return
	end

	local target: CFrame
	if mode == "Ground" then
		if scoutActive and isLauncherReady() then
			CameraController.setScout(false) -- 発射台をセットしたら位置確認は終わり
		end
		if scoutActive or isLauncherReady() then
			resetOrbit() -- 位置確認・照準のあとは、いつもの視点から
		end
		target = if scoutActive then scoutCFrame(dt)
			elseif isLauncherReady() then aimCFrame()
			elseif orbitActive then orbitCFrame(dt)
			else fieldCFrame()
		if rotating then
			UserInputService.MouseBehavior = Enum.MouseBehavior.LockCurrentPosition -- 回している間はマウスを止める
		end
	elseif mode == "Overview" then
		target = overviewCFrame()
	else
		local pos = getBulletPosition()
		if pos then
			seenBullet = true
			focus = ArenaClient.toLocal(pos)
			if mode == "Follow" and pos.Z < Config.TownFrontZ then
				mode = "Panorama"
			end
		elseif seenBullet then
			mode = "Overview" -- 弾が消えた：街全体を見せる
		end
		local finale = stageFollowOverride()
		if finale and finale.FinaleZ and focus.Z < finale.FinaleZ and mode ~= "Overview" then
			-- 最後の見せ場（惑星）：弾に寄らず、中央から全体を引きで見せる（どこが爆発しているか分かるように）
			local eye = Vector3.new(0, Config.FloorTopY + finale.FinaleHeight, finale.FinaleLookZ + finale.FinaleBack)
			target = CFrame.lookAt(eye, Vector3.new(0, Config.FloorTopY + finale.FinaleLookY, finale.FinaleLookZ))
		elseif mode == "Follow" then
			target = followCFrame(focus)
		elseif mode == "Panorama" then
			target = panoramaCFrame(focus)
		else
			target = overviewCFrame()
		end
	end

	-- ローカル座標の視点を、自分のアリーナの位置へ移す
	target += ArenaClient.origin()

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

function CameraController.init(options: Options)
	getBulletPosition = options.getBullet
	getCharacter = options.getCharacter
	getAim = options.getAim
	isLauncherReady = options.isLauncherReady
	current = fieldCFrame() + ArenaClient.origin()
	RunService:BindToRenderStep(BIND_NAME, Enum.RenderPriority.Camera.Value + 1, onRender)

	-- フィールドで見回す：右ドラッグで回す、ホイールで寄る／引く、, . で回す、I O で寄る／引く
	local function stopRotating()
		if rotating then
			rotating = false
			UserInputService.MouseBehavior = Enum.MouseBehavior.Default
		end
	end
	UserInputService.InputBegan:Connect(function(input: InputObject, processed: boolean)
		local key = input.KeyCode
		-- , . は Roblox 標準のカメラ操作が先に受け取る（processed = true で届く）。文字の入力中でなければ受け付ける
		local camKey = key == Config.Keys.CamLeft.Key or key == Config.Keys.CamRight.Key
		if processed and not (camKey and UserInputService:GetFocusedTextBox() == nil) then
			return
		end
		if not canOrbit() then
			return
		end
		if input.UserInputType == Enum.UserInputType.MouseButton2 then
			rotating = true
			orbitActive = true
		elseif key == Config.Keys.CamLeft.Key then
			keyTurn = -1
			orbitActive = true
		elseif key == Config.Keys.CamRight.Key then
			keyTurn = 1
			orbitActive = true
		elseif key == Config.Keys.ZoomIn.Key then
			keyZoom = -1
			orbitActive = true
		elseif key == Config.Keys.ZoomOut.Key then
			keyZoom = 1
			orbitActive = true
		end
	end)
	UserInputService.InputEnded:Connect(function(input: InputObject)
		local key = input.KeyCode
		if input.UserInputType == Enum.UserInputType.MouseButton2 then
			stopRotating()
		elseif key == Config.Keys.CamLeft.Key or key == Config.Keys.CamRight.Key then
			keyTurn = 0
		elseif key == Config.Keys.ZoomIn.Key or key == Config.Keys.ZoomOut.Key then
			keyZoom = 0
		end
	end)
	UserInputService.InputChanged:Connect(function(input: InputObject, processed: boolean)
		if input.UserInputType == Enum.UserInputType.MouseMovement then
			if rotating then
				if not canOrbit() then
					stopRotating()
					return
				end
				local speed = math.rad(ORBIT.RotateSpeed)
				orbitYaw -= input.Delta.X * speed
				orbitPitch = math.clamp(orbitPitch + input.Delta.Y * speed, math.rad(ORBIT.PitchMin), math.rad(ORBIT.PitchMax))
			end
		elseif input.UserInputType == Enum.UserInputType.MouseWheel and not processed and canOrbit() then
			orbitActive = true
			orbitZoom = math.clamp(orbitZoom * (1 - input.Position.Z * ORBIT.ZoomStep), ORBIT.ZoomMin, ORBIT.ZoomMax)
		end
	end)
end

-- 図鑑の収集物の位置確認（🎥）を始める／やめる。始めると街の手前から奥の壁まで自動で進んで止まる
local scoutChanged: ((active: boolean) -> ())? = nil
function CameraController.setScout(active: boolean)
	if active == scoutActive then
		return
	end
	scoutActive = active
	if active then
		scoutZ = Config.Camera.Scout.StartZ
		addScoutHighlights()
	else
		clearScoutHighlights()
	end
	local cb = scoutChanged
	if cb then
		cb(active)
	end
end

function CameraController.isScouting(): boolean
	return scoutActive
end

-- 位置確認の開始・終了を知らせる先（ボタンの見た目の更新用）
function CameraController.onScoutChanged(callback: (active: boolean) -> ())
	scoutChanged = callback
end

function CameraController.setState(state: Types.SessionState)
	if state ~= "Idle" and state ~= "Aiming" and state ~= "Finished" then
		CameraController.setScout(false)
		resetOrbit() -- 発射したら、次のフィールドはいつもの視点から
	end
	if state == "Idle" or state == "Aiming" or state == "Finished" then
		mode = "Ground"
	elseif state == "InFlight" and mode == "Ground" then
		mode = "Follow"
		seenBullet = false
		focus = Vector3.new(0, Config.BulletFlightY, Config.LaunchLineZ)
		local pos = getBulletPosition()
		if pos then
			focus = ArenaClient.toLocal(pos)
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
