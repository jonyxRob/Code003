--!strict
-- クライアント起動と連携（段階5＋ブラッシュアップ v2＋演出ブラッシュアップ＋キャラクターと発射台）
-- 流れ：フィールドを歩いて発射台の後ろへ → セット → ねらって発射 → 衝撃波 → 結果 → フィールドに戻る
-- 演出（パーティクル・ライト・サウンド・カメラ）はすべてクライアントで完結させる

local ReplicatedStorage = game:GetService("ReplicatedStorage")
local UserInputService = game:GetService("UserInputService")

local Shared = ReplicatedStorage:WaitForChild("Shared")
local Config = require(Shared:WaitForChild("Config"))
local Types = require(Shared:WaitForChild("Types"))

-- スマホは横固定（上下を逆に持ったときだけ 180° 回る）。place の設定（StarterGui.ScreenOrientation）が違っていても、ここで合わせる
local playerGui = game:GetService("Players").LocalPlayer:WaitForChild("PlayerGui") :: PlayerGui
playerGui.ScreenOrientation = Config.UI.ScreenOrientation

local AimController = require(script.AimController)
local CameraController = require(script.CameraController)
local LauncherController = require(script.LauncherController)
local EffectsController = require(script.EffectsController)
local SoundController = require(script.SoundController)
local UIController = require(script.UIController)
local ArenaClient = require(script.ArenaClient)
local ScoreBoardUI = require(script.ScoreBoardUI)
local StageLighting = require(script.StageLighting)
local JumpButton = require(script.JumpButton)

local remoteFolder = ReplicatedStorage:WaitForChild("Remotes")
local startRemote = remoteFolder:WaitForChild(Config.RemoteNames.Start) :: RemoteEvent
local fireRemote = remoteFolder:WaitForChild(Config.RemoteNames.Fire) :: RemoteEvent
local stateRemote = remoteFolder:WaitForChild(Config.RemoteNames.StateChanged) :: RemoteEvent
local effectRemote = remoteFolder:WaitForChild(Config.RemoteNames.Effect) :: RemoteEvent
local shockwaveRemote = remoteFolder:WaitForChild(Config.RemoteNames.Shockwave) :: RemoteEvent
local shotResultRemote = remoteFolder:WaitForChild(Config.RemoteNames.ShotResult) :: RemoteEvent
local playResultRemote = remoteFolder:WaitForChild(Config.RemoteNames.PlayResult) :: RemoteEvent
local scorePopupRemote = remoteFolder:WaitForChild(Config.RemoteNames.ScorePopup) :: RemoteEvent
local setSoundRemote = remoteFolder:WaitForChild(Config.RemoteNames.SetSound) :: RemoteEvent
local soundSaveToken = 0 -- 音量の保存：最後の変更だけを送る
local endPlayRemote = remoteFolder:WaitForChild(Config.RemoteNames.EndPlay) :: RemoteEvent
local selectStageRemote = remoteFolder:WaitForChild(Config.RemoteNames.SelectStage) :: RemoteEvent
local profileRemote = remoteFolder:WaitForChild(Config.RemoteNames.Profile) :: RemoteEvent

-- 自分専用のアリーナ（原点の属性・反射壁・弾の入れ物）が届いてから照準・演出を始める（Phase 7：マルチインスタンス化）
ArenaClient.wait()

SoundController.init()
EffectsController.init()
ScoreBoardUI.init() -- フィールドのスコア表（自分のアリーナの板に描く）
JumpButton.init() -- スマホのジャンプボタンを真ん中あたりへ
StageLighting.init() -- ステージごとのライティングの上書き（ステージ3：反射を強める）

local function toSessionState(value: unknown): Types.SessionState?
	if value == "Idle" then
		return "Idle"
	elseif value == "Aiming" then
		return "Aiming"
	elseif value == "InFlight" then
		return "InFlight"
	elseif value == "Settling" then
		return "Settling"
	elseif value == "ShotResult" then
		return "ShotResult"
	elseif value == "Finished" then
		return "Finished"
	end
	return nil
end

