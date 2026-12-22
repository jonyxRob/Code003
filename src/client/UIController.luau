--!strict
-- UI（段階5）
-- ・発射ボタン（飛行中は同じボタンが衝撃波ボタンになる）
-- ・残り弾数（最大 MaxShots）
-- ・途中終了ボタン（1発以上撃った後の照準中だけ表示）
-- ・ショットごとの内訳（4種類＋合計＋自己ベストとの差）
-- ・プレイ終了後のベストショット結果と即リトライ
-- ・（ブラッシュアップ v2）衝撃波が使える間のボタンの拡大縮小・明滅、コンボ（🔗 ×1.5）と爆発の点数（💥 +3,000）のポップアップ
-- ・（演出ブラッシュアップ）ショット中の特大リアルタイムスコア（高速カウントアップ・弾む・コンボで色が変わる）
-- ・（キャラクター＋発射台）照準前は同じボタンがセットボタンになる。画面中央上部のコメント（日本語／英語）で、いま何をするかを伝える
-- ・ボタンの下と結果の内訳に、短い説明（日本語／英語）を付ける
-- 表示する値はサーバーから届いたものだけ（スコアの計算はしない）。ラベル・色・配置・文章は Config.UI に集約

local Debris = game:GetService("Debris")
local GuiService = game:GetService("GuiService")
local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")
local TweenService = game:GetService("TweenService")
local UserInputService = game:GetService("UserInputService")
local Workspace = game:GetService("Workspace")

local Shared = ReplicatedStorage:WaitForChild("Shared")
local Config = require(Shared:WaitForChild("Config"))
local Types = require(Shared:WaitForChild("Types"))

local Locale = require(script.Parent.Locale)
local SoundController = require(script.Parent.SoundController)
local StageUI = require(script.Parent.StageUI)
local SoundUI = require(script.Parent.SoundUI)
local ShopUI = require(script.Parent.ShopUI)

export type Callbacks = {
	onSet: () -> (), -- 発射台をセットする
	onFire: () -> (),
	onShockwave: () -> (),
	onCancelSet: () -> (), -- 発射台のセットをやめる（✋）
	onEndPlay: () -> (), -- 途中でプレイを終えて結果を見る（✋のあとの確認で「結果を見る」）
	onRetry: () -> (),
	onSelectStage: (stageId: string) -> (), -- Phase 9：ステージを切り替える
	onSoundChanged: () -> (), -- 音量を変えた（保存のため。値は SoundController から読む）
	onScout: (active: boolean) -> (), -- Phase 9：図鑑の収集物の位置確認カメラ（🎥）を始める／やめる
}

local UIController = {}

local UI = Config.UI
local COLORS = UI.Colors
local WINDOW = UI.Colors.Window -- メニューや窓の背景と、その上の文字色
local LABELS = UI.Labels

local mainButton: TextButton? = nil
local mainCaption: TextLabel? = nil
local mainKeyBadge: TextLabel? = nil -- PC：メインボタンのキー（E／Space／X／R）
local cancelSetButton: TextButton? = nil
local endConfirmFrame: Frame? = nil -- 1発以上撃ったあとに✋を押したときの「ここで終わりますか？」

-- 画面中央上部のコメント
local bannerFrame: Frame? = nil
local bannerLabel: TextLabel? = nil
local bannerSub: TextLabel? = nil
local bannerScale: UIScale? = nil
local bannerKey = ""

-- 発射台（LauncherController から）
local launcherReady = false
local launcherNear = false
local inFlightSince = 0
local lastShotBest = false -- 直前のショットが自己ベスト更新（2発目以降）か
local shotsLabel: TextLabel? = nil
local shotPanel: Frame? = nil
local finalPanel: Frame? = nil
local finalClosed = false -- 最終結果パネルを閉じた（右下の 🔁 で次のプレイを始めるまで）
local finalRankLabel: TextLabel? = nil -- Phase 9：最終結果の順位の値（プロフィールが届いたら書き換える）
local finalRankStage = ""

local mainButtonScale: UIScale? = nil
local comboLabel: TextLabel? = nil

-- スコアの上げ方パネル
local guidePanel: Frame? = nil
local guideBody: Frame? = nil
local guideTitle: TextButton? = nil
local guideOpen: boolean? = nil -- nil：自動（1発目の前だけ開く）。見出しを押すと開閉を固定する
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

-- Phase 7：画面サイズへの対応（applyLayout が画面の大きさ・向きから決める）
local scoreZone: Frame? = nil
local muteButtonRef: TextButton? = nil
local coinLabel: TextLabel? = nil -- 左上の 💰 持っているコイン
local updateSoundButton: () -> () = function() end -- 🔊/🔇 の表示を今の音量に合わせる
local soundApplied = false -- 保存してあった音量をプロフィールから反映したか（最初の1回だけ）
local screenGui: ScreenGui? = nil
local layoutScales: { [string]: UIScale } = {} -- 部品名 → 配置用の UIScale（弾む演出の UIScale とは別）
local panelScale = 1 -- スコア枠・スコアの上げ方・結果パネルなどの倍率
local buttonScale = 1 -- 右下のボタン・照準のボタンの倍率
local compactScreen = false -- スマホ横（低い画面）か縦向き：スコアの上げ方は閉じた状態から
local bannerFit = 1 -- 上部のコメントの大きさの倍率（スマホ横は小さくして、結果パネルを上から広く使う）
local topInset = 0 -- 上部のコメント・スコア枠・何回目を下へずらす量（縦向き、スマホ横は左上のボタンの列の下へ）
local applyLayout: () -> () -- 下で定義する
local placeShotsLabel: () -> () -- 下で定義する（何回目の位置）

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
	panel.BackgroundColor3 = WINDOW.Back
	panel.BackgroundTransparency = COLORS.PanelTransparency
	panel.Visible = false
	addCorner(panel, UDim.new(0, 16))
	StageUI.border(panel)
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
local function newRow(panel: Frame, order: number, icon: string, value: string, valueColor: Color3): TextLabel
	-- icon は「アイコン＋短い説明」（例：💥 破壊）
	local row = Instance.new("Frame")
	row.Name = `Row{order}`
	row.LayoutOrder = order
	row.BackgroundTransparency = 1
	row.Size = UDim2.new(1, 0, 0, UI.ResultPanel.RowHeight)
	local iconLabel = newLabel("Icon", icon, WINDOW.SubText, row)
	iconLabel.Size = UDim2.new(0.5, 0, 1, 0)
	iconLabel.TextXAlignment = Enum.TextXAlignment.Left
	local valueLabel = newLabel("Value", value, valueColor, row)
	valueLabel.Size = UDim2.new(0.5, 0, 1, 0)
	valueLabel.Position = UDim2.new(0.5, 0, 0, 0)
	valueLabel.TextXAlignment = Enum.TextXAlignment.Right
	-- 数字は等幅フォント・固定サイズ（TextScaled だと行ごとに文字の大きさが変わり、「1」の多い数が小さく見える）
	valueLabel.TextScaled = false
	valueLabel.TextSize = UI.ResultPanel.ValueTextSize
	valueLabel.FontFace = Font.new("rbxasset://fonts/families/RobotoMono.json", Enum.FontWeight.Bold)
	row.Parent = panel
	return valueLabel
