--!strict
-- フィールドのスコア表の窓口（サーバー）。板の中身は各クライアントが自分の画面で描く（自分の行を光らせるため）
-- ・GetBoard（RemoteFunction）：ステージ・期間（日・週・月・全期間）を受け取り、上位 TopCount 人と自分のその期間のベストを返す
-- ・だれかのスコアが入ったら BoardChanged（ステージ ID）を全員に送り、読み直させる
-- ・ユーザー名はここでは送らない（UserId だけ。名前を出すかはクライアントの Config.FieldProps.ScoreBoard.ShowNames）

local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Shared = ReplicatedStorage:WaitForChild("Shared")
local Config = require(Shared:WaitForChild("Config"))
local Types = require(Shared:WaitForChild("Types"))

local RankingService = require(script.Parent.RankingService)

local ScoreBoard = {}

local SPEC = Config.FieldProps.ScoreBoard
local MIN_INTERVAL = 0.2 -- 秒（1人あたりの問い合わせの最短間隔。短すぎる問い合わせには答えない）

local lastCall: { [Player]: number } = {}

local function isStage(stageId: unknown): boolean
	for _, stage in Config.Stages do
		if stage.Id == stageId then
			return true
		end
	end
	return false
end

function ScoreBoard.init(remotes: Types.Remotes)
	remotes.GetBoard.OnServerInvoke = function(player: Player, stageId: unknown, period: unknown): Types.BoardData?
		if typeof(stageId) ~= "string" or typeof(period) ~= "string" or not isStage(stageId) or not RankingService.isPeriod(period) then
			return nil
		end
		local now = os.clock()
		local last = lastCall[player]
		if last and now - last < MIN_INTERVAL then
			return nil
		end
		lastCall[player] = now
		local ok, data = pcall(RankingService.getBoard, player, stageId, period, SPEC.TopCount)
		if not ok then
			warn(`[ScoreBoard] {stageId} {period}: {data}`)
			return nil
		end
		return data
	end
	RankingService.onChanged = function(stageId: string)
		remotes.BoardChanged:FireAllClients(stageId)
	end
	game:GetService("Players").PlayerRemoving:Connect(function(player: Player)
		lastCall[player] = nil
	end)
end

return ScoreBoard
