--!strict
-- セッション状態遷移・入力検証・Remote 統括（段階4）
-- 状態：Idle → Aiming → InFlight → Settling → ShotResult → (Aiming｜Finished)
--   InFlight  ：発射から弾が終了するまで（衝撃波はこの間だけ）
--   Settling  ：弾の終了後、破片が静止するまで
--   ShotResult：ショットのスコアを確定し、ResultDisplayTime 秒表示する
--   Finished  ：MaxShots 発を撃ち終えたか、途中終了した。PlayResult を送る

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")

local Shared = ReplicatedStorage:WaitForChild("Shared")
local Config = require(Shared:WaitForChild("Config"))
local Types = require(Shared:WaitForChild("Types"))

local StageBuilder = require(script.Parent.StageBuilder)
local BulletService = require(script.Parent.BulletService)
local DestructionManager = require(script.Parent.DestructionManager)
local ScoreTracker = require(script.Parent.ScoreTracker)

type SessionState = Types.SessionState
type Remotes = Types.Remotes
type PlayerSession = Types.PlayerSession

local GameServer = {}

local sessions: { [Player]: PlayerSession } = {}
local trackers: { [Player]: ScoreTracker.ScoreTracker } = {} -- 現在のショットのスコア
local remotes: Remotes? = nil

-- Phase 7：プレイヤーごとの専用アリーナ（スロット・街・破壊の管理）
type PlayerArena = {
	slot: number, -- 0 始まり。原点 X = slot × ArenaSpacingX
	ctx: StageBuilder.ArenaContext,
	dm: DestructionManager.Manager,
	townDirty: boolean, -- 発射後、まだ街をリセットしていない
}
local arenas: { [Player]: PlayerArena } = {}
local usedSlots: { [number]: Player } = {}

-- Config から ScoreTracker の引数を作る（ScoreTracker は Config に依存しない純 Luau）
local SCORE_PARAMS: ScoreTracker.Params = {
	comboWindow = Config.ComboWindow,
	comboStep = Config.ComboStep,
	comboMax = Config.ComboMax,
	goldenBonus = Config.GoldenBonus,
	distanceWeight = Config.PhysicsBonus.DistanceWeight,
	heightWeight = Config.PhysicsBonus.HeightWeight,
	airWeight = Config.PhysicsBonus.AirWeight,
	physicsPerPartCap = Config.PhysicsBonus.PerPartCap,
	physicsPerBuildingCap = Config.PhysicsBonus.PerBuildingCap,
	airborneHeight = Config.PhysicsBonus.AirborneHeight,
}

local function reject(player: Player, remoteName: string, reason: string)
	warn(`[GameServer] rejected {remoteName} from {player.Name}: {reason}`)
end

local function isFiniteNumber(v: number): boolean
	return v == v and v ~= math.huge and v ~= -math.huge
end

-- リモートごと・プレイヤー別の最小呼び出し間隔
local function passRateLimit(player: Player, session: PlayerSession, remoteName: string): boolean
	local now = os.clock()
	local last = session.lastCall[remoteName]
	if last and now - last < Config.RemoteMinInterval then
		reject(player, remoteName, "rate limited")
		return false
	end
	session.lastCall[remoteName] = now
	return true
end

local function setState(player: Player, session: PlayerSession, state: SessionState)
	session.state = state
	local r = remotes
	if r then
		r.StateChanged:FireClient(player, state)
	end
end

-- 弾・追跡情報を破棄してから、街をテンプレートから戻す（そのプレイヤーのアリーナだけ）
local function resetStage(player: Player)
	local pa = arenas[player]
	if not pa then
		return
	end
	BulletService.clear(player)
	pa.dm.setScoreTracker(nil)
	pa.dm.clear()
	StageBuilder.resetTown(pa.ctx)
	pa.townDirty = false
end

local function resetPlay(session: PlayerSession)
	session.shotsFired = 0
	session.shotResults = {}
	session.bestTotal = 0
	session.bestShotIndex = 0
end

local function formatBreakdown(b: Types.ScoreBreakdown): string
	return `total={b.total} (destruction={b.destruction} chain={b.chain} physics={b.physics} target={b.target})`
end

