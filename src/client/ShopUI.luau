--!strict
-- ショップの画面（中身は後で決める。今は「準備中」だけ）
-- フィールドのショップの前で ProximityPrompt（PC は Config.Keys.Shop）を押すと開く。✖・X キー・外側を押すと閉じる
-- 自分のアリーナのショップだけに反応する

local CollectionService = game:GetService("CollectionService")
local ProximityPromptService = game:GetService("ProximityPromptService")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Shared = ReplicatedStorage:WaitForChild("Shared")
local Config = require(Shared:WaitForChild("Config"))

local ArenaClient = require(script.Parent.ArenaClient)
local Locale = require(script.Parent.Locale)
local StageUI = require(script.Parent.StageUI)

local ShopUI = {}

local COLORS = Config.UI.Colors

local overlay: TextButton? = nil

local function addCorner(inst: Instance, radius: UDim)
	local corner = Instance.new("UICorner")
	corner.CornerRadius = radius
	corner.Parent = inst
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

function ShopUI.isOpen(): boolean
	local o = overlay
	return o ~= nil and o.Visible
end

function ShopUI.open()
	local o = overlay
	if o then
		StageUI.closePanels()
		o.Visible = true
	end
end

function ShopUI.close(): boolean
	local o = overlay
	if o and o.Visible then
		o.Visible = false
		return true
	end
	return false
end

-- 画面の大きさに合わせる（UIController.applyLayout から）
function ShopUI.setScale(scale: number)
	local o = overlay
	local panel = if o then o:FindFirstChild("Panel") else nil
	local s = if panel then panel:FindFirstChildOfClass("UIScale") else nil
	if s then
		s.Scale = scale
	end
end

function ShopUI.init(screenGui: ScreenGui)
	-- 画面全体を覆う半透明の幕（押すと閉じる）と、中央のパネル
	local o = Instance.new("TextButton")
	o.Name = "ShopOverlay"
	o.Text = ""
	o.AutoButtonColor = false
	o.BackgroundColor3 = Color3.new(0, 0, 0)
	o.BackgroundTransparency = 0.5
	o.Size = UDim2.fromScale(1, 1)
	o.ZIndex = 20
	o.Visible = false
	o.Activated:Connect(function()
		ShopUI.close()
	end)

	local panel = Instance.new("TextButton") -- 押しても閉じない（幕にクリックを通さない）
	panel.Name = "Panel"
	panel.Text = ""
	panel.AutoButtonColor = false
	panel.AnchorPoint = Vector2.new(0.5, 0.5)
	panel.Position = UDim2.fromScale(0.5, 0.5)
	panel.Size = UDim2.fromOffset(420, 240)
	panel.BackgroundColor3 = COLORS.Window.Back
	panel.ZIndex = 21
	addCorner(panel, UDim.new(0, 16))
	StageUI.border(panel)
	local scale = Instance.new("UIScale")
	scale.Parent = panel
	panel.Parent = o

	local title = newLabel("Title", `🛒 {Locale.get("ShopTitle")}`, COLORS.Window.Best, panel)
	title.Font = Enum.Font.GothamBlack
	title.Size = UDim2.new(1, -80, 0, 48)
	title.Position = UDim2.fromOffset(20, 16)
	title.TextXAlignment = Enum.TextXAlignment.Left
	title.ZIndex = 22

	local body = newLabel("Body", Locale.get("ShopComingSoon"), COLORS.Window.Text, panel)
	body.Size = UDim2.new(1, -40, 0, 40)
	body.Position = UDim2.fromOffset(20, 110)
	body.ZIndex = 22

	local close = Instance.new("TextButton")
	close.Name = "Close"
	close.Text = "✖"
	close.TextScaled = true
	close.TextColor3 = COLORS.Text
	close.BackgroundColor3 = Color3.fromRGB(70, 80, 100)
	close.Size = UDim2.fromOffset(44, 44)
	close.AnchorPoint = Vector2.new(1, 0)
	close.Position = UDim2.new(1, -14, 0, 14)
	close.ZIndex = 22
	addCorner(close, UDim.new(0.5, 0))
	close.Activated:Connect(function()
		ShopUI.close()
	end)
	StageUI.keyBadge(close, Config.Keys.Cancel.Label)
	close.Parent = panel

	o.Parent = screenGui
	overlay = o

	-- 自分のアリーナのショップの ProximityPrompt だけ
	ProximityPromptService.PromptTriggered:Connect(function(prompt: ProximityPrompt)
		if CollectionService:HasTag(prompt, Config.Tags.ShopPrompt) and ArenaClient.isMine(prompt) then
			ShopUI.open()
		end
	end)
	-- 他の人のアリーナのショップの表示は出さない
	local function hideIfNotMine(prompt: Instance)
		if prompt:IsA("ProximityPrompt") and not ArenaClient.isMine(prompt) then
			prompt.Enabled = false
		end
	end
	for _, p in CollectionService:GetTagged(Config.Tags.ShopPrompt) do
		hideIfNotMine(p)
	end
	CollectionService:GetInstanceAddedSignal(Config.Tags.ShopPrompt):Connect(function(p: Instance)
		task.defer(hideIfNotMine, p)
	end)
end

return ShopUI
