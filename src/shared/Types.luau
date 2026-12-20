--!strict
-- 型定義（段階4）

-- セッション状態：Idle → Aiming → InFlight → Settling → ShotResult → (Aiming｜Finished)
export type SessionState = "Idle" | "Aiming" | "InFlight" | "Settling" | "ShotResult" | "Finished"

-- スコアの内訳（4種類と合計。total は常に4つの合計）
export type ScoreBreakdown = {
	destruction: number,
	chain: number,
	physics: number,
	target: number,
	total: number,
}

-- 1ショットの結果（サーバー→クライアント）
export type ShotResult = {
	shotIndex: number, -- 1 から
	breakdown: ScoreBreakdown,
	bestBefore: number, -- このショットより前のベスト（自己ベストとの差の表示用。なければ 0）
	isBest: boolean, -- このショットがここまでのベストか
	shotsLeft: number,
}

-- 1プレイの結果（サーバー→クライアント）。ベストショット＝各ショットのスコアの最大値（合計ではない）
export type PlayResult = {
	shots: { ShotResult },
	bestShotIndex: number, -- 0 なら1発も撃っていない
	bestTotal: number,
	endedEarly: boolean, -- 途中終了したか
	-- Phase 9：ステージ別の自己ベスト（保存される記録）
	stageId: string?,
	stageBest: number?, -- このプレイを反映した後の自己ベスト
	newRecord: boolean?, -- このプレイで自己ベストを更新した
	coinsEarned: number?,
	newCatalogCount: number?, -- このプレイで図鑑に新しく登録した収集物の数
	newUnlockedStages: { string }?, -- このプレイで新しく解放されたステージの ID（解放条件を初めて満たした）
}

-- Phase 9：ランキング（ステージ別）。position は上位 TopCount 人に入っているときだけ
export type RankInfo = {
	position: number?,
	total: number, -- 参加者数（スコア帯の人数の合計）
	topPercent: number, -- 1〜100
}

-- ステージの定義（Config.Stages の1件）。UnlockRequirements が空なら最初から解放
export type UnlockRequirement = { StageId: string, MinScore: number } -- 指定ステージの自己ベストが MinScore 以上
export type StageDef = {
	Id: string,
	Icon: string,
	Launcher: string, -- 発射台の見た目（性能はすべて同じ）："Slingshot" | "Cannon" | "Catapult" | "Ballista" | "RocketPad"
	BulletStyle: string?, -- 弾の見た目（クライアントのみ。物理は同じ）："Plasma" など。省略で標準の鉄球
	-- ステージごとの広さ・弾の設定（省略すると Config の値）
	DepthScale: number?, -- 街エリアの奥行き（TownDepth）の倍率
	MaxReflections: number?, -- 反射回数の上限
	BulletMaxLifetime: number?, -- 弾の生存時間（秒）
	PredictionReflections: number?, -- 予測線で描く反射の回数
	UnlockRequirements: { UnlockRequirement },
}
export type UnlockProgress = { stageId: string, score: number, minScore: number, met: boolean }

-- Phase 9：クライアントへ送るプロフィール（表示用。値はすべてサーバーのもの）
export type PublicProfile = {
	stageId: string, -- 現在のステージ
	bestScores: { [string]: number },
	ranks: { [string]: RankInfo },
	coins: number,
	unlocked: { [string]: boolean },
	catalog: { [string]: boolean },
	persistent: boolean, -- 保存できる状態か（DataStore の読み込みに失敗したら false）
	sound: { bgm: number, se: number, muted: boolean }?, -- 保存してある音量（段階 0〜Config.Audio.Levels）
}

-- フィールドのスコア表（期間別の上位）。userId は名前を出すとき（Config.FieldProps.ScoreBoard.ShowNames）と、自分の行を光らせるために使う
export type BoardEntry = { score: number, userId: number }
export type BoardData = {
	stageId: string,
	period: string, -- "Day" | "Week" | "Month" | "All"
	entries: { BoardEntry }, -- スコアの降順（最大 TopCount）
	myScore: number?, -- その期間の自分のベスト（記録がなければ nil）
}

-- サーバーが持つプレイヤーごとのセッション
export type PlayerSession = {
	state: SessionState,
	lastCall: { [string]: number }, -- リモート名 → 最後に受け付けた時刻（os.clock）
	shotId: number, -- 発射のたびに増やす（古いショットの通知を無視するため）
	shotsFired: number, -- このプレイで撃った数
	shotStartedAt: number, -- 発射時刻（os.clock）
	bulletEnded: boolean,
	settledFor: number, -- 弾が消えた後、静止が続いている秒数
	shockwaveUsed: boolean, -- このショットで衝撃波を使ったか
	shotResults: { ShotResult },
	bestTotal: number,
	bestShotIndex: number,
	newCatalogCount: number, -- Phase 9：このプレイで図鑑に新しく登録した収集物の数
}

-- 弾の終了理由
-- MaxReflections：反射回数が上限を超えた／BackWall：奥壁に当たった／Lifetime：生存時間超過
-- Stalled：速度が閾値以下の状態が続いた／RapidReflections：短時間に連続反射した（壁際の停滞）
export type BulletEndReason = "MaxReflections" | "BackWall" | "Lifetime" | "Stalled" | "RapidReflections"

-- 球キャストで当たったものの分類
export type HitKind = "ReflectWall" | "BackWall" | "Other"

export type SphereHit = {
	kind: HitKind,
	center: Vector3, -- 接触時の球の中心（法線方向へ ContactSkin だけ押し出し済み）
	normal: Vector3, -- 反射に使う水平法線（単位ベクトル）
	distance: number, -- 始点から接触時の中心までの移動距離
	part: BasePart,
}

-- Reflection.step の結果
export type StepResult = {
	position: Vector3, -- distance だけ進んだ後の球の中心（反射込み。反射壁以外に当たった場合はその接触位置）
	contact: Vector3?, -- 最後に壁へ接触したときの球の中心（接触なしなら nil）
	velocity: Vector3, -- 反射後の速度（Y=0）
	reflections: number, -- このステップで反射した回数
	endedBy: HitKind?, -- 反射壁以外（奥壁など）に当たって終わった場合の分類
}

-- Reflection.predictPath の結果
export type PredictedPath = {
	points: { Vector3 }, -- 折れ線の頂点（始点を含む）
	reflections: number,
	endKind: HitKind?, -- 何に当たって終わったか（何にも当たらず最大長で終わった場合は nil）
	hitPart: BasePart?, -- 終点で当たったパーツ（反射壁以外。何にも当たらなければ nil）
}

-- サーバーが生成する RemoteEvent 群
export type Remotes = {
	Start: RemoteEvent,
	Fire: RemoteEvent,
	StateChanged: RemoteEvent,
	Effect: RemoteEvent,
	Shockwave: RemoteEvent,
	EndPlay: RemoteEvent,
	ShotResult: RemoteEvent,
	PlayResult: RemoteEvent,
	ScorePopup: RemoteEvent,
	SelectStage: RemoteEvent,
	Profile: RemoteEvent,
	SetSound: RemoteEvent,
	GetBoard: RemoteFunction,
	BoardChanged: RemoteEvent,
}

return {}