-- プレイ終了：Finished にして PlayResult を送る
local function finishPlay(player: Player, session: PlayerSession, endedEarly: boolean)
	local pa = arenas[player]
	-- 最終リザルトの裏で街が空にならないよう、新品の街を置いた状態で Finished にする
	-- （通常は直前の resetStage で復元済み。未リセット・街がない場合の保険）
	if pa and (pa.townDirty or not StageBuilder.getTown(pa.ctx)) then
		resetStage(player)
	end
	local town = if pa then StageBuilder.getTown(pa.ctx) else nil
	print(`[GameServer] result background town: {if town then #town:GetDescendants() else 0} instances`)
	setState(player, session, "Finished")
	local result: Types.PlayResult = {
		shots = session.shotResults,
		bestShotIndex = session.bestShotIndex,
		bestTotal = session.bestTotal,
		endedEarly = endedEarly,
	}
	print(`[GameServer] play finished: best shot #{result.bestShotIndex} = {result.bestTotal} ({#result.shots} shots, endedEarly={endedEarly})`)
	local r = remotes
	if r then
		r.PlayResult:FireClient(player, result)
	end
end

local function onStart(player: Player)
	local session = sessions[player]
	if not session then
		reject(player, "Start", "no session")
		return
	end
	if not passRateLimit(player, session, "Start") then
		return
	end
	if session.state ~= "Idle" and session.state ~= "Finished" then
		reject(player, "Start", `invalid state {session.state}`)
		return
	end
	-- 新しいセッション。リセット済みの街で即 Aiming（ロード画面なし）
	resetPlay(session)
	local pa = arenas[player]
	if pa and pa.townDirty then
		resetStage(player)
	end
	setState(player, session, "Aiming")
end

local function onBulletEnded(player: Player, shotId: number)
	local session = sessions[player]
	if session and session.state == "InFlight" and session.shotId == shotId then
		session.bulletEnded = true
		session.settledFor = 0
		setState(player, session, "Settling")
	end
end

-- ショット終了：物理ボーナスを確定してショットのスコアを確定し、ShotResult を表示する。
-- ResultDisplayTime 秒後に街をリセットし、残り弾があれば Aiming、なければ Finished へ
local function endShot(player: Player, session: PlayerSession, reason: string)
	print(`[GameServer] shot ended: {reason} ({string.format("%.2f", os.clock() - session.shotStartedAt)}s)`)
	BulletService.clear(player) -- MaxShotTime で終わった場合は弾が残っている
	local pa = arenas[player]
	if pa then
		pa.dm.finalizeAll()
		pa.dm.setScoreTracker(nil) -- これ以降の破壊は加点しない
	end

	local tracker = trackers[player]
	trackers[player] = nil
	local breakdown: Types.ScoreBreakdown = if tracker
		then tracker:getBreakdown()
		else { destruction = 0, chain = 0, physics = 0, target = 0, total = 0 }
	if tracker and Config.ScoreDebugLog then
		print(`[Score] shot #{session.shotsFired} log:`)
		for _, line in tracker:formatLog() do
			print(`[Score]   {line}`)
		end
	end

	local bestBefore = session.bestTotal
	local isBest = session.bestShotIndex == 0 or breakdown.total > session.bestTotal
	if isBest then
		session.bestTotal = breakdown.total
		session.bestShotIndex = session.shotsFired
	end
	local shotResult: Types.ShotResult = {
		shotIndex = session.shotsFired,
		breakdown = breakdown,
		bestBefore = bestBefore,
		isBest = isBest,
		shotsLeft = Config.MaxShots - session.shotsFired,
	}
	table.insert(session.shotResults, shotResult)
	print(`[GameServer] shot #{shotResult.shotIndex} result: {formatBreakdown(breakdown)} best={session.bestTotal}`)

	setState(player, session, "ShotResult")
	local r = remotes
	if r then
		r.ShotResult:FireClient(player, shotResult)
	end

	local shotId = session.shotId
	task.delay(Config.ResultDisplayTime, function()
		local s = sessions[player]
		if not s or s.state ~= "ShotResult" or s.shotId ~= shotId then
			return
		end
		resetStage(player)
		if s.shotsFired >= Config.MaxShots then
			finishPlay(player, s, false)
		else
			setState(player, s, "Aiming")
		end
	end)
end

-- ショット終了の判定：弾が終了し、かつ全破片の静止が SettleTime 続く（導火線中は未静止）、または発射から MaxShotTime 経過
local function updateShots(dt: number)
	for player, session in sessions do
		if session.state == "InFlight" or session.state == "Settling" then
			if os.clock() - session.shotStartedAt >= Config.MaxShotTime then
				endShot(player, session, "MaxShotTime")
			elseif session.bulletEnded then
				local pa = arenas[player]
				if not pa or pa.dm.isSettled() then
					session.settledFor += dt
				else
					session.settledFor = 0
				end
				if session.settledFor >= Config.SettleTime then
					endShot(player, session, "Settled")
				end
			end
		end
	end
