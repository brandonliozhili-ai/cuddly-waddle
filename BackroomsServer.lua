--[[
	BACKROOMS: LOST LEVELS  v4  -  SERVER SCRIPT
	WHERE TO PUT IT:  ServerScriptService  (a normal Script)
	ALSO NEEDED:      BackroomsClient (LocalScript) in StarterPlayer > StarterPlayerScripts
	RECOMMENDED:      BackroomsMonsters, BackroomsLandmarks, BackroomsMegastructures (ModuleScripts) in ServerStorage
	                  BackroomsAssets (ModuleScript) in ReplicatedStorage
	                  Workspace.StreamingEnabled = true (the maps are big now; see SETUP.md)

	v4 CHANGES: bigger maps (CFG.MAP_SCALE) with more plazas + landmarks, the Level 11 TRANSIT HUB with a portal to
	every level you have reached (saved per player), "back to the City" exits everywhere once the City is found,
	level building spread over frames, cached monster path-finding, safe teleports during level changes,
	stats saved with UpdateAsync, parallel save on shutdown, and the alt-exit crash on Level 0 fixed.

	HOW THE GAME WORKS
	  1. Every level is a random maze (new one every time).
	  2. Find the glowing RED KEYCARDS (1 to 3 per level) and put them into the red exit door.
	  3. When the door turns GREEN, hold E on it: the whole team noclips to the next level.
	  4. SAFE ROOMS (green glowing nooks): monsters can't enter and you heal there.
	  5. BLACKOUTS: every minute or two ALL lights die and monsters get faster. Use your flashlight.
	  6. Beat Level 006 and the game loops again, harder.
	  7. Find the story notes (JOURNAL) to unlock the TRUE ending.

	CUSTOM SOUNDS + TEXTURES: make a ModuleScript called BackroomsAssets in ReplicatedStorage
	and paste your uploaded asset IDs into it (file BackroomsAssets.lua). Empty = built-in look/sound.
]]

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local Lighting = game:GetService("Lighting")
local RunService = game:GetService("RunService")
local CollectionService = game:GetService("CollectionService")
local Debris = game:GetService("Debris")
local ServerStorage = game:GetService("ServerStorage")
local DataStoreService = game:GetService("DataStoreService")

local V3 = Vector3.new
local function C(r, g, b) return Color3.fromRGB(r, g, b) end

--========================================================================
-- CUSTOM ASSETS: your uploaded sounds + textures (ModuleScript "BackroomsAssets" in ReplicatedStorage)
--========================================================================
local function loadAssets()
	local mod = ReplicatedStorage:WaitForChild("BackroomsAssets", 3)
	if mod then
		local ok, res = pcall(require, mod)
		if ok and type(res) == "table" then return res end
		warn("[Backrooms] BackroomsAssets has an error: " .. tostring(res))
	else
		warn("[Backrooms] No BackroomsAssets ModuleScript in ReplicatedStorage - running with the built-in look and sound (that is fine).")
	end
	return { Sounds = {}, Textures = {} }
end
local ASSETS = loadAssets()

-- accepts 123456, "123456" or "rbxassetid://123456"
local function assetId(v)
	if v == nil then return "" end
	if type(v) == "number" then return string.format("rbxassetid://%d", v) end
	v = string.gsub(tostring(v), "%s+", "")
	if v == "" then return "" end
	if tonumber(v) then return "rbxassetid://" .. v end
	return v
end
local function snd(key) return assetId(ASSETS.Sounds and ASSETS.Sounds[key]) end
local function tex(key) return assetId(ASSETS.Textures and ASSETS.Textures[key]) end

local Remotes = Instance.new("Folder")
Remotes.Name = "Remotes"
for _, name in ipairs({ "Shoot", "Reload", "Flashlight", "Notify", "Transition", "HitMarker", "Note", "Archive", "Announce" }) do
	local r = Instance.new("RemoteEvent")
	r.Name = name
	r.Parent = Remotes
end
Remotes.Parent = ReplicatedStorage

--========================================================================
-- SETTINGS  (change these!)
--========================================================================
local CFG = {
	START_LEVEL = 1,         -- set to e.g. 10 to jump straight to a later level while testing
	WALK_SPEED = 12,         -- keep the same as WALK_SPEED in the LocalScript
	MAX_HEALTH = 100,
	START_RESERVE = 36,      -- spare bullets you start with
	MAX_RESERVE = 150,
	MAX_BATTERY = 100,
	BATTERY_DRAIN = 1.2,     -- battery lost per second while the flashlight is ON
	RESPAWN_TIME = 5,
	SPAWN_PROTECTION = 6,    -- seconds of forcefield after spawning
	CATCHUP_AMMO = 10,       -- extra spare ammo per missed level for late joiners
	ENTITY_RESPAWN = 35,     -- seconds until a killed monster comes back
	PLAYER_SCALING = 0.3,    -- +30% monsters and monster HP for every extra player
	SAFE_REGEN = 6,          -- HP per second inside a safe room
	BLACKOUT_MIN = 70,       -- a blackout happens every 70-130 seconds (not on Level 1)
	BLACKOUT_MAX = 130,
	BLACKOUT_TIME = 14,

	-- BIG MAPS (v4)
	MAP_SCALE = 1.6,         -- every level's width/height in cells is multiplied by this (1 = the old sizes)
	MAX_SIDE = 40,           -- ...but never more than this many cells per side (40 x 40 cells is already huge)
	PLAZA_EVERY = 110,       -- one landmark plaza per this many cells (levels repeat their landmark list to fill them)
	MAX_PLAZAS = 9,
	MAX_LIGHTS = 520,        -- ceiling lamps per level are thinned out above this (PointLights cost client FPS)
	MAX_ENTITIES = 45,       -- hard cap on monsters alive per level (after player scaling)
	BUILD_BATCH = 700,       -- parts built per frame while a level loads (lower = smoother server, slower load)
	PATH_CACHE_TIME = 0.35,  -- monsters share one path-distance map per target cell for this many seconds

	-- EXPLORE MODE (v4): Level 11 is the TRANSIT HUB with portals to every level anybody in the server has reached
	HUB_PREFIX = "Level 11 - ",
	CITY_EXITS = true,       -- once the City has been found, every level gets an extra exit back to it
}

-- Sounds. Your uploaded IDs (BackroomsAssets) win; the built-in Roblox ones are only a fallback.
local function soundOr(key, default)
	local id = snd(key)
	return id ~= "" and id or default
end
local CUSTOM_SHOT = snd("Shot") ~= ""
local SOUNDS = {
	Shot = soundOr("Shot", "rbxasset://sounds/swordslash.wav"),
	Reload = soundOr("Reload", "rbxasset://sounds/snap.mp3"),
	Pickup = soundOr("Pickup", "rbxasset://sounds/electronicpingshort.wav"),
	Blackout = snd("Blackout"),
	Scream = snd("Scream"),
	Keycard = snd("Keycard"),
	Note = snd("Note"),
	Medkit = snd("Medkit"),
	Door = snd("Door"),
	Stinger = snd("Stinger"),
	Duller = snd("Duller"),
	Stealer = snd("Stealer"),
}

--========================================================================
-- GUNS
--========================================================================
local GUNS = {
	Pistol  = { damage = 28,  fireRate = 0.35, pellets = 1, spread = 0.6,  range = 300, mag = 12, reload = 1.4, auto = false, recoil = 2.5, noise = 60, pitch = 1.1,  color = C(70, 70, 75),  size = V3(0.35, 0.7, 1.5) },
	Rifle   = { damage = 22,  fireRate = 0.11, pellets = 1, spread = 1.6,  range = 400, mag = 30, reload = 2.2, auto = true,  recoil = 1.5, noise = 90, pitch = 0.95,  color = C(50, 60, 50),  size = V3(0.4, 0.6, 3) },
	Shotgun = { damage = 14,  fireRate = 1.0,  pellets = 8, spread = 6,    range = 90,  mag = 6,  reload = 3.0, auto = false, recoil = 7,   noise = 100, pitch = 0.7, color = C(110, 75, 40), size = V3(0.4, 0.6, 3.2) },
	Sniper  = { damage = 150, fireRate = 1.6,  pellets = 1, spread = 0.05, range = 700, mag = 5,  reload = 3.2, auto = false, recoil = 9,   noise = 140, pitch = 0.55, color = C(30, 30, 40),  size = V3(0.4, 0.6, 3.8) },
}

--========================================================================
-- MONSTERS   (stalker = only moves/attacks when NOBODY is looking at it)
--========================================================================
local ENTITIES = {
	-- WANDERER: slow and strong. Notices a LIT FLASHLIGHT from far away (lightSense).
	Wanderer = { hp = 140, speed = 6,  chase = 11, dmg = 15, cd = 1.4, range = 5.5, detect = 45,  height = 8,  color = C(12, 12, 12), eye = C(255, 255, 255), look = "tall", lightSense = 1.8 },
	-- HOUND: fast and weak, hunts in a PACK. One howl alerts every hound nearby.
	Hound    = { hp = 45,  speed = 10, chase = 19, dmg = 7,  cd = 0.7, range = 4.5, detect = 75,  height = 3,  color = C(60, 35, 25), eye = C(255, 40, 40),   look = "hound", pack = true },
	-- SMILER: stalker. Freezes while anyone is looking at it.
	Smiler   = { hp = 90,  speed = 4,  chase = 16, dmg = 28, cd = 2.0, range = 6,   detect = 85,  height = 5,  color = C(5, 5, 5),     eye = C(255, 255, 255), look = "smiler", stalker = true, hover = 2.5 },
	-- MIMIC: pretends to be a pickup (slightly RED glow). Bites when you try to grab it.
	Mimic    = { hp = 60,  speed = 9,  chase = 17, dmg = 14, cd = 0.8, range = 4.5, detect = 60,  height = 2.4, color = C(235, 235, 235), eye = C(255, 40, 40), look = "mimic", noRespawn = true, noScale = true },
	-- SHRIEKER: harmless, but SCREAMS when it sees you (alerts EVERY monster) and runs away.
	Shrieker = { hp = 40,  speed = 7,  chase = 0,  dmg = 0,  cd = 99,  range = 0,   detect = 55,  height = 7,  color = C(200, 190, 175), eye = C(255, 255, 255), look = "shrieker", shrieker = true, flee = 14 },
	-- DEATHMOTH: flies, keeps its distance and spits ACID from across the room.
	Deathmoth = { hp = 40,  speed = 9,  chase = 12, dmg = 6,  cd = 2.2, range = 30,  keep = 16, detect = 70, height = 3, hover = 6, color = C(90, 70, 50), eye = C(120, 255, 80), look = "moth", ranged = true },
	-- PARTYGOER: a smiling hive. When one sees you, the whole party hunts you.
	Partygoer = { hp = 110, speed = 8,  chase = 14, dmg = 12, cd = 1.1, range = 5,   detect = 60, height = 8, color = C(235, 205, 60), eye = C(255, 255, 255), look = "tall", pack = true, packMsg = "The party noticed you! The whole hive is coming!" },
	-- WARDEN: the boss. 30% faster once it drops below half health (rage).
	Warden   = { hp = 600, speed = 8,  chase = 13, dmg = 32, cd = 1.4, range = 9,   detect = 110, height = 13, color = C(40, 0, 0),    eye = C(255, 60, 0),    look = "tall", scale = 1.6, noScale = true, rage = true },

	-- DULLER (Entity 6): tar-black humanoid that hides as a dark PUDDLE. Rises and lunges when you walk close.
	Duller      = { hp = 80,  speed = 4,   chase = 22, dmg = 20, cd = 0.9, range = 4.5, detect = 90, height = 6.5, color = C(24, 20, 30), eye = C(190, 120, 255), look = "duller", ambush = 11 },
	-- SKIN-STEALER (Entity 10): walks up looking like a lost survivor and calls for help. Reveals itself up close.
	SkinStealer = { hp = 130, speed = 6,   chase = 20, dmg = 24, cd = 1.0, range = 5,   detect = 80, height = 6,   color = C(224, 188, 160), eye = C(255, 255, 255), look = "stealer", disguise = 12 },
	-- FACELING (Entity 9): faceless and calm. Harmless until one gets hurt, then the whole crowd turns on you.
	Faceling    = { hp = 70,  speed = 5,   chase = 15, dmg = 10, cd = 1.1, range = 4.5, detect = 60, height = 7,   color = C(205, 190, 175), eye = C(255, 255, 255), look = "faceless", docile = true, pack = true, packMsg = "The Facelings opened their mouths. They are ALL coming!" },
	-- CLUMP: a slow wall of flesh and staring eyes. Hits hard, easy to outrun.
	Clump       = { hp = 280, speed = 3.5, chase = 9,  dmg = 22, cd = 1.2, range = 6.5, detect = 60, height = 6,   color = C(150, 70, 75), eye = C(255, 255, 255), look = "clump" },
}

-- BESTIARY: a short tip shown ONCE per player the first time they properly meet a monster type
local ENTITY_INFO = {
	Wanderer    = "WANDERER: tall and strong, and it hunts LIGHT. In the dark, a lit flashlight is a beacon.",
	Hound       = "ENTITY 8 - HOUNDS: fast pack hunters. One howl calls them all. Fight in corridors, not in the open.",
	Smiler      = "SMILER: a grin in the dark. It only moves when you look AWAY. Keep it in sight and back off.",
	Shrieker    = "SHRIEKER: harmless, but its scream alerts EVERYTHING. Shoot it before it sees you.",
	Deathmoth   = "ENTITY 4 - DEATHMOTH: spits acid from across the room. Break line of sight and close in fast.",
	Partygoer   = "PARTYGOER: a smiling hive. One sees you and the whole party comes. Do not get surrounded.",
	Warden      = "THE WARDEN: it guards the last door. It gets faster below half health. Keep moving.",
	Duller      = "ENTITY 6 - DULLER: it hides as a dark puddle. A puddle on DRY ground is NOT a puddle.",
	SkinStealer = "A \"survivor\" cries Help! Help! over and over. ENTITY 10 - SKIN-STEALER: real survivors do not repeat themselves. Its skin is slightly see-through.",
	Faceling    = "ENTITY 9 - FACELINGS: faceless and calm. Do NOT shoot them. One hurt Faceling turns the whole crowd.",
	Clump       = "CLUMP: a slow mass of eyes. It hits very hard but you can outrun it. Shoot from range.",
}

--========================================================================
-- PICKUPS
--========================================================================
local PICKUPS = {
	Note    = { label = "Torn Note",   color = C(240, 235, 210), size = V3(1.2, 0.1, 1.6), glow = 14 },
	Ammo    = { label = "Ammo Box",     color = C(70, 200, 70),   size = V3(1.6, 1, 1.2) },
	Medkit  = { label = "Medkit",       color = C(245, 245, 245), size = V3(1.6, 1.1, 1.1) },
	Water   = { label = "Almond Water", color = C(110, 190, 255), size = V3(0.7, 1.4, 0.7) },
	Battery = { label = "Battery",      color = C(255, 215, 40),  size = V3(0.7, 1.3, 0.7) },
	Key     = { label = "Red Keycard",  color = C(255, 50, 50),   size = V3(1.4, 0.2, 1), glow = 18 },
}

--========================================================================
-- LEVELS (20!)  based on the Backrooms wiki + our own uncatalogued zones
--   keys = keycards needed | props = decorations | safeRooms = safe nooks
--   loops = extra openings | rooms = big halls | patches = floor stains
--   lampChance / flicker / dead = lights: how many, how many flicker, how many broken
--========================================================================
local DEFAULTS = {
	w = 12, h = 12, cell = 18, height = 13,
	lamp = C(255, 240, 200), lampBright = 1.4, lampRange = 24, lampChance = 0.55,
	flicker = 0.1, dead = 0.05, floorLamps = false,
	loops = 0.08, rooms = 3, pool = false,
	fog = C(20, 20, 20), fogEnd = 110, ambient = C(45, 45, 45),
	tint = C(255, 255, 255), saturation = 0, bloom = 0.45,
	ammo = 4, medkits = 2, water = 2, batteries = 3,
	keys = 1, safeRooms = 1, props = {}, propChance = 0.12, patches = 0.18,
	enemies = {}, mimics = 0, hint = "", ambience = "Hum",
	class = 1, archive = "", pa = {}, signs = {}, signCount = 10, outlets = 0, vents = 0,
	oddities = {}, oddityCount = 0, lightSwitch = false, safeName = "SAFE ROOM", safeColor = C(80, 255, 140),
	outdoor = false, clock = 0, brightness = 0, diffuse = 0,
	batteryMult = 1, staminaMult = 1, speedMult = 1, noBlackout = false,
	liminal = "",
}

