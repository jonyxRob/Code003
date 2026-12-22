--!strict
-- Phase 9：ステージ選択と視覚図鑑（言語非依存：アイコンと数字だけ）
-- ・左上：現在のステージのアイコン（押すとステージ選択）と 📖（図鑑）。照準中（発射前・ショットの合間）とプレイ終了中だけ
-- ・ステージ選択：ステージごとのカード（アイコン・自己ベスト・順位）。押すとサーバーへ SelectStage を送る
-- ・図鑑：ステージごとに、壊したことのある物はカラー、まだの物は黒いシルエット（ViewportFrame）
-- 表示する値はサーバーから届いたプロフィールだけ（自己ベスト・順位・図鑑の判定はサーバー）

local ReplicatedStorage = game:GetService("ReplicatedStorage")
local TweenService = game:GetService("TweenService")
local UserInputService = game:GetService("UserInputService")

local Shared = ReplicatedStorage:WaitForChild("Shared")
local Config = require(Shared:WaitForChild("Config"))
local Types = require(Shared:WaitForChild("Types"))
local StageUnlock = require(Shared:WaitForChild("StageUnlock"))

export type Callbacks = {
	onSelectStage: (stageId: string) -> (),
	onScout: (active: boolean) -> (), -- 図鑑の収集物の位置確認カメラ（🎥）を始める／やめる
}

local StageUI = {}

local UI = Config.UI
local S = UI.StageSelect
local CAT = UI.Catalog
local COLORS = UI.Colors
local WINDOW = UI.Colors.Window -- メニューや窓の背景と、その上の文字色

local profile: Types.PublicProfile? = nil
local currentState: Types.SessionState = "Idle"
local callbacks: Callbacks? = nil

local stageButton: TextButton? = nil
local shotsInPlay = 0
local catalogButton: TextButton? = nil
local scoutButton: TextButton? = nil
local scouting = false -- 位置確認カメラが動いているか（ボタンの色）
local launcherReady = false -- 発射台をセットしている間は 🎥 を出さない
local catalogBadge: Frame? = nil
local stageOverlay: TextButton? = nil
local stagePanel: TextButton? = nil
local catalogOverlay: TextButton? = nil
local catalogPanel: TextButton? = nil
local catalogTitle: TextLabel? = nil
local catalogScroll: ScrollingFrame? = nil
local panelScale = 1
local buttonScale = 1
local layoutScales: { [GuiObject]: UIScale } = {}

-- 図鑑のタイル（CatalogId → 表示部品）と、まだ見ていない新しい登録
type Tile = { frame: Frame, viewport: ViewportFrame, dot: Frame }
local tiles: { [string]: Tile } = {}
local stageHeaders: { [string]: TextLabel } = {}
local knownCatalog: { [string]: boolean }? = nil -- 最初のプロフィールで登録済みだったもの（新しい登録の判定用）
local unseen: { [string]: boolean } = {}

-- ============================================================
-- 部品
-- ============================================================

local function addCorner(parent: Instance, radius: UDim)
	local corner = Instance.new("UICorner")
	corner.CornerRadius = radius
	corner.Parent = parent
end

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

-- 窓やボタンのまわりの黒い枠線（文字ではなく外形に付ける）。UIController・SoundUI・ShopUI も使う
function StageUI.border(target: GuiObject)
	local stroke = Instance.new("UIStroke")
	stroke.Name = "Border"
	stroke.ApplyStrokeMode = Enum.ApplyStrokeMode.Border
	stroke.Color = WINDOW.Stroke
	stroke.Thickness = WINDOW.StrokeThickness
	stroke.Parent = target
end

