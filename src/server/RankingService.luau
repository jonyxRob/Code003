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
RankingService.onChanged = nil :: ((stageId: string) -> ())? -- スコアが入ったら呼ぶ（ScoreBoard が設定する。クライアントにスコア表を読み直させる）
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

-- 順位表（DataStore）の上位と、このサーバーで分かっている記録を合わせて、降順の上位 count 人にする
local function mergeTop(stored: { { userId: number, score: number } }, known: { [number]: number }?, count: number): { Types.BoardEntry }
	local merged: { [number]: number } = {}
	for _, entry in stored do
		merged[entry.userId] = math.max(merged[entry.userId] or 0, entry.score)
	end
	for userId, score in known or {} do
		merged[userId] = math.max(merged[userId] or 0, score)
	end
	local list: { Types.BoardEntry } = {}
	for userId, score in merged do
		table.insert(list, { userId = userId, score = score })
	end
	table.sort(list, function(a, b)
		if a.score ~= b.score then
			return a.score > b.score
		end
		return a.userId < b.userId
	end)
	local top: { Types.BoardEntry } = {}
	for i = 1, math.min(count, #list) do
		table.insert(top, list[i])
	end
	return top
end

-- 全期間の上位 count 人（降順）。順位表（DataStore）とこのサーバーの記録を合わせる（待つ）
function RankingService.getTop(stageId: string, count: number): { Types.BoardEntry }
	refresh(stageId)
	return mergeTop(getCache(stageId).top, knownBests[stageId], count)
end

-- ============================================================
-- 期間別（日・週・月）の順位表：フィールドのスコア表
-- ・プレイを終えるたびに、そのプレイのベストショットを今日・今週・今月の表へ送る（その期間の自分のベストを超えたときだけ書く）
-- ・OrderedDataStore（PeriodStorePrefix ＋ステージ ID ＋ "_" ＋期間のキー。キーは UserId）。期間が変わると新しい表になる
-- ============================================================

type PeriodCache = { fetchedAt: number, top: { { userId: number, score: number } }, fetching: boolean }

local periodCaches: { [string]: PeriodCache } = {} -- 表の名前 → 上位
local periodKnown: { [string]: { [number]: number } } = {} -- 表の名前 → UserId → スコア（このサーバーで分かっているもの）
local periodLoaded: { [string]: { [number]: boolean } } = {} -- 表の名前 → UserId → 自分の記録を読んだか

-- 期間のキー（日本時間で区切る）。t は os.time()（省略で今）
function RankingService.periodKey(period: string, t: number?): string?
	local now = (t or os.time()) + R.TimeZoneOffset
	local date = os.date("!*t", now)
	if period == "Day" then
		return string.format("D%04d%02d%02d", date.year, date.month, date.day)
	elseif period == "Week" then
		-- 1970-01-01 は木曜。月曜はじまりの週の通し番号
		local day = math.floor(now / 86400)
		return `W{math.floor((day + 3) / 7)}`
	elseif period == "Month" then
		return string.format("M%04d%02d", date.year, date.month)
	end
	return nil
end

function RankingService.isPeriod(period: unknown): boolean
	if period == "All" then
		return true
	end
	for _, p in R.Periods do
		if p == period then
			return true
		end
	end
	return false
end

local function periodStoreName(stageId: string, key: string): string
	return `{R.PeriodStorePrefix}{stageId}_{key}`
end

local function noteKnown(name: string, userId: number, score: number)
	local t = periodKnown[name]
	if not t then
		t = {}
		periodKnown[name] = t
	end
	t[userId] = math.max(t[userId] or 0, math.floor(score))
end

local function refreshPeriod(name: string, count: number)
	local cache = periodCaches[name]
	if not cache then
		cache = { fetchedAt = 0, top = {}, fetching = false }
		periodCaches[name] = cache
	end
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
	local ok, result = pcall(function()
		local store = DataStoreService:GetOrderedDataStore(name)
		return store:GetSortedAsync(false, count)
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
	cache.fetchedAt = os.clock()
	cache.fetching = false
end

-- その期間の自分の記録を、セッションで1回だけ読む（ほかのサーバーで出した記録も「あなた」に出すため。待つ）
local function loadMine(name: string, userId: number)
	local loaded = periodLoaded[name]
	if not loaded then
		loaded = {}
		periodLoaded[name] = loaded
	end
	if loaded[userId] then
		return
	end
	loaded[userId] = true
	local ok, result = pcall(function()
		return DataStoreService:GetOrderedDataStore(name):GetAsync(tostring(userId))
	end)
	if ok and typeof(result) == "number" then
		noteKnown(name, userId, result)
	elseif not ok then
		warnOnce(tostring(result))
	end
end

-- プレイを終えたときに呼ぶ（待たない）。score はそのプレイのベストショット
function RankingService.submitPlay(player: Player, stageId: string, score: number)
	if score <= 0 then
		return
	end
	local userId = player.UserId
	task.spawn(function()
		for _, period in R.Periods do
			local key = RankingService.periodKey(period)
			if key then
				local name = periodStoreName(stageId, key)
				loadMine(name, userId)
				local before = (periodKnown[name] or {})[userId] or 0
				if score > before then
					noteKnown(name, userId, score)
					local ok, err = pcall(function()
						DataStoreService:GetOrderedDataStore(name):UpdateAsync(tostring(userId), function(old: any)
							if typeof(old) == "number" and old >= score then
								return nil -- 書き換えない
							end
							return math.floor(score)
						end)
					end)
					if not ok then
						warnOnce(tostring(err))
					end
					local cache = periodCaches[name]
					if cache then
						cache.fetchedAt = 0 -- 次の問い合わせで読み直す
					end
				end
			end
		end
		local cb = RankingService.onChanged
		if cb then
			cb(stageId)
		end
	end)
end

-- スコア表の中身（待つ）。period は "Day" | "Week" | "Month" | "All"
function RankingService.getBoard(player: Player, stageId: string, period: string, count: number): Types.BoardData
	local userId = player.UserId
	if period == "All" then
		local top = RankingService.getTop(stageId, count)
		local mine = (knownBests[stageId] or {})[userId]
		return { stageId = stageId, period = period, entries = top, myScore = mine }
	end
	local key = RankingService.periodKey(period)
	if not key then
		return { stageId = stageId, period = period, entries = {} }
	end
	local name = periodStoreName(stageId, key)
	refreshPeriod(name, count)
	loadMine(name, userId)
	local cache = periodCaches[name]
	local top = mergeTop(if cache then cache.top else {}, periodKnown[name], count)
	return { stageId = stageId, period = period, entries = top, myScore = (periodKnown[name] or {})[userId] }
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
