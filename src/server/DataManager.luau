--!strict
-- Phase 9：プレイヤーデータ（ステージ別の自己ベスト・コイン・図鑑・解放済みステージ）の読み込みと保存（DataStore）
-- ・参加時に読み込み、退出時・サーバー終了時・一定間隔（変更があったものだけ）で保存する
-- ・読み込みに失敗したセッションは保存しない（一時的な障害で既存のデータを初期値で上書きして消さないため）
-- ・旧形式の BestScore（数値1つ）は、ステージ1「町」の自己ベストへ移す（互換性）
-- 値の検証・加算はすべてサーバーで行う（クライアントから受け取るのは音量の設定だけで、範囲を検証して記録する）

local DataStoreService = game:GetService("DataStoreService")
local HttpService = game:GetService("HttpService")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Shared = ReplicatedStorage:WaitForChild("Shared")
local Config = require(Shared:WaitForChild("Config"))

export type SoundSettings = { Bgm: number, Se: number, Muted: boolean }

-- ステージごとの累計（あとで集計できるように、確定した数値を足していく）
export type StageStats = {
	Plays: number, -- 最後まで終えたプレイの数
	Shots: number, -- 撃った回数（スコアが確定したショット）
	Shockwaves: number, -- 衝撃波を出した回数
	TotalScore: number, -- 全ショットのスコアの合計
	Destruction: number, -- 内訳の合計
	Chain: number,
	Physics: number,
	Target: number,
	Collected: number, -- 収集物を拾った回数（図鑑に登録済みのものも数える）
}

local STAT_KEYS = { "Plays", "Shots", "Shockwaves", "TotalScore", "Destruction", "Chain", "Physics", "Target", "Collected" }

export type Profile = {
	Version: number,
	BestScores: { [string]: number }, -- ステージ ID → 自己ベスト
	Coins: number,
	Catalog: { [string]: boolean }, -- 図鑑：壊したことのある CatalogId
	Unlocked: { [string]: boolean }, -- 解放済みのステージ（UnlockCost > 0 のもの）
	SelectedStage: string, -- 最後に選んだステージ（次回はこのステージから）
	Sound: SoundSettings, -- 音量（段階 0〜Config.Audio.Levels）とミュート
	Stats: { [string]: StageStats }, -- ステージ ID → 累計（集計用。表示はまだしない）
	CoinsEarned: number, -- これまでに獲得したコインの合計（使った分を引かない）
}

local PROFILE_VERSION = 2

local DataManager = {}

local profiles: { [Player]: Profile } = {}
local dirty: { [Player]: boolean } = {}
local persistent: { [Player]: boolean } = {} -- 読み込みに成功した（保存してよい）
local saving: { [Player]: boolean } = {}

local store: DataStore? = nil
do
	local ok, result = pcall(function()
		return DataStoreService:GetDataStore(Config.Data.StoreName)
	end)
	if ok then
		store = result
	else
		warn(`[DataManager] DataStore unavailable: {result}`)
	end
end

local function keyOf(player: Player): string
	return `{Config.Data.KeyPrefix}{player.UserId}`
end

local function isStage(id: unknown): boolean
	if typeof(id) ~= "string" then
		return false
	end
	for _, stage in Config.Stages do
		if stage.Id == id then
			return true
		end
	end
	return false
end

local function nonNegative(v: unknown): number
	if typeof(v) == "number" and v == v and v ~= math.huge then
		return math.max(0, math.floor(v))
	end
	return 0
end

local function newStats(): StageStats
	return {
		Plays = 0,
		Shots = 0,
		Shockwaves = 0,
		TotalScore = 0,
		Destruction = 0,
		Chain = 0,
		Physics = 0,
		Target = 0,
		Collected = 0,
	}
end

local function statsCopy(stats: { [string]: StageStats }): { [string]: StageStats }
	local copy: { [string]: StageStats } = {}
	for id, s in stats do
		copy[id] = table.clone(s)
	end
	return copy
end

local function newProfile(): Profile
	local best: { [string]: number } = {}
	for _, stage in Config.Stages do
		best[stage.Id] = 0
	end
	return {
		Version = PROFILE_VERSION,
		BestScores = best,
		Coins = 0,
		Catalog = {},
		Unlocked = {},
		SelectedStage = Config.DefaultStage,
		Sound = { Bgm = Config.Audio.DefaultBgm, Se = Config.Audio.DefaultSe, Muted = false },
		Stats = {},
		CoinsEarned = 0,
	}
end