-- PC（キーボードあり）だけ、ボタンの右上の角に対応するキー（Config.Keys の Label）を小さく出す。
-- pad はボタンの UIPadding（その分外へずらす）。UIController も使う
function StageUI.keyBadge(button: GuiObject, text: string, pad: number?): TextLabel?
	if not UserInputService.KeyboardEnabled then
		return nil
	end
	local spec = UI.KeyBadge
	local p = pad or 0
	local badge = newLabel("KeyBadge", text, spec.TextColor, button)
	badge.TextScaled = false
	badge.TextSize = spec.TextSize
	badge.Font = Enum.Font.GothamBlack
	badge.BackgroundColor3 = spec.BackColor
	badge.BackgroundTransparency = spec.BackTransparency
	badge.AutomaticSize = Enum.AutomaticSize.X
	badge.Size = UDim2.fromOffset(spec.Height, spec.Height)
	badge.AnchorPoint = Vector2.new(1, 0)
	badge.Position = UDim2.new(1, p + 4, 0, -p - 4)
	badge.ZIndex = button.ZIndex + 1
	local corner = Instance.new("UICorner")
	corner.CornerRadius = UDim.new(0, 6)
	corner.Parent = badge
	local padding = Instance.new("UIPadding")
	padding.PaddingLeft = UDim.new(0, 4)
	padding.PaddingRight = UDim.new(0, 4)
	padding.Parent = badge
	return badge
end

-- ボタンとして作るパネル（押しても何もしないが、後ろの画面やゲームにクリックを通さない）
local function newBlockingPanel(name: string, parent: Instance): TextButton
	local panel = Instance.new("TextButton")
	panel.Name = name
	panel.Text = ""
	panel.AutoButtonColor = false
	panel.AnchorPoint = Vector2.new(0.5, 0.5)
	panel.Position = UDim2.fromScale(0.5, 0.5)
	panel.BackgroundColor3 = WINDOW.Back
	panel.BackgroundTransparency = S.PanelTransparency
	addCorner(panel, UDim.new(0, 16))
	StageUI.border(panel)
	panel.Parent = parent
	return panel
end

-- 画面全体の暗い幕（押すと閉じる）
local function newOverlay(name: string, parent: Instance, onClose: () -> ()): TextButton
	local overlay = Instance.new("TextButton")
	overlay.Name = name
	overlay.Text = ""
	overlay.AutoButtonColor = false
	overlay.Size = UDim2.fromScale(1, 1)
	overlay.BackgroundColor3 = Color3.new(0, 0, 0)
	overlay.BackgroundTransparency = S.OverlayTransparency
	overlay.ZIndex = 20
	overlay.Visible = false
	overlay.Activated:Connect(onClose)
	overlay.Parent = parent
	return overlay
end

local function closeButton(parent: Instance, onClose: () -> ())
	local button = Instance.new("TextButton")
	button.Name = "Close"
	button.Text = "✖"
	button.TextScaled = true
	button.Size = UDim2.fromOffset(40, 40)
	button.AnchorPoint = Vector2.new(1, 0)
	button.Position = UDim2.new(1, -8, 0, 8)
	button.BackgroundColor3 = UI.FinishMainButton.Color
	button.TextColor3 = COLORS.Text
	addCorner(button, UDim.new(0.5, 0))
	button.Activated:Connect(onClose)
	button.Parent = parent
end

-- 3桁ごとにカンマ（例：83027 → 83,027）
local function formatNumber(n: number): string
	local text = tostring(math.abs(math.round(n)))
	local withCommas = text:reverse():gsub("(%d%d%d)", "%1,"):reverse():gsub("^,", "")
	return if n < 0 then `-{withCommas}` else withCommas
end

local function stageIcon(stageId: string): string
	for _, stage in Config.Stages do
		if stage.Id == stageId then
			return stage.Icon
		end
	end
	return "?"
end

-- 順位の表示：参加者が少ないうちは「#順位 / 参加者数」、上位は「#順位」、それ以外は「TOP ◯%」
function StageUI.rankText(info: Types.RankInfo?): string
	if not info then
		return "—"
	end
	local position = info.position
	if position and info.total < Config.Ranking.SmallPopulation then
		return `#{position} / {info.total}`
	elseif position then
		return `#{position}`
	end
	return `TOP {info.topPercent}%`
end

local function setScale(target: GuiObject?, value: number)
	if not target then
		return
	end
	local scale = layoutScales[target]
	if not scale then
		scale = Instance.new("UIScale")
		scale.Name = "LayoutScale"
		scale.Parent = target
		layoutScales[target] = scale
	end
	scale.Scale = value
end

-- ============================================================
-- ステージ選択
-- ============================================================

local function closeStagePanel()
	local overlay = stageOverlay
	if overlay then
		overlay.Visible = false
	end
end

