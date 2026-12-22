--!strict
-- 破壊・爆発・衝撃波・破片管理・スコア通知（段階4）
-- 「破壊」＝そのパーツに接続している StageWeld をすべて削除し、パーツが外れること。
-- 破壊されて外れたパーツ（破片）は、すべてサーバーが管理する。クライアントは演出だけを担当する。
-- 破壊は ScoreTracker に通知し、破片の物理ボーナスを追跡して、削除の前に必ず確定する。

local CollectionService = game:GetService("CollectionService")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")
local Workspace = game:GetService("Workspace")

local Shared = ReplicatedStorage:WaitForChild("Shared")
local Config = require(Shared:WaitForChild("Config"))

local ScoreTracker = require(script.Parent.ScoreTracker)

-- Phase 7：マルチインスタンス化。プレイヤーごとに DestructionManager.new() で独立したインスタンスを作る
-- （破壊済み・破片・導火線・スコアの追跡はすべてインスタンスごと。演出の通知はそのプレイヤーにだけ送る）
export type Options = {
	owner: Player, -- 演出・ポップアップを送る相手
	effectRemote: RemoteEvent,
	popupRemote: RemoteEvent,
	getTown: () -> Instance?, -- このプレイヤーの街（リセットで入れ替わる）
	getWelds: (part: BasePart) -> { WeldConstraint },
	getBullets: () -> Instance?, -- このプレイヤーの弾の入れ物
	-- Phase 9：図鑑の収集物（タグ Collectible の当たり箱）に、弾が触れたか衝撃波が届いたとき。
	-- 戻り値は「図鑑に新しく登録した」か（演出の出し分け用）。スコアには関与しない
	onCollect: ((hitbox: BasePart) -> boolean)?,
}

export type Manager = {
	shockwave: (center: Vector3) -> (),
	isSettled: () -> boolean,
	finalizeAll: () -> (),
	setScoreTracker: (tracker: ScoreTracker.ScoreTracker?) -> (),
	clear: () -> (),
	destroy: () -> (),
}

-- Collapse：支え（MinSupports）を失って崩落した
-- Debris：飛んできた破片が DebrisImpactSpeed 以上の速さでぶつかった（指示書にない追加仕様。ユーザー決定）
-- Shockwave：衝撃波
type DestroyCause = "Bullet" | "Explosion" | "Collapse" | "Debris" | "Shockwave"

type TagKey = "Normal" | "Fragile" | "Explosive" | "HighValue"

type DebrisEntry = {
	part: BasePart,
	id: string, -- スコア用の一意な ID
	destroyedAt: number, -- os.clock
	finalized: boolean, -- 物理ボーナスを確定済みか（確定は破片ごとに1回だけ）
	removed: boolean,
	touchConnections: { RBXScriptConnection }, -- 破片（と一緒に固定された重り）の衝突検出
}

local DestructionManager = {}

local DESTRUCTIBLE_TAGS = {
	Config.Tags.DestructibleNormal,
	Config.Tags.DestructibleFragile,
	Config.Tags.DestructibleExplosive,
	Config.Tags.DestructibleHighValue,
}