end

local function onFire(player: Player, x: unknown, angle: unknown)
	local session = sessions[player]
	if not session then
		reject(player, "Fire", "no session")
		return
	end
	if not passRateLimit(player, session, "Fire") then
		return
	end
	if session.state ~= "Aiming" then
		reject(player, "Fire", `invalid state {session.state}`)
		return
	end
	if session.shotsFired >= Config.MaxShots then
		reject(player, "Fire", `no shots left ({session.shotsFired}/{Config.MaxShots})`)
		return
	end
	if typeof(x) ~= "number" then
		reject(player, "Fire", `x is not a number ({typeof(x)})`)
		return
	end
	if typeof(angle) ~= "number" then
		reject(player, "Fire", `angle is not a number ({typeof(angle)})`)
		return
	end
	if not isFiniteNumber(x) or not isFiniteNumber(angle) then
		reject(player, "Fire", "non-finite value")
		return
	end
	-- 範囲外は拒否する（クランプしない）
	if math.abs(x) > Config.LaunchHalfWidth then
		reject(player, "Fire", `x out of range ({x})`)
		return
	end
	if math.abs(angle) > Config.AimAngleMax then
		reject(player, "Fire", `angle out of range ({angle})`)
		return
	end
	local pa = arenas[player]
	if not pa then
		reject(player, "Fire", "no arena")
		return
	end

	session.shotsFired += 1
	print(`[GameServer] Fire accepted from {player.Name}: shot {session.shotsFired}/{Config.MaxShots} x={x} angle={angle}`)
	session.shotId += 1
	local shotId = session.shotId
	session.shotStartedAt = os.clock()
	session.bulletEnded = false
	session.settledFor = 0
	session.shockwaveUsed = false
	pa.townDirty = true

	local tracker = ScoreTracker.new(SCORE_PARAMS)
	trackers[player] = tracker
	pa.dm.setScoreTracker(tracker)

	setState(player, session, "InFlight")
	BulletService.fire(player, x, angle, function(_reason)
		onBulletEnded(player, shotId)
	end)
end

-- 衝撃波：クライアントからは「押した」という通知だけを受け取る（位置は受け取らない）。
-- 中心はサーバー側の弾の現在位置。発動条件はすべてサーバーで判定する
local function onShockwave(player: Player)
	local session = sessions[player]
	if not session then
		reject(player, "Shockwave", "no session")
		return
	end
	if not passRateLimit(player, session, "Shockwave") then
		return
	end
	if session.state ~= "InFlight" then
		reject(player, "Shockwave", `invalid state {session.state}`)
		return
	end
	if session.shockwaveUsed then
		reject(player, "Shockwave", "already used in this shot")
		return
	end
	local elapsed = os.clock() - session.shotStartedAt
	if elapsed < Config.ShockwaveMinDelay then
		reject(player, "Shockwave", `too early ({string.format("%.3f", elapsed)}s < {Config.ShockwaveMinDelay}s)`)
		return
	end
	local center = BulletService.getBulletPosition(player)
	if not center then
		reject(player, "Shockwave", "no bullet in flight")
		return
	end

	session.shockwaveUsed = true
	print(`[GameServer] Shockwave accepted from {player.Name} at {string.format("%.2f", elapsed)}s`)
	local pa = arenas[player]
	if pa then
		pa.dm.shockwave(center)
	end
end

-- 途中終了：Aiming かつ1発以上撃った後だけ受け付け、即 Finished
local function onEndPlay(player: Player)
	local session = sessions[player]
	if not session then
		reject(player, "EndPlay", "no session")
		return
	end
	if not passRateLimit(player, session, "EndPlay") then
		return
	end
	if session.state ~= "Aiming" then
		reject(player, "EndPlay", `invalid state {session.state}`)
		return
	end
	if session.shotsFired < 1 then
		reject(player, "EndPlay", "no shot fired yet")
		return
	end
	finishPlay(player, session, true)
end

local function addPlayer(player: Player)
	if sessions[player] then
		return
	end
	sessions[player] = {
		state = "Idle",
		lastCall = {},
		shotId = 0,
		shotsFired = 0,
		shotStartedAt = 0,
		bulletEnded = false,
		settledFor = 0,
		shockwaveUsed = false,
		shotResults = {},
		bestTotal = 0,
		bestShotIndex = 0,
	}
end

