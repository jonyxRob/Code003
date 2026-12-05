--!strict
-- ScoreTracker の単体テスト（Studio なしで実行できる）
-- 実行：プロジェクトのルートで  luau tests/ScoreTracker.test.luau
-- Rojo の同期対象ではない（default.project.json に含めていない）

local ScoreTracker = require("../src/server/ScoreTracker")

local PARAMS: ScoreTracker.Params = {
	comboWindow = 0.8,
	comboStep = 0.1,
	comboMax = 3.0,
	goldenBonus = 2000,
	distanceWeight = 2,
	heightWeight = 3,
	airWeight = 50,
	physicsPerPartCap = 300,
	physicsPerBuildingCap = 1500,
	airborneHeight = 1,
}

local passed = 0
local failed = 0

local function check(name: string, cond: boolean, detail: string?)
	if cond then
		passed += 1
	else
		failed += 1
		print(`FAIL: {name}{if detail then " - " .. detail else ""}`)
	end
end

local function eq(name: string, actual: number, expected: number)
	check(name, actual == expected, `expected {expected}, got {actual}`)
end

local function sumMatches(t: ScoreTracker.ScoreTracker): boolean
	local b = t:getBreakdown()
	return b.total == b.destruction + b.chain + b.physics + b.target
end

local function destroy(t: ScoreTracker.ScoreTracker, id: string, base: number, time: number, building: string?, golden: boolean?)
	return t:recordDestruction({
		id = id,
		buildingId = building or "B",
		baseValue = base,
		isGolden = golden == true,
		cause = "Test",
		time = time,
		x = 0,
		y = 0,
		z = 0,
	})
end

-- 1. 基本価値とコンボ
do
	local t = ScoreTracker.new(PARAMS)
	destroy(t, "a", 100, 0.0) -- コンボ1：倍率1.0 → 連鎖 0
	destroy(t, "b", 100, 0.5) -- 0.8秒以内：コンボ2：倍率1.1 → 連鎖 10
	destroy(t, "c", 100, 2.0) -- 0.8秒を超えた：コンボ1に戻る → 連鎖 0
	local b = t:getBreakdown()
	eq("combo: destruction", b.destruction, 300)
	eq("combo: chain", b.chain, 10)
	check("combo: sum", sumMatches(t))
end

-- 2. コンボ倍率の上限（ComboMax = 3.0 は 21 連続目で到達）
do
	local t = ScoreTracker.new(PARAMS)
	for i = 1, 30 do
		destroy(t, `p{i}`, 100, i * 0.1)
	end
	eq("combo cap: multiplier", t:comboMultiplier(), 3.0)
	check("combo cap: sum", sumMatches(t))
end

-- 3. 同じパーツは2回加点しない
do
	local t = ScoreTracker.new(PARAMS)
	destroy(t, "x", 100, 0)
	local added = destroy(t, "x", 100, 0.1)
	eq("duplicate: added", added, 0)
	eq("duplicate: destruction", t:getBreakdown().destruction, 100)
	local ignored = 0
	for _, e in t.log do
		if e.kind == "ignored" then
			ignored += 1
		end
	end
	eq("duplicate: logged", ignored, 1)
end

-- 4. 黄金ターゲットのボーナスは1回だけ
do
	local t = ScoreTracker.new(PARAMS)
	destroy(t, "g1", 500, 0, "G", true)
	destroy(t, "g2", 500, 5, "G", true)
	eq("golden: target", t:getBreakdown().target, 2000)
	check("golden: sum", sumMatches(t))
end

-- 5. 物理ボーナス：計算・パーツごとの上限・確定は1回だけ
do
	local t = ScoreTracker.new(PARAMS)
	destroy(t, "d", 100, 0)
	-- 水平に 10 stud（=20点）、上昇 5（=15点）、滞空 0.5 秒（=25点） → 60点
	t:updatePhysics("d", 10, 5, 0, 2, 0.5)
	eq("physics: value", t:finalizePhysics("d"), 60)
	eq("physics: second finalize", t:finalizePhysics("d"), 0)
	t:updatePhysics("d", 100, 0, 0, 0, 1) -- 確定後の更新は無視される
	eq("physics: total after", t:getBreakdown().physics, 60)

	destroy(t, "far", 100, 10)
	t:updatePhysics("far", 1000, 0, 0, 0, 0.1) -- 2000点相当 → パーツ上限 300
	eq("physics: part cap", t:finalizePhysics("far"), 300)
	check("physics: sum", sumMatches(t))
end

-- 6. 滞空時間は下面が AirborneHeight 以上のときだけ数える
do
	local t = ScoreTracker.new(PARAMS)
	destroy(t, "air", 100, 0)
	t:updatePhysics("air", 0, 0, 0, 0.5, 1.0) -- 床に近い：数えない
	t:updatePhysics("air", 0, 0, 0, 1.0, 1.0) -- ちょうど閾値：数える（50点）
	eq("airtime: value", t:finalizePhysics("air"), 50)
end

-- 7. 建物ごとの上限（PerBuildingCap = 1500。300 × 6 パーツ → 1500 で頭打ち）
do
	local t = ScoreTracker.new(PARAMS)
	for i = 1, 6 do
		destroy(t, `w{i}`, 100, i * 10, "Tower")
		t:updatePhysics(`w{i}`, 1000, 0, 0, 0, 0.1)
	end
	destroy(t, "other", 100, 100, "Other")
	t:updatePhysics("other", 1000, 0, 0, 0, 0.1)
	t:finalizeAll()
	eq("building cap: physics", t:getBreakdown().physics, 1500 + 300)
	check("building cap: sum", sumMatches(t))
end

print(`ScoreTracker tests: {passed} passed, {failed} failed`)
if failed > 0 then
	error("ScoreTracker tests failed")
end