end

local function clearRows(panel: Frame)
	for _, child in panel:GetChildren() do
		if child:IsA("Frame") or child:IsA("TextButton") then
			child:Destroy()
		end
	end
end

-- 「1発目」／「Shot 1」
local function shotLabel(index: number): string
	return if Locale.language() == "ja" then `{index}{Locale.get("RowShot")}` else `{Locale.get("RowShot")} {index}`
end

-- ボタンの下の短い説明
local keyBadge = StageUI.keyBadge -- PC だけ、ボタンの右上の角にキーを出す

local function newCaption(button: GuiObject): TextLabel
	local spec = UI.ButtonCaption
	local caption = newLabel("Caption", "", spec.Color, button)
	caption.TextScaled = false
	caption.TextSize = spec.TextSize
	caption.Font = Enum.Font.GothamBlack
	caption.TextStrokeTransparency = 0.2
	caption.AnchorPoint = Vector2.new(0.5, 0)
	caption.Position = UDim2.new(0.5, 0, 1, 2)
	caption.Size = UDim2.new(1.6, 0, 0, spec.Height)
	return caption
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

-- 音のボタン：左上の列で見えているボタン（🏛 📖 🎥）のすぐ右。プレイ中にそれらが隠れたら左へ詰める
local function placeMuteButton()
	local mute = muteButtonRef
	if not mute then
		return
	end
	local S = UI.StageSelect
	local step = S.CatalogPosition.X.Offset - S.StagePosition.X.Offset
	local x = S.StagePosition.X.Offset + step * StageUI.visibleButtonCount()
	local y = UI.MuteButton.Position.Y.Offset
	mute.Size = UDim2.fromOffset(UI.MuteButton.Size.X.Offset * buttonScale, UI.MuteButton.Size.Y.Offset * buttonScale)
	mute.Position = UDim2.fromOffset(x * buttonScale, y * buttonScale)
	-- 持っているコイン：🔊 の右。ボタンと縦の中心をそろえる
	local coin = coinLabel
	if coin then
		local cs = UI.CoinDisplay
		local size = UI.MuteButton.Size
		coin.Position = UDim2.fromOffset((x + size.X.Offset + cs.Gap) * buttonScale, (y + size.Y.Offset / 2) * buttonScale)
		coin.Size = UDim2.fromOffset(0, cs.Height * buttonScale)
		coin.TextSize = cs.TextSize * buttonScale
	end
end

local function refresh()
	local isShockwave = currentState == "InFlight" or currentState == "Settling"
	placeMuteButton()

	-- 右下のメインボタン：発射台へ（自動で歩く）／セット／発射／衝撃波／もう一度（プレイ終了中）
	local button = mainButton
	if button then
		local isFinished = currentState == "Finished"
		local isSet = not isFinished and not isShockwave and not launcherReady
		local spec = if isFinished then (if finalClosed then UI.RetryMainButton else UI.FinishMainButton)
			elseif isShockwave then UI.ShockwaveButton
			elseif isSet then UI.SetButton
			else UI.FireButton
		local enabled = if isFinished then true
			elseif isShockwave then currentState == "InFlight" and not shockwaveUsed
			else currentState == "Aiming"
		button.Visible = true
		local captionKey = if isFinished then (if finalClosed then "BtnRetry" else "BtnClose")
			elseif isShockwave then "BtnShockwave"
			elseif isSet then (if launcherNear then "BtnSet" else "BtnGo")
			else "BtnFire"
		local caption = mainCaption
		if caption then
			caption.Text = Locale.get(captionKey)
			caption.TextTransparency = if enabled then 0 else 0.4
		end
		local badge = mainKeyBadge
		if badge then
			local K = Config.Keys
			badge.Text = if isFinished then (if finalClosed then K.Retry.Label else K.Cancel.Label)
				elseif isSet then K.Set.Label
				else K.Fire.Label
			badge.Visible = enabled
		end
		button.Text = if isSet and not launcherNear then UI.SetButton.WalkText else spec.Text
		button.BackgroundColor3 = spec.Color
		button.TextColor3 = spec.TextColor
		button.Active = enabled
		button.AutoButtonColor = enabled
		button.BackgroundTransparency = if enabled then 0 else spec.DisabledTransparency
		button.TextTransparency = if enabled then 0 else spec.DisabledTransparency
	end

	-- 途中終了：照準中かつ1発以上撃った後だけ

	-- セットをやめる（✋）：セットしている照準中だけ
	local cancelButton = cancelSetButton
	if cancelButton then
		cancelButton.Visible = currentState == "Aiming" and launcherReady
	end

	-- 何回目のショットか（照準中は次に撃つ回、発射後〜結果は撃った回）
	local label = shotsLabel
	if label then
		local inShot = currentState == "InFlight" or currentState == "Settling" or currentState == "ShotResult"
		local n = if inShot then math.max(1, shotsFired) else math.min(shotsFired + 1, Config.MaxShots)
		label.Text = (Locale.get("ShotCount"):gsub("{n}", tostring(n)))
		label.Visible = currentState ~= "Idle" and currentState ~= "Finished"
	end
	placeShotsLabel()

	-- スコアの上げ方：照準前・照準中だけ。1発目の前は開き、その後は見出しだけ（押すと開く）
	local gp = guidePanel
	local body = guideBody
	local title = guideTitle
	if gp and body and title then
		-- 3回撃って結果を閉じた後（Finished）も、フィールドにいる間は出しておく
		gp.Visible = currentState == "Aiming" or currentState == "Idle" or (currentState == "Finished" and finalClosed)
		-- 自動では1発目の前、セットするまで開く（セット後は左下の照準ボタンと重なるので閉じる）
		-- スマホ横・縦（compactScreen）では閉じた状態から（見出しを押すと開く）
		local open = if guideOpen ~= nil then guideOpen else (shotsFired == 0 and not launcherReady and not compactScreen)
		body.Visible = open
		local keyHint = if UserInputService.KeyboardEnabled then ` [{Config.Keys.Guide.Label}]` else ""
		title.Text = `❓ {Locale.get("GuideTitle")} {if open then "▲" else "▼"}{keyHint}`
	end

	-- パネルは対応する状態のあいだだけ
	local sp = shotPanel
	if sp and currentState ~= "ShotResult" then
		sp.Visible = false
	end
	-- 最終結果：結果（PlayResult）と状態（Finished）のどちらが先に届いても表示する
	local fp = finalPanel
	if fp then
		fp.Visible = currentState == "Finished" and not finalClosed and fp:FindFirstChild("RetryButton") ~= nil
	end
