--!strict
-- Phase 7：自分専用のアリーナ（マルチインスタンス化）
-- サーバーはプレイヤーごとに Workspace.Arenas.Arena_<UserId> を作り、原点をプレイヤーの属性 ArenaOrigin で知らせる。
-- クライアントの座標はすべて「原点＋ローカル座標」（ローカル座標は従来の値のまま）。
-- 演出は自分のアリーナで起きたものだけを扱う（isMine）

local CollectionService = game:GetService("CollectionService")
local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local Workspace = game:GetService("Workspace")

local Shared = ReplicatedStorage:WaitForChild("Shared")
local Config = require(Shared:WaitForChild("Config"))

local ArenaClient = {}

local player = Players.LocalPlayer
local originValue: Vector3 = Vector3.zero
local folderRef: Instance? = nil

-- 原点の属性と、自分のアリーナのフォルダ（とその中のアリーナ・街・弾の入れ物）が届くまで待つ
function ArenaClient.wait()
	while typeof(player:GetAttribute("ArenaOrigin")) ~= "Vector3" or typeof(player:GetAttribute("ArenaName")) ~= "string" do
		player.AttributeChanged:Wait()
	end
	originValue = player:GetAttribute("ArenaOrigin") :: Vector3
	local name = player:GetAttribute("ArenaName") :: string
	local arenas = Workspace:WaitForChild("Arenas")
	local folder = arenas:WaitForChild(name)
	folderRef = folder
	folder:WaitForChild("Arena")
	folder:WaitForChild("Bullets")
	print(`[ArenaClient] my arena {name} origin X={originValue.X}`)
end

-- 自分のアリーナの原点（ワールド座標）
function ArenaClient.origin(): Vector3
	return originValue
end

-- ローカル座標 → ワールド座標
function ArenaClient.toWorld(localPos: Vector3): Vector3
	return originValue + localPos
end

-- ワールド座標 → ローカル座標
function ArenaClient.toLocal(worldPos: Vector3): Vector3
	return worldPos - originValue
end

function ArenaClient.folder(): Instance?
	local folder = folderRef
	if folder and folder.Parent then
		return folder
	end
	return nil
end

-- 現在の街（リセットで入れ替わるので毎回取り直す）
function ArenaClient.town(): Instance?
	local folder = ArenaClient.folder()
	return if folder then folder:FindFirstChild("Town") else nil
end

function ArenaClient.bullets(): Instance?
	local folder = ArenaClient.folder()
	return if folder then folder:FindFirstChild("Bullets") else nil
end

-- そのインスタンスが自分のアリーナの中にあるか
function ArenaClient.isMine(inst: Instance): boolean
	local folder = ArenaClient.folder()
	return folder ~= nil and inst:IsDescendantOf(folder)
end

-- 自分のアリーナの反射壁と奥壁（予測線・表示用の弾の壁判定）
function ArenaClient.walls(): { Instance }
	local list: { Instance } = {}
	local folder = ArenaClient.folder()
	if not folder then
		return list
	end
	for _, tag in { Config.Tags.ReflectWall, Config.Tags.BackWall } do
		for _, inst in CollectionService:GetTagged(tag) do
			if inst:IsDescendantOf(folder) then
				table.insert(list, inst)
			end
		end
	end
	return list
end

return ArenaClient
