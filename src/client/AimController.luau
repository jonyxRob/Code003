--!strict
-- 照準・予測線・発射入力・発射後の弾の表示・衝撃波入力（段階3）
-- ブラッシュアップ v2：予測線の到達点マーカー、当たる建物のハイライト、飛行中の衝撃波の有効範囲ガイド
-- 横位置 X：A／D・←／→（PC）、左下のボタン ◀ ▶（スマホ・PC）
-- 角度：ポインター（マウス／タッチ）から床面へのレイの交点の方向、または左下のボタン ↶ ↷
-- 発射：発射ボタン、Space／Enter（Aiming のときだけ）

local CollectionService = game:GetService("CollectionService")
local GuiService = game:GetService("GuiService")
local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")
local UserInputService = game:GetService("UserInputService")
local Workspace = game:GetService("Workspace")

local Shared = ReplicatedStorage:WaitForChild("Shared")
local Config = require(Shared:WaitForChild("Config"))
local Types = require(Shared:WaitForChild("Types"))
local Reflection = require(Shared:WaitForChild("Reflection"))

local Locale = require(script.Parent.Locale)
local ArenaClient = require(script.Parent.ArenaClient)

export type Options = {
	gui: ScreenGui,
	fireRemote: RemoteEvent,
	shockwaveRemote: RemoteEvent,
	onShockwaveSent: () -> (), -- 衝撃波を送ったとき（UI のボタンを使用済みにする）
	onBulletShown: (ball: BasePart) -> (), -- 表示用の弾を作ったとき（光の尾などの演出・発射音）
	onReflect: (center: Vector3, count: number) -> (), -- 表示中の弾が壁で反射したとき（count は何回目か）
}

type VisualPart = {
	part: Part,
	transparency: number, -- 表示時の透明度
}

local AimController = {}

local state: Types.SessionState = "Idle"
local launcherReady = false -- 発射台をセットしたか（LauncherController が設定する）。セットしていない間は照準・発射しない
local aimX = 0
local aimAngle = 0
local firePendingUntil = 0
local fireRemote: RemoteEvent? = nil
local shockwaveRemote: RemoteEvent? = nil
local onShockwaveSent: (() -> ())? = nil
local onBulletShown: ((ball: BasePart) -> ())? = nil
local onReflect: ((center: Vector3, count: number) -> ())? = nil
local shockwaveSent = false -- このショットで衝撃波を送ったか（クライアント側の1回制限。最終判定はサーバー）
local inFlightSince = 0 -- InFlight になった時刻（os.clock）

local leftHeld = false -- 位置（A/D）
local rightHeld = false
local turnLeftHeld = false -- 向き（←/→）
local turnRightHeld = false
local pointerMode: "Mouse" | "Touch" | "Pad" = "Mouse"
local touchAimScreenPos: Vector2? = nil
local uiTouches: { [InputObject]: boolean } = {} -- UI 上で始まったタッチ（照準に使わない）

local visuals: { VisualPart } = {}
local segments: { Part } = {}
local marker: Part? = nil
local arrowShaft: Part? = nil
local arrowHeads: { Part } = {}
local endRing: { Part } = {} -- 予測線の到達点マーカー（リング）
local endOrb: Part? = nil -- 到達点マーカー（中心の光る球）
local targetHighlight: Highlight? = nil -- 予測線が当たる破壊対象の建物
local guideRing: { Part } = {} -- 衝撃波の有効範囲ガイド（リング）
local guideFill: Part? = nil -- 衝撃波の有効範囲ガイド（内側の薄い塗り）

-- 衝撃波の有効範囲の目安：タグ別の半径の最大
local GUIDE_RADIUS = (function(): number
	local r = 0
	for _, v in Config.ShockwaveRadiusByTag do
		r = math.max(r, v)
	end
	return r
end)()

local DESTRUCTIBLE_TAGS = {
	Config.Tags.DestructibleNormal,
	Config.Tags.DestructibleFragile,
	Config.Tags.DestructibleExplosive,
	Config.Tags.DestructibleHighValue,
}

-- 照準のボタン（左下）：押している入力（ボタン名 → 入力）
local padFrame: Frame? = nil
local padButtons: { [string]: TextButton } = {}
local padHeld: { [string]: InputObject } = {}

local predictParams = RaycastParams.new()
predictParams.FilterType = Enum.RaycastFilterType.Include

-- ============================================================
-- 見た目（ローカル専用パーツ。プールして再利用する）
-- ============================================================

