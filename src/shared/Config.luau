--!strict
-- 全定数（段階1〜5）。値はすべて暫定であり、検証項目。
-- 座標系：X＝横、Y＝上、Z＝奥行き（−Z が奥）。単位は stud／秒／度。

-- ステージ寸法（派生値の計算に使うため、先にローカルで定義する）
-- 第3弾：巨大スケール化。キャラクター（身長約5）を基準に、街・アリーナ・弾を WORLD_SCALE 倍にする。
-- 街の配置（StageBuilder の座標）はすべてこの倍率で広げる（反射ルート・誘爆の距離の関係は変わらない）
local WORLD_SCALE = 2
local ARENA_HALF_WIDTH = 60 * WORLD_SCALE -- 反射壁の内面の X（±）。指示書の初期値 40 → 60 → 巨大スケール化で ×2
local LAUNCH_DEPTH = 35 * WORLD_SCALE -- 発射ラインから街の手前までの奥行き
local TOWN_DEPTH = 95 * WORLD_SCALE -- 街エリアの奥行き（Phase 7：80 → 95 → 巨大スケール化で ×2）
local WALL_HEIGHT = 36 -- 24 → 36（巨大スケール化。×2 にすると遠景が隠れるので ×1.5）
local WALL_THICKNESS = 2
local LAUNCH_LINE_Z = 0 -- 発射ラインの Z（判断：原点に置く）
local ARENA_REAR_MARGIN = 4 -- 発射ラインより手前（+Z 側）のアリーナの床・反射壁の長さ（その手前は広いフィールド Config.Field。Field.FrontGap と同じにする）
local FLOOR_TOP_Y = 0.5 -- 床の上面（Studio 既定の Baseplate 上面 Y=0 との Z ファイティングを避けるため少し上げる）
local FLOOR_THICKNESS = 2

local BULLET_RADIUS = 7.5 -- 2.5 → 3.75 → 巨大スケール化で ×2（直径 15＝キャラクターの約3倍の巨大な鉄球）
local BULLET_HOVER_GAP = 0.5 -- 弾の下端と床の隙間（床との摩擦・接触を避ける）

local Types = require(script.Parent.Types)

local UNLOCK_SCORE = 500000 -- 次のステージの解放に必要なスコア（前のステージそれぞれのベスト）

local STAGES: { Types.StageDef } = {
	{ Id = "Stage1_Town", Icon = "🏢", Launcher = "Slingshot", UnlockRequirements = {} },
	{ Id = "Stage2_Castle", Icon = "🏯", Launcher = "Cannon", UnlockRequirements = {} },
	-- 第3弾 Phase A：精密ガラス美術館。町と城の両方でスコア UNLOCK_SCORE 以上を出すと解放される
	{
		Id = "Stage3_Museum",
		Icon = "🗼",
		Launcher = "Catapult",
		BulletStyle = "Plasma",
		UnlockRequirements = {
			{ StageId = "Stage1_Town", MinScore = UNLOCK_SCORE },
			{ StageId = "Stage2_Castle", MinScore = UNLOCK_SCORE },
		},
	},
	-- 第3弾 Phase B：古代神殿・巨大像。美術館（ステージ3）でスコア UNLOCK_SCORE 以上を出すと解放される
	{
		Id = "Stage4_Temple",
		BulletStyle = "Rock",
		Icon = "🐫",
		Launcher = "Ballista",
		UnlockRequirements = {
			{ StageId = "Stage3_Museum", MinScore = UNLOCK_SCORE },
		},
	},
	-- 第3弾 Phase C：惑星・宇宙基地。古代神殿（ステージ4）でスコア UNLOCK_SCORE 以上を出すと解放される
	{
		Id = "Stage5_Planet",
		BulletStyle = "Missile",
		Icon = "🪐",
		Launcher = "RocketPad",
		-- 広大なステージ：奥行き 2 倍・反射回数を増やす・長く飛ぶ・予測線も 3 回反射まで
		DepthScale = 2,
		MaxReflections = 10,
		BulletMaxLifetime = 18,
		PredictionReflections = 3,
		UnlockRequirements = {
			{ StageId = "Stage4_Temple", MinScore = UNLOCK_SCORE },
		},
	},
}

local function stageDef(stageId: unknown): Types.StageDef?
	for _, stage in STAGES do
		if stage.Id == stageId then
			return stage
		end
	end
	return nil
end

