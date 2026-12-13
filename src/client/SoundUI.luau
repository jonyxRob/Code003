--!strict
-- 音量パネル（左上の 🔊 ボタン・M キーで開く／閉じる）
-- ・🎵 BGM と 🔊 効果音を、それぞれ 0〜Config.Audio.Levels の段階で [−]/[+] で変える。ミュートで全部消す
-- ・PC：開いている間は 1/2 で BGM、3/4 で効果音を下げる／上げる、0 でミュート（Config.Keys）
-- ・変えた値は SoundController に反映し、onChanged で知らせる（init が少し待ってサーバーへ送り、保存する）

local ReplicatedStorage = game:GetService("ReplicatedStorage")
local UserInputService = game:GetService("UserInputService")

local Shared = ReplicatedStorage:WaitForChild("Shared")
local Config = require(Shared:WaitForChild("Config"))

local Locale = require(script.Parent.Locale)
local SoundController = require(script.Parent.SoundController)
local StageUI = require(script.Parent.StageUI)

local SoundUI = {}

local P = Config.UI.SoundPanel
local COLORS = Config.UI.Colors.Window -- 音量の窓（クリーム色の背景）の上の文字色

type Row = { bars: { Frame }, value: TextLabel }

local panel: Frame? = nil
local anchorButton: GuiObject? = nil
local bgmRow: Row? = nil
local seRow: Row? = nil
local muteButton: TextButton? = nil
local onChanged: () -> () = function() end

local function addCorner(inst: Instance, radius: UDim)
	local corner = Instance.new("UICorner")
	corner.CornerRadius = radius
	corner.Parent = inst
end

local function newLabel(name: string, text: string, parent: Instance): TextLabel
	local label = Instance.new("TextLabel")
	label.Name = name
	label.BackgroundTransparency = 1
	label.Text = text
	label.TextColor3 = COLORS.Text
	label.TextScaled = true
	label.Font = Enum.Font.GothamBold
	label.Parent = parent
	return label
end

local function newButton(name: string, text: string, parent: Instance): TextButton
	local b = Instance.new("TextButton")
	b.Name = name
	b.Text = text
	b.TextScaled = true
	b.Font = Enum.Font.GothamBlack
	b.TextColor3 = COLORS.Text
	b.BackgroundColor3 = P.ButtonColor
	addCorner(b, UDim.new(0, 8))
	b.Parent = parent
	return b
end

-- 見た目を今の値に合わせる
local function refresh()
	local bgm, se = SoundController.getLevels()
	local muted = SoundController.isMuted()
	for _, pair in { { bgmRow, bgm }, { seRow, se } } do
		local row = pair[1] :: Row?
		local level = pair[2] :: number
		if row then
			for i, bar in row.bars do
				bar.BackgroundColor3 = if i <= level and not muted then P.BarOnColor else P.BarOffColor
			end
			row.value.Text = tostring(level)
		end
	end
	local mb = muteButton
	if mb then
		mb.BackgroundColor3 = if muted then P.MuteOnColor else P.ButtonColor
		mb.Text = `{if muted then "🔇" else "🔊"} {Locale.get("SoundMute")}`
	end
end

local function changeLevel(dBgm: number, dSe: number)
	local bgm, se = SoundController.getLevels()
	SoundController.setLevels(bgm + dBgm, se + dSe)
	if SoundController.isMuted() then
		SoundController.setMuted(false) -- 音量を変えたらミュートは解く（変えた音が聞こえるように）
	end
	refresh()
	onChanged()
end

local function toggleMute()
	SoundController.setMuted(not SoundController.isMuted())
	refresh()
	onChanged()
end

-- 1行：アイコンと名前・[−]・段階のバー・[+]・数字
local function newRow(name: string, title: string, y: number, onDown: () -> (), onUp: () -> (), downKey: string, upKey: string): Row
	local p = panel :: Frame
	local h = P.RowHeight
	local row = Instance.new("Frame")
	row.Name = name
	row.BackgroundTransparency = 1
	row.Size = UDim2.new(1, -2 * P.Gap, 0, h)
	row.Position = UDim2.fromOffset(P.Gap, y)
	row.Parent = p

	local label = newLabel("Title", title, row)
	label.Size = UDim2.fromOffset(80, h * 0.6)
	label.Position = UDim2.fromOffset(0, h * 0.2)
	label.TextXAlignment = Enum.TextXAlignment.Left

	local down = newButton("Down", "−", row)
	down.Size = UDim2.fromOffset(h, h)
	down.Position = UDim2.fromOffset(84, 0)
	down.Activated:Connect(onDown)
	StageUI.keyBadge(down, downKey)

	local levels = Config.Audio.Levels
	local barsX = 84 + h + 6
	local barsW = P.Width - 2 * P.Gap - barsX - h - 6 - 26
	local bars: { Frame } = {}
	local bw = barsW / levels
	for i = 1, levels do
		local bar = Instance.new("Frame")
		bar.Name = `Bar{i}`
		bar.BorderSizePixel = 0
		bar.Size = UDim2.fromOffset(math.max(2, bw - 2), h * (0.3 + 0.5 * i / levels))
		bar.AnchorPoint = Vector2.new(0, 1)
		bar.Position = UDim2.fromOffset(barsX + (i - 1) * bw, h * 0.9)
		bar.Parent = row
		table.insert(bars, bar)
	end

	local up = newButton("Up", "+", row)
	up.Size = UDim2.fromOffset(h, h)
	up.Position = UDim2.fromOffset(barsX + barsW + 6, 0)
	up.Activated:Connect(onUp)
	StageUI.keyBadge(up, upKey)

	local value = newLabel("Value", "", row)
	value.Size = UDim2.fromOffset(24, h * 0.6)
	value.Position = UDim2.fromOffset(barsX + barsW + 6 + h + 2, h * 0.2)
	value.TextColor3 = P.BarOnColor
	return { bars = bars, value = value }
