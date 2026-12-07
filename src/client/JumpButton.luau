--!strict
-- スマホのジャンプボタンを、画面の真ん中あたり（右下の ▲・発射ボタンと重ならない位置）へ動かす。
-- 標準のボタン（PlayerGui.TouchGui.TouchControlFrame.JumpButton）は、画面サイズが変わるたびに
-- 位置を右下へ戻すので、位置が変わるたびに置き直す。クライアントだけ。

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Config = require(ReplicatedStorage:WaitForChild("Shared"):WaitForChild("Config"))

local JumpButton = {}

function JumpButton.init()
	task.spawn(function()
		local playerGui = Players.LocalPlayer:WaitForChild("PlayerGui")
		local touchGui = playerGui:WaitForChild("TouchGui", 30)
		if not touchGui then
			return -- PC など、タッチ操作でないとき
		end
		local frame = touchGui:WaitForChild("TouchControlFrame", 10)
		local button = if frame then frame:WaitForChild("JumpButton", 10) else nil
		if not button or not button:IsA("GuiObject") then
			return
		end
		local pos = Config.Character.JumpButtonPosition
		local function place()
			if button.Position ~= pos then
				button.Position = pos
			end
		end
		button:GetPropertyChangedSignal("Position"):Connect(place)
		place()
	end)
end

return JumpButton