function DestructionManager.new(opts: Options): Manager
	local self = {} :: Manager
	local owner = opts.owner
	local heartbeatConnection: RBXScriptConnection? = nil

	local effectRemote: RemoteEvent? = opts.effectRemote
	local popupRemote: RemoteEvent? = opts.popupRemote
	local lastComboSent = 0 -- 同じ倍率を連続して送らないため
	-- 爆発の処理中だけ数値になる：その爆発で加わった点数の合計（ポップアップ用）
	local explosionPoints: number? = nil
	-- 爆発以外の破壊の点数を、建物ごとに少しの間まとめてから送る（パーツごとに出すと数が多すぎるため。表示だけ）
	type PendingPoints = { points: number, sum: Vector3, count: number, since: number }
	local pendingDestroyPoints: { [string]: PendingPoints } = {}

	-- プレイ中のポップアップ（アイコン＋数値）をクライアントへ送る。表示だけで、スコアには関与しない
	local function sendPopup(kind: "Combo" | "Explosion" | "Destroy" | "Target" | "Total", position: Vector3, value: number)
		local remote = popupRemote
		if not remote then
			return
		end
		if kind == "Combo" then
			if math.abs(value - lastComboSent) < 1e-6 then
				return
			end
			lastComboSent = value
		end
		remote:FireClient(owner, kind, position, value)
	end

	-- パーツ参照を持つテーブル（リセット時に clear() で作り直す）
	local destroyed: { [BasePart]: boolean } = {} -- 破壊済み（再加点しない）
	local debris: { DebrisEntry } = {} -- 古い順
	local debrisByPart: { [BasePart]: DebrisEntry } = {}
	local fuses: { [BasePart]: number } = {} -- 導火線中の Explosive → 爆発する時刻（os.clock）
	local pendingOwnership: { BasePart } = {} -- 次の Heartbeat でサーバー所有にするパーツ
	local pendingImpulses: { { part: BasePart, velocityChange: Vector3 } } = {} -- 次の Heartbeat で与える速度変化
	local partIds: { [BasePart]: string } = {} -- パーツ → スコア用の ID

	-- 現在のショットのスコア（GameServer が発射時に設定し、ショット終了時に外す。nil の間は加点しない）
	local scoreTracker: ScoreTracker.ScoreTracker? = nil
	local idCounter = 0

	local overlapParams = OverlapParams.new()
	overlapParams.FilterType = Enum.RaycastFilterType.Include

	-- ログ用
	local removedByLifetime = 0
	local removedByCap = 0
	local peakDebris = 0
	local lastLogAt = 0
	local lastLogged = ""

	local function isDestructible(part: BasePart): boolean
		for _, tag in DESTRUCTIBLE_TAGS do
			if CollectionService:HasTag(part, tag) then
				return true
			end
		end
		return false
	end

	-- タグ名 → Config のタグ別表のキー
	local TAG_KEYS: { { tag: string, key: TagKey } } = {
		{ tag = Config.Tags.DestructibleNormal, key = "Normal" },
		{ tag = Config.Tags.DestructibleFragile, key = "Fragile" },
		{ tag = Config.Tags.DestructibleExplosive, key = "Explosive" },
		{ tag = Config.Tags.DestructibleHighValue, key = "HighValue" },
	}

	-- パーツに付いている Destructible_* タグのうち、衝撃波の半径が最大のもの（効果は最も遠くまで効くタグに従う）
	local function shockwaveTagOf(part: BasePart): TagKey?
		local best: TagKey? = nil
		local bestRadius = -1
		for _, entry in TAG_KEYS do
			if CollectionService:HasTag(part, entry.tag) then
				local r = Config.ShockwaveRadiusByTag[entry.key]
				if r > bestRadius then
					best = entry.key
					bestRadius = r
				end
			end
		end
		return best
	end

	local function isExplosive(part: BasePart): boolean
		return CollectionService:HasTag(part, Config.Tags.DestructibleExplosive)
	end

	local function isCollectible(part: BasePart): boolean
		return CollectionService:HasTag(part, Config.Tags.Collectible)
	end

	local function setServerOwned(part: BasePart)
		if part.Parent and not part.Anchored then
			local ok = part:CanSetNetworkOwnership()
			if ok then
				part:SetNetworkOwner(nil)
			end
		end
	end

	local function refreshOverlapParams(): boolean
		local town = opts.getTown()
		if not town then
			return false
		end
		overlapParams.FilterDescendantsInstances = { town }
		return true
	end

	local function activeDebrisCount(): number
		local n = 0
		for _, entry in debris do
			if not entry.removed then
				n += 1
			end
		end
		return n
	end

	-- 物理ボーナスの確定。破片ごとに1回だけ（削除と確定は別の処理。削除の前に必ず呼ばれる）
	local function finalizeDebris(entry: DebrisEntry)
		if entry.finalized then
			return
		end
		entry.finalized = true
		local tracker = scoreTracker
		if tracker then
			tracker:finalizePhysics(entry.id)
		end
	end

	-- パーツの基本価値：属性 BaseValue があればそれ、なければ付いているタグの既定値の最大
	local function baseValueOf(part: BasePart): number
		local attr = part:GetAttribute("BaseValue")
		if typeof(attr) == "number" then
			return attr
		end
		local best = 0
		for _, entry in TAG_KEYS do
			if CollectionService:HasTag(part, entry.tag) then
				best = math.max(best, Config.BaseValueByTag[entry.key])
			end
		end
		return best
	end

	-- パーツの下面の、床面からの高さ（回転を考慮した縦方向の半分の厚みで計算）
	local function bottomAboveFloor(part: BasePart): number
		local cf = part.CFrame
		local s = part.Size
		local halfY = 0.5 * (math.abs(cf.RightVector.Y) * s.X + math.abs(cf.UpVector.Y) * s.Y + math.abs(cf.LookVector.Y) * s.Z)
		return part.Position.Y - halfY - Config.FloorTopY
	end

	local function idOf(part: BasePart): string
		local id = partIds[part]
		if not id then
			idCounter += 1
			local building = part:GetAttribute("BuildingId")
			id = `{if typeof(building) == "string" then building else "?"}/{part.Name}#{idCounter}`
			partIds[part] = id
		end
		return id
	end

	-- 破片の物理ボーナスの追跡（毎 Heartbeat。破片は MaxDebris 個までなので追跡も同数まで）
	local function trackDebrisPhysics(dt: number)
		local tracker = scoreTracker
		if not tracker then
			return
		end
		for _, entry in debris do
			local part = entry.part
			if not entry.removed and not entry.finalized and part.Parent then
				local p = part.Position
				tracker:updatePhysics(entry.id, p.X, p.Y, p.Z, bottomAboveFloor(part), dt)
			end
		end
	end

	-- 破片の削除。必ず確定してから削除する（確定と削除は別の処理）
	local function removeDebris(entry: DebrisEntry)
		if entry.removed then
			return
		end
		finalizeDebris(entry)
		entry.removed = true
		for _, conn in entry.touchConnections do
			conn:Disconnect()
		end
		entry.touchConnections = {}
		debrisByPart[entry.part] = nil
		fuses[entry.part] = nil
		entry.part:Destroy()
	end

	local function startFuse(part: BasePart, seconds: number)
		local at = os.clock() + seconds
		local current = fuses[part]
		if current == nil or at < current then
			fuses[part] = at
			-- クライアントの予兆演出（点滅・振動・黒煙）用。判定には使わない
			part:SetAttribute(Config.Attributes.FuseUntil, Workspace:GetServerTimeNow() + seconds)
		end
	end

	-- 上限を超えたら古いものから削除する（導火線中の Explosive は後回し）
	local function enforceDebrisCap()
		local count = activeDebrisCount()
		while count > Config.MaxDebris do
			local victim: DebrisEntry? = nil
			for _, entry in debris do
				if not entry.removed and fuses[entry.part] == nil then
					victim = entry
					break
				end
			end
			if not victim then
				for _, entry in debris do
					if not entry.removed then
						victim = entry
						break
					end
				end
			end
			if not victim then
				return
			end
			removeDebris(victim)
			removedByCap += 1
			count -= 1
		end
	end

	-- 支えの数：そのパーツから張った（パーツ自身が親の）StageWeld のうち、残っているもの
	local function countSupports(part: BasePart): number
		local n = 0
		for _, weld in opts.getWelds(part) do
			if weld.Parent == part then
				n += 1
			end
		end
		return n
	end

	-- パーツを破壊する（StageWeld をすべて削除して外す）。新たに破壊したら true
	local destroyPart: (part: BasePart, cause: DestroyCause) -> boolean

	-- 溶接が減った隣のパーツのうち、属性 MinSupports を持ち、支えがそれを下回ったものを崩落させる
	local function checkCollapse(neighbors: { BasePart })
		for _, other in neighbors do
			local minSupports = other:GetAttribute("MinSupports")
			if typeof(minSupports) == "number" and not destroyed[other] and countSupports(other) < minSupports then
				destroyPart(other, "Collapse")
			end
		end
	end

	function destroyPart(part: BasePart, cause: DestroyCause): boolean
		if destroyed[part] or not part.Parent or not isDestructible(part) then
			return false
		end
		destroyed[part] = true
		part:SetAttribute(Config.Attributes.DestroyedBy, cause) -- クライアントの材質別の破壊演出用

		local neighbors: { BasePart } = {}
		for _, weld in opts.getWelds(part) do
			if weld.Parent then
				local other = if weld.Part0 == part then weld.Part1 else weld.Part0
				weld:Destroy()
				if other then
					table.insert(neighbors, other)
				end
			end
		end
		-- 外れたパーツと、溶接が減った隣のパーツ（アンカーから外れた可能性がある）をサーバー所有にする。
		-- 溶接を消した直後はアセンブリが更新されていないことがあるので、次の Heartbeat で行う
		table.insert(pendingOwnership, part)
		for _, other in neighbors do
			table.insert(pendingOwnership, other)
		end

		local id = idOf(part)
		local entry: DebrisEntry = { part = part, id = id, destroyedAt = os.clock(), finalized = false, removed = false, touchConnections = {} }
		table.insert(debris, entry)
		debrisByPart[part] = entry

		-- 崩落したパーツに倒れる向き（属性 ToppleDirection）があれば、その向きへ押す（ドミノ倒しのきっかけ）。
		-- 溶接を消した直後はアセンブリが更新されていないので、次の Heartbeat で与える
		local topple = part:GetAttribute("ToppleDirection")
		if cause == "Collapse" and typeof(topple) == "Vector3" and topple.Magnitude > 1e-6 then
			table.insert(pendingImpulses, { part = part, velocityChange = topple.Unit * Config.CollapseToppleVelocity })
		end

		-- スコア：破壊スコア・連鎖ボーナス・ターゲットボーナス（物理ボーナスの追跡もここで始まる）
		local tracker = scoreTracker
		if tracker then
			local building = part:GetAttribute("BuildingId")
			local p = part.Position
			local targetBefore = tracker.targetAwarded
			local points = tracker:recordDestruction({
				id = id,
				buildingId = if typeof(building) == "string" then building else "?",
				baseValue = baseValueOf(part),
				isGolden = part:GetAttribute("GoldenTarget") == true,
				cause = cause,
				time = entry.destroyedAt,
				x = p.X,
				y = p.Y,
				z = p.Z,
			})
			-- プレイ中のポップアップ（表示だけ。スコアはサーバーで確定済み）
			-- 黄金ターゲットのボーナスは「ターゲット +20,000」として壊した場所に別に出す
			if tracker.targetAwarded and not targetBefore then
				local bonus = math.round(Config.GoldenBonus)
				sendPopup("Target", p, bonus)
				points -= bonus
			end
			if explosionPoints then
				explosionPoints += points -- 爆発の合計は、爆発の処理が終わってからまとめて送る
			elseif points > 0 then
				local key = if typeof(building) == "string" then building else "?"
				local pending = pendingDestroyPoints[key]
				if pending then
					pending.points += points
					pending.sum += p
					pending.count += 1
				else
					pendingDestroyPoints[key] = { points = points, sum = p, count = 1, since = os.clock() }
				end
			end
			if tracker.combo >= 2 then
				sendPopup("Combo", p, tracker:comboMultiplier())
			else
				lastComboSent = 0 -- コンボが途切れた
			end
		end

		-- 破片の衝突：一定以上の相対速度でぶつかった、まだ壊れていないパーツを壊す。
		-- 一緒に固定された重り（子の破壊対象外パーツ。倒れるときの先端になる）も、同じようにぶつかった相手を壊す。
		-- 速さは接触したパーツの位置での速度（傾いて倒れるときは、重心より先端のほうが速い）
		local function watchImpacts(toucher: BasePart)
			-- 属性 ImpactMemory の破片（転がる大岩）：固定されたパーツにぶつかると、Touched の時点ではもう跳ね返って遅くなっているので、
			-- 直近 0.3 秒の最高の速さも衝突の速さとして使う
			local memory = toucher:GetAttribute(Config.Attributes.ImpactMemory) == true
			local peakSpeed, peakAt = 0, 0
			if memory then
				table.insert(entry.touchConnections, RunService.Heartbeat:Connect(function()
					local v = toucher.AssemblyLinearVelocity.Magnitude
					local now = os.clock()
					if v >= peakSpeed or now - peakAt > 0.3 then
						peakSpeed, peakAt = v, now
					end
				end))
			end
			table.insert(entry.touchConnections, toucher.Touched:Connect(function(other: BasePart)
				if entry.removed or destroyed[other] or not isDestructible(other) then
					return
				end
				if other:GetAttribute(Config.Attributes.IgnoreDebris) == true then
					return -- Phase 9：上の全部を支える大きなパーツは、破片では壊れない（支え・爆発・衝撃波・弾では壊れる）
				end
				local relativeSpeed = (toucher:GetVelocityAtPosition(toucher.Position) - other.AssemblyLinearVelocity).Magnitude
				if memory and os.clock() - peakAt <= 0.3 then
					relativeSpeed = math.max(relativeSpeed, peakSpeed - other.AssemblyLinearVelocity.Magnitude)
				end
				if relativeSpeed >= Config.DebrisImpactSpeed then
					if destroyPart(other, "Debris") then
						print(`[Destruction] debris impact: {toucher.Name} -> {other.Name} (speed={string.format("%.1f", relativeSpeed)})`)
					end
				end
			end))
		end
		watchImpacts(part)
		for _, child in part:GetChildren() do
			if child:IsA("BasePart") and not isDestructible(child) then
				watchImpacts(child)
			end
		end

		if isExplosive(part) then
			local fuse: number
			if cause == "Explosion" or cause == "Shockwave" then
				-- 誘爆・衝撃波は短い導火線。長いと吹き飛んだ先（画面外）で爆発して、当たったのに爆発しないように見える
				fuse = Config.ChainFuse
			else
				local attr = part:GetAttribute("Fuse")
				fuse = if typeof(attr) == "number" then attr else Config.ExplosionFuse
			end
			startFuse(part, fuse)
		end

		enforceDebrisCap()
		peakDebris = math.max(peakDebris, activeDebrisCount())

		checkCollapse(neighbors)
		return true
	end

	-- 速度変化を与える。溶接を消した同じフレームでは、パーツがまだ「アンカーされた土台と一体」のまま扱われ、
	-- 衝撃が効かないことがある。そのため次の Heartbeat（物理ステップでアセンブリが更新された後）に適用する
	local function applyVelocityChange(part: BasePart, direction: Vector3, amount: number)
		if direction.Magnitude < 1e-6 then
			return
		end
		table.insert(pendingImpulses, { part = part, velocityChange = direction.Unit * amount })
	end

	-- 前のフレームで予約した、サーバー所有の設定と速度変化を適用する
	local function processPending()
		local ownership = pendingOwnership
		local impulses = pendingImpulses
		pendingOwnership = {}
		pendingImpulses = {}
		for _, part in ownership do
			setServerOwned(part)
		end
		for _, item in impulses do
			local part = item.part
			if part.Parent and not part.Anchored then
				part:ApplyImpulse(item.velocityChange * part.AssemblyMass)
			end
		end
	end

	local function sendEffect(kind: string, position: Vector3, radius: number)
		local remote = effectRemote
		if remote then
			remote:FireClient(owner, kind, position, radius)
		end
	end

	-- Phase 9：図鑑の収集物を集める（弾が触れた・衝撃波が届いたときだけ。ショット中だけ）。
	-- 収集物（当たり箱と見た目）は消すだけで、スコア・連鎖・破片・物理には関わらない。演出も出さない
	-- （新しく集めた数は、最終結果に出す）
	-- reflections は、触れた弾（衝撃波なら発動した弾）が壁で反射した回数
	local function collect(hitbox: BasePart, cause: "Bullet" | "Shockwave", reflections: number)
		if not scoreTracker or not hitbox.Parent then
			return
		end
		if hitbox:GetAttribute(Config.Attributes.NeedsReflection) == true and reflections < 1 then
			return -- 隅の収集物は、反射した弾でだけ集まる
		end
		local onCollect = opts.onCollect
		local isNew = if onCollect then onCollect(hitbox) else false
		local item = hitbox.Parent
		if item and item:IsA("Model") then
			item:Destroy()
		else
			hitbox:Destroy()
		end
		print(`[Destruction] collected {hitbox:GetAttribute("CatalogId")} by {cause} (new={isNew})`)
	end

	-- 爆発（スクリプト実装。Explosion インスタンスは使わない）
	local function explode(part: BasePart)
		fuses[part] = nil
		if not part.Parent then
			return
		end
		local center = part.Position
		local sourceName = if part.Parent then part.Parent.Name else part.Name -- 建物（Model）名。削除前に取る
		local entry = debrisByPart[part]
		if entry then
			removeDebris(entry) -- 爆発したパーツ自身は消える（確定してから削除）
		end

		-- Phase 9：パーツごとの爆発の半径（城の火薬庫など）。なければ共通の値
		local radiusAttr = part:GetAttribute(Config.Attributes.ExplosionRadius)
		local radius = if typeof(radiusAttr) == "number" and radiusAttr > 0 then radiusAttr else Config.ExplosionRadius
		sendEffect("Explosion", center, radius)
		if not refreshOverlapParams() then
			return
		end

		local newlyDestroyed = 0
		local pushed = 0
		explosionPoints = 0
		for _, hit in Workspace:GetPartBoundsInRadius(center, radius, overlapParams) do
			if isDestructible(hit) then
				if isExplosive(hit) and destroyed[hit] and fuses[hit] ~= nil then
					startFuse(hit, Config.ChainFuse) -- すでに導火線中なら誘爆で早める
				end
				if destroyPart(hit, "Explosion") then
					newlyDestroyed += 1
				end
				local dir = hit.Position - center
				if dir.Magnitude < 1e-3 then
					dir = Vector3.yAxis
				end
				local key = shockwaveTagOf(hit)
				local factor = if key then Config.ExplosionForceByTag[key] else 1
				applyVelocityChange(hit, dir, Config.ExplosionVelocityChange * factor)
				pushed += 1
			end
		end
		local gained = explosionPoints or 0
		explosionPoints = nil
		if gained > 0 then
			sendPopup("Explosion", center, gained)
		end
		print(`[Destruction] explosion of {sourceName} at X={string.format("%.1f", center.X)} Z={string.format("%.1f", center.Z)}: destroyed={newlyDestroyed} pushed={pushed}`)
		-- 確認用：範囲の外で誘爆しなかった、まだ爆発していない Explosive と距離（中心から外接箱まで）
		local town = opts.getTown()
		if town then
			for _, other in town:GetDescendants() do
				if other:IsA("BasePart") and other ~= part and isExplosive(other) and not (destroyed[other] and fuses[other] == nil) then
					local lp = other.CFrame:PointToObjectSpace(center)
					local half = other.Size / 2
					local clamped = Vector3.new(math.clamp(lp.X, -half.X, half.X), math.clamp(lp.Y, -half.Y, half.Y), math.clamp(lp.Z, -half.Z, half.Z))
					local dist = (lp - clamped).Magnitude
					if dist > radius then
						print(`[Destruction]   not reached: {other.Parent and other.Parent.Name or "?"}.{other.Name} distance={string.format("%.1f", dist)} > {radius}`)
					end
				end
			end
		end
	end

	-- 点からパーツの実際の形（直方体・円柱・球）までの距離（内部なら 0）。
	-- GetPartBoundsInRadius は外接する箱で判定するため、円柱の角などで「当たっていないのに接触」になる。これで絞り込む
	local function distanceToPart(part: BasePart, point: Vector3): number
		local lp = part.CFrame:PointToObjectSpace(point)
		local half = part.Size / 2
		local shape = if part:IsA("Part") then part.Shape else Enum.PartType.Block
		if shape == Enum.PartType.Ball then
			return math.max(0, lp.Magnitude - math.min(half.X, half.Y, half.Z))
		elseif shape == Enum.PartType.Cylinder then
			-- 軸は X。断面は YZ 平面の円
			local axial = math.clamp(lp.X, -half.X, half.X)
			local radial = Vector2.new(lp.Y, lp.Z)
			local radius = math.min(half.Y, half.Z)
			if radial.Magnitude > radius then
				radial = radial.Unit * radius
			end
			return (lp - Vector3.new(axial, radial.X, radial.Y)).Magnitude
		end
		local closest = Vector3.new(
			math.clamp(lp.X, -half.X, half.X),
			math.clamp(lp.Y, -half.Y, half.Y),
			math.clamp(lp.Z, -half.Z, half.Z)
		)
		return (lp - closest).Magnitude
	end

	-- 衝撃波（中心はサーバー側の弾の現在位置。呼び出し側が検証してから呼ぶ）。
	-- タグ別の半径内のパーツを破壊し、中心から外向き＋上向き成分に、タグ別係数を掛けた速度変化を与える。
	-- Explosive は導火線を開始する（destroyPart の通常の処理）
	local function shockwave(center: Vector3)
		local maxRadius = 0
		for _, r in Config.ShockwaveRadiusByTag do
			maxRadius = math.max(maxRadius, r)
		end
		sendEffect("Shockwave", center, maxRadius)
		if not refreshOverlapParams() then
			return
		end

		local newlyDestroyed = 0
		local pushed = 0
		-- 衝撃波を出した弾の反射回数（弾の入れ物にある弾の最大。弾は1発ずつ）
		local reflections = 0
		local container = opts.getBullets()
		if container then
			for _, bullet in container:GetChildren() do
				local n = bullet:GetAttribute(Config.Attributes.Reflections)
				if typeof(n) == "number" then
					reflections = math.max(reflections, n)
				end
			end
		end
		local hits = Workspace:GetPartBoundsInRadius(center, maxRadius, overlapParams)
		-- 先に収集物を集める。破壊を先にすると、崩落の連鎖で破片の上限を超え、屋根の上の収集物が屋根ごと消されることがあるため
		-- （建物の破壊の順番・結果は、収集物を飛ばすだけで変わらない）
		for _, hit in hits do
			if isCollectible(hit) and distanceToPart(hit, center) <= Config.Collectibles.ShockwaveRadius then
				collect(hit, "Shockwave", reflections)
			end
		end
		for _, hit in hits do
			if isCollectible(hit) then
				continue
			end
			local key = shockwaveTagOf(hit)
			if key and distanceToPart(hit, center) <= Config.ShockwaveRadiusByTag[key] then
				if isExplosive(hit) and destroyed[hit] and fuses[hit] ~= nil then
					startFuse(hit, Config.ChainFuse) -- すでに導火線中（弾が当たった等）なら早める
				end
				if destroyPart(hit, "Shockwave") then
					newlyDestroyed += 1
					if isExplosive(hit) then
						print(`[Destruction] shockwave ignited {hit.Name} (fuse={Config.ChainFuse}s)`)
					end
				end
				local outward = hit.Position - center
				outward = Vector3.new(outward.X, 0, outward.Z)
				outward = if outward.Magnitude > 1e-3 then outward.Unit else Vector3.zero
				local dir = outward + Vector3.yAxis * Config.ShockwaveUpwardRatio
				applyVelocityChange(hit, dir, Config.ShockwaveVelocityChange * Config.ShockwaveForceByTag[key])
				pushed += 1
			end
		end
		print(`[Destruction] shockwave at X={string.format("%.1f", center.X)} Z={string.format("%.1f", center.Z)}: destroyed={newlyDestroyed} pushed={pushed}`)
	end

	-- 弾ごとの前フレームの位置と速度（接触の区間判定用）
	local lastBulletSample: { [BasePart]: { pos: Vector3, vel: Vector3 } } = {}

	-- 弾の接触：接触した（まだ壊れていない）パーツ1つを破壊する。
	-- 判定は Heartbeat ごとだが、弾は1フレームに数 stud 進み、物理はフレームの途中で衝突させて弾を逸らす。
	-- そこで「前フレームの位置から、前フレームの速度で進むはずだった区間」と「現在位置」を細かく区切って調べ、
	-- 実際の形との距離が「弾の半径＋BulletContactMargin」以内のパーツを接触とする（候補は GetPartBoundsInRadius で集める）
	local function processBulletContacts(dt: number)
		local container = opts.getBullets()
		if not container or not refreshOverlapParams() then
			lastBulletSample = {}
			return
		end
		local reach = Config.BulletRadius + Config.BulletContactMargin
		local nextSample: { [BasePart]: { pos: Vector3, vel: Vector3 } } = {}

		for _, bullet in container:GetChildren() do
			if bullet:IsA("BasePart") then
				local current = bullet.Position
				local v = bullet.AssemblyLinearVelocity
				local currentVel = Vector3.new(v.X, 0, v.Z)

				-- 調べる点：前フレームから進むはずだった区間 ＋ 現在位置
				local points: { Vector3 } = {}
				local last = lastBulletSample[bullet]
				if last then
					local travel = last.vel * dt
					local n = math.max(1, math.ceil(travel.Magnitude / Config.BulletContactSampleStep))
					for k = 1, n do
						table.insert(points, last.pos + travel * (k / n))
					end
				end
				table.insert(points, current)

				-- 候補を集める（区間全体を覆う球）
				local first = points[1]
				local center = (first + current) / 2
				local span = (current - first).Magnitude / 2
				for _, p in points do
					span = math.max(span, (p - center).Magnitude)
				end

				local nearest: BasePart? = nil
				local nearestDist = math.huge
				for _, hit in Workspace:GetPartBoundsInRadius(center, span + reach, overlapParams) do
					if isCollectible(hit) then
						-- 図鑑の収集物：触れたら集める（破壊する1つのパーツの選択には加えない。スコアと弾の動きを変えないため）
						for _, p in points do
							if distanceToPart(hit, p) <= reach then
								local n = bullet:GetAttribute(Config.Attributes.Reflections)
								collect(hit, "Bullet", if typeof(n) == "number" then n else 0)
								break
							end
						end
					elseif not destroyed[hit] and isDestructible(hit) then
						for _, p in points do
							local d = distanceToPart(hit, p)
							if d <= reach and d < nearestDist then
								nearest = hit
								nearestDist = d
							end
						end
					end
				end

				if nearest and destroyPart(nearest, "Bullet") then
					local dir = if currentVel.Magnitude > 1e-3 then currentVel elseif last then last.vel else currentVel
					-- Explosive は導火線（ExplosionFuse）の間に遠くへ飛ばないよう、押す力を弱める（近くの爆発物へ誘爆できるように）
					local ratio = if isExplosive(nearest) then Config.BulletImpactExplosiveRatio else 1
					applyVelocityChange(nearest, dir, Config.BulletImpactVelocityChange * ratio)
				end

				nextSample[bullet] = {
					pos = current,
					vel = if currentVel.Magnitude > 1e-3 then currentVel elseif last then last.vel else currentVel,
				}
			end
		end
		lastBulletSample = nextSample
	end

	local function processFuses()
		local now = os.clock()
		local due: { BasePart } = {}
		for part, at in fuses do
			if now >= at then
				table.insert(due, part)
			end
		end
		for _, part in due do
			explode(part)
		end
	end

	local function processDebrisLifetime()
		local now = os.clock()
		for _, entry in debris do
			-- 導火線中の Explosive は寿命で消さない（爆発で消える）
			-- 属性 Shatter の破片（巨像の石像）は、見た目が砕け散るので、判定用の箱は早く片付ける
			-- （箱が残ると、上にある円盤などがその上に乗ったまま宙に浮いて見える）
			local shatterAttr = entry.part:GetAttribute(Config.Attributes.Shatter)
			local lifetime = if typeof(shatterAttr) == "number" and shatterAttr > 0 then Config.ShatterRemoveDelay else Config.DebrisLifetime
			if not entry.removed and fuses[entry.part] == nil and now - entry.destroyedAt >= lifetime then
				removeDebris(entry)
				removedByLifetime += 1
			end
		end
		-- 削除済みを詰める
		local kept: { DebrisEntry } = {}
		for _, entry in debris do
			if not entry.removed then
				table.insert(kept, entry)
			end
		end
		debris = kept
	end

	local function logDebris()
		local now = os.clock()
		if now - lastLogAt < Config.DebrisLogInterval then
			return
		end
		lastLogAt = now
		local active = #debris
		local fuseCount = 0
		for _ in fuses do
			fuseCount += 1
		end
		local text = `active={active} peak={peakDebris}/{Config.MaxDebris} removed(lifetime={removedByLifetime}, cap={removedByCap}) fuses={fuseCount}`
		if text ~= lastLogged then
			lastLogged = text
			print(`[Destruction] debris {text}`)
		end
	end

	-- 建物ごとにまとめた破壊の点数を、まとめ始めてから PopupGatherTime 秒たったら、壊れた場所の平均の位置へ送る
	local function flushDestroyPoints()
		local now = os.clock()
		for key, pending in pendingDestroyPoints do
			if now - pending.since >= Config.PopupGatherTime then
				pendingDestroyPoints[key] = nil
				sendPopup("Destroy", pending.sum / pending.count, pending.points)
			end
		end
	end

	-- ショット中の合計スコアを、変わったときだけ ScoreSyncInterval ごとに送る（リアルタイムスコア表示用）
	local lastTotalSent = 0
	local lastTotalSentAt = 0
	local function syncTotal()
		local tracker = scoreTracker
		if not tracker then
			return
		end
		local total = tracker:getBreakdown().total
		local now = os.clock()
		if total ~= lastTotalSent and now - lastTotalSentAt >= Config.ScoreSyncInterval then
			lastTotalSent = total
			lastTotalSentAt = now
			sendPopup("Total", Vector3.zero, total)
		end
	end

	heartbeatConnection = RunService.Heartbeat:Connect(function(dt: number)
		processPending()
		processBulletContacts(dt)
		processFuses()
		trackDebrisPhysics(dt)
		processDebrisLifetime()
		logDebris()
		syncTotal()
		flushDestroyPoints()
	end)

	-- 衝撃波を発動する（GameServer が発動条件を検証してから呼ぶ）
	function self.shockwave(center: Vector3)
		shockwave(center)
	end

	-- ショットが落ち着いたか：導火線中の Explosive がなく、全破片の速度が SettleSpeed 以下
	function self.isSettled(): boolean
		if next(fuses) ~= nil then
			return false
		end
		for _, entry in debris do
			if not entry.removed and entry.part.Parent and entry.part.AssemblyLinearVelocity.Magnitude > Config.SettleSpeed then
				return false
			end
		end
		return true
	end

	-- 残っている破片の物理ボーナスをすべて確定する（ショット終了時）
	function self.finalizeAll()
		for _, entry in debris do
			if not entry.removed then
				finalizeDebris(entry)
			end
		end
		local tracker = scoreTracker
		if tracker then
			tracker:finalizeAll() -- 念のため、追跡中で確定していないものも確定する
		end
	end

	-- 加点先の ScoreTracker を設定する（発射時に新しいもの、ショット終了時に nil）
	function self.setScoreTracker(tracker: ScoreTracker.ScoreTracker?)
		scoreTracker = tracker
		lastTotalSent = 0 -- 新しいショットは 0 から送る
		lastTotalSentAt = 0
	end

	-- 追跡情報をすべて破棄する（リセット前に呼ぶ。破片のインスタンスは街ごと Destroy される）
	function self.clear()
		for _, entry in debris do
			for _, conn in entry.touchConnections do
				conn:Disconnect()
			end
		end
		destroyed = {}
		debris = {}
		debrisByPart = {}
		fuses = {}
		lastBulletSample = {}
		pendingOwnership = {}
		pendingImpulses = {}
		partIds = {}
		removedByLifetime = 0
		removedByCap = 0
		peakDebris = 0
		lastLogged = ""
		lastComboSent = 0
		explosionPoints = nil
	end

	-- インスタンスを破棄する（プレイヤーが抜けたとき。街・破片のインスタンスは呼び出し側が Destroy する）
	function self.destroy()
		local conn = heartbeatConnection
		if conn then
			conn:Disconnect()
			heartbeatConnection = nil
		end
		self.setScoreTracker(nil)
		self.clear()
	end

	return self
end

return DestructionManager
