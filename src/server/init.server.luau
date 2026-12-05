--!strict
-- サーバー起動処理：キャラクター無効化、CollisionGroup 登録、Remote 生成、各モジュール初期化

local Players = game:GetService("Players")
local PhysicsService = game:GetService("PhysicsService")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Shared = ReplicatedStorage:WaitForChild("Shared")
local Config = require(Shared:WaitForChild("Config"))
local Types = require(Shared:WaitForChild("Types"))

local StageBuilder = require(script.StageBuilder)
local BulletService = require(script.BulletService)
local DestructionManager = require(script.DestructionManager)
local GameServer = require(script.GameServer)

-- プレイヤーのキャラクターは使わない
Players.CharacterAutoLoads = false

-- CollisionGroup：Bullet × ReflectWall は衝突しない（壁反射はスクリプトで行う）。それ以外は衝突する
for _, name in { Config.CollisionGroups.Bullet, Config.CollisionGroups.ReflectWall } do
	if not PhysicsService:IsCollisionGroupRegistered(name) then
		PhysicsService:RegisterCollisionGroup(name)
	end
end
PhysicsService:CollisionGroupSetCollidable(Config.CollisionGroups.Bullet, Config.CollisionGroups.ReflectWall, false)

-- RemoteEvent を ReplicatedStorage.Remotes に生成（中身を作ってからフォルダを公開する）
local oldFolder = ReplicatedStorage:FindFirstChild("Remotes")
if oldFolder then
	oldFolder:Destroy()
end
local remoteFolder = Instance.new("Folder")
remoteFolder.Name = "Remotes"

local function makeRemote(name: string): RemoteEvent
	local remote = Instance.new("RemoteEvent")
	remote.Name = name
	remote.Parent = remoteFolder
	return remote
end

local remotes: Types.Remotes = {
	Start = makeRemote(Config.RemoteNames.Start),
	Fire = makeRemote(Config.RemoteNames.Fire),
	StateChanged = makeRemote(Config.RemoteNames.StateChanged),
	Effect = makeRemote(Config.RemoteNames.Effect),
	Shockwave = makeRemote(Config.RemoteNames.Shockwave),
	EndPlay = makeRemote(Config.RemoteNames.EndPlay),
	ShotResult = makeRemote(Config.RemoteNames.ShotResult),
	PlayResult = makeRemote(Config.RemoteNames.PlayResult),
	ScorePopup = makeRemote(Config.RemoteNames.ScorePopup),
}
remoteFolder.Parent = ReplicatedStorage

-- ステージ → 弾 → 破壊 → ゲーム進行の順に初期化（BulletService は Arena の壁を参照する）
StageBuilder.build()
BulletService.init()
DestructionManager.init(remotes.Effect, remotes.ScorePopup)
GameServer.init(remotes)