local LEVELS = {
	-------------------------------------------------------------- ACT I
	{ name = "Level 0 - The Lobby", liminal = "lobby", act = "ACT I - THRESHOLD",
	  hint = "You noclipped out of reality. Wanderers hunt by LIGHT: a lit flashlight in the dark makes them notice you from far away.",
	  tex = { wall = "Wallpaper", floor = "Carpet", ceil = "CeilingTile" }, ambience = "Hum",
	  note = { title = "FIELD NOTE 01 - Ines Calloway, Survey Team 7", text = "Day 1. Yellow walls, wet carpet, a hum I can't stop hearing. We came in through a wall that wasn't there. The others want to stay put. I say we move. Exits are always at the far end of the maze, behind a door that needs a keycard." },
	  wall = C(200, 175, 80), wallMat = Enum.Material.Fabric, floor = C(130, 110, 55), floorMat = Enum.Material.Fabric,
	  ceil = C(185, 175, 125), ceilMat = Enum.Material.SmoothPlastic, lamp = C(255, 238, 170),
	  fog = C(45, 38, 15), fogEnd = 120, ambient = C(50, 42, 20), tint = C(255, 245, 205),
	  keys = 1, props = { "pillar", "table" }, enemies = { Wanderer = 1 }, gun = "Pistol" },

	{ name = "Level 1 - Habitable Zone", liminal = "warehouse", hint = "A huge cold warehouse. Hounds hunt in packs: one howl calls them all. A black puddle on dry concrete is NOT a puddle.",
	  tex = { wall = "Concrete", floor = "Concrete", ceil = "Concrete" }, ambience = "Drone",
	  note = { title = "FIELD NOTE 02", text = "Habitable Zone. A warehouse so big it has weather. Other wanderers left supplies and little green-lit nooks where nothing follows you. Rule one: heal only in the green. Rule two: never fight a pack in the open. Tomas keeps humming the Lobby hum. He says it helps." },
	  w = 14, h = 14, cell = 22, height = 18, rooms = 5, lampChance = 0.35, flicker = 0.2,
	  wall = C(120, 120, 125), wallMat = Enum.Material.Concrete, floor = C(90, 90, 95), floorMat = Enum.Material.Concrete,
	  ceil = C(70, 70, 75), ceilMat = Enum.Material.Concrete, lamp = C(220, 230, 255),
	  fog = C(15, 15, 20), fogEnd = 100, ambient = C(28, 28, 34),
	  keys = 1, props = { "crate", "pipe", "pillar" }, propChance = 0.16,
	  enemies = { Hound = 2, Duller = 1 }, gun = "Rifle" },

	{ name = "Level 2 - Pipe Dreams", liminal = "tunnel", hint = "Concrete maintenance tunnels packed with steam pipes. It is HOT in here.",
	  tex = { wall = "Concrete", floor = "Concrete", ceil = "Metal" }, ambience = "Hum",
	  note = { title = "FIELD NOTE 03", text = "Pipe Dreams. Steam, rust, tunnels that all look the same. Tomas says the pipes are talking to him. I told him pipes only knock. He laughed. I did not like how long he laughed." },
	  modifier = "STEAM: the heat makes your stamina recover more slowly.", staminaMult = 0.8,
	  cell = 18, height = 11, loops = 0.05, rooms = 1, lampChance = 0.4, flicker = 0.3, lampBright = 1.2,
	  wall = C(110, 105, 100), wallMat = Enum.Material.Concrete, floor = C(70, 68, 66), floorMat = Enum.Material.Concrete,
	  ceil = C(55, 52, 50), ceilMat = Enum.Material.Metal, lamp = C(255, 170, 90),
	  fog = C(30, 22, 15), fogEnd = 90, ambient = C(40, 30, 22), tint = C(255, 225, 190),
	  keys = 1, props = { "pipe", "pipe", "barrel", "pillar" }, propChance = 0.22,
	  enemies = { Hound = 1, Wanderer = 1, SkinStealer = 1 }, mimics = 1 },

	{ name = "Level 3 - Electrical Station", liminal = "tunnel", hint = "Machines hum like breathing. Smilers freeze while you look at them. NEVER look away.",
	  tex = { wall = "Metal", floor = "Metal", ceil = "Metal" }, ambience = "Hum",
	  note = { title = "FIELD NOTE 04", text = "Electrical Station. The machines hum in a rhythm like breathing. I found a shotgun taped under a console with a note: FOR THE NEXT ONE. SORRY. We are not the first team to come through here." },
	  w = 13, h = 13, cell = 20, height = 16, rooms = 3, loops = 0.1, lampChance = 0.35, flicker = 0.45, dead = 0.1, bloom = 0.6,
	  wall = C(60, 66, 70), wallMat = Enum.Material.Metal, floor = C(40, 42, 46), floorMat = Enum.Material.DiamondPlate,
	  ceil = C(30, 32, 35), ceilMat = Enum.Material.Metal, lamp = C(150, 255, 160),
	  fog = C(8, 14, 14), fogEnd = 85, ambient = C(18, 28, 28), tint = C(210, 255, 235),
	  keys = 2, props = { "machine", "pipe", "machine", "pillar" }, propChance = 0.2,
	  enemies = { Wanderer = 1, Hound = 2, Smiler = 1 }, mimics = 1, gun = "Shotgun" },

	{ name = "Level 4 - Abandoned Office", liminal = "office", hint = "Almost normal. Almost. Not every supply here is what it looks like: Mimics glow slightly RED.",
	  tex = { wall = "Fabric", floor = "Carpet", ceil = "CeilingTile" }, ambience = "Hum",
	  note = { title = "FIELD NOTE 05", text = "An office. Cubicles, dead monitors, a calendar stuck on a date that hasn't happened yet. Everything here feels almost normal, and that is what makes my skin crawl. Don't trust normal." },
	  height = 10, w = 14, h = 14, loops = 0.04, rooms = 2, lampChance = 0.5, flicker = 0.3, dead = 0.15,
	  wall = C(150, 148, 135), wallMat = Enum.Material.SmoothPlastic, floor = C(95, 90, 85), floorMat = Enum.Material.Fabric,
	  ceil = C(210, 208, 195), ceilMat = Enum.Material.SmoothPlastic, lamp = C(235, 245, 220),
	  fog = C(25, 25, 22), fogEnd = 100, ambient = C(45, 45, 40), tint = C(235, 245, 230),
	  keys = 2, props = { "cubicle", "table", "pillar" }, propChance = 0.2,
	  enemies = { Wanderer = 1, Smiler = 1, Faceling = 2 }, mimics = 2 },

	{ name = "Level 4.3 - All Work, No Play (the Cubicles)", liminal = "office", hint = "Endless cubicle rows. Somebody is still 'working' here. A survivor who only repeats himself is NOT a survivor.",
	  tex = { wall = "Fabric", floor = "Carpet", ceil = "CeilingTile" }, ambience = "Hum",
	  note = { title = "FIELD NOTE 05b - Ines Calloway", text = "Cubicles forever. A man in a tie typed beside me for an hour and never blinked, and his screen was black. When I asked him for directions he answered with my own words, in my own voice, a few seconds late. Tomas says the blood of those things runs clear. I am not going to test it." },
	  modifier = "COWORKERS: Skin-Stealers pretend to be lost survivors. If one calls for help over and over, shoot first.",
	  w = 14, h = 14, cell = 18, height = 11, rooms = 4, loops = 0.12, lampChance = 0.6, lampBright = 1.5, flicker = 0.25, dead = 0.08, bloom = 0.4,
	  wall = C(135, 138, 145), wallMat = Enum.Material.Fabric, floor = C(70, 72, 78), floorMat = Enum.Material.Fabric,
	  ceil = C(200, 202, 205), ceilMat = Enum.Material.SmoothPlastic, lamp = C(230, 242, 255),
	  fog = C(25, 27, 32), fogEnd = 100, ambient = C(45, 48, 55), tint = C(225, 235, 255),
	  keys = 2, props = { "cubicle", "cubicle", "table" }, propChance = 0.22,
	  enemies = { SkinStealer = 2, Faceling = 2, Deathmoth = 1 }, mimics = 1 },

	{ name = "Level 5 - Terror Hotel", liminal = "hotel", hint = "A grand lobby and ruined tunnels behind it. Deathmoths spit acid from across the room.",
	  tex = { wall = "Damask", floor = "Carpet", ceil = "Planks" }, ambience = "Drone",
	  note = { title = "FIELD NOTE 06", text = "Terror Hotel. A beautiful lobby, and ruined tunnels behind it. Moths the size of dinner plates spit acid from across the room. Tomas wanted to take a suite. I dragged him out. He didn't speak for an hour." },
	  lampChance = 0.4, lampRange = 18, lampBright = 1.1, flicker = 0.25,
	  wall = C(75, 45, 40), wallMat = Enum.Material.WoodPlanks, floor = C(90, 20, 25), floorMat = Enum.Material.Fabric,
	  ceil = C(40, 25, 22), ceilMat = Enum.Material.Wood, lamp = C(255, 150, 60),
	  fog = C(12, 5, 5), fogEnd = 85, ambient = C(30, 15, 12), tint = C(255, 220, 200),
	  keys = 2, props = { "bed", "table", "pillar" }, propChance = 0.14,
	  enemies = { Smiler = 1, Deathmoth = 2, Wanderer = 1, Clump = 1 }, mimics = 1 },

	-------------------------------------------------------------- ACT II
	{ name = "Level 6 - Lights Out", liminal = "dark", act = "ACT II - THE DARK",
	  hint = "No lamps. Only your flashlight. Voices call your name here. Not all of them are real.",
	  tex = { wall = "Concrete", floor = "Metal", ceil = "Concrete" }, ambience = "Drone",
	  note = { title = "FIELD NOTE 07", text = "Lights Out. No light works here, and it is silent. I could not see my hands. Tomas was right behind me, I swear. Then I heard him call my name from my left, from my right, and from far ahead. All three were him. I stopped answering." },
	  modifier = "TOTAL DARKNESS: your flashlight drains faster. Follow the green glow of safe rooms.", batteryMult = 1.5,
	  lampChance = 0, noBlackout = true, batteries = 6, bloom = 0.2, saturation = -0.4,
	  wall = C(35, 36, 40), wallMat = Enum.Material.Concrete, floor = C(25, 25, 28), floorMat = Enum.Material.Metal,
	  ceil = C(10, 10, 12), ceilMat = Enum.Material.Concrete, lamp = C(120, 120, 140),
	  fog = C(0, 0, 0), fogEnd = 34, ambient = C(5, 5, 8), tint = C(200, 210, 255),
	  keys = 2, props = { "pillar" }, propChance = 0.06,
	  enemies = { Shrieker = 1, Hound = 2 }, mimics = 3 },

	{ name = "Level 7 - Thalassophobia", liminal = "flooded", hint = "A flooded house opens onto an endless shallow ocean. Something large lives here.",
	  tex = { wall = "Concrete", floor = "Tile", ceil = "Concrete" }, ambience = "Water",
	  note = { title = "FIELD NOTE 08", text = "Thalassophobia. A whole ocean behind a flooded house door. Knee-deep water forever, and something very large moving below. We stayed on the platforms. I counted my team. Three. We were four. I can't remember who is missing." },
	  modifier = "WADING: the water slows you down.", speedMult = 0.85,
	  w = 16, h = 16, cell = 24, height = 14, loops = 0.35, rooms = 8, lampChance = 0.25, lampBright = 1.3, pool = true, bloom = 0.5,
	  wall = C(40, 60, 70), wallMat = Enum.Material.Concrete, floor = C(25, 40, 50), floorMat = Enum.Material.Concrete,
	  ceil = C(20, 30, 40), ceilMat = Enum.Material.Concrete, lamp = C(120, 200, 255),
	  fog = C(10, 30, 45), fogEnd = 70, ambient = C(25, 50, 70), tint = C(190, 230, 255),
	  keys = 2, props = { "pillar" }, propChance = 0.08,
	  enemies = { Hound = 3, Wanderer = 2 }, mimics = 1 },

	{ name = "Level 0.8 - Inundation", liminal = "lobby", hint = "The Lobby, flooded and rotting. The dark patches on the dry ledges are not puddles.",
	  tex = { wall = "Wallpaper", floor = "Concrete", ceil = "CeilingTile" }, ambience = "Water",
	  note = { title = "FIELD NOTE 08b - Ines Calloway", text = "Water to my knees in a Lobby that should be dry. The yellow wallpaper is coming off in wet sheets. Ahead on a dry ledge lay a black puddle that was far too still. I walked straight toward it. Tomas pulled me back by my bag strap. Dry ground does not make puddles, he said. It stood up behind us a moment later." },
	  modifier = "FLOODED: wading slows you down. Walk AROUND any black puddle on dry ground.", speedMult = 0.9,
	  w = 14, h = 14, cell = 22, height = 14, rooms = 5, loops = 0.2, lampChance = 0.3, lampBright = 1.2, flicker = 0.3, dead = 0.15, pool = true, bloom = 0.45,
	  wall = C(170, 160, 95), wallMat = Enum.Material.Fabric, floor = C(60, 85, 80), floorMat = Enum.Material.Concrete,
	  ceil = C(120, 115, 80), ceilMat = Enum.Material.SmoothPlastic, lamp = C(220, 235, 190),
	  fog = C(20, 38, 34), fogEnd = 80, ambient = C(40, 60, 55), tint = C(210, 240, 220),
	  keys = 2, props = { "pillar", "table" }, propChance = 0.1,
	  enemies = { Duller = 2, Deathmoth = 1, Faceling = 1 }, mimics = 1 },

	{ name = "Level 8 - Cave System", liminal = "cave", hint = "Endless caves and torn rope bridges. Everything echoes. Shriekers live here.",
	  ambience = "Cave",
	  note = { title = "FIELD NOTE 09", text = "Caves. Rope bridges over nothing. Everything echoes: our footsteps, our breathing, a scream that wasn't ours. Shriekers live down here. Kill them fast, or the whole cave hears you." },
	  w = 14, h = 14, cell = 22, height = 20, loops = 0.2, rooms = 6, lampChance = 0.2, flicker = 0.5, dead = 0.1, batteries = 4,
	  wall = C(80, 72, 64), wallMat = Enum.Material.Rock, floor = C(60, 54, 48), floorMat = Enum.Material.Slate,
	  ceil = C(45, 40, 36), ceilMat = Enum.Material.Rock, lamp = C(255, 150, 60),
	  fog = C(14, 10, 8), fogEnd = 70, ambient = C(22, 16, 12), tint = C(255, 225, 190),
	  keys = 3, props = { "rock", "rock", "crystal" }, propChance = 0.3,
	  enemies = { Hound = 3, Shrieker = 1, Smiler = 1 }, mimics = 1 },

	{ name = "Level 245 - Icy Rooms (uncatalogued)", liminal = "ice", hint = "A zone that is on no map. It is freezing. Your flashlight is your best friend.",
	  ambience = "Wind",
	  note = { title = "FIELD NOTE 10", text = "An uncatalogued place: ice halls that are on no map. Cold enough to slow your legs and eat your batteries. I wrote this with my teeth chattering. If you are reading it, keep moving." },
	  modifier = "FREEZING: stamina recovers slowly and batteries drain faster.", staminaMult = 0.5, batteryMult = 1.7,
	  batteries = 4, ammo = 5, bloom = 0.6,
	  wall = C(165, 205, 240), wallMat = Enum.Material.Ice, floor = C(215, 235, 255), floorMat = Enum.Material.Glacier,
	  ceil = C(190, 215, 240), ceilMat = Enum.Material.Ice, lamp = C(180, 220, 255),
	  fog = C(150, 190, 230), fogEnd = 100, ambient = C(60, 80, 100), tint = C(210, 230, 255),
	  keys = 2, props = { "crystal", "pillar" }, propChance = 0.2,
	  enemies = { Hound = 3, Shrieker = 1 }, mimics = 1 },

	{ name = "Level -011 - Inverted Lobby (uncatalogued)", liminal = "lobby", hint = "Everything is upside down. The lights are in the FLOOR.",
	  tex = { wall = "Wallpaper", floor = "Carpet", ceil = "CeilingTile" }, ambience = "Hum",
	  note = { title = "FIELD NOTE 11", text = "The Lobby again, but wrong. Lights in the floor, blue walls, everything flipped. I think the Backrooms is showing me where we began, just to remind me it can take us back." },
	  floorLamps = true, lampChance = 0.5, rooms = 4, bloom = 0.65,
	  wall = C(70, 70, 190), wallMat = Enum.Material.Fabric, floor = C(215, 225, 255), floorMat = Enum.Material.SmoothPlastic,
	  ceil = C(70, 70, 140), ceilMat = Enum.Material.Fabric, lamp = C(170, 190, 255),
	  fog = C(20, 20, 50), fogEnd = 110, ambient = C(50, 50, 90), tint = C(220, 220, 255),
	  keys = 3, props = { "pillar", "table" },
	  enemies = { Wanderer = 2, Smiler = 1, Shrieker = 1 }, mimics = 2 },

	-------------------------------------------------------------- ACT III
	{ name = "Level 37 - Sublimity (the Poolrooms)", liminal = "pool", act = "ACT III - THE HUB",
	  hint = "White tile, warm water, no monsters. A place to breathe. Rest. Restock.",
	  tex = { wall = "Tile", floor = "Tile", ceil = "Tile" }, ambience = "Water",
	  note = { title = "FIELD NOTE 12", text = "The Poolrooms. Warm water, white tile, nothing alive. I cried for the first time in weeks. Tomas floated beside me and for a moment everything was fine. Rest here. You will need it." },
	  modifier = "CALM: no monsters live here. Heal up and restock.",
	  noBlackout = true, safeRooms = 3, ammo = 6, medkits = 4, water = 4, batteries = 5,
	  rooms = 6, loops = 0.25, lampChance = 0.6, lampBright = 2, flicker = 0, dead = 0, pool = true, bloom = 0.8,
	  wall = C(215, 235, 240), wallMat = Enum.Material.Marble, floor = C(190, 225, 235), floorMat = Enum.Material.Marble,
	  ceil = C(230, 240, 245), ceilMat = Enum.Material.SmoothPlastic, lamp = C(210, 250, 255),
	  fog = C(70, 120, 130), fogEnd = 160, ambient = C(100, 140, 150), tint = C(210, 245, 255),
	  keys = 1, props = { "pillar" }, propChance = 0.15, enemies = {} },

	{ name = "Level 9 - The Suburbs", liminal = "street", hint = "Midnight. Fog thick as milk. Things here stay away from the streetlights.",
	  tex = { wall = "Brick", floor = "Concrete" }, ambience = "Wind",
	  note = { title = "FIELD NOTE 13", text = "Midnight suburb, fog thick as milk. Every house is the same house. The things here avoid the light, so I stay under the streetlamps. Almond water on every porch. Don't drink from houses with open doors." },
	  outdoor = true, w = 16, h = 16, cell = 24, height = 12, loops = 0.2, rooms = 4,
	  lampChance = 0.35, lampBright = 1.5, lampRange = 34, flicker = 0.2, dead = 0.1,
	  wall = C(110, 100, 115), wallMat = Enum.Material.SmoothPlastic, floor = C(35, 35, 38), floorMat = Enum.Material.Asphalt,
	  ceil = C(0, 0, 0), ceilMat = Enum.Material.SmoothPlastic, lamp = C(255, 190, 100),
	  fog = C(10, 12, 25), fogEnd = 48, ambient = C(18, 20, 35), tint = C(200, 215, 255),
	  keys = 3, props = { "car", "tree" }, propChance = 0.18,
	  enemies = { Wanderer = 2, Smiler = 1, Shrieker = 1, Faceling = 2 }, mimics = 3 },

	{ name = "Level 477 - The Residences", liminal = "residence", hint = "Apartments that look lived in. Every light on, every bed made. The faceless ones here are calm. DO NOT shoot them.",
	  tex = { wall = "Damask", floor = "Planks", ceil = "CeilingTile" }, ambience = "Drone",
	  note = { title = "FIELD NOTE 13b - Ines Calloway", text = "Apartments. Every door open, every bed made, every lamp on. The faceless people just stand in the hallways and face the walls. I raised my gun at one out of fear. Tomas pushed the barrel down. He said one of them hurt means the whole floor turns around. So I let them stand there, and I walked very, very quietly." },
	  modifier = "THE QUIET FLOOR: Facelings ignore you unless one is hurt. Keep your finger off the trigger around them.",
	  w = 14, h = 14, cell = 20, height = 12, rooms = 3, loops = 0.15, lampChance = 0.4, lampBright = 1.3, flicker = 0.12, dead = 0.05, bloom = 0.5,
	  wall = C(165, 140, 120), wallMat = Enum.Material.Fabric, floor = C(95, 70, 50), floorMat = Enum.Material.WoodPlanks,
	  ceil = C(190, 180, 165), ceilMat = Enum.Material.SmoothPlastic, lamp = C(255, 215, 150),
	  fog = C(25, 18, 12), fogEnd = 90, ambient = C(40, 30, 22), tint = C(255, 235, 210),
	  keys = 2, props = { "bed", "table", "pillar" }, propChance = 0.2,
	  enemies = { Faceling = 4, SkinStealer = 1, Smiler = 1 }, mimics = 2 },

	{ name = "Level 10 - The Bumper Crop", liminal = "field", hint = "A golden field under a dusk sky. It looks safe. Mostly it is. Sniper rifle hidden in the wheat.",
	  ambience = "Wind",
	  note = { title = "FIELD NOTE 14", text = "A field of wheat under a gold sky. I almost believed we were home. There is a dirt path and a sign pointing to EXIT. The back of the sign is blank. Someone drew a smile on it." },
	  outdoor = true, clock = 17.6, brightness = 2.2, diffuse = 0.7,
	  w = 16, h = 16, cell = 24, height = 9, loops = 0.5, rooms = 10, lampChance = 0, safeRooms = 2, ammo = 6, medkits = 3, bloom = 0.4,
	  wall = C(60, 90, 40), wallMat = Enum.Material.Grass, floor = C(190, 160, 70), floorMat = Enum.Material.Grass,
	  ceil = C(0, 0, 0), ceilMat = Enum.Material.SmoothPlastic, lamp = C(255, 220, 150),
	  fog = C(230, 170, 110), fogEnd = 260, ambient = C(150, 115, 85), tint = C(255, 235, 210),
	  keys = 3, props = { "wheat" }, propChance = 0.55, patches = 0.3, gun = "Sniper",
	  enemies = { Hound = 2, Wanderer = 1 }, mimics = 1 },

	{ name = "Level 0012 - Islands to Run (uncatalogued)", liminal = "islands", hint = "Wide open. No time to rest. RUN.",
	  ambience = "Wind",
	  note = { title = "FIELD NOTE 15", text = "Running. Only running. Hounds in every direction. Tomas tripped and I stopped for him. He looked up and his smile was the wrong shape. I ran." },
	  modifier = "OPEN FIELD: you can sprint for much longer here. Use it.", staminaMult = 1.6,
	  w = 16, h = 16, cell = 24, height = 22, loops = 0.45, rooms = 10, lampChance = 0.3, ammo = 6, medkits = 3,
	  wall = C(40, 70, 40), wallMat = Enum.Material.Slate, floor = C(30, 90, 40), floorMat = Enum.Material.Grass,
	  ceil = C(15, 25, 15), ceilMat = Enum.Material.Slate, lamp = C(150, 255, 160),
	  fog = C(10, 30, 12), fogEnd = 140, ambient = C(20, 45, 25), tint = C(220, 255, 220),
	  keys = 3, props = { "tree" }, propChance = 0.22, safeRooms = 2,
	  enemies = { Hound = 4, Wanderer = 1, Shrieker = 1 }, mimics = 2 },

	{ name = "Level 022 - Fully Remodeled (uncatalogued)", liminal = "remodeled", hint = "Too clean. Too quiet. Don't look away.",
	  tex = { wall = "Wallpaper", floor = "Planks", ceil = "CeilingTile" }, ambience = "Hum",
	  note = { title = "FIELD NOTE 16", text = "Clean white halls, new wood floors, not one stain. Too clean. Tomas keeps smiling and saying we're almost there. Tomas never smiled this much. I asked what we ate on Day 1. He answered perfectly. The real Tomas never remembered." },
	  rooms = 6, lampChance = 0.7, lampBright = 2, flicker = 0.02, dead = 0, bloom = 0.3,
	  wall = C(225, 225, 225), wallMat = Enum.Material.SmoothPlastic, floor = C(150, 110, 70), floorMat = Enum.Material.WoodPlanks,
	  ceil = C(240, 240, 240), ceilMat = Enum.Material.SmoothPlastic, lamp = C(255, 255, 255),
	  fog = C(200, 200, 200), fogEnd = 160, ambient = C(120, 120, 120),
	  keys = 3, props = { "table", "pillar" },
	  enemies = { Smiler = 3, Wanderer = 1, Clump = 1 }, mimics = 3 },

	{ name = "Level 188 - Courtyard of Windows", liminal = "courtyard", hint = "A moonlit courtyard with hundreds of glowing windows. Do NOT climb through them. The exit is a DOOR.",
	  tex = { wall = "Brick", floor = "Tile" }, ambience = "Wind",
	  note = { title = "FIELD NOTE 17b - Ines Calloway", text = "A courtyard of windows, hundreds of them, each one showing somewhere else. In one I saw the Lobby. In one I saw myself, waving. I do not wave. Do not go through them. The exit is a door. Find the cards. Keep your feet on this side of the glass." },
	  w = 16, h = 16, cell = 22, height = 18, rooms = 6, loops = 0.3, lampChance = 0.3, lampBright = 1.3, flicker = 0.2, dead = 0.1, bloom = 0.7,
	  wall = C(205, 200, 190), wallMat = Enum.Material.Concrete, floor = C(120, 118, 125), floorMat = Enum.Material.Slate,
	  ceil = C(40, 45, 70), ceilMat = Enum.Material.SmoothPlastic, lamp = C(170, 200, 255),
	  fog = C(30, 40, 60), fogEnd = 85, ambient = C(60, 70, 95), tint = C(215, 225, 255),
	  keys = 3, props = { "window", "window", "pillar" }, propChance = 0.25,
	  enemies = { Smiler = 2, SkinStealer = 1, Duller = 1 }, mimics = 2 },

	{ name = "Level 03 - The Danger Zone (uncatalogued)", liminal = "tunnel", hint = "Red alarms. Rusty pipes. Everything wants you.",
	  tex = { wall = "Metal", floor = "Metal", ceil = "Metal" }, ambience = "Drone",
	  note = { title = "FIELD NOTE 17", text = "Alarms. Red lights. We ran, and he ran beside me, perfectly in step, never out of breath. I stopped checking the map. I think the map is checking me." },
	  modifier = "ALARMS: your flashlight drains a little faster.", batteryMult = 1.3,
	  lampChance = 0.4, flicker = 0.35, lampBright = 1.6, ammo = 6, medkits = 3, water = 3,
	  wall = C(110, 40, 30), wallMat = Enum.Material.CorrodedMetal, floor = C(50, 50, 50), floorMat = Enum.Material.DiamondPlate,
	  ceil = C(30, 25, 25), ceilMat = Enum.Material.Metal, lamp = C(255, 40, 30),
	  fog = C(25, 0, 0), fogEnd = 80, ambient = C(40, 8, 8), tint = C(255, 210, 210),
	  keys = 3, props = { "barrel", "pipe", "crate" }, propChance = 0.16,
	  enemies = { Wanderer = 2, Hound = 3, Smiler = 1, Shrieker = 1 }, mimics = 2 },

	{ name = "Level Fun", liminal = "party", hint = "Balloons are bait. The cake is a lie. Partygoers hunt as a HIVE.",
	  tex = { wall = "Wallpaper", floor = "Carpet", ceil = "CeilingTile" }, ambience = "MusicBox",
	  note = { title = "FIELD NOTE 18", text = "Balloons tied to a door. A sign that says FUN. A text on my radio: COME HAVE FUN =) Tomas wanted to go in. I said no. He said okay in Tomas' voice, except it wasn't. It was a lure. It was always a lure." },
	  w = 12, h = 12, cell = 22, height = 14, rooms = 6, loops = 0.2, lampChance = 0.7, lampBright = 1.6, flicker = 0.08, dead = 0, bloom = 0.7, ammo = 6, saturation = 0.2,
	  wall = C(255, 150, 200), wallMat = Enum.Material.SmoothPlastic, floor = C(255, 235, 120), floorMat = Enum.Material.SmoothPlastic,
	  ceil = C(120, 220, 255), ceilMat = Enum.Material.SmoothPlastic, lamp = C(255, 230, 250),
	  fog = C(120, 80, 150), fogEnd = 140, ambient = C(150, 120, 160), tint = C(255, 235, 255),
	  keys = 2, props = { "balloons", "partytable", "balloons", "pillar" }, propChance = 0.22,
	  enemies = { Partygoer = 3, Hound = 1, Smiler = 1 }, mimics = 4 },

	{ name = "Level 11 - The Endless City", liminal = "street", hint = "The hub. Every level connects here. Streets, signs, and not one living person.",
	  tex = { wall = "Concrete", floor = "Concrete" }, ambience = "Wind",
	  note = { title = "FIELD NOTE 19", text = "The city. The hub. Every level connects here. Streets with road signs and not one living person. I saw the last door at the end of Fifth Street. Tomas isn't following me anymore. I don't know when he stopped. Maybe he never started." },
	  modifier = "THE HUB: every level connects to this city. Stay under the lights.",
	  outdoor = true, w = 16, h = 16, cell = 28, height = 40, loops = 0.3, rooms = 3, bloom = 1.0, brightness = 0.1,
	  lampChance = 0.45, lampBright = 1.6, lampRange = 40, flicker = 0.1, dead = 0.1,
	  wall = C(40, 44, 60), wallMat = Enum.Material.Concrete, floor = C(30, 30, 34), floorMat = Enum.Material.Asphalt,
	  ceil = C(0, 0, 0), ceilMat = Enum.Material.SmoothPlastic, lamp = C(255, 230, 170),
	  fog = C(40, 20, 60), fogEnd = 180, ambient = C(40, 40, 70), tint = C(220, 215, 255),
	  keys = 3, props = { "car", "sign", "car", "sign" }, propChance = 0.25,
	  enemies = { Wanderer = 2, Hound = 2, Smiler = 2, Shrieker = 1, Deathmoth = 1 }, mimics = 2 },

	{ name = "Level 006 - Epiplaphobia (uncatalogued)", liminal = "void", hint = "Almost no light. Something huge guards the last door.",
	  tex = { wall = "Concrete", floor = "Concrete", ceil = "Concrete" }, ambience = "Drone",
	  note = { title = "FIELD NOTE 20 - THE LAST DOOR", text = "Something huge guards the last door: the Warden. It wears the boots I lost on Day 1. I think it is the first explorer who got this far and stayed, to keep the door open for the next team. It does not hate us. It just can't tell us from the things that follow us. If you found every note, you know what to do. - Ines" },
	  modifier = "TOTAL DARKNESS: batteries drain faster. Stay close to safe rooms.", batteryMult = 1.4, staminaMult = 0.8,
	  w = 14, h = 14, cell = 20, lampChance = 0.15, dead = 0.4, flicker = 0.4, lampBright = 1,
	  ammo = 8, medkits = 4, water = 3, batteries = 5, safeRooms = 2,
	  wall = C(25, 25, 45), wallMat = Enum.Material.Slate, floor = C(15, 15, 25), floorMat = Enum.Material.Concrete,
	  ceil = C(10, 10, 18), ceilMat = Enum.Material.Concrete, lamp = C(120, 120, 255),
	  fog = C(0, 0, 5), fogEnd = 55, ambient = C(12, 12, 22),
	  keys = 3, props = { "pillar", "crystal" }, propChance = 0.1,
	  enemies = { Warden = 1, Smiler = 2, Hound = 2, Shrieker = 1 }, mimics = 2 },
}

for _, L in ipairs(LEVELS) do setmetatable(L, { __index = DEFAULTS }) end