-- 結果のログ出力（確認用。画面表示は UIController）。サーバーから届いた値をそのまま表示するだけで、計算はしない
local function formatBreakdown(b: any): string
	if typeof(b) ~= "table" then
		return "(invalid)"
	end
	return `total={b.total} (destruction={b.destruction} chain={b.chain} physics={b.physics} target={b.target})`
end

local function onShotResult(result: any)
	if typeof(result) ~= "table" then
		return
	end
	local diff = result.breakdown and result.breakdown.total - result.bestBefore or 0
	print(
		`[Result] shot #{result.shotIndex}: {formatBreakdown(result.breakdown)}`
			.. ` best-before={result.bestBefore} diff={if diff >= 0 then "+" else ""}{diff}`
			.. `{if result.isBest then " NEW BEST" else ""} shotsLeft={result.shotsLeft}`
	)
end

local function onPlayResult(result: any)
	if typeof(result) ~= "table" then
		return
	end
	print(`[Result] PLAY FINISHED: best shot #{result.bestShotIndex} = {result.bestTotal} (endedEarly={result.endedEarly})`)
	if typeof(result.shots) == "table" then
		for _, shot in result.shots do
			print(`[Result]   shot #{shot.shotIndex}: {formatBreakdown(shot.breakdown)}`)
		end
	end
end

-- 演出（見た目のみ。判定はサーバー）。爆発・衝撃波はカメラの衝撃演出（揺れ＋ズームイン）も一緒に
effectRemote.OnClientEvent:Connect(function(kind: unknown, position: unknown, radius: unknown)
	if typeof(position) ~= "Vector3" or typeof(radius) ~= "number" then
		return
	end
	if kind == "Explosion" then
		EffectsController.explosion(position, radius)
		CameraController.impact("Explosion")
	elseif kind == "Shockwave" then
		EffectsController.shockwave(position, radius)
		CameraController.impact("Shockwave")
	end
end)

-- プレイ中のポップアップ・リアルタイムスコア（アイコン＋数値のみ）。値はサーバーが計算したもので、表示するだけ
scorePopupRemote.OnClientEvent:Connect(function(kind: unknown, position: unknown, value: unknown)
	if typeof(position) ~= "Vector3" or typeof(value) ~= "number" then
		return
	end
	if kind == "Combo" then
		UIController.showCombo(value)
	elseif kind == "Explosion" or kind == "Destroy" or kind == "Target" then
		UIController.showPointsPopup(position, value, kind :: any) -- 上の比較で3種類のどれかに絞ってある
	elseif kind == "Total" then
		UIController.setLiveTotal(value)
	end
end)

CameraController.onScoutChanged(UIController.setScouting)
CameraController.init({
	getBullet = function(): Vector3?
		return AimController.getShownBulletPosition()
	end,
	getCharacter = function(): Vector3?
		return LauncherController.getCharacterPosition()
	end,
	getAim = function(): (number, number)
		return AimController.getAim()
	end,
	isLauncherReady = function(): boolean
		return LauncherController.isReady()
	end,
})
local gui = UIController.init({
	onSet = function()
		LauncherController.requestSet()
	end,
	onFire = function()
		AimController.requestFire()
	end,
	onShockwave = function()
		AimController.requestShockwave()
	end,
	onCancelSet = function()
		print("[Client] cancel set")
		LauncherController.cancelSet()
	end,
	onRetry = function()
		print("[Client] retry")
		startRemote:FireServer() -- サーバーは Finished からの Start を受け付け、リセット済みの街で即 Aiming にする
	end,
	onEndPlay = function()
		print("[Client] end play early")
		endPlayRemote:FireServer() -- サーバーが検証して（照準中・1発以上撃った後）Finished にする
	end,
	onSelectStage = function(stageId: string)
		print(`[Client] select stage {stageId}`)
		CameraController.setScout(false) -- 街が作り直されるので、位置確認は終える（光らせた収集物も消える）
		selectStageRemote:FireServer(stageId) -- サーバーがアリーナを作り直し、新しいセッション（3発）を始める
	end,
	onSoundChanged = function()
		-- 続けて押したときにまとめるため、最後に変えてから SaveDelay 秒待って送る（サーバーが検証して保存する）
		soundSaveToken += 1
		local token = soundSaveToken
		task.delay(Config.Audio.SaveDelay, function()
			if token == soundSaveToken then
				local bgm, se = SoundController.getLevels()
				setSoundRemote:FireServer(bgm, se, SoundController.isMuted())
			end
		end)
	end,
	onScout = function(active: boolean)
		CameraController.setScout(active) -- 図鑑の収集物の位置確認（街の奥まで進むカメラ）
	end,
})

