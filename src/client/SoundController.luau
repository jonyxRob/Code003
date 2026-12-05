--!strict
-- 効果音と BGM（クライアント専用）
-- 音源は Config.Sounds に集約。種類ごとに Sound を PoolSize 個ずつ SoundService に置き、順番に使い回す
-- （同時に重なっても1つの Sound を何度も頭出ししないので、音が途切れたり割れたりしにくい）。
-- 種類ごとの最短間隔（MinInterval）より短い連続再生は間引く。

local ContentProvider = game:GetService("ContentProvider")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local SoundService = game:GetService("SoundService")
local TweenService = game:GetService("TweenService")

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
local bgmLevel = Config.Audio.DefaultBgm -- 音量の段階（保存してある値はプロフィールで届く）
local seLevel = Config.Audio.DefaultSe

-- BGM（下の「BGM」の節）
local bgmGroup: SoundGroup? = nil -- BGM だけのグループ（消音に使う）
local bgmFolder: Folder? = nil
local bgmStage: string? = nil -- 今流している（流そうとしている）ステージ
local bgmSound: Sound? = nil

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
	group.Volume = Config.Sounds.MasterVolume * seLevel / Config.Audio.Levels -- 音量の段階（applyVolumes と同じ式）
	group.Parent = SoundService
	masterGroup = group

	-- BGM は効果音と別のグループ（効果音の MasterVolume を掛けない）
	local bgm = Instance.new("SoundGroup")
	bgm.Name = "DSA_BGM"
	bgm.Volume = bgmLevel / Config.Audio.Levels
	bgm.Parent = SoundService
	bgmGroup = bgm
	local bf = Instance.new("Folder")
	bf.Name = "DSA_BGMSounds"
	bf.Parent = SoundService
	bgmFolder = bf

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

-- 音量（段階 0〜Config.Audio.Levels）とミュートを、2つのグループの音量に反映する
local function applyVolumes()
	local levels = Config.Audio.Levels
	local group = masterGroup
	if group then
		group.Volume = if muted then 0 else Config.Sounds.MasterVolume * seLevel / levels
	end
	local bgm = bgmGroup
	if bgm then
		bgm.Volume = if muted then 0 else bgmLevel / levels -- 曲ごとの音量は Config.BGM の Volume（Sound 側）
	end
end

-- 音を消す／戻す（音量パネルのミュート・0 キー）
function SoundController.setMuted(value: boolean)
	muted = value
	applyVolumes()
	print(`[Sound] muted: {value}`)
end

function SoundController.isMuted(): boolean
	return muted
end

-- 音量の段階（0〜Config.Audio.Levels）
function SoundController.setLevels(bgm: number, se: number)
	local levels = Config.Audio.Levels
	bgmLevel = math.clamp(math.floor(bgm + 0.5), 0, levels)
	seLevel = math.clamp(math.floor(se + 0.5), 0, levels)
	applyVolumes()
end

function SoundController.getLevels(): (number, number)
	return bgmLevel, seLevel
end

-- 何も聞こえない状態か（ミュート、または両方 0）。🔊/🔇 の表示に使う
function SoundController.isSilent(): boolean
	return muted or (bgmLevel == 0 and seLevel == 0)
end

-- ============================================================
-- BGM：ステージごとに1曲をループ。切り替えは前の曲をフェードアウトしながら次の曲をフェードインする。
-- 効果音とは別の SoundGroup（DSA_BGM）に入れ、消音は両方のグループに掛ける
-- ============================================================

type BgmSpec = { AssetId: string, Volume: number, PlaybackSpeed: number?, KeepPitch: boolean? }

local function bgmSpecOf(stageId: string): BgmSpec?
	local spec = (Config.BGM :: any)[stageId]
	if typeof(spec) ~= "table" or typeof(spec.AssetId) ~= "string" or typeof(spec.Volume) ~= "number" then
		return nil
	end
	local id = spec.AssetId :: string
	if id == "" or id == "rbxassetid://0" then
		return nil
	end
	return spec :: BgmSpec
end

local function fadeOutAndDestroy(sound: Sound)
	local tween = TweenService:Create(sound, TweenInfo.new(Config.BGM.FadeDuration, Enum.EasingStyle.Linear), { Volume = 0 })
	tween.Completed:Connect(function()
		sound:Destroy()
	end)
	tween:Play()
end

-- ステージの BGM を流す。同じステージの曲が流れていれば何もしない（頭からやり直さない）
function SoundController.playBGM(stageId: string)
	if bgmStage == stageId then
		return
	end
	bgmStage = stageId
	local old = bgmSound
	bgmSound = nil
	if old then
		fadeOutAndDestroy(old)
	end
	local spec = bgmSpecOf(stageId)
	local folder = bgmFolder
	if not spec or not folder then
		return -- このステージは曲なし（前の曲はフェードアウトだけ）
	end
	local sound = Instance.new("Sound")
	sound.Name = `BGM_{stageId}`
	sound.SoundId = spec.AssetId
	sound.Looped = true
	local speed = spec.PlaybackSpeed or 1
	sound.PlaybackSpeed = speed -- テンポ（Config.BGM）
	if spec.KeepPitch and speed ~= 1 then
		-- 速くした分だけ音の高さを下げて、元の高さに戻す（PitchShiftSoundEffect の範囲は 0.5〜2）
		local shifter = Instance.new("PitchShiftSoundEffect")
		shifter.Octave = math.clamp(1 / speed, 0.5, 2)
		shifter.Parent = sound
	end
	sound.Volume = 0
	sound.SoundGroup = bgmGroup
	sound.Parent = folder
	sound:Play()
	TweenService:Create(sound, TweenInfo.new(Config.BGM.FadeDuration, Enum.EasingStyle.Linear), { Volume = spec.Volume }):Play()
	bgmSound = sound
	print(`[Sound] BGM: {stageId} {spec.AssetId}`)
end

-- 反射回数に応じたピッチ（1回目 1.0、2回目 1.15 …、上限あり）
function SoundController.reflectPitch(count: number): number
	return math.min(Config.Sounds.ReflectPitchMax, 1 + Config.Sounds.ReflectPitchStep * math.max(0, count - 1))
end

return SoundController
