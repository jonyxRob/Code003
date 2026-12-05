--!strict
-- 全定数（段階1〜5）。値はすべて暫定であり、検証項目。
-- 座標系：X＝横、Y＝上、Z＝奥行き（−Z が奥）。単位は stud／秒／度。

-- ステージ寸法（派生値の計算に使うため、先にローカルで定義する）
local ARENA_HALF_WIDTH = 60 -- 反射壁の内面の X（±）。指示書の初期値 40 から 1.5 倍に変更（柱を狙いやすくするため）
local LAUNCH_DEPTH = 35 -- 発射ラインから街の手前までの奥行き
local TOWN_DEPTH = 80 -- 街エリアの奥行き
local WALL_HEIGHT = 24
local WALL_THICKNESS = 2
local LAUNCH_LINE_Z = 0 -- 発射ラインの Z（判断：原点に置く）
local ARENA_REAR_MARGIN = 15 -- 発射ラインより手前（+Z 側）の床・壁の長さ
local FLOOR_TOP_Y = 0.5 -- 床の上面（Studio 既定の Baseplate 上面 Y=0 との Z ファイティングを避けるため少し上げる）
local FLOOR_THICKNESS = 2

local BULLET_RADIUS = 3.75 -- 指示書の初期値 2.5 から 1.5 倍に変更
local BULLET_HOVER_GAP = 0.5 -- 弾の下端と床の隙間（床との摩擦・接触を避ける）

