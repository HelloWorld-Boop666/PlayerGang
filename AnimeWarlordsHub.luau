--[[
	Anime Warlords Simulator hub (PlaceVersion 689) — Player Gang / REDLINE HUD

	Built step by step: only what was approved exists here.
	  Step 1: empty shell, sidebar tab "Farm" with section [01] Auto Farm.
	  Step 2: [01] Auto Farm -> Toggle, Select Type (Walk / Tween Teleport), Select Mob (multi).
	  Step 3: Select Team (main), Finisher Team + Swap at Mob HP (%).
	          Walk is implemented. Tween Teleport is only listed: NOT built (project rule: walk only).

	Measured (2026-12-10, v689): the server accepts AttackEnemy(enemyId) at 120 studs (5 fighters
	went to the Marine). The hub attacks from <= 90 studs to keep a margin.

	SAFETY RULES (same as the other hubs):
	  * The character only WALKS (Humanoid:MoveTo). Never writes CFrame / WalkSpeed / JumpPower.
	  * Only fires what the game's own client fires, with the same arguments, at human rates.
]]

local Players = game:GetService("Players")
local UserInputService = game:GetService("UserInputService")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local PathfindingService = game:GetService("PathfindingService")
local RunService = game:GetService("RunService")

local LocalPlayer = Players.LocalPlayer
local genv = getgenv and getgenv() or _G

if genv.AWS_Hub and genv.AWS_Hub.Destroy then
	pcall(genv.AWS_Hub.Destroy)
end

local VERSION = "v0.6"

-- Must be read BEFORE requiring the game's modules: require() drops this thread's identity, and
-- after that gethui() / CoreGui return nil (measured: the panel was never parented).
local guiParent = (gethui and gethui()) or game:GetService("CoreGui")
local function restoreIdentity()
	local set = setthreadidentity or setidentity or (syn and syn.set_thread_identity)
	if set then
		pcall(set, 8)
	end
end
local stopped = false
local connections = {}

---------------------------------------------------------------------------------------------------
-- State
---------------------------------------------------------------------------------------------------

local S = {
	autoFarm = false,
	farmType = "Walk", -- "Walk" | "Tween Teleport" (the second is not built)
	farmMobs = {}, -- ["<world>:<mob>"] = true; none picked for a world = every mob of that world
	farmTeam = 0, -- team slot (1-5) used while farming; 0 = keep whatever is equipped
	finisherTeam = 0, -- team slot swapped in when the mob reaches finisherPct; 0 = off
	finisherPct = 30, -- % of the mob's HP
	farmStatus = "Off",
	walkStatus = "Stopped",
	attacks = 0,
}

