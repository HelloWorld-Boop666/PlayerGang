--[[
	Anime Champions X hub — Player Gang / REDLINE HUD

	Built step by step: only what was approved exists here.
	  Step 1: empty shell, sidebar tab "Auto Farm" (empty page).
	  Step 2: sidebar tab "Config" -> pick the hide/show key (saved in ACX_hub_config.json).
	  Step 3: sidebar tab "Misc" (between Auto Farm and Config) -> Auto Ult toggle.
	  Step 4: Auto Farm -> toggle, Select Type (Walk; Tween not built), Select Mob (multi), Priority.
	          Auto Ult is forced on during a farm fight.

	SAFETY RULES (project rule, every feature):
	  * Stay inside what the server is expected to check: attack orders within
	    CombatConfig.ATTACK_ORDER.MAX_DISTANCE (120) with margin, movement at the game's own walk /
	    sprint speeds (12 / 32), no gamepass-gated calls without the pass.
	  * The character only WALKS (Humanoid:MoveTo). Never writes CFrame / WalkSpeed / JumpPower.
	  * Only fires what the game's own client fires, with the same arguments, at human rates.
]]

local Players = game:GetService("Players")
local UserInputService = game:GetService("UserInputService")
local VirtualUser = game:GetService("VirtualUser")

local LocalPlayer = Players.LocalPlayer
local genv = getgenv and getgenv() or _G

if genv.ACX_Hub and genv.ACX_Hub.Destroy then
	pcall(genv.ACX_Hub.Destroy)
end

local VERSION = "v0.6"

-- read before any require(): requiring game modules drops this thread's identity (gethui -> nil)
local guiParent = (gethui and gethui()) or game:GetService("CoreGui")
local stopped = false
local connections = {}

local function restoreIdentity()
	local set = setthreadidentity or setidentity or (syn and syn.set_thread_identity)
	if set then
		pcall(set, 8)
	end
end

---------------------------------------------------------------------------------------------------
-- Game access (the same client modules the game uses; require returns the live instances)
---------------------------------------------------------------------------------------------------

local ReplicatedStorage = game:GetService("ReplicatedStorage")
local Services = ReplicatedStorage:WaitForChild("Client"):WaitForChild("services")
local AbilityService = require(Services:WaitForChild("ClientChampionAbilityService"))
local RosterService = require(Services:WaitForChild("ClientRosterService"))
local DataService = require(Services:WaitForChild("ClientDataService"))
local HubWarpService = require(Services:WaitForChild("ClientHubWarpService"))
local PurchaseService = require(Services:WaitForChild("ClientPurchaseService"))
local LiveEventService = require(Services:WaitForChild("ClientLiveEventService"))
local Fusion = require(ReplicatedStorage:WaitForChild("Packages"):WaitForChild("Fusion"))
local World = require(ReplicatedStorage:WaitForChild("Shared"):WaitForChild("ecs"):WaitForChild("world"))
local Comp = require(ReplicatedStorage.Shared:WaitForChild("Components"))
local Packs = require(ReplicatedStorage.Shared:WaitForChild("combat"):WaitForChild("Packs"))
local HostileFocus = require(ReplicatedStorage.Client:WaitForChild("HostileFocus"))
local Replicator = require(ReplicatedStorage.Client:WaitForChild("replicator"))
local Network = require(ReplicatedStorage:WaitForChild("Network"))
local BannerConfig = require(ReplicatedStorage.Config:WaitForChild("BannerConfig"))
local ChampionStorageConfig = require(ReplicatedStorage.Config:WaitForChild("ChampionStorageConfig"))
local SeasonPass = require(ReplicatedStorage.Config:WaitForChild("SeasonPass"))
local OverworldMode = require(ReplicatedStorage.Config:WaitForChild("OverworldMode"))
local BannerRules = require(ReplicatedStorage.Shared:WaitForChild("BannerRules"))
local SummonStand = require(ReplicatedStorage.Shared:WaitForChild("SummonStand"))
local RepairRules = require(ReplicatedStorage.Shared:WaitForChild("RepairRules"))
local VipPass = require(ReplicatedStorage.Shared:WaitForChild("VipPass"))
local LiveEvents = require(ReplicatedStorage.Shared:WaitForChild("LiveEvents"))
local MapGround = require(ReplicatedStorage.Shared:WaitForChild("utils"):WaitForChild("MapGround"))
local QuestContext = require(Services:WaitForChild("ClientQuestContext"))
local QuestLogic = require(ReplicatedStorage.Shared:WaitForChild("QuestLogic"))
local ChestClaimants = require(ReplicatedStorage.Shared:WaitForChild("ChestClaimants"))
local CharacterDefs = require(ReplicatedStorage.Shared:WaitForChild("CharacterDefs"))
local QuestItems = require(ReplicatedStorage.Shared:WaitForChild("QuestItems"))
local TraitDefs = require(ReplicatedStorage.Shared:WaitForChild("TraitDefs"))
local RarityConfig = require(ReplicatedStorage.Config:WaitForChild("RarityConfig"))
local ChampionRules = require(ReplicatedStorage.Shared:WaitForChild("ChampionRules"))
local StatRolls = require(ReplicatedStorage.Shared:WaitForChild("StatRolls"))
local DropVisuals
pcall(function()
	DropVisuals = require(ReplicatedStorage.Client:WaitForChild("drops"):WaitForChild("DropVisuals"))
end)
local RaidMode
local LobbyService
local RaidOfferService
local QuestsConfig
local WeeklyChallengeRewards
local TowerMode
local MatchResultsService
pcall(function()
	RaidMode = require(ReplicatedStorage.Config:WaitForChild("RaidMode"))
	LobbyService = require(Services:WaitForChild("ClientLobbyService"))
	RaidOfferService = require(Services:WaitForChild("ClientRaidOfferService"))
	QuestsConfig = require(ReplicatedStorage.Config:WaitForChild("Quests"))
	WeeklyChallengeRewards = require(ReplicatedStorage.Shared:WaitForChild("WeeklyChallengeRewards"))
	TowerMode = require(ReplicatedStorage.Config:WaitForChild("TowerMode"))
	MatchResultsService = require(Services:WaitForChild("ClientMatchResultsService"))
end)
restoreIdentity()

local CollectionService = game:GetService("CollectionService")

local Players = game:GetService("Players")
local PathfindingService = game:GetService("PathfindingService")
local LocalPlayer = Players.LocalPlayer

local S = {
	autoUlt = false,
	ultsUsed = 0,
	ultStatus = "Off",

	autoFarm = false,
	moveType = "Walk", -- Walk | Tween Teleport (Tween not built: walk only)
	selectedMobs = {}, -- [DisplayName] = true; empty = every enemy of the world
	priority = "Nearest", -- Strongest | Weakest | Nearest
	farmStatus = "Off",
	engages = 0,
	kills = 0,

	farmRadius = false,
	radiusPriority = "Nearest", -- Weakest | Strongest | Nearest | Farthest
	radiusStatus = "Off",
	radiusKills = 0,

	bossFarm = false,
	bossOneShot = false,
	bossWorld = "alien",
	bossMoveType = "Walk", -- Walk | Tween Teleport
	bossStatus = "Off",
	bossKills = 0,

	autoQuest = false,
	questWorld = "pirate",
	questLine = "All", -- "All" (in order) or specific line.id
	questMoveType = "Walk", -- Walk | Tween Teleport
	questStatus = "Off",

	oneShotRun = false,
	runWorld = "pirate",
	selectedRun = "pirate_lieutenant",
	runMoveType = "Walk", -- Walk | Tween Teleport
	runStatus = "Off",

	autoStar = false,
	starBanner = "alien",
	starCount = 10,
	starDelay = 3,
	starAutoWarp = true,
	starStatus = "Off",
	starPulls = 0,
	starChamps = 0,
	starAutoDismantle = false,
	starKeepShinyRarities = { Legendary = true, Mythic = true, Secret = true },
	starDismantleRarities = { Rare = true, Epic = true },
	starDismantled = 0,
	starDismantleStatus = "Off",

	autoTrait = false,
	traitChampionUid = nil,
	traitSlot = TraitDefs.DEFAULT_SLOT,
	targetTraits = {}, -- [traitId] = true
	traitRolls = 0,
	traitStatus = "Off",
	lastRolledTrait = "-",

	magnetDrops = false,
	magnetRadius = 120,

	ascendRunning = false,
	ascendCount = 0,
	ascendStatus = "Idle",

	raidOneShot = false,
	raidLoop = false,
	raidBase = "marines",
	raidTier = 0,
	raidMoveType = "Walk",
	raidClears = 0,
	raidStatus = "Off",

	autoTower = false,
	towerAutoRetry = false,
	towerId = "infinite",
	towerMoveType = "Walk",
	towerFloor = 0,
	towerStatus = "Off",

	antiAfk = true,
	antiAfkBlocked = 0,

	fastSnapTeam = true,
	savedTeams = {}, -- ["Team 1"] = { uid1, uid2, ... }
	modeTeams = { farm = "Current", boss = "Current", raid = "Current", tower = "Current" },

	autoStatReroll = false,
	statChampionUid = nil,
	statLocked = {}, -- [statId] = true
	targetStatGrades = {}, -- [gradeId] = true
	statRollsCount = 0,
	statStatus = "Off",
}

local Settings, saveSettings, showTopBanner

-- the game's own order range (CombatConfig.ATTACK_ORDER.MAX_DISTANCE = 120, flat XZ distance
-- from the character to the pack centroid). The hub orders at 110 and keeps walking up to 25 studs
-- so the champions stay close and start hitting faster.
local ORDER_RANGE = 110
local CLOSE_RANGE = 14
local TWEEN_SPEED = 50 -- safe margin below server anti-clip/speed checks
local DEFAULT_MAGNET_RADIUS = (DropVisuals and DropVisuals.item and DropVisuals.item.magnetRadius) or 20

local function applyMagnet()
	if DropVisuals and DropVisuals.item then
		DropVisuals.item.magnetRadius = S.magnetDrops and S.magnetRadius or DEFAULT_MAGNET_RADIUS
	end
end

local TEAM_SLOTS = { "Team 1", "Team 2", "Team 3", "Team 4" }
local snapMeta = { at = 0, target = nil }

local function resolveModeTeamUids(modeKey)
	local champs = Fusion.peek(DataService.Fusion.Champions) or {}
	local slot = S.modeTeams and S.modeTeams[modeKey] or "Current"
	local raw = (slot ~= "Current" and S.savedTeams and S.savedTeams[slot]) or nil
	if type(raw) == "table" and #raw > 0 then
		local valid = {}
		for _, uid in ipairs(raw) do
			if champs[uid] then
				table.insert(valid, uid)
			end
		end
		if #valid > 0 then
			return valid
		end
	end
	local cur = Fusion.peek(DataService.Fusion.EquippedChampions) or {}
	return table.clone(cur)
end

local function teamMatchesEquipped(uids)
	local eq = Fusion.peek(DataService.Fusion.EquippedChampions) or {}
	if #eq ~= #uids then
		return false
	end
	local set = {}
	for _, u in ipairs(eq) do set[u] = true end
	for _, u in ipairs(uids) do
		if not set[u] then return false end
	end
	return true
end

local function ensureModeTeamEquipped(modeKey)
	local slot = S.modeTeams and S.modeTeams[modeKey] or "Current"
	if slot == "Current" then
		return
	end
	if LocalPlayer:GetAttribute("OverworldCombatState") == "in" then
		return
	end
	local uids = resolveModeTeamUids(modeKey)
	if #uids == 0 or teamMatchesEquipped(uids) then
		return
	end
	pcall(function()
		Network.SetEquippedChampions:FireServer(uids)
	end)
	task.wait(0.35)
end

local function maxChampionDist(rootPos)
	local worst = 0
	for pack in World:query(Comp.Pack) do
		if Packs.isPlayerSide(pack) then
			for _, m in ipairs(Packs.members(pack)) do
				local p = World:get(m, Comp.Position)
				if p then
					local dx, dz = p.X - rootPos.X, p.Z - rootPos.Z
					local d = math.sqrt(dx * dx + dz * dz)
					if d > worst then worst = d end
				end
			end
		end
	end
	return worst
end

local function snapTeamIfLagging(modeKey, target, rootPos)
	if not S.fastSnapTeam then
		return false
	end
	local now = os.clock()
	if snapMeta.target == target or (now - snapMeta.at) < 1.0 then
		return false
	end
	if LocalPlayer:GetAttribute("OverworldCombatState") == "in" then
		return false
	end
	local cDist = maxChampionDist(rootPos)
	if cDist <= 16 then
		return false
	end
	local uids = resolveModeTeamUids(modeKey)
	if #uids == 0 then
		return false
	end
	snapMeta.at = now
	snapMeta.target = target
	pcall(function()
		Network.SetEquippedChampions:FireServer({})
	end)
	local t0 = os.clock()
	while not stopped and os.clock() - t0 < 0.6 do
		local eq = Fusion.peek(DataService.Fusion.EquippedChampions) or {}
		if #eq == 0 then break end
		task.wait(0.03)
	end
	pcall(function()
		Network.SetEquippedChampions:FireServer(uids)
	end)
	local t1 = os.clock()
	while not stopped and os.clock() - t1 < 0.6 do
		local eq = Fusion.peek(DataService.Fusion.EquippedChampions) or {}
		if #eq > 0 then break end
		task.wait(0.03)
	end
	return true
end

local function equippedUids()
	local ok, roster = pcall(Fusion.peek, RosterService.ActiveRoster)
	return ok and type(roster) == "table" and roster or {}
end

---------------------------------------------------------------------------------------------------
-- Auto Ult: presses each equipped champion's ability exactly like its HUD button / hotkey
-- (ClientChampionAbilityService.ActivateBySlotIndex -> UseChampionAbility(uid)), only when the
-- game itself says it is ready: off cooldown, champion active, and a valid target in reach.
-- At most one press per champion per 0.5 s check; never faster than the game's cooldown.
---------------------------------------------------------------------------------------------------

task.spawn(function()
	while not stopped do
		-- during Auto Farm, Farm Radius, Boss Farm, Auto Quest, or One-Shot Run the ults are always on while fighting
		-- (suppressed only during basic_attack_kill quests like ninja_fire_missions_2)
		local inRun = ReplicatedStorage:FindFirstChild("GamemodeState") ~= nil
		local questWantsUlt = S.autoQuest and not (questState and questState.suppressUlt)
		local farmFight = (S.autoFarm or S.farmRadius or S.bossFarm or S.bossOneShot or questWantsUlt or S.oneShotRun or S.raidOneShot or S.raidLoop or S.autoTower) and (inRun or LocalPlayer:GetAttribute("OverworldCombatState") == "in")
		if S.autoUlt or farmFight then
			local roster = equippedUids()
			local readyCount = 0
			for slot, uid in ipairs(roster) do
				local ok, ready = pcall(AbilityService.IsReady, uid)
				if ok and ready then
					readyCount += 1
					pcall(AbilityService.ActivateBySlotIndex, slot)
					S.ultsUsed += 1
					task.wait(0.25)
				end
			end
			S.ultStatus = #roster == 0 and "No champion equipped"
				or (readyCount > 0 and string.format("Used %d ult(s)", readyCount) or "Waiting (cooldown / no target)")
		else
			S.ultStatus = S.autoFarm and "Auto (farm): waiting for a fight" or "Off"
		end
		task.wait(0.5)
	end
end)

---------------------------------------------------------------------------------------------------
-- Auto Star (Banner Summon)
-- Respects server-side distance and rate checks:
--   * Only invokes PullFromBanner when within SummonStand.UNLOCK_REACH (24 studs) of a stand.
--   * If further away and Auto Warp is on, uses ClientHubWarpService.Warp("Summon") (the game's
--     own server-authoritative HubWarp_Request) — never writes CFrame or WalkSpeed.
--   * Enforces a human-rate delay (>= 2s, default 3s) after each InvokeServer returns, matching
--     the game's own Auto-Skip cutscene cadence.
---------------------------------------------------------------------------------------------------

local function isNearBannerStand()
	local ch = LocalPlayer.Character
	local hrp = ch and ch:FindFirstChild("HumanoidRootPart")
	if not hrp then
		return false
	end
	local cityStand = SummonStand.cityBanner()
	if cityStand and SummonStand.isWithinReach(cityStand, hrp.Position) then
		return true
	end
	local worldId = LocalPlayer:GetAttribute("OverworldWorldId")
	if type(worldId) == "string" then
		local areaStand = SummonStand.areaBanner(worldId)
		if areaStand and SummonStand.isWithinReach(areaStand, hrp.Position) then
			return true
		end
	end
	return false
end

local function waitStarSlice(seconds)
	local deadline = os.clock() + seconds
	while not stopped and S.autoStar and os.clock() < deadline do
		task.wait(0.25)
	end
end

