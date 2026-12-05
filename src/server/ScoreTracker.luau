--!strict
-- スコア計算（Roblox API に依存しない純 Luau。Vector3 や Config も使わず、数値と表だけで動く）
-- 1ショットにつき1つ作る。内訳は4種類だけで、すべての加点がどれか1つに分類される：
--   destruction（破壊スコア）＝ パーツの基本価値
--   chain（連鎖ボーナス）    ＝ 基本価値 ×（コンボ倍率 − 1）
--   physics（物理ボーナス）  ＝ 破片の移動距離・上昇・滞空時間から計算（パーツごと・建物ごとに上限）
--   target（ターゲットボーナス）＝ 黄金ターゲットの破壊時に GoldenBonus（1回のみ）
--   total ＝ 上の4つの合計
-- 各加点は加える時点で整数に丸めるので、total は常に4つの合計と一致する。

export type Params = {
	comboWindow: number, -- 直前の破壊からこの秒数以内ならコンボ継続
	comboStep: number,
	comboMax: number,
	goldenBonus: number,
	distanceWeight: number,
	heightWeight: number,
	airWeight: number,
	physicsPerPartCap: number,
	physicsPerBuildingCap: number,
	airborneHeight: number, -- 下面が床からこの高さ以上離れている間を滞空とみなす
}

export type Breakdown = {
	destruction: number,
	chain: number,
	physics: number,
	target: number,
	total: number,
}

export type DestructionInfo = {
	id: string, -- パーツを一意に表す文字列
	buildingId: string,
	baseValue: number,
	isGolden: boolean,
	cause: string, -- 破壊の原因（ログ用）
	time: number, -- 秒（単調増加する時計）
	x: number,
	y: number,
	z: number,
}

export type LogEntry = {
	kind: "destruction" | "chain" | "physics" | "target" | "ignored",
	id: string,
	points: number,
	detail: string,
}

type PhysicsTrack = {
	buildingId: string,
	startX: number,
	startY: number,
	startZ: number,
	maxDistance: number,
	maxHeight: number,
	airTime: number,
	finalized: boolean,
}

local ScoreTracker = {}
ScoreTracker.__index = ScoreTracker

export type ScoreTracker = typeof(setmetatable(
	{} :: {
		params: Params,
		breakdown: Breakdown,
		scored: { [string]: boolean },
		tracks: { [string]: PhysicsTrack },
		buildingPhysics: { [string]: number },
		combo: number,
		lastDestroyTime: number?,
		targetAwarded: boolean,
		log: { LogEntry },
	},
	ScoreTracker
))

local function round(x: number): number
	return math.floor(x + 0.5)
end

function ScoreTracker.new(params: Params): ScoreTracker
	local self = setmetatable({
		params = params,
		breakdown = { destruction = 0, chain = 0, physics = 0, target = 0, total = 0 },
		scored = {},
		tracks = {},
		buildingPhysics = {},
		combo = 0,
		lastDestroyTime = nil,
		targetAwarded = false,
		log = {},
	}, ScoreTracker)
	return self
end

function ScoreTracker.add(self: ScoreTracker, kind: "destruction" | "chain" | "physics" | "target", id: string, points: number, detail: string)
	if points <= 0 then
		return
	end
	local b = self.breakdown
	b[kind] += points
	b.total = b.destruction + b.chain + b.physics + b.target
	table.insert(self.log, { kind = kind, id = id, points = points, detail = detail })
end

-- コンボ倍率 = min(ComboMax, 1 + ComboStep × (コンボ数 − 1))
function ScoreTracker.comboMultiplier(self: ScoreTracker): number
	return math.min(self.params.comboMax, 1 + self.params.comboStep * (self.combo - 1))
end

