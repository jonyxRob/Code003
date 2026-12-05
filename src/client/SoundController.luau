--!strict
-- 効果音（クライアント専用）
-- 音源は Config.Sounds に集約。種類ごとに Sound を PoolSize 個ずつ SoundService に置き、順番に使い回す
-- （同時に重なっても1つの Sound を何度も頭出ししないので、音が途切れたり割れたりしにくい）。
-- 種類ごとの最短間隔（MinInterval）より短い連続再生は間引く。

local ContentProvider = game:GetService("ContentProvider")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local SoundService = game:GetService("SoundService")

local Shared = ReplicatedStorage:WaitForChild("Shared")
local Config = require(Shared:WaitForChild("Config"))

export type SoundKey =
	"Launch"
	| "Reflect"
	| "Shockwave"
	| "GlassBreak"
	| "BuildingBreak"
	| "Explosion"
	| "TargetHit"
	| "ScoreTick"
	| "HighScore"

type SoundSpec = { Id: string, Volume: number, PlaybackSpeed: number, MinInterval: number }

type Pool = {
	spec: SoundSpec,
	sounds: { Sound },
	next: number,
	lastPlayed: number,
}

local KEYS: { SoundKey } = { "Launch", "Reflect", "Shockwave", "GlassBreak", "BuildingBreak", "Explosion", "TargetHit", "ScoreTick", "HighScore" }

local SoundController = {}

local pools: { [SoundKey]: Pool } = {}
local masterGroup: SoundGroup? = nil -- すべての効果音をまとめる（全体の音量・消音）
local muted = false

local function specOf(key: SoundKey): SoundSpec
	local s = Config.Sounds
	if key == "Launch" then
		return s.Launch
	elseif key == "Reflect" then
		return s.Reflect
	elseif key == "Shockwave" then
		return s.Shockwave
	elseif key == "GlassBreak" then
		return s.GlassBreak
	elseif key == "BuildingBreak" then
		return s.BuildingBreak
	elseif key == "Explosion" then
		return s.Explosion
	elseif key == "TargetHit" then
		return s.TargetHit
	elseif key == "ScoreTick" then
		return s.ScoreTick
	end
	return s.HighScore
end

function SoundController.init()
	local folder = Instance.new("Folder")
	folder.Name = "DSA_Sounds"
	folder.Parent = SoundService
	local group = Instance.new("SoundGroup")
	group.Name = "DSA_Master"
	group.Volume = Config.Sounds.MasterVolume
	group.Parent = SoundService
	masterGroup = group

	local preload: { Instance } = {}
	for _, key in KEYS do
		local spec = specOf(key)
		local sounds: { Sound } = {}
		for i = 1, Config.Sounds.PoolSize do
			local sound = Instance.new("Sound")
			sound.Name = `{key}{i}`
			sound.SoundId = spec.Id
			sound.Volume = spec.Volume
			sound.PlaybackSpeed = spec.PlaybackSpeed
			sound.SoundGroup = group
			sound.Parent = folder
			table.insert(sounds, sound)
		end
		table.insert(preload, sounds[1])
		pools[key] = { spec = spec, sounds = sounds, next = 1, lastPlayed = 0 }
	end

	-- 読み込めない音（仮の Id が無効など）を Output に知らせる。差し替えは Config.Sounds で行う
	task.spawn(function()
		ContentProvider:PreloadAsync(preload, function(assetId: string, status: Enum.AssetFetchStatus)
			if status ~= Enum.AssetFetchStatus.Success then
				warn(`[Sound] failed to load {assetId} ({status.Name}). Replace the Id in Config.Sounds`)
			end
		end)
	end)
end

-- 効果音を鳴らす。pitch は PlaybackSpeed に掛ける倍率（反射のピッチ上昇などに使う）
function SoundController.play(key: SoundKey, pitch: number?)
	local pool = pools[key]
	if not pool or muted then
		return
	end
	local now = os.clock()
	if now - pool.lastPlayed < pool.spec.MinInterval then
		return
	end
	pool.lastPlayed = now
	local sound = pool.sounds[pool.next]
	pool.next = pool.next % #pool.sounds + 1
	sound.PlaybackSpeed = pool.spec.PlaybackSpeed * (pitch or 1)
	sound.TimePosition = 0
	sound:Play()
end

-- 音を消す／戻す（右上の 🔊/🔇 ボタン・M キー）
function SoundController.setMuted(value: boolean)
	muted = value
	local group = masterGroup
	if group then
		group.Volume = if value then 0 else Config.Sounds.MasterVolume
	end
	print(`[Sound] muted: {value}`)
end

function SoundController.isMuted(): boolean
	return muted
end

-- 反射回数に応じたピッチ（1回目 1.0、2回目 1.15 …、上限あり）
function SoundController.reflectPitch(count: number): number
	return math.min(Config.Sounds.ReflectPitchMax, 1 + Config.Sounds.ReflectPitchStep * math.max(0, count - 1))
end

return SoundController
