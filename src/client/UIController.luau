--!strict
-- UI（段階5）
-- ・発射ボタン（飛行中は同じボタンが衝撃波ボタンになる）
-- ・残り弾数（最大 MaxShots）
-- ・途中終了ボタン（1発以上撃った後の照準中だけ表示）
-- ・ショットごとの内訳（4種類＋合計＋自己ベストとの差）
-- ・プレイ終了後のベストショット結果と即リトライ
-- ・（ブラッシュアップ v2）衝撃波が使える間のボタンの拡大縮小・明滅、コンボ（🔗 ×1.5）と爆発の点数（💥 +3,000）のポップアップ
-- ・（演出ブラッシュアップ）ショット中の特大リアルタイムスコア（高速カウントアップ・弾む・コンボで色が変わる）
-- 表示する値はサーバーから届いたものだけ（スコアの計算はしない）。ラベル・色・配置は Config.UI に集約

local Debris = game:GetService("Debris")
local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")
local TweenService = game:GetService("TweenService")
local Workspace = game:GetService("Workspace")

local Shared = ReplicatedStorage:WaitForChild("Shared")
local Config = require(Shared:WaitForChild("Config"))
local Types = require(Shared:WaitForChild("Types"))

local SoundController = require(script.Parent.SoundController)

export type Callbacks = {
	onFire: () -> (),
	onShockwave: () -> (),
	onEndPlay: () -> (),
	onRetry: () -> (),
}

local UIController = {}

local UI = Config.UI
local COLORS = UI.Colors
local LABELS = UI.Labels

local mainButton: TextButton? = nil
local endPlayButton: TextButton? = nil
local shotsLabel: TextLabel? = nil
local shotPanel: Frame? = nil
local finalPanel: Frame? = nil

local mainButtonScale: UIScale? = nil
local comboLabel: TextLabel? = nil
local comboScale: UIScale? = nil
local comboShownAt = 0
local comboMultiplier = 1 -- 表示中のコンボ倍率（コンボ表示が消えたら 1）
local popupFolder: Folder? = nil

-- リアルタイムスコア（ショット中だけ）
local liveLabel: TextLabel? = nil
local liveScale: UIScale? = nil
local liveStroke: UIStroke? = nil
local liveTarget = 0 -- サーバーから届いた合計
local liveShown = 0 -- 表示中の値（目標へ高速でカウントアップする）

local currentState: Types.SessionState = "Idle"
local shockwaveUsed = false
local shotsFired = 0
local onRetry: (() -> ())? = nil

-- ============================================================
-- 部品
-- ============================================================

local function newLabel(name: string, text: string, color: Color3, parent: Instance): TextLabel
	local label = Instance.new("TextLabel")
	label.Name = name
	label.BackgroundTransparency = 1
	label.Text = text
	label.TextColor3 = color
	label.TextScaled = true
	label.Font = Enum.Font.GothamBold
	label.Parent = parent
	return label
end

local function addCorner(parent: Instance, radius: UDim)
	local corner = Instance.new("UICorner")
	corner.CornerRadius = radius
	corner.Parent = parent
end

-- 画面中央のパネル。幅は画面の割合＋上限（スマホ縦でもはみ出さない）
local function newPanel(name: string, height: number, parent: Instance): Frame
	local spec = UI.ResultPanel
	local panel = Instance.new("Frame")
	panel.Name = name
	panel.Size = UDim2.new(spec.WidthScale, 0, 0, 0)
	panel.AutomaticSize = Enum.AutomaticSize.Y -- 高さは中身（行数）に合わせる。height は上限
	panel.Position = spec.Position
	panel.AnchorPoint = Vector2.new(0.5, 0.5)
	panel.BackgroundColor3 = COLORS.Panel
	panel.BackgroundTransparency = COLORS.PanelTransparency
	panel.Visible = false
	addCorner(panel, UDim.new(0, 16))
	local constraint = Instance.new("UISizeConstraint")
	constraint.MaxSize = Vector2.new(spec.MaxWidth, height)
	constraint.Parent = panel
	local padding = Instance.new("UIPadding")
	padding.PaddingTop = UDim.new(0, spec.Padding)
	padding.PaddingBottom = UDim.new(0, spec.Padding)
	padding.PaddingLeft = UDim.new(0, spec.Padding)
	padding.PaddingRight = UDim.new(0, spec.Padding)
	padding.Parent = panel
	local layout = Instance.new("UIListLayout")
	layout.SortOrder = Enum.SortOrder.LayoutOrder
	layout.Padding = UDim.new(0, 2)
	layout.Parent = panel
	panel.Parent = parent
	return panel