-- 保存されていた値（形式が古い・壊れている可能性がある）を、いまの形式に直す
local function normalize(raw: unknown): Profile
	local profile = newProfile()
	if typeof(raw) ~= "table" then
		return profile
	end
	local data = raw :: { [string]: any }
	-- 旧形式：BestScore（数値）→ ステージ1の自己ベストへ
	if data.BestScore ~= nil then
		profile.BestScores[Config.DefaultStage] = nonNegative(data.BestScore)
	end
	if typeof(data.BestScores) == "table" then
		for id, value in data.BestScores do
			if isStage(id) then
				profile.BestScores[id] = math.max(profile.BestScores[id] or 0, nonNegative(value))
			end
		end
	end
	profile.Coins = nonNegative(data.Coins)
	if typeof(data.Catalog) == "table" then
		for id, value in data.Catalog do
			if typeof(id) == "string" and value == true then
				profile.Catalog[id] = true
			end
		end
	end
	if typeof(data.Unlocked) == "table" then
		for id, value in data.Unlocked do
			if isStage(id) and value == true then
				profile.Unlocked[id] = true
			end
		end
	end
	if isStage(data.SelectedStage) then
		profile.SelectedStage = data.SelectedStage
	end
	if typeof(data.Sound) == "table" then
		profile.Sound = DataManager.normalizeSound(data.Sound.Bgm, data.Sound.Se, data.Sound.Muted)
	end
	if typeof(data.Stats) == "table" then
		for id, raw in data.Stats do
			if isStage(id) and typeof(raw) == "table" then
				local s = newStats()
				for _, key in STAT_KEYS do
					(s :: any)[key] = nonNegative(raw[key])
				end
				profile.Stats[id] = s
			end
		end
	end
	profile.CoinsEarned = nonNegative(data.CoinsEarned)
	return profile
end

local function serialize(profile: Profile): { [string]: any }
	return {
		Version = PROFILE_VERSION,
		BestScores = table.clone(profile.BestScores),
		Coins = profile.Coins,
		Catalog = table.clone(profile.Catalog),
		Unlocked = table.clone(profile.Unlocked),
		SelectedStage = profile.SelectedStage,
		Sound = table.clone(profile.Sound),
		Stats = statsCopy(profile.Stats),
		CoinsEarned = profile.CoinsEarned,
	}
end

-- 参加時に読み込む（待つ）。失敗したら初期値で遊べるようにし、保存はしない
function DataManager.load(player: Player): Profile
	local existing = profiles[player]
	if existing then
		return existing
	end
	local s = store
	local profile: Profile
	local ok = false
	if s then
		local raw: unknown = nil
		for attempt = 1, Config.Data.LoadRetries do
			local success, result = pcall(function()
				return s:GetAsync(keyOf(player))
			end)
			if success then
				ok = true
				raw = result
				break
			end
			warn(`[DataManager] load failed for {player.Name} (attempt {attempt}): {result}`)
			if attempt < Config.Data.LoadRetries then
				task.wait(Config.Data.RetryWait)
			end
		end
		profile = normalize(raw)
		if ok and typeof(raw) == "table" and (raw :: any).BestScore ~= nil and (raw :: any).BestScores == nil then
			print(`[DataManager] migrated BestScore -> BestScores.{Config.DefaultStage} for {player.Name}`)
			dirty[player] = true
		end
	else
		profile = newProfile()
	end
	if not ok then
		warn(`[DataManager] {player.Name}: playing without saving (data could not be loaded)`)
	end
	profiles[player] = profile
	persistent[player] = ok
	print(`[DataManager] loaded {player.Name}: persistent={ok} best={HttpService:JSONEncode(profile.BestScores)} coins={profile.Coins} catalog={#DataManager.catalogList(player)}`)
	return profile
end

function DataManager.get(player: Player): Profile?
	return profiles[player]
end

function DataManager.isPersistent(player: Player): boolean
	return persistent[player] == true
end

function DataManager.markDirty(player: Player)
	if profiles[player] then
		dirty[player] = true
	end
end

-- 保存する（変更があり、読み込みに成功したセッションだけ）。force なら変更がなくても保存する
function DataManager.save(player: Player, force: boolean?): boolean
	local profile = profiles[player]
	local s = store
	if not profile or not s or not persistent[player] or saving[player] then
		return false
	end
	if not dirty[player] and not force then
		return true
	end
	saving[player] = true
	dirty[player] = false
	local data = serialize(profile)
	local saved = false
	for attempt = 1, Config.Data.SaveRetries do
		local success, err = pcall(function()
			s:UpdateAsync(keyOf(player), function(_old: any)
				return data
			end)
		end)
		if success then
			saved = true
			break
		end
		warn(`[DataManager] save failed for {player.Name} (attempt {attempt}): {err}`)
		if attempt < Config.Data.SaveRetries then
			task.wait(Config.Data.RetryWait)
		end
	end
	if not saved then
		dirty[player] = true -- 次の機会に保存し直す
	end
	saving[player] = false
	return saved
end

-- 退出時：保存してから破棄する
function DataManager.release(player: Player)
	DataManager.save(player)
	profiles[player] = nil
	dirty[player] = nil
	persistent[player] = nil
	saving[player] = nil