local function newVisualPart(name: string, color: Color3, transparency: number, parent: Instance): Part
	local part = Instance.new("Part")
	part.Name = name
	part.Anchored = true
	part.CanCollide = false
	part.CanQuery = false
	part.CanTouch = false
	part.CastShadow = false
	part.Material = Enum.Material.Neon
	part.Color = color
	part.Transparency = 1
	part.Size = Vector3.one
	part.Parent = parent
	table.insert(visuals, { part = part, transparency = transparency })
	return part
end

local function setVisualsVisible(visible: boolean)
	for _, v in visuals do
		v.part.Transparency = if visible then v.transparency else 1
	end
end

local function hidePart(part: Part)
	part.Transparency = 1
end

local function showPart(part: Part)
	for _, v in visuals do
		if v.part == part then
			part.Transparency = v.transparency
			return
		end
	end
end

local function createVisuals()
	local camera = Workspace.CurrentCamera
	assert(camera, "AimController: no CurrentCamera")
	local folder = Instance.new("Folder")
	folder.Name = "AimVisuals"
	folder.Parent = camera

	local av = Config.AimVisual
	for i = 1, Config.MaxPredictionReflections + 1 do
		table.insert(segments, newVisualPart(`PredictSegment{i}`, av.LineColor, av.LineTransparency, folder))
	end

	local m = newVisualPart("LaunchMarker", av.MarkerColor, av.MarkerTransparency, folder)
	m.Shape = Enum.PartType.Cylinder
	m.Size = Vector3.new(av.MarkerThickness, Config.BulletRadius * 2, Config.BulletRadius * 2)
	marker = m

	arrowShaft = newVisualPart("ArrowShaft", av.ArrowColor, 0, folder)
	for i = 1, 2 do
		table.insert(arrowHeads, newVisualPart(`ArrowHead{i}`, av.ArrowColor, 0, folder))
	end

	-- 到達点マーカー（照準中だけ表示する visuals に入れる）
	local em = av.EndMarker
	for i = 1, em.RingSegments do
		table.insert(endRing, newVisualPart(`EndRing{i}`, em.Color, em.RingTransparency, folder))
	end
	local orb = newVisualPart("EndOrb", em.Color, 0, folder)
	orb.Shape = Enum.PartType.Ball
	endOrb = orb

	-- 当たる建物のハイライト（ローカル専用）
	local th = av.TargetHighlight
	local highlight = Instance.new("Highlight")
	highlight.Name = "TargetHighlight"
	highlight.FillColor = th.FillColor
	highlight.FillTransparency = th.FillTransparency
	highlight.OutlineColor = th.OutlineColor
	highlight.OutlineTransparency = th.OutlineTransparency
	highlight.DepthMode = Enum.HighlightDepthMode.AlwaysOnTop
	highlight.Enabled = false
	highlight.Parent = folder
	targetHighlight = highlight

	-- 衝撃波のガイド（照準用の visuals とは別に、飛行中だけ表示する）
	local sg = av.ShockwaveGuide
	for i = 1, sg.Segments do
		local part = Instance.new("Part")
		part.Name = `GuideRing{i}`
		part.Anchored = true
		part.CanCollide = false
		part.CanQuery = false
		part.CanTouch = false
		part.CastShadow = false
		part.Material = Enum.Material.Neon
		part.Color = sg.Color
		part.Transparency = 1
		part.Parent = folder
		table.insert(guideRing, part)
	end
	local fill = Instance.new("Part")
	fill.Name = "GuideFill"
	fill.Shape = Enum.PartType.Cylinder
	fill.Anchored = true
	fill.CanCollide = false
	fill.CanQuery = false
	fill.CanTouch = false
	fill.CastShadow = false
	fill.Material = Enum.Material.Neon
	fill.Color = sg.Color
	fill.Transparency = 1
	fill.Size = Vector3.new(sg.RingThickness, GUIDE_RADIUS * 2, GUIDE_RADIUS * 2)
	fill.Parent = folder
	guideFill = fill
end

-- 床と平行なリングを、短い棒をつないで描く（center は中心、radius は中心線の半径）
local function placeRing(parts: { Part }, center: Vector3, radius: number, width: number, thickness: number)
	local n = #parts
	local chord = 2 * radius * math.sin(math.pi / n) + width * 0.5 -- 継ぎ目に隙間が出ないよう少し長くする
	for i, part in parts do
		local a = (i - 0.5) / n * 2 * math.pi
		local pos = center + Vector3.new(math.cos(a) * radius, 0, math.sin(a) * radius)
		local tangent = Vector3.new(-math.sin(a), 0, math.cos(a))
		part.Size = Vector3.new(width, thickness, chord)
		part.CFrame = CFrame.lookAt(pos, pos + tangent)
	end
