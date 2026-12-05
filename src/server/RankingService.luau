--!strict
-- Phase 9：ステージ別ランキング（設計書 7章）
-- ・自己ベスト（3発中のベストショット）だけを記録する。ステージごとに別の OrderedDataStore（キーは UserId）
-- ・「TOP ◯%」は、スコア帯ごとの人数（ヒストグラム。ステージごとに1キー）から近似する
-- ・上位 TopCount 人は具体的な順位を出す（同点は同順位）。参加者が少ないうちは「順位／参加者数」
-- DataStore が使えないとき（Studio で API が無効など）は、順位なしで動き続ける

local DataStoreService = game:GetService("DataStoreService")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Shared = ReplicatedStorage:WaitForChild("Shared")
local Config = require(Shared:WaitForChild("Config"))
local Types = require(Shared:WaitForChild("Types"))

type RankInfo = Types.RankInfo
type Histogram = { counts: { [string]: number }, total: number }
type StageCache = {
	fetchedAt: number, -- os.clock（0 なら読み直しが必要）
	top: { { userId: number, score: number } }, -- 上位（スコアの降順）
	histogram: Histogram,
	fetching: boolean,
}

local R = Config.Ranking
local RankingService = {}

local caches: { [string]: StageCache } = {}
RankingService.onChanged = nil :: ((stageId: string) -> ())? -- 自己ベストが更新されたら呼ぶ（ScoreBoard が設定する）
local warned = false

local function warnOnce(message: string)
	if not warned then
		warned = true
		warn(`[Ranking] {message} (ranking is disabled until DataStore works)`)
	end
end

local function orderedStore(stageId: string): OrderedDataStore?
	local ok, result = pcall(function()
		return DataStoreService:GetOrderedDataStore(R.OrderedStorePrefix .. stageId)
	end)
	if not ok then
		warnOnce(tostring(result))
		return nil
	end
	return result
end

local function histogramStore(): DataStore?
	local ok, result = pcall(function()
		return DataStoreService:GetDataStore(R.HistogramStore)
	end)
	if not ok then
		warnOnce(tostring(result))
		return nil
	end
	return result
end

-- スコア → 帯の番号（1 から。BandEdges[i] 以上 BandEdges[i+1] 未満）
local function bandOf(score: number): number
	local index = 1
	for i, edge in R.BandEdges do
		if score >= edge then
			index = i
		end
	end
	return index
end

local function readHistogram(raw: unknown): Histogram
	local histogram: Histogram = { counts = {}, total = 0 }
	if typeof(raw) == "table" and typeof((raw :: any).counts) == "table" then
		for key, value in (raw :: any).counts do
			if typeof(key) == "string" and typeof(value) == "number" and value > 0 then
				histogram.counts[key] = math.floor(value)
				histogram.total += math.floor(value)
			end
		end
	end
	return histogram
end

local function getCache(stageId: string): StageCache
	local cache = caches[stageId]
	if not cache then
		cache = { fetchedAt = 0, top = {}, histogram = { counts = {}, total = 0 }, fetching = false }
		caches[stageId] = cache
	end
	return cache
end

-- 順位表（上位）とヒストグラムを読み直す（CacheTime 以内なら読み直さない）
local function refresh(stageId: string)
	local cache = getCache(stageId)
	if cache.fetching then
		while cache.fetching do
			task.wait(0.1)
		end
		return
	end
	if cache.fetchedAt > 0 and os.clock() - cache.fetchedAt < R.CacheTime then
		return
	end
	cache.fetching = true
	local ordered = orderedStore(stageId)
	if ordered then
		local ok, result = pcall(function()
			return ordered:GetSortedAsync(false, R.TopCount)
		end)
		if ok then
			local top = {}
			for _, entry in (result :: DataStorePages):GetCurrentPage() do
				local userId = tonumber(entry.key)
				if userId and typeof(entry.value) == "number" then
					table.insert(top, { userId = userId, score = entry.value })
				end
			end
			cache.top = top
		else
			warnOnce(tostring(result))
		end
	end
	local hs = histogramStore()
	if hs then
		local ok, result = pcall(function()
			return hs:GetAsync(stageId)
		end)
		if ok then
			cache.histogram = readHistogram(result)
		else
			warnOnce(tostring(result))
		end
	end
	cache.fetchedAt = os.clock()
	cache.fetching = false
end

-- このサーバーで分かっている自己ベスト（ステージ ID → UserId → スコア）。
-- 順位表の読み直し（CacheTime ごと）を待たずにスコア表へ出すためと、DataStore が使えないとき（Studio）の代わり
local knownBests: { [string]: { [number]: number } } = {}