local function rebuildStageCards()
	local panel = stagePanel
	local p = profile
	if not panel or not p then
		return
	end
	for _, child in panel:GetChildren() do
		if child.Name == "Card" or child.Name == "Coins" then
			child:Destroy()
		end
	end
	local coins = newLabel("Coins", `{S.CoinIcon} {formatNumber(p.coins)}`, WINDOW.Best, panel)
	coins.Size = UDim2.new(1, -60, 0, 32)
	coins.Position = UDim2.fromOffset(14, 8)
	coins.TextXAlignment = Enum.TextXAlignment.Left

	local count = #Config.Stages
	local w, h, gap = S.CardSize.X, S.CardSize.Y, S.CardGap
	panel.Size = UDim2.fromOffset(count * w + (count + 1) * gap, h + 56 + gap)
	for i, stage in Config.Stages do
		local selected = stage.Id == p.stageId
		local unlocked = p.unlocked[stage.Id] == true
		local card = Instance.new("TextButton")
		card.Name = "Card"
		card.Text = ""
		card.AutoButtonColor = unlocked
		card.Size = UDim2.fromOffset(w, h)
		card.Position = UDim2.fromOffset(gap + (i - 1) * (w + gap), 48)
		card.BackgroundColor3 = S.CardColor
		card.BackgroundTransparency = if unlocked then 0 else S.LockedTransparency
		addCorner(card, UDim.new(0, 14))
		local stroke = Instance.new("UIStroke")
		stroke.ApplyStrokeMode = Enum.ApplyStrokeMode.Border
		stroke.Color = if selected then S.SelectedColor else Color3.fromRGB(70, 62, 52) -- 選択中はオレンジ、ほかは細い黒茶の枠線
		stroke.Thickness = if selected then 4 else 2
		stroke.Parent = card

		local icon = newLabel("Icon", stage.Icon, WINDOW.Text, card)
		icon.Size = UDim2.new(1, 0, 0, h * 0.45)
		icon.Position = UDim2.fromOffset(0, 6)
		if unlocked then
			local best = p.bestScores[stage.Id] or 0
			local bestLabel = newLabel("Best", `{UI.Labels.Best} {formatNumber(best)}`, WINDOW.Best, card)
			bestLabel.Size = UDim2.new(1, -12, 0, h * 0.18)
			bestLabel.Position = UDim2.new(0, 6, 0, h * 0.5)
			local rankLabel = newLabel("Rank", `{S.RankIcon} {if best > 0 then StageUI.rankText(p.ranks[stage.Id]) else "—"}`, WINDOW.Text, card)
			rankLabel.Size = UDim2.new(1, -12, 0, h * 0.16)
			rankLabel.Position = UDim2.new(0, 6, 0, h * 0.72)
		else
			-- 解放条件の進み具合：「🔒」と、条件ごとに「🏛 420,000 / 500,000」（満たしたものは ✅）
			local lock = newLabel("Lock", S.LockIcon, WINDOW.Text, card)
			lock.Size = UDim2.new(1, -12, 0, h * 0.16)
			lock.Position = UDim2.new(0, 6, 0, h * 0.48)
			local rows = StageUnlock.progress(stage.Id, p.bestScores)
			local rowHeight = h * 0.16
			for r, req in rows do
				local def = StageUnlock.getDef(req.stageId)
				local text = `{if def then def.Icon else "?"} {formatNumber(req.score)} / {formatNumber(req.minScore)}{if req.met then " ✅" else ""}`
				local row = newLabel("Requirement", text, if req.met then WINDOW.Best else WINDOW.Text, card)
				row.Size = UDim2.new(1, -12, 0, rowHeight)
				row.Position = UDim2.new(0, 6, 0, h * 0.64 + (r - 1) * rowHeight)
			end
		end
		card.Activated:Connect(function()
			StageUI.selectStage(i)
		end)
		StageUI.keyBadge(card, tostring(i)) -- PC：数字キーで選べる
		card.Parent = panel
	end
end

-- ステージを選ぶ（カードを押す・ステージ選択が開いている間の数字キー）。今のステージなら閉じるだけ
function StageUI.selectStage(index: number)
	local stage = Config.Stages[index]
	local p = profile
	if not stage or not p then
		return
	end
	if not p.unlocked[stage.Id] then
		return -- 未解放：条件の進み具合を見せるだけ（選べない。サーバーも同じ条件で断る）
	end
	closeStagePanel()
	local cb = callbacks
	if stage.Id ~= p.stageId and cb then
		cb.onSelectStage(stage.Id)
	end