end

-- 画面中央上部のコメント：いまの状態から、出す文章（キー）・色・ヒントを決める
local function bannerFor(): (string?, Color3, string?)
	local colors = UI.Banner.Colors
	local touch = UserInputService.TouchEnabled
	if currentState == "Aiming" or currentState == "Idle" then
		if not launcherReady then
			if launcherNear then
				return "SetLauncher", colors.Action, if touch then "HintSetTouch" else "HintSetPC"
			end
			return "GoToLauncher", colors.Action, if touch then "HintMoveTouch" else "HintMovePC"
		end
		return "AimFire", colors.Action, if touch then "HintAimTouch" else "HintAimPC"
	elseif currentState == "InFlight" then
		if os.clock() - inFlightSince < UI.Banner.DestroyTime then
			return "Destroy", colors.Destroy, nil
		elseif not shockwaveUsed then
			return if touch then "ShockwaveTap" else "ShockwaveClick", colors.Shockwave, nil
		end
		return nil, colors.Info, nil -- 衝撃波を使った後は、上部のスコア枠と3Dの加点ポップアップだけを見せる
	elseif currentState == "Settling" then
		return nil, colors.Info, nil
	elseif currentState == "ShotResult" then
		return if lastShotBest then "NewBest" else "NiceShot", if lastShotBest then colors.Best else colors.Info, nil
	elseif currentState == "Finished" then
		if finalClosed then
			return nil, colors.Info, nil -- 結果を閉じた後は、右下の 🔁 とその説明だけ
		end
		return "FinalResult", colors.Best, if UserInputService.TouchEnabled then "HintRetry" else "HintRetryPC"
	end
	return nil, colors.Info, nil
end

local function updateBanner()
	local frame = bannerFrame
	local label = bannerLabel
	local sub = bannerSub
	local scale = bannerScale
	if not frame or not label or not sub or not scale then
		return
	end
	local key, color, hint = bannerFor()
	if not key then
		frame.Visible = false
		bannerKey = ""
		return
	end
	frame.Visible = true
	-- 飛行中はスコア枠の下へ（スコア枠の縮み具合に合わせて、上からの距離も縮める）
	local fp = if currentState == "InFlight" or currentState == "Settling" then UI.Banner.FlightPosition else UI.Banner.Position
	local yOffset = if currentState == "InFlight" or currentState == "Settling" then fp.Y.Offset * panelScale else fp.Y.Offset
	frame.Position = UDim2.new(fp.X.Scale, fp.X.Offset, fp.Y.Scale, yOffset + topInset)
	if key ~= bannerKey then
		bannerKey = key
		label.Text = Locale.get(key)
		-- 変わったときに弾ませる
		scale.Scale = UI.Banner.BounceScale
		TweenService:Create(scale, TweenInfo.new(UI.Banner.BounceTime, Enum.EasingStyle.Back, Enum.EasingDirection.Out), { Scale = 1 }):Play()
	end
	label.TextColor3 = color
	sub.Text = if hint then Locale.get(hint) else ""
	sub.Visible = hint ~= nil
end

-- 毎フレーム：衝撃波が使える間はボタンを拡大縮小・明滅させる。コンボ表示は一定時間更新がなければ消す
local function onRenderStep(dt: number)
	updateBanner()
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
		-- 背景のパネルは、スコアかコンボを出している間だけ
		local zone = scoreZone
		if zone then
			zone.Visible = live.Visible or (combo ~= nil and combo.Visible)
		end
		if liveShown < liveTarget then
			local diff = liveTarget - liveShown
			local step = math.max(1, math.ceil(diff * (1 - math.exp(-UI.LiveScore.CountUpRate * dt))))
			liveShown = math.min(liveTarget, liveShown + step)
			SoundController.play("ScoreTick")
		elseif liveShown > liveTarget then
			liveShown = liveTarget
		end
		live.Text = `<font size="{UI.LiveScore.CaptionTextSize}">{Locale.get("LiveScoreCaption")} </font>{formatNumber(liveShown)}`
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

-- スコアの上げ方パネル：見出し（押すと開閉）＋アイコンと短い説明の行
local function createScoreGuide(gui: ScreenGui)
	local spec = UI.ScoreGuide
	local panel = Instance.new("Frame")
	panel.Name = "ScoreGuide"
	panel.Position = spec.Position
	panel.Size = UDim2.new(0, spec.Width, 0, 0)
	panel.AutomaticSize = Enum.AutomaticSize.Y
	panel.BackgroundColor3 = WINDOW.Back
	panel.BackgroundTransparency = 0.1
	panel.Visible = false
	addCorner(panel, UDim.new(0, 12))
	StageUI.border(panel)
	local padding = Instance.new("UIPadding")
	padding.PaddingTop = UDim.new(0, 6)
	padding.PaddingBottom = UDim.new(0, 6)
	padding.PaddingLeft = UDim.new(0, 8)
	padding.PaddingRight = UDim.new(0, 8)
	padding.Parent = panel
	local layout = Instance.new("UIListLayout")
	layout.SortOrder = Enum.SortOrder.LayoutOrder
	layout.Parent = panel

	local title = Instance.new("TextButton")
	title.Name = "Title"
	title.LayoutOrder = 0
	title.BackgroundTransparency = 1
	title.Size = UDim2.new(1, 0, 0, spec.TitleHeight)
	title.Font = Enum.Font.GothamBlack
	title.TextSize = spec.TitleTextSize
	title.TextColor3 = WINDOW.Best
	title.TextXAlignment = Enum.TextXAlignment.Left
	title.Activated:Connect(function()
		local body = guideBody
		guideOpen = not (body and body.Visible)
		refresh()
	end)
	title.Parent = panel

	local body = Instance.new("Frame")
	body.Name = "Body"
	body.LayoutOrder = 1
	body.BackgroundTransparency = 1
	body.Size = UDim2.new(1, 0, 0, 0)
	body.AutomaticSize = Enum.AutomaticSize.Y
	local bodyLayout = Instance.new("UIListLayout")
	bodyLayout.SortOrder = Enum.SortOrder.LayoutOrder
	bodyLayout.Parent = body
	for i, row in spec.Rows do
		local text = Locale.get(row.Key)
		text = text:gsub("{golden}", formatNumber(Config.GoldenBonus))
		text = text:gsub("{comboMax}", string.format("%.1f", Config.ComboMax))
		local label = newLabel(`Row{i}`, `{row.Icon} {text}`, WINDOW.Text, body)
		label.LayoutOrder = i
		label.TextScaled = false
		label.TextSize = spec.TextSize
		label.Font = Enum.Font.GothamBold
		label.TextXAlignment = Enum.TextXAlignment.Left
		label.TextWrapped = true
		label.Size = UDim2.new(1, 0, 0, spec.RowHeight)
		label.AutomaticSize = Enum.AutomaticSize.Y
	end
	body.Parent = panel
	panel.Parent = gui

	-- 幅・位置・倍率は applyLayout（画面の大きさ・向き）で決める
	guidePanel = panel
	guideBody = body
	guideTitle = title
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
	label.Text = `{UI.Popup.ComboIcon} {Locale.get("ComboWord")} ×{string.format("%.1f", multiplier)}`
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

