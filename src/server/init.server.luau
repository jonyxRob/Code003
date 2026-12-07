--!strict
-- サーバー起動処理：キャラクターの自動出現の無効化、CollisionGroup 登録、Remote 生成、各モジュール初期化

local Players = game:GetService("Players")
local PhysicsService = game:GetService("PhysicsService")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Shared = ReplicatedStorage:WaitForChild("Shared")
local Config = require(Shared:WaitForChild("Config"))
local Types = require(Shared:WaitForChild("Types"))

local StageBuilder = require(script.StageBuilder)
local BulletService = require(script.BulletService)
local GameServer = require(script.GameServer)

-- キャラクターは自動では出さない。GameServer が専用アリーナを作ってから、そのフィールドに出す
Players.CharacterAutoLoads = false

-- ジャンプできる。スマホのジャンプボタンは右下の ▲・発射ボタンと重なるので、クライアント（JumpButton）で真ん中あたりへ動かす
local StarterPlayer = game:GetService("StarterPlayer")
StarterPlayer.CharacterUseJumpPower = false
StarterPlayer.CharacterJumpHeight = Config.Character.JumpHeight
StarterPlayer.CharacterWalkSpeed = Config.Character.WalkSpeed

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

local function makeRemoteFunction(name: string): RemoteFunction
	local remote = Instance.new("RemoteFunction")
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
	SelectStage = makeRemote(Config.RemoteNames.SelectStage),
	Profile = makeRemote(Config.RemoteNames.Profile),
	SetSound = makeRemote(Config.RemoteNames.SetSound),
	GetBoard = makeRemoteFunction(Config.RemoteNames.GetBoard),
	BoardChanged = makeRemote(Config.RemoteNames.BoardChanged),
}
remoteFolder.Parent = ReplicatedStorage

-- 雛形（アリーナ・遠景・街）→ 弾 → ゲーム進行の順に初期化。
-- Phase 7：プレイヤーごとのアリーナ・破壊の管理（DestructionManager.new）は、GameServer が参加時に作る
StageBuilder.build()
BulletService.init()
GameServer.init(remotes)