-- パーツが破壊されたことを記録し、破壊スコア・連鎖ボーナス・ターゲットボーナスを加える。
-- 同じ id の2回目以降は加点しない（ログに残す）。物理ボーナスの追跡もここで始める。戻り値は加えた点数
function ScoreTracker.recordDestruction(self: ScoreTracker, info: DestructionInfo): number
	if self.scored[info.id] then
		table.insert(self.log, { kind = "ignored", id = info.id, points = 0, detail = "duplicate destruction ignored" })
		return 0
	end
	self.scored[info.id] = true

	-- コンボ：直前の破壊から ComboWindow 秒以内なら +1、超えていれば 1 に戻す
	local last = self.lastDestroyTime
	if last ~= nil and info.time - last <= self.params.comboWindow then
		self.combo += 1
	else
		self.combo = 1
	end
	self.lastDestroyTime = info.time
	local multiplier = self:comboMultiplier()

	local before = self.breakdown.total
	local base = round(info.baseValue)
	self:add("destruction", info.id, base, `cause={info.cause}`)
	self:add("chain", info.id, round(info.baseValue * (multiplier - 1)), `combo={self.combo} x{string.format("%.1f", multiplier)}`)
	if info.isGolden and not self.targetAwarded then
		self.targetAwarded = true
		self:add("target", info.id, round(self.params.goldenBonus), "golden target")
	end

	self.tracks[info.id] = {
		buildingId = info.buildingId,
		startX = info.x,
		startY = info.y,
		startZ = info.z,
		maxDistance = 0,
		maxHeight = 0,
		airTime = 0,
		finalized = false,
	}
	return self.breakdown.total - before
end

-- 物理ボーナスの追跡を更新する（破片ごとに毎フレーム）。
-- 最大水平距離・最大上昇（破壊時の高さからの上昇）・滞空時間（下面が床から AirborneHeight 以上離れている間）
function ScoreTracker.updatePhysics(self: ScoreTracker, id: string, x: number, y: number, z: number, bottomAboveFloor: number, dt: number)
	local track = self.tracks[id]
	if not track or track.finalized then
		return
	end
	local dx = x - track.startX
	local dz = z - track.startZ
	track.maxDistance = math.max(track.maxDistance, math.sqrt(dx * dx + dz * dz))
	track.maxHeight = math.max(track.maxHeight, y - track.startY)
	if bottomAboveFloor >= self.params.airborneHeight then
		track.airTime += dt
	end
end

-- 物理ボーナスを確定して加える（破片ごとに1回だけ。破片を削除する前に必ず呼ぶ）。戻り値は加えた点数
function ScoreTracker.finalizePhysics(self: ScoreTracker, id: string): number
	local track = self.tracks[id]
	if not track or track.finalized then
		return 0
	end
	track.finalized = true
	local p = self.params
	local raw = p.distanceWeight * track.maxDistance + p.heightWeight * track.maxHeight + p.airWeight * track.airTime
	local perPart = math.min(p.physicsPerPartCap, raw)
	local used = self.buildingPhysics[track.buildingId] or 0
	local points = round(math.max(0, math.min(perPart, p.physicsPerBuildingCap - used)))
	self.buildingPhysics[track.buildingId] = used + points
	self:add(
		"physics",
		id,
		points,
		string.format(
			"dist=%.1f height=%.1f air=%.2fs raw=%.0f capped(part)=%.0f building=%s total=%d/%d",
			track.maxDistance,
			track.maxHeight,
			track.airTime,
			raw,
			perPart,
			track.buildingId,
			used + points,
			p.physicsPerBuildingCap
		)
	)
	return points
end

-- まだ確定していない物理ボーナスをすべて確定する（ショット終了時）
function ScoreTracker.finalizeAll(self: ScoreTracker)
	for id in self.tracks do
		self:finalizePhysics(id)
	end
end

-- 現在の内訳（コピー）
function ScoreTracker.getBreakdown(self: ScoreTracker): Breakdown
	local b = self.breakdown
	return { destruction = b.destruction, chain = b.chain, physics = b.physics, target = b.target, total = b.total }
end

-- 加点の履歴（デバッグ用）。1行1件の文字列
function ScoreTracker.formatLog(self: ScoreTracker): { string }
	local lines = {}
	for i, e in self.log do
		table.insert(lines, string.format("%3d %-11s %5d  %s  (%s)", i, e.kind, e.points, e.id, e.detail))
	end
	return lines
end

return ScoreTracker
