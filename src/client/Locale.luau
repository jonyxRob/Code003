--!strict
-- 表示する文章の言語（日本語／英語）
-- 端末の Roblox の言語が日本語なら日本語、それ以外は英語。Config.UI.Language で固定もできる（確認用）
-- 文章はすべて Config.UI.Text に集約する

local LocalizationService = game:GetService("LocalizationService")
local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Shared = ReplicatedStorage:WaitForChild("Shared")
local Config = require(Shared:WaitForChild("Config"))

type Entry = { ja: string, en: string }

local TEXT: { [string]: Entry } = Config.UI.Text :: any

local Locale = {}

local function detect(): "ja" | "en"
	local setting = Config.UI.Language
	if setting == "ja" or setting == "en" then
		return setting
	end
	local id = ""
	local ok, result = pcall(function(): string
		return LocalizationService.RobloxLocaleId
	end)
	if ok and typeof(result) == "string" then
		id = result
	end
	if id == "" then
		id = Players.LocalPlayer.LocaleId
	end
	return if string.sub(string.lower(id), 1, 2) == "ja" then "ja" else "en"
end

local language: "ja" | "en" = detect()
print(`[Locale] language: {language}`)

-- キーに対応する、いまの言語の文章（キーがなければキーそのもの）
function Locale.get(key: string): string
	local entry = TEXT[key]
	if not entry then
		warn(`[Locale] missing text: {key}`)
		return key
	end
	return if language == "ja" then entry.ja else entry.en
end

function Locale.language(): "ja" | "en"
	return language
end

return Locale