end

local function openStagePanel()
	rebuildStageCards()
	local overlay = stageOverlay
	if overlay then
		overlay.Visible = true
	end
end

-- ============================================================
-- 図鑑
-- ============================================================

-- 図鑑の見た目（サーバーが作る ReplicatedStorage.DSA_Catalog.<CatalogId>）をタイルのビューポートに置き、斜め前から写す
local function fillViewport(viewport: ViewportFrame, id: string)
	local folder = ReplicatedStorage:FindFirstChild("DSA_Catalog")
	local source = if folder then folder:FindFirstChild(id) else nil
	if not source or not source:IsA("Model") then
		return
	end
	local model = source:Clone()
	model.Parent = viewport
	local cf, size = model:GetBoundingBox()
	local camera = Instance.new("Camera")
	camera.FieldOfView = CAT.CameraFov
	local radius = size.Magnitude / 2
	local distance = radius / math.sin(math.rad(CAT.CameraFov / 2))
	local center = cf.Position
	camera.CFrame = CFrame.lookAt(center + CAT.ViewDirection.Unit * distance, center)
	camera.Parent = viewport
	viewport.CurrentCamera = camera
end

local function updateTiles()
	local p = profile
	if not p then
		return
	end
	local got, all = 0, 0
	local perStage: { [string]: { got: number, all: number } } = {}
	for _, item in Config.CatalogItems do
		local collected = p.catalog[item.Id] == true
		all += 1
		local stat = perStage[item.Stage] or { got = 0, all = 0 }
		perStage[item.Stage] = stat
		stat.all += 1
		if collected then
			got += 1
			stat.got += 1
		end
		local tile = tiles[item.Id]
		if tile then
			tile.viewport.ImageColor3 = if collected then Color3.new(1, 1, 1) else CAT.SilhouetteColor
			tile.viewport.ImageTransparency = if collected then 0 else CAT.SilhouetteTransparency
			tile.frame.BackgroundColor3 = if collected then CAT.TileCollectedColor else CAT.TileColor
			tile.dot.Visible = unseen[item.Id] == true
		end
	end
	local title = catalogTitle
	if title then
		title.Text = `{S.CatalogIcon} {got} / {all}`
	end
	for stageId, header in stageHeaders do
		local stat = perStage[stageId]
		if stat then
			header.Text = `{stageIcon(stageId)} {stat.got} / {stat.all}`
		end
	end
	local badge = catalogBadge
	if badge then
		badge.Visible = next(unseen) ~= nil
	end
end

-- 図鑑の中身（初めて開いたときに作る）
local function buildCatalogContent()
	local scroll = catalogScroll
	if not scroll or next(tiles) ~= nil then
		return
	end
	local order = 0
	for _, stage in Config.Stages do
		order += 1
		local header = newLabel(`Header_{stage.Id}`, stage.Icon, WINDOW.Best, scroll)
		header.LayoutOrder = order
		header.Size = UDim2.new(1, 0, 0, 34)
		header.TextXAlignment = Enum.TextXAlignment.Left
		stageHeaders[stage.Id] = header

		order += 1
		local grid = Instance.new("Frame")
		grid.Name = `Grid_{stage.Id}`
		grid.LayoutOrder = order
		grid.BackgroundTransparency = 1
		grid.Size = UDim2.new(1, 0, 0, 0)
		grid.AutomaticSize = Enum.AutomaticSize.Y
		local layout = Instance.new("UIGridLayout")
		layout.CellSize = UDim2.fromOffset(CAT.TileSize, CAT.TileSize)
		layout.CellPadding = UDim2.fromOffset(CAT.TileGap, CAT.TileGap)
		layout.SortOrder = Enum.SortOrder.LayoutOrder
		layout.Parent = grid
		for i, item in Config.CatalogItems do
			if item.Stage ~= stage.Id then
				continue
			end
			local frame = Instance.new("Frame")
			frame.Name = item.Id
			frame.LayoutOrder = i
			frame.BackgroundColor3 = CAT.TileColor
			addCorner(frame, UDim.new(0, 10))
			local viewport = Instance.new("ViewportFrame")
			viewport.Name = "View"
			viewport.Size = UDim2.new(1, -8, 1, -8)
			viewport.Position = UDim2.fromOffset(4, 4)
			viewport.BackgroundTransparency = 1
			viewport.Ambient = Color3.fromRGB(190, 190, 200)
			viewport.LightColor = Color3.fromRGB(255, 255, 255)
			viewport.LightDirection = Vector3.new(-0.5, -1, -0.7)
			viewport.Parent = frame
			fillViewport(viewport, item.Id)
			local dot = Instance.new("Frame")
			dot.Name = "New"
			dot.Size = UDim2.fromOffset(14, 14)
			dot.AnchorPoint = Vector2.new(1, 0)
			dot.Position = UDim2.new(1, -4, 0, 4)
			dot.BackgroundColor3 = S.NewBadgeColor
			dot.Visible = false
			addCorner(dot, UDim.new(0.5, 0))
			dot.Parent = frame
			frame.Parent = grid
			tiles[item.Id] = { frame = frame, viewport = viewport, dot = dot }
		end
		grid.Parent = scroll
	end
