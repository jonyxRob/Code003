--!strict
-- ステージごとのライティングの上書き（クライアントだけ。Config.StageLighting）。
-- ライティングは全ステージ共通なので、プレイヤーの属性 StageId が変わるたびに、
-- そのステージの上書きがあれば反映し、なければ Config.Lighting の既定値に戻す。

local Lighting = game:GetService("Lighting")
local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Config = require(ReplicatedStorage:WaitForChild("Shared"):WaitForChild("Config"))

local StageLighting = {}

local function apply()
	local stageId = Players.LocalPlayer:GetAttribute("StageId")
	local override = if typeof(stageId) == "string" then Config.StageLighting[stageId] else nil
	local base = Config.Lighting
	Lighting.EnvironmentDiffuseScale = if override and override.EnvironmentDiffuseScale then override.EnvironmentDiffuseScale else base.EnvironmentDiffuseScale
	Lighting.EnvironmentSpecularScale = if override and override.EnvironmentSpecularScale then override.EnvironmentSpecularScale else base.EnvironmentSpecularScale
end

function StageLighting.init()
	Players.LocalPlayer:GetAttributeChangedSignal("StageId"):Connect(apply)
	apply()
end

return StageLighting
