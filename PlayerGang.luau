-- EPHS Hub for [NEW] Anime Combat
-- Remotes and data paths verified on PlaceVersion 712 (see docs/PROTOCOL_AND_STRUCTURE.md sections 5 and 8).
-- Hide/show UI: LeftControl by default (Settings -> Hide key). Unload: Misc -> Unload.

local CONFIG = {
	ExpectedPlaceId = 90061738998297,
	VerifiedPlaceVersion = 712,
	ToggleKey = Enum.KeyCode.LeftControl,
	AttackRange = 70, -- native client range for picking a target
	-- spawn variants (713: Core.Shared.<name>.Attribute is set true on the enemy part; Giant HP x10,
	-- Golden HP x2 coins x10, Tiny HP x0.5 never on bosses, Enchanted HP x2 + shard). Common = none of them
	MobVariants = { "Common", "Giant", "Golden", "Tiny", "Enchanted" },
	ApproachDistance = 12, -- how close movement brings the character to a mob
	AttackTick = 0.15,
	RetargetHold = 0.45,
	ClickInterval = 0.17,
	TargetTimeout = 45, -- give up on one mob after this many seconds
	WalkStuckTime = 1.4, -- walk mode: jump / repath if no progress for this long
	WalkGiveUpStucks = 3, -- walk mode: cancel after this many stuck events in a row
	WalkGiveUpPathFails = 3, -- walk mode: cancel after this many failed route computations with no clear line
	UnreachableCooldown = 15, -- auto farm skips a mob it could not reach for this long
	TweenSpeeds = { 60, 100, 150, 250, 400 },
	StarIntervals = { 0.5, 1, 2, 5 },
	StarRadius = 12, -- native: Star_Render sets Core.Star when HumanoidRootPart is within 12 studs of Star.HumanoidRootPart
	StarStandDistance = 7, -- where Auto Star parks the character (inside StarRadius with margin)
	Tiers = { "Easy", "Medium", "Hard", "Impossible", "Mini Boss", "Boss" },
	TierPriority = { ["Boss"] = 1, ["Mini Boss"] = 2, ["Impossible"] = 3, ["Hard"] = 4, ["Medium"] = 5, ["Easy"] = 6 },
	Theme = {
		Bg = Color3.fromRGB(10, 10, 11),
		Sidebar = Color3.fromRGB(13, 13, 14),
		Field = Color3.fromRGB(15, 15, 16),
		Tint = Color3.fromRGB(22, 20, 21),
		Stroke = Color3.fromRGB(86, 22, 30),
		Text = Color3.fromRGB(238, 236, 238),
		Dim = Color3.fromRGB(154, 138, 142),
		Accent = Color3.fromRGB(255, 42, 61),
		AccentDim = Color3.fromRGB(150, 24, 36),
		Off = Color3.fromRGB(34, 34, 36),
		KnobOn = Color3.fromRGB(255, 225, 228),
		KnobOff = Color3.fromRGB(120, 116, 120),
		-- aliases still used by older widgets (mobs picker)
		Panel = Color3.fromRGB(13, 13, 14),
		Item = Color3.fromRGB(15, 15, 16),
		ItemHover = Color3.fromRGB(26, 22, 23),
		On = Color3.fromRGB(255, 42, 61),
		Bad = Color3.fromRGB(255, 90, 100),
	},}

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")
local UserInputService = game:GetService("UserInputService")
local TweenService = game:GetService("TweenService")
local PathfindingService = game:GetService("PathfindingService")
local HttpService = game:GetService("HttpService")
local VirtualUser = game:GetService("VirtualUser")

local LocalPlayer = Players.LocalPlayer

if not game:IsLoaded() then
	game.Loaded:Wait() -- AutoExecute runs this before the place finishes loading
end
if game.PlaceId ~= CONFIG.ExpectedPlaceId then
	error(string.format("[EPHS Hub] wrong place %d (expected %d)", game.PlaceId, CONFIG.ExpectedPlaceId))
end
if game.PlaceVersion ~= CONFIG.VerifiedPlaceVersion then
	warn(string.format("[EPHS Hub] PlaceVersion %d differs from verified %d", game.PlaceVersion, CONFIG.VerifiedPlaceVersion))
end

local genv = getgenv()
if genv.EPHS_Hub and genv.EPHS_Hub.Stop then
	pcall(genv.EPHS_Hub.Stop)
end
if genv.EPHS_Attack and genv.EPHS_Attack.Stop then
	pcall(genv.EPHS_Attack.Stop) -- the standalone attack.luau would double-send
end

local Remotes = ReplicatedStorage:WaitForChild("Remotes", 10)
local Bridge = Remotes and Remotes:FindFirstChild("Bridge")
assert(Bridge and Bridge:IsA("RemoteEvent"), "[EPHS Hub] ReplicatedStorage.Remotes.Bridge not found")
local Core = require(LocalPlayer:WaitForChild("PlayerScripts"):WaitForChild("WolfCore_Client"))
do
	-- after a (re)join the client data arrives a few seconds after the module is required
	local t0 = os.clock()
	while not (type(Core.Data) == "table" and Core.Data.Map) and os.clock() - t0 < 90 do
		task.wait(0.5)
	end
end
assert(type(Core) == "table" and type(Core.Data) == "table", "[EPHS Hub] WolfCore_Client.Data unavailable")

------------------------------------------------------------------------------
-- State
------------------------------------------------------------------------------

local S = {
	farm = false,
	moveMode = "Walk", -- "Walk" (Humanoid:MoveTo + pathfinding) or "Tween" (smooth Heartbeat CFrame glide)
	tweenSpeedIndex = 4, -- default 250 studs/s for smooth, fast Tween Teleport
	targetMode = "Nearest", -- Nearest | Weakest | Strongest | BossFirst (old "LowestHP" = Weakest)
	selectedMobs = {}, -- [EnemyName] = true; empty = any
	mobVariants = {}, -- [Common|Giant|Golden|Tiny|Enchanted] = true; empty = any
	tiers = {}, -- [tier] = true; empty = any
	autoCollect = false,
	prioritizeEnchanted = false,
	autoStar = false,
	starAttack = false,
	autoTrial = false,
	trialTarget = "Nearest", -- Nearest | Weakest | Strongest
	trialMoveMode = "Walk", -- Walk | Tween (inside the Trial "Tween" teleports straight to the mob)
	trialLeaveRoom = 0, -- 0 = never leave early
	trialStatus = "Off",
	autoRaid = false,
	raidMoveMode = "Tween", -- Walk | Tween (no instant teleport)
	raidTicketMode = "Free only", -- Free only | Free then Paid | Paid only
	raidOnlyMassive = false,
	raidBuyOnMassive = false, -- if Massive Raid opens with 0 tickets, buy 1 from Trial Merchant (100 Trial Shards)
	raidWorlds = {}, -- [worldName] = true; empty = all worlds
	raidStatus = "Off",
	raidLastReward = nil,
	_raidSwapping = false,
	autoQuest = false,
	clickInterval = 0.03, -- fastest that pays off (712): every frame (~64/s) dealt no more damage than 0.03 s (~26/s)
	remoteStar = false, -- (toggle removed from the UI; always off, not saved)
	shadowBoost = false, -- resend Do_Damage for every attacking shadow every 0.1 s (all modes)
	autoPassive = false,
	passiveShadow = nil, -- shadow guid whose passive gets rolled
	passiveSlot = 1,
	passiveTargets = {}, -- [passiveName] = true; stop when the slot holds any of these
	passiveTeam = nil, -- Auto Passive on a whole saved team (name) instead of one character
	passiveMoveMode = "Teleport", -- Teleport (portal + tp to the machine) | Walk (portal + walk)
	incubatorMoveMode = "Teleport", -- Incubator trip: Teleport (portal + tp next to it) | Walk
	passiveStatus = "Off",
	starWorld = "Current", -- Auto Star world: "Current" or a world name (portal there first)
	teams = {}, -- hub teams: { { name = "Money", ids = { guid, ... } }, ... } (saved in the hub config)
	-- per mode: base team while farming, switch team once the target's HP% <= pct (0 = off)
	modeTeams = { Farm = {}, Summon = {}, Trial = {}, Raid = {}, Quest = {} },
	modeOrder = { "Raid", "Trial", "Passive", "Incubator", "SecretQuest", "Quest", "Summon", "Farm" }, -- priority, first = most important (Summon = Auto Star, Farm = Auto Farm)
	questMoveMode = "Walk", -- Walk | Tween
	questStatus = "Off",
	secretQuest = false,
	secretQuestId = "Secret_SlayerVillage", -- default: Tanjiro Quest (Slayer Village)
	secretQuestMoveMode = "Tween", -- Walk | Tween
	secretQuestStatus = "Off",
	questDifficult = nil, -- tier the active quest step asks for (set by the Quest mode)
	questEnemy = nil,
	modeOverride = nil, -- name of the gamemode in control (scheduler); forces auto click + auto collect
	starMulti = true,
	starIntervalIndex = 2,
	antiAfk = true, -- resets the game's own idle counter so its Auto Rejoin (900 s) never wipes the hub
	afkRenderOff = false,
	fpsCap = "Unlimited",
	hideKey = CONFIG.ToggleKey,
	bindingKey = false,
	target = nil,
	status = "Idle",
	killed = 0,
	attacksSent = 0,
	clicksSent = 0,
	collected = 0,
	starsSent = 0,
	potionPity = false, -- one-shot: use 1 potion when the pity gets close, then disarm
	potionPityAt = 30, -- stars left (or fewer) that trigger it
	potionPityItem = "ShinyPotion",
	potionPityTier = "Game bar", -- the pity the in-game bar shows, or a fixed tier
	potionPityStatus = "Off",
	walkSpeedOn = false, -- Player tab: custom Humanoid.WalkSpeed
	walkSpeed = 60,
	autoClaimAch = false, -- Rewards: claim achievements when ready (no proximity needed)
	autoSpinWheel = false, -- Rewards: spin the wheel while a free ticket is available
	autoMerchant = false, -- Rewards: auto-buy the picked merchant item (cooldown items only)
	merchantItem = 2, -- TrialMerchant item index (2 = CoinsPotion)
	merchantStatus = "Off",
}

local connections = {}
local stopped = false
local moveToken = 0 -- bump to cancel any running movement
local activeTween = nil
S._filterVer = 0 -- bumped whenever selectedMobs / mobVariants / tiers / targetMode change
local unreachable = {} -- [enemy Instance] = os.clock() when it was given up on

------------------------------------------------------------------------------
-- Pure helpers
------------------------------------------------------------------------------

local function isDead(enemy)
	return enemy == nil or typeof(enemy) ~= "Instance" or enemy.Parent == nil or enemy:GetAttribute("Died") == true
end

local function scoreEnemy(mode, enemy, distance)
	-- Enchanted Hunt: Enchanted mobs ALWAYS beat everything (even Bosses in BossFirst / Strongest)
	if S.prioritizeEnchanted and S.modeOverride ~= "Trial" and S.modeOverride ~= "Quest" and enemy:GetAttribute("Enchanted") then
		return -1e15 + distance
	end
	-- rank by MaxHealth (fixed per mob), not current Health: a mob we already hurt must not drop
	-- out of "Strongest" (or into "Weakest") just because we damaged it
	local maxHp = tonumber(enemy:GetAttribute("MaxHealth")) or tonumber(enemy:GetAttribute("Health"))
	if mode == "Strongest" then
		return -(maxHp or 0) + distance * 1e-3
	elseif mode == "LowestHP" or mode == "Weakest" then
		return (maxHp or math.huge) + distance * 1e-3
	elseif mode == "BossFirst" then
		return (CONFIG.TierPriority[tostring(enemy:GetAttribute("Difficult"))] or 9) * 1e5 + distance
	end
	return distance
end

local function count(t)
	local n = 0
	for _ in pairs(t) do
		n += 1
	end
	return n
end

local function shortNumber(n)
	n = tonumber(n) or 0
	if n >= 1e9 then
		return string.format("%.1fB", n / 1e9)
	elseif n >= 1e6 then
		return string.format("%.1fM", n / 1e6)
	elseif n >= 1e3 then
		return string.format("%.1fK", n / 1e3)
	end
	return tostring(math.floor(n))
end

------------------------------------------------------------------------------
-- Game access
------------------------------------------------------------------------------

local function getRoot()
	local character = LocalPlayer.Character
	local root = character and character:FindFirstChild("HumanoidRootPart")
	return (root and root:IsA("BasePart")) and root or nil
end

local function getHumanoid()
	local character = LocalPlayer.Character
	return character and character:FindFirstChildOfClass("Humanoid")
end

local function getEnemiesFolder()
	local server = workspace:FindFirstChild("Server")
	local enemies = server and server:FindFirstChild("Enemies")
	if not enemies then
		return nil
	end
	local mapName = Core.Data.Map
	local mapDef = Core.Shared and Core.Shared.Maps and Core.Shared.Maps[mapName]
	if type(mapDef) == "table" and mapDef.Gamemode then
		local session = LocalPlayer:GetAttribute("GamemodeSession")
		if not session and mapDef.Gamemode == "Raid" then
			local rFolder = server:FindFirstChild("Raid")
			session = rFolder and rFolder:GetAttribute("Key")
		end
		local gamemodes = enemies:FindFirstChild("Gamemodes")
		return (session and gamemodes) and gamemodes:FindFirstChild(tostring(session)) or nil
	end
	local maps = enemies:FindFirstChild("Maps")
	return maps and maps:FindFirstChild(tostring(mapName))
end

-- Trial (712): Maps[Data.Map].Gamemode == "Trial" while inside; room state lives in
-- workspace.Server.Trial.Room[GamemodeSession] (attributes Phase/Wave/Waves/Alive/DoorAt).
local function inTrial()
	local mapDef = Core.Shared and Core.Shared.Maps and Core.Shared.Maps[Core.Data.Map]
	return type(mapDef) == "table" and mapDef.Gamemode == "Trial"
end

local function trialRoom()
	local session = LocalPlayer:GetAttribute("GamemodeSession")
	local server = workspace:FindFirstChild("Server")
	local trial = server and server:FindFirstChild("Trial")
	local room = trial and trial:FindFirstChild("Room")
	return session and room and room:FindFirstChild(tostring(session)) or nil
end

local function trialFarming()
	return S.autoTrial and inTrial()
end

local function getMyShadows()
	local list = {}
	local server = workspace:FindFirstChild("Server")
	local root = server and server:FindFirstChild("Shadows")
	local mine = root and root:FindFirstChild(tostring(LocalPlayer.UserId))
	if mine then
		for _, shadow in ipairs(mine:GetChildren()) do
			local value = shadow:FindFirstChild("Target_Enemy")
			if value and value:IsA("ObjectValue") then
				table.insert(list, shadow)
			end
		end
	end
	return list
end

local function canTarget(enemy, now)
	if enemy:GetAttribute("Shield") == true then
		return false -- Raid Boss is invulnerable while Shield is active
	end
	local trials = Core.Shared and Core.Shared.Trials
	if trials and trials.CanTarget then
		local ok, result = pcall(trials.CanTarget, trials, LocalPlayer, enemy, now)
		return ok and result ~= false
	end
	return true
end

local function passesFilters(enemy)
	if trialFarming() then
		return true -- inside a trial every mob counts; the trial target mode decides
	end
	if (S._inRaid and S._inRaid()) or S.modeOverride == "Raid" then
		return enemy:GetAttribute("Shield") ~= true
	end
	if S.modeOverride == "Quest" or S.modeOverride == "SecretQuest" then
		if not S.questDifficult then
			return false
		end
		if tostring(enemy:GetAttribute("Difficult")) == S.questDifficult then
			return true
		end
		local want = S.questEnemy and S.questEnemy:gsub("%s", ""):lower()
		return want ~= nil and (tostring(enemy:GetAttribute("EnemyName")):gsub("%s", ""):lower()) == want
	end
	if S.prioritizeEnchanted and enemy:GetAttribute("Enchanted") then
		return true -- never miss an Enchanted mob regardless of Mobs / Mob type filters
	end
	if next(S.selectedMobs) and not S.selectedMobs[tostring(enemy:GetAttribute("EnemyName"))] then
		return false
	end
	if next(S.tiers) and not S.tiers[tostring(enemy:GetAttribute("Difficult"))] then
		return false
	end
	if next(S.mobVariants) then
		local common, hit = true, false
		for _, v in ipairs(CONFIG.MobVariants) do
			if v ~= "Common" and enemy:GetAttribute(v) then
				common = false
				hit = hit or S.mobVariants[v] == true
			end
		end
		if not (hit or (common and S.mobVariants.Common)) then
			return false
		end
	end
	return true
end

-- Each world defines exactly one "Mini Boss" in Shared.Enemies (verified 712: Ninja Village=Orochemaro,
-- Dragon World=BooMini, Pirate Island=Marco, Slayer Village=Muzan); it spawns next to the Star.
local function miniBossName()
	local defs = Core.Shared and Core.Shared.Enemies and Core.Shared.Enemies[Core.Data.Map]
	if type(defs) == "table" then
		for name, def in pairs(defs) do
			if type(def) == "table" and def.Difficult == "Mini Boss" then
				return tostring(name)
			end
		end
	end
	return nil
end

-- in Star mode: Mini Boss (if Star auto attack is on) or selected mobs (if Auto Farm is on)
local function passesStarFilters(enemy)
	if S.starAttack then
		local boss = miniBossName()
		if boss and tostring(enemy:GetAttribute("EnemyName")) == boss then
			return true
		end
	end
	return S.farm and passesFilters(enemy)
end

local function fightingEnabled()
	return S.farm or (S.autoStar and S.starAttack)
end

-- Trial Walk helpers (functions are filled in further down; the table is declared here so the
-- target picker can use it). room = { center = Vector3, hx, hz } of the current combat room.
local trialSight = { params = nil, at = 0, room = nil }
function trialSight.inRoom(pos)
	local r = trialSight.room
	return r ~= nil and math.abs(pos.X - r.center.X) <= r.hx and math.abs(pos.Z - r.center.Z) <= r.hz
end
-- a Walk trial with a known combat room: only mobs inside it are candidates
function trialSight.roomFilter(enemy)
	return not (trialSight.room and trialSight.active and trialSight.active()) or trialSight.inRoom(enemy.Position)
end

-- maxDistance nil = whole map (auto farm walks/tweens to it)
local function pickTarget(root, maxDistance, starMode)
	local folder = getEnemiesFolder()
	if not folder then
		return nil
	end
	local now = workspace:GetServerTimeNow()
	-- commit: once we hit a mob we stay on it until it dies (every mode: farm, star, trial, quest)
	local current = S.target
	if typeof(current) == "Instance" and current.Parent == folder and not isDead(current) and not unreachable[current]
		and (if starMode then passesStarFilters(current) else passesFilters(current)) and canTarget(current, now)
		and trialSight.roomFilter(current)
		and (not maxDistance or (current.Position - root.Position).Magnitude <= maxDistance) then
		return current
	end
	local best, bestScore = nil, math.huge
	for _, enemy in ipairs(folder:GetChildren()) do
		local gaveUp = unreachable[enemy]
		-- bosses respawn on the same part (Died true for ~7 s, then removed): a death wipes the skip
		if gaveUp and (enemy:GetAttribute("Died") or os.clock() - gaveUp > CONFIG.UnreachableCooldown) then
			unreachable[enemy], gaveUp = nil, nil
		end
		if not gaveUp and enemy:IsA("BasePart") and enemy:GetAttribute("ID") and not enemy:GetAttribute("Died") and (if starMode then passesStarFilters(enemy) else passesFilters(enemy)) and canTarget(enemy, now) and trialSight.roomFilter(enemy) then
			local distance = (enemy.Position - root.Position).Magnitude
			if not maxDistance or distance <= maxDistance then
				local score = scoreEnemy(trialFarming() and S.trialTarget or S.targetMode, enemy, distance)
				if score < bestScore then
					best, bestScore = enemy, score
				end
			end
		end
	end
	return best
end

local function aliveSummary()
	-- [EnemyName] = { alive, total, tier, hp }
	local out = {}
	local folder = getEnemiesFolder()
	if not folder then
		return out
	end
	for _, enemy in ipairs(folder:GetChildren()) do
		if enemy:IsA("BasePart") and enemy:GetAttribute("ID") then
			local name = tostring(enemy:GetAttribute("EnemyName"))
			local row = out[name]
			if not row then
				row = { alive = 0, total = 0, tier = tostring(enemy:GetAttribute("Difficult")), maxHp = 0 }
				out[name] = row
			end
			row.total += 1
			if not enemy:GetAttribute("Died") then
				row.alive += 1
			end
			row.maxHp = math.max(row.maxHp, tonumber(enemy:GetAttribute("MaxHealth")) or 0)
		end
	end
	return out
end

------------------------------------------------------------------------------
-- Movement
------------------------------------------------------------------------------

-- Parts that never block movement (visual clones, enemy hitboxes, shadows, our own character)
local function movementIgnoreList()
	local list = {}
	if LocalPlayer.Character then
		table.insert(list, LocalPlayer.Character)
	end
	-- Workspace.Client.Maps is the real map geometry; only the visual-only siblings are ignored
	local client = workspace:FindFirstChild("Client")
	if client then
		for _, child in ipairs(client:GetChildren()) do
			if child.Name ~= "Maps" then
				table.insert(list, child)
			end
		end
	end
	local server = workspace:FindFirstChild("Server")
	if server then
		for _, name in ipairs({ "Enemies", "Shadows", "Characters" }) do
			local f = server:FindFirstChild(name)
			if f then
				table.insert(list, f)
			end
		end
	end
	for _, player in ipairs(Players:GetPlayers()) do
		if player.Character then
			table.insert(list, player.Character)
		end
	end
	return list
end

local function castParams()
	local params = RaycastParams.new()
	params.FilterType = Enum.RaycastFilterType.Exclude
	params.FilterDescendantsInstances = movementIgnoreList()
	params.RespectCanCollide = true
	return params
end

-- Is a standing character box at `position` (root position) free of collidable geometry?
local function isFree(position, params)
	local overlap = OverlapParams.new()
	overlap.FilterType = Enum.RaycastFilterType.Exclude
	overlap.FilterDescendantsInstances = params.FilterDescendantsInstances
	overlap.RespectCanCollide = true
	local hits = workspace:GetPartBoundsInBox(CFrame.new(position + Vector3.new(0, 0.4, 0)), Vector3.new(2.6, 4.6, 2.6), overlap)
	return #hits == 0
end

-- Root position standing on ground near `point`, or nil.
-- Starts low (+8 studs) first so indoor roofs (e.g. Trial room ceiling ~40 studs up) are never hit!
local function groundAt(point, params)
	local hit = workspace:Raycast(point + Vector3.new(0, 12, 0), Vector3.new(0, -40, 0), params)
	if not hit and not inTrial() then
		hit = workspace:Raycast(point + Vector3.new(0, 40, 0), Vector3.new(0, -120, 0), params)
	end
	if not hit then
		return nil
	end
	local hum = getHumanoid()
	local root = getRoot()
	local lift = (hum and hum.HipHeight or 2) + (root and root.Size.Y / 2 or 1)
	return hit.Position + Vector3.new(0, lift + 0.1, 0)
end

-- Free, grounded root position around `center`, preferring the side facing `from`.
local function findSafeSpot(center, from, radius)
	local params = castParams()
	local baseAngle = 0
	if from then
		local flat = Vector3.new(from.X - center.X, 0, from.Z - center.Z)
		if flat.Magnitude > 0.1 then
			baseAngle = math.atan2(flat.Z, flat.X)
		end
	end
	for _, r in ipairs({ radius, radius + 4, math.max(radius - 4, 3), radius + 10, radius + 18 }) do
		for step = 0, 11 do
			-- alternate sides around the preferred direction: 0, +30, -30, +60, ...
			local k = math.ceil(step / 2) * (step % 2 == 0 and -1 or 1)
			local a = baseAngle + math.rad(30 * k)
			local candidate = groundAt(center + Vector3.new(math.cos(a) * r, 0, math.sin(a) * r), params)
			if candidate and math.abs(candidate.Y - center.Y) < 30 and isFree(candidate, params) then
				return candidate
			end
		end
	end
	return nil
end

-- Noclip only while a tween is running; original CanCollide values are restored afterwards.
local noclip = { conn = nil, saved = {} }

local function setNoclip(on)
	if on and not noclip.conn then
		noclip.conn = RunService.Stepped:Connect(function()
			local character = LocalPlayer.Character
			if not character then
				return
			end
			for _, part in ipairs(character:GetDescendants()) do
				if part:IsA("BasePart") and part.CanCollide then
					if noclip.saved[part] == nil then
						noclip.saved[part] = true
					end
					part.CanCollide = false
				end
			end
		end)
	elseif not on and noclip.conn then
		noclip.conn:Disconnect()
		noclip.conn = nil
		for part in pairs(noclip.saved) do
			if part.Parent then
				part.CanCollide = true
			end
		end
		table.clear(noclip.saved)
	end
end

local function releaseRoot()
	local root = getRoot()
	if root then
		root.Anchored = false
		root.AssemblyLinearVelocity = Vector3.zero
		root.AssemblyAngularVelocity = Vector3.zero
	end
end

-- Watchdog: Tween anchors the root while flying. If a flight is cut (portal, trial join, reload) the
-- root could stay anchored and every later walk/attack does nothing (seen in a trial on 712).
-- Any anchored root with no hub tween running for 1.5 s while the hub is driving gets released.
local tweenActiveSince = nil
task.spawn(function()
	local stuckSince = nil
	while not stopped do
		local root = getRoot()
		local driving = S.farm or S.autoStar or S.modeOverride
		local tweenStale = tweenActiveSince and os.clock() - tweenActiveSince > 30
		if root and root.Anchored and driving and (not tweenActiveSince or tweenStale) then
			stuckSince = stuckSince or os.clock()
			if os.clock() - stuckSince > 1.5 then
				releaseRoot()
				stuckSince = nil
			end
		else
			stuckSince = nil
		end
		task.wait(0.5)
	end
end)

local steer -- defined with walkTo

local function cancelMovement()
	if steer then
		steer(nil)
	end
	moveToken += 1
	if activeTween then
		activeTween:Cancel()
		activeTween = nil
	end
	releaseRoot()
	setNoclip(false)
	local hum = getHumanoid()
	if hum then
		hum:Move(Vector3.zero)
		local root = getRoot()
		if root then
			hum:MoveTo(root.Position)
		end
	end
end

local function flatDistance(a, b)
	return Vector3.new(a.X - b.X, 0, a.Z - b.Z).Magnitude
end

-- Walk: plain Humanoid movement along a PathfindingService route (never a blind straight line).
-- The route is string-pulled every frame: we head for the farthest waypoint ahead that is in clear
-- view at knee and chest height, so the character runs smooth lines instead of stop-and-go hops.
-- Returns true when within `stopAt` studs of the goal (goal may be a part that moves).
local function hasClearLine(from, to, params)
	for _, dy in ipairs({ -1.6, 0.8 }) do
		local a = from + Vector3.new(0, dy, 0)
		local b = Vector3.new(to.X, to.Y + dy, to.Z)
		if workspace:Raycast(a, b - a, params) then
			return false
		end
	end
	return true
end

-- Steering through Humanoid:Move, exactly like keyboard input: MoveDirection becomes non-zero,
-- so the game's own Character.Scripts.Run plays its run track, sets Character.Running and the
-- HumanoidRootPart smoke. Humanoid:MoveTo leaves MoveDirection at 0 and shows the plain walk.
-- Bound after the ControlModule (Input priority) so its zero vector does not overwrite ours.
local steerAim = nil
local STEER_STEP = "EPHS_HubSteer"

local steerBound = false
steer = function(aim)
	steerAim = aim
	if aim then
		if steerBound then
			return
		end
		steerBound = true
		RunService:BindToRenderStep(STEER_STEP, Enum.RenderPriority.Character.Value + 1, function()
			local hum, root = getHumanoid(), getRoot()
			if not hum or not root or not steerAim then
				return
			end
			local flat = Vector3.new(steerAim.X - root.Position.X, 0, steerAim.Z - root.Position.Z)
			hum:Move(flat.Magnitude > 0.5 and flat.Unit or Vector3.zero, false)
		end)
	else
		steerBound = false
		pcall(RunService.UnbindFromRenderStep, RunService, STEER_STEP)
		local hum = getHumanoid()
		if hum then
			hum:Move(Vector3.zero, false)
		end
	end
end