end

local function isDestructiblePart(part: BasePart): boolean
	for _, tag in DESTRUCTIBLE_TAGS do
		if CollectionService:HasTag(part, tag) then
			return true
		end
	end
	return false
end

-- 予測線が当たるパーツが破壊対象なら、その建物（街の直下の Model）をハイライトする
local function updateTargetHighlight(hitPart: BasePart?)
	local highlight = targetHighlight
	if not highlight then
		return
	end
	local adornee: Instance? = nil
	if hitPart and isDestructiblePart(hitPart) then
		local model = hitPart:FindFirstAncestorOfClass("Model")
		adornee = if model and model.Name ~= "Town" then model else hitPart
	end
	if adornee then
		if highlight.Adornee ~= adornee then
			highlight.Adornee = adornee
		end
		highlight.Enabled = true
	else
		highlight.Enabled = false
		highlight.Adornee = nil
	end
end

local function placeBar(part: Part, from: Vector3, to: Vector3, width: number, thickness: number)
	local length = (to - from).Magnitude
	if length < 1e-3 then
		hidePart(part)
		return
	end
	part.Size = Vector3.new(width, thickness, length)
	part.CFrame = CFrame.lookAt((from + to) / 2, to)
	showPart(part)
end

local function refreshPredictParams()
	-- 自分のアリーナの壁と街だけ（他のプレイヤーのアリーナは対象にしない）
	local list = ArenaClient.walls()
	local town = ArenaClient.town() -- リセットで入れ替わるので毎回取り直す
	if town then
		table.insert(list, town)
	end
	predictParams.FilterDescendantsInstances = list
end