-- 加点ポップアップ（3D空間。壊した・爆発した場所の真上）：💥 爆発 +3,000 ／ 🔨 破壊 +500 ／ ⭐ ターゲット +20,000。
-- 画面上部のスコア枠とは重ならない。弾んで出て、上へ浮かびながら消える
export type PopupKind = "Explosion" | "Destroy" | "Target"
function UIController.showPointsPopup(position: Vector3, points: number, kind: PopupKind)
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
	billboard.Size = if kind == "Target" then spec.TargetSize elseif kind == "Destroy" then spec.DestroySize else spec.PointsSize
	billboard.AlwaysOnTop = true
	billboard.LightInfluence = 0
	billboard.MaxDistance = spec.MaxDistance
	billboard.StudsOffset = spec.StartOffset
	billboard.Adornee = anchor
	billboard.Parent = Players.LocalPlayer:FindFirstChildOfClass("PlayerGui")

	local icon, word, color = spec.ExplosionIcon, Locale.get("ExplosionWord"), spec.PointsColor
	if kind == "Destroy" then
		icon, word, color = spec.DestroyIcon, Locale.get("RowDestruction"), spec.DestroyColor
	elseif kind == "Target" then
		icon, word, color = spec.TargetIcon, Locale.get("RowTarget"), spec.TargetColor
	end
	local label = newLabel("Points", `{icon} {word} +{formatNumber(points)}`, color, billboard)
	label.Size = UDim2.fromScale(1, 1)
	label.TextStrokeTransparency = 0
	local scale = Instance.new("UIScale")
	scale.Parent = label
	bounce(scale)

	local info = TweenInfo.new(spec.PointsTime, Enum.EasingStyle.Quad, Enum.EasingDirection.Out)
	TweenService:Create(billboard, info, { StudsOffset = spec.StartOffset + Vector3.new(0, spec.PointsRise, 0) }):Play()
	TweenService:Create(label, TweenInfo.new(spec.PointsTime, Enum.EasingStyle.Quad, Enum.EasingDirection.In), {
		TextTransparency = 1,
		TextStrokeTransparency = 1,
	}):Play()
	Debris:AddItem(anchor, spec.PointsTime + 0.2)
	Debris:AddItem(billboard, spec.PointsTime + 0.2)
end

-- ============================================================
-- Phase 7：画面サイズへの対応（スマホ横・スマホ縦・タブレット・PC）
-- 基準（Responsive.ReferenceSize）より小さい画面だけ縮める。ボタンは指で押せる大きさ以上に保つ。
-- 縦向きでは右下のボタンを縦に積み、左下の照準のボタンと重ならないようにする
-- ============================================================

-- 部品に配置用の UIScale を付ける（なければ作る）
local function setLayoutScale(key: string, target: GuiObject?, value: number)
	if not target then
		return
	end
	local scale = layoutScales[key]
	if not scale or scale.Parent ~= target then
		scale = Instance.new("UIScale")
		scale.Name = "LayoutScale"
		scale.Parent = target
		layoutScales[key] = scale
	end
	scale.Scale = value
end

local function scaledOffset(u: UDim2, s: number): UDim2
	return UDim2.new(u.X.Scale, u.X.Offset * s, u.Y.Scale, u.Y.Offset * s)
end

-- 途中終了の確認を閉じる（「続ける」・X キー・状態が変わったとき）。閉じたら true
local function hideEndConfirm(): boolean
	local frame = endConfirmFrame
	if frame and frame.Visible then
		frame.Visible = false
		return true
	end
	return false
end

-- 何回目：上部のコメントの下（飛行中〜結果は、スコア枠の下へ下がったコメントの下）
function placeShotsLabel()
	local label = shotsLabel
	if not label then
		return
	end
	local spec = UI.ShotsLeft
	local low = currentState == "InFlight" or currentState == "Settling" or currentState == "ShotResult"
	local bannerY = if low then UI.Banner.FlightPosition.Y.Offset * panelScale else UI.Banner.Position.Y.Offset
	label.Position = UDim2.new(spec.Position.X.Scale, spec.Position.X.Offset, 0, bannerY + spec.BelowBanner * bannerFit + topInset)
end

