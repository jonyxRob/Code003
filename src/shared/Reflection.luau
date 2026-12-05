--!strict
-- 反射計算と予測経路（共有モジュール）
-- サーバーの弾（BulletService）とクライアントの予測線（AimController）の両方が使う。
-- step と predictPath は、同じ castSphere／reflect と同じ Config を使うので、予測と実際の弾道は同じ折れ線になる。

local CollectionService = game:GetService("CollectionService")
local Workspace = game:GetService("Workspace")

local Config = require(script.Parent.Config)
local Types = require(script.Parent.Types)

type HitKind = Types.HitKind
type SphereHit = Types.SphereHit
type StepResult = Types.StepResult
type PredictedPath = Types.PredictedPath

local EPSILON = 1e-6

local Reflection = {}

local function flatten(v: Vector3): Vector3
	return Vector3.new(v.X, 0, v.Z)
end

local function classify(part: BasePart): HitKind
	if CollectionService:HasTag(part, Config.Tags.ReflectWall) then
		return "ReflectWall"
	elseif CollectionService:HasTag(part, Config.Tags.BackWall) then
		return "BackWall"
	end
	return "Other"
end

-- 発射角度（度）から水平の単位方向ベクトルを返す。奥（−Z）が 0°、右（+X）が正。
function Reflection.directionFromAngle(angleDeg: number): Vector3
	local r = math.rad(angleDeg)
	return Vector3.new(math.sin(r), 0, -math.cos(r))
end

-- 入射ベクトルを法線で反射し、Y 成分を 0 にして返す。
function Reflection.reflect(velocity: Vector3, normal: Vector3): Vector3
	local n = flatten(normal)
	if n.Magnitude < EPSILON then
		return flatten(velocity)
	end
	n = n.Unit
	return flatten(velocity - 2 * velocity:Dot(n) * n)
end

-- 弾の半径の球を、origin から direction（単位ベクトル）方向へ distance だけ動かしたときの最初の接触を返す。
--
-- 【Spherecast の戻り値の意味】
-- RaycastResult.Position は「球が最初に触れた、当たったパーツの表面上の接触点」であり、球の中心ではない。
-- そこで接触時の球の中心は、移動直線 origin + direction * t 上で「接触点からちょうど半径の距離にある最小の t」として
-- 幾何的に求める（RaycastResult.Distance の定義に依存しない。解けない場合だけ Distance を使う）。
-- 反射の法線は「接触点 → 中心」の向き（平面なら面の法線と一致し、壁の角では角の丸みに沿った法線になる）。
-- 最後に、中心を法線方向へ ContactSkin だけ押し出し、壁面から「半径＋ContactSkin」離れた位置にする。
-- 注意：Spherecast は、始点の時点ですでに重なっているパーツを検出しない。その場合は resolveOverlap で補う。
function Reflection.castSphere(origin: Vector3, direction: Vector3, distance: number, params: RaycastParams): SphereHit?
	if distance <= 0 then
		return nil
	end
	local radius = Config.BulletRadius
	local result = Workspace:Spherecast(origin, radius, direction * distance, params)
	if not result then
		return nil
	end

	local contactPoint = result.Position
	local w = origin - contactPoint
	local b = w:Dot(direction)
	local c = w:Dot(w) - radius * radius
	local disc = b * b - c
	local t: number
	if disc >= 0 then
		t = math.clamp(-b - math.sqrt(disc), 0, distance)
	else
		t = math.clamp(result.Distance, 0, distance)
	end
	local center = origin + direction * t

	local normal = flatten(center - contactPoint)
	if normal.Magnitude < EPSILON then
		normal = flatten(result.Normal)
	end
	if normal.Magnitude < EPSILON then
		normal = -direction
	end
	normal = normal.Unit

	return {
		kind = classify(result.Instance :: BasePart),
		center = center + normal * Config.BulletContactSkin,
		normal = normal,
		distance = t,
		part = result.Instance :: BasePart,
	}
end