end

local function closeCatalog()
	local overlay = catalogOverlay
	if overlay then
		overlay.Visible = false
	end
	table.clear(unseen) -- 見たので、新しい印を消す
	updateTiles()
end

local function openCatalog()
	buildCatalogContent()
	updateTiles()
	local overlay = catalogOverlay
	if overlay then
		overlay.Visible = true
	end
end

-- ============================================================
-- 表示の更新
-- ============================================================

local function refresh()
	local p = profile
	local show = p ~= nil and (currentState == "Aiming" or currentState == "Idle" or currentState == "Finished")
	local sb = stageButton
	if sb then
		local locked = currentState == "Aiming" and shotsInPlay >= 1 -- プレイ途中は切り替え不可
		sb.Visible = show and not locked
		if locked then
			closeStagePanel()
		end
		sb.Text = if p then stageIcon(p.stageId) else "?"
	end
	local cb = catalogButton
	if cb then
		cb.Visible = show
	end
	local scb = scoutButton
	if scb then
		scb.Visible = show and not launcherReady
		scb.BackgroundColor3 = if scouting then S.ScoutActiveColor else S.ButtonColor
	end
	-- プレイが始まったら（発射後）パネルは閉じる
	if not show then
		closeStagePanel()
		local overlay = catalogOverlay
		if overlay and overlay.Visible then
			closeCatalog()
		end
	end
end

-- ============================================================
-- 公開関数
-- ============================================================

