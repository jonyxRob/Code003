--!strict
-- フィールドのスコア表の中身（クライアント）。自分のアリーナの板（タグ ScoreBoard）に SurfaceGui を重ねて描く
-- ・上の段：ステージのタブ（アイコン）と期間のタブ（今日・今週・今月）。押す（タップ）か、板の近くで G／T キーで切り替える（PC はタブにキーの札を出す）
-- ・上位 TopCount 行：順位・（ユーザー名：ShowNames が true のときだけ）・スコア。自分の行は金色の帯と明滅する縁取りで光らせる
-- ・下の段：その期間の自分のベスト（光らせる）
-- ・中身はサーバーの GetBoard から読む。表示の切り替え・BoardChanged・RefreshInterval ごとに読み直す
-- ・最初はいま遊んでいるステージを出し、ステージを切り替えたらそれに合わせる

local CollectionService = game:GetService("CollectionService")
local Players = game:GetService("Players")
local UserInputService = game:GetService("UserInputService")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local TweenService = game:GetService("TweenService")

local Shared = ReplicatedStorage:WaitForChild("Shared")
local Config = require(Shared:WaitForChild("Config"))
local Types = require(Shared:WaitForChild("Types"))

local ArenaClient = require(script.Parent.ArenaClient)
local Locale = require(script.Parent.Locale)

local ScoreBoardUI = {}

local SPEC = Config.FieldProps.ScoreBoard
local PERIODS: { string } = Config.Ranking.Periods
local player = Players.LocalPlayer

local stageIndex = 1
local periodIndex = 1
local gui: SurfaceGui? = nil
local getBoard: RemoteFunction? = nil
local requestToken = 0
local glowTweens: { Tween } = {}
local nameCache: { [number]: string } = {}

local PERIOD_TEXT: { [string]: string } = { Day = "BoardDay", Week = "BoardWeek", Month = "BoardMonth", All = "BoardAll" }

local function formatNumber(n: number): string
	local s = tostring(math.floor(n))
	local formatted = s:reverse():gsub("(%d%d%d)", "%1,"):reverse()
	if formatted:sub(1, 1) == "," then
		formatted = formatted:sub(2)
	end
	return formatted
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

local function newTab(name: string, text: string, parent: Instance, onPress: () -> ()): TextButton
	local button = Instance.new("TextButton")
	button.Name = name
	button.Text = text
	button.TextScaled = true
	button.Font = Enum.Font.GothamBlack
	button.AutoButtonColor = true
	button.BorderSizePixel = 0
	button.Parent = parent
	local corner = Instance.new("UICorner")
	corner.CornerRadius = UDim.new(0.25, 0)
	corner.Parent = button
	local pad = Instance.new("UIPadding")
	pad.PaddingTop = UDim.new(0.15, 0)
	pad.PaddingBottom = UDim.new(0.15, 0)
	pad.Parent = button
	button.Activated:Connect(onPress)
	return button
end

-- タブの右上の角に、対応するキーを黄色の小さな札で出す（画面のボタンの札と同じ色。板の上なので大きさは板の画素で決める）
local function keyBadge(target: GuiObject, text: string)
	local spec = Config.UI.KeyBadge
	local badge = newLabel("KeyBadge", text, spec.TextColor, target)
	badge.Font = Enum.Font.GothamBlack
	badge.BackgroundColor3 = spec.BackColor
	badge.BackgroundTransparency = spec.BackTransparency
	badge.Size = UDim2.fromOffset(SPEC.KeyBadgeSize, SPEC.KeyBadgeSize)
	badge.AnchorPoint = Vector2.new(0.5, 0.5)
	badge.Position = UDim2.fromScale(1, 0)
	badge.ZIndex = target.ZIndex + 1
	local corner = Instance.new("UICorner")
	corner.CornerRadius = UDim.new(0.25, 0)
	corner.Parent = badge
	local pad = Instance.new("UIPadding")
	pad.PaddingTop = UDim.new(0.12, 0)
	pad.PaddingBottom = UDim.new(0.12, 0)
	pad.Parent = badge