function applyLayout()
	local camera = Workspace.CurrentCamera
	if not camera then
		return
	end
	local R = UI.Responsive
	local view = camera.ViewportSize
	if view.X < 1 or view.Y < 1 then
		return
	end
	local portrait = view.Y > view.X
	local fit = math.min(view.X / R.ReferenceSize.X, view.Y / R.ReferenceSize.Y)
	panelScale = math.clamp(fit, R.MinPanelScale, 1)
	buttonScale = math.clamp(fit, R.MinButtonScale, 1)
	compactScreen = portrait or view.Y < R.CompactHeight
	local bs = buttonScale
	if portrait then
		topInset = R.PortraitTopInset
	elseif view.Y < R.CompactHeight then
		-- スマホ横：画面の幅が狭く、上部のコメントが左上のボタンの列（とコイン）に重なるので、列の下から並べる
		local rowBottom = (UI.MuteButton.Position.Y.Offset + UI.MuteButton.Size.Y.Offset + R.CompactRowGap) * bs
		topInset = math.max(0, rowBottom - UI.Banner.Position.Y.Offset)
	else
		topInset = 0
	end
	-- 上部のコメント：スマホ横は画面の高さに合わせて小さく（結果パネルを上から広く使えるように）
	bannerFit = if not portrait and view.Y < R.CompactHeight then panelScale else 1
	if bannerFrame then
		bannerFrame.Size = UDim2.new(UI.Banner.Size.X.Scale, 0, 0, UI.Banner.Size.Y.Offset * bannerFit)
	end
	if bannerSub then
		bannerSub.Size = UDim2.new(UI.Banner.SubSize.X.Scale, 0, 0, UI.Banner.SubSize.Y.Offset * bannerFit)
	end

	-- 右下：メインボタン（発射・衝撃波・セット）は大きさと位置を直接、他のボタンは位置と大きさを倍率で
	local fire = UI.FireButton
	local mainSize = fire.Size.X.Offset
	local button = mainButton
	if button then
		button.Size = UDim2.fromOffset(mainSize * bs, mainSize * bs)
		button.Position = scaledOffset(fire.Position, bs)
	end
	local cancelSpec = UI.CancelSetButton
	local cancel = cancelSetButton
	local cancelPos = cancelSpec.Position
	if portrait then
		-- 縦向き：メインボタンの上に「やめる」（横に並べると左下の照準のボタンに重なる）
		local gap = R.PortraitStackGap
		local centerFromRight = -fire.Position.X.Offset + mainSize / 2
		local cw = cancelSpec.Size.X.Offset
		local mainTop = -fire.Position.Y.Offset + mainSize
		local cancelBottom = mainTop + gap
		cancelPos = UDim2.new(1, -(centerFromRight - cw / 2), 1, -cancelBottom)
	end
	if cancel then
		cancel.Size = scaledOffset(cancelSpec.Size, bs)
		cancel.Position = scaledOffset(cancelPos, bs)
	end

	-- 上の中央：何回目／左上の列：音
	local shots = shotsLabel
	if shots then
		shots.Size = scaledOffset(UI.ShotsLeft.Size, bs)
	end
	placeShotsLabel()
	placeMuteButton()
	SoundUI.setScale(bs)
	ShopUI.setScale(panelScale)

	-- 左下：照準のボタン（AimController が作る）
	local gui = screenGui
	local pad = if gui then gui:FindFirstChild("AimPad") else nil
	if pad and pad:IsA("GuiObject") then
		pad.Position = scaledOffset(UI.AimPad.Position, bs)
		setLayoutScale("AimPad", pad, bs)
	end

	-- 上部中央：スコア枠（スコアの数字が画面幅に収まるように）
	local zone = scoreZone
	if zone then
		local zoneFit = math.min(panelScale, view.X * 0.96 / UI.LiveScore.Size.X.Offset)
		setLayoutScale("ScoreZone", zone, math.max(zoneFit, 0.4))
		zone.Position = scaledOffset(UI.ScoreZone.Position, panelScale) + UDim2.fromOffset(0, topInset)
	end

	-- 左：スコアの上げ方。縦向きは上部のコメントの下に、画面幅に近い幅で
	local guide = guidePanel
	if guide then
		local spec = UI.ScoreGuide
		setLayoutScale("ScoreGuide", guide, panelScale)
		if portrait then
			guide.Position = UDim2.new(0, spec.Position.X.Offset, 0, topInset + R.PortraitGuideY)
			guide.Size = UDim2.fromOffset(view.X * R.PortraitGuideWidthScale / panelScale, 0)
		else
			guide.Position = scaledOffset(spec.Position, panelScale)
			guide.Size = UDim2.fromOffset(math.min(spec.Width, view.X * spec.MaxWidthScale / panelScale), 0)
		end
	end

	-- 中央：結果パネル（画面の幅・高さに収める）
	local rp = UI.ResultPanel
	for key, panel in { ShotResultPanel = shotPanel, FinalResultPanel = finalPanel } do
		if panel then
			local height = if key == "ShotResultPanel" then rp.ShotHeight else rp.FinalHeight
			local s = math.min(1, view.X * rp.WidthScale / rp.MaxWidth, view.Y * R.ResultMaxHeightScale / height)
			-- 低い画面（スマホ横）では中央に置くと上部のコメントのヒントに重なるので、その下から並べる。
			-- 下にはみ出さないよう、残りの高さに収まるまで縮める（パネルの最小倍率より小さくてもよい）
			if not portrait and view.Y < R.CompactHeight then
				local b = UI.Banner
				local bannerBottom = b.Position.Y.Offset + (b.Size.Y.Offset + 2 + b.SubSize.Y.Offset) * bannerFit
				local top = topInset + bannerBottom + R.CompactResultGap
				local guiHeight = view.Y - GuiService:GetGuiInset().Y
				local room = guiHeight - top - R.CompactResultBottomMargin
				local fitRoom = math.max(room / height, R.CompactResultMinScale)
				setLayoutScale(key, panel, math.min(math.max(s, R.MinPanelScale), fitRoom))
				panel.AnchorPoint = Vector2.new(0.5, 0)
				panel.Position = UDim2.new(0.5, 0, 0, top)
			else
				setLayoutScale(key, panel, math.max(s, R.MinPanelScale))
				panel.AnchorPoint = Vector2.new(0.5, 0.5)
				panel.Position = rp.Position
			end
		end
	end
	-- Phase 9：左上のステージ・図鑑のボタンと、そのパネル
	StageUI.applyLayout(view, panelScale, buttonScale)
	refresh()
end