function StageUI.init(screenGui: ScreenGui, cb: Callbacks)
	callbacks = cb

	local function cornerButton(name: string, text: string, position: UDim2): TextButton
		local button = Instance.new("TextButton")
		button.Name = name
		button.Text = text
		button.TextScaled = true
		button.Size = S.ButtonSize
		button.Position = position
		button.BackgroundColor3 = S.ButtonColor
		button.BackgroundTransparency = S.ButtonTransparency
		button.TextColor3 = COLORS.Text
		button.Visible = false
		addCorner(button, UDim.new(0, 12))
		StageUI.border(button)
		local padding = Instance.new("UIPadding")
		padding.PaddingTop = UDim.new(0, 6)
		padding.PaddingBottom = UDim.new(0, 6)
		padding.PaddingLeft = UDim.new(0, 6)
		padding.PaddingRight = UDim.new(0, 6)
		padding.Parent = button
		button.Parent = screenGui
		return button
	end

	-- 左上：ステージ（現在のアイコン）と図鑑
	local sb = cornerButton("StageButton", "?", S.StagePosition)
	sb.Activated:Connect(openStagePanel)
	local swap = newLabel("Swap", "⇄", WINDOW.Best, sb)
	swap.Size = UDim2.fromOffset(18, 18)
	swap.AnchorPoint = Vector2.new(1, 1)
	swap.Position = UDim2.new(1, 4, 1, 4)
	swap.TextStrokeTransparency = 0
	stageButton = sb

	local cbutton = cornerButton("CatalogButton", S.CatalogIcon, S.CatalogPosition)
	cbutton.Activated:Connect(openCatalog)
	local badge = Instance.new("Frame")
	badge.Name = "NewBadge"
	badge.Size = UDim2.fromOffset(14, 14)
	badge.AnchorPoint = Vector2.new(0.5, 0.5)
	badge.Position = UDim2.new(1, 0, 0, 0)
	badge.BackgroundColor3 = S.NewBadgeColor
	badge.Visible = false
	addCorner(badge, UDim.new(0.5, 0))
	badge.Parent = cbutton
	catalogButton = cbutton
	catalogBadge = badge

	-- 位置確認カメラ（🎥）：押すと街の上空を奥の壁まで進む。もう一度押すと元の視点に戻る
	local scb = cornerButton("ScoutButton", S.ScoutIcon, S.ScoutPosition)
	scb.Activated:Connect(function()
		local c = callbacks
		if c then
			c.onScout(not scouting)
		end
	end)
	scoutButton = scb

	-- PC：キーの文字（cornerButton の UIPadding 6 の分、外へずらす）
	local K = Config.Keys
	StageUI.keyBadge(sb, K.Stage.Label, 6)
	StageUI.keyBadge(cbutton, K.Catalog.Label, 6)
	StageUI.keyBadge(scb, K.Scout.Label, 6)

	-- PC のキー操作：Q ステージ選択（開いている間は数字キーで選ぶ）・C 図鑑・V 位置確認カメラ。
	-- 左上のボタンが見えているとき（フィールド）だけ。閉じる X は UIController（StageUI.closePanels）
	UserInputService.InputBegan:Connect(function(input: InputObject, processed: boolean)
		if processed then
			return
		end
		local key = input.KeyCode
		local so = stageOverlay
		local co = catalogOverlay
		local stageOpen = so ~= nil and so.Visible
		if stageOpen then
			local digit = key.Value - Enum.KeyCode.One.Value + 1
			if digit >= 1 and digit <= #Config.Stages then
				StageUI.selectStage(digit)
				return
			end
		end
		local buttonsShown = sb.Visible
		if key == K.Stage.Key then
			if stageOpen then
				closeStagePanel()
			elseif buttonsShown then
				if co and co.Visible then
					closeCatalog()
				end
				openStagePanel()
			end
		elseif key == K.Catalog.Key then
			if co and co.Visible then
				closeCatalog()
			elseif buttonsShown then
				closeStagePanel()
				openCatalog()
			end
		elseif key == K.Scout.Key then
			if scb.Visible then
				local c = callbacks
				if c then
					c.onScout(not scouting)
				end
			end
		end
	end)

	-- ステージ選択のパネル
	local so = newOverlay("StageOverlay", screenGui, closeStagePanel)
	local sp = newBlockingPanel("StagePanel", so)
	sp.ZIndex = 21
	closeButton(sp, closeStagePanel)
	stageOverlay = so
	stagePanel = sp

	-- 図鑑のパネル（見出し＋スクロール）
	local co = newOverlay("CatalogOverlay", screenGui, closeCatalog)
	local cp = newBlockingPanel("CatalogPanel", co)
	cp.ZIndex = 21
	closeButton(cp, closeCatalog)
	local title = newLabel("Title", S.CatalogIcon, WINDOW.Best, cp)
	title.Size = UDim2.new(1, -70, 0, 36)
	title.Position = UDim2.fromOffset(14, 8)
	title.TextXAlignment = Enum.TextXAlignment.Left
	local scroll = Instance.new("ScrollingFrame")
	scroll.Name = "Items"
	scroll.BackgroundTransparency = 1
	scroll.BorderSizePixel = 0
	scroll.Position = UDim2.fromOffset(12, 52)
	scroll.Size = UDim2.new(1, -24, 1, -64)
	scroll.CanvasSize = UDim2.new()
	scroll.AutomaticCanvasSize = Enum.AutomaticSize.Y
	scroll.ScrollBarThickness = 6
	scroll.ScrollingDirection = Enum.ScrollingDirection.Y
	local list = Instance.new("UIListLayout")
	list.SortOrder = Enum.SortOrder.LayoutOrder
	list.Padding = UDim.new(0, 6)
	list.Parent = scroll
	scroll.Parent = cp
	catalogOverlay = co
	catalogPanel = cp
	catalogTitle = title
	catalogScroll = scroll

	refresh()
end