end

-- パネル内の1行：左にアイコン、右に値
local function newRow(panel: Frame, order: number, icon: string, value: string, valueColor: Color3)
	local row = Instance.new("Frame")
	row.Name = `Row{order}`
	row.LayoutOrder = order
	row.BackgroundTransparency = 1
	row.Size = UDim2.new(1, 0, 0, UI.ResultPanel.RowHeight)
	local iconLabel = newLabel("Icon", icon, COLORS.SubText, row)
	iconLabel.Size = UDim2.new(0.3, 0, 1, 0)
	iconLabel.TextXAlignment = Enum.TextXAlignment.Left
	local valueLabel = newLabel("Value", value, valueColor, row)
	valueLabel.Size = UDim2.new(0.7, 0, 1, 0)
	valueLabel.Position = UDim2.new(0.3, 0, 0, 0)
	valueLabel.TextXAlignment = Enum.TextXAlignment.Right
	-- 数字は等幅フォント・固定サイズ（TextScaled だと行ごとに文字の大きさが変わり、「1」の多い数が小さく見える）
	valueLabel.TextScaled = false
	valueLabel.TextSize = UI.ResultPanel.ValueTextSize
	valueLabel.FontFace = Font.new("rbxasset://fonts/families/RobotoMono.json", Enum.FontWeight.Bold)
	row.Parent = panel
end

local function clearRows(panel: Frame)
	for _, child in panel:GetChildren() do
		if child:IsA("Frame") or child:IsA("TextButton") then
			child:Destroy()
		end
	end
end

-- 3桁ごとにカンマを入れる（例：83027 → 83,027）
local function formatNumber(n: number): string
	local text = tostring(math.abs(math.round(n)))
	local withCommas = text:reverse():gsub("(%d%d%d)", "%1,"):reverse():gsub("^,", "")
	return if n < 0 then `-{withCommas}` else withCommas
end

local function signed(n: number): string
	return if n >= 0 then `+{formatNumber(n)}` else formatNumber(n)
end

-- サーバーから届いた値を数値として読む（想定外の値なら 0）
local function num(v: unknown): number
	return if typeof(v) == "number" then v else 0
end

-- ============================================================
-- 表示の更新
-- ============================================================

local function refresh()
	local isShockwave = currentState == "InFlight" or currentState == "Settling"

	-- 発射／衝撃波ボタン（プレイ終了中は結果パネルのリトライを使うので隠す）
	local button = mainButton
	if button then
		local spec = if isShockwave then UI.ShockwaveButton else UI.FireButton
		local enabled = if isShockwave then currentState == "InFlight" and not shockwaveUsed else currentState == "Aiming"
		button.Visible = currentState ~= "Finished"
		button.Text = spec.Text
		button.BackgroundColor3 = spec.Color
		button.TextColor3 = spec.TextColor
		button.Active = enabled
		button.AutoButtonColor = enabled
		button.BackgroundTransparency = if enabled then 0 else spec.DisabledTransparency
		button.TextTransparency = if enabled then 0 else spec.DisabledTransparency
	end

	-- 途中終了：照準中かつ1発以上撃った後だけ
	local endButton = endPlayButton
	if endButton then
		endButton.Visible = currentState == "Aiming" and shotsFired >= 1 and shotsFired < Config.MaxShots
	end

	-- 残り弾数
	local label = shotsLabel
	if label then
		local left = math.max(0, Config.MaxShots - shotsFired)
		label.Text = string.rep(LABELS.ShotFull, left) .. string.rep(LABELS.ShotEmpty, Config.MaxShots - left)
		label.Visible = currentState ~= "Idle" and currentState ~= "Finished"
	end

	-- パネルは対応する状態のあいだだけ
	local sp = shotPanel
	if sp and currentState ~= "ShotResult" then
		sp.Visible = false
	end
	local fp = finalPanel
	if fp and currentState ~= "Finished" then
		fp.Visible = false
	end
end

