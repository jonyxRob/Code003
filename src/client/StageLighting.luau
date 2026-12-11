--!strict
-- ステージごとのライティングの上書き（クライアントだけ。Config.StageLighting）。
-- ライティングは全ステージ共通なので、プレイヤーの属性 StageId が変わるたびに、
-- そのステージの上書きがあれば反映し、なければ Config.Lighting の既定値に戻す。

local Lighting = game:GetService("Lighting")
local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Config = require(ReplicatedStorage:WaitForChild("Shared"):WaitForChild("Config"))

local StageLighting = {}

-- 上書きできる項目（ない項目は Config.Lighting の既定値に戻す）
local FIELDS = { "EnvironmentDiffuseScale", "EnvironmentSpecularScale", "ClockTime", "Ambient", "OutdoorAmbient", "Brightness", "ExposureCompensation" }

local function apply()
	local stageId = Players.LocalPlayer:GetAttribute("StageId")
	local overrides: any = Config.StageLighting
	local override: any = if typeof(stageId) == "string" then overrides[stageId] else nil
	local base: any = Config.Lighting
	for _, field in FIELDS do
		local value = if override and override[field] ~= nil then override[field] else base[field]
		if value ~= nil then
			(Lighting :: any)[field] = value
		end
	end
end

function StageLighting.init()
	Players.LocalPlayer:GetAttributeChangedSignal("StageId"):Connect(apply)
	apply()
end

return StageLighting