-- 画面の大きさに合わせる（UIController.applyLayout から）
function StageUI.applyLayout(view: Vector2, newPanelScale: number, newButtonScale: number)
	panelScale = newPanelScale
	buttonScale = newButtonScale
	local function scaledOffset(u: UDim2, s: number): UDim2
		return UDim2.new(u.X.Scale, u.X.Offset * s, u.Y.Scale, u.Y.Offset * s)
	end
	local sb = stageButton
	if sb then
		sb.Position = scaledOffset(S.StagePosition, buttonScale)
		setScale(sb, buttonScale)
	end
	local cb = catalogButton
	if cb then
		cb.Position = scaledOffset(S.CatalogPosition, buttonScale)
		setScale(cb, buttonScale)
	end
	local scb = scoutButton
	if scb then
		scb.Position = scaledOffset(S.ScoutPosition, buttonScale)
		setScale(scb, buttonScale)
	end
	local sp = stagePanel
	if sp then
		local count = #Config.Stages
		local width = count * S.CardSize.X + (count + 1) * S.CardGap
		setScale(sp, math.min(panelScale, view.X * 0.94 / width))
	end
	local cp = catalogPanel
	if cp then
		-- 幅：上限 PanelWidth。高さ：画面の PanelHeightScale。縮めるときは UIScale（中のタイルも一緒に縮む）
		local s = math.max(panelScale, 0.7)
		cp.Size = UDim2.fromOffset(math.min(CAT.PanelWidth, view.X * 0.94 / s), view.Y * CAT.PanelHeightScale / s)
		setScale(cp, s)
	end
end

-- ステージ選択か図鑑が開いているか（音量パネルが数字キーを使わないように）
function StageUI.isPanelOpen(): boolean
	local so = stageOverlay
	local co = catalogOverlay
	return (so ~= nil and so.Visible) or (co ~= nil and co.Visible)
end

-- 開いているパネル（ステージ選択・図鑑）を閉じる。閉じたものがあれば true（X キー）
function StageUI.closePanels(): boolean
	local closed = false
	local so = stageOverlay
	if so and so.Visible then
		closeStagePanel()
		closed = true
	end
	local co = catalogOverlay
	if co and co.Visible then
		closeCatalog()
		closed = true
	end
	return closed
end

-- 左上の列で今見えているボタンの数（音のボタンをそのすぐ右に置くため）
function StageUI.visibleButtonCount(): number
	local n = 0
	for _, b in { stageButton, catalogButton, scoutButton } do
		if b and b.Visible then
			n += 1
		end
	end
	return n
end

-- 発射台のセット状態（セット中は 🎥 を隠す）
function StageUI.setLauncherReady(ready: boolean)
	launcherReady = ready
	refresh()
end

-- 位置確認カメラが動いているか（CameraController から。ボタンの色を変える）
function StageUI.setScouting(active: boolean)
	scouting = active
	refresh()
end

-- 今のプレイで撃った数（1発でも撃ったら、プレイを終えるまでステージ切り替え不可）
function StageUI.setShotsFired(n: number)
	if shotsInPlay ~= n then
		shotsInPlay = n
		refresh()
	end
end

function StageUI.setState(state: Types.SessionState)
	currentState = state
	refresh()
end

-- サーバーから届いたプロフィール（自己ベスト・順位・コイン・図鑑）
function StageUI.setProfile(p: Types.PublicProfile)
	local known = knownCatalog
	if known then
		-- 新しく図鑑に登録されたもの：📖 に赤い点（図鑑を開くまで）と、ボタンを弾ませる
		local added = false
		for id in p.catalog do
			if not known[id] then
				known[id] = true
				unseen[id] = true
				added = true
			end
		end
		local cb = catalogButton
		if added and cb then
			local scale = layoutScales[cb]
			if scale then
				scale.Scale = buttonScale * 1.4
				TweenService:Create(scale, TweenInfo.new(0.35, Enum.EasingStyle.Back, Enum.EasingDirection.Out), { Scale = buttonScale }):Play()
			end
		end
	else
		knownCatalog = table.clone(p.catalog)
	end
	profile = p
	refresh()
	updateTiles()
	local overlay = stageOverlay
	if overlay and overlay.Visible then
		rebuildStageCards()
	end
end

function StageUI.getProfile(): Types.PublicProfile?
	return profile
end

StageUI.stageIcon = stageIcon

return StageUI