-- 弾の1ステップ分の壁判定。
-- サーバーの弾（params は壁のみ）と、クライアントの弾の表示（params は壁と街）が使う。
-- origin から velocity 方向へ distance 進む間の接触を調べ、反射壁なら反射して残りの距離を続ける。
-- 反射壁以外（奥壁・建物）に当たったら、そこで終える。
function Reflection.step(origin: Vector3, velocity: Vector3, distance: number, params: RaycastParams): StepResult
	local pos = origin
	local vel = flatten(velocity)
	local remaining = distance
	local reflections = 0
	local contact: Vector3? = nil

	for _ = 1, Config.ReflectionMaxIterationsPerStep do
		local speed = vel.Magnitude
		if speed < EPSILON or remaining <= 0 then
			break
		end
		local hit = Reflection.castSphere(pos, vel / speed, remaining, params)
		if not hit then
			break
		end
		contact = hit.center
		if hit.kind ~= "ReflectWall" then
			return { position = hit.center, contact = contact, velocity = vel, reflections = reflections, endedBy = hit.kind }
		end
		vel = Reflection.reflect(vel, hit.normal)
		reflections += 1
		remaining -= hit.distance
		pos = hit.center
	end

	local finalPos = pos
	if remaining > 0 and vel.Magnitude > EPSILON then
		finalPos = pos + vel.Unit * remaining
	end
	return { position = finalPos, contact = contact, velocity = vel, reflections = reflections, endedBy = nil }
end

-- 予測経路（クライアントが使用。params は反射壁・奥壁・街を対象にすること）。
-- 発射位置と角度から、PredictionReflections 回の反射までの折れ線を返す。
-- 建物（反射壁・奥壁以外）に最初に当たる点があれば、そこで経路を終える。
function Reflection.predictPath(origin: Vector3, angleDeg: number, params: RaycastParams): PredictedPath
	local dir = Reflection.directionFromAngle(angleDeg)
	local points = { origin }
	local pos = origin
	local remaining = Config.PredictionMaxDistance
	local reflections = 0
	local endKind: HitKind? = nil
	local hitPart: BasePart? = nil

	for _ = 1, Config.PredictionReflections + Config.ReflectionMaxIterationsPerStep do
		if remaining <= 0 then
			break
		end
		local hit = Reflection.castSphere(pos, dir, remaining, params)
		if not hit then
			table.insert(points, pos + dir * remaining)
			break
		end
		table.insert(points, hit.center)
		if hit.kind == "ReflectWall" and reflections < Config.PredictionReflections then
			dir = Reflection.reflect(dir, hit.normal).Unit
			reflections += 1
			remaining -= hit.distance
			pos = hit.center
		else
			endKind = hit.kind
			hitPart = hit.part
			break
		end
	end

	return { points = points, reflections = reflections, endKind = endKind, hitPart = hitPart }
end

-- 弾がすでに壁（直方体パーツ）に重なっている場合の押し戻し（Spherecast が検出できないケースの保険）。
-- 戻り値：補正後の位置、押し戻しの水平法線（重なりなしなら nil）、重なっていた壁（なしなら nil）
function Reflection.resolveOverlap(position: Vector3, walls: { BasePart }): (Vector3, Vector3?, BasePart?)
	local radius = Config.BulletRadius
	for _, wall in walls do
		local cf = wall.CFrame
		local half = wall.Size / 2
		local lp = cf:PointToObjectSpace(position)
		local closest = Vector3.new(
			math.clamp(lp.X, -half.X, half.X),
			math.clamp(lp.Y, -half.Y, half.Y),
			math.clamp(lp.Z, -half.Z, half.Z)
		)
		local delta = lp - closest
		local dist = delta.Magnitude
		if dist < radius then
			local normalLocal: Vector3
			local push: number
			if dist > 1e-4 then
				normalLocal = delta / dist
				push = radius - dist
			else
				-- 中心が壁の内部にある：X か Z の近い面から外へ出す
				local penX = half.X - math.abs(lp.X)
				local penZ = half.Z - math.abs(lp.Z)
				if penX < penZ then
					normalLocal = Vector3.new(if lp.X >= 0 then 1 else -1, 0, 0)
					push = penX + radius
				else
					normalLocal = Vector3.new(0, 0, if lp.Z >= 0 then 1 else -1)
					push = penZ + radius
				end
			end
			local normalWorld = flatten(cf:VectorToWorldSpace(normalLocal))
			if normalWorld.Magnitude > EPSILON then
				normalWorld = normalWorld.Unit
				return position + normalWorld * (push + Config.BulletContactSkin), normalWorld, wall
			end
		end
	end
	return position, nil, nil
end

return Reflection