-- 毎フレーム：衝撃波が使える間はボタンを拡大縮小・明滅させる。コンボ表示は一定時間更新がなければ消す
local function onRenderStep(dt: number)
	local button = mainButton
	local scale = mainButtonScale
	if button and scale then
		if currentState == "InFlight" and not shockwaveUsed then
			local spec = UI.ShockwaveButton
			local wave = math.sin(os.clock() * spec.PulseSpeed)
			scale.Scale = 1 + spec.PulseScale * wave
			button.BackgroundColor3 = spec.Color:Lerp(spec.PulseColor, (wave + 1) / 2)
		elseif scale.Scale ~= 1 then
			scale.Scale = 1
		end
	end

	local combo = comboLabel
	if combo and combo.Visible and os.clock() - comboShownAt > UI.Popup.ComboHoldTime then
		combo.Visible = false
		comboMultiplier = 1
	end

	-- リアルタイムスコア：表示値を目標へ高速でカウントアップし、コンボ倍率で色を変える
	local live = liveLabel
	local stroke = liveStroke
	if live and stroke then
		live.Visible = currentState == "InFlight" or currentState == "Settling"
		if liveShown < liveTarget then
			local diff = liveTarget - liveShown
			local step = math.max(1, math.ceil(diff * (1 - math.exp(-UI.LiveScore.CountUpRate * dt))))
			liveShown = math.min(liveTarget, liveShown + step)
			SoundController.play("ScoreTick")
		elseif liveShown > liveTarget then
			liveShown = liveTarget
		end
		live.Text = formatNumber(liveShown)
		local tier = UI.LiveScore.Tiers[1]
		for _, t in UI.LiveScore.Tiers do
			if comboMultiplier >= t.MinCombo - 1e-6 then
				tier = t
			end
		end
		live.TextColor3 = tier.Color
		stroke.Thickness = tier.Glow
		stroke.Enabled = tier.Glow > 0
	end
end

-- 弾むアニメーション：大きく出してから元の大きさへ戻す
local function bounce(scale: UIScale)
	local spec = UI.Popup
	scale.Scale = spec.BounceScale
	TweenService:Create(scale, TweenInfo.new(spec.BounceTime, Enum.EasingStyle.Back, Enum.EasingDirection.Out), { Scale = 1 }):Play()
end

-- ============================================================
-- 公開関数
-- ============================================================

-- コンボ表示（画面上部）：🔗 ×1.5。更新のたびに弾む
function UIController.showCombo(multiplier: number)
	local label = comboLabel
	local scale = comboScale
	if not label or not scale then
		return
	end
	label.Text = `{UI.Popup.ComboIcon} ×{string.format("%.1f", multiplier)}`
	label.Visible = true
	comboShownAt = os.clock()
	comboMultiplier = multiplier
	bounce(scale)
end

-- ショット中の合計スコア（サーバーが計算した値）。増えたら「ボンッ」と弾ませ、表示値をカウントアップさせる
function UIController.setLiveTotal(total: number)
	if total > liveTarget then
		local scale = liveScale
		if scale then
			local spec = UI.LiveScore
			scale.Scale = spec.BounceScale
			TweenService:Create(scale, TweenInfo.new(spec.BounceTime, Enum.EasingStyle.Back, Enum.EasingDirection.Out), { Scale = 1 }):Play()
		end
	end
	liveTarget = total
end

-- 爆発の点数ポップアップ（爆発地点）：💥 +3,000。弾んで出て、上へ浮かびながら消える
function UIController.showPointsPopup(position: Vector3, points: number)
	local folder = popupFolder
	if not folder then
		return
	end
	local spec = UI.Popup
	local anchor = Instance.new("Part")
	anchor.Name = "PopupAnchor"
	anchor.Anchored = true
	anchor.CanCollide = false
	anchor.CanQuery = false
	anchor.CanTouch = false
	anchor.Transparency = 1
	anchor.Size = Vector3.one * 0.2
	anchor.CFrame = CFrame.new(position)
	anchor.Parent = folder

	local billboard = Instance.new("BillboardGui")
	billboard.Size = spec.PointsSize
	billboard.AlwaysOnTop = true
	billboard.LightInfluence = 0
	billboard.Adornee = anchor
	billboard.Parent = Players.LocalPlayer:FindFirstChildOfClass("PlayerGui")

	local label = newLabel("Points", `{spec.ExplosionIcon} +{formatNumber(points)}`, spec.PointsColor, billboard)
	label.Size = UDim2.fromScale(1, 1)
	label.TextStrokeTransparency = 0
	local scale = Instance.new("UIScale")
	scale.Parent = label
	bounce(scale)

	local info = TweenInfo.new(spec.PointsTime, Enum.EasingStyle.Quad, Enum.EasingDirection.Out)
	TweenService:Create(billboard, info, { StudsOffset = Vector3.new(0, spec.PointsRise, 0) }):Play()
	TweenService:Create(label, TweenInfo.new(spec.PointsTime, Enum.EasingStyle.Quad, Enum.EasingDirection.In), {
		TextTransparency = 1,
		TextStrokeTransparency = 1,
	}):Play()
	Debris:AddItem(anchor, spec.PointsTime + 0.2)
	Debris:AddItem(billboard, spec.PointsTime + 0.2)