-- ScreenGui と UI 部品を生成し、ScreenGui を返す（AimController が照準のボタンを置くのに使う）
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
		if currentState == "Finished" then
			if finalClosed then
				UIController.retry() -- 結果を閉じた後は「もう一度」
			else
				finalClosed = true -- 「終了」：結果を閉じてフィールドへ
				refresh()
			end
		elseif currentState == "Aiming" and not launcherReady then
			callbacks.onSet()
		elseif currentState == "Aiming" then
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
	mainCaption = newCaption(button)
	mainKeyBadge = keyBadge(button, Config.Keys.Set.Label) -- 文字は refresh で場面に合わせる

	-- 途中終了の確認（1発以上撃ったあとに✋を押したとき）。「結果を見る」でプレイを終え、「続ける」で閉じる
	do
		local spec = UI.EndConfirm
		local frame = Instance.new("Frame")
		frame.Name = "EndConfirm"
		frame.Size = spec.Size
		frame.Position = spec.Position
		frame.AnchorPoint = Vector2.new(0.5, 0.5)
		frame.BackgroundColor3 = spec.BackColor
		frame.BackgroundTransparency = spec.BackTransparency
		frame.Visible = false
		frame.ZIndex = 20
		addCorner(frame, UDim.new(0, 14))
		StageUI.border(frame)
		local title = newLabel("Title", Locale.get("EndConfirmTitle"), WINDOW.Text, frame)
		title.Size = UDim2.new(1, -20, 0, spec.TitleHeight)
		title.Position = UDim2.fromOffset(10, 8)
		title.ZIndex = 21
		local function makeButton(name: string, text: string, color: Color3, x: number, onClick: () -> ())
			local b = Instance.new("TextButton")
			b.Name = name
			b.Text = text
			b.TextScaled = true
			b.Size = UDim2.new(0.5, -15, 0, spec.ButtonHeight)
			b.AnchorPoint = Vector2.new(x, 1)
			b.Position = UDim2.new(x, if x == 0 then 10 else -10, 1, -10)
			b.BackgroundColor3 = color
			b.TextColor3 = COLORS.Text
			b.ZIndex = 21
			addCorner(b, UDim.new(0, 10))
			b.Activated:Connect(onClick)
			b.Parent = frame
		end
		makeButton("Continue", Locale.get("BtnContinue"), spec.ContinueColor, 0, function()
			hideEndConfirm()
		end)
		makeButton("End", Locale.get("BtnEndPlay"), spec.EndColor, 1, function()
			hideEndConfirm()
			if currentState == "Aiming" then
				callbacks.onEndPlay()
			end
		end)
		frame.Parent = gui
		endConfirmFrame = frame
	end
	-- ✋：セットをやめる。1発以上撃っていれば、続けて「ここで終わりますか？」を出す
	local function cancelSet()
		callbacks.onCancelSet()
		local frame = endConfirmFrame
		if frame and shotsFired >= 1 then
			frame.Visible = true
		end
	end

	-- セットをやめるボタン（発射ボタンの左）
	local cancelSpec = UI.CancelSetButton
	local cancelButton = Instance.new("TextButton")
	cancelButton.Name = "CancelSetButton"
	cancelButton.Text = cancelSpec.Text
	cancelButton.TextScaled = true
	cancelButton.Size = cancelSpec.Size
	cancelButton.Position = cancelSpec.Position
	cancelButton.AnchorPoint = cancelSpec.AnchorPoint
	cancelButton.BackgroundColor3 = cancelSpec.Color
	cancelButton.TextColor3 = COLORS.Text
	cancelButton.Visible = false
	addCorner(cancelButton, UDim.new(0.5, 0))
	cancelButton.Activated:Connect(function()
		if currentState == "Aiming" and launcherReady then
			cancelSet()
		end
	end)
	cancelButton.Parent = gui
	cancelSetButton = cancelButton
	newCaption(cancelButton).Text = Locale.get("BtnCancel")
	keyBadge(cancelButton, Config.Keys.Cancel.Label)

	-- 画面中央上部のコメント（大きな文字）と、その下の操作のヒント（小さな文字）
	local bannerSpec = UI.Banner
	local banner = Instance.new("Frame")
	banner.Name = "Banner"
	banner.BackgroundTransparency = 1
	banner.Size = bannerSpec.Size
	banner.Position = bannerSpec.Position
	banner.AnchorPoint = Vector2.new(0.5, 0)
	banner.Visible = false
	local bannerText = newLabel("Text", "", bannerSpec.Colors.Info, banner)
	bannerText.Size = UDim2.fromScale(1, 1)
	bannerText.Font = Enum.Font.GothamBlack
	bannerText.TextStrokeTransparency = 0
	local maxSize = Instance.new("UITextSizeConstraint")
	maxSize.MaxTextSize = bannerSpec.MaxTextSize
	maxSize.Parent = bannerText
	local bs = Instance.new("UIScale")
	bs.Parent = banner
	local subText = newLabel("Sub", "", bannerSpec.SubColor, banner)
	subText.Size = bannerSpec.SubSize
	subText.AnchorPoint = Vector2.new(0.5, 0)
	subText.Position = UDim2.new(0.5, 0, 1, 2)
	subText.Font = Enum.Font.GothamBold
	subText.TextStrokeTransparency = 0.3
	local subMax = Instance.new("UITextSizeConstraint")
	subMax.MaxTextSize = bannerSpec.SubMaxTextSize
	subMax.Parent = subText
	banner.Parent = gui
	bannerFrame = banner
	bannerLabel = bannerText
	bannerSub = subText
	bannerScale = bs

	-- 残り弾数
	local shotsSpec = UI.ShotsLeft
	local label = newLabel("ShotsLeft", "", COLORS.Text, gui)
	label.Size = shotsSpec.Size
	label.Position = shotsSpec.Position
	label.AnchorPoint = shotsSpec.AnchorPoint
	label.Visible = false
	shotsLabel = label

	-- 音の ON/OFF（左上のボタンの列、🎥 の右。いつでも押せる。PC は M キーでも切り替え）
	local muteSpec = UI.MuteButton
	local muteButton = Instance.new("TextButton")
	muteButton.Name = "MuteButton"
	muteButton.TextScaled = true
	muteButton.Size = muteSpec.Size
	muteButton.Position = muteSpec.Position
	muteButton.AnchorPoint = muteSpec.AnchorPoint
	muteButton.BackgroundColor3 = muteSpec.Color
	muteButton.BackgroundTransparency = muteSpec.Transparency
	muteButton.TextColor3 = COLORS.Text
	addCorner(muteButton, UDim.new(0, 12)) -- 左上のボタンと同じ形
	StageUI.border(muteButton)
	local mutePadding = Instance.new("UIPadding")
	mutePadding.PaddingTop = UDim.new(0, 8)
	mutePadding.PaddingBottom = UDim.new(0, 8)
	mutePadding.PaddingLeft = UDim.new(0, 8)
	mutePadding.PaddingRight = UDim.new(0, 8)
	mutePadding.Parent = muteButton
	-- PC：照準中はマウスの位置で角度が決まり、ボタンまで動かすと角度が変わる。M キーで開けることを出す
	keyBadge(muteButton, Config.Keys.Mute.Label, 8)
	local function updateMuteButton()
		muteButton.Text = if SoundController.isSilent() then muteSpec.OffText else muteSpec.OnText
	end
	updateSoundButton = updateMuteButton
	-- 押すと音量パネル（BGM・効果音・ミュート）。変えた値は少し待ってから保存する（callbacks.onSoundChanged）
	SoundUI.init(gui, muteButton, function()
		updateMuteButton()
		callbacks.onSoundChanged()
	end)
	muteButton.Activated:Connect(SoundUI.toggle)
	ShopUI.init(gui) -- フィールドのショップの画面（中身は後で決める）

	-- PC のキー操作（Config.Keys）：音・✋/✖・スコアの上げ方。
	-- 発射・衝撃波・向き・位置は AimController、セットは LauncherController、もう一度は init、左上のパネルは StageUI
	UserInputService.InputBegan:Connect(function(input: InputObject, processed: boolean)
		if processed then
			return
		end
		local K = Config.Keys
		local key = input.KeyCode
		if key == K.Mute.Key then
			SoundUI.toggle()
		elseif key == K.Cancel.Key then
			-- 開いているパネルがあれば、まずそれを閉じる
			local closedSound = SoundUI.close()
			local closedShop = ShopUI.close()
			if StageUI.closePanels() or closedSound or closedShop or hideEndConfirm() then
				return
			end
			if currentState == "Aiming" and launcherReady then
				cancelSet() -- ✋
			elseif currentState == "Finished" and not finalClosed then
				finalClosed = true -- ✖ 結果を閉じる
				refresh()
			end
		elseif key == K.Guide.Key then
			local gp = guidePanel
			local body = guideBody
			if gp and gp.Visible then
				guideOpen = not (body and body.Visible)
				refresh()
			end
		end
	end)
	updateMuteButton()
	muteButton.Parent = gui
	muteButtonRef = muteButton

	-- 持っているコイン（左上の列、🔊 の右。プロフィールが届いたら出す）
	local coinSpec = UI.CoinDisplay
	local coin = newLabel("Coins", "", coinSpec.TextColor, gui)
	coin.TextScaled = false
	-- TextScaled を true にすると TextWrapped も true になる。幅を文字に合わせる（AutomaticSize）ときに折り返すと、
	-- 数字が2行目へ送られて見えなくなる（💰 だけ出ていた）ので、折り返さない
	coin.TextWrapped = false
	coin.TextSize = coinSpec.TextSize
	coin.Font = Enum.Font.GothamBlack
	coin.BackgroundColor3 = coinSpec.BackColor
	coin.BackgroundTransparency = coinSpec.BackTransparency
	coin.AutomaticSize = Enum.AutomaticSize.X
	coin.AnchorPoint = Vector2.new(0, 0.5)
	coin.Size = UDim2.fromOffset(0, coinSpec.Height)
	coin.Visible = false
	addCorner(coin, UDim.new(0.5, 0))
	StageUI.border(coin)
	local coinPad = Instance.new("UIPadding")
	coinPad.PaddingLeft = UDim.new(0, coinSpec.Padding)
	coinPad.PaddingRight = UDim.new(0, coinSpec.Padding)
	coinPad.Parent = coin
	coinLabel = coin

	-- 画面上部中央のスコア枠（縦並びで固定）：スコア → コンボ。他の文字はこの枠に重ねない
	local zoneSpec = UI.ScoreZone
	local zone = Instance.new("Frame")
	zone.Name = "ScoreZone"
	-- Phase 7：半透明の暗いパネルを敷く（明るい空・街の上でも読めるように）。幅・高さは中身（スコア・コンボ）に合わせる
	zone.BackgroundColor3 = zoneSpec.BackColor
	zone.BackgroundTransparency = zoneSpec.BackTransparency
	zone.Size = UDim2.fromOffset(0, 0)
	zone.AutomaticSize = Enum.AutomaticSize.XY
	zone.Position = zoneSpec.Position
	zone.AnchorPoint = Vector2.new(0.5, 0)
	zone.Visible = false
	addCorner(zone, UDim.new(0, zoneSpec.CornerRadius))
	local zoneStroke = Instance.new("UIStroke")
	zoneStroke.ApplyStrokeMode = Enum.ApplyStrokeMode.Border
	zoneStroke.Color = zoneSpec.StrokeColor
	zoneStroke.Thickness = zoneSpec.StrokeThickness
	zoneStroke.Transparency = zoneSpec.StrokeTransparency
	zoneStroke.Parent = zone
	local zonePadding = Instance.new("UIPadding")
	zonePadding.PaddingLeft = UDim.new(0, zoneSpec.PaddingX)
	zonePadding.PaddingRight = UDim.new(0, zoneSpec.PaddingX)
	zonePadding.PaddingTop = UDim.new(0, zoneSpec.PaddingY)
	zonePadding.PaddingBottom = UDim.new(0, zoneSpec.PaddingY)
	zonePadding.Parent = zone
	scoreZone = zone
	local zoneLayout = Instance.new("UIListLayout")
	zoneLayout.SortOrder = Enum.SortOrder.LayoutOrder
	zoneLayout.HorizontalAlignment = Enum.HorizontalAlignment.Center
	zoneLayout.Padding = UDim.new(0, zoneSpec.Gap)
	zoneLayout.Parent = zone
	zone.Parent = gui

	-- 特大リアルタイムスコア（ショット中だけ。等幅・3桁区切り）
	local liveSpec = UI.LiveScore
	local live = Instance.new("TextLabel")
	live.Name = "LiveScore"
	live.LayoutOrder = 1
	live.BackgroundTransparency = 1
	-- 幅は文字に合わせる（背景のパネルが数字の幅に沿う）。高さは固定
	live.Size = UDim2.fromOffset(0, liveSpec.Size.Y.Offset)
	live.AutomaticSize = Enum.AutomaticSize.X
	live.Text = "0"
	live.RichText = true -- 小さい「スコア」の文字と大きな数字を1行に並べる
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
	live.Parent = zone
	liveLabel = live
	liveScale = ls
	liveStroke = stroke

	-- コンボ表示（スコア枠の中、スコアのすぐ下。🔗 コンボ ×1.7）
	local popupSpec = UI.Popup
	local combo = newLabel("ComboPopup", "", popupSpec.ComboColor, zone)
	combo.LayoutOrder = 2
	combo.Size = popupSpec.ComboSize
	combo.TextStrokeTransparency = 0
	combo.Visible = false
	local cs = Instance.new("UIScale")
	cs.Parent = combo
	comboLabel = combo
	comboScale = cs

	-- スコアの上げ方パネル（左）
	createScoreGuide(gui)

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

	-- Phase 9：ステージ選択と図鑑（左上）
	StageUI.init(gui, { onSelectStage = callbacks.onSelectStage, onScout = callbacks.onScout })

	gui.Parent = playerGui
	screenGui = gui
	-- 画面の大きさ・向きに合わせた配置。照準のボタン（AimController が後から gui に置く）も届いたら合わせる
	applyLayout()
	local camera = Workspace.CurrentCamera
	if camera then
		camera:GetPropertyChangedSignal("ViewportSize"):Connect(applyLayout)
	end
	gui.ChildAdded:Connect(function(child: Instance)
		if child.Name == "AimPad" then
			applyLayout()
		end
	end)
	UIController.setState("Idle")
	return gui
