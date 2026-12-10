--[[
	Player Gang | Universal Loader
	One execute for every game: it reads the game you are in and runs the right hub.

	Usage (once the files are hosted):
		loadstring(game:HttpGet("<BASE>Loader.luau"))()

	BASE = folder that holds the hub files (raw links). Empty = local mode:
	the hubs are read from the executor's workspace folder (readfile).
]]

local BASE = "https://raw.githubusercontent.com/HelloWorld-Boop666/PlayerGang/main/"

-- Keyed by GameId (the whole game), so every place of that game is recognized.
-- places = places the hub was tested on; nil = any place of that game.
local GAMES = {
	[10780787439] = {
		name = "Anime Combat",
		file = "PlayerGang.luau",
		places = { [90061738998297] = true },
	},
	[9715877836] = {
		name = "Anime Warlords Simulator",
		file = "AnimeWarlordsHub.luau",
	},
	[10778033190] = {
		name = "Anime Champions X",
		file = "AnimeChampionsXHub.luau",
		places = { [78266264678775] = true }, -- overworld; mission place not supported yet
	},
}

local function notify(text)
	print("[Player Gang] " .. text)
	pcall(function()
		game:GetService("StarterGui"):SetCore("SendNotification", {
			Title = "Player Gang",
			Text = text,
			Duration = 6,
		})
	end)
end

if not game:IsLoaded() then
	game.Loaded:Wait()
end
local Players = game:GetService("Players")
while not Players.LocalPlayer do
	task.wait()
end

local entry = GAMES[game.GameId]
if not entry then
	notify(string.format("This game is not supported (GameId %d, PlaceId %d).", game.GameId, game.PlaceId))
	return
end
if entry.places and not entry.places[game.PlaceId] then
	notify(string.format("%s: this place (%d) is not supported yet.", entry.name, game.PlaceId))
	return
end

if getgenv().PG_LOADER_DRY_RUN then
	return { game = entry.name, file = entry.file }
end

local source
if BASE ~= "" then
	local ok, res = pcall(game.HttpGet, game, BASE .. entry.file)
	if not ok or type(res) ~= "string" or #res == 0 then
		notify("Could not download " .. entry.file .. ": " .. tostring(res))
		return
	end
	source = res
else
	if not (isfile and isfile(entry.file)) then
		notify(entry.file .. " not found in the workspace folder.")
		return
	end
	source = readfile(entry.file)
end

local fn, err = loadstring(source, "=" .. entry.file)
if not fn then
	notify("Compile error in " .. entry.file .. ": " .. tostring(err))
	return
end

notify("Loading the " .. entry.name .. " hub...")
local ok, res = pcall(fn)
if not ok then
	notify("Error running " .. entry.file .. ": " .. tostring(res))
	return
end
return res