end

-- ScreenGui と UI 部品を生成し、ScreenGui を返す（AimController がスライダーを置くのに使う）
function UIController.init(callbacks: Callbacks): ScreenGui
	local player = Players.LocalPlayer
	local playerGui = player:WaitForChild("PlayerGui")

	local old = playerGui:FindFirstChild(UI.ScreenGuiName)
	if old then
		old:Destroy()
	end

	local gui = Instance.new("ScreenGui")
	gui.Name = UI.ScreenGuiName
	gui.ResetOnSpawn = false
	gui.ZIndexBehavior = Enum.ZIndexBehavior.Sibling

	-- 発射／衝撃波ボタン
	local fireSpec = UI.FireButton
	local button = Instance.new("TextButton")
	button.Name = "MainButton"
	button.TextScaled = true
	button.Size = fireSpec.Size
	button.Position = fireSpec.Position
	button.AnchorPoint = fireSpec.AnchorPoint
	addCorner(button, UDim.new(0.5, 0))
	button.Activated:Connect(function()
		if currentState == "Aiming" then
			callbacks.onFire()
		elseif currentState == "InFlight" then
			callbacks.onShockwave()
		end
	end)
	button.Parent = gui
	mainButton = button
	local buttonScale = Instance.new("UIScale")
	buttonScale.Parent = button
	mainButtonScale = buttonScale

	-- 途中終了ボタン
	local endSpec = UI.EndPlayButton
	local endButton = Instance.new("TextButton")
	endButton.Name = "EndPlayButton"
	endButton.Text = LABELS.EndPlay
	endButton.TextScaled = true
	endButton.Size = endSpec.Size
	endButton.Position = endSpec.Position
	endButton.AnchorPoint = endSpec.AnchorPoint
	endButton.BackgroundColor3 = endSpec.Color
	endButton.TextColor3 = COLORS.Text
	endButton.Visible = false
	addCorner(endButton, UDim.new(0.5, 0))
	endButton.Activated:Connect(function()
		if currentState == "Aiming" then
			callbacks.onEndPlay()
		end
	end)
	endButton.Parent = gui
	endPlayButton = endButton

	-- 残り弾数
	local shotsSpec = UI.ShotsLeft
	local label = newLabel("ShotsLeft", "", COLORS.Text, gui)
	label.Size = shotsSpec.Size
	label.Position = shotsSpec.Position
	label.AnchorPoint = shotsSpec.AnchorPoint
	label.Visible = false
	shotsLabel = label

	-- 特大リアルタイムスコア（ショット中だけ。等幅・3桁区切り）
	local liveSpec = UI.LiveScore
	local live = Instance.new("TextLabel")
	live.Name = "LiveScore"
	live.BackgroundTransparency = 1
	live.Size = liveSpec.Size
	live.Position = liveSpec.Position
	live.AnchorPoint = Vector2.new(0.5, 0)
	live.Text = "0"
	live.TextScaled = false
	live.TextSize = liveSpec.TextSize
	live.FontFace = Font.new("rbxasset://fonts/families/RobotoMono.json", Enum.FontWeight.Bold)
	live.TextColor3 = liveSpec.Tiers[1].Color
	live.TextStrokeTransparency = 0.4
	live.Visible = false
	local ls = Instance.new("UIScale")
	ls.Parent = live
	local stroke = Instance.new("UIStroke")
	stroke.Color = liveSpec.GlowColor
	stroke.ApplyStrokeMode = Enum.ApplyStrokeMode.Contextual
	stroke.Enabled = false
	stroke.Parent = live
	live.Parent = gui
	liveLabel = live
	liveScale = ls
	liveStroke = stroke

	-- コンボ表示（リアルタイムスコアの下。アイコン＋倍率だけ）
	local popupSpec = UI.Popup
	local combo = newLabel("ComboPopup", "", popupSpec.ComboColor, gui)
	combo.Size = popupSpec.ComboSize
	combo.Position = popupSpec.ComboPosition
	combo.AnchorPoint = Vector2.new(0.5, 0)
	combo.TextStrokeTransparency = 0
	combo.Visible = false
	local cs = Instance.new("UIScale")
	cs.Parent = combo
	comboLabel = combo
	comboScale = cs

	-- 爆発地点の点数ポップアップを置く場所（ローカル専用）
	local folder = Instance.new("Folder")
	folder.Name = "ScorePopups"
	folder.Parent = Workspace.CurrentCamera
	popupFolder = folder
	RunService.RenderStepped:Connect(onRenderStep)

	-- 結果パネル
	shotPanel = newPanel("ShotResultPanel", UI.ResultPanel.ShotHeight, gui)
	finalPanel = newPanel("FinalResultPanel", UI.ResultPanel.FinalHeight, gui)
	onRetry = callbacks.onRetry

	gui.Parent = playerGui
	UIController.setState("Idle")
	return gui