-- 空いているスロット（0 始まり）。なければ nil
local function findFreeSlot(): number?
	for slot = 0, Config.MaxPlayersPerServer - 1 do
		if usedSlots[slot] == nil then
			return slot
		end
	end
	return nil
end

-- キャラクターを自分のアリーナのフィールドへ出す。倒れたら RespawnTime 後に出し直す（CharacterAutoLoads は使わない。
-- 自動の出現はアリーナができる前に起きることがあり、出現位置も選べないため）
local function watchCharacter(player: Player)
	player.CharacterAdded:Connect(function(character: Model)
		-- 出現直後は位置がまだ確定していないことがあるので、少し待ってから移す
		character:WaitForChild("HumanoidRootPart", 5)
		task.wait()
		local pa = arenas[player]
		if pa and character.Parent then
			StageBuilder.placeCharacterInField(pa.ctx, character)
		end
		local humanoid = character:FindFirstChildOfClass("Humanoid")
		if humanoid then
			humanoid.Died:Connect(function()
				task.delay(Players.RespawnTime, function()
					if arenas[player] and player.Parent and player.Character == character then
						player:LoadCharacter()
					end
				end)
			end)
		end
	end)
end

-- 参加：スロット → 専用アリーナ → 破壊の管理 → 弾の登録 → 原点をクライアントへ（属性）→ キャラクター
local function addArena(player: Player): boolean
	if arenas[player] then
		return true
	end
	local slot = findFreeSlot()
	if not slot then
		warn(`[GameServer] no free arena slot for {player.Name} (max {Config.MaxPlayersPerServer})`)
		player:Kick("このサーバーは満員です。別のサーバーで遊んでください。")
		return false
	end
	usedSlots[slot] = player
	local origin = Vector3.new(slot * Config.ArenaSpacingX, 0, 0)
	local ctx = StageBuilder.createArena(player, origin)
	local r = remotes
	assert(r, "GameServer.addArena called before init")
	local dm = DestructionManager.new({
		owner = player,
		effectRemote = r.Effect,
		popupRemote = r.ScorePopup,
		getTown = function(): Instance?
			return StageBuilder.getTown(ctx)
		end,
		getWelds = function(part: BasePart): { WeldConstraint }
			return StageBuilder.getWelds(ctx, part)
		end,
		getBullets = function(): Instance?
			return ctx.bullets
		end,
	})
	arenas[player] = { slot = slot, ctx = ctx, dm = dm, townDirty = false }
	BulletService.registerArena(player, origin, ctx.walls, ctx.bullets)

	player:SetAttribute("ArenaName", ctx.folder.Name)
	player:SetAttribute("ArenaOrigin", origin) -- クライアントは、これが入ってから照準・カメラを始める
	local spawn = ctx.spawn
	if spawn then
		player.RespawnLocation = spawn
	end
	print(`[GameServer] {player.Name} -> slot {slot} origin X={origin.X}`)

	watchCharacter(player)
	task.spawn(function()
		player:LoadCharacter()
	end)
	return true
end

local function removePlayer(player: Player)
	sessions[player] = nil
	trackers[player] = nil
	local pa = arenas[player]
	arenas[player] = nil
	BulletService.unregisterArena(player)
	if pa then
		pa.dm.destroy()
		StageBuilder.destroyArena(pa.ctx)
		if usedSlots[pa.slot] == player then
			usedSlots[pa.slot] = nil
		end
		print(`[GameServer] {player.Name} left: slot {pa.slot} freed`)
	end
end

function GameServer.init(r: Remotes)
	remotes = r

	-- クライアントから受け取るのは入力（x・角度・押した事実）だけ。スコアや破壊結果は受け取らない
	r.Start.OnServerEvent:Connect(function(player: Player, ...: unknown)
		onStart(player)
	end)
	r.Fire.OnServerEvent:Connect(function(player: Player, x: unknown, angle: unknown)
		onFire(player, x, angle)
	end)
	r.Shockwave.OnServerEvent:Connect(function(player: Player, ...: unknown)
		onShockwave(player) -- 引数は使わない（位置などを送られても無視する）
	end)
	r.EndPlay.OnServerEvent:Connect(function(player: Player, ...: unknown)
		onEndPlay(player)
	end)

	RunService.Heartbeat:Connect(updateShots)

	local function onPlayerAdded(player: Player)
		if addArena(player) then
			addPlayer(player)
		end
	end
	Players.PlayerAdded:Connect(onPlayerAdded)
	for _, player in Players:GetPlayers() do
		task.spawn(onPlayerAdded, player)
	end
	Players.PlayerRemoving:Connect(removePlayer)
end

return GameServer
