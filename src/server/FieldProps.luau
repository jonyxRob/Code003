--!strict
-- フィールドの小物：スコア表（各ステージの上位 10 位）とショップ（中身は後で決める）
-- ・発射位置の範囲とアリーナの反射壁より外側（Config.FieldProps）に置き、照準と歩く道の邪魔をしない
-- ・どちらもフィールドの中ほど（Config.FieldProps.Face）へ正面を向ける
-- ・スコア表の文字はサーバーの ScoreBoard が書く（ここでは枠と空の行を作る）。ショップの画面はクライアント（ShopUI）

local CollectionService = game:GetService("CollectionService")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Shared = ReplicatedStorage:WaitForChild("Shared")
local Config = require(Shared:WaitForChild("Config"))

local FieldProps = {}

local FP = Config.FieldProps

local function newPart(name: string, size: Vector3, cframe: CFrame, color: Color3, parent: Instance, material: Enum.Material?): Part
	local part = Instance.new("Part")
	part.Name = name
	part.Size = size
	part.CFrame = cframe
	part.Color = color
	part.Material = material or Enum.Material.SmoothPlastic
	part.Anchored = true
	part.CanQuery = false -- 照準のレイや弾の判定に入れない
	part.CanTouch = false
	part.TopSurface = Enum.SurfaceType.Smooth
	part.BottomSurface = Enum.SurfaceType.Smooth
	part.Parent = parent
	return part
end

-- 床の上の pos（ローカル。Y は床面からの高さ）に、Face を向いた基準の CFrame
local function baseCFrame(pos: Vector3): CFrame
	local y = Config.FloorTopY
	local at = Vector3.new(pos.X, y, Config.LaunchLineZ + pos.Z)
	local face = Vector3.new(FP.Face.X, y, Config.LaunchLineZ + FP.Face.Z)
	return CFrame.lookAt(at, face)
end

local function newText(name: string, text: string, color: Color3, parent: Instance): TextLabel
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

-- スコア表：支柱2本の上に板。板の正面に SurfaceGui（ステージごとの列 × 10 行）
local function buildScoreBoard(parent: Instance)
	local spec = FP.ScoreBoard
	local model = Instance.new("Model")
	model.Name = "ScoreBoard"
	local base = baseCFrame(spec.Position)
	local size = spec.BoardSize
	local centerY = spec.Lift + size.Y / 2

	for _, side in { -1, 1 } do
		newPart(`Post{side}`, Vector3.new(1.2, spec.Lift + size.Y * 0.6, 1.2), base * CFrame.new(side * (size.X / 2 - 3), (spec.Lift + size.Y * 0.6) / 2, 1), spec.PostColor, model, Enum.Material.Metal)
	end
	local frame = newPart("Frame", size + Vector3.new(1.2, 1.2, 0), base * CFrame.new(0, centerY, 0.3), spec.FrameColor, model)
	frame.CanCollide = true
	local board = newPart("Board", size, base * CFrame.new(0, centerY, 0), spec.BoardColor, model)
	CollectionService:AddTag(board, Config.Tags.ScoreBoard)

	local gui = Instance.new("SurfaceGui")
	gui.Name = "Display"
	gui.Face = Enum.NormalId.Front
	gui.SizingMode = Enum.SurfaceGuiSizingMode.PixelsPerStud
	gui.PixelsPerStud = spec.PixelsPerStud
	gui.LightInfluence = 0
	gui.Parent = board

	local title = newText("Title", "🏆 TOP 10", spec.TitleColor, gui)
	title.Font = Enum.Font.GothamBlack
	title.Size = UDim2.fromScale(1, 0.12)
	title.Position = UDim2.fromScale(0, 0.02)

	local count = #Config.Stages
	local colW = 0.94 / count
	local rowH = 0.075
	for i, stage in Config.Stages do
		local col = Instance.new("Frame")
		col.Name = stage.Id
		col.BackgroundTransparency = 1
		col.Size = UDim2.fromScale(colW - 0.02, 0.84)
		col.Position = UDim2.fromScale(0.03 + (i - 1) * colW, 0.15)
		col.Parent = gui
		local header = newText("Header", stage.Icon, spec.TextColor, col)
		header.Size = UDim2.fromScale(1, 0.1)
		for r = 1, spec.TopCount do
			local row = Instance.new("Frame")
			row.Name = `Row{r}`
			row.BackgroundTransparency = if r % 2 == 0 then 0.92 else 1
			row.BackgroundColor3 = Color3.new(1, 1, 1)
			row.BorderSizePixel = 0
			row.Size = UDim2.fromScale(1, rowH)
			row.Position = UDim2.fromScale(0, 0.11 + (r - 1) * (rowH + 0.012))
			row.Parent = col
			-- ユーザー名は出さない（ユーザー指示）。順位とスコアだけ
			local rank = newText("Rank", `{r}`, if r <= 3 then spec.TitleColor else spec.TextColor, row)
			rank.Size = UDim2.fromScale(0.2, 0.9)
			rank.Position = UDim2.fromScale(0.02, 0.05)
			rank.TextXAlignment = Enum.TextXAlignment.Left
			local score = newText("Score", spec.EmptyText, spec.TextColor, row)
			score.Size = UDim2.fromScale(0.72, 0.85)
			score.Position = UDim2.fromScale(0.26, 0.075)
			score.TextXAlignment = Enum.TextXAlignment.Right
			score.Font = Enum.Font.Code -- 等幅（桁がそろう）
		end
	end
	model.Parent = parent