end

function SoundUI.isOpen(): boolean
	local p = panel
	return p ~= nil and p.Visible
end

-- 🔊 ボタンのすぐ下に開く（ボタンの位置はプレイ中に左へ詰まるので、開くたびに合わせる）
function SoundUI.open()
	local p = panel
	local a = anchorButton
	if not p or not a then
		return
	end
	StageUI.closePanels() -- ステージ選択・図鑑とは同時に開かない（数字キーがぶつからないように）
	local parent = p.Parent :: GuiObject?
	local origin = if parent and parent:IsA("GuiObject") then parent.AbsolutePosition else Vector2.zero
	local pos = a.AbsolutePosition - origin
	p.Position = UDim2.fromOffset(pos.X, pos.Y + a.AbsoluteSize.Y + P.OffsetY)
	refresh()
	p.Visible = true
end

function SoundUI.close(): boolean
	local p = panel
	if p and p.Visible then
		p.Visible = false
		return true
	end
	return false
end

function SoundUI.toggle()
	if SoundUI.isOpen() then
		SoundUI.close()
	else
		SoundUI.open()
	end
end

-- 保存してあった値をそのまま反映する（プロフィールから。onChanged は呼ばない）
function SoundUI.apply(bgm: number, se: number, muted: boolean)
	SoundController.setLevels(bgm, se)
	SoundController.setMuted(muted)
	refresh()
end

-- 画面の大きさに合わせる（UIController.applyLayout から）
function SoundUI.setScale(scale: number)
	local p = panel
	if p then
		local s = p:FindFirstChildOfClass("UIScale")
		if s then
			s.Scale = scale
		end
	end
end

function SoundUI.init(screenGui: ScreenGui, anchor: GuiObject, changed: () -> ())
	anchorButton = anchor
	onChanged = changed

	local h = P.RowHeight
	local p = Instance.new("Frame")
	p.Name = "SoundPanel"
	p.BackgroundColor3 = P.BackColor
	p.BackgroundTransparency = P.BackTransparency
	p.Size = UDim2.fromOffset(P.Width, 3 * h + 4 * P.Gap)
	p.Active = true -- 後ろの画面にクリックを通さない
	p.Visible = false
	p.ZIndex = 5
	addCorner(p, UDim.new(0, 12))
	StageUI.border(p)
	local scale = Instance.new("UIScale")
	scale.Parent = p
	p.Parent = screenGui
	panel = p

	local K = Config.Keys
	bgmRow = newRow("Bgm", `🎵 {Locale.get("SoundBgm")}`, P.Gap, function()
		changeLevel(-1, 0)
	end, function()
		changeLevel(1, 0)
	end, K.BgmDown.Label, K.BgmUp.Label)
	seRow = newRow("Se", `🔊 {Locale.get("SoundSe")}`, 2 * P.Gap + h, function()
		changeLevel(0, -1)
	end, function()
		changeLevel(0, 1)
	end, K.SeDown.Label, K.SeUp.Label)

	local mb = newButton("Mute", "", p)
	mb.Size = UDim2.new(1, -2 * P.Gap, 0, h)
	mb.Position = UDim2.fromOffset(P.Gap, 3 * P.Gap + 2 * h)
	mb.Activated:Connect(toggleMute)
	StageUI.keyBadge(mb, K.MuteToggle.Label)
	muteButton = mb

	-- PC：開いている間だけ数字キーで変える
	UserInputService.InputBegan:Connect(function(input: InputObject, processed: boolean)
		if processed or not SoundUI.isOpen() or StageUI.isPanelOpen() then
			return
		end
		local key = input.KeyCode
		if key == K.BgmDown.Key then
			changeLevel(-1, 0)
		elseif key == K.BgmUp.Key then
			changeLevel(1, 0)
		elseif key == K.SeDown.Key then
			changeLevel(0, -1)
		elseif key == K.SeUp.Key then
			changeLevel(0, 1)
		elseif key == K.MuteToggle.Key then
			toggleMute()
		end
	end)

	refresh()
end

return SoundUI