end

local function stopGlow()
	for _, tween in glowTweens do
		tween:Cancel()
	end
	table.clear(glowTweens)
end

-- 自分の行・自分の欄を光らせる（金色の帯＋明滅する縁取り）
local function setGlow(frame: GuiObject, on: boolean)
	local stroke = frame:FindFirstChild("Glow") :: UIStroke?
	if on then
		frame.BackgroundColor3 = SPEC.MeRowColor
		frame.BackgroundTransparency = 0.05
		if not stroke then
			local s = Instance.new("UIStroke")
			s.Name = "Glow"
			s.ApplyStrokeMode = Enum.ApplyStrokeMode.Border
			s.Color = SPEC.MeGlowColor
			s.Thickness = 8
			s.Parent = frame
			stroke = s
		end
		local s = stroke :: UIStroke
		s.Transparency = 0
		local tween = TweenService:Create(s, TweenInfo.new(SPEC.MeGlowPeriod, Enum.EasingStyle.Sine, Enum.EasingDirection.InOut, -1, true), { Transparency = 0.8 })
		tween:Play()
		table.insert(glowTweens, tween)
	elseif stroke then
		stroke:Destroy()
	end
	for _, child in frame:GetChildren() do
		if child:IsA("TextLabel") then
			child.TextColor3 = if on then SPEC.MeTextColor else (if child.Name == "Rank" and child:GetAttribute("Top3") then SPEC.TitleColor else SPEC.TextColor)
		end
	end
end

local function nameOf(userId: number): string
	local cached = nameCache[userId]
	if cached then
		return cached
	end
	local ok, result = pcall(function()
		return Players:GetNameFromUserIdAsync(userId)
	end)
	local name = if ok and typeof(result) == "string" then result else "?"
	nameCache[userId] = name
	return name
end

-- タブの色（選んでいるものを金色に）
local function paintTabs()
	local g = gui
	if not g then
		return
	end
	local header = g:FindFirstChild("Header")
	if not header then
		return
	end
	for i, stage in Config.Stages do
		local tab = header:FindFirstChild(`Stage_{stage.Id}`) :: TextButton?
		if tab then
			local active = i == stageIndex
			tab.BackgroundColor3 = if active then SPEC.TabActiveColor else SPEC.TabColor
			tab.TextColor3 = if active then SPEC.TabActiveTextColor else SPEC.TextColor
		end
	end
	for i, period in PERIODS do
		local tab = header:FindFirstChild(`Period_{period}`) :: TextButton?
		if tab then
			local active = i == periodIndex
			tab.BackgroundColor3 = if active then SPEC.TabActiveColor else SPEC.TabColor
			tab.TextColor3 = if active then SPEC.TabActiveTextColor else SPEC.TextColor
		end
	end
end

-- 読んだ中身を書く
local function render(data: Types.BoardData?)
	local g = gui
	if not g then
		return
	end
	stopGlow()
	local list = g:FindFirstChild("List")
	if not list then
		return
	end
	local entries = if data then data.entries else {}
	local meInTop = false
	for r = 1, SPEC.TopCount do
		local row = list:FindFirstChild(`Row{r}`) :: Frame?
		if row then
			local entry = entries[r]
			local scoreLabel = row:FindFirstChild("Score") :: TextLabel?
			local nameLabel = row:FindFirstChild("PlayerName") :: TextLabel?
			if scoreLabel then
				scoreLabel.Text = if entry then formatNumber(entry.score) else SPEC.EmptyText
			end
			if nameLabel then
				nameLabel.Visible = SPEC.ShowNames
				nameLabel.Text = ""
				if SPEC.ShowNames and entry then
					local userId = entry.userId
					task.spawn(function()
						local name = nameOf(userId)
						if nameLabel.Parent then
							nameLabel.Text = name
						end
					end)
				end
			end
			local mine = entry ~= nil and entry.userId == player.UserId
			if mine then
				meInTop = true
			end
			row.BackgroundColor3 = Color3.new(1, 1, 1)
			row.BackgroundTransparency = if r % 2 == 0 then 0.93 else 1
			setGlow(row, mine) -- 光らせるときは帯の色を上書きする
		end
	end
	-- 下の段：その期間の自分のベスト（上位に入っていなくても出す）
	local me = g:FindFirstChild("Me") :: Frame?
	if me then
		local score = me:FindFirstChild("Score") :: TextLabel?
		local myScore = if data then data.myScore else nil
		if score then
			score.Text = if myScore then formatNumber(myScore) else SPEC.EmptyText
		end
		me.BackgroundColor3 = SPEC.TabColor
		me.BackgroundTransparency = 0.3
		setGlow(me, myScore ~= nil and not meInTop) -- 上位に入っていないときは、自分の欄を光らせる
	end
	local empty = list:FindFirstChild("Empty") :: TextLabel?
	if empty then
		empty.Visible = #entries == 0
	end