--========================================================================
-- LEVEL DETAILS (lore + places).  Easy to edit: one block per level.
--   class      = survival class shown on the title card (wiki style, 0 safest .. 5 deadly)
--   archive    = the field-guide entry unlocked in the ARCHIVE
--   pa         = intercom announcements (subtitles + chime, every minute or so)
--   signs      = wall text. A leading @ makes it an official sign, no @ means scratched graffiti
--   props / propChance = clutter.  oddities / oddityCount = lone objects in empty rooms (liminal!)
--   setpiece   = a themed cluster of furniture/machines placed far from the start
--   outlets / vents = wall sockets and ceiling grates.  lightSwitch = the Level 0 switch
--========================================================================
local LEVEL_EXTRA = {
	{ "Level 0 - ", {
		landmarks = { "pillar_hall", "stairs_ceiling", "lone_lamp" }, -- v4
		w = 16, h = 16, openness = 0.10, lampChance = 0.40,
		class = 1, lightSwitch = true, safeName = "THE MANILA ROOM", safeColor = C(255, 220, 150),
		props = { "pillar" }, propChance = 0.05, oddityCount = 7, oddities = { "chair", "cone", "wetfloor", "doorframe", "plant", "exit_sign" },
		outlets = 20, signCount = 8,
		signs = { "keep walking", "the hum is listening", "somebody was here", "do not drink the carpet", "-->", "yellow yellow yellow", "you have been here before", "@EXIT" },
		archive = "Endless rooms of mono-yellow wallpaper and old moist carpet, lit by fluorescent tubes that hum louder than they should. Electrical outlets are scattered with no pattern and no two rooms match. Compasses and maps fail here. Wanderers speak of a rare light switch (nobody agrees what it does) and of the calm Manila Room, a safe place that feels slightly wrong.",
	} },
	{ "Level 1 - ", {
		w = 20, h = 20, openness = 0.30, rooms = 8, lampChance = 0.30,
		class = 1, setpiece = "warehouse",
		props = { "pallet", "shelf", "crate", "pillar" }, propChance = 0.12, oddityCount = 3, oddities = { "cone", "pallet", "chair" },
		signCount = 9, signs = { "@FOG IS NOT A WATER SOURCE", "@CAMP 3 -> 200m", "hounds hunt in packs", "@AISLE 14", "@LOADING DOCK B", "do not run (run)", "someone moved the shelves" },
		pa = { "Warehouse notice: forklift operators must report to a bay that does not appear on the floor plan.", "Reminder: condensation on the floor is not a spill. Please stop mopping." },
		archive = "A vast concrete warehouse. The dim lights are bolted to the walls, not the ceiling, and a low fog hangs near the floor with no source. Condensation gathers in puddles. Camps and supplies are common; so are Hounds.",
		landmarks = { "parkinggarage", "loading_dock" },
	} },
	{ "Level 2 - ", {
		landmarks = { "boiler_room" }, -- v4
		w = 14, h = 14, lampChance = 0.45,
		class = 3, setpiece = "utility",
		props = { "pipe", "steamvent", "cables" }, propChance = 0.14, oddityCount = 2, oddities = { "cone", "wetfloor" },
		signCount = 9, signs = { "@CAUTION: STEAM", "hot. too hot.", "@FIRE ESCAPE ->", "@PIPE 7-B", "no one is coming", "@AUTHORIZED PERSONNEL ONLY" },
		archive = "Narrow maintenance tunnels of old concrete and brick, crowded with steam pipes. The air is hot enough to hurt and vents burst without warning. A fire escape somewhere leads deeper.",
	} },
	{ "Level 3 - ", {
		landmarks = { "transformer_yard", "boiler_room" }, -- v4
		w = 15, h = 15, lampChance = 0.40,
		class = 4, setpiece = "utility",
		props = { "breaker", "cables", "pipe" }, propChance = 0.15, oddityCount = 2, oddities = { "cone", "chair" },
		signCount = 10, signs = { "@DANGER HIGH VOLTAGE", "do not touch the wires", "@OFFICE SECTOR ->", "the machines are listening", "@BREAKER 12", "@LOCKOUT / TAGOUT" },
		pa = { "Power fluctuation detected in sector 3. Please remain calm. Please do not stand near the wires.", "This is an automated message. The automated system is also afraid." },
		archive = "Long, dim, twisting halls of rusted pipe, exposed wires and humming machinery. Lights flicker without pattern. Now and then a door marked OFFICE SECTOR appears where there was a wall.",
	} },
	{ "Level 4 - ", {
		landmarks = { "cubicle_farm", "conference_room" }, -- v4
		w = 16, h = 16, openness = 0.15, lampChance = 0.40,
		class = 1, setpiece = "breakroom", vents = 8,
		props = { "cubicle", "desk", "cabinet", "plant", "table" }, propChance = 0.16, oddityCount = 4, oddities = { "chair", "cooler", "plant", "wetfloor" },
		outlets = 8, signCount = 10, signs = { "@Q3 REPORTS DUE", "@ROOM 4-12", "no one leaves the office", "@ALMOND WATER: ONE PER PERSON", "@BREAK ROOM ->", "i have been typing for years", "@PLEASE KEEP QUIET" },
		pa = { "Attention employees: the quarterly meeting has moved to a room that does not exist. Please proceed there calmly.", "Reminder: the break room refrigerator will be cleaned on Friday. There is no Friday.", "Would the owner of the blue sedan please return to their vehicle. There are no vehicles." },
		archive = "Endless empty offices: cubicles, desks, filing cabinets and vending machines stocked with Almond Water. Many wanderers pass through, few stay. The ceiling vents lead back toward the Lobby.",
	} },
	{ "Level 4.3 - ", {
		landmarks = { "cubicle_farm", "conference_room" }, -- v4
		w = 16, h = 16, openness = 0.20, lampChance = 0.40,
		class = 3, setpiece = "breakroom", vents = 6,
		props = { "cubicle", "desk", "cabinet", "table" }, propChance = 0.2, oddityCount = 3, oddities = { "chair", "chair", "plant" },
		outlets = 6, signCount = 10, signs = { "@PERFORMANCE REVIEW: ALL STAFF", "keep typing", "@ROOM 4.3-09", "he is not a coworker", "@PLEASE DO NOT TALK TO THE STAFF" },
		pa = { "Employee of the month, please come to the front. Employee of the month, please come to the front.", "A friendly reminder: the people at your desk are your coworkers." },
		archive = "A cubicle maze where every worker keeps typing. Some of them are not workers. A real survivor does not repeat himself.",
	} },
	{ "Level 5 - ", {
		landmarks = { "grand_stair", "ballroom" }, -- v4
		w = 18, h = 8, loops = 0.14, lampChance = 0.45,
		class = 3, setpiece = "hotel_lobby",
		props = { "clock", "lamp", "sofa", "plant" }, propChance = 0.1, oddityCount = 4, oddities = { "elevator", "clock", "chair", "lamp" },
		signCount = 10, signs = { "@ROOM 5-014", "@ROOM 5-221", "@BOILER ROOM v", "@BEVERLY ROOM", "@NO VACANCY", "quiet. they listen.", "@ELEVATORS ->", "@DO NOT DISTURB" },
		pa = { "Welcome, valued guest. Checkout is at eleven. Checkout was at eleven.", "The management apologizes for the noise in the walls.", "Housekeeping will not be visiting your floor today. Or any floor." },
		archive = "A once-luxurious hotel: a marble lobby, ornate doors, long carpeted corridors and a boiler room below. Echoes carry far and Growlers hunt by the sound of footsteps. The Beverly Room is quiet, and nobody likes how quiet.",
	} },
	{ "Level 6 - ", {
		landmarks = { "lone_lamp", "stairs_ceiling" }, -- v4
		w = 16, h = 16, openness = 0.20,
		class = 3, props = { "pillar" }, propChance = 0.04, oddityCount = 3, oddities = { "chair", "doorframe" },
		signCount = 5, signs = { "dont look back", "@STAIRS v", "the dark is not empty", "light is a loan" },
		archive = "Total darkness and near-silence. The only way to see is to carry your own light. A staircase leads down to something wetter.",
	} },
	{ "Level 7 - ", {
		landmarks = { "pier", "sunken_house" }, -- v4
		w = 22, h = 22, openness = 0.35, lampChance = 0.22,
		class = 4, props = { "pillar" }, propChance = 0.05, oddityCount = 3, oddities = { "doorframe", "poolladder", "lifeguard" },
		signCount = 6, signs = { "@DEPTH 3m", "@NO LIFEGUARD ON DUTY", "do not wade alone", "it is bigger than the room" },
		archive = "A shallow ocean flooding vast rooms. The water is cold, the horizon is wrong, and something large keeps its distance.",
	} },
	{ "Level 0.8 - ", {
		landmarks = { "sunken_house", "pillar_hall", "pier" }, -- v4
		w = 20, h = 20, openness = 0.30, lampChance = 0.30,
		class = 2, props = { "pillar", "table" }, propChance = 0.07, oddityCount = 4, oddities = { "chair", "wetfloor", "cone" },
		outlets = 10, signCount = 8, signs = { "@WET FLOOR", "dry ground does not make puddles", "the water is rising (it is not)", "@CAUTION: SLIPPERY" },
		archive = "The Lobby, flooded and rotting. Yellow wallpaper peels in wet sheets. The dark patches on dry ledges are not puddles.",
	} },
	{ "Level 8 - ", {
		w = 22, h = 22, openness = 0.35, rooms = 10, lampChance = 0.18,
		landmarks = { "mineshaft", "crystalcavern", "scaffold", "cavelake" },
		class = 5, setpiece = "cave", props = { "stalagmite" }, propChance = 0.12,
		archive = "A cave system of damp rock and dripping echoes. Light does not carry far. Sound carries much too far.",
	} },
	{ "Level 245", {
		w = 18, h = 18, openness = 0.30, height = 36, lampChance = 0.35,
		landmarks = { "icecathedral", "frozenlake", "snowhill", "bunker", "icepalace" },
		class = 3, oddityCount = 3, oddities = { "chair", "plant", "cooler" },
		archive = "Offices frozen solid, every desk glazed with ice. The cold is quiet, then it is not.",
	} },
	{ "Level -011", {
		landmarks = { "upside_room", "pillar_hall" }, -- v4
		w = 16, h = 16, openness = 0.10,
		class = 2, lightSwitch = true, props = { "pillar" }, propChance = 0.05, oddityCount = 6, oddities = { "chair", "plant", "exit_sign", "doorframe", "cone" },
		outlets = 14, signCount = 8, signs = { "@EXIT", "-->", "this way is back", "somebody was here (you)", "@NO ENTRY" },
		archive = "The Lobby again, but wrong in small ways: lights where the carpet should be, exits pointing at walls. Nothing is where the other level left it.",
	} },
	{ "Level 37", {
		w = 20, h = 20, openness = 0.50, rooms = 8, height = 36, lampChance = 0.30, classLabel = "0",
		landmarks = { "slidetower", "divetower", "colonnade", "aquapark", "fountain" },
		class = 1, setpiece = "poolside", props = { "pillar" }, propChance = 0.04, oddityCount = 4, oddities = { "bench", "poolladder", "diveboard", "lifeguard" },
		signCount = 8, signs = { "@NO RUNNING", "@NO DIVING", "@POOL CLOSED", "@SHOWERS ->", "do not stay too long", "@LIFEGUARD OFF DUTY" },
		pa = { "Attention swimmers: please exit the pool. The pool is closed. The pool has always been closed.", "Lost child at the shallow end. Lost child at the shallow end. Lost child at the shallow end." },
		archive = "Calm tiled rooms of still, shallow pools. Warm light, no sound but water. It is peaceful, which is the unsettling part.",
	} },
	{ "Level 9 - ", {
		landmarks = { "cul_de_sac", "playground" }, -- v4
		w = 22, h = 22, openness = 0.45, lampChance = 0.25,
		class = 5, setpiece = "street", props = { "fence", "mailbox", "streetlight", "house" }, propChance = 0.1, oddityCount = 3, oddities = { "cone", "mailbox", "streetlight" },
		signCount = 8, signs = { "@ELM ST", "@MAPLE AVE", "@NO PARKING", "@LOST DOG - ANSWERS TO NOTHING", "@SLOW: CHILDREN AT PLAY", "do not go inside" },
		archive = "An endless suburb at midnight: empty streets, lit windows, power lines humming. Going into the houses is a bad idea.",
	} },
	{ "Level 477", {
		landmarks = { "apartment_lobby", "fountain" }, -- v4
		w = 18, h = 18, openness = 0.20, classLabel = "HABITABLE",
		class = 2, setpiece = "residence", props = { "bed", "lamp", "sofa", "tv", "clock", "table" }, propChance = 0.14, oddityCount = 3, oddities = { "doorframe", "lamp", "clock" },
		signCount = 9, signs = { "@APT 12", "@APT 13", "@APT 14", "@NO SOLICITING", "@QUIET HOURS: ALWAYS", "please do not stare" },
		pa = { "Reminder: quiet hours begin at all times.", "Residents are reminded that the residents are also reminded." },
		archive = "A hallway of apartments: every door open, every bed made, every lamp on. The faceless residents stand quietly facing the walls.",
	} },
	{ "Level 10 - ", {
		landmarks = { "barn", "windmill" }, -- v4
		w = 24, h = 24, openness = 0.70, rooms = 12, lampChance = 0.10,
		class = 1, signCount = 5, signs = { "@NORTH ->", "@SOUTH", "the path is the only thing that is real", "@PLEASE STAY ON THE PATH" },
		archive = "An endless wheat field under a flat noon sky, with a dirt path running north to south. Peaceful. Suspiciously so.",
	} },
	{ "Level 0012", {
		w = 22, h = 22, openness = 0.50, height = 80, lampChance = 0.15,
		class = 3,
		archive = "Islands that do not stay where you left them. Run between them while you still can.",
		landmarks = { "castle_cliff", "windmill" },
	} },
	{ "Level 022", {
		landmarks = { "showroom_kitchen", "conference_room" }, -- v4
		w = 16, h = 16, openness = 0.25,
		class = 3, props = { "sofa", "lamp", "plant", "table", "clock" }, propChance = 0.12, oddityCount = 4, oddities = { "doorframe", "chair", "lamp" },
		outlets = 8, signCount = 8, signs = { "@NOW WITH A BIGGER KITCHEN", "@RENOVATED BY STAFF", "the rooms were built from photographs" },
		archive = "Rooms remodeled by something that had only ever seen photographs of rooms. Everything is almost right.",
	} },
	{ "Level 188", {
		landmarks = { "window_wall", "fountain" }, -- v4
		w = 20, h = 20, openness = 0.50, lampChance = 0.30,
		class = 4, props = { "window", "window", "pillar" }, oddityCount = 4, oddities = { "doorframe", "chair", "bench" },
		signCount = 6, signs = { "@DO NOT ENTER THE WINDOWS", "@EXIT: DOOR", "the glass is not glass" },
		archive = "A courtyard of hundreds of glowing windows, each opening onto somewhere else. Do not climb through them. The exit is a door.",
	} },
	{ "Level 03", {
		landmarks = { "reactor", "transformer_yard", "boiler_room" }, -- v4
		w = 16, h = 16, classLabel = "DEADZONE",
		class = 4, setpiece = "utility", props = { "breaker", "cables", "pipe" }, propChance = 0.15, oddityCount = 2, oddities = { "cone" },
		signCount = 8, signs = { "@DANGER ZONE", "@KEEP OUT", "turn back" },
		archive = "An uncatalogued industrial zone. Everything here is marked DANGER, and for once the signs are right.",
	} },
	{ "Level Fun", {
		w = 18, h = 18, openness = 0.40, lampChance = 0.40,
		landmarks = { "bigcake", "banquet", "ballpit", "stage" },
		class = 3, setpiece = "party", props = { "balloon", "table", "banner" }, propChance = 0.12, oddityCount = 3, oddities = { "balloon", "chair" },
		signCount = 8, signs = { "@HAPPY BIRTHDAY", "@SURPRISE!", "@EVERYONE IS INVITED", "you are the guest of honor" },
		pa = { "Cake will be served. Cake will be served. Cake will be served." },
		archive = "A party that never ended: balloons, banners and a room full of smiling guests who were not invited by anyone.",
	} },
	{ "Level 11 - ", {
		w = 24, h = 24, openness = 0.50, lampChance = 0.20, classLabel = "VARIABLE",
		class = 1, setpiece = "street", props = { "streetlight", "bench", "cone" }, propChance = 0.09, oddityCount = 3, oddities = { "cone", "bench", "streetlight" },
		signCount = 8, signs = { "@MAIN ST", "@PARKING LEVEL 3", "@DON'T WALK", "@ONE WAY", "the city is bigger than it needs to be" },
		pa = { "Attention: the transit system is operating on a normal schedule. There is no transit system." },
		archive = "A city of empty skyscrapers, offices and parking garages under a permanent dusk. Quiet, mostly safe, and much too big.",
		landmarks = { "skyline", "bus_stop", "fountain" },
		hub = true, -- v4: the TRANSIT HUB (portals to every level reached) is built in this level
	} },
	{ "Level 006", {
		w = 20, h = 20, openness = 0.55, height = 70, lampChance = 0.10, classLabel = "DEADZONE",
		landmarks = { "voidtower", "stairs_nowhere", "crystalring", "monolith_city" },
		class = 5, props = { "pillar" }, propChance = 0.05, oddityCount = 3, oddities = { "doorframe", "chair" },
		signCount = 6, signs = { "@LAST DOOR", "you did not have to come this far", "it knows your name" },
		archive = "The last level. It has been waiting for someone to reach it.",
	} },
}
for _, L in ipairs(LEVELS) do
	for _, ex in ipairs(LEVEL_EXTRA) do
		if string.sub(L.name, 1, #ex[1]) == ex[1] then
			for k, v in pairs(ex[2]) do L[k] = v end
		end
	end
end

-- v4 BIG MAPS: grow every level by CFG.MAP_SCALE (capped at CFG.MAX_SIDE cells per side). Everything below
-- (keycards, supplies, monsters, plazas) then scales with the new area automatically.
for _, L in ipairs(LEVELS) do
	L.w = math.clamp(math.floor(L.w * CFG.MAP_SCALE + 0.5), 4, CFG.MAX_SIDE)
	L.h = math.clamp(math.floor(L.h * CFG.MAP_SCALE + 0.5), 4, CFG.MAX_SIDE)
	L.rooms = math.floor(L.rooms * CFG.MAP_SCALE + 0.5)
end

-- Bigger levels need more to find and more to fear. The original levels were tuned for 12x12 = 144 cells, so
-- keycards, supplies, safe rooms, decorations and monsters grow with the level's area (slower than the area itself).
for _, L in ipairs(LEVELS) do
	local f = (L.w * L.h) / 144
	if f > 1.15 then
		local function sc(n, power) return math.max(n, math.floor(n * f ^ power + 0.5)) end
		L.keys = math.min(5, sc(L.keys, 0.5))
		L.ammo, L.medkits, L.water, L.batteries = sc(L.ammo, 0.8), sc(L.medkits, 0.8), sc(L.water, 0.8), sc(L.batteries, 0.8)
		L.safeRooms = sc(L.safeRooms, 0.6)
		L.signCount, L.outlets, L.vents = sc(L.signCount, 0.7), sc(L.outlets, 0.7), sc(L.vents, 0.7)
		L.oddityCount = sc(L.oddityCount or 0, 0.7)
		L.mimics = sc(L.mimics or 0, 0.7)
		local scaled = {}
		for typeName, n in pairs(L.enemies) do scaled[typeName] = sc(n, 0.7) end
		L.enemies = scaled
	end
end

-- story notes: the TRUE ending needs 80% of them (updates itself when you add levels)
local TOTAL_NOTES = 0
for _, L in ipairs(LEVELS) do
	if L.note then TOTAL_NOTES += 1 end
end
local TRUE_ENDING_NOTES = math.ceil(TOTAL_NOTES * 0.8)

--========================================================================
-- GAME STATE
--========================================================================
local state = {
	index = 0, loops = 0, token = 0, transitioning = false, blackout = false,
	level = nil, folder = nil, pickupsF = nil, entF = nil, cells = nil,
	wallParams = nil, door = nil, doorLabels = {}, prompt = nil,
	need = 1, inserted = 0, safe = {}, lamps = {}, start = { 1, 1 }, notes = {},
	entities = {}, byModel = {},
	loading = false, visited = {}, bfsCache = {}, levelReady = 0, -- v4
}
local playerData = {}
local cachedPlayers = {} -- refreshed once per Heartbeat so every monster shares one list
local lastShot = setmetatable({}, { __mode = "k" })

--========================================================================
-- SMALL HELPERS
--========================================================================
local function notify(player, text, secs) Remotes.Notify:FireClient(player, text, secs) end
local function notifyAll(text, secs) Remotes.Notify:FireAllClients(text, secs) end

-- TEXTURES: your uploaded images are laid over walls / floor / ceiling and tinted with the level colour
local function texturize(part, faces, id, studs, tint)
	for _, face in ipairs(faces) do
		local t = Instance.new("Texture")
		t.Texture = id
		t.Face = face
		t.StudsPerTileU = studs
		t.StudsPerTileV = studs
		t.Color3 = tint
		t.Parent = part
	end
end

local function applyTextures(L, wallsF, folder)
	local spec = L.tex
	if not spec then return end
	local scale = spec.scale or 1
	local wid, fid, cid = tex(spec.wall or ""), tex(spec.floor or ""), tex(spec.ceil or "")
	if wid ~= "" then
		for _, w in ipairs(wallsF:GetChildren()) do
			if w:IsA("BasePart") and w.Name == "Wall" then
				-- the two BIG faces of a thin wall segment
				local faces = (w.Size.X > w.Size.Z) and { Enum.NormalId.Front, Enum.NormalId.Back } or { Enum.NormalId.Left, Enum.NormalId.Right }
				texturize(w, faces, wid, 10 * scale, spec.wallTint or L.wall)
			end
		end
	end
	local floor = folder:FindFirstChild("Floor")
	if floor and fid ~= "" then texturize(floor, { Enum.NormalId.Top }, fid, 12 * scale, spec.floorTint or L.floor) end
	local ceil = folder:FindFirstChild("Ceiling")
	if ceil and cid ~= "" then texturize(ceil, { Enum.NormalId.Bottom }, cid, 10 * scale, spec.ceilTint or L.ceil) end
end

local function playSound(parent, id, volume, speed)
	if not parent or not id or id == "" then return end
	local s = Instance.new("Sound")
	s.SoundId = id
	s.Volume = volume or 1
	s.PlaybackSpeed = speed or 1
	s.RollOffMaxDistance = 150
	s.Parent = parent
	s:Play()
	Debris:AddItem(s, 5)
end

-- MONSTER VOICES: a looping 3D voice rides on each monster so you can HEAR them coming
local VOICE_FOR = { Hound = "Hound", Wanderer = "Wanderer", Smiler = "Smiler", Partygoer = "Smiler",
	Deathmoth = "Moth", Clump = "Clump", Warden = "Warden", Faceling = "Faceling" }
local VOICE_VOLUME = { Hound = 0.8, Wanderer = 0.9, Smiler = 0.5, Moth = 0.6, Clump = 0.8, Warden = 1, Faceling = 0.5 }

local function attachVoice(e)
	local key = VOICE_FOR[e.type]
	if not key then return end
	local id = snd(key)
	local hb = e.model.PrimaryPart
	if id == "" or not hb then return end
	local v = Instance.new("Sound")
	v.Name = "Voice"
	v.SoundId = id
	v.Looped = true
	v.Volume = VOICE_VOLUME[key] or 0.7
	v.RollOffMode = Enum.RollOffMode.InverseTapered
	v.RollOffMinDistance = 8
	v.RollOffMaxDistance = 85
	v.Parent = hb
	v:Play()
end

local function entitySound(e, id, volume)
	local hb = e.model and e.model.PrimaryPart
	if hb and id and id ~= "" then playSound(hb, id, volume or 1, 1) end
end

local function cellCenter(cx, cz)
	local s = state.level.cell
	return V3((cx - 0.5) * s, 0, (cz - 0.5) * s)
end

local function cellOf(pos)
	local L = state.level
	return math.clamp(math.floor(pos.X / L.cell) + 1, 1, L.w), math.clamp(math.floor(pos.Z / L.cell) + 1, 1, L.h)
end

local function randomPoint(cx, cz)
	return cellCenter(cx, cz) + V3(math.random(-5, 5), 0, math.random(-5, 5))
end

local function flatDist(a, b) return V3(a.X - b.X, 0, a.Z - b.Z).Magnitude end
local function isSafe(cx, cz) return state.safe[cx .. "," .. cz] == true end

local function aliveParts(player)
	local char = player.Character
	local hum = char and char:FindFirstChildOfClass("Humanoid")
	local root = char and char:FindFirstChild("HumanoidRootPart")
	if hum and root and hum.Health > 0 then return char, hum, root end
	return nil
end

local function playerCount() return math.max(1, #Players:GetPlayers()) end
local function playerFactor() return 1 + CFG.PLAYER_SCALING * (playerCount() - 1) end

local function block(name, size, pos, color, mat, parent)
	local p = Instance.new("Part")
	p.Name = name
	p.Anchored = true
	p.Size = size
	p.Position = pos
	p.Color = color
	p.Material = mat
	p.Parent = parent
	return p
end

-- puts text on both sides of a part (used for the exit door + safe room sign)
local function addLabel(part, text, color)
	local labels = {}
	for _, face in ipairs({ Enum.NormalId.Front, Enum.NormalId.Back }) do
		local sg = Instance.new("SurfaceGui")
		sg.Face = face
		sg.SizingMode = Enum.SurfaceGuiSizingMode.PixelsPerStud
		sg.PixelsPerStud = 40
		local tl = Instance.new("TextLabel")
		tl.Size = UDim2.fromScale(1, 1)
		tl.BackgroundTransparency = 1
		tl.TextScaled = true
		tl.Font = Enum.Font.Code
		tl.TextColor3 = color
		tl.Text = text
		tl.Parent = sg
		sg.Parent = part
		table.insert(labels, tl)
	end
	return labels
end

--========================================================================
-- MAZE GENERATION
--========================================================================
local DIRS = {
	{ n = "N", dx = 0,  dz = -1, o = "S" },
	{ n = "S", dx = 0,  dz = 1,  o = "N" },
	{ n = "E", dx = 1,  dz = 0,  o = "W" },
	{ n = "W", dx = -1, dz = 0,  o = "E" },
}

local function generateMaze(w, h, loopChance, rooms, plazas, openness)
	local cells = {}
	for x = 1, w do
		cells[x] = {}
		for z = 1, h do
			cells[x][z] = { N = false, S = false, E = false, W = false, seen = false }
		end
	end
	local function link(x, z, d)
		cells[x][z][d.n] = true
		cells[x + d.dx][z + d.dz][d.o] = true
	end

	-- 1) depth-first search = a perfect maze (every cell reachable)
	local sx, sz = math.random(w), math.random(h)
	cells[sx][sz].seen = true
	local stack = { { sx, sz } }
	while #stack > 0 do
		local cur = stack[#stack]
		local x, z = cur[1], cur[2]
		local options = {}
		for _, d in ipairs(DIRS) do
			local nx, nz = x + d.dx, z + d.dz
			if cells[nx] and cells[nx][nz] and not cells[nx][nz].seen then
				table.insert(options, d)
			end
		end
		if #options == 0 then
			table.remove(stack)
		else
			local d = options[math.random(#options)]
			link(x, z, d)
			local nx, nz = x + d.dx, z + d.dz
			cells[nx][nz].seen = true
			table.insert(stack, { nx, nz })
		end
	end

	-- 2) knock down random walls so there are loops
	for x = 1, w do
		for z = 1, h do
			for _, d in ipairs(DIRS) do
				local nx, nz = x + d.dx, z + d.dz
				if cells[nx] and cells[nx][nz] and not cells[x][z][d.n] and math.random() < loopChance * 0.5 then
					link(x, z, d)
				end
			end
		end
	end

	-- 2b) openness: knock out extra walls so big levels play like open spaces, not winding corridors
	if openness and openness > 0 then
		for x = 1, w do
			for z = 1, h do
				for _, d in ipairs(DIRS) do
					local nx, nz = x + d.dx, z + d.dz
					if cells[nx] and cells[nx][nz] and not cells[x][z][d.n] and math.random() < openness * 0.5 then
						link(x, z, d)
					end
				end
			end
		end
	end

	-- 3) open big halls
	for _ = 1, rooms do
		local rw, rh = math.random(2, 3), math.random(2, 3)
		local rx, rz = math.random(1, w - rw + 1), math.random(1, h - rh + 1)
		for x = rx, rx + rw - 1 do
			for z = rz, rz + rh - 1 do
				if x < rx + rw - 1 then link(x, z, DIRS[3]) end
				if z < rz + rh - 1 then link(x, z, DIRS[2]) end
			end
		end
	end

	-- 4) plazas: fully open square halls (3x3, 5x5 or 7x7 cells) kept free for landmark structures and megastructures
	cells.plazas = {}
	cells.plazaSet = {}
	for _, spec in ipairs(plazas or {}) do
		local r = spec.s or 1
		for _ = 1, 80 do
			local px, pz = math.random(r + 1, math.max(r + 1, w - r)), math.random(r + 1, math.max(r + 1, h - r))
			local free = (px - r >= 1 and px + r <= w and pz - r >= 1 and pz + r <= h)
			for _, q in ipairs(cells.plazas) do
				local gap = q.s + r + 1
				if math.abs(q[1] - px) < gap and math.abs(q[2] - pz) < gap then free = false end
			end
			if free then
				for x = px - r, px + r do
					for z = pz - r, pz + r do
						if x < px + r then link(x, z, DIRS[3]) end
						if z < pz + r then link(x, z, DIRS[2]) end
						cells.plazaSet[x .. "," .. z] = true
					end
				end
				table.insert(cells.plazas, { px, pz, s = r, name = spec.name })
				break
			end
		end
	end
	return cells
end

local function bfs(cells, w, h, sx, sz)
	local dist = {}
	for x = 1, w do dist[x] = {} end
	dist[sx][sz] = 0
	local queue, head = { { sx, sz } }, 1
	while head <= #queue do
		local x, z = queue[head][1], queue[head][2]
		head += 1
		for _, d in ipairs(DIRS) do
			if cells[x][z][d.n] then
				local nx, nz = x + d.dx, z + d.dz
				if dist[nx][nz] == nil then
					dist[nx][nz] = dist[x][z] + 1
					table.insert(queue, { nx, nz })
				end
			end
		end
	end
	return dist
end

-- v4: path-distance maps are shared. Every monster chasing the same player cell reuses one BFS result for a short
-- while, so path-finding cost no longer grows with (monsters x map size) on the big maps.
local function getDist(tx, tz)
	local key = tx * 4096 + tz
	local now = os.clock()
	local c = state.bfsCache[key]
	if c and c.token == state.token and now - c.t < CFG.PATH_CACHE_TIME then return c.dist end
	local L = state.level
	local dist = bfs(state.cells, L.w, L.h, tx, tz)
	state.bfsCache[key] = { t = now, token = state.token, dist = dist }
	return dist
end

local function nextStep(fx, fz, tx, tz)
	local dist = getDist(tx, tz)
	local best, bx, bz = math.huge, nil, nil
	for _, d in ipairs(DIRS) do
		if state.cells[fx][fz][d.n] then
			local nx, nz = fx + d.dx, fz + d.dz
			local v = dist[nx][nz]
			if v and v < best then best, bx, bz = v, nx, nz end
		end
	end
	return bx, bz
end

--========================================================================
-- DECORATIONS (props make each level look different)
--========================================================================
-- block rotated around the prop's centre (dx, dz are offsets in the prop's own frame)
local function rblock(name, size, p, a, dx, dy, dz, color, mat, parent)
	local off = CFrame.Angles(0, a, 0) * V3(dx, 0, dz)
	local part = block(name, size, V3(p.X + off.X, dy, p.Z + off.Z), color, mat, parent)
	part.CFrame = CFrame.new(p.X + off.X, dy, p.Z + off.Z) * CFrame.Angles(0, a, 0)
	return part
end
local function glow(part, color, range, brightness)
	local l = Instance.new("PointLight")
	l.Color = color
	l.Range = range
	l.Brightness = brightness
	l.Parent = part
	return l
end
local function noCollide(part)
	part.CanCollide = false
	return part
end

local givePickup -- defined later (vending machines hand out Almond Water)

