--[[
	BACKROOMS: LOST LEVELS  -  CLIENT SCRIPT
	WHERE TO PUT IT:  StarterPlayer > StarterPlayerScripts  (a LocalScript named BackroomsClient)
	NEEDS:            BackroomsServer (Script in ServerScriptService). BackroomsAssets (ReplicatedStorage) is optional.

	CONTROLS
	  Mouse / tap     shoot (hold for automatic guns)     R            reload
	  F               flashlight on/off                   Left Shift   sprint (uses stamina)
	  J               journal (story notes + field archive)  E (hold)  use doors, pick things up
	  Gamepad: R2 shoot, X reload, Y flashlight, L3 sprint, Select = journal.  Touch: on-screen buttons.

	WHAT THIS SCRIPT DOES (everything the server leaves to the client)
	  HUD: health, stamina, flashlight battery, keycards, ammo + reload, level name / act / objective,
	       notifications, intercom subtitles, safe-room banner, blackout warning, hit markers + monster health.
	  Flashlight (yours follows the camera, other players' come out of their heads).
	  Guns: fires the server's Shoot/Reload remotes, with fire-rate, auto fire and camera recoil.
	  Atmosphere: walking bob, sprint sway, flickering lamps, blackout darkness, chase music + red pulse when hunted,
	              heartbeat when something is close, per-level ambience loop.
	  Monster animation: drives the Motor6D joints that BackroomsMonsters puts in every rig.
	  Screens: level title cards, death screen, the normal ending and the TRUE ending.
]]

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")
local UserInputService = game:GetService("UserInputService")
local TweenService = game:GetService("TweenService")
local CollectionService = game:GetService("CollectionService")
local Lighting = game:GetService("Lighting")
local SoundService = game:GetService("SoundService")

local player = Players.LocalPlayer
local camera = workspace.CurrentCamera
local Remotes = ReplicatedStorage:WaitForChild("Remotes")

--========================================================================
-- SETTINGS  (keep WALK_SPEED the same as the server's CFG.WALK_SPEED)
--========================================================================
local CFG = {
	WALK_SPEED = 12,
	SPRINT_SPEED = 20,
	STAMINA_MAX = 100,
	STAMINA_DRAIN = 22,     -- per second while sprinting
	STAMINA_REGEN = 15,     -- per second while not sprinting (times the level's StaminaMult)
	STAMINA_DELAY = 0.9,    -- seconds after sprinting before stamina comes back
	EXHAUSTED_AT = 25,      -- after running dry you must recover to this before sprinting again
	BOB = true,             -- walking camera bob
	ANIMATE_RANGE = 170,    -- monsters further away than this are not animated (saves FPS)
	FLASH_RANGE = 60,
	FLASH_ANGLE = 55,
	FLASH_BRIGHTNESS = 3,
}

--========================================================================
-- ASSETS
--========================================================================
local ASSETS = { Sounds = {}, Textures = {} }
do
	local mod = ReplicatedStorage:WaitForChild("BackroomsAssets", 3)
	if mod and mod:IsA("ModuleScript") then
		local ok, res = pcall(require, mod)
		if ok and type(res) == "table" then ASSETS = res end
	end
end
local function assetId(v)
	if v == nil then return "" end
	if type(v) == "number" then return string.format("rbxassetid://%d", v) end
	v = string.gsub(tostring(v), "%s+", "")
	if v == "" then return "" end
	if tonumber(v) then return "rbxassetid://" .. v end
	return v
end
local function snd(key, fallback)
	local id = assetId(ASSETS.Sounds and ASSETS.Sounds[key])
	if id == "" then return fallback or "" end
	return id
end

local function makeSound(id, volume, looped, name)
	local s = Instance.new("Sound")
	s.Name = name or "Sfx"
	s.SoundId = id
	s.Volume = volume or 0.5
	s.Looped = looped or false
	s.Parent = SoundService
	return s
end
local function playOnce(id, volume, speed)
	if not id or id == "" then return end
	local s = makeSound(id, volume or 0.6, false)
	s.PlaybackSpeed = speed or 1
	s:Play()
	s.Ended:Connect(function() s:Destroy() end)
	task.delay(12, function() if s.Parent then s:Destroy() end end)
end

local SFX = {
	Chime = snd("Chime", "rbxasset://sounds/electronicpingshort.wav"),
	Click = snd("Click", "rbxasset://sounds/snap.mp3"),
	Hit = snd("HitMarker", "rbxasset://sounds/electronicpingshort.wav"),
	Death = snd("Death"), Ending = snd("Ending"), TrueEnding = snd("TrueEnding"),
	Breath = snd("Breath"), Footstep = snd("Footstep"),
}
local chaseLoop = makeSound(snd("Chase"), 0, true, "ChaseMusic")
local heartLoop = makeSound(snd("Heartbeat"), 0, true, "Heartbeat")
local ambLoop = makeSound("", 0.35, true, "Ambience")
if chaseLoop.SoundId ~= "" then chaseLoop:Play() end
if heartLoop.SoundId ~= "" then heartLoop:Play() end

--========================================================================
-- UI HELPERS
--========================================================================
local function new(class, props, parent)
	local o = Instance.new(class)
	for k, v in pairs(props) do
		(o :: any)[k] = v
	end
	if parent then o.Parent = parent end
	return o
end
local function C(r, g, b) return Color3.fromRGB(r, g, b) end
local FONT = Enum.Font.GothamMedium
local FONT_B = Enum.Font.GothamBold
local MONO = Enum.Font.Code

local gui = new("ScreenGui", { Name = "BackroomsHUD", ResetOnSpawn = false, IgnoreGuiInset = true, DisplayOrder = 5,
	ZIndexBehavior = Enum.ZIndexBehavior.Sibling }, player:WaitForChild("PlayerGui"))

local function label(parent, props)
	local base = { BackgroundTransparency = 1, Font = FONT, TextColor3 = C(235, 230, 210), TextStrokeTransparency = 0.5,
		TextXAlignment = Enum.TextXAlignment.Left, TextScaled = false, TextSize = 16, Text = "" }
	for k, v in pairs(props) do base[k] = v end
	return new("TextLabel", base, parent)
end
local function corner(parent, r) new("UICorner", { CornerRadius = UDim.new(0, r or 6) }, parent) end

-- a horizontal bar: returns setter(fraction, text)
local function bar(parent, pos, color, title)
	local frame = new("Frame", { Position = pos, Size = UDim2.fromOffset(230, 16), BackgroundColor3 = C(15, 15, 15),
		BackgroundTransparency = 0.35, BorderSizePixel = 0 }, parent)
	corner(frame, 4)
	local fill = new("Frame", { Size = UDim2.fromScale(1, 1), BackgroundColor3 = color, BorderSizePixel = 0 }, frame)
	corner(fill, 4)
	local txt = label(frame, { Size = UDim2.fromScale(1, 1), Position = UDim2.fromOffset(6, 0), TextSize = 12, Font = FONT_B,
		Text = title, TextColor3 = C(255, 255, 255), TextStrokeTransparency = 0.3 })
	return function(f, text)
		f = math.clamp(f, 0, 1)
		fill.Size = UDim2.fromScale(f, 1)
		txt.Text = text or title
	end, fill
end

--========================================================================
-- HUD LAYOUT
--========================================================================
-- top-left: level + objective
local topLeft = new("Frame", { Position = UDim2.fromOffset(18, 46), Size = UDim2.fromOffset(520, 90), BackgroundTransparency = 1 }, gui)
local levelLabel = label(topLeft, { Size = UDim2.new(1, 0, 0, 24), Font = FONT_B, TextSize = 20, Text = "" })
local actLabel = label(topLeft, { Position = UDim2.fromOffset(0, 24), Size = UDim2.new(1, 0, 0, 16), TextSize = 13, TextColor3 = C(190, 180, 150) })
local objLabel = label(topLeft, { Position = UDim2.fromOffset(0, 44), Size = UDim2.new(1, 0, 0, 40), TextSize = 15, TextWrapped = true,
	TextYAlignment = Enum.TextYAlignment.Top, TextColor3 = C(255, 225, 140) })

-- bottom-left: vitals
local vitals = new("Frame", { AnchorPoint = Vector2.new(0, 1), Position = UDim2.new(0, 18, 1, -18), Size = UDim2.fromOffset(240, 110),
	BackgroundTransparency = 1 }, gui)
local setHealth = bar(vitals, UDim2.fromOffset(0, 0), C(200, 45, 45), "HEALTH")
local setStamina = bar(vitals, UDim2.fromOffset(0, 22), C(90, 170, 255), "STAMINA")
local setBattery, batteryFill = bar(vitals, UDim2.fromOffset(0, 44), C(255, 210, 60), "FLASHLIGHT")
local keysLabel = label(vitals, { Position = UDim2.fromOffset(0, 68), Size = UDim2.fromOffset(240, 18), Font = FONT_B, TextSize = 15,
	TextColor3 = C(255, 90, 90), Text = "" })
local notesLabel = label(vitals, { Position = UDim2.fromOffset(0, 88), Size = UDim2.fromOffset(240, 18), TextSize = 13,
	TextColor3 = C(220, 215, 190), Text = "JOURNAL [J]: 0 notes" })

-- bottom-right: ammo
local ammoFrame = new("Frame", { AnchorPoint = Vector2.new(1, 1), Position = UDim2.new(1, -22, 1, -22), Size = UDim2.fromOffset(220, 70),
	BackgroundTransparency = 1, Visible = false }, gui)
local gunLabel = label(ammoFrame, { Size = UDim2.new(1, 0, 0, 18), TextXAlignment = Enum.TextXAlignment.Right, TextSize = 14,
	TextColor3 = C(200, 200, 200) })
local ammoLabel = label(ammoFrame, { Position = UDim2.fromOffset(0, 18), Size = UDim2.new(1, 0, 0, 34), Font = FONT_B, TextSize = 30,
	TextXAlignment = Enum.TextXAlignment.Right, Text = "0 / 0" })
local reloadLabel = label(ammoFrame, { Position = UDim2.fromOffset(0, 52), Size = UDim2.new(1, 0, 0, 16), TextSize = 13,
	TextXAlignment = Enum.TextXAlignment.Right, TextColor3 = C(255, 200, 80), Text = "" })

-- crosshair + hit marker + monster health
local cross = new("Frame", { AnchorPoint = Vector2.new(0.5, 0.5), Position = UDim2.fromScale(0.5, 0.5), Size = UDim2.fromOffset(4, 4),
	BackgroundColor3 = C(255, 255, 255), BackgroundTransparency = 0.25, BorderSizePixel = 0 }, gui)
corner(cross, 2)
local hitMark = label(gui, { AnchorPoint = Vector2.new(0.5, 0.5), Position = UDim2.fromScale(0.5, 0.5), Size = UDim2.fromOffset(40, 40),
	Text = "X", Font = FONT_B, TextSize = 26, TextXAlignment = Enum.TextXAlignment.Center, TextTransparency = 1, TextStrokeTransparency = 1 })
local enemyFrame = new("Frame", { AnchorPoint = Vector2.new(0.5, 0), Position = UDim2.new(0.5, 0, 0.5, 34), Size = UDim2.fromOffset(200, 26),
	BackgroundTransparency = 1, Visible = false }, gui)
local enemyName = label(enemyFrame, { Size = UDim2.new(1, 0, 0, 14), TextSize = 12, Font = FONT_B, TextXAlignment = Enum.TextXAlignment.Center })
local enemyBarBg = new("Frame", { Position = UDim2.fromOffset(0, 16), Size = UDim2.new(1, 0, 0, 6), BackgroundColor3 = C(20, 20, 20),
	BackgroundTransparency = 0.3, BorderSizePixel = 0 }, enemyFrame)
local enemyBar = new("Frame", { Size = UDim2.fromScale(1, 1), BackgroundColor3 = C(255, 70, 50), BorderSizePixel = 0 }, enemyBarBg)

-- banners
local safeBanner = label(gui, { AnchorPoint = Vector2.new(0.5, 0), Position = UDim2.new(0.5, 0, 0, 46), Size = UDim2.fromOffset(360, 26),
	Font = FONT_B, TextSize = 18, TextXAlignment = Enum.TextXAlignment.Center, TextColor3 = C(90, 255, 150),
	Text = "SAFE ROOM  -  monsters can't reach you", Visible = false })
local blackoutBanner = label(gui, { AnchorPoint = Vector2.new(0.5, 0), Position = UDim2.new(0.5, 0, 0, 74), Size = UDim2.fromOffset(360, 26),
	Font = FONT_B, TextSize = 20, TextXAlignment = Enum.TextXAlignment.Center, TextColor3 = C(255, 60, 60),
	Text = "BLACKOUT", Visible = false })

-- notifications (stacked toasts, top centre)
local toastHolder = new("Frame", { AnchorPoint = Vector2.new(0.5, 0), Position = UDim2.new(0.5, 0, 0, 108), Size = UDim2.fromOffset(620, 300),
	BackgroundTransparency = 1 }, gui)
new("UIListLayout", { Padding = UDim.new(0, 6), HorizontalAlignment = Enum.HorizontalAlignment.Center, SortOrder = Enum.SortOrder.LayoutOrder }, toastHolder)
local toastCount = 0
local function toast(text, secs, color)
	toastCount += 1
	local box = new("Frame", { Size = UDim2.fromOffset(600, 0), AutomaticSize = Enum.AutomaticSize.Y, BackgroundColor3 = C(10, 10, 10),
		BackgroundTransparency = 0.35, LayoutOrder = toastCount, BorderSizePixel = 0 }, toastHolder)
	corner(box, 6)
	new("UIPadding", { PaddingTop = UDim.new(0, 6), PaddingBottom = UDim.new(0, 6), PaddingLeft = UDim.new(0, 10), PaddingRight = UDim.new(0, 10) }, box)
	local t = label(box, { Size = UDim2.new(1, 0, 0, 0), AutomaticSize = Enum.AutomaticSize.Y, TextWrapped = true, TextSize = 16,
		TextXAlignment = Enum.TextXAlignment.Center, Text = text, TextColor3 = color or C(240, 235, 215) })
	local kids = 0
	for _, ch in ipairs(toastHolder:GetChildren()) do if ch:IsA("Frame") then kids += 1 end end
	if kids > 4 then
		for _, ch in ipairs(toastHolder:GetChildren()) do
			if ch:IsA("Frame") and ch ~= box then
				ch:Destroy()
				break
			end
		end
	end
	task.delay(secs or 3, function()
		if not box.Parent then return end
		TweenService:Create(box, TweenInfo.new(0.4), { BackgroundTransparency = 1 }):Play()
		TweenService:Create(t, TweenInfo.new(0.4), { TextTransparency = 1, TextStrokeTransparency = 1 }):Play()
		task.wait(0.45)
		box:Destroy()
	end)
end

-- intercom subtitles (bottom centre)
local paLabel = label(gui, { AnchorPoint = Vector2.new(0.5, 1), Position = UDim2.new(0.5, 0, 1, -130), Size = UDim2.fromOffset(700, 60),
	TextWrapped = true, TextSize = 18, Font = MONO, TextXAlignment = Enum.TextXAlignment.Center, TextColor3 = C(180, 230, 255),
	BackgroundColor3 = C(0, 0, 0), BackgroundTransparency = 1, Text = "", TextTransparency = 1, TextStrokeTransparency = 1 })

-- edge vignette made of four gradient frames (damage flash, chase pulse, blackout)
local vignette = new("Frame", { Size = UDim2.fromScale(1, 1), BackgroundTransparency = 1, ZIndex = 0 }, gui)
local vigEdges = {}
for i, spec in ipairs({
	{ UDim2.fromScale(1, 0.35), UDim2.fromScale(0, 0), 90 },
	{ UDim2.fromScale(1, 0.35), UDim2.fromScale(0, 0.65), -90 },
	{ UDim2.fromScale(0.3, 1), UDim2.fromScale(0, 0), 0 },
	{ UDim2.fromScale(0.3, 1), UDim2.fromScale(0.7, 0), 180 },
}) do
	local f = new("Frame", { Size = spec[1], Position = spec[2], BackgroundColor3 = C(0, 0, 0), BorderSizePixel = 0, BackgroundTransparency = 0 }, vignette)
	new("UIGradient", { Rotation = spec[3], Transparency = NumberSequence.new({
		NumberSequenceKeypoint.new(0, 0), NumberSequenceKeypoint.new(1, 1) }) }, f)
	vigEdges[i] = f
end
local vigState = { dark = 0.55, red = 0, flash = 0 }
local function setVignette()
	local redAmt = math.clamp(math.max(vigState.red, vigState.flash), 0, 1)
	local col = C(0, 0, 0):Lerp(C(150, 0, 0), redAmt)
	local transp = 1 - math.clamp(math.max(vigState.dark, redAmt * 0.9), 0, 1)
	for _, f in ipairs(vigEdges) do
		f.BackgroundColor3 = col
		f.BackgroundTransparency = transp
	end
end

-- full-screen overlays
local fader = new("Frame", { Size = UDim2.fromScale(1, 1), BackgroundColor3 = C(0, 0, 0), BackgroundTransparency = 1, ZIndex = 50, BorderSizePixel = 0 }, gui)
local cardTitle = label(fader, { AnchorPoint = Vector2.new(0.5, 0.5), Position = UDim2.fromScale(0.5, 0.42), Size = UDim2.new(0.9, 0, 0, 60),
	Font = FONT_B, TextSize = 40, TextXAlignment = Enum.TextXAlignment.Center, TextColor3 = C(245, 230, 170), TextTransparency = 1,
	TextStrokeTransparency = 1, ZIndex = 51, TextWrapped = true })
local cardSub = label(fader, { AnchorPoint = Vector2.new(0.5, 0), Position = UDim2.fromScale(0.5, 0.5), Size = UDim2.new(0.7, 0, 0, 160),
	TextSize = 18, TextXAlignment = Enum.TextXAlignment.Center, TextYAlignment = Enum.TextYAlignment.Top, TextWrapped = true,
	TextColor3 = C(210, 205, 190), TextTransparency = 1, TextStrokeTransparency = 1, ZIndex = 51 })
local sunrise = new("Frame", { Size = UDim2.fromScale(1, 1), BackgroundColor3 = C(255, 255, 255), BackgroundTransparency = 1, ZIndex = 49, BorderSizePixel = 0 }, gui)
new("UIGradient", { Rotation = 90, Color = ColorSequence.new({
	ColorSequenceKeypoint.new(0, C(40, 60, 140)), ColorSequenceKeypoint.new(0.55, C(255, 150, 90)), ColorSequenceKeypoint.new(1, C(255, 230, 160)) }) }, sunrise)

local deathFrame = new("Frame", { Size = UDim2.fromScale(1, 1), BackgroundColor3 = C(60, 0, 0), BackgroundTransparency = 1, ZIndex = 40,
	BorderSizePixel = 0, Visible = false }, gui)
label(deathFrame, { AnchorPoint = Vector2.new(0.5, 0.5), Position = UDim2.fromScale(0.5, 0.45), Size = UDim2.new(1, 0, 0, 60),
	Font = FONT_B, TextSize = 46, TextXAlignment = Enum.TextXAlignment.Center, TextColor3 = C(255, 60, 60), Text = "YOU DIED", ZIndex = 41 })
local deathSub = label(deathFrame, { AnchorPoint = Vector2.new(0.5, 0), Position = UDim2.fromScale(0.5, 0.52), Size = UDim2.new(1, 0, 0, 30),
	TextSize = 18, TextXAlignment = Enum.TextXAlignment.Center, ZIndex = 41 })

--========================================================================
-- JOURNAL (story notes + field archive)
--========================================================================
local notes, noteOrder = {}, {}
local archive, archiveOrder = {}, {}
local journalOpen = false
local journal = new("Frame", { AnchorPoint = Vector2.new(0.5, 0.5), Position = UDim2.fromScale(0.5, 0.5), Size = UDim2.fromOffset(760, 460),
	BackgroundColor3 = C(28, 25, 18), BackgroundTransparency = 0.05, Visible = false, ZIndex = 30, BorderSizePixel = 0 }, gui)
corner(journal, 8)
new("UIStroke", { Color = C(120, 105, 70), Thickness = 2 }, journal)
-- a modal button frees the mouse in first person while the journal is open
local modal = new("TextButton", { Size = UDim2.fromScale(0, 0), BackgroundTransparency = 1, Text = "", Modal = true, ZIndex = 30 }, journal)
label(journal, { Position = UDim2.fromOffset(16, 10), Size = UDim2.new(1, -32, 0, 28), Font = FONT_B, TextSize = 22,
	Text = "JOURNAL", ZIndex = 31, TextColor3 = C(245, 230, 180) })
local tabNotes = new("TextButton", { Position = UDim2.fromOffset(16, 44), Size = UDim2.fromOffset(150, 26), Text = "STORY NOTES",
	Font = FONT_B, TextSize = 14, BackgroundColor3 = C(80, 70, 45), TextColor3 = C(255, 245, 210), ZIndex = 31, AutoButtonColor = true }, journal)
corner(tabNotes, 4)
local tabArchive = new("TextButton", { Position = UDim2.fromOffset(174, 44), Size = UDim2.fromOffset(150, 26), Text = "FIELD ARCHIVE",
	Font = FONT_B, TextSize = 14, BackgroundColor3 = C(50, 45, 32), TextColor3 = C(220, 210, 180), ZIndex = 31, AutoButtonColor = true }, journal)
corner(tabArchive, 4)
local closeBtn = new("TextButton", { AnchorPoint = Vector2.new(1, 0), Position = UDim2.new(1, -12, 0, 10), Size = UDim2.fromOffset(28, 28),
	Text = "X", Font = FONT_B, TextSize = 16, BackgroundColor3 = C(90, 40, 30), TextColor3 = C(255, 230, 220), ZIndex = 31 }, journal)
corner(closeBtn, 4)
local listFrame = new("ScrollingFrame", { Position = UDim2.fromOffset(16, 80), Size = UDim2.new(0, 240, 1, -96), BackgroundColor3 = C(18, 16, 12),
	BackgroundTransparency = 0.2, ScrollBarThickness = 6, CanvasSize = UDim2.new(), AutomaticCanvasSize = Enum.AutomaticSize.Y,
	ZIndex = 31, BorderSizePixel = 0 }, journal)
new("UIListLayout", { Padding = UDim.new(0, 4), SortOrder = Enum.SortOrder.LayoutOrder }, listFrame)
local readFrame = new("ScrollingFrame", { Position = UDim2.fromOffset(268, 80), Size = UDim2.new(1, -284, 1, -96), BackgroundColor3 = C(235, 225, 195),
	ScrollBarThickness = 6, CanvasSize = UDim2.new(), AutomaticCanvasSize = Enum.AutomaticSize.Y, ZIndex = 31, BorderSizePixel = 0 }, journal)
new("UIPadding", { PaddingTop = UDim.new(0, 12), PaddingLeft = UDim.new(0, 14), PaddingRight = UDim.new(0, 14), PaddingBottom = UDim.new(0, 12) }, readFrame)
local readTitle = label(readFrame, { Size = UDim2.new(1, 0, 0, 0), AutomaticSize = Enum.AutomaticSize.Y, TextWrapped = true, Font = FONT_B,
	TextSize = 18, TextColor3 = C(50, 35, 20), TextStrokeTransparency = 1, ZIndex = 32 })
local readBody = label(readFrame, { Position = UDim2.fromOffset(0, 40), Size = UDim2.new(1, 0, 0, 0), AutomaticSize = Enum.AutomaticSize.Y,
	TextWrapped = true, Font = Enum.Font.SourceSans, TextSize = 19, TextColor3 = C(40, 30, 20), TextStrokeTransparency = 1,
	TextYAlignment = Enum.TextYAlignment.Top, ZIndex = 32 })
local journalTab = "notes"

local function showEntry(title, body)
	readTitle.Text = title
	readBody.Text = body
	readFrame.CanvasPosition = Vector2.zero
end

local function refreshJournal()
	for _, ch in ipairs(listFrame:GetChildren()) do
		if ch:IsA("TextButton") then ch:Destroy() end
	end
	tabNotes.BackgroundColor3 = journalTab == "notes" and C(80, 70, 45) or C(50, 45, 32)
	tabArchive.BackgroundColor3 = journalTab == "archive" and C(80, 70, 45) or C(50, 45, 32)
	local order, data = noteOrder, notes
	if journalTab == "archive" then order, data = archiveOrder, archive end
	if #order == 0 then
		showEntry(journalTab == "notes" and "No notes yet" or "No entries yet",
			journalTab == "notes" and "Story notes lie somewhere in every level (they glow pale white). Find most of them before the last door for the TRUE ending."
				or "Each level you reach adds its field-guide entry here.")
		return
	end
	for i, key in ipairs(order) do
		local entry = data[key]
		local b = new("TextButton", { Size = UDim2.new(1, -8, 0, 34), LayoutOrder = i, Text = entry.short, TextWrapped = true,
			Font = FONT, TextSize = 13, TextXAlignment = Enum.TextXAlignment.Left, BackgroundColor3 = C(45, 40, 28),
			TextColor3 = C(235, 225, 195), ZIndex = 32, AutoButtonColor = true }, listFrame)
		new("UIPadding", { PaddingLeft = UDim.new(0, 6) }, b)
		b.MouseButton1Click:Connect(function() showEntry(entry.title, entry.body) end)
	end
	local last = data[order[#order]]
	showEntry(last.title, last.body)
end

local function setJournal(open)
	journalOpen = open
	journal.Visible = open
	modal.Visible = open
	if open then refreshJournal() end
end
tabNotes.MouseButton1Click:Connect(function()
	journalTab = "notes"
	refreshJournal()
end)
tabArchive.MouseButton1Click:Connect(function()
	journalTab = "archive"
	refreshJournal()
end)
closeBtn.MouseButton1Click:Connect(function() setJournal(false) end)

--========================================================================
-- TOUCH BUTTONS (only on phones / tablets)
--========================================================================
local touchButtons = {}
local function touchButton(text, pos, cb)
	local b = new("TextButton", { AnchorPoint = Vector2.new(1, 1), Position = pos, Size = UDim2.fromOffset(64, 64), Text = text,
		Font = FONT_B, TextSize = 14, BackgroundColor3 = C(20, 20, 20), BackgroundTransparency = 0.35, TextColor3 = C(240, 240, 240),
		Visible = false, ZIndex = 10 }, gui)
	new("UICorner", { CornerRadius = UDim.new(1, 0) }, b)
	b.Activated:Connect(cb)
	table.insert(touchButtons, b)
	return b
end

--========================================================================
-- STATE
--========================================================================
local stamina = CFG.STAMINA_MAX
local exhausted = false
local sprintHeld = false
local lastSprint = 0
local currentTool = nil
local firing = false
local lastFire = 0
local recoil = 0     -- radians of camera kick still to recover
local wantReload = false
local transitionUntil = 0
local waitingForLevel = false

local function getHum()
	local char = player.Character
	return char and char:FindFirstChildOfClass("Humanoid"), char
end

--========================================================================
-- FLASHLIGHT
--========================================================================
local flashPart = new("Part", { Name = "LocalFlashlight", Size = Vector3.new(0.2, 0.2, 0.2), Transparency = 1, Anchored = true,
	CanCollide = false, CanQuery = false, CanTouch = false, CastShadow = false }, camera)
local flashLight = new("SpotLight", { Range = CFG.FLASH_RANGE, Angle = CFG.FLASH_ANGLE, Brightness = CFG.FLASH_BRIGHTNESS,
	Color = C(255, 244, 220), Shadows = true, Enabled = false, Face = Enum.NormalId.Front }, flashPart)
local flashGlow = new("PointLight", { Range = 7, Brightness = 0.4, Color = C(255, 244, 220), Enabled = false, Shadows = false }, flashPart)

local function toggleFlashlight()
	playOnce(SFX.Click, 0.5, 1.4)
	Remotes.Flashlight:FireServer()
end

-- other players' flashlights: a spot light in their head, built only on this client
local otherLights = {}
local function updateOtherFlashlights()
	for _, plr in ipairs(Players:GetPlayers()) do
		if plr ~= player then
			local head = plr.Character and plr.Character:FindFirstChild("Head")
			local on = plr:GetAttribute("FlashOn") == true and head ~= nil
			local sl = otherLights[plr]
			if on then
				if not sl or sl.Parent ~= head then
					if sl then sl:Destroy() end
					sl = new("SpotLight", { Range = CFG.FLASH_RANGE * 0.8, Angle = CFG.FLASH_ANGLE, Brightness = CFG.FLASH_BRIGHTNESS * 0.8,
						Color = C(255, 244, 220), Shadows = false, Face = Enum.NormalId.Front }, head)
					otherLights[plr] = sl
				end
			elseif sl then
				sl:Destroy()
				otherLights[plr] = nil
			end
		end
	end
end
Players.PlayerRemoving:Connect(function(plr)
	if otherLights[plr] then otherLights[plr]:Destroy() end
	otherLights[plr] = nil
end)

--========================================================================
-- GUNS
--========================================================================
local function isGun(t) return t and t:IsA("Tool") and t:GetAttribute("IsGun") == true end

local function requestReload()
	if not isGun(currentTool) then return end
	if currentTool:GetAttribute("Reloading") then return end
	if (currentTool:GetAttribute("Mag") or 0) >= (currentTool:GetAttribute("MagSize") or 0) then return end
	if (player:GetAttribute("Reserve") or 0) <= 0 then
		toast("No spare ammo!", 2, C(255, 120, 100))
		return
	end
	Remotes.Reload:FireServer(currentTool)
end

local function tryFire()
	local tool = currentTool
	if not isGun(tool) or journalOpen then return false end
	local hum = getHum()
	if not hum or hum.Health <= 0 then return false end
	local now = os.clock()
	local rate = tool:GetAttribute("FireRate") or 0.3
	if now - lastFire < rate then return false end
	if tool:GetAttribute("Reloading") then return false end
	if (tool:GetAttribute("Mag") or 0) <= 0 then
		if not wantReload then
			wantReload = true
			requestReload()
		end
		return false
	end
	lastFire = now
	local cf = camera.CFrame
	Remotes.Shoot:FireServer(tool, cf.Position, cf.LookVector)
	recoil += math.rad(tool:GetAttribute("Recoil") or 2)
	return true
end

local function hookTool(tool)
	if not isGun(tool) then return end
	tool.Activated:Connect(function()
		firing = true
		tryFire()
	end)
	tool.Deactivated:Connect(function() firing = false end)
end

local hooked = setmetatable({}, { __mode = "k" })
local function onCharacterChild(child)
	if child:IsA("Tool") then
		currentTool = child
		wantReload = false
		if not hooked[child] then
			hooked[child] = true
			hookTool(child)
		end
	end
end

--========================================================================
-- INPUT
--========================================================================
UserInputService.InputBegan:Connect(function(input, processed)
	if processed then return end
	local kc = input.KeyCode
	if kc == Enum.KeyCode.F or kc == Enum.KeyCode.ButtonY then
		toggleFlashlight()
	elseif kc == Enum.KeyCode.R or kc == Enum.KeyCode.ButtonX then
		requestReload()
	elseif kc == Enum.KeyCode.LeftShift or kc == Enum.KeyCode.ButtonL3 then
		sprintHeld = true
	elseif kc == Enum.KeyCode.J or kc == Enum.KeyCode.ButtonSelect or kc == Enum.KeyCode.Tab then
		setJournal(not journalOpen)
	elseif kc == Enum.KeyCode.Escape and journalOpen then
		setJournal(false)
	end
end)
UserInputService.InputEnded:Connect(function(input)
	if input.KeyCode == Enum.KeyCode.LeftShift then sprintHeld = false end
	if input.UserInputType == Enum.UserInputType.MouseButton1 then firing = false end
end)

local sprintBtn
if UserInputService.TouchEnabled then
	touchButton("LIGHT", UDim2.new(1, -18, 1, -190), toggleFlashlight)
	touchButton("RELOAD", UDim2.new(1, -90, 1, -190), requestReload)
	touchButton("NOTES", UDim2.new(1, -162, 1, -190), function() setJournal(not journalOpen) end)
	sprintBtn = touchButton("SPRINT", UDim2.new(1, -18, 1, -262), function()
		sprintHeld = not sprintHeld
	end)
	for _, b in ipairs(touchButtons) do b.Visible = true end
end

--========================================================================
-- CHARACTER
--========================================================================
local function onCharacter(char)
	local hum = char:WaitForChild("Humanoid")
	stamina = CFG.STAMINA_MAX
	exhausted = false
	currentTool = nil
	deathFrame.Visible = false
	deathFrame.BackgroundTransparency = 1
	local lastHealth = hum.Health
	hum.HealthChanged:Connect(function(hp)
		if hp < lastHealth - 0.5 then
			vigState.flash = math.clamp((lastHealth - hp) / 30, 0.35, 1)
		end
		lastHealth = hp
	end)
	hum.Died:Connect(function()
		firing = false
		deathFrame.Visible = true
		TweenService:Create(deathFrame, TweenInfo.new(1.2), { BackgroundTransparency = 0.25 }):Play()
		playOnce(SFX.Death, 0.8)
		local t = Players.RespawnTime
		task.spawn(function()
			while t > 0 and deathFrame.Visible do
				deathSub.Text = "Your keycards were dropped where you fell.  Back in " .. math.ceil(t) .. "..."
				task.wait(0.25)
				t -= 0.25
			end
		end)
	end)
	char.ChildAdded:Connect(onCharacterChild)
	char.ChildRemoved:Connect(function(child)
		if child == currentTool then
			currentTool = nil
			firing = false
		end
	end)
	for _, ch in ipairs(char:GetChildren()) do onCharacterChild(ch) end
end
player.CharacterAdded:Connect(onCharacter)
if player.Character then task.spawn(onCharacter, player.Character) end

--========================================================================
-- WORLD: lamps that flicker, ambience, blackout, title text
--========================================================================
local flickerLamps = {}
local function addFlicker(lamp)
	local light = lamp:FindFirstChildOfClass("PointLight")
	if not light then return end
	flickerLamps[lamp] = { light = light, base = light.Brightness, next = os.clock() + math.random() * 3, offUntil = 0 }
end
for _, lamp in ipairs(CollectionService:GetTagged("FlickerLamp")) do addFlicker(lamp) end
CollectionService:GetInstanceAddedSignal("FlickerLamp"):Connect(addFlicker)
CollectionService:GetInstanceRemovedSignal("FlickerLamp"):Connect(function(lamp) flickerLamps[lamp] = nil end)

local function updateFlicker(now)
	if workspace:GetAttribute("Blackout") then return end -- the server owns the lights during a blackout
	local camPos = camera.CFrame.Position
	for lamp, f in pairs(flickerLamps) do
		if not lamp.Parent then
			flickerLamps[lamp] = nil
		elseif (lamp.Position - camPos).Magnitude < 140 then
			if now >= f.next then
				-- a short burst of off/on, then a random quiet spell
				f.offUntil = now + 0.04 + math.random() * 0.12
				f.next = now + ((math.random() < 0.3) and (0.08 + math.random() * 0.15) or (1.5 + math.random() * 5))
			end
			local off = now < f.offUntil
			f.light.Brightness = off and f.base * 0.08 or f.base
			lamp.Transparency = off and 0.6 or 0
		end
	end
end

local fx = Lighting:FindFirstChild("BackroomsClientFX") or new("ColorCorrectionEffect", { Name = "BackroomsClientFX" }, Lighting)
local blur = Lighting:FindFirstChild("BackroomsClientBlur") or new("BlurEffect", { Name = "BackroomsClientBlur", Size = 0 }, Lighting)

local function refreshLevelText()
	local name = workspace:GetAttribute("LevelName") or ""
	levelLabel.Text = string.upper(name)
	objLabel.Text = workspace:GetAttribute("Objective") or ""
end
workspace:GetAttributeChangedSignal("LevelName"):Connect(refreshLevelText)
workspace:GetAttributeChangedSignal("Objective"):Connect(refreshLevelText)
refreshLevelText()

local function refreshAmbience()
	local key = workspace:GetAttribute("Ambience") or "Hum"
	local id = snd(key)
	if ambLoop.SoundId ~= id then
		ambLoop:Stop()
		ambLoop.SoundId = id
		if id ~= "" then ambLoop:Play() end
	end
end
workspace:GetAttributeChangedSignal("Ambience"):Connect(refreshAmbience)
refreshAmbience()

workspace:GetAttributeChangedSignal("Blackout"):Connect(function()
	local on = workspace:GetAttribute("Blackout") == true
	blackoutBanner.Visible = on
	if on then
		TweenService:Create(fx, TweenInfo.new(0.3), { Brightness = -0.12, Saturation = -0.45, Contrast = 0.2 }):Play()
		if not (player:GetAttribute("FlashOn")) then toast("Press F for your flashlight!", 3, C(255, 220, 120)) end
	else
		TweenService:Create(fx, TweenInfo.new(1.5), { Brightness = 0, Saturation = 0, Contrast = 0 }):Play()
	end
end)

--========================================================================
-- MONSTER ANIMATION (drives the Motor6D joints built by BackroomsMonsters)
--========================================================================
local rigCache = setmetatable({}, { __mode = "k" })
local AXES = { X = Vector3.xAxis, Y = Vector3.yAxis, Z = Vector3.zAxis }

local function scanRig(model)
	local joints = {}
	for _, d in ipairs(model:GetDescendants()) do
		if d:IsA("Motor6D") and d:GetAttribute("Anim") then
			table.insert(joints, {
				m = d, kind = d:GetAttribute("Anim"), amp = d:GetAttribute("Amp") or 15, freq = d:GetAttribute("Freq") or 1,
				phase = d:GetAttribute("Phase") or 0, axis = AXES[d:GetAttribute("Axis") or "X"] or Vector3.xAxis,
				reach = d:GetAttribute("Reach") or 0, tw = 0, twTarget = 0, twNext = 0,
			})
		end
	end
	local info = { joints = joints, gait = math.random() * 6, lastPos = nil, speed = 0, n = #model:GetDescendants() }
	rigCache[model] = info
	return info
end

local function animateRigs(dt, now)
	local folder = workspace:FindFirstChild("CurrentLevel")
	local ents = folder and folder:FindFirstChild("Entities")
	if not ents then return end
	local camPos = camera.CFrame.Position
	for _, model in ipairs(ents:GetChildren()) do
		local root = model:IsA("Model") and model.PrimaryPart
		if root and model:GetAttribute("Rig") then
			local pos = root.Position
			if (pos - camPos).Magnitude < CFG.ANIMATE_RANGE then
				local info = rigCache[model]
				if not info or info.n ~= #model:GetDescendants() then info = scanRig(model) end -- (re)scan after streaming
				local flat = Vector3.new(pos.X, 0, pos.Z)
				local v = info.lastPos and (flat - info.lastPos).Magnitude / math.max(dt, 1 / 240) or 0
				info.lastPos = flat
				info.speed += (math.min(v, 40) - info.speed) * math.min(1, dt * 8)
				local speed = info.speed
				info.gait += dt * speed * 0.75
				local move = math.clamp(speed / 6, 0, 1)
				local chase = model:GetAttribute("Chasing") == true
				local quiet = model:GetAttribute("Quiet") == true
				for _, j in ipairs(info.joints) do
					local a = 0
					local kind = j.kind
					if kind == "walk" then
						a = math.sin(info.gait * j.freq + j.phase) * j.amp * move + math.sin(now * 1.3 + j.phase) * j.amp * 0.06
					elseif kind == "knee" then
						a = math.max(0, math.sin(info.gait * j.freq + j.phase)) * j.amp * move
					elseif kind == "arm" then
						a = math.sin(info.gait * j.freq + j.phase) * j.amp * move * (chase and 0.4 or 1) + (chase and j.reach or 0)
							+ math.sin(now * 1.1 + j.phase) * 3
					elseif kind == "sway" then
						a = math.sin(now * j.freq + j.phase) * j.amp * (chase and 1.6 or 1)
					elseif kind == "flap" then
						a = math.sin(now * j.freq + j.phase) * j.amp
					elseif kind == "jaw" then
						if quiet then
							a = 0
						elseif chase then
							a = j.amp * (0.55 + 0.45 * math.sin(now * j.freq))
						else
							a = j.amp * (0.1 + 0.1 * math.sin(now * 1.5 + j.phase))
						end
					elseif kind == "twitch" then
						if now >= j.twNext then
							j.twTarget = (math.random() * 2 - 1)
							j.twNext = now + 0.08 + math.random() * (chase and 0.3 or 0.9)
						end
						j.tw += (j.twTarget - j.tw) * math.min(1, dt * 25)
						a = j.tw * j.amp
					elseif kind == "spin" then
						a = math.deg(now * j.freq + j.phase)
					end
					if kind == "bob" then
						j.m.Transform = CFrame.new(j.axis * math.sin(now * j.freq * (1 + move) + j.phase) * j.amp)
					else
						j.m.Transform = CFrame.fromAxisAngle(j.axis, math.rad(a))
					end
				end
			end
		end
	end
end

--========================================================================
-- DANGER SENSE: chase music, heartbeat, red pulse, camera shake
--========================================================================
local danger = { chase = 0, near = 0 }
local function senseDanger()
	local folder = workspace:FindFirstChild("CurrentLevel")
	local ents = folder and folder:FindFirstChild("Entities")
	local char = player.Character
	local root = char and char:FindFirstChild("HumanoidRootPart")
	local chase, near = 0, 0
	if ents and root then
		for _, model in ipairs(ents:GetChildren()) do
			local pp = model:IsA("Model") and model.PrimaryPart
			if pp then
				local d = (pp.Position - root.Position).Magnitude
				if model:GetAttribute("Chasing") and d < 120 then chase = math.max(chase, 1 - d / 120) + 0.35 end
				if not model:GetAttribute("Quiet") and d < 40 then near = math.max(near, 1 - d / 40) end
			end
		end
	end
	danger.chase = math.clamp(chase, 0, 1)
	danger.near = near
end
task.spawn(function()
	while true do
		pcall(senseDanger)
		task.wait(0.25)
	end
end)

--========================================================================
-- REMOTES
--========================================================================
Remotes.Notify.OnClientEvent:Connect(function(text, secs)
	local col = nil
	local up = string.upper(tostring(text))
	if string.find(up, "BLACKOUT") or string.find(up, "MIMIC") or string.find(up, "SCREAM") or string.find(up, "COMING") then
		col = C(255, 110, 100)
	elseif string.find(up, "SAFE") or string.find(up, "UNLOCKED") then
		col = C(120, 255, 160)
	end
	toast(tostring(text), secs or 3, col)
end)

Remotes.Announce.OnClientEvent:Connect(function(text)
	playOnce(SFX.Chime, 0.6, 0.8)
	task.wait(0.6)
	paLabel.Text = "[INTERCOM]  " .. tostring(text)
	TweenService:Create(paLabel, TweenInfo.new(0.4), { TextTransparency = 0, TextStrokeTransparency = 0.4, BackgroundTransparency = 0.6 }):Play()
	local mine = paLabel.Text
	task.delay(7, function()
		if paLabel.Text == mine then
			TweenService:Create(paLabel, TweenInfo.new(0.8), { TextTransparency = 1, TextStrokeTransparency = 1, BackgroundTransparency = 1 }):Play()
		end
	end)
end)

local hitTween
Remotes.HitMarker.OnClientEvent:Connect(function(killed, name, ratio)
	playOnce(SFX.Hit, 0.35, killed and 0.8 or 1.6)
	hitMark.TextColor3 = killed and C(255, 60, 60) or C(255, 255, 255)
	hitMark.TextTransparency = 0
	hitMark.TextStrokeTransparency = 0.5
	if hitTween then hitTween:Cancel() end
	hitTween = TweenService:Create(hitMark, TweenInfo.new(0.35), { TextTransparency = 1, TextStrokeTransparency = 1 })
	hitTween:Play()
	if name then
		enemyFrame.Visible = true
		enemyName.Text = string.upper(tostring(name)) .. (killed and "  -  DOWN" or "")
		enemyBar.Size = UDim2.fromScale(math.clamp(tonumber(ratio) or 0, 0, 1), 1)
		local stamp = os.clock()
		enemyFrame:SetAttribute("Stamp", stamp)
		task.delay(2.5, function()
			if enemyFrame:GetAttribute("Stamp") == stamp then enemyFrame.Visible = false end
		end)
	end
end)

Remotes.Note.OnClientEvent:Connect(function(title, text, nid, finderId, silent)
	local key = tostring(nid)
	if not notes[key] then
		table.insert(noteOrder, key)
	end
	notes[key] = { title = tostring(title), body = tostring(text), short = tostring(title) }
	notesLabel.Text = "JOURNAL [J]: " .. #noteOrder .. " note" .. (#noteOrder == 1 and "" or "s")
	if silent then return end
	if finderId == player.UserId then
		journalTab = "notes"
		setJournal(true)
		showEntry(tostring(title), tostring(text))
	else
		local finder = Players:GetPlayerByUserId(finderId or 0)
		toast((finder and finder.DisplayName or "Someone") .. " found a note: " .. tostring(title) .. "  (J to read)", 4)
	end
end)

Remotes.Archive.OnClientEvent:Connect(function(index, name, class, text)
	local key = tostring(index)
	if not archive[key] then table.insert(archiveOrder, key) end
	archive[key] = { title = tostring(name) .. "  (Class " .. tostring(class) .. ")", body = tostring(text or ""), short = tostring(name) }
	actLabel.Text = "SURVIVAL CLASS " .. tostring(class)
end)

-- level title cards + endings
local function fadeTo(transp, t)
	TweenService:Create(fader, TweenInfo.new(t), { BackgroundTransparency = transp }):Play()
end
local function showCard(title, sub, t)
	cardTitle.Text = title
	cardSub.Text = sub
	TweenService:Create(cardTitle, TweenInfo.new(t), { TextTransparency = 0, TextStrokeTransparency = 0.6 }):Play()
	TweenService:Create(cardSub, TweenInfo.new(t), { TextTransparency = 0, TextStrokeTransparency = 0.8 }):Play()
end
local function hideCard(t)
	TweenService:Create(cardTitle, TweenInfo.new(t), { TextTransparency = 1, TextStrokeTransparency = 1 }):Play()
	TweenService:Create(cardSub, TweenInfo.new(t), { TextTransparency = 1, TextStrokeTransparency = 1 }):Play()
end

Remotes.Transition.OnClientEvent:Connect(function(title, sub)
	title, sub = tostring(title), tostring(sub or "")
	local trueEnding = string.find(title, "TRUE ENDING", 1, true) ~= nil
	local ending = trueEnding or string.find(title, "ESCAPED", 1, true) ~= nil
	waitingForLevel = true
	setJournal(false)
	firing = false
	fadeTo(0, 0.8)
	local hold = 3.2
	if ending then
		hold = 9
		playOnce(trueEnding and SFX.TrueEnding or SFX.Ending, 0.8)
		if trueEnding then
			TweenService:Create(sunrise, TweenInfo.new(2.5), { BackgroundTransparency = 0 }):Play()
			cardTitle.TextColor3 = C(255, 245, 220)
			cardSub.TextColor3 = C(255, 240, 220)
		else
			cardTitle.TextColor3 = C(220, 220, 220)
			cardSub.TextColor3 = C(190, 190, 190)
		end
		sub = sub .. "\n\nThank you for playing BACKROOMS: LOST LEVELS."
	else
		cardTitle.TextColor3 = C(245, 230, 170)
		cardSub.TextColor3 = C(210, 205, 190)
	end
	task.wait(0.5)
	showCard(string.upper(title), sub, 0.8)
	transitionUntil = os.clock() + hold
	-- wait until the new level is ready (or a safety timeout), and at least `hold` seconds
	local start = os.clock()
	while (waitingForLevel or os.clock() < transitionUntil) and os.clock() - start < 25 do
		task.wait(0.1)
	end
	hideCard(0.6)
	TweenService:Create(sunrise, TweenInfo.new(1), { BackgroundTransparency = 1 }):Play()
	task.wait(0.4)
	fadeTo(1, 1.2)
	waitingForLevel = false
end)
workspace:GetAttributeChangedSignal("LevelReady"):Connect(function() waitingForLevel = false end)
workspace:GetAttributeChangedSignal("LevelIndex"):Connect(function()
	-- older servers without LevelReady: the index change is the signal (plus a small delay for the teleport)
	if workspace:GetAttribute("LevelReady") == nil then
		task.delay(1, function() waitingForLevel = false end)
	end
end)

--========================================================================
-- MAIN LOOP
--========================================================================
local bobT = 0
local shake = 0
RunService:BindToRenderStep("BackroomsCamera", Enum.RenderPriority.Camera.Value + 1, function(dt)
	-- recoil kick (applied after the camera module so it is not overwritten), decays back
	if recoil > 0.0001 then
		local back = math.min(recoil, recoil * dt * 10 + dt * 0.02)
		recoil -= back
	end
	local kick = CFrame.Angles(recoil, 0, 0)
	local jitter = CFrame.identity
	if shake > 0.001 then
		jitter = CFrame.Angles((math.random() - 0.5) * shake, (math.random() - 0.5) * shake, 0)
	end
	camera.CFrame = camera.CFrame * kick * jitter
	flashPart.CFrame = camera.CFrame * CFrame.new(0.6, -0.5, -0.5)
end)

RunService.RenderStepped:Connect(function(dt)
	local now = os.clock()
	local hum = getHum()
	local alive = hum and hum.Health > 0

	-- movement: sprint + stamina + level speed modifier
	local speedMult = workspace:GetAttribute("SpeedMult") or 1
	local stamMult = workspace:GetAttribute("StaminaMult") or 1
	local moving = alive and hum.MoveDirection.Magnitude > 0.1
	local sprinting = alive and sprintHeld and moving and not exhausted and stamina > 0
	if sprinting then
		stamina = math.max(0, stamina - CFG.STAMINA_DRAIN * dt)
		lastSprint = now
		if stamina <= 0 then
			exhausted = true
			playOnce(SFX.Breath, 0.6)
		end
	elseif now - lastSprint > CFG.STAMINA_DELAY then
		stamina = math.min(CFG.STAMINA_MAX, stamina + CFG.STAMINA_REGEN * stamMult * dt)
		if exhausted and stamina >= CFG.EXHAUSTED_AT then exhausted = false end
	end
	if alive then
		local target = (sprinting and CFG.SPRINT_SPEED or CFG.WALK_SPEED) * speedMult
		if math.abs(hum.WalkSpeed - target) > 0.05 then hum.WalkSpeed = target end
		-- camera bob + sprint sway
		if CFG.BOB then
			if moving then
				bobT += dt * (sprinting and 13 or 8.5)
			else
				bobT += dt * 1.2
			end
			local amp = moving and (sprinting and 0.22 or 0.12) or 0.03
			hum.CameraOffset = Vector3.new(math.cos(bobT * 0.5) * amp * 0.8, math.abs(math.sin(bobT)) * amp - amp * 0.5, 0)
		end
	end
	if sprintBtn then sprintBtn.BackgroundColor3 = sprintHeld and C(60, 110, 180) or C(20, 20, 20) end

	-- auto fire while the button is held
	if firing and isGun(currentTool) and currentTool:GetAttribute("Auto") then tryFire() end
	if isGun(currentTool) and (currentTool:GetAttribute("Mag") or 0) > 0 then wantReload = false end

	-- HUD values
	if hum then
		setHealth(hum.Health / math.max(1, hum.MaxHealth), "HEALTH  " .. math.ceil(math.max(0, hum.Health)))
	end
	setStamina(stamina / CFG.STAMINA_MAX, exhausted and "STAMINA  (out of breath)" or "STAMINA")
	local battery = player:GetAttribute("Battery") or 0
	local flashOn = player:GetAttribute("FlashOn") == true
	setBattery(battery / 100, "FLASHLIGHT " .. math.floor(battery) .. "%" .. (flashOn and "  ON" or "  [F]"))
	batteryFill.BackgroundColor3 = battery < 20 and C(255, 90, 60) or C(255, 210, 60)
	local keys = player:GetAttribute("Keys") or 0
	keysLabel.Text = keys > 0 and ("KEYCARDS CARRIED: " .. keys .. "  -> red exit door") or ""
	safeBanner.Visible = player:GetAttribute("InSafe") == true

	if isGun(currentTool) then
		ammoFrame.Visible = true
		gunLabel.Text = string.upper(currentTool.Name)
		local mag, size = currentTool:GetAttribute("Mag") or 0, currentTool:GetAttribute("MagSize") or 0
		ammoLabel.Text = mag .. " / " .. (player:GetAttribute("Reserve") or 0)
		ammoLabel.TextColor3 = (mag == 0) and C(255, 80, 70) or (mag <= size * 0.25 and C(255, 200, 80) or C(235, 230, 210))
		reloadLabel.Text = currentTool:GetAttribute("Reloading") and "RELOADING..." or (mag == 0 and "EMPTY - press R" or "")
	else
		ammoFrame.Visible = false
	end

	-- flashlight (yours)
	flashLight.Enabled = flashOn and alive == true
	flashGlow.Enabled = flashLight.Enabled
	if flashOn and battery < 15 then -- dying battery flickers
		flashLight.Brightness = (math.random() < 0.12) and 0.3 or CFG.FLASH_BRIGHTNESS * (0.5 + battery / 30)
	else
		flashLight.Brightness = CFG.FLASH_BRIGHTNESS
	end

	-- atmosphere
	updateFlicker(now)
	vigState.flash = math.max(0, vigState.flash - dt * 1.6)
	local blackout = workspace:GetAttribute("Blackout") == true
	local pulse = danger.chase > 0 and (0.5 + 0.5 * math.sin(now * 7)) * danger.chase * 0.55 or 0
	local lowHp = (hum and hum.Health > 0 and hum.Health < 35) and (0.25 + 0.15 * math.sin(now * 5)) or 0
	vigState.red = math.max(pulse, lowHp)
	vigState.dark = blackout and 0.85 or (player:GetAttribute("InSafe") and 0.35 or 0.55)
	setVignette()
	shake = danger.near * 0.012 + (blackout and 0.002 or 0)
	blur.Size = (hum and hum.Health > 0 and hum.Health < 20) and 6 or 0
	local wantChase = danger.chase * 0.6
	chaseLoop.Volume += (wantChase - chaseLoop.Volume) * math.min(1, dt * 2)
	local wantHeart = math.max(danger.near, lowHp > 0 and 0.6 or 0) * 0.8
	heartLoop.Volume += (wantHeart - heartLoop.Volume) * math.min(1, dt * 3)
	heartLoop.PlaybackSpeed = 1 + danger.near * 0.5
end)

-- monster joints: set Transform before physics/render each frame
RunService.Stepped:Connect(function(_, dt)
	local ok, err = pcall(animateRigs, dt, os.clock())
	if not ok then warn("[BackroomsClient] animation: " .. tostring(err)) end
end)

task.spawn(function()
	while true do
		task.wait(0.3)
		updateOtherFlashlights()
	end
end)

-- first-time help
task.delay(6, function()
	toast("F flashlight   SHIFT sprint   R reload   J journal   hold E on doors", 7, C(200, 220, 255))
end)