local function drawAim()
	local av = Config.AimVisual
	local o = ArenaClient.origin() -- 自分のアリーナの原点（座標はすべて原点＋ローカル座標）
	local origin = o + Vector3.new(aimX, Config.BulletFlightY, Config.LaunchLineZ)
	local lineY = Config.FloorTopY + av.LineHeight

	-- 予測線（弾の中心の経路を床の少し上に描く）
	refreshPredictParams()
	local path = Reflection.predictPath(origin, aimAngle, predictParams, Config.StagePredictionReflections(Players.LocalPlayer:GetAttribute("StageId")))
	for i, seg in segments do
		local a = path.points[i]
		local b = path.points[i + 1]
		if a and b then
			placeBar(seg, Vector3.new(a.X, lineY, a.Z), Vector3.new(b.X, lineY, b.Z), av.LineWidth, av.LineThickness)
		else
			hidePart(seg)
		end
	end

	-- 到達点マーカー：弾の大きさの光るリング＋脈動する光る球（建物に当たる点、または最大距離の点）
	local em = av.EndMarker
	local last = path.points[#path.points]
	local endCenter = Vector3.new(last.X, lineY + em.RingThickness, last.Z)
	placeRing(endRing, endCenter, Config.BulletRadius, em.RingWidth, em.RingThickness)
	local orb = endOrb
	if orb then
		local pulse = 1 + em.OrbPulse * math.sin(os.clock() * em.PulseSpeed)
		orb.Size = Vector3.one * (em.OrbSize * pulse)
		orb.CFrame = CFrame.new(last.X, lineY + em.OrbSize, last.Z)
	end

	-- 当たる建物のハイライト
	updateTargetHighlight(path.hitPart)

	-- 発射位置のマーカー（弾の大きさの円）
	local m = marker
	if m then
		m.CFrame = CFrame.new(o + Vector3.new(aimX, Config.FloorTopY + av.MarkerThickness / 2, Config.LaunchLineZ)) * CFrame.Angles(0, 0, math.rad(90))
	end

	-- 方向の矢印
	local shaft = arrowShaft
	if shaft then
		local arrowY = lineY + av.ArrowHeightOffset
		local dir = Reflection.directionFromAngle(aimAngle)
		local start = o + Vector3.new(aimX, arrowY, Config.LaunchLineZ)
		local tip = start + dir * av.ArrowLength
		placeBar(shaft, start, tip, av.ArrowWidth, av.LineThickness)
		for i, head in arrowHeads do
			local sign = if i == 1 then 1 else -1
			local back = CFrame.Angles(0, sign * math.rad(av.ArrowHeadAngle), 0):VectorToWorldSpace(-dir)
			placeBar(head, tip + back * av.ArrowHeadLength, tip, av.ArrowWidth, av.LineThickness)
		end
	end
end

-- ============================================================
-- 発射後の弾の表示（演出のみ）
-- サーバーの弾（物理パーツ）は透明。クライアントは発射位置・角度の属性から、予測線と同じ Reflection で
-- 経路を毎フレーム再現して描く。当たり判定・終了判定はサーバーだけが行う。
-- ============================================================

type ShownBullet = {
	source: BasePart, -- サーバーの弾
	ball: Part, -- ローカルの表示用
	pos: Vector3,
	vel: Vector3,
	reflections: number,
	age: number,
	sourceGoneAt: number?, -- サーバーの弾が消えたのを見つけた時点の age
}

local shownBullets: { ShownBullet } = {}
local bulletVisualFolder: Folder? = nil
local wallParams: RaycastParams? = nil
local wallParamsParts: { Instance } = {}

-- 反射壁と奥壁だけを対象にした RaycastParams（Arena はリセットしないので、作ったものを使い回す）。
-- Phase 9：ステージを切り替えるとアリーナ（壁）が作り直されるので、覚えている壁が消えていたら作り直す
local function wallOnlyParams(): RaycastParams
	local existing = wallParams
	if existing then
		local stale = false
		for _, wall in wallParamsParts do
			if not wall:IsDescendantOf(workspace) then
				stale = true
				break
			end
		end
		if not stale then
			return existing
		end
		wallParams = nil
	end
	local list = ArenaClient.walls() -- 自分のアリーナの壁だけ
	local params = RaycastParams.new()
	params.FilterType = Enum.RaycastFilterType.Include
	params.FilterDescendantsInstances = list
	if #list > 0 then
		wallParams = params -- 壁が届く前に作った空のものは保存しない
		wallParamsParts = list
	end
	return params
end

local function onServerBulletAdded(inst: Instance)
	if not inst:IsA("BasePart") then
		return
	end
	local origin = inst:GetAttribute("LaunchOrigin")
	local angle = inst:GetAttribute("LaunchAngle")
	if typeof(origin) ~= "Vector3" or typeof(angle) ~= "number" then
		warn(`[Aim] bullet {inst.Name} has no launch attributes`)
		return
	end
	local folder = bulletVisualFolder
	if not folder then
		return
	end

	local ball = Instance.new("Part")
	ball.Name = "ShownBullet"
	ball.Shape = Enum.PartType.Ball
	ball.Size = Vector3.one * (Config.BulletRadius * 2 * Config.BulletVisualScale)
	ball.Anchored = true
	ball.CanCollide = false
	ball.CanQuery = false
	ball.CanTouch = false
	ball.CastShadow = false
	ball.Material = Config.BulletVisualMaterial
	ball.Color = Config.BulletVisualColor
	ball.CFrame = CFrame.new(origin)
	ball.Parent = folder

	table.insert(shownBullets, {
		source = inst,
		ball = ball,
		pos = origin,
		vel = Reflection.directionFromAngle(angle) * Config.BulletSpeed,
		reflections = 0,
		age = 0,
		sourceGoneAt = nil,
	})
	local shown = onBulletShown
	if shown then
		shown(ball)
	end
end

local function updateShownBullets(dt: number)
	if #shownBullets == 0 then
		return
	end
	-- 壁のみを対象にする：サーバーの弾は建物を壊しながら進み、向きが変わるのは壁反射のときだけなので、
	-- 壁だけで再現した経路がサーバーの弾と一致する（建物で止まった場合は、サーバーの弾が消えた時点で表示も消える）
	local params = wallOnlyParams()
	local stageId = Players.LocalPlayer:GetAttribute("StageId")
	local maxReflections = Config.StageMaxReflections(stageId)
	for i = #shownBullets, 1, -1 do
		local sb = shownBullets[i]
		sb.age += dt
		local finished = false

		local result = Reflection.step(sb.pos, sb.vel, sb.vel.Magnitude * dt, params)
		sb.pos = result.position
		sb.vel = result.velocity
		sb.reflections += result.reflections
		local reflected = onReflect
		local contact = result.contact
		if reflected and result.reflections > 0 and contact and sb.reflections <= maxReflections then
			reflected(contact, sb.reflections)
		end
		if result.endedBy ~= nil or sb.reflections > maxReflections then
			finished = true
		end
		if sb.age > Config.StageBulletMaxLifetime(stageId) then
			finished = true
		end

		-- サーバーの弾が消えたら、複製の遅れぶんだけ待って消す
		if not sb.source:IsDescendantOf(Workspace) then
			local goneAt = sb.sourceGoneAt
			if not goneAt then
				sb.sourceGoneAt = sb.age
			elseif sb.age - goneAt > Config.BulletVisualEndGrace then
				finished = true
			end
		end

		if finished then
			sb.ball:Destroy()
			table.remove(shownBullets, i)
		else
			sb.ball.CFrame = CFrame.new(sb.pos)
		end
	end
end

local function watchServerBullets()
	local folder = Instance.new("Folder")
	folder.Name = "ShownBullets"
	folder.Parent = Workspace.CurrentCamera
	bulletVisualFolder = folder

	local container = ArenaClient.bullets() or (ArenaClient.folder() :: Instance):WaitForChild("Bullets") -- 自分のアリーナの弾だけ
	container.ChildAdded:Connect(onServerBulletAdded)
	for _, child in container:GetChildren() do
		onServerBulletAdded(child)
	end
end

-- ============================================================
-- 入力
-- ============================================================

local function setAimX(x: number)
	aimX = math.clamp(x, -Config.LaunchHalfWidth, Config.LaunchHalfWidth)
end

-- ポインターのレイと床面の交点から角度を求める
local function updateAngleFromRay(ray: Ray)
	local d = ray.Direction
	if d.Y >= -1e-4 then
		return -- 床面に届かない（水平線より上）
	end
	local t = (Config.FloorTopY - ray.Origin.Y) / d.Y
	if t <= 0 then
		return
	end
	local hit = ray.Origin + d * t
	local localHit = ArenaClient.toLocal(hit)
	local dx = localHit.X - aimX
	local dz = localHit.Z - Config.LaunchLineZ
	local angle = math.deg(math.atan2(dx, -dz)) -- 奥（−Z）が 0°、右（+X）が正
	aimAngle = math.clamp(angle, -Config.AimAngleMax, Config.AimAngleMax)
end

-- マウス位置（ビューポート座標）が、表示中の GUI ボタンの上にあるか
local function isPointerOverButton(viewportPos: Vector2): boolean
	local playerGui = Players.LocalPlayer:FindFirstChildOfClass("PlayerGui")
	if not playerGui then
		return false
	end
	local inset = GuiService:GetGuiInset() -- GUI 座標はインセットを除くので差し引く
	for _, obj in playerGui:GetGuiObjectsAtPosition(viewportPos.X - inset.X, viewportPos.Y - inset.Y) do
		if obj:IsA("GuiButton") and obj.Visible then
			return true
		end
	end
	return false
end

local function setTouchAim(position: Vector3)
	-- 指で隠れないよう、タッチ位置より上を狙う
	touchAimScreenPos = Vector2.new(position.X, position.Y - Config.TouchAimOffsetPx)
end

-- 照準のボタン（画面の左下）：押している間、向きを回す（↶ ↷）・位置を動かす（◀ ▶）
local function createAimPad(gui: ScreenGui)
	local spec = Config.UI.AimPad
	local size = spec.ButtonSize
	local frame = Instance.new("Frame")
	frame.Name = "AimPad"
	frame.BackgroundTransparency = 1
	frame.Size = UDim2.fromOffset(size * 2 + spec.CaptionWidth + spec.Gap * 2, size * 2 + spec.Gap)
	frame.Position = spec.Position
	frame.AnchorPoint = spec.AnchorPoint
	frame.Visible = false

	local function newPadButton(name: string, text: string, column: number, row: number, hold: string)
		local button = Instance.new("TextButton")
		button.Name = name
		button.Text = text
		button.TextScaled = true
		button.Font = Enum.Font.GothamBlack
		button.AutoButtonColor = false
		button.Size = UDim2.fromOffset(size, size)
		button.Position = UDim2.fromOffset(column * (size + spec.CaptionWidth + spec.Gap * 2), row * (size + spec.Gap))
		button.BackgroundColor3 = spec.Color
		button.BackgroundTransparency = spec.Transparency
		button.TextColor3 = spec.TextColor
		local corner = Instance.new("UICorner")
		corner.CornerRadius = UDim.new(0.25, 0)
		corner.Parent = button
		button.InputBegan:Connect(function(input: InputObject)
			if input.UserInputType == Enum.UserInputType.Touch or input.UserInputType == Enum.UserInputType.MouseButton1 then
				padHeld[hold] = input
				pointerMode = "Pad" -- ボタンで向きを変えている間は、マウス・指の位置で向きを上書きしない
			end
		end)
		button.Parent = frame
		padButtons[hold] = button
	end
	local function newPadCaption(name: string, key: string, row: number)
		local label = Instance.new("TextLabel")
		label.Name = name
		label.BackgroundTransparency = 1
		label.Size = UDim2.fromOffset(spec.CaptionWidth, size)
		label.Position = UDim2.fromOffset(size + spec.Gap, row * (size + spec.Gap))
		label.Font = Enum.Font.GothamBold
		label.TextScaled = true
		label.TextColor3 = spec.TextColor
		label.TextStrokeTransparency = 0.3
		label.Text = Locale.get(key)
		if UserInputService.KeyboardEnabled then
			-- PC：キーも出す（向き ←→、位置 A D）
			local K = Config.Keys
			local keys = if row == 0 then `{K.TurnLeft.Label}{K.TurnRight.Label}` else `{K.MoveLeft.Label} {K.MoveRight.Label}`
			label.Text = `{label.Text}\n{keys}`
		end
		label.Parent = frame
	end
	newPadButton("TurnLeft", spec.TurnLeftText, 0, 0, "TurnLeft")
	newPadButton("TurnRight", spec.TurnRightText, 1, 0, "TurnRight")
	newPadCaption("TurnCaption", "BtnTurn", 0)
	newPadButton("MoveLeft", spec.MoveLeftText, 0, 1, "MoveLeft")
	newPadButton("MoveRight", spec.MoveRightText, 1, 1, "MoveRight")
	newPadCaption("MoveCaption", "BtnMove", 1)

	-- 指・マウスを離したら止める（ボタンの外で離しても止まる）
	UserInputService.InputEnded:Connect(function(input: InputObject)
		for hold, held in padHeld do
			if input == held or (input.UserInputType == Enum.UserInputType.MouseButton1 and held.UserInputType == Enum.UserInputType.MouseButton1) then
				padHeld[hold] = nil
			end
		end
	end)

	frame.Parent = gui
	padFrame = frame
end

local function releasePad()
	table.clear(padHeld)
end

local function updateAimPad(dt: number)
	local frame = padFrame
	local active = state == "Aiming" and launcherReady
	if frame then
		frame.Visible = active
	end
	if not active then
		releasePad()
	end
	local spec = Config.UI.AimPad
	for hold, button in padButtons do
		button.BackgroundColor3 = if padHeld[hold] then spec.PressedColor else spec.Color
	end
	if not active then
		return
	end
	local turn = (if padHeld.TurnRight then 1 else 0) - (if padHeld.TurnLeft then 1 else 0)
	if turn ~= 0 then
		aimAngle = math.clamp(aimAngle + turn * Config.AimTurnSpeed * dt, -Config.AimAngleMax, Config.AimAngleMax)
	end
	local move = (if padHeld.MoveRight then 1 else 0) - (if padHeld.MoveLeft then 1 else 0)
	if move ~= 0 then
		setAimX(aimX + move * Config.AimSlideSpeed * dt)
	end
end

local function connectInput()
	UserInputService.InputBegan:Connect(function(input: InputObject, processed: boolean)
		if processed then
			return
		end
		-- 衝撃波：飛行中の画面クリック／タップ（UI ボタン上は processed なのでここに来ない）
		if input.UserInputType == Enum.UserInputType.MouseButton1 or input.UserInputType == Enum.UserInputType.Touch then
			if state == "InFlight" then
				AimController.requestShockwave()
			elseif state == "Aiming" and launcherReady and input.UserInputType == Enum.UserInputType.MouseButton1 then
				-- PC：ねらったその場でクリックして発射（右下の🔥までマウスを動かすと、その間に照準がずれるため）
				AimController.requestFire()
			end
			return
		end
		local key = input.KeyCode
		local K = Config.Keys
		if key == K.MoveLeft.Key then
			leftHeld = true
		elseif key == K.MoveRight.Key then
			rightHeld = true
		elseif key == K.TurnLeft.Key then
			turnLeftHeld = true
		elseif key == K.TurnRight.Key then
			turnRightHeld = true
		elseif key == K.Fire.Key or key == Enum.KeyCode.Return or key == Enum.KeyCode.KeypadEnter then
			-- 照準中は発射、飛行中は衝撃波
			if state == "InFlight" then
				AimController.requestShockwave()
			else
				AimController.requestFire()
			end
		end
	end)
	UserInputService.InputEnded:Connect(function(input: InputObject)
		local key = input.KeyCode
		local K = Config.Keys
		if key == K.MoveLeft.Key then
			leftHeld = false
		elseif key == K.MoveRight.Key then
			rightHeld = false
		elseif key == K.TurnLeft.Key then
			turnLeftHeld = false
		elseif key == K.TurnRight.Key then
			turnRightHeld = false
		end
	end)
	UserInputService.InputChanged:Connect(function(input: InputObject)
		-- ボタンを押している間は、マウスの小さな動きで向きを奪わない
		if input.UserInputType == Enum.UserInputType.MouseMovement and next(padHeld) == nil then
			pointerMode = "Mouse"
		end
	end)

	UserInputService.TouchStarted:Connect(function(touch: InputObject, processed: boolean)
		if processed then
			uiTouches[touch] = true
			return
		end
		pointerMode = "Touch"
		setTouchAim(touch.Position)
	end)
	UserInputService.TouchMoved:Connect(function(touch: InputObject, processed: boolean)
		if processed or uiTouches[touch] then
			return
		end
		pointerMode = "Touch"
		setTouchAim(touch.Position)
	end)
	UserInputService.TouchEnded:Connect(function(touch: InputObject)
		uiTouches[touch] = nil
	end)
end

-- 衝撃波の有効範囲ガイド：飛行中で、このショットで未使用で、弾が見えている間だけ、弾の周りの床すれすれに表示する
local function updateShockwaveGuide()
	local sg = Config.AimVisual.ShockwaveGuide
	local sb = shownBullets[#shownBullets]
	local visible = state == "InFlight" and not shockwaveSent and sb ~= nil
	local fill = guideFill
	if not visible or not sb then
		for _, part in guideRing do
			part.Transparency = 1
		end
		if fill then
			fill.Transparency = 1
		end
		return
	end
	local center = Vector3.new(sb.pos.X, Config.FloorTopY + sg.Height, sb.pos.Z)
	placeRing(guideRing, center, GUIDE_RADIUS - sg.RingWidth / 2, sg.RingWidth, sg.RingThickness)
	for _, part in guideRing do
		part.Transparency = sg.RingTransparency
	end
	if fill then
		fill.CFrame = CFrame.new(center) * CFrame.Angles(0, 0, math.rad(90)) -- 軸を縦にして平たい円盤にする
		fill.Transparency = sg.FillTransparency
	end
end

local function onRenderStep(dt: number)
	updateAimPad(dt)
	if state == "Aiming" and launcherReady then
		local slide = (if rightHeld then 1 else 0) - (if leftHeld then 1 else 0)
		if slide ~= 0 then
			setAimX(aimX + slide * Config.AimSlideSpeed * dt)
		end
		-- 向き（←/→）：押している間はキーが優先（マウスの位置で上書きしない。マウスを動かすとマウスに戻る）
		local turn = (if turnRightHeld then 1 else 0) - (if turnLeftHeld then 1 else 0)
		if turn ~= 0 then
			pointerMode = "Pad"
			aimAngle = math.clamp(aimAngle + turn * Config.AimTurnSpeed * dt, -Config.AimAngleMax, Config.AimAngleMax)
		end

		local camera = Workspace.CurrentCamera
		if camera then
			if pointerMode == "Mouse" then
				-- GetMouseLocation はビューポート座標（上部インセット込み）なので ViewportPointToRay を使う
				local m = UserInputService:GetMouseLocation()
				-- 発射ボタンなど UI の上にマウスがあるあいだは角度を変えない（ボタンへ移動する間に照準がずれるのを防ぐ）
				if not isPointerOverButton(m) then
					updateAngleFromRay(camera:ViewportPointToRay(m.X, m.Y))
				end
			elseif pointerMode == "Touch" then
				-- "Pad"（ボタン・キーで向きを変えた後）は何もしない。以前は else で Pad もここへ来て、
				-- 前にタッチした位置へ毎フレーム向きを戻してしまい、タブレットでボタンが効かなかった
				local p = touchAimScreenPos
				if p then
					-- タッチ位置は GUI 座標（インセット除く）なので ScreenPointToRay を使う
					updateAngleFromRay(camera:ScreenPointToRay(p.X, p.Y))
				end
			end
		end

		drawAim()
	end
	updateShownBullets(dt)
	updateShockwaveGuide()
end

-- ============================================================
-- 公開関数
-- ============================================================

function AimController.init(options: Options)
	fireRemote = options.fireRemote
	shockwaveRemote = options.shockwaveRemote
	onShockwaveSent = options.onShockwaveSent
	onBulletShown = options.onBulletShown
	onReflect = options.onReflect
	createVisuals()
	createAimPad(options.gui)
	connectInput()
	watchServerBullets()
	RunService.RenderStepped:Connect(onRenderStep)
	AimController.setState("Idle")
end

function AimController.setState(newState: Types.SessionState)
	print(`[Aim] state: {newState}`)
	-- 新しいプレイ（開始・リトライ）では照準を正面・中央に戻す
	if newState == "Aiming" and (state == "Finished" or state == "Idle") then
		aimX = 0
		aimAngle = 0
	end
	if newState == "InFlight" and state ~= "InFlight" then
		inFlightSince = os.clock()
		shockwaveSent = false
	end
	state = newState
	firePendingUntil = 0
	if newState ~= "Aiming" then
		releasePad()
	end
	setVisualsVisible(newState == "Aiming" and launcherReady)
	if newState ~= "Aiming" then
		updateTargetHighlight(nil)
	end
end

-- 発射台をセットした／解除した（セットしている間だけ照準・予測線・発射ができる）
function AimController.setLauncherReady(ready: boolean)
	launcherReady = ready
	if not ready then
		releasePad()
		leftHeld = false
		rightHeld = false
		turnLeftHeld = false
		turnRightHeld = false
		updateTargetHighlight(nil)
	end
	setVisualsVisible(state == "Aiming" and ready)
end

-- 現在の発射位置 X と角度（度）。発射台の見た目の位置・向きに使う
function AimController.getAim(): (number, number)
	return aimX, aimAngle
end

-- 発射を要求する（最終判定はサーバー）。送るのは入力（x・角度）だけ
function AimController.requestFire()
	if state ~= "Aiming" then
		print(`[Aim] fire ignored: state={state}`)
		return
	end
	if not launcherReady then
		return -- 発射台をセットしていない（UI がセットを案内する）
	end
	local remote = fireRemote
	if not remote then
		warn("[Aim] fire ignored: no remote")
		return
	end
	local now = os.clock()
	if now < firePendingUntil then
		print("[Aim] fire ignored: waiting for server response")
		return
	end
	firePendingUntil = now + Config.FirePendingTimeout
	print(`[Aim] fire sent: x={string.format("%.2f", aimX)} angle={string.format("%.2f", aimAngle)}`)
	-- 確認用：発射時点の予測経路の1回目の反射点（サーバーの reflect #1 と比べる）
	refreshPredictParams()
	local path = Reflection.predictPath(ArenaClient.toWorld(Vector3.new(aimX, Config.BulletFlightY, Config.LaunchLineZ)), aimAngle, predictParams, Config.StagePredictionReflections(Players.LocalPlayer:GetAttribute("StageId")))
	if path.reflections >= 1 then
		local p = path.points[2]
		print(`[Aim] predicted reflect #1 at X={string.format("%.2f", p.X)} Z={string.format("%.2f", p.Z)}`)
	else
		print(`[Aim] predicted path has no reflection (ends at {tostring(path.endKind)})`)
	end
	remote:FireServer(aimX, aimAngle)
end

-- 表示中の弾（最後に出たもの）の位置。カメラの追従に使う。なければ nil
function AimController.getShownBulletPosition(): Vector3?
	local sb = shownBullets[#shownBullets]
	return if sb then sb.pos else nil
end

-- 衝撃波を要求する。送るのは「押した」という通知だけ（位置は送らない）。
-- クライアントでも同じ条件（飛行中・未使用・弾がある・最小待ち時間）で絞るが、最終判定はサーバー
function AimController.requestShockwave()
	if state ~= "InFlight" then
		print(`[Aim] shockwave ignored: state={state}`)
		return
	end
	if shockwaveSent then
		print("[Aim] shockwave ignored: already used in this shot")
		return
	end
	if #shownBullets == 0 then
		print("[Aim] shockwave ignored: no bullet")
		return
	end
	if os.clock() - inFlightSince < Config.ShockwaveMinDelay then
		print("[Aim] shockwave ignored: too early")
		return
	end
	local remote = shockwaveRemote
	if not remote then
		return
	end
	shockwaveSent = true
	print("[Aim] shockwave sent")
	remote:FireServer()
	local callback = onShockwaveSent
	if callback then
		callback()
	end
end

return AimController