end

function UIController.setState(state: Types.SessionState)
	local previous = currentState
	if state == "Finished" and previous ~= "Finished" then
		finalClosed = false -- 新しい結果は開いた状態から
	end
	if state == "Aiming" and (previous == "Idle" or previous == "Finished") then
		shotsFired = 0 -- 新しいプレイ
	end
	if state == "InFlight" and previous ~= "InFlight" then
		inFlightSince = os.clock()
		shotsFired += 1
		shockwaveUsed = false -- 新しいショット
		liveTarget = 0 -- リアルタイムスコアは 0 から
		liveShown = 0
		comboMultiplier = 1
	end
	currentState = state
	if state ~= "Aiming" then
		hideEndConfirm()
	end
	StageUI.setShotsFired(shotsFired)
	StageUI.setState(state)
	refresh()
end

-- 発射台のセット状態と、キャラクターが発射台の後ろに近いか（セットボタンを押せるか）
function UIController.setLauncher(ready: boolean, near: boolean)
	launcherReady = ready
	launcherNear = near
	StageUI.setLauncherReady(ready)
	refresh()
end

-- 位置確認カメラ（🎥）が動いているか（ボタンの色）
function UIController.setScouting(active: boolean)
	StageUI.setScouting(active)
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
	StageUI.setShotsFired(shotsFired)
	clearRows(panel)

	local total = num(b.total)
	local diff = total - num(result.bestBefore)
	local shotIndex = num(result.shotIndex)
	-- 「新記録」は、そのプレイの2発目以降で、それまでのベストを超えたときだけ（1発目は比べる相手がないので、必ず isBest になるが出さない）
	lastShotBest = result.isBest == true and shotIndex >= 2
	newRow(panel, 1, shotLabel(shotIndex), if lastShotBest then `{LABELS.NewBest} {Locale.get("RowNewBest")}` else "", WINDOW.Best)
	newRow(panel, 2, `{LABELS.Destruction} {Locale.get("RowDestruction")}`, formatNumber(num(b.destruction)), WINDOW.Text)
	newRow(panel, 3, `{LABELS.Chain} {Locale.get("RowChain")}`, formatNumber(num(b.chain)), WINDOW.Text)
	newRow(panel, 4, `{LABELS.Physics} {Locale.get("RowPhysics")}`, formatNumber(num(b.physics)), WINDOW.Text)
	newRow(panel, 5, `{LABELS.Target} {Locale.get("RowTarget")}`, formatNumber(num(b.target)), WINDOW.Text)
	newRow(panel, 6, `{LABELS.Total} {Locale.get("RowTotal")}`, formatNumber(total), WINDOW.Best)
	-- 自己ベスト（このショットより前のベスト）との差。1発目は比べる相手がないので表示しない
	if shotIndex > 1 then
		newRow(panel, 7, `{LABELS.Best} {Locale.get("RowVsBest")}`, signed(diff), if diff >= 0 then WINDOW.Plus else WINDOW.Minus)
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
	newRow(panel, 1, `{LABELS.Best} {Locale.get("RowBest")} {shotLabel(bestIndex)}`, formatNumber(num(result.bestTotal)), WINDOW.Best)
	if typeof(result.shots) == "table" then
		for i, shot in result.shots do
			local index = num(shot.shotIndex)
			newRow(panel, 1 + i, shotLabel(index), formatNumber(num(shot.breakdown.total)), if index == bestIndex then WINDOW.Best else WINDOW.Text)
		end
	end

	-- Phase 9：このステージの自己ベスト（保存される記録）と順位（順位はプロフィールが届いたら更新する）
	local stageId = result.stageId
	if typeof(stageId) == "string" then
		local isNew = result.newRecord == true
		local recordIcon = `{StageUI.stageIcon(stageId)} {LABELS.NewBest}{if isNew then ` {Locale.get("RowNewBest")}` else ""}`
		newRow(panel, 90, recordIcon, formatNumber(num(result.stageBest)), if isNew then WINDOW.Plus else WINDOW.Best)
		local p = StageUI.getProfile()
		local info = if p and p.stageId == stageId then p.ranks[stageId] else nil
		finalRankStage = stageId
		finalRankLabel = newRow(panel, 91, `{UI.StageSelect.RankIcon} {Locale.get("RowRanking")}`, StageUI.rankText(info), WINDOW.Text)
		-- このプレイで図鑑に新しく登録した収集物の数（0 のときも出す）
		local newFinds = num(result.newCatalogCount)
		newRow(panel, 92, `{UI.StageSelect.CatalogIcon} {Locale.get("RowCatalogNew")}`, `+{newFinds}`, if newFinds > 0 then WINDOW.Plus else WINDOW.Text)
		-- 獲得コイン（ベストショットの 1/1000。Config.Data.ScorePerCoin）
		newRow(panel, 93, `{UI.StageSelect.CoinIcon} {Locale.get("RowCoins")}`, `+{formatNumber(num(result.coinsEarned))}`, WINDOW.Best)
		-- このプレイで新しく解放されたステージ（ステージのアイコンを並べる）
		local unlocked = result.newUnlockedStages
		if typeof(unlocked) == "table" and #unlocked > 0 then
			local icons: { string } = {}
			for _, id in unlocked do
				table.insert(icons, StageUI.stageIcon(id))
			end
			newRow(panel, 94, `{UI.StageSelect.UnlockIcon} {Locale.get("RowNewUnlock")}`, table.concat(icons, " "), WINDOW.Plus)
		end
	else
		finalRankLabel = nil
	end

	-- もう一度（中央の結果パネル）。右下のメインボタンは「終了」（結果を閉じてフィールドへ）
	local retry = Instance.new("TextButton")
	retry.Name = "RetryButton"
	retry.LayoutOrder = 100
	retry.Text = `{LABELS.Retry} {Locale.get("BtnRetry")}`
	retry.TextScaled = true
	retry.Size = UDim2.new(1, 0, 0, UI.RetryButton.Height)
	retry.BackgroundColor3 = UI.RetryButton.Color
	retry.TextColor3 = COLORS.Text
	addCorner(retry, UDim.new(0, 12))
	retry.Activated:Connect(function()
		UIController.retry()
	end)
	keyBadge(retry, Config.Keys.Retry.Label)
	retry.Parent = panel

	finalClosed = false
	refresh()
end

-- Phase 9：サーバーから届いたプロフィール（ステージ選択・図鑑・最終結果の順位の表示）
function UIController.setProfile(profile: Types.PublicProfile)
	StageUI.setProfile(profile)
	local coin = coinLabel
	if coin then
		coin.Text = `{UI.StageSelect.CoinIcon} {formatNumber(profile.coins)}`
		coin.Visible = true
	end
	placeMuteButton() -- プロフィールが届くと左上のボタンが出る
	-- 保存してあった音量：最初に届いたときだけ反映する（その後はこの画面で変えた値が正しい）
	local s = profile.sound
	if s and not soundApplied then
		soundApplied = true
		SoundUI.apply(s.bgm, s.se, s.muted)
		updateSoundButton()
	end
	local label = finalRankLabel
	if label and label.Parent and finalRankStage == profile.stageId then
		label.Text = StageUI.rankText(profile.ranks[profile.stageId])
	end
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