end

-- ショップ：カウンター・奥の壁・柱4本・縞の日よけ・看板。カウンターに ProximityPrompt（キーは Config.Keys.Shop）
local function buildShop(parent: Instance)
	local spec = FP.Shop
	local model = Instance.new("Model")
	model.Name = "Shop"
	local base = baseCFrame(spec.Position)
	local w, d = spec.Width, spec.Depth

	-- 床板
	newPart("Floor", Vector3.new(w + 2, 0.4, d + 2), base * CFrame.new(0, 0.2, d / 2), spec.WoodColor, model, Enum.Material.WoodPlanks)
	-- 奥の壁（正面の反対側）
	local back = newPart("BackWall", Vector3.new(w, spec.RoofHeight, 1), base * CFrame.new(0, spec.RoofHeight / 2, d), spec.WoodColor, model, Enum.Material.WoodPlanks)
	back.CanCollide = true
	-- 柱
	for _, sx in { -1, 1 } do
		for _, sz in { 0, 1 } do
			local post = newPart(`Post{sx}{sz}`, Vector3.new(1, spec.RoofHeight, 1), base * CFrame.new(sx * (w / 2 - 0.5), spec.RoofHeight / 2, sz * d), spec.WoodColor, model, Enum.Material.Wood)
			post.CanCollide = true
		end
	end
	-- カウンター（正面）
	local counter = newPart("Counter", Vector3.new(w - 2, spec.CounterHeight, 2.4), base * CFrame.new(0, spec.CounterHeight / 2, 1.2), spec.CounterColor, model, Enum.Material.Wood)
	counter.CanCollide = true
	-- 日よけ（手前へ下がる縞）
	local stripes = 8
	local sw = (w + 2) / stripes
	for i = 1, stripes do
		local x = -(w + 2) / 2 + (i - 0.5) * sw
		local awning = newPart(`Awning{i}`, Vector3.new(sw, 0.4, d + 3), base * CFrame.new(x, spec.RoofHeight + 0.6, d / 2 - 1) * CFrame.Angles(math.rad(-12), 0, 0), spec.AwningColors[(i % 2) + 1], model, Enum.Material.Fabric)
		awning.CanCollide = false
	end
	-- 看板（日よけの上）
	local sign = newPart("Sign", Vector3.new(w * 0.7, 3.2, 0.6), base * CFrame.new(0, spec.RoofHeight + 3.4, d / 2 - 3), spec.SignColor, model)
	local gui = Instance.new("SurfaceGui")
	gui.Face = Enum.NormalId.Front
	gui.SizingMode = Enum.SurfaceGuiSizingMode.PixelsPerStud
	gui.PixelsPerStud = 40
	gui.LightInfluence = 0
	gui.Parent = sign
	local text = newText("Text", spec.SignText, Config.FieldProps.ScoreBoard.TitleColor, gui)
	text.Font = Enum.Font.GothamBlack
	text.Size = UDim2.fromScale(1, 1)

	local prompt = Instance.new("ProximityPrompt")
	prompt.Name = "ShopPrompt"
	prompt.ActionText = "🛒"
	prompt.ObjectText = "SHOP"
	prompt.KeyboardKeyCode = Config.Keys.Shop.Key
	prompt.MaxActivationDistance = spec.PromptDistance
	prompt.RequiresLineOfSight = false
	prompt.HoldDuration = 0
	prompt.Parent = counter
	CollectionService:AddTag(prompt, Config.Tags.ShopPrompt)

	model.Parent = parent
end

-- フィールドを作るとき（StageBuilder.buildField）に呼ぶ
function FieldProps.build(arena: Instance)
	local folder = Instance.new("Folder")
	folder.Name = "FieldProps"
	buildScoreBoard(folder)
	buildShop(folder)
	folder.Parent = arena
end

return FieldProps