local Config = {
	-- ステージごとの値（ステージの定義に書かれていなければ、共通の値）
	StageDepthScale = function(stageId: unknown): number
		local def = stageDef(stageId)
		return if def and def.DepthScale then def.DepthScale else 1
	end,
	-- 奥壁の内面の Z
	StageBackWallZ = function(stageId: unknown): number
		local def = stageDef(stageId)
		local scale = if def and def.DepthScale then def.DepthScale else 1
		return LAUNCH_LINE_Z - LAUNCH_DEPTH - TOWN_DEPTH * scale
	end,
	StageMaxReflections = function(stageId: unknown): number
		local def = stageDef(stageId)
		return if def and def.MaxReflections then def.MaxReflections else 4
	end,
	StageBulletMaxLifetime = function(stageId: unknown): number
		local def = stageDef(stageId)
		return if def and def.BulletMaxLifetime then def.BulletMaxLifetime else 10
	end,
	StagePredictionReflections = function(stageId: unknown): number
		local def = stageDef(stageId)
		return if def and def.PredictionReflections then def.PredictionReflections else 1
	end,

	-- ステージ
	WorldScale = WORLD_SCALE, -- 街の配置・建物の大きさの倍率（StageBuilder が使う）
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

	-- Phase 7：複数プレイヤーの同居（マルチインスタンス化）。プレイヤーごとに専用のアリーナを X 方向に並べる。
	-- 座標はすべて「アリーナの原点（ArenaOrigin）＋ローカル座標」。ローカル座標は従来の値のまま
	-- 間隔：遠景（山並み）が中心から約 ±1,900 まで広がるため 4000（指示書の 1000 では隣の遠景・海が重なる）
	ArenaSpacingX = 4000,
	MaxPlayersPerServer = 6, -- 空きスロットがないときは参加を断る（公開時はゲーム設定のサーバーの最大人数もこの値にそろえる）

	-- Phase 9：ステージ（表示順）。Icon はステージ選択・図鑑の見出しに使う（言語非依存）。
	-- UnlockRequirements：解放条件（{ StageId, MinScore } の配列。すべて満たすと解放。空なら最初から解放）。判定は shared の StageUnlock。
	-- 例（Phase A 以降）：{ { StageId = "Stage1_Town", MinScore = UnlockScore }, { StageId = "Stage2_Castle", MinScore = UnlockScore } }
	-- Launcher：発射台の見た目（性能はすべて同じ）
	Stages = STAGES, -- 定義は上の STAGES（型 Types.StageDef）
	UnlockScore = UNLOCK_SCORE, -- 次のステージを解放するのに必要な自己ベスト（Vo3.3）
	DefaultStage = "Stage1_Town",
	StageSelectCooldown = 1.0, -- ステージ切り替え（アリーナの作り直し）を受け付ける最短間隔（秒）

	-- Phase 9：プレイヤーデータ（DataStore）。自己ベストはステージ別。読み込みに失敗したセッションは保存しない（既存データを消さないため）
	Data = {
		StoreName = "DSA_PlayerData_v1",
		KeyPrefix = "u_",
		LoadRetries = 3,
		SaveRetries = 3,
		RetryWait = 1, -- 秒
		AutoSaveInterval = 120, -- 秒（変更があったプロフィールだけ）
		ScorePerCoin = 1000, -- 1プレイのベストショット ÷ これ（切り捨て）をコインとして獲得する（100 → 1000：ユーザー指示）
	},

	-- 音量（プレイヤーごとにサーバーのデータへ保存し、次回もその音量で始める）
	-- 段階 0〜Levels。BGM は 段階/Levels を BGM のグループに、効果音は MasterVolume × 段階/Levels を効果音のグループに掛ける
	Audio = {
		Levels = 10,
		DefaultBgm = 6, -- うるさいとの指摘で、最初は今までの 6 割
		DefaultSe = 6,
		SaveDelay = 0.8, -- 最後に変えてからこの秒数待ってサーバーへ送る（続けて押したときにまとめる）
	},
	-- Phase 9：ランキング（ステージ別）。上位 TopCount 人は順位、それ以外は「TOP ◯%」（スコア帯ごとの人数で近似）。
	-- 参加者が SmallPopulation 人未満のうちは「順位／参加者数」
	Ranking = {
		OrderedStorePrefix = "DSA_Best_v1_", -- ＋ステージ ID（OrderedDataStore。キーは UserId）
		HistogramStore = "DSA_RankHist_v1", -- キーはステージ ID（スコア帯ごとの人数）
		TopCount = 100,
		SmallPopulation = 100,
		CacheTime = 60, -- 秒（順位表・ヒストグラムの読み直し間隔）
		-- 期間別の順位表（フィールドのスコア表）。OrderedDataStore の名前は PeriodStorePrefix ＋ステージ ID ＋ "_" ＋期間のキー
		-- 期間のキー：日 "D20261206"、週 "W<月曜はじまりの週の通し番号>"、月 "M202612"。区切りは日本時間（TimeZoneOffset）
		PeriodStorePrefix = "DSA_Period_v1_",
		Periods = { "Day", "Week", "Month" }, -- スコア表のタブの順（"All" を足すと全期間も出せる）
		TimeZoneOffset = 9 * 3600, -- 秒（日本時間 UTC+9 で日・週・月を区切る）
		-- スコア帯の下限（昇順）。帯の中は直線で補間して割合を出す
		BandEdges = {
			0, 1000, 2500, 5000, 10000, 15000, 20000, 30000, 40000, 50000, 65000, 80000, 100000, 125000,
			150000, 200000, 250000, 300000, 400000, 500000, 700000, 1000000, 1500000, 2000000,
		},
	},
	-- Phase 9：視覚図鑑（集めると、シルエットからカラー表示に変わる）。Id は収集物（タグ Collectible）の属性 CatalogId。
	-- 収集物は、アリーナの隅・高い所・建物の中に置く小さなお宝。置き場所は1投ごとに抽選する（StageBuilder の候補から）。
	-- 見た目は StageBuilder が作る（ReplicatedStorage.DSA_Catalog）
	CatalogItems = {
		{ Id = "ManekiNeko", Stage = "Stage1_Town" },
		{ Id = "RubberDuck", Stage = "Stage1_Town" },
		{ Id = "GiftBox", Stage = "Stage1_Town" },
		{ Id = "GoldBars", Stage = "Stage1_Town" },
		{ Id = "Diamond", Stage = "Stage1_Town" },
		{ Id = "TeddyBear", Stage = "Stage1_Town" },
		{ Id = "ToyRobot", Stage = "Stage1_Town" },
		{ Id = "ToyRocket", Stage = "Stage1_Town" },
		{ Id = "Kabuto", Stage = "Stage2_Castle" },
		{ Id = "Senryobako", Stage = "Stage2_Castle" },
		{ Id = "Makimono", Stage = "Stage2_Castle" },
		{ Id = "Daruma", Stage = "Stage2_Castle" },
		{ Id = "Katana", Stage = "Stage2_Castle" },
		{ Id = "Koban", Stage = "Stage2_Castle" },
		{ Id = "Sensu", Stage = "Stage2_Castle" },
		{ Id = "Shuriken", Stage = "Stage2_Castle" },
		{ Id = "Moai", Stage = "Stage3_Museum" },
		{ Id = "GoldenApple", Stage = "Stage3_Museum" },
		{ Id = "GlassSlipper", Stage = "Stage3_Museum" },
		{ Id = "AncientVase", Stage = "Stage3_Museum" },
		{ Id = "CrystalSkull", Stage = "Stage3_Museum" },
		{ Id = "RoyalTiara", Stage = "Stage3_Museum" },
		{ Id = "Meteorite", Stage = "Stage3_Museum" },
		{ Id = "PaintingFrame", Stage = "Stage3_Museum" },
		{ Id = "PharaohMask", Stage = "Stage4_Temple" },
		{ Id = "Scarab", Stage = "Stage4_Temple" },
		{ Id = "Ankh", Stage = "Stage4_Temple" },
		{ Id = "Bastet", Stage = "Stage4_Temple" },
		{ Id = "CanopicJar", Stage = "Stage4_Temple" },
		{ Id = "HieroglyphTablet", Stage = "Stage4_Temple" },
		{ Id = "SunAmulet", Stage = "Stage4_Temple" },
		{ Id = "Armillary", Stage = "Stage4_Temple" },
		{ Id = "AstroHelmet", Stage = "Stage5_Planet" },
		{ Id = "MoonRock", Stage = "Stage5_Planet" },
		{ Id = "MiniSatellite", Stage = "Stage5_Planet" },
		{ Id = "GreenAlien", Stage = "Stage5_Planet" },
		{ Id = "EnergyCore", Stage = "Stage5_Planet" },
		{ Id = "MiniRover", Stage = "Stage5_Planet" },
		{ Id = "StarChart", Stage = "Stage5_Planet" },
		{ Id = "GoldMedal", Stage = "Stage5_Planet" },
	},
	-- 図鑑の収集物。スコア・連鎖・弾や破片の動きには一切関わらない（置き場所を抽選してもランキングが公平なまま）。
	-- 集まるのは、弾が直接触れたときと、衝撃波（ShockwaveRadius 以内）を受けたときだけ。爆発・破片・崩落では集まらない。
	-- 隅の収集物（属性 NeedsReflection）は、壁で1回以上反射した弾が触れたときと、その弾の衝撃波でだけ集まる
	-- （アリーナの中はどこでもまっすぐ撃って届くため、反射を条件にする）
	Collectibles = {
		ShockwaveRadius = 24, -- 衝撃波の中心から収集物の当たり箱の表面まで（屋根の上は、真下近くで衝撃波を出すと届く）
		HitboxSize = Vector3.new(6, 6, 6), -- 見えない当たり箱（見た目より少し大きめ）
		LightColor = Color3.fromRGB(255, 230, 150),
		ReflectLightColor = Color3.fromRGB(120, 230, 255), -- 隅の収集物（反射した弾でしか集まらない）は反射の色で光らせる
		LightRange = 14,
		LightBrightness = 1.6,
	},

	-- Phase 9：ステージ2「日本の城」のアリーナの見た目（寸法・反射壁・発射ラインは町と同じ。見た目だけ和風にする）
	CastleArena = {
		FloorColor = Color3.fromRGB(150, 144, 132), -- 石畳の城内広場
		FloorMaterial = Enum.Material.Cobblestone,
		PathColor = Color3.fromRGB(190, 182, 166), -- 発射ラインから城門へ続く石の参道
		PathMaterial = Enum.Material.Slate,
		PathWidth = 34,
		GravelColor = Color3.fromRGB(205, 198, 182), -- 参道の両脇の白砂利
		GravelMaterial = Enum.Material.Pebble,
		GravelWidth = 10,
		-- 城壁（塀）：下は石垣、上は白壁、いちばん上に瓦屋根。反射の判定は従来の壁のパーツ（見えなくする）
		StoneColor = Color3.fromRGB(128, 122, 110),
		StoneMaterial = Enum.Material.Slate,
		StoneHeight = 9,
		PlasterColor = Color3.fromRGB(242, 238, 228),
		PlasterHeight = 9, -- 石垣の上の白壁の高さ
		BeamColor = Color3.fromRGB(70, 52, 40), -- 白壁の柱・横木（こげ茶の木）
		BeamSpacing = 16,
		TileColor = Color3.fromRGB(52, 58, 72), -- 濃い青黒の瓦
		TileHeight = 3,
		TileOverhang = 2.5, -- 瓦屋根が壁の厚みからはみ出す量（片側）
		LaunchLineColor = Color3.fromRGB(255, 205, 90),
		-- フィールド（発射ラインより手前の広場）
		PlazaColor = Color3.fromRGB(196, 186, 164),
		PlazaMaterial = Enum.Material.Pebble,
		EdgeWallColor = Color3.fromRGB(128, 122, 110),
		EdgeWallMaterial = Enum.Material.Slate,
	},
	-- 第3弾 Phase A：ステージ3「精密ガラス美術館」のアリーナの見た目（寸法・反射壁・発射ラインは町と同じ）
	MuseumArena = {
		FloorColor = Color3.fromRGB(236, 237, 241), -- 白い大理石の床
		FloorMaterial = Enum.Material.Marble,
		MirrorColor = Color3.fromRGB(48, 70, 92), -- 鏡面タイルの帯（絨毯の両脇。反射させて光らせる）
		MirrorReflectance = 0.55,
		MirrorWidth = 26,
		CarpetColor = Color3.fromRGB(172, 24, 42), -- 発射ラインから塔の入口へ続く赤い絨毯
		CarpetMaterial = Enum.Material.Fabric,
		CarpetWidth = 24,
		TrimColor = Color3.fromRGB(255, 205, 70), -- 絨毯の縁の金線
		TrimWidth = 1.2,
		CarpetEndZ = -166, -- 絨毯の奥の端（塔の入口の手前）
		FrameColor = Color3.fromRGB(45, 50, 58), -- 枠：空とのコントラストが出る濃いチャコールグレーの金属
		FrameWidth = 1.8,
		FrameDepth = 1.2, -- 枠がガラス面（壁の厚み）より前後へ飛び出す量（段差）
		FrameSpacing = 20,
		GlassColor = Color3.fromRGB(220, 230, 235), -- 空の青と被らない白に近い薄グレー
		GlassTransparency = 0.7,
		GlassReflectance = 0.3,
		LineColor = Color3.fromRGB(110, 235, 255), -- 壁の上端の発光ライン
		LaunchLineColor = Color3.fromRGB(110, 235, 255),
		PlazaColor = Color3.fromRGB(222, 224, 230),
		PlazaMaterial = Enum.Material.Marble,
		EdgeWallColor = Color3.fromRGB(205, 210, 218),
		EdgeWallMaterial = Enum.Material.Metal,
		-- 遠景：海辺（町の遠景を使う）に白い吊り橋を足す。位置は中心（アリーナの中心）からの相対 Z
		Bridge = {
			Z = -500,
			DeckLength = 1900,
			DeckWidth = 30,
			DeckHeight = 26, -- 水面から甲板までの高さ
			TowerX = 340,
			TowerHeight = 190, -- 甲板から塔の先端まで
			Color = Color3.fromRGB(245, 247, 250),
			CableColor = Color3.fromRGB(235, 238, 244),
			CableSegments = 24,
			PierSpacing = 190,
		},
	},
	-- 第3弾 Phase B：ステージ4「古代神殿・巨大像」のアリーナの見た目（寸法・反射壁・発射ラインは町と同じ）
	TempleArena = {
		FloorColor = Color3.fromRGB(214, 188, 138), -- 砂岩の石畳
		FloorMaterial = Enum.Material.Sandstone,
		PathColor = Color3.fromRGB(176, 146, 100), -- 発射ラインから巨像へ続く参道
		PathMaterial = Enum.Material.Cobblestone,
		PathWidth = 30,
		PathEndZ = -150, -- 参道の奥の端（巨像の前）
		PathTrimColor = Color3.fromRGB(70, 140, 190), -- 参道の縁のラピスラズリ色の線
		SandColor = Color3.fromRGB(232, 208, 150), -- 参道の両脇の砂
		SandMaterial = Enum.Material.Sand,
		SandWidth = 40,
		-- 反射壁：砂岩の壁に、古代文字のレリーフ（暗い帯と金の記号）と松明
		WallColor = Color3.fromRGB(205, 174, 122),
		WallMaterial = Enum.Material.Sandstone,
		CapColor = Color3.fromRGB(176, 146, 100),
		CapHeight = 2.4,
		CapOverhang = 1.6,
		ReliefColor = Color3.fromRGB(104, 76, 48), -- レリーフの暗い帯
		ReliefBandHeight = 7,
		GlyphColor = Color3.fromRGB(214, 172, 72), -- 古代文字の記号（金）
		GlyphSpacing = 9,
		GlyphLayers = 2, -- 帯の段数
		TorchSpacing = 44,
		TorchColor = Color3.fromRGB(255, 150, 50),
		TorchLightRange = 26,
		TorchLightBrightness = 0.9,
		LaunchLineColor = Color3.fromRGB(80, 190, 230),
		-- フィールド（発射ラインより手前の広場）
		PlazaColor = Color3.fromRGB(222, 198, 150),
		PlazaMaterial = Enum.Material.Sand,
		EdgeWallColor = Color3.fromRGB(190, 160, 112),
		EdgeWallMaterial = Enum.Material.Sandstone,
	},
	-- 第3弾 Phase C：ステージ5「惑星・宇宙基地」のアリーナの見た目（寸法・反射壁・発射ラインは町と同じ）
	PlanetArena = {
		FloorColor = Color3.fromRGB(128, 104, 96), -- 赤茶けた岩盤
		FloorMaterial = Enum.Material.Basalt,
		PathColor = Color3.fromRGB(58, 64, 76), -- 発射ラインから基地へ続く金属の道
		PathMaterial = Enum.Material.DiamondPlate,
		PathWidth = 30,
		PathEndZ = -270,
		PathTrimColor = Color3.fromRGB(60, 220, 255), -- 道の縁の青い光
		SandColor = Color3.fromRGB(178, 120, 90), -- 道の両脇の赤い砂
		SandMaterial = Enum.Material.Sand,
		SandWidth = 40,
		-- 反射壁：金属パネルの壁に、光る帯と警告灯
		WallColor = Color3.fromRGB(70, 78, 92),
		WallMaterial = Enum.Material.Metal,
		CapColor = Color3.fromRGB(40, 44, 54),
		CapHeight = 2.4,
		CapOverhang = 1.6,
		PanelColor = Color3.fromRGB(46, 52, 64), -- パネルの暗い帯
		PanelBandHeight = 7,
		StripColor = Color3.fromRGB(60, 220, 255), -- 光る帯
		LampColor = Color3.fromRGB(255, 120, 60), -- 警告灯
		-- 壁の見た目：AI メッシュの壁パネル（光る帯と警告灯つき）。元の寸法 native を高さ Height に合わせた幅で、壁の長さに並べる
		WallMesh = { MeshId = "rbxassetid://115486635970433", TextureId = "rbxassetid://77750732349504", Native = Vector3.new(7.55, 8.29, 3), Height = 26, Thickness = 3 },
		LampSpacing = 44,
		LampLightRange = 26,
		LampLightBrightness = 0.9,
		LaunchLineColor = Color3.fromRGB(60, 220, 255),
		-- フィールド（発射ラインより手前の広場）
		PlazaColor = Color3.fromRGB(138, 114, 104),
		PlazaMaterial = Enum.Material.Basalt,
		EdgeWallColor = Color3.fromRGB(62, 68, 80),
		EdgeWallMaterial = Enum.Material.Metal,
	},
	-- 第3弾 Phase C：ステージ5の遠景（赤い荒れ地・岩山・クレーター・巨大な惑星・遠くの基地のドーム）。すべて見た目だけ
	PlanetScenery = {
		GroundColor = Color3.fromRGB(156, 102, 76),
		GroundMaterial = Enum.Material.Basalt,
		QuayColor = Color3.fromRGB(58, 64, 76),
		RockCount = 22, -- アリーナの外の岩
		RockColor = Color3.fromRGB(110, 78, 62),
		Hills = {
			{ center = Vector2.new(-700, -300), size = 520 },
			{ center = Vector2.new(780, -420), size = 600 },
			{ center = Vector2.new(-1100, -1000), size = 900 },
			{ center = Vector2.new(1200, -1100), size = 950 },
			{ center = Vector2.new(0, -1500), size = 1200 },
			{ center = Vector2.new(-1500, 100), size = 760 },
			{ center = Vector2.new(1500, 150), size = 800 },
		},
		HillColor = Color3.fromRGB(122, 80, 60),
		HillFarColor = Color3.fromRGB(110, 90, 100),
		-- 遠くの基地のドーム（半分沈めた球）
		Domes = {
			{ center = Vector2.new(-520, -700), size = 120 },
			{ center = Vector2.new(560, -820), size = 160 },
			{ center = Vector2.new(260, -520), size = 70 },
		},
		DomeColor = Color3.fromRGB(150, 200, 230),
		DomeMesh = { MeshId = "rbxassetid://112326791102482", TextureId = "rbxassetid://109282898232700", Native = Vector3.new(22.45, 16, 22.48) }, -- 遠くの基地（AI メッシュ）
		Craters = {
			{ center = Vector2.new(-330, -330), radius = 90 },
			{ center = Vector2.new(400, -400), radius = 110 },
		},
		CraterColor = Color3.fromRGB(86, 58, 46),
	},
	-- 第3弾 Phase B：ステージ4の遠景（砂漠・砂丘・ピラミッド・オアシス・ヤシの木）。すべて見た目だけ
	TempleScenery = {
		SandColor = Color3.fromRGB(226, 198, 140),
		SandMaterial = Enum.Material.Sand,
		QuayColor = Color3.fromRGB(190, 158, 108),
		GroundColor = Color3.fromRGB(214, 184, 126), -- 海の代わりの砂漠の面
		TreeCount = 18, -- アリーナの外のヤシの木
		TrunkColor = Color3.fromRGB(130, 100, 64),
		PalmColor = Color3.fromRGB(70, 140, 70),
		Dunes = {
			{ center = Vector2.new(-700, -300), size = 520 },
			{ center = Vector2.new(780, -420), size = 600 },
			{ center = Vector2.new(-1100, -1000), size = 900 },
			{ center = Vector2.new(1200, -1100), size = 950 },
			{ center = Vector2.new(0, -1500), size = 1200 },
			{ center = Vector2.new(-1500, 100), size = 760 },
			{ center = Vector2.new(1500, 150), size = 800 },
		},
		DuneColor = Color3.fromRGB(222, 190, 128),
		DuneFarColor = Color3.fromRGB(205, 175, 150),
		-- ピラミッド：AI 生成のメッシュ（base・height は大きさ。center は中心からの相対）。読み込みに失敗したら段々の四角い板で代用
		PyramidMeshId = "rbxassetid://131736987305591",
		PyramidTextureId = "rbxassetid://136467870844299",
		Pyramids = {
			{ center = Vector2.new(-420, -820), base = 420, height = 390, layers = 16 },
			{ center = Vector2.new(360, -980), base = 560, height = 520, layers = 18 },
			{ center = Vector2.new(820, -640), base = 260, height = 240, layers = 12 },
		},
		PyramidColor = Color3.fromRGB(214, 180, 118),
		PyramidFarColor = Color3.fromRGB(198, 168, 146),
		-- オアシス：池と、まわりのヤシ
		Oases = {
			{ center = Vector2.new(-330, -330), radius = 90 },
			{ center = Vector2.new(400, -400), radius = 110 },
		},
		OasisColor = Color3.fromRGB(60, 170, 180),
	},
	-- Phase 9：ステージ2の遠景（水堀・桜と松・雪化粧の富士山風の山）。すべて見た目だけ
	CastleScenery = {
		GrassColor = Color3.fromRGB(110, 150, 80),
		QuayColor = Color3.fromRGB(120, 115, 105), -- 堀に面した石垣
		WaterColor = Color3.fromRGB(55, 105, 115), -- 水堀（少し緑がかった水面）
		TreeCount = 30, -- 桜と松を交互に
		SakuraColor = Color3.fromRGB(255, 185, 210),
		SakuraColor2 = Color3.fromRGB(255, 215, 230),
		PineColor = Color3.fromRGB(45, 95, 55),
		TrunkColor = Color3.fromRGB(95, 70, 55),
		-- 対岸の森（小さな緑の球を並べる）。中心と広さはアリーナの中心からの相対
		Forests = {
			{ center = Vector2.new(-480, -40), size = Vector2.new(220, 650), count = 60 },
			{ center = Vector2.new(480, -40), size = Vector2.new(220, 650), count = 60 },
			{ center = Vector2.new(0, -650), size = Vector2.new(900, 200), count = 80 },
		},
		ForestColor = Color3.fromRGB(60, 105, 70),
		ForestFarColor = Color3.fromRGB(105, 125, 130),
		ForestSize = NumberRange.new(25, 60),
		-- 富士山風の山：円柱を段々に重ねた円すい。上の SnowLayers 段は雪
		Fuji = { center = Vector2.new(150, -1650), baseDiameter = 1700, height = 820, layers = 18, snowLayers = 6 },
		FujiColor = Color3.fromRGB(95, 110, 150),
		SnowColor = Color3.fromRGB(245, 248, 255),
		-- 両脇の低い山並み（半分沈めた球）
		Hills = {
			{ center = Vector2.new(-1100, -1200), size = 800 },
			{ center = Vector2.new(-1500, -500), size = 700 },
			{ center = Vector2.new(1200, -1150), size = 850 },
			{ center = Vector2.new(1500, -450), size = 700 },
		},
		HillColor = Color3.fromRGB(85, 115, 110),
	},

	-- 照準
	LaunchHalfWidth = 45 * WORLD_SCALE, -- 発射位置 X の範囲（±）。アリーナの横幅に合わせる
	AimAngleMax = 60, -- 度
	AimSlideSpeed = 40 * WORLD_SCALE, -- stud/s
	AimTurnSpeed = 45, -- 度/秒（照準のボタン ↶ ↷ を押している間）
	TouchAimOffsetPx = 80,
	FirePendingTimeout = 1.0, -- 発射送信後、サーバーの状態通知が来ないときに再送を許可するまでの秒数

	-- 弾
	BulletRadius = BULLET_RADIUS,
	BulletSpeed = 145, -- stud/s（巨大スケール化：90 → 145。距離は ×2 なので、飛ぶ時間は少し長くなる）
	BulletKeepsSpeedOnImpact = true,
	BulletHoverGap = BULLET_HOVER_GAP,
	BulletFlightY = FLOOR_TOP_Y + BULLET_HOVER_GAP + BULLET_RADIUS, -- 弾の中心の飛行高さ（固定）
	BulletDensity = 2, -- 弾コアの密度（質量を固定するため CustomPhysicalProperties で指定）
	BulletYTolerance = 0.01, -- 飛行高さからのずれがこれを超えたら位置を補正する
	BulletContactSkin = 0.05, -- 壁との接触位置から法線方向へ離す距離（次フレームで重なり判定にならないように）
	BulletWallLookaheadFrames = 2, -- 壁判定で何フレーム先まで見るか
	ReflectionMaxIterationsPerStep = 4, -- 1ステップ内で処理する反射の最大回数（角での連続反射用）
	BulletVisualScale = 1.0, -- クライアントが描く弾の直径（コア直径に対する比。見た目と判定の大きさを一致させる）
	BulletVisualColor = Color3.fromRGB(48, 48, 56), -- 発射台の玉（黒い鉄球）
	BulletVisualMaterial = Enum.Material.Metal,
	-- 第3弾 Phase A：ステージ3の弾「プラズマ・コア球」（クライアントの見た目だけ。半径・物理・判定は鉄球と同じ）
	-- 水色に光るネオンのコアに、細い黒い金属のリングを違う角度で交差させて回す
	-- 第3弾 Phase B：ステージ4の弾「岩」（クライアントの見た目だけ。AI 生成の岩のメッシュを、鉄球の少し外側にかぶせる）
	-- 第3弾 Phase C：ステージ5のミサイル弾（見た目だけ。下の球は見えなくして、飛ぶ向きにミサイルを重ねる）
	MissileBullet = {
		MeshId = "rbxassetid://107548768955936", -- AI 生成のミサイル（長い軸が Y、先端が +Y）
		TextureId = "rbxassetid://78634309328019",
		MeshAspect = 0.343, -- 全長に対する太さ（メッシュの元の比率 1.03 / 3）
		FlameColor = Color3.fromRGB(255, 170, 60),
		FlameCoreColor = Color3.fromRGB(255, 240, 180),
		LengthScale = 3.0, -- 球の直径に対するミサイルの全長
		BodyScale = 0.55, -- 球の直径に対する胴の太さ
		LightColor = Color3.fromRGB(255, 170, 70),
		LightRange = 30,
		LightBrightness = 1.4,
	},
	RockBullet = {
		MeshId = "rbxassetid://122746739239894",
		TextureId = "rbxassetid://82405438340484",
		Scale = 1.1, -- 鉄球の直径に対する岩の大きさ（球をすっぽり覆う）
		CoreColor = Color3.fromRGB(150, 126, 92), -- 下の球の色（岩の隙間から見える）
		CoreMaterial = Enum.Material.Slate,
		SpinRate = 5, -- 飛ぶときの回転（rad/秒）
	},
	PlasmaBullet = {
		CoreColor = Color3.fromRGB(90, 230, 255),
		CoreMaterial = Enum.Material.Neon,
		LightColor = Color3.fromRGB(120, 235, 255),
		LightRange = 36,
		LightBrightness = 1.5,
		RingColor = Color3.fromRGB(22, 24, 30),
		RingMaterial = Enum.Material.Metal,
		RingRadiusScale = 1.14, -- リングの半径（弾の半径に対する比）
		RingThickness = 0.55, -- リングの太さ（半径方向・軸方向）
		RingSegments = 16, -- 1本のリングを組む棒の数
		-- リングごとの傾き（X, Y, Z 度）と回る速さ（度/秒）
		Rings = {
			{ tilt = Vector3.new(0, 0, 0), spin = 160 },
			{ tilt = Vector3.new(60, 0, 0), spin = -210 },
			{ tilt = Vector3.new(0, 60, 40), spin = 260 },
		},
	},
	BulletVisualEndGrace = 0.3, -- サーバーの弾が消えてから、クライアントの表示を消すまでの猶予（秒。複製の遅れぶん）

	-- 弾の終了
	-- 反射回数の上限（4）と生存時間（10 秒）は、ステージごとの値（上の StageMaxReflections / StageBulletMaxLifetime）
	BulletStallSpeed = 7, -- 実移動速度がこれ未満の状態が続いたら停滞とみなす（stud/s）
	BulletStallTime = 0.5, -- 秒
	BulletRapidReflectWindow = 0.1, -- この秒数内に
	BulletRapidReflectCount = 3, -- この回数以上反射したら停滞とみなす

	-- 予測線
	-- 予測線の反射回数（1）は、ステージごとの値（StagePredictionReflections）
	MaxPredictionReflections = 3, -- 予測線の部品を用意する数（ステージの値の最大）
	PredictionMaxDistance = 800, -- 予測経路の最大長（Spherecast の上限 1024 未満）

	-- 弾の衝撃
	BulletImpactVelocityChange = 70, -- 巨大スケール化：速度は √2 倍（重力は同じなので、飛ぶ高さ・距離が街の大きさに比例する） -- 弾が接触して破壊したパーツに与える速度変化（stud/s）
	BulletImpactExplosiveRatio = 0.2, -- Explosive に当たったときの速度変化の倍率（導火線の間に爆発範囲の外へ飛ばないように）
	BulletContactMargin = 0.2, -- 弾の接触判定で、半径に足す余裕（物理で押し離されて重ならないため。実際の形との距離で判定）
	BulletContactSampleStep = 0.25, -- 1フレームの移動区間を、この間隔（stud）で区切って接触を調べる

	-- 衝撃波
	ShockwaveMinDelay = 0.15, -- 発射からこの秒数以上たたないと発動できない
	ShockwaveVelocityChange = 85, -- 基本の速度変化（stud/s）。タグ別係数を掛ける
	ShockwaveUpwardRatio = 0.3, -- 外向きの方向に加える上向き成分の比
	ShockwaveRadiusByTag = { -- タグごとの効果半径（stud。中心からパーツ表面までの距離で判定）
		Normal = 28, -- 巨大スケール化で半径はすべて ×2
		Fragile = 44,
		Explosive = 44,
		HighValue = 48, -- ブラッシュアップ v2：18 → 24（黄金ターゲットが残りにくいように）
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
	CollapseToppleVelocity = 14,

	-- 爆発
	ExplosionRadius = 50, -- 巨大スケール化：25 → 50
	ExplosionVelocityChange = 100,
	ExplosionFuse = 2.0, -- 秒。弾・崩落・破片で壊れたとき（属性 Fuse があればそれを優先。爆発・衝撃波では ChainFuse）
	ChainFuse = 0.3, -- 誘爆までの秒数

	-- 破片
	MaxDebris = 150,
	DebrisLifetime = 4, -- 秒
	ShatterRemoveDelay = 0.4, -- 秒。属性 Shatter の破片（砕け散る石像の判定用の箱）が崩れてから片付くまで
	DebrisLogInterval = 1, -- 破片数のログを出す間隔（秒。変化があったときだけ）
	DebrisImpactSpeed = 28, -- 破片がこの相対速度（stud/s）以上でぶつかったら、相手を壊す（指示書にない追加仕様）

	-- ショット・セッション
	MaxShots = 3, -- 1プレイで撃てる回数
	ResultDisplayTime = 2.0, -- ショット結果を表示してから街をリセットするまでの秒数
	MaxShotTime = 14, -- 発射からの最大秒数（巨大スケール化：12 → 14）
	SettleSpeed = 2.8, -- 破片の速度がこれ以下なら静止とみなす（stud/s）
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
		DistanceWeight = 10, -- 巨大スケール化：距離が ×2 になるので、1 stud あたりは半分（点数のバランスを保つ） -- 最大水平距離（stud）あたり
		HeightWeight = 15, -- 破壊時の高さからの最大上昇（stud）あたり
		AirWeight = 500, -- 滞空時間（秒）あたり
		PerPartCap = 3000,
		PerBuildingCap = 15000,
		AirborneHeight = 2, -- 下面が床からこの高さ（stud）以上離れている間を滞空とみなす
	},
	-- デバッグ：Studio で実行しているときだけ、解放条件を無視してすべてのステージを選べるようにする（公開したゲームでは無効）
	DebugUnlockAllStages = false,
	ScoreDebugLog = true, -- ショット終了時に加点の履歴を Output に出す

	-- 通信
	RemoteMinInterval = 0.1, -- 秒
	ScoreSyncInterval = 0.1, -- ショット中の合計スコアをクライアントへ送る最短間隔（秒。変わったときだけ）
	PopupGatherTime = 0.3, -- 爆発以外の破壊の点数を、建物ごとにこの秒数まとめてから「破壊 +N」として送る（表示だけ）

	-- 演出のためにサーバーがパーツに付ける属性（クライアントはこれを見て演出する）
	Attributes = {
		DestroyedBy = "DestroyedBy", -- 破壊された原因（string）
		FuseUntil = "FuseUntil", -- 導火線が尽きるサーバー時刻（Workspace:GetServerTimeNow 基準）
		IgnoreDebris = "IgnoreDebris", -- Phase 9：true なら破片の衝突では壊れない（城の床・各層の屋根の床など、上の全部を支える大きなパーツ）
		ExplosionRadius = "ExplosionRadius", -- Phase 9：このパーツの爆発の半径（number。なければ Config.ExplosionRadius）
		Reflections = "Reflections", -- Phase 9：サーバーの弾が壁で反射した回数（number）
		Shatter = "Shatter", -- 数値。崩れた瞬間に、元の見た目（メッシュ）を石のかけら（この数）に置き換えて砕け散らせる（クライアントだけの見た目）
		ImpactMemory = "ImpactMemory", -- 第3弾 Phase B：true の破片（転がる大岩）は、衝突の速さに直近 0.3 秒の最高速度も使う（固定されたパーツに当たって跳ね返る前の速さ）
		NeedsReflection = "NeedsReflection", -- Phase 9：true の収集物（隅）は、反射した弾が触れるか、その弾の衝撃波でだけ集まる
	},

	-- カメラ：①照準中（斜め見下ろし）→ ②弾追従（弾の斜め後ろ上空）→ ③街エリアに入ったらパノラマ（少し後ろ上空へ引く）
	-- ステージごとのカメラの上書き（照準中。ない項目は Camera の値）。ステージ3：高い塔の先まで画面に入るよう、少し引いて水平に近く見る
	-- AimLookY：注視点の高さ（省略で床面）
	StageCamera = {
		Stage3_Museum = { AimHeight = 40, AimBack = 70, AimLookZ = -150, AimLookY = 17 },
		Stage4_Temple = { AimHeight = 38, AimBack = 64, AimLookZ = -160, AimLookY = 14 },
		Stage5_Planet = { AimHeight = 58, AimBack = 80, AimLookZ = -240, AimLookY = 24 },
	},
	-- ステージごとの弾追従・パノラマの上書き（ない項目は Camera の値）。ステージ5：広くて大きいので、高く引いて弾と奥の星が見えるようにする
	StageFollowCamera = {
		Stage5_Planet = { FollowHeight = 40, FollowBack = 72, FollowLookAhead = 70, FollowLookUp = 8, PanoramaHeight = 54, PanoramaBack = 90, PanoramaLookUp = 22,
			-- 最後の星に近づいたら、カメラは寄らず、星 2 つ全体を引きで見せる固定の視点にする（どこが爆発しているか分かるように）
			FinaleZ = -285, FinaleHeight = 100, FinaleBack = 190, FinaleLookZ = -375, FinaleLookY = 48 },
	},
	Camera = {
		-- フィールド（発射台をセットする前）：キャラクターの後ろ上空。街が画面の上側、キャラクターが下側に映る
		FieldHeight = 24, -- 床面からの高さ
		FieldBack = 42, -- キャラクターからの後退距離（+Z 方向）
		FieldLookZ = -80, -- 注視点の Z（街の手前）
		FieldFollowX = 0.85, -- キャラクターの X をどれだけ追うか（フィールドが広いので大きめ）
		-- 照準（発射台をセットした後）：低めの斜め後ろから。発射台とキャラクターが下側、街が上側に映る
		AimHeight = 30, -- 床面からの高さ（55 → 26：キャラクターが小さくならないように）
		AimBack = 52, -- 発射ラインからの後退距離
		AimLookZ = -110, -- 注視点の Z
		AimFollowX = 0.3, -- 発射位置の X をどれだけ追うか
		FollowHeight = 16, -- 弾追従：床面からの高さ（第3弾：低空で、高いビルを見上げながら突っ込む）
		FollowBack = 36, -- 弾追従：弾からの後退距離（+Z 方向）
		FollowLookAhead = 30, -- 弾追従：弾より先（−Z 方向）を見る距離
		FollowLookUp = 10, -- 弾追従：注視点を弾より上にする（見上げる構図）
		PanoramaHeight = 22, -- 街に入ったとき：床からの高さ（第3弾：34 → 22。ビルを下から見上げる）
		PanoramaBack = 48,
		PanoramaLookUp = 20, -- 街に入ったとき：注視点を床より上にする（見上げる構図）
		PanoramaFollowX = 0.5, -- パノラマで弾の X をどれだけ追うか（0＝中央固定、1＝完全に追う）
		PanoramaLookAtTown = 0.5, -- パノラマの注視点を弾から街の中央へ寄せる割合（壁だけが映らないように）
		OverviewHeight = 130, -- 弾が消えた後の全体表示：床からの高さ
		OverviewBack = 50, -- 全体表示：街の手前端（TownFrontZ）から手前へ下がる距離
		-- 衝撃の演出：揺れ（振幅 stud・秒。時間で減衰）と、一瞬のズームイン（FOV を Base → Punch → Base）
		Impact = {
			Explosion = { ShakeAmplitude = 2.2, ShakeDuration = 0.7 },
			Shockwave = { ShakeAmplitude = 1.6, ShakeDuration = 0.5 },
		},
		BaseFov = 70,
		PunchFov = 62,
		PunchTime = 0.15, -- 秒（Base → Punch → Base の往復）
		Smooth = 8, -- 補間係数（大きいほど速く追いつく）
		-- 図鑑の収集物の位置確認（フィールドで左上の 🎥 を押す）：街の上空を、手前から奥の壁まで自動で進んで止まる。
		-- もう一度押すと元の視点に戻る。動いている間は収集物を壁越しでも光らせる（見た目だけ）
		-- フィールド（セット前）で自由に見回す：右ドラッグで回す・ホイールで寄る／引く（PC は Roblox と同じ , . で回し I O で寄る／引く）。
		-- 動かすとキャラクターを中心に回るカメラになり、発射台をセット・🎥・発射すると、いつもの視点に戻る
		Orbit = {
			RotateSpeed = 0.3, -- 度／ピクセル（右ドラッグ）
			KeyRotateSpeed = 120, -- 度／秒（, .）
			PitchMin = 8, -- 見下ろす角度（度）
			PitchMax = 75,
			ZoomStep = 0.12, -- ホイール1目盛りの割合
			KeyZoomSpeed = 1.2, -- 割合／秒（I O）
			ZoomMin = 0.35, -- いつもの距離（約 48）に対する倍率
			ZoomMax = 2.5,
			FocusUp = 4, -- 注視点（キャラクターの足元から上へ）
		},
		Scout = {
			-- 城の天守（シャチホコの上端で床から約 121）より十分高く飛び、真上寄りに見下ろす（60 では天守にめり込んだ）
			Height = 170, -- 床からの高さ
			Back = 60, -- 注視点から手前（+Z）へ下がる距離
			StartZ = -80, -- 注視点の Z（はじめ：街の手前）
			EndZ = -215, -- 注視点の Z（おわり：奥の壁の手前）
			Speed = 40, -- stud/s（手前から奥まで約 3.4 秒）
			HighlightColor = Color3.fromRGB(255, 225, 90),
			HighlightReflectColor = Color3.fromRGB(120, 230, 255), -- 隅の収集物（反射した弾でしか集まらない）
		},
	},

	-- ステージの見た目（Phase 7：アスファルトの道路＋歩道ブロック＋重厚なコンクリート防壁）
	-- 歩道ブロックの位置・道路標示の位置は StageBuilder の設定テーブル（街の配置と一緒に管理する）
	ArenaStyle = {
		-- 地面（アスファルト）
		FloorColor = Color3.fromRGB(58, 60, 66),
		FloorMaterial = Enum.Material.Asphalt,
		-- 歩道ブロック（道路より少し高い。弾の下端 BulletHoverGap より低くして、弾に当たらないようにする）
		SidewalkHeight = 0.25,
		SidewalkColor = Color3.fromRGB(196, 194, 188),
		SidewalkMaterial = Enum.Material.Pavement,
		CurbColor = Color3.fromRGB(150, 148, 142), -- 縁石（歩道の外周）
		CurbWidth = 1.2,
		-- 道路標示（白線・中央線・横断歩道）
		MarkingThickness = 0.04,
		MarkingWidth = 0.8,
		LineColor = Color3.fromRGB(235, 235, 228),
		CenterLineColor = Color3.fromRGB(250, 200, 60),
		CenterLineGap = 1.0, -- 2本の中央線の間隔
		DashLength = 8,
		DashGap = 8,
		CrosswalkStripeWidth = 2.4,
		CrosswalkStripeGap = 2.4,
		CrosswalkLength = 10,
		-- 反射壁（コンクリート防壁）：上部に黄色と黒の警戒ストライプ＋発光ライン＋笠木
		WallColor = Color3.fromRGB(165, 162, 156),
		WallMaterial = Enum.Material.Concrete,
		-- 第3弾：街の横にいきなり高いコンクリートの壁があると不自然なので、下だけコンクリート（腰壁）、
		-- 上は透けるガラス＋支柱にして、外の緑地・海・遠景のビル群が見えるようにする（反射の判定は壁のパーツのまま）
		WallBaseHeight = 9, -- コンクリートの腰壁の高さ（警戒ストライプと発光ラインはこの上端に付ける）
		WallGlassColor = Color3.fromRGB(170, 215, 240),
		WallGlassTransparency = 0.78,
		WallPostSpacing = 24, -- ガラスの支柱の間隔
		WallPostWidth = 0.9,
		WallPostColor = Color3.fromRGB(95, 95, 100),
		BackWallColor = Color3.fromRGB(150, 140, 138),
		WallCapColor = Color3.fromRGB(95, 95, 100),
		WallCapHeight = 0.6,
		WallCapOverhang = 0.4, -- 笠木が壁の厚みからはみ出す量（両側の合計）
		StripeHeight = 3.6,
		StripeTopGap = 2.4, -- 壁の上端から警戒ストライプの上端までの距離
		StripeYellow = Color3.fromRGB(250, 200, 30),
		StripeBlack = Color3.fromRGB(25, 25, 28),
		StripeBarWidth = 1.6, -- 斜めの黒帯の幅
		StripePeriod = 6, -- 黒帯の間隔
		StripeAngle = 45, -- 度
		NeonLineColor = Color3.fromRGB(80, 220, 255),
		BackWallNeonColor = Color3.fromRGB(255, 70, 60),
		NeonLineHeight = 0.6,
		NeonLineTopGap = 0.7, -- 壁の上端から発光ラインの中心までの距離
		LaunchLineColor = Color3.fromRGB(80, 220, 255),
		LaunchLineHeight = 0.1,
		LaunchLineWidth = 0.8,
	},
	-- 発射ラインより手前のフィールド（キャラクターが自由に歩ける）
	Field = {
		FrontGap = 4, -- 発射ラインからこの距離の位置に、見えない柵を置く（キャラクターは街へ入れない。弾は通り抜ける）
		HalfWidth = 170, -- フィールドの横幅（±。アリーナの ±120 より広い。ショップや碑を置く場所）
		Depth = 160, -- 発射ラインからフィールドの手前端までの距離
		EdgeWallHeight = 3, -- 外周（左右・手前）の低い壁（見える）。その外側に見えない柵
		BarrierHeight = 30,
		SpawnZ = 36, -- キャラクターの出現位置
		SpawnSize = Vector3.new(8, 0.2, 8),
		SpawnColor = Color3.fromRGB(80, 220, 255),
		PlazaColor = Color3.fromRGB(176, 168, 156), -- フィールドの床（広場のタイル）
		PlazaMaterial = Enum.Material.Pavement,
	},
	-- フィールドの小物（スコア表・ショップ）。位置はアリーナのローカル座標（X, Z。Z は LaunchLineZ から）。
-- 発射位置の範囲（±LaunchHalfWidth = ±90）とアリーナの反射壁（±120）より外側に置き、照準と歩く道の邪魔をしない。
	-- 正面は Face の点（フィールドの中ほど）へ向ける
	FieldProps = {
		Face = Vector3.new(0, 0, 80),
		ScoreBoard = {
			Position = Vector3.new(140, 0, 26),
			BoardSize = Vector3.new(48, 32, 1), -- 板（幅・高さ・厚み）。34×22・44×28 では文字が小さくて読みにくかった
			Lift = 3, -- 床から板の下端までの高さ（支柱で支える）
			PixelsPerStud = 40,
			TopCount = 10, -- 上位 10 位まで
			RefreshInterval = 60, -- 秒（だれかのスコアが入ったときは、その場で読み直す）
			ShowNames = true, -- ユーザー名の列（自分の行は「★自分」付き）
			KeyDistance = 45, -- 板の中心からこの距離以内なら、G／T キーでステージ・期間を切り替えられる（キーは板のタブに出す）
			KeyBadgeSize = 72, -- 画素（板の上のキーの札。52 では小さかった）
			BoardColor = Color3.fromRGB(25, 30, 45),
			FrameColor = Color3.fromRGB(230, 180, 60),
			PostColor = Color3.fromRGB(90, 95, 110),
			TitleColor = Color3.fromRGB(255, 215, 80),
			TextColor = Color3.fromRGB(240, 240, 245),
			SubTextColor = Color3.fromRGB(150, 160, 180),
			TabColor = Color3.fromRGB(50, 58, 80),
			TabActiveColor = Color3.fromRGB(230, 180, 60),
			TabActiveTextColor = Color3.fromRGB(25, 30, 45),
			-- 自分のスコア：金色の帯と光る縁取り（明滅する）
			MeRowColor = Color3.fromRGB(255, 200, 60),
			MeTextColor = Color3.fromRGB(30, 25, 10),
			MeGlowColor = Color3.fromRGB(255, 245, 170),
			MeGlowPeriod = 0.8, -- 秒（縁取りが明るくなって戻るまで）
			EmptyText = "—",
		},
		Shop = {
			Position = Vector3.new(-140, 0, 26),
			Width = 22,
			Depth = 10,
			CounterHeight = 4,
			RoofHeight = 14,
			WoodColor = Color3.fromRGB(150, 100, 55),
			CounterColor = Color3.fromRGB(190, 140, 80),
			AwningColors = { Color3.fromRGB(220, 60, 60), Color3.fromRGB(245, 240, 230) },
			SignColor = Color3.fromRGB(25, 30, 45),
			SignText = "🛒 SHOP",
			PromptDistance = 14,
		},
	},

	-- キャラクター：ジャンプできる。スマホのジャンプボタンは右下の ▲・発射ボタンと重なるので、
	-- 画面の真ん中あたり（下寄り）へ動かす（JumpButtonPosition。ボタンの左上の位置）
	Character = {
		JumpHeight = 7.2,
		WalkSpeed = 28, -- 歩く速さ（標準は 16。遅いという指摘があったため速くした）
		JumpButtonPosition = UDim2.new(0.5, -35, 1, -130),
	},

	-- 発射台＝巨大スリングショット（台座＋2本の支柱＋ゴム＋玉を包む革）。大砲はステージ2（城）用に取っておく
	-- クライアントの見た目だけ。玉＝発射位置を革で包み、照準で玉と一緒に動いて向きを変える
	Launcher = {
		ForkAhead = 4, -- 玉の中心から、支柱（玉より前）までの距離
		ProngGap = 2.5, -- 玉の表面から支柱までの横のすき間（玉が支柱の間を通り抜ける）
		ProngWidth = 2.4,
		ProngTop = 6, -- 玉の中心より、支柱の上端がどれだけ高いか
		BaseSize = Vector3.new(0, 1.6, 6), -- 台座（X＝横幅は支柱の間隔から自動、Y＝高さ、Z＝奥行き）
		BandWidth = 0.9,
		PouchSize = Vector3.new(0, 0, 2.4), -- 玉を包む革（X・Y は玉の大きさから自動、Z＝厚み）
		PouchHeightRatio = 0.55, -- 革の高さ（玉の半径に対する割合）。大きいと後ろのカメラから玉が隠れる
		PouchDrop = 0.45, -- 革の中心を玉の中心からどれだけ下げるか（玉の半径に対する割合）
		WoodColor = Color3.fromRGB(150, 100, 55),
		CapColor = Color3.fromRGB(230, 180, 60),
		BandColor = Color3.fromRGB(200, 50, 45),
		PouchColor = Color3.fromRGB(95, 60, 35),
		StandGap = 3.0, -- 革の後ろ端から、キャラクターが立つ位置までの距離
		SetRange = 12,
		CancelStepBack = 6, -- ✋でやめたとき、セットできる範囲（SetRange）の外へさらにこれだけ下がる
		AutoWalkSpeed = 48, -- ▲ボタンで自動で歩くときの速さ（標準は 16。遠くからでも1〜2秒で着く）
		WalkTimeout = 6, -- ▲ボタンで自動で歩くとき、この秒数で着かなければ立つ位置へ移してセットする -- キャラクターがこの距離（水平）まで近づくと、発射台をセットできる
		-- 導線：立つ位置の光る輪・キャラクターからの光る線・発射台の上の矢印
		SpotColor = Color3.fromRGB(255, 220, 60),
		SpotDiameter = 6,
		SpotPulse = 0.15,
		GuideColor = Color3.fromRGB(255, 220, 60),
		GuideWidth = 0.8,
		ArrowSize = UDim2.fromOffset(200, 80),
		ArrowHeight = 26, -- 床からの高さ（巨大な玉より上）
		ArrowBob = 1.2, -- 上下に揺れる幅
		-- Phase 9：ステージ2（城）の発射台＝和風の大砲（重厚な木製の台車＋青銅色の砲身）。見た目だけで、
		-- 玉（発射位置）・角度・弾の性能はスリングショットと同じ。玉は砲口から半分のぞかせる（後ろのカメラから見えるように）
		-- 第3弾 Phase A：ステージ3の発射台「リニア電磁カタパルト」（見た目だけ）。金属のレールの間から玉を撃ち出し、青白く光るリング状のコイルが並ぶ
		Catapult = {
			RailLength = 34, -- 玉の後ろから前へのレールの全長
			RailBehind = 14, -- 玉の中心より後ろの長さ
			RailWidth = 1.8,
			RailGap = 2.2, -- 玉の横の面からレールの内側までの隙間
			PlateHeight = 0.8,
			PillarWidth = 1.2,
			MetalColor = Color3.fromRGB(150, 160, 175),
			DarkColor = Color3.fromRGB(38, 42, 52),
			CoilColor = Color3.fromRGB(70, 175, 235), -- 青白く光るリング（ネオンの眩しさを抑えた青）
			CoilCount = 4,
			CoilSegments = 14,
			CoilThickness = 1.3,
			CoilCollarWidth = 0.9, -- リングの金属の台座
			CoilFirstAhead = 1, -- 最初のコイルの玉の中心からの前方距離
			CoilSpacing = 6,
			CoilExtra = 5, -- リングの半径に足す量（玉の半径に足す）
		},
		-- 第3弾 Phase B：ステージ4の発射台「古代大型バリスタ」（見た目だけ）。木の台座・両脇の梁・前の横木・
		-- 後ろへそる2本の弓の腕（先に青銅の金具）と、腕の先から玉の後ろへ引き絞る太い縄。玉・角度・弾の性能は他と同じ
		-- 第3弾 Phase C：ステージ5の発射台「ロケット発射台」（見た目だけ）。金属の台・両脇の誘導塔（光る帯）・上の横梁（警告の縞）・
		-- 玉の後ろの噴射口。玉・角度・弾の性能は他と同じ
		RocketPad = {
			MetalColor = Color3.fromRGB(70, 78, 92),
			DarkColor = Color3.fromRGB(36, 40, 50),
			StripeColor = Color3.fromRGB(255, 190, 40), -- 警告の縞
			GlowColor = Color3.fromRGB(60, 220, 255),
			PadLength = 34,
			-- 見た目はすべて AI メッシュ（金属の台・両脇の塔と横梁のゲート）
			PlateMesh = { MeshId = "rbxassetid://129516245243174", TextureId = "rbxassetid://139488263966723" },
			GateMesh = { MeshId = "rbxassetid://86606431389236", TextureId = "rbxassetid://127148472521393" },
			GateDepth = 6,
			PadBehind = 14, -- 玉の中心より後ろの長さ
			PlateHeight = 1.1,
			TowerWidth = 2.6,
			TowerGap = 3, -- 玉の横の面から塔の内側までの隙間
			TowerHeightScale = 2.6, -- 塔の高さ（玉の中心の高さに対する倍率）
			BeamThickness = 2.4,
			BeamAhead = 6, -- 玉の中心から横梁までの前方距離
			NozzleCount = 3,
			NozzleDiameter = 5,
			NozzleLength = 6,
			GlowCount = 4, -- 台の縁の光る帯の数
		},
		Ballista = {
			WoodColor = Color3.fromRGB(122, 84, 50),
			DarkWoodColor = Color3.fromRGB(78, 54, 34),
			BronzeColor = Color3.fromRGB(196, 146, 60),
			RopeColor = Color3.fromRGB(236, 222, 182),
			RailLength = 36,
			RailBehind = 16, -- 玉の中心より後ろの長さ
			RailWidth = 2.2,
			RailGap = 2, -- 玉の横の面から梁の内側までの隙間
			PlateHeight = 0.9,
			PillarWidth = 1.6,
			CrossAhead = 7, -- 玉の中心から前の横木までの距離
			CrossThickness = 2.4,
			LimbOut = 15, -- 腕の先の、玉の横の面からの外向きの距離
			LimbBack = 13, -- 腕の先が横木より後ろへそる距離
			LimbWidth = 2.6,
			TipSize = 3.4,
			StringWidth = 0.7,
			RibCount = 4, -- 台座の横の補強材
		},
		Cannon = {
			MouthAhead = -1, -- 玉の中心から砲口までの距離（発射方向が +。負なら玉の前半分が砲口から出る）
			BarrelLength = 9,
			BarrelDiameter = 17, -- 玉（直径 15）が収まる太さ
			RingWidth = 1.2,
			RingExtra = 1.6, -- 補強の輪の太さ（砲身の直径に足す）
			KnobDiameter = 3, -- 砲尾の丸い突起
			CheekSize = Vector3.new(1.8, 7, 11), -- 台車の側板（厚み・高さ・長さ）
			WheelDiameter = 11,
			WheelWidth = 1.6,
			BronzeColor = Color3.fromRGB(150, 112, 62),
			RingColor = Color3.fromRGB(110, 80, 45),
			WoodColor = Color3.fromRGB(105, 70, 42),
			IronColor = Color3.fromRGB(45, 45, 50),
		},
	},
	-- ライティング（サーバー起動時に Lighting へ設定する。立体感とネオンの輝きを出す）
	-- ステージごとのライティングの上書き（クライアントがステージの切り替えで反映する。ない項目は下の Lighting の値）。
	-- ステージ3：ガラスに空や太陽が映り込むよう、環境光の拡散・反射を強める
	StageLighting = {
		Stage3_Museum = { EnvironmentDiffuseScale = 1, EnvironmentSpecularScale = 1 },
		-- ステージ4：砂漠の午後の暖かい光（空は同じ。太陽の高さと環境光を変える）
		-- ステージ5：惑星の夜空（星が見えるよう暗めにして、環境光は青みがかった色。ネオンが映える）
		Stage5_Planet = { ClockTime = 1.5, Brightness = 2.6, ExposureCompensation = 0.4, Ambient = Color3.fromRGB(104, 112, 156), OutdoorAmbient = Color3.fromRGB(150, 160, 210) },
		Stage4_Temple = { ClockTime = 14.2, Brightness = 2.2, ExposureCompensation = -0.45, Ambient = Color3.fromRGB(90, 76, 60), OutdoorAmbient = Color3.fromRGB(150, 128, 100) },
	},
	Lighting = {
		ClockTime = 16.5, -- 夕方前の少し傾いた日差し（ドラマチックな影）
		GeographicLatitude = 35,
		Brightness = 3,
		ExposureCompensation = 0,
		Ambient = Color3.fromRGB(80, 78, 90),
		OutdoorAmbient = Color3.fromRGB(150, 145, 150),
		EnvironmentDiffuseScale = 0.6,
		EnvironmentSpecularScale = 0.8,
		ShadowSoftness = 0.2,
		-- 明るい部分（ネオン・爆発・黄金ターゲット）だけが光るよう、しきい値を高めにする
		Bloom = { Intensity = 0.9, Size = 28, Threshold = 1.6 },
		-- 彩度とコントラストを少し上げて、ポップで鮮やかにする
		ColorCorrection = { Saturation = 0.25, Contrast = 0.15, Brightness = 0.02, TintColor = Color3.fromRGB(255, 246, 236) },
		-- 第3弾：遠くのビルや山が霞んで奥行きが出るよう、少し青みのある大気にする
		Atmosphere = {
			Density = 0.3,
			Offset = 0.2,
			Color = Color3.fromRGB(200, 212, 228),
			Decay = Color3.fromRGB(110, 130, 165),
			Glare = 0.2,
			Haze = 1.6,
		},
		-- 青空と雲（Sky は Roblox 標準の雲のある空。Clouds は Terrain に置く動く雲）
		Sky = {
			SunAngularSize = 14,
			MoonAngularSize = 8,
			CloudCover = 0.55,
			CloudDensity = 0.55,
			CloudColor = Color3.fromRGB(255, 255, 255),
		},
	},
	-- 第3弾：壁の外側の遠景（湾岸都市の特設アリーナ）。すべて Anchored・CanCollide/CanQuery/CanTouch=false で、
	-- 物理・予測線・リセットに関与しない。サーバー起動時に一度だけ作る（Workspace.Scenery）
	Scenery = {
		RemoveBaseplate = true, -- プレースの Workspace.Baseplate（灰色のグリッド床）を消す
		-- 緑地と岸壁：アリーナとフィールドの外周をこの幅で囲む
		GrassMargin = 45,
		GrassColor = Color3.fromRGB(96, 160, 70),
		QuayWidth = 6, -- 岸壁（緑地の外周のコンクリート）
		QuayColor = Color3.fromRGB(175, 172, 165),
		LandThickness = 8,
		TreeCount = 28, -- 緑地に並べる木
		TreeTrunkColor = Color3.fromRGB(110, 78, 50),
		TreeLeafColor = Color3.fromRGB(60, 135, 60),
		-- 海：床面より WaterDrop 下の水面。TileSize 四方のパーツを Tiles × Tiles 並べる
		WaterDrop = 3,
		WaterColor = Color3.fromRGB(45, 120, 180),
		WaterReflectance = 0.2,
		WaterTileSize = 2048,
		WaterTiles = 3, -- Z 方向の枚数（タイルは WaterTileSize 四方）
		WaterTilesX = 2, -- X 方向の枚数。幅は ArenaSpacingX ちょうど（隣のアリーナの海と重ならない）
		-- 遠景のシルエットのビル群（左・右・奥の3か所。近いほど濃い青グレー、遠いほど紫がかった薄い色）
		Seed = 20261205, -- 配置の乱数の種（毎回同じ街並みになる）
		CityLandColor = Color3.fromRGB(70, 78, 92),
		CityNearColor = Color3.fromRGB(72, 82, 108),
		CityFarColor = Color3.fromRGB(128, 122, 165),
		CityWindowColor = Color3.fromRGB(255, 225, 150), -- 一部のビルの窓の帯（ネオン）
		CityWindowChance = 0.35,
		Cities = {
			-- 中心（X, Z。アリーナの中心からの相対）・広さ（X, Z）・棟数・高さの範囲
			{ center = Vector2.new(-520, -60), size = Vector2.new(260, 700), count = 34, minHeight = 40, maxHeight = 200 },
			{ center = Vector2.new(520, -60), size = Vector2.new(260, 700), count = 34, minHeight = 40, maxHeight = 200 },
			{ center = Vector2.new(0, -700), size = Vector2.new(1000, 240), count = 46, minHeight = 60, maxHeight = 280 },
		},
		BuildingWidth = NumberRange.new(18, 55),
		-- 遠くの山並み（半分沈めた大きな球）
		MountainColor = Color3.fromRGB(100, 112, 145),
		MountainFarColor = Color3.fromRGB(140, 140, 175),
		Mountains = {
			-- 中心（X, Z。アリーナの中心からの相対）・直径
			{ center = Vector2.new(-900, -1300), size = 900 },
			{ center = Vector2.new(-250, -1450), size = 1100 },
			{ center = Vector2.new(450, -1350), size = 950 },
			{ center = Vector2.new(1100, -1200), size = 800 },
			{ center = Vector2.new(-1400, -500), size = 800 },
			{ center = Vector2.new(1450, -450), size = 850 },
		},
		MountainSink = 0.32, -- 直径に対する、水面より下に沈める中心の深さの割合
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
		LineWidth = 1.0,
		LineThickness = 0.1,
		LineColor = Color3.fromRGB(80, 220, 255),
		LineTransparency = 0.2,
		MarkerThickness = 0.2,
		MarkerColor = Color3.fromRGB(255, 255, 255),
		MarkerTransparency = 0.4,
		ArrowLength = 14,
		ArrowHeadLength = 5,
		ArrowHeadAngle = 35, -- 度
		ArrowWidth = 1.2,
		ArrowHeightOffset = 0.05, -- 予測線と重ならないよう、矢印を少し上に描く
		ArrowColor = Color3.fromRGB(255, 200, 60),
		-- 予測線の到達点マーカー（弾の大きさの光るリング＋中心の光る球）
		EndMarker = {
			Color = Color3.fromRGB(255, 240, 120),
			RingSegments = 24,
			RingWidth = 0.7,
			RingThickness = 0.15,
			RingTransparency = 0.05,
			OrbSize = 3,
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
			RingWidth = 1.0,
			RingThickness = 0.15,
			RingTransparency = 0.35,
			FillTransparency = 0.88, -- 円の内側の薄い塗り
			Height = 0.15, -- 床面からの高さ
		},
	},

	-- UI（後からアイコンへ差し替えられるよう、表示はここに集約する）
	UI = {
		ScreenGuiName = "DSA_UI",
		-- 表示する言語："Auto"（端末の Roblox の言語。日本語なら日本語、それ以外は英語）／"ja"／"en"（確認用に固定）
		Language = "Auto",
		-- スマホの画面の向き：横固定。上下を逆に持ったときは自動で 180° 回る（LandscapeSensor）
		ScreenOrientation = Enum.ScreenOrientation.LandscapeSensor,
		-- 照準前（発射台をセットする前）は、発射ボタンと同じ位置・大きさでセットボタンになる
		SetButton = {
			Text = "▲", -- 🎯 は意味が分かりにくいとの指摘で、発射台へのボタンと同じ記号にする
			WalkText = "▲", -- 人の絵文字はやめる指示のため記号にする。発射台から遠いとき（押すと自動で歩いて行き、着いたらセットする）
			Color = Color3.fromRGB(60, 170, 90),
			TextColor = Color3.fromRGB(255, 255, 255),
			DisabledTransparency = 0.7,
		},
		-- ボタンの下の短い説明（発射・衝撃波・セット・終了）
		ButtonCaption = {
			TextSize = 16,
			Height = 20,
			Color = Color3.fromRGB(255, 255, 255),
		},
		-- 画面中央上部のコメント（何をするかを短く伝える）。sub は操作のヒント
		Banner = {
			Position = UDim2.new(0.5, 0, 0, 12), -- 画面上部の中央（何回目はこの下）
			FlightPosition = UDim2.new(0.5, 0, 0, 160), -- 飛行中（上部のスコア枠＝スコアとコンボの下。枠と重ならない）
			Size = UDim2.new(0.9, 0, 0, 52),
			MaxTextSize = 44,
			SubSize = UDim2.new(0.9, 0, 0, 24),
			SubMaxTextSize = 20,
			BounceScale = 1.25,
			BounceTime = 0.25,
			DestroyTime = 1.2, -- 発射直後に「壊せ！」を出す秒数（その後は衝撃波の案内）
			Colors = {
				Info = Color3.fromRGB(255, 255, 255),
				Action = Color3.fromRGB(255, 220, 60),
				Destroy = Color3.fromRGB(255, 70, 50),
				Shockwave = Color3.fromRGB(120, 220, 255),
				Best = Color3.fromRGB(255, 210, 60),
			},
			SubColor = Color3.fromRGB(235, 240, 250),
		},
		-- スコアの上げ方パネル（画面の左。照準前・照準中だけ。1発目の前は開き、その後は見出しを押すと開閉する）
		ScoreGuide = {
			Position = UDim2.new(0, 12, 0, 140),
			Width = 300,
			MaxWidthScale = 0.45, -- 画面幅に対する上限（スマホ縦でコメントやボタンと重ならないように）
			TitleHeight = 30,
			RowHeight = 24,
			TextSize = 15,
			TitleTextSize = 17,
			Rows = { -- アイコン（Labels と同じもの）と文章のキー
				{ Icon = "💥", Key = "GuideBreak" },
				{ Icon = "🌊", Key = "GuideShockwave" },
				{ Icon = "🔗", Key = "GuideCombo" },
				{ Icon = "🛢️", Key = "GuideChain" },
				{ Icon = "🌀", Key = "GuidePhysics" },
				{ Icon = "⭐", Key = "GuideGolden" },
				{ Icon = "🏆", Key = "GuideBest" },
			},
		},
		-- 表示する文章（日本語と英語）。Locale.get(key) で端末の言語のものを使う
		Text = {
			-- 中央上部のコメント
			GoToLauncher = { ja = "① 発射台へ行こう！", en = "① Go to the launcher!" },
			SetLauncher = { ja = "② 発射台にセット！", en = "② Set the launcher!" },
			AimFire = { ja = "③ ねらって発射！", en = "③ Aim and FIRE!" },
			Destroy = { ja = "壊せ！", en = "DESTROY!" },
			ShockwaveTap = { ja = "タップで衝撃波！", en = "Tap: SHOCKWAVE!" },
			ShockwaveClick = { ja = "クリック（またはSpace）で衝撃波！", en = "Click (or Space): SHOCKWAVE!" },
			NiceShot = { ja = "ナイス破壊！", en = "Nice destruction!" },
			NewBest = { ja = "ベスト更新！", en = "NEW BEST!" },
			FinalResult = { ja = "結果発表！", en = "FINAL RESULT!" },
			-- 操作のヒント（コメントの下の小さい文字）
			HintGoal = { ja = "街を壊してハイスコアを狙え！", en = "Smash the town for a high score!" },
			HintMovePC = { ja = "右下の▲ボタン（またはEキー）で発射台まで歩くよ", en = "Press ▲ (or E) to walk to the launcher" },
			HintMoveTouch = { ja = "右下の▲ボタンで発射台まで歩くよ", en = "Tap ▲ to walk to the launcher" },
			HintSetPC = { ja = "右下の▲ボタン（またはEキー）でセット", en = "Press ▲ (or E) to set" },
			HintSetTouch = { ja = "右下の▲ボタンでセット", en = "Tap ▲ to set" },
			HintAimPC = { ja = "マウスでねらってクリックで発射（←→で向き・A/Dで位置・Spaceで発射）・Xでやめる", en = "Aim with the mouse, click to FIRE (←→ aim · A/D move · Space fire) · X to cancel" },
			HintAimTouch = { ja = "左下のボタンで向きと位置 → 🔥で発射・✋でやめる", en = "Left pad: aim → 🔥 FIRE · ✋ to cancel" },
			HintRetry = { ja = "「もう一度」で再挑戦・右下の✖で閉じる", en = "RETRY to play again · ✖ to close" },
			HintRetryPC = { ja = "Rで再挑戦・Xで閉じる", en = "R to retry · X to close" },
			-- ボタンの説明
			BtnSet = { ja = "セット", en = "SET" },
			BtnGo = { ja = "発射台へ", en = "GO" },
			BtnTurn = { ja = "向き", en = "AIM" },
			BtnMove = { ja = "位置", en = "MOVE" },
			BtnFire = { ja = "発射", en = "FIRE" },
			BtnShockwave = { ja = "衝撃波", en = "SHOCKWAVE" },
			BtnClose = { ja = "閉じる", en = "CLOSE" }, -- ✖：結果のパネルを閉じる（「終了」と紛らわしいので分けた）
			BtnCancel = { ja = "やめる", en = "CANCEL" },
			EndConfirmTitle = { ja = "ここで終わりますか？", en = "End here?" }, -- 1発以上撃ったあとに✋を押したとき
			BtnEndPlay = { ja = "結果を見る", en = "RESULTS" },
			BtnContinue = { ja = "続ける", en = "KEEP GOING" },
			BtnRetry = { ja = "もう一度", en = "RETRY" },
			-- 音量パネル
			SoundBgm = { ja = "BGM", en = "Music" },
			SoundSe = { ja = "効果音", en = "Effects" },
			SoundMute = { ja = "ミュート", en = "Mute" },
			-- ショップ（中身は後で決める）
			ShopTitle = { ja = "ショップ", en = "Shop" },
			ShopComingSoon = { ja = "準備中です。おたのしみに！", en = "Coming soon!" },
			-- フィールドのスコア表
			BoardDay = { ja = "今日", en = "Today" },
			BoardWeek = { ja = "今週", en = "This week" },
			BoardMonth = { ja = "今月", en = "This month" },
			BoardAll = { ja = "全期間", en = "All time" },
			BoardYou = { ja = "あなた", en = "You" },
			BoardNoScore = { ja = "まだ記録がありません", en = "No scores yet" },
			-- 結果の内訳
			RowDestruction = { ja = "破壊", en = "Destroy" },
			RowChain = { ja = "連鎖", en = "Chain" },
			RowPhysics = { ja = "吹っ飛び", en = "Physics" },
			RowTarget = { ja = "ターゲット", en = "Target" },
			RowTotal = { ja = "合計", en = "Total" },
			RowVsBest = { ja = "ベスト比", en = "vs Best" },
			RowNewBest = { ja = "新記録！", en = "New best!" },
			RowNewUnlock = { ja = "新ステージ解放！", en = "New Stage Unlocked!" }, -- 結果パネル：このプレイで解放条件を初めて満たした
			RowRanking = { ja = "ランキング", en = "Ranking" },
			RowCatalogNew = { ja = "新しく集めた", en = "New finds" },
			RowCoins = { ja = "コイン", en = "Coins" },
			RowBest = { ja = "ベスト", en = "Best" },
			RowShot = { ja = "発目", en = "Shot" },
			-- 発射台の上の矢印
			LauncherTag = { ja = "発射台", en = "LAUNCHER" },
			-- 何回目のショットか（{n} は回数）
			ShotCount = { ja = "{n}回目", en = "Shot {n}" },
			-- スコアの説明（プレイ中の表示）
			LiveScoreCaption = { ja = "スコア", en = "SCORE" },
			ComboWord = { ja = "コンボ", en = "COMBO" },
			ExplosionWord = { ja = "爆発", en = "BOOM" },
			-- スコアの上げ方（照準前・照準中の左のパネル）。{golden}・{comboMax} は数値に置き換える
			GuideTitle = { ja = "スコアの上げ方", en = "How to score" },
			GuideBreak = { ja = "壊すほど加点（大きい物ほど高い）", en = "Break things for points" },
			GuideShockwave = { ja = "飛行中にもう1回押すと衝撃波（1発に1回）", en = "Press again mid-flight for a SHOCKWAVE (once per shot)" },
			GuideCombo = { ja = "続けて壊すとコンボ倍率UP（最大×{comboMax}）", en = "Quick breaks raise the combo (up to ×{comboMax})" },
			GuideChain = { ja = "爆発物の誘爆で連鎖ボーナス", en = "Chain explosions for a bonus" },
			GuidePhysics = { ja = "高く遠く吹っ飛ばすとボーナス", en = "Send debris flying for a bonus" },
			GuideGolden = { ja = "黄金トロフィーで +{golden}", en = "Golden trophy: +{golden}" },
			GuideBest = { ja = "3発のうちベストが記録", en = "Your best of 3 shots counts" },
		},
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
			ComboSize = UDim2.fromOffset(300, 56),
			ComboColor = Color3.fromRGB(255, 210, 60),
			ComboHoldTime = 1.0, -- 最後の更新からこの秒数で消える
			BounceScale = 1.4, -- 更新時に一瞬この大きさから戻る
			BounceTime = 0.25,
			PointsColor = Color3.fromRGB(255, 170, 60),
			-- 加点ポップアップ（壊した・爆発した場所の真上の3D空間に出し、上へ浮かびながら消える）
			-- 爆発 💥 爆発 +N ／ 爆発以外の破壊（建物ごとにまとめる）🔨 破壊 +N ／ 黄金ターゲット ⭐ ターゲット +N
			DestroyIcon = "🔨",
			TargetIcon = "⭐",
			DestroyColor = Color3.fromRGB(255, 255, 255),
			TargetColor = Color3.fromRGB(255, 215, 60),
			DestroySize = UDim2.fromOffset(200, 48),
			TargetSize = UDim2.fromOffset(320, 80),
			PointsSize = UDim2.fromOffset(240, 60),
			PointsRise = 14, -- stud（上へ浮かぶ量）
			-- Phase 7：3D ポップアップの見え方。全体表示（街の手前の上空）からでも読めて、遠すぎるものは出さない
			MaxDistance = 650, -- stud（カメラからこれより遠いポップアップは表示しない）
			StartOffset = Vector3.new(0, 8, 0), -- 壊した点の少し上から出す（破片・建物に埋もれないように）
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
		},
		Colors = {
			Panel = Color3.fromRGB(20, 24, 34),
			PanelTransparency = 0.04,
			Text = Color3.fromRGB(255, 255, 255),
			SubText = Color3.fromRGB(170, 180, 200),
			Plus = Color3.fromRGB(110, 230, 120),
			Minus = Color3.fromRGB(240, 110, 100),
			Best = Color3.fromRGB(255, 210, 60),
			-- メニューや窓（ステージ選択・図鑑・音量・結果・確認・スコアの上げ方・ショップ）のクリーム色の背景と、その上の文字色。
			-- 上の Text などは、画面に直接出す文字と色付きボタンの上の文字（白系）
			Window = {
				Back = Color3.fromRGB(255, 246, 224),
				Stroke = Color3.fromRGB(0, 0, 0), -- 窓と左上のボタンの黒い枠線
				StrokeThickness = 3,
				Button = Color3.fromRGB(233, 214, 178), -- 窓の中の小さいボタン
				Text = Color3.fromRGB(66, 46, 30),
				SubText = Color3.fromRGB(128, 104, 80),
				Best = Color3.fromRGB(186, 112, 0),
				Plus = Color3.fromRGB(30, 136, 56),
				Minus = Color3.fromRGB(196, 52, 40),
			},
		},
		-- ショット中（InFlight〜Settling）の特大リアルタイムスコア（画面上部の中央）
		-- 画面上部中央のスコア枠（縦並びで固定）：「スコア 12,345」→ その下に「🔗 コンボ ×1.7」。
		-- 他のコメントやポップアップはこの枠の外に出す（バナーは Banner.FlightPosition、加点は3D空間）
		ScoreZone = {
			Position = UDim2.new(0.5, 0, 0, 8),
			Gap = 2,
			-- Phase 7：背景の半透明の暗いパネル（明るい空・街の上でも数字が読めるように）
			BackColor = Color3.fromRGB(15, 20, 30),
			BackTransparency = 0.35,
			CornerRadius = 14,
			StrokeColor = Color3.fromRGB(255, 255, 255),
			StrokeThickness = 1.5,
			StrokeTransparency = 0.7,
			PaddingX = 18,
			PaddingY = 4,
		},
		LiveScore = {
			CaptionTextSize = 24, -- 数字の前の小さい「スコア」の文字
			Size = UDim2.fromOffset(520, 80),
			TextSize = 64,
			CountUpRate = 10, -- 表示値が目標値へ近づく速さ（1/秒。大きいほど速い）
			BounceScale = 1.35, -- 加点時に「ボンッ」と弾む大きさ
			BounceTime = 0.22,
			-- コンボ倍率に応じた文字色（倍率が MinCombo 以上の最後の段を使う）。Glow は文字の縁の発光
			Tiers = {
				{ MinCombo = 1.0, Color = Color3.fromRGB(255, 255, 255), Glow = 0 },
				{ MinCombo = 1.3, Color = Color3.fromRGB(255, 225, 60), Glow = 0 },
				{ MinCombo = 1.7, Color = Color3.fromRGB(255, 150, 40), Glow = 1.5 },
				{ MinCombo = 2.2, Color = Color3.fromRGB(255, 60, 50), Glow = 3 },
			},
			GlowColor = Color3.fromRGB(255, 80, 40),
		},
		-- 何回目のショットか（「1回目」など。画面の右上。中央上部のコメントの邪魔にならないように）
		-- 縦の中心を左上のボタンの列（Y 8〜64、中心 36）にそろえる
		-- 何回目：画面の上の中央、上部のコメント（Banner）の下（ユーザー指示）。飛行中〜結果はスコア枠の下へ下がったコメントの下
		ShotsLeft = {
			Size = UDim2.fromOffset(130, 34),
			Position = UDim2.new(0.5, 0, 0, 12), -- 使うのは X（中央）。Y は Banner の位置＋BelowBanner
			AnchorPoint = Vector2.new(0.5, 0),
			BelowBanner = 82, -- コメント（高さ 52）と補足（24）の下
		},
		-- 音量パネル（🔊 の下に開く）
		SoundPanel = {
			Width = 270,
			RowHeight = 40,
			Gap = 8,
			BackColor = Color3.fromRGB(255, 246, 224),
			BackTransparency = 0.05,
			ButtonColor = Color3.fromRGB(233, 214, 178),
			BarOnColor = Color3.fromRGB(230, 130, 20),
			BarOffColor = Color3.fromRGB(214, 200, 172),
			MuteOnColor = Color3.fromRGB(200, 70, 70),
			OffsetY = 10, -- 🔊 ボタンの下端からの隙間
		},
		-- PC（キーボードあり）だけ、ボタンの右上の角に出すキーの文字（Config.Keys の Label）
		KeyBadge = {
			Height = 20,
			TextSize = 14,
			TextColor = Color3.fromRGB(255, 220, 80),
			BackColor = Color3.fromRGB(15, 20, 30),
			BackTransparency = 0.15,
		},
		-- 音の ON/OFF（左上のボタンの列、🎥 の右。いつでも押せる。PC は M キーでも切り替え）
		-- 持っているコイン（左上のボタンの列、🔊 の右。いつでも出す）。中身はプロフィールの coins
		CoinDisplay = {
			Height = 40,
			Gap = 8, -- 🔊 との間
			TextSize = 24,
			Padding = 12, -- 左右の余白
			BackColor = Color3.fromRGB(255, 246, 224),
			BackTransparency = 0.1,
			TextColor = Color3.fromRGB(186, 112, 0),
		},
		MuteButton = {
			Size = UDim2.fromOffset(56, 56), -- 左上のボタン（StageSelect.ButtonSize）と同じ
			Position = UDim2.new(0, 204, 0, 8), -- 3つとも見えているとき。実際の X は見えているボタンの数で詰める（UIController.placeMuteButton）
			AnchorPoint = Vector2.new(0, 0),
			Color = Color3.fromRGB(255, 246, 224),
			Transparency = 0.1,
			OnText = "🔊",
			OffText = "🔇",
		},
		-- セットをやめる（発射ボタンの左。セット中だけ表示）
		CancelSetButton = {
			Text = "✋",
			Size = UDim2.fromOffset(60, 60),
			Position = UDim2.new(1, -140, 1, -42),
			AnchorPoint = Vector2.new(1, 1),
			Color = Color3.fromRGB(70, 80, 100),
		},
		-- ショット結果・最終結果のパネル（画面中央。スマホ縦でもはみ出さないよう幅は割合＋上限）
		ResultPanel = {
			WidthScale = 0.9,
			MaxWidth = 340,
			ShotHeight = 250, -- ショット結果の高さの上限（見出し＋4内訳＋合計＋差。実際の高さは中身に合わせる）
			FinalHeight = 350, -- 最終結果の高さの上限（ベスト＋各ショット＋自己ベストと順位（Phase 9）＋リトライ）
			Position = UDim2.new(0.5, 0, 0.45, 0),
			RowHeight = 30,
			ValueTextSize = 24, -- 数字の文字サイズ（全行で同じ。等幅フォント）
			Padding = 10,
		},
		-- 途中終了の確認（1発以上撃ったあとに✋を押したとき。画面中央）
		EndConfirm = {
			Size = UDim2.fromOffset(300, 120),
			Position = UDim2.fromScale(0.5, 0.5),
			BackColor = Color3.fromRGB(255, 246, 224),
			BackTransparency = 0.1,
			TitleHeight = 40,
			ButtonHeight = 44,
			ContinueColor = Color3.fromRGB(80, 90, 110),
			EndColor = Color3.fromRGB(60, 170, 90),
		},
		RetryButton = {
			Height = 56,
			Color = Color3.fromRGB(60, 170, 90),
		},
		-- プレイ終了中の右下のメインボタン：まず「終了」（結果を閉じてフィールドへ）、閉じた後は「もう一度」
		FinishMainButton = {
			Text = "✖",
			Color = Color3.fromRGB(110, 115, 130),
			TextColor = Color3.fromRGB(255, 255, 255),
			DisabledTransparency = 0.7,
		},
		RetryMainButton = {
			Text = "🔁",
			Color = Color3.fromRGB(60, 170, 90),
			TextColor = Color3.fromRGB(255, 255, 255),
			DisabledTransparency = 0.7,
		},
		-- 照準のボタン（画面の左下。押している間、向きを回す・位置を動かす。スマホでもPCでも使える）
		-- 上の段：↶ 向き ↷　下の段：◀ 位置 ▶
		-- Phase 7：画面サイズへの対応（スマホ横・スマホ縦・タブレット・PC）。
		-- 画面がこの基準より小さいときだけ縮める（縦・横の比の小さいほう）。ボタンは指で押せる大きさ以上に保つ
		Responsive = {
			ReferenceSize = Vector2.new(1000, 600),
			MinPanelScale = 0.6, -- スコア枠・スコアの上げ方・結果パネルなど（文字の読める下限）
			MinButtonScale = 0.75, -- 発射・衝撃波（96→72）・照準のボタン（72→54）。指で押せる 44 以上を保つ
			CompactHeight = 500, -- 画面の高さがこれ未満（スマホ横）か縦向きなら、スコアの上げ方は閉じた状態から
			PortraitTopInset = 76, -- 縦向き：右上（何回目・音）の下から、上部のコメント・スコア枠を並べる（幅が狭く横に並べると重なる）
			CompactRowGap = 4, -- スマホ横：上部のコメント・スコア枠・何回目を、左上のボタンの列の下（この間隔）から並べる（狭くて重なっていた）
			PortraitGuideY = 104, -- 縦向きのスコアの上げ方の位置（PortraitTopInset からの距離。上部のコメントの下）
			PortraitGuideWidthScale = 0.92,
			PortraitStackGap = 34, -- 縦向き：右下のボタンを縦に積む間隔（ボタンの下の説明の分）
			ResultMaxHeightScale = 0.86, -- 結果パネルが画面の高さのこの割合に収まるよう縮める
			CompactResultGap = 4, -- 低い画面（スマホ横）では結果パネルを、上部のコメントとヒントのすぐ下（この間隔）から並べる
			CompactResultBottomMargin = 6, -- スマホ横：結果パネルの下の余白（はみ出さないように縮める）
			CompactResultMinScale = 0.4, -- スマホ横：結果パネルを縮めるときの下限
		},
		-- Phase 9：ステージ選択と図鑑（左上のボタン → 画面中央のパネル）。アイコンと数字だけ（言語非依存）
		StageSelect = {
			ButtonSize = UDim2.fromOffset(56, 56),
			StagePosition = UDim2.new(0, 12, 0, 8), -- 左上：現在のステージのアイコン（押すとステージ選択）
			CatalogPosition = UDim2.new(0, 76, 0, 8), -- その右：図鑑
			ScoutPosition = UDim2.new(0, 140, 0, 8), -- その右：収集物の位置確認のカメラ（フィールドだけ）
			ScoutIcon = "🎥",
			ScoutActiveColor = Color3.fromRGB(230, 150, 40), -- カメラが動いている間のボタンの色
			ButtonColor = Color3.fromRGB(255, 246, 224),
			ButtonTransparency = 0.1,
			CardSize = Vector2.new(150, 190),
			CardGap = 14,
			CardColor = Color3.fromRGB(255, 255, 255), -- 白：どの絵文字（茶色のラクダ・赤い塔など）もはっきり見える
			SelectedColor = Color3.fromRGB(240, 130, 20), -- 選択中のステージの縁取り
			LockedTransparency = 0.5,
			OverlayTransparency = 0.45, -- パネルの後ろの暗い幕
			PanelTransparency = 0.03, -- ステージ選択・図鑑のパネル（後ろの結果パネルが透けないようにほぼ不透明）
			CatalogIcon = "📖",
			UnlockIcon = "🔓", -- 結果パネル：新ステージ解放の行
			CoinIcon = "💰",
			LockIcon = "🔒",
			RankIcon = "📊",
			NewBadgeColor = Color3.fromRGB(240, 60, 60), -- 図鑑に新しいものが増えたときの赤い点
		},
		Catalog = {
			TileSize = 96,
			TileGap = 8,
			PanelWidth = 680,
			PanelHeightScale = 0.8,
			TileColor = Color3.fromRGB(228, 210, 176),
			TileCollectedColor = Color3.fromRGB(255, 255, 255),
			SilhouetteColor = Color3.fromRGB(0, 0, 0), -- まだ壊していないもの（ViewportFrame の色を黒にする）
			SilhouetteTransparency = 0.25,
			CameraFov = 40,
			ViewDirection = Vector3.new(0.75, 0.55, 1), -- 斜め前（+Z が正面）から見る
		},
		AimPad = {
			Position = UDim2.new(0, 20, 1, -20),
			AnchorPoint = Vector2.new(0, 1),
			ButtonSize = 72,
			Gap = 10,
			CaptionWidth = 56, -- 左右のボタンの間の説明（向き・位置）の幅
			TurnLeftText = "↩️", -- ↶↷ はゲームのフォントに無く □ になるため絵文字を使う
			TurnRightText = "↪️",
			MoveLeftText = "◀",
			MoveRightText = "▶",
			Color = Color3.fromRGB(40, 50, 70),
			PressedColor = Color3.fromRGB(80, 220, 255),
			Transparency = 0.15,
			TextColor = Color3.fromRGB(255, 255, 255),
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
		Collectible = "Collectible", -- 図鑑の収集物の当たり箱（破壊対象ではない）
		ScoreBoard = "DSA_ScoreBoard", -- フィールドのスコア表の板（中身は各クライアントが自分の画面で描く）
		ShopPrompt = "DSA_ShopPrompt", -- ショップの ProximityPrompt（クライアントがショップの画面を開く）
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
		ScorePopup = "ScorePopup", -- サーバー→クライアント (kind: "Combo"|"Explosion"|"Total", position: Vector3, value: number)
		SelectStage = "SelectStage", -- クライアント→サーバー (stageId: string)
		Profile = "Profile", -- サーバー→クライアント (Types.PublicProfile)
		SetSound = "SetSound", -- クライアント→サーバー (bgm: number, se: number, muted: boolean)。音量の保存
		GetBoard = "GetBoard", -- RemoteFunction。クライアント→サーバー (stageId: string, period: string) → Types.BoardData
		BoardChanged = "BoardChanged", -- サーバー→クライアント (stageId: string)。だれかのスコアが入った（スコア表を読み直す）
	},

	-- 演出（クライアント）
	Effects = {
		-- 粒子のテクスチャ（Roblox 標準。Fire・Smoke・Sparkles と同じもの）
		Textures = {
			Spark = "rbxasset://textures/particles/sparkles_main.dds",
			Smoke = "rbxasset://textures/particles/smoke_main.dds",
			Fire = "rbxasset://textures/particles/fire_main.dds",
		},
		-- 弾：光の尾（Trail）・火花・周囲を照らす光
		Bullet = {
			-- スリングショットの玉：白から水色の光の尾
			TrailColorStart = Color3.fromRGB(255, 255, 255),
			TrailColorEnd = Color3.fromRGB(80, 200, 255),
			TrailLifetime = 0.3, -- 秒
			TrailWidth = 12, -- stud（弾の直径 15 より少し細い）
			SparkRate = 60, -- 個/秒
			SparkColor = Color3.fromRGB(170, 230, 255),
			SparkSize = 1.4,
			SparkLifetime = NumberRange.new(0.2, 0.4),
			SparkSpeed = NumberRange.new(6, 14),
			LightColor = Color3.fromRGB(150, 220, 255),
			LightRange = 32,
			LightBrightness = 3,
		},
		-- ステージ3「プラズマ・コア球」：水色から白への電気の尾＋青白い火花
		PlasmaBullet = {
			TrailColorStart = Color3.fromRGB(110, 235, 255),
			TrailColorEnd = Color3.fromRGB(255, 255, 255),
			TrailLifetime = 0.4,
			TrailWidth = 13,
			SparkRate = 110,
			SparkColor = Color3.fromRGB(190, 235, 255),
			SparkSize = 1.1,
			SparkLifetime = NumberRange.new(0.15, 0.35),
			SparkSpeed = NumberRange.new(10, 26),
			LightColor = Color3.fromRGB(120, 235, 255),
			LightRange = 36,
			LightBrightness = 1.5,
		},
		-- 発射台（スリングショット）の発射：支柱の間の白い閃光・前へ飛ぶ空気の筋（Fire〜）・足元の土ぼこり（Smoke〜）
		Muzzle = {
			FlashColor = Color3.fromRGB(230, 245, 255),
			FlashSize = 9,
			FlashTime = 0.15,
			FireParticles = 30,
			FireColor = Color3.fromRGB(200, 240, 255),
			FireSpeed = NumberRange.new(15, 35),
			FireLifetime = NumberRange.new(0.15, 0.35),
			SmokeParticles = 18,
			SmokeColor = Color3.fromRGB(205, 190, 165),
			SmokeSize = NumberRange.new(5, 14),
			SmokeSpeed = NumberRange.new(5, 12),
			SmokeLifetime = NumberRange.new(0.8, 1.5),
			Cleanup = 2,
		},
		-- 壁反射：光の波紋（壁に沿って広がる円盤）＋火花
		WallHit = {
			Color = Color3.fromRGB(150, 230, 255),
			RippleStartSize = 6,
			RippleEndSize = 30,
			RippleTime = 0.35,
			RippleThickness = 0.3,
			Sparks = 30,
			SparkSpeed = NumberRange.new(15, 35),
			SparkLifetime = NumberRange.new(0.2, 0.45),
			SparkSize = 1.0,
			Cleanup = 1.0,
		},
		-- 図鑑の収集物：置いてある間はきらきら光る（目印）。集めたときの演出はない（消えるだけ。数は最終結果に出す）
		Collectible = {
			IdleColor = Color3.fromRGB(255, 235, 140),
			IdleReflectColor = Color3.fromRGB(120, 230, 255), -- 隅の収集物（反射した弾でしか集まらない）
			IdleRate = 6, -- 粒/秒
			IdleSize = 0.9,
			IdleLifetime = NumberRange.new(0.6, 1.2),
		},
		-- 導火線の予兆：赤く高速点滅しながら黒煙を噴き、小刻みに震える（見た目だけの複製を重ねて表示する）
		Fuse = {
			Color = Color3.fromRGB(255, 40, 30),
			BlinkSpeed = 14, -- 点滅の速さ（回/秒）
			BlinkTransparency = 0.6, -- 消灯側の透明度
			ShakeAmplitude = 0.25, -- stud
			ShellScale = 1.06, -- 元のパーツより少し大きく描く
			SmokeRate = 30,
			SmokeColor = Color3.fromRGB(30, 30, 30),
			SmokeSize = NumberRange.new(2, 5),
			SmokeLifetime = NumberRange.new(0.8, 1.4),
			SmokeSpeed = NumberRange.new(4, 8),
		},
		-- 大爆発：膨張して消える火球・黒煙・火の粉・一瞬の光
		Explosion = {
			FireballColor = Color3.fromRGB(255, 140, 30),
			FireballStartScale = 0.3, -- 爆発半径に対する火球の初期直径の比
			FireballEndScale = 1.6,
			FireballTime = 0.45, -- 秒
			CoreColor = Color3.fromRGB(255, 240, 180),
			CoreTime = 0.18,
			SmokeParticles = 40,
			SmokeColor = Color3.fromRGB(40, 38, 36),
			SmokeSize = NumberRange.new(10, 24),
			SmokeLifetime = NumberRange.new(1.5, 2.5),
			SmokeSpeedScale = NumberRange.new(0.3, 0.8), -- 爆発半径に掛ける（stud/s）
			EmberParticles = 80,
			EmberColor = Color3.fromRGB(255, 170, 60),
			EmberSize = 0.8,
			EmberLifetime = NumberRange.new(0.6, 1.4),
			EmberSpeedScale = NumberRange.new(1.0, 2.2),
			LightColor = Color3.fromRGB(150, 220, 255),
			LightBrightness = 12,
			LightRangeScale = 2.5, -- 爆発半径に掛ける
			LightTime = 0.4,
			Cleanup = 3, -- 演出用パーツを消すまでの秒数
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
			FlashSize = 10,
			FlashTime = 0.2,
			-- 粒子
			Particles = 50,
			ParticleLifetime = NumberRange.new(0.3, 0.6),
			ParticleSpeedScale = NumberRange.new(1.5, 2.5), -- 効果半径に掛ける（stud/s）
			ParticleSize = 1.5,
			-- 2重の光の衝撃リング（ドームより速く広がる）
			DoubleRingColor = Color3.fromRGB(230, 250, 255),
			DoubleRingEndScale = 1.3, -- 効果半径に対するリングの最終半径の比
			DoubleRingTime = 0.3,
			DoubleRingDelay = 0.08, -- 2つ目のリングの遅れ（秒）
			DoubleRingWidth = 1.2,
			-- 地面を這う砂煙
			DustParticles = 60,
			DustColor = Color3.fromRGB(200, 185, 160),
			DustSize = NumberRange.new(5, 12),
			DustLifetime = NumberRange.new(0.6, 1.2),
			DustSpeedScale = NumberRange.new(1.2, 2.0), -- 効果半径に掛ける（stud/s）
			Cleanup = 1.5,
		},
		-- 画面全体の極薄フラッシュ（白 → オレンジへ変わりながら消える）
		ScreenFlash = {
			StartColor = Color3.fromRGB(255, 255, 255),
			EndColor = Color3.fromRGB(255, 150, 50),
			StartTransparency = 0.55,
			Time = 0.3,
		},
		-- 材質別の破壊演出
		Break = {
			Glass = { Color = Color3.fromRGB(200, 240, 255), Particles = 40, Size = 0.6, Speed = NumberRange.new(12, 28), Lifetime = NumberRange.new(0.4, 0.9) },
			Dust = { Color = Color3.fromRGB(225, 220, 210), Particles = 18, Size = NumberRange.new(3, 7), Speed = NumberRange.new(3, 8), Lifetime = NumberRange.new(0.8, 1.6) },
			Gold = { Color = Color3.fromRGB(255, 215, 60), Particles = 90, Size = 1.4, Speed = NumberRange.new(15, 35), Lifetime = NumberRange.new(0.8, 1.6) },
			LandingSpeed = 12, -- この速さ（stud/s）以上で落ちてきて止まったら、着地の土煙を出す
			LandingHeight = 3, -- 下面が床からこの高さ以内のとき着地とみなす
			LandingTrackTime = 5, -- 破壊から何秒まで着地を見張るか
			Cleanup = 2,
			-- 第3弾 Phase B：巨像などの大きな石像（属性 Shatter）が崩れる演出（見た目だけ）。
			-- 崩れた瞬間に元のメッシュを隠し、同じ体積に石のかけらを並べて、その場で砕け散らせる。かけらは落ちて積もる
			Shatter = {
				-- 一度にたくさん砕けるとき（ステージ5の惑星）に画面が砂煙で埋まらないように、
				-- DustWindow 秒の間に砂煙を出すのは DustBudget 個まで（超えた分はかけらだけ）
				DustBudget = 4,
				DustWindow = 1.5,
				DustColor = Color3.fromRGB(222, 196, 150),
				BurstParticles = 160, -- 崩れた瞬間の砂煙の数
				BurstSize = NumberRange.new(22, 48),
				BurstSpeed = NumberRange.new(10, 28),
				BurstLifetime = NumberRange.new(1.8, 3.2),
				TrailRate = 50, -- 崩れて落ちている間、パーツから出し続ける砂煙（個/秒）
				TrailSize = NumberRange.new(14, 28),
				TrailLifetime = NumberRange.new(1.4, 2.4),
				TrailTime = 2.2, -- 砂煙を出し続ける秒数
				ChunkSize = NumberRange.new(0.08, 0.2), -- かけら 1 つの大きさ（パーツの一番長い辺に対する比）
				ChunkSpeed = NumberRange.new(2, 14), -- 砕けるときの飛び出す速さ（stud/s。その場で崩れる感じにするため小さい）
				ChunkLife = 9, -- かけらが積もったまま残る秒数（最後の 1 秒で小さくなる）
				LandDust = 6, -- かけらが落ちて積もる間に出す、足元の砂煙の回数
				ChunkColors = { Color3.fromRGB(226, 186, 150), Color3.fromRGB(205, 160, 126), Color3.fromRGB(238, 204, 168), Color3.fromRGB(176, 138, 108) },
			},
		},
	},

	-- 効果音（クライアント）。Id は仮の Roblox 標準音（rbxasset）。後から rbxassetid:// に差し替えられる。
	-- 読み込みに失敗した音は、起動時に Output へ警告を出す（再生されないだけで、ゲームは止まらない）
	Sounds = {
		PoolSize = 4, -- 種類ごとに同時に鳴らせる数（超えたら一番古いものを鳴らし直す）
		MasterVolume = 0.5, -- 全体の音量（すべての効果音に掛かる。うるさいとの指摘で 1 → 0.5）
		Launch = { Id = "rbxasset://sounds/Rocket shot.wav", Volume = 0.7, PlaybackSpeed = 1.0, MinInterval = 0.05 },
		Reflect = { Id = "rbxasset://sounds/electronicpingshort.wav", Volume = 0.8, PlaybackSpeed = 1.0, MinInterval = 0.03 },
		Shockwave = { Id = "rbxasset://sounds/collide.wav", Volume = 1.0, PlaybackSpeed = 0.55, MinInterval = 0.1 },
		GlassBreak = { Id = "rbxasset://sounds/glassbreak.wav", Volume = 0.7, PlaybackSpeed = 1.0, MinInterval = 0.06 },
		BuildingBreak = { Id = "rbxasset://sounds/collide.wav", Volume = 0.5, PlaybackSpeed = 0.8, MinInterval = 0.08 },
		Explosion = { Id = "rbxasset://sounds/collide.wav", Volume = 1.0, PlaybackSpeed = 0.75, MinInterval = 0.05 },
		TargetHit = { Id = "rbxasset://sounds/electronicpingshort.wav", Volume = 1.0, PlaybackSpeed = 1.6, MinInterval = 0.1 },
		ScoreTick = { Id = "rbxasset://sounds/clickfast.wav", Volume = 0.15, PlaybackSpeed = 1.2, MinInterval = 0.3 }, -- 0.06 秒間隔では1発で約100回鳴ってうるさかった
		HighScore = { Id = "rbxasset://sounds/victory.wav", Volume = 0.8, PlaybackSpeed = 1.0, MinInterval = 0.5 },
		ReflectPitchStep = 0.15, -- 反射のたびに上げるピッチ（1.0 → 1.15 → 1.3 → 1.45）
		ReflectPitchMax = 2.0,
	},

	-- PC のキー操作（すべての操作をキーボードでもできるようにする）。Roblox の標準操作
	-- （WASD・Space で移動とジャンプ、Esc メニュー、Tab プレイヤー一覧、/ チャット）とぶつからないキーにする。
	-- Label はボタンの説明やヒントに出す文字
	Keys = {
		Set = { Key = Enum.KeyCode.E, Label = "E" }, -- 発射台へ歩く・セット（フィールド）
		TurnLeft = { Key = Enum.KeyCode.Left, Label = "←" }, -- 向き（照準中。マウスで向けている途中でも、押している間はキーが優先）
		TurnRight = { Key = Enum.KeyCode.Right, Label = "→" },
		MoveLeft = { Key = Enum.KeyCode.A, Label = "A" }, -- 位置（照準中）
		MoveRight = { Key = Enum.KeyCode.D, Label = "D" },
		Fire = { Key = Enum.KeyCode.Space, Label = "Space" }, -- 発射（照準中）・衝撃波（飛行中）。Enter でも同じ
		Cancel = { Key = Enum.KeyCode.X, Label = "X" }, -- ✋ セットをやめる・結果を閉じる・開いているパネルを閉じる
		Retry = { Key = Enum.KeyCode.R, Label = "R" }, -- もう一度（プレイ終了中）
		Mute = { Key = Enum.KeyCode.M, Label = "M" }, -- 音量パネルを開く／閉じる
		-- 音量パネルを開いている間だけ
		BgmDown = { Key = Enum.KeyCode.One, Label = "1" },
		BgmUp = { Key = Enum.KeyCode.Two, Label = "2" },
		SeDown = { Key = Enum.KeyCode.Three, Label = "3" },
		SeUp = { Key = Enum.KeyCode.Four, Label = "4" },
		MuteToggle = { Key = Enum.KeyCode.Zero, Label = "0" }, -- ミュート
		Stage = { Key = Enum.KeyCode.Q, Label = "Q" }, -- ステージ選択を開く／閉じる（開いている間は 1・2… でステージを選ぶ）
		Catalog = { Key = Enum.KeyCode.C, Label = "C" }, -- 図鑑を開く／閉じる
		Scout = { Key = Enum.KeyCode.V, Label = "V" }, -- 🎥 位置確認カメラ
		Guide = { Key = Enum.KeyCode.H, Label = "H" }, -- スコアの上げ方を開く／閉じる
		Shop = { Key = Enum.KeyCode.F, Label = "F" }, -- ショップの前で開く（E は発射台へ歩くキーなので使わない）
		-- スコア表の近くで（KeyDistance 以内）。押すたびに次のステージ／次の期間へ。キーは板のタブに出す
		BoardStage = { Key = Enum.KeyCode.G, Label = "G" },
		BoardPeriod = { Key = Enum.KeyCode.T, Label = "T" },
		-- フィールドで見回す（Roblox の標準と同じキー。マウスは右ドラッグ・ホイール）
		CamLeft = { Key = Enum.KeyCode.Comma, Label = "," },
		CamRight = { Key = Enum.KeyCode.Period, Label = "." },
		ZoomIn = { Key = Enum.KeyCode.I, Label = "I" },
		ZoomOut = { Key = Enum.KeyCode.O, Label = "O" },
	},

	-- BGM（クライアント。ステージごとにループ再生し、切り替えはフェードでつなぐ）。
	-- AssetId を書き換えるだけで曲を差し替えられる。"rbxassetid://0" または空にすると、そのステージは無音。
	-- 仮の曲は Creator Store の APM（Roblox がライセンス済みの無料曲）。Creator Store で探した和ロック／アクション曲の ID に差し替える
	-- 音量は効果音より控えめにする（効果音は MasterVolume 0.5 の下で 0.7〜1.0）
	BGM = {
		Stage1_Town = { AssetId = "rbxassetid://1836356253", Volume = 0.3 }, -- 仮：APM「Action Sports」
		-- テンポの速い和ロックで、ボーカルなし（ユーザー指示）。APM「Shamisen Rock」（約 2分30秒。元のテンポは推定 約 115 BPM で遅い）を
		-- 1.4 倍の速さ（約 160 BPM）で流し、音の高さは元に戻す（KeepPitch）
		-- 前の曲：rbxassetid://109435748819424（DistroKid「Fallin' in Love "J-Rocks"」。推定 約 188 BPM だがボーカルあり）、rbxassetid://1847354862（APM「National Rock Anthem Of Japan E」）
		-- PlaybackSpeed（省略で 1）を上げるとテンポが速くなる。KeepPitch = true なら音の高さは変えない（false なら高さも上がる）
		Stage2_Castle = { AssetId = "rbxassetid://9038291937", Volume = 0.35, PlaybackSpeed = 1.4, KeepPitch = true },
		-- 仮：APM（Roblox ライセンス済み）の曲。差し替えるときは AssetId を書き換える（"rbxassetid://0" で無音）
		Stage3_Museum = { AssetId = "rbxassetid://85735197482652", Volume = 0.3 }, -- 「DRIFT NIGHT PHONK」（ユーザー指定）
		-- 仮：ステージ1の曲を少し遅くして流す（本番の曲 ID に差し替える。"rbxassetid://0" で無音）
		Stage4_Temple = { AssetId = "rbxassetid://1836356253", Volume = 0.3, PlaybackSpeed = 0.9, KeepPitch = true },
		-- 仮：ステージ2の曲を低く遅く流す（本番の曲 ID に差し替える。"rbxassetid://0" で無音）
		Stage5_Planet = { AssetId = "rbxassetid://85735197482652", Volume = 0.3, PlaybackSpeed = 0.85, KeepPitch = true },
		FadeDuration = 0.8, -- ステージを切り替えるときのフェードアウト・フェードインの秒数
	},
}

return table.freeze(Config)
