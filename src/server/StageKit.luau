--!strict
-- ステージの建物を組み立てるための共通の型と部品（StageBuilder と、ステージごとのファイル（MuseumStage など）が使う）。
-- 建物（BuildingSpec）は、破壊対象のパーツ（PartSpec）・見た目だけの飾り（DecorSpec）・重り・明かりの一覧。
-- 実際の Part への変換（溶接・タグ・属性）は StageBuilder.buildBuilding が行う。

export type DestructibleKind = "Normal" | "Fragile" | "Explosive" | "HighValue"

-- Cylinder は縦置き（軸 Y）、CylinderX / CylinderZ は横置き（軸 X / Z）。どれも size.X が軸方向の長さ、Y・Z が直径
export type ShapeName = "Block" | "Cylinder" | "CylinderX" | "CylinderZ" | "Ball" | "Wedge" -- Wedge：斜面は既定で −Z 側へ下がる（高い面が +Z）

export type PartSpec = {
	name: string,
	kind: DestructibleKind,
	shape: ShapeName,
	size: Vector3,
	offset: Vector3, -- 建物原点（地面上）からの、パーツ中心の相対位置（建物の向き yaw で回る）
	weldTo: { string }, -- 溶接先（"Base" は土台）
	material: Enum.Material?,
	color: Color3?,
	transparency: number?,
	reflectance: number?,
	minSupports: number?, -- 自分から張った溶接（weldTo）の残りがこの数を下回ったら崩落する（属性 MinSupports）
	catalogId: string?, -- 図鑑用の ID（属性 CatalogId）。省略時は建物の catalogId
	baseValue: number?, -- 基本価値（属性 BaseValue）。省略時はタグの既定値
	attributes: { [string]: any }?,
	rotY: number?, -- Phase 9：Y 軸回りの回転（度。くさび形の屋根の向きなど）
	tilt: Vector3?, -- 第3弾 Phase A：X・Z 軸回りの傾き（度。rotY の後、形の回転の前に掛ける。塔の傾いた脚など）
}

-- 飾り：破壊対象ではない見た目だけのパーツ（当たり判定・クエリ・接触なし、Massless）
export type DecorSpec = {
	name: string,
	attachTo: string, -- 破壊対象・重り・"Base" の名前。その子に置いて溶接する
	shape: ShapeName,
	size: Vector3,
	cf: CFrame, -- 建物原点からの相対 CFrame
	color: Color3,
	material: Enum.Material?,
	transparency: number?,
	-- true なら、当たり判定のある固い飾り（壊れない足場）。弾とは衝突せず（反射壁と同じ衝突グループ）、衝撃波・破片にも壊されない。
	-- 建物の破片（大岩など）だけが乗る・ぶつかる
	solid: boolean?,
	-- AI 生成メッシュ（MeshPart で作る。shape は無視）。size は最終寸法
	mesh: { meshId: string, textureId: string?, noFlip: boolean? }?,
}

-- 重り（破壊対象ではない飾り兼おもり）。attachTo のパーツの子として置き、StageWeld ではない溶接で固定する。
-- 破壊（StageWeld の削除）では外れないので、本体と一緒に倒れ、本体が消えるときに一緒に消える
export type BallastSpec = {
	name: string,
	attachTo: string,
	size: Vector3,
	offset: Vector3,
	color: Color3,
}

export type LightSpec = { attachTo: string, color: Color3, range: number, brightness: number }

export type BuildingSpec = {
	id: string, -- BuildingId 属性
	catalogId: string, -- 破壊対象パーツの既定の CatalogId
	origin: Vector2, -- 地面上の建物原点 (X, Z)。地面の高さは歩道の上かどうかで決まる
	yaw: number, -- 建物の向き（度。Y 軸回り）
	baseSize: Vector3, -- アンカーされた土台（地面の中に埋めて見えなくする）
	parts: { PartSpec },
	decor: { DecorSpec },
	ballast: { BallastSpec },
	lights: { LightSpec },
	aura: { string }?, -- これらのパーツに黄金のオーラ（Highlight）を付ける
	-- 第3弾：建物の中の寸法（大きさ・位置・飾り・明かりの範囲）に掛ける倍率。nil なら Config.WorldScale。
	-- 車・街灯・信号機などは、キャラクター（身長約5）と並べて実物大になるよう、建物ごとの倍率にする
	scale: number?,
}


-- 図鑑の収集物の見た目のパーツ。寸法は最終的な stud、cf は足元の中心（地面）からの相対。正面は +Z（発射ライン側）
-- meshId があれば AI 生成メッシュ（MeshPart。shape は無視。textureId は色のテクスチャ）
export type CollectiblePart = { shape: ShapeName, size: Vector3, cf: CFrame, color: Color3, material: Enum.Material?, meshId: string?, textureId: string? }

-- 収集物の置き場所の候補（ローカル座標。x, z は最終的な stud）。host があれば、そのパーツ（建物 ID ＋パーツ名）の上面に置いて溶接する
export type CollectibleSpot = { x: number, z: number, kind: "Corner" | "Inside" | "High", host: { building: string, part: string }? }

local StageKit = {}

function StageKit.newBuilding(id: string, catalogId: string, origin: Vector2, baseSize: Vector3, yaw: number?): BuildingSpec
	return {
		id = id,
		catalogId = catalogId,
		origin = origin,
		yaw = yaw or 0,
		baseSize = baseSize,
		parts = {},
		decor = {},
		ballast = {},
		lights = {},
		aura = nil,
		scale = nil,
	}
end

-- 引数の型を宣言して、テーブルリテラルの "Block" などが ShapeName として推論されるようにする
function StageKit.addPart(b: BuildingSpec, p: PartSpec)
	table.insert(b.parts, p)
end

function StageKit.addDecor(
	b: BuildingSpec,
	attachTo: string,
	name: string,
	shape: ShapeName,
	size: Vector3,
	cf: CFrame,
	color: Color3,
	material: Enum.Material?,
	transparency: number?,
	solid: boolean?,
	mesh: { meshId: string, textureId: string?, noFlip: boolean? }?
)
	table.insert(b.decor, {
		name = name,
		attachTo = attachTo,
		shape = shape,
		size = size,
		cf = cf,
		color = color,
		material = material,
		transparency = transparency,
		solid = solid,
		mesh = mesh,
	})
end


return StageKit