local function addProp(kind, p, L, parent)
	local HT = L.height
	if kind == "pillar" then
		block("Pillar", V3(3, HT, 3), V3(p.X, HT / 2, p.Z), L.wall:Lerp(C(255, 255, 255), 0.12), L.wallMat, parent)

	elseif kind == "crate" then
		local s = math.random(30, 45) / 10
		local a = math.random() * 6.28
		local b = block("Crate", V3(s, s, s), V3(p.X, s / 2, p.Z), C(125, 88, 52), Enum.Material.WoodPlanks, parent)
		b.CFrame = CFrame.new(p.X, s / 2, p.Z) * CFrame.Angles(0, a, 0)
		if math.random() < 0.45 then
			local t = s * 0.7
			local b2 = block("Crate", V3(t, t, t), V3(p.X, s + t / 2, p.Z), C(110, 78, 46), Enum.Material.WoodPlanks, parent)
			b2.CFrame = CFrame.new(p.X, s + t / 2, p.Z) * CFrame.Angles(0, a + 0.4, 0)
		end

	elseif kind == "table" then
		block("TableTop", V3(6, 0.4, 3.5), V3(p.X, 3, p.Z), C(110, 80, 55), Enum.Material.WoodPlanks, parent)
		block("TableLeg", V3(0.5, 2.8, 3), V3(p.X - 2.5, 1.4, p.Z), C(90, 65, 45), Enum.Material.Wood, parent)
		block("TableLeg", V3(0.5, 2.8, 3), V3(p.X + 2.5, 1.4, p.Z), C(90, 65, 45), Enum.Material.Wood, parent)

	elseif kind == "bed" then
		block("BedBase", V3(6, 1.6, 9), V3(p.X, 0.8, p.Z), C(60, 40, 35), Enum.Material.Wood, parent)
		block("Blanket", V3(6.2, 0.7, 5.5), V3(p.X, 1.9, p.Z + 1.6), C(120, 25, 30), Enum.Material.Fabric, parent)
		block("Pillow", V3(3.4, 0.7, 1.6), V3(p.X, 1.95, p.Z - 3), C(225, 220, 210), Enum.Material.Fabric, parent)
		block("Headboard", V3(6, 3.6, 0.6), V3(p.X, 1.8, p.Z - 4.5), C(50, 32, 26), Enum.Material.Wood, parent)

	elseif kind == "crystal" then
		for _ = 1, 3 do
			local h = math.random(50, 100) / 10
			local pos = V3(p.X + math.random(-2, 2), h / 2, p.Z + math.random(-2, 2))
			local cr = block("Crystal", V3(1.2, h, 1.2), pos, C(170, 220, 255), Enum.Material.Ice, parent)
			cr.CFrame = CFrame.new(pos) * CFrame.Angles(
				math.rad(math.random(-15, 15)), math.rad(math.random(0, 90)), math.rad(math.random(-15, 15)))
			cr.Transparency = 0.2
			cr.CanCollide = false
		end

	elseif kind == "tree" then
		block("Trunk", V3(1.4, 9, 1.4), V3(p.X, 4.5, p.Z), C(90, 60, 35), Enum.Material.Wood, parent)
		local leaves = block("Leaves", V3(9, 9, 9), V3(p.X, 11.5, p.Z), C(35, 95, 45), Enum.Material.LeafyGrass, parent)
		leaves.Shape = Enum.PartType.Ball
		leaves.CanCollide = false

	elseif kind == "barrel" then
		local br = block("Barrel", V3(4, 3, 3), V3(p.X, 2, p.Z), C(160, 50, 35), Enum.Material.CorrodedMetal, parent)
		br.Shape = Enum.PartType.Cylinder
		br.CFrame = CFrame.new(p.X, 2, p.Z) * CFrame.Angles(0, 0, math.rad(90))

	elseif kind == "machine" then
		block("Machine", V3(4, 5, 3), V3(p.X, 2.5, p.Z), C(45, 50, 55), Enum.Material.Metal, parent)
		local panel = block("MachinePanel", V3(3, 1, 0.2), V3(p.X, 3.2, p.Z - 1.55), C(60, 255, 120), Enum.Material.Neon, parent)
		panel.CanCollide = false
		local mp = block("MachinePipe", V3(0.6, math.max(2, HT - 6), 0.6), V3(p.X + 1.2, 5 + math.max(2, HT - 6) / 2, p.Z), C(80, 70, 60), Enum.Material.Metal, parent)
		mp.CanCollide = false

	elseif kind == "cubicle" then
		local cc = C(120, 125, 135)
		block("CubicleBack", V3(6, 4.5, 0.3), V3(p.X, 2.25, p.Z - 3), cc, Enum.Material.Fabric, parent)
		block("CubicleSide", V3(0.3, 4.5, 6), V3(p.X - 3, 2.25, p.Z), cc, Enum.Material.Fabric, parent)
		block("CubicleSide", V3(0.3, 4.5, 6), V3(p.X + 3, 2.25, p.Z), cc, Enum.Material.Fabric, parent)
		block("CubicleDesk", V3(5, 0.3, 2), V3(p.X, 3, p.Z - 2), C(150, 140, 120), Enum.Material.Wood, parent)
		local mon = block("Monitor", V3(1.8, 1.2, 0.2), V3(p.X, 4, p.Z - 2.6), C(15, 15, 18), Enum.Material.SmoothPlastic, parent)
		mon.CanCollide = false

	elseif kind == "rock" then
		local rs = math.random(30, 70) / 10
		local rk = block("Rock", V3(rs, rs * 0.8, rs), V3(p.X, rs * 0.4, p.Z), C(95, 90, 85), Enum.Material.Rock, parent)
		rk.CFrame = CFrame.new(p.X, rs * 0.4, p.Z) * CFrame.Angles(
			math.rad(math.random(-15, 15)), math.rad(math.random(0, 90)), math.rad(math.random(-15, 15)))

	elseif kind == "wheat" then
		for _ = 1, 7 do
			local st = block("Wheat", V3(0.35, 4.5, 0.35), V3(p.X + math.random(-4, 4), 2.25, p.Z + math.random(-4, 4)),
				C(214, 180, 80), Enum.Material.Grass, parent)
			st.CanCollide = false
			st.CanQuery = false
		end

	elseif kind == "car" then
		local cols = { C(150, 40, 40), C(40, 70, 140), C(200, 200, 205), C(60, 60, 65) }
		local col = cols[math.random(#cols)]
		block("CarBody", V3(6, 1.6, 3), V3(p.X, 1.4, p.Z), col, Enum.Material.Metal, parent)
		block("CarCabin", V3(3, 1.4, 2.6), V3(p.X - 0.3, 2.9, p.Z), col, Enum.Material.Metal, parent)
		for _, wx in ipairs({ -2, 2 }) do
			for _, wz in ipairs({ -1.5, 1.5 }) do
				local w = block("Wheel", V3(0.6, 1.4, 1.4), V3(p.X + wx, 0.7, p.Z + wz), C(20, 20, 20), Enum.Material.SmoothPlastic, parent)
				w.Shape = Enum.PartType.Cylinder
				w.CFrame = CFrame.new(p.X + wx, 0.7, p.Z + wz) * CFrame.Angles(0, math.rad(90), 0)
				w.CanCollide = false
			end
		end

	elseif kind == "sign" then
		local cols = { C(255, 60, 160), C(60, 220, 255), C(255, 200, 60) }
		local col = cols[math.random(#cols)]
		local pole = block("SignPole", V3(0.4, 7, 0.4), V3(p.X, 3.5, p.Z), C(30, 30, 35), Enum.Material.Metal, parent)
		pole.CanCollide = false
		local neon = block("NeonSign", V3(4, 1.6, 0.3), V3(p.X, 7.6, p.Z), col, Enum.Material.Neon, parent)
		neon.CanCollide = false
		local sl = Instance.new("PointLight")
		sl.Color = col
		sl.Range = 22
		sl.Brightness = 1.2
		sl.Parent = neon

	elseif kind == "balloons" then
		block("BalloonWeight", V3(0.8, 0.5, 0.8), V3(p.X, 0.25, p.Z), C(60, 60, 60), Enum.Material.Metal, parent)
		local bcols = { C(255, 80, 120), C(80, 200, 255), C(255, 220, 70), C(120, 255, 140) }
		for i = 1, 4 do
			local bx, bz = p.X + math.random(-1, 1), p.Z + math.random(-1, 1)
			local by = math.random(70, 100) / 10
			local str = block("BalloonString", V3(0.05, by, 0.05), V3(bx, by / 2, bz), C(230, 230, 230), Enum.Material.SmoothPlastic, parent)
			str.CanCollide = false
			local ball = block("Balloon", V3(2.2, 2.6, 2.2), V3(bx, by + 1.3, bz), bcols[i], Enum.Material.SmoothPlastic, parent)
			ball.Shape = Enum.PartType.Ball
			ball.CanCollide = false
		end

	elseif kind == "partytable" then
		block("PartyTable", V3(6, 3, 3.5), V3(p.X, 1.5, p.Z), C(250, 120, 170), Enum.Material.Fabric, parent)
		local cake = block("Cake", V3(1.1, 2.2, 2.2), V3(p.X, 3.6, p.Z), C(255, 240, 250), Enum.Material.SmoothPlastic, parent)
		cake.Shape = Enum.PartType.Cylinder
		cake.CFrame = CFrame.new(p.X, 3.6, p.Z) * CFrame.Angles(0, 0, math.rad(90))
		local candle = block("Candle", V3(0.2, 0.7, 0.2), V3(p.X, 4.5, p.Z), C(255, 210, 80), Enum.Material.Neon, parent)
		candle.CanCollide = false

	elseif kind == "exit_sign" then
		local sign = noCollide(block("ExitSign", V3(3.4, 1.2, 0.4), V3(p.X, HT - 1.6, p.Z), C(12, 30, 16), Enum.Material.SmoothPlastic, parent))
		addLabel(sign, "EXIT", C(70, 255, 110))
		noCollide(block("ExitRod", V3(0.2, 1.2, 0.2), V3(p.X, HT - 0.6, p.Z), C(30, 30, 30), Enum.Material.Metal, parent))
		glow(sign, C(70, 255, 110), 16, 0.7)

	elseif kind == "vending" then -- Almond Water machine: one drink each
		local a = math.random(0, 3) * math.pi / 2
		local body = rblock("Vending", V3(3.4, 6.2, 2.6), p, a, 0, 3.1, 0, C(38, 44, 62), Enum.Material.Metal, parent)
		local front = rblock("VendFront", V3(2.8, 4.4, 0.12), p, a, 0, 3.5, -1.36, C(120, 190, 255), Enum.Material.Neon, parent)
		front.Transparency = 0.25
		front.CanCollide = false
		addLabel(front, "ALMOND WATER", C(10, 30, 60))
		glow(front, C(120, 190, 255), 18, 0.9)
		local prompt = Instance.new("ProximityPrompt")
		prompt.ActionText = "Take Almond Water"
		prompt.ObjectText = "Vending machine"
		prompt.HoldDuration = 0.6
		prompt.MaxActivationDistance = 9
		prompt.RequiresLineOfSight = false
		prompt.Parent = body
		local used = false
		prompt.Triggered:Connect(function(plr)
			if used then return end
			if givePickup(plr, "Water") then
				used = true
				prompt.Enabled = false
				front.Transparency = 0.85
			end
		end)

	elseif kind == "cooler" then
		block("CoolerBase", V3(1.5, 3.2, 1.5), V3(p.X, 1.6, p.Z), C(225, 228, 232), Enum.Material.SmoothPlastic, parent)
		local jug = block("CoolerJug", V3(1.2, 1.7, 1.2), V3(p.X, 4.05, p.Z), C(150, 200, 255), Enum.Material.Glass, parent)
		jug.Transparency = 0.35

	elseif kind == "chair" then
		local a = math.random() * 6.28
		local fabric, metal = C(50, 52, 58), C(25, 25, 28)
		rblock("ChairSeat", V3(2, 0.35, 2), p, a, 0, 1.9, 0, fabric, Enum.Material.Fabric, parent)
		rblock("ChairBack", V3(2, 2.2, 0.3), p, a, 0, 3.1, 0.9, fabric, Enum.Material.Fabric, parent)
		rblock("ChairPole", V3(0.3, 1.6, 0.3), p, a, 0, 1.0, 0, metal, Enum.Material.Metal, parent)
		rblock("ChairBase", V3(2.2, 0.2, 2.2), p, a, 0, 0.15, 0, metal, Enum.Material.Metal, parent)

	elseif kind == "cone" then
		local o, w = C(255, 110, 20), C(240, 240, 240)
		block("ConeBase", V3(1.6, 0.15, 1.6), V3(p.X, 0.08, p.Z), C(40, 40, 40), Enum.Material.SmoothPlastic, parent)
		block("ConeLow", V3(1.1, 0.8, 1.1), V3(p.X, 0.55, p.Z), o, Enum.Material.SmoothPlastic, parent)
		block("ConeMid", V3(0.8, 0.7, 0.8), V3(p.X, 1.3, p.Z), w, Enum.Material.SmoothPlastic, parent)
		block("ConeTop", V3(0.5, 0.7, 0.5), V3(p.X, 2.0, p.Z), o, Enum.Material.SmoothPlastic, parent)

	elseif kind == "wetfloor" then
		local a = math.random(0, 3) * math.pi / 2
		for _, sd in ipairs({ -1, 1 }) do
			local off = CFrame.Angles(0, a, 0) * V3(0, 0, sd * 0.45)
			local panel = block("WetFloorSign", V3(1.9, 2.7, 0.12), V3(p.X + off.X, 1.35, p.Z + off.Z), C(255, 214, 30), Enum.Material.SmoothPlastic, parent)
			panel.CFrame = CFrame.new(p.X + off.X, 1.35, p.Z + off.Z) * CFrame.Angles(0, a, 0) * CFrame.Angles(sd * 0.2, 0, 0)
			addLabel(panel, "CAUTION\nWET FLOOR", C(30, 30, 30))
		end

	elseif kind == "plant" then
		block("PlantPot", V3(1.7, 1.5, 1.7), V3(p.X, 0.75, p.Z), C(150, 85, 60), Enum.Material.Concrete, parent)
		local leaf = block("PlantLeaves", V3(2.8, 2.8, 2.8), V3(p.X, 2.9, p.Z), C(45, 105, 55), Enum.Material.Grass, parent)
		leaf.Shape = Enum.PartType.Ball
		leaf.CanCollide = false

	elseif kind == "cabinet" then
		local a = math.random(0, 3) * math.pi / 2
		rblock("Cabinet", V3(1.9, 4.2, 2.3), p, a, 0, 2.1, 0, C(120, 125, 130), Enum.Material.Metal, parent)
		for i = 1, 3 do
			noCollide(rblock("CabinetDrawer", V3(1.6, 0.9, 0.08), p, a, 0, 0.85 + (i - 1) * 1.2, -1.2, C(95, 100, 105), Enum.Material.Metal, parent))
		end

	elseif kind == "desk" then
		local a = math.random(0, 3) * math.pi / 2
		rblock("DeskTop", V3(6, 0.3, 2.8), p, a, 0, 2.7, 0, C(130, 120, 105), Enum.Material.Wood, parent)
		rblock("DeskSide", V3(0.4, 2.55, 2.6), p, a, -2.8, 1.3, 0, C(105, 98, 88), Enum.Material.Wood, parent)
		rblock("DeskSide", V3(0.4, 2.55, 2.6), p, a, 2.8, 1.3, 0, C(105, 98, 88), Enum.Material.Wood, parent)
		rblock("Monitor", V3(1.9, 1.4, 0.2), p, a, -0.8, 3.7, 0.5, C(20, 20, 22), Enum.Material.Plastic, parent)
		local scr = noCollide(rblock("MonitorScreen", V3(1.65, 1.15, 0.05), p, a, -0.8, 3.7, 0.38, C(40, 70, 110), Enum.Material.Neon, parent))
		scr.Transparency = 0.45
		noCollide(rblock("Keyboard", V3(1.5, 0.12, 0.6), p, a, -0.8, 2.9, -0.4, C(35, 35, 38), Enum.Material.Plastic, parent))
		local cp = CFrame.Angles(0, a, 0) * V3(-0.8, 0, -2.6)
		addProp("chair", V3(p.X + cp.X, 0, p.Z + cp.Z), L, parent)

	elseif kind == "bench" then
		local a = math.random(0, 3) * math.pi / 2
		rblock("BenchSeat", V3(6, 0.4, 1.8), p, a, 0, 1.7, 0, C(120, 85, 55), Enum.Material.WoodPlanks, parent)
		rblock("BenchBack", V3(6, 1.6, 0.3), p, a, 0, 2.9, 0.8, C(110, 78, 50), Enum.Material.WoodPlanks, parent)
		rblock("BenchLeg", V3(0.4, 1.6, 1.6), p, a, -2.6, 0.8, 0, C(40, 40, 42), Enum.Material.Metal, parent)
		rblock("BenchLeg", V3(0.4, 1.6, 1.6), p, a, 2.6, 0.8, 0, C(40, 40, 42), Enum.Material.Metal, parent)

	elseif kind == "shelf" then -- warehouse shelving
		local a = math.random(0, 1) * math.pi / 2
		for _, sx in ipairs({ -3, 3 }) do
			for _, sz in ipairs({ -1.2, 1.2 }) do
				rblock("ShelfPost", V3(0.3, 9, 0.3), p, a, sx, 4.5, sz, C(225, 120, 25), Enum.Material.Metal, parent)
			end
		end
		for _, y in ipairs({ 1.5, 4.5, 7.5 }) do
			rblock("ShelfBoard", V3(6.4, 0.25, 2.8), p, a, 0, y, 0, C(150, 155, 160), Enum.Material.Metal, parent)
			for k = 1, math.random(1, 3) do
				local bs = math.random(12, 20) / 10
				rblock("Box", V3(bs * 1.4, bs, bs * 1.1), p, a, -2.3 + (k - 1) * 2.2, y + 0.12 + bs / 2, 0, C(170, 135, 90), Enum.Material.Wood, parent)
			end
		end

	elseif kind == "pallet" then
		local a = math.random() * 6.28
		for i = 0, math.random(1, 3) do
			rblock("Pallet", V3(4.2, 0.5, 4.2), p, a + i * 0.15, 0, 0.25 + i * 0.5, 0, C(150, 110, 70), Enum.Material.WoodPlanks, parent)
		end

	elseif kind == "breaker" then
		local a = math.random(0, 3) * math.pi / 2
		rblock("BreakerBox", V3(5, 7, 1.2), p, a, 0, 3.5, 0, C(70, 82, 74), Enum.Material.Metal, parent)
		local plate = noCollide(rblock("BreakerWarn", V3(2.8, 1, 0.08), p, a, 0, 5.8, -0.64, C(255, 205, 30), Enum.Material.SmoothPlastic, parent))
		addLabel(plate, "HIGH VOLTAGE", C(30, 20, 20))
		for i = 1, 6 do
			local col = (math.random() < 0.5) and C(80, 255, 90) or C(255, 60, 50)
			noCollide(rblock("BreakerLamp", V3(0.4, 0.4, 0.1), p, a, -1.8 + (i - 1) * 0.72, 4.3, -0.64, col, Enum.Material.Neon, parent))
		end

	elseif kind == "cables" then -- loose wires hanging from the ceiling
		for _ = 1, 5 do
			local len = math.random(30, 80) / 10
			noCollide(block("Cable", V3(0.18, len, 0.18), V3(p.X + math.random(-20, 20) / 10, HT - len / 2, p.Z + math.random(-20, 20) / 10), C(20, 20, 22), Enum.Material.Plastic, parent))
		end

	elseif kind == "steamvent" then
		local a = math.random(0, 3) * math.pi / 2
		rblock("VentPipe", V3(1.1, 3, 1.1), p, a, 0, 1.5, 0, C(110, 100, 92), Enum.Material.CorrodedMetal, parent)
		local nozzle = rblock("VentNozzle", V3(1.6, 0.5, 1.6), p, a, 0, 3.2, 0, C(70, 65, 60), Enum.Material.Metal, parent)
		local smoke = Instance.new("Smoke")
		smoke.Color = C(235, 235, 235)
		smoke.Opacity = 0.35
		smoke.Size = 3
		smoke.RiseVelocity = 5
		smoke.Parent = nozzle

	elseif kind == "chandelier" then
		noCollide(block("ChandStem", V3(0.3, 2.4, 0.3), V3(p.X, HT - 1.2, p.Z), C(40, 32, 20), Enum.Material.Metal, parent))
		local ring = noCollide(block("ChandRing", V3(4.2, 0.3, 4.2), V3(p.X, HT - 2.7, p.Z), C(200, 165, 70), Enum.Material.Metal, parent))
		for i = 1, 6 do
			local ang = i / 6 * 6.28
			local bulb = noCollide(block("ChandBulb", V3(0.7, 0.7, 0.7), V3(p.X + math.cos(ang) * 1.9, HT - 3.1, p.Z + math.sin(ang) * 1.9), C(255, 225, 160), Enum.Material.Neon, parent))
			bulb.Shape = Enum.PartType.Ball
		end
		glow(ring, C(255, 220, 150), 32, 1.1)

	elseif kind == "reception" then
		local a = math.random(0, 3) * math.pi / 2
		rblock("ReceptionDesk", V3(9, 3.6, 2.6), p, a, 0, 1.8, 0, C(70, 45, 32), Enum.Material.Wood, parent)
		rblock("ReceptionTop", V3(9.4, 0.3, 3), p, a, 0, 3.75, 0, C(225, 220, 210), Enum.Material.Marble, parent)
		local tent = noCollide(rblock("ReceptionSign", V3(2.8, 0.8, 0.1), p, a, 0, 4.3, 0.6, C(25, 20, 15), Enum.Material.SmoothPlastic, parent))
		addLabel(tent, "RECEPTION", C(230, 190, 90))
		noCollide(rblock("ReceptionBell", V3(0.6, 0.4, 0.6), p, a, 2, 4.1, 0, C(220, 180, 60), Enum.Material.Metal, parent))

	elseif kind == "doorframe" then -- a door frame in the middle of a room. No door. Nothing behind it.
		local a = math.random(0, 3) * math.pi / 2
		local c0 = C(205, 200, 188)
		rblock("FramePost", V3(0.6, 9, 0.6), p, a, -2.6, 4.5, 0, c0, Enum.Material.Wood, parent)
		rblock("FramePost", V3(0.6, 9, 0.6), p, a, 2.6, 4.5, 0, c0, Enum.Material.Wood, parent)
		rblock("FrameTop", V3(5.8, 0.7, 0.6), p, a, 0, 9, 0, c0, Enum.Material.Wood, parent)

	elseif kind == "elevator" then -- the doors never open
		local a = math.random(0, 3) * math.pi / 2
		rblock("ElevatorFrame", V3(7.4, 9.6, 1.2), p, a, 0, 4.8, 0, C(95, 98, 102), Enum.Material.Metal, parent)
		for _, dx in ipairs({ -1.55, 1.55 }) do
			noCollide(rblock("ElevatorDoor", V3(2.9, 8.4, 0.2), p, a, dx, 4.2, -0.7, C(175, 180, 185), Enum.Material.Metal, parent))
		end
		local ind = noCollide(rblock("ElevatorIndicator", V3(2, 0.8, 0.12), p, a, 0, 9.0, -0.66, C(10, 10, 12), Enum.Material.SmoothPlastic, parent))
		addLabel(ind, tostring(math.random(2, 19)), C(255, 60, 50))
		noCollide(rblock("ElevatorButton", V3(0.5, 0.9, 0.12), p, a, 3.35, 4, -0.66, C(255, 90, 60), Enum.Material.Neon, parent))

	elseif kind == "clock" then -- stopped at 3:00
		local a = math.random(0, 3) * math.pi / 2
		rblock("ClockCase", V3(2, 7.5, 1.4), p, a, 0, 3.75, 0, C(70, 44, 28), Enum.Material.Wood, parent)
		local face = noCollide(rblock("ClockFace", V3(1.4, 1.4, 0.08), p, a, 0, 5.8, -0.74, C(235, 230, 215), Enum.Material.SmoothPlastic, parent))
		addLabel(face, "3:00", C(30, 25, 20))

	elseif kind == "lamp" then
		block("LampPole", V3(0.22, 5, 0.22), V3(p.X, 2.5, p.Z), C(40, 36, 30), Enum.Material.Metal, parent)
		block("LampBase", V3(1.2, 0.2, 1.2), V3(p.X, 0.1, p.Z), C(40, 36, 30), Enum.Material.Metal, parent)
		local shade = noCollide(block("LampShade", V3(1.8, 1.5, 1.8), V3(p.X, 5.4, p.Z), C(255, 214, 150), Enum.Material.Neon, parent))
		shade.Transparency = 0.35
		glow(shade, C(255, 205, 140), 26, 1)

	elseif kind == "sofa" then
		local a = math.random(0, 3) * math.pi / 2
		local f = C(110, 70, 50)
		rblock("SofaBase", V3(7, 1.5, 3), p, a, 0, 0.9, 0, f, Enum.Material.Fabric, parent)
		rblock("SofaBack", V3(7, 2.4, 0.9), p, a, 0, 2.5, 1.2, f, Enum.Material.Fabric, parent)
		rblock("SofaArm", V3(0.9, 2.2, 3), p, a, -3.45, 1.7, 0, f, Enum.Material.Fabric, parent)
		rblock("SofaArm", V3(0.9, 2.2, 3), p, a, 3.45, 1.7, 0, f, Enum.Material.Fabric, parent)

	elseif kind == "tv" then -- always on, always static
		local a = math.random(0, 3) * math.pi / 2
		rblock("TvStand", V3(3.6, 1.6, 2.6), p, a, 0, 0.8, 0, C(70, 52, 40), Enum.Material.Wood, parent)
		rblock("TvBody", V3(3.2, 2.6, 2.4), p, a, 0, 2.9, 0, C(40, 38, 36), Enum.Material.Plastic, parent)
		local scr = noCollide(rblock("TvScreen", V3(2.5, 1.9, 0.08), p, a, 0, 2.95, -1.22, C(170, 200, 215), Enum.Material.Neon, parent))
		scr.Transparency = 0.3
		addLabel(scr, "NO SIGNAL", C(40, 50, 60))
		glow(scr, C(170, 200, 215), 18, 0.6)

	elseif kind == "streetlight" then
		local ph = math.min(13, HT - 1)
		block("StreetPole", V3(0.5, ph, 0.5), V3(p.X, ph / 2, p.Z), C(45, 48, 50), Enum.Material.Metal, parent)
		block("StreetArm", V3(3, 0.4, 0.4), V3(p.X + 1.5, ph, p.Z), C(45, 48, 50), Enum.Material.Metal, parent)
		local head = noCollide(block("StreetHead", V3(1.6, 0.5, 1.1), V3(p.X + 2.8, ph - 0.3, p.Z), C(255, 200, 120), Enum.Material.Neon, parent))
		glow(head, C(255, 200, 120), 48, 1.6)

	elseif kind == "fence" then
		local a = math.random(0, 1) * math.pi / 2
		for i = -2, 2 do
			rblock("FencePicket", V3(0.45, 4, 0.2), p, a, i * 1.4, 2, 0, C(225, 220, 208), Enum.Material.Wood, parent)
		end
		rblock("FenceRail", V3(7, 0.3, 0.25), p, a, 0, 1.2, 0.2, C(205, 200, 188), Enum.Material.Wood, parent)
		rblock("FenceRail", V3(7, 0.3, 0.25), p, a, 0, 3.2, 0.2, C(205, 200, 188), Enum.Material.Wood, parent)

	elseif kind == "mailbox" then
		block("MailPost", V3(0.3, 3.2, 0.3), V3(p.X, 1.6, p.Z), C(90, 70, 50), Enum.Material.Wood, parent)
		block("MailBox", V3(0.9, 0.9, 1.6), V3(p.X, 3.5, p.Z), C(30, 60, 120), Enum.Material.Metal, parent)

	elseif kind == "house" then -- a suburban house front with lights on and nobody home
		local wallC = ({ C(205, 190, 160), C(170, 190, 175), C(190, 170, 160), C(200, 200, 205) })[math.random(4)]
		local a = math.random(0, 3) * math.pi / 2
		rblock("HouseBody", V3(7.5, 7, 5.5), p, a, 0, 3.5, 0, wallC, Enum.Material.Concrete, parent)
		rblock("HouseRoof", V3(8.4, 0.7, 6.4), p, a, 0, 7.35, 0, C(70, 55, 50), Enum.Material.Slate, parent)
		noCollide(rblock("HouseDoor", V3(1.8, 4, 0.15), p, a, -1.6, 2, -2.78, C(90, 55, 40), Enum.Material.Wood, parent))
		local win = noCollide(rblock("HouseWindow", V3(2.2, 2.2, 0.15), p, a, 1.8, 4.2, -2.78, C(255, 215, 140), Enum.Material.Neon, parent))
		win.Transparency = (math.random() < 0.5) and 0.2 or 0.7

	elseif kind == "stalagmite" then
		local g = C(95, 90, 88)
		block("StalagmiteA", V3(2.8, 2.2, 2.8), V3(p.X, 1.1, p.Z), g, Enum.Material.Slate, parent)
		block("StalagmiteB", V3(1.9, 2.4, 1.9), V3(p.X, 3.3, p.Z), g, Enum.Material.Slate, parent)
		block("StalagmiteC", V3(1, 2.4, 1), V3(p.X, 5.6, p.Z), g, Enum.Material.Slate, parent)

	elseif kind == "lifeguard" then
		local a = math.random(0, 3) * math.pi / 2
		for _, sx in ipairs({ -1, 1 }) do
			for _, sz in ipairs({ -1, 1 }) do
				rblock("GuardLeg", V3(0.4, 6.5, 0.4), p, a, sx * 1.1, 3.25, sz * 1.1, C(235, 235, 235), Enum.Material.Metal, parent)
			end
		end
		rblock("GuardSeat", V3(2.8, 0.4, 2.8), p, a, 0, 6.5, 0, C(215, 50, 50), Enum.Material.SmoothPlastic, parent)
		rblock("GuardBack", V3(2.8, 2.2, 0.3), p, a, 0, 7.7, 1.3, C(215, 50, 50), Enum.Material.SmoothPlastic, parent)

	elseif kind == "poolladder" then
		local a = math.random(0, 3) * math.pi / 2
		for _, sx in ipairs({ -0.5, 0.5 }) do
			rblock("LadderRail", V3(0.15, 4.5, 0.15), p, a, sx, 2.25, 0, C(215, 220, 225), Enum.Material.Metal, parent)
		end
		for i = 1, 4 do
			rblock("LadderRung", V3(1.1, 0.12, 0.12), p, a, 0, 0.6 + i * 0.8, 0, C(215, 220, 225), Enum.Material.Metal, parent)
		end

	elseif kind == "diveboard" then
		local a = math.random(0, 3) * math.pi / 2
		rblock("BoardBase", V3(2.2, 1.6, 2.2), p, a, 0, 0.8, 0, C(230, 230, 232), Enum.Material.Concrete, parent)
		rblock("Board", V3(1.8, 0.3, 7), p, a, 0, 1.7, 3, C(80, 160, 215), Enum.Material.SmoothPlastic, parent)

	elseif kind == "balloon" then
		local cols = { C(255, 70, 90), C(255, 210, 60), C(90, 200, 255), C(120, 255, 140), C(220, 120, 255) }
		for _ = 1, math.random(2, 4) do
			local bx, bz = p.X + math.random(-15, 15) / 10, p.Z + math.random(-15, 15) / 10
			local h = math.random(35, 60) / 10
			noCollide(block("BalloonString", V3(0.05, h, 0.05), V3(bx, h / 2, bz), C(230, 230, 230), Enum.Material.SmoothPlastic, parent))
			local b = noCollide(block("Balloon", V3(1.9, 2.3, 1.9), V3(bx, h + 1.1, bz), cols[math.random(#cols)], Enum.Material.SmoothPlastic, parent))
			b.Shape = Enum.PartType.Ball
		end

	elseif kind == "banner" then
		local bn = noCollide(block("Banner", V3(9, 2, 0.15), V3(p.X, HT - 3, p.Z), C(255, 90, 140), Enum.Material.Fabric, parent))
		addLabel(bn, "HAPPY BIRTHDAY", C(255, 255, 255))

	elseif kind == "window" then -- a tall glowing window standing in the room. It never opens. Do not try.
		block("WindowFrame", V3(5.4, 8.4, 0.5), V3(p.X, 4.2, p.Z), C(70, 60, 55), Enum.Material.Wood, parent)
		local glass = block("WindowGlass", V3(4.6, 7.6, 0.3), V3(p.X, 4.2, p.Z - 0.2), C(150, 190, 255), Enum.Material.Neon, parent)
		glass.Transparency = 0.25
		glass.CanCollide = false
		block("WindowBar", V3(4.6, 0.3, 0.45), V3(p.X, 4.2, p.Z - 0.25), C(70, 60, 55), Enum.Material.Wood, parent).CanCollide = false
		block("WindowBar", V3(0.3, 7.6, 0.45), V3(p.X, 4.2, p.Z - 0.25), C(70, 60, 55), Enum.Material.Wood, parent).CanCollide = false
		local wl = Instance.new("PointLight")
		wl.Color = C(160, 200, 255)
		wl.Range = 16
		wl.Brightness = 0.9
		wl.Parent = glass

	elseif kind == "pipe" then
		local pp = block("Pipe", V3(L.cell, 1, 1), V3(p.X, HT - 1.5, p.Z), C(110, 70, 50), Enum.Material.Metal, parent)
		pp.Shape = Enum.PartType.Cylinder
		pp.CanCollide = false
		pp.CFrame = CFrame.new(p.X, HT - 1.5, p.Z) * CFrame.Angles(0, (math.random() < 0.5) and 0 or math.rad(90), 0)
	end
end

--========================================================================
-- OBJECTIVE / DOOR STATE
--========================================================================
local function refreshObjective()
	local unlocked = state.inserted >= state.need
	if state.door then
		local col = unlocked and C(60, 255, 120) or C(255, 60, 60)
		state.door.Color = col
		local light = state.door:FindFirstChildOfClass("PointLight")
		if light then light.Color = col end
		for _, tl in ipairs(state.doorLabels) do
			tl.Text = unlocked and "EXIT" or ("KEYS " .. state.inserted .. "/" .. state.need)
		end
	end
	if state.prompt then
		state.prompt.ActionText = unlocked and "Open exit" or "Insert keycards"
		state.prompt.HoldDuration = unlocked and 1.5 or 0.2
	end
	workspace:SetAttribute("Objective", unlocked
		and "Exit unlocked! Reach the GREEN door"
		or ("Find keycards, put them in the red door (" .. state.inserted .. "/" .. state.need .. ")"))
end

--========================================================================
-- GUNS
--========================================================================
local function makeGunTool(gunName)
	local g = GUNS[gunName]
	local tool = Instance.new("Tool")
	tool.Name = gunName
	tool.RequiresHandle = true
	tool.CanBeDropped = false
	tool.ToolTip = gunName

	local handle = Instance.new("Part")
	handle.Name = "Handle"
	handle.Size = g.size
	handle.Color = g.color
	handle.Material = Enum.Material.Metal
	handle.CanCollide = false
	handle.Parent = tool

	local muzzle = Instance.new("Attachment")
	muzzle.Name = "Muzzle"
	muzzle.Position = V3(0, 0.1, -g.size.Z / 2)
	muzzle.Parent = handle

	local flash = Instance.new("PointLight")
	flash.Name = "Flash"
	flash.Color = C(255, 200, 100)
	flash.Range = 14
	flash.Brightness = 4
	flash.Enabled = false
	flash.Parent = muzzle

	tool:SetAttribute("IsGun", true)
	tool:SetAttribute("Mag", g.mag)
	tool:SetAttribute("MagSize", g.mag)
	tool:SetAttribute("FireRate", g.fireRate)
	tool:SetAttribute("Auto", g.auto)
	tool:SetAttribute("Recoil", g.recoil)
	tool:SetAttribute("Reloading", false)
	return tool
end

local function giveGun(player, gunName, equip)
	local data = playerData[player]
	if not data then return end
	data.guns[gunName] = true
	local backpack = player:FindFirstChildOfClass("Backpack")
	if not backpack then return end
	local tool = makeGunTool(gunName)
	tool.Parent = backpack
	if equip then
		local _, hum = aliveParts(player)
		if hum then hum:EquipTool(tool) end
	end
end

--========================================================================
-- PICKUPS
--========================================================================
local spawnEntity -- defined in the monsters section (mimics need it)
local setDullerForm -- defined in the monsters section

function givePickup(player, kind, detail)
	local char, hum, root = aliveParts(player)
	if not char then return false end

	if kind == "Ammo" then
		local r = player:GetAttribute("Reserve") or 0
		if r >= CFG.MAX_RESERVE then notify(player, "Ammo is full") return false end
		local add = math.min(24, CFG.MAX_RESERVE - r)
		player:SetAttribute("Reserve", r + add)
		notify(player, "+" .. add .. " ammo")
	elseif kind == "Medkit" then
		if hum.Health >= hum.MaxHealth then notify(player, "Health is full") return false end
		hum.Health = math.min(hum.MaxHealth, hum.Health + 45)
		notify(player, "Medkit used (+45 HP)")
	elseif kind == "Water" then
		if hum.Health >= hum.MaxHealth then notify(player, "Health is full") return false end
		hum.Health = math.min(hum.MaxHealth, hum.Health + 20)
		notify(player, "Almond Water... tastes safe (+20 HP)")
	elseif kind == "Battery" then
		local b = player:GetAttribute("Battery") or 0
		if b >= CFG.MAX_BATTERY then notify(player, "Battery is full") return false end
		player:SetAttribute("Battery", math.min(CFG.MAX_BATTERY, b + 45))
		notify(player, "Flashlight recharged")
	elseif kind == "Key" then
		player:SetAttribute("Keys", (player:GetAttribute("Keys") or 0) + 1)
		notify(player, "Keycard! Take it to the red exit door.", 4)
	elseif kind == "Note" then
		local nid = state.index
		state.notes[nid] = true
		local count = 0
		for _ in pairs(state.notes) do count += 1 end
		local L = state.level
		Remotes.Note:FireAllClients(L.note.title, L.note.text, nid, player.UserId)
		local ls = player:FindFirstChild("leaderstats")
		if ls and ls:FindFirstChild("Notes") then ls.Notes.Value += 1 end
		notifyAll("Story note found (" .. count .. "/" .. TOTAL_NOTES .. ") - read it in your JOURNAL", 3)
	elseif kind == "Gun" then
		local data = playerData[player]
		if data and data.guns[detail] then
			player:SetAttribute("Reserve", math.min(CFG.MAX_RESERVE, (player:GetAttribute("Reserve") or 0) + 30))
			notify(player, "You already have a " .. detail .. " (+30 ammo)")
		else
			giveGun(player, detail, true)
			notify(player, "You found a " .. string.upper(detail) .. "!  Click = shoot, R = reload", 5)
		end
	end
	local kindSound = ({ Key = SOUNDS.Keycard, Note = SOUNDS.Note, Medkit = SOUNDS.Medkit, Water = SOUNDS.Medkit })[kind]
	playSound(root, (kindSound and kindSound ~= "") and kindSound or SOUNDS.Pickup, 0.7)
	return true
end

local function spawnPickup(kind, pos, detail, mimic)
	local def = PICKUPS[kind]
	if kind == "Gun" then
		def = { label = detail, color = GUNS[detail].color, size = GUNS[detail].size, glow = 18 }
	end

	local part = Instance.new("Part")
	part.Name = kind .. "Pickup"
	part.Anchored = true
	part.CanCollide = false
	part.CanQuery = false
	part.CanTouch = false
	part.Size = def.size
	part.Color = def.color
	part.Material = (kind == "Key") and Enum.Material.Neon or Enum.Material.SmoothPlastic
	part.CFrame = CFrame.new(pos.X, def.size.Y / 2 + 0.8, pos.Z) * CFrame.Angles(0, math.random() * 6.28, 0)

	local light = Instance.new("PointLight")
	light.Color = mimic and C(255, 140, 140) or def.color -- mimics glow slightly red
	light.Range = def.glow or 10
	light.Brightness = 1.5
	light.Parent = part

	local prompt = Instance.new("ProximityPrompt")
	prompt.ActionText = (kind == "Note") and "Read" or "Pick up"
	prompt.ObjectText = def.label
	prompt.HoldDuration = 0
	prompt.MaxActivationDistance = 9
	prompt.RequiresLineOfSight = false
	prompt.Parent = part

	local used = false
	prompt.Triggered:Connect(function(plr)
		if used then return end
		used = true
		if mimic then -- IT WAS A MIMIC!
			local p = part.Position
			part:Destroy()
			notify(plr, "IT WAS A MIMIC!", 3)
			playSound(workspace, SOUNDS.Stinger, 0.9)
			local mcx, mcz = cellOf(p)
			local m = spawnEntity("Mimic", mcx, mcz, V3(p.X, 0, p.Z))
			m.alertUntil = os.clock() + 30
			local _, hum = aliveParts(plr)
			if hum then hum:TakeDamage(12) end
			return
		end
		if givePickup(plr, kind, detail) then
			part:Destroy()
		else
			used = false
		end
	end)

	part.Parent = state.pickupsF
	return part
end

--========================================================================
-- MONSTERS
--========================================================================
-- RIGGED MONSTERS: the BackroomsMonsters ModuleScript (put it in ServerStorage) builds every monster as a
-- jointed rig (limbs, jaws, wings, teeth). The client script animates the joints. If the module is
-- missing or breaks, the old simple block monsters are used instead.
local RigModels = nil
do
	local SSS = game:GetService("ServerScriptService")
	local mod = ServerStorage:FindFirstChild("BackroomsMonsters") or SSS:FindFirstChild("BackroomsMonsters") or script:FindFirstChild("BackroomsMonsters")
	if mod then
		local ok, res = pcall(require, mod)
		if ok and type(res) == "table" and res.build then
			RigModels = res
		else
			warn("[Backrooms] BackroomsMonsters failed to load, using block monsters: " .. tostring(res))
		end
	else
		warn("[Backrooms] No BackroomsMonsters ModuleScript found (put it in ServerStorage). Using the simple block monsters.")
	end
end

--========================================================================
-- LANDMARKS: the BackroomsLandmarks ModuleScript (put it in ServerStorage) holds the big structures: slides, towers,
-- stairs, a giant cake, a mine shaft... Levels list the ones they want with  landmarks = { ... }  in LEVEL_EXTRA.
local Landmarks = nil
do
	local SSS = game:GetService("ServerScriptService")
	local mods = {}
	for _, modName in ipairs({ "BackroomsLandmarks", "BackroomsMegastructures" }) do
		local mod = ServerStorage:FindFirstChild(modName) or SSS:FindFirstChild(modName) or script:FindFirstChild(modName)
		if mod then
			local ok, res = pcall(require, mod)
			if ok and type(res) == "table" and res.build then
				table.insert(mods, res)
			else
				warn("[Backrooms] " .. modName .. " failed to load: " .. tostring(res))
			end
		else
			warn("[Backrooms] No " .. modName .. " ModuleScript found (put it in ServerStorage) - those structures will be missing.")
		end
	end
	if #mods > 0 then
		Landmarks = {
			has = function(name)
				for _, m in ipairs(mods) do if m.has(name) then return true end end
				return false
			end,
			size = function(name)
				for _, m in ipairs(mods) do if m.has(name) then return m.size(name) end end
				return 1
			end,
			build = function(name, parent, base, info)
				for _, m in ipairs(mods) do if m.has(name) then return m.build(name, parent, base, info) end end
				return 0
			end,
		}
	end
end

--========================================================================
-- CUSTOM MONSTER MODELS: put a Model (or MeshPart) named exactly like the monster inside
-- ServerStorage > EntityModels (Wanderer, Hound, Smiler, Deathmoth, Partygoer, Warden, Clump, Faceling, Shrieker, Mimic)
-- and it replaces the built-in block model. It is scaled to the monster's height, frozen in place and
-- every script inside it is deleted (free models sometimes hide malicious scripts).
-- Optional attributes on your model:  Yaw = 180  (if it faces the wrong way),  Scale = 1.2  (extra size)
-- Duller and SkinStealer keep their built-in models: their disguise tricks need those.
local function attachCustomModel(model, cfg, name)
	local folder = ServerStorage:FindFirstChild("EntityModels")
	local src = folder and folder:FindFirstChild(name)
	if not src then return false end
	local clone = src:Clone()
	local holder = clone
	if not clone:IsA("Model") then
		if not clone:IsA("BasePart") then return false end
		holder = Instance.new("Model")
		clone.Parent = holder
		holder.PrimaryPart = clone
	end
	for _, d in ipairs(holder:GetDescendants()) do
		if d:IsA("LuaSourceContainer") then
			d:Destroy()
		elseif d:IsA("BasePart") then
			d.Anchored = true
			d.CanCollide = false
			d.CanTouch = false
			d.CanQuery = false
		end
	end
	local _, size = holder:GetBoundingBox()
	if size.Y < 0.05 then holder:Destroy() return false end
	holder:ScaleTo(holder:GetScale() * (cfg.height / size.Y) * (src:GetAttribute("Scale") or 1))
	local cf, sz = holder:GetBoundingBox()
	holder:PivotTo(holder:GetPivot() + (V3(0, sz.Y / 2, 0) - cf.Position)) -- bottom-centre of the model at the origin
	holder:PivotTo(CFrame.Angles(0, math.rad(src:GetAttribute("Yaw") or 0), 0) * holder:GetPivot())
	holder.Name = "Custom"
	holder.Parent = model
	model:SetAttribute("CustomModel", true)
	return true
end

local function buildEntityModel(cfg, name)
	local model = Instance.new("Model")
	model.Name = name
	local s, h = cfg.scale or 1, cfg.height

	local function part(size, offset, color, neon, shape)
		local p = Instance.new("Part")
		p.Anchored = true
		p.CanCollide = false
		p.CanTouch = false
		p.Size = size
		p.Position = offset
		p.Color = color
		p.Material = neon and Enum.Material.Neon or Enum.Material.SmoothPlastic
		if shape then p.Shape = shape end
		p.Parent = model
		return p
	end

	local hit = part(V3(3 * s, h, 3 * s), V3(0, h / 2, 0), cfg.color)
	hit.Name = "Hitbox"
	hit.Transparency = 1
	model.PrimaryPart = hit

	if not (cfg.ambush or cfg.disguise) and attachCustomModel(model, cfg, name) then
		return model
	end

	if RigModels and RigModels.has(name) then
		local okRig, res = pcall(RigModels.build, name, model, hit)
		if okRig and res then
			return model
		end
		warn("[Backrooms] rig for " .. name .. " failed, using the block model: " .. tostring(res))
		for _, ch in ipairs(model:GetChildren()) do
			if ch ~= hit then ch:Destroy() end
		end
		hit.Size = V3(3 * s, h, 3 * s)
		hit.Position = V3(0, h / 2, 0)
	end

	if cfg.look == "tall" then
		local hy = h * 0.775 + 0.7 * s
		part(V3(1.6 * s, h * 0.55, 1.1 * s), V3(0, h * 0.5, 0), cfg.color)
		part(V3(1.2 * s, h * 0.225, 0.5 * s), V3(0, h * 0.1125, 0), cfg.color)
		part(V3(1.2 * s, 1.4 * s, 1.2 * s), V3(0, hy, 0), cfg.color)
		part(V3(0.45 * s, h * 0.6, 0.45 * s), V3(-1.1 * s, h * 0.5, 0), cfg.color)
		part(V3(0.45 * s, h * 0.6, 0.45 * s), V3(1.1 * s, h * 0.5, 0), cfg.color)
		part(V3(0.3 * s, 0.3 * s, 0.2 * s), V3(-0.3 * s, hy, -0.62 * s), cfg.eye, true)
		part(V3(0.3 * s, 0.3 * s, 0.2 * s), V3(0.3 * s, hy, -0.62 * s), cfg.eye, true)
	elseif cfg.look == "hound" then
		part(V3(2 * s, h * 0.55, 4 * s), V3(0, h * 0.55, 0), cfg.color)
		part(V3(1.4 * s, h * 0.45, 1.6 * s), V3(0, h * 0.8, -2.5 * s), cfg.color)
		part(V3(0.3, 0.25, 0.2), V3(-0.4, h * 0.88, -3.35 * s), cfg.eye, true)
		part(V3(0.3, 0.25, 0.2), V3(0.4, h * 0.88, -3.35 * s), cfg.eye, true)
		for _, lx in ipairs({ -0.8, 0.8 }) do
			for _, lz in ipairs({ -1.4, 1.4 }) do
				part(V3(0.5, h * 0.3, 0.5), V3(lx, h * 0.15, lz), cfg.color)
			end
		end
	elseif cfg.look == "mimic" then -- a box with teeth
		part(V3(3, 2, 3), V3(0, 1, 0), cfg.color)
		part(V3(3.1, 0.4, 3.1), V3(0, 2.1, 0), C(200, 200, 200))
		part(V3(2.6, 0.35, 0.2), V3(0, 1.3, -1.55), C(20, 0, 0))
		for _, tx in ipairs({ -1, -0.35, 0.35, 1 }) do
			part(V3(0.3, 0.45, 0.2), V3(tx, 1.5, -1.6), C(255, 255, 255), true)
		end
		part(V3(0.4, 0.4, 0.2), V3(-0.8, 1.85, -1.55), cfg.eye, true)
		part(V3(0.4, 0.4, 0.2), V3(0.8, 1.85, -1.55), cfg.eye, true)
	elseif cfg.look == "moth" then -- fuzzy body + big glowing wings
		part(V3(1.2, 1.2, 2), V3(0, h * 0.5, 0), cfg.color)
		part(V3(3.2, 0.1, 1.8), V3(-2.2, h * 0.6, 0), cfg.eye, true)
		part(V3(3.2, 0.1, 1.8), V3(2.2, h * 0.6, 0), cfg.eye, true)
		part(V3(0.3, 0.3, 0.2), V3(-0.3, h * 0.55, -1.05), C(255, 40, 40), true)
		part(V3(0.3, 0.3, 0.2), V3(0.3, h * 0.55, -1.05), C(255, 40, 40), true)
	elseif cfg.look == "shrieker" then -- pale, thin, huge mouth
		part(V3(1.2, h * 0.5, 0.8), V3(0, h * 0.5, 0), cfg.color)
		part(V3(1.4, 1.6, 1.2), V3(0, h * 0.85, 0), cfg.color)
		part(V3(0.9, 1.0, 0.2), V3(0, h * 0.82, -0.65), C(120, 0, 0), true)
		part(V3(0.2, 0.2, 0.2), V3(-0.35, h * 0.92, -0.62), cfg.eye, true)
		part(V3(0.2, 0.2, 0.2), V3(0.35, h * 0.92, -0.62), cfg.eye, true)
		part(V3(0.3, h * 0.7, 0.3), V3(-0.95, h * 0.45, 0), cfg.color)
		part(V3(0.3, h * 0.7, 0.3), V3(0.95, h * 0.45, 0), cfg.color)
	elseif cfg.look == "duller" then -- long-armed tar humanoid. Lies flat as a puddle until it wakes
		local function body(size, offset, color, neon)
			local bp = part(size, offset, color, neon)
			bp.Name = "Body"
			return bp
		end
		body(V3(1.3, h * 0.5, 0.9), V3(0, h * 0.5, 0), cfg.color)
		body(V3(1, 1.2, 1), V3(0, h * 0.82, 0), cfg.color)
		body(V3(0.35, h * 0.85, 0.35), V3(-1, h * 0.45, 0), cfg.color)
		body(V3(0.35, h * 0.85, 0.35), V3(1, h * 0.45, 0), cfg.color)
		body(V3(0.5, h * 0.25, 0.5), V3(-0.4, h * 0.125, 0), cfg.color)
		body(V3(0.5, h * 0.25, 0.5), V3(0.4, h * 0.125, 0), cfg.color)
		body(V3(0.5, 0.25, 0.2), V3(0, h * 0.6, -0.5), cfg.eye, true) -- the purple muscle glow
		local pud = part(V3(0.15, 5, 5), V3(0, 0.08, 0), cfg.color, false, Enum.PartType.Cylinder)
		pud.Name = "Puddle"
		pud.Material = Enum.Material.Glass
		pud.Reflectance = 0.5
		pud.CFrame = CFrame.new(0, 0.08, 0) * CFrame.Angles(0, 0, math.rad(90))
	elseif cfg.look == "stealer" then -- a person-shaped thing wearing borrowed, slightly see-through skin
		local function skin(size, offset)
			local sp = part(size, offset, cfg.color)
			sp.Name = "Skin"
			sp.Transparency = 0.12
		end
		skin(V3(2, h * 0.36, 1), V3(0, h * 0.52, 0))
		skin(V3(1.2, 1.2, 1.2), V3(0, h * 0.82, 0))
		skin(V3(0.5, h * 0.4, 0.5), V3(-1.3, h * 0.52, 0))
		skin(V3(0.5, h * 0.4, 0.5), V3(1.3, h * 0.52, 0))
		skin(V3(0.7, h * 0.32, 0.7), V3(-0.5, h * 0.16, 0))
		skin(V3(0.7, h * 0.32, 0.7), V3(0.5, h * 0.16, 0))
		for _, ex in ipairs({ -0.3, 0.3 }) do
			local ey = part(V3(0.25, 0.25, 0.2), V3(ex, h * 0.84, -0.62), cfg.eye, true)
			ey.Name = "Eye"
			ey.Transparency = 1 -- eyes only show once it is revealed
		end
	elseif cfg.look == "faceless" then -- pale, tall, blank head. A hidden mouth opens when it turns hostile
		local hy = h * 0.775 + 0.7 * s
		part(V3(1.6 * s, h * 0.5, 1.1 * s), V3(0, h * 0.5, 0), cfg.color)
		part(V3(1.2 * s, h * 0.225, 0.5 * s), V3(0, h * 0.1125, 0), cfg.color)
		part(V3(1.6 * s, 1.6 * s, 1.6 * s), V3(0, hy, 0), cfg.color, false, Enum.PartType.Ball)
		part(V3(0.4 * s, h * 0.55, 0.4 * s), V3(-1.1 * s, h * 0.5, 0), cfg.color)
		part(V3(0.4 * s, h * 0.55, 0.4 * s), V3(1.1 * s, h * 0.5, 0), cfg.color)
		local mouth = part(V3(0.9, 0.6, 0.2), V3(0, hy - 0.1, -0.78 * s), C(120, 0, 0), true)
		mouth.Name = "Mouth"
		mouth.Transparency = 1
	elseif cfg.look == "clump" then -- a lump of flesh covered in staring eyes
		part(V3(5.5, 5, 5.5), V3(0, h * 0.5, 0), cfg.color, false, Enum.PartType.Ball)
		part(V3(3.2, 3.2, 3.2), V3(1.6, h * 0.35, 1.2), cfg.color, false, Enum.PartType.Ball)
		part(V3(3, 3, 3), V3(-1.8, h * 0.4, -1), cfg.color, false, Enum.PartType.Ball)
		for i = 1, 16 do
			local a = (i / 16) * 6.28 * 2.3
			local el = (((i * 37) % 10) / 10 - 0.5) * 1.6
			part(V3(0.7, 0.7, 0.7), V3(math.cos(a) * math.cos(el) * 2.8, h * 0.5 + math.sin(el) * 2.8, math.sin(a) * math.cos(el) * 2.8), cfg.eye, true, Enum.PartType.Ball)
		end
	else -- smiler: floating dark head with a huge grin
		local cy = h * 0.5
		part(V3(4.5, 4.5, 4.5), V3(0, cy, 0), cfg.color, false, Enum.PartType.Ball)
		part(V3(0.7, 0.9, 0.4), V3(-0.9, cy + 0.8, -2.0), cfg.eye, true)
		part(V3(0.7, 0.9, 0.4), V3(0.9, cy + 0.8, -2.0), cfg.eye, true)
		for _, g in ipairs({ { -1.4, -0.5 }, { -0.7, -0.85 }, { 0, -0.95 }, { 0.7, -0.85 }, { 1.4, -0.5 } }) do
			part(V3(0.6, 0.3, 0.4), V3(g[1], cy + g[2], -2.0), cfg.eye, true)
		end
	end
	return model
end

spawnEntity = function(typeName, cx, cz, exactPos)
	local cfg = ENTITIES[typeName]
	local model = buildEntityModel(cfg, typeName)
	local pos = exactPos or cellCenter(cx, cz)
	local hp = cfg.hp * (1 + 0.25 * state.loops) * playerFactor()
	local e = {
		type = typeName, cfg = cfg, model = model, pos = pos,
		face = V3(0, 0, -1), goal = pos, prev = nil,
		hp = hp, maxhp = hp,
		lastAtk = 0, alertUntil = 0, pathT = 0, seed = math.random() * 10,
		lastScream = 0, fleeUntil = 0, lastHowl = 0, lastCall = 0,
	}
	model.Parent = state.entF
	model:PivotTo(CFrame.new(pos + V3(0, cfg.height / 2, 0)))
	if cfg.ambush then setDullerForm(e, false) end
	if cfg.disguise or cfg.docile then model:SetAttribute("Quiet", true) end
	table.insert(state.entities, e)
	state.byModel[model] = e
	attachVoice(e)
	return e
end

local function killEntity(e, killer)
	local idx = table.find(state.entities, e)
	if idx then table.remove(state.entities, idx) end
	state.byModel[e.model] = nil
	local pos, typeName, token = e.pos, e.type, state.token
	e.model:Destroy()

	if killer then
		local ls = killer:FindFirstChild("leaderstats")
		if ls and ls:FindFirstChild("Kills") then ls.Kills.Value += 1 end
	end
	local roll = math.random()
	if roll < 0.3 then
		spawnPickup("Ammo", pos)
	elseif roll < 0.38 then
		spawnPickup("Medkit", pos)
	end

	if e.cfg.noRespawn then return end -- mimics do not come back
	-- the monster comes back later, far away from everyone
	task.delay(CFG.ENTITY_RESPAWN, function()
		if state.token ~= token then return end
		for _ = 1, 25 do
			local x, z = math.random(state.level.w), math.random(state.level.h)
			local c = cellCenter(x, z)
			local farEnough = true
			for _, plr in ipairs(Players:GetPlayers()) do
				local r = plr.Character and plr.Character:FindFirstChild("HumanoidRootPart")
				if r and (r.Position - c).Magnitude < 70 then farEnough = false end
			end
			if farEnough then spawnEntity(typeName, x, z) return end
		end
	end)
end

local function isSeen(pos)
	for _, plr in ipairs(Players:GetPlayers()) do
		local _, _, root = aliveParts(plr)
		if root then
			local to = pos - root.Position
			local d = to.Magnitude
			if d > 0.1 and d < 160 and root.CFrame.LookVector:Dot(to / d) > 0.3 then
				if not workspace:Raycast(root.Position, to, state.wallParams) then return true end
			end
		end
	end
	return false
end

-- Deathmoth acid spit (just a quick green beam)
local function spitAcid(a, b)
	local d = (b - a).Magnitude
	if d < 1 then return end
	local t = Instance.new("Part")
	t.Anchored = true
	t.CanCollide = false
	t.CanQuery = false
	t.CanTouch = false
	t.CastShadow = false
	t.Material = Enum.Material.Neon
	t.Color = C(120, 255, 80)
	t.Size = V3(0.25, 0.25, d)
	t.CFrame = CFrame.lookAt(a, b) * CFrame.new(0, 0, -d / 2)
	t.Parent = workspace
	Debris:AddItem(t, 0.15)
end

-- Shrieker helper: which neighbor cell is FARTHEST from the player?
local function fleeStep(cx, cz, tx, tz)
	local dist = getDist(tx, tz)
	local best, bx, bz = -1, nil, nil
	for _, d in ipairs(DIRS) do
		if state.cells[cx][cz][d.n] then
			local nx, nz = cx + d.dx, cz + d.dz
			local v = dist[nx][nz] or 0
			if v > best and not isSafe(nx, nz) then best, bx, bz = v, nx, nz end
		end
	end
	return bx, bz
end

-- Shrieker scream: EVERY monster on the level now hunts the nearest player
local function screamAlert(now)
	for _, other in ipairs(state.entities) do
		other.alertUntil = math.max(other.alertUntil, now + 8)
	end
	notifyAll("A SHRIEKER SCREAMED! Everything heard it!", 3)
	playSound(workspace, SOUNDS.Scream, 1)
end

-- show a bestiary tip once per player. Returns true if a tip was shown
local function showInfo(plr, typeName)
	if plr:GetAttribute("Saw_" .. typeName) then return false end
	plr:SetAttribute("Saw_" .. typeName, true)
	local info = ENTITY_INFO[typeName]
	if info then
		notify(plr, info, 7)
		return true
	end
	return false
end

-- Duller: puddle <-> monster
setDullerForm = function(e, awake)
	e.model:SetAttribute("Quiet", not awake) -- a sleeping puddle must not scare you before it moves
	local hb = e.model:FindFirstChild("Hitbox")
	if hb then hb.CanQuery = awake end -- no invisible box that eats bullets while it is a puddle
	for _, ch in ipairs(e.model:GetChildren()) do
		if ch.Name == "Body" then
			ch.Transparency = awake and 0 or 1
		elseif ch.Name == "Puddle" then
			ch.Transparency = awake and 1 or 0
		end
	end
end

-- Faceling: the hidden mouth opens when the crowd turns hostile
local function showMouth(e)
	e.model:SetAttribute("Quiet", false)
	for _, ch in ipairs(e.model:GetChildren()) do
		if ch.Name == "Mouth" then ch.Transparency = 0 end
	end
end

-- everything of the same kind nearby comes running (calm Facelings turn hostile)
local function alertPack(e, now)
	for _, other in ipairs(state.entities) do
		if other ~= e and other.type == e.type and (other.pos - e.pos).Magnitude < 80 then
			other.alertUntil = math.max(other.alertUntil, now + 5)
			if other.cfg.docile and not other.provoked then
				other.provoked = true
				showMouth(other)
			end
		end
	end
end

-- Skin-Stealer: drop the disguise
local function revealStealer(e, plr, now)
	e.revealed = true
	e.alertUntil = now + 10
	e.model:SetAttribute("Quiet", false)
	entitySound(e, SOUNDS.Scream, 0.9)
	for _, ch in ipairs(e.model:GetChildren()) do
		if ch.Name == "Skin" then
			ch.Color = C(14, 12, 16)
			ch.Transparency = 0
		elseif ch.Name == "Eye" or ch.Name == "Reveal" then
			ch.Transparency = 0
		end
	end
	if plr and not showInfo(plr, e.type) then
		notify(plr, "SKIN-STEALER! Its blood runs clear!", 3)
	end
end

local function stepEntity(e, dt, now)
	local cfg = e.cfg
	local mult = (1 + 0.1 * state.loops) * (state.blackout and 1.2 or 1)
	if cfg.rage and e.hp < e.maxhp * 0.5 then mult *= 1.3 end -- Warden rage
	local eye = e.pos + V3(0, cfg.height * 0.7, 0)

	-- DULLER: lies still as a puddle until someone steps close (or shoots it), then hunts, then hides again
	if cfg.ambush then
		if not e.awake then
			local who = nil
			for _, plr in ipairs(cachedPlayers) do
				local _, _, root = aliveParts(plr)
				if root then
					local pcx, pcz = cellOf(root.Position)
					if flatDist(root.Position, e.pos) < cfg.ambush and not isSafe(pcx, pcz) then
						who = plr
						break
					end
				end
			end
			if who or e.hp < e.maxhp then
				e.awake = true
				e.alertUntil = now + 8
				setDullerForm(e, true)
				entitySound(e, SOUNDS.Duller, 1)
				if who and not showInfo(who, e.type) then notify(who, "THE PUDDLE MOVED!", 2) end
			end
			e.model:PivotTo(CFrame.new(e.pos + V3(0, cfg.height / 2, 0)))
			return
		elseif now > e.alertUntil + 6 then
			e.awake = false
			e.hp = e.maxhp -- it heals while it hides
			e.chasing = false
			e.model:SetAttribute("Chasing", false)
			setDullerForm(e, false)
		end
	end

	-- FACELING: calm until one of them gets hurt
	if cfg.docile and not e.provoked and e.hp < e.maxhp then
		e.provoked = true
		showMouth(e)
		entitySound(e, SOUNDS.Scream, 0.8)
		alertPack(e, now)
		if cfg.packMsg then notifyAll(cfg.packMsg, 3) end
	end

	-- closest living player
	local target, tRoot, tHum, tDist = nil, nil, nil, math.huge
	for _, plr in ipairs(cachedPlayers) do
		local _, hum, root = aliveParts(plr)
		if root then
			local d = (root.Position - e.pos).Magnitude
			if d < tDist then target, tRoot, tHum, tDist = plr, root, hum, d end
		end
	end

	-- how far away can it notice you? (blackouts help monsters, Wanderers love lit flashlights)
	local detect = cfg.detect * (state.blackout and 1.3 or 1)
	if target and cfg.lightSense and target:GetAttribute("FlashOn") then detect *= cfg.lightSense end

	local los, targetSafe, spotted = false, false, false
	if target then
		local tcx, tcz = cellOf(tRoot.Position)
		targetSafe = isSafe(tcx, tcz) -- monsters can't touch you in a safe room
		if e.losTarget ~= target or now - (e.losAt or 0) > 0.12 then
			e.losTarget, e.losAt = target, now
			e.losCached = not workspace:Raycast(eye, tRoot.Position - eye, state.wallParams)
		end
		los = e.losCached
		spotted = los and tDist <= detect and not targetSafe
		if cfg.docile and not e.provoked then spotted = false end
	end

	-- decide what to do: "chase", "flee" (Shrieker) or "patrol"
	local mode = "patrol"
	local lure = false
	if cfg.shrieker then
		if spotted then
			if now - e.lastScream > 12 then
				e.lastScream = now
				screamAlert(now)
			end
			e.fleeUntil = now + 4
		end
		if target and now < e.fleeUntil then mode = "flee" end
	else
		if targetSafe then
			e.alertUntil = 0
		elseif spotted then
			local wasCalm = now >= e.alertUntil
			e.alertUntil = now + 4
			if wasCalm and cfg.pack then -- HOWL: the whole pack comes running
				alertPack(e, now)
				if now - e.lastHowl > 10 then
					e.lastHowl = now
					notify(target, cfg.packMsg or "A hound howled! The pack is coming!", 3)
				end
			end
		end
		if target and not targetSafe and now < e.alertUntil then mode = "chase" end

		-- SKIN-STEALER: walks up like a lost survivor, repeats a phrase, then strikes when you are close
		if cfg.disguise and not e.revealed then
			mode = "patrol"
			if target and los and not targetSafe and tDist < 70 then
				mode = "chase"
				lure = true
				if now - e.lastCall > 7 then
					e.lastCall = now
					entitySound(e, SOUNDS.Stealer, 1)
					if not showInfo(target, e.type) then
						notify(target, 'A survivor calls out: "Help! Help! Help!"', 2.5)
					end
				end
				if tDist < cfg.disguise or e.hp < e.maxhp then
					revealStealer(e, target, now)
					lure = false
				end
			end
		end
	end

	local seen = cfg.stalker and isSeen(eye) or false

	-- first proper sighting: show the bestiary tip (hidden ones show theirs when they reveal themselves)
	if target and los and tDist < 60 and not (cfg.ambush and not e.awake) and not (cfg.disguise and not e.revealed) then
		showInfo(target, e.type)
	end
	-- tell clients when something is hunting (chase music + stinger); lurking Skin-Stealers do not count
	local chasing = (mode == "chase") and not lure
	if e.chasing ~= chasing then
		e.chasing = chasing
		e.model:SetAttribute("Chasing", chasing)
	end

	local speed
	if mode == "chase" then
		speed = (lure and cfg.speed or cfg.chase) * mult
		local ecx, ecz = cellOf(e.pos)
		local tcx, tcz = cellOf(tRoot.Position)
		if ecx == tcx and ecz == tcz then
			e.goal = V3(tRoot.Position.X, 0, tRoot.Position.Z)
		elseif now >= e.pathT or flatDist(e.goal, e.pos) < 0.6 then
			e.pathT = now + 0.3
			local nx, nz = nextStep(ecx, ecz, tcx, tcz)
			if nx then e.goal = cellCenter(nx, nz) end
		end
	elseif mode == "flee" then
		speed = cfg.flee * mult
		if now >= e.pathT or flatDist(e.goal, e.pos) < 0.8 then
			e.pathT = now + 0.3
			local ecx, ecz = cellOf(e.pos)
			local tcx, tcz = cellOf(tRoot.Position)
			local nx, nz = fleeStep(ecx, ecz, tcx, tcz)
			if nx then e.goal = cellCenter(nx, nz) end
		end
	else
		speed = cfg.speed * mult
		if flatDist(e.goal, e.pos) < 0.8 then -- wander to a random neighbor cell
			local cx, cz = cellOf(e.pos)
			local opts = {}
			for _, d in ipairs(DIRS) do
				if state.cells[cx][cz][d.n] then
					local nx, nz = cx + d.dx, cz + d.dz
					if not (e.prev and e.prev[1] == nx and e.prev[2] == nz) and not isSafe(nx, nz) then
						table.insert(opts, { nx, nz })
					end
				end
			end
			if #opts == 0 and e.prev then opts = { e.prev } end
			if #opts > 0 then
				local pick = opts[math.random(#opts)]
				e.prev = { cx, cz }
				e.goal = cellCenter(pick[1], pick[2])
			end
		end
	end

	if not seen then
		local delta = V3(e.goal.X - e.pos.X, 0, e.goal.Z - e.pos.Z)
		local dist = delta.Magnitude
		if dist > 0.05 and not (cfg.keep and mode == "chase" and los and tDist < cfg.keep) then
			local dirv = delta / dist
			e.pos += dirv * math.min(dist, speed * dt)
			e.face = dirv
		end
		if cfg.dmg > 0 and not lure and target and not targetSafe and los and tDist <= cfg.range and now - e.lastAtk >= cfg.cd then
			e.lastAtk = now
			tHum:TakeDamage(cfg.dmg * (1 + 0.15 * state.loops))
			if cfg.ranged then spitAcid(eye, tRoot.Position) end
		end
	end

	local hover = (cfg.hover or 0) + (cfg.stalker and math.sin(now * 2 + e.seed) * 0.4 or 0)

	-- how fast it is really moving -> walking bob + sway (flying monsters just drift)
	local moved = e.lastPos and (e.pos - e.lastPos).Magnitude / math.max(dt, 1 / 120) or 0
	e.lastPos = e.pos
	local walk = math.clamp(moved / 10, 0, 1)
	local bob, roll = 0, 0
	if (cfg.hover or 0) > 0 then
		roll = math.sin(now * 1.7 + e.seed) * 0.05
	else
		bob = math.abs(math.sin(now * (2.5 + moved * 0.35) + e.seed)) * 0.3 * walk
		roll = math.sin(now * (2.5 + moved * 0.35) * 0.5 + e.seed) * 0.06 * walk
	end
	local center = e.pos + V3(0, cfg.height / 2 + hover + bob, 0)
	e.model:PivotTo(CFrame.lookAt(center, center + e.face) * CFrame.Angles(0, 0, roll))
end

local lastErrWarn = 0
RunService.Heartbeat:Connect(function(dt)
	local now = os.clock()
	cachedPlayers = Players:GetPlayers()
	for _, e in ipairs(state.entities) do
		local ok, err = pcall(stepEntity, e, dt, now)
		if not ok and now - lastErrWarn > 5 then
			lastErrWarn = now
			warn("[Backrooms] monster error (" .. tostring(e.type) .. "): " .. tostring(err))
		end
	end

	-- safe rooms: heal + tell the player once
	if state.level then
		for _, plr in ipairs(Players:GetPlayers()) do
			local _, hum, root = aliveParts(plr)
			if root then
				local cx, cz = cellOf(root.Position)
				local inSafe = isSafe(cx, cz)
				if inSafe and hum.Health < hum.MaxHealth then
					hum.Health = math.min(hum.MaxHealth, hum.Health + CFG.SAFE_REGEN * dt)
				end
				if (plr:GetAttribute("InSafe") == true) ~= inSafe then
					plr:SetAttribute("InSafe", inSafe)
					if inSafe then notify(plr, "SAFE ROOM - monsters can't enter. Rest and heal.", 4) end
				end
			end
		end
	end
end)

local function makeNoise(pos, radius)
	local now = os.clock()
	for _, e in ipairs(state.entities) do
		if (e.pos - pos).Magnitude <= radius then e.alertUntil = now + 6 end
	end
end

--========================================================================
-- LIGHTING + BLACKOUT EVENTS
--========================================================================
local function applyLighting(L)
	local tint = Lighting:FindFirstChild("BackroomsTint")
	if not tint then
		tint = Instance.new("ColorCorrectionEffect")
		tint.Name = "BackroomsTint"
		tint.Parent = Lighting
	end
	tint.TintColor = L.tint
	tint.Saturation = L.saturation
	tint.Contrast = 0.1

	local bloom = Lighting:FindFirstChild("BackroomsBloom")
	if not bloom then
		bloom = Instance.new("BloomEffect")
		bloom.Name = "BackroomsBloom"
		bloom.Parent = Lighting
	end
	bloom.Intensity = L.bloom
	bloom.Size = 26
	bloom.Threshold = 0.85

	Lighting.ClockTime = L.clock
	Lighting.Brightness = L.brightness
	Lighting.Ambient = L.ambient
	Lighting.OutdoorAmbient = L.ambient
	Lighting.FogColor = L.fog
	Lighting.FogStart = 8
	Lighting.FogEnd = L.fogEnd
	Lighting.EnvironmentDiffuseScale = L.diffuse
	Lighting.EnvironmentSpecularScale = L.diffuse * 0.5
end

local function setLamps(lamps, on)
	for _, info in ipairs(lamps) do
		if info.lamp.Parent then
			info.light.Enabled = on
			info.lamp.Material = on and Enum.Material.Neon or Enum.Material.SmoothPlastic
			info.lamp.Color = on and info.color or C(25, 25, 25)
		end
	end
end

local function runBlackout()
	if state.blackout or state.transitioning or not state.level then return end
	local token, lamps, L = state.token, state.lamps, state.level
	state.blackout = true
	workspace:SetAttribute("Blackout", true)
	notifyAll("BLACKOUT! The lights died. They can smell you. Use your flashlight (F)!", 5)
	setLamps(lamps, false)
	Lighting.Ambient = C(6, 6, 9)
	Lighting.OutdoorAmbient = C(6, 6, 9)
	playSound(workspace, SOUNDS.Blackout, 1)

	task.wait(CFG.BLACKOUT_TIME)
	if state.token ~= token then return end -- level changed meanwhile, loadLevel already reset everything

	for _ = 1, 3 do -- lights flicker back on
		if state.token ~= token then return end
		setLamps(lamps, true)
		Lighting.Ambient = L.ambient
		task.wait(0.12)
		setLamps(lamps, false)
		Lighting.Ambient = C(6, 6, 9)
		task.wait(0.18)
	end
	setLamps(lamps, true)
	Lighting.Ambient = L.ambient
	Lighting.OutdoorAmbient = L.ambient
	state.blackout = false
	workspace:SetAttribute("Blackout", false)
end

task.spawn(function()
	while true do
		task.wait(math.random(CFG.BLACKOUT_MIN, CFG.BLACKOUT_MAX))
		if #Players:GetPlayers() > 0 and state.index >= 2 and not state.level.noBlackout then
			runBlackout()
		end
	end
end)

--========================================================================
-- LEVEL LOADING
--========================================================================
local advanceLevel -- defined below

--========================================================================
-- LIMINAL DETAILS: set pieces, wall text, outlets, the light switch, PA announcements
--========================================================================
local SETPIECES = {
	breakroom = function(c, L, parent)
		addProp("vending", c + V3(-6, 0, -7), L, parent)
		addProp("vending", c + V3(-2.5, 0, -7), L, parent)
		addProp("cooler", c + V3(1.5, 0, -7.5), L, parent)
		addProp("table", c + V3(4, 0, 2), L, parent)
		addProp("chair", c + V3(1.5, 0, 2), L, parent)
		addProp("chair", c + V3(6.5, 0, 2), L, parent)
		addProp("plant", c + V3(7, 0, -7), L, parent)
	end,
	hotel_lobby = function(c, L, parent)
		addProp("reception", c + V3(0, 0, -6.5), L, parent)
		addProp("chandelier", c, L, parent)
		addProp("sofa", c + V3(-5, 0, 4), L, parent)
		addProp("sofa", c + V3(5, 0, 4), L, parent)
		addProp("lamp", c + V3(-8, 0, 7), L, parent)
		addProp("clock", c + V3(8, 0, -7), L, parent)
		addProp("elevator", c + V3(0, 0, 8.4), L, parent)
	end,
	residence = function(c, L, parent)
		addProp("bed", c + V3(-5.2, 0, 0), L, parent)
		addProp("lamp", c + V3(-8, 0, 5), L, parent)
		addProp("tv", c + V3(6, 0, -6), L, parent)
		addProp("sofa", c + V3(5, 0, 5), L, parent)
		addProp("clock", c + V3(8, 0, 0), L, parent)
	end,
	warehouse = function(c, L, parent)
		for i = -1, 1 do addProp("shelf", c + V3(i * 6.5, 0, -6), L, parent) end
		addProp("pallet", c + V3(-4, 0, 5), L, parent)
		addProp("pallet", c + V3(4, 0, 6), L, parent)
		addProp("cone", c + V3(0, 0, 3), L, parent)
	end,
	utility = function(c, L, parent)
		addProp("breaker", c + V3(-5, 0, -7), L, parent)
		addProp("breaker", c + V3(1, 0, -7), L, parent)
		addProp("cables", c + V3(-2, 0, 0), L, parent)
		addProp("cables", c + V3(4, 0, 3), L, parent)
		addProp("steamvent", c + V3(6, 0, 6), L, parent)
		addProp("steamvent", c + V3(-6, 0, 6), L, parent)
	end,
	poolside = function(c, L, parent)
		addProp("lifeguard", c + V3(-6, 0, -6), L, parent)
		addProp("poolladder", c + V3(5, 0, -7), L, parent)
		addProp("diveboard", c + V3(0, 0, 4), L, parent)
		addProp("bench", c + V3(7, 0, 5), L, parent)
	end,
	street = function(c, L, parent)
		addProp("streetlight", c + V3(-6, 0, -6), L, parent)
		addProp("fence", c + V3(0, 0, 7), L, parent)
		addProp("mailbox", c + V3(6, 0, -6), L, parent)
		addProp("house", c + V3(-5, 0, 5), L, parent)
	end,
	party = function(c, L, parent)
		addProp("banner", c, L, parent)
		addProp("table", c + V3(-4, 0, 3), L, parent)
		addProp("table", c + V3(4, 0, 3), L, parent)
		addProp("balloon", c + V3(-7, 0, -6), L, parent)
		addProp("balloon", c + V3(7, 0, -6), L, parent)
		addProp("balloon", c + V3(0, 0, 8), L, parent)
	end,
	cave = function(c, L, parent)
		for _ = 1, 5 do addProp("stalagmite", c + V3(math.random(-8, 8), 0, math.random(-8, 8)), L, parent) end
	end,
}

-- a spot on a wall's big face: returns the position and whether the wall runs along X
local function wallSpot(w, side, y)
	local alongX = w.Size.X > w.Size.Z
	local along = (math.random() - 0.5) * math.max(1, math.max(w.Size.X, w.Size.Z) - 4)
	local off = (alongX and w.Size.Z or w.Size.X) / 2 + 0.08
	local pos
	if alongX then
		pos = V3(w.Position.X + along, y, w.Position.Z + side * off)
	else
		pos = V3(w.Position.X + side * off, y, w.Position.Z + along)
	end
	return pos, alongX
end

-- graffiti (marker, tilted) or an official sign (plate with clean letters) written on a wall
local function addWallText(w, side, text, official)
	local alongX = w.Size.X > w.Size.Z
	local face
	if alongX then
		face = (side < 0) and Enum.NormalId.Front or Enum.NormalId.Back
	else
		face = (side < 0) and Enum.NormalId.Left or Enum.NormalId.Right
	end
	local sg = Instance.new("SurfaceGui")
	sg.Face = face
	sg.SizingMode = Enum.SurfaceGuiSizingMode.PixelsPerStud
	sg.PixelsPerStud = 24
	local tl = Instance.new("TextLabel")
	tl.AnchorPoint = Vector2.new(0.5, 0.5)
	tl.Position = UDim2.fromScale(0.2 + math.random() * 0.6, official and 0.42 or (0.35 + math.random() * 0.25))
	tl.Size = official and UDim2.fromScale(0.17, 0.08) or UDim2.fromScale(0.3, 0.12)
	tl.TextScaled = true
	tl.Text = text
	if official then
		tl.BackgroundColor3 = C(235, 232, 222)
		tl.BackgroundTransparency = 0.05
		tl.TextColor3 = C(35, 40, 38)
		tl.Font = Enum.Font.GothamBold
	else
		tl.BackgroundTransparency = 1
		tl.TextColor3 = C(150, 28, 28)
		tl.TextTransparency = 0.12
		tl.Font = Enum.Font.PermanentMarker
		tl.Rotation = math.random(-6, 6)
	end
	tl.Parent = sg
	sg.Parent = w
end

local function addOutlet(w, side, parent)
	local pos, alongX = wallSpot(w, side, 1.3)
	local plate = block("Outlet", alongX and V3(0.55, 0.85, 0.12) or V3(0.12, 0.85, 0.55), pos, C(228, 222, 200), Enum.Material.SmoothPlastic, parent)
	plate.CanCollide = false
	for _, dy in ipairs({ 0.18, -0.18 }) do
		local slot = block("OutletSlot", alongX and V3(0.25, 0.08, 0.05) or V3(0.05, 0.08, 0.25), pos + V3(0, dy, 0) + (alongX and V3(0, 0, side * 0.07) or V3(side * 0.07, 0, 0)), C(40, 38, 36), Enum.Material.SmoothPlastic, parent)
		slot.CanCollide = false
	end
end

-- signs/graffiti + outlets. Returns the list of wall parts
local function decorateWalls(L, wallsF, parent)
	local walls = {}
	for _, w in ipairs(wallsF:GetChildren()) do
		if w:IsA("BasePart") and w.Name == "Wall" then table.insert(walls, w) end
	end
	if #walls == 0 then return walls end
	if #L.signs > 0 then
		for _ = 1, L.signCount do
			local text = L.signs[math.random(#L.signs)]
			local official = string.sub(text, 1, 1) == "@"
			if official then text = string.sub(text, 2) end
			addWallText(walls[math.random(#walls)], (math.random() < 0.5) and -1 or 1, text, official)
		end
	end
	for _ = 1, L.outlets do
		addOutlet(walls[math.random(#walls)], (math.random() < 0.5) and -1 or 1, parent)
	end
	return walls
end

-- the famous light switch: flipping it plunges the level into darkness
local function placeLightSwitch(walls, parent)
	if #walls == 0 then return end
	local w = walls[math.random(#walls)]
	local side = (math.random() < 0.5) and -1 or 1
	local pos, alongX = wallSpot(w, side, 4.6)
	local plate = block("LightSwitch", alongX and V3(0.7, 1.1, 0.2) or V3(0.2, 1.1, 0.7), pos, C(235, 230, 215), Enum.Material.SmoothPlastic, parent)
	plate.CanCollide = false
	local out = alongX and V3(0, 0, side * 0.16) or V3(side * 0.16, 0, 0)
	local lever = block("SwitchLever", V3(0.25, 0.45, 0.25), pos + out + V3(0, 0.12, 0), C(40, 40, 40), Enum.Material.SmoothPlastic, parent)
	lever.CanCollide = false
	local prompt = Instance.new("ProximityPrompt")
	prompt.ActionText = "Flip the switch"
	prompt.ObjectText = "Light switch (do not)"
	prompt.HoldDuration = 1.2
	prompt.MaxActivationDistance = 8
	prompt.RequiresLineOfSight = false
	prompt.Parent = plate
	local used = false
	prompt.Triggered:Connect(function(plr)
		if used then return end
		used = true
		prompt.Enabled = false
		lever.Color = C(255, 80, 60)
		notify(plr, "Click. The hum stops. Something in the dark takes a breath.", 4)
		runBlackout()
	end)
end

-- intercom announcements (subtitles + chime on the client)
local function startAnnouncements(L)
	if #L.pa == 0 then return end
	local token = state.token
	task.spawn(function()
		task.wait(math.random(30, 55))
		local i = math.random(#L.pa)
		while state.token == token do
			if not state.transitioning and not state.blackout then
				Remotes.Announce:FireAllClients(L.pa[i])
			end
			i = i % #L.pa + 1
			task.wait(math.random(55, 100))
		end
	end)
end

-- v4: spread level building over several frames so a big map never freezes the server for seconds
local buildCount = 0
local function pace(n)
	buildCount += (n or 1)
	if buildCount >= CFG.BUILD_BATCH then
		buildCount = 0
		task.wait()
	end
end

--========================================================================
-- ALTERNATE EXITS: the keycard door is not the only way out. Every level hides a few other exits (a hole in a wall, a
-- strange door, an elevator, a floor hatch, a portal) that lead to DIFFERENT levels: shortcuts, side trips and ways back.
-- They are free to use but spread out and unmarked, so you have to explore to find them. The prompt shows where each leads.
-- Edit ALT_EXITS to rewire the whole level graph. "to" is the start of the destination level's name.
--========================================================================
local ALT_EXITS = {
	["Level 0 - "]    = { { to = "Level 0.8 - ", kind = "hole" }, { to = "Level -011 - ", kind = "door" }, { to = "Level 37 - ", kind = "hatch" } },
	["Level 1 - "]    = { { to = "Level Fun", kind = "hole" }, { to = "Level 4 - ", kind = "door" } },
	["Level 2 - "]    = { { to = "Level 4 - ", kind = "door" }, { to = "Level 1 - ", kind = "elevator" } },
	["Level 3 - "]    = { { to = "Level 11 - ", kind = "door" }, { to = "Level 5 - ", kind = "elevator" } },
	["Level 4 - "]    = { { to = "Level 5 - ", kind = "elevator" }, { to = "Level 3 - ", kind = "elevator" } },
	["Level 4.3 - "]  = { { to = "Level 6 - ", kind = "hatch" }, { to = "Level 4 - ", kind = "door" } },
	["Level 5 - "]    = { { to = "Level 3 - ", kind = "elevator" }, { to = "Level 477 - ", kind = "door" } },
	["Level 6 - "]    = { { to = "Level 9 - ", kind = "portal" }, { to = "Level 5 - ", kind = "door" } },
	["Level 7 - "]    = { { to = "Level 37 - ", kind = "hatch" }, { to = "Level 8 - ", kind = "hole" } },
	["Level 0.8 - "]  = { { to = "Level 7 - ", kind = "hatch" }, { to = "Level 37 - ", kind = "door" } },
	["Level 8 - "]    = { { to = "Level 006 - ", kind = "hole" }, { to = "Level 0012 - ", kind = "portal" } },
	["Level 245 - "]  = { { to = "Level 8 - ", kind = "hole" }, { to = "Level 188 - ", kind = "door" } },
	["Level -011 - "] = { { to = "Level 0 - ", kind = "door" }, { to = "Level 006 - ", kind = "portal" } },
	["Level 37 - "]   = { { to = "Level 0012 - ", kind = "door" }, { to = "Level 188 - ", kind = "hatch" } },
	["Level 9 - "]    = { { to = "Level 10 - ", kind = "portal" }, { to = "Level 11 - ", kind = "door" } },
	["Level 477 - "]  = { { to = "Level 022 - ", kind = "door" }, { to = "Level 9 - ", kind = "hatch" } },
	["Level 10 - "]   = { { to = "Level 9 - ", kind = "portal" }, { to = "Level 11 - ", kind = "door" } },
	["Level 0012 - "] = { { to = "Level 37 - ", kind = "hatch" }, { to = "Level 188 - ", kind = "portal" } },
	["Level 022 - "]  = { { to = "Level Fun", kind = "door" }, { to = "Level 477 - ", kind = "door" } },
	["Level 188 - "]  = { { to = "Level 0012 - ", kind = "portal" }, { to = "Level 11 - ", kind = "door" } },
	["Level 03 - "]   = { { to = "Level 006 - ", kind = "hole" }, { to = "Level 0 - ", kind = "elevator" } },
	["Level Fun"]     = { { to = "Level 1 - ", kind = "hole" }, { to = "Level 0 - ", kind = "door" } },
	["Level 11 - "]   = { { to = "Level 9 - ", kind = "portal" }, { to = "Level 3 - ", kind = "door" } },
	["Level 006 - "]  = { { to = "Level 03 - ", kind = "hole" }, { to = "Level 0 - ", kind = "portal" } },
}
local EXIT_STYLE = {
	hole     = { color = C(170, 110, 255), action = "Crawl through" },
	door     = { color = C(255, 190, 80),  action = "Open the door" },
	elevator = { color = C(120, 220, 255), action = "Take the elevator" },
	hatch    = { color = C(90, 255, 160),  action = "Climb down" },
	portal   = { color = C(255, 90, 200),  action = "Step through" },
}

local function findLevelIndex(prefix)
	for i, lv in ipairs(LEVELS) do
		if string.sub(lv.name, 1, #prefix) == prefix then return i end
	end
	return nil
end

local function buildAltExit(kind, c, walls, folder, style)
	local trigger
	local function put(base, size, lpos, color, mat, collide)
		local cf = base * CFrame.new(lpos)
		local part = block("AltExit", size, cf.Position, color, mat, folder)
		part.CFrame = cf
		if collide == false then
			part.CanCollide = false
			part.CanQuery = false
		end
		return part
	end
	local yaw = math.rad(90) * math.random(0, 3)
	local base = CFrame.new(c) * CFrame.Angles(0, yaw, 0)
	if kind == "hole" and #walls > 0 then
		local w = walls[math.random(#walls)]
		local side = (math.random() < 0.5) and -1 or 1
		local pos, alongX = wallSpot(w, side, 3.3)
		local a = alongX and 0 or math.pi / 2
		trigger = rblock("AltExit", V3(5.2, 6.6, 0.3), pos, a, 0, 3.3, side * 0.12, C(3, 3, 5), Enum.Material.SmoothPlastic, folder)
		trigger.CanCollide = false
		for _, e in ipairs({ { 5.4, 0.25, 0, 6.7 }, { 5.4, 0.25, 0, 0.0 }, { 0.25, 6.7, -2.7, 3.35 }, { 0.25, 6.7, 2.7, 3.35 } }) do
			local edge = rblock("AltExitEdge", V3(e[1], e[2], 0.2), pos, a, e[3], e[4] + 0.0, side * 0.2, style.color, Enum.Material.Neon, folder)
			edge.CanCollide = false
			edge.CanQuery = false
		end
		for _ = 1, 6 do -- broken plaster around the hole
			local sz = 0.3 + math.random() * 0.7
			local chunk = rblock("Rubble", V3(sz, sz * 0.7, sz), pos, a, (math.random() - 0.5) * 6, sz * 0.35, side * (0.5 + math.random()), C(190, 180, 150), Enum.Material.Concrete, folder)
			chunk.CanCollide = false
			chunk.CanQuery = false
		end
	elseif kind == "elevator" then
		put(base, V3(7.4, 10, 1.2), V3(0, 5, 2.2), C(70, 74, 80), Enum.Material.Metal)
		for sx = -1, 1, 2 do put(base, V3(1.0, 10, 5.0), V3(sx * 3.2, 5, 0), C(90, 94, 100), Enum.Material.Metal) end
		put(base, V3(7.4, 1.0, 5.2), V3(0, 10.5, 0), C(60, 64, 70), Enum.Material.Metal)
		put(base, V3(4.2, 0.6, 0.2), V3(0, 9.2, -2.45), style.color, Enum.Material.Neon, false)
		put(base, V3(5.2, 0.1, 3.8), V3(0, 0.1, 0), style.color, Enum.Material.Neon, false).Transparency = 0.5
		trigger = put(base, V3(5.2, 8.2, 0.2), V3(0, 4.4, 1.5), style.color, Enum.Material.Neon, false)
		trigger.Transparency = 0.55
	elseif kind == "hatch" then
		for _, e in ipairs({ { 6.6, 0.5, 0.8, 0, 2.9 }, { 6.6, 0.5, 0.8, 0, -2.9 }, { 0.8, 0.5, 5.0, 2.9, 0 }, { 0.8, 0.5, 5.0, -2.9, 0 } }) do
			put(base, V3(e[1], e[2], e[3]), V3(e[4], 0.25, e[5]), C(50, 54, 58), Enum.Material.Metal)
		end
		trigger = put(base, V3(5.0, 0.12, 5.0), V3(0, 0.1, 0), style.color, Enum.Material.Neon, false)
		trigger.Transparency = 0.35
		for k = 0, 3 do put(base, V3(3.4, 0.14, 0.2), V3(0, 0.2, -1.5 + k), C(210, 215, 220), Enum.Material.Metal, false) end
	else -- door or portal (also the fallback for a hole with no wall to cut into)
		if kind == "portal" then
			local ring = block("AltExit", V3(0.9, 10.4, 10.4), c + V3(0, 5.4, 0), style.color, Enum.Material.Neon, folder)
			ring.Shape = Enum.PartType.Cylinder
			ring.CFrame = base * CFrame.new(0, 5.4, 0)
			ring.Transparency = 0.7
			ring.CanCollide = false
			ring.CanQuery = false
			trigger = block("AltExit", V3(0.5, 9, 9), c + V3(0, 5.4, 0), style.color, Enum.Material.Neon, folder)
			trigger.Shape = Enum.PartType.Cylinder
			trigger.CFrame = base * CFrame.new(0, 5.4, 0)
			trigger.Transparency = 0.4
			trigger.CanCollide = false
			trigger.CanQuery = false
		else
			for sx = -1, 1, 2 do put(base, V3(0.9, 9.4, 1.4), V3(sx * 3.6, 4.7, 0), C(36, 36, 40), Enum.Material.Metal) end
			put(base, V3(8.4, 1.0, 1.4), V3(0, 9.4, 0), C(36, 36, 40), Enum.Material.Metal)
			trigger = put(base, V3(6.2, 8.4, 0.3), V3(0, 4.3, 0), style.color, Enum.Material.Neon, false)
			trigger.Transparency = 0.35
		end
	end
	local light = Instance.new("PointLight")
	light.Color = style.color
	light.Range = 26
	light.Brightness = 1.8
	light.Parent = trigger
	return trigger
end

local function placeAltExits(L, cells, folder, walls, pick, isSafeFn)
	local list = {}
	for prefix, exits in pairs(ALT_EXITS) do
		if string.sub(L.name, 1, #prefix) == prefix then
			for _, ex in ipairs(exits) do table.insert(list, ex) end
			break
		end
	end
	-- v4 EXPLORE: once anyone has found the City, every level hides a portal back to the TRANSIT HUB
	local hubIdx = findLevelIndex(CFG.HUB_PREFIX)
	if CFG.CITY_EXITS and hubIdx and not L.hub and state.visited[hubIdx] then
		local already = false
		for _, ex in ipairs(list) do
			if ex.to == CFG.HUB_PREFIX then already = true end
		end
		if not already then table.insert(list, { to = CFG.HUB_PREFIX, kind = "portal" }) end
	end
	if #list == 0 then return end
	local used = {}
	for _, ex in ipairs(list) do
		local idx = findLevelIndex(ex.to)
		local style = EXIT_STYLE[ex.kind]
		if idx and style then
			local x, z
			for _ = 1, 40 do
				x, z = pick(0.2, 1)
				local key = x .. "," .. z
				if not isSafeFn(x, z) and not cells.plazaSet[key] and not used[key] then break end
			end
			used[x .. "," .. z] = true
			local trigger = buildAltExit(ex.kind, cellCenter(x, z), walls, folder, style)
			local prompt = Instance.new("ProximityPrompt")
			prompt.ObjectText = LEVELS[idx].name
			prompt.ActionText = style.action
			prompt.MaxActivationDistance = 12
			prompt.RequiresLineOfSight = false
			prompt.Parent = trigger
			prompt.Triggered:Connect(function()
				if state.transitioning then return end
				task.spawn(advanceLevel, idx)
			end)
		end
	end
end

--========================================================================
-- LANDMARK PLACEMENT: every plaza carved by generateMaze gets one structure from the level's landmarks list.
--========================================================================
local function placeLandmarks(L, cells, folder, avoid)
	if not cells.plazas then return nil end
	local hubPlaza = nil
	for _, pl in ipairs(cells.plazas) do
		local free = true
		for dx = -pl.s, pl.s do
			for dz = -pl.s, pl.s do
				local key = (pl[1] + dx) .. "," .. (pl[2] + dz)
				if avoid[key] or state.safe[key] then free = false end
			end
		end
		if pl.name == "__hub" then
			hubPlaza = pl -- the transit hub is built by the server itself (buildTransitHub)
		elseif free and pl.name and Landmarks then
			local cf = CFrame.new(cellCenter(pl[1], pl[2])) * CFrame.Angles(0, math.rad(90) * math.random(0, 3), 0)
			-- v4: the 4th argument tells landmark builders how tall the level is (older builders just ignore it)
			local ok, res = pcall(Landmarks.build, pl.name, folder, cf, { height = L.height, cell = L.cell, wall = L.wall, floor = L.floor })
			if not ok then warn("[Backrooms] landmark " .. pl.name .. " failed: " .. tostring(res)) end
			pace((ok and type(res) == "number") and res or 100)
		end
	end
	return hubPlaza
end

--========================================================================
-- LIMINAL DETAIL: the wiki calls these places "aggressively ordinary": the same rooms repeated, worn, damp and
-- empty, with small things that are slightly wrong. This adds that wear on top of the normal decorations:
-- water stains on ceilings and walls, missing ceiling tiles, doors that lead nowhere (numbered in the hotel),
-- and painted lines on the floor (double-yellow street lines, warehouse safety lanes).
-- A level opts in with  liminal = "<style>"  and every number below can be tuned.
--========================================================================
local LIMINAL = {
	lobby     = { stains = 18, tiles = 5, doors = 3,  streaks = 16, doorColor = C(122, 86, 50) },
	office    = { stains = 14, tiles = 6, doors = 5,  streaks = 8,  doorColor = C(92, 92, 98) },
	hotel     = { stains = 8,  doors = 16, streaks = 10, doorColor = C(74, 42, 32), numbers = true },
	warehouse = { stains = 10, doors = 2,  streaks = 8,  doorColor = C(70, 78, 70), lines = "safety" },
	tunnel    = { stains = 6,  doors = 1,  streaks = 14, doorColor = C(84, 72, 60) },
	dark      = { doors = 3, streaks = 8, doorColor = C(60, 50, 45) },
	street    = { lines = "double" },
	residence = { stains = 6, doors = 10, streaks = 6, doorColor = C(170, 170, 168) },
	remodeled = { doors = 6, doorColor = C(240, 240, 240) },
	-- the rest of the levels
	pool      = { lines = "single", lineColor = C(35, 100, 150), lineWidth = 0.6, ladders = 10, drains = 10, markerCount = 10, markerOfficial = true,
	              markers = { "1.2 M", "1.2 M", "2.0 M", "NO RUNNING", "NO DIVING", "DEEP END", "POOL CLOSED", "NO LIFEGUARD ON DUTY" } },
	flooded   = { streaks = 12, stains = 8, ladders = 6, markerCount = 8, markerOfficial = true,
	              markers = { "DEPTH 4 M", "DEPTH 6 M", "DO NOT ENTER", "TANK 7", "DRAIN" } },
	cave      = { puddles = 16, spikes = 24, spikeColor = C(72, 64, 56), spikeMat = Enum.Material.Rock },
	ice       = { frost = 16, spikes = 28, spikeColor = C(200, 225, 255), spikeMat = Enum.Material.Ice },
	field     = { lines = "single", lineColor = C(140, 105, 55), lineWidth = 4 },
	islands   = { lines = "single", lineColor = C(80, 66, 42), lineWidth = 3.5, puddles = 8 },
	courtyard = { sunlight = 18, puddles = 6, streaks = 6, doors = 4, doorColor = C(120, 100, 80) },
	party     = { confetti = 140, streamers = 16, deflated = 12, markerCount = 6, markerOfficial = false,
	              markers = { "HAPPY BIRTHDAY", "HAPPY BIRTHDAY", "ARE YOU HAVING FUN?", "WHERE DID EVERYONE GO" } },
	void      = { cracks = 18, streaks = 6 },
}

local function addDeadDoor(w, side, style, parent, number)
	local pos, alongX = wallSpot(w, side, 3.55)
	local a = alongX and 0 or math.pi / 2
	local col = style.doorColor or C(110, 80, 50)
	local frameCol = col:Lerp(C(0, 0, 0), 0.35)
	local function piece(nm, size, dx, dy, dz, color, mat)
		local part = rblock(nm, size, pos, a, dx, dy, side * dz, color, mat or Enum.Material.WoodPlanks, parent)
		part.CanCollide = false
		part.CanQuery = false
		part.CastShadow = false
		return part
	end
	piece("DeadDoor", V3(3.0, 7.0, 0.14), 0, 3.5, 0.2, col)
	piece("DoorJamb", V3(0.28, 7.3, 0.3), -1.64, 3.65, 0.2, frameCol)
	piece("DoorJamb", V3(0.28, 7.3, 0.3), 1.64, 3.65, 0.2, frameCol)
	piece("DoorHeader", V3(3.56, 0.3, 0.3), 0, 7.15, 0.2, frameCol)
	piece("DoorKnob", V3(0.28, 0.28, 0.28), 1.1, 3.4, 0.38, C(190, 160, 70), Enum.Material.Metal)
	if number then
		local plate = piece("DoorNumber", V3(1.0, 0.55, 0.05), 0, 5.8, 0.3, C(190, 160, 70), Enum.Material.Metal)
		addLabel(plate, tostring(number), C(40, 28, 10))
	end
end

local function addWallStreak(w, side, L, parent)
	local h = 2.5 + math.random() * math.max(1, L.height - 6)
	local wd = 0.5 + math.random() * 1.8
	local pos, alongX = wallSpot(w, side, L.height - 0.6 - h / 2)
	local col = L.wall:Lerp(C(0, 0, 0), 0.28)
	local main = block("WaterStreak", alongX and V3(wd, h, 0.05) or V3(0.05, h, wd), pos, col, Enum.Material.SmoothPlastic, parent)
	main.Transparency = 0.45
	main.CanCollide = false
	main.CanQuery = false
	main.CastShadow = false
	local thin = block("WaterStreak", alongX and V3(wd * 0.35, h * 1.25, 0.05) or V3(0.05, h * 1.25, wd * 0.35),
		pos - V3(0, h * 0.125, 0), col, Enum.Material.SmoothPlastic, parent)
	thin.Transparency = 0.5
	thin.CanCollide = false
	thin.CanQuery = false
	thin.CastShadow = false
end

local function addLiminal(L, cells, parent, walls)
	local style = LIMINAL[L.liminal]
	if not style then return end
	local W, H, HT = L.w, L.h, L.height

	if #walls > 0 then
		for i = 1, (style.doors or 0) do
			local number = style.numbers and (math.random(1, 5) * 100 + math.random(1, 24)) or nil
			addDeadDoor(walls[math.random(#walls)], (math.random() < 0.5) and -1 or 1, style, parent, number)
		end
		for _ = 1, (style.streaks or 0) do
			addWallStreak(walls[math.random(#walls)], (math.random() < 0.5) and -1 or 1, L, parent)
		end
	end

	if not L.outdoor then
		local function offsetSpot()
			local c = cellCenter(math.random(1, W), math.random(1, H))
			local sx = (math.random() < 0.5) and -1 or 1
			local sz = (math.random() < 0.5) and -1 or 1
			return V3(c.X + sx * (6 + math.random() * 2), 0, c.Z + sz * (6 + math.random() * 2)) -- stays clear of the lamp at the cell centre
		end
		for _ = 1, (style.stains or 0) do -- water stains soaked into the ceiling
			local p = offsetSpot()
			local d = 3 + math.random() * 4
			local stain = block("CeilingStain", V3(0.06, d, d * (0.6 + math.random() * 0.5)), V3(p.X, HT - 0.04, p.Z),
				L.ceil:Lerp(C(0, 0, 0), 0.38), Enum.Material.SmoothPlastic, parent)
			stain.Shape = Enum.PartType.Cylinder
			stain.CFrame = CFrame.new(p.X, HT - 0.04, p.Z) * CFrame.Angles(0, math.random() * 6.28, 0) * CFrame.Angles(0, 0, math.pi / 2)
			stain.Transparency = 0.3
			stain.CanCollide = false
			stain.CanQuery = false
			stain.CastShadow = false
		end
		for _ = 1, (style.tiles or 0) do -- a ceiling tile that fell out: just darkness above
			local p = offsetSpot()
			local hole = block("MissingTile", V3(4.4, 0.08, 4.4), V3(p.X, HT - 0.05, p.Z), C(8, 8, 8), Enum.Material.SmoothPlastic, parent)
			hole.CanCollide = false
			hole.CanQuery = false
			hole.CastShadow = false
		end
	end

	-- ---- extra effects used by the non-office levels
	local function soft(part)
		part.CanCollide = false
		part.CanQuery = false
		part.CastShadow = false
		return part
	end
	local function floorSpot()
		local c = cellCenter(math.random(1, W), math.random(1, H))
		return V3(c.X + (math.random() - 0.5) * 16, 0, c.Z + (math.random() - 0.5) * 16)
	end
	local function flatDisc(name, p, d1, d2, color, transp, refl)
		local part = soft(block(name, V3(0.04, d1, d2), V3(p.X, 0.14, p.Z), color, Enum.Material.SmoothPlastic, parent))
		part.Shape = Enum.PartType.Cylinder
		part.CFrame = CFrame.new(p.X, 0.14, p.Z) * CFrame.Angles(0, math.random() * 6.28, 0) * CFrame.Angles(0, 0, math.pi / 2)
		part.Transparency = transp or 0
		part.Reflectance = refl or 0
		return part
	end
	local function vcyl(name, x, yc, z, len, dia, color, mat)
		local part = soft(block(name, V3(len, dia, dia), V3(x, yc, z), color, mat, parent))
		part.Shape = Enum.PartType.Cylinder
		part.CFrame = CFrame.new(x, yc, z) * CFrame.Angles(0, 0, math.pi / 2)
		return part
	end

	for _ = 1, (style.puddles or 0) do -- dark wet patches that reflect the lamps
		local p = floorSpot()
		local d = 2 + math.random() * 4
		flatDisc("FloorPuddle", p, d, d * (0.6 + math.random() * 0.6), C(14, 18, 24), 0.1, 0.35)
	end
	for _ = 1, (style.frost or 0) do
		local p = floorSpot()
		local d = 3 + math.random() * 5
		flatDisc("Frost", p, d, d * (0.6 + math.random() * 0.6), C(235, 245, 255), 0.3, 0.1)
	end
	if not L.outdoor then
		for _ = 1, (style.spikes or 0) do -- icicles / stalactites hanging from the ceiling
			local p = floorSpot()
			local len = 1.5 + math.random() * 3.5
			local d = 0.5 + math.random() * 0.5
			local l1, l2, l3 = len * 0.45, len * 0.33, len * 0.22
			local col, mat = style.spikeColor or C(200, 225, 255), style.spikeMat or Enum.Material.Ice
			vcyl("Spike", p.X, HT - l1 / 2, p.Z, l1, d, col, mat)
			vcyl("Spike", p.X, HT - l1 - l2 / 2, p.Z, l2, d * 0.62, col, mat)
			vcyl("Spike", p.X, HT - l1 - l2 - l3 / 2, p.Z, l3, d * 0.28, col, mat)
		end
		for _ = 1, (style.streamers or 0) do -- limp party streamers
			local p = floorSpot()
			local len = 3 + math.random() * 5
			local part = soft(block("Streamer", V3(0.12, len, 0.5), V3(p.X, HT - len / 2, p.Z),
				Color3.fromHSV(math.random(), 0.65, 1), Enum.Material.SmoothPlastic, parent))
			part.CFrame = CFrame.new(p.X, HT - len / 2, p.Z) * CFrame.Angles((math.random() - 0.5) * 0.3, math.random() * 6.28, (math.random() - 0.5) * 0.3)
		end
	end
	for _ = 1, (style.confetti or 0) do
		local p = floorSpot()
		local part = soft(block("Confetti", V3(0.35, 0.03, 0.2), V3(p.X, 0.14, p.Z), Color3.fromHSV(math.random(), 0.7, 1), Enum.Material.SmoothPlastic, parent))
		part.CFrame = CFrame.new(p.X, 0.14, p.Z) * CFrame.Angles(0, math.random() * 6.28, 0)
	end
	for _ = 1, (style.deflated or 0) do -- balloons that gave up
		local p = floorSpot()
		local col = Color3.fromHSV(math.random(), 0.75, 1)
		flatDisc("DeflatedBalloon", p, 1.4, 1.0, col, 0, 0.1)
		soft(block("BalloonKnot", V3(0.2, 0.1, 0.2), V3(p.X + 0.8, 0.16, p.Z), col, Enum.Material.SmoothPlastic, parent))
	end
	for _ = 1, (style.cracks or 0) do -- faint light leaking through cracks in the floor
		local p = floorSpot()
		local len = 3 + math.random() * 5
		local yaw = math.random() * 6.28
		local part = soft(block("FloorCrack", V3(len, 0.03, 0.09), V3(p.X, 0.14, p.Z), L.lamp:Lerp(C(0, 0, 0), 0.3), Enum.Material.Neon, parent))
		part.CFrame = CFrame.new(p.X, 0.14, p.Z) * CFrame.Angles(0, yaw, 0)
		part.Transparency = 0.25
		local branch = soft(block("FloorCrack", V3(len * 0.5, 0.03, 0.07), V3(p.X, 0.14, p.Z), L.lamp:Lerp(C(0, 0, 0), 0.3), Enum.Material.Neon, parent))
		branch.CFrame = CFrame.new(p.X, 0.14, p.Z) * CFrame.Angles(0, yaw + 0.7, 0) * CFrame.new(len * 0.2, 0, 0)
		branch.Transparency = 0.35
	end
	for _ = 1, (style.sunlight or 0) do -- slanted light from windows lying on the ground
		local p = floorSpot()
		local part = soft(block("SunPatch", V3(4, 0.03, 7), V3(p.X, 0.15, p.Z), C(255, 245, 215), Enum.Material.Neon, parent))
		part.CFrame = CFrame.new(p.X, 0.15, p.Z) * CFrame.Angles(0, (math.random() - 0.5) * 0.4, 0)
		part.Transparency = 0.88
	end
	for _ = 1, (style.drains or 0) do
		local p = floorSpot()
		soft(block("Drain", V3(1.4, 0.05, 1.4), V3(p.X, 0.14, p.Z), C(45, 50, 55), Enum.Material.Metal, parent))
	end
	if #walls > 0 then
		for _ = 1, (style.ladders or 0) do -- pool ladders: two rails and four rungs
			local w = walls[math.random(#walls)]
			local side = (math.random() < 0.5) and -1 or 1
			local pos, alongX = wallSpot(w, side, 2.2)
			local a = alongX and 0 or math.pi / 2
			local metal = C(205, 210, 215)
			for _, dx in ipairs({ -0.7, 0.7 }) do
				soft(rblock("LadderRail", V3(0.18, 5.6, 0.18), pos, a, dx, 2.8, side * 0.45, metal, Enum.Material.Metal, parent))
			end
			for k = 1, 4 do
				soft(rblock("LadderRung", V3(1.5, 0.14, 0.14), pos, a, 0, k * 1.0 + 0.2, side * 0.45, metal, Enum.Material.Metal, parent))
			end
		end
		if style.markers then
			for _ = 1, (style.markerCount or 0) do
				addWallText(walls[math.random(#walls)], (math.random() < 0.5) and -1 or 1, style.markers[math.random(#style.markers)], style.markerOfficial)
			end
		end
	end

	if style.lines then -- painted lines along every open connection
		local function seg(x0, z0, x1, z1)
			local a, b = cellCenter(x0, z0), cellCenter(x1, z1)
			local mid = (a + b) / 2
			local alongX = x1 ~= x0
			local len = (a - b).Magnitude + 0.2
			local function line(off, width, col)
				local sz = alongX and V3(len, 0.04, width) or V3(width, 0.04, len)
				local p = block("FloorLine", sz, mid + (alongX and V3(0, 0.14, off) or V3(off, 0.14, 0)), col, Enum.Material.SmoothPlastic, parent)
				p.CanCollide = false
				p.CanQuery = false
				p.CastShadow = false
			end
			if style.lines == "double" then
				line(-0.22, 0.14, C(215, 175, 40))
				line(0.22, 0.14, C(215, 175, 40))
			else
				line(0, style.lineWidth or 0.4, style.lineColor or C(205, 172, 40))
			end
		end
		for x = 1, W do
			for z = 1, H do
				if x < W and cells[x][z].E then seg(x, z, x + 1, z) end
				if z < H and cells[x][z].S then seg(x, z, x, z + 1) end
			end
		end
	end
end

local buildTransitHub -- defined below (Level 11 portals)

-- v4 TRANSIT HUB (Level 11): a ring of portals around a beam of light, one portal for every level that anybody in this
-- server has reached (this session, or in earlier visits: it is saved per player). Linear keycard progression is untouched:
-- the red door still leads to the next level in the list. The hub just lets you go back and explore.
local function buildTransitHubImpl(index, pl, folder)
	local L = LEVELS[index]
	local center = pl and cellCenter(pl[1], pl[2]) or cellCenter(state.start[1], state.start[2])
	local reached = {}
	for i in pairs(state.visited) do reached[i] = true end
	for _, plr in ipairs(Players:GetPlayers()) do
		local d = playerData[plr]
		if d and d.visited then
			for name in pairs(d.visited) do
				for i, lv in ipairs(LEVELS) do
					if lv.name == name then reached[i] = true end
				end
			end
		end
	end
	reached[index] = nil
	local dests = {}
	for i in pairs(reached) do table.insert(dests, i) end
	table.sort(dests)

	local hubF = Instance.new("Folder")
	hubF.Name = "TransitHub"
	-- platform + beacon
	local pad = block("HubPlatform", V3(2, 1, 1), center + V3(0, 0.1, 0), C(60, 60, 75), Enum.Material.Concrete, hubF)
	pad.Shape = Enum.PartType.Cylinder
	pad.Size = V3(0.4, 120, 120)
	pad.CFrame = CFrame.new(center + V3(0, 0.15, 0)) * CFrame.Angles(0, 0, math.pi / 2)
	pad.CanQuery = false
	local ringLine = block("HubRing", V3(0.3, 104, 104), center + V3(0, 0.2, 0), C(120, 200, 255), Enum.Material.Neon, hubF)
	ringLine.Shape = Enum.PartType.Cylinder
	ringLine.CFrame = CFrame.new(center + V3(0, 0.22, 0)) * CFrame.Angles(0, 0, math.pi / 2)
	ringLine.Transparency = 0.6
	ringLine.CanCollide = false
	ringLine.CanQuery = false
	local beam = block("HubBeacon", V3(3, 260, 3), center + V3(0, 130, 0), C(150, 220, 255), Enum.Material.Neon, hubF)
	beam.CanCollide = false
	beam.CanQuery = false
	beam.Transparency = 0.35
	glow(beam, C(150, 220, 255), 60, 2)
	local sign = block("HubSign", V3(16, 4, 0.6), center + V3(0, 9, 0), C(15, 15, 25), Enum.Material.SmoothPlastic, hubF)
	sign.CanCollide = false
	addLabel(sign, "TRANSIT HUB\n" .. #dests .. " LEVEL" .. (#dests == 1 and "" or "S") .. " REACHED", C(150, 220, 255))
	block("HubSignPole", V3(0.6, 7, 0.6), center + V3(0, 3.5, 0), C(30, 30, 35), Enum.Material.Metal, hubF)

	local radius = math.max(26, math.min(L.cell * 2.2, 8 + #dests * 2.3))
	for k, idx in ipairs(dests) do
		local a = (k - 1) / math.max(1, #dests) * math.pi * 2
		local pos = center + V3(math.cos(a) * radius, 0, math.sin(a) * radius)
		local face = CFrame.lookAt(pos, V3(center.X, 0, center.Z))
		local col = Color3.fromHSV((idx / #LEVELS) % 1, 0.55, 1)
		local base = block("HubPortalBase", V3(7, 0.6, 3), pos + V3(0, 0.3, 0), C(40, 40, 48), Enum.Material.Metal, hubF)
		base.CFrame = face * CFrame.new(0, 0.3, 0)
		local ring = block("HubPortalRing", V3(0.8, 9.4, 9.4), pos, col, Enum.Material.Neon, hubF)
		ring.Shape = Enum.PartType.Cylinder
		ring.CFrame = face * CFrame.new(0, 5.4, 0) * CFrame.Angles(0, math.pi / 2, 0)
		ring.Transparency = 0.55
		ring.CanCollide = false
		ring.CanQuery = false
		local core = block("HubPortal", V3(0.4, 8, 8), pos, col, Enum.Material.Neon, hubF)
		core.Shape = Enum.PartType.Cylinder
		core.CFrame = face * CFrame.new(0, 5.4, 0) * CFrame.Angles(0, math.pi / 2, 0)
		core.Transparency = 0.3
		core.CanCollide = false
		glow(core, col, 18, 1.2)
		local plate = block("HubPortalSign", V3(8, 1.6, 0.3), pos, C(10, 10, 14), Enum.Material.SmoothPlastic, hubF)
		plate.CFrame = face * CFrame.new(0, 11, 0)
		plate.CanCollide = false
		addLabel(plate, LEVELS[idx].name, col)
		local prompt = Instance.new("ProximityPrompt")
		prompt.ActionText = "Travel"
		prompt.ObjectText = LEVELS[idx].name
		prompt.HoldDuration = 0.8
		prompt.MaxActivationDistance = 12
		prompt.RequiresLineOfSight = false
		prompt.Parent = core
		prompt.Triggered:Connect(function(plr)
			if state.transitioning or state.loading then return end
			notifyAll(plr.DisplayName .. " opened the way to " .. LEVELS[idx].name, 4)
			task.spawn(advanceLevel, idx)
		end)
		pace(8)
	end
	if #dests == 0 then
		addLabel(block("HubEmpty", V3(10, 2, 0.3), center + V3(0, 6, 6), C(10, 10, 14), Enum.Material.SmoothPlastic, hubF), "NO OTHER LEVELS REACHED YET", C(200, 200, 220))
	end
	hubF.Parent = folder
end
buildTransitHub = buildTransitHubImpl

local function loadLevel(index)
	local L = LEVELS[index]
	state.loading = true
	state.bfsCache = {}
	state.token += 1
	state.index = index
	state.level = L
	state.entities = {}
	state.byModel = {}
	state.safe = {}
	state.lamps = {}
	state.need = L.keys
	state.inserted = 0
	state.blackout = false
	workspace:SetAttribute("Blackout", false)
	if state.folder then state.folder:Destroy() end

	local folder = Instance.new("Folder")
	folder.Name = "CurrentLevel"
	local wallsF = Instance.new("Folder")
	wallsF.Name = "Walls"
	wallsF.Parent = folder
	local pickupsF = Instance.new("Folder")
	pickupsF.Name = "Pickups"
	pickupsF.Parent = folder
	local entF = Instance.new("Folder")
	entF.Name = "Entities"
	entF.Parent = folder
	state.folder, state.pickupsF, state.entF = folder, pickupsF, entF

	local W, H, CELL, HT, T = L.w, L.h, L.cell, L.height, 1
	local plazaList = {}
	if Landmarks and L.landmarks then
		local avail = {}
		for _, name in ipairs(L.landmarks) do
			if Landmarks.has(name) then table.insert(avail, { name = name, s = Landmarks.size(name) }) end
		end
		-- v4: big maps get more plazas. Every landmark appears once, then small ones repeat to fill the map
		local want = math.min(CFG.MAX_PLAZAS, math.max(#avail, math.floor(W * H / CFG.PLAZA_EVERY)))
		for _, a in ipairs(avail) do table.insert(plazaList, a) end
		local smalls = {}
		for _, a in ipairs(avail) do
			if a.s <= 1 then table.insert(smalls, a) end
		end
		while #plazaList < want and #smalls > 0 do
			local a = smalls[math.random(#smalls)]
			table.insert(plazaList, { name = a.name, s = a.s })
		end
		for i = #plazaList, 2, -1 do -- shuffle, then biggest first so megastructures get room
			local j = math.random(i)
			plazaList[i], plazaList[j] = plazaList[j], plazaList[i]
		end
		table.sort(plazaList, function(a, b) return a.s > b.s end)
	end
	if L.hub then -- the TRANSIT HUB always gets the first plaza
		table.insert(plazaList, 1, { name = "__hub", s = 2 })
	end
	local cells = generateMaze(W, H, L.loops, L.rooms, plazaList, L.openness)
	state.cells = cells

	-- ARCHITECTURAL TRIM: baseboard + crown molding on both faces of every wall strip, and a frame behind each
	-- ceiling lamp. Indoor levels only (skipped outdoors and in caves/natural levels). Set `trim = false` on a level to skip.
	local NATURAL = { [Enum.Material.Rock] = true, [Enum.Material.Slate] = true, [Enum.Material.Basalt] = true, [Enum.Material.Sand] = true,
		[Enum.Material.Sandstone] = true, [Enum.Material.Grass] = true, [Enum.Material.LeafyGrass] = true, [Enum.Material.Ground] = true,
		[Enum.Material.Mud] = true, [Enum.Material.Cobblestone] = true, [Enum.Material.Limestone] = true, [Enum.Material.Snow] = true,
		[Enum.Material.Ice] = true, [Enum.Material.Glacier] = true, [Enum.Material.Pebble] = true }
	local useTrim = (L.trim ~= false) and (not L.outdoor) and (not NATURAL[L.wallMat])
	local baseCol = L.wall:Lerp(C(0, 0, 0), 0.6)
	local crownCol = L.wall:Lerp(C(255, 255, 255), 0.22)
	local function trimWall(vertical, cx, cz, len)
		if not useTrim then return end
		for side = -1, 1, 2 do
			local function strip(nm, h, y, thick, col, mat)
				local sz, pos
				if vertical then
					sz, pos = V3(thick, h, len), V3(cx + side * (T / 2 + thick / 2), y, cz)
				else
					sz, pos = V3(len, h, thick), V3(cx, y, cz + side * (T / 2 + thick / 2))
				end
				local tp = block(nm, sz, pos, col, mat, folder) -- level folder, NOT wallsF (walls get textures/graffiti/raycasts)
				tp.CanCollide = false
				tp.CanQuery = false
				tp.CastShadow = false
			end
			strip("Baseboard", 0.9, 0.45, 0.22, baseCol, Enum.Material.SmoothPlastic)
			strip("BaseboardCap", 0.12, 0.96, 0.3, crownCol, Enum.Material.SmoothPlastic)
			strip("Crown", 0.5, HT - 0.25, 0.34, crownCol, Enum.Material.SmoothPlastic)
		end
	end

	-- walls (OPTIMIZED: neighbouring wall segments are merged into one long strip, so far fewer Parts/Textures)
	for x = 0, W do
		local z = 1
		while z <= H do
			if x == 0 or x == W or not cells[x][z].E then
				local z0 = z
				while z + 1 <= H and (x == 0 or x == W or not cells[x][z + 1].E) do z += 1 end
				local n = z - z0 + 1
				block("Wall", V3(T, HT, n * CELL + T), V3(x * CELL, HT / 2, (z0 - 1 + z) / 2 * CELL), L.wall, L.wallMat, wallsF)
				trimWall(true, x * CELL, (z0 - 1 + z) / 2 * CELL, n * CELL + T)
				pace(useTrim and 7 or 1)
			end
			z += 1
		end
	end
	for z = 0, H do
		local x = 1
		while x <= W do
			if z == 0 or z == H or not cells[x][z].S then
				local x0 = x
				while x + 1 <= W and (z == 0 or z == H or not cells[x + 1][z].S) do x += 1 end
				local n = x - x0 + 1
				block("Wall", V3(n * CELL + T, HT, T), V3((x0 - 1 + x) / 2 * CELL, HT / 2, z * CELL), L.wall, L.wallMat, wallsF)
				trimWall(false, (x0 - 1 + x) / 2 * CELL, z * CELL, n * CELL + T)
				pace(useTrim and 7 or 1)
			end
			x += 1
		end
	end

	-- floor + ceiling
	block("Floor", V3(W * CELL + 2 * T, 1, H * CELL + 2 * T), V3(W * CELL / 2, -0.5, H * CELL / 2), L.floor, L.floorMat, folder)
	if not L.outdoor then
		block("Ceiling", V3(W * CELL + 2 * T, 1, H * CELL + 2 * T), V3(W * CELL / 2, HT + 0.5, H * CELL / 2), L.ceil, L.ceilMat, folder)
	end
	applyTextures(L, wallsF, folder)
	if L.pool then
		local water = block("Water", V3(W * CELL, 0.3, H * CELL), V3(W * CELL / 2, 1.2, H * CELL / 2), C(90, 170, 200), Enum.Material.Glass, folder)
		water.Transparency = 0.55
		water.CanCollide = false
		water.CanQuery = false
	end

	-- floor stains / patches (variety on the ground)
	for cx = 1, W do
		for cz = 1, H do
			if math.random() < L.patches then
				local c = cellCenter(cx, cz)
				local patch = block("Patch",
					V3(CELL * (0.4 + math.random() * 0.4), 0.1, CELL * (0.4 + math.random() * 0.4)),
					V3(c.X + math.random(-3, 3), 0.06, c.Z + math.random(-3, 3)),
					L.floor:Lerp(C(0, 0, 0), 0.3), L.floorMat, folder)
				patch.CanCollide = false
				patch.CanQuery = false
				pace()
			end
		end
	end

	-- lamps (v4: thinned out on huge maps so the light count stays under CFG.MAX_LIGHTS)
	local lampChance = math.min(L.lampChance, CFG.MAX_LIGHTS / (W * H))
	for cx = 1, W do
		for cz = 1, H do
			pace()
			if math.random() < lampChance then
				local c = cellCenter(cx, cz)
				local dead = math.random() < L.dead
				local y = L.outdoor and 12 or (L.floorLamps and 0.25 or (HT - 0.25))
				local lamp = block("Lamp", V3(4.5, 0.5, 4.5), V3(c.X, y, c.Z),
					dead and C(40, 40, 40) or L.lamp,
					dead and Enum.Material.SmoothPlastic or Enum.Material.Neon, folder)
				lamp.CanCollide = false
				lamp.CanQuery = false
				lamp.CastShadow = false
				if useTrim and not L.floorLamps then -- metal frame around the light panel
					local fr = block("LampFrame", V3(5.1, 0.35, 5.1), V3(c.X, y + 0.08, c.Z), C(52, 52, 56), Enum.Material.Metal, folder)
					fr.CanCollide = false
					fr.CanQuery = false
					fr.CastShadow = false
				end
				if L.outdoor then -- street light pole
					local pole = block("Pole", V3(0.4, 12, 0.4), V3(c.X, 6, c.Z), C(25, 25, 28), Enum.Material.Metal, folder)
					pole.CanCollide = false
				end
				if not dead then
					local light = Instance.new("PointLight")
					light.Color = L.lamp
					light.Brightness = L.lampBright
					light.Range = L.lampRange
					light.Parent = lamp
					table.insert(state.lamps, { lamp = lamp, light = light, color = L.lamp })
					CollectionService:AddTag(lamp, "Lamp")
					if math.random() < L.flicker then CollectionService:AddTag(lamp, "FlickerLamp") end
					if math.random() < 0.25 then -- floating dust in the light
						local pe = Instance.new("ParticleEmitter")
						pe.Rate = 1.5
						pe.Lifetime = NumberRange.new(8, 12)
						pe.Speed = NumberRange.new(0.5, 1.5)
						pe.Drag = 0.3
						pe.SpreadAngle = Vector2.new(90, 90)
						pe.Size = NumberSequence.new(0.12)
						pe.Transparency = NumberSequence.new({
							NumberSequenceKeypoint.new(0, 1),
							NumberSequenceKeypoint.new(0.3, 0.55),
							NumberSequenceKeypoint.new(1, 1),
						})
						pe.LightEmission = 0.6
						pe.Color = ColorSequence.new(L.lamp)
						pe.EmissionDirection = L.floorLamps and Enum.NormalId.Top or Enum.NormalId.Bottom
						pe.Parent = lamp
					end
				end
			end
		end
	end

	-- wall-only raycast filter (monsters use it to check line of sight)
	local rp = RaycastParams.new()
	rp.FilterType = Enum.RaycastFilterType.Include
	rp.FilterDescendantsInstances = { wallsF }
	state.wallParams = rp

	-- start cell, distances, exit cell
	local sx, sz = math.random(W), math.random(H)
	for _ = 1, 100 do
		if not cells.plazaSet[sx .. "," .. sz] then break end
		sx, sz = math.random(W), math.random(H)
	end
	state.start = { sx, sz }
	local dist = bfs(cells, W, H, sx, sz)
	local maxD, ex, ez = -1, sx, sz
	for x = 1, W do
		for z = 1, H do
			if dist[x][z] > maxD and not cells.plazaSet[x .. "," .. z] then maxD, ex, ez = dist[x][z], x, z end
		end
	end

	local function pickCell(minFrac, maxFrac)
		for _ = 1, 60 do
			local x, z = math.random(W), math.random(H)
			local f = dist[x][z] / math.max(1, maxD)
			if f >= minFrac and f <= maxFrac and not (x == ex and z == ez) and not (x == sx and z == sz) and not cells.plazaSet[x .. "," .. z] then
				return x, z
			end
		end
		for _ = 1, 100 do
			local x, z = math.random(W), math.random(H)
			if not cells.plazaSet[x .. "," .. z] then return x, z end
		end
		return math.random(W), math.random(H)
	end
	local function isDeadEnd(x, z)
		local n = 0
		for _, d in ipairs(DIRS) do
			if cells[x][z][d.n] then n += 1 end
		end
		return n == 1
	end

	-- SAFE ROOMS: hidden dead-end nooks with a green glow
	for _ = 1, L.safeRooms do
		local x, z
		for _ = 1, 80 do
			local tx, tz = pickCell(0.2, 0.85)
			if isDeadEnd(tx, tz) and not isSafe(tx, tz) then x, z = tx, tz break end
		end
		if not x then x, z = pickCell(0.2, 0.85) end
		state.safe[x .. "," .. z] = true
		local c = cellCenter(x, z)
		local pad = block("SafePad", V3(CELL * 0.6, 0.15, CELL * 0.6), V3(c.X, 0.08, c.Z), L.safeColor, Enum.Material.Neon, folder)
		pad.Transparency = 0.6
		pad.CanCollide = false
		pad.CanQuery = false
		local sl = Instance.new("PointLight")
		sl.Color = L.safeColor
		sl.Range = CELL
		sl.Brightness = 1.6
		sl.Parent = pad
		block("SafePole", V3(0.3, 6, 0.3), V3(c.X, 3, c.Z), C(20, 20, 20), Enum.Material.Metal, folder)
		local sign = block("SafeSign", V3(6, 1.6, 0.3), V3(c.X, 6.4, c.Z), C(15, 15, 15), Enum.Material.SmoothPlastic, folder)
		addLabel(sign, L.safeName, L.safeColor)
	end

	-- EXIT DOOR (red = locked, green = unlocked) with a metal frame
	local ec = cellCenter(ex, ez)
	local door = block("ExitDoor", V3(7, HT * 0.75, 1), V3(ec.X, HT * 0.375, ec.Z), C(255, 60, 60), Enum.Material.Neon, folder)
	block("DoorPostL", V3(1, HT * 0.82, 1.8), V3(ec.X - 4.2, HT * 0.41, ec.Z), C(30, 30, 35), Enum.Material.Metal, folder)
	block("DoorPostR", V3(1, HT * 0.82, 1.8), V3(ec.X + 4.2, HT * 0.41, ec.Z), C(30, 30, 35), Enum.Material.Metal, folder)
	block("DoorTop", V3(9.4, 1.2, 1.8), V3(ec.X, HT * 0.75 + 0.6, ec.Z), C(30, 30, 35), Enum.Material.Metal, folder)
	local doorLight = Instance.new("PointLight")
	doorLight.Range = 32
	doorLight.Brightness = 2
	doorLight.Color = C(255, 60, 60)
	doorLight.Parent = door
	state.doorLabels = addLabel(door, "", C(0, 0, 0))

	local prompt = Instance.new("ProximityPrompt")
	prompt.ObjectText = "Exit door"
	prompt.MaxActivationDistance = 12
	prompt.RequiresLineOfSight = false
	prompt.Parent = door
	prompt.Triggered:Connect(function(plr)
		if state.transitioning then return end
		if state.inserted >= state.need then
			playSound(door, SOUNDS.Door, 1)
			task.spawn(advanceLevel)
			return
		end
		local keys = plr:GetAttribute("Keys") or 0
		if keys > 0 then
			plr:SetAttribute("Keys", 0)
			state.inserted = math.min(state.need, state.inserted + keys)
			playSound(door, SOUNDS.Keycard, 0.9)
			refreshObjective()
			if state.inserted >= state.need then
				notifyAll("EXIT UNLOCKED! Everyone get to the green door!", 5)
			else
				notifyAll(plr.DisplayName .. " inserted a keycard (" .. state.inserted .. "/" .. state.need .. ")", 4)
			end
		else
			notify(plr, "Locked! Needs " .. state.need .. " keycards (" .. state.inserted .. " inserted). Find them in the maze.", 4)
		end
	end)
	state.door, state.prompt = door, prompt

	-- KEYCARDS (spread out far from the start)
	for _ = 1, L.keys do
		local kx, kz = pickCell(0.35, 1)
		spawnPickup("Key", randomPoint(kx, kz))
	end

	-- story note (collect them all for the TRUE ending)
	if L.note then
		local nx, nz = pickCell(0.25, 1)
		spawnPickup("Note", randomPoint(nx, nz))
	end

	-- the gun of this level (in a dead end, not in a safe room)
	if L.gun then
		local gx, gz
		for _ = 1, 80 do
			local x, z = pickCell(0.15, 1)
			if isDeadEnd(x, z) and not isSafe(x, z) then gx, gz = x, z break end
		end
		if not gx then gx, gz = pickCell(0.15, 1) end
		spawnPickup("Gun", randomPoint(gx, gz), L.gun)
	end

	local function scatter(kind, n)
		for _ = 1, n do
			local x, z = pickCell(0.05, 1)
			spawnPickup(kind, randomPoint(x, z))
		end
	end
	scatter("Ammo", L.ammo)
	scatter("Medkit", L.medkits)
	scatter("Water", L.water)
	scatter("Battery", L.batteries)

	-- fake pickups: MIMICS (they glow slightly red)
	for _ = 1, L.mimics do
		local x, z = pickCell(0.1, 1)
		local kinds = { "Medkit", "Ammo", "Water" }
		spawnPickup(kinds[math.random(#kinds)], randomPoint(x, z), nil, true)
	end

	-- props / decorations
	if #L.props > 0 then
		for cx = 1, W do
			for cz = 1, H do
				if math.random() < L.propChance and not (cx == sx and cz == sz)
					and not (cx == ex and cz == ez) and not isSafe(cx, cz) and not cells.plazaSet[cx .. "," .. cz] then
					local kind = L.props[math.random(#L.props)]
					local c = cellCenter(cx, cz)
					local sideX = (math.random() < 0.5) and -1 or 1
					local sideZ = (math.random() < 0.5) and -1 or 1
					local p
					if kind == "bed" then
						p = c + V3(sideX * 5.2, 0, 0)
					elseif kind == "pipe" then
						p = c
					else
						p = c + V3(sideX * 5.5, 0, sideZ * 5.5)
					end
					addProp(kind, p, L, folder)
					pace(6)
				end
			end
		end
	end

	-- LIMINAL DETAILS: a themed set piece, lone odd objects, wall text, outlets, vents, the light switch, PA
	if L.setpiece and SETPIECES[L.setpiece] then
		local sxp, szp
		for _ = 1, 8 do
			sxp, szp = pickCell(0.3, 0.9)
			if not isSafe(sxp, szp) and not cells.plazaSet[sxp .. "," .. szp] then break end
		end
		SETPIECES[L.setpiece](cellCenter(sxp, szp), L, folder)
	end
	-- BUG FIX (v4): the walls list must exist BEFORE the alt exits are placed. It used to be read a few lines too
	-- early (an undefined global = nil), so any level whose alt exits included a "hole" (Level 0!) crashed while loading.
	local decorWalls = decorateWalls(L, wallsF, folder)
	pace(L.signCount + L.outlets * 3)
	local hubPlaza = placeLandmarks(L, cells, folder, { [sx .. "," .. sz] = true, [ex .. "," .. ez] = true })
	if L.hub and buildTransitHub then
		local okHub, errHub = pcall(buildTransitHub, index, hubPlaza, folder)
		if not okHub then warn("[Backrooms] transit hub failed: " .. tostring(errHub)) end
	end
	placeAltExits(L, cells, folder, decorWalls, pickCell, isSafe)
	for _ = 1, L.oddityCount do
		if #L.oddities == 0 then break end
		local ox, oz = pickCell(0.12, 1)
		if not isSafe(ox, oz) and not cells.plazaSet[ox .. "," .. oz] then
			local oc = cellCenter(ox, oz)
			addProp(L.oddities[math.random(#L.oddities)], oc + V3(math.random(-30, 30) / 10, 0, math.random(-30, 30) / 10), L, folder)
		end
	end
	addLiminal(L, cells, folder, decorWalls)
	pace(200)
	for _ = 1, L.vents do
		local vx, vz = pickCell(0, 1)
		local vc = cellCenter(vx, vz)
		local grate = block("CeilingVent", V3(4, 0.2, 4), V3(vc.X + math.random(-4, 4), HT - 0.12, vc.Z + math.random(-4, 4)), C(55, 55, 58), Enum.Material.Metal, folder)
		grate.CanCollide = false
		for i = -1, 1 do
			local slat = block("VentSlat", V3(3.6, 0.06, 0.22), grate.Position + V3(0, -0.12, i * 1.1), C(25, 25, 28), Enum.Material.Metal, folder)
			slat.CanCollide = false
		end
	end
	if L.lightSwitch then placeLightSwitch(decorWalls, folder) end
	startAnnouncements(L)

	-- monsters (more of them when more players are online), capped at CFG.MAX_ENTITIES in total
	local pf = playerFactor()
	local plan, total = {}, 0
	for typeName, count in pairs(L.enemies) do
		local n = ENTITIES[typeName].noScale and count or math.floor(count * pf + 0.5)
		plan[typeName] = n
		total += n
	end
	local capF = (total > CFG.MAX_ENTITIES) and (CFG.MAX_ENTITIES / total) or 1
	for typeName, n0 in pairs(plan) do
		local n = (capF < 1) and math.max(1, math.floor(n0 * capF)) or n0
		pace(40)
		for _ = 1, n do
			local x, z = pickCell(0.3, 1)
			spawnEntity(typeName, x, z)
		end
	end

	folder.Parent = workspace
	applyLighting(L)
	workspace:SetAttribute("LevelName", L.name)
	workspace:SetAttribute("LevelIndex", index)
	workspace:SetAttribute("SpeedMult", L.speedMult)
	workspace:SetAttribute("Ambience", L.ambience)
	Remotes.Archive:FireAllClients(index, L.name, L.class, L.archive)
	workspace:SetAttribute("StaminaMult", L.staminaMult)

	for _, plr in ipairs(Players:GetPlayers()) do
		plr:SetAttribute("Keys", 0)
		local ls = plr:FindFirstChild("leaderstats")
		if ls and ls:FindFirstChild("Level") then ls.Level.Value = index end
		local bestv = ls and ls:FindFirstChild("Best")
		if bestv and index > bestv.Value then bestv.Value = index end
	end
	refreshObjective()
	state.visited[index] = true
	for _, plr in ipairs(Players:GetPlayers()) do
		local d = playerData[plr]
		if d and d.visited then
			d.visited[L.name] = true
			local n = 0
			for _ in pairs(d.visited) do n += 1 end
			plr:SetAttribute("Visited", n)
		end
	end
	state.loading = false
end

local function spawnCFrame()
	local c = cellCenter(state.start[1], state.start[2])
	return CFrame.new(c.X + math.random(-4, 4), 4, c.Z + math.random(-4, 4))
end

advanceLevel = function(targetIndex)
	if state.transitioning then return end
	state.transitioning = true

	local nextIndex = targetIndex or (state.index + 1)
	local won = (not targetIndex) and nextIndex > #LEVELS
	if won then
		state.loops += 1
		nextIndex = 1
	end
	local L = LEVELS[nextIndex]
	if won then
		local found = 0
		for _ in pairs(state.notes) do found += 1 end
		if found >= TRUE_ENDING_NOTES then
			Remotes.Transition:FireAllClients("TRUE ENDING: THE DOOR KEEPER",
				"You read the story. The Warden steps aside and the last door opens onto a real sunrise. (Notes " .. found .. "/" .. TOTAL_NOTES .. ")  The maze starts again for anyone who wants more. Loop " .. (state.loops + 1) .. ".")
		else
			Remotes.Transition:FireAllClients("YOU ESCAPED THE BACKROOMS!",
				"...but the door only led back to the start. Find more story notes for the TRUE ending. (Notes " .. found .. "/" .. TOTAL_NOTES .. ")  Loop " .. (state.loops + 1) .. ".")
		end
	else
		Remotes.Transition:FireAllClients(L.name, (L.act and (L.act .. "\n") or "") .. "SURVIVAL CLASS " .. tostring(L.classLabel or L.class) .. "\n" .. L.hint)
	end

	task.wait(1.2) -- screen is black now

	-- v4: freeze everyone in place while the old level is gone and the new one is being built (it now takes a few
	-- frames on big maps), so nobody falls into the void
	local frozen = {}
	for _, plr in ipairs(Players:GetPlayers()) do
		local _, _, root = aliveParts(plr)
		if root then
			root.Anchored = true
			frozen[plr] = root
		end
	end

	local okLoad, errLoad = pcall(loadLevel, nextIndex)
	if not okLoad then
		-- never leave the game stuck in "transitioning": report it and fall back to Level 0
		warn("[Backrooms] loading " .. tostring(L.name) .. " failed: " .. tostring(errLoad))
		state.loading = false
		if nextIndex ~= 1 then
			pcall(loadLevel, 1)
			L, nextIndex = LEVELS[1], 1
		end
	end
	if L.modifier then
		task.delay(5, function()
			if state.index == nextIndex then notifyAll("MODIFIER: " .. L.modifier, 6) end
		end)
	end
	if L.hub then
		task.delay(7, function()
			if state.index == nextIndex then notifyAll("THE TRANSIT HUB: follow the beam of light. Every level you have reached has a portal there.", 7) end
		end)
	end
	local spawnAt = spawnCFrame()
	for _, plr in ipairs(Players:GetPlayers()) do
		pcall(function() plr:RequestStreamAroundAsync(spawnAt.Position, 3) end) -- StreamingEnabled: load the floor first
	end
	for _, plr in ipairs(Players:GetPlayers()) do
		local char, hum = aliveParts(plr)
		if char then
			char:PivotTo(spawnCFrame())
			hum.Health = math.min(hum.MaxHealth, hum.Health + 25)
			plr:SetAttribute("Reserve", math.min(CFG.MAX_RESERVE, (plr:GetAttribute("Reserve") or 0) + 12))
		end
	end
	task.wait(0.3)
	for _, root in pairs(frozen) do
		if root.Parent then root.Anchored = false end
	end
	state.levelReady += 1
	workspace:SetAttribute("LevelReady", state.levelReady) -- the client lifts its title card on this
	state.transitioning = false
end

--========================================================================
-- SAVED STATS: lifetime Kills, Deaths and the deepest level reached ("Best") survive between visits.
-- Uses a DataStore. It fails safe: if DataStores are unavailable (for example Studio without API access
-- enabled) the game simply runs without saving and never overwrites anything.
--========================================================================
local statsStore = nil
pcall(function() statsStore = DataStoreService:GetDataStore("BackroomsStats_v1") end)
local savedStats = {} -- player -> true, but ONLY after their data loaded successfully

local function loadStats(player)
	if not statsStore then return nil end
	local ok, data = pcall(function() return statsStore:GetAsync("p" .. player.UserId) end)
	if not ok then
		warn("[Backrooms] could not load saved stats for " .. player.Name .. ": " .. tostring(data))
		return nil
	end
	savedStats[player] = true
	return type(data) == "table" and data or {}
end

-- v4: UpdateAsync instead of SetAsync. The totals we hold already include what was loaded, so we write them, but we
-- never lower a stored value (protects against a stale server overwriting a newer save) and we merge the
-- "levels reached" lists instead of replacing them.
local function saveStats(player)
	local ls = player:FindFirstChild("leaderstats")
	if not statsStore or not savedStats[player] or not ls then return end
	local function val(name)
		local v = ls:FindFirstChild(name)
		return v and v.Value or 0
	end
	local kills, deaths, best = val("Kills"), val("Deaths"), val("Best")
	local visitedList = {}
	local d = playerData[player]
	if d and d.visited then
		for name in pairs(d.visited) do table.insert(visitedList, name) end
	end
	local ok, err = pcall(function()
		statsStore:UpdateAsync("p" .. player.UserId, function(old)
			old = type(old) == "table" and old or {}
			local merged, seen = {}, {}
			for _, list in ipairs({ type(old.visited) == "table" and old.visited or {}, visitedList }) do
				for _, name in ipairs(list) do
					if type(name) == "string" and not seen[name] then
						seen[name] = true
						table.insert(merged, name)
					end
				end
			end
			return {
				kills = math.max(kills, tonumber(old.kills) or 0),
				deaths = math.max(deaths, tonumber(old.deaths) or 0),
				best = math.max(best, tonumber(old.best) or 0),
				visited = merged,
			}
		end)
	end)
	if not ok then warn("[Backrooms] could not save stats for " .. player.Name .. ": " .. tostring(err)) end
end

task.spawn(function() -- autosave
	while true do
		task.wait(120)
		for _, plr in ipairs(Players:GetPlayers()) do task.spawn(saveStats, plr) end
	end
end)

-- v4: save everybody IN PARALLEL on shutdown (one at a time could run past the ~30 s BindToClose limit)
game:BindToClose(function()
	local pending = 0
	for _, plr in ipairs(Players:GetPlayers()) do
		pending += 1
		task.spawn(function()
			saveStats(plr)
			pending -= 1
		end)
	end
	local start = os.clock()
	while pending > 0 and os.clock() - start < 25 do task.wait(0.1) end
end)

--========================================================================
-- PLAYERS
--========================================================================
local function dropKeys(player, pos)
	local keys = player:GetAttribute("Keys") or 0
	if keys <= 0 then return end
	player:SetAttribute("Keys", 0)
	for _ = 1, keys do
		spawnPickup("Key", pos + V3(math.random(-3, 3), 0, math.random(-3, 3)))
	end
	notifyAll(player.DisplayName .. " dropped " .. keys .. " keycard(s)!", 4)
end

local function onCharacter(player, char)
	local hum = char:WaitForChild("Humanoid")
	local root = char:WaitForChild("HumanoidRootPart")
	hum.MaxHealth = CFG.MAX_HEALTH
	hum.Health = CFG.MAX_HEALTH
	hum.WalkSpeed = CFG.WALK_SPEED
	hum.UseJumpPower = false
	hum.JumpHeight = 3
	local waited = 0
	while (state.loading or state.transitioning) and waited < 20 do -- v4: never spawn into a level that is still building
		waited += task.wait(0.2)
	end
	char:PivotTo(spawnCFrame())

	local ff = Instance.new("ForceField")
	ff.Parent = char
	Debris:AddItem(ff, CFG.SPAWN_PROTECTION)

	player:SetAttribute("FlashOn", false)
	player:SetAttribute("InSafe", false)
	player:SetAttribute("Reserve", math.max(player:GetAttribute("Reserve") or 0, CFG.START_RESERVE))

	hum.Died:Connect(function()
		player:SetAttribute("FlashOn", false)
		local lsd = player:FindFirstChild("leaderstats")
		if lsd and lsd:FindFirstChild("Deaths") then lsd.Deaths.Value += 1 end
		dropKeys(player, root.Position)
	end)

	task.spawn(function() -- give back the guns you already found
		player:WaitForChild("Backpack")
		local data = playerData[player]
		if data then
			for gunName in pairs(data.guns) do giveGun(player, gunName, false) end
		end
	end)
end

local function setupPlayer(player)
	-- late joiners (and the very first player) still get the archive entry of the level already running
	task.delay(4, function()
		local cur = state.level
		if cur and player.Parent then
			Remotes.Archive:FireClient(player, state.index, cur.name, cur.class, cur.archive)
		end
	end)
	playerData[player] = { guns = {}, visited = {} }
	for i in pairs(state.visited) do playerData[player].visited[LEVELS[i].name] = true end
	player.CameraMode = Enum.CameraMode.LockFirstPerson

	-- CATCH-UP KIT for late joiners: every gun from earlier levels + extra ammo
	for i = 1, state.index - 1 do
		local gun = LEVELS[i].gun
		if gun then playerData[player].guns[gun] = true end
	end
	player:SetAttribute("Reserve", math.min(CFG.MAX_RESERVE, CFG.START_RESERVE + CFG.CATCHUP_AMMO * math.max(0, state.index - 1)))
	player:SetAttribute("Battery", CFG.MAX_BATTERY)
	player:SetAttribute("FlashOn", false)
	player:SetAttribute("Keys", 0)
	player:SetAttribute("InSafe", false)

	local ls = Instance.new("Folder")
	ls.Name = "leaderstats"
	local kills = Instance.new("IntValue")
	kills.Name = "Kills"
	kills.Parent = ls
	local level = Instance.new("IntValue")
	level.Name = "Level"
	level.Value = state.index
	level.Parent = ls
	local notesV = Instance.new("IntValue")
	notesV.Name = "Notes"
	notesV.Parent = ls
	local deathsV = Instance.new("IntValue")
	deathsV.Name = "Deaths"
	deathsV.Parent = ls
	local bestV = Instance.new("IntValue")
	bestV.Name = "Best"
	bestV.Value = state.index
	bestV.Parent = ls
	ls.Parent = player

	task.spawn(function() -- bring back the saved lifetime stats + the levels this player has reached before
		local data = loadStats(player)
		if data and player.Parent then
			kills.Value += tonumber(data.kills) or 0
			deathsV.Value += tonumber(data.deaths) or 0
			bestV.Value = math.max(bestV.Value, tonumber(data.best) or 0)
			local pd = playerData[player]
			if pd and type(data.visited) == "table" then
				for _, name in ipairs(data.visited) do
					if type(name) == "string" then pd.visited[name] = true end
				end
				local n = 0
				for _ in pairs(pd.visited) do n += 1 end
				player:SetAttribute("Visited", n)
			end
		end
	end)

	-- v4: late joiners get the story notes the team already found (silently, straight into their journal)
	task.delay(5, function()
		if not player.Parent then return end
		for nid in pairs(state.notes) do
			local lv = LEVELS[nid]
			if lv and lv.note then Remotes.Note:FireClient(player, lv.note.title, lv.note.text, nid, 0, true) end
		end
	end)

	player.CharacterAdded:Connect(function(char) onCharacter(player, char) end)
	if player.Character then task.spawn(onCharacter, player, player.Character) end

	task.delay(3, function()
		if player.Parent then
			notify(player, "You noclipped out of reality... Find the red keycards and put them in the exit door.", 6)
		end
	end)
end

Players.PlayerRemoving:Connect(function(player)
	local _, _, root = aliveParts(player)
	if root then dropKeys(player, root.Position) end
	saveStats(player)
	savedStats[player] = nil
	playerData[player] = nil
end)

--========================================================================
-- REMOTES: shooting, reloading, flashlight
--========================================================================
local function validGun(player, tool)
	if typeof(tool) ~= "Instance" or not tool:IsA("Tool") then return false end
	if not tool:GetAttribute("IsGun") or not GUNS[tool.Name] then return false end
	return tool.Parent == player.Character
end

local function tracer(a, b)
	local d = (b - a).Magnitude
	if d < 1 then return end
	local t = Instance.new("Part")
	t.Anchored = true
	t.CanCollide = false
	t.CanQuery = false
	t.CanTouch = false
	t.CastShadow = false
	t.Material = Enum.Material.Neon
	t.Color = C(255, 225, 150)
	t.Size = V3(0.06, 0.06, d)
	t.CFrame = CFrame.lookAt(a, b) * CFrame.new(0, 0, -d / 2)
	t.Parent = workspace
	Debris:AddItem(t, 0.06)
end

Remotes.Shoot.OnServerEvent:Connect(function(player, tool, origin, direction)
	if typeof(origin) ~= "Vector3" or typeof(direction) ~= "Vector3" then return end
	if not validGun(player, tool) then return end
	local char = aliveParts(player)
	local head = char and char:FindFirstChild("Head")
	if not char or not head then return end

	local g = GUNS[tool.Name]
	if tool:GetAttribute("Reloading") or (tool:GetAttribute("Mag") or 0) <= 0 then return end
	local now = os.clock()
	if now - (lastShot[tool] or 0) < g.fireRate * 0.85 then return end
	lastShot[tool] = now

	if not (direction.Magnitude > 0.01) then return end
	if not ((origin - head.Position).Magnitude < 12) then origin = head.Position end
	direction = direction.Unit

	tool:SetAttribute("Mag", tool:GetAttribute("Mag") - 1)

	local params = RaycastParams.new()
	params.FilterType = Enum.RaycastFilterType.Exclude
	params.FilterDescendantsInstances = { char }

	local handle = tool:FindFirstChild("Handle")
	local muzzle = handle and handle:FindFirstChild("Muzzle")
	local from = muzzle and muzzle.WorldPosition or origin

	local hitAny, killed = false, false
	local lastName, lastRatio = nil, 0
	for _ = 1, g.pellets do
		local spreadCF = CFrame.Angles(
			math.rad((math.random() - 0.5) * 2 * g.spread),
			math.rad((math.random() - 0.5) * 2 * g.spread), 0)
		local dir = (CFrame.lookAt(origin, origin + direction) * spreadCF).LookVector
		local res = workspace:Raycast(origin, dir * g.range, params)
		tracer(from, res and res.Position or (origin + dir * g.range))
		if res then
			-- v4: walk up through nested models (custom/rigged monsters) until we find the monster itself
			local e = nil
			local model = res.Instance:FindFirstAncestorOfClass("Model")
			while model and not e do
				e = state.byModel[model]
				if not e then model = model:FindFirstAncestorOfClass("Model") end
			end
			if e then
				hitAny = true
				e.hp -= g.damage
				lastName, lastRatio = e.type, math.max(0, e.hp) / e.maxhp
				e.alertUntil = now + 8
				if e.cfg.pack then alertPack(e, now) end
				if e.hp <= 0 then
					killed = true
					killEntity(e, player)
				end
			end
		end
	end

	playSound(handle, SOUNDS.Shot, 1, CUSTOM_SHOT and (g.pitch or 1) or 0.55)
	local flash = muzzle and muzzle:FindFirstChild("Flash")
	if flash then
		flash.Enabled = true
		task.delay(0.05, function() flash.Enabled = false end)
	end
	makeNoise(head.Position, g.noise)
	if hitAny then Remotes.HitMarker:FireClient(player, killed, lastName, lastRatio) end
end)

Remotes.Reload.OnServerEvent:Connect(function(player, tool)
	if not validGun(player, tool) then return end
	local g = GUNS[tool.Name]
	local size = tool:GetAttribute("MagSize")
	if tool:GetAttribute("Reloading") or tool:GetAttribute("Mag") >= size then return end
	if (player:GetAttribute("Reserve") or 0) <= 0 then
		notify(player, "No spare ammo!")
		return
	end

	tool:SetAttribute("Reloading", true)
	playSound(tool:FindFirstChild("Handle"), SOUNDS.Reload, 0.8)
	task.wait(g.reload)
	tool:SetAttribute("Reloading", false)
	if tool.Parent ~= player.Character then return end -- you switched weapons: reload cancelled

	local need = size - tool:GetAttribute("Mag")
	local take = math.min(need, player:GetAttribute("Reserve") or 0)
	tool:SetAttribute("Mag", tool:GetAttribute("Mag") + take)
	player:SetAttribute("Reserve", (player:GetAttribute("Reserve") or 0) - take)
end)

Remotes.Flashlight.OnServerEvent:Connect(function(player)
	if player:GetAttribute("FlashOn") then
		player:SetAttribute("FlashOn", false)
	elseif (player:GetAttribute("Battery") or 0) > 0 then
		player:SetAttribute("FlashOn", true)
	else
		notify(player, "Battery is dead. Find a battery!")
	end
end)

task.spawn(function() -- flashlight battery drain
	while true do
		task.wait(1)
		for _, plr in ipairs(Players:GetPlayers()) do
			if plr:GetAttribute("FlashOn") then
				local b = math.max(0, (plr:GetAttribute("Battery") or 0) - CFG.BATTERY_DRAIN * (state.level and state.level.batteryMult or 1))
				plr:SetAttribute("Battery", b)
				if b <= 0 then
					plr:SetAttribute("FlashOn", false)
					notify(plr, "Flashlight died! Find a battery.")
				end
			end
		end
	end
end)

--========================================================================
-- START THE GAME
--========================================================================
Players.RespawnTime = CFG.RESPAWN_TIME
loadLevel(CFG.START_LEVEL)

for _, plr in ipairs(Players:GetPlayers()) do setupPlayer(plr) end
Players.PlayerAdded:Connect(setupPlayer)