end

local REFRESH_DELAY = 0.35 -- 秒。続けて呼ばれたら1回にまとめる（サーバーは短い間隔の問い合わせに答えないため）

-- 今のステージ・期間の中身をサーバーから読む（待たない。古い問い合わせの答えは捨てる。答えがなければ1回だけやり直す）
function ScoreBoardUI.refresh()
	if not getBoard or not gui then
		return
	end
	requestToken += 1
	local token = requestToken
	task.delay(REFRESH_DELAY, function()
		local remote = getBoard
		if token ~= requestToken or not remote then
			return
		end
		local stageId = Config.Stages[stageIndex].Id
		local period = PERIODS[periodIndex]
		for attempt = 1, 2 do
			local ok, result = pcall(function()
				return remote:InvokeServer(stageId, period)
			end)
			if token ~= requestToken then
				return
			end
			if ok and typeof(result) == "table" and typeof((result :: any).entries) == "table" then
				render(result :: Types.BoardData)
				return
			elseif not ok then
				warn(`[ScoreBoardUI] {result}`)
			end
			if attempt == 1 then
				task.wait(1)
			end
		end
	end)
end

local function selectStage(i: number)
	stageIndex = ((i - 1) % #Config.Stages) + 1
	paintTabs()
	ScoreBoardUI.refresh()
end

local function selectPeriod(i: number)
	periodIndex = ((i - 1) % #PERIODS) + 1
	paintTabs()
	ScoreBoardUI.refresh()
end

-- いま遊んでいるステージに合わせる（プロフィールが届いたとき）
function ScoreBoardUI.setStage(stageId: string)
	for i, stage in Config.Stages do
		if stage.Id == stageId and i ~= stageIndex then
			selectStage(i)
			return
		end
	end
end

-- 板に重ねる SurfaceGui を作る（PlayerGui に置くと、タブを押せる）
local function build(board: BasePart)
	local old = gui
	if old then
		old:Destroy()
	end
	stopGlow()
	local g = Instance.new("SurfaceGui")
	g.Name = "DSA_ScoreBoard"
	g.Adornee = board
	g.Face = Enum.NormalId.Front
	g.SizingMode = Enum.SurfaceGuiSizingMode.PixelsPerStud
	g.PixelsPerStud = SPEC.PixelsPerStud
	g.LightInfluence = 0
	g.ResetOnSpawn = false
	g.ZIndexBehavior = Enum.ZIndexBehavior.Sibling

	-- 上の段：ステージのタブ（左）・期間のタブ（右）
	local header = Instance.new("Frame")
	header.Name = "Header"
	header.BackgroundTransparency = 1
	header.Size = UDim2.fromScale(0.94, 0.1)
	header.Position = UDim2.fromScale(0.03, 0.025)
	header.Parent = g
	local tabW = 0.12
	for i, stage in Config.Stages do
		local tab = newTab(`Stage_{stage.Id}`, stage.Icon, header, function()
			selectStage(i)
		end)
		tab.Size = UDim2.fromScale(tabW, 1)
		tab.Position = UDim2.fromScale((i - 1) * (tabW + 0.015), 0)
	end
	local pw = 0.14
	for i, period in PERIODS do
		local tab = newTab(`Period_{period}`, Locale.get(PERIOD_TEXT[period] or "BoardDay"), header, function()
			selectPeriod(i)
		end)
		tab.Size = UDim2.fromScale(pw, 1)
		tab.AnchorPoint = Vector2.new(1, 0)
		tab.Position = UDim2.fromScale(1 - (#PERIODS - i) * (pw + 0.015), 0)
	end

	-- PC：キーの札（ステージのタブの列の右上に G、期間のタブの列の右上に T）
	if UserInputService.KeyboardEnabled then
		local stageCount = #Config.Stages
		local lastStage = header:FindFirstChild(`Stage_{Config.Stages[stageCount].Id}`) :: GuiObject?
		local lastPeriod = header:FindFirstChild(`Period_{PERIODS[#PERIODS]}`) :: GuiObject?
		if lastStage then
			keyBadge(lastStage, Config.Keys.BoardStage.Label)
		end
		if lastPeriod then
			keyBadge(lastPeriod, Config.Keys.BoardPeriod.Label)
		end
	end

	-- 見出し（ステージのタブと期間のタブの間）
	local title = newLabel("Title", `🏆 TOP {SPEC.TopCount}`, SPEC.TitleColor, header)
	title.Font = Enum.Font.GothamBlack
	title.Size = UDim2.fromScale(0.27, 1)
	title.Position = UDim2.fromScale(0.27, 0)

	-- 上位の行
	local list = Instance.new("Frame")
	list.Name = "List"
	list.BackgroundTransparency = 1
	list.Size = UDim2.fromScale(0.9, 0.72)
	list.Position = UDim2.fromScale(0.05, 0.145)
	list.Parent = g
	local rowH = 1 / SPEC.TopCount
	for r = 1, SPEC.TopCount do
		local row = Instance.new("Frame")
		row.Name = `Row{r}`
		row.BorderSizePixel = 0
		row.BackgroundColor3 = Color3.new(1, 1, 1)
		row.BackgroundTransparency = if r % 2 == 0 then 0.93 else 1
		row.Size = UDim2.new(1, 0, rowH, -4)
		row.Position = UDim2.fromScale(0, (r - 1) * rowH)
		row.Parent = list
		local corner = Instance.new("UICorner")
		corner.CornerRadius = UDim.new(0.2, 0)
		corner.Parent = row
		local rank = newLabel("Rank", `{r}`, if r <= 3 then SPEC.TitleColor else SPEC.TextColor, row)
		rank:SetAttribute("Top3", r <= 3)
		rank.Size = UDim2.fromScale(0.12, 0.9)
		rank.Position = UDim2.fromScale(0.02, 0.05)
		rank.TextXAlignment = Enum.TextXAlignment.Left
		-- ユーザー名：あとで出せるように列は作っておく（今は ShowNames = false で出さない）
		local name = newLabel("PlayerName", "", SPEC.TextColor, row)
		name.Size = UDim2.fromScale(0.42, 0.7)
		name.Position = UDim2.fromScale(0.15, 0.15)
		name.TextXAlignment = Enum.TextXAlignment.Left
		name.Visible = SPEC.ShowNames
		local score = newLabel("Score", SPEC.EmptyText, SPEC.TextColor, row)
		score.Size = UDim2.fromScale(if SPEC.ShowNames then 0.38 else 0.6, 0.9)
		score.AnchorPoint = Vector2.new(1, 0)
		score.Position = UDim2.fromScale(0.97, 0.05)
		score.TextXAlignment = Enum.TextXAlignment.Right
		score.Font = Enum.Font.Code -- 等幅（桁がそろう）
	end
	local empty = newLabel("Empty", Locale.get("BoardNoScore"), SPEC.SubTextColor, list)
	empty.Size = UDim2.fromScale(0.8, 0.12)
	empty.Position = UDim2.fromScale(0.1, 0.44)
	empty.Visible = false

	-- 下の段：自分のベスト
	local me = Instance.new("Frame")
	me.Name = "Me"
	me.BorderSizePixel = 0
	me.BackgroundColor3 = SPEC.TabColor
	me.BackgroundTransparency = 0.3
	me.Size = UDim2.fromScale(0.9, 0.09)
	me.Position = UDim2.fromScale(0.05, 0.885)
	me.Parent = g
	local meCorner = Instance.new("UICorner")
	meCorner.CornerRadius = UDim.new(0.25, 0)
	meCorner.Parent = me
	local meLabel = newLabel("Label", `⭐ {Locale.get("BoardYou")}`, SPEC.TextColor, me)
	meLabel.Size = UDim2.fromScale(0.4, 0.75)
	meLabel.Position = UDim2.fromScale(0.03, 0.125)
	meLabel.TextXAlignment = Enum.TextXAlignment.Left
	local meScore = newLabel("Score", SPEC.EmptyText, SPEC.TextColor, me)
	meScore.Size = UDim2.fromScale(0.55, 0.75)
	meScore.AnchorPoint = Vector2.new(1, 0)
	meScore.Position = UDim2.fromScale(0.97, 0.125)
	meScore.TextXAlignment = Enum.TextXAlignment.Right
	meScore.Font = Enum.Font.Code

	g.Parent = player:WaitForChild("PlayerGui")
	gui = g
	paintTabs()
	ScoreBoardUI.refresh()
end

local function onBoard(board: Instance)
	if board:IsA("BasePart") and ArenaClient.isMine(board) then
		build(board)
	end
end

-- キャラクターが自分の板の近くにいるか（G／T キーを受け付ける）
local function isNearBoard(): boolean
	local g = gui
	local board = if g then g.Adornee else nil
	local character = player.Character
	local root = if character then character:FindFirstChild("HumanoidRootPart") else nil
	if not board or not root or not root:IsA("BasePart") or not board:IsA("BasePart") then
		return false
	end
	return (root.Position - board.Position).Magnitude <= SPEC.KeyDistance
end

function ScoreBoardUI.init()
	local remotes = ReplicatedStorage:WaitForChild("Remotes")
	getBoard = remotes:WaitForChild(Config.RemoteNames.GetBoard) :: RemoteFunction
	local changed = remotes:WaitForChild(Config.RemoteNames.BoardChanged) :: RemoteEvent
	changed.OnClientEvent:Connect(function(stageId: unknown)
		if stageId == Config.Stages[stageIndex].Id then
			ScoreBoardUI.refresh()
		end
	end)

	-- アリーナはステージを切り替えると作り直されるので、新しい板が来るたびに重ね直す
	CollectionService:GetInstanceAddedSignal(Config.Tags.ScoreBoard):Connect(function(board: Instance)
		task.defer(onBoard, board)
	end)
	for _, board in CollectionService:GetTagged(Config.Tags.ScoreBoard) do
		onBoard(board)
	end

	-- PC：板の近く（KeyDistance 以内）で G／T（キーは板のタブの札に出す。ProximityPrompt の窓は重なって見にくかったので使わない）
	UserInputService.InputBegan:Connect(function(input: InputObject, processed: boolean)
		if processed or UserInputService:GetFocusedTextBox() ~= nil or not isNearBoard() then
			return
		end
		if input.KeyCode == Config.Keys.BoardStage.Key then
			selectStage(stageIndex + 1)
		elseif input.KeyCode == Config.Keys.BoardPeriod.Key then
			selectPeriod(periodIndex + 1)
		end
	end)

	-- 日付が変わったときなどのために、ときどき読み直す
	task.spawn(function()
		while true do
			task.wait(SPEC.RefreshInterval)
			ScoreBoardUI.refresh()
		end
	end)
end

return ScoreBoardUI