end

-- ステージ別の自己ベストを更新する。更新したら true と更新前の値
function DataManager.submitBest(player: Player, stageId: string, score: number): (boolean, number)
	local profile = profiles[player]
	if not profile or not isStage(stageId) then
		return false, 0
	end
	local old = profile.BestScores[stageId] or 0
	local value = nonNegative(score)
	if value > old then
		profile.BestScores[stageId] = value
		dirty[player] = true
		return true, old
	end
	return false, old
end

function DataManager.addCoins(player: Player, amount: number)
	local profile = profiles[player]
	local value = nonNegative(amount)
	if profile and value > 0 then
		profile.Coins += value
		profile.CoinsEarned += value -- 累計（使っても減らさない）
		dirty[player] = true
	end
end

-- ステージごとの累計に足す（集計用）。delta のキーは StageStats の項目名、値は 0 以上の整数
function DataManager.addStats(player: Player, stageId: string, delta: { [string]: number })
	local profile = profiles[player]
	if not profile or not isStage(stageId) then
		return
	end
	local s = profile.Stats[stageId]
	if not s then
		s = newStats()
		profile.Stats[stageId] = s
	end
	for _, key in STAT_KEYS do
		local v = delta[key]
		if v then
			(s :: any)[key] += nonNegative(v)
		end
	end
	dirty[player] = true
end

-- 図鑑に登録する。新しく登録したら true
function DataManager.collect(player: Player, catalogId: string): boolean
	local profile = profiles[player]
	if not profile or profile.Catalog[catalogId] then
		return false
	end
	profile.Catalog[catalogId] = true
	dirty[player] = true
	return true
end

function DataManager.catalogList(player: Player): { string }
	local list = {}
	local profile = profiles[player]
	if profile then
		for id in profile.Catalog do
			table.insert(list, id)
		end
	end
	return list
end

local function stageDef(stageId: string): typeof(Config.Stages[1])?
	for _, stage in Config.Stages do
		if stage.Id == stageId then
			return stage
		end
	end
	return nil
end

function DataManager.isUnlocked(player: Player, stageId: string): boolean
	local def = stageDef(stageId)
	if not def then
		return false
	end
	if def.UnlockCost <= 0 then
		return true
	end
	local profile = profiles[player]
	return profile ~= nil and profile.Unlocked[stageId] == true
end

-- コインでステージを解放する（足りなければ false）
function DataManager.unlock(player: Player, stageId: string): boolean
	local def = stageDef(stageId)
	local profile = profiles[player]
	if not def or not profile then
		return false
	end
	if DataManager.isUnlocked(player, stageId) then
		return true
	end
	if profile.Coins < def.UnlockCost then
		return false
	end
	profile.Coins -= def.UnlockCost
	profile.Unlocked[stageId] = true
	dirty[player] = true
	return true
end

-- 音量の値を検証する（クライアントから届いた値・保存されていた値。段階は 0〜Levels の整数）
function DataManager.normalizeSound(bgm: unknown, se: unknown, muted: unknown): SoundSettings
	local levels = Config.Audio.Levels
	local function level(v: unknown, default: number): number
		if typeof(v) == "number" and v == v then
			return math.clamp(math.floor(v + 0.5), 0, levels)
		end
		return default
	end
	return {
		Bgm = level(bgm, Config.Audio.DefaultBgm),
		Se = level(se, Config.Audio.DefaultSe),
		Muted = muted == true,
	}
end

-- 音量を記録する（変わったときだけ保存の対象にする）
function DataManager.setSound(player: Player, bgm: unknown, se: unknown, muted: unknown)
	local profile = profiles[player]
	if not profile then
		return
	end
	local s = DataManager.normalizeSound(bgm, se, muted)
	local old = profile.Sound
	if old.Bgm ~= s.Bgm or old.Se ~= s.Se or old.Muted ~= s.Muted then
		profile.Sound = s
		dirty[player] = true
	end
end

function DataManager.setSelectedStage(player: Player, stageId: string)
	local profile = profiles[player]
	if profile and isStage(stageId) and profile.SelectedStage ~= stageId then
		profile.SelectedStage = stageId
		dirty[player] = true
	end
end

-- 定期保存とサーバー終了時の保存
function DataManager.init()
	task.spawn(function()
		while true do
			task.wait(Config.Data.AutoSaveInterval)
			for player in profiles do
				if dirty[player] then
					task.spawn(DataManager.save, player)
				end
			end
		end
	end)
	game:BindToClose(function()
		local pending = 0
		for player in profiles do
			pending += 1
			task.spawn(function()
				DataManager.save(player)
				pending -= 1
			end)
		end
		local started = os.clock()
		while pending > 0 and os.clock() - started < 25 do
			task.wait(0.1)
		end
	end)
end

return DataManager