local Config = {
	-- ステージ
	ArenaHalfWidth = ARENA_HALF_WIDTH,
	LaunchDepth = LAUNCH_DEPTH,
	TownDepth = TOWN_DEPTH,
	WallHeight = WALL_HEIGHT,
	WallThickness = WALL_THICKNESS,
	LaunchLineZ = LAUNCH_LINE_Z,
	ArenaRearMargin = ARENA_REAR_MARGIN,
	FloorTopY = FLOOR_TOP_Y,
	FloorThickness = FLOOR_THICKNESS,
	TownFrontZ = LAUNCH_LINE_Z - LAUNCH_DEPTH, -- 街の手前端
	BackWallZ = LAUNCH_LINE_Z - LAUNCH_DEPTH - TOWN_DEPTH, -- 奥壁の内面の Z

	-- 照準
	LaunchHalfWidth = 45, -- 発射位置 X の範囲（±）。アリーナの横幅に合わせて 30 から 1.5 倍に変更
	AimAngleMax = 60, -- 度
	AimSlideSpeed = 40, -- stud/s
	TouchAimOffsetPx = 80,
	FirePendingTimeout = 1.0, -- 発射送信後、サーバーの状態通知が来ないときに再送を許可するまでの秒数

	-- 弾
	BulletRadius = BULLET_RADIUS,
	BulletSpeed = 90, -- stud/s
	BulletKeepsSpeedOnImpact = true,
	BulletHoverGap = BULLET_HOVER_GAP,
	BulletFlightY = FLOOR_TOP_Y + BULLET_HOVER_GAP + BULLET_RADIUS, -- 弾の中心の飛行高さ（固定）
	BulletDensity = 2, -- 弾コアの密度（質量を固定するため CustomPhysicalProperties で指定）
	BulletYTolerance = 0.01, -- 飛行高さからのずれがこれを超えたら位置を補正する
	BulletContactSkin = 0.05, -- 壁との接触位置から法線方向へ離す距離（次フレームで重なり判定にならないように）
	BulletWallLookaheadFrames = 2, -- 壁判定で何フレーム先まで見るか
	ReflectionMaxIterationsPerStep = 4, -- 1ステップ内で処理する反射の最大回数（角での連続反射用）
	BulletVisualScale = 1.0, -- クライアントが描く弾の直径（コア直径に対する比。見た目と判定の大きさを一致させる）
	BulletVisualColor = Color3.fromRGB(255, 200, 60),
	BulletVisualEndGrace = 0.3, -- サーバーの弾が消えてから、クライアントの表示を消すまでの猶予（秒。複製の遅れぶん）

	-- 弾の終了
	MaxReflections = 4,
	BulletMaxLifetime = 8, -- 秒
	BulletStallSpeed = 5, -- 実移動速度がこれ未満の状態が続いたら停滞とみなす（stud/s）
	BulletStallTime = 0.5, -- 秒
	BulletRapidReflectWindow = 0.1, -- この秒数内に
	BulletRapidReflectCount = 3, -- この回数以上反射したら停滞とみなす

	-- 予測線
	PredictionReflections = 1,
	PredictionMaxDistance = 400, -- 予測経路の最大長（Spherecast の上限 1024 未満）

	-- 弾の衝撃
	BulletImpactVelocityChange = 50, -- 弾が接触して破壊したパーツに与える速度変化（stud/s）
	BulletImpactExplosiveRatio = 0.2, -- Explosive に当たったときの速度変化の倍率（導火線の間に爆発範囲の外へ飛ばないように）
	BulletContactMargin = 0.2, -- 弾の接触判定で、半径に足す余裕（物理で押し離されて重ならないため。実際の形との距離で判定）
	BulletContactSampleStep = 0.25, -- 1フレームの移動区間を、この間隔（stud）で区切って接触を調べる

	-- 衝撃波
	ShockwaveMinDelay = 0.15, -- 発射からこの秒数以上たたないと発動できない
	ShockwaveVelocityChange = 60, -- 基本の速度変化（stud/s）。タグ別係数を掛ける
	ShockwaveUpwardRatio = 0.3, -- 外向きの方向に加える上向き成分の比
	ShockwaveRadiusByTag = { -- タグごとの効果半径（stud。中心からパーツ表面までの距離で判定）
		Normal = 14,
		Fragile = 22,
		Explosive = 22,
		HighValue = 24, -- ブラッシュアップ v2：18 → 24（黄金ターゲットが残りにくいように）
	},
	ShockwaveForceByTag = { -- 速度変化のタグ別係数（指示書に値がないため暫定）
		Normal = 1.0,
		Fragile = 1.2,
		Explosive = 1.0,
		HighValue = 1.5, -- ブラッシュアップ v2：1.0 → 1.5（黄金ターゲットが気持ちよく吹っ飛ぶように）
	},
	ExplosionForceByTag = { -- 爆発の速度変化のタグ別係数（ブラッシュアップ v2 で追加）
		Normal = 1.0,
		Fragile = 1.0,
		Explosive = 1.0,
		HighValue = 1.5,
	},
	-- 崩落したパーツに属性 ToppleDirection があれば、その向きへ与える水平の速度変化（stud/s。ドミノ倒しのきっかけ）
	CollapseToppleVelocity = 10,

	-- 爆発
	ExplosionRadius = 25,
	ExplosionVelocityChange = 70,
	ExplosionFuse = 2.0, -- 秒。弾・崩落・破片で壊れたとき（属性 Fuse があればそれを優先。爆発・衝撃波では ChainFuse）
	ChainFuse = 0.3, -- 誘爆までの秒数

	-- 破片
	MaxDebris = 150,
	DebrisLifetime = 4, -- 秒
	DebrisLogInterval = 1, -- 破片数のログを出す間隔（秒。変化があったときだけ）
	DebrisImpactSpeed = 20, -- 破片がこの相対速度（stud/s）以上でぶつかったら、相手を壊す（指示書にない追加仕様）

	-- ショット・セッション
	MaxShots = 3, -- 1プレイで撃てる回数
	ResultDisplayTime = 2.0, -- ショット結果を表示してから街をリセットするまでの秒数
	MaxShotTime = 12, -- 発射からの最大秒数
	SettleSpeed = 2, -- 破片の速度がこれ以下なら静止とみなす（stud/s）
	SettleTime = 1.0, -- 静止がこの秒数続いたらショット終了

	-- スコア（点数の値はすべて指示書の初期値の 10 倍。倍率・秒数は変えていない）
	BaseValueByTag = { -- 基本価値（属性 BaseValue があればそれを優先。複数タグなら最大値）
		Normal = 1000,
		Fragile = 600,
		Explosive = 3000,
		HighValue = 5000,
	},
	GoldenBonus = 20000, -- 黄金ターゲット（属性 GoldenTarget = true）を壊したときに1回だけ
	ComboWindow = 0.8, -- 秒
	ComboStep = 0.1,
	ComboMax = 3.0,
	PhysicsBonus = {
		DistanceWeight = 20, -- 最大水平距離（stud）あたり
		HeightWeight = 30, -- 破壊時の高さからの最大上昇（stud）あたり
		AirWeight = 500, -- 滞空時間（秒）あたり
		PerPartCap = 3000,
		PerBuildingCap = 15000,
		AirborneHeight = 1, -- 下面が床からこの高さ（stud）以上離れている間を滞空とみなす
	},
	ScoreDebugLog = true, -- ショット終了時に加点の履歴を Output に出す

	-- 通信
	RemoteMinInterval = 0.1, -- 秒

	-- カメラ：①照準中（斜め見下ろし）→ ②弾追従（弾の斜め後ろ上空）→ ③街エリアに入ったらパノラマ（少し後ろ上空へ引く）
	Camera = {
		AimHeight = 55, -- 床面からの高さ
		AimBack = 40, -- 発射ラインからの後退距離
		FollowHeight = 14, -- 弾追従：床面からの高さ
		FollowBack = 22, -- 弾追従：弾からの後退距離（+Z 方向）
		FollowLookAhead = 12, -- 弾追従：弾より先（−Z 方向）を見る距離
		PanoramaHeight = 34, -- ブラッシュアップ v2：45 → 34（街にグッと近づける）
		PanoramaBack = 38, -- ブラッシュアップ v2：55 → 38
		PanoramaFollowX = 0.5, -- パノラマで弾の X をどれだけ追うか（0＝中央固定、1＝完全に追う）
		PanoramaLookAtTown = 0.5, -- パノラマの注視点を弾から街の中央へ寄せる割合（壁だけが映らないように）
		OverviewHeight = 70, -- 弾が消えた後の全体表示：床からの高さ
		OverviewBack = 25, -- 全体表示：街の手前端（TownFrontZ）から手前へ下がる距離
		-- 衝撃の演出：揺れ（振幅 stud・秒。時間で減衰）と、一瞬のズームイン（FOV を Base → Punch → Base）
		Impact = {
			Explosion = { ShakeAmplitude = 2.2, ShakeDuration = 0.7 },
			Shockwave = { ShakeAmplitude = 1.6, ShakeDuration = 0.5 },
		},
		BaseFov = 70,
		PunchFov = 62,
		PunchTime = 0.15, -- 秒（Base → Punch → Base の往復）
		Smooth = 8, -- 補間係数（大きいほど速く追いつく）
	},

	-- ステージの見た目
	ArenaStyle = {
		FloorColor = Color3.fromRGB(70, 75, 85),
		WallColor = Color3.fromRGB(90, 140, 200),
		WallTransparency = 0.4,
		BackWallColor = Color3.fromRGB(200, 90, 90),
		LaunchLineColor = Color3.fromRGB(80, 220, 255),
		LaunchLineHeight = 0.1,
		LaunchLineWidth = 0.4,
	},
	-- 街のパーツの既定の見た目（タグ別）
	TownStyle = {
		Normal = { Color = Color3.fromRGB(170, 170, 180), Material = Enum.Material.Concrete },
		Fragile = { Color = Color3.fromRGB(150, 200, 230), Material = Enum.Material.SmoothPlastic },
		Explosive = { Color = Color3.fromRGB(220, 50, 40), Material = Enum.Material.Metal },
		HighValue = { Color = Color3.fromRGB(255, 200, 40), Material = Enum.Material.Neon },
		-- 重り（ピロティビルの張り出し看板。破壊対象外）。密度を高くして上部の重心を片側へ偏らせる
		Ballast = { Color = Color3.fromRGB(90, 95, 110), Material = Enum.Material.DiamondPlate, Density = 6 },
	},

	-- 照準の見た目（ローカル専用パーツ）
	AimVisual = {
		LineHeight = 0.2, -- 予測線を床面からどれだけ上に描くか
		LineWidth = 0.5,
		LineThickness = 0.1,
		LineColor = Color3.fromRGB(80, 220, 255),
		LineTransparency = 0.2,
		MarkerThickness = 0.2,
		MarkerColor = Color3.fromRGB(255, 255, 255),
		MarkerTransparency = 0.4,
		ArrowLength = 7,
		ArrowHeadLength = 2.5,
		ArrowHeadAngle = 35, -- 度
		ArrowWidth = 0.6,
		ArrowHeightOffset = 0.05, -- 予測線と重ならないよう、矢印を少し上に描く
		ArrowColor = Color3.fromRGB(255, 200, 60),
		-- 予測線の到達点マーカー（弾の大きさの光るリング＋中心の光る球）
		EndMarker = {
			Color = Color3.fromRGB(255, 240, 120),
			RingSegments = 24,
			RingWidth = 0.35,
			RingThickness = 0.15,
			RingTransparency = 0.05,
			OrbSize = 1.6,
			OrbPulse = 0.35, -- 球の大きさの脈動（割合）
			PulseSpeed = 6, -- rad/s
		},
		-- 予測線が当たる破壊対象の建物のハイライト（ローカル専用の Highlight）
		TargetHighlight = {
			FillColor = Color3.fromRGB(255, 220, 80),
			FillTransparency = 0.65,
			OutlineColor = Color3.fromRGB(255, 255, 255),
			OutlineTransparency = 0,
		},
		-- 飛行中、衝撃波が使える間だけ弾の周りに出す有効範囲のガイドリング（半径は ShockwaveRadiusByTag の最大）
		ShockwaveGuide = {
			Color = Color3.fromRGB(120, 220, 255),
			Segments = 40,
			RingWidth = 0.5,
			RingThickness = 0.15,
			RingTransparency = 0.35,
			FillTransparency = 0.88, -- 円の内側の薄い塗り
			Height = 0.15, -- 床面からの高さ
		},
	},

	-- UI（後からアイコンへ差し替えられるよう、表示はここに集約する）
	UI = {
		ScreenGuiName = "DSA_UI",
		FireButton = {
			Text = "🔥",
			Size = UDim2.fromOffset(96, 96),
			Position = UDim2.new(1, -24, 1, -24),
			AnchorPoint = Vector2.new(1, 1),
			Color = Color3.fromRGB(230, 80, 40),
			TextColor = Color3.fromRGB(255, 255, 255),
			DisabledTransparency = 0.7,
		},
		-- 飛行中は発射ボタンと同じ位置・大きさのまま、衝撃波ボタンに切り替わる
		ShockwaveButton = {
			Text = "💥",
			Color = Color3.fromRGB(60, 160, 230),
			TextColor = Color3.fromRGB(255, 255, 255),
			DisabledTransparency = 0.7,
			PulseScale = 0.1, -- 使える間の拡大縮小の幅（割合）
			PulseSpeed = 8, -- rad/s
			PulseColor = Color3.fromRGB(150, 230, 255), -- 明滅で近づける色
		},
		-- プレイ中のポップアップ（アイコン＋数値だけ）
		Popup = {
			ComboIcon = "🔗",
			ExplosionIcon = "💥",
			ComboPosition = UDim2.new(0.5, 0, 0, 52), -- 残り弾の下
			ComboSize = UDim2.fromOffset(220, 56),
			ComboColor = Color3.fromRGB(255, 210, 60),
			ComboHoldTime = 1.0, -- 最後の更新からこの秒数で消える
			BounceScale = 1.4, -- 更新時に一瞬この大きさから戻る
			BounceTime = 0.25,
			PointsColor = Color3.fromRGB(255, 170, 60),
			PointsSize = UDim2.fromOffset(240, 60),
			PointsRise = 6, -- stud（上へ浮かぶ量）
			PointsTime = 1.2, -- 秒
		},
		-- 表示ラベル（文章に頼らない。後からアイコン画像へ差し替えられるよう、ここに集約）
		Labels = {
			Destruction = "💥", -- 破壊スコア
			Chain = "🔗", -- 連鎖ボーナス
			Physics = "🌀", -- 物理ボーナス
			Target = "⭐", -- ターゲットボーナス
			Total = "Σ", -- 合計
			NewBest = "🏆", -- 自己ベスト更新
			Best = "🏆", -- ベストショット
			ShotFull = "●", -- 残り弾
			ShotEmpty = "○", -- 使った弾
			Retry = "🔁",
			EndPlay = "🏁",
		},
		Colors = {
			Panel = Color3.fromRGB(20, 24, 34),
			PanelTransparency = 0.15,
			Text = Color3.fromRGB(255, 255, 255),
			SubText = Color3.fromRGB(170, 180, 200),
			Plus = Color3.fromRGB(110, 230, 120),
			Minus = Color3.fromRGB(240, 110, 100),
			Best = Color3.fromRGB(255, 210, 60),
		},
		-- 残り弾（画面上部の中央）
		ShotsLeft = {
			Size = UDim2.fromOffset(150, 36),
			Position = UDim2.new(0.5, 0, 0, 8),
			AnchorPoint = Vector2.new(0.5, 0),
		},
		-- 途中終了ボタン（発射ボタンの上。1発以上撃った後の照準中だけ表示）
		EndPlayButton = {
			Size = UDim2.fromOffset(60, 60),
			Position = UDim2.new(1, -42, 1, -136),
			AnchorPoint = Vector2.new(1, 1),
			Color = Color3.fromRGB(70, 80, 100),
		},
		-- ショット結果・最終結果のパネル（画面中央。スマホ縦でもはみ出さないよう幅は割合＋上限）
		ResultPanel = {
			WidthScale = 0.9,
			MaxWidth = 340,
			ShotHeight = 250, -- ショット結果の高さの上限（見出し＋4内訳＋合計＋差。実際の高さは中身に合わせる）
			FinalHeight = 280, -- 最終結果の高さの上限（ベスト＋各ショット＋リトライ）
			Position = UDim2.new(0.5, 0, 0.45, 0),
			RowHeight = 30,
			ValueTextSize = 24, -- 数字の文字サイズ（全行で同じ。等幅フォント）
			Padding = 10,
		},
		RetryButton = {
			Height = 56,
			Color = Color3.fromRGB(60, 170, 90),
		},
		AimSlider = {
			Size = UDim2.new(0.5, -40, 0, 40),
			Position = UDim2.new(0, 24, 1, -24),
			AnchorPoint = Vector2.new(0, 1),
			TrackColor = Color3.fromRGB(40, 40, 50),
			TrackTransparency = 0.3,
			KnobWidth = 40,
			KnobColor = Color3.fromRGB(80, 220, 255),
		},
	},

	-- 名前（タグ・CollisionGroup・Remote）
	Tags = {
		ReflectWall = "ReflectWall",
		BackWall = "BackWall",
		StageWeld = "StageWeld",
		DestructibleNormal = "Destructible_Normal",
		DestructibleFragile = "Destructible_Fragile",
		DestructibleExplosive = "Destructible_Explosive",
		DestructibleHighValue = "Destructible_HighValue",
	},
	CollisionGroups = {
		Bullet = "Bullet",
		ReflectWall = "ReflectWall",
	},
	RemoteNames = {
		Start = "Start", -- クライアント→サーバー
		Fire = "Fire", -- クライアント→サーバー (x: number, angle: number)
		StateChanged = "StateChanged", -- サーバー→クライアント (state: string)
		Effect = "Effect", -- サーバー→クライアント (kind: string, position: Vector3, radius: number)
		Shockwave = "Shockwave", -- クライアント→サーバー（引数なし。「押した」という通知だけ）
		EndPlay = "EndPlay", -- クライアント→サーバー（引数なし。途中終了）
		ShotResult = "ShotResult", -- サーバー→クライアント (Types.ShotResult)
		PlayResult = "PlayResult", -- サーバー→クライアント (Types.PlayResult)
		ScorePopup = "ScorePopup", -- サーバー→クライアント (kind: "Combo"|"Explosion", position: Vector3, value: number)
	},

	-- 演出（クライアント）
	Effects = {
		Explosion = {
			Particles = 40,
			Lifetime = NumberRange.new(0.5, 1.0),
			SpeedScale = NumberRange.new(0.6, 1.4), -- 爆発半径に掛ける（stud/s）
			SizeStart = 3,
			SizeEnd = 8,
			ColorStart = Color3.fromRGB(255, 180, 60),
			ColorEnd = Color3.fromRGB(80, 80, 80),
			LightEmission = 0.7,
			FlashColor = Color3.fromRGB(255, 160, 40),
			FlashStartScale = 0.3, -- 爆発半径に対する閃光の初期直径の比
			FlashEndScale = 1.5,
			FlashTime = 0.3, -- 秒
			Cleanup = 2, -- 演出用パーツを消すまでの秒数
		},
		Shockwave = {
			Color = Color3.fromRGB(120, 220, 255),
			-- ドーム（光る球）
			StartScale = 0.2, -- 半径に対するドームの初期直径の比
			EndScale = 2.0, -- 半径に対するドームの最終直径の比（2.0 で効果半径ちょうど）
			StartTransparency = 0.45,
			Time = 0.6, -- 秒
			-- 床を走るリング（効果半径まで広がる）
			RingThickness = 0.3,
			RingTime = 0.45,
			RingStartTransparency = 0.1,
			-- 中心の閃光
			FlashColor = Color3.fromRGB(230, 250, 255),
			FlashSize = 6,
			FlashTime = 0.2,
			-- 粒子
			Particles = 50,
			ParticleLifetime = NumberRange.new(0.3, 0.6),
			ParticleSpeedScale = NumberRange.new(1.5, 2.5), -- 効果半径に掛ける（stud/s）
			ParticleSize = 1.5,
			Cleanup = 1.5,
		},
	},
}

return table.freeze(Config)