---------------------------------------------------------------------------------------------------
-- Game access (same modules the game's own client uses)
---------------------------------------------------------------------------------------------------

local Knit = require(ReplicatedStorage:WaitForChild("Packages"):WaitForChild("Knit"))
local BridgeNet = Knit.Get("BridgeNet")
local AttackEnemy = BridgeNet.CreateBridge("AttackEnemy") -- what clicking an enemy fires
local SetCurrentTeam = BridgeNet.CreateBridge("SetCurrentTeam") -- the Warriors > Teams "Load" button
local WorldsList = require(ReplicatedStorage.Shared.List.Items.Worlds)
local EnemiesList = require(ReplicatedStorage.Shared.List.Items.Enemies)
restoreIdentity()

local ATTACK_RANGE = 90 -- server accepted 120 (measured); keep a margin

local function getChar()
	local c = LocalPlayer.Character
	local hum = c and c:FindFirstChildOfClass("Humanoid")
	local root = c and c:FindFirstChild("HumanoidRootPart")
	if hum and root and hum.Health > 0 then
		return c, hum, root
	end
end

local function currentWorld()
	local ok, name = pcall(function()
		return Knit.GetController("WorldController"):GetCurrent()
	end)
	return ok and name or "?"
end

local function parseNumber(v)
	if type(v) == "number" then
		return v
	end
	local num, unit = tostring(v):match("^([%d%.]+)(%a*)$")
	local mult = ({ K = 1e3, M = 1e6, B = 1e9, T = 1e12, Qa = 1e15, Qi = 1e18 })[unit or ""] or 1
	return (tonumber(num) or 0) * mult
end

local function shortNumber(n)
	for _, u in ipairs({ { 1e12, "T" }, { 1e9, "B" }, { 1e6, "M" }, { 1e3, "K" } }) do
		if n >= u[1] then
			return (string.format("%.1f%s", n / u[1], u[2]):gsub("%.0(%a)$", "%1"))
		end
	end
	return tostring(math.floor(n))
end

-- mobs of a world from the game's own list, weakest first
local function worldMobs(world)
	local out = {}
	for _, w in ipairs(WorldsList.list or {}) do
		if w.Name == world then
			for _, e in ipairs(w.Enemies or {}) do
				local data = EnemiesList.list and EnemiesList.list[e.Name] or {}
				table.insert(out, { name = e.Name, display = data.DisplayName, boss = e.Boss == true, hp = parseNumber(data.Health or 0) })
			end
		end
	end
	table.sort(out, function(a, b)
		return a.hp < b.hp
	end)
	return out
end

local function mobKey(world, name)
	return world .. ":" .. name
end

local function pickedSet(world)
	local set, any = {}, false
	for _, m in ipairs(worldMobs(world)) do
		if S.farmMobs[mobKey(world, m.name)] then
			set[m.name], any = true, true
		end
	end
	return any and set or nil
end

local function enemyAlive(e)
	return e and e.Parent and not e:GetAttribute("Dead") and (tonumber(e:GetAttribute("Health")) or 0) > 0
end

---------------------------------------------------------------------------------------------------
-- Walker: Humanoid:MoveTo along PathfindingService waypoints, nothing else
---------------------------------------------------------------------------------------------------

local Walker = { token = 0 }

function Walker.stop()
	Walker.token += 1
	local _, hum, root = getChar()
	if hum and root then
		hum:MoveTo(root.Position)
	end
	S.walkStatus = "Stopped"
end

-- walks until getGoal() is within stopDistance, or done() says stop. Returns true when arrived.
function Walker.walkTo(getGoal, stopDistance, done)
	Walker.token += 1
	local token = Walker.token
	local fails = 0
	while not stopped and token == Walker.token do
		local _, hum, root = getChar()
		local goal = getGoal()
		if not hum or not goal then
			return false
		end
		if (goal - root.Position).Magnitude <= stopDistance or (done and done()) then
			hum:MoveTo(root.Position)
			S.walkStatus = "Arrived"
			return true
		end
		local path = PathfindingService:CreatePath({ AgentRadius = 2.5, AgentHeight = 5, AgentCanJump = true, WaypointSpacing = 6 })
		local ok = pcall(function()
			path:ComputeAsync(root.Position, goal)
		end)
		local points = (ok and path.Status == Enum.PathStatus.Success) and path:GetWaypoints() or { { Position = goal, Action = Enum.PathWaypointAction.Walk } }
		S.walkStatus = string.format("Walking (%.0f studs)", (goal - root.Position).Magnitude)
		local startGoal = goal
		for i = 2, #points do
			if stopped or token ~= Walker.token then
				return false
			end
			local wp = points[i]
			if wp.Action == Enum.PathWaypointAction.Jump then
				hum.Jump = true -- the path itself asks for a jump (same as a player pressing space)
			end
			hum:MoveTo(wp.Position)
			local t0, lastPos, stuckSince = os.clock(), root.Position, nil
			while not stopped and token == Walker.token do
				local _, h2, r2 = getChar()
				if not r2 then
					return false
				end
				local flat = Vector3.new(wp.Position.X - r2.Position.X, 0, wp.Position.Z - r2.Position.Z).Magnitude
				if flat < 3 then
					break
				end
				local g = getGoal()
				if not g or (g - r2.Position).Magnitude <= stopDistance or (done and done()) then
					h2:MoveTo(r2.Position)
					S.walkStatus = "Arrived"
					return true
				end
				if (g - startGoal).Magnitude > 15 then
					break -- target moved: recompute
				end
				if (r2.Position - lastPos).Magnitude < 0.5 then
					stuckSince = stuckSince or os.clock()
					if os.clock() - stuckSince > 1.5 then
						break
					end
				else
					stuckSince, lastPos = nil, r2.Position
				end
				if os.clock() - t0 > 6 then
					break
				end
				h2:MoveTo(wp.Position)
				task.wait(0.1)
			end
			local g = getGoal()
			if g and (g - startGoal).Magnitude > 15 then
				break
			end
		end
		local _, _, r3 = getChar()
		local g = getGoal()
		if r3 and g and (g - r3.Position).Magnitude > stopDistance then
			fails += 1
			if fails > 6 then
				S.walkStatus = "No way to the target"
				return false
			end
		end
	end
	return false
end

---------------------------------------------------------------------------------------------------
-- Auto Farm (Walk)
---------------------------------------------------------------------------------------------------

local skipUntil = {} -- enemy id -> os.clock() until it is skipped (unreachable)

---------------------------------------------------------------------------------------------------
-- Teams (the game's Warriors > Teams menu: 5 slots saved by the player)
--   profile Data.WarriorTeams[slot] = { warrior ids }, Data.TeamNames["slot"] = name,
--   Data.CurrentTeam = slot equipped (0 = none). Loading = SetCurrentTeam(slot).
---------------------------------------------------------------------------------------------------

local TEAM_SLOTS = 5
local teamBeforeSwap = nil
local lastTeamSwitch = 0

local function profileData()
	local ok, data = pcall(function()
		return Knit.GetController("DataController").Data[LocalPlayer].Data
	end)
	return ok and data or nil
end

local function teamMembers(slot)
	local d = profileData()
	local teams = d and d.WarriorTeams or {}
	local t = teams[slot] or teams[tostring(slot)]
	return type(t) == "table" and t or nil
end

local function teamExists(slot)
	local t = teamMembers(slot)
	return t ~= nil and #t > 0
end

local function teamEquipped()
	local d = profileData()
	return tonumber(d and d.CurrentTeam) or 0
end

local function teamLabel(slot)
	local d = profileData()
	local names = d and d.TeamNames or {}
	local name = names[tostring(slot)] or names[slot]
	if type(name) == "string" and name ~= "" then
		return string.format("%d (%s)", slot, name)
	end
	return tostring(slot)
end

local function yenValue()
	local v = LocalPlayer:FindFirstChild("leaderstats") and LocalPlayer.leaderstats:FindFirstChild("Yen")
	return v and tostring(v.Value) or ""
end

-- loads a saved team the same way the menu's Load button does; waits until the profile shows it
local function equipTeam(slot)
	if not teamExists(slot) then
		return false
	end
	local wait = 1.5 - (os.clock() - lastTeamSwitch)
	if wait > 0 then
		task.wait(wait) -- never faster than a person clicking Load
	end
	lastTeamSwitch = os.clock()
	SetCurrentTeam:Fire(slot)
	local t0 = os.clock()
	while os.clock() - t0 < 3 and teamEquipped() ~= slot do
		task.wait(0.1)
	end
	task.wait(0.4) -- fighters spawn
	return teamEquipped() == slot
end

local function pickTarget()
	local _, _, root = getChar()
	if not root then
		return nil
	end
	local world = currentWorld()
	local allowed = pickedSet(world)
	local valid = {}
	for _, m in ipairs(worldMobs(world)) do
		valid[m.name] = true
	end
	local best, bestD
	for _, e in ipairs(workspace.Enemies:GetChildren()) do
		local kind = e:GetAttribute("Enemy")
		if kind and valid[kind] and (not allowed or allowed[kind]) and enemyAlive(e) and (skipUntil[e.Name] or 0) < os.clock() then
			local d = (e.Position - root.Position).Magnitude
			if not bestD or d < bestD then
				best, bestD = e, d
			end
		end
	end
	return best, bestD
end

---------------------------------------------------------------------------------------------------
-- Coins (no code needed)
--   Sniffer, 2026-12-10: a Yen drop nobody picks up is paid by the server when it expires at 30 s
--   (Values.CoinDespawn), full value, wherever the player is. Walking to it only pays sooner and
--   costs attack time, so Auto Farm never walks to coins. Within 11 studs the game's magnet still
--   pulls them as usual. The hub never fires CollectDrop.
---------------------------------------------------------------------------------------------------

local function farmWalkStep()
	local target, dist = pickTarget()
	if not target then
		S.farmStatus = "No mob of the picked kinds alive here"
		task.wait(0.5)
		return
	end
	local kind = target:GetAttribute("Enemy")
	if dist > ATTACK_RANGE then
		S.farmStatus = "Walking to " .. kind
		local arrived = Walker.walkTo(function()
			return enemyAlive(target) and target.Position or nil
		end, ATTACK_RANGE - 5, function()
			return not S.autoFarm or S.farmType ~= "Walk" or not enemyAlive(target)
		end)
		if not arrived then
			if enemyAlive(target) and S.autoFarm then
				skipUntil[target.Name] = os.clock() + 15
			end
			return
		end
		if not enemyAlive(target) or not S.autoFarm then
			return
		end
	end
	-- main team first (only when it is not the one equipped already)
	if S.farmTeam > 0 and teamEquipped() ~= S.farmTeam and teamExists(S.farmTeam) then
		S.farmStatus = "Equipping team " .. teamLabel(S.farmTeam)
		equipTeam(S.farmTeam)
	end
	-- same call as clicking the enemy; re-sent only if no fighter is on it after a while
	AttackEnemy:Fire(target.Name)
	S.attacks += 1
	local sentAt = os.clock()
	local swapped = false
	while not stopped and S.autoFarm and S.farmType == "Walk" and enemyAlive(target) do
		local hp = tonumber(target:GetAttribute("Health")) or 0
		local maxHp = tonumber(target:GetAttribute("MaxHealth")) or 0
		S.farmStatus = string.format("Attacking %s (%s HP)", kind, shortNumber(hp))
		local _, _, root = getChar()
		if root and (target.Position - root.Position).Magnitude > ATTACK_RANGE + 10 then
			break -- drifted away: walk back in the next step
		end
		-- finisher: at the chosen % of HP swap to the finisher team and keep hitting the same mob
		if not swapped and S.finisherTeam > 0 and maxHp > 0 and hp / maxHp * 100 <= S.finisherPct
			and teamEquipped() ~= S.finisherTeam and teamExists(S.finisherTeam) then
			swapped = true
			teamBeforeSwap = teamEquipped()
			S.farmStatus = string.format("%s at %d%%: swapping to team %s", kind, math.floor(hp / maxHp * 100), teamLabel(S.finisherTeam))
			if equipTeam(S.finisherTeam) and enemyAlive(target) then
				AttackEnemy:Fire(target.Name)
				S.attacks += 1
				sentAt = os.clock()
			end
		end
		if os.clock() - sentAt > 4 and (tonumber(target:GetAttribute("Warriors")) or 0) == 0 then
			AttackEnemy:Fire(target.Name)
			S.attacks += 1
			sentAt = os.clock()
		end
		task.wait(0.2)
	end
	-- mob died with the finisher on: wait for the reward, then put the main team back
	if swapped then
		local back = S.farmTeam > 0 and S.farmTeam or teamBeforeSwap
		if not enemyAlive(target) then
			S.farmStatus = kind .. " down: waiting for the reward"
			local yen0 = yenValue()
			local t0 = os.clock()
			while os.clock() - t0 < 2 and yenValue() == yen0 do
				task.wait(0.1)
			end
			task.wait(0.3)
		end
		if back and back > 0 and teamExists(back) and teamEquipped() ~= back then
			S.farmStatus = "Back to the main team " .. teamLabel(back)
			equipTeam(back)
		end
	end
end

task.spawn(function()
	while not stopped do
		local ok, err = pcall(function()
			if not S.autoFarm then
				S.farmStatus = "Off"
				task.wait(0.3)
			elseif S.farmType ~= "Walk" then
				S.farmStatus = S.farmType .. ": not built yet, pick Walk"
				task.wait(0.5)
			elseif not getChar() then
				S.farmStatus = "Waiting for character"
				task.wait(0.5)
			else
				farmWalkStep()
			end
		end)
		if not ok then
			S.farmStatus = "Error: " .. tostring(err)
			task.wait(1)
		end
		RunService.Heartbeat:Wait()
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

local HIDE_KEY = Enum.KeyCode.LeftAlt
local HIDE_KEY_ALT = Enum.KeyCode.RightAlt
local gui = Instance.new("ScreenGui")
gui.Name = "AWS_Hub"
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
	Text = "Player Gang  |  Anime Warlords",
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
	local function rebuild()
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
			table.insert(connections, b.MouseEnter:Connect(function()
				b.BackgroundTransparency = 0
			end))
			table.insert(connections, b.MouseLeave:Connect(function()
				b.BackgroundTransparency = 1
			end))
			table.insert(connections, b.MouseButton1Click:Connect(function()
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

---------------------------------------------------------------------------------------------------
-- Pages (built one at a time, as approved)
---------------------------------------------------------------------------------------------------

-- Farm
local farmPage = newPage("Farm", 1)
section(farmPage, "Auto Farm")

-- 1) Toggle
toggle(farmPage, "Auto Farm", function()
	return S.autoFarm
end, function(v)
	S.autoFarm = v
	if not v then
		Walker.stop()
	end
end)

-- 2) Select Type
local FARM_TYPES = { "Walk", "Tween Teleport" }
dropList(farmPage, function()
	return string.format('<font color="#9A8A8E">Select Type:</font> %s', S.farmType)
end, function()
	local items = {}
	for _, t in ipairs(FARM_TYPES) do
		table.insert(items, {
			text = t == "Tween Teleport" and 'Tween Teleport <font color="#9A8A8E">(not built yet)</font>' or t,
			isOn = function()
				return S.farmType == t
			end,
			onClick = function()
				S.farmType = t
				Walker.stop()
			end,
		})
	end
	return items
end, nil, true)

-- 3) Select Mob (1 or more, mobs of the current world, weakest first)
dropList(farmPage, function()
	local world = currentWorld()
	local n = 0
	for _, m in ipairs(worldMobs(world)) do
		if S.farmMobs[mobKey(world, m.name)] then
			n += 1
		end
	end
	return string.format('<font color="#9A8A8E">Select Mob:</font> %s', n == 0 and "all mobs of " .. world or (n .. " picked"))
end, function()
	local world = currentWorld()
	local items = {}
	for _, m in ipairs(worldMobs(world)) do
		local key = mobKey(world, m.name)
		local tag = m.boss and '<font color="#FF2A3D">[BOSS]</font> ' or '<font color="#5BD16B">[MOB]</font> '
		local shown = m.display and string.format('%s <font color="#9A8A8E">(%s)</font>', m.name, m.display) or m.name
		table.insert(items, {
			text = tag .. shown,
			right = shortNumber(m.hp) .. " HP",
			isOn = function()
				return S.farmMobs[key] == true
			end,
			onClick = function()
				S.farmMobs[key] = (not S.farmMobs[key]) or nil
			end,
		})
	end
	return items
end, currentWorld, false)

-- list of the teams saved in the game's Warriors > Teams menu
local function teamItems(getSel, setSel, noneText)
	local items = {
		{
			text = '<font color="#9A8A8E">' .. noneText .. "</font>",
			isOn = function()
				return getSel() == 0
			end,
			onClick = function()
				setSel(0)
			end,
		},
	}
	for slot = 1, TEAM_SLOTS do
		local members = teamMembers(slot)
		local count = members and #members or 0
		table.insert(items, {
			text = count > 0 and ("Team " .. teamLabel(slot)) or string.format('<font color="#6A5E62">Team %d (empty: save it in the game)</font>', slot),
			right = count > 0 and (count .. " fighters") or "",
			isOn = function()
				return getSel() == slot
			end,
			onClick = function()
				if count > 0 then
					setSel(slot)
				end
			end,
		})
	end
	return items
end

local function teamKey()
	local parts = {}
	for slot = 1, TEAM_SLOTS do
		local m = teamMembers(slot)
		table.insert(parts, (m and #m or 0) .. teamLabel(slot))
	end
	return table.concat(parts, "|") -- rebuild the list when a team is saved / renamed in the game
end

-- 4) Select Team (main farming team)
dropList(farmPage, function()
	local eq = teamEquipped()
	return string.format(
		'<font color="#9A8A8E">Select Team:</font> %s <font color="#9A8A8E">(equipped: %s)</font>',
		S.farmTeam > 0 and teamLabel(S.farmTeam) or "keep current",
		eq > 0 and teamLabel(eq) or "none"
	)
end, function()
	return teamItems(function()
		return S.farmTeam
	end, function(v)
		S.farmTeam = v
	end, "Keep the team that is equipped")
end, teamKey, true)

-- 5) Finisher Team: swapped in at the chosen % of the mob's HP, main team comes back after the kill
dropList(farmPage, function()
	return string.format(
		'<font color="#9A8A8E">Finisher Team:</font> %s',
		S.finisherTeam > 0 and teamLabel(S.finisherTeam) or "off"
	)
end, function()
	return teamItems(function()
		return S.finisherTeam
	end, function(v)
		S.finisherTeam = v
	end, "Off (no swap)")
end, teamKey, true)

slider(farmPage, function(v)
	return string.format('<font color="#9A8A8E">Swap at Mob HP:</font> %d%%', v)
end, 0, 100, function()
	return S.finisherPct
end, function(v)
	S.finisherPct = v
end)

info(farmPage, function()
	return "FARM :: " .. S.farmStatus
end)

selectPage("Farm")

-- header buttons
table.insert(connections, closeBtn.MouseButton1Click:Connect(function()
	holder.Visible = false
end))
table.insert(connections, unloadBtn.MouseButton1Click:Connect(function()
	genv.AWS_Hub.Destroy()
end))
table.insert(connections, UserInputService.InputBegan:Connect(function(input, gpe)
	if not gpe and (input.KeyCode == HIDE_KEY or input.KeyCode == HIDE_KEY_ALT) then
		holder.Visible = not holder.Visible
	end
end))

-- status bar
task.spawn(function()
	while not stopped do
		local yen = LocalPlayer:FindFirstChild("leaderstats") and LocalPlayer.leaderstats:FindFirstChild("Yen")
		for _, r in ipairs(refreshers) do
			pcall(r)
		end
		badge.Text = S.autoFarm and "● SYS: FARM" or "● SYS: IDLE"
		statusBar.Text = string.format(
			'<font color="#FF2A3D">▸</font> Yen %s  |  %s  |  Attacks %d  |  %s',
			yen and tostring(yen.Value) or "?",
			currentWorld(),
			S.attacks,
			S.walkStatus
		)
		task.wait(0.5)
	end
end)

gui.Parent = guiParent

local api = {}
api.State = S
api.Walker = Walker
function api.Destroy()
	if stopped then
		return
	end
	S.autoFarm = false
	pcall(Walker.stop)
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
	if genv.AWS_Hub == api then
		genv.AWS_Hub = nil
	end
end
api.Stop = api.Destroy
genv.AWS_Hub = api

print("[AWS] Hub " .. VERSION .. " loaded (Alt hides/shows UI)")
return api