task.spawn(function()
	while not stopped do
		if not S.autoStar then
			S.starStatus = "Off"
			task.wait(0.5)
			continue
		end

		if workspace:GetAttribute(SeasonPass.LIVE_ATTRIBUTE) == nil then
			S.starStatus = "Waiting for game data..."
			waitStarSlice(1)
			continue
		end

		local bannerId = S.starBanner
		local cfg = BannerConfig[bannerId]
		if not cfg then
			S.starStatus = "Invalid banner: " .. tostring(bannerId)
			waitStarSlice(1)
			continue
		end

		local prog = {
			cleared = Fusion.peek(DataService.Fusion.ClearedBosses),
			unlocked = Fusion.peek(DataService.Fusion.UnlockedBanners),
			tutorialStep = Fusion.peek(DataService.Fusion.TutorialStep),
		}
		if not BannerRules.isUnlocked(bannerId, prog) then
			S.starStatus = "Banner locked: " .. tostring(bannerId)
			waitStarSlice(1.5)
			continue
		end

		local champs = Fusion.peek(DataService.Fusion.Champions) or {}
		local cap = Fusion.peek(DataService.Fusion.ChampionStorageCapacity)
		if not ChampionStorageConfig.canSummon(champs, cap) then
			S.starStatus = "Storage full"
			waitStarSlice(2)
			continue
		end

		local items = Fusion.peek(DataService.Fusion.Items) or {}
		local currency = cfg.pullCurrency or "gems"
		local balance = items[currency] or 0
		local ownsVip = (Fusion.peek(PurchaseService.OwnedPasses) or {})[VipPass.KEY] == true
		local liveMult = LiveEvents.multiplier(Fusion.peek(LiveEventService.Running), "banner_pull_cost", bannerId)
		local extraPulls = RepairRules.extraPulls(
			Fusion.peek(DataService.Fusion.Repaired),
			Fusion.peek(DataService.Fusion.ExtraPulls)
		)
		local affordable = BannerRules.affordablePulls(cfg, balance, ownsVip, extraPulls, liveMult)
		local count = math.min(math.max(1, math.floor(S.starCount)), affordable)
		if count < 1 then
			S.starStatus = "Not enough " .. tostring(currency)
			waitStarSlice(2)
			continue
		end

		if not isNearBannerStand() then
			if not S.starAutoWarp then
				S.starStatus = "Walk to Summon stand (>24 studs)"
				waitStarSlice(1)
				continue
			end
			if S.autoFarm then
				S.autoFarm = false
			end
			if Fusion.peek(HubWarpService.Busy) then
				S.starStatus = "Waiting for warp..."
				waitStarSlice(0.5)
				continue
			end
			S.starStatus = "Warping to Summon stand..."
			local okWarp, started = pcall(HubWarpService.Warp, "Summon")
			if not okWarp or not started then
				S.starStatus = "Warp cooldown / busy, retrying..."
				waitStarSlice(2)
				continue
			end
			local warpDeadline = os.clock() + 12
			while not stopped and S.autoStar and os.clock() < warpDeadline do
				if not Fusion.peek(HubWarpService.Busy) and isNearBannerStand() then
					break
				end
				task.wait(0.25)
			end
			if not isNearBannerStand() then
				S.starStatus = "Warp did not reach stand"
				waitStarSlice(2)
				continue
			end
			waitStarSlice(0.5)
			if not S.autoStar or stopped then
				continue
			end
		end

		S.starStatus = string.format("Summoning %dx %s...", count, bannerId)
		local ok, res = pcall(function()
			return Network.PullFromBanner:InvokeServer(bannerId, count, nil)
		end)
		if ok and type(res) == "table" and type(res.results) == "table" then
			S.starPulls += 1
			S.starChamps += #res.results
			S.starStatus = string.format("Summoned %dx (%s)", #res.results, bannerId)
			if S.starAutoDismantle and next(S.starDismantleRarities) ~= nil then
				local eq = {}
				for _, u in ipairs(equippedUids()) do
					eq[u] = true
				end
				local toDismantle = {}
				for _, entry in ipairs(res.results) do
					local cd = entry.championData or entry
					local uid = entry.uid or (type(cd) == "table" and cd.uid)
					local cid = type(cd) == "table" and cd.id
					local isShiny = type(cd) == "table" and cd.shiny == true
					if type(uid) == "string" and not eq[uid] and not entry.dismantled and cid then
						local def = CharacterDefs.get and CharacterDefs.get(cid)
						local rar = def and def.rarity
						local keepThisShiny = isShiny and S.starKeepShinyRarities[rar] == true
						if rar and S.starDismantleRarities[rar] and not keepThisShiny then
							table.insert(toDismantle, uid)
						end
					end
				end
				if #toDismantle > 0 then
					task.wait(0.35)
					local okD, resD = pcall(function()
						return Network.DismantleChampions:InvokeServer(toDismantle)
					end)
					if okD and type(resD) == "table" and resD.success ~= false then
						S.starDismantled += #toDismantle
						S.starDismantleStatus = string.format("Dismantled %d", #toDismantle)
					else
						S.starDismantleStatus = "Dismantle failed: " .. tostring(resD)
					end
				else
					S.starDismantleStatus = "Nothing to dismantle"
				end
			end
			waitStarSlice(math.max(2, S.starDelay))
		else
			S.starStatus = "Pull failed: " .. tostring(res)
			waitStarSlice(math.max(4, S.starDelay))
		end
	end
end)

---------------------------------------------------------------------------------------------------
-- Auto Trait: rolls Network.RerollChampionTrait:InvokeServer(uid, slot) sequentially at the
-- fastest safe rate (0.15 s after each server response, zero overlapping calls). Stops instantly
-- when any selected target trait is rolled, or when tokens run out.
---------------------------------------------------------------------------------------------------

task.spawn(function()
	while not stopped do
		if not S.autoTrait then
			if S.traitStatus == "Off" or S.traitStatus:sub(1, 7) == "Rolling" then
				S.traitStatus = "Off"
			end
			task.wait(0.25)
			continue
		end

		local uid = S.traitChampionUid
		if not uid then
			S.traitStatus = "Select a champion first"
			S.autoTrait = false
			continue
		end
		if next(S.targetTraits) == nil then
			S.traitStatus = "Select at least 1 target trait"
			S.autoTrait = false
			continue
		end

		local champs = Fusion.peek(DataService.Fusion.Champions) or {}
		local champ = champs[uid]
		if not champ then
			S.traitStatus = "Champion not found in inventory"
			S.autoTrait = false
			continue
		end

		local slot = S.traitSlot or TraitDefs.DEFAULT_SLOT
		local currentTid = type(champ.traits) == "table" and champ.traits[slot] or nil
		if currentTid and S.targetTraits[currentTid] then
			local def = TraitDefs.tryGet and TraitDefs.tryGet(currentTid)
			local tName = def and (def.displayName .. " (" .. tostring(def.rarity) .. ")") or tostring(currentTid)
			S.lastRolledTrait = tName
			S.traitStatus = "Already has target: " .. tName
			S.autoTrait = false
			continue
		end

		local items = Fusion.peek(DataService.Fusion.Items) or {}
		local currency = TraitDefs.REROLL_CURRENCY or "trait_tokens"
		local cost = TraitDefs.REROLL_COST or 1
		if (items[currency] or 0) < cost then
			S.traitStatus = "Out of " .. tostring(currency)
			S.autoTrait = false
			continue
		end

		S.traitStatus = "Rolling..."
		local ok, res = pcall(function()
			return Network.RerollChampionTrait:InvokeServer(uid, slot)
		end)
		if ok and type(res) == "table" and res.success and res.traitId then
			S.traitRolls += 1
			local def = TraitDefs.tryGet and TraitDefs.tryGet(res.traitId)
			local tName = def and (def.displayName .. " (" .. tostring(def.rarity) .. ")") or tostring(res.traitId)
			S.lastRolledTrait = tName
			if S.targetTraits[res.traitId] then
				S.traitStatus = "Hit target: " .. tName
				S.autoTrait = false
				continue
			end
			S.traitStatus = "Rolling... last: " .. tName
			task.wait(0.15)
		else
			local reason = type(res) == "table" and res.reason or tostring(res)
			S.traitStatus = "Stopped: " .. tostring(reason)
			S.autoTrait = false
		end
	end
end)

---------------------------------------------------------------------------------------------------
-- Enemies: every world's packs live in the ECS at once; PackWorld tells which world a pack is in.
---------------------------------------------------------------------------------------------------

local function myRoot()
	local ch = LocalPlayer.Character
	return ch and ch:FindFirstChild("HumanoidRootPart"), ch and ch:FindFirstChildOfClass("Humanoid")
end

local function flatDist(a, b)
	return Vector3.new(a.X - b.X, 0, a.Z - b.Z).Magnitude
end

local function currentWorld()
	return LocalPlayer:GetAttribute("OverworldWorldId")
end

-- live hostile packs of the current world: { pack, centroid, names = {DisplayName=true}, hp, label }
local function worldPacks()
	local world = currentWorld()
	local list = {}
	for pack in World:query(Comp.Pack) do
		local ok = pcall(function()
			if Packs.isPlayerSide(pack) or not Packs.hasActiveMember(pack) then
				return
			end
			if world and World:get(pack, Comp.PackWorld) ~= world then
				return
			end
			local centroid = Packs.activeCentroid(pack)
			if not centroid then
				return
			end
			local names, charIds, hp, parts = {}, {}, 0, {}
			for _, m in ipairs(Packs.members(pack)) do
				local cur = World:get(m, Comp.CurrentHealth) or 0
				if cur > 0 then
					local n = World:get(m, Comp.DisplayName) or "?"
					names[n] = true
					local cid = World:get(m, Comp.Character)
					if cid then
						charIds[tostring(cid)] = true
					end
					hp += cur
					table.insert(parts, n)
				end
			end
			if hp > 0 then
				table.insert(list, { pack = pack, centroid = centroid, names = names, charIds = charIds, hp = hp, label = table.concat(parts, ", ") })
			end
		end)
	end
	return list
end

-- unique enemy names of the current world (for Select Mob), weakest first
local function worldMobTypes()
	local world = currentWorld()
	local seen, out = {}, {}
	for pack in World:query(Comp.Pack) do
		pcall(function()
			if Packs.isPlayerSide(pack) or (world and World:get(pack, Comp.PackWorld) ~= world) then
				return
			end
			for _, m in ipairs(Packs.members(pack)) do
				local n = World:get(m, Comp.DisplayName)
				if n then
					local maxHp = World:get(m, Comp.MaxHealth) or 0
					local lvl = World:get(m, Comp.CharacterLevel) or 0
					local e = seen[n]
					if not e then
						e = { name = n, maxHp = maxHp, minLvl = lvl, maxLvl = lvl }
						seen[n] = e
						table.insert(out, e)
					else
						e.maxHp = math.max(e.maxHp, maxHp)
						e.minLvl = math.min(e.minLvl, lvl)
						e.maxLvl = math.max(e.maxLvl, lvl)
					end
				end
			end
		end)
	end
	table.sort(out, function(a, b)
		return a.maxHp < b.maxHp
	end)
	return out
end

local function packWanted(info)
	if next(S.selectedMobs) == nil then
		return true
	end
	for n in pairs(info.names) do
		if S.selectedMobs[n] then
			return true
		end
	end
	return false
end

local function isFighting(pack)
	local ok, focus = pcall(HostileFocus.resolve)
	return ok and focus and focus.packSet and focus.packSet[pack] == true
end

local function packAlive(pack)
	local ok, alive = pcall(function()
		return Packs.isLivePack(pack) and Packs.hasActiveMember(pack)
	end)
	return ok and alive
end

-- the same order the game sends when you click a pack (ClientUnitOrderService.submitOrder)
local function engage(pack)
	local ok, serverId = pcall(Replicator.get_server_entity, Replicator, pack)
	if not ok or not serverId then
		return false
	end
	Network.EngagePack:FireServer(serverId)
	S.engages += 1
	return true
end

---------------------------------------------------------------------------------------------------
-- Walker (smooth): a Heartbeat loop re-issues Humanoid:MoveTo every frame toward the current path
-- waypoint and switches to the next one before arriving, so the character never stops between
-- waypoints. The path is computed in the background (the character keeps walking straight while
-- it computes). Speed is the game's own (WalkSpeed / sprint untouched, no CFrame writes).
-- Boost: on long straight stretches it presses the game's own Jump and Dash
-- (ClientMovementService.Dash.RequestDash = the Dash key; DoubleJump not used), like a player.
---------------------------------------------------------------------------------------------------

local RunService = game:GetService("RunService")
local DashMod
pcall(function()
	DashMod = require(Services:WaitForChild("ClientMovementService"):WaitForChild("Dash"))
end)
restoreIdentity()

S.dashBoost = true
S.dashes = 0

local Walker = {
	active = false,
	goal = nil,
	pathGoal = nil,
	waypoints = nil,
	index = 1,
	computing = false,
	pathAt = 0,
	lastPos = nil,
	stuckOrigin = nil,
	stuckSince = nil,
	unstuckUntil = 0,
	unstuckTarget = nil,
	unstuckSide = 1,
	lastDash = 0,
	lastClimbJump = 0,
	noBoostWithin = 0, -- no dash when closer than this to the goal (set by the farm)
	moveType = nil, -- optional override ("Walk" | "Tween Teleport"); nil uses S.moveType
	tweenCooldownUntil = 0,
}

local function computePath(from, goal)
	if Walker.computing then
		return
	end
	Walker.computing = true
	task.spawn(function()
		local path = PathfindingService:CreatePath({ AgentRadius = 3.5, AgentHeight = 5, AgentCanJump = true, WaypointSpacing = 10 })
		local ok = pcall(function()
			path:ComputeAsync(from, goal)
		end)
		if Walker.active and Walker.goal then
			if ok and path.Status == Enum.PathStatus.Success then
				Walker.waypoints = path:GetWaypoints()
				Walker.index = math.min(2, #Walker.waypoints)
			else
				Walker.waypoints = nil -- no path: straight line to the goal
			end
			Walker.pathGoal, Walker.pathAt = goal, os.clock()
		end
		Walker.computing = false
	end)
end

-- straight distance ahead along the path from the current waypoint, until it turns > 20 degrees
local function straightRunAhead(rootPos)
	local wps = Walker.waypoints
	if not wps then
		return Walker.goal and flatDist(Walker.goal, rootPos) or 0
	end
	local first = wps[Walker.index]
	if not first then
		return 0
	end
	local dir = Vector3.new(first.Position.X - rootPos.X, 0, first.Position.Z - rootPos.Z)
	if dir.Magnitude < 0.1 then
		return 0
	end
	dir = dir.Unit
	local run, prev = flatDist(first.Position, rootPos), first.Position
	for i = Walker.index + 1, #wps do
		local wp = wps[i]
		if wp.Action == Enum.PathWaypointAction.Jump then
			break
		end
		local seg = Vector3.new(wp.Position.X - prev.X, 0, wp.Position.Z - prev.Z)
		if seg.Magnitude > 0.1 then
			if seg.Unit:Dot(dir) < 0.94 or math.abs(wp.Position.Y - prev.Y) > 4 then
				break
			end
			run += seg.Magnitude
		end
		prev = wp.Position
	end
	return run
end

function Walker.stop()
	if not Walker.active then
		return
	end
	Walker.active, Walker.goal, Walker.waypoints, Walker.pathGoal = false, nil, nil, nil
	local root, hum = myRoot()
	if root and hum then
		hum:MoveTo(root.Position)
	end
end

-- called by the farm every tick with the current goal; the Heartbeat loop does the walking
function Walker.step(goal, noBoostWithin, moveType)
	Walker.goal = goal
	Walker.noBoostWithin = noBoostWithin or 0
	Walker.moveType = moveType
	if not Walker.active then
		Walker.active = true
		Walker.waypoints, Walker.pathGoal, Walker.stuckSince, Walker.stuckOrigin, Walker.lastPos = nil, nil, nil, nil, nil
	end
end

local tweenRayParams = RaycastParams.new()
tweenRayParams.FilterType = Enum.RaycastFilterType.Exclude
local tweenRayChar = nil

table.insert(connections, RunService.Heartbeat:Connect(function(dt)
	if not Walker.active or not Walker.goal then
		return
	end
	local root, hum = myRoot()
	if not root or not hum or hum.Health <= 0 then
		return
	end
	local now = os.clock()
	local goal = Walker.goal
	local pos = root.Position

	-- (re)path: first time, goal moved, every 4 s, or stuck
	if not Walker.pathGoal or flatDist(Walker.pathGoal, goal) > 20 or now - Walker.pathAt > 4 then
		computePath(pos, goal)
	end

	local activeMoveType = Walker.moveType or S.moveType

	-- current point to walk to
	local target = goal
	local wps = Walker.waypoints
	if wps then
		local wp = wps[Walker.index]
		-- switch waypoint before arriving (no stop), also if already passed it
		while wp and Walker.index < #wps do
			local d = flatDist(wp.Position, pos)
			local nextWp = wps[Walker.index + 1]
			local passed = nextWp and flatDist(nextWp.Position, pos) < flatDist(nextWp.Position, wp.Position)
			if d < 6 or passed then
				if activeMoveType == "Walk" and wp.Action == Enum.PathWaypointAction.Jump then
					hum.Jump = true
				end
				Walker.index += 1
				wp = wps[Walker.index]
			else
				break
			end
		end
		if wp then
			target = wp.Position
			if activeMoveType == "Walk" and wp.Action == Enum.PathWaypointAction.Jump and flatDist(wp.Position, pos) < 8 then
				hum.Jump = true
			end
		end
	end

	if activeMoveType == "Tween Teleport" then
		-- Detect server rubberband/snapback (> 22 studs in one frame) and cool down to Walk
		if Walker.lastPos and (pos - Walker.lastPos).Magnitude > 22 then
			Walker.tweenCooldownUntil = now + 2.5
			Walker.waypoints = nil
			Walker.pathGoal = nil
		end
		if wps and now >= (Walker.tweenCooldownUntil or 0) then
			local flatVec = Vector3.new(target.X - pos.X, 0, target.Z - pos.Z)
			local flatMag = flatVec.Magnitude
			if flatMag > 0.25 then
				local stepDist = math.min(TWEEN_SPEED * math.min(dt, 0.05), flatMag)
				local dir = flatVec / flatMag
				if tweenRayChar ~= LocalPlayer.Character then
					tweenRayChar = LocalPlayer.Character
					tweenRayParams.FilterDescendantsInstances = tweenRayChar and { tweenRayChar } or {}
				end
				local wallHit = workspace:Raycast(Vector3.new(pos.X, pos.Y + 0.5, pos.Z), dir * (stepDist + 2.5), tweenRayParams)
				local blocked = wallHit and wallHit.Instance and wallHit.Instance.CanCollide
				local nextXZ = Vector3.new(pos.X + dir.X * stepDist, pos.Y, pos.Z + dir.Z * stepDist)
				local standHeight = hum.HipHeight + root.Size.Y / 2
				local ground = MapGround.find(nextXZ, { above = 5, below = 16, exclude = { LocalPlayer.Character } })
				local targetY = ground and (ground.Position.Y + standHeight) or nil
				local steep = targetY and math.abs(targetY - pos.Y) > 6
				if not blocked and targetY and not steep then
					local nextY = pos.Y + math.clamp(targetY - pos.Y, -stepDist, stepDist)
					local nextPos = Vector3.new(nextXZ.X, nextY, nextXZ.Z)
					root.AssemblyLinearVelocity = Vector3.zero
					root.AssemblyAngularVelocity = Vector3.zero
					root.CFrame = CFrame.lookAt(nextPos, Vector3.new(target.X, nextY, target.Z))
					Walker.lastPos = root.Position
					return
				end
			else
				Walker.lastPos = root.Position
				return
			end
		end
	end

	-- if currently sidestepping an obstacle (pole/corner), walk to the sidestep point first
	if now < Walker.unstuckUntil and Walker.unstuckTarget then
		hum:MoveTo(Walker.unstuckTarget)
		Walker.lastPos = pos
		return
	end

	hum:MoveTo(target)

	-- climb jump: if the target/waypoint is higher (hill/mountain), jump periodically to climb
	if (target.Y - pos.Y > 3.5 or goal.Y - pos.Y > 6) and now - Walker.lastClimbJump > 0.55 then
		Walker.lastClimbJump = now
		hum.Jump = true
	end

	-- boost: chain the game's Dash (DASH_DURATION = 0.5s) on straight stretches, ground or air
	if S.dashBoost and DashMod and now - Walker.lastDash > 0.55 and not DashMod.IsActive() then
		local toGoal = flatDist(goal, pos)
		if toGoal > Walker.noBoostWithin + 25 and straightRunAhead(pos) > 25 then
			local st = hum:GetState()
			if st == Enum.HumanoidStateType.Running or st == Enum.HumanoidStateType.RunningNoPhysics then
				Walker.lastDash = now
				hum.Jump = true
				task.delay(0.12, function()
					if Walker.active and S.dashBoost then
						pcall(DashMod.RequestDash)
						S.dashes += 1
					end
				end)
			elseif st == Enum.HumanoidStateType.Freefall or st == Enum.HumanoidStateType.Jumping then
				Walker.lastDash = now
				pcall(DashMod.RequestDash)
				S.dashes += 1
			end
		end
	end

	-- stuck: moved less than 2 studs from anchor in 1.2 s -> sidestep left/right + jump and re-path
	if not Walker.stuckOrigin then
		Walker.stuckOrigin, Walker.stuckSince = pos, now
	elseif (pos - Walker.stuckOrigin).Magnitude >= 2 then
		Walker.stuckOrigin, Walker.stuckSince = pos, now
	elseif now - Walker.stuckSince > 1.2 then
		local fwd = Vector3.new(target.X - pos.X, 0, target.Z - pos.Z)
		fwd = fwd.Magnitude > 0.1 and fwd.Unit or Vector3.new(1, 0, 0)
		local side = Vector3.new(-fwd.Z, 0, fwd.X) * Walker.unstuckSide
		Walker.unstuckSide = -Walker.unstuckSide
		Walker.unstuckTarget = pos + side * 10 - fwd * 3
		Walker.unstuckUntil = now + 0.55
		hum.Jump = true
		task.delay(0.2, function()
			if Walker.active and hum and hum.Parent and hum.Health > 0 then
				hum.Jump = true
			end
		end)
		Walker.pathGoal = nil
		Walker.stuckOrigin, Walker.stuckSince = pos, now
	end
	Walker.lastPos = pos
end))

---------------------------------------------------------------------------------------------------
-- Auto Farm: pick a pack (selected enemies, by priority), walk until it is inside the order range,
-- send the game's click order (EngagePack), stay while the champions fight. If the order was not
-- taken (pack not in the fight after 2.5 s), click again - at most once every 2.5 s.
-- Drops are claimed by the game itself (ClaimDrop, magnet 15 / autoCollect).
---------------------------------------------------------------------------------------------------

local farm = { target = nil, label = "", orderedAt = 0, pickedAt = 0, skip = {}, walking = false, wasFighting = false, lastWorld = nil }

local function scorePack(info, rootPos)
	if S.priority == "Strongest" then
		return -info.hp
	elseif S.priority == "Weakest" then
		return info.hp
	end
	return flatDist(info.centroid, rootPos)
end

local function pickTarget(rootPos)
	local best, bestScore
	local now = os.clock()
	for _, info in ipairs(worldPacks()) do
		if packWanted(info) and not (farm.skip[info.pack] and farm.skip[info.pack] > now) then
			local sc = scorePack(info, rootPos)
			-- equal priority: nearer first
			if not best or sc < bestScore or (sc == bestScore and flatDist(info.centroid, rootPos) < flatDist(best.centroid, rootPos)) then
				best, bestScore = info, sc
			end
		end
	end
	return best
end

task.spawn(function()
	while not stopped do
		local ok, err = pcall(function()
			if not S.autoFarm then
				if farm.walking then
					Walker.stop()
					farm.walking = false
				end
				farm.target = nil
				S.farmStatus = "Off"
				return
			end
			local root, hum = myRoot()
			if not root or not hum or hum.Health <= 0 then
				S.farmStatus = "Waiting for the character"
				return
			end
			local combat = LocalPlayer:GetAttribute("OverworldCombatState")
			if combat == "down" then
				if farm.walking then
					Walker.stop()
					farm.walking = false
				end
				farm.target = nil
				S.farmStatus = "Team down: waiting for the revive"
				return
			end

			local world = currentWorld()
			if world and farm.lastWorld and world ~= farm.lastWorld then
				table.clear(S.selectedMobs)
				table.clear(farm.skip)
				farm.target = nil
				farm.wasFighting = false
			end
			if world then
				farm.lastWorld = world
			end

			-- target finished?
			if farm.target and not packAlive(farm.target) then
				if farm.wasFighting then
					S.kills += 1
				end
				farm.target = nil
				farm.wasFighting = false
			end
			-- a fight we did not pick (an enemy pulled us): finish it first
			if not farm.target then
				local okF, focus = pcall(HostileFocus.resolve)
				if okF and focus and focus.packSet then
					for p in pairs(focus.packSet) do
						if packAlive(p) then
							farm.target, farm.label, farm.pickedAt, farm.orderedAt, farm.wasFighting = p, "enemy that engaged you", os.clock(), os.clock(), true
							break
						end
					end
				end
			end
			if not farm.target then
				local info = pickTarget(root.Position)
				if not info then
					if farm.walking then
						Walker.stop()
						farm.walking = false
					end
					S.farmStatus = next(S.selectedMobs) and "No selected enemy alive in this world" or "No enemy in this world"
					return
				end
				farm.target, farm.label, farm.pickedAt, farm.orderedAt, farm.wasFighting = info.pack, info.label, os.clock(), 0, false
			end

			local now = os.clock()
			-- give up on a pack that takes too long (blocked path, stuck fight) for 30 s
			if now - farm.pickedAt > 90 then
				farm.skip[farm.target] = now + 30
				farm.target = nil
				S.farmStatus = "Target timed out: picking another"
				return
			end

			local centroid = Packs.activeCentroid(farm.target)
			if not centroid then
				farm.target = nil
				return
			end
			local dist = flatDist(centroid, root.Position)
			local fighting = isFighting(farm.target)

			if not fighting then
				ensureModeTeamEquipped("farm")
			end

			if fighting then
				farm.wasFighting = true
				if dist > CLOSE_RANGE then
					farm.walking = true
					Walker.step(centroid, CLOSE_RANGE)
				elseif farm.walking then
					Walker.stop()
					farm.walking = false
				end
				-- If we arrived next to the mob but champions are still trailing behind (not yet engaged), snap team!
				if dist <= CLOSE_RANGE + 8 then
					local okHF, focusInfo = pcall(HostileFocus.resolve)
					if okHF and focusInfo and focusInfo.phase ~= "engaged" then
						if snapTeamIfLagging("farm", farm.target, root.Position) then
							engage(farm.target)
							farm.orderedAt = os.clock()
						end
					end
				end
				S.farmStatus = string.format("Fighting %s (%.0f studs)", farm.label, dist)
				return
			end

			if dist <= ORDER_RANGE then
				-- When Fast Snap Team is ON and we are still far from the mob (> 22 studs) with lagging champions,
				-- wait until arrival before engaging so OverworldCombatState stays "out" and SetEquippedChampions can snap them right around us!
				local waitToSnap = S.fastSnapTeam and dist > CLOSE_RANGE + 8 and maxChampionDist(root.Position) > 16
				if dist <= CLOSE_RANGE + 8 then
					if farm.walking then
						Walker.stop()
						farm.walking = false
					end
					if snapTeamIfLagging("farm", farm.target, root.Position) then
						engage(farm.target)
						farm.orderedAt = os.clock()
					elseif now - farm.orderedAt >= 0.8 then
						if engage(farm.target) then
							farm.orderedAt = now
						end
					end
				elseif not waitToSnap and now - farm.orderedAt >= 0.8 then
					if engage(farm.target) then
						farm.orderedAt = now
					end
				end
				S.farmStatus = string.format(waitToSnap and "Moving to %s (%.0f studs)" or "Attacking %s (%.0f studs)", farm.label, dist)
			end
			if dist > CLOSE_RANGE then
				farm.walking = true
				Walker.step(centroid, CLOSE_RANGE)
				if dist > ORDER_RANGE then
					S.farmStatus = string.format("Walking to %s (%.0f studs)", farm.label, dist)
				end
			end
		end)
		if not ok then
			S.farmStatus = "Error: " .. tostring(err):sub(1, 80)
		end
		task.wait(0.08)
	end
end)

---------------------------------------------------------------------------------------------------
-- Farm Radius: stationary AoE-style farm inside ORDER_RANGE (110 studs). Never moves the player.
-- Locks onto the chosen pack until it dies, unless the user changes radiusPriority (which
-- immediately switches to the top pack for the new priority).
---------------------------------------------------------------------------------------------------

local radiusState = { target = nil, label = "", orderedAt = 0, wasFighting = false, lastPriority = nil }

local function scoreRadiusPack(info, rootPos)
	if S.radiusPriority == "Strongest" then
		return -info.hp
	elseif S.radiusPriority == "Weakest" then
		return info.hp
	elseif S.radiusPriority == "Farthest" then
		return -flatDist(info.centroid, rootPos)
	end
	return flatDist(info.centroid, rootPos)
end

local function pickRadiusTarget(rootPos)
	local best, bestScore
	for _, info in ipairs(worldPacks()) do
		local d = flatDist(info.centroid, rootPos)
		if d <= ORDER_RANGE and packWanted(info) then
			local sc = scoreRadiusPack(info, rootPos)
			if not best or sc < bestScore or (sc == bestScore and d < flatDist(best.centroid, rootPos)) then
				best, bestScore = info, sc
			end
		end
	end
	return best
end

task.spawn(function()
	while not stopped do
		local ok, err = pcall(function()
			if not S.farmRadius then
				radiusState.target = nil
				radiusState.wasFighting = false
				radiusState.lastPriority = nil
				S.radiusStatus = "Off"
				return
			end
			local root, hum = myRoot()
			if not root or not hum or hum.Health <= 0 then
				S.radiusStatus = "Waiting for the character"
				return
			end
			if LocalPlayer:GetAttribute("OverworldCombatState") == "down" then
				radiusState.target = nil
				radiusState.wasFighting = false
				S.radiusStatus = "Team down: waiting for the revive"
				return
			end

			-- if priority changed, immediately switch to the best pack for the new priority
			if radiusState.lastPriority ~= S.radiusPriority then
				radiusState.lastPriority = S.radiusPriority
				local nextInfo = pickRadiusTarget(root.Position)
				if nextInfo then
					if nextInfo.pack ~= radiusState.target then
						radiusState.target = nextInfo.pack
						radiusState.label = nextInfo.label
						radiusState.orderedAt = 0
						radiusState.wasFighting = false
					end
				else
					radiusState.target = nil
					radiusState.wasFighting = false
				end
			end

			-- current target died?
			if radiusState.target and not packAlive(radiusState.target) then
				if radiusState.wasFighting then
					S.radiusKills += 1
				end
				radiusState.target = nil
				radiusState.wasFighting = false
			end

			-- pick a new target inside ORDER_RANGE if none locked
			if not radiusState.target then
				local info = pickRadiusTarget(root.Position)
				if not info then
					S.radiusStatus = string.format("No mob within %d studs", ORDER_RANGE)
					return
				end
				radiusState.target = info.pack
				radiusState.label = info.label
				radiusState.orderedAt = 0
				radiusState.wasFighting = false
			end

			local centroid = Packs.activeCentroid(radiusState.target)
			if not centroid then
				radiusState.target = nil
				radiusState.wasFighting = false
				return
			end

			local dist = flatDist(centroid, root.Position)
			local fighting = isFighting(radiusState.target)
			if fighting then
				radiusState.wasFighting = true
				S.radiusStatus = string.format("Fighting %s (%.0f studs)", radiusState.label, dist)
				return
			end

			if dist > ORDER_RANGE then
				-- mob wandered out of range before combat started
				radiusState.target = nil
				radiusState.wasFighting = false
				S.radiusStatus = "Target left range: picking another"
				return
			end

			local now = os.clock()
			if now - radiusState.orderedAt >= 2.5 then
				if engage(radiusState.target) then
					radiusState.orderedAt = now
				end
			end
			S.radiusStatus = string.format("Attacking %s (%.0f studs)", radiusState.label, dist)
		end)
		if not ok then
			S.radiusStatus = "Error: " .. tostring(err):sub(1, 80)
		end
		task.wait(0.2)
	end
end)

---------------------------------------------------------------------------------------------------
-- Boss Farm: full loop between Overworld (ChallengeBoss) and Boss/Run server (kill + vote lobby).
-- Persists bossFarm/bossWorld/bossMoveType in ACX_hub_config.json and reloads via queue_on_teleport.
-- Turn Boss Farm OFF while inside the Boss room to stop the loop cleanly before returning.
---------------------------------------------------------------------------------------------------

local bossState = { target = nil, orderedAt = 0, walking = false, openedChests = {}, clearedAt = 0 }

local function findOpenableChest(rootPos)
	local best, bestDist, bestId, bestPos
	local items = Fusion.peek(DataService.Fusion.Items) or {}
	for _, inst in ipairs(CollectionService:GetTagged("Chest")) do
		local cid = inst:GetAttribute("ChestId")
		if cid and not bossState.openedChests[cid] then
			local may = true
			pcall(function()
				may = ChestClaimants.mayClaim(inst:GetAttribute(ChestClaimants.ATTRIBUTE), LocalPlayer.UserId)
			end)
			if may then
				local keyId = inst:GetAttribute(ChestClaimants.KEY_ATTRIBUTE)
				local canOpen = true
				if type(keyId) == "string" and keyId ~= "" then
					pcall(function()
						canOpen = ChestClaimants.opensFor(
							inst:GetAttribute(ChestClaimants.FREE_ATTRIBUTE),
							LocalPlayer.UserId,
							items[keyId] or 0
						)
					end)
				end
				if canOpen then
					local pos = inst:IsA("Model") and inst:GetPivot().Position or (inst:IsA("BasePart") and inst.Position or nil)
					if pos then
						local d = flatDist(pos, rootPos)
						if not best or d < bestDist then
							best, bestDist, bestId, bestPos = inst, d, cid, pos
						end
					end
				end
			end
		end
	end
	return best, bestId, bestPos, bestDist
end

-- Auto-dismiss reward popups during Boss Farm / Auto Quest so MatchResults_SetVote("lobby", 1) fires faster
pcall(function()
	if Network.ResourcesGet_Show and Network.ResourcesGet_Dismissed then
		table.insert(connections, Network.ResourcesGet_Show.OnClientEvent:Connect(function(_, opts)
			if not stopped and (S.bossFarm or S.bossOneShot or S.autoQuest) then
				local popupId = type(opts) == "table" and opts.id or nil
				task.delay(0.4, function()
					if not stopped and (S.bossFarm or S.bossOneShot or S.autoQuest) then
						pcall(function()
							Network.ResourcesGet_Dismissed:FireServer(popupId)
						end)
					end
				end)
			end
		end))
	end
end)

task.spawn(function()
	local runHadBoss = false
	while not stopped do
		local ok, err = pcall(function()
			local bossActive = S.bossFarm or S.bossOneShot
			if not bossActive then
				if bossState.walking then
					Walker.stop()
					bossState.walking = false
				end
				bossState.target = nil
				runHadBoss = false
				S.bossStatus = "Off"
				return
			end
			local root, hum = myRoot()
			if not root or not hum or hum.Health <= 0 then
				S.bossStatus = "Waiting for the character"
				return
			end

			-- Inside the Boss/Run server: fight the boss, then vote lobby to loop
			local gs = ReplicatedStorage:FindFirstChild("GamemodeState")
			if gs and not currentWorld() then
				local label = tostring(gs:GetAttribute("StageLabel") or gs:GetAttribute("ActivityId") or "Boss")
				local packs = worldPacks()
				if #packs > 0 then
					runHadBoss = true
					if bossState.target and not packAlive(bossState.target) then
						bossState.target = nil
					end
					if not bossState.target then
						local best, bestDist
						for _, info in ipairs(packs) do
							local d = flatDist(info.centroid, root.Position)
							if not best or d < bestDist then
								best, bestDist = info, d
							end
						end
						if best then
							bossState.target = best.pack
							bossState.orderedAt = 0
						end
					end
					if bossState.target then
						local centroid = Packs.activeCentroid(bossState.target)
						if centroid then
							local dist = flatDist(centroid, root.Position)
							if isFighting(bossState.target) then
								if dist > CLOSE_RANGE then
									bossState.walking = true
									Walker.step(centroid, CLOSE_RANGE, S.bossMoveType)
								elseif bossState.walking then
									Walker.stop()
									bossState.walking = false
								end
								S.bossStatus = string.format("%s: fighting (%.0f studs)", label, dist)
								return
							end
							if dist <= ORDER_RANGE then
								local now = os.clock()
								if now - bossState.orderedAt >= 2.5 then
									if engage(bossState.target) then
										bossState.orderedAt = now
									end
								end
							end
							if dist > CLOSE_RANGE then
								bossState.walking = true
								Walker.step(centroid, CLOSE_RANGE, S.bossMoveType)
								S.bossStatus = string.format("%s: moving (%.0f studs)", label, dist)
							elseif bossState.walking then
								Walker.stop()
								bossState.walking = false
							end
						end
					end
					return
				end

				local rem = gs:GetAttribute("EnemiesRemaining")
				if rem == 0 or runHadBoss then
					if bossState.clearedAt == 0 then
						bossState.clearedAt = os.clock()
					end
					-- Look for Boss chest(s) and open them before voting Return
					local chest, chestId, chestPos, chestDist = findOpenableChest(root.Position)
					if chest and chestId and chestPos then
						if chestDist > 12 then
							bossState.walking = true
							Walker.step(chestPos, 10, S.bossMoveType)
							S.bossStatus = string.format("%s: moving to chest (%.0f studs)", label, chestDist)
							return
						end
						if bossState.walking then
							Walker.stop()
							bossState.walking = false
						end
						S.bossStatus = label .. ": opening chest..."
						bossState.openedChests[chestId] = true
						pcall(function()
							Network.OpenChest:FireServer(chestId)
						end)
						task.wait(1.0)
						return
					end
					if bossState.walking then
						Walker.stop()
						bossState.walking = false
					end
					-- Give chests up to 9 s to spawn after Boss death (2 s after opening to catch multi-chests/drops)
					local anyOpened = next(bossState.openedChests) ~= nil
					local waitLimit = anyOpened and 2.0 or 9.0
					if os.clock() - bossState.clearedAt < waitLimit then
						S.bossStatus = label .. (anyOpened and ": collecting chest rewards..." or ": waiting for chest...")
						return
					end
					if runHadBoss then
						S.bossKills += 1
						runHadBoss = false
					end
					if S.bossOneShot and not S.bossFarm then
						Settings.bossOneShot = false
						saveSettings()
						S.bossStatus = label .. " cleared! Returning (1x done)..."
					else
						S.bossStatus = label .. " cleared! Voting Return..."
					end
					pcall(function()
						Network.MatchResults_SetVote:FireServer("lobby", 1)
					end)
					task.wait(2)
				else
					if bossState.walking then
						Walker.stop()
						bossState.walking = false
					end
					bossState.clearedAt = 0
					S.bossStatus = label .. ": waiting for boss..."
				end
				return
			end

			-- In the Overworld: travel to bossWorld if needed, warp to gate, and ChallengeBoss
			ensureModeTeamEquipped("boss")
			if next(bossState.openedChests) ~= nil then
				table.clear(bossState.openedChests)
			end
			local targetWorld = S.bossWorld or currentWorld() or "alien"
			if currentWorld() ~= targetWorld then
				S.bossStatus = "Traveling to " .. targetWorld .. "..."
				pcall(function()
					Network.Overworld_Travel:InvokeServer(targetWorld)
				end)
				task.wait(2.5)
				return
			end
			S.bossStatus = "Warping to " .. targetWorld .. " Boss gate..."
			if not Fusion.peek(HubWarpService.Busy) then
				pcall(HubWarpService.Warp, "gate:" .. targetWorld)
				local wEnd = os.clock() + 8
				while not stopped and (S.bossFarm or S.bossOneShot) and Fusion.peek(HubWarpService.Busy) and os.clock() < wEnd do
					task.wait(0.25)
				end
			end
			if (S.bossFarm or S.bossOneShot) and not stopped then
				S.bossStatus = "Challenging " .. targetWorld .. " Boss..."
				local okB, resB = pcall(function()
					return Network.ChallengeBoss:InvokeServer(targetWorld)
				end)
				S.bossStatus = okB and ("Challenge sent (" .. tostring(resB) .. ")") or ("Error: " .. tostring(resB))
				task.wait(4)
			end
		end)
		if not ok then
			S.bossStatus = "Error: " .. tostring(err):sub(1, 80)
		end
		task.wait(0.25)
	end
end)

---------------------------------------------------------------------------------------------------
-- Auto Quest (World 1: alien) — follows QuestLogic.worldLinesHere("alien", ctx) in order:
--   1. alien_scout_missions (2 steps)
--   2. alien_soldier_missions (4 steps)
--   3. alien_researcher_quests (3 steps)
-- Automatically accepts, farms overworld objectives, feeds/repairs, and claims ready quests.
-- Steps requiring instanced runs/boss/evolution are reported cleanly while continuing other lines.
---------------------------------------------------------------------------------------------------

local questState = { target = nil, orderedAt = 0, walking = false, acceptBlocked = {}, clearedAt = 0, foundItems = {}, suppressUlt = false, lastPinned = nil }
local questVisuals = {} -- [Instance] = { hl = Highlight, bb = BillboardGui, lbl = TextLabel }
local runQuestCombat

local function pinOnlyQuest(qid)
	if not qid or not Network.PinQuest or not Network.UnpinQuest then
		return
	end
	local pinned = Fusion.peek(DataService.Fusion.PinnedQuests) or {}
	if questState.lastPinned == qid and #pinned == 1 and pinned[1] == qid then
		return
	end
	local alreadyPinned = false
	for _, id in ipairs(pinned) do
		if id == qid then
			alreadyPinned = true
		else
			pcall(function()
				Network.UnpinQuest:FireServer(id)
			end)
		end
	end
	if not alreadyPinned then
		pcall(function()
			Network.PinQuest:FireServer(qid, nil)
		end)
	end
	questState.lastPinned = qid
end

local function ensureElementEquipped(elementName)
	local champs = Fusion.peek(DataService.Fusion.Champions) or {}
	local roster = equippedUids()
	for _, uid in ipairs(roster) do
		local c = champs[uid]
		local def = c and CharacterDefs.get and CharacterDefs.get(c.id)
		if def and def.element == elementName then
			return true
		end
	end
	-- Find a champion in inventory with the required element and swap into last slot
	local candidateUid
	for uid, c in pairs(champs) do
		local def = type(c) == "table" and CharacterDefs.get and CharacterDefs.get(c.id)
		if def and def.element == elementName then
			candidateUid = uid
			break
		end
	end
	if not candidateUid then
		return false
	end
	local newRoster = table.clone(roster)
	if #newRoster == 0 then
		newRoster[1] = candidateUid
	else
		newRoster[#newRoster] = candidateUid
	end
	pcall(function()
		Network.SetEquippedChampions:FireServer(newRoster)
	end)
	task.wait(0.8)
	return true
end

local function collectQuestItem(rootPos, idSubstring, label, qid)
	local idAttr = QuestItems.ID_ATTRIBUTE or "QuestItemId"
	local bestInst, bestId, bestPos, bestDist, bestPrompt
	for _, inst in ipairs(CollectionService:GetTagged("QuestItem")) do
		local itemId = inst:GetAttribute(idAttr)
		local prompt = inst:FindFirstChildWhichIsA("ProximityPrompt", true)
		if type(itemId) == "string" and string.find(itemId, idSubstring, 1, true) and prompt and prompt.Enabled then
			local pos = inst:IsA("Model") and inst:GetPivot().Position or (inst:IsA("BasePart") and inst.Position or nil)
			if pos then
				local d = (pos - rootPos).Magnitude
				if not bestDist or d < bestDist then
					bestInst, bestId, bestPos, bestDist, bestPrompt = inst, itemId, pos, d, prompt
				end
			end
		end
	end
	if bestInst and bestId and bestPos and bestPrompt then
		if bestDist > 6 then
			questState.walking = true
			Walker.step(bestPos, 4, S.questMoveType)
			S.questStatus = string.format("%s: moving to %s (%.0f studs)", label, bestId, bestDist)
		else
			if questState.walking then
				Walker.stop()
				questState.walking = false
			end
			S.questStatus = label .. ": collecting " .. bestId .. "..."
			local okF, r1, r2 = pcall(function()
				return Network.FindQuestItem:InvokeServer(qid)
			end)
			if okF and r1 == false and type(r2) == "table" and tostring(r2.template or ""):find("Clear", 1, true) then
				-- Enemies guarding the quest item must be defeated first
				runQuestCombat(bestPos, nil, label .. " (clearing guards)")
				return
			end
			if (not okF or r1 == false) and type(fireproximityprompt) == "function" then
				pcall(fireproximityprompt, bestPrompt)
			end
			task.wait(1.0)
		end
	else
		S.questStatus = label .. ": searching for item..."
	end
end

local function launchQuestMission(missionId, label)
	if questState.walking then
		Walker.stop()
		questState.walking = false
	end
	S.questStatus = "Launching mission: " .. label .. "..."
	pcall(function()
		Network.Lobby_SetChosenMission:FireServer(missionId)
	end)
	task.wait(0.6)
	pcall(function()
		Network.Lobby_SetReady:FireServer(true, 1)
	end)
	task.wait(4)
end

local function clearQuestVisuals()
	for inst, v in pairs(questVisuals) do
		pcall(function()
			if v.hl then v.hl:Destroy() end
			if v.bb then v.bb:Destroy() end
		end)
		questVisuals[inst] = nil
	end
end

local function updateQuestItemTracker(rootPos)
	local okCtx, ctx = pcall(Fusion.peek, QuestContext)
	local qp = okCtx and type(ctx) == "table" and (ctx.questProgress or {}) or {}
	local active = (qp.pirate_hunter_missions_1 ~= nil) or (qp.ninja_lightning_missions_1 ~= nil) or (qp.city_veils_quests_2 ~= nil)
	if not active then
		if next(questVisuals) ~= nil then
			clearQuestVisuals()
		end
		return
	end
	local seen = {}
	local idAttr = QuestItems.ID_ATTRIBUTE or "QuestItemId"
	for _, inst in ipairs(CollectionService:GetTagged("QuestItem")) do
		local prompt = inst:FindFirstChildWhichIsA("ProximityPrompt", true)
		local itemId = inst:GetAttribute(idAttr) or inst.Name
		if prompt and prompt.Enabled then
			seen[inst] = true
			local v = questVisuals[inst]
			if not v then
				local hl = Instance.new("Highlight")
				hl.Name = "ACX_QuestGlow"
				hl.DepthMode = Enum.HighlightDepthMode.AlwaysOnTop
				hl.FillColor = Color3.fromRGB(255, 42, 61)
				hl.FillTransparency = 0.25
				hl.OutlineColor = Color3.fromRGB(255, 230, 80)
				hl.OutlineTransparency = 0
				hl.Adornee = inst
				hl.Parent = inst

				local adornee = inst:IsA("BasePart") and inst or (inst:IsA("Model") and (inst.PrimaryPart or inst:FindFirstChildWhichIsA("BasePart", true)))
				local bb, lbl
				if adornee then
					bb = Instance.new("BillboardGui")
					bb.Name = "ACX_QuestTracker"
					bb.AlwaysOnTop = true
					bb.Size = UDim2.fromOffset(170, 32)
					bb.StudsOffset = Vector3.new(0, 3.5, 0)
					bb.MaxDistance = 0
					bb.Adornee = adornee
					bb.Parent = adornee

					lbl = Instance.new("TextLabel")
					lbl.Size = UDim2.fromScale(1, 1)
					lbl.BackgroundColor3 = Color3.fromRGB(15, 15, 18)
					lbl.BackgroundTransparency = 0.25
					lbl.Font = Enum.Font.GothamBold
					lbl.TextSize = 13
					lbl.TextColor3 = Color3.fromRGB(255, 230, 80)
					lbl.TextStrokeTransparency = 0.2
					lbl.Parent = bb
					Instance.new("UICorner", lbl).CornerRadius = UDim.new(0, 6)
				end
				v = { hl = hl, bb = bb, lbl = lbl }
				questVisuals[inst] = v
			end
			if v.lbl and rootPos then
				local pos = inst:IsA("Model") and inst:GetPivot().Position or (inst:IsA("BasePart") and inst.Position or nil)
				local d = pos and math.round((pos - rootPos).Magnitude) or 0
				v.lbl.Text = string.format("★ %s [%dm]", tostring(itemId), d)
			end
		end
	end
	for inst, v in pairs(questVisuals) do
		if not seen[inst] or not inst.Parent then
			pcall(function()
				if v.hl then v.hl:Destroy() end
				if v.bb then v.bb:Destroy() end
			end)
			questVisuals[inst] = nil
		end
	end
end

local function questWorldProgressText()
	local ok, ctx = pcall(Fusion.peek, QuestContext)
	if not ok or type(ctx) ~= "table" then
		return "Quest progress: loading..."
	end
	local w = S.questWorld or currentWorld() or "alien"
	local lines = QuestLogic.worldLinesHere(w, ctx) or {}
	local c = ctx.claimedQuestlines or {}
	local parts = {}
	for _, line in ipairs(lines) do
		table.insert(parts, string.format("%s %d/%d", line.displayName or line.id, c[line.id] or 0, #line.quests))
	end
	return #parts > 0 and table.concat(parts, "  |  ") or ("No quests in " .. tostring(w))
end

local function pickQuestPack(rootPos, filterName)
	local best, bestDist
	for _, info in ipairs(worldPacks()) do
		local match = (filterName == nil)
		if not match then
			local fl = string.lower(filterName)
			for n in pairs(info.names) do
				if string.find(string.lower(n), fl, 1, true) then
					match = true
					break
				end
			end
			if not match and info.charIds then
				for cid in pairs(info.charIds) do
					if string.lower(cid) == fl or string.find(string.lower(cid), fl, 1, true) then
						match = true
						break
					end
				end
			end
		end
		if match then
			local d = flatDist(info.centroid, rootPos)
			if not best or d < bestDist then
				best, bestDist = info, d
			end
		end
	end
	return best
end

runQuestCombat = function(rootPos, filterName, statusPrefix)
	if questState.target and not packAlive(questState.target) then
		questState.target = nil
	end
	if not questState.target then
		local info = pickQuestPack(rootPos, filterName)
		if not info then
			if questState.walking then
				Walker.stop()
				questState.walking = false
			end
			S.questStatus = statusPrefix .. ": waiting for mob"
			return
		end
		questState.target = info.pack
		questState.orderedAt = 0
	end
	local centroid = Packs.activeCentroid(questState.target)
	if not centroid then
		questState.target = nil
		return
	end
	local dist = flatDist(centroid, rootPos)
	if isFighting(questState.target) then
		if dist > CLOSE_RANGE then
			questState.walking = true
			Walker.step(centroid, CLOSE_RANGE, S.questMoveType)
		elseif questState.walking then
			Walker.stop()
			questState.walking = false
		end
		S.questStatus = string.format("%s: fighting (%.0f studs)", statusPrefix, dist)
		return
	end
	if dist <= ORDER_RANGE then
		local now = os.clock()
		if now - questState.orderedAt >= 2.5 then
			if engage(questState.target) then
				questState.orderedAt = now
			end
		end
	end
	if dist > CLOSE_RANGE then
		questState.walking = true
		Walker.step(centroid, CLOSE_RANGE, S.questMoveType)
		S.questStatus = string.format("%s: moving (%.0f studs)", statusPrefix, dist)
	elseif questState.walking then
		Walker.stop()
		questState.walking = false
	end
end

task.spawn(function()
	local runHadMob = false
	while not stopped do
		local ok, err = pcall(function()
			local rPos = nil
			do
				local r = myRoot()
				rPos = r and r.Position or nil
			end
			pcall(updateQuestItemTracker, rPos)
			if not S.autoQuest then
				if questState.walking then
					Walker.stop()
					questState.walking = false
				end
				questState.target = nil
				runHadMob = false
				S.questStatus = "Off"
				return
			end
			local root, hum = myRoot()
			if not root or not hum or hum.Health <= 0 then
				S.questStatus = "Waiting for the character"
				return
			end

			-- Inside a Run / Boss place (e.g. PlaceId 79755351995296): fight all packs, open chests, then vote lobby
			local gs = ReplicatedStorage:FindFirstChild("GamemodeState")
			if gs and not currentWorld() then
				local label = tostring(gs:GetAttribute("StageLabel") or gs:GetAttribute("ActivityId") or "Run")
				local packs = worldPacks()
				if #packs > 0 then
					runHadMob = true
					questState.clearedAt = 0
					runQuestCombat(root.Position, nil, label)
					return
				end
				local rem = gs:GetAttribute("EnemiesRemaining")
				if runHadMob or rem == 0 then
					if questState.clearedAt == 0 then
						questState.clearedAt = os.clock()
					end
					-- In multi-stage Raids, if an intermission appears, ready up for the next stage
					if gs:GetAttribute("Intermission") or gs:GetAttribute("IntermissionEndsAt") then
						pcall(function()
							if Network.Raid_ReadyNextStage then
								Network.Raid_ReadyNextStage:FireServer()
							end
						end)
					end
					local chest, chestId, chestPos, chestDist = findOpenableChest(root.Position)
					if chest and chestId and chestPos then
						if chestDist > 12 then
							questState.walking = true
							Walker.step(chestPos, 10, S.questMoveType)
							S.questStatus = string.format("%s: moving to chest (%.0f studs)", label, chestDist)
							return
						end
						if questState.walking then
							Walker.stop()
							questState.walking = false
						end
						S.questStatus = label .. ": opening chest..."
						bossState.openedChests[chestId] = true
						pcall(function()
							Network.OpenChest:FireServer(chestId)
						end)
						task.wait(1.0)
						return
					end
					if questState.walking then
						Walker.stop()
						questState.walking = false
					end
					local anyOpened = next(bossState.openedChests) ~= nil
					if os.clock() - questState.clearedAt < (anyOpened and 2.0 or 9.0) then
						S.questStatus = label .. (anyOpened and ": collecting chest rewards..." or ": waiting for chest...")
						return
					end
					S.questStatus = label .. " cleared! Voting Return..."
					pcall(function()
						Network.MatchResults_SetVote:FireServer("lobby", 1)
					end)
					task.wait(2)
				else
					S.questStatus = label .. ": waiting for enemies..."
				end
				return
			end

			local targetWorld = S.questWorld or currentWorld() or "alien"
			if currentWorld() ~= targetWorld then
				if questState.walking then
					Walker.stop()
					questState.walking = false
				end
				S.questStatus = "Traveling to " .. targetWorld .. "..."
				pcall(function()
					Network.Overworld_Travel:InvokeServer(targetWorld)
				end)
				task.wait(2.5)
				return
			end
			if LocalPlayer:GetAttribute("OverworldCombatState") == "down" then
				if questState.walking then
					Walker.stop()
					questState.walking = false
				end
				questState.target = nil
				S.questStatus = "Team down: waiting for revive"
				return
			end

			local ctx = Fusion.peek(QuestContext)
			local lines = QuestLogic.worldLinesHere(targetWorld, ctx) or {}
			local claimedMap = ctx.claimedQuestlines or {}
			local manualNotes = {}
			questState.suppressUlt = false

			for _, line in ipairs(lines) do
				if S.questLine ~= "All" and line.id ~= S.questLine then
					continue
				end
				local claimed = claimedMap[line.id] or 0
				if claimed < #line.quests then
					local qid = line.quests[claimed + 1]
					local st = QuestLogic.getQuestState(qid, ctx)
					local isAccepted = (ctx.questProgress or {})[qid] ~= nil

					if st == "claimable" or st == "ready" then
						if questState.walking then
							Walker.stop()
							questState.walking = false
						end
						S.questStatus = "Claiming " .. qid .. "..."
						pcall(function()
							Network.ClaimQuest:InvokeServer(qid)
						end)
						table.clear(questState.acceptBlocked)
						task.wait(0.8)
						return
					elseif not isAccepted and st ~= "in_progress" and not QuestLogic.lineLocked(line, ctx) then
						local nowQ = os.clock()
						if questState.acceptBlocked[qid] and questState.acceptBlocked[qid] > nowQ then
							continue
						end
						if questState.walking then
							Walker.stop()
							questState.walking = false
						end
						local giver = (QuestLogic.lineGiver and QuestLogic.lineGiver(line, ctx)) or line.defaultGiver
						S.questStatus = "Accepting " .. qid .. " (" .. tostring(giver) .. ")..."
						local okA, resA, errA = pcall(function()
							return Network.AcceptNpcQuest:InvokeServer(giver, qid)
						end)
						if not okA or not resA then
							if errA ~= "Already accepted" then
								questState.acceptBlocked[qid] = nowQ + 60
							end
							task.wait(0.8)
						else
							task.wait(0.8)
						end
						return
					elseif isAccepted or st == "in_progress" then
						-- Helper: pin only this quest once we actually work on it
						local function focusPin()
							pcall(pinOnlyQuest, qid)
						end
						-- World 1 (alien)
						if qid == "alien_scout_missions_2" then
							focusPin()
							runQuestCombat(root.Position, nil, "Scout: Defeat 5 aliens")
							return
						elseif qid == "alien_soldier_missions_1" then
							focusPin()
							runQuestCombat(root.Position, "General", "Defender: Beat the General")
							return
						elseif qid == "alien_soldier_missions_2" then
							focusPin()
							local roster = equippedUids()
							local items = Fusion.peek(DataService.Fusion.Items) or {}
							if roster[1] and (items.alien_fruit or 0) >= 1 then
								S.questStatus = "Defender: Feeding champion..."
								pcall(function()
									Network.FeedChampion:InvokeServer(roster[1], { alien_fruit = 1 })
								end)
								task.wait(1)
							else
								S.questStatus = "Defender: Need 1 alien_fruit + equipped champion"
							end
							return
						elseif qid == "alien_researcher_quests_1" then
							focusPin()
							runQuestCombat(root.Position, nil, "Researcher: Gem Hunt")
							return
						elseif qid == "alien_researcher_quests_2" then
							focusPin()
							S.questStatus = "Researcher: Repairing evolve_machine..."
							pcall(function()
								Network.RepairObject:InvokeServer("evolve_machine")
							end)
							task.wait(1.2)
							return
						elseif qid == "alien_soldier_missions_3" then
							focusPin()
							launchQuestMission("alien_corner", "Corner the General")
							return
						elseif qid == "alien_soldier_missions_4" or qid == "pirate_captain_missions_4" then
							focusPin()
							local bw = (qid == "alien_soldier_missions_4") and "alien" or "pirate"
							local portalId = bw .. "_boss_portal"
							if questState.walking then
								Walker.stop()
								questState.walking = false
							end
							local repaired = ctx.repaired or {}
							if not repaired[portalId] then
								S.questStatus = "Boss (" .. bw .. "): Warping & repairing portal..."
								pcall(HubWarpService.Warp, "gate:" .. bw)
								task.wait(2.5)
								pcall(function()
									Network.RepairObject:InvokeServer(portalId)
								end)
								task.wait(1.2)
								return
							end
							S.questStatus = "Boss (" .. bw .. "): Warping & challenging..."
							if not Fusion.peek(HubWarpService.Busy) then
								pcall(HubWarpService.Warp, "gate:" .. bw)
								local wEnd = os.clock() + 8
								while not stopped and S.autoQuest and Fusion.peek(HubWarpService.Busy) and os.clock() < wEnd do
									task.wait(0.25)
								end
							end
							if S.autoQuest and not stopped then
								pcall(function()
									Network.ChallengeBoss:InvokeServer(bw)
								end)
								task.wait(5)
							end
							return
						elseif qid == "bounty_hunter_quests_3" then
							table.insert(manualNotes, "Bounty Hunter: Marine Base Raid (manual)")
						elseif qid == "alien_researcher_quests_3" then
							-- Evolution skipped by user preference
						-- World 2 (pirate)
						elseif qid == "pirate_captain_missions_1" then
							focusPin()
							runQuestCombat(root.Position, nil, "Captain: Marine Patrols")
							return
						elseif qid == "pirate_captain_missions_2" then
							focusPin()
							launchQuestMission("pirate_lieutenant", "The Stockade Keys")
							return
						elseif qid == "pirate_captain_missions_3" then
							focusPin()
							launchQuestMission("pirate_jailbreak", "Jailbreak")
							return
						elseif qid == "bounty_hunter_quests_1" then
							focusPin()
							runQuestCombat(root.Position, "Post", "Bounty Hunter: Strung Up")
							return
						elseif qid == "bounty_hunter_quests_2" then
							focusPin()
							runQuestCombat(root.Position, "Officer", "Bounty Hunter: Officer Hunt")
							return
						elseif qid == "pirate_hunter_missions_1" then
							focusPin()
							collectQuestItem(root.Position, "MapPiece", "Torn Map", qid)
							return
						elseif qid == "pirate_hunter_missions_2" then
							focusPin()
							launchQuestMission("pirate_cove", "The Dig")
							return
						-- World 3 (ninja)
						elseif qid == "ninja_lightning_missions_1" then
							focusPin()
							collectQuestItem(root.Position, "SnakeSeal", "Lightning: Battle Plans", qid)
							return
						elseif qid == "ninja_lightning_missions_2" then
							if ensureElementEquipped("Nature") then
								focusPin()
								S.questStatus = "Lightning: Nature champion equipped"
								return
							end
							table.insert(manualNotes, "Lightning: Need Nature champion")
						elseif qid == "ninja_lightning_missions_3" then
							focusPin()
							ensureElementEquipped("Nature")
							runQuestCombat(root.Position, "Lightning", "Lightning: Grounded")
							return
						elseif qid == "ninja_lightning_missions_4" then
							focusPin()
							launchQuestMission("ninja_lightning_clan", "Thunder Road")
							return
						elseif qid == "ninja_sand_missions_1" then
							focusPin()
							runQuestCombat(root.Position, "Sand", "Sand: Clear the Dunes")
							return
						elseif qid == "ninja_sand_missions_2" then
							focusPin()
							runQuestCombat(root.Position, nil, "Sand: Big Techniques (Ults)")
							return
						elseif qid == "ninja_sand_missions_3" then
							if ensureElementEquipped("Fire") then
								focusPin()
								S.questStatus = "Sand: Fire champion equipped"
								return
							end
							table.insert(manualNotes, "Sand: Need Fire champion")
						elseif qid == "ninja_sand_missions_4" then
							focusPin()
							launchQuestMission("ninja_sand_clan", "Into the Dunes")
							return
						elseif qid == "ninja_water_missions_1" then
							focusPin()
							runQuestCombat(root.Position, "Water Kunoichi", "Water: Their Healers")
							return
						elseif qid == "ninja_water_missions_2" then
							focusPin()
							runQuestCombat(root.Position, "Water", "Water: Stolen Medicine")
							return
						elseif qid == "ninja_water_missions_3" then
							if ensureElementEquipped("Spark") then
								focusPin()
								S.questStatus = "Water: Spark champion equipped"
								return
							end
							table.insert(manualNotes, "Water: Need Spark champion")
						elseif qid == "ninja_water_missions_4" then
							focusPin()
							launchQuestMission("ninja_water_clan", "The Water Hideout")
							return
						elseif qid == "ninja_fire_missions_1" then
							focusPin()
							runQuestCombat(root.Position, "Fire", "Fire: Fire Drill")
							return
						elseif qid == "ninja_fire_missions_2" then
							focusPin()
							questState.suppressUlt = true
							runQuestCombat(root.Position, "Fire", "Fire: Back to Basics (no ult)")
							return
						elseif qid == "ninja_fire_missions_3" then
							if ensureElementEquipped("Water") then
								focusPin()
								S.questStatus = "Fire: Water champion equipped"
								return
							end
							table.insert(manualNotes, "Fire: Need Water champion")
						elseif qid == "ninja_fire_missions_4" then
							focusPin()
							launchQuestMission("ninja_fire_clan", "Put Out the Fires")
							return
						elseif qid == "crazy_lady_missions_1" then
							focusPin()
							launchQuestMission("ninja_spire", "The Sealed Spire")
							return
						elseif qid == "crazy_lady_missions_2" then
							focusPin()
							S.questStatus = "Crazy Lady: Claiming Her Cut..."
							pcall(function()
								Network.ClaimQuest:InvokeServer(qid)
							end)
							task.wait(1)
							return
						elseif qid == "pirate_hunter_digs_missions_1" then
							focusPin()
							runQuestCombat(root.Position, "Lightning Jonin", "Deeper Digs: Lightning Trail")
							return
						elseif qid == "pirate_hunter_digs_missions_2" then
							focusPin()
							launchQuestMission("pirate_deeper_dig", "Deeper Dig")
							return
						-- World 4 (city: Curse City)
						elseif qid == "city_veils_quests_1" then
							focusPin()
							S.questStatus = "Veils: Meeting the Sorcerer..."
							pcall(function()
								if Network.MeetNpc then
									Network.MeetNpc:FireServer("sorcerer")
								end
							end)
							task.wait(1.0)
							return
						elseif qid == "city_veils_quests_2" then
							focusPin()
							collectQuestItem(root.Position, "Seal", "Binding Seal", qid)
							return
						elseif qid == "city_veils_quests_3" then
							focusPin()
							runQuestCombat(root.Position, "veil_vessel_1", "Veils: First Veil Vessel")
							return
						elseif qid == "city_veils_quests_4" then
							focusPin()
							runQuestCombat(root.Position, "veil_vessel_2", "Veils: Second Veil Vessel")
							return
						elseif qid == "city_veils_quests_5" then
							focusPin()
							local portalId = "city_boss_portal"
							local repaired = ctx.repaired or {}
							if not repaired[portalId] then
								S.questStatus = "Veils: Repairing city_boss_portal..."
								if not Fusion.peek(HubWarpService.Busy) then
									pcall(HubWarpService.Warp, "gate:city")
									task.wait(2.5)
								end
								local okR, resR = pcall(function()
									return Network.RepairObject:InvokeServer(portalId)
								end)
								if not okR or not resR then
									table.insert(manualNotes, "Veils: Need Gold to repair Boss Portal")
									continue
								end
								task.wait(1.2)
								return
							end
							S.questStatus = "Veils: Challenging City Boss..."
							if not Fusion.peek(HubWarpService.Busy) then
								pcall(HubWarpService.Warp, "gate:city")
								local wEnd = os.clock() + 8
								while not stopped and S.autoQuest and Fusion.peek(HubWarpService.Busy) and os.clock() < wEnd do
									task.wait(0.25)
								end
							end
							pcall(function()
								Network.ChallengeBoss:InvokeServer("city")
							end)
							task.wait(4.0)
							return
						elseif qid == "city_training_missions_1" then
							focusPin()
							local prog = ctx.questProgress[qid]
							local counts = type(prog) == "table" and type(prog.counts) == "table" and prog.counts or {}
							local buds = tonumber(counts[3]) or 0
							local malf = tonumber(counts[2]) or 0
							if buds < 10 then
								runQuestCombat(root.Position, "Weeping Bud", string.format("Homework: Bud Tears (%d/10)", buds))
							elseif malf < 50 then
								runQuestCombat(root.Position, "Malformed Curse", string.format("Homework: Malformed (%d/50)", malf))
							else
								runQuestCombat(root.Position, nil, string.format("Homework: Curses (%d/300)", tonumber(counts[1]) or 0))
							end
							return
						elseif qid == "city_training_missions_2" then
							focusPin()
							launchQuestMission("city_drill_chant", "Lesson: The Chant")
							return
						elseif qid == "city_training_missions_3" then
							focusPin()
							launchQuestMission("city_drill_wall", "Lesson: The Wall")
							return
						elseif qid == "city_training_missions_4" then
							focusPin()
							launchQuestMission("city_nest", "Lesson: The Nest")
							return
						elseif qid == "city_training_missions_5" then
							focusPin()
							launchQuestMission("city_exam", "The Exam")
							return
						elseif qid == "city_far_veil_missions_1" then
							focusPin()
							launchQuestMission("city_quiet_veil", "The Quiet Veil")
							return
						elseif qid == "city_far_veil_missions_2" then
							focusPin()
							runQuestCombat(root.Position, nil, "Far Veil: Toughen Up (500)")
							return
						elseif qid == "city_far_veil_missions_3" then
							focusPin()
							launchQuestMission("city_deep_veil", "The Deep Veil")
							return
						elseif qid == "city_far_veil_missions_4" then
							focusPin()
							runQuestCombat(root.Position, "veil_vessel_2", "Far Veil: Crack Vessels (5)")
							return
						elseif qid == "city_far_veil_missions_5" then
							focusPin()
							launchQuestMission("city_veil_chase", "The Chase")
							return
						else
							table.insert(manualNotes, qid .. " (other place / manual)")
						end
					end
				end
			end

			if questState.walking then
				Walker.stop()
				questState.walking = false
			end
			if #manualNotes > 0 then
				S.questStatus = "Overworld done! Remaining: " .. table.concat(manualNotes, " | ")
			else
				S.questStatus = targetWorld .. " quests complete!"
			end
		end)
		if not ok then
			S.questStatus = "Error: " .. tostring(err):sub(1, 80)
		end
		task.wait(0.25)
	end
end)

---------------------------------------------------------------------------------------------------
-- One-Shot Run / Mission: enters the chosen mission/raid ONCE (no loop), fights all packs,
-- opens any chest, disables itself in ACX_hub_config.json, and votes Return ("lobby").
---------------------------------------------------------------------------------------------------

local runState = { target = nil, orderedAt = 0, walking = false, clearedAt = 0 }

task.spawn(function()
	local runHadMob = false
	while not stopped do
		local ok, err = pcall(function()
			if not S.oneShotRun then
				if runState.walking then
					Walker.stop()
					runState.walking = false
				end
				runState.target = nil
				runState.clearedAt = 0
				runHadMob = false
				S.runStatus = "Off"
				return
			end
			local root, hum = myRoot()
			if not root or not hum or hum.Health <= 0 then
				S.runStatus = "Waiting for the character"
				return
			end

			local gs = ReplicatedStorage:FindFirstChild("GamemodeState")
			if gs and not currentWorld() then
				local label = tostring(gs:GetAttribute("StageLabel") or gs:GetAttribute("ActivityId") or "Run")
				local packs = worldPacks()
				if #packs > 0 then
					runHadMob = true
					runState.clearedAt = 0
					if runState.target and not packAlive(runState.target) then
						runState.target = nil
					end
					if not runState.target then
						local best, bestDist
						for _, info in ipairs(packs) do
							local d = flatDist(info.centroid, root.Position)
							if not best or d < bestDist then
								best, bestDist = info, d
							end
						end
						if best then
							runState.target = best.pack
							runState.orderedAt = 0
						end
					end
					if runState.target then
						local centroid = Packs.activeCentroid(runState.target)
						if centroid then
							local dist = flatDist(centroid, root.Position)
							if isFighting(runState.target) then
								if dist > CLOSE_RANGE then
									runState.walking = true
									Walker.step(centroid, CLOSE_RANGE, S.runMoveType)
								elseif runState.walking then
									Walker.stop()
									runState.walking = false
								end
								S.runStatus = string.format("%s: fighting (%.0f studs)", label, dist)
								return
							end
							if dist <= ORDER_RANGE then
								local now = os.clock()
								if now - runState.orderedAt >= 2.5 then
									if engage(runState.target) then
										runState.orderedAt = now
									end
								end
							end
							if dist > CLOSE_RANGE then
								runState.walking = true
								Walker.step(centroid, CLOSE_RANGE, S.runMoveType)
								S.runStatus = string.format("%s: moving (%.0f studs)", label, dist)
							elseif runState.walking then
								Walker.stop()
								runState.walking = false
							end
						end
					end
					return
				end

				local rem = gs:GetAttribute("EnemiesRemaining")
				if rem == 0 or runHadMob then
					if runState.clearedAt == 0 then
						runState.clearedAt = os.clock()
					end
					local chest, chestId, chestPos, chestDist = findOpenableChest(root.Position)
					if chest and chestId and chestPos then
						if chestDist > 12 then
							runState.walking = true
							Walker.step(chestPos, 10, S.runMoveType)
							S.runStatus = string.format("%s: moving to chest (%.0f studs)", label, chestDist)
							return
						end
						if runState.walking then
							Walker.stop()
							runState.walking = false
						end
						S.runStatus = label .. ": opening chest..."
						bossState.openedChests[chestId] = true
						pcall(function()
							Network.OpenChest:FireServer(chestId)
						end)
						task.wait(1.0)
						return
					end
					if runState.walking then
						Walker.stop()
						runState.walking = false
					end
					local anyOpened = next(bossState.openedChests) ~= nil
					if os.clock() - runState.clearedAt < (anyOpened and 2.0 or 9.0) then
						S.runStatus = label .. (anyOpened and ": collecting chest rewards..." or ": waiting for chest...")
						return
					end
					-- Disable oneShotRun BEFORE returning so it stays OFF in the overworld (no loop)
					Settings.oneShotRun = false
					saveSettings()
					S.runStatus = label .. " done! Returning (auto-off)..."
					pcall(function()
						Network.MatchResults_SetVote:FireServer("lobby", 1)
					end)
					task.wait(2)
				else
					S.runStatus = label .. ": waiting for enemies..."
				end
				return
			end

			-- In the overworld: launch the selected mission or warp to Raids
			local runId = S.selectedRun
			if runId == "Raids" then
				S.runStatus = "Warping to Raids (Champion City)..."
				Settings.oneShotRun = false
				saveSettings()
				pcall(HubWarpService.Warp, "Raids")
				S.oneShotRun = false
				task.wait(2)
				return
			end
			S.runStatus = "Launching mission " .. tostring(runId) .. "..."
			pcall(function()
				Network.Lobby_SetChosenMission:FireServer(runId)
			end)
			task.wait(0.6)
			pcall(function()
				Network.Lobby_SetReady:FireServer(true, 1)
			end)
			task.wait(4)
		end)
		if not ok then
			S.runStatus = "Error: " .. tostring(err):sub(1, 80)
		end
		task.wait(0.25)
	end
end)

---------------------------------------------------------------------------------------------------
-- Auto Raid (1x or Loop): warps to Raids in Champion City, joins a lobby pad if needed, launches
-- chosen raid + tier (0..10), fights all stages + Raid_ReadyNextStage, opens all chests (9s/2s),
-- then votes "retry" (Loop) or disables itself & votes "lobby" (1x).
---------------------------------------------------------------------------------------------------

local raidState = { target = nil, orderedAt = 0, walking = false, clearedAt = 0, lastHp = -1, lastHpAt = 0 }

local function getOfferedRaidSet()
	local set = {}
	if RaidOfferService and RaidOfferService.OfferedPairs then
		local okO, pairsList = pcall(Fusion.peek, RaidOfferService.OfferedPairs)
		if okO and type(pairsList) == "table" then
			for _, p in ipairs(pairsList) do
				if type(p) == "table" and p.baseId then
					set[p.baseId] = true
				end
			end
		end
	end
	return set
end

local function formatRaidTimeLeft(secs)
	local mins = math.max(1, math.ceil((tonumber(secs) or 0) / 60))
	local d = math.floor(mins / 1440)
	local h = math.floor((mins % 1440) / 60)
	local m = mins % 60
	if d > 0 then
		return h > 0 and string.format("%dd %dh", d, h) or string.format("%dd", d)
	elseif h > 0 then
		return m > 0 and string.format("%dh %dm", h, m) or string.format("%dh", h)
	else
		return string.format("%dm", m)
	end
end

local function getRaidFreeChestInfo(baseId)
	if not (RaidOfferService and RaidOfferService.Keys and QuestsConfig and WeeklyChallengeRewards) then
		return nil, nil
	end
	local okK, keys = pcall(Fusion.peek, RaidOfferService.Keys)
	if not okK or type(keys) ~= "table" then
		return nil, nil
	end
	local now = workspace:GetServerTimeNow()
	local okD, day = pcall(QuestsConfig.dailyCurrentDay, now)
	if not okD or not day then
		return nil, nil
	end
	local okR, ready = pcall(WeeklyChallengeRewards.freeChestReady, keys, baseId, day, true)
	if not okR then
		return nil, nil
	end
	if ready then
		return true, nil
	end
	local okN, nextReset = pcall(QuestsConfig.dailyNextResetAt, now)
	local secsLeft = (okN and type(nextReset) == "number") and math.max(0, nextReset - now) or 0
	return false, formatRaidTimeLeft(secsLeft)
end

task.spawn(function()
	local raidHadMob = false
	while not stopped do
		local ok, err = pcall(function()
			local active = S.raidOneShot or S.raidLoop
			if not active then
				if raidState.walking then
					Walker.stop()
					raidState.walking = false
				end
				raidState.target = nil
				raidState.clearedAt = 0
				raidHadMob = false
				S.raidStatus = "Off"
				return
			end
			local root, hum = myRoot()
			if not root or not hum or hum.Health <= 0 then
				S.raidStatus = "Waiting for the character"
				return
			end

			local gs = ReplicatedStorage:FindFirstChild("GamemodeState")
			if gs and not currentWorld() then
				local label = tostring(gs:GetAttribute("StageLabel") or gs:GetAttribute("ActivityId") or "Raid")
				local packs = worldPacks()
				if #packs > 0 then
					raidHadMob = true
					raidState.clearedAt = 0
					local function isEggPack(info)
						if not info or type(info.names) ~= "table" then return false end
						local hasAny = false
						for n in pairs(info.names) do
							hasAny = true
							if not string.find(string.lower(tostring(n)), "egg") then
								return false
							end
						end
						return hasAny
					end
					local packByEnt = {}
					local hasNonEgg = false
					for _, info in ipairs(packs) do
						packByEnt[info.pack] = info
						if not isEggPack(info) then
							hasNonEgg = true
						end
					end
					if raidState.target and not packAlive(raidState.target) then
						raidState.target = nil
						raidState.lastHp = -1
					end
					-- In Ant Hive (Brood), prioritize live mobs over Eggs; switch off an Egg if a live mob spawns
					if raidState.target and hasNonEgg and isEggPack(packByEnt[raidState.target]) then
						raidState.target = nil
						raidState.lastHp = -1
						pcall(function()
							if Network.RetreatUnits then Network.RetreatUnits:FireServer() end
						end)
					end
					if not raidState.target then
						local best, bestDist
						for _, info in ipairs(packs) do
							if (not hasNonEgg) or (not isEggPack(info)) then
								local d = flatDist(info.centroid, root.Position)
								if not best or d < bestDist then
									best, bestDist = info, d
								end
							end
						end
						if best then
							raidState.target = best.pack
							raidState.orderedAt = 0
							raidState.lastHp = best.hp or -1
							raidState.lastHpAt = os.clock()
						end
					end
					if raidState.target then
						local centroid = Packs.activeCentroid(raidState.target)
						if centroid then
							local dist = flatDist(centroid, root.Position)
							local targetInfo = packByEnt[raidState.target]
							local curHp = targetInfo and targetInfo.hp or -1
							if curHp ~= raidState.lastHp then
								raidState.lastHp = curHp
								raidState.lastHpAt = os.clock()
							end
							if isFighting(raidState.target) then
								if dist > CLOSE_RANGE then
									raidState.walking = true
									Walker.step(centroid, CLOSE_RANGE, S.raidMoveType)
								elseif raidState.walking then
									Walker.stop()
									raidState.walking = false
								end
								-- Only retreat & re-engage if stuck in "approaching" phase (not "engaged", which would reset formation/InPosition)
								local okHF, focusInfo = pcall(HostileFocus.resolve)
								local phase = (okHF and focusInfo) and focusInfo.phase or nil
								if phase == "approaching" and dist <= ORDER_RANGE and raidState.lastHpAt > 0 and (os.clock() - raidState.lastHpAt) >= 6.0 then
									raidState.lastHpAt = os.clock()
									S.raidStatus = string.format("%s: stuck approaching -> re-engaging...", label)
									pcall(function()
										if Network.RetreatUnits then Network.RetreatUnits:FireServer() end
									end)
									task.wait(0.35)
									engage(raidState.target)
									raidState.orderedAt = os.clock()
									return
								end
								S.raidStatus = string.format("%s: fighting (%.0f studs)", label, dist)
								return
							end
							if dist <= ORDER_RANGE then
								local now = os.clock()
								if now - raidState.orderedAt >= 2.5 then
									if engage(raidState.target) then
										raidState.orderedAt = now
									end
								end
							end
							if dist > CLOSE_RANGE then
								raidState.walking = true
								Walker.step(centroid, CLOSE_RANGE, S.raidMoveType)
								S.raidStatus = string.format("%s: moving (%.0f studs)", label, dist)
							elseif raidState.walking then
								Walker.stop()
								raidState.walking = false
							end
						end
					end
					return
				end

				-- Intermission between Raid stages (RaidIntermission JSON attribute on GamemodeState)
				local rawInter = gs:GetAttribute("RaidIntermission")
				if type(rawInter) == "string" and #rawInter > 2 then
					if raidState.walking then
						Walker.stop()
						raidState.walking = false
					end
					raidState.clearedAt = 0
					raidHadMob = false
					local okJ, inter = pcall(function()
						return game:GetService("HttpService"):JSONDecode(rawInter)
					end)
					if okJ and type(inter) == "table" then
						local myUid = tostring(LocalPlayer.UserId)
						local myVote = type(inter.votes) == "table" and inter.votes[myUid]
						if not inter.chosen and not myVote and type(inter.cards) == "table" and #inter.cards > 0 then
							local pick = inter.cards[math.random(1, #inter.cards)]
							S.raidStatus = "Voting card: " .. tostring(pick)
							pcall(function()
								if Network.Raid_VoteCard then
									Network.Raid_VoteCard:FireServer(pick)
								end
							end)
							task.wait(0.8)
							return
						end
						if inter.chosen then
							local alreadyReady = false
							if type(inter.ready) == "table" then
								for _, u in ipairs(inter.ready) do
									if tostring(u) == myUid then
										alreadyReady = true
										break
									end
								end
							end
							if not alreadyReady then
								S.raidStatus = string.format("Stage %s ready (Next Stage)...", tostring(inter.nextStage or "?"))
								pcall(function()
									if Network.Raid_ReadyNextStage then
										Network.Raid_ReadyNextStage:FireServer()
									end
								end)
								task.wait(1.0)
								return
							end
						end
					end
					S.raidStatus = "Raid intermission..."
					task.wait(0.5)
					return
				end

				local rem = gs:GetAttribute("EnemiesRemaining")
				if rem == 0 or (rem == nil and raidHadMob) then
					if raidState.clearedAt == 0 then
						raidState.clearedAt = os.clock()
					end
					local chest, chestId, chestPos, chestDist = findOpenableChest(root.Position)
					if chest and chestId and chestPos then
						if chestDist > 12 then
							raidState.walking = true
							Walker.step(chestPos, 10, S.raidMoveType)
							S.raidStatus = string.format("%s: moving to chest (%.0f studs)", label, chestDist)
							return
						end
						if raidState.walking then
							Walker.stop()
							raidState.walking = false
						end
						S.raidStatus = label .. ": opening chest..."
						bossState.openedChests[chestId] = true
						pcall(function()
							Network.OpenChest:FireServer(chestId)
						end)
						task.wait(1.0)
						return
					end
					if raidState.walking then
						Walker.stop()
						raidState.walking = false
					end
					local anyOpened = next(bossState.openedChests) ~= nil
					if os.clock() - raidState.clearedAt < (anyOpened and 2.0 or 9.0) then
						S.raidStatus = label .. (anyOpened and ": collecting chest rewards..." or ": waiting for chest...")
						return
					end
					if raidHadMob then
						S.raidClears += 1
						raidHadMob = false
					end
					if S.raidLoop then
						S.raidStatus = label .. " cleared! Voting Retry (Loop)..."
						pcall(function()
							Network.MatchResults_SetVote:FireServer("retry", 1)
						end)
					else
						Settings.raidOneShot = false
						saveSettings()
						S.raidStatus = label .. " cleared! Returning (auto-off)..."
						pcall(function()
							Network.MatchResults_SetVote:FireServer("lobby", 1)
						end)
					end
					task.wait(2)
				else
					S.raidStatus = label .. ": waiting for enemies..."
				end
				return
			end

			-- In Overworld / City: ensure we are in Champion City & in a lobby, then choose raid + tier + ready
			ensureModeTeamEquipped("raid")
			if next(bossState.openedChests) ~= nil then
				table.clear(bossState.openedChests)
			end
			local offered = getOfferedRaidSet()
			if next(offered) ~= nil and not offered[S.raidBase] and not (S.raidTier == 0 and S.raidBase == "marines") then
				S.raidStatus = tostring(S.raidBase) .. " is (out) today"
				S.raidOneShot = false
				S.raidLoop = false
				Settings.raidOneShot = false
				Settings.raidLoop = false
				saveSettings()
				if showTopBanner then
					showTopBanner("Raid Unavailable", tostring(S.raidBase) .. " is currently out of rotation.")
				end
				return
			end
			local inLobby = LobbyService and LobbyService.CurrentLobby and (Fusion.peek(LobbyService.CurrentLobby) ~= nil)
			if not inLobby then
				if currentWorld() ~= "champion_city" then
					S.raidStatus = "Warping to Raids (Champion City)..."
					if not Fusion.peek(HubWarpService.Busy) then
						pcall(HubWarpService.Warp, "Raids")
						local wEnd = os.clock() + 10
						while not stopped and (S.raidOneShot or S.raidLoop) and Fusion.peek(HubWarpService.Busy) and os.clock() < wEnd do
							task.wait(0.25)
						end
					end
					task.wait(0.8)
					return
				end
				-- Look for RaidPrompt (RaidTrigger) and walk/trigger it
				local promptTag = (RaidMode and RaidMode.PROMPT_TAG) or "RaidPrompt"
				local bestPart, bestDist
				for _, inst in ipairs(CollectionService:GetTagged(promptTag)) do
					if inst:IsA("BasePart") then
						local d = flatDist(inst.Position, root.Position)
						if not bestDist or d < bestDist then
							bestPart, bestDist = inst, d
						end
					end
				end
				if bestPart then
					if bestDist > 10 then
						raidState.walking = true
						Walker.step(bestPart.Position, 6, S.raidMoveType)
						S.raidStatus = string.format("Walking to Raid pad (%.0f studs)", bestDist)
						return
					end
					if raidState.walking then
						Walker.stop()
						raidState.walking = false
					end
					local pp = bestPart:FindFirstChildWhichIsA("ProximityPrompt", true)
					if pp and type(fireproximityprompt) == "function" then
						pcall(fireproximityprompt, pp)
					end
					task.wait(0.8)
				end
			end

			S.raidStatus = string.format("Launching %s (Tier %d)...", tostring(S.raidBase), S.raidTier)
			pcall(function()
				if LobbyService and LobbyService.SetChosenChallenge then
					LobbyService.SetChosenChallenge(S.raidBase, S.raidTier)
				else
					Network.Lobby_SetChosenChallenge:FireServer(S.raidBase, S.raidTier)
				end
			end)
			-- Wait for server to create the lobby before firing Lobby_SetReady (prevents "You're not in a party")
			local lEnd = os.clock() + 2.5
			local created = false
			while not stopped and (S.raidOneShot or S.raidLoop) and os.clock() < lEnd do
				if LobbyService and LobbyService.CurrentLobby and Fusion.peek(LobbyService.CurrentLobby) ~= nil then
					created = true
					break
				end
				task.wait(0.2)
			end
			if created then
				S.raidStatus = "Lobby ready! Starting Raid..."
				pcall(function()
					Network.Lobby_SetReady:FireServer(true, 1)
				end)
				task.wait(3.5)
			else
				S.raidStatus = string.format("Raid rejected (try Tier 0 Intro if Tier %d is locked)", S.raidTier)
				task.wait(2.5)
			end
		end)
		if not ok then
			S.raidStatus = "Error: " .. tostring(err):sub(1, 80)
		end
		task.wait(0.25)
	end
end)

---------------------------------------------------------------------------------------------------
-- Auto Tower: warps to Tower in Champion City, starts Infinite Tower via Tower_Start, climbs
-- floors automatically (no floor cap), opens any chests if present, and votes Retry or Lobby on end.
---------------------------------------------------------------------------------------------------

local towerState = { target = nil, orderedAt = 0, walking = false, lastHp = -1, lastHpAt = 0, lastResult = nil }

pcall(function()
	if Network.Tower_Result then
		table.insert(connections, Network.Tower_Result.OnClientEvent:Connect(function(res)
			towerState.lastResult = res
		end))
	end
	if Network.Gamemode_RunReset then
		table.insert(connections, Network.Gamemode_RunReset.OnClientEvent:Connect(function()
			towerState.lastResult = nil
			towerState.target = nil
			towerState.lastHp = -1
		end))
	end
end)

task.spawn(function()
	while not stopped do
		local ok, err = pcall(function()
			if not S.autoTower then
				if towerState.walking then
					Walker.stop()
					towerState.walking = false
				end
				towerState.target = nil
				towerState.lastHp = -1
				S.towerStatus = "Off"
				return
			end
			local root, hum = myRoot()
			if not root or not hum or hum.Health <= 0 then
				S.towerStatus = "Waiting for the character"
				return
			end

			local gs = ReplicatedStorage:FindFirstChild("GamemodeState")
			if gs and not currentWorld() then
				local actId = tostring(gs:GetAttribute("ActivityId") or "")
				local floorNum = tonumber(string.match(actId, "^tower_[^/]+/(%d+)$"))
				if floorNum then
					S.towerFloor = floorNum
				end
				local floorTag = floorNum and ("Floor " .. tostring(floorNum)) or "Tower"

				-- Check if the Tower run ended (MatchResults Outcome or Tower_Result)
				local outcome = nil
				if MatchResultsService and MatchResultsService.Outcome then
					local okO, ov = pcall(Fusion.peek, MatchResultsService.Outcome)
					if okO then outcome = ov end
				end
				if outcome ~= nil or towerState.lastResult ~= nil then
					if towerState.walking then
						Walker.stop()
						towerState.walking = false
					end
					local chest, chestId, chestPos, chestDist = findOpenableChest(root.Position)
					if chest and chestId and chestPos then
						if chestDist > 12 then
							towerState.walking = true
							Walker.step(chestPos, 10, S.towerMoveType)
							S.towerStatus = string.format("%s: moving to chest (%.0f studs)", floorTag, chestDist)
							return
						end
						S.towerStatus = floorTag .. ": opening chest..."
						bossState.openedChests[chestId] = true
						pcall(function() Network.OpenChest:FireServer(chestId) end)
						task.wait(1.0)
						return
					end
					if S.towerAutoRetry then
						S.towerStatus = string.format("%s ended (%s)! Voting Retry...", floorTag, tostring(outcome or "done"))
						pcall(function()
							Network.MatchResults_SetVote:FireServer("retry", 1)
						end)
					else
						Settings.autoTower = false
						saveSettings()
						S.towerStatus = string.format("%s ended (%s)! Returning (auto-off)...", floorTag, tostring(outcome or "done"))
						pcall(function()
							Network.MatchResults_SetVote:FireServer("lobby", 1)
						end)
					end
					task.wait(2.0)
					return
				end

				-- Active Tower floor combat
				local packs = worldPacks()
				if #packs > 0 then
					local function isEggPack(info)
						if not info or type(info.names) ~= "table" then return false end
						local hasAny = false
						for n in pairs(info.names) do
							hasAny = true
							if not string.find(string.lower(tostring(n)), "egg") then
								return false
							end
						end
						return hasAny
					end
					local packByEnt, hasNonEgg = {}, false
					for _, info in ipairs(packs) do
						packByEnt[info.pack] = info
						if not isEggPack(info) then hasNonEgg = true end
					end
					if towerState.target and not packAlive(towerState.target) then
						towerState.target = nil
						towerState.lastHp = -1
					end
					if towerState.target and hasNonEgg and isEggPack(packByEnt[towerState.target]) then
						towerState.target = nil
						towerState.lastHp = -1
						pcall(function()
							if Network.RetreatUnits then Network.RetreatUnits:FireServer() end
						end)
					end
					if not towerState.target then
						local best, bestDist
						for _, info in ipairs(packs) do
							if (not hasNonEgg) or (not isEggPack(info)) then
								local d = flatDist(info.centroid, root.Position)
								if not best or d < bestDist then
									best, bestDist = info, d
								end
							end
						end
						if best then
							towerState.target = best.pack
							towerState.orderedAt = 0
							towerState.lastHp = best.hp or -1
							towerState.lastHpAt = os.clock()
						end
					end
					if towerState.target then
						local centroid = Packs.activeCentroid(towerState.target)
						if centroid then
							local dist = flatDist(centroid, root.Position)
							local targetInfo = packByEnt[towerState.target]
							local curHp = targetInfo and targetInfo.hp or -1
							if curHp ~= towerState.lastHp then
								towerState.lastHp = curHp
								towerState.lastHpAt = os.clock()
							end
							if isFighting(towerState.target) then
								if dist > CLOSE_RANGE then
									towerState.walking = true
									Walker.step(centroid, CLOSE_RANGE, S.towerMoveType)
								elseif towerState.walking then
									Walker.stop()
									towerState.walking = false
								end
								local okHF, focusInfo = pcall(HostileFocus.resolve)
								local phase = (okHF and focusInfo) and focusInfo.phase or nil
								if phase == "approaching" and dist <= ORDER_RANGE and towerState.lastHpAt > 0 and (os.clock() - towerState.lastHpAt) >= 6.0 then
									towerState.lastHpAt = os.clock()
									S.towerStatus = floorTag .. ": stuck approaching -> re-engaging..."
									pcall(function()
										if Network.RetreatUnits then Network.RetreatUnits:FireServer() end
									end)
									task.wait(0.35)
									engage(towerState.target)
									towerState.orderedAt = os.clock()
									return
								end
								S.towerStatus = string.format("%s: fighting (%.0f studs)", floorTag, dist)
								return
							end
							if dist <= ORDER_RANGE then
								local now = os.clock()
								if now - towerState.orderedAt >= 2.5 then
									if engage(towerState.target) then
										towerState.orderedAt = now
									end
								end
							end
							if dist > CLOSE_RANGE then
								towerState.walking = true
								Walker.step(centroid, CLOSE_RANGE, S.towerMoveType)
								S.towerStatus = string.format("%s: moving (%.0f studs)", floorTag, dist)
							elseif towerState.walking then
								Walker.stop()
								towerState.walking = false
							end
						end
					end
					return
				end

				-- Between floors (4s elevator climb)
				if towerState.walking then
					Walker.stop()
					towerState.walking = false
				end
				local climbAt = gs:GetAttribute("TowerClimbAt")
				if type(climbAt) == "number" and (workspace:GetServerTimeNow() - climbAt) < 6 then
					S.towerStatus = floorTag .. ": climbing to next floor..."
				else
					S.towerStatus = floorTag .. ": waiting for next floor..."
				end
				return
			end

			-- In Overworld / City: warp to Tower (Champion City) and call Tower_Start
			ensureModeTeamEquipped("tower")
			if next(bossState.openedChests) ~= nil then
				table.clear(bossState.openedChests)
			end
			towerState.lastResult = nil
			if S.towerId ~= "infinite" then
				S.autoTower = false
				Settings.autoTower = false
				saveSettings()
				S.towerStatus = "Elemental Tower not implemented yet"
				if showTopBanner then
					showTopBanner("Tower Unavailable", "Elemental Tower is not implemented yet.")
				end
				return
			end
			if currentWorld() ~= "champion_city" then
				S.towerStatus = "Warping to Tower (Champion City)..."
				if not Fusion.peek(HubWarpService.Busy) then
					pcall(HubWarpService.Warp, "Tower")
					local wEnd = os.clock() + 10
					while not stopped and S.autoTower and os.clock() < wEnd do
						if currentWorld() == "champion_city" then break end
						task.wait(0.3)
					end
				end
				task.wait(1.0)
				return
			end
			S.towerStatus = "Starting Infinite Tower..."
			local okS, started, errMsg = pcall(function()
				return Network.Tower_Start:InvokeServer(S.towerId)
			end)
			if okS and started then
				S.towerStatus = "Entering Infinite Tower..."
				task.wait(4.0)
			else
				S.towerStatus = "Tower start failed: " .. tostring(errMsg or "rejected")
				task.wait(3.0)
			end
		end)
		if not ok then
			S.towerStatus = "Error: " .. tostring(err):sub(1, 80)
		end
		task.wait(0.25)
	end
end)

---------------------------------------------------------------------------------------------------
-- UI kit: same REDLINE look as the Player Gang hub (Anime Combat): black/red panel, neon border,
-- corner brackets, sidebar tabs, [NN] section pills, Gotham fonts and sizes.
---------------------------------------------------------------------------------------------------

local T = {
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
}

---------------------------------------------------------------------------------------------------
-- Saved settings (executor workspace: ACX_hub_config.json)
---------------------------------------------------------------------------------------------------

local HttpService = game:GetService("HttpService")
local CONFIG_FILE = "ACX_hub_config.json"
Settings = { hideKey = "RightShift", autoQuest = false, questWorld = "pirate", questLine = "All", questMoveType = "Walk", bossFarm = false, bossOneShot = false, bossWorld = "alien", bossMoveType = "Walk", oneShotRun = false, runWorld = "pirate", selectedRun = "pirate_lieutenant", runMoveType = "Walk", magnetDrops = false, magnetRadius = 120, raidOneShot = false, raidLoop = false, raidBase = "marines", raidTier = 0, raidMoveType = "Walk", autoTower = false, towerAutoRetry = false, towerId = "infinite", towerMoveType = "Walk", antiAfk = true, fastSnapTeam = true, savedTeams = {}, modeTeams = { farm = "Current", boss = "Current", raid = "Current", tower = "Current" } } -- LeftShift is the game's Sprint

pcall(function()
	if isfile and isfile(CONFIG_FILE) then
		local saved = HttpService:JSONDecode(readfile(CONFIG_FILE))
		for k, v in pairs(saved) do
			Settings[k] = v
		end
	end
end)
if not pcall(function()
	return Enum.KeyCode[Settings.hideKey]
end) then
	Settings.hideKey = "RightShift"
end

function saveSettings()
	pcall(function()
		writefile(CONFIG_FILE, HttpService:JSONEncode(Settings))
	end)
end

-- Restore Auto Quest, Boss Farm, Raid, Tower, or One-Shot Run across place teleports
if Settings.autoTower then
	S.autoTower = true
elseif Settings.raidLoop then
	S.raidLoop = true
elseif Settings.raidOneShot then
	S.raidOneShot = true
elseif Settings.oneShotRun then
	S.oneShotRun = true
elseif Settings.bossFarm then
	S.bossFarm = true
elseif Settings.bossOneShot then
	S.bossOneShot = true
elseif Settings.autoQuest then
	S.autoQuest = true
end
if type(Settings.towerAutoRetry) == "boolean" then
	S.towerAutoRetry = Settings.towerAutoRetry
end
if Settings.towerId == "infinite" then
	S.towerId = Settings.towerId
end
if Settings.towerMoveType == "Walk" or Settings.towerMoveType == "Tween Teleport" then
	S.towerMoveType = Settings.towerMoveType
end
if type(Settings.antiAfk) == "boolean" then
	S.antiAfk = Settings.antiAfk
end
if type(Settings.fastSnapTeam) == "boolean" then
	S.fastSnapTeam = Settings.fastSnapTeam
end
if type(Settings.savedTeams) == "table" then
	S.savedTeams = Settings.savedTeams
end
if type(Settings.modeTeams) == "table" then
	for k, v in pairs(Settings.modeTeams) do
		S.modeTeams[k] = v
	end
end

-- Anti-AFK (3 layers):
-- 1) LocalPlayer.Idled -> VirtualUser click (prevents Roblox 20-min idle kick)
-- 2) Disables ClientAfkService's Idled connection via getconnections (prevents ACX 13-min server rejoin)
-- 3) Failsafe loop: if AfkSinceAttribute ever becomes set, fires Network.AfkExit:FireServer()
local disabledAfkConns = {}
local function applyAntiAfk()
	if not getconnections then
		return
	end
	if S.antiAfk and not stopped then
		local okC, conns = pcall(getconnections, LocalPlayer.Idled)
		if okC and type(conns) == "table" then
			for _, c in ipairs(conns) do
				if c.Enabled and c.Function then
					local okE, env = pcall(getfenv, c.Function)
					local scr = okE and env and rawget(env, "script")
					if scr and string.find(scr.Name, "Afk", 1, true) then
						pcall(function() c:Disable() end)
						disabledAfkConns[c] = true
					end
				end
			end
		end
	else
		for c in pairs(disabledAfkConns) do
			pcall(function() c:Enable() end)
		end
		table.clear(disabledAfkConns)
	end
end

table.insert(connections, LocalPlayer.Idled:Connect(function()
	if S.antiAfk and not stopped then
		pcall(function()
			VirtualUser:CaptureController()
			VirtualUser:ClickButton2(Vector2.new())
		end)
		S.antiAfkBlocked += 1
	end
end))
applyAntiAfk()

task.spawn(function()
	local afkAttr = OverworldMode and OverworldMode.AfkSinceAttribute or "AfkSince"
	while not stopped do
		if S.antiAfk then
			applyAntiAfk()
			if LocalPlayer:GetAttribute(afkAttr) ~= nil and Network.AfkExit then
				pcall(function() Network.AfkExit:FireServer() end)
				S.antiAfkBlocked += 1
			end
		end
		task.wait(30)
	end
end)
if type(Settings.raidBase) == "string" and Settings.raidBase ~= "" then
	S.raidBase = Settings.raidBase
end
if type(Settings.raidTier) == "number" then
	S.raidTier = math.clamp(math.floor(Settings.raidTier), 0, 10)
end
if Settings.raidMoveType == "Walk" or Settings.raidMoveType == "Tween Teleport" then
	S.raidMoveType = Settings.raidMoveType
end
if type(Settings.runWorld) == "string" and Settings.runWorld ~= "" then
	S.runWorld = Settings.runWorld
end
if type(Settings.selectedRun) == "string" and Settings.selectedRun ~= "" then
	S.selectedRun = Settings.selectedRun
end
if Settings.runMoveType == "Walk" or Settings.runMoveType == "Tween Teleport" then
	S.runMoveType = Settings.runMoveType
end
if type(Settings.magnetDrops) == "boolean" then
	S.magnetDrops = Settings.magnetDrops
end
if type(Settings.magnetRadius) == "number" then
	S.magnetRadius = math.clamp(math.floor(Settings.magnetRadius), 20, 150)
end
applyMagnet()
if type(Settings.bossWorld) == "string" and Settings.bossWorld ~= "" then
	S.bossWorld = Settings.bossWorld
end
if Settings.bossMoveType == "Walk" or Settings.bossMoveType == "Tween Teleport" then
	S.bossMoveType = Settings.bossMoveType
end
if type(Settings.questWorld) == "string" and Settings.questWorld ~= "" then
	S.questWorld = Settings.questWorld
end
if type(Settings.questLine) == "string" and Settings.questLine ~= "" then
	S.questLine = Settings.questLine
end
if Settings.questMoveType == "Walk" or Settings.questMoveType == "Tween Teleport" then
	S.questMoveType = Settings.questMoveType
end

local qot = queue_on_teleport or (syn and syn.queue_on_teleport)
if qot and not genv.ACX_Hub_TeleportQueued then
	genv.ACX_Hub_TeleportQueued = true
	pcall(qot, [[
		if not game:IsLoaded() then game.Loaded:Wait() end
		task.wait(3)
		pcall(function()
			if isfile and isfile("AnimeChampionsXHub.luau") then
				loadstring(readfile("AnimeChampionsXHub.luau"))()
			else
				loadstring(game:HttpGet("https://raw.githubusercontent.com/HelloWorld-Boop666/PlayerGang/main/Loader.luau"))()
			end
		end)
	]])
end

local bindingKey = false -- true while the Config page waits for a key press
local gui = Instance.new("ScreenGui")
gui.Name = "ACX_Hub"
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

local holder = make("Frame", {
	Name = "Main",
	Size = UDim2.fromOffset(WIDTH, HEIGHT),
	Position = UDim2.new(0.5, -WIDTH / 2, 0.5, -HEIGHT / 2),
	BackgroundTransparency = 1,
	Parent = gui,
})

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
local titleLabel = make("TextLabel", {
	Size = UDim2.new(1, 0, 1, 0),
	BackgroundTransparency = 1,
	Font = Enum.Font.GothamBold,
	TextSize = 17,
	TextXAlignment = Enum.TextXAlignment.Center,
	TextColor3 = T.Accent,
	Text = "Player Gang  |  Anime Champions X",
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
make("Frame", { Size = UDim2.new(0, 12, 1, 0), Position = UDim2.new(1, -12, 0, 0), BackgroundColor3 = T.Sidebar, BorderSizePixel = 0, ZIndex = 2, Parent = sidebarBg })
make("Frame", { Size = UDim2.new(1, 0, 0, 12), BackgroundColor3 = T.Sidebar, BorderSizePixel = 0, ZIndex = 2, Parent = sidebarBg })
make("Frame", { Size = UDim2.new(0, 1, 1, 0), Position = UDim2.new(1, 0, 0, 0), BackgroundColor3 = T.Stroke, BorderSizePixel = 0, ZIndex = 3, Parent = sidebarBg })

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

-- [NN] NAME pill, left aligned, accent line to the right, 18 px gap above (none on the first)
local function section(page, text)
	sectionCounters[page] = (sectionCounters[page] or 0) + 1
	local first = sectionCounters[page] == 1
	local GAP = first and 0 or 18
	local r = make("Frame", {
		Size = UDim2.new(1, 0, 0, 38 + GAP),
		BackgroundTransparency = 1,
		LayoutOrder = nextOrder(),
		ZIndex = 2,
		Parent = page,
	}, { make("UIPadding", { Name = "Gap", PaddingTop = UDim.new(0, GAP) }) })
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
	local line = make("Frame", { Size = UDim2.new(0, 0, 0, 1), Position = UDim2.new(0, 0, 0, 19), BackgroundColor3 = T.Accent, BackgroundTransparency = 0.5, BorderSizePixel = 0, ZIndex = 2, Parent = r })
	local function place()
		local w = tag.AbsoluteSize.X + 12
		line.Position = UDim2.new(0, w, 0, 19)
		line.Size = UDim2.new(1, -w, 0, 1)
	end
	table.insert(connections, tag:GetPropertyChangedSignal("AbsoluteSize"):Connect(place))
	task.defer(place)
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

local function boxify(r)
	r.BackgroundTransparency = 0
	r.BackgroundColor3 = T.Field
	local s = stroke(T.Stroke, 1, 0)
	s.Parent = r
	return s
end

local refreshers = {}

-- row with a switch on the right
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

local function actionButton(page, getText, onClick)
	local r = row(page, 34)
	local s = boxify(r)
	local btn = make("TextButton", {
		Size = UDim2.fromScale(1, 1),
		BackgroundTransparency = 1,
		Font = Enum.Font.GothamBold,
		TextSize = 14,
		TextColor3 = T.Text,
		RichText = true,
		Text = "",
		AutoButtonColor = false,
		ZIndex = 4,
		Parent = r,
	})
	local function refresh()
		btn.Text = type(getText) == "function" and getText() or tostring(getText)
	end
	table.insert(connections, btn.MouseEnter:Connect(function()
		s.Color = T.Accent
	end))
	table.insert(connections, btn.MouseLeave:Connect(function()
		s.Color = T.Stroke
	end))
	table.insert(connections, btn.MouseButton1Click:Connect(function()
		pcall(onClick)
		refresh()
	end))
	table.insert(refreshers, refresh)
	refresh()
	return r, btn
end

-- click-to-open list. getItems() returns { {text, right, isOn(), onClick()} }.
-- rebuildKey() changes -> the list is rebuilt (e.g. another world). closeOnPick for single choice.
local function dropList(page, getHeader, getItems, rebuildKey, closeOnPick)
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
		TextTruncate = Enum.TextTruncate.AtEnd,
		RichText = true,
		Text = "",
		ZIndex = 3,
		Parent = r,
	})
	local arrow = make("TextLabel", {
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
	local listFrame = make("Frame", {
		Size = UDim2.new(1, 0, 0, 0),
		AutomaticSize = Enum.AutomaticSize.Y,
		BackgroundColor3 = T.Field,
		BorderSizePixel = 0,
		Visible = false,
		LayoutOrder = nextOrder(),
		ZIndex = 2,
		Parent = page,
	}, {
		corner(4),
		make("UIListLayout", { Padding = UDim.new(0, 2), SortOrder = Enum.SortOrder.LayoutOrder }),
		make("UIPadding", { PaddingTop = UDim.new(0, 6), PaddingBottom = UDim.new(0, 6), PaddingLeft = UDim.new(0, 8), PaddingRight = UDim.new(0, 8) }),
	})
	stroke(T.Stroke, 1, 0).Parent = listFrame

	local open, builtFor = false, nil
	local rowRefreshers = {}
	local function refreshHeader()
		label.Text = getHeader()
		arrow.Rotation = open and 90 or -90
	end
	local rowConns = {}
	table.insert(connections, {
		Disconnect = function()
			for _, rc in ipairs(rowConns) do
				pcall(rc.Disconnect, rc)
			end
			table.clear(rowConns)
		end,
	})
	local function rebuild()
		for _, rc in ipairs(rowConns) do
			pcall(rc.Disconnect, rc)
		end
		table.clear(rowConns)
		for _, c in ipairs(listFrame:GetChildren()) do
			if c:IsA("TextButton") then
				c:Destroy()
			end
		end
		rowRefreshers = {}
		builtFor = rebuildKey and rebuildKey() or true
		for i, item in ipairs(getItems()) do
			local b = make("TextButton", {
				Size = UDim2.new(1, 0, 0, 28),
				BackgroundColor3 = T.Tint,
				BackgroundTransparency = 1,
				AutoButtonColor = false,
				Text = "",
				LayoutOrder = i,
				ZIndex = 3,
				Parent = listFrame,
			}, { corner(4) })
			local box = make("Frame", { Size = UDim2.fromOffset(14, 14), Position = UDim2.new(0, 4, 0.5, -7), BackgroundColor3 = T.Off, BorderSizePixel = 0, ZIndex = 4, Parent = b }, { corner(closeOnPick and 7 or 3) })
			stroke(T.Accent, 1, 0.4).Parent = box
			make("TextLabel", {
				Size = UDim2.new(1, -110, 1, 0),
				Position = UDim2.fromOffset(26, 0),
				BackgroundTransparency = 1,
				Font = Enum.Font.GothamMedium,
				TextSize = 14,
				TextXAlignment = Enum.TextXAlignment.Left,
				TextColor3 = T.Text,
				TextTruncate = Enum.TextTruncate.AtEnd,
				RichText = true,
				Text = item.text,
				ZIndex = 4,
				Parent = b,
			})
			make("TextLabel", {
				Size = UDim2.fromOffset(80, 28),
				Position = UDim2.new(1, -84, 0, 0),
				BackgroundTransparency = 1,
				Font = Enum.Font.Code,
				TextSize = 13,
				TextXAlignment = Enum.TextXAlignment.Right,
				TextColor3 = T.Dim,
				Text = item.right or "",
				ZIndex = 4,
				Parent = b,
			})
			local function refresh()
				box.BackgroundColor3 = item.isOn() and T.Accent or T.Off
			end
			table.insert(rowConns, b.MouseEnter:Connect(function()
				b.BackgroundTransparency = 0
			end))
			table.insert(rowConns, b.MouseLeave:Connect(function()
				b.BackgroundTransparency = 1
			end))
			table.insert(rowConns, b.MouseButton1Click:Connect(function()
				item.onClick()
				for _, f in ipairs(rowRefreshers) do
					f()
				end
				if closeOnPick then
					open = false
					listFrame.Visible = false
				end
				refreshHeader()
			end))
			table.insert(rowRefreshers, refresh)
			refresh()
		end
	end
	table.insert(connections, hit.MouseEnter:Connect(function()
		s.Color = T.Accent
	end))
	table.insert(connections, hit.MouseLeave:Connect(function()
		s.Color = T.Stroke
	end))
	table.insert(connections, hit.MouseButton1Click:Connect(function()
		open = not open
		if open and builtFor ~= (rebuildKey and rebuildKey() or true) then
			rebuild()
		end
		listFrame.Visible = open
		refreshHeader()
	end))
	table.insert(refreshers, function()
		if open and rebuildKey and builtFor ~= rebuildKey() then
			rebuild()
		end
		refreshHeader()
	end)
	refreshHeader()
	return r
end

-- progressive bar, left (min) to right (max); click or drag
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

local function info(page, getText)
	local r = row(page, 30)
	boxify(r)
	local l = rowLabel(r, "", 1)
	l.Size = UDim2.new(1, -24, 1, 0)
	l.Position = UDim2.fromOffset(12, 0)
	l.Font = Enum.Font.Code
	l.TextSize = 13
	l.TextColor3 = T.Dim
	l.RichText = true
	table.insert(refreshers, function()
		l.Text = getText()
	end)
	return l
end

-- key picker: click, then press any keyboard key (Esc cancels). Mouse buttons are ignored.
local GAME_KEYS = { LeftShift = "game Sprint" }
local function keybind(page, text, get, set)
	local r = row(page)
	rowLabel(r, text, 0.6)
	local btn = make("TextButton", {
		Size = UDim2.fromOffset(150, 26),
		Position = UDim2.new(1, -152, 0.5, -13),
		BackgroundColor3 = T.Off,
		BorderSizePixel = 0,
		Font = Enum.Font.GothamBold,
		TextSize = 13,
		TextColor3 = T.Text,
		AutoButtonColor = false,
		ZIndex = 4,
		Parent = r,
	}, { corner(6) })
	local btnStroke = stroke(T.Accent, 1, 0.5)
	btnStroke.Parent = btn
	local function refresh()
		if bindingKey then
			btn.Text = "press a key..."
			btn.TextColor3 = T.Accent
		else
			local name = get()
			btn.Text = GAME_KEYS[name] and (name .. " (" .. GAME_KEYS[name] .. ")") or name
			btn.TextColor3 = T.Text
		end
	end
	table.insert(connections, btn.MouseButton1Click:Connect(function()
		bindingKey = true
		refresh()
	end))
	table.insert(connections, UserInputService.InputBegan:Connect(function(input)
		if not bindingKey or input.UserInputType ~= Enum.UserInputType.Keyboard then
			return
		end
		if input.KeyCode ~= Enum.KeyCode.Escape and input.KeyCode ~= Enum.KeyCode.Unknown then
			set(input.KeyCode.Name)
		end
		task.defer(function()
			bindingKey = false -- after this frame, so the same press does not also hide the HUD
			refresh()
		end)
	end))
	table.insert(refreshers, refresh)
	refresh()
	return r
end

---------------------------------------------------------------------------------------------------
-- Pages (built one at a time, as approved)
---------------------------------------------------------------------------------------------------

-- Auto Farm
local farmPage = newPage("Auto Farm", 1)
local function modeTeamDropdown(page, labelPrefix, modeKey)
	dropList(page, function()
		return labelPrefix .. ': <font color="#FF2A3D">' .. tostring(S.modeTeams[modeKey] or "Current") .. "</font>"
	end, function()
		local items = {
			{
				text = "Current",
				right = "equipped now",
				isOn = function()
					return (S.modeTeams[modeKey] or "Current") == "Current"
				end,
				onClick = function()
					S.modeTeams[modeKey] = "Current"
					Settings.modeTeams = S.modeTeams
					saveSettings()
				end,
			},
		}
		for _, slot in ipairs(TEAM_SLOTS) do
			local saved = S.savedTeams[slot]
			local cnt = type(saved) == "table" and #saved or 0
			table.insert(items, {
				text = cnt > 0 and slot or ('<font color="#6E6A6E">' .. slot .. "</font>"),
				right = cnt > 0 and (tostring(cnt) .. " champs") or "(empty)",
				isOn = function()
					return S.modeTeams[modeKey] == slot
				end,
				onClick = function()
					S.modeTeams[modeKey] = slot
					Settings.modeTeams = S.modeTeams
					saveSettings()
				end,
			})
		end
		return items
	end, function()
		local parts = { tostring(S.modeTeams[modeKey] or "Current") }
		for _, slot in ipairs(TEAM_SLOTS) do
			local saved = S.savedTeams[slot]
			table.insert(parts, tostring(type(saved) == "table" and #saved or 0))
		end
		return table.concat(parts, ":")
	end, true)
end

section(farmPage, "Auto Farm")
toggle(farmPage, "Auto Farm", function()
	return S.autoFarm
end, function(v)
	S.autoFarm = v
	if v then
		S.farmRadius = false
		S.bossFarm = false
		S.autoQuest = false
		Settings.bossFarm = false
		Settings.autoQuest = false
		saveSettings()
	end
end)
modeTeamDropdown(farmPage, "Team Farm", "farm")
toggle(farmPage, "Fast Snap Team (unequip/equip on arrival)", function()
	return S.fastSnapTeam
end, function(v)
	S.fastSnapTeam = v
	Settings.fastSnapTeam = v
	saveSettings()
end)

-- Select Type (movement)
dropList(farmPage, function()
	return 'Select Type: <font color="#FF2A3D">' .. S.moveType .. "</font>"
end, function()
	local items = {}
	for _, t in ipairs({ "Walk", "Tween Teleport" }) do
		table.insert(items, {
			text = t,
			right = t == "Tween Teleport" and "~72 studs/s, ground" or "Path + Dash",
			isOn = function()
				return S.moveType == t
			end,
			onClick = function()
				S.moveType = t
			end,
		})
	end
	return items
end, nil, true)

toggle(farmPage, "Dash + Jump on long stretches", function()
	return S.dashBoost
end, function(v)
	S.dashBoost = v
end)

-- Select Mob (multi; empty = all)
dropList(farmPage, function()
	local picked = {}
	for n in pairs(S.selectedMobs) do
		table.insert(picked, n)
	end
	table.sort(picked)
	local txt = #picked == 0 and "All enemies" or table.concat(picked, ", ")
	return 'Select Mob: <font color="#FF2A3D">' .. txt .. "</font>"
end, function()
	local items = {}
	for _, e in ipairs(worldMobTypes()) do
		local lvl = e.minLvl == e.maxLvl and ("Lv " .. e.minLvl) or string.format("Lv %d-%d", e.minLvl, e.maxLvl)
		table.insert(items, {
			text = e.name,
			right = string.format("%s  %d HP", lvl, e.maxHp),
			isOn = function()
				return S.selectedMobs[e.name] == true
			end,
			onClick = function()
				S.selectedMobs[e.name] = not S.selectedMobs[e.name] or nil
			end,
		})
	end
	return items
end, function()
	return tostring(currentWorld())
end, false)

-- Select Priority
dropList(farmPage, function()
	return 'Priority: <font color="#FF2A3D">' .. S.priority .. "</font>"
end, function()
	local items = {}
	local desc = { Strongest = "most HP first", Weakest = "least HP first", Nearest = "closest first" }
	for _, p in ipairs({ "Strongest", "Weakest", "Nearest" }) do
		table.insert(items, {
			text = p,
			right = desc[p],
			isOn = function()
				return S.priority == p
			end,
			onClick = function()
				S.priority = p
			end,
		})
	end
	return items
end, nil, true)

info(farmPage, function()
	return string.format("FARM :: %s", S.farmStatus)
end)
info(farmPage, function()
	return string.format("orders %d  |  kills %d  |  dashes %d  |  ult %s", S.engages, S.kills, S.dashes, S.ultStatus)
end)

section(farmPage, "Farm Radius")
toggle(farmPage, "Farm Radius (stationary, max attack range)", function()
	return S.farmRadius
end, function(v)
	S.farmRadius = v
	if v then
		S.autoFarm = false
		S.bossFarm = false
		S.autoQuest = false
		Settings.bossFarm = false
		Settings.autoQuest = false
		saveSettings()
		pcall(Walker.stop)
	end
end)
dropList(farmPage, function()
	return 'Radius Priority: <font color="#FF2A3D">' .. S.radiusPriority .. "</font>"
end, function()
	local items = {}
	local desc = {
		Weakest = "least HP first",
		Strongest = "most HP first",
		Nearest = "closest first",
		Farthest = "farthest in range first",
	}
	for _, p in ipairs({ "Weakest", "Strongest", "Nearest", "Farthest" }) do
		table.insert(items, {
			text = p,
			right = desc[p],
			isOn = function()
				return S.radiusPriority == p
			end,
			onClick = function()
				S.radiusPriority = p
			end,
		})
	end
	return items
end, nil, true)
info(farmPage, function()
	return string.format("RADIUS :: %s  |  kills %d", S.radiusStatus, S.radiusKills)
end)

section(farmPage, "Boss Farm")
toggle(farmPage, "Boss Farm (auto loop)", function()
	return S.bossFarm
end, function(v)
	S.bossFarm = v
	Settings.bossFarm = v
	if v then
		S.bossOneShot = false
		Settings.bossOneShot = false
		S.autoFarm = false
		S.farmRadius = false
		S.autoQuest = false
		S.oneShotRun = false
		S.raidOneShot = false
		S.raidLoop = false
		S.autoTower = false
		Settings.autoQuest = false
		Settings.oneShotRun = false
		Settings.raidOneShot = false
		Settings.raidLoop = false
		Settings.autoTower = false
		pcall(Walker.stop)
	end
	saveSettings()
end)
toggle(farmPage, "Kill Boss Once (1x, auto-off)", function()
	return S.bossOneShot
end, function(v)
	S.bossOneShot = v
	Settings.bossOneShot = v
	if v then
		S.bossFarm = false
		S.autoFarm = false
		S.farmRadius = false
		S.autoQuest = false
		S.oneShotRun = false
		S.raidOneShot = false
		S.raidLoop = false
		S.autoTower = false
		Settings.bossFarm = false
		Settings.autoQuest = false
		Settings.oneShotRun = false
		Settings.raidOneShot = false
		Settings.raidLoop = false
		Settings.autoTower = false
		pcall(Walker.stop)
	else
		pcall(Walker.stop)
	end
	saveSettings()
end)
modeTeamDropdown(farmPage, "Boss Team", "boss")
dropList(farmPage, function()
	return 'Boss World: <font color="#FF2A3D">' .. tostring(S.bossWorld) .. "</font>"
end, function()
	local items = {}
	local worlds = (OverworldMode.getReleasedWorldIds and OverworldMode.getReleasedWorldIds()) or { "alien", "pirate", "ninja", "city", "ant" }
	for _, w in ipairs(worlds) do
		local name = (OverworldMode.getBossName and OverworldMode.getBossName(w)) or w
		table.insert(items, {
			text = w,
			right = tostring(name),
			isOn = function()
				return S.bossWorld == w
			end,
			onClick = function()
				S.bossWorld = w
				Settings.bossWorld = w
				saveSettings()
			end,
		})
	end
	return items
end, nil, true)
dropList(farmPage, function()
	return 'Boss Move Type: <font color="#FF2A3D">' .. S.bossMoveType .. "</font>"
end, function()
	local items = {}
	for _, t in ipairs({ "Walk", "Tween Teleport" }) do
		table.insert(items, {
			text = t,
			right = t == "Tween Teleport" and "~72 studs/s, ground" or "Path + Dash",
			isOn = function()
				return S.bossMoveType == t
			end,
			onClick = function()
				S.bossMoveType = t
				Settings.bossMoveType = t
				saveSettings()
			end,
		})
	end
	return items
end, nil, true)
info(farmPage, function()
	return string.format("BOSS :: %s  |  kills %d", S.bossStatus, S.bossKills)
end)
info(farmPage, function()
	return '<font color="#FF2A3D">Tip:</font> Turn Boss Farm OFF inside the Boss room to stop the loop.'
end)

section(farmPage, "Auto Quest")
toggle(farmPage, "Auto Quest", function()
	return S.autoQuest
end, function(v)
	S.autoQuest = v
	Settings.autoQuest = v
	if v then
		S.autoFarm = false
		S.farmRadius = false
		S.bossFarm = false
		Settings.bossFarm = false
		pcall(Walker.stop)
	end
	saveSettings()
end)
dropList(farmPage, function()
	return 'Quest World: <font color="#FF2A3D">' .. tostring(S.questWorld) .. "</font>"
end, function()
	local items = {}
	local worlds = (OverworldMode.getReleasedWorldIds and OverworldMode.getReleasedWorldIds()) or { "alien", "pirate", "ninja", "city", "ant" }
	for _, w in ipairs(worlds) do
		table.insert(items, {
			text = w,
			right = w == "alien" and "World 1" or (w == "pirate" and "World 2" or (w == "ninja" and "World 3" or (w == "city" and "World 4" or (w == "ant" and "World 5" or "")))),
			isOn = function()
				return S.questWorld == w
			end,
			onClick = function()
				S.questWorld = w
				S.questLine = "All"
				Settings.questWorld = w
				Settings.questLine = "All"
				saveSettings()
			end,
		})
	end
	return items
end, nil, true)
dropList(farmPage, function()
	local label = S.questLine == "All" and "All (in order)" or tostring(S.questLine)
	return 'Quest Mission: <font color="#FF2A3D">' .. label .. "</font>"
end, function()
	local items = {
		{
			text = "All (in order)",
			right = "NPCs in order",
			isOn = function()
				return S.questLine == "All"
			end,
			onClick = function()
				S.questLine = "All"
				Settings.questLine = "All"
				saveSettings()
			end,
		},
	}
	local ok, ctx = pcall(Fusion.peek, QuestContext)
	if ok and type(ctx) == "table" then
		local lines = QuestLogic.worldLinesHere(S.questWorld or "alien", ctx) or {}
		local c = ctx.claimedQuestlines or {}
		for _, line in ipairs(lines) do
			table.insert(items, {
				text = line.displayName or line.id,
				right = string.format("%d/%d", c[line.id] or 0, #line.quests),
				isOn = function()
					return S.questLine == line.id
				end,
				onClick = function()
					S.questLine = line.id
					Settings.questLine = line.id
					saveSettings()
				end,
			})
		end
	end
	return items
end, function()
	return tostring(S.questWorld)
end, true)
dropList(farmPage, function()
	return 'Quest Move Type: <font color="#FF2A3D">' .. S.questMoveType .. "</font>"
end, function()
	local items = {}
	for _, t in ipairs({ "Walk", "Tween Teleport" }) do
		table.insert(items, {
			text = t,
			right = t == "Tween Teleport" and "~72 studs/s, ground" or "Path + Dash",
			isOn = function()
				return S.questMoveType == t
			end,
			onClick = function()
				S.questMoveType = t
				Settings.questMoveType = t
				saveSettings()
			end,
		})
	end
	return items
end, nil, true)
info(farmPage, function()
	return string.format("QUEST :: %s", S.questStatus)
end)
info(farmPage, function()
	return questWorldProgressText()
end)

section(farmPage, "Run / Mission (One-Shot)")
toggle(farmPage, "Start Run (1x — auto-off on return)", function()
	return S.oneShotRun
end, function(v)
	S.oneShotRun = v
	Settings.oneShotRun = v
	if v then
		S.autoFarm = false
		S.farmRadius = false
		S.bossFarm = false
		S.autoQuest = false
		Settings.bossFarm = false
		Settings.autoQuest = false
		pcall(Walker.stop)
	end
	saveSettings()
end)
local RUNS_BY_WORLD = {
	alien = {
		{ id = "alien_corner", label = "Corner the General" },
	},
	pirate = {
		{ id = "pirate_lieutenant", label = "The Stockade Keys" },
		{ id = "pirate_jailbreak", label = "Jailbreak" },
		{ id = "pirate_cove", label = "The Dig" },
	},
	ninja = {
		{ id = "ninja_lightning_clan", label = "Thunder Road (Lightning)" },
		{ id = "ninja_sand_clan", label = "Into the Dunes (Sand)" },
		{ id = "ninja_water_clan", label = "The Water Hideout (Water)" },
		{ id = "ninja_fire_clan", label = "Put Out the Fires (Fire)" },
		{ id = "ninja_spire", label = "The Sealed Spire (Tower)" },
		{ id = "pirate_deeper_dig", label = "Deeper Dig" },
	},
	city = {
		{ id = "city_drill_chant", label = "Lesson: The Chant" },
		{ id = "city_drill_wall", label = "Lesson: The Wall" },
		{ id = "city_nest", label = "Lesson: The Nest" },
		{ id = "city_exam", label = "The Exam" },
		{ id = "city_quiet_veil", label = "The Quiet Veil" },
		{ id = "city_deep_veil", label = "The Deep Veil" },
		{ id = "city_veil_chase", label = "The Chase" },
		{ id = "Raids", label = "Warp to Raids (Champion City)" },
	},
}

dropList(farmPage, function()
	return 'Run World: <font color="#FF2A3D">' .. tostring(S.runWorld) .. "</font>"
end, function()
	local worlds = {
		{ id = "alien", right = "World 1" },
		{ id = "pirate", right = "World 2" },
		{ id = "ninja", right = "World 3" },
		{ id = "city", right = "World 4 (Curse City)" },
	}
	local items = {}
	for _, w in ipairs(worlds) do
		table.insert(items, {
			text = w.id,
			right = w.right,
			isOn = function()
				return S.runWorld == w.id
			end,
			onClick = function()
				S.runWorld = w.id
				Settings.runWorld = w.id
				local list = RUNS_BY_WORLD[w.id]
				if list and list[1] then
					S.selectedRun = list[1].id
					Settings.selectedRun = list[1].id
				end
				saveSettings()
			end,
		})
	end
	return items
end, nil, true)
dropList(farmPage, function()
	return 'Select Run: <font color="#FF2A3D">' .. tostring(S.selectedRun) .. "</font>"
end, function()
	local runs = RUNS_BY_WORLD[S.runWorld] or {}
	local items = {}
	for _, r in ipairs(runs) do
		table.insert(items, {
			text = r.label,
			right = r.id,
			isOn = function()
				return S.selectedRun == r.id
			end,
			onClick = function()
				S.selectedRun = r.id
				Settings.selectedRun = r.id
				saveSettings()
			end,
		})
	end
	return items
end, function()
	return tostring(S.runWorld)
end, true)
dropList(farmPage, function()
	return 'Run Move Type: <font color="#FF2A3D">' .. S.runMoveType .. "</font>"
end, function()
	local items = {}
	for _, t in ipairs({ "Walk", "Tween Teleport" }) do
		table.insert(items, {
			text = t,
			right = t == "Tween Teleport" and "~72 studs/s, ground" or "Path + Dash",
			isOn = function()
				return S.runMoveType == t
			end,
			onClick = function()
				S.runMoveType = t
				Settings.runMoveType = t
				saveSettings()
			end,
		})
	end
	return items
end, nil, true)
info(farmPage, function()
	return string.format("RUN :: %s", S.runStatus)
end)

-- Auto Star
local starPage = newPage("Auto Star", 2)
section(starPage, "Auto Star (Banner Summon)")
toggle(starPage, "Auto Star", function()
	return S.autoStar
end, function(v)
	S.autoStar = v
end)
toggle(starPage, "Auto Warp to Summon Stand (server warp)", function()
	return S.starAutoWarp
end, function(v)
	S.starAutoWarp = v
end)
dropList(starPage, function()
	local cfg = BannerConfig[S.starBanner]
	local name = cfg and cfg.displayName or tostring(S.starBanner)
	return 'Banner: <font color="#FF2A3D">' .. name .. " (" .. tostring(S.starBanner) .. ")</font>"
end, function()
	local items = {}
	local prog = {
		cleared = Fusion.peek(DataService.Fusion.ClearedBosses),
		unlocked = Fusion.peek(DataService.Fusion.UnlockedBanners),
		tutorialStep = Fusion.peek(DataService.Fusion.TutorialStep),
	}
	local ownsVip = (Fusion.peek(PurchaseService.OwnedPasses) or {})[VipPass.KEY] == true
	local running = Fusion.peek(LiveEventService.Running)
	for _, id in ipairs(BannerRules.orderedIds()) do
		local cfg = BannerConfig[id]
		local unlocked = BannerRules.isUnlocked(id, prog)
		local mult = LiveEvents.multiplier(running, "banner_pull_cost", id)
		local cost = cfg and BannerRules.pullCost(cfg, ownsVip, mult) or 50
		table.insert(items, {
			text = (cfg and cfg.displayName or id) .. " (" .. id .. ")",
			right = unlocked and (tostring(cost) .. " gems") or "locked",
			isOn = function()
				return S.starBanner == id
			end,
			onClick = function()
				S.starBanner = id
			end,
		})
	end
	return items
end, nil, true)
slider(starPage, function(v)
	return 'Pulls per summon: <font color="#FF2A3D">' .. tostring(v) .. "x</font>"
end, 1, 10, function()
	return S.starCount
end, function(v)
	S.starCount = v
end)
slider(starPage, function(v)
	return 'Delay between pulls: <font color="#FF2A3D">' .. tostring(v) .. "s</font> (human rate)"
end, 2, 10, function()
	return S.starDelay
end, function(v)
	S.starDelay = v
end)
info(starPage, function()
	return string.format("STAR :: %s", S.starStatus)
end)
info(starPage, function()
	return string.format("pulls %d  |  champions %d  |  banner %s", S.starPulls, S.starChamps, tostring(S.starBanner))
end)

section(starPage, "Auto Dismantle")
toggle(starPage, "Auto Dismantle after pull", function()
	return S.starAutoDismantle
end, function(v)
	S.starAutoDismantle = v
	if not v then
		S.starDismantleStatus = "Off"
	end
end)
dropList(starPage, function()
	local picked = {}
	for _, r in ipairs({ "Rare", "Epic", "Legendary", "Mythic", "Secret" }) do
		if S.starKeepShinyRarities[r] then
			table.insert(picked, r)
		end
	end
	local txt = #picked == 0 and "None (dismantle all shinies)" or table.concat(picked, ", ")
	return 'Keep Shiny Rarities: <font color="#FF2A3D">' .. txt .. "</font>"
end, function()
	local items = {}
	for _, r in ipairs({ "Rare", "Epic", "Legendary", "Mythic", "Secret" }) do
		table.insert(items, {
			text = r .. " Shiny",
			right = S.starKeepShinyRarities[r] and "keep" or "dismantle",
			isOn = function()
				return S.starKeepShinyRarities[r] == true
			end,
			onClick = function()
				S.starKeepShinyRarities[r] = not S.starKeepShinyRarities[r] or nil
			end,
		})
	end
	return items
end, nil, false)
dropList(starPage, function()
	local picked = {}
	for _, r in ipairs({ "Rare", "Epic", "Legendary", "Mythic" }) do
		if S.starDismantleRarities[r] then
			table.insert(picked, r)
		end
	end
	local txt = #picked == 0 and "None" or table.concat(picked, ", ")
	return 'Dismantle Rarities: <font color="#FF2A3D">' .. txt .. "</font>"
end, function()
	local items = {}
	for _, r in ipairs({ "Rare", "Epic", "Legendary", "Mythic" }) do
		table.insert(items, {
			text = r,
			right = S.starDismantleRarities[r] and "dismantle" or "keep",
			isOn = function()
				return S.starDismantleRarities[r] == true
			end,
			onClick = function()
				S.starDismantleRarities[r] = not S.starDismantleRarities[r] or nil
			end,
		})
	end
	return items
end, nil, false)
info(starPage, function()
	return string.format("DISMANTLE :: %s  |  total %d", S.starDismantleStatus, S.starDismantled)
end)

-- Auto Modes (below Auto Star)
local modesPage = newPage("Auto Modes", 3)
section(modesPage, "Auto Raid")
toggle(modesPage, "Start Raid (1x — auto-off on return)", function()
	return S.raidOneShot
end, function(v)
	S.raidOneShot = v
	Settings.raidOneShot = v
	if v then
		S.raidLoop = false
		Settings.raidLoop = false
		S.autoFarm = false
		S.farmRadius = false
		S.bossFarm = false
		S.autoQuest = false
		S.oneShotRun = false
		S.autoTower = false
		Settings.bossFarm = false
		Settings.autoQuest = false
		Settings.oneShotRun = false
		Settings.autoTower = false
		pcall(Walker.stop)
	end
	saveSettings()
end)
toggle(modesPage, "Auto Raid (Loop until disabled)", function()
	return S.raidLoop
end, function(v)
	S.raidLoop = v
	Settings.raidLoop = v
	if v then
		S.raidOneShot = false
		Settings.raidOneShot = false
		S.autoFarm = false
		S.farmRadius = false
		S.bossFarm = false
		S.autoQuest = false
		S.oneShotRun = false
		S.autoTower = false
		Settings.bossFarm = false
		Settings.autoQuest = false
		Settings.oneShotRun = false
		Settings.autoTower = false
		pcall(Walker.stop)
	end
	saveSettings()
end)
modeTeamDropdown(modesPage, "Raid Team", "raid")

local RAID_LIST = {
	{ id = "marines", label = "Marines", diff = "1 - Easiest" },
	{ id = "fire_clan", label = "Fire Clan", diff = "2 - Medium" },
	{ id = "curse_city", label = "Curse City", diff = "3 - Hard" },
	{ id = "ant_hive", label = "Ant Hive", diff = "4 - Hardest" },
}
dropList(modesPage, function()
	local name = tostring(S.raidBase)
	for _, r in ipairs(RAID_LIST) do
		if r.id == S.raidBase then
			name = r.label
			break
		end
	end
	return 'Select Raid: <font color="#FF2A3D">' .. name .. "</font>"
end, function()
	local items = {}
	local offered = getOfferedRaidSet()
	local hasOfferData = next(offered) ~= nil
	for _, r in ipairs(RAID_LIST) do
		local avail = (not hasOfferData) or offered[r.id] == true or (S.raidTier == 0 and r.id == "marines")
		local chestReady, chestTime = getRaidFreeChestInfo(r.id)
		local rowText
		if not avail then
			rowText = '<font color="#6E6A6E">' .. r.label .. "</font>"
		elseif chestReady == true then
			rowText = r.label .. '  <font color="#22C55E">[Free Chest]</font>'
		elseif chestReady == false and chestTime then
			rowText = r.label .. '  <font color="#F59E0B">[Chest: ' .. chestTime .. "]</font>"
		else
			rowText = r.label
		end
		table.insert(items, {
			text = rowText,
			right = avail and r.diff or "(out)",
			isOn = function()
				return avail and S.raidBase == r.id
			end,
			onClick = function()
				if not avail then
					if showTopBanner then
						showTopBanner("Raid Unavailable", r.label .. " is currently out of rotation (out).")
					end
					return
				end
				S.raidBase = r.id
				Settings.raidBase = r.id
				saveSettings()
			end,
		})
	end
	return items
end, function()
	local offered = getOfferedRaidSet()
	local keys = {}
	for k in pairs(offered) do table.insert(keys, k) end
	table.sort(keys)
	local fcdKey = ""
	if RaidOfferService and RaidOfferService.Keys then
		local okK, kTbl = pcall(Fusion.peek, RaidOfferService.Keys)
		if okK and type(kTbl) == "table" and type(kTbl.freeChestDays) == "table" then
			local parts = {}
			for rk, rv in pairs(kTbl.freeChestDays) do
				table.insert(parts, tostring(rk) .. "=" .. tostring(rv))
			end
			table.sort(parts)
			fcdKey = table.concat(parts, ",")
		end
	end
	local minBucket = math.floor(workspace:GetServerTimeNow() / 60)
	return table.concat(keys, ",") .. ":" .. tostring(S.raidTier) .. ":" .. fcdKey .. ":" .. tostring(minBucket)
end, true)

dropList(modesPage, function()
	local tLabel = S.raidTier == 0 and "Tier 0 (Intro)" or ("Tier " .. tostring(S.raidTier))
	return 'Select Tier: <font color="#FF2A3D">' .. tLabel .. "</font>"
end, function()
	local items = {}
	for t = 0, 10 do
		table.insert(items, {
			text = t == 0 and "Tier 0 (Intro)" or ("Tier " .. tostring(t)),
			right = "tier " .. tostring(t),
			isOn = function()
				return S.raidTier == t
			end,
			onClick = function()
				S.raidTier = t
				Settings.raidTier = t
				saveSettings()
			end,
		})
	end
	return items
end, nil, true)

dropList(modesPage, function()
	return 'Raid Move Type: <font color="#FF2A3D">' .. S.raidMoveType .. "</font>"
end, function()
	local items = {}
	for _, m in ipairs({ "Walk", "Tween Teleport" }) do
		table.insert(items, {
			text = m,
			right = m == "Tween Teleport" and "~72 studs/s, ground" or "Path + Dash",
			isOn = function()
				return S.raidMoveType == m
			end,
			onClick = function()
				S.raidMoveType = m
				Settings.raidMoveType = m
				saveSettings()
			end,
		})
	end
	return items
end, nil, true)

info(modesPage, function()
	return string.format("RAID :: %s  |  clears %d", S.raidStatus, S.raidClears)
end)

section(modesPage, "Auto Tower")
toggle(modesPage, "Auto Tower (climb automatically)", function()
	return S.autoTower
end, function(v)
	S.autoTower = v
	Settings.autoTower = v
	if v then
		S.raidOneShot = false
		S.raidLoop = false
		S.autoFarm = false
		S.farmRadius = false
		S.bossFarm = false
		S.autoQuest = false
		S.oneShotRun = false
		Settings.raidOneShot = false
		Settings.raidLoop = false
		Settings.bossFarm = false
		Settings.autoQuest = false
		Settings.oneShotRun = false
		pcall(Walker.stop)
	end
	saveSettings()
end)
toggle(modesPage, "Auto Retry on Defeat", function()
	return S.towerAutoRetry
end, function(v)
	S.towerAutoRetry = v
	Settings.towerAutoRetry = v
	saveSettings()
end)

modeTeamDropdown(modesPage, "Tower Team", "tower")

local TOWER_LIST = {
	{ id = "infinite", label = "Infinite Tower", implemented = true },
	{ id = "elemental", label = "Elemental Tower", implemented = false },
}
dropList(modesPage, function()
	local name = S.towerId == "elemental" and "Elemental Tower" or "Infinite Tower"
	return 'Select Tower: <font color="#FF2A3D">' .. name .. "</font>"
end, function()
	local stats = Fusion.peek(DataService.Fusion.Stats) or {}
	local bestF = tonumber(stats.HighestTowerFloor) or 0
	local items = {}
	for _, tw in ipairs(TOWER_LIST) do
		local avail = tw.implemented == true
		table.insert(items, {
			text = avail and tw.label or ('<font color="#6E6A6E">' .. tw.label .. "</font>"),
			right = avail and ("Best: F" .. tostring(bestF)) or "(soon)",
			isOn = function()
				return avail and S.towerId == tw.id
			end,
			onClick = function()
				if not avail then
					if showTopBanner then
						showTopBanner("Elemental Tower", "Elemental Tower is not implemented yet.")
					end
					return
				end
				S.towerId = tw.id
				Settings.towerId = tw.id
				saveSettings()
			end,
		})
	end
	return items
end, function()
	local stats = Fusion.peek(DataService.Fusion.Stats) or {}
	return tostring(S.towerId) .. ":" .. tostring(stats.HighestTowerFloor or 0)
end, true)

dropList(modesPage, function()
	return 'Tower Move Type: <font color="#FF2A3D">' .. S.towerMoveType .. "</font>"
end, function()
	local items = {}
	for _, m in ipairs({ "Walk", "Tween Teleport" }) do
		table.insert(items, {
			text = m,
			right = m == "Tween Teleport" and "~50 studs/s, ground" or "Path + Dash",
			isOn = function()
				return S.towerMoveType == m
			end,
			onClick = function()
				S.towerMoveType = m
				Settings.towerMoveType = m
				saveSettings()
			end,
		})
	end
	return items
end, nil, true)

info(modesPage, function()
	local stats = Fusion.peek(DataService.Fusion.Stats) or {}
	local bestF = tonumber(stats.HighestTowerFloor) or 0
	return string.format("TOWER :: %s  |  best floor %d", S.towerStatus, bestF)
end)

-- Auto Currency
local traitPage = newPage("Auto Currency", 4)
section(traitPage, "Auto Trait")
toggle(traitPage, "Auto Trait", function()
	return S.autoTrait
end, function(v)
	S.autoTrait = v
	if not v then
		S.traitStatus = "Off"
	end
end)

local function traitChampLabel(uid)
	if not uid then
		return "None"
	end
	local champs = Fusion.peek(DataService.Fusion.Champions) or {}
	local c = champs[uid]
	if not c then
		return tostring(uid)
	end
	local def = CharacterDefs.get and CharacterDefs.get(c.id)
	local name = def and def.displayName or tostring(c.id)
	return string.format("%s Lv.%d", name, c.level or 1)
end

dropList(traitPage, function()
	return 'Champion: <font color="#FF2A3D">' .. traitChampLabel(S.traitChampionUid) .. "</font>"
end, function()
	local champs = Fusion.peek(DataService.Fusion.Champions) or {}
	local eqMap = {}
	for i, u in ipairs(equippedUids()) do
		eqMap[u] = i
	end
	local list = {}
	for uid, c in pairs(champs) do
		if type(c) == "table" then
			local def = CharacterDefs.get and CharacterDefs.get(c.id)
			local name = def and def.displayName or tostring(c.id)
			local tid = type(c.traits) == "table" and c.traits[S.traitSlot or TraitDefs.DEFAULT_SLOT] or nil
			local tDef = tid and TraitDefs.tryGet and TraitDefs.tryGet(tid)
			table.insert(list, {
				uid = uid,
				eq = eqMap[uid] or 999,
				lvl = c.level or 1,
				name = name,
				shiny = c.shiny == true,
				traitName = tDef and tDef.displayName or (tid or "-"),
			})
		end
	end
	table.sort(list, function(a, b)
		if a.eq ~= b.eq then
			return a.eq < b.eq
		end
		if a.lvl ~= b.lvl then
			return a.lvl > b.lvl
		end
		return a.name < b.name
	end)
	local items = {}
	for _, e in ipairs(list) do
		local prefix = e.eq < 999 and "[EQ] " or ""
		local shinyTag = e.shiny and " ★" or ""
		table.insert(items, {
			text = string.format("%s%s%s Lv.%d", prefix, e.name, shinyTag, e.lvl),
			right = e.traitName,
			isOn = function()
				return S.traitChampionUid == e.uid
			end,
			onClick = function()
				S.traitChampionUid = e.uid
			end,
		})
	end
	return items
end, function()
	local champs = Fusion.peek(DataService.Fusion.Champions) or {}
	local n = 0
	for _ in pairs(champs) do
		n += 1
	end
	return tostring(n) .. ":" .. tostring(S.traitRolls)
end, true)

local allTraitList = {}
do
	for _, tid in ipairs(TraitDefs.ids()) do
		local d = TraitDefs.tryGet and TraitDefs.tryGet(tid)
		if d and not d.retired then
			local rar = d.rarity or "Common"
			local dispRar = (RarityConfig.getDisplayName and RarityConfig.getDisplayName(rar)) or rar
			table.insert(allTraitList, {
				id = tid,
				name = d.displayName or tid,
				rarity = rar,
				rarityDisplay = dispRar,
				rank = (RarityConfig.getRank and RarityConfig.getRank(rar)) or 0,
			})
		end
	end
	table.sort(allTraitList, function(a, b)
		if a.rank ~= b.rank then
			return a.rank > b.rank
		end
		return string.lower(a.name) < string.lower(b.name)
	end)
end

dropList(traitPage, function()
	local picked = {}
	for _, t in ipairs(allTraitList) do
		if S.targetTraits[t.id] then
			table.insert(picked, t.name)
		end
	end
	local txt = #picked == 0 and "None selected" or (#picked <= 3 and table.concat(picked, ", ") or string.format("%d selected", #picked))
	return 'Target Traits: <font color="#FF2A3D">' .. txt .. "</font>"
end, function()
	local items = {}
	local lastCat = nil
	for _, t in ipairs(allTraitList) do
		if t.rarityDisplay ~= lastCat then
			lastCat = t.rarityDisplay
			local catRar = t.rarity
			table.insert(items, {
				text = '<font color="#FF2A3D"><b>── ' .. string.upper(lastCat) .. " ──</b></font>",
				right = "toggle all",
				isOn = function()
					local any = false
					for _, x in ipairs(allTraitList) do
						if x.rarity == catRar then
							any = true
							if not S.targetTraits[x.id] then
								return false
							end
						end
					end
					return any
				end,
				onClick = function()
					local allOn = true
					for _, x in ipairs(allTraitList) do
						if x.rarity == catRar and not S.targetTraits[x.id] then
							allOn = false
							break
						end
					end
					for _, x in ipairs(allTraitList) do
						if x.rarity == catRar then
							S.targetTraits[x.id] = (not allOn) or nil
						end
					end
				end,
			})
		end
		table.insert(items, {
			text = t.name,
			right = t.rarityDisplay,
			isOn = function()
				return S.targetTraits[t.id] == true
			end,
			onClick = function()
				S.targetTraits[t.id] = not S.targetTraits[t.id] or nil
			end,
		})
	end
	return items
end, nil, false)

info(traitPage, function()
	return string.format("TRAIT :: %s", S.traitStatus)
end)
info(traitPage, function()
	local items = Fusion.peek(DataService.Fusion.Items) or {}
	local cur = TraitDefs.REROLL_CURRENCY or "trait_tokens"
	return string.format("rolls %d  |  last: %s  |  tokens: %d", S.traitRolls, tostring(S.lastRolledTrait), items[cur] or 0)
end)

local runAscensionAll
section(traitPage, "Auto Ascension")
toggle(traitPage, "Ascension All (warp & ascend all eligible)", function()
	return S.ascendRunning
end, function(v)
	if v then
		runAscensionAll()
	else
		S.ascendRunning = false
		S.ascendStatus = "Stopped"
	end
end)
info(traitPage, function()
	return string.format("ASCEND :: %s  |  total %d", S.ascendStatus, S.ascendCount)
end)

-- [03] Stat Reroll
section(traitPage, "Stat Reroll")
toggle(traitPage, "Auto Stat Reroll", function()
	return S.autoStatReroll
end, function(v)
	S.autoStatReroll = v
	if not v then
		S.statStatus = "Off"
	end
end)

dropList(traitPage, function()
	return 'Stat Champion: <font color="#FF2A3D">' .. traitChampLabel(S.statChampionUid) .. "</font>"
end, function()
	local champs = Fusion.peek(DataService.Fusion.Champions) or {}
	local eqMap = {}
	for i, u in ipairs(equippedUids()) do
		eqMap[u] = i
	end
	local list = {}
	for uid, c in pairs(champs) do
		if type(c) == "table" then
			local def = CharacterDefs.get and CharacterDefs.get(c.id)
			local name = def and def.displayName or tostring(c.id)
			local sr = type(c.stat_rolls) == "table" and c.stat_rolls or {}
			local summary = string.format(
				"%s/%s/%s",
				(sr.strength and sr.strength.grade) or "-",
				(sr.spirit and sr.spirit.grade) or "-",
				(sr.vitality and sr.vitality.grade) or "-"
			)
			table.insert(list, {
				uid = uid,
				eq = eqMap[uid] or 999,
				lvl = c.level or 1,
				name = name,
				shiny = c.shiny == true,
				summary = summary,
			})
		end
	end
	table.sort(list, function(a, b)
		if a.eq ~= b.eq then return a.eq < b.eq end
		if a.lvl ~= b.lvl then return a.lvl > b.lvl end
		return a.name < b.name
	end)
	local items = {}
	for _, e in ipairs(list) do
		local prefix = e.eq < 999 and "[EQ] " or ""
		local shinyTag = e.shiny and " ★" or ""
		table.insert(items, {
			text = string.format("%s%s%s Lv.%d", prefix, e.name, shinyTag, e.lvl),
			right = e.summary,
			isOn = function()
				return S.statChampionUid == e.uid
			end,
			onClick = function()
				S.statChampionUid = e.uid
				table.clear(S.statLocked)
			end,
		})
	end
	return items
end, function()
	local champs = Fusion.peek(DataService.Fusion.Champions) or {}
	local n = 0
	for _ in pairs(champs) do n += 1 end
	return tostring(n) .. ":" .. tostring(S.statRollsCount)
end, true)

-- Target stat grades ordered highest -> lowest (SSS, SS, S, A, B, C, D, F)
local allStatGrades = {}
do
	local raw = StatRolls.grades() or {}
	for i = #raw, 1, -1 do
		table.insert(allStatGrades, raw[i])
	end
end

dropList(traitPage, function()
	local picked = {}
	for _, g in ipairs(allStatGrades) do
		if S.targetStatGrades[g.id] then
			table.insert(picked, g.id)
		end
	end
	local txt = #picked == 0 and "None selected" or table.concat(picked, ", ")
	return 'Target Stat Grades: <font color="#FF2A3D">' .. txt .. "</font>"
end, function()
	local items = {}
	for _, g in ipairs(allStatGrades) do
		local pct = string.format("+%d-%d%%", math.round((g.minBonus or 0) * 100), math.round((g.maxBonus or 0) * 100))
		table.insert(items, {
			text = "Grade " .. tostring(g.id),
			right = pct,
			isOn = function()
				return S.targetStatGrades[g.id] == true
			end,
			onClick = function()
				S.targetStatGrades[g.id] = not S.targetStatGrades[g.id] or nil
			end,
		})
	end
	return items
end, nil, false)

-- 3 stacked clickable stat rows (Strength, Spirit, Vitality) with lock toggle
local function lockedCount()
	local n = 0
	for _, v in pairs(S.statLocked) do
		if v then n += 1 end
	end
	return n
end

local function statLockCost(n)
	local okC, c = pcall(StatRolls.getRerollCost, n)
	if okC and type(c) == "table" then
		return c.stat_lock or n
	end
	return n
end

local STAT_LIST = StatRolls.stats() or {
	{ id = "strength", displayName = "Strength" },
	{ id = "spirit", displayName = "Spirit" },
	{ id = "vitality", displayName = "Vitality" },
}

for _, stDef in ipairs(STAT_LIST) do
	local statId = stDef.id
	local statName = stDef.displayName or statId
	local r = row(traitPage, 34)
	boxify(r)
	local btn = make("TextButton", {
		Size = UDim2.fromScale(1, 1),
		BackgroundTransparency = 1,
		Text = "",
		ZIndex = 5,
		Parent = r,
	})
	local leftLbl = make("TextLabel", {
		Size = UDim2.new(0.68, -12, 1, 0),
		Position = UDim2.fromOffset(12, 0),
		BackgroundTransparency = 1,
		Font = Enum.Font.GothamMedium,
		TextSize = 14,
		TextXAlignment = Enum.TextXAlignment.Left,
		TextColor3 = T.Text,
		RichText = true,
		ZIndex = 4,
		Parent = r,
	})
	local rightLbl = make("TextLabel", {
		Size = UDim2.new(0.32, -12, 1, 0),
		Position = UDim2.new(0.68, 0, 0, 0),
		BackgroundTransparency = 1,
		Font = Enum.Font.GothamBold,
		TextSize = 13,
		TextXAlignment = Enum.TextXAlignment.Right,
		TextColor3 = T.Dim,
		ZIndex = 4,
		Parent = r,
	})
	local function refreshStatRow()
		local champs = Fusion.peek(DataService.Fusion.Champions) or {}
		local c = S.statChampionUid and champs[S.statChampionUid] or nil
		local roll = c and type(c.stat_rolls) == "table" and c.stat_rolls[statId] or nil
		local grade = roll and tostring(roll.grade) or "-"
		local bonus = roll and roll.bonus and string.format("+%d%%", math.round(roll.bonus * 100)) or ""
		local isLocked = S.statLocked[statId] == true
		local gradeColor = S.targetStatGrades[grade] and "#4DFF88" or "#FF2A3D"
		leftLbl.Text = string.format('%s:  <font color="%s"><b>%s</b></font> %s', statName, gradeColor, grade, bonus)
		rightLbl.Text = isLocked and "LOCKED" or "UNLOCKED"
		rightLbl.TextColor3 = isLocked and Color3.fromRGB(255, 215, 70) or T.Dim
	end
	table.insert(connections, btn.MouseButton1Click:Connect(function()
		if S.statLocked[statId] then
			S.statLocked[statId] = nil
			refreshStatRow()
			return
		end
		local curLocks = lockedCount()
		if curLocks >= #STAT_LIST - 1 then
			showTopBanner("Cannot Lock All 3", "At least 1 stat must stay unlocked to roll.")
			return
		end
		local items = Fusion.peek(DataService.Fusion.Items) or {}
		local haveLocks = items.stat_lock or 0
		local needLocks = statLockCost(curLocks + 1)
		if haveLocks < needLocks then
			showTopBanner("No Stat Locks", string.format("You need %d Stat Lock(s) (you have %d).", needLocks, haveLocks))
			return
		end
		S.statLocked[statId] = true
		refreshStatRow()
	end))
	table.insert(refreshers, refreshStatRow)
	refreshStatRow()
end

info(traitPage, function()
	local items = Fusion.peek(DataService.Fusion.Items) or {}
	return string.format("STAT :: %s  |  rolls %d  |  rerolls %d  |  locks %d", S.statStatus, S.statRollsCount, items.stat_reroll or 0, items.stat_lock or 0)
end)

-- Top-center visual banner notification (used by Auto Ascension & Stat Reroll)
do
	local activeBanner
	showTopBanner = function(titleText, subText)
		pcall(function()
			if activeBanner then
				activeBanner:Destroy()
				activeBanner = nil
			end
			local banner = Instance.new("Frame")
			banner.Name = "ACX_TopBanner"
			banner.AnchorPoint = Vector2.new(0.5, 0)
			banner.Size = UDim2.fromOffset(390, 62)
			banner.Position = UDim2.new(0.5, 0, 0, 26)
			banner.BackgroundColor3 = Color3.fromRGB(12, 12, 14)
			banner.BorderSizePixel = 0
			banner.ZIndex = 50
			banner.Parent = gui
			activeBanner = banner

			Instance.new("UICorner", banner).CornerRadius = UDim.new(0, 8)
			local st = Instance.new("UIStroke")
			st.Color = Color3.fromRGB(255, 42, 61)
			st.Thickness = 2
			st.Parent = banner

			local icon = Instance.new("TextLabel")
			icon.Size = UDim2.fromOffset(44, 44)
			icon.Position = UDim2.new(0, 10, 0.5, -22)
			icon.BackgroundColor3 = Color3.fromRGB(34, 16, 20)
			icon.Font = Enum.Font.GothamBold
			icon.TextSize = 22
			icon.TextColor3 = Color3.fromRGB(255, 215, 70)
			icon.Text = "★"
			icon.ZIndex = 51
			icon.Parent = banner
			Instance.new("UICorner", icon).CornerRadius = UDim.new(0, 8)

			local tLbl = Instance.new("TextLabel")
			tLbl.Size = UDim2.new(1, -66, 0, 22)
			tLbl.Position = UDim2.fromOffset(62, 10)
			tLbl.BackgroundTransparency = 1
			tLbl.Font = Enum.Font.GothamBold
			tLbl.TextSize = 15
			tLbl.TextXAlignment = Enum.TextXAlignment.Left
			tLbl.TextColor3 = Color3.fromRGB(245, 243, 245)
			tLbl.Text = titleText
			tLbl.ZIndex = 51
			tLbl.Parent = banner

			local sLbl = Instance.new("TextLabel")
			sLbl.Size = UDim2.new(1, -66, 0, 18)
			sLbl.Position = UDim2.fromOffset(62, 34)
			sLbl.BackgroundTransparency = 1
			sLbl.Font = Enum.Font.GothamMedium
			sLbl.TextSize = 12
			sLbl.TextXAlignment = Enum.TextXAlignment.Left
			sLbl.TextColor3 = Color3.fromRGB(180, 165, 170)
			sLbl.Text = subText or ""
			sLbl.ZIndex = 51
			sLbl.Parent = banner

			task.delay(4.2, function()
				if activeBanner == banner then
					activeBanner = nil
				end
				pcall(function()
					banner:Destroy()
				end)
			end)
		end)
	end
end

local function isNearAscensionMachine()
	local ch = LocalPlayer.Character
	local hrp = ch and ch:FindFirstChild("HumanoidRootPart")
	if not hrp then
		return false
	end
	local spots = Fusion.peek(HubWarpService.Spots)
	local spot = spots and spots["npc:ascension"]
	if spot and spot.stand then
		return flatDist(spot.stand.Position, hrp.Position) <= 28
	end
	return false
end

runAscensionAll = function()
	if S.ascendRunning then
		return
	end
	S.ascendRunning = true
	task.spawn(function()
		local ok, err = pcall(function()
			-- Warp to the Ascension machine in Champion City if not near it
			if not isNearAscensionMachine() then
				S.ascendStatus = "Warping to Ascension machine..."
				if not Fusion.peek(HubWarpService.Busy) then
					pcall(HubWarpService.Warp, "npc:ascension")
					local wEnd = os.clock() + 10
					while not stopped and Fusion.peek(HubWarpService.Busy) and os.clock() < wEnd do
						task.wait(0.25)
					end
					task.wait(0.5)
				end
			end

			local ascendedThisRun = 0
			local safety = 0
			while not stopped and S.ascendRunning and safety < 80 do
				safety += 1
				local champs = Fusion.peek(DataService.Fusion.Champions) or {}
				local equipped = Fusion.peek(DataService.Fusion.EquippedChampions) or equippedUids()
				local function isEq(u)
					return table.find(equipped, u) ~= nil
				end

				-- Pick ONLY the single best primary copy per champion species (c.id):
				-- equipped first -> highest stars -> shiny -> highest level.
				-- Never ascends a duplicate copy when the main copy of that species is waiting for more fodder.
				local bestBySpecies = {}
				for uid, c in pairs(champs) do
					if type(c) == "table" and c.id then
						local entry = {
							uid = uid,
							id = c.id,
							eq = isEq(uid) and 0 or 1,
							stars = c.stars or 0,
							lvl = c.level or 1,
							shiny = c.shiny and 0 or 1,
							canStarUp = ChampionRules.starUpBlock(c) == nil,
						}
						local prev = bestBySpecies[c.id]
						local better = (prev == nil)
							or (entry.eq < prev.eq)
							or (entry.eq == prev.eq and entry.stars > prev.stars)
							or (entry.eq == prev.eq and entry.stars == prev.stars and entry.shiny < prev.shiny)
							or (entry.eq == prev.eq and entry.stars == prev.stars and entry.shiny == prev.shiny and entry.lvl > prev.lvl)
						if better then
							bestBySpecies[c.id] = entry
						end
					end
				end
				local candidates = {}
				for _, e in pairs(bestBySpecies) do
					if e.canStarUp then
						table.insert(candidates, e)
					end
				end
				table.sort(candidates, function(a, b)
					if a.eq ~= b.eq then return a.eq < b.eq end
					if a.stars ~= b.stars then return a.stars > b.stars end
					if a.shiny ~= b.shiny then return a.shiny < b.shiny end
					return a.lvl > b.lvl
				end)

				local didOne = false
				for _, cand in ipairs(candidates) do
					local copies = ChampionRules.autoFill(champs, cand.uid, isEq, {})
					if type(copies) == "table" and #copies > 0 then
						local plan = ChampionRules.planStarUp(champs, cand.uid, copies, isEq)
						if plan then
							S.ascendStatus = string.format("Ascending %s (+%d★)...", tostring(cand.uid), plan.stars or 1)
							local okF, resF = pcall(function()
								return Network.FuseChampion:InvokeServer(cand.uid, copies)
							end)
							if okF and type(resF) == "table" and resF.success then
								ascendedThisRun += 1
								S.ascendCount += 1
								didOne = true
								task.wait(0.35)
								break
							end
						end
					end
				end

				if not didOne then
					break
				end
			end

			if ascendedThisRun > 0 then
				S.ascendStatus = string.format("Done! Ascended %d champion(s)", ascendedThisRun)
				showTopBanner(
					"No Champions Left to Ascend",
					string.format("Ascended %d champion(s) — nothing left to ascend.", ascendedThisRun)
				)
			else
				S.ascendStatus = "Nothing to ascend"
				showTopBanner(
					"Nothing to Ascend",
					"You have no eligible champions available to ascend."
				)
			end
		end)
		if not ok then
			S.ascendStatus = "Error: " .. tostring(err):sub(1, 70)
		end
		S.ascendRunning = false
	end)
end

---------------------------------------------------------------------------------------------------
-- Auto Stat Reroll: rolls all 3 unlocked stats at once (Network.RerollChampionStats).
-- Automatically locks stats that hit a target grade if Stat Locks are available; stops with a
-- warning banner if rolling would overwrite a target stat without a Stat Lock.
---------------------------------------------------------------------------------------------------

task.spawn(function()
	while not stopped do
		if not S.autoStatReroll then
			if S.statStatus == "Off" or S.statStatus:sub(1, 7) == "Rolling" then
				S.statStatus = "Off"
			end
			task.wait(0.25)
			continue
		end

		local uid = S.statChampionUid
		if not uid then
			S.statStatus = "Select a champion first"
			S.autoStatReroll = false
			continue
		end
		if next(S.targetStatGrades) == nil then
			S.statStatus = "Select at least 1 target grade"
			S.autoStatReroll = false
			continue
		end

		local champs = Fusion.peek(DataService.Fusion.Champions) or {}
		local champ = champs[uid]
		if not champ then
			S.statStatus = "Champion not found"
			S.autoStatReroll = false
			continue
		end

		local items = Fusion.peek(DataService.Fusion.Items) or {}
		local haveRerolls = items.stat_reroll or 0
		local haveLocks = items.stat_lock or 0
		local sr = type(champ.stat_rolls) == "table" and champ.stat_rolls or {}

		-- Check if all 3 stats already match target grades
		local allHit = true
		for _, stDef in ipairs(STAT_LIST) do
			local roll = sr[stDef.id]
			if not (roll and S.targetStatGrades[roll.grade]) then
				allHit = false
				break
			end
		end
		if allHit then
			S.statStatus = "All 3 stats hit target!"
			S.autoStatReroll = false
			showTopBanner("Stat Reroll Complete", "All 3 stats reached your target grade!")
			continue
		end

		-- Auto-lock any unlocked stat that hit a target grade; if no Stat Lock, STOP to protect it!
		local protectedStop = false
		for _, stDef in ipairs(STAT_LIST) do
			local sid = stDef.id
			local roll = sr[sid]
			if roll and S.targetStatGrades[roll.grade] and not S.statLocked[sid] then
				local curLocks = lockedCount()
				if curLocks >= #STAT_LIST - 1 then
					S.statStatus = "All 3 stats hit target!"
					S.autoStatReroll = false
					protectedStop = true
					break
				end
				local needLocks = statLockCost(curLocks + 1)
				if haveLocks < needLocks then
					S.statStatus = "Stopped: no Stat Lock to keep " .. tostring(stDef.displayName) .. " (" .. tostring(roll.grade) .. ")"
					S.autoStatReroll = false
					showTopBanner(
						"Stat Reroll Stopped",
						string.format("No Stat Lock! Rolling would lose %s (%s).", tostring(stDef.displayName), tostring(roll.grade))
					)
					protectedStop = true
					break
				end
				S.statLocked[sid] = true
			end
		end
		if protectedStop then
			continue
		end

		-- Build locked array and verify reroll + lock item costs
		local lockedArr = {}
		for _, stDef in ipairs(STAT_LIST) do
			if S.statLocked[stDef.id] then
				table.insert(lockedArr, stDef.id)
			end
		end
		if #lockedArr >= #STAT_LIST then
			S.statStatus = "All stats locked"
			S.autoStatReroll = false
			continue
		end

		local costTbl = {}
		pcall(function()
			costTbl = StatRolls.getRerollCost(#lockedArr) or {}
		end)
		local needRerolls = costTbl.stat_reroll or 1
		local needLocks = costTbl.stat_lock or #lockedArr
		if haveRerolls < needRerolls then
			S.statStatus = "Out of Stat Rerolls"
			S.autoStatReroll = false
			showTopBanner("Out of Stat Rerolls", "You don't have enough Stat Rerolls left.")
			continue
		end
		if haveLocks < needLocks then
			S.statStatus = "Out of Stat Locks (need " .. tostring(needLocks) .. ")"
			S.autoStatReroll = false
			showTopBanner("Out of Stat Locks", string.format("Need %d Stat Lock(s) to protect locked stats.", needLocks))
			continue
		end

		S.statStatus = "Rolling..."
		local okR, resR = pcall(function()
			return Network.RerollChampionStats:InvokeServer(uid, lockedArr)
		end)
		if okR and type(resR) == "table" and resR.success then
			S.statRollsCount += 1
			task.wait(0.18)
		else
			local reason = type(resR) == "table" and resR.reason or tostring(resR)
			S.statStatus = "Stopped: " .. tostring(reason)
			S.autoStatReroll = false
		end
	end
end)

-- Misc
local miscPage = newPage("Misc", 5)
section(miscPage, "Auto Ult")
toggle(miscPage, "Auto Ult (equipped champions' abilities)", function()
	return S.autoUlt
end, function(v)
	S.autoUlt = v
end)
info(miscPage, function()
	return string.format("ULT :: %s  |  total %d", S.ultStatus, S.ultsUsed)
end)

section(miscPage, "Magnet Drops")
toggle(miscPage, "Magnet Drops (pull Gold & drops)", function()
	return S.magnetDrops
end, function(v)
	S.magnetDrops = v
	Settings.magnetDrops = v
	applyMagnet()
	saveSettings()
end)
slider(miscPage, function(v)
	return 'Magnet Radius: <font color="#FF2A3D">' .. tostring(v) .. " studs</font> (default 20)"
end, 20, 150, function()
	return S.magnetRadius
end, function(v)
	S.magnetRadius = v
	Settings.magnetRadius = v
	applyMagnet()
	saveSettings()
end)
info(miscPage, function()
	local cur = (DropVisuals and DropVisuals.item and DropVisuals.item.magnetRadius) or DEFAULT_MAGNET_RADIUS
	return string.format("MAGNET :: %s  |  active radius: %d studs", S.magnetDrops and "ON" or "Off", cur)
end)

section(miscPage, "Anti AFK")
toggle(miscPage, "Anti AFK (block Roblox kick & ACX auto-rejoin)", function()
	return S.antiAfk
end, function(v)
	S.antiAfk = v
	Settings.antiAfk = v
	applyAntiAfk()
	saveSettings()
end)
info(miscPage, function()
	local n = 0
	for _ in pairs(disabledAfkConns) do n += 1 end
	return string.format("ANTI-AFK :: %s  |  game AFK hooks blocked: %d  |  kicks prevented: %d", S.antiAfk and "ON" or "Off", n, S.antiAfkBlocked)
end)

section(miscPage, "Teams")
for _, slot in ipairs(TEAM_SLOTS) do
	actionButton(miscPage, function()
		local saved = S.savedTeams[slot]
		local cnt = type(saved) == "table" and #saved or 0
		return string.format('Save Current → <font color="#FF2A3D">%s</font> (%d saved)', slot, cnt)
	end, function()
		local cur = Fusion.peek(DataService.Fusion.EquippedChampions) or {}
		if #cur == 0 then
			if showTopBanner then
				showTopBanner("No Champions Equipped", "Equip champions before saving " .. slot .. ".")
			end
			return
		end
		S.savedTeams[slot] = table.clone(cur)
		Settings.savedTeams = S.savedTeams
		saveSettings()
		if showTopBanner then
			showTopBanner("Team Saved", string.format("Saved %d champion(s) to %s.", #cur, slot))
		end
	end)
end

-- Config
local configPage = newPage("Config", 6)
section(configPage, "Interface")
keybind(configPage, "Hide / show HUD key", function()
	return Settings.hideKey
end, function(name)
	Settings.hideKey = name
	saveSettings()
end)
info(configPage, function()
	return string.format('Press <font color="#FF2A3D">%s</font> to hide or show the HUD. Saved for next time.', Settings.hideKey)
end)

selectPage("Auto Farm")

-- header buttons
table.insert(connections, closeBtn.MouseButton1Click:Connect(function()
	holder.Visible = false
end))
table.insert(connections, unloadBtn.MouseButton1Click:Connect(function()
	genv.ACX_Hub.Destroy()
end))
table.insert(connections, UserInputService.InputBegan:Connect(function(input, gpe)
	if not gpe and not bindingKey and input.KeyCode.Name == Settings.hideKey then
		holder.Visible = not holder.Visible
	end
end))

-- status bar
task.spawn(function()
	while not stopped do
		for _, r in ipairs(refreshers) do
			pcall(r)
		end
		local ls = LocalPlayer:FindFirstChild("leaderstats")
		local gold = ls and ls:FindFirstChild("Gold")
		local gems = ls and ls:FindFirstChild("Gems")
		badge.Text = S.autoFarm and "● SYS: FARM" or (S.farmRadius and "● SYS: RADIUS" or (S.bossFarm and "● SYS: BOSS" or (S.autoQuest and "● SYS: QUEST" or (S.autoStar and "● SYS: STAR" or (S.autoTrait and "● SYS: TRAIT" or (S.autoUlt and "● SYS: ULT" or "● SYS: IDLE"))))))
		statusBar.Text = string.format(
			'<font color="#FF2A3D">▸</font> Gold %s  |  Gems %s  |  %s',
			gold and tostring(gold.Value) or "?",
			gems and tostring(gems.Value) or "?",
			tostring(LocalPlayer:GetAttribute("OverworldWorldId") or LocalPlayer:GetAttribute("MapId") or "?")
		)
		task.wait(0.5)
	end
end)

gui.Parent = guiParent

local api = {}
api.State = S
function api.Destroy()
	if stopped then
		return
	end
	S.autoUlt = false
	S.autoFarm = false
	S.farmRadius = false
	S.bossFarm = false
	S.bossOneShot = false
	S.autoQuest = false
	S.oneShotRun = false
	S.autoStar = false
	S.autoTrait = false
	S.autoStatReroll = false
	S.raidOneShot = false
	S.raidLoop = false
	S.autoTower = false
	S.magnetDrops = false
	S.antiAfk = false
	pcall(applyAntiAfk)
	pcall(applyMagnet)
	pcall(Walker.stop)
	pcall(clearQuestVisuals)
	stopped = true
	for _, c in ipairs(connections) do
		pcall(function()
			c:Disconnect()
		end)
	end
	table.clear(connections)
	pcall(function()
		gui:Destroy()
	end)
	if genv.ACX_Hub == api then
		genv.ACX_Hub = nil
	end
end
api.Stop = api.Destroy
genv.ACX_Hub = api

print("[ACX] Hub " .. VERSION .. " loaded (" .. Settings.hideKey .. " hides/shows UI)")
return api