local function walkTo(getGoal, stopAt, token)
	local hum, root = getHumanoid(), getRoot()
	if not hum or not root then
		return false
	end
	local params = castParams()
	local waypoints, wpIndex, pathGoal, pathAt, pathFailed = nil, 1, nil, 0, false
	local lastPos, lastProgress = root.Position, os.clock()
	local issued = nil
	local pathFails, stucks = 0, 0

	local function computePath(goal)
		pathGoal, pathAt = goal, os.clock()
		local path = PathfindingService:CreatePath({ AgentRadius = 2.5, AgentHeight = 5, AgentCanJump = true, WaypointSpacing = 4 })
		local ok = pcall(path.ComputeAsync, path, root.Position, goal)
		if ok and path.Status == Enum.PathStatus.Success then
			waypoints, wpIndex, pathFailed = path:GetWaypoints(), 1, false
			pathFails = 0
			-- the goal is a mob part; drop waypoints that end inside our stop radius
			while #waypoints > 1 and (waypoints[#waypoints - 1].Position - goal).Magnitude < stopAt - 2 do
				table.remove(waypoints)
			end
		else
			waypoints, pathFailed = nil, true
			pathFails += 1
		end
	end

	while token == moveToken and not stopped do
		hum, root = getHumanoid(), getRoot()
		local goal = getGoal()
		if not hum or not root or not goal or hum.Health <= 0 then
			steer(nil)
			return false
		end
		if (goal - root.Position).Magnitude <= stopAt then
			steer(nil)
			return true
		end
		if not waypoints and (not pathFailed or os.clock() - pathAt > 1)
			or (pathGoal and (pathGoal - goal).Magnitude > 10)
			or os.clock() - pathAt > 4 then
			computePath(goal)
		end

		local aim
		if waypoints then
			-- drop waypoints we already passed
			while waypoints[wpIndex + 1] and flatDistance(waypoints[wpIndex].Position, root.Position) < 3.5 do
				wpIndex += 1
			end
			-- string-pull: farthest visible waypoint ahead, stopping at the next jump
			local pick = wpIndex
			for i = wpIndex, math.min(wpIndex + 12, #waypoints) do
				local wp = waypoints[i]
				-- waypoints sit at foot level; compare at root height
				local wpRoot = wp.Position + Vector3.new(0, hum.HipHeight + root.Size.Y / 2, 0)
				if math.abs(wpRoot.Y - root.Position.Y) > 6 or not hasClearLine(root.Position, wpRoot, params) then
					break
				end
				pick = i
				if wp.Action == Enum.PathWaypointAction.Jump then
					break
				end
			end
			local wp = waypoints[pick]
			if wp.Action == Enum.PathWaypointAction.Jump and flatDistance(wp.Position, root.Position) < 5 then
				hum.Jump = true
			end
			aim = wp.Position
			if pick == #waypoints then
				aim = goal
			end
		else
			-- no route found (yet): only go straight if nothing is in the way
			if hasClearLine(root.Position, goal, params) then
				aim = goal
			elseif pathFails >= CONFIG.WalkGiveUpPathFails then
				steer(nil)
				return false, "unreachable"
			end
		end

		if aim and (not issued or (issued - aim).Magnitude > 1) then
			issued = aim
			steer(aim)
		end

		if (root.Position - lastPos).Magnitude > 2 then
			lastPos, lastProgress = root.Position, os.clock()
			stucks = 0
		elseif os.clock() - lastProgress > CONFIG.WalkStuckTime then
			stucks += 1
			if stucks >= CONFIG.WalkGiveUpStucks then
				steer(nil)
				return false, "unreachable"
			end
			hum.Jump = true
			waypoints, issued = nil, nil
			pathFailed = false
			lastProgress = os.clock()
		end
		RunService.Heartbeat:Wait()
	end
	steer(nil)
	return false
end

-- Smooth per-frame Heartbeat glide (no TweenService leg stalls, no 0.15s landing pause, 16ms retarget reaction).
local function tweenTo(getGoal, stopAt, token)
	local root = getRoot()
	if not root then
		return false
	end
	local startMap = Core.Data and Core.Data.Map
	local speed = CONFIG.TweenSpeeds[S.tweenSpeedIndex] or 250
	setNoclip(true)
	tweenActiveSince = os.clock()
	root.Anchored = true
	local arrived = false
	while token == moveToken and not stopped do
		local dt = math.min(RunService.Heartbeat:Wait(), 0.05)
		if Core.Data and Core.Data.Map ~= startMap then
			break
		end
		root = getRoot()
		local goal = getGoal()
		if not root or not goal then
			break
		end
		local pos = root.Position
		local toGoal = goal - pos
		local dist = toGoal.Magnitude
		if dist > 1500 then
			break -- never glide across the void into another map
		end
		if dist <= stopAt then
			arrived = true
			break
		end
		-- Glide toward goal + slight vertical clearance so we never scrape terrain; drop smoothly as we approach
		local clearance = dist > stopAt + 14 and 3 or 0.5
		local aim = Vector3.new(goal.X, goal.Y + clearance, goal.Z)
		local diff = aim - pos
		local dAim = diff.Magnitude
		local step = math.min(speed * dt, dAim)
		local nextPos = dAim > 0.01 and (pos + (diff / dAim) * step) or aim
		local look = Vector3.new(goal.X, nextPos.Y, goal.Z)
		root.AssemblyLinearVelocity = Vector3.zero
		root.AssemblyAngularVelocity = Vector3.zero
		root.CFrame = (look - nextPos).Magnitude > 0.1 and CFrame.lookAt(nextPos, look) or CFrame.new(nextPos)
		if (goal - nextPos).Magnitude <= stopAt then
			arrived = true
			break
		end
	end
	-- Clean grounded landing before restoring collisions (no dead wait)
	root = getRoot()
	if root then
		local params = castParams()
		local g = groundAt(root.Position, params)
		if g and isFree(g, params) then
			root.CFrame = CFrame.new(g) * root.CFrame.Rotation
		elseif not isFree(root.Position, params) then
			local spot = findSafeSpot(root.Position, nil, 3)
			if spot then
				root.CFrame = CFrame.new(spot) * root.CFrame.Rotation
			end
		end
	end
	releaseRoot()
	tweenActiveSince = nil
	setNoclip(false)
	return arrived and token == moveToken
end

-- Tween that follows a PathfindingService route (corridors, doors) instead of a straight line;
-- used inside trials, where rooms are joined by a corridor. Last leg uses tweenTo to track the mob.
local function tweenPathTo(getGoal, stopAt, token)
	local root = getRoot()
	local goal = getGoal()
	if not root or not goal then
		return false
	end
	local path = PathfindingService:CreatePath({ AgentRadius = 2.5, AgentHeight = 5, AgentCanJump = true, WaypointSpacing = 8 })
	local ok = pcall(function()
		path:ComputeAsync(root.Position, goal)
	end)
	if ok and path.Status == Enum.PathStatus.Success then
		local speed = CONFIG.TweenSpeeds[S.tweenSpeedIndex]
		local waypoints = path:GetWaypoints()
		setNoclip(true)
		tweenActiveSince = os.clock()
		root.Anchored = true
		local lift = Vector3.new(0, (getHumanoid() and getHumanoid().HipHeight or 2) + root.Size.Y / 2, 0)
		for i = 2, #waypoints - 1 do
			if token ~= moveToken or stopped then
				break
			end
			root = getRoot()
			local g = getGoal()
			if not root or not g or (g - root.Position).Magnitude <= stopAt + 8 then
				break
			end
			local dest = waypoints[i].Position + lift
			local dist = (dest - root.Position).Magnitude
			if dist > 1 then
				local tween = TweenService:Create(root, TweenInfo.new(dist / speed, Enum.EasingStyle.Linear), { CFrame = CFrame.lookAt(dest, dest + (dest - root.Position).Unit) })
				activeTween = tween
				tween:Play()
				tween.Completed:Wait()
				if activeTween == tween then
					activeTween = nil
				end
			end
		end
	end
	if token ~= moveToken then
		releaseRoot()
		tweenActiveSince = nil
		setNoclip(false)
		return false
	end
	return tweenTo(getGoal, stopAt, token)
end

-- Trial + Tween: instant teleport next to the goal (user's call: inside the Trial only Walk needs to be
-- undetectable). Lands on a free, grounded spot within stopAt; re-aims a few times if the mob moves.
local function teleportTo(getGoal, stopAt, token)
	for _ = 1, 3 do
		if token ~= moveToken or stopped then
			return false
		end
		local root, goal = getRoot(), getGoal()
		if not root or not goal then
			return false
		end
		if (goal - root.Position).Magnitude <= stopAt then
			return true
		end
		local spot = findSafeSpot(goal, root.Position, math.max(stopAt - 3, 4)) or (goal + Vector3.new(0, 6, 0))
		local look = Vector3.new(goal.X, spot.Y, goal.Z)
		root.AssemblyLinearVelocity = Vector3.zero
		root.CFrame = (look - spot).Magnitude > 0.1 and CFrame.lookAt(spot, look) or CFrame.new(spot)
		task.wait(0.2)
	end
	local root, goal = getRoot(), getGoal()
	return root ~= nil and goal ~= nil and (goal - root.Position).Magnitude <= stopAt + 4 and token == moveToken
end

local function moveTo(getGoal, stopAt)
	moveToken += 1
	local token = moveToken
	local mode = S.moveMode
	if S.autoTrial and inTrial() then
		mode = S.trialMoveMode
		if mode == "Tween" then
			return teleportTo(getGoal, stopAt, token)
		end
	elseif (S._inRaid and S._inRaid()) or S.modeOverride == "Raid" then
		mode = S.raidMoveMode == "Walk" and "Walk" or "Tween"
	elseif S.modeOverride == "SecretQuest" then
		mode = S.secretQuestMoveMode == "Walk" and "Walk" or "Tween"
	elseif S.modeOverride == "Quest" then
		mode = S.questMoveMode
	elseif S.modeOverride == "Passive" then
		mode = "Walk"
	end
	if mode == "Tween" then
		return tweenTo(getGoal, stopAt, token)
	end
	return walkTo(getGoal, stopAt, token)
end

local function moveToPosition(position)
	task.spawn(moveTo, function()
		return position
	end, 4)
end

------------------------------------------------------------------------------
-- Combat
------------------------------------------------------------------------------

local sent = {}

function S._bumpFilters()
	S._filterVer = (S._filterVer or 0) + 1
	S.target = nil
	table.clear(sent)
	table.clear(unreachable)
	cancelMovement()
end

local function sendShadowsAt(target, now)
	local shadows = getMyShadows()
	if #shadows == 0 then
		return
	end
	for _, shadow in ipairs(shadows) do
		local value = shadow:FindFirstChild("Target_Enemy")
		if value.Value == target and not isDead(target) then
			sent[shadow.Name] = nil
		else
			local last = sent[shadow.Name]
			if not last or last.Enemy ~= target or now - last.Time >= CONFIG.RetargetHold then
				sent[shadow.Name] = { Enemy = target, Time = now }
				Bridge:FireServer("Shadows", "Attack", "Attack", target:GetAttribute("Class"), target, shadow.Name)
				S.attacksSent += 1
			end
		end
	end
end

local function anyShadowFighting()
	for _, shadow in ipairs(getMyShadows()) do
		local value = shadow:FindFirstChild("Target_Enemy")
		if value and not isDead(value.Value) then
			return true
		end
	end
	return false
end

local function getStarPart()
	local server = workspace:FindFirstChild("Server")
	local stars = server and server:FindFirstChild("Stars")
	local world = stars and stars:FindFirstChild(tostring(Core.Data.Map))
	local star = world and world:FindFirstChild("Star")
	local part = star and star:FindFirstChild("HumanoidRootPart")
	return (part and part:IsA("BasePart")) and part or nil
end

local function starDistance()
	local root, part = getRoot(), getStarPart()
	if not root or not part then
		return math.huge
	end
	return (part.Position - root.Position).Magnitude
end

local farmThread = nil

-- Attacks are sent from the frame loop (see main Heartbeat) whenever the current farm target is alive
-- and inside AttackRange, including while we are still walking towards it, so shadows are already
-- on their way when we arrive. The farm loop only decides the target and the movement.
-- Trial in Walk mode: walk to the centre of the combat room (where the boss stands) and fight from
-- there, standing still, only the mobs inside that room (trialSight.room, set by the Trial step).
-- Without a known room, fall back to "only mobs in view". Tween mode keeps attacking whatever is in range.
function trialSight.active()
	return S.autoTrial and S.trialMoveMode == "Walk" and inTrial()
end
-- true when at least one ray (knee or chest height) from us reaches the mob without hitting the map
function trialSight.canSee(root, target)
	if os.clock() - trialSight.at > 0.5 or not trialSight.params then
		trialSight.params, trialSight.at = castParams(), os.clock()
	end
	for _, dy in ipairs({ -1.2, 1.2 }) do
		local a = root.Position + Vector3.new(0, dy, 0)
		local b = target.Position + Vector3.new(0, math.max(dy, 0), 0)
		if not workspace:Raycast(a, b - a, trialSight.params) then
			return true
		end
	end
	return false
end
-- mob is fightable from here: in range and, in a Walk trial, inside the combat room (or in view)
function trialSight.fightable(root, target)
	if (target.Position - root.Position).Magnitude > CONFIG.AttackRange then
		return false
	end
	if not trialSight.active() then
		return true
	end
	if trialSight.room then
		return trialSight.inRoom(target.Position)
	end
	return trialSight.canSee(root, target)
end

local function farmCombatStep(now)
	local target = S.target
	if not fightingEnabled() or isDead(target) then
		return
	end
	local root = getRoot()
	if root and trialSight.fightable(root, target) then
		sendShadowsAt(target, now)
	end
end

-- position of an entry in the user's Mode priority list (Misc); unknown = last
local function priorityIndex(name)
	for i, n in ipairs(S.modeOrder or {}) do
		if n == name then
			return i
		end
	end
	return 1000
end

-- Star price (712): Shared.Stars[world].Price is a short string ("10K"); paid in Data.Coins per star.
local SUFFIX = { K = 1e3, M = 1e6, B = 1e9, T = 1e12, QA = 1e15, QI = 1e18 }
local function parsePrice(v)
	if type(v) == "number" then
		return v
	end
	local ok, n = pcall(function()
		return Core.Utils.Number:Decompile(v)
	end)
	if ok and type(n) == "number" then
		return n
	end
	local num, suf = tostring(v):match("^([%d%.]+)(%a*)$")
	return num and tonumber(num) * (SUFFIX[suf:upper()] or 1) or nil
end

-- can we pay at least one star in this world? (unknown price = yes)
local function starAffordable(world)
	if S.starWorld and S.starWorld ~= "Current" then
		world = S.starWorld -- a picked Star world is always the one we pay in
	end
	local def = Core.Shared.Stars and Core.Shared.Stars[world or Core.Data.Map]
	local price = def and parsePrice(def.Price)
	if not price then
		return true
	end
	return (tonumber(Core.Data.Coins) or 0) >= price
end

-- which open we can pay right now (712: Multi opens Boosts:StarOpens stars = price x that, e.g. 2):
-- "Multi" if picked and affordable, "Open" if at least one star is affordable, nil = no coins
local function starOpenAction(world)
	world = world or Core.Data.Map
	local def = Core.Shared.Stars and Core.Shared.Stars[world]
	local price = def and parsePrice(def.Price)
	if not price then
		return S.starMulti and "Multi" or "Open"
	end
	local coins = tonumber(Core.Data.Coins) or 0
	if S.starMulti then
		local ok, opens = pcall(function()
			return Core.Shared.Boosts:StarOpens(Core.Data, world)
		end)
		if coins >= price * math.max(ok and tonumber(opens) or 1, 1) then
			return "Multi"
		end
	end
	return coins >= price and "Open" or nil
end

-- Farm ranked above Summon with both on: keep farming mobs, the Star is opened by blink (remote star loop)
local function farmOverStar()
	return S.farm and S.autoStar and priorityIndex("Farm") < priorityIndex("Summon") and not S.modeOverride
end

local farmKind = nil -- "Summon" while farmLoop is in Star mode, "Farm" while roaming (team switcher reads it)
local function farmLoop()
	-- one controller for Auto Farm and Auto Star. By default Auto Star wins: walk to the Star once,
	-- then never move again; the farm only fights mobs already inside AttackRange from there.
	-- If Farm is above Summon in Mode priority, the farm roams and the Star is opened by blink.
	local passAt = 0
	while (S.farm or S.autoStar) and not stopped do
		-- anti-freeze: moveTo returns at once (no yield) when the character is dead/respawning or the
		-- goal vanished, and several branches then `continue`; two passes in the same instant would spin
		-- forever on one frame and freeze the client (seen twice with Quest + Star on, portal respawns)
		if os.clock() - passAt < 0.005 then
			RunService.Heartbeat:Wait()
		end
		passAt = os.clock()
		local root = getRoot()
		local hum = getHumanoid()
		if not root or not hum or hum.Health <= 0 then
			S.status = "Waiting for character"
			task.wait(0.5)
			continue
		end
		-- out of coins: with Auto Farm on, roam and farm until a star is affordable again;
		-- with it off, stay at the Star hitting what comes in range (that is what pays)
		local broke = S.autoStar and S.farm and not starAffordable()
		local starMode = S.autoStar and not broke and not farmOverStar()
		farmKind = starMode and "Summon" or "Farm"
		local wantWorld = S.starWorld ~= "Current" and S.starWorld or nil
		if starMode and wantWorld and Core.Data.Map ~= wantWorld and not S.modeOverride then
			if not (Core.Data.Maps_Unlocked or {})[wantWorld] then
				S.status = "Star world locked: " .. wantWorld
				task.wait(1)
				continue
			end
			S.target = nil
			S.status = "Portal to " .. wantWorld .. " (Auto Star)"
			cancelMovement()
			Bridge:FireServer("General", "Portal", "Teleport", wantWorld)
			local t0 = os.clock()
			while Core.Data.Map ~= wantWorld and os.clock() - t0 < 15 and not stopped do
				task.wait(0.2)
			end
			task.wait(1.5)
			continue
		end
		if starMode then
			local part = getStarPart()
			if not part then
				S.status = "No Star in this world"
				task.wait(0.5)
				continue
			end
			if starDistance() > CONFIG.StarRadius - 1 then
				S.target = nil
				S.status = (S.moveMode == "Tween" and "Tweening to " or "Walking to ") .. "Star"
				local reached, reason = moveTo(function()
					local p = getStarPart()
					return p and p.Position or nil
				end, CONFIG.StarStandDistance)
				if not reached and reason == "unreachable" then
					S.status = "Cannot reach the Star"
					task.wait(1)
				end
				continue
			end
			if not S.farm and not S.starAttack then
				S.target = nil
				S.status = "At Star, opening"
				task.wait(0.2)
				continue
			end
		end
		-- Walk trial: go to the centre of the combat room first, then fight from there without moving
		-- the next wave spawns the instant the last mob dies: re-detect the room now instead of
		-- waiting for the 0.5 s scheduler tick (only when the current room has nobody left alive)
		if not starMode and trialSight.active() and (not S.target or isDead(S.target)) then
			local r = trialSight.room
			local anyAlive = false
			local f = r and getEnemiesFolder()
			for _, e in ipairs(f and f:GetChildren() or {}) do
				if e:IsA("BasePart") and not e:GetAttribute("Died") and trialSight.inRoom(e.Position) then
					anyAlive = true
					break
				end
			end
			if not anyAlive then
				local tr = trialRoom()
				trialSight.updateRoom(tr and tr:GetAttribute("Phase"))
			end
		end
		local roomStand = not starMode and trialSight.active() and trialSight.room ~= nil
		if roomStand then
			local c = trialSight.room.center
			if flatDistance(c, root.Position) > 5 then
				S.status = "Walking to the room centre"
				moveTo(function()
					local r, me = trialSight.room, getRoot()
					if not (r and me) then
						return nil
					end
					-- once we are inside the room, its mobs are in view: shadows start hitting while
					-- we keep walking to the centre
					if trialSight.inRoom(me.Position) then
						if not S.target or isDead(S.target) or not trialSight.inRoom(S.target.Position) then
							local t = pickTarget(me, CONFIG.AttackRange, false)
							if t ~= S.target then
								table.clear(sent)
								S.target = t
							end
						end
						if S.target then
							S.status = "Walking to the room centre, attacking " .. tostring(S.target:GetAttribute("EnemyName"))
						end
					elseif S.target and (isDead(S.target) or not trialSight.inRoom(S.target.Position)) then
						S.target = nil
					end
					return Vector3.new(r.center.X, me.Position.Y, r.center.Z)
				end, 3)
				continue
			end
		end
		local myFilterVer = S._filterVer
		local target = pickTarget(root, (starMode or roomStand) and CONFIG.AttackRange or nil, starMode)
		if target ~= S.target then
			table.clear(sent)
		end
		S.target = target
		if not target then
			S.status = starMode and "At Star, no target in attack range" or "No mob matches the filters"
			task.wait(starMode and 0.1 or 0.3)
			continue
		end
		local name = tostring(target:GetAttribute("EnemyName"))
		local started = os.clock()
		-- inside attack range: no need to walk at all (and in Star mode we never walk)
		if roomStand and not trialSight.fightable(root, target) then
			S.status = "At the room centre, waiting"
			task.wait(0.1)
			continue
		end
		if not starMode and not roomStand and not trialSight.fightable(root, target) then
			S.status = (S.moveMode == "Tween" and "Tweening to " or "Walking to ") .. name
			-- once we start moving, go all the way close to the mob. In a Walk trial we stop as soon
			-- as the mob is in view and within 40 studs (goal nil ends the walk; the fight starts)
			local sight = trialSight.active()
			local lastPrioCheck = os.clock()
			local reached, reason = moveTo(function()
				if isDead(target) or S._filterVer ~= myFilterVer or not passesFilters(target) then
					return nil
				end
				local r = getRoot()
				if sight and r and (target.Position - r.Position).Magnitude <= 40 and trialSight.canSee(r, target) then
					return nil
				end
				-- While traveling, if a higher-priority target spawned (e.g. Boss in BossFirst), switch immediately
				if r and not sight and os.clock() - lastPrioCheck >= 0.4 then
					lastPrioCheck = os.clock()
					local prev = S.target
					S.target = nil
					local better = pickTarget(r, nil, false)
					S.target = prev
					if better and better ~= target then
						local curScore = scoreEnemy(S.targetMode, target, (target.Position - r.Position).Magnitude)
						local newScore = scoreEnemy(S.targetMode, better, (better.Position - r.Position).Magnitude)
						if newScore + 15 < curScore then
							return nil
						end
					end
				end
				return target.Position
			end, S.moveMode == "Tween" and 24 or CONFIG.ApproachDistance)
			if S._filterVer ~= myFilterVer or not passesFilters(target) then
				S.target = nil
				continue
			end
			if sight and not reached and not reason and not isDead(target) then
				reached = true -- stopped on purpose: mob in view
			end
			if not S.farm then
				break
			end
			if isDead(target) then
				-- died while we were walking (other players / shadows); retarget immediately
				if target.Parent then
					S.killed += 1
				end
				continue
			end
			if not reached then
				if reason == "unreachable" then
					unreachable[target] = os.clock()
					S.status = "Unreachable, skipped " .. name
				end
				continue
			end
		end
		-- fight: react on the frame the mob dies
		S.status = (starMode and "At Star, attacking " or "Attacking ") .. name
		local lastHp = tonumber(target:GetAttribute("Health"))
		local lastEnchCheck = os.clock()
		started = os.clock()
		while (S.farm or (starMode and S.starAttack)) and not stopped and not isDead(target) do
			if S._filterVer ~= myFilterVer or not (if starMode then passesStarFilters(target) else passesFilters(target)) then
				S.target = nil
				break -- filter or priority changed: retarget immediately
			end
			-- Enchanted Hunt: drop current non-Enchanted target (even a Boss) the instant an Enchanted mob spawns
			if S.prioritizeEnchanted and not starMode and not roomStand and not trialFarming() and S.modeOverride ~= "Quest"
				and not target:GetAttribute("Enchanted") and os.clock() - lastEnchCheck >= 0.5 then
				lastEnchCheck = os.clock()
				local ef = getEnemiesFolder()
				if ef then
					local foundEnch = false
					for _, e in ipairs(ef:GetChildren()) do
						if e:IsA("BasePart") and e:GetAttribute("Enchanted") and e:GetAttribute("ID") and not e:GetAttribute("Died") and not unreachable[e] then
							foundEnch = true
							break
						end
					end
					if foundEnch then
						S.target = nil
						break
					end
				end
			end
			if starMode and S.starWorld ~= "Current" and Core.Data.Map ~= S.starWorld then
				break -- Star world changed while fighting: go portal now
			end
			if starMode ~= (S.autoStar and not (S.farm and not starAffordable()) and not farmOverStar()) or (starMode and starDistance() > CONFIG.StarRadius) then
				break -- mode changed or pushed away from the Star; controller re-evaluates
			end
			root = getRoot()
			if not root or not trialSight.fightable(root, target) then
				break -- out of range (or out of view in a Walk trial); next iteration re-approaches
			end
			if roomStand and (not trialSight.room or flatDistance(trialSight.room.center, root.Position) > 8) then
				break -- next room opened: walk to its centre
			end
			-- give up only when the mob takes no damage for TargetTimeout s (a 600K boss legitimately
			-- takes > 45 s; timing out on total fight time used to blacklist it for 60 s, so its
			-- respawn, which is the same part, was ignored)
			local hpNow = tonumber(target:GetAttribute("Health"))
			if hpNow and hpNow ~= lastHp then
				lastHp, started = hpNow, os.clock()
			end
			if os.clock() - started > CONFIG.TargetTimeout then
				S.status = "Timeout, skipping " .. name
				unreachable[target] = os.clock()
				break
			end
			RunService.Heartbeat:Wait()
		end
		if isDead(target) and target.Parent then
			S.killed += 1
		end
	end
	S.status = "Idle"
	S.target = nil
	cancelMovement()
end

local function ensureController()
	if (S.farm or S.autoStar) and not farmThread then
		farmThread = task.spawn(function()
			farmLoop()
			farmThread = nil
		end)
	end
end

local function setAutoStar(on)
	S.autoStar = on
	if on then
		ensureController()
	elseif not S.farm then
		cancelMovement()
	end
end

local function setFarm(on)
	S.farm = on
	if on and S.autoStar then
		ensureController()
	elseif on and not farmThread then
		farmThread = task.spawn(function()
			farmLoop()
			farmThread = nil
		end)
	elseif not on and not S.autoStar then
		cancelMovement()
	end
end


------------------------------------------------------------------------------
-- Gamemode scheduler
-- Every gamemode is registered as a mode object with a priority (1 = most important).
-- Rules:
--  * the highest-priority enabled mode that can be joined right now wins;
--  * if we are inside a lower-priority mode, we leave it, remember it on a resume stack,
--    and after the higher mode ends we try to rejoin it (if it can still be joined);
--  * when no mode is left, we go back to the saved world/position and restore every toggle
--    the user had on (farm, click, star, ...). While a mode runs, those toggles are parked
--    so nothing conflicts; modes always get auto click + auto collect.
-- mode object fields:
--   name, priority, enabled() -> bool, isInside() -> bool, isAvailable() -> bool (can join now),
--   join() -> bool, step() (one tick while inside), exit() (leave now), status() -> string (idle text)
------------------------------------------------------------------------------
local schedulerThread
-- kept in getgenv so a hub reload in the middle of a mode still knows how to resume/restore
local modeMem = genv.EPHS_ModeMem or { stack = {}, snapshot = nil, home = nil, current = nil }
genv.EPHS_ModeMem = modeMem
local Modes = {}

-- rank = position in S.modeOrder (user-set in Misc); modes missing from it fall back to their default priority
local function modeRank(m)
	for i, name in ipairs(S.modeOrder or {}) do
		if name == m.name then
			return i
		end
	end
	return 100 + m.priority
end

local function sortModes()
	table.sort(Modes, function(a, b)
		return modeRank(a) < modeRank(b)
	end)
end

local function registerMode(def)
	table.insert(Modes, def)
	sortModes()
end

local function modeByName(name)
	for _, m in ipairs(Modes) do
		if m.name == name then
			return m
		end
	end
	return nil
end

local function waitUntil(cond, timeout)
	local t0 = os.clock()
	while not cond() and os.clock() - t0 < timeout and not stopped do
		task.wait(0.2)
	end
	return cond()
end

local function clock(sec)
	sec = math.max(math.floor(sec or 0), 0)
	return string.format("%02d:%02d", sec // 60, sec % 60)
end

local SNAPSHOT_KEYS = { "farm", "autoStar", "starAttack", "autoCollect",
	-- UI toggles for these keys: while a mode holds control the user's choice goes into the snapshot
	-- (applied when the mode ends) instead of switching the feature on under the running mode, where
	-- Star/Farm and the mode fought over movement (Quest + Star on -> client freezes)
	get = function(key)
		if modeMem.snapshot then
			return modeMem.snapshot[key] == true
		end
		return S[key]
	end,
	set = function(key, v, apply)
		if modeMem.snapshot then
			modeMem.snapshot[key] = v
		elseif apply then
			apply(v)
		else
			S[key] = v
		end
	end,
}

-- park the user's own setup (once per takeover) and remember where to come back to
local function takeSnapshot()
	if modeMem.snapshot then
		return
	end
	local snap = {}
	for _, k in ipairs(SNAPSHOT_KEYS) do
		snap[k] = S[k]
	end
	modeMem.snapshot = snap
	local root = getRoot()
	local mapDef = Core.Shared.Maps[Core.Data.Map]
	if root and not (type(mapDef) == "table" and mapDef.Gamemode) and Core.Data.Map ~= "Trial Lobby" then
		modeMem.home = { map = Core.Data.Map, pos = root.Position }
	end
	setAutoStar(false)
	setFarm(false)
	S.starAttack, S.autoCollect = false, false
	cancelMovement()
end

-- back to default: saved world + position, then the user's toggles exactly as they were
local function restoreDefault()
	local home, snap = modeMem.home, modeMem.snapshot
	modeMem.home, modeMem.snapshot, modeMem.current = nil, nil, nil
	table.clear(modeMem.stack)
	S.modeOverride = nil
	setFarm(false)
	cancelMovement()
	local wantReturn = snap and (snap.farm or snap.autoStar)
	if home and wantReturn then
		if Core.Data.Map ~= home.map then
			S.trialStatus = "Returning to " .. home.map
			Bridge:FireServer("General", "Portal", "Teleport", home.map)
			waitUntil(function()
				return Core.Data.Map == home.map
			end, 20)
			task.wait(1.5)
		end
		local r = getRoot()
		if Core.Data.Map == home.map and r and (home.pos - r.Position).Magnitude < 1200 then
			S.trialStatus = "Going back to saved spot"
			moveTo(function()
				return home.pos
			end, 4)
		end
	end
	if snap then
		S.starAttack, S.autoCollect = snap.starAttack, snap.autoCollect
		if snap.autoStar then
			setAutoStar(true)
		end
		if snap.farm then
			setFarm(true)
		end
	end
end

local function enterMode(m)
	takeSnapshot()
	S.modeOverride = m.name
	modeMem.current = m.name
	local ok = m.join()
	if not ok and not m.isInside() then
		S.trialStatus = m.name .. ": join failed"
	end
	return ok
end

local function schedulerTick()
	sortModes()
	local inside
	for _, m in ipairs(Modes) do
		if m.isInside() then
			inside = m
			break
		end
	end
	-- Farm / Summon (user toggles) ranked above a mode keep that mode from taking control
	local snap = modeMem.snapshot
	local function baseBlocks(m)
		local farmOn = snap and snap.farm or (not snap and S.farm)
		local starOn = snap and snap.autoStar or (not snap and S.autoStar)
		-- Summon without coins (checked in the home world while a mode runs) has no priority
		starOn = starOn and starAffordable(modeMem.home and modeMem.home.map or Core.Data.Map)
		local farmBlocks = farmOn and priorityIndex("Farm") < modeRank(m)
		-- Summon never pulls us out of a running Trial: it waits for the Trial to end
		local starBlocks = starOn and priorityIndex("Summon") < modeRank(m) and not (m == inside and m.name == "Trial")
		return farmBlocks or starBlocks
	end
	if inside and baseBlocks(inside) then
		S.trialStatus = "Leaving " .. inside.name .. " (Farm/Summon has priority)"
		inside.exit()
		return
	end
	local best
	for _, m in ipairs(Modes) do
		if m.enabled() and m ~= inside and m.isAvailable() and not baseBlocks(m) then
			best = m
			break
		end
	end
	if inside then
		S.modeOverride = inside.name
		modeMem.current = inside.name
		if not inside.enabled() then
			-- user switched this mode off while inside: leave and fall back
			inside.exit()
			return
		end
		if best and modeRank(best) < modeRank(inside) then
			-- a more important mode opened: leave this one, come back to it afterwards
			table.insert(modeMem.stack, inside.name)
			S.trialStatus = string.format("Leaving %s for %s", inside.name, best.name)
			setFarm(false)
			inside.exit()
			waitUntil(function()
				return not inside.isInside()
			end, 10)
			enterMode(best)
			return
		end
		inside.step()
		return
	end
	if best then
		enterMode(best)
		return
	end
	if modeMem.current or modeMem.snapshot then
		-- a mode just ended: resume an interrupted one if possible, otherwise back to default
		while #modeMem.stack > 0 do
			local m = modeByName(table.remove(modeMem.stack))
			if m and m.enabled() and m.isAvailable() then
				enterMode(m)
				return
			end
		end
		restoreDefault()
		return
	end
	-- idle: every mode refreshes only its own status field (Passive -> passiveStatus, Quest -> questStatus);
	-- trialStatus is the Trial line only (the countdown has its own line above it)
	for _, m in ipairs(Modes) do
		if m.enabled() then
			m.status()
		end
	end
	S.trialStatus = S.autoTrial and "Waiting for the trial to open" or "Off"
end

local function anyModeEnabled()
	for _, m in ipairs(Modes) do
		if m.enabled() then
			return true
		end
	end
	return false
end

local function ensureScheduler()
	if schedulerThread then
		return
	end
	schedulerThread = task.spawn(function()
		while not stopped and (anyModeEnabled() or modeMem.current or modeMem.snapshot) do
			local ok, err = pcall(schedulerTick)
			if not ok then
				warn("[EPHS Hub] scheduler: " .. tostring(err))
			end
			task.wait(0.5)
		end
		S.modeOverride = nil
		S.trialStatus = "Off"
		schedulerThread = nil
	end)
end

------------------------------------------------------------------------------
-- Mode: Trial (712). Trials:GetState("Easy") -> Waiting/Opening/Closing.
-- Join only works from the Trial Lobby: portal ("General","Portal","Lobby","Trial Lobby"), stand on
-- Interact."Trial Lobby".StartTrialEasy and fire ("Gamemodes","Trial","Join","Easy").
-- Leave: ("Gamemodes","Trial","Leave") did nothing mid-run; a world portal teleport ends it in 0.2 s.
-- Rooms: Server.Trial.Room[session] attrs Phase (Starting/Combat/Button/End), Wave, Waves, Alive, DoorAt, Result.
------------------------------------------------------------------------------
local function trialMapFolder()
	local session = LocalPlayer:GetAttribute("GamemodeSession")
	local maps = workspace:FindFirstChild("Client") and workspace.Client:FindFirstChild("Maps")
	local trialMap = maps and maps:FindFirstChild("TrialEasy")
	local inner = trialMap and trialMap:FindFirstChild("Map")
	return session and inner and inner:FindFirstChild(tostring(session)) or nil
end

local function promptPosition(prompt)
	local parent = prompt.Parent
	if parent:IsA("Attachment") then
		return parent.WorldPosition
	elseif parent:IsA("BasePart") then
		return parent.Position
	end
	return parent:GetPivot().Position
end

local function pressTrialButton()
	local folder = trialMapFolder()
	local root = getRoot()
	if not folder or not root then
		return
	end
	local best, bestDist
	for _, d in ipairs(folder:GetDescendants()) do
		if d:IsA("ProximityPrompt") and d.Name == "Trial_Button" and d.Enabled then
			local dist = (promptPosition(d) - root.Position).Magnitude
			if not bestDist or dist < bestDist then
				best, bestDist = d, dist
			end
		end
	end
	if not best then
		S.trialStatus = "Button phase: prompt not found"
		return
	end
	setFarm(false)
	local pos = promptPosition(best)
	local function pressed()
		local room = trialRoom()
		return not room or room:GetAttribute("DoorAt") ~= nil or room:GetAttribute("Phase") ~= "Button"
	end
	-- Blink onto the button and press it at once: tweening there took ~10.7 s per button room
	-- (713, measured on room 12). The ~4.6 s after the press is the server's door countdown.
	-- If the press doesn't register within 1.5 s, fall back to moving there and pressing again.
	S.trialStatus = "Blinking to the button"
	local r0 = getRoot()
	if r0 then
		r0.CFrame = CFrame.new(pos + Vector3.new(0, 3, 0))
		r0.AssemblyLinearVelocity = Vector3.zero
	end
	task.wait(0.15)
	if fireproximityprompt then
		fireproximityprompt(best)
	end
	if waitUntil(pressed, 1.5) then
		return
	end
	S.trialStatus = "Going to the button"
	moveTo(function()
		return pos
	end, math.max(best.MaxActivationDistance - 6, 3))
	if fireproximityprompt then
		fireproximityprompt(best)
	end
	waitUntil(pressed, 4)
end

local function goTrialEnd()
	-- "Reach the End!" after the last wave. Not observed yet: walk to the farthest LastPoint/End part.
	local folder = trialMapFolder()
	local root = getRoot()
	if not folder or not root then
		return
	end
	setFarm(false)
	local target, far = nil, -1
	for _, d in ipairs(folder:GetDescendants()) do
		if d:IsA("BasePart") and (d.Name == "LastPoint" or d.Name:lower():find("end")) then
			local dist = (d.Position - root.Position).Magnitude
			if dist > far then
				target, far = d, dist
			end
		end
	end
	if target then
		S.trialStatus = "Reaching the end (" .. target.Name .. ")"
		moveTo(function()
			return target.Position
		end, 3)
	end
end

-- Starting phase: doors are still closed, so instead of pushing against the wall toward mobs we
-- wait in front of the nearest door (parts/models with the TrialDoor attribute), like a player would.
local function waitAtTrialDoor()
	local folder = trialMapFolder()
	local root = getRoot()
	if not folder or not root then
		return
	end
	if S.farm then
		setFarm(false)
	end
	local best, bestDist, bestRoom
	for _, d in ipairs(folder:GetDescendants()) do
		if d:GetAttribute("TrialDoor") ~= nil and (d:IsA("BasePart") or d:IsA("Model")) then
			local pos = d:IsA("BasePart") and d.Position or d:GetPivot().Position
			local dist = (pos - root.Position).Magnitude
			if not bestDist or dist < bestDist then
				-- the room model the door belongs to (direct child of the session folder)
				local roomModel = d
				while roomModel.Parent and roomModel.Parent ~= folder do
					roomModel = roomModel.Parent
				end
				best, bestDist, bestRoom = pos, dist, roomModel
			end
		end
	end
	if not best then
		S.trialStatus = "Starting: waiting (no door found)"
		return
	end
	-- 712/713: doors sit in the wall between rooms (X -11999, every 75 studs on Z). The door centre
	-- is inside the closed door, so we stand 10 studs back into our own room, on the axis that
	-- points to that room's centre, and turn to face the door.
	local doorFlat = Vector3.new(best.X, root.Position.Y, best.Z)
	local into = Vector3.new(0, 0, 1)
	local okBox, boxCf = pcall(function()
		return (bestRoom:IsA("Model") and bestRoom:GetBoundingBox()) or bestRoom.CFrame
	end)
	if okBox and boxCf then
		local v = boxCf.Position - best
		into = math.abs(v.X) > math.abs(v.Z) and Vector3.new(math.sign(v.X), 0, 0) or Vector3.new(0, 0, math.sign(v.Z))
	end
	local stand = doorFlat + into * 10
	if flatDistance(stand, root.Position) > 3 then
		S.trialStatus = "Starting: walking to the door"
		moveTo(function()
			return stand
		end, 2.5)
		root = getRoot()
	end
	if root then
		local face = Vector3.new(best.X, root.Position.Y, best.Z)
		if (face - root.Position).Magnitude > 1 and root.CFrame.LookVector:Dot((face - root.Position).Unit) < 0.95 then
			root.CFrame = CFrame.lookAt(root.Position, face)
		end
	end
	S.trialStatus = "Starting: waiting at the door"
end

-- Combat room = the room model (direct child of the session map, "NN name", 713) holding most of
-- the alive mobs. Its bounding box gives the centre we stand on and the area we fight in.
function trialSight.updateRoom(phase)
	if phase ~= "Combat" then
		trialSight.room = nil
		return
	end
	local folder, enemies = trialMapFolder(), getEnemiesFolder()
	if not folder or not enemies then
		trialSight.room = nil
		return
	end
	-- room boxes never move: measure them once per trial map (also called from farmLoop on a room change)
	local cache = trialSight.boxCache
	if not cache or cache.folder ~= folder or cache.count ~= #folder:GetChildren() then
		cache = { folder = folder, count = #folder:GetChildren(), list = {} }
		for _, m in ipairs(folder:GetChildren()) do
			if m:IsA("Model") then
				local ok, cf, size = pcall(m.GetBoundingBox, m)
				if ok then
					table.insert(cache.list, { center = cf.Position, hx = size.X / 2, hz = size.Z / 2 })
				end
			end
		end
		trialSight.boxCache = cache
	end
	local boxes = {}
	for _, b in ipairs(cache.list) do
		table.insert(boxes, { center = b.center, hx = b.hx, hz = b.hz, n = 0 })
	end
	for _, e in ipairs(enemies:GetChildren()) do
		if e:IsA("BasePart") and e:GetAttribute("ID") and not e:GetAttribute("Died") then
			for _, b in ipairs(boxes) do
				if math.abs(e.Position.X - b.center.X) <= b.hx and math.abs(e.Position.Z - b.center.Z) <= b.hz then
					b.n += 1
					break
				end
			end
		end
	end
	local best
	for _, b in ipairs(boxes) do
		if b.n > 0 and (not best or b.n > best.n) then
			best = b
		end
	end
	-- keep the last room while the wave is being cleared/respawned (no alive mob for a moment)
	if best then
		trialSight.room = best
	end
end

local function trialExit()
	trialSight.room = nil
	setFarm(false)
	cancelMovement()
	local home = modeMem.home
	Bridge:FireServer("General", "Portal", "Teleport", home and home.map or "Dragon World")
	waitUntil(function()
		return not inTrial()
	end, 10)
end

registerMode({
	name = "Trial",
	priority = 1,
	enabled = function()
		return S.autoTrial
	end,
	isInside = inTrial,
	isAvailable = function()
		-- Shared.Trials:GetState (712): Waiting (1765 s) -> Opening (door, 2.5 s) -> Open (30 s) -> Closing
		local state = Core.Shared.Trials:GetState("Easy", workspace:GetServerTimeNow())
		return state == "Opening" or state == "Open"
	end,
	status = function()
		local state, remaining = Core.Shared.Trials:GetState("Easy", workspace:GetServerTimeNow())
		return string.format("Trial %s in %s", state == "Closing" and "running, next" or "opens", clock(remaining))
	end,
	join = function()
		S.trialStatus = "Going to Trial Lobby"
		if Core.Data.Map ~= "Trial Lobby" then
			Bridge:FireServer("General", "Portal", "Lobby", "Trial Lobby")
			waitUntil(function()
				return Core.Data.Map == "Trial Lobby"
			end, 15)
			task.wait(1)
		end
		local interact = workspace.Server:FindFirstChild("Interact")
		local lobby = interact and interact:FindFirstChild("Trial Lobby")
		local start = lobby and lobby:FindFirstChild("StartTrialEasy")
		if start then
			S.trialStatus = "Joining trial"
			moveTo(function()
				return start.Position
			end, 2)
		end
		Bridge:FireServer("Gamemodes", "Trial", "Join", "Easy")
		return waitUntil(inTrial, 10)
	end,
	step = function()
		local room = trialRoom()
		local wave = room and tonumber(room:GetAttribute("Wave")) or 0
		local phase = room and room:GetAttribute("Phase") or "?"
		trialSight.updateRoom(phase)
		S.trialStatus = string.format("In trial: room %d/%s (%s)", wave, tostring(room and room:GetAttribute("Waves") or "?"), tostring(phase))
		if room and room:GetAttribute("Result") then
			Bridge:FireServer("Gamemodes", "Trial", "Return")
			if not waitUntil(function()
				return not inTrial()
			end, 20) then
				trialExit()
			end
		elseif S.trialLeaveRoom > 0 and wave >= S.trialLeaveRoom then
			S.trialStatus = "Auto leave at room " .. wave
			trialExit()
		elseif phase == "Button" and room and not room:GetAttribute("DoorAt") then
			pressTrialButton()
		elseif phase == "End" then
			goTrialEnd()
		elseif phase == "Starting" then
			waitAtTrialDoor()
		elseif not S.farm then
			setFarm(true)
		end
	end,
	exit = trialExit,
})

------------------------------------------------------------------------------
-- Mode: World Quest (712). Shared.Quests[map] = { NPC, Name, Rewards, Steps[1..5] = { Amount, Difficult, Enemy } }.
-- Progress: Data.Quests[map] = { Step, Kills } (absent = not accepted; Steps[Step] == nil = finished).
-- Accept: Bridge ("General","Quests","Accept", map); NPC spot: workspace.Server.Interact[map].Quest.
-- Order: Shared.Maps[map].Index, only worlds in Data.Maps_Unlocked. Lowest priority: any gamemode interrupts it.
------------------------------------------------------------------------------
local questOn = false

local function questStepDef(def, step)
	if not (def and def.Steps and step ~= nil) then
		return nil
	end
	return def.Steps[step] or def.Steps[tonumber(step)] or def.Steps[tostring(step)]
end

-- next quest to work on: { map, def, state (nil = not accepted), stepDef }
local function questTarget()
	local quests = Core.Shared and Core.Shared.Quests
	if type(quests) ~= "table" then
		return nil
	end
	local unlocked = Core.Data.Maps_Unlocked or {}
	local list = {}
	for map, def in pairs(quests) do
		if type(def) == "table" and unlocked[map] then
			local mapDef = Core.Shared.Maps[map]
			table.insert(list, { map = map, def = def, index = type(mapDef) == "table" and mapDef.Index or math.huge })
		end
	end
	table.sort(list, function(a, b)
		return a.index < b.index
	end)
	local all = type(Core.Data.Quests) == "table" and Core.Data.Quests or {}
	for _, q in ipairs(list) do
		local state = type(all[q.map]) == "table" and all[q.map] or nil
		if not state then
			return { map = q.map, def = q.def }
		end
		local stepDef = questStepDef(q.def, state.Step)
		if stepDef then
			return { map = q.map, def = q.def, state = state, stepDef = stepDef }
		end
	end
	return nil
end

local function questExit()
	questOn = false
	S.questDifficult, S.questEnemy = nil, nil
	setFarm(false)
	cancelMovement()
end

registerMode({
	name = "Quest",
	priority = 10,
	enabled = function()
		return S.autoQuest
	end,
	isInside = function()
		return questOn
	end,
	isAvailable = function()
		return questTarget() ~= nil
	end,
	status = function()
		S.questStatus = "All unlocked world quests done"
		return "Quest: all unlocked worlds done"
	end,
	join = function()
		questOn = true
		return true
	end,
	step = function()
		local q = questTarget()
		if not q then
			S.questStatus = "All unlocked world quests done"
			questExit()
			return
		end
		local name = q.def.Name or q.map
		if Core.Data.Map ~= q.map then
			setFarm(false)
			S.questStatus = name .. ": going to " .. q.map
			Bridge:FireServer("General", "Portal", "Teleport", q.map)
			waitUntil(function()
				return Core.Data.Map == q.map
			end, 20)
			task.wait(1.5)
			return
		end
		if not q.state then
			setFarm(false)
			S.questStatus = name .. ": taking quest from " .. tostring(q.def.NPC)
			local interact = workspace.Server:FindFirstChild("Interact")
			local spot = interact and interact:FindFirstChild(q.map)
			spot = spot and spot:FindFirstChild("Quest")
			if spot then
				moveTo(function()
					return spot.Position
				end, 6)
			end
			Bridge:FireServer("General", "Quests", "Accept", q.map)
			waitUntil(function()
				return type(Core.Data.Quests) == "table" and type(Core.Data.Quests[q.map]) == "table"
			end, 5)
			return
		end
		local st = q.stepDef
		S.questDifficult = tostring(st.Difficult)
		S.questEnemy = st.Enemy and tostring(st.Enemy) or nil
		S.questStatus = string.format("%s [%s/%d]: %s/%s %s", name, tostring(q.state.Step), count(q.def.Steps),
			tostring(math.min(tonumber(q.state.Kills) or 0, tonumber(st.Amount) or 0)), tostring(st.Amount), tostring(st.Enemy or st.Difficult))
		if not S.farm then
			setFarm(true)
		end
	end,
	exit = questExit,
})

local function setAutoQuest(on)
	S.autoQuest = on
	ensureScheduler()
end

------------------------------------------------------------------------------
-- Mode: Auto Raid (RaidColiseum). Opens every 30 min (:15 and :45) for 60s in a deterministic
-- world (Shared.Raids:GetWorld(idx)) with 20% Massive Raid chance (6x HP, 10x rewards).
-- Joins via Bridge("Gamemodes","Raid","Join","Free"|"Paid") within 30 studs of RaidPortal.
-- Inside: 4 waves of 7 mobs while Boss has Shield==true; when Shield drops, focus Boss.
------------------------------------------------------------------------------
do
	local function inRaid()
		local mapDef = Core.Shared and Core.Shared.Maps and Core.Shared.Maps[Core.Data.Map]
		return type(mapDef) == "table" and mapDef.Gamemode == "Raid"
	end
	S._inRaid = inRaid

	local function raidFolder()
		local srv = workspace:FindFirstChild("Server")
		return srv and srv:FindFirstChild("Raid") or nil
	end

	local function ticketCounts()
		local R = Core.Shared and Core.Shared.Raids
		local inv = (Core.Data and Core.Data.Inventory) or {}
		local fKey = (R and R.Tickets and R.Tickets.Free) or "RaidTicketFree"
		local pKey = (R and R.Tickets and R.Tickets.Paid) or "RaidTicket"
		local freeN = tonumber(inv[fKey]) or tonumber(Core.Data and Core.Data[fKey]) or 0
		local paidN = tonumber(inv[pKey]) or tonumber(Core.Data and Core.Data[pKey]) or 0
		return math.max(math.floor(freeN), 0), math.max(math.floor(paidN), 0)
	end

	local function pickTicketKind(index)
		if index ~= nil and Core.Data and Core.Data.RaidPaid == index then
			return "Free" -- already paid for this raid index, re-entry is free
		end
		local freeN, paidN = ticketCounts()
		local m = S.raidTicketMode or "Free only"
		if m == "Free only" then
			return freeN >= 1 and "Free" or nil
		elseif m == "Paid only" then
			return paidN >= 1 and "Paid" or nil
		else
			if freeN >= 1 then
				return "Free"
			elseif paidN >= 1 then
				return "Paid"
			end
			return nil
		end
	end

	local function raidPreview()
		local R = Core.Shared and Core.Shared.Raids
		local rf = raidFolder()
		local now = workspace:GetServerTimeNow()
		local freeN, paidN = ticketCounts()
		local phase = rf and rf:GetAttribute("Phase")
		if phase == "Portal" then
			local startAt = tonumber(rf:GetAttribute("StartAt")) or now
			local left = math.max(math.ceil(startAt - now), 0)
			local world = tostring(rf:GetAttribute("World") or "?")
			local massive = rf:GetAttribute("Massive") == true
			local idx = rf:GetAttribute("Index")
			return {
				phase = "Portal",
				index = idx,
				world = world,
				massive = massive,
				left = left,
				free = freeN,
				paid = paidN,
				text = string.format("%s OPEN in %s (%s) | Free:%d Paid:%d", massive and "MASSIVE RAID" or "RAID", world, clock(left), freeN, paidN),
			}
		end
		if R and R.GetIndex and R.StartOf and R.GetWorld and R.IsMassive then
			local idx = R:GetIndex(now)
			local startAt = R:StartOf(idx)
			local portalTime = tonumber(R.PortalTime) or 60
			if now >= startAt then
				idx += 1
				startAt = R:StartOf(idx)
			end
			local portalAt = startAt - portalTime
			local waitSec = math.max(math.ceil(portalAt - now), 0)
			local world = tostring(R:GetWorld(idx) or "?")
			local massive = R:IsMassive(idx) == true
			return {
				phase = phase or "Idle",
				index = idx,
				world = world,
				massive = massive,
				left = waitSec,
				free = freeN,
				paid = paidN,
				text = string.format("Next: %s in %s (%s) | Free:%d Paid:%d", massive and "MASSIVE (10x)" or "Normal", world, clock(waitSec), freeN, paidN),
			}
		end
		return {
			phase = phase or "Idle",
			free = freeN,
			paid = paidN,
			text = string.format("Raid: %s | Free:%d Paid:%d", tostring(phase or "Idle"), freeN, paidN),
		}
	end
	S._raidPreview = raidPreview

	local function findTrialRaidTicket()
		local tm = Core.Shared and Core.Shared.Merchants and Core.Shared.Merchants.TrialMerchant
		if type(tm) ~= "table" or type(tm.Items) ~= "table" then
			return nil
		end
		local R = Core.Shared and Core.Shared.Raids
		local fKey = (R and R.Tickets and R.Tickets.Free) or "RaidTicketFree"
		for i, it in ipairs(tm.Items) do
			if type(it) == "table" and it.Item == fKey then
				return i, it, tm.Currency or "TrialShard"
			end
		end
		return nil
	end

	local function canBuyTrialRaidTicket()
		local idx, it, currency = findTrialRaidTicket()
		if not (idx and it) then
			return false
		end
		local inv = (Core.Data and Core.Data.Inventory) or {}
		local have = tonumber(inv[currency]) or tonumber(Core.Data and Core.Data[currency]) or 0
		return have >= (tonumber(it.Price) or 100)
	end

	local function buyTrialRaidTicket()
		local itemIdx, it = findTrialRaidTicket()
		if not (itemIdx and it) then
			return false
		end
		local beforeFree = ticketCounts()
		S.raidStatus = "Massive Raid: buying ticket in Trial Lobby..."
		if Core.Data.Map ~= "Trial Lobby" then
			Bridge:FireServer("General", "Portal", "Lobby", "Trial Lobby")
			if not waitUntil(function()
				return Core.Data.Map == "Trial Lobby"
			end, 10) then
				return false
			end
			task.wait(0.8)
		end
		local srv = workspace:FindFirstChild("Server")
		local interact = srv and srv:FindFirstChild("Interact")
		local lobby = interact and interact:FindFirstChild("Trial Lobby")
		local merch = lobby and lobby:FindFirstChild("TrialMerchant")
		if merch then
			local anchor = merch:FindFirstChild("PromptAnchor")
			moveTo(function()
				if anchor and anchor:IsA("Attachment") then
					return anchor.WorldPosition
				end
				return merch.Parent and merch.Position or nil
			end, 6)
		end
		Bridge:FireServer("General", "Merchant", "Buy", "TrialMerchant", itemIdx)
		local got = waitUntil(function()
			local nowFree = ticketCounts()
			return nowFree > beforeFree
		end, 4)
		return got
	end

	local function raidWorldAllowed(world)
		if type(S.raidWorlds) ~= "table" or next(S.raidWorlds) == nil then
			return true
		end
		return S.raidWorlds[world] == true
	end

	local function raidPortalPart(world)
		local srv = workspace:FindFirstChild("Server")
		local interact = srv and srv:FindFirstChild("Interact")
		local wf = interact and interact:FindFirstChild(tostring(world))
		return wf and wf:FindFirstChild("RaidPortal") or nil
	end

	local function raidExit()
		setFarm(false)
		cancelMovement()
		if inRaid() then
			S.raidStatus = "Leaving raid..."
			local back = (modeMem.home and modeMem.home.map) or "Dragon World"
			Bridge:FireServer("General", "Portal", "Teleport", back)
			waitUntil(function()
				return not inRaid()
			end, 12)
		end
	end

	function S._setAutoRaid(on)
		S.autoRaid = on
		if on and S._ensureModeOrder then
			S._ensureModeOrder()
		end
		if not on then
			S.raidStatus = "Off"
		end
		ensureScheduler()
	end

	registerMode({
		name = "Raid",
		priority = 1,
		enabled = function()
			return S.autoRaid == true
		end,
		isInside = inRaid,
		isAvailable = function()
			if inRaid() then
				return true
			end
			local rf = raidFolder()
			if not rf or rf:GetAttribute("Phase") ~= "Portal" then
				return false
			end
			local world = tostring(rf:GetAttribute("World") or "")
			local massive = rf:GetAttribute("Massive") == true
			local idx = rf:GetAttribute("Index")
			if S.raidOnlyMassive and not massive then
				S.raidStatus = "Skipping Normal raid (Only Massive)"
				return false
			end
			if not raidWorldAllowed(world) then
				S.raidStatus = "Skipping raid in " .. world .. " (world filter)"
				return false
			end
			local unlocked = (Core.Data and Core.Data.Maps_Unlocked) or {}
			if not unlocked[world] then
				S.raidStatus = "World locked: " .. world
				return false
			end
			if not pickTicketKind(idx) then
				if massive and S.raidBuyOnMassive and canBuyTrialRaidTicket() then
					return true
				end
				S.raidStatus = "No allowed Raid ticket (" .. tostring(S.raidTicketMode) .. ")"
				return false
			end
			return true
		end,
		status = function()
			local p = raidPreview()
			S.raidStatus = p.text
			return "Raid: " .. p.text
		end,
		join = function()
			local rf = raidFolder()
			if not rf or rf:GetAttribute("Phase") ~= "Portal" then
				return false
			end
			local world = tostring(rf:GetAttribute("World") or "")
			local massive = rf:GetAttribute("Massive") == true
			local idx = rf:GetAttribute("Index")
			local kind = pickTicketKind(idx)
			if not kind and massive and S.raidBuyOnMassive and canBuyTrialRaidTicket() then
				if buyTrialRaidTicket() then
					kind = pickTicketKind(idx) or "Free"
				end
			end
			if not kind or world == "" then
				return false
			end
			if rf:GetAttribute("Phase") ~= "Portal" then
				return inRaid()
			end
			if Core.Data.Map ~= world then
				S.raidStatus = "Portal to " .. world .. " for Raid"
				Bridge:FireServer("General", "Portal", "Teleport", world)
				if not waitUntil(function()
					return Core.Data.Map == world
				end, 15) then
					return false
				end
				task.wait(1.0)
			end
			local portal = raidPortalPart(world)
			if portal then
				S.raidStatus = "Moving to Raid portal in " .. world
				moveTo(function()
					return portal.Parent and portal.Position or nil
				end, 18)
			end
			if rf:GetAttribute("Phase") ~= "Portal" then
				return inRaid()
			end
			S.raidStatus = "Joining Raid (" .. kind .. " ticket)..."
			Bridge:FireServer("Gamemodes", "Raid", "Join", kind)
			return waitUntil(inRaid, 15)
		end,
		step = function()
			if not inRaid() then
				return
			end
			local rf = raidFolder()
			local phase = rf and rf:GetAttribute("Phase") or ""
			local wave = rf and rf:GetAttribute("Wave") or 0
			local waves = rf and rf:GetAttribute("Waves") or 4
			local alive = rf and rf:GetAttribute("Alive") or 0
			local tag = (rf and rf:GetAttribute("Massive")) and "MASSIVE RAID" or "RAID"
			if phase == "Finished" then
				setFarm(false)
				S.raidStatus = string.format("%s finished (%s) - waiting return", tag, tostring(rf and rf:GetAttribute("Result") or "Done"))
				return
			elseif phase == "Portal" or phase == "Starting" then
				S.raidStatus = string.format("%s starting...", tag)
				return
			elseif phase == "Shield" then
				S.raidStatus = string.format("%s Wave %d/%d (Shield: %d mobs)", tag, math.max(wave, 1), waves, alive)
			elseif phase == "ShieldDrop" then
				S.raidStatus = string.format("%s Wave %d/%d (Shield breaking...)", tag, math.max(wave, 1), waves)
			elseif phase == "Boss" then
				S.raidStatus = string.format("%s Wave %d/%d (Attacking Boss!)", tag, math.max(wave, 1), waves)
			else
				S.raidStatus = string.format("%s (%s)", tag, tostring(phase))
			end
			if not S.farm then
				setFarm(true)
			end
		end,
		exit = raidExit,
	})
end

------------------------------------------------------------------------------
-- Mode: Secret Quest (One-Time, e.g. Tanjiro Quest in Slayer Village -> 100 Kokushibo -> 100 Gems)
-- Uses Core.Shared.Missions.List ("Secret_*") and Bridge("General","Quests","AcceptMission", id).
-- Runs once until Done == true, then turns itself off automatically.
------------------------------------------------------------------------------
do
	local secretOn = false
	local function secretList()
		local out = {}
		local missions = Core.Shared and Core.Shared.Missions and Core.Shared.Missions.List
		local maps = Core.Shared and Core.Shared.Maps or {}
		if type(missions) == "table" then
			for id, def in pairs(missions) do
				if type(id) == "string" and id:sub(1, 7) == "Secret_" and type(def) == "table" then
					local mDef = maps[def.Map]
					table.insert(out, {
						id = id,
						def = def,
						index = type(mDef) == "table" and tonumber(mDef.Index) or 999,
					})
				end
			end
		end
		table.sort(out, function(a, b)
			if a.index ~= b.index then
				return a.index < b.index
			end
			return a.id < b.id
		end)
		return out
	end
	S._secretQuestList = secretList

	local function secretTarget()
		local missions = Core.Shared and Core.Shared.Missions and Core.Shared.Missions.List
		local id = S.secretQuestId or "Secret_SlayerVillage"
		local def = type(missions) == "table" and missions[id] or nil
		if type(def) ~= "table" then
			return nil
		end
		local all = type(Core.Data and Core.Data.Missions) == "table" and Core.Data.Missions or {}
		local state = type(all[id]) == "table" and all[id] or nil
		if state and state.Done then
			return nil, def, state, true
		end
		return { id = id, def = def, state = state }, def, state, false
	end

	local function secretExit()
		secretOn = false
		S.questDifficult, S.questEnemy = nil, nil
		setFarm(false)
		cancelMovement()
	end

	function S._setSecretQuest(on)
		S.secretQuest = on
		if on and S._ensureModeOrder then
			S._ensureModeOrder()
		end
		if not on then
			S.secretQuestStatus = "Off"
			if S.modeOverride == "SecretQuest" then
				cancelMovement()
			end
		end
		ensureScheduler()
	end

	registerMode({
		name = "SecretQuest",
		priority = 11,
		enabled = function()
			return S.secretQuest == true
		end,
		isInside = function()
			return secretOn
		end,
		isAvailable = function()
			local q, def, _, done = secretTarget()
			if done then
				S.secretQuestStatus = (def and def.NPC or "Secret") .. ": Done! (auto-off)"
				S.secretQuest = false
				return false
			end
			return q ~= nil
		end,
		status = function()
			return "SecretQuest: " .. tostring(S.secretQuestStatus)
		end,
		join = function()
			secretOn = true
			return true
		end,
		step = function()
			local q, def, _, done = secretTarget()
			if done then
				S.secretQuestStatus = (def and def.NPC or "Secret") .. ": Completed! (auto-off)"
				S.secretQuest = false
				secretExit()
				return
			end
			if not q then
				S.secretQuestStatus = "Secret quest not found"
				S.secretQuest = false
				secretExit()
				return
			end
			local unlocked = type(Core.Data and Core.Data.Maps_Unlocked) == "table" and Core.Data.Maps_Unlocked or {}
			if not unlocked[q.def.Map] then
				S.secretQuestStatus = "Map locked: " .. tostring(q.def.Map)
				S.secretQuest = false
				secretExit()
				return
			end
			local npcName = tostring(q.def.NPC or q.id)
			if Core.Data.Map ~= q.def.Map then
				setFarm(false)
				S.secretQuestStatus = npcName .. ": teleporting to " .. tostring(q.def.Map)
				Bridge:FireServer("General", "Portal", "Teleport", q.def.Map)
				waitUntil(function()
					return Core.Data.Map == q.def.Map
				end, 20)
				task.wait(1.5)
				return
			end
			if not q.state then
				setFarm(false)
				S.secretQuestStatus = npcName .. ": accepting quest..."
				local interact = workspace.Server and workspace.Server:FindFirstChild("Interact")
				local mapFolder = interact and interact:FindFirstChild(q.def.Map)
				local spot = mapFolder and mapFolder:FindFirstChild(tostring(q.def.Interact or q.id))
				if spot then
					moveTo(function()
						return spot.Position
					end, 6)
				end
				Bridge:FireServer("General", "Quests", "AcceptMission", q.id)
				waitUntil(function()
					return type(Core.Data.Missions) == "table" and type(Core.Data.Missions[q.id]) == "table"
				end, 5)
				return
			end
			local req = type(q.def.Requirements) == "table" and q.def.Requirements[1] or nil
			local need = tonumber(req and req.Amount) or 100
			local kills = tonumber(q.state.Kills) or 0
			local enemyName = tostring(req and req.Short or "Secret")
			if kills >= need and not q.state.Done then
				setFarm(false)
				S.secretQuestStatus = npcName .. ": turning in quest..."
				local interact = workspace.Server and workspace.Server:FindFirstChild("Interact")
				local mapFolder = interact and interact:FindFirstChild(q.def.Map)
				local spot = mapFolder and mapFolder:FindFirstChild(tostring(q.def.Interact or q.id))
				if spot then
					moveTo(function()
						return spot.Position
					end, 6)
				end
				Bridge:FireServer("General", "Quests", "AcceptMission", q.id)
				task.wait(1)
				return
			end
			S.questDifficult = tostring(req and req.Difficult or "Secret")
			S.questEnemy = enemyName
			S.secretQuestStatus = string.format("%s (%s): %d/%d %s", npcName, tostring(q.def.Map), math.min(kills, need), need, enemyName)
			if not S.farm then
				setFarm(true)
			end
		end,
		exit = secretExit,
	})
end

------------------------------------------------------------------------------
-- Mode: Auto Passive (712). Roll: Bridge ("General","Passives","Roll", shadowGuid, slot, nil) -> one roll,
-- server answers OnClientEvent ("UserInterface","Passives","Rolled", guid, slot, passiveName).
-- Only accepted while Data.Map == "Ninja Village" (machine: Server.Interact["Ninja Village"].Passives):
-- from another world (4400 studs, also with a CFrame blink) the server ignored it. Inside the world it
-- rolled at 19 and 50 studs from the machine. Cost: 1 shard of the shadow's world per roll (Trunkis: DragonShard).
-- Sending a targets list (the game's own auto mode) did nothing for this account, so we roll one at a time.
------------------------------------------------------------------------------
local PASSIVE_MAP = "Ninja Village"
local passiveOn = false
local passiveFails = 0
local passiveRolls = 0
local passiveBlocked = nil -- reason the mode stopped by itself (no shards / refused); cleared when settings change
local lastRolled = nil

table.insert(connections, Bridge.OnClientEvent:Connect(function(category, module, action, id, slot, name)
	if category == "UserInterface" and module == "Passives" and action == "Rolled" then
		lastRolled = { id = id, slot = slot, name = name }
	end
end))

-- Who gets rolled: with a team picked (S.passiveTeam) every member that does not hold a picked
-- passive yet, one after the other; otherwise the single character (S.passiveShadow).
-- Fighters sold or sitting in the incubator are skipped. Returns sh, current passive, id.
local function passiveCurrent()
	local owned = (Core.Data and Core.Data.Shadows) or {}
	local inc = Core.Data and type(Core.Data.Incubator) == "table" and Core.Data.Incubator.Id or nil
	local function slotOf(id)
		local sh = owned[id]
		return sh, sh and sh.Passives and sh.Passives[S.passiveSlot] or nil
	end
	if S.passiveTeam then
		local team
		for _, t in ipairs(S.teams) do
			if t.name == S.passiveTeam then
				team = t
			end
		end
		if team then
			local lastId
			for _, id in ipairs(team.ids) do
				if owned[id] and id ~= inc then
					lastId = id
					local sh, cur = slotOf(id)
					if not (cur and S.passiveTargets[cur]) then
						return sh, cur, id
					end
				end
			end
			if lastId then
				local sh, cur = slotOf(lastId) -- everyone done: report the last one
				return sh, cur, lastId
			end
			return nil
		end
	end
	if not S.passiveShadow then
		return nil
	end
	local sh, cur = slotOf(S.passiveShadow)
	return sh, cur, S.passiveShadow
end

local function passiveDone()
	local sh, cur = passiveCurrent()
	return sh ~= nil and cur ~= nil and S.passiveTargets[cur] == true
end

-- shard item, cost per roll and how many we have (nil when it cannot be read)
local function passiveCost()
	local sh = passiveCurrent()
	local P = Core.Shared and Core.Shared.Passives
	local def = sh and Core.Shared.Shadows and Core.Shared.Shadows[sh.Name]
	if not (sh and P and def) then
		return nil
	end
	local ok, item, cost = pcall(P.GetCost, P, def, sh)
	if not ok or not item then
		return nil
	end
	return item, cost or 1, (Core.Data.Inventory or {})[item] or 0
end

local function passiveExit()
	passiveOn = false
	cancelMovement()
end

local function passiveMachine()
	local interact = workspace.Server:FindFirstChild("Interact")
	local world = interact and interact:FindFirstChild(PASSIVE_MAP)
	return world and world:FindFirstChild("Passives")
end

registerMode({
	name = "Passive",
	priority = 5,
	enabled = function()
		return S.autoPassive
	end,
	isInside = function()
		return passiveOn
	end,
	isAvailable = function()
		if passiveBlocked or not (S.passiveShadow or S.passiveTeam) or next(S.passiveTargets) == nil or passiveDone() then
			return false
		end
		local sh = passiveCurrent()
		if not sh then
			return false
		end
		local _, cost, have = passiveCost()
		return not cost or have >= cost
	end,
	status = function()
		local sh, cur = passiveCurrent()
		if passiveBlocked then
			S.passiveStatus = passiveBlocked
		elseif not sh then
			S.passiveStatus = S.passiveTeam and "Team has no fighter to roll" or "Pick a shadow"
		elseif next(S.passiveTargets) == nil then
			S.passiveStatus = "Pick at least one passive"
		elseif passiveDone() then
			S.passiveStatus = S.passiveTeam and ("Done: every fighter of " .. S.passiveTeam .. " has a picked passive") or ("Done: " .. tostring(cur))
		end
		return "Passive: " .. S.passiveStatus
	end,
	join = function()
		passiveOn = true
		passiveFails, passiveRolls = 0, 0
		return true
	end,
	step = function()
		local sh, cur, rollId = passiveCurrent()
		if not sh or passiveDone() then
			S.passiveStatus = not sh and "Shadow not found"
				or S.passiveTeam and string.format("Done: team %s complete after %d rolls", S.passiveTeam, passiveRolls)
				or ("Done: " .. tostring(cur) .. " after " .. passiveRolls .. " rolls")
			passiveExit()
			return
		end
		setFarm(false)
		if Core.Data.Map ~= PASSIVE_MAP then
			S.passiveStatus = "Going to " .. PASSIVE_MAP
			Bridge:FireServer("General", "Portal", "Teleport", PASSIVE_MAP)
			waitUntil(function()
				return Core.Data.Map == PASSIVE_MAP
			end, 20)
			task.wait(1.5)
			return
		end
		local machine = passiveMachine()
		local root = getRoot()
		if machine and root and (root.Position - machine.Position).Magnitude > 12 then
			S.passiveStatus = "Going to the passive machine"
			if S.passiveMoveMode == "Teleport" then
				root.CFrame = machine.CFrame + Vector3.new(4, 2, 0)
				task.wait(0.4)
			else
				moveTo(function()
					return machine.Position
				end, 8)
			end
		end
		local item, cost, have = passiveCost()
		if cost and have < cost then
			passiveBlocked = string.format("Out of %s (%d/%d)", tostring(item), have, cost)
			S.passiveStatus = passiveBlocked
			passiveExit()
			return
		end
		lastRolled = nil
		Bridge:FireServer("General", "Passives", "Roll", rollId, S.passiveSlot, nil)
		waitUntil(function()
			return lastRolled ~= nil
		end, 4)
		if not lastRolled then
			passiveFails += 1
			S.passiveStatus = "No answer from server (" .. passiveFails .. "/3)"
			if passiveFails >= 3 then
				passiveBlocked = "Roll refused by server"
				passiveExit()
			end
			return
		end
		passiveFails = 0
		passiveRolls += 1
		S.passiveStatus = string.format("Roll %d%s: %s%s", passiveRolls, S.passiveTeam and (" (" .. tostring(sh.Custom_Name or sh.Name) .. ")") or "", tostring(lastRolled.name),
			item and string.format("  (%s left: %d)", tostring(item), math.max(have - (cost or 1), 0)) or "")
	end,
	exit = passiveExit,
})

local function setAutoPassive(on)
	S.autoPassive = on
	passiveBlocked = nil
	ensureScheduler()
end

------------------------------------------------------------------------------
-- Incubator (712, measured): one slot in Slayer Village (Server.Interact["Slayer Village"].Incubator).
-- ("General","Incubator","Start", shadowId) / ("General","Incubator","Withdraw"); Data.Incubator =
-- { Id, Start, Rate, Cap }. The server wants you near it: refused at 90 studs ("[INCUBATOR] Get closer
-- to the incubator"), accepted at 31 / 22 studs. A Withdraw sent right after a Start is ignored.
-- Starting unequips the fighter. Runs as a one-shot scheduler mode: travel, act, go back.
------------------------------------------------------------------------------
local Incub = { map = "Slayer Village", job = nil, status = "Idle", on = false, fails = 0 }
do
	function Incub.current()
		local inc = Core.Data and Core.Data.Incubator
		return type(inc) == "table" and inc.Id or nil
	end

	function Incub.machine()
		local interact = workspace.Server:FindFirstChild("Interact")
		local world = interact and interact:FindFirstChild(Incub.map)
		return world and world:FindFirstChild("Incubator")
	end

	-- job = { action = "Start", id = guid } or { action = "Withdraw" }
	function Incub.request(action, id)
		Incub.job = { action = action, id = id }
		Incub.fails = 0
		Incub.status = action == "Start" and "Queued: put in the incubator" or "Queued: take out"
		ensureScheduler()
	end

	function Incub.done()
		local job = Incub.job
		if not job then
			return true
		end
		if job.action == "Withdraw" then
			return Incub.current() == nil
		end
		return Incub.current() == job.id
	end

	local function exit()
		Incub.on = false
		cancelMovement()
	end

	local function waitData(check, t)
		return waitUntil(check, t or 4)
	end

	registerMode({
		name = "Incubator",
		priority = 5,
		enabled = function()
			return Incub.job ~= nil
		end,
		isInside = function()
			return Incub.on
		end,
		isAvailable = function()
			if not Incub.job then
				return false
			end
			if Incub.done() then
				Incub.job = nil
				return false
			end
			if Incub.job.action == "Start" then
				local sh = Core.Data.Shadows and Core.Data.Shadows[Incub.job.id]
				if not sh then
					Incub.status = "Fighter not found"
					Incub.job = nil
					return false
				end
			end
			return true
		end,
		status = function()
			return "Incubator: " .. Incub.status
		end,
		join = function()
			Incub.on = true
			return true
		end,
		step = function()
			local job = Incub.job
			if not job or Incub.done() then
				Incub.status = "Done"
				Incub.job = nil
				exit()
				return
			end
			setFarm(false)
			if Core.Data.Map ~= Incub.map then
				Incub.status = "Going to " .. Incub.map
				Bridge:FireServer("General", "Portal", "Teleport", Incub.map)
				waitUntil(function()
					return Core.Data.Map == Incub.map
				end, 20)
				task.wait(1.5)
				return
			end
			local machine = Incub.machine()
			local root = getRoot()
			if not machine or not root then
				Incub.status = "Incubator not found"
				task.wait(1)
				return
			end
			if (root.Position - machine.Position).Magnitude > 14 then
				Incub.status = "Going to the incubator"
				if S.incubatorMoveMode == "Walk" then
					moveTo(function()
						return machine.Position
					end, 10)
				else
					root.CFrame = machine.CFrame * CFrame.new(0, 3, -8)
					task.wait(0.5)
				end
				return
			end
			-- a different fighter already inside: take it out first, then start ours
			if job.action == "Start" and Incub.current() and Incub.current() ~= job.id then
				Incub.status = "Taking the current fighter out first"
				Bridge:FireServer("General", "Incubator", "Withdraw")
				waitData(function()
					return Incub.current() == nil
				end)
				task.wait(1.5)
				return
			end
			if job.action == "Start" then
				Incub.status = "Putting the fighter in"
				Bridge:FireServer("General", "Incubator", "Start", job.id)
			else
				Incub.status = "Taking the fighter out"
				Bridge:FireServer("General", "Incubator", "Withdraw")
			end
			if waitData(Incub.done) then
				Incub.status = job.action == "Start" and "Fighter is incubating" or "Fighter taken out"
				Incub.job = nil
				exit()
				return
			end
			Incub.fails += 1
			Incub.status = "No answer from server (" .. Incub.fails .. "/3)"
			if Incub.fails >= 3 then
				Incub.status = "Refused by server"
				Incub.job = nil
				exit()
				return
			end
			task.wait(1.5) -- the server ignores a second request sent too soon
		end,
		exit = exit,
	})
end

-- Template for a future mode (not registered; fill in once the mode is reverse-engineered):
-- registerMode({
-- 	name = "Tower", priority = 2,
-- 	enabled = function() return S.autoTower end,
-- 	isInside = function() <Maps[Data.Map].Gamemode == "Tower"> end,
-- 	isAvailable = function() <can we start/rejoin it right now? (own key, cooldown, schedule)> end,
-- 	join = function() <portal/prompt + Bridge ("Gamemodes","Tower","Join"...)>; return waitUntil(isInside, 10) end,
-- 	step = function() <one tick: fight, buttons, auto leave> end,
-- 	exit = function() <observed leave path> end,
-- 	status = function() return "Tower ready" end,
-- })

local function setAutoTrial(on)
	S.autoTrial = on
	ensureScheduler()
end

------------------------------------------------------------------------------
-- Teams (hub-side): save the equipped fighters under a name, re-equip them per mode
-- Remotes (measured on 712): ("General","Shadows","Unequip", guid) ~0.12 s, ("General","Shadows","Equip", guid) ~0.07 s
------------------------------------------------------------------------------

local Teams = { status = "Idle" } -- one top-level local: the script is at the 200-locals limit
do
local TEAM_MODES = { "Farm", "Summon", "Trial", "Quest" }

local function equippedIds()
	local ids = {}
	for id, on in pairs((Core.Data and Core.Data.Shadows_Equipped) or {}) do
		if on then
			table.insert(ids, id)
		end
	end
	table.sort(ids)
	return ids
end

local function findTeam(name)
	for i, t in ipairs(S.teams) do
		if t.name == name then
			return t, i
		end
	end
	return nil
end

local function createTeam(name)
	name = tostring(name or ""):gsub("^%s+", ""):gsub("%s+$", "")
	local ids = equippedIds()
	if name == "" or #ids == 0 then
		return false, name == "" and "Type a name" or "No fighter equipped"
	end
	local t = findTeam(name)
	if t then
		t.ids = ids -- same name: overwrite with what is equipped now
	else
		table.insert(S.teams, { name = name, ids = ids })
	end
	return true
end

local function deleteTeam(name)
	local _, i = findTeam(name)
	if i then
		table.remove(S.teams, i)
	end
	for _, m in ipairs(TEAM_MODES) do
		local cfg = S.modeTeams[m]
		if cfg then
			if cfg.base2 == name then
				cfg.base2 = nil
			end
			if cfg.base == name then
				cfg.base = nil
			end
			if cfg.switch == name then
				cfg.switch = nil
			end
		end
	end
end

-- a fighter in the incubator cannot be equipped (server: "This fighter is in the incubator"), so
-- teams skip it instead of retrying the equip forever
local function incubatedId()
	local inc = Core.Data and Core.Data.Incubator
	return type(inc) == "table" and inc.Id or nil
end

local function teamIsEquipped(team)
	local eq = (Core.Data and Core.Data.Shadows_Equipped) or {}
	local owned = (Core.Data and Core.Data.Shadows) or {}
	local inc = incubatedId()
	local want, n = {}, 0
	for _, id in ipairs(team.ids) do
		if owned[id] and id ~= inc then
			want[id] = true
			n += 1
			if not eq[id] then
				return false
			end
		end
	end
	if n == 0 then
		return true -- every member sold or incubating: nothing to equip, leave the current team alone
	end
	for id, on in pairs(eq) do
		if on and not want[id] then
			return false
		end
	end
	return true
end

-- unequip what is not in the team first (frees slots), then equip the rest; fighters sold since
-- the team was saved are skipped
local applying = false
local function applyTeam(team)
	if applying or not team or teamIsEquipped(team) then
		return
	end
	applying = true
	local owned = (Core.Data and Core.Data.Shadows) or {}
	local inc = incubatedId()
	local want = {}
	for _, id in ipairs(team.ids) do
		if owned[id] and id ~= inc then
			want[id] = true
		end
	end
	for id, on in pairs((Core.Data and Core.Data.Shadows_Equipped) or {}) do
		if on and not want[id] then
			Bridge:FireServer("General", "Shadows", "Unequip", id)
		end
	end
	task.wait(0.2)
	local eq = (Core.Data and Core.Data.Shadows_Equipped) or {}
	for id in pairs(want) do
		if not eq[id] then
			Bridge:FireServer("General", "Shadows", "Equip", id)
		end
	end
	local t0 = os.clock()
	repeat
		task.wait(0.05)
	until teamIsEquipped(team) or os.clock() - t0 > 2
	applying = false
end

-- which mode's team applies right now (Passive rolls do not swap teams)
local function activeTeamMode()
	local o = S.modeOverride
	if (S._inRaid and S._inRaid()) or o == "Raid" then
		return "Raid"
	elseif inTrial() or o == "Trial" then
		return "Trial"
	elseif o == "Quest" then
		return "Quest"
	elseif o == "SecretQuest" then
		local qCfg = S.modeTeams and S.modeTeams.Quest
		if qCfg and (qCfg.base or qCfg.switch) then
			return "Quest"
		end
		return "Farm"
	elseif o then
		return nil
	end
	if S.farm or S.autoStar then
		return farmKind
	end
	return nil
end

local function activeCombatTarget()
	local t = S.target
	if typeof(t) == "Instance" and t.Parent and not isDead(t) then
		return t
	end
	for _, shadow in ipairs(getMyShadows()) do
		local v = shadow:FindFirstChild("Target_Enemy")
		if v and typeof(v.Value) == "Instance" and v.Value.Parent and not isDead(v.Value) then
			return v.Value
		end
	end
	return nil
end

local function targetHpPct()
	local t = activeCombatTarget()
	if not t then
		return nil
	end
	local hp, max = tonumber(t:GetAttribute("Health")), tonumber(t:GetAttribute("MaxHealth"))
	if not hp or not max or max <= 0 then
		return nil
	end
	return hp / max * 100
end

-- Rewards (measured on 712): a kill fires Drops/Create with the BASE amount; the coin multiplier is
-- applied by the server when the drop is collected ("General","Drops","Collect", id), with whatever
-- team is equipped then (Muzan: 157,950 in drops -> +252,720 with the Coin team = x1.6). Coins land
-- in Data ~0.5 s after the collect.
-- Switch slider per mode (cfg.pct): 0 = swap when the mob dies, before collecting its drops;
-- 1..99 = swap when the target's HP% <= value; 100 (or unset) = off.
-- In both modes the switch team stays until the coins land (max 3 s), then the base team returns.
-- Trial only (cfg.fromRoom, 0 = every room): the switch is off until the room (Wave attr) reaches it.
local function switchAt(cfg)
	local v = cfg and cfg.pct
	if v == nil then
		return 100
	end
	local from = cfg.fromRoom
	if from and from > 0 then
		local room = trialRoom()
		local wave = room and tonumber(room:GetAttribute("Wave")) or 0
		if wave < from then
			return 100
		end
	end
	return v
end

-- Trial only: the main team ("Choose Team Farm", cfg.base) is replaced by cfg.base2 from room
-- cfg.baseFromRoom on (0 = off). The HP% / on-death switch keeps working on top of whichever main
-- team is active. Outside a Trial there is no room, so this always returns cfg.base.
local function baseTeamFor(cfg)
	local from = cfg and cfg.baseFromRoom
	if cfg and cfg.base2 and from and from > 0 then
		local room = trialRoom()
		local wave = room and tonumber(room:GetAttribute("Wave")) or 0
		if wave >= from then
			return cfg.base2
		end
	end
	return cfg and cfg.base
end

local finishing = nil -- target being finished with the switch team (HP% mode)
local rewardHold = nil -- { team, at, coins }
local deathSwap = nil -- { team, at }: on-death mode, drops wait for the switch team
local raidTrack = { idx = nil, shardKey = nil, before = nil, armed = false, validated = false }
local pendingDrops = {}
local dropOrigins = {} -- [dropId] = info from Drops/Create (so gateCollect knows the exact mob tier/HP)

-- Farm / Quest only: cfg.switchTiers limits the switch team to some mob categories (the enemy's
-- "Difficult" attribute: Easy .. Impossible, Mini Boss, Boss). Empty = every category.
local TIER_MODES = { Farm = true, Quest = true }
local lastTier = nil -- category of the latest live target (fallback when a drop has no origin)
local lastMaxHp = 0 -- MaxHealth of the latest live target (fallback for Trial HP threshold)
local lastTargetInst = nil
local recentDead = {} -- { { pos = Vector3, tier = string, maxHp = number, at = number }, ... }
local function recordDead(e)
	if typeof(e) == "Instance" and e:IsA("BasePart") then
		local maxHp = tonumber(e:GetAttribute("MaxHealth")) or tonumber(e:GetAttribute("Health")) or 0
		local tier = e:GetAttribute("Difficult")
		if tier or maxHp > 0 then
			local now = os.clock()
			table.insert(recentDead, { pos = e.Position, tier = tier, maxHp = maxHp, at = now })
			while #recentDead > 24 do
				table.remove(recentDead, 1)
			end
		end
	end
end
do
	local srv = workspace:FindFirstChild("Server")
	local enemiesRoot = srv and srv:FindFirstChild("Enemies")
	if enemiesRoot then
		table.insert(connections, enemiesRoot.DescendantRemoving:Connect(function(inst)
			if inst:IsA("BasePart") and (inst:GetAttribute("MaxHealth") or inst:GetAttribute("Difficult")) then
				recordDead(inst)
			end
		end))
	end
end
local function tierAllowed(cfg, mode, tier, maxHp)
	if mode == "Trial" and cfg then
		-- "Switch when Max HP >" takes priority over "Switch only on Boss" if both are enabled
		if cfg.hpAboveOn then
			local minHp = tonumber(cfg.hpAbove) or 0
			if minHp > 0 then
				return (tonumber(maxHp) or 0) > minHp
			end
			return true
		end
		if cfg.bossOnly then
			return tier == "Boss"
		end
	end
	local set = TIER_MODES[mode] and cfg.switchTiers
	if type(set) ~= "table" or next(set) == nil then
		return true
	end
	return tier ~= nil and set[tier] == true
end
local function targetTier()
	local t = activeCombatTarget()
	if t then
		return t:GetAttribute("Difficult"), tonumber(t:GetAttribute("MaxHealth")) or tonumber(t:GetAttribute("Health")) or 0
	end
	return nil, 0
end
-- category + MaxHealth of the mob that dropped:
-- 1) nearest DEAD enemy part still in folder within 25 studs of Origin (never match a live bystander mob!)
-- 2) nearest recently-dead enemy (captured via DescendantRemoving / death transition) within 25 studs
-- 3) fallback to lastTier / lastMaxHp
local function dropTier(info)
	local origin = type(info) == "table" and info.Origin
	local pos = typeof(origin) == "Vector3" and origin or typeof(origin) == "CFrame" and origin.Position or nil
	local now = os.clock()
	if pos then
		local best, bestHp, bestD = nil, 0, 25
		local folder = getEnemiesFolder()
		if folder then
			for _, e in ipairs(folder:GetChildren()) do
				if e:IsA("BasePart") and isDead(e) and (e:GetAttribute("Difficult") or e:GetAttribute("MaxHealth")) then
					local d = (e.Position - pos).Magnitude
					if d < bestD then
						best = e:GetAttribute("Difficult")
						bestHp = tonumber(e:GetAttribute("MaxHealth")) or tonumber(e:GetAttribute("Health")) or 0
						bestD = d
					end
				end
			end
		end
		for i = #recentDead, 1, -1 do
			local rec = recentDead[i]
			if now - rec.at > 4 then
				table.remove(recentDead, i)
			else
				local d = (rec.pos - pos).Magnitude
				if d < bestD then
					best = rec.tier
					bestHp = rec.maxHp
					bestD = d
				end
			end
		end
		if best or bestHp > 0 then
			return best, bestHp
		end
	end
	return lastTier, lastMaxHp
end

function Teams.recordDrop(id, info)
	if type(id) == "string" and info ~= nil then
		dropOrigins[id] = info
	end
end

-- called by the drop collector; true = this module collects the drop itself (after the swap)
function Teams.onDrop(id, info)
	if info == nil and type(id) == "string" then
		info = dropOrigins[id]
	end
	local mode = activeTeamMode()
	local cfg = mode and S.modeTeams[mode]
	local at = cfg and switchAt(cfg) or 100
	local swTeam = (cfg and cfg.switch and at < 100) and findTeam(cfg.switch) or nil
	if not swTeam then
		return false
	end
	local dTier, dMaxHp = dropTier(info)
	if not deathSwap and not tierAllowed(cfg, mode, dTier, dMaxHp) then
		return false -- this category/HP keeps the base team
	end
	-- In HP% mode (1..99), if the switch team is already equipped, no need to hold the drop
	if at > 0 and not deathSwap and teamIsEquipped(swTeam) then
		return false
	end
	if not table.find(pendingDrops, id) then
		table.insert(pendingDrops, id)
	end
	if not deathSwap then
		deathSwap = { team = cfg.switch, at = os.clock() }
	end
	return true
end

-- The game collects on its own too (Drops script, 712): coins fly to you within 40 studs and Collect
-- on arrival; with Low Mode on or a drop > 200 studs away it Collects at once. While an on-death
-- swap is pending those game Collects are held here and sent after the switch team is equipped.
function Teams.gateCollect(id)
	if stopped then
		return false
	end
	if deathSwap then
		if not table.find(pendingDrops, id) then
			table.insert(pendingDrops, id)
		end
		return true
	end
	return Teams.onDrop(id) -- the game's handler may run before ours on the same Create event
end

local function flushDrops()
	for _, id in ipairs(pendingDrops) do
		Bridge:FireServer("General", "Drops", "Collect", id)
		dropOrigins[id] = nil
		S.collected += 1
	end
	table.clear(pendingDrops)
	-- keep dropOrigins bounded so it never leaks memory over long sessions
	local n = 0
	for _ in pairs(dropOrigins) do n += 1 end
	if n > 200 then
		table.clear(dropOrigins)
	end
end

task.spawn(function()
	while not stopped do
		local mode = activeTeamMode()
		local cfg = mode and S.modeTeams[mode]
		if deathSwap then
			-- equip the switch team, then collect what the kill dropped
			local team = findTeam(deathSwap.team)
			if team then
				Teams.status = string.format("%s: %s (mob died, collecting)", mode or "?", team.name)
				applyTeam(team)
			end
			if not team or teamIsEquipped(team) or os.clock() - deathSwap.at > 2 then
				flushDrops()
				rewardHold = team and { team = team.name, at = os.clock(), coins = Core.Data.Coins } or nil
				deathSwap = nil
			end
		elseif mode == "Raid" and cfg and (cfg.base or cfg.reward) then
			local srv = workspace:FindFirstChild("Server")
			local rf = srv and srv:FindFirstChild("Raid")
			local idx = rf and rf:GetAttribute("Index")
			local phase = rf and rf:GetAttribute("Phase") or ""
			local wave = tonumber(rf and rf:GetAttribute("Wave")) or 0
			local waves = tonumber(rf and rf:GetAttribute("Waves")) or 4
			local world = rf and rf:GetAttribute("World")
			local R = Core.Shared and Core.Shared.Raids
			local shardKey = (R and R.Shards and world) and R.Shards[world] or nil
			local inv = (Core.Data and Core.Data.Inventory) or {}
			if idx ~= raidTrack.idx then
				raidTrack.idx = idx
				raidTrack.shardKey = shardKey
				raidTrack.before = shardKey and (tonumber(inv[shardKey]) or 0) or nil
				raidTrack.armed = false
				raidTrack.validated = false
			elseif not raidTrack.shardKey and shardKey then
				raidTrack.shardKey = shardKey
				raidTrack.before = tonumber(inv[shardKey]) or 0
			end
			-- Find the Raid Boss inside the active Raid folder
			local boss, bossPct = nil, nil
			local folder = getEnemiesFolder()
			if folder then
				for _, e in ipairs(folder:GetChildren()) do
					if e:GetAttribute("RaidBoss") then
						boss = e
						local hp = tonumber(e:GetAttribute("Health")) or 0
						local maxHp = tonumber(e:GetAttribute("MaxHealth")) or 0
						if maxHp > 0 then
							bossPct = (hp / maxHp) * 100
						end
						break
					end
				end
			end
			-- Arm the Reward team on the final phase (Wave >= Waves, Shield down, Boss HP <= 10%) or Finished
			if cfg.reward then
				if phase == "Finished" or (boss and boss:GetAttribute("Shield") ~= true and wave >= waves and bossPct and bossPct <= 10) then
					raidTrack.armed = true
				end
			end
			local wantName = (raidTrack.armed and cfg.reward) or cfg.base
			local team = wantName and findTeam(wantName)
			if raidTrack.armed and team then
				S._raidSwapping = not teamIsEquipped(team)
			else
				S._raidSwapping = false
			end
			if team then
				Teams.status = string.format("Raid: %s%s", team.name, raidTrack.armed and " (REWARD <=10%)" or (bossPct and string.format(" (boss %d%%)", math.floor(bossPct)) or ""))
				applyTeam(team)
				if raidTrack.armed and teamIsEquipped(team) then
					S._raidSwapping = false
				end
			else
				Teams.status = "Raid: no team set"
			end
			-- Validate shard gain when Raid finishes
			if phase == "Finished" and not raidTrack.validated and raidTrack.shardKey and raidTrack.before ~= nil then
				local cur = tonumber(inv[raidTrack.shardKey]) or raidTrack.before
				if cur > raidTrack.before then
					raidTrack.validated = true
					S.raidLastReward = string.format("+%d %s (%s)", cur - raidTrack.before, tostring(raidTrack.shardKey), team and team.name or "?")
				end
			end
		elseif cfg and (cfg.base or cfg.base2 or cfg.switch) then
			S._raidSwapping = false
			local pct = targetHpPct()
			local at = switchAt(cfg)
			local wantName = baseTeamFor(cfg)
			local holding = false
			local tier, maxHp = targetTier()
			if pct then
				lastTier = tier
				lastMaxHp = maxHp
			end
			local curTarget = activeCombatTarget()
			if lastTargetInst and lastTargetInst ~= curTarget and (not lastTargetInst.Parent or isDead(lastTargetInst)) then
				recordDead(lastTargetInst)
			end
			if curTarget then
				lastTargetInst = curTarget
			end
			if cfg.switch and at > 0 and at < 100 and pct and pct <= at and tierAllowed(cfg, mode, tier, maxHp) then
				wantName = cfg.switch
				finishing = curTarget
			end
			if finishing and isDead(finishing) then
				rewardHold = { team = cfg.switch, at = os.clock(), coins = Core.Data.Coins }
				finishing = nil
			elseif finishing and curTarget and finishing ~= curTarget then
				finishing = nil
			end
			if rewardHold then
				local landed = Core.Data.Coins ~= rewardHold.coins
				if landed and not rewardHold.landedAt then
					rewardHold.landedAt = os.clock()
				end
				local maxHold = mode == "Trial" and 0.8 or 3.0
				if (rewardHold.landedAt and os.clock() - rewardHold.landedAt > 0.15) or os.clock() - rewardHold.at > maxHold or not rewardHold.team then
					rewardHold = nil
				else
					wantName = rewardHold.team
					holding = true
				end
			end
			local team = wantName and findTeam(wantName)
			if team then
				Teams.status = string.format("%s: %s%s", mode, team.name, holding and " (waiting for the reward)" or pct and string.format(" (target %d%%)", math.floor(pct)) or "")
				applyTeam(team)
			else
				Teams.status = mode .. ": no team set"
			end
		else
			S._raidSwapping = false
			Teams.status = mode and (mode .. ": no team set") or "Idle"
		end
		task.wait(deathSwap and 0.03 or 0.1)
	end
end)
Teams.equippedIds, Teams.findTeam, Teams.createTeam, Teams.deleteTeam = equippedIds, findTeam, createTeam, deleteTeam
Teams.teamIsEquipped, Teams.applyTeam = teamIsEquipped, applyTeam
end

-- One namecall hook for the whole session (reloads only swap the gate function): game scripts'
-- ("General","Drops","Collect", id) is held while an on-death team swap is pending. Hub calls
-- (checkcaller) always pass.
if hookmetamethod and getnamecallmethod and checkcaller and newcclosure and not getgenv().EPHS_CollectHook then
	getgenv().EPHS_CollectHook = true
	local old
	old = hookmetamethod(game, "__namecall", newcclosure(function(self, ...)
		if not checkcaller() and getnamecallmethod() == "FireServer" then
			local gate = getgenv().EPHS_CollectGate
			if gate then
				local a, b, c, d = ...
				if a == "General" and b == "Drops" and c == "Collect" then
					local ok, held = pcall(gate, self, d)
					if ok and held then
						return nil
					end
				end
			end
		end
		return old(self, ...)
	end))
end
getgenv().EPHS_CollectGate = function(remote, id)
	return remote == Bridge and type(id) == "string" and Teams.gateCollect(id)
end

-- Wrap Core.Bridge.FireServer directly too (Core.Bridge is a Lua table wrapper used by Drops script,
-- so __namecall on the raw RemoteEvent may not see the unbatched arguments before Drops collects!)
if type(Core.Bridge) == "table" and type(Core.Bridge.FireServer) == "function" then
	local origBridgeFire = genv.EPHS_OrigCoreBridgeFire or Core.Bridge.FireServer
	genv.EPHS_OrigCoreBridgeFire = origBridgeFire
	Core.Bridge.FireServer = function(self, a, b, c, d, ...)
		if not stopped and a == "General" and b == "Drops" and c == "Collect" and type(d) == "string" then
			local ok, held = pcall(Teams.gateCollect, d)
			if ok and held then
				return nil
			end
		end
		return origBridgeFire(self, a, b, c, d, ...)
	end
	table.insert(connections, {
		Disconnect = function()
			if Core.Bridge.FireServer ~= origBridgeFire then
				Core.Bridge.FireServer = origBridgeFire
			end
		end,
	})
end

------------------------------------------------------------------------------
-- Drops / Stars / Anti-AFK
------------------------------------------------------------------------------

-- Inbound: Bridge.OnClientEvent("General", "Drops", "Create", id, { Type, Amount, Origin })
table.insert(connections, Bridge.OnClientEvent:Connect(function(category, module, action, id, info)
	if category == "General" and module == "Drops" and action == "Create" and type(id) == "string" then
		Teams.recordDrop(id, info)
		if S.autoCollect or (S.autoStar and S.starAttack) or S.modeOverride then
			if Teams.onDrop(id, info) then
				return -- on-death / HP% team swap: collected right after the switch team is equipped
			end
			task.delay(0.15, function()
				if (S.autoCollect or (S.autoStar and S.starAttack) or S.modeOverride) and not stopped then
					Bridge:FireServer("General", "Drops", "Collect", id)
					S.collected += 1
				end
			end)
		end
	end
end))

local lastStar = 0
local function starStep(now)
	if not S.autoStar or LocalPlayer:GetAttribute("Star_Opening") then
		return
	end
	if starDistance() > CONFIG.StarRadius then
		return -- the server only opens near the Star; the controller is walking us there
	end
	if Core.Auto_Summon then
		return -- the game's own auto summon is on
	end
	local action = starOpenAction(Core.Data.Map)
	if not action then
		return -- would only get "[STARS] You don't have enough coins" back
	end
	-- fastest the server accepts (measured on 712): one open per 5.05 / StarSpeed s (~4.6 s at 1.11);
	-- firing earlier is refused, so wait that long (+0.15 s margin) and for the opening animation to end
	local ok, speed = pcall(function()
		return Core.Shared.Boosts:StarSpeed(Core.Data, Core.Data.Map)
	end)
	local interval = 5.05 / math.max(ok and tonumber(speed) or 1, 1) + 0.15
	if now - lastStar < interval then
		return
	end
	lastStar = now
	Bridge:FireServer("General", "Stars", action)
	S.starsSent += 1
end

table.insert(connections, LocalPlayer.Idled:Connect(function()
	if S.antiAfk then
		VirtualUser:CaptureController()
		VirtualUser:ClickButton2(Vector2.new())
	end
end))

-- The game's own "Anti Afk" setting (WolfCore_Client.AntiAfk, 712) counts seconds without input in an
-- upvalue of its 1 s loop (line 345) and teleports us back into the place (Auto Rejoin) at 900 s, which
-- wipes the executor. Parked at the Star we never move, so reset that counter every 10 s.
-- Second layer: the idle rejoin always goes through the module's t.Reconnect (from Refresh and from
-- Player.Idled), so while antiAfk is on that call is swallowed. A real disconnect does not use it
-- (NetworkClient.ChildRemoved teleports directly), so the game's reconnect after a drop still works.
task.spawn(function()
	local module = LocalPlayer.PlayerScripts:FindFirstChild("WolfCore_Client")
	module = module and module:FindFirstChild("AntiAfk")
	local modTable
	if module then
		local ok, t = pcall(require, module)
		if ok and type(t) == "table" and type(t.Reconnect) == "function" then
			modTable = t
		end
	end
	if modTable then
		local original = modTable.Reconnect
		modTable.Reconnect = function(...)
			if S.antiAfk and not stopped then
				return
			end
			return original(...)
		end
		table.insert(connections, {
			Disconnect = function()
				if modTable.Reconnect ~= original then
					modTable.Reconnect = original
				end
			end,
		})
	end
	local loopFn
	local function findLoop()
		if not (getgc and getfenv and debug.getupvalues and module) then
			return nil
		end
		for _, f in ipairs(getgc()) do
			if type(f) == "function" and islclosure(f) and debug.info(f, "l") == 345 then
				local ok, env = pcall(getfenv, f)
				if ok and env and rawget(env, "script") == module then
					return f
				end
			end
		end
		return nil
	end
	local disabledIdled = {}
	local function syncIdledHooks()
		if not (getconnections and module) then
			return
		end
		if S.antiAfk and not stopped then
			local okC, conns = pcall(getconnections, LocalPlayer.Idled)
			if okC and type(conns) == "table" then
				for _, c in ipairs(conns) do
					if c.Enabled and c.Function then
						local okE, env = pcall(getfenv, c.Function)
						if okE and env and rawget(env, "script") == module then
							pcall(function() c:Disable() end)
							disabledIdled[c] = true
						end
					end
				end
			end
		else
			for c in pairs(disabledIdled) do
				pcall(function() c:Enable() end)
			end
			table.clear(disabledIdled)
		end
	end
	table.insert(connections, {
		Disconnect = function()
			for c in pairs(disabledIdled) do
				pcall(function() c:Enable() end)
			end
			table.clear(disabledIdled)
		end,
	})
	while not stopped do
		syncIdledHooks()
		if S.antiAfk then
			loopFn = loopFn or findLoop()
			if loopFn then
				local ok, v = pcall(debug.getupvalue, loopFn, 2)
				if ok and type(v) == "number" and v > 0 then
					pcall(debug.setupvalue, loopFn, 2, 0)
				end
			end
		end
		task.wait(10)
	end
end)

-- Remote Star (712, measured): the server only accepts ("General","Stars","Multi") within ~16-30 studs
-- of the world's Star (16 ok, 30 refused) and has a fixed cooldown (~4.6 s = 5.05 / StarSpeed).
-- A CFrame blink is accepted: jump next to the Star, fire, jump back (0.15 s at the Star was enough,
-- 3/3 opens). So from anywhere in the same world we blink once per cooldown and return to the spot.
task.spawn(function()
	local lastTry = 0
	while not stopped do
		if (S.remoteStar or farmOverStar()) and S.modeOverride ~= "Passive" and os.clock() - lastTry >= 4.7 then
			local map = Core.Data and Core.Data.Map
			local mapDef = map and Core.Shared.Maps[map]
			local part, root = getStarPart(), getRoot()
			local action = starOpenAction(map)
			if action and part and root and not (type(mapDef) == "table" and mapDef.Gamemode) then
				lastTry = os.clock()
				if (part.Position - root.Position).Magnitude <= 14 then
					Bridge:FireServer("General", "Stars", action)
				else
					local back = root.CFrame
					root.CFrame = part.CFrame + Vector3.new(8, 2, 0)
					task.wait(0.2)
					Bridge:FireServer("General", "Stars", action)
					task.wait(0.15)
					if root.Parent then
						root.CFrame = back
					end
				end
				S.starsSent += 1
			end
		end
		task.wait(0.25)
	end
end)

-- Shadow attack boost (712, measured): each shadow's damage is driven by the client
-- (Attack_Loop fires ("Shadows","Attack","Do_Damage", id) every SPA seconds, only when the shadow is
-- within ~11 studs of its target, and stops sending while its ult plays). Sending it for every shadow
-- that has a target, every 0.1 s, gave +20..45% damage and faster ult charge in tests.
task.spawn(function()
	while not stopped do
		if S.shadowBoost and not S._raidSwapping then
			local server = workspace:FindFirstChild("Server")
			local root = server and server:FindFirstChild("Shadows")
			local mine = root and root:FindFirstChild(tostring(LocalPlayer.UserId))
			if mine then
				for _, shadow in ipairs(mine:GetChildren()) do
					local t = shadow:FindFirstChild("Target_Enemy")
					if t and t.Value then
						Bridge:FireServer("Shadows", "Attack", "Do_Damage", shadow.Name)
					end
				end
			end
		end
		task.wait(0.1)
	end
end)

------------------------------------------------------------------------------
-- UI kit (REDLINE theme: black/red panel, neon border, corner brackets, [NN] section tags)
------------------------------------------------------------------------------

local T = CONFIG.Theme
local guiParent = (gethui and gethui()) or game:GetService("CoreGui")
local gui = Instance.new("ScreenGui")
gui.Name = "EPHS_Hub"
gui.ResetOnSpawn = false
gui.ZIndexBehavior = Enum.ZIndexBehavior.Sibling
gui.IgnoreGuiInset = true

local function make(class, props, children)
	local inst = Instance.new(class)
	for k, v in pairs(props or {}) do
		inst[k] = v
	end
	for _, c in ipairs(children or {}) do
		c.Parent = inst
	end
	return inst
end

local function corner(r)
	return make("UICorner", { CornerRadius = UDim.new(0, r or 4) })
end

local function stroke(color, thickness, transparency)
	return make("UIStroke", {
		Color = color or T.Stroke,
		Thickness = thickness or 1,
		Transparency = transparency or 0,
		ApplyStrokeMode = Enum.ApplyStrokeMode.Border,
	})
end

local WIDTH, HEIGHT, SIDEBAR = 640, 430, 160

-- outer holder so brackets and glow can sit outside the panel
local holder = make("Frame", {
	Name = "Main",
	Size = UDim2.fromOffset(WIDTH, HEIGHT),
	Position = UDim2.new(0.5, -WIDTH / 2, 0.5, -HEIGHT / 2),
	BackgroundTransparency = 1,
	Parent = gui,
})
local main = holder

-- neon glow: stacked strokes fading outwards
for i, t in ipairs({ 0.55, 0.72, 0.85 }) do
	make("Frame", {
		Size = UDim2.new(1, i * 6, 1, i * 6),
		Position = UDim2.fromOffset(-i * 3, -i * 3),
		BackgroundTransparency = 1,
		ZIndex = 0,
		Parent = holder,
	}, { corner(10 + i * 2), stroke(T.Accent, 2, t) })
end

local panel = make("Frame", {
	Name = "Panel",
	Size = UDim2.fromScale(1, 1),
	BackgroundColor3 = T.Bg,
	BorderSizePixel = 0,
	ZIndex = 1,
	Parent = holder,
}, { corner(10), stroke(T.Accent, 2, 0) })

-- corner brackets just outside the frame
local function bracket(ax, ay)
	local size, thick, gap = 16, 2, 14
	local x = ax == 0 and -gap or WIDTH + gap - size
	local y = ay == 0 and -gap or HEIGHT + gap - size
	local f = make("Frame", { Size = UDim2.fromOffset(size, size), Position = UDim2.fromOffset(x, y), BackgroundTransparency = 1, Parent = holder })
	make("Frame", { Size = UDim2.fromOffset(size, thick), Position = UDim2.fromOffset(0, ay == 0 and 0 or size - thick), BackgroundColor3 = T.AccentDim, BorderSizePixel = 0, Parent = f })
	make("Frame", { Size = UDim2.fromOffset(thick, size), Position = UDim2.fromOffset(ax == 0 and 0 or size - thick, 0), BackgroundColor3 = T.AccentDim, BorderSizePixel = 0, Parent = f })
end
bracket(0, 0)
bracket(1, 0)
bracket(0, 1)
bracket(1, 1)

-- header
local header = make("Frame", { Size = UDim2.new(1, 0, 0, 48), BackgroundTransparency = 1, ZIndex = 2, Parent = panel })
make("Frame", { Size = UDim2.fromOffset(9, 9), Position = UDim2.new(0, 18, 0.5, -4), BackgroundColor3 = T.Accent, BorderSizePixel = 0, ZIndex = 2, Parent = header })
-- title centred on the header, dark outline + an accent bar on each side for emphasis
local titleLabel = make("TextLabel", {
	Size = UDim2.new(1, 0, 1, 0),
	Position = UDim2.fromOffset(0, 0),
	BackgroundTransparency = 1,
	Font = Enum.Font.GothamBold,
	TextSize = 17,
	TextXAlignment = Enum.TextXAlignment.Center,
	TextColor3 = T.Accent,
	Text = "Player Gang  |  Anime Combat",
	ZIndex = 2,
	Parent = header,
}, { make("UIStroke", { Color = Color3.new(0, 0, 0), Thickness = 1.5, Transparency = 0.15 }) })
local titleBars = {
	make("Frame", { Size = UDim2.fromOffset(26, 2), AnchorPoint = Vector2.new(1, 0.5), BackgroundColor3 = T.Accent, BorderSizePixel = 0, ZIndex = 2, Parent = header }),
	make("Frame", { Size = UDim2.fromOffset(26, 2), AnchorPoint = Vector2.new(0, 0.5), BackgroundColor3 = T.Accent, BorderSizePixel = 0, ZIndex = 2, Parent = header }),
}
local function placeTitleBars()
	local half = titleLabel.TextBounds.X / 2 + 12
	titleBars[1].Position = UDim2.new(0.5, -half, 0.5, 0)
	titleBars[2].Position = UDim2.new(0.5, half, 0.5, 0)
end
placeTitleBars()
table.insert(connections, titleLabel:GetPropertyChangedSignal("TextBounds"):Connect(placeTitleBars))
local badge = make("TextLabel", {
	Size = UDim2.fromOffset(104, 22),
	Position = UDim2.new(0, 34, 0.5, -11),
	BackgroundColor3 = T.Tint,
	Font = Enum.Font.GothamBold,
	TextSize = 12,
	TextColor3 = T.Accent,
	Text = "● SYS: IDLE",
	ZIndex = 2,
	Parent = header,
}, { corner(4), stroke(T.Accent, 1, 0.2) })
make("Frame", { Size = UDim2.new(1, 0, 0, 1), Position = UDim2.new(0, 0, 1, 0), BackgroundColor3 = T.Stroke, BorderSizePixel = 0, ZIndex = 2, Parent = header })
-- angled accent strip on the top edge, like the reference
make("Frame", { Size = UDim2.fromOffset(120, 3), Position = UDim2.new(1, -230, 0, -1), BackgroundColor3 = T.Accent, BorderSizePixel = 0, ZIndex = 3, Parent = panel })
make("Frame", { Size = UDim2.fromOffset(90, 3), Position = UDim2.new(0, 190, 1, -2), BackgroundColor3 = T.AccentDim, BorderSizePixel = 0, ZIndex = 3, Parent = panel })

local function headerButton(text, x)
	return make("TextButton", {
		Size = UDim2.fromOffset(28, 28),
		Position = UDim2.new(1, x, 0.5, -14),
		BackgroundTransparency = 1,
		AutoButtonColor = false,
		Font = Enum.Font.GothamBold,
		TextSize = 17,
		TextColor3 = T.Accent,
		Text = text,
		ZIndex = 2,
		Parent = header,
	})
end
local closeBtn = headerButton("_", -76)
local unloadBtn = headerButton("X", -42)

-- drag
do
	local dragging, dragStart, startPos
	table.insert(connections, header.InputBegan:Connect(function(input)
		if input.UserInputType == Enum.UserInputType.MouseButton1 then
			dragging, dragStart, startPos = true, input.Position, holder.Position
		end
	end))
	table.insert(connections, UserInputService.InputChanged:Connect(function(input)
		if dragging and input.UserInputType == Enum.UserInputType.MouseMovement then
			local d = input.Position - dragStart
			holder.Position = UDim2.new(startPos.X.Scale, startPos.X.Offset + d.X, startPos.Y.Scale, startPos.Y.Offset + d.Y)
		end
	end))
	table.insert(connections, UserInputService.InputEnded:Connect(function(input)
		if input.UserInputType == Enum.UserInputType.MouseButton1 then
			dragging = false
		end
	end))
end

-- sidebar
local sidebarBg = make("Frame", {
	Size = UDim2.new(0, SIDEBAR, 1, -50),
	Position = UDim2.fromOffset(0, 49),
	BackgroundColor3 = T.Sidebar,
	BorderSizePixel = 0,
	ZIndex = 2,
	Parent = panel,
}, { make("UICorner", { CornerRadius = UDim.new(0, 10) }) })
-- square off the top/right corners of the rounded sidebar
make("Frame", { Size = UDim2.new(0, 12, 1, 0), Position = UDim2.new(1, -12, 0, 0), BackgroundColor3 = T.Sidebar, BorderSizePixel = 0, ZIndex = 2, Parent = sidebarBg })
make("Frame", { Size = UDim2.new(1, 0, 0, 12), BackgroundColor3 = T.Sidebar, BorderSizePixel = 0, ZIndex = 2, Parent = sidebarBg })
make("Frame", { Size = UDim2.new(0, 1, 1, 0), Position = UDim2.new(1, 0, 0, 0), BackgroundColor3 = T.Stroke, BorderSizePixel = 0, ZIndex = 3, Parent = sidebarBg })

-- tab list scrolls when the tabs don't fit above the version footer (8+ tabs)
local sidebar = make("ScrollingFrame", {
	Size = UDim2.new(1, 0, 1, -50),
	BackgroundTransparency = 1,
	BorderSizePixel = 0,
	ScrollBarThickness = 2,
	ScrollBarImageColor3 = T.Accent,
	ScrollingDirection = Enum.ScrollingDirection.Y,
	VerticalScrollBarInset = Enum.ScrollBarInset.ScrollBar,
	CanvasSize = UDim2.new(),
	AutomaticCanvasSize = Enum.AutomaticSize.Y,
	ZIndex = 3,
	Parent = sidebarBg,
}, {
	make("UIListLayout", { Padding = UDim.new(0, 6), SortOrder = Enum.SortOrder.LayoutOrder }),
	make("UIPadding", { PaddingTop = UDim.new(0, 16), PaddingBottom = UDim.new(0, 8) }),
})
make("Frame", { Size = UDim2.new(1, -30, 0, 1), Position = UDim2.new(0, 15, 1, -42), BackgroundColor3 = T.Stroke, BorderSizePixel = 0, ZIndex = 3, Parent = sidebarBg })
make("TextLabel", {
	Size = UDim2.new(1, 0, 0, 36),
	Position = UDim2.new(0, 0, 1, -38),
	BackgroundTransparency = 1,
	Font = Enum.Font.GothamMedium,
	TextSize = 12,
	TextColor3 = T.Dim,
	Text = string.format("v%d // REDLINE", game.PlaceVersion),
	ZIndex = 3,
	Parent = sidebarBg,
})

local pagesHolder = make("Frame", {
	Size = UDim2.new(1, -SIDEBAR - 24, 1, -50 - 32),
	Position = UDim2.fromOffset(SIDEBAR + 16, 50),
	BackgroundTransparency = 1,
	ClipsDescendants = true,
	ZIndex = 2,
	Parent = panel,
})

local statusBar = make("TextLabel", {
	Size = UDim2.new(1, -SIDEBAR - 32, 0, 26),
	Position = UDim2.new(0, SIDEBAR + 16, 1, -30),
	BackgroundTransparency = 1,
	Font = Enum.Font.Code,
	TextSize = 12,
	TextXAlignment = Enum.TextXAlignment.Left,
	TextColor3 = T.Dim,
	TextTruncate = Enum.TextTruncate.AtEnd,
	RichText = true,
	Text = "",
	ZIndex = 2,
	Parent = panel,
})
make("Frame", { Size = UDim2.new(1, -SIDEBAR - 32, 0, 1), Position = UDim2.new(0, SIDEBAR + 16, 1, -32), BackgroundColor3 = T.Stroke, BorderSizePixel = 0, ZIndex = 2, Parent = panel })

local pages, tabButtons = {}, {}
local function selectPage(name)
	for n, p in pairs(pages) do
		p.Visible = n == name
	end
	for n, b in pairs(tabButtons) do
		local active = n == name
		b.BackgroundTransparency = active and 0 or 1
		b.Label.TextColor3 = active and T.Text or T.Dim
		b.Bar.Visible = active
		b.Arrow.Visible = active
	end
end

local sectionCounters = {}

local function newPage(name, order)
	local page = make("ScrollingFrame", {
		Name = name,
		Size = UDim2.fromScale(1, 1),
		BackgroundTransparency = 1,
		BorderSizePixel = 0,
		ScrollBarThickness = 2,
		ScrollBarImageColor3 = T.Accent,
		CanvasSize = UDim2.new(),
		AutomaticCanvasSize = Enum.AutomaticSize.Y,
		Visible = false,
		ZIndex = 2,
		Parent = pagesHolder,
	}, {
		make("UIListLayout", { Padding = UDim.new(0, 6), SortOrder = Enum.SortOrder.LayoutOrder }),
		make("UIPadding", { PaddingTop = UDim.new(0, 14), PaddingLeft = UDim.new(0, 3), PaddingRight = UDim.new(0, 10), PaddingBottom = UDim.new(0, 10) }),
	})
	pages[name] = page
	sectionCounters[page] = 0
	local btn = make("TextButton", {
		Size = UDim2.new(1, 0, 0, 38),
		BackgroundColor3 = T.Tint,
		BackgroundTransparency = 1,
		AutoButtonColor = false,
		Text = "",
		LayoutOrder = order,
		ZIndex = 3,
		Parent = sidebar,
	})
	make("TextLabel", {
		Name = "Label",
		Size = UDim2.new(1, -28, 1, 0),
		Position = UDim2.fromOffset(22, 0),
		BackgroundTransparency = 1,
		Font = Enum.Font.GothamMedium,
		TextSize = 14,
		TextXAlignment = Enum.TextXAlignment.Left,
		TextColor3 = T.Dim,
		Text = string.upper(name),
		ZIndex = 4,
		Parent = btn,
	})
	make("Frame", { Name = "Bar", Size = UDim2.new(0, 3, 1, 0), BackgroundColor3 = T.Accent, BorderSizePixel = 0, Visible = false, ZIndex = 4, Parent = btn })
	make("TextLabel", {
		Name = "Arrow",
		Size = UDim2.fromOffset(12, 38),
		Position = UDim2.new(1, -8, 0, 0),
		BackgroundTransparency = 1,
		Font = Enum.Font.GothamBold,
		TextSize = 15,
		TextColor3 = T.Accent,
		Text = "◀",
		Visible = false,
		ZIndex = 4,
		Parent = btn,
	})
	tabButtons[name] = btn
	table.insert(connections, btn.MouseButton1Click:Connect(function()
		selectPage(name)
	end))
	return page
end

local orderCounter = 0
local function nextOrder()
	orderCounter += 1
	return orderCounter
end

-- "[01] TITLE ─────────"
-- Section title: left-aligned [NN] NAME pill with an accent border and an accent line to its right.
-- Every section gets 18 px of extra space above it (UIPadding on its row) so sections read as
-- separate blocks; once the page is built (after any reorder, e.g. Misc), the topmost section's gap
-- is removed. The text keeps the '<font>[NN]</font> NAME' format: the Misc reorder matches it.
local function section(page, text)
	sectionCounters[page] = (sectionCounters[page] or 0) + 1
	local GAP = 18
	local r = make("Frame", {
		Size = UDim2.new(1, 0, 0, 38 + GAP),
		BackgroundTransparency = 1,
		LayoutOrder = nextOrder(),
		ZIndex = 2,
		Parent = page,
	}, { make("UIPadding", { Name = "Gap", PaddingTop = UDim.new(0, GAP) }) })
	r:SetAttribute("EPHS_Section", true)
	local tag = make("TextLabel", {
		Size = UDim2.fromOffset(0, 32),
		Position = UDim2.fromOffset(0, 3),
		AutomaticSize = Enum.AutomaticSize.X,
		BackgroundColor3 = T.Tint,
		Font = Enum.Font.GothamBold,
		TextSize = 18,
		TextColor3 = T.Text,
		RichText = true,
		Text = string.format('<font color="#FF2A3D">[%02d]</font> %s', sectionCounters[page], string.upper(text)),
		ZIndex = 3,
		Parent = r,
	}, {
		corner(4),
		make("UIStroke", { Color = T.Accent, Thickness = 1, Transparency = 0.35, ApplyStrokeMode = Enum.ApplyStrokeMode.Border }),
		make("UIPadding", { PaddingLeft = UDim.new(0, 14), PaddingRight = UDim.new(0, 14) }),
	})
	-- accent line from the right edge of the title to the end of the row
	local line = make("Frame", { Size = UDim2.new(0, 0, 0, 1), Position = UDim2.new(0, 0, 0, 19), BackgroundColor3 = T.Accent, BackgroundTransparency = 0.5, BorderSizePixel = 0, ZIndex = 2, Parent = r })
	local function place()
		local w = tag.AbsoluteSize.X + 12
		line.Position = UDim2.new(0, w, 0, 19)
		line.Size = UDim2.new(1, -w, 0, 1)
	end
	table.insert(connections, tag:GetPropertyChangedSignal("AbsoluteSize"):Connect(place))
	task.defer(place)
	if sectionCounters[page] == 1 then
		-- after the page is built: no extra gap above the topmost section
		task.defer(function()
			local top
			for _, c in ipairs(page:GetChildren()) do
				if c:GetAttribute("EPHS_Section") and (not top or c.LayoutOrder < top.LayoutOrder) then
					top = c
				end
			end
			if top then
				top.Size = UDim2.new(1, 0, 0, 38)
				top.Gap.PaddingTop = UDim.new(0, 0)
			end
		end)
	end
	return tag
end

local function row(page, height)
	return make("Frame", {
		Size = UDim2.new(1, 0, 0, height or 32),
		BackgroundColor3 = T.Field,
		BackgroundTransparency = 1,
		BorderSizePixel = 0,
		LayoutOrder = nextOrder(),
		ZIndex = 2,
		Parent = page,
	}, { corner(4) })
end

local function rowLabel(parent, text, width)
	return make("TextLabel", {
		Size = UDim2.new(width or 0.6, -4, 1, 0),
		Position = UDim2.fromOffset(2, 0),
		BackgroundTransparency = 1,
		Font = Enum.Font.GothamMedium,
		TextSize = 15,
		TextXAlignment = Enum.TextXAlignment.Left,
		TextColor3 = T.Text,
		TextTruncate = Enum.TextTruncate.AtEnd,
		Text = text,
		ZIndex = 3,
		Parent = parent,
	})
end

-- boxed field look (dropdowns, buttons, telemetry)
local function boxify(r)
	r.BackgroundTransparency = 0
	r.BackgroundColor3 = T.Field
	local s = stroke(T.Stroke, 1, 0)
	s.Parent = r
	return s
end

local refreshers = {}

local function toggle(page, text, get, set)
	local r = row(page)
	rowLabel(r, text, 0.8)
	local track = make("Frame", { Size = UDim2.fromOffset(42, 22), Position = UDim2.new(1, -44, 0.5, -11), BackgroundColor3 = T.Off, BorderSizePixel = 0, ZIndex = 3, Parent = r }, { corner(11) })
	local trackStroke = stroke(T.Accent, 1, 1)
	trackStroke.Parent = track
	local knob = make("Frame", { Size = UDim2.fromOffset(16, 16), Position = UDim2.fromOffset(3, 3), BackgroundColor3 = T.KnobOff, BorderSizePixel = 0, ZIndex = 4, Parent = track }, { corner(8) })
	local hit = make("TextButton", { Size = UDim2.fromScale(1, 1), BackgroundTransparency = 1, Text = "", ZIndex = 5, Parent = r })
	local function refresh()
		local on = get()
		track.BackgroundColor3 = on and T.Accent or T.Off
		trackStroke.Transparency = on and 0.4 or 1
		knob.BackgroundColor3 = on and T.KnobOn or T.KnobOff
		knob.Position = on and UDim2.fromOffset(23, 3) or UDim2.fromOffset(3, 3)
	end
	table.insert(connections, hit.MouseButton1Click:Connect(function()
		set(not get())
		refresh()
	end))
	table.insert(refreshers, refresh)
	refresh()
	return r
end

local function button(page, text, callback)
	local r = row(page, 34)
	local s = boxify(r)
	local b = make("TextButton", {
		Size = UDim2.fromScale(1, 1),
		BackgroundTransparency = 1,
		Font = Enum.Font.GothamMedium,
		TextSize = 15,
		TextColor3 = T.Text,
		Text = text,
		ZIndex = 3,
		Parent = r,
	})
	table.insert(connections, b.MouseEnter:Connect(function()
		s.Color = T.Accent
	end))
	table.insert(connections, b.MouseLeave:Connect(function()
		s.Color = T.Stroke
	end))
	table.insert(connections, b.MouseButton1Click:Connect(function()
		local ok, err = pcall(callback)
		if not ok then
			warn("[EPHS Hub] " .. tostring(err))
		end
	end))
	return r, b
end

-- dropdown-looking box "Label: Value  ⌄"; click cycles through options
local function selector(page, text, options, get, set)
	local r = row(page, 34)
	local s = boxify(r)
	local label = make("TextLabel", {
		Size = UDim2.new(1, -40, 1, 0),
		Position = UDim2.fromOffset(12, 0),
		BackgroundTransparency = 1,
		Font = Enum.Font.GothamMedium,
		TextSize = 15,
		TextXAlignment = Enum.TextXAlignment.Left,
		TextColor3 = T.Text,
		RichText = true,
		Text = "",
		ZIndex = 3,
		Parent = r,
	})
	make("TextLabel", {
		Size = UDim2.fromOffset(24, 34),
		Position = UDim2.new(1, -30, 0, 0),
		BackgroundTransparency = 1,
		Font = Enum.Font.GothamBold,
		TextSize = 15,
		TextColor3 = T.Accent,
		Text = "<",
		Rotation = -90,
		ZIndex = 3,
		Parent = r,
	})
	local hit = make("TextButton", { Size = UDim2.fromScale(1, 1), BackgroundTransparency = 1, Text = "", ZIndex = 4, Parent = r })
	local function refresh()
		label.Text = string.format('<font color="#9A8A8E">%s:</font> %s', text, tostring(get()))
	end
	table.insert(connections, hit.MouseEnter:Connect(function()
		s.Color = T.Accent
	end))
	table.insert(connections, hit.MouseLeave:Connect(function()
		s.Color = T.Stroke
	end))
	table.insert(connections, hit.MouseButton1Click:Connect(function()
		local current = get()
		local index = 1
		for i, o in ipairs(options) do
			if o == current then
				index = i
			end
		end
		set(options[index % #options + 1])
		refresh()
	end))
	table.insert(refreshers, refresh)
	refresh()
	return r
end

local function chips(page, values, isOn, flip)
	local r = row(page, 30)
	make("UIListLayout", { FillDirection = Enum.FillDirection.Horizontal, Padding = UDim.new(0, 4), Parent = r })
	local buttons = {}
	local function refresh()
		for v, b in pairs(buttons) do
			local on = isOn(v)
			b.BackgroundColor3 = on and T.Accent or T.Field
			b.TextColor3 = on and T.Text or T.Dim
		end
	end
	for _, v in ipairs(values) do
		local b = make("TextButton", {
			Size = UDim2.fromOffset(64, 24),
			AutoButtonColor = false,
			Font = Enum.Font.GothamMedium,
			TextSize = 12,
			Text = v,
			ZIndex = 3,
			Parent = r,
		}, { corner(4) })
		buttons[v] = b
		table.insert(connections, b.MouseButton1Click:Connect(function()
			flip(v)
			refresh()
		end))
	end
	table.insert(refreshers, refresh)
	refresh()
	return r
end

-- click-to-open / click-to-close header; items = GuiObjects shown only while open
local function collapsible(page, getText)
	local r = row(page, 30)
	local s = boxify(r)
	local open = false
	local items = {}
	local b = make("TextButton", {
		Size = UDim2.fromScale(1, 1),
		BackgroundTransparency = 1,
		Font = Enum.Font.GothamMedium,
		TextSize = 14,
		TextXAlignment = Enum.TextXAlignment.Left,
		TextColor3 = T.Text,
		RichText = true,
		TextTruncate = Enum.TextTruncate.AtEnd,
		Text = "",
		ZIndex = 3,
		Parent = r,
	}, { make("UIPadding", { PaddingLeft = UDim.new(0, 12), PaddingRight = UDim.new(0, 12) }) })
	local function refresh()
		b.Text = string.format('<font color="#FF2A3D">%s</font>  %s', open and "▼" or "▶", getText())
		for _, it in ipairs(items) do
			it.Visible = open
		end
	end
	table.insert(connections, b.MouseEnter:Connect(function()
		s.Color = T.Accent
	end))
	table.insert(connections, b.MouseLeave:Connect(function()
		s.Color = T.Stroke
	end))
	table.insert(connections, b.MouseButton1Click:Connect(function()
		open = not open
		refresh()
	end))
	table.insert(refreshers, refresh)
	return function(item)
		table.insert(items, item)
		item.Visible = open
	end
end
-- telemetry box
local function info(page, height)
	local r = row(page, height or 30)
	boxify(r)
	local l = rowLabel(r, "", 1)
	l.Size = UDim2.new(1, -24, 1, 0)
	l.Position = UDim2.fromOffset(12, 0)
	l.Font = Enum.Font.Code
	l.TextSize = 13
	l.TextColor3 = T.Dim
	l.RichText = true
	l.TextYAlignment = Enum.TextYAlignment.Center
	l.TextWrapped = true
	return l
end

------------------------------------------------------------------------------
-- Pages
------------------------------------------------------------------------------

-- Auto Farm
local farmPage = newPage("Auto Farm", 1)
section(farmPage, "Farm")
toggle(farmPage, "Auto Farm (move + attack)", function()
	return SNAPSHOT_KEYS.get("farm")
end, function(v)
	SNAPSHOT_KEYS.set("farm", v, setFarm)
end)
selector(farmPage, "Farm movement", { "Walk", "Tween Teleport" }, function()
	return S.moveMode == "Tween" and "Tween Teleport" or "Walk"
end, function(v)
	S.moveMode = (v == "Tween Teleport") and "Tween" or "Walk"
end)

-- Mobs: button that opens a picker overlay for the current world
local mobsPicker -- built below, after the button
local mobsRow, mobsButton = button(farmPage, "Mobs", function()
	mobsPicker.Open()
end)
mobsButton.TextXAlignment = Enum.TextXAlignment.Left
make("UIPadding", { PaddingLeft = UDim.new(0, 12), Parent = mobsButton })
make("TextLabel", {
	Size = UDim2.fromOffset(24, 34),
	Position = UDim2.new(1, -30, 0, 0),
	BackgroundTransparency = 1,
	Font = Enum.Font.GothamBold,
	TextSize = 15,
	TextColor3 = T.Accent,
	Text = "<",
	Rotation = 180,
	ZIndex = 3,
	Parent = mobsRow,
})
table.insert(refreshers, function()
	local n = count(S.selectedMobs)
	mobsButton.RichText = true
	mobsButton.Text = '<font color="#9A8A8E">Mobs:</font> ' .. (n == 0 and "all" or string.format("%d selected", n))
end)

-- Mob type: which spawn variants count (none picked = all); chips toggle each one
;(function()
	local head = row(farmPage, 22)
	local label = rowLabel(head, "", 1)
	label.RichText = true
	local r = row(farmPage, 30)
	local chips = {}
	for i, name in ipairs(CONFIG.MobVariants) do
		local n = #CONFIG.MobVariants
		local b = make("TextButton", {
			Size = UDim2.new(1 / n, -4, 1, 0),
			Position = UDim2.new((i - 1) / n, 2, 0, 0),
			AutoButtonColor = false,
			BackgroundColor3 = T.Field,
			Font = Enum.Font.GothamBold,
			TextSize = 13,
			TextColor3 = T.Text,
			Text = name,
			ZIndex = 3,
			Parent = r,
		}, { corner(4), stroke(T.Accent, 1, 0) })
		chips[name] = b
		table.insert(connections, b.MouseButton1Click:Connect(function()
			S.mobVariants[name] = not S.mobVariants[name] or nil
			S._bumpFilters()
		end))
	end
	table.insert(refreshers, function()
		local on = {}
		for _, name in ipairs(CONFIG.MobVariants) do
			local sel = S.mobVariants[name] == true
			chips[name].BackgroundColor3 = sel and T.Accent or T.Field
			if sel then
				table.insert(on, name)
			end
		end
		label.Text = '<font color="#9A8A8E">Mob type:</font> ' .. (#on == 0 and "all" or table.concat(on, ", "))
	end)
end)()

-- Weakest / Strongest rank by the mob's own MaxHealth, so among mobs with the same name a
-- spawn passive decides (713: Giant Shiriu 250k vs 25k, Golden Kaku 20k vs 10k); ties go nearest
selector(farmPage, "Target priority", { "Nearest", "Weakest", "Strongest", "BossFirst" }, function()
	if S.targetMode == "LowestHP" then
		S.targetMode = "Weakest" -- old saved name
	end
	return S.targetMode
end, function(v)
	S.targetMode = v
	S._bumpFilters()
end)


-- slider: drag on the track; value is an integer in [min, max]
local function slider(page, text, min, max, get, set)
	local r = row(page, 46)
	boxify(r)
	local label = rowLabel(r, "", 1)
	label.Size = UDim2.new(1, -24, 0, 22)
	label.Position = UDim2.fromOffset(12, 3)
	label.RichText = true
	local track = make("Frame", { Size = UDim2.new(1, -24, 0, 6), Position = UDim2.new(0, 12, 0, 30), BackgroundColor3 = T.Off, BorderSizePixel = 0, ZIndex = 3, Parent = r }, { corner(3) })
	local fill = make("Frame", { Size = UDim2.fromScale(0, 1), BackgroundColor3 = T.Accent, BorderSizePixel = 0, ZIndex = 4, Parent = track }, { corner(3) })
	local knob = make("Frame", { Size = UDim2.fromOffset(12, 12), AnchorPoint = Vector2.new(0.5, 0.5), Position = UDim2.fromScale(0, 0.5), BackgroundColor3 = T.KnobOn, BorderSizePixel = 0, ZIndex = 5, Parent = track }, { corner(6) })
	local hit = make("TextButton", { Size = UDim2.new(1, 0, 0, 24), Position = UDim2.new(0, 0, 0, 22), BackgroundTransparency = 1, Text = "", ZIndex = 6, Parent = r })
	local function refresh()
		local v = get()
		local a = (v - min) / math.max(max - min, 1)
		fill.Size = UDim2.fromScale(a, 1)
		knob.Position = UDim2.fromScale(a, 0.5)
		label.Text = text(v)
	end
	local dragging = false
	local function apply(x)
		local a = math.clamp((x - track.AbsolutePosition.X) / math.max(track.AbsoluteSize.X, 1), 0, 1)
		set(math.floor(min + a * (max - min) + 0.5))
		refresh()
	end
	table.insert(connections, hit.InputBegan:Connect(function(input)
		if input.UserInputType == Enum.UserInputType.MouseButton1 or input.UserInputType == Enum.UserInputType.Touch then
			dragging = true
			apply(input.Position.X)
		end
	end))
	table.insert(connections, UserInputService.InputChanged:Connect(function(input)
		if dragging and (input.UserInputType == Enum.UserInputType.MouseMovement or input.UserInputType == Enum.UserInputType.Touch) then
			apply(input.Position.X)
		end
	end))
	table.insert(connections, UserInputService.InputEnded:Connect(function(input)
		if input.UserInputType == Enum.UserInputType.MouseButton1 or input.UserInputType == Enum.UserInputType.Touch then
			dragging = false
		end
	end))
	table.insert(refreshers, refresh)
	refresh()
	return r
end

-- Teams UI helpers ---------------------------------------------------------
do
local function fighterName(id)
	local sh = Core.Data and Core.Data.Shadows and Core.Data.Shadows[id]
	return sh and (sh.Custom_Name or sh.Name) or "sold"
end

local function teamMembers(team)
	local names = {}
	for _, id in ipairs(team.ids) do
		table.insert(names, fighterName(id))
	end
	return table.concat(names, ", ")
end

local function teamsKey()
	local parts = {}
	for _, t in ipairs(S.teams) do
		table.insert(parts, t.name .. "=" .. table.concat(t.ids, ","))
	end
	return table.concat(parts, "|")
end

-- container under a collapsible; rebuild(frame) refills it whenever the saved teams change
local function dynamicList(page, addItem, rebuild)
	local list = make("Frame", {
		Size = UDim2.new(1, 0, 0, 0),
		AutomaticSize = Enum.AutomaticSize.Y,
		BackgroundTransparency = 1,
		LayoutOrder = nextOrder(),
		ZIndex = 2,
		Parent = page,
	}, { make("UIListLayout", { Padding = UDim.new(0, 3), SortOrder = Enum.SortOrder.LayoutOrder }) })
	addItem(list)
	local key = nil
	table.insert(refreshers, function()
		local k = teamsKey()
		if k ~= key then
			key = k
			for _, c in ipairs(list:GetChildren()) do
				if not c:IsA("UIListLayout") then
					c:Destroy()
				end
			end
			rebuild(list)
		end
	end)
	return list
end

local function listButton(parent, order, text, onClick, isOn)
	local b = make("TextButton", {
		Size = UDim2.new(1, 0, 0, 28),
		AutoButtonColor = false,
		BackgroundColor3 = T.Field,
		Font = Enum.Font.GothamMedium,
		TextSize = 14,
		TextXAlignment = Enum.TextXAlignment.Left,
		TextColor3 = T.Text,
		TextTruncate = Enum.TextTruncate.AtEnd,
		RichText = true,
		Text = text,
		LayoutOrder = order,
		ZIndex = 3,
		Parent = parent,
	}, { corner(4), make("UIPadding", { PaddingLeft = UDim.new(0, 12), PaddingRight = UDim.new(0, 36) }) })
	if isOn then
		table.insert(refreshers, function()
			if b.Parent then
				b.BackgroundColor3 = isOn() and T.Accent or T.Field
			end
		end)
	end
	table.insert(connections, b.MouseButton1Click:Connect(function()
		local ok, err = pcall(onClick)
		if not ok then
			warn("[EPHS Hub] " .. tostring(err))
		end
	end))
	return b
end

-- one collapsible that picks a saved team (or None) for a mode setting
local function teamPicker(page, title, get, set)
	local add = collapsible(page, function()
		return string.format('<font color="#9A8A8E">%s:</font> %s', title, get() or "none")
	end)
	dynamicList(page, add, function(list)
		listButton(list, 0, "None", function()
			set(nil)
		end, function()
			return get() == nil
		end)
		for i, t in ipairs(S.teams) do
			local name = t.name
			listButton(list, i, string.format('%s  <font color="#9A8A8E">(%s)</font>', name, teamMembers(t)), function()
				set(name)
			end, function()
				return get() == name
			end)
		end
	end)
end

-- per mode: base team + HP% switch team (all saved teams come from Fighters > Team)
local function modeTeamBlock(page, mode)
	local cfg = function()
		S.modeTeams[mode] = S.modeTeams[mode] or {}
		return S.modeTeams[mode]
	end
	if mode == "Raid" then
		teamPicker(page, "Raid team", function()
			return cfg().base
		end, function(v)
			cfg().base = v
		end)
		teamPicker(page, "Reward team (Boss <= 10%)", function()
			return cfg().reward
		end, function(v)
			cfg().reward = v
		end)
		return
	end
	teamPicker(page, "Choose Team Farm", function()
		return cfg().base
	end, function(v)
		cfg().base = v
	end)
	if mode == "Trial" then
		-- second main team: replaces "Choose Team Farm" from room N on; the % switch keeps working
		teamPicker(page, "Main team after room", function()
			return cfg().base2
		end, function(v)
			cfg().base2 = v
		end)
		slider(page, function(v)
			local what = v == 0 and "off" or ("from room " .. v .. " on")
			return '<font color="#9A8A8E">Change main team:</font> ' .. what
		end, 0, 50, function()
			return cfg().baseFromRoom or 0
		end, function(v)
			cfg().baseFromRoom = v
		end)
	end
	teamPicker(page, "Auto Equip Team in % Health", function()
		return cfg().switch
	end, function(v)
		cfg().switch = v
	end)
	-- 0 = on death (before collecting), 1..99 = HP%, 100 = off
	slider(page, function(v)
		local what = v == 0 and "when the mob dies (before collecting)" or v >= 100 and "off" or ("at NPC health ≤ " .. v .. "%")
		return '<font color="#9A8A8E">Switch team:</font> ' .. what
	end, 0, 100, function()
		local v = cfg().pct
		return v == nil and 100 or v
	end, function(v)
		cfg().pct = v
	end)
	if mode == "Farm" or mode == "Quest" then
		-- switch team only on these mob categories (none picked = every category)
		local head = row(page, 22)
		local label = rowLabel(head, "", 1)
		label.RichText = true
		local tiers = CONFIG.Tiers
		local r = row(page, 30)
		local chips = {}
		for i, name in ipairs(tiers) do
			local b = make("TextButton", {
				Size = UDim2.new(1 / #tiers, -4, 1, 0),
				Position = UDim2.new((i - 1) / #tiers, 2, 0, 0),
				AutoButtonColor = false,
				BackgroundColor3 = T.Field,
				Font = Enum.Font.GothamBold,
				TextSize = 12,
				TextColor3 = T.Text,
				Text = name,
				ZIndex = 3,
				Parent = r,
			}, { corner(4), stroke(T.Accent, 1, 0) })
			chips[name] = b
			table.insert(connections, b.MouseButton1Click:Connect(function()
				local c = cfg()
				c.switchTiers = type(c.switchTiers) == "table" and c.switchTiers or {}
				c.switchTiers[name] = not c.switchTiers[name] or nil
			end))
		end
		table.insert(refreshers, function()
			local set = type(cfg().switchTiers) == "table" and cfg().switchTiers or {}
			local on = {}
			for _, name in ipairs(tiers) do
				chips[name].BackgroundColor3 = set[name] and T.Accent or T.Field
				if set[name] then
					table.insert(on, name)
				end
			end
			label.Text = '<font color="#9A8A8E">Switch only on:</font> ' .. (#on == 0 and "every mob" or table.concat(on, ", "))
		end)
	end
	if mode == "Trial" then
		-- 0 = switch in every room; N = switch only from room N on (Trial Easy has Waves = 50, 713)
		slider(page, function(v)
			local what = v == 0 and "every room" or ("from room " .. v .. " on")
			return '<font color="#9A8A8E">Switch active:</font> ' .. what
		end, 0, 50, function()
			return cfg().fromRoom or 0
		end, function(v)
			cfg().fromRoom = v
		end)
		toggle(page, "Switch only on Boss", function()
			return cfg().bossOnly == true
		end, function(v)
			cfg().bossOnly = v
			if v then
				cfg().hpAboveOn = false
			end
		end)
		toggle(page, "Switch when Max HP >", function()
			return cfg().hpAboveOn == true
		end, function(v)
			cfg().hpAboveOn = v
			if v then
				cfg().bossOnly = false
			end
		end)
		do
			local r = row(page, 34)
			boxify(r)
			local lbl = rowLabel(r, "", 0.52)
			lbl.RichText = true
			local tb = make("TextBox", {
				Size = UDim2.new(0.44, -8, 0, 24),
				Position = UDim2.new(0.54, 0, 0.5, -12),
				BackgroundColor3 = T.Bg,
				BorderSizePixel = 0,
				Font = Enum.Font.Code,
				TextSize = 13,
				TextColor3 = T.Text,
				PlaceholderText = "ex: 3000000",
				PlaceholderColor3 = T.Dim,
				ClearTextOnFocus = false,
				Text = "",
				ZIndex = 4,
				Parent = r,
			}, { corner(4), stroke(T.Stroke, 1, 0) })
			local function fmtHp(n)
				n = tonumber(n) or 0
				if n <= 0 then
					return "0"
				end
				return (shortNumber(n):gsub("%.0([A-Za-z])$", "%1"))
			end
			local function refreshHpBox()
				local v = tonumber(cfg().hpAbove) or 0
				lbl.Text = '<font color="#9A8A8E">Min Max HP:</font> <font color="#FF2A3D">' .. fmtHp(v) .. "</font>"
				if not tb:IsFocused() then
					tb.Text = v > 0 and fmtHp(v) or ""
				end
			end
			table.insert(connections, tb.FocusLost:Connect(function()
				local raw = (tb.Text or ""):gsub("[,_%s]+", "")
				local parsed = tonumber(raw) or parsePrice(raw)
				if parsed and parsed >= 0 then
					cfg().hpAbove = math.floor(parsed)
				end
				refreshHpBox()
			end))
			table.insert(refreshers, refreshHpBox)
			refreshHpBox()
		end
	end
end
Teams.fighterName, Teams.teamMembers, Teams.dynamicList, Teams.listButton, Teams.modeTeamBlock = fighterName, teamMembers, dynamicList, listButton, modeTeamBlock
end

Teams.modeTeamBlock(farmPage, "Farm")
-- drops sit below the Farm team block
toggle(farmPage, "Auto collect drops", function()
	return SNAPSHOT_KEYS.get("autoCollect")
end, function(v)
	SNAPSHOT_KEYS.set("autoCollect", v)
end)
toggle(farmPage, "Enchanted Hunt (top priority over Boss)", function()
	return S.prioritizeEnchanted
end, function(v)
	S.prioritizeEnchanted = v
	S._bumpFilters()
end)
local dropInfo = info(farmPage, 24)

section(farmPage, "Trial")
local trialTimer = info(farmPage, 28)
-- countdown reads like a normal row: light text, regular font (info() defaults to dim monospace)
trialTimer.Font = Enum.Font.GothamMedium
trialTimer.TextSize = 15
trialTimer.TextColor3 = T.Text
table.insert(refreshers, function()
	local ok, state, remaining = pcall(function()
		return Core.Shared.Trials:GetState("Easy", workspace:GetServerTimeNow())
	end)
	if not ok then
		trialTimer.Text = "Trial timer unavailable"
		return
	end
	local sec = math.max(math.floor(remaining or 0), 0)
	local when = string.format("%dmin %02ds", sec // 60, sec % 60)
	if state == "Opening" or state == "Open" then
		trialTimer.Text = "Trial is open now (closes in " .. when .. ")"
	elseif state == "Closing" then
		trialTimer.Text = "Trial running, next one opens in " .. when
	else
		trialTimer.Text = "Trial opens in " .. when
	end
end)
toggle(farmPage, "Auto Trial (join, clear, come back)", function()
	return S.autoTrial
end, setAutoTrial)
selector(farmPage, "Trial movement", { "Walk", "Tween" }, function()
	return S.trialMoveMode
end, function(v)
	S.trialMoveMode = v
end)
selector(farmPage, "Trial target", { "Nearest", "Weakest", "Strongest" }, function()
	return S.trialTarget
end, function(v)
	S.trialTarget = v
end)
local trialWaves = (Core.Shared.Trials and Core.Shared.Trials.List and Core.Shared.Trials.List.Easy and Core.Shared.Trials.List.Easy.Waves) or 50
slider(farmPage, function(v)
	return '<font color="#9A8A8E">Auto leave room:</font> ' .. (v == 0 and "off (full run)" or tostring(v))
end, 0, trialWaves, function()
	return S.trialLeaveRoom
end, function(v)
	S.trialLeaveRoom = v
end)
Teams.modeTeamBlock(farmPage, "Trial")
local trialInfo = info(farmPage, 24)
table.insert(refreshers, function()
	trialInfo.Text = "trial: " .. tostring(S.trialStatus)
end)

section(farmPage, "Raid")
do
	local raidPreviewInfo = info(farmPage, 28)
	toggle(farmPage, "Auto Raid (join, clear, come back)", function()
		return S.autoRaid == true
	end, function(v)
		if S._setAutoRaid then
			S._setAutoRaid(v)
		end
	end)
	selector(farmPage, "Raid movement", { "Walk", "Tween" }, function()
		return S.raidMoveMode == "Walk" and "Walk" or "Tween"
	end, function(v)
		S.raidMoveMode = v
	end)
	selector(farmPage, "Raid tickets", { "Free only", "Free then Paid", "Paid only" }, function()
		return S.raidTicketMode or "Free only"
	end, function(v)
		S.raidTicketMode = v
	end)
	toggle(farmPage, "Only Massive Raid (10x rewards)", function()
		return S.raidOnlyMassive == true
	end, function(v)
		S.raidOnlyMassive = v
	end)
	toggle(farmPage, "Auto buy ticket on Massive (Trial Shop: 100 shards)", function()
		return S.raidBuyOnMassive == true
	end, function(v)
		S.raidBuyOnMassive = v
	end)
	local rwOpen = false
	local rwFrame = make("Frame", {
		Size = UDim2.new(1, 0, 0, 0),
		AutomaticSize = Enum.AutomaticSize.Y,
		BackgroundColor3 = T.Field,
		BorderSizePixel = 0,
		Visible = false,
		LayoutOrder = nextOrder() + 1,
		ZIndex = 2,
		Parent = farmPage,
	}, {
		corner(4),
		stroke(T.Stroke, 1, 0),
		make("UIListLayout", { Padding = UDim.new(0, 3), SortOrder = Enum.SortOrder.LayoutOrder }),
		make("UIPadding", { PaddingTop = UDim.new(0, 6), PaddingBottom = UDim.new(0, 6), PaddingLeft = UDim.new(0, 6), PaddingRight = UDim.new(0, 6) }),
	})
	local _, rwBtn = button(farmPage, "Raid worlds", function()
		rwOpen = not rwOpen
		rwFrame.Visible = rwOpen
	end)
	rwFrame.LayoutOrder = nextOrder()
	local rwItemBtns = {}
	local rWorlds = (Core.Shared and Core.Shared.Raids and Core.Shared.Raids.Worlds) or { "Dragon World", "Ninja Village", "Pirate Island", "Slayer Village", "Hollow World" }
	for idx, w in ipairs(rWorlds) do
		local b = make("TextButton", {
			Size = UDim2.new(1, 0, 0, 26),
			BackgroundColor3 = T.Tint,
			BackgroundTransparency = 1,
			AutoButtonColor = false,
			Font = Enum.Font.GothamMedium,
			TextSize = 13,
			TextXAlignment = Enum.TextXAlignment.Left,
			TextColor3 = T.Text,
			Text = "   " .. w,
			LayoutOrder = idx,
			ZIndex = 3,
			Parent = rwFrame,
		}, { corner(4) })
		table.insert(connections, b.MouseButton1Click:Connect(function()
			if type(S.raidWorlds) ~= "table" then
				S.raidWorlds = {}
			end
			S.raidWorlds[w] = not S.raidWorlds[w] and true or nil
		end))
		table.insert(rwItemBtns, { world = w, btn = b })
	end
	Teams.modeTeamBlock(farmPage, "Raid")
	local raidInfo = info(farmPage, 24)
	table.insert(refreshers, function()
		if S._raidPreview then
			raidPreviewInfo.Text = S._raidPreview().text
		end
		local picked = {}
		if type(S.raidWorlds) == "table" then
			for _, w in ipairs(rWorlds) do
				if S.raidWorlds[w] then
					table.insert(picked, w)
				end
			end
		end
		local arrow = rwOpen and " ▲" or " ▼"
		rwBtn.Text = "Raid worlds: " .. (#picked == 0 and "All worlds" or table.concat(picked, ", ")) .. arrow
		for _, entry in ipairs(rwItemBtns) do
			local on = type(S.raidWorlds) == "table" and S.raidWorlds[entry.world] == true
			entry.btn.BackgroundTransparency = on and 0 or 1
			entry.btn.TextColor3 = on and T.Accent or T.Text
			entry.btn.Text = (on and "✓ " or "   ") .. entry.world
		end
		local rew = S.raidLastReward and (" | last: " .. tostring(S.raidLastReward)) or ""
		raidInfo.Text = "raid: " .. (S.autoRaid and tostring(S.raidStatus) or "off") .. rew
	end)
end

section(farmPage, "World Quest")
toggle(farmPage, "Auto Quest (take, hunt, next world)", function()
	return S.autoQuest
end, setAutoQuest)
selector(farmPage, "Quest movement", { "Walk", "Tween" }, function()
	return S.questMoveMode
end, function(v)
	S.questMoveMode = v
end)
local questInfo = info(farmPage, 24)
table.insert(refreshers, function()
	questInfo.Text = "quest: " .. (S.autoQuest and tostring(S.questStatus) or "off")
end)
Teams.modeTeamBlock(farmPage, "Quest")

section(farmPage, "Secret Quest")
do
	toggle(farmPage, "Auto Secret Quest (1x, auto-off)", function()
		return S.secretQuest == true
	end, function(v)
		if S._setSecretQuest then
			S._setSecretQuest(v)
		end
	end)
	selector(farmPage, "Secret quest movement", { "Walk", "Tween" }, function()
		return S.secretQuestMoveMode == "Walk" and "Walk" or "Tween"
	end, function(v)
		S.secretQuestMoveMode = v
	end)
	local function secretLabel(id)
		local missions = Core.Shared and Core.Shared.Missions and Core.Shared.Missions.List
		local def = type(missions) == "table" and missions[id] or nil
		if not def then
			return tostring(id)
		end
		local all = type(Core.Data and Core.Data.Missions) == "table" and Core.Data.Missions or {}
		local st = type(all[id]) == "table" and all[id] or nil
		local req = type(def.Requirements) == "table" and def.Requirements[1] or nil
		local tag = st and st.Done and " [DONE]" or (st and string.format(" [%d/%d]", tonumber(st.Kills) or 0, tonumber(req and req.Amount) or 100) or "")
		return string.format("%s - %s (%s)%s", tostring(def.NPC or id), tostring(def.Map or "?"), tostring(req and req.Short or "Secret"), tag)
	end
	local secretListOpen = false
	local secretListFrame = make("Frame", {
		Size = UDim2.new(1, 0, 0, 0),
		AutomaticSize = Enum.AutomaticSize.Y,
		BackgroundColor3 = T.Field,
		BorderSizePixel = 0,
		Visible = false,
		LayoutOrder = nextOrder() + 1,
		ZIndex = 2,
		Parent = farmPage,
	}, {
		corner(4),
		stroke(T.Stroke, 1, 0),
		make("UIListLayout", { Padding = UDim.new(0, 3), SortOrder = Enum.SortOrder.LayoutOrder }),
		make("UIPadding", { PaddingTop = UDim.new(0, 6), PaddingBottom = UDim.new(0, 6), PaddingLeft = UDim.new(0, 6), PaddingRight = UDim.new(0, 6) }),
	})
	local secretItemBtns = {}
	local _, secretPickBtn = button(farmPage, "Secret quest", function()
		secretListOpen = not secretListOpen
		secretListFrame.Visible = secretListOpen
	end)
	-- ensure list appears right after the toggle button
	secretListFrame.LayoutOrder = nextOrder()
	for idx, item in ipairs(S._secretQuestList and S._secretQuestList() or {}) do
		local id = item.id
		local b = make("TextButton", {
			Size = UDim2.new(1, 0, 0, 26),
			BackgroundColor3 = T.Tint,
			BackgroundTransparency = 1,
			AutoButtonColor = false,
			Font = Enum.Font.GothamMedium,
			TextSize = 13,
			TextXAlignment = Enum.TextXAlignment.Left,
			TextColor3 = T.Text,
			Text = "  " .. secretLabel(id),
			LayoutOrder = idx,
			ZIndex = 3,
			Parent = secretListFrame,
		}, { corner(4) })
		table.insert(connections, b.MouseButton1Click:Connect(function()
			S.secretQuestId = id
			secretListOpen = false
			secretListFrame.Visible = false
		end))
		table.insert(secretItemBtns, { id = id, btn = b })
	end
	local secretInfo = info(farmPage, 24)
	table.insert(refreshers, function()
		local arrow = secretListOpen and " ▲" or " ▼"
		secretPickBtn.Text = "Quest: " .. secretLabel(S.secretQuestId or "Secret_SlayerVillage") .. arrow
		for _, entry in ipairs(secretItemBtns) do
			local on = (S.secretQuestId or "Secret_SlayerVillage") == entry.id
			entry.btn.BackgroundTransparency = on and 0 or 1
			entry.btn.TextColor3 = on and T.Accent or T.Text
			entry.btn.Text = (on and "▶ " or "   ") .. secretLabel(entry.id)
		end
		secretInfo.Text = "secret: " .. (S.secretQuest and tostring(S.secretQuestStatus) or "off")
	end)
end

-- Picker overlay
mobsPicker = {}
do
	local overlay = make("TextButton", {
		Name = "MobsPicker",
		Size = UDim2.fromScale(1, 1),
		BackgroundColor3 = Color3.new(0, 0, 0),
		BackgroundTransparency = 0.35,
		AutoButtonColor = false,
		Text = "",
		ZIndex = 50,
		Visible = false,
		Parent = main,
	}, { corner(8) })
	local panel = make("Frame", {
		Size = UDim2.fromOffset(300, 300),
		Position = UDim2.new(0.5, -150, 0.5, -150),
		BackgroundColor3 = T.Panel,
		BorderSizePixel = 0,
		ZIndex = 51,
		Parent = overlay,
	}, { corner(8), stroke(T.Stroke) })
	local title = make("TextLabel", {
		Size = UDim2.new(1, -20, 0, 30),
		Position = UDim2.fromOffset(10, 4),
		BackgroundTransparency = 1,
		Font = Enum.Font.GothamBold,
		TextSize = 13,
		TextXAlignment = Enum.TextXAlignment.Left,
		TextColor3 = T.Text,
		ZIndex = 52,
		Text = "",
		Parent = panel,
	})
	local list = make("ScrollingFrame", {
		Size = UDim2.new(1, -20, 1, -82),
		Position = UDim2.fromOffset(10, 36),
		BackgroundTransparency = 1,
		BorderSizePixel = 0,
		ScrollBarThickness = 2,
		ScrollBarImageColor3 = T.Accent,
		CanvasSize = UDim2.new(),
		AutomaticCanvasSize = Enum.AutomaticSize.Y,
		ZIndex = 52,
		Parent = panel,
	}, { make("UIListLayout", { Padding = UDim.new(0, 4), SortOrder = Enum.SortOrder.LayoutOrder }), make("UIPadding", { PaddingLeft = UDim.new(0, 2), PaddingRight = UDim.new(0, 4), PaddingTop = UDim.new(0, 2) }) })
	local function footerButton(text, x, w, accent)
		return make("TextButton", {
			Size = UDim2.new(w, -14, 0, 28),
			Position = UDim2.new(x, 10, 1, -38),
			BackgroundColor3 = T.Item,
			AutoButtonColor = false,
			Font = Enum.Font.GothamBold,
			TextSize = 13,
			TextColor3 = accent and T.Accent or T.Dim,
			Text = text,
			ZIndex = 52,
			Parent = panel,
		}, { corner(5) })
	end
	local clearBtn = footerButton("Clear", 0, 0.35, false)
	local okBtn = footerButton("OK", 0.35, 0.65, true)

	local rows = {}
	local function worldMobs()
		-- every mob defined for this world (Shared.Enemies), plus live counts from the server folder
		local live = aliveSummary()
		local defs = Core.Shared and Core.Shared.Enemies and Core.Shared.Enemies[Core.Data.Map]
		local out = {}
		if type(defs) == "table" then
			for name, def in pairs(defs) do
				if type(def) == "table" then
					local l = live[name]
					out[name] = { tier = tostring(def.Difficult or (l and l.tier) or "?"), alive = l and l.alive or 0, total = l and l.total or 0 }
				end
			end
		end
		for name, l in pairs(live) do
			if not out[name] then
				out[name] = { tier = l.tier, alive = l.alive, total = l.total }
			end
		end
		return out
	end

	local rowConns = {}
	table.insert(connections, {
		Disconnect = function()
			for _, rc in pairs(rowConns) do
				pcall(rc.Disconnect, rc)
			end
			table.clear(rowConns)
		end,
	})
	local function refresh()
		local mobs = worldMobs()
		local names = {}
		for name in pairs(mobs) do
			table.insert(names, name)
		end
		table.sort(names, function(x, y)
			local tx, ty = CONFIG.TierPriority[mobs[x].tier] or 9, CONFIG.TierPriority[mobs[y].tier] or 9
			if tx ~= ty then
				return tx > ty
			end
			return x < y
		end)
		for name, r in pairs(rows) do
			if not mobs[name] then
				if rowConns[name] then
					pcall(rowConns[name].Disconnect, rowConns[name])
					rowConns[name] = nil
				end
				r:Destroy()
				rows[name] = nil
			end
		end
		for i, name in ipairs(names) do
			local m = mobs[name]
			local r = rows[name]
			if not r then
				r = make("TextButton", {
					Size = UDim2.new(1, -4, 0, 30),
					BackgroundColor3 = T.Item,
					AutoButtonColor = false,
					Font = Enum.Font.Code,
					TextSize = 13,
					TextXAlignment = Enum.TextXAlignment.Left,
					RichText = true,
					ZIndex = 53,
					Text = "",
					Parent = list,
				}, { corner(5), make("UIPadding", { PaddingLeft = UDim.new(0, 10) }) })
				rows[name] = r
				rowConns[name] = r.MouseButton1Click:Connect(function()
					S.selectedMobs[name] = not S.selectedMobs[name] or nil
					S._bumpFilters()
					refresh()
				end)
			end
			local on = S.selectedMobs[name] == true
			r.LayoutOrder = i
			r.BackgroundColor3 = on and T.ItemHover or T.Item
			r.Text = string.format('%s  <font color="#DCE2EB">%s</font>  <font color="#9A8A8E">%s · %d/%d</font>',
				on and '<font color="#FF2A3D">■</font>' or '<font color="#4A2A30">□</font>', name, m.tier, m.alive, m.total)
		end
		local n = count(S.selectedMobs)
		title.Text = string.format("%s  ·  %s", tostring(Core.Data.Map), n == 0 and "none selected = all" or (n .. " selected"))
	end

	function mobsPicker.Open()
		refresh()
		overlay.Visible = true
	end
	function mobsPicker.Close()
		overlay.Visible = false
	end
	mobsPicker.Refresh = refresh
	mobsPicker.IsOpen = function()
		return overlay.Visible
	end
	table.insert(connections, okBtn.MouseButton1Click:Connect(mobsPicker.Close))
	table.insert(connections, clearBtn.MouseButton1Click:Connect(function()
		table.clear(S.selectedMobs)
		S._bumpFilters()
		refresh()
	end))
end

local function rebuildMobs()
	if mobsPicker.IsOpen() then
		mobsPicker.Refresh()
	end
end

-- Player: the character's own walk speed
local movePage = newPage("Player", 5)
-- Character walk speed: the character is client-owned, so Humanoid.WalkSpeed set here moves it.
-- While on, any change the game makes (mount, respawn) is overwritten; the game's last own value
-- is remembered and put back when the option is turned off. Walk movement mode uses it too.
section(movePage, "Character")
do
	local gameSpeed -- last WalkSpeed the game itself set
	local hookedHum
	local wsConn
	table.insert(connections, {
		Disconnect = function()
			if wsConn then
				pcall(wsConn.Disconnect, wsConn)
				wsConn = nil
			end
		end,
	})
	local function apply()
		local hum = getHumanoid()
		if not hum then
			return
		end
		if hum ~= hookedHum then
			if wsConn then
				pcall(wsConn.Disconnect, wsConn)
				wsConn = nil
			end
			hookedHum = hum
			gameSpeed = hum.WalkSpeed
			wsConn = hum:GetPropertyChangedSignal("WalkSpeed"):Connect(function()
				if not S.walkSpeedOn or stopped then
					gameSpeed = hum.WalkSpeed
				elseif hum.WalkSpeed ~= S.walkSpeed then
					gameSpeed = hum.WalkSpeed
					hum.WalkSpeed = S.walkSpeed
				end
			end)
		end
		if S.walkSpeedOn and not stopped then
			if hum.WalkSpeed ~= S.walkSpeed then
				hum.WalkSpeed = S.walkSpeed
			end
		elseif gameSpeed and hum.WalkSpeed ~= gameSpeed then
			hum.WalkSpeed = gameSpeed
		end
	end
	toggle(movePage, "Custom walk speed", function()
		return S.walkSpeedOn
	end, function(v)
		S.walkSpeedOn = v
		apply()
	end)
	slider(movePage, function(v)
		return string.format('Walk speed: <font color="#FF2A3D">%d</font>  <font color="#9A8A8E">(game: %s)</font>', v, tostring(gameSpeed or "?"))
	end, 16, 200, function()
		return S.walkSpeed
	end, function(v)
		S.walkSpeed = v
		apply()
	end)
	task.spawn(function()
		while not stopped do
			pcall(apply)
			task.wait(0.5)
		end
		-- hub unloaded: hand the game its own speed back
		local hum = getHumanoid()
		if hum and gameSpeed then
			hum.WalkSpeed = gameSpeed
		end
	end)
end
-- Teleport: own sidebar tab, right above Player
local teleportPage = newPage("Teleport", 4)
section(teleportPage, "World portal (server teleport)")
local worldList = { "Dragon World", "Ninja Village", "Pirate Island", "Slayer Village" }
for _, world in ipairs(worldList) do
	local r, b = button(teleportPage, world, function()
		if Core.Data.Maps_Unlocked and Core.Data.Maps_Unlocked[world] then
			setFarm(false)
			Bridge:FireServer("General", "Portal", "Teleport", world)
		end
	end)
	table.insert(refreshers, function()
		local unlocked = Core.Data.Maps_Unlocked and Core.Data.Maps_Unlocked[world]
		b.TextColor3 = unlocked and T.Text or T.Dim
		b.Text = unlocked and world or (world .. "  (locked)")
	end)
end
button(teleportPage, "Trial Lobby", function()
	setFarm(false)
	Bridge:FireServer("General", "Portal", "Lobby", "Trial Lobby")
end)

-- Stars
local starPage = newPage("Stars", 3)
section(starPage, "Summon")
toggle(starPage, "Auto Star (walk to Star, stay, open)", function()
	return SNAPSHOT_KEYS.get("autoStar")
end, function(v)
	SNAPSHOT_KEYS.set("autoStar", v, setAutoStar)
end)
do
	-- Star world: "Current" = the world the character is in; otherwise portal to the picked world first
	local addWorldItem = collapsible(starPage, function()
		return "Star world: " .. (S.starWorld == "Current" and ("Current world (" .. tostring(Core.Data.Map) .. ")") or tostring(S.starWorld))
	end)
	local list = make("Frame", {
		Size = UDim2.new(1, 0, 0, 0),
		AutomaticSize = Enum.AutomaticSize.Y,
		BackgroundTransparency = 1,
		LayoutOrder = nextOrder(),
		ZIndex = 2,
		Parent = starPage,
	}, { make("UIListLayout", { Padding = UDim.new(0, 3), SortOrder = Enum.SortOrder.LayoutOrder }) })
	local worlds = { "Current" }
	local sorted = {}
	for w in pairs(Core.Shared.Stars or {}) do
		local def = Core.Shared.Maps and Core.Shared.Maps[w]
		table.insert(sorted, { name = w, index = type(def) == "table" and def.Index or math.huge })
	end
	table.sort(sorted, function(a, b)
		return a.index < b.index
	end)
	for _, w in ipairs(sorted) do
		table.insert(worlds, w.name)
	end
	local rows = {}
	for i, w in ipairs(worlds) do
		local b = make("TextButton", {
			Size = UDim2.new(1, 0, 0, 28),
			AutoButtonColor = false,
			BackgroundColor3 = T.Field,
			Font = Enum.Font.GothamMedium,
			TextSize = 14,
			TextXAlignment = Enum.TextXAlignment.Left,
			TextColor3 = T.Text,
			RichText = true,
			Text = "",
			LayoutOrder = i,
			ZIndex = 3,
			Parent = list,
		}, { corner(4), make("UIPadding", { PaddingLeft = UDim.new(0, 10) }) })
		rows[w] = b
		table.insert(connections, b.MouseButton1Click:Connect(function()
			S.starWorld = w
			-- rolling with the game's own auto open (hub Auto Star off): go there right away
			if w ~= "Current" and not S.autoStar and not S.modeOverride and Core.Data.Map ~= w
				and (Core.Data.Maps_Unlocked or {})[w] then
				Bridge:FireServer("General", "Portal", "Teleport", w)
			end
		end))
	end
	table.insert(refreshers, function()
		local unlocked = Core.Data.Maps_Unlocked or {}
		for w, b in pairs(rows) do
			local def = Core.Shared.Stars[w]
			local extra = w == "Current" and "the world you are in" or string.format("price %s%s", tostring(def and def.Price or "?"), unlocked[w] and "" or " | locked")
			b.Text = string.format('%s  <font color="#9A8A8E">%s</font>', w == "Current" and "Current world" or w, extra)
			b.BackgroundColor3 = S.starWorld == w and T.Accent or T.Field
		end
	end)
	addWorldItem(list)
end
local starAttackRow = toggle(starPage, "Auto attack: Mini Boss", function()
	return SNAPSHOT_KEYS.get("starAttack")
end, function(on)
	SNAPSHOT_KEYS.set("starAttack", on)
end)
do
	-- label follows the current world's Mini Boss; refreshed with the rest of the UI (map changes included)
	local label = starAttackRow:FindFirstChildWhichIsA("TextLabel")
	local lastMap
	table.insert(refreshers, function()
		local map = Core.Data.Map
		if label and map ~= lastMap then
			lastMap = map
			local boss = miniBossName()
			label.Text = "Auto attack: " .. (boss or "no Mini Boss here")
		end
	end)
end
Teams.modeTeamBlock(starPage, "Summon") -- team picker right under the Mini Boss attack toggle

-- Pity: Data.Pity[tostring(Maps[map].Index)] = { Legendary, Mythical, Secret } (opens since last hit);
-- caps from Shared.Game_Stats.Pity (712: 500 / 7500 / 150000). Price: Shared.Stars[map].Price ("300", "2.5K", "10K").
local pityInfo, costInfo
do
	-- two boxes side by side: pity (left) and cost (right)
	local holderRow = row(starPage, 66)
	local function half(x)
		local f = make("Frame", { Size = UDim2.new(0.5, -4, 1, 0), Position = UDim2.new(x, x == 0 and 0 or 4, 0, 0), BorderSizePixel = 0, ZIndex = 2, Parent = holderRow }, { corner(4) })
		boxify(f)
		local l = rowLabel(f, "", 1)
		l.Size = UDim2.new(1, -20, 1, 0)
		l.Position = UDim2.fromOffset(10, 0)
		l.Font = Enum.Font.Code
		l.TextSize = 13
		l.TextColor3 = T.Dim
		l.RichText = true
		l.TextTruncate = Enum.TextTruncate.None
		return l
	end
	pityInfo, costInfo = half(0), half(0.5)
end

local SUFFIX = { K = 1e3, M = 1e6, B = 1e9, T = 1e12, Qd = 1e15, Qn = 1e18 }
local function parsePrice(v)
	if type(v) == "number" then
		return v
	end
	local num, suf = tostring(v):match("^%s*([%d%.]+)%s*(%a*)")
	num = tonumber(num)
	if not num then
		return nil
	end
	if suf == "" then
		return num
	end
	local m = SUFFIX[suf] or SUFFIX[suf:upper()]
	return m and num * m or nil
end

local function short(n)
	-- own formatter: Shared.Number.Format returned "0" for plain numbers in testing (712)
	local units = { { 1e15, "Qd" }, { 1e12, "T" }, { 1e9, "B" }, { 1e6, "M" }, { 1e3, "K" } }
	for _, u in ipairs(units) do
		if n >= u[1] then
			local v = n / u[1]
			local txt = v >= 100 and string.format("%d", math.floor(v)) or string.format("%.1f", math.floor(v * 10) / 10)
			return (txt:gsub("%.0$", "")) .. u[2]
		end
	end
	return tostring(math.floor(n))
end

local function pityState()
	local map = Core.Data.Map
	local mapDef = Core.Shared and Core.Shared.Maps and Core.Shared.Maps[map]
	local idx = type(mapDef) == "table" and mapDef.Index
	local caps = (Core.Shared and Core.Shared.Game_Stats and Core.Shared.Game_Stats.Pity) or {}
	local cur = idx and Core.Data.Pity and Core.Data.Pity[tostring(idx)] or nil
	local starDef = Core.Shared and Core.Shared.Stars and Core.Shared.Stars[map]
	-- same rule as the game's Star_Summon.get_pity_display (712): Secret_Pity[index] == true wins;
	-- otherwise the active pity is the tier (Legendary/Mythical) with the highest fill ratio.
	local sp = Core.Data.Secret_Pity
	local secretOn = idx ~= nil and type(sp) == "table" and sp[tostring(idx)] == true
	return cur, caps, starDef, secretOn
end

local function activePity(cur, caps, secretOn)
	if secretOn and caps.Secret then
		return "Secret", tonumber(cur.Secret) or 0
	end
	local best, bestValue, bestRatio = nil, 0, -1
	for _, tier in ipairs({ "Legendary", "Mythical" }) do
		local cap = caps[tier]
		if cap then
			local v = tonumber(cur[tier]) or 0
			if cur.Rarity == tier then
				v = tonumber(cur.Value) or v
			end
			if v / cap > bestRatio then
				best, bestValue, bestRatio = tier, v, v / cap
			end
		end
	end
	return best or "Legendary", bestValue
end

local function refreshPity()
	local cur, caps, starDef, secretOn = pityState()
	if not starDef or not cur then
		pityInfo.Text = '<font color="#FF2A3D">PITY</font>' .. string.char(10) .. "no Star here"
		costInfo.Text = '<font color="#FF2A3D">COST</font>' .. string.char(10) .. "-"
		return
	end
	local price = parsePrice(starDef.Price)
	local tiers = { "Legendary", "Mythical" }
	if secretOn then
		table.insert(tiers, "Secret")
	end
	local active, activeValue = activePity(cur, caps, secretOn)
	local p = { '<font color="#FF2A3D">PITY</font> now: ' .. active }
	local c = { string.format('<font color="#FF2A3D">COST</font> star %s', price and short(price) or "?") }
	for _, tier in ipairs(tiers) do
		-- one pity at a time: only the active tier counts; the others start full (0 / cap)
		local cap = tonumber(caps[tier]) or 0
		local have = tier == active and math.min(activeValue, cap) or 0
		local pl = string.format("%-9s %s / %s", tier, short(have), short(cap))
		local cl = price and string.format("%-9s %s / %s", tier, short((cap - have) * price), short(cap * price)) or (tier .. " ?")
		if tier == active then
			pl = '<font color="#EEECEE">' .. pl .. "</font>"
			cl = '<font color="#EEECEE">' .. cl .. "</font>"
		end
		table.insert(p, pl)
		table.insert(c, cl)
	end
	pityInfo.Text = table.concat(p, string.char(10))
	costInfo.Text = table.concat(c, string.char(10))
end

-- Potion before pity (713, measured): the Backpack's use_potion fires
-- ("General","Inventory","Use_Potion", itemKey, 1); potions are Shared.Items[k].Type == "Potion"
-- (SecretPityPotion has Use = "SecretPity" and is left out). One shot: the option disarms itself
-- BEFORE firing, so at most one potion is ever used per arming; re-arm by hand for the next pity.
-- Trigger is "stars left <= N", so a Multi open that jumps over N (30 -> 28) still fires.
do
	local potions = {}
	for key, def in pairs(Core.Shared.Items or {}) do
		if type(def) == "table" and def.Type == "Potion" and def.Use == nil then
			table.insert(potions, { key = key, index = tonumber(def.Index) or math.huge })
		end
	end
	table.sort(potions, function(a, b)
		return a.index < b.index
	end)
	local potionKeys = {}
	for _, p in ipairs(potions) do
		table.insert(potionKeys, p.key)
	end
	if not table.find(potionKeys, S.potionPityItem) then
		S.potionPityItem = table.find(potionKeys, "ShinyPotion") and "ShinyPotion" or potionKeys[1]
	end
	local function have(key)
		local inv = Core.Data.Inventory
		local n = inv and tonumber(inv[key])
		return n and math.max(math.floor(n), 0) or 0
	end
	-- returns tier, stars left, or nil + reason
	local function starsLeft()
		local cur, caps, starDef, secretOn = pityState()
		if not starDef or not cur then
			return nil, "no Star in this world"
		end
		local tier, value
		if S.potionPityTier == "Game bar" then
			tier, value = activePity(cur, caps, secretOn)
		else
			tier = S.potionPityTier
			if tier == "Secret" and not secretOn then
				return nil, "Secret pity is off on this island"
			end
			value = tonumber(cur[tier]) or 0
			if cur.Rarity == tier then
				value = tonumber(cur.Value) or value
			end
		end
		local cap = tonumber(caps[tier])
		if not cap then
			return nil, "no " .. tostring(tier) .. " pity cap"
		end
		return tier, math.max(cap - value, 0)
	end

	toggle(starPage, "Potion before pity (1 potion, then turns off)", function()
		return S.potionPity
	end, function(v)
		S.potionPity = v
		if v then
			S.potionPityStatus = "Armed"
		end
	end)
	selector(starPage, "Potion", potionKeys, function()
		return S.potionPityItem
	end, function(v)
		S.potionPityItem = v
	end)
	selector(starPage, "Pity", { "Game bar", "Legendary", "Mythical", "Secret" }, function()
		return S.potionPityTier
	end, function(v)
		S.potionPityTier = v
	end)
	slider(starPage, function(v)
		return string.format('Use when <font color="#FF2A3D">%d</font> stars or fewer are left', v)
	end, 1, 500, function()
		return S.potionPityAt
	end, function(v)
		S.potionPityAt = v
	end)
	local status = info(starPage, 26)
	table.insert(refreshers, function()
		local tier, left = starsLeft()
		local now = tier and string.format("%s: %d left", tier, left) or left
		status.Text = string.format("%s  |  %s  |  %s: %dx", S.potionPity and "Armed" or tostring(S.potionPityStatus or "Off"), now, tostring(S.potionPityItem), have(S.potionPityItem))
	end)

	task.spawn(function()
		while not stopped do
			if S.potionPity then
				local tier, left = starsLeft()
				if tier and left <= S.potionPityAt then
					local item = S.potionPityItem
					S.potionPity = false -- disarm first: never a second potion
					local before = have(item)
					if before < 1 then
						S.potionPityStatus = "Not used: no " .. tostring(item)
					else
						Bridge:FireServer("General", "Inventory", "Use_Potion", item, 1)
						local t0 = os.clock()
						while have(item) >= before and os.clock() - t0 < 4 do
							task.wait(0.1)
						end
						S.potionPityStatus = have(item) < before
								and string.format("Used 1 %s at %s %d left", item, tier, left)
							or ("Sent " .. item .. ", inventory unchanged")
					end
				end
			end
			task.wait(0.2)
		end
	end)
end

-- Auto open mode (interval is automatic: as fast as the server accepts, see starStep)
do
	local addModeItem = collapsible(starPage, function()
		return "Open mode: " .. (S.starMulti and "Multi" or "Single")
	end)
	local list = make("Frame", {
		Size = UDim2.new(1, 0, 0, 0),
		AutomaticSize = Enum.AutomaticSize.Y,
		BackgroundTransparency = 1,
		LayoutOrder = nextOrder(),
		ZIndex = 2,
		Parent = starPage,
	}, { make("UIListLayout", { Padding = UDim.new(0, 3), SortOrder = Enum.SortOrder.LayoutOrder }) })
	local rows = {}
	for i, spec in ipairs({ { "Multi", true, "opens the multi amount each time" }, { "Single", false, "opens one star each time" } }) do
		local b = make("TextButton", {
			Size = UDim2.new(1, 0, 0, 28),
			AutoButtonColor = false,
			BackgroundColor3 = T.Field,
			Font = Enum.Font.GothamMedium,
			TextSize = 14,
			TextXAlignment = Enum.TextXAlignment.Left,
			TextColor3 = T.Text,
			RichText = true,
			Text = string.format('%s  <font color="#9A8A8E">%s</font>', spec[1], spec[3]),
			LayoutOrder = i,
			ZIndex = 3,
			Parent = list,
		}, { corner(4), make("UIPadding", { PaddingLeft = UDim.new(0, 10) }) })
		rows[spec[2]] = b
		table.insert(connections, b.MouseButton1Click:Connect(function()
			S.starMulti = spec[2]
		end))
	end
	table.insert(refreshers, function()
		for multi, b in pairs(rows) do
			b.BackgroundColor3 = S.starMulti == multi and T.Accent or T.Field
		end
	end)
	addModeItem(list)
end
-- the game's own setting (Data.Settings["Star Animation"]); off = no egg screen, HUD stays usable.
-- Saved on the account by the server, same remote as the in-game Settings button.
toggle(starPage, "Hide Star animation (HUD stays usable)", function()
	return Core.Data.Settings and Core.Data.Settings["Star Animation"] == false
end, function(v)
	local s = Core.Data.Settings
	if s and (s["Star Animation"] == false) ~= v then
		Bridge:FireServer("General", "Settings", "Change", "Star Animation")
	end
end)

-- Shadows
local shadowPage = newPage("Fighters", 2)
-- [01] Fighters: combat options that apply everywhere. The boost loop keys on "a fighter has a
-- target", not on a mode, so it covers Auto Farm, Star, every scheduler mode (Trial, Quest, Passive,
-- Incubator and any added later) and manual play. Auto click is automatic in the same places.
section(shadowPage, "Fighters")
toggle(shadowPage, "Attack boost (all modes, works with auto click)", function()
	return S.shadowBoost
end, function(v)
	S.shadowBoost = v
end)
section(shadowPage, "Auto Passive")
toggle(shadowPage, "Auto Passive (rolls until it gets one of the picked passives)", function()
	return S.autoPassive
end, function(v)
	setAutoPassive(v)
end)
selector(shadowPage, "Movement", { "Teleport", "Walk" }, function()
	return S.passiveMoveMode
end, function(v)
	S.passiveMoveMode = v
end)
local passiveInfo = info(shadowPage, 30)
table.insert(refreshers, function()
	local sh, cur = passiveCurrent()
	local item, cost, have = passiveCost()
	passiveInfo.Text = string.format("%s<br/>%s", tostring(S.passiveStatus),
		sh and string.format("%s: %s  |  cost %s %s (have %s)", sh.Custom_Name or sh.Name, tostring(cur or "none"), tostring(cost or "?"), tostring(item or "?"), tostring(have or "?")) or "No shadow selected")
end)
local addPassiveItem = collapsible(shadowPage, function()
	local names = {}
	for _, p in ipairs((Core.Shared.Passives and Core.Shared.Passives.Order) or {}) do
		if S.passiveTargets[p] then
			table.insert(names, p)
		end
	end
	return "Passives: " .. (#names == 0 and "none picked" or table.concat(names, ", "))
end)
do
	local order = (Core.Shared.Passives and Core.Shared.Passives.Order) or {}
	local perRow = 4
	for i = 1, #order, perRow do
		local group = {}
		for j = i, math.min(i + perRow - 1, #order) do
			table.insert(group, order[j])
		end
		local r = chips(shadowPage, group, function(p)
			return S.passiveTargets[p] == true
		end, function(p)
			S.passiveTargets[p] = not S.passiveTargets[p] or nil
			passiveBlocked = nil
		end)
		for _, b in ipairs(r:GetChildren()) do
			if b:IsA("TextButton") then
				b.Size = UDim2.new(0.25, -4, 0, 24)
			end
		end
		addPassiveItem(r)
	end
end
local addShadowItem = collapsible(shadowPage, function()
	local sh, cur = passiveCurrent()
	return "Character: " .. (sh and string.format("%s (%s)", sh.Custom_Name or sh.Name, tostring(cur or "no passive")) or "none selected")
end)
local passiveList = make("Frame", {
	Size = UDim2.new(1, 0, 0, 0),
	AutomaticSize = Enum.AutomaticSize.Y,
	BackgroundTransparency = 1,
	LayoutOrder = nextOrder(),
	ZIndex = 2,
	Parent = shadowPage,
}, { make("UIListLayout", { Padding = UDim.new(0, 3), SortOrder = Enum.SortOrder.LayoutOrder }) })
local passiveRows, passiveKey = {}, nil
S._passiveConns = {}
table.insert(connections, {
	Disconnect = function()
		for _, pc in ipairs(S._passiveConns) do
			pcall(pc.Disconnect, pc)
		end
		table.clear(S._passiveConns)
	end,
})
local function rebuildPassiveList()
	local owned = Core.Data and Core.Data.Shadows or {}
	local invList
	pcall(function()
		invList = LocalPlayer.PlayerGui.UI.Main.Fighters.Background.Pages.Inventory.Canvas.List
	end)
	local entries, keyParts = {}, {}
	for id, sh in pairs(owned) do
		local card = invList and invList:FindFirstChild(id)
		local order = card and card:IsA("GuiObject") and card.LayoutOrder or math.huge
		local cur = sh.Passives and sh.Passives[S.passiveSlot]
		table.insert(entries, { id = id, sh = sh, order = order, cur = cur })
		table.insert(keyParts, id .. ":" .. tostring(cur) .. ":" .. tostring(sh.Level) .. ":" .. tostring(order))
	end
	table.sort(keyParts)
	local key = table.concat(keyParts, "|")
	if key ~= passiveKey then
		passiveKey = key
		for _, pc in ipairs(S._passiveConns) do
			pcall(pc.Disconnect, pc)
		end
		table.clear(S._passiveConns)
		for _, b in pairs(passiveRows) do
			b:Destroy()
		end
		passiveRows = {}
		table.sort(entries, function(a, b)
			if a.order ~= b.order then
				return a.order < b.order
			end
			return a.id < b.id
		end)
		for i, e in ipairs(entries) do
			local label = e.sh.Custom_Name and string.format('"%s" (%s)', e.sh.Custom_Name, e.sh.Name) or e.sh.Name
			local b = make("TextButton", {
				Size = UDim2.new(1, 0, 0, 28),
				AutoButtonColor = false,
				BackgroundColor3 = T.Field,
				Font = Enum.Font.GothamMedium,
				TextSize = 14,
				TextXAlignment = Enum.TextXAlignment.Left,
				TextColor3 = T.Text,
				RichText = true,
				Text = string.format('%s  <font color="#9A8A8E">Lv %s | %s</font>', label, tostring(e.sh.Level or "?"), tostring(e.cur or "no passive")),
				LayoutOrder = i,
				ZIndex = 3,
				Parent = passiveList,
			}, { corner(4), make("UIPadding", { PaddingLeft = UDim.new(0, 10) }) })
			passiveRows[e.id] = b
			table.insert(S._passiveConns, b.MouseButton1Click:Connect(function()
				S.passiveShadow = e.id
				S.passiveTeam = nil -- picking one character leaves team mode
				passiveBlocked = nil
			end))
		end
	end
	for id, b in pairs(passiveRows) do
		b.BackgroundColor3 = (id == S.passiveShadow and not S.passiveTeam) and T.Accent or T.Field
	end
end
table.insert(refreshers, function()
	pcall(rebuildPassiveList)
end)
pcall(rebuildPassiveList)
addShadowItem(passiveList)

-- Team: roll every member that lacks a picked passive, one after the other (overrides Character)
do
	local function teamProgress(name)
		local team = Teams.findTeam(name)
		if not team then
			return nil
		end
		local owned = (Core.Data and Core.Data.Shadows) or {}
		local done, total = 0, 0
		for _, id in ipairs(team.ids) do
			local sh = owned[id]
			if sh then
				total += 1
				local cur = sh.Passives and sh.Passives[S.passiveSlot]
				if cur and S.passiveTargets[cur] then
					done += 1
				end
			end
		end
		return done, total
	end
	local addTeamItem = collapsible(shadowPage, function()
		if not S.passiveTeam then
			return "Team: none (rolls only the character above)"
		end
		local done, total = teamProgress(S.passiveTeam)
		if not done then
			return "Team: " .. S.passiveTeam .. " (deleted)"
		end
		return string.format("Team: %s  (%d/%d with a picked passive)", S.passiveTeam, done, total)
	end)
	Teams.dynamicList(shadowPage, addTeamItem, function(list)
		Teams.listButton(list, 0, "None (use the character above)", function()
			S.passiveTeam = nil
			passiveBlocked = nil
		end, function()
			return S.passiveTeam == nil
		end)
		for i, t in ipairs(S.teams) do
			local name = t.name
			Teams.listButton(list, i, string.format('%s  <font color="#9A8A8E">(%s)</font>', name, Teams.teamMembers(t)), function()
				S.passiveTeam = name
				passiveBlocked = nil
			end, function()
				return S.passiveTeam == name
			end)
		end
	end)
end

section(shadowPage, "Team")
-- Create Team: saves whatever is equipped right now under the typed name
do
	local r = row(shadowPage, 34)
	local selectedTeam = nil -- picked in Saved teams; Update overwrites it with what is equipped
	local nameBox = make("TextBox", {
		Size = UDim2.new(1, -228, 1, 0),
		BackgroundColor3 = T.Field,
		BorderSizePixel = 0,
		ClearTextOnFocus = false,
		Font = Enum.Font.GothamMedium,
		TextSize = 15,
		TextXAlignment = Enum.TextXAlignment.Left,
		TextColor3 = T.Text,
		PlaceholderText = "Team Name",
		PlaceholderColor3 = T.Dim,
		Text = "",
		ZIndex = 3,
		Parent = r,
	}, { corner(4), stroke(T.Stroke, 1, 0), make("UIPadding", { PaddingLeft = UDim.new(0, 10) }) })
	local createBtn = make("TextButton", {
		Size = UDim2.new(0, 120, 1, 0),
		Position = UDim2.new(1, -220, 0, 0),
		AutoButtonColor = false,
		BackgroundColor3 = T.Accent,
		Font = Enum.Font.GothamBold,
		TextSize = 15,
		TextColor3 = T.Text,
		Text = "Create Team",
		ZIndex = 3,
		Parent = r,
	}, { corner(4) })
	local updateBtn = make("TextButton", {
		Size = UDim2.new(0, 92, 1, 0),
		Position = UDim2.new(1, -92, 0, 0),
		AutoButtonColor = false,
		BackgroundColor3 = T.Field,
		Font = Enum.Font.GothamBold,
		TextSize = 15,
		TextColor3 = T.Text,
		Text = "Update",
		ZIndex = 3,
		Parent = r,
	}, { corner(4), stroke(T.Accent, 1, 0) })
	local teamMsg = info(shadowPage, 24)
	local msg, msgAt = nil, 0
	table.insert(refreshers, function()
		local eq = Teams.equippedIds()
		local names = {}
		for _, id in ipairs(eq) do
			table.insert(names, Teams.fighterName(id))
		end
		local now = "Equipped now: " .. (#names == 0 and "none" or table.concat(names, ", "))
		teamMsg.Text = (msg and os.clock() - msgAt < 4) and (msg .. "  |  " .. now) or now
	end)
	table.insert(connections, createBtn.MouseButton1Click:Connect(function()
		local name = nameBox.Text
		local existed = Teams.findTeam((name:gsub("^%s+", ""):gsub("%s+$", "")))
		local ok, err = Teams.createTeam(name)
		if ok then
			msg = existed and "Team updated" or "Team saved"
			nameBox.Text = ""
		else
			msg = err
		end
		msgAt = os.clock()
	end))
	-- Update: the team selected in Saved teams gets the fighters equipped right now
	table.insert(connections, updateBtn.MouseButton1Click:Connect(function()
		local team = selectedTeam and Teams.findTeam(selectedTeam)
		local ids = Teams.equippedIds()
		if not team then
			msg = "Select a team in Saved teams first"
		elseif #ids == 0 then
			msg = "No fighter equipped"
		else
			team.ids = ids
			msg = "Team " .. team.name .. " updated"
		end
		msgAt = os.clock()
	end))

	local addTeamItem = collapsible(shadowPage, function()
		return string.format("Saved teams (%d)%s", #S.teams, selectedTeam and Teams.findTeam(selectedTeam) and ("  |  selected: " .. selectedTeam) or "")
	end)
	Teams.dynamicList(shadowPage, addTeamItem, function(list)
		if #S.teams == 0 then
			Teams.listButton(list, 0, '<font color="#9A8A8E">No team yet: equip fighters, type a name, Create Team</font>', function() end)
			return
		end
		for i, t in ipairs(S.teams) do
			local team = t
			-- click = select (Update target); equipping is the Equip button, so selecting a team never
			-- undoes the fighters you just equipped to update it
			local b = Teams.listButton(list, i, string.format('%s  <font color="#9A8A8E">(%s)</font>', team.name, Teams.teamMembers(team)), function()
				selectedTeam = team.name
			end, function()
				return selectedTeam == team.name
			end)
			local pad = b:FindFirstChildOfClass("UIPadding")
			if pad then
				pad.PaddingRight = UDim.new(0, 112) -- room for Equip + X
			end
			local eqBtn = make("TextButton", {
				Size = UDim2.fromOffset(74, 22),
				Position = UDim2.new(1, 76, 0.5, 0), -- right edge 36 px from the row edge
				AnchorPoint = Vector2.new(1, 0.5),
				AutoButtonColor = false,
				BackgroundColor3 = T.Field,
				Font = Enum.Font.GothamBold,
				TextSize = 12,
				TextColor3 = T.Text,
				Text = "Equip",
				ZIndex = 4,
				Parent = b,
			}, { corner(4), stroke(T.Stroke, 1, 0) })
			table.insert(refreshers, function()
				if eqBtn.Parent then
					local on = Teams.teamIsEquipped(team)
					eqBtn.Text = on and "Equipped" or "Equip"
					eqBtn.TextColor3 = on and T.Accent or T.Text
				end
			end)
			table.insert(connections, eqBtn.MouseButton1Click:Connect(function()
				task.spawn(Teams.applyTeam, team)
			end))
			local x = make("TextButton", {
				Size = UDim2.fromOffset(28, 28),
				Position = UDim2.new(1, 108, 0, 0), -- right edge 4 px from the row edge
				AnchorPoint = Vector2.new(1, 0),
				BackgroundTransparency = 1,
				Font = Enum.Font.GothamBold,
				TextSize = 16,
				TextColor3 = T.Accent,
				Text = "X",
				ZIndex = 4,
				Parent = b,
			})
			table.insert(connections, x.MouseButton1Click:Connect(function()
				Teams.deleteTeam(team.name)
			end))
		end
	end)
	local teamModeInfo = info(shadowPage, 24)
	table.insert(refreshers, function()
		teamModeInfo.Text = "Auto team: " .. Teams.status .. "  (pick a team per mode in Auto Farm / Stars)"
	end)
end
button(shadowPage, "Equip best", function()
	Bridge:FireServer("General", "Shadows", "Equip_Best")
end)
button(shadowPage, "Retreat all", function()
	Bridge:FireServer("Shadows", "Attack", "Retreat_All")
end)
local shadowInfo = info(shadowPage, 44)

-- [03] Incubator: pick a fighter, put it in / take it out. The server only accepts it near the
-- incubator in Slayer Village, so it runs as the "Incubator" mode (Mode priority in Misc).
section(shadowPage, "Incubator")
do
	local pick = nil -- fighter chosen in the list
	local maxLv = (Core.Shared.Game_Stats and Core.Shared.Game_Stats.MaxLevel) or math.huge
	local function label(id)
		local sh = Core.Data.Shadows and Core.Data.Shadows[id]
		if not sh then
			return "none"
		end
		return string.format("%s (Lv %s | %s)", sh.Custom_Name or sh.Name, tostring(sh.Level), tostring(sh.Passives and sh.Passives[1] or "no passive"))
	end
	selector(shadowPage, "Movement", { "Teleport", "Walk" }, function()
		return S.incubatorMoveMode
	end, function(v)
		S.incubatorMoveMode = v
	end)
	local incInfo = info(shadowPage, 30)
	incInfo.RichText = true
	table.insert(refreshers, function()
		local inc = Core.Data and Core.Data.Incubator
		local now = type(inc) == "table" and inc.Id and string.format("In incubator: %s  |  %s exp/h", label(inc.Id), tostring(inc.Rate or "?"))
			or "In incubator: empty"
		incInfo.Text = now .. "<br/>" .. Incub.status
	end)
	local addItem = collapsible(shadowPage, function()
		return "Fighter: " .. (pick and label(pick) or "none selected")
	end)
	local list = make("Frame", {
		Size = UDim2.new(1, 0, 0, 0),
		AutomaticSize = Enum.AutomaticSize.Y,
		BackgroundTransparency = 1,
		LayoutOrder = nextOrder(),
		ZIndex = 2,
		Parent = shadowPage,
	}, { make("UIListLayout", { Padding = UDim.new(0, 3), SortOrder = Enum.SortOrder.LayoutOrder }) })
	addItem(list)
	local key = nil
	table.insert(refreshers, function()
		local owned = (Core.Data and Core.Data.Shadows) or {}
		local entries, parts = {}, {}
		for id, sh in pairs(owned) do
			if (sh.Level or 1) < maxLv or id == Incub.current() then
				table.insert(entries, { id = id, sh = sh })
				table.insert(parts, id .. ":" .. tostring(sh.Level) .. ":" .. tostring(sh.Passives and sh.Passives[1]))
			end
		end
		table.sort(parts)
		local k = table.concat(parts, "|") .. "#" .. tostring(Incub.current())
		if k == key then
			return
		end
		key = k
		for _, c in ipairs(list:GetChildren()) do
			if not c:IsA("UIListLayout") then
				c:Destroy()
			end
		end
		table.sort(entries, function(a, b)
			if (a.sh.Level or 0) ~= (b.sh.Level or 0) then
				return (a.sh.Level or 0) > (b.sh.Level or 0)
			end
			return a.id < b.id
		end)
		for i, e in ipairs(entries) do
			local id = e.id
			local tag = id == Incub.current() and '  <font color="#FF2A3D">[incubating]</font>'
				or (Core.Data.Shadows_Equipped and Core.Data.Shadows_Equipped[id]) and '  <font color="#9A8A8E">[equipped]</font>' or ""
			Teams.listButton(list, i, label(id) .. tag, function()
				pick = id
			end, function()
				return pick == id
			end)
		end
	end)
	button(shadowPage, "Put in incubator", function()
		if not pick then
			Incub.status = "Pick a fighter first"
			return
		end
		Incub.request("Start", pick)
	end)
	button(shadowPage, "Take out of incubator", function()
		if not Incub.current() then
			Incub.status = "Incubator is already empty"
			return
		end
		Incub.request("Withdraw")
	end)
end

-- Auto Fuse (drives the game's own Data.AntiAfk.Auto_Fuse through its remotes)
local FUSE_RARITIES = { "Common", "Uncommon", "Rare", "Epic", "Legendary", "Mythical" }
local RARITY_RANK = {}
for i, r in ipairs(FUSE_RARITIES) do
	RARITY_RANK[r] = i
end
local function fuseData()
	local a = Core.Data and Core.Data.AntiAfk
	return a and a.Auto_Fuse
end
local function shadowRarity(name)
	local def = Core.Shared and Core.Shared.Shadows and Core.Shared.Shadows[name]
	return def and def.Rarity or "?"
end
section(starPage, "Auto Fuse")
toggle(starPage, "Auto Fuse", function()
	local f = fuseData()
	return f ~= nil and f.Enabled == true
end, function(v)
	local f = fuseData()
	if f and (f.Enabled == true) ~= v then
		Bridge:FireServer("General", "AntiAfk", "Fuse_Enable")
	end
end)
rowLabel(row(starPage, 20), "Fuse rarities (normal):", 1).TextColor3 = T.Dim
chips(starPage, FUSE_RARITIES, function(r)
	local f = fuseData()
	return f ~= nil and f.List ~= nil and f.List[r] == true
end, function(r)
	Bridge:FireServer("General", "AntiAfk", "Fuse_List", r)
end)
rowLabel(row(starPage, 20), "Fuse rarities (shiny):", 1).TextColor3 = T.Dim
chips(starPage, FUSE_RARITIES, function(r)
	local f = fuseData()
	return f ~= nil and f.ShinyList ~= nil and f.ShinyList[r] == true
end, function(r)
	Bridge:FireServer("General", "AntiAfk", "Fuse_Shiny", r)
end)
local fuseTargetInfo = info(starPage, 30)
local addFuseItem = collapsible(starPage, function()
	local f = fuseData()
	local sh = f and f.ID and Core.Data.Shadows and Core.Data.Shadows[f.ID]
	return "Fighter: " .. (sh and string.format("%s (Lv %s | %s)", sh.Custom_Name or sh.Name, tostring(sh.Level), tostring(sh.Passives and sh.Passives[1] or "no passive")) or "none selected")
end)
local fuseList = make("Frame", {
	Size = UDim2.new(1, 0, 0, 0),
	AutomaticSize = Enum.AutomaticSize.Y,
	BackgroundTransparency = 1,
	LayoutOrder = nextOrder(),
	ZIndex = 2,
	Parent = starPage,
}, { make("UIListLayout", { Padding = UDim.new(0, 3), SortOrder = Enum.SortOrder.LayoutOrder }) })
local fuseRows, fuseKey = {}, nil
S._fuseConns = {}
table.insert(connections, {
	Disconnect = function()
		for _, fc in ipairs(S._fuseConns) do
			pcall(fc.Disconnect, fc)
		end
		table.clear(S._fuseConns)
	end,
})
local function rebuildFuseList()
	local owned = Core.Data and Core.Data.Shadows or {}
	-- order mirrors the game's character inventory (its cards' LayoutOrder follow the inventory sort)
	local invList
	pcall(function()
		invList = LocalPlayer.PlayerGui.UI.Main.Fighters.Background.Pages.Inventory.Canvas.List
	end)
	local entries, keyParts = {}, {}
	for id, sh in pairs(owned) do
		local card = invList and invList:FindFirstChild(id)
		local order = card and card:IsA("GuiObject") and card.LayoutOrder or nil
		table.insert(entries, { id = id, sh = sh, rar = shadowRarity(sh.Name), order = order })
		table.insert(keyParts, id .. ":" .. tostring(sh.Level) .. ":" .. tostring(sh.Custom_Name) .. ":" .. tostring(order) .. ":" .. tostring(sh.Passives and sh.Passives[1]))
	end
	table.sort(keyParts)
	local key = table.concat(keyParts, "|")
	if key ~= fuseKey then
		fuseKey = key
		for _, fc in ipairs(S._fuseConns) do
			pcall(fc.Disconnect, fc)
		end
		table.clear(S._fuseConns)
		for _, b in pairs(fuseRows) do
			b:Destroy()
		end
		fuseRows = {}
		table.sort(entries, function(a, b)
			if a.order and b.order and a.order ~= b.order then
				return a.order < b.order
			end
			if (a.order ~= nil) ~= (b.order ~= nil) then
				return a.order ~= nil
			end
			local ra, rb = RARITY_RANK[a.rar] or 0, RARITY_RANK[b.rar] or 0
			if ra ~= rb then
				return ra > rb
			end
			if (a.sh.Level or 0) ~= (b.sh.Level or 0) then
				return (a.sh.Level or 0) > (b.sh.Level or 0)
			end
			return a.id < b.id
		end)
		for i, e in ipairs(entries) do
			local label = e.sh.Custom_Name and string.format('"%s" (%s)', e.sh.Custom_Name, e.sh.Name) or e.sh.Name
			local b = make("TextButton", {
				Size = UDim2.new(1, 0, 0, 28),
				AutoButtonColor = false,
				BackgroundColor3 = T.Field,
				Font = Enum.Font.GothamMedium,
				TextSize = 14,
				TextXAlignment = Enum.TextXAlignment.Left,
				TextColor3 = T.Text,
				RichText = true,
				Text = string.format('%s  <font color="#9A8A8E">Lv %s | %s | %s%s</font>', label, tostring(e.sh.Level or "?"), e.rar, tostring(e.sh.Passives and e.sh.Passives[1] or "no passive"), e.sh.Locked and " | locked" or ""),
				LayoutOrder = i,
				ZIndex = 3,
				Parent = fuseList,
			}, { corner(4), make("UIPadding", { PaddingLeft = UDim.new(0, 10) }) })
			b:SetAttribute("ShadowId", e.id)
			fuseRows[e.id] = b
			table.insert(S._fuseConns, b.MouseButton1Click:Connect(function()
				Bridge:FireServer("General", "AntiAfk", "Fuse_Select", e.id)
			end))
		end
	end
	local f = fuseData()
	local target = f and f.ID
	for id, b in pairs(fuseRows) do
		b.BackgroundColor3 = id == target and T.Accent or T.Field
	end
	local sh = target and owned[target]
	if not sh then
		fuseTargetInfo.Text = "XP goes to: none selected"
		return
	end
	-- below 1000: plain digits; above: one-letter suffix, 1 decimal under 10 (330k, 1.2m)
	local function short(v)
		v = math.max(math.floor(tonumber(v) or 0), 0)
		if v < 1000 then
			return tostring(v)
		end
		local units = { { 1e12, "t" }, { 1e9, "b" }, { 1e6, "m" }, { 1e3, "k" } }
		for _, u in ipairs(units) do
			if v >= u[1] then
				local n = v / u[1]
				local s = n < 10 and string.format("%.1f", math.floor(n * 10) / 10) or tostring(math.floor(n))
				return (s:gsub("%.0$", "")) .. u[2]
			end
		end
	end
	-- next level cost from the game's own formula (Shared.Shadow_Stats:exp_for_next_level)
	local need
	pcall(function()
		local SS = require(game:GetService("ReplicatedStorage").Shared.Shadow_Stats)
		need = SS:exp_for_next_level(Core.Shared.Shadows[sh.Name], sh)
	end)
	local maxLv = Core.Shared.Game_Stats and Core.Shared.Game_Stats.MaxLevel
	local exp = sh.Exp or 0
	local progress
	if maxLv and (sh.Level or 1) >= maxLv then
		progress = "max level"
	elseif need then
		progress = string.format("%s/%s exp  (missing %s)", short(exp), short(need), short(math.max(need - exp, 0)))
	else
		progress = short(exp) .. " exp"
	end
	fuseTargetInfo.Text = string.format("XP goes to: %s  (Lv %s)  %s", sh.Custom_Name or sh.Name, tostring(sh.Level), progress)
end
table.insert(refreshers, function()
	pcall(rebuildFuseList)
end)
pcall(rebuildFuseList)
addFuseItem(fuseList)
button(starPage, "Clear fuse target", function()
	Bridge:FireServer("General", "AntiAfk", "Fuse_Unselect")
end)

-- Rewards: pure-gain automations. Achievements and the Wheel are menu actions (no proximity), so they
-- are safe to run anywhere. (The Trial merchant and crates are proximity-gated and a blink-buy both
-- failed to register and briefly displaced the character in testing, so that option was dropped.)
-- Wrapped in a do-block so rewardsPage/claimsInfo don't add to the main chunk's 200-local limit.
do
local rewardsPage = newPage("Rewards", 6)
section(rewardsPage, "Claims")
toggle(rewardsPage, "Auto claim achievements", function()
	return S.autoClaimAch
end, function(v)
	S.autoClaimAch = v
end)
toggle(rewardsPage, "Auto spin wheel (free daily + per-achievement ticket)", function()
	return S.autoSpinWheel
end, function(v)
	S.autoSpinWheel = v
end)
local claimsInfo = info(rewardsPage, 40)
;(function()
	local Ach = Core.Shared.Achievements
	local W = Core.Shared.Wheel
	local spinning = false
	task.spawn(function()
		while not stopped do
			if S.autoClaimAch and type(Ach) == "table" and type(Ach.List) == "table" then
				for _, a in ipairs(Ach.List) do
					local okR, isR = pcall(function() return Ach:IsReady(Core.Data, a) end)
					local okC, isC = pcall(function() return Ach:IsClaimed(Core.Data, a) end)
					if okR and isR and not (okC and isC) then
						Bridge:FireServer("General", "Achievements", "Claim", a.Id)
						task.wait(0.35)
					end
				end
			end
			if S.autoSpinWheel and not spinning and type(W) == "table" and W.TicketItem then
				local tickets = (Core.Data.Inventory and tonumber(Core.Data.Inventory[W.TicketItem])) or 0
				if tickets >= 1 and not LocalPlayer:GetAttribute("Star_Opening") then
					spinning = true
					Bridge:FireServer("General", "Wheel", "Spin")
					task.wait(8) -- let the spin resolve before another
					spinning = false
				end
			end
			task.wait(3)
		end
	end)
	table.insert(refreshers, function()
		local readyN = 0
		if type(Ach) == "table" and Ach.CountReady then
			local ok, n = pcall(function() return Ach:CountReady(Core.Data) end)
			readyN = (ok and tonumber(n)) or 0
		end
		local tickets = (W and Core.Data.Inventory and tonumber(Core.Data.Inventory[W.TicketItem])) or 0
		claimsInfo.Text = string.format("Achievements ready: %d  |  Wheel tickets: %d", readyN, tickets)
	end)
end)()

-- Trial merchant (713, measured): Buy is accepted only when the server sees you INSIDE the Trial
-- Lobby (entered via the portal) AND standing on the NPC. So the flow is: portal into the lobby,
-- blink onto the merchant, Buy, then portal back to the world and re-engage the farm. Auto only fires
-- for cooldown items (e.g. Secret Pity Potion, 1/3 days) so a no-cooldown item can't loop-drain shards.
section(rewardsPage, "Trial merchant")
;(function()
	local def = Core.Shared.Merchants and Core.Shared.Merchants.TrialMerchant
	local Items = Core.Shared.Items
	local names, byName = {}, {}
	if def and type(def.Items) == "table" then
		for i, it in ipairs(def.Items) do
			names[i] = string.format("%s (%s %s%s)", (Items[it.Item] and Items[it.Item].Name) or it.Item,
				tostring(it.Price), tostring(def.Currency), tonumber(it.Cooldown) and ", cd" or "")
			byName[names[i]] = i
		end
	end
	-- item picker as an expandable list (click the header to open, then pick one)
	do
		local addItem = collapsible(rewardsPage, function()
			return '<font color="#9A8A8E">Item:</font> ' .. (names[S.merchantItem] or names[1] or "-")
		end)
		local list = make("Frame", {
			Size = UDim2.new(1, 0, 0, 0),
			AutomaticSize = Enum.AutomaticSize.Y,
			BackgroundTransparency = 1,
			LayoutOrder = nextOrder(),
			ZIndex = 2,
			Parent = rewardsPage,
		}, { make("UIListLayout", { Padding = UDim.new(0, 3), SortOrder = Enum.SortOrder.LayoutOrder }) })
		local btns = {}
		for i, label in ipairs(names) do
			local bb = make("TextButton", {
				Size = UDim2.new(1, 0, 0, 28),
				AutoButtonColor = false,
				BackgroundColor3 = T.Field,
				Font = Enum.Font.GothamMedium,
				TextSize = 14,
				TextXAlignment = Enum.TextXAlignment.Left,
				TextColor3 = T.Text,
				RichText = true,
				Text = label,
				LayoutOrder = i,
				ZIndex = 3,
				Parent = list,
			}, { corner(4), make("UIPadding", { PaddingLeft = UDim.new(0, 10) }) })
			btns[i] = bb
			table.insert(connections, bb.MouseButton1Click:Connect(function()
				S.merchantItem = i
			end))
		end
		table.insert(refreshers, function()
			for i, bb in ipairs(btns) do
				bb.BackgroundColor3 = (S.merchantItem == i) and T.Accent or T.Field
			end
		end)
		addItem(list)
	end
	toggle(rewardsPage, "Auto buy picked item (cooldown items only)", function()
		return S.autoMerchant
	end, function(v)
		S.autoMerchant = v
	end)
	local merchInfo = info(rewardsPage, 40)

	local function merchantWP()
		local ok, a = pcall(function()
			return workspace.Server.Interact["Trial Lobby"].TrialMerchant.PromptAnchor
		end)
		return ok and a and a.WorldPosition or nil
	end
	local buying = false
	local function buyOnce()
		if buying then return false, "busy" end
		if S.modeOverride then return false, "skipped (in a mode)" end
		local it = def and def.Items[S.merchantItem]
		local wp = merchantWP()
		if not (it and wp) then return false, "no merchant" end
		buying = true
		local item = it.Item
		local before = tonumber(Core.Data.Inventory and Core.Data.Inventory[item]) or 0
		local map = Core.Data.Map
		local savedStar = S.autoStar
		setAutoStar(false) -- pause the farm so it stops pulling us back to the Star
		S.merchantStatus = "entering lobby…"
		Bridge:FireServer("General", "Portal", "Lobby", "Trial Lobby")
		task.wait(2.5)
		local dist = 999
		for _ = 1, 25 do
			local root = getRoot()
			if root then
				root.CFrame = CFrame.new(wp + Vector3.new(0, 3, 0))
				task.wait(0.05)
				root = getRoot()
				dist = root and (root.Position - wp).Magnitude or 999
				if dist < 8 then break end
			else
				task.wait(0.05)
			end
		end
		S.merchantStatus = "buying…"
		Bridge:FireServer("General", "Merchant", "Buy", "TrialMerchant", S.merchantItem)
		local t0 = os.clock()
		repeat
			task.wait(0.1)
		until (tonumber(Core.Data.Inventory[item]) or before) ~= before or os.clock() - t0 > 3
		Bridge:FireServer("General", "Portal", "Teleport", map) -- back to the world
		task.wait(2.5)
		setAutoStar(savedStar) -- re-engage the farm (must go through the setter, not a raw field)
		buying = false
		local after = tonumber(Core.Data.Inventory and Core.Data.Inventory[item]) or 0
		return after > before, after > before and ("bought 1 " .. tostring(item)) or "no change (limit/cooldown/price?)"
	end
	button(rewardsPage, "Buy 1 now (enters lobby, buys, returns)", function()
		task.spawn(function()
			local _, msg = buyOnce()
			S.merchantStatus = msg
		end)
	end)
	task.spawn(function()
		while not stopped do
			if S.autoMerchant and not S.modeOverride and def then
				local it = def.Items[S.merchantItem]
				if it and tonumber(it.Cooldown) then
					local cur = tonumber(Core.Data.Inventory and Core.Data.Inventory[def.Currency]) or 0
					local used = Core.Data.Merchant_Limits and tonumber(Core.Data.Merchant_Limits[it.Item])
					local cd = used and math.max(used + tonumber(it.Cooldown) - workspace:GetServerTimeNow(), 0) or 0
					if cur >= it.Price and cd <= 0 then
						local _, msg = buyOnce()
						S.merchantStatus = msg
					end
				end
			end
			task.wait(30)
		end
	end)
	table.insert(refreshers, function()
		merchInfo.Text = "Merchant: " .. tostring(S.merchantStatus or "Off")
	end)
end)()

end

local miscPage = newPage("Misc", 7)
-- Codes goes on top of Misc: everything created until the end of the Codes block is re-ordered first
local codesBefore = {}
for _, c in ipairs(miscPage:GetChildren()) do
	codesBefore[c] = true
end
section(miscPage, "Codes")
-- the valid code list lives only on the server; these are the codes known to exist (712)
local KNOWN_CODES = { "RELEASE", "1KLIKES", "MINIUPDATE" }
local codesInfo = info(miscPage, 24)
local function codesStatus(extra)
	local used = 0
	local redeemed = Core.Data.Codes or {}
	for _, c in ipairs(KNOWN_CODES) do
		if redeemed[c] then used += 1 end
	end
	codesInfo.Text = string.format("Codes redeemed: %d/%d%s", used, #KNOWN_CODES, extra or "")
end
pcall(codesStatus)
button(miscPage, "Redeem Codes", function()
	task.spawn(function()
		local redeemed = Core.Data.Codes or {}
		local sent = 0
		for _, c in ipairs(KNOWN_CODES) do
			if not redeemed[c] then
				Bridge:FireServer("General", "Codes", "Redeem", c)
				sent += 1
				task.wait(0.4)
			end
		end
		task.wait(1.5)
		pcall(codesStatus, sent == 0 and "  (nothing new)" or string.format("  (sent %d)", sent))
	end)
end)
for _, c in ipairs(miscPage:GetChildren()) do
	if not codesBefore[c] and c:IsA("GuiObject") then
		c.LayoutOrder -= 1000000
	end
end
section(miscPage, "Mode priority")
info(miscPage, 30).Text = "Top = most important. A higher mode interrupts a lower one; the lower one resumes after."
do
	local function move(i, d)
		local order = S.modeOrder
		local j = i + d
		if j >= 1 and j <= #order then
			order[i], order[j] = order[j], order[i]
		end
	end
	for i = 1, 8 do
		local r = row(miscPage, 30)
		boxify(r)
		local l = rowLabel(r, "", 0.7)
		l.Position = UDim2.fromOffset(12, 0)
		for k, spec in ipairs({ { "▲", -1 }, { "▼", 1 } }) do
			local b = make("TextButton", {
				Size = UDim2.fromOffset(28, 22),
				Position = UDim2.new(1, -66 + (k - 1) * 32, 0.5, -11),
				AutoButtonColor = false,
				BackgroundColor3 = T.Field,
				Font = Enum.Font.GothamBold,
				TextSize = 13,
				TextColor3 = T.Text,
				Text = spec[1],
				ZIndex = 4,
				Parent = r,
			}, { corner(4) })
			table.insert(connections, b.MouseButton1Click:Connect(function()
				move(i, spec[2])
			end))
		end
		table.insert(refreshers, function()
			l.Text = string.format("%d. %s", i, tostring(S.modeOrder[i] or "-"))
		end)
	end
end
-- Tween speed (moved here from Player > Movement): used by every mode set to Tween movement
selector(miscPage, "Tween speed (studs/s)", CONFIG.TweenSpeeds, function()
	return CONFIG.TweenSpeeds[S.tweenSpeedIndex]
end, function(v)
	for i, s in ipairs(CONFIG.TweenSpeeds) do
		if s == v then
			S.tweenSpeedIndex = i
		end
	end
end)
section(miscPage, "Session")
toggle(miscPage, "Anti AFK", function()
	return S.antiAfk
end, function(v)
	S.antiAfk = v
end)
function S._applyFpsCap()
	if not setfpscap then
		return
	end
	if S.afkRenderOff then
		pcall(setfpscap, 30)
	elseif S.fpsCap == "Unlimited" or not S.fpsCap then
		pcall(setfpscap, 0)
	else
		pcall(setfpscap, tonumber(S.fpsCap) or 0)
	end
end
toggle(miscPage, "AFK Mode (3D Render Off + 30 FPS)", function()
	return S.afkRenderOff
end, function(v)
	S.afkRenderOff = v
	pcall(function()
		RunService:Set3dRenderingEnabled(not v)
	end)
	S._applyFpsCap()
end)
selector(miscPage, "FPS Cap", { "30", "45", "60", "90", "Unlimited" }, function()
	return tostring(S.fpsCap or "Unlimited")
end, function(v)
	S.fpsCap = v
	S._applyFpsCap()
end)
local miscInfo = info(miscPage, 24)
section(miscPage, "Hub")
button(miscPage, "Unload hub", function()
	genv.EPHS_Hub.Stop()
end)
-- Misc order (user choice): Mode priority, Codes, then the rest in build order.
-- Splits the page into section blocks (title row + its rows), reorders the blocks, renumbers titles.
do
	local MISC_ORDER = { "MODE PRIORITY", "CODES" } -- titles are upper-cased by section()
	local items = {}
	for _, c in ipairs(miscPage:GetChildren()) do
		if c:IsA("GuiObject") then
			table.insert(items, c)
		end
	end
	table.sort(items, function(a, b)
		return a.LayoutOrder < b.LayoutOrder
	end)
	local blocks, current = {}, nil
	for _, c in ipairs(items) do
		local titleLabel
		for _, d in ipairs(c:GetDescendants()) do
			if d:IsA("TextLabel") and d.Text:match("^<font[^>]*>%[%d+%]</font>") then
				titleLabel = d
				break
			end
		end
		if titleLabel or not current then
			current = { label = titleLabel, name = titleLabel and titleLabel.Text:gsub("<[^>]+>", ""):gsub("^%[%d+%]%s*", "") or "", items = {} }
			table.insert(blocks, current)
		end
		table.insert(current.items, c)
	end
	local function rank(block, index)
		for i, name in ipairs(MISC_ORDER) do
			if block.name == name then
				return i
			end
		end
		return 100 + index
	end
	for i, b in ipairs(blocks) do
		b.rank = rank(b, i)
	end
	table.sort(blocks, function(a, b)
		return a.rank < b.rank
	end)
	local order, n = 0, 0
	for _, b in ipairs(blocks) do
		if b.label then
			n += 1
			b.label.Text = b.label.Text:gsub("%[%d+%]", string.format("[%02d]", n), 1)
		end
		for _, c in ipairs(b.items) do
			order += 1
			c.LayoutOrder = -100000 + order
		end
	end
end

-- Settings
local settingsPage = newPage("Settings", 8)
section(settingsPage, "Interface")
do
	local r = row(settingsPage)
	rowLabel(r, "Hide / show key", 0.55)
	local keyBtn = make("TextButton", {
		Size = UDim2.new(0.45, -10, 0, 20),
		Position = UDim2.new(0.55, 0, 0.5, -10),
		BackgroundColor3 = T.Panel,
		AutoButtonColor = false,
		Font = Enum.Font.Code,
		TextSize = 13,
		TextColor3 = T.Accent,
		Text = "",
		Parent = r,
	}, { corner(4), stroke(T.Stroke) })
	table.insert(refreshers, function()
		keyBtn.Text = S.bindingKey and "press a key..." or ("[ " .. S.hideKey.Name .. " ]")
	end)
	table.insert(connections, keyBtn.MouseButton1Click:Connect(function()
		S.bindingKey = true
	end))
end
info(settingsPage, 40).Text = "Click the key box, then press any key (Esc cancels). The minimize button (—) hides the hub; this key brings it back."

selectPage("Auto Farm")

------------------------------------------------------------------------------
-- Main loop
------------------------------------------------------------------------------

local lastClick, lastUi, lastMobs = 0, 0, 0

table.insert(connections, RunService.Heartbeat:Connect(function()
	local now = os.clock()
	-- auto click is automatic: any farming (Auto Farm, Star auto attack, Trial/Quest/Passive modes)
	-- clicks while a shadow is fighting; there is no separate toggle any more
	if (S.farm or (S.autoStar and S.starAttack) or S.modeOverride) and now - lastClick >= (S.clickInterval or CONFIG.ClickInterval) and not (Core.Auto_Click or Core.Auto_Click_Free) then
		if anyShadowFighting() then
			lastClick = now
			Bridge:FireServer("Shadows", "Attack", "Click")
			S.clicksSent += 1
		end
	end
	local okFarm, errFarm = pcall(farmCombatStep, now)
	if not okFarm then
		warn("[EPHS Hub] farm combat: " .. tostring(errFarm))
	end
	local ok, err = pcall(starStep, now)
	if not ok then
		warn("[EPHS Hub] star: " .. tostring(err))
	end
	if now - lastUi >= 0.2 and main.Visible then
		lastUi = now
		pcall(refreshPity)
		local equipped = count(Core.Data.Shadows_Equipped or {})
		shadowInfo.Text = string.format("owned %d | equipped %d | active %d\nfighting: %s",
			count(Core.Data.Shadows or {}), equipped, #getMyShadows(), tostring(anyShadowFighting()))
		dropInfo.Text = string.format("collected this session: %d", S.collected)
		miscInfo.Text = string.format("coins %s | gems %s", shortNumber(Core.Data.Coins), shortNumber(Core.Data.Gems))
		statusBar.Text = string.format('<font color="#FF2A3D">●</font> %s   <font color="#4A2A30">|</font>   %s   <font color="#4A2A30">|</font>   %s   <font color="#4A2A30">|</font>   kills %d',
			tostring(Core.Data.Map), S.moveMode, S.status, S.killed)
		local active = S.farm or S.autoStar
		badge.Text = active and "● SYS: ACTIVE" or "● SYS: IDLE"
		badge.TextColor3 = active and T.Accent or T.Dim
		for _, f in ipairs(refreshers) do
			f()
		end
	end
	if now - lastMobs >= 1 and main.Visible then
		lastMobs = now
		pcall(rebuildMobs)
	end
end))

table.insert(connections, unloadBtn.MouseButton1Click:Connect(function()
	genv.EPHS_Hub.Stop()
end))
table.insert(connections, closeBtn.MouseButton1Click:Connect(function()
	main.Visible = false
end))
table.insert(connections, UserInputService.InputBegan:Connect(function(input)
	if input.UserInputType ~= Enum.UserInputType.Keyboard then
		return
	end
	if S.bindingKey then
		if input.KeyCode ~= Enum.KeyCode.Escape and input.KeyCode ~= Enum.KeyCode.Unknown then
			S.hideKey = input.KeyCode
		end
		S.bindingKey = false
		return
	end
	-- Ctrl is not reported as gameProcessed reliably, so only skip while typing in a TextBox
	if input.KeyCode == S.hideKey and not UserInputService:GetFocusedTextBox() then
		main.Visible = not main.Visible
	end
end))
table.insert(connections, LocalPlayer.CharacterAdded:Connect(function()
	cancelMovement()
end))

gui.Parent = guiParent

------------------------------------------------------------------------------
-- Lifecycle
------------------------------------------------------------------------------

local function stop()
	if stopped then
		return
	end
	stopped = true
	getgenv().EPHS_CollectGate = nil -- the namecall hook stays installed but passes everything through
	S.farm, S.autoStar, S.autoCollect, S.antiAfk, S.autoTrial, S.afkRenderOff = false, false, false, false, false, false
	pcall(function()
		RunService:Set3dRenderingEnabled(true)
	end)
	if setfpscap then
		pcall(setfpscap, 0)
	end
	cancelMovement()
	for _, c in ipairs(connections) do
		c:Disconnect()
	end
	table.clear(connections)
	gui:Destroy()
	if genv.EPHS_Hub and genv.EPHS_Hub.Stop == stop then
		genv.EPHS_Hub = nil
	end
end

------------------------------------------------------------------------------
-- Persistence: settings + scheduler memory survive the game's own Auto Rejoin (which kills the
-- executor state). Saved to Workspace/ephs_hub_config.json; Madium AutoExecute reloads the hub.
------------------------------------------------------------------------------
local CONFIG_FILE = "ephs_hub_config.json"
local SAVE_KEYS = { "farm", "moveMode", "tweenSpeedIndex", "targetMode", "autoCollect", "prioritizeEnchanted", "autoStar", "starAttack",
	"starMulti", "starIntervalIndex", "antiAfk", "afkRenderOff", "fpsCap", "autoTrial", "trialTarget", "trialMoveMode", "trialLeaveRoom", "autoRaid", "raidMoveMode", "raidTicketMode", "raidOnlyMassive", "raidBuyOnMassive", "raidWorlds", "autoQuest", "questMoveMode", "secretQuestId", "secretQuestMoveMode", "shadowBoost",
	"autoPassive", "passiveShadow", "passiveTargets", "passiveMoveMode", "modeOrder", "starWorld", "teams", "modeTeams", "incubatorMoveMode", "passiveTeam", "mobVariants",
	"potionPity", "potionPityAt", "potionPityItem", "potionPityTier", "walkSpeedOn", "walkSpeed",
	"autoClaimAch", "autoSpinWheel", "autoMerchant", "merchantItem" }

local function serializeConfig()
	local out = { keys = {}, mobs = {}, hideKey = S.hideKey.Name }
	for _, k in ipairs(SAVE_KEYS) do
		out.keys[k] = S[k]
	end
	-- while a gamemode holds control, the user's real toggles live in the snapshot
	if modeMem.snapshot then
		for k, v in pairs(modeMem.snapshot) do
			out.keys[k] = v
		end
	end
	for name in pairs(S.selectedMobs) do
		table.insert(out.mobs, name)
	end
	if modeMem.snapshot then
		out.mode = {
			snapshot = modeMem.snapshot,
			stack = modeMem.stack,
			current = modeMem.current,
			home = modeMem.home and { map = modeMem.home.map, x = modeMem.home.pos.X, y = modeMem.home.pos.Y, z = modeMem.home.pos.Z } or nil,
		}
	end
	return HttpService:JSONEncode(out)
end

local function loadConfig()
	if not (isfile and readfile and isfile(CONFIG_FILE)) then
		return nil
	end
	local ok, data = pcall(function()
		return HttpService:JSONDecode(readfile(CONFIG_FILE))
	end)
	return ok and type(data) == "table" and data or nil
end

do
	local data = loadConfig()
	if data then
		for _, k in ipairs(SAVE_KEYS) do
			if data.keys and data.keys[k] ~= nil then
				S[k] = data.keys[k]
			end
		end
		for _, name in ipairs(data.mobs or {}) do
			S.selectedMobs[name] = true
		end
		if data.hideKey and Enum.KeyCode[data.hideKey] then
			S.hideKey = Enum.KeyCode[data.hideKey]
		end
		-- a mode was running when we got rejoined: let the scheduler finish the "go back" part
		if data.mode and not modeMem.snapshot then
			modeMem.snapshot = data.mode.snapshot
			modeMem.stack = data.mode.stack or {}
			modeMem.current = data.mode.current
			local h = data.mode.home
			modeMem.home = h and { map = h.map, pos = Vector3.new(h.x, h.y, h.z) } or nil
		end
		-- a mode holds control (restored from the file, or still in memory after a plain reload):
		-- the saved toggles are the user's parked choices, not live state. Keep them in the snapshot
		-- and switch the live ones off; restoreDefault turns them back on when the mode ends
		if modeMem.snapshot then
			for k in pairs(modeMem.snapshot) do
				if data.keys and data.keys[k] ~= nil then
					modeMem.snapshot[k] = data.keys[k]
				end
				S[k] = false
			end
		end
	end
	-- start whatever was on
	local wantFarm, wantStar = S.farm, S.autoStar
	S.farm, S.autoStar = false, false
	if wantStar then
		setAutoStar(true)
	end
	if wantFarm then
		setFarm(true)
	end
	if S.afkRenderOff then
		pcall(function()
			RunService:Set3dRenderingEnabled(false)
		end)
	end
	if S._applyFpsCap then
		S._applyFpsCap()
	end
	function S._ensureModeOrder()
		if type(S.modeOrder) ~= "table" then
			S.modeOrder = {}
		end
		-- a missing mode goes right after the one listed before it in the default order (Incubator after
		-- Passive), not at the bottom: below Summon/Farm it would be blocked forever
		local DEFAULT_ORDER = { "Raid", "Trial", "Passive", "Incubator", "SecretQuest", "Quest", "Summon", "Farm" }
		for i, name in ipairs(DEFAULT_ORDER) do
			if not table.find(S.modeOrder, name) then
				local prev = i > 1 and table.find(S.modeOrder, DEFAULT_ORDER[i - 1])
				table.insert(S.modeOrder, prev and prev + 1 or 1, name)
			end
		end
	end
	S._ensureModeOrder()
	if type(S.passiveTargets) ~= "table" then
		S.passiveTargets = {}
	end
	if type(S.teams) ~= "table" then
		S.teams = {}
	end
	if type(S.modeTeams) ~= "table" then
		S.modeTeams = {}
	end
	for _, m in ipairs({ "Farm", "Summon", "Trial", "Raid", "Quest" }) do
		if type(S.modeTeams[m]) ~= "table" then
			S.modeTeams[m] = {}
		end
	end
	if S.autoRaid or S.autoTrial or S.autoQuest or S.autoPassive or modeMem.snapshot then
		ensureScheduler()
	end
	local last = ""
	task.spawn(function()
		while not stopped do
			task.wait(2)
			if stopped then
				break
			end
			local ok, json = pcall(serializeConfig)
			if ok and json ~= last and writefile then
				last = json
				pcall(writefile, CONFIG_FILE, json)
			end
		end
	end)
end

------------------------------------------------------------------------------
-- Profiles (Settings): named snapshots of every saved option, all in Workspace/PlayerGang_profiles.json
-- as { [name] = { keys, mobs, hideKey, savedAt } }. Save = current options under a name;
-- Load = apply a profile (blocked while a gamemode holds control, its snapshot would undo it).
-- Wrapped in its own function: the main chunk is at Luau's 200-register limit.
------------------------------------------------------------------------------
;(function()
	local PROFILE_FILE = "PlayerGang_profiles.json"
	local selected = nil
	local msg, msgAt = nil, 0

	local function readProfiles()
		if not (isfile and readfile and isfile(PROFILE_FILE)) then
			return {}
		end
		local ok, data = pcall(function()
			return HttpService:JSONDecode(readfile(PROFILE_FILE))
		end)
		return ok and type(data) == "table" and data or {}
	end
	local profiles = readProfiles()

	local function writeProfiles()
		if not writefile then
			return false, "executor has no writefile"
		end
		local ok, err = pcall(writefile, PROFILE_FILE, HttpService:JSONEncode(profiles))
		return ok, err
	end

	-- auto load choice lives in its own file (a key inside the profiles file would show up as a profile)
	local AUTO_FILE = "PlayerGang_autoload.txt"
	local autoName = nil
	if isfile and readfile and isfile(AUTO_FILE) then
		local ok, s = pcall(readfile, AUTO_FILE)
		autoName = ok and s ~= "" and s or nil
	end
	local function setAuto(name)
		autoName = name
		if writefile then
			pcall(writefile, AUTO_FILE, name or "")
		end
	end

	local function names()
		local list = {}
		for name in pairs(profiles) do
			table.insert(list, name)
		end
		table.sort(list, function(a, b)
			return a:lower() < b:lower()
		end)
		return list
	end

	local function saveProfile(name)
		name = (name or ""):gsub("^%s+", ""):gsub("%s+$", "")
		if name == "" then
			return false, "Type a profile name"
		end
		local data = HttpService:JSONDecode(serializeConfig())
		data.mode = nil -- scheduler memory is session state, not a profile
		data.savedAt = os.time()
		local existed = profiles[name] ~= nil
		profiles[name] = data
		local ok, err = writeProfiles()
		if not ok then
			return false, "Save failed: " .. tostring(err)
		end
		selected = name
		return true, (existed and "Profile updated: " or "Profile saved: ") .. name
	end

	local TOGGLES = { farm = setFarm, autoStar = setAutoStar, autoTrial = setAutoTrial, autoRaid = function(v) if S._setAutoRaid then S._setAutoRaid(v) end end, autoQuest = setAutoQuest, autoPassive = setAutoPassive }

	local function loadProfile(name)
		local data = name and profiles[name]
		if not data then
			return false, "Select a profile first"
		end
		if S.modeOverride or modeMem.snapshot then
			return false, "Wait: " .. tostring(S.modeOverride or "a mode") .. " is running"
		end
		local keys = data.keys or {}
		for _, k in ipairs(SAVE_KEYS) do
			if keys[k] ~= nil and not TOGGLES[k] then
				S[k] = keys[k]
			end
		end
		table.clear(S.selectedMobs)
		for _, m in ipairs(data.mobs or {}) do
			S.selectedMobs[m] = true
		end
		if data.hideKey and Enum.KeyCode[data.hideKey] then
			S.hideKey = Enum.KeyCode[data.hideKey]
		end
		for _, t in ipairs({ "passiveTargets", "teams", "modeTeams" }) do
			if type(S[t]) ~= "table" then
				S[t] = {}
			end
		end
		if S._ensureModeOrder then
			S._ensureModeOrder()
		end
		-- the on/off switches go through their setters so loops start and stop properly
		for k, setter in pairs(TOGGLES) do
			local want = keys[k] == true
			if S[k] ~= want then
				setter(want)
			end
		end
		return true, "Profile loaded: " .. name
	end

	local function deleteProfile(name)
		if not profiles[name] then
			return
		end
		profiles[name] = nil
		if selected == name then
			selected = nil
		end
		if autoName == name then
			setAuto(nil)
		end
		writeProfiles()
		msg, msgAt = "Profile deleted: " .. name, os.clock()
	end

	section(settingsPage, "Profiles")
	local r = row(settingsPage, 34)
	local nameBox = make("TextBox", {
		Size = UDim2.new(1, -104, 1, 0),
		BackgroundColor3 = T.Field,
		BorderSizePixel = 0,
		ClearTextOnFocus = false,
		Font = Enum.Font.GothamMedium,
		TextSize = 15,
		TextXAlignment = Enum.TextXAlignment.Left,
		TextColor3 = T.Text,
		PlaceholderText = "Profile Name",
		PlaceholderColor3 = T.Dim,
		Text = "",
		ZIndex = 3,
		Parent = r,
	}, { corner(4), stroke(T.Stroke, 1, 0), make("UIPadding", { PaddingLeft = UDim.new(0, 10) }) })
	-- button at a fraction of the row width: xs/ws = scale, xo/wo = pixel offsets
	local function smallButton(parent, text, xs, xo, ws, wo, accent)
		return make("TextButton", {
			Size = UDim2.new(ws, wo, 1, 0),
			Position = UDim2.new(xs, xo, 0, 0),
			AutoButtonColor = false,
			BackgroundColor3 = accent and T.Accent or T.Field,
			Font = Enum.Font.GothamBold,
			TextSize = 15,
			TextColor3 = T.Text,
			Text = text,
			ZIndex = 3,
			Parent = parent,
		}, accent and { corner(4) } or { corner(4), stroke(T.Accent, 1, 0) })
	end
	local saveBtn = smallButton(r, "Save", 1, -96, 0, 96, true)
	-- second row: act on the profile selected in the list
	local r2 = row(settingsPage, 34)
	local loadBtn = smallButton(r2, "Load", 0, 0, 1 / 3, -6, false)
	local updateBtn = smallButton(r2, "Update", 1 / 3, 3, 1 / 3, -6, false)
	local deleteBtn = smallButton(r2, "Delete", 2 / 3, 6, 1 / 3, -6, false)
	table.insert(connections, saveBtn.MouseButton1Click:Connect(function()
		local ok, m = saveProfile(nameBox.Text)
		msg, msgAt = m, os.clock()
		if ok then
			nameBox.Text = ""
		end
	end))
	table.insert(connections, loadBtn.MouseButton1Click:Connect(function()
		local ok, m = loadProfile(selected)
		msg, msgAt = m, os.clock()
	end))
	-- Update: overwrite the selected profile with the options as they are now
	table.insert(connections, updateBtn.MouseButton1Click:Connect(function()
		if not (selected and profiles[selected]) then
			msg, msgAt = "Select a profile to update", os.clock()
			return
		end
		local _, m = saveProfile(selected)
		msg, msgAt = m, os.clock()
	end))
	table.insert(connections, deleteBtn.MouseButton1Click:Connect(function()
		if not (selected and profiles[selected]) then
			msg, msgAt = "Select a profile to delete", os.clock()
			return
		end
		deleteProfile(selected)
	end))
	-- Auto load: the chosen profile is applied every time the script starts
	toggle(settingsPage, "Auto load selected profile on start", function()
		return autoName ~= nil and profiles[autoName] ~= nil
	end, function(v)
		if v then
			if not (selected and profiles[selected]) then
				msg, msgAt = "Select a profile first", os.clock()
				return
			end
			setAuto(selected)
			msg, msgAt = "Auto load: " .. selected, os.clock()
		else
			setAuto(nil)
			msg, msgAt = "Auto load off", os.clock()
		end
	end)

	local profileInfo = info(settingsPage, 24)
	table.insert(refreshers, function()
		local base = (selected and ("Selected: " .. selected) or "Select a profile below")
			.. ((autoName and profiles[autoName]) and ("  |  Auto load: " .. autoName) or "")
		profileInfo.Text = (msg and os.clock() - msgAt < 5) and (msg .. "  |  " .. base) or base
	end)

	local addItem = collapsible(settingsPage, function()
		return string.format("Saved profiles (%d)", #names())
	end)
	local list = make("Frame", {
		Size = UDim2.new(1, 0, 0, 0),
		AutomaticSize = Enum.AutomaticSize.Y,
		BackgroundTransparency = 1,
		LayoutOrder = nextOrder(),
		ZIndex = 2,
		Parent = settingsPage,
	}, { make("UIListLayout", { Padding = UDim.new(0, 3), SortOrder = Enum.SortOrder.LayoutOrder }) })
	addItem(list)
	local key = nil
	table.insert(refreshers, function()
		local all = names()
		local k = table.concat(all, "\0") .. "|" .. tostring(autoName)
		for _, n in ipairs(all) do
			k ..= "|" .. tostring(profiles[n].savedAt) -- Update refreshes the saved time
		end
		if k == key then
			return
		end
		key = k
		for _, c in ipairs(list:GetChildren()) do
			if not c:IsA("UIListLayout") then
				c:Destroy()
			end
		end
		if #all == 0 then
			Teams.listButton(list, 0, '<font color="#9A8A8E">No profile yet: type a name and Save</font>', function() end)
			return
		end
		for i, name in ipairs(all) do
			local p = profiles[name]
			local when = p and p.savedAt and os.date("%d/%m %H:%M", p.savedAt) or "?"
			local tag = name == autoName and '  <font color="#FF2A3D">[auto]</font>' or ""
			local b = Teams.listButton(list, i, string.format('%s%s  <font color="#9A8A8E">(saved %s)</font>', name, tag, when), function()
				selected = name
			end, function()
				return selected == name
			end)
			local x = make("TextButton", {
				Size = UDim2.fromOffset(28, 28),
				Position = UDim2.new(1, 32, 0, 0), -- sits in the row's right padding
				AnchorPoint = Vector2.new(1, 0),
				BackgroundTransparency = 1,
				Font = Enum.Font.GothamBold,
				TextSize = 16,
				TextColor3 = T.Accent,
				Text = "X",
				ZIndex = 4,
				Parent = b,
			})
			table.insert(connections, x.MouseButton1Click:Connect(function()
				deleteProfile(name)
			end))
		end
	end)
	info(settingsPage, 54).Text = "Save: type a name. Select a profile in the list, then Load (apply it), Update (overwrite it with the current options) or Delete. Auto load applies the selected profile every time the script starts."

	-- start-up: apply the auto load profile (skipped after a rejoin mid-mode: the scheduler finishes first)
	if autoName and profiles[autoName] then
		selected = autoName
		local ok, m = loadProfile(autoName)
		msg, msgAt = ok and ("Auto loaded: " .. autoName) or m, os.clock()
	end
end)()

local api = {
	Stop = stop,
	Destroy = stop,
	State = S,
	SetFarm = setFarm,
	SetAutoStar = setAutoStar,
	SetAutoTrial = setAutoTrial,
	SetAutoQuest = setAutoQuest,
	SetAutoPassive = setAutoPassive,
	Incubator = Incub,
	-- blocking; returns reached, reason ("unreachable" when walk mode gave up)
	MoveTo = function(position, stopAt)
		return moveTo(function()
			return position
		end, stopAt or 4)
	end,
	SelectPage = selectPage,
}
genv.EPHS_Hub = api
-- Survive the game's own Auto Rejoin / any teleport: a teleport wipes the executor state, so queue
-- a loader that runs in the next server and loads this same script from the executor workspace
-- (Workspace/PlayerGang.luau, copied there on every deploy). Every load re-queues for the next one;
-- the EPHS_Requeued flag makes sure only one queued copy runs per teleport.
do
	local qot = queue_on_teleport or queueonteleport
	if qot and isfile and isfile("PlayerGang.luau") then
		pcall(qot, [[
			if getgenv().EPHS_Requeued then return end
			getgenv().EPHS_Requeued = true
			if not game:IsLoaded() then game.Loaded:Wait() end
			task.wait(5)
			if not getgenv().EPHS_Hub and isfile("PlayerGang.luau") then
				loadstring(readfile("PlayerGang.luau"))()
			end
		]])
	end
end
print("[EPHS] Hub loaded (" .. S.hideKey.Name .. " hides/shows UI)")
return api