-- Phase 9：プロフィール（自己ベスト・順位・コイン・図鑑）。表示するだけ
local function onProfile(value: unknown)
	if typeof(value) ~= "table" then
		return
	end
	local p = value :: any
	if typeof(p.stageId) ~= "string" or typeof(p.bestScores) ~= "table" or typeof(p.catalog) ~= "table" then
		return
	end
	if typeof(p.ranks) ~= "table" then
		p.ranks = {}
	end
	if typeof(p.unlocked) ~= "table" then
		p.unlocked = {}
	end
	if typeof(p.coins) ~= "number" then
		p.coins = 0
	end
	local s = p.sound
	if typeof(s) ~= "table" or typeof(s.bgm) ~= "number" or typeof(s.se) ~= "number" or typeof(s.muted) ~= "boolean" then
		p.sound = nil
	end
	UIController.setProfile(p :: Types.PublicProfile)
	-- BGM：参加直後とステージを切り替えた後に、今いるステージの曲へ（同じステージなら流し続ける）
	SoundController.playBGM(p.stageId)
	ScoreBoardUI.setStage(p.stageId) -- スコア表は、いま遊んでいるステージを出す
end
profileRemote.OnClientEvent:Connect(onProfile)

AimController.init({
	gui = gui,
	fireRemote = fireRemote,
	shockwaveRemote = shockwaveRemote,
	onShockwaveSent = function()
		UIController.markShockwaveUsed()
	end,
	onBulletShown = function(ball: BasePart)
		EffectsController.decorateBullet(ball)
		local muzzlePos, muzzleDir = LauncherController.getMuzzle()
		EffectsController.muzzleBlast(muzzlePos, muzzleDir)
		SoundController.play("Launch")
	end,
	onReflect = function(center: Vector3, count: number)
		EffectsController.wallHit(center, count)
	end,
})

-- 発射台とキャラクター：セット状態・近さが変わったら、照準・UI に伝える（カメラは毎フレーム問い合わせる）
LauncherController.init({
	getAim = function(): (number, number)
		return AimController.getAim()
	end,
	onChanged = function()
		AimController.setLauncherReady(LauncherController.isReady())
		UIController.setLauncher(LauncherController.isReady(), LauncherController.isNear())
	end,
})

stateRemote.OnClientEvent:Connect(function(value: unknown)
	local state = toSessionState(value)
	if not state then
		warn(`[Client] unknown state: {tostring(value)}`)
		return
	end
	LauncherController.setState(state) -- 新しい照準・プレイ終了ではセットを解除する（先に行う）
	AimController.setState(state)
	UIController.setState(state)
	CameraController.setState(state)
end)

shotResultRemote.OnClientEvent:Connect(function(result: any)
	onShotResult(result)
	if typeof(result) == "table" and typeof(result.breakdown) == "table" then
		UIController.showShotResult(result)
		-- 自己ベストを更新したとき（2発目以降で、それまでのベストを超えた）だけファンファーレ
		if result.isBest == true and typeof(result.shotIndex) == "number" and result.shotIndex >= 2 then
			SoundController.play("HighScore")
		end
	end
end)
playResultRemote.OnClientEvent:Connect(function(result: any)
	onPlayResult(result)
	if typeof(result) == "table" then
		UIController.showPlayResult(result)
	end
end)

-- PC のショートカット：プレイ終了中に R キーでリトライ（結果パネルのリトライボタンと同じ）
UserInputService.InputBegan:Connect(function(input: InputObject, processed: boolean)
	if not processed and input.KeyCode == Config.Keys.Retry.Key then
		UIController.retry()
	end
end)

-- 準備ができたらセッションを開始する
startRemote:FireServer()