end

function UIController.setState(state: Types.SessionState)
	local previous = currentState
	if state == "Aiming" and (previous == "Idle" or previous == "Finished") then
		shotsFired = 0 -- 新しいプレイ
	end
	if state == "InFlight" and previous ~= "InFlight" then
		shotsFired += 1
		shockwaveUsed = false -- 新しいショット
		liveTarget = 0 -- リアルタイムスコアは 0 から
		liveShown = 0
		comboMultiplier = 1
	end
	currentState = state
	refresh()
end

-- 衝撃波を送った（このショットではもう使えない見た目にする）
function UIController.markShockwaveUsed()
	shockwaveUsed = true
	refresh()
end

-- ショット結果：4種類の内訳＋合計＋自己ベストとの差
function UIController.showShotResult(result: Types.ShotResult)
	local panel = shotPanel
	if not panel then
		return
	end
	local b = result.breakdown
	shotsFired = math.max(shotsFired, num(result.shotIndex)) -- サーバーの値に合わせる
	clearRows(panel)

	local total = num(b.total)
	local diff = total - num(result.bestBefore)
	newRow(panel, 1, `#{num(result.shotIndex)}`, if result.isBest then LABELS.NewBest else "", COLORS.Best)
	newRow(panel, 2, LABELS.Destruction, formatNumber(num(b.destruction)), COLORS.Text)
	newRow(panel, 3, LABELS.Chain, formatNumber(num(b.chain)), COLORS.Text)
	newRow(panel, 4, LABELS.Physics, formatNumber(num(b.physics)), COLORS.Text)
	newRow(panel, 5, LABELS.Target, formatNumber(num(b.target)), COLORS.Text)
	newRow(panel, 6, LABELS.Total, formatNumber(total), COLORS.Best)
	-- 自己ベスト（このショットより前のベスト）との差。1発目は比べる相手がないので表示しない
	if num(result.shotIndex) > 1 then
		newRow(panel, 7, LABELS.Best, signed(diff), if diff >= 0 then COLORS.Plus else COLORS.Minus)
	end

	panel.Visible = currentState == "ShotResult"
	refresh()
end

-- 最終結果：ベストショット＋各ショットの合計＋即リトライ
function UIController.showPlayResult(result: Types.PlayResult)
	local panel = finalPanel
	if not panel then
		return
	end
	clearRows(panel)

	local bestIndex = num(result.bestShotIndex)
	newRow(panel, 1, `{LABELS.Best} #{bestIndex}`, formatNumber(num(result.bestTotal)), COLORS.Best)
	if typeof(result.shots) == "table" then
		for i, shot in result.shots do
			local index = num(shot.shotIndex)
			newRow(panel, 1 + i, `#{index}`, formatNumber(num(shot.breakdown.total)), if index == bestIndex then COLORS.Best else COLORS.Text)
		end
	end

	local retry = Instance.new("TextButton")
	retry.Name = "RetryButton"
	retry.LayoutOrder = 100
	retry.Text = LABELS.Retry
	retry.TextScaled = true
	retry.Size = UDim2.new(1, 0, 0, UI.RetryButton.Height)
	retry.BackgroundColor3 = UI.RetryButton.Color
	retry.TextColor3 = COLORS.Text
	addCorner(retry, UDim.new(0, 12))
	retry.Activated:Connect(function()
		UIController.retry()
	end)
	retry.Parent = panel

	panel.Visible = currentState == "Finished"
end

-- 即リトライ（プレイ終了中だけ）
function UIController.retry()
	if currentState ~= "Finished" then
		return
	end
	local callback = onRetry
	if callback then
		callback()
	end
end

return UIController
