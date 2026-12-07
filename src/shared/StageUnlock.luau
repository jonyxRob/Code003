--!strict
-- ステージの解放判定（サーバー・クライアント共通）。
-- 解放条件は Config.Stages[].UnlockRequirements（{ StageId, MinScore } の配列）に書く。すべて満たせば解放。
-- 条件が空のステージは最初から解放。新しいステージは Config.Stages に足して条件を書くだけで自動的に対応する。

local RunService = game:GetService("RunService")

local Config = require(script.Parent.Config)
local Types = require(script.Parent.Types)

local StageUnlock = {}

-- ステージの定義を返す（なければ nil）
function StageUnlock.getDef(stageId: string, stages: { Types.StageDef }?): Types.StageDef?
	for _, stage in stages or Config.Stages do
		if stage.Id == stageId then
			return stage
		end
	end
	return nil
end

-- stages は省略すると Config.Stages（テストで別の一覧を渡せるようにしてある）
-- 条件ごとの進み具合（ステージ選択カードの「🏛 420,000 / 500,000」表示に使う）
function StageUnlock.progress(stageId: string, bestScores: { [string]: number }, stages: { Types.StageDef }?): { Types.UnlockProgress }
	local result: { Types.UnlockProgress } = {}
	local def = StageUnlock.getDef(stageId, stages)
	if not def then
		return result
	end
	for _, req in def.UnlockRequirements do
		local score = bestScores[req.StageId] or 0
		table.insert(result, { stageId = req.StageId, score = score, minScore = req.MinScore, met = score >= req.MinScore })
	end
	return result
end

-- 自己ベスト（ステージ ID → 点数）が、そのステージの解放条件をすべて満たしているか。未知のステージは false
function StageUnlock.isUnlocked(stageId: string, bestScores: { [string]: number }, stages: { Types.StageDef }?): boolean
	local def = StageUnlock.getDef(stageId, stages)
	if not def then
		return false
	end
	if stages == nil and Config.DebugUnlockAllStages and RunService:IsStudio() then
		return true -- デバッグ：Studio のときだけ全ステージを解放
	end
	for _, p in StageUnlock.progress(stageId, bestScores, stages) do
		if not p.met then
			return false
		end
	end
	return true
end

-- 自己ベストが before から after に変わって、新しく解放されたステージの ID（表示順）
function StageUnlock.newlyUnlocked(before: { [string]: number }, after: { [string]: number }, stages: { Types.StageDef }?): { string }
	local result: { string } = {}
	for _, stage in stages or Config.Stages do
		if not StageUnlock.isUnlocked(stage.Id, before, stages) and StageUnlock.isUnlocked(stage.Id, after, stages) then
			table.insert(result, stage.Id)
		end
	end
	return result
end

return StageUnlock