-- 参加時（保存してある自己ベスト）と更新時に呼ぶ
function RankingService.noteBest(player: Player, stageId: string, best: number)
	if best <= 0 then
		return
	end
	local t = knownBests[stageId]
	if not t then
		t = {}
		knownBests[stageId] = t
	end
	t[player.UserId] = math.max(t[player.UserId] or 0, math.floor(best))
end

-- スコア表：上位 count 人のスコア（降順。ユーザー名は出さない）。順位表（DataStore）とこのサーバーの記録を合わせる（待つ）
function RankingService.getTop(stageId: string, count: number): { { score: number } }
	refresh(stageId)
	local merged: { [number]: number } = {}
	for _, entry in getCache(stageId).top do
		merged[entry.userId] = math.max(merged[entry.userId] or 0, entry.score)
	end
	for userId, score in knownBests[stageId] or {} do
		merged[userId] = math.max(merged[userId] or 0, score)
	end
	local list: { { userId: number, score: number } } = {}
	for userId, score in merged do
		table.insert(list, { userId = userId, score = score })
	end
	table.sort(list, function(a, b)
		if a.score ~= b.score then
			return a.score > b.score
		end
		return a.userId < b.userId
	end)
	local top: { { score: number } } = {}
	for i = 1, math.min(count, #list) do
		table.insert(top, { score = list[i].score })
	end
	return top
end

-- 自己ベストを更新したときに呼ぶ（待たない）。順位表を書き換え、ヒストグラムの帯を移す
function RankingService.submit(player: Player, stageId: string, newBest: number, oldBest: number)
	local userId = player.UserId
	RankingService.noteBest(player, stageId, newBest)
	task.spawn(function()
		local ordered = orderedStore(stageId)
		if ordered then
			local ok, err = pcall(function()
				ordered:SetAsync(tostring(userId), math.floor(newBest))
			end)
			if not ok then
				warnOnce(tostring(err))
			end
		end
		local hs = histogramStore()
		if hs then
			local newBand = tostring(bandOf(newBest))
			local oldBand = if oldBest > 0 then tostring(bandOf(oldBest)) else nil
			if newBand ~= oldBand then
				local ok, err = pcall(function()
					hs:UpdateAsync(stageId, function(raw: any)
						local histogram = readHistogram(raw)
						local counts = histogram.counts
						if oldBand and (counts[oldBand] or 0) > 0 then
							counts[oldBand] -= 1
						end
						counts[newBand] = (counts[newBand] or 0) + 1
						return { counts = counts }
					end)
				end)
				if not ok then
					warnOnce(tostring(err))
				end
			end
		end
		-- 自分の新しい順位がすぐ見えるよう、次の問い合わせで読み直す
		getCache(stageId).fetchedAt = 0
		local cb = RankingService.onChanged
		if cb then
			cb(stageId) -- スコア表を書き直す
		end
		print(`[Ranking] {player.Name} {stageId}: {oldBest} -> {newBest}`)
	end)
end

-- 自己ベスト best の順位（待つ）。記録がない・ランキングが使えないときは nil
function RankingService.getRank(player: Player, stageId: string, best: number): RankInfo?
	if best <= 0 then
		return nil
	end
	refresh(stageId)
	local cache = getCache(stageId)

	-- 上位の順位表：自分より高いスコアの人数 + 1（同点は同順位）
	local position: number? = nil
	local inTop = false
	for _, entry in cache.top do
		if entry.userId == player.UserId then
			inTop = true
		end
	end
	if inTop then
		local higher = 0
		for _, entry in cache.top do
			if entry.score > best then
				higher += 1
			end
		end
		position = higher + 1
	end

	-- ヒストグラム：上の帯の人数 + 自分の帯のうち上側の割合（帯の中は直線で補間）
	local histogram = cache.histogram
	local total = math.max(histogram.total, if position then position else 1, #cache.top)
	local band = bandOf(best)
	local above = 0
	for key, count in histogram.counts do
		local index = tonumber(key)
		if index and index > band then
			above += count
		end
	end
	local low = R.BandEdges[band]
	local high = R.BandEdges[band + 1]
	local inBand = histogram.counts[tostring(band)] or 0
	if high and high > low then
		above += inBand * math.clamp((high - best) / (high - low), 0, 1)
	end
	local estimated = math.floor(above) + 1
	local rank = position or estimated
	local topPercent = math.clamp(math.ceil(rank / total * 100), 1, 100)
	-- 参加者が少ないうちは「順位／参加者数」で出すので、上位に入っていなくても推定の順位を返す
	if not position and total < R.SmallPopulation then
		position = math.min(estimated, total)
	end
	return { position = position, total = total, topPercent = topPercent }
end

return RankingService
