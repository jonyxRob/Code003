--!strict
-- フィールドのスコア表（FieldProps が作る板）に、各ステージの上位 10 位のスコアを書く（ユーザー名は出さない）
-- ・RefreshInterval ごとと、自己ベストが更新されたとき（RankingService.onChanged）と、参加したときに書き直す
-- ・順位表は RankingService.getTop（DataStore の順位表とこのサーバーの記録を合わせたもの）
-- ・新しく作られたアリーナの板（タグ ScoreBoard）には、最後に読んだ内容をすぐ書く

local CollectionService = game:GetService("CollectionService")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Shared = ReplicatedStorage:WaitForChild("Shared")
local Config = require(Shared:WaitForChild("Config"))

local RankingService = require(script.Parent.RankingService)

local ScoreBoard = {}

local SPEC = Config.FieldProps.ScoreBoard

type Entry = { score: number } -- ユーザー名は出さない

local latest: { [string]: { Entry } } = {} -- ステージ ID → 上位
local pending = false

local function formatNumber(n: number): string
	local s = tostring(math.floor(n))
	local formatted = s:reverse():gsub("(%d%d%d)", "%1,"):reverse()
	if formatted:sub(1, 1) == "," then
		formatted = formatted:sub(2)
	end
	return formatted
end

-- 1枚の板に書く
local function fill(board: Instance)
	local gui = board:FindFirstChild("Display")
	if not gui then
		return
	end
	for _, stage in Config.Stages do
		local col = gui:FindFirstChild(stage.Id)
		local list = latest[stage.Id] or {}
		if col then
			for r = 1, SPEC.TopCount do
				local row = col:FindFirstChild(`Row{r}`)
				if row then
					local entry = list[r]
					local score = row:FindFirstChild("Score")
					if score and score:IsA("TextLabel") then
						score.Text = if entry then formatNumber(entry.score) else SPEC.EmptyText
					end
				end
			end
		end
	end
end

local function fillAll()
	for _, board in CollectionService:GetTagged(Config.Tags.ScoreBoard) do
		fill(board)
	end
end

-- 順位表を読み直して、すべての板に書く（待つ）
function ScoreBoard.refresh()
	for _, stage in Config.Stages do
		local ok, top = pcall(RankingService.getTop, stage.Id, SPEC.TopCount)
		if ok then
			latest[stage.Id] = top
		else
			warn(`[ScoreBoard] {stage.Id}: {top}`)
		end
	end
	fillAll()
end

-- 少し後にまとめて書き直す（続けて呼ばれても1回にする。待たない）
function ScoreBoard.refreshSoon()
	if pending then
		return
	end
	pending = true
	task.delay(0.5, function()
		pending = false
		ScoreBoard.refresh()
	end)
end

function ScoreBoard.init()
	CollectionService:GetInstanceAddedSignal(Config.Tags.ScoreBoard):Connect(function(board: Instance)
		task.defer(fill, board) -- 中身（SurfaceGui）がそろってから
	end)
	RankingService.onChanged = function(_stageId: string)
		ScoreBoard.refreshSoon()
	end
	task.spawn(function()
		while true do
			ScoreBoard.refresh()
			task.wait(SPEC.RefreshInterval)
		end
	end)
end

return ScoreBoard
