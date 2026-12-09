--[[
	BackroomsMonsters  (ModuleScript)
	WHERE TO PUT IT:  ServerStorage  (named exactly BackroomsMonsters)

	Builds every monster of BackroomsServer as a jointed, part-built rig (no meshes, no uploads needed):
	  Wanderer, Hound, Smiler, Mimic, Shrieker, Deathmoth, Partygoer, Warden, Duller, SkinStealer, Faceling, Clump

	HOW IT PLUGS IN (contract with BackroomsServer):
	  M.has(name)              -> true if a rig exists for that monster type
	  M.build(name, model, hit) -> builds the rig inside `model`, around the anchored, invisible `hit` part
	                              (hit = model.PrimaryPart, centred at (0, height/2, 0), monster faces -Z). Returns true.
	  * Every visible part is a DIRECT child of the model (the server looks parts up by name:
	    Duller "Body" + "Puddle", SkinStealer "Skin" + "Eye" + "Reveal", Faceling "Mouth").
	  * Visible parts are unanchored, massless, CanCollide/CanQuery off, and held to the anchored hitbox with Motor6Ds,
	    so the server just moves the hitbox (PivotTo) and bullets hit the hitbox.
	  * Joints that should move carry attributes for the BackroomsClient animator:
	      Anim  = "walk" | "knee" | "arm" | "sway" | "flap" | "jaw" | "twitch" | "bob" | "spin"
	      Amp   = degrees (studs for "bob")    Freq = speed multiplier    Phase = radians
	      Axis  = "X" (pitch, default) | "Y" (yaw) | "Z" (roll)          Reach = extra degrees while chasing ("arm")
	    The client sets Motor6D.Transform locally every frame, so animation costs the server nothing.
]]

local M = {}

local V3 = Vector3.new
local CF = CFrame.new
local ANG = CFrame.Angles
local MAT = Enum.Material
local BALL, CYL = Enum.PartType.Ball, Enum.PartType.Cylinder
local function C(r, g, b) return Color3.fromRGB(r, g, b) end
local rad = math.rad

--========================================================================
-- RIG HELPERS
--========================================================================
local Rig = {}
Rig.__index = Rig

local function newRig(model, hit)
	return setmetatable({ model = model, hit = hit }, Rig)
end

-- a loose part (positioned in model space: feet at y = 0, facing -Z)
function Rig:part(name, size, cf, color, mat, shape)
	local p = Instance.new("Part")
	p.Name = name
	if shape then p.Shape = shape end
	p.Size = size
	p.CFrame = cf
	p.Color = color
	p.Material = mat or MAT.SmoothPlastic
	p.TopSurface = Enum.SurfaceType.Smooth
	p.BottomSurface = Enum.SurfaceType.Smooth
	p.Anchored = false
	p.CanCollide = false
	p.CanTouch = false
	p.CanQuery = false
	p.Massless = true
	p.Parent = self.model
	return p
end

-- Motor6D between two parts, pivoting at `pivot` (a Vector3 in model space or a CFrame)
function Rig:joint(p0, p1, pivot, anim, amp, freq, phase, axis, reach)
	local pv = (typeof(pivot) == "CFrame") and pivot or CF(pivot)
	local m = Instance.new("Motor6D")
	m.Name = "J_" .. p1.Name
	m.Part0 = p0
	m.Part1 = p1
	m.C0 = p0.CFrame:ToObjectSpace(pv)
	m.C1 = p1.CFrame:ToObjectSpace(pv)
	if anim then
		m:SetAttribute("Anim", anim)
		m:SetAttribute("Amp", amp or 15)
		m:SetAttribute("Freq", freq or 1)
		m:SetAttribute("Phase", phase or 0)
		m:SetAttribute("Axis", axis or "X")
		if reach then m:SetAttribute("Reach", reach) end
	end
	m.Parent = p1
	return m
end

-- a part rigidly attached to p0
function Rig:add(p0, name, size, cf, color, mat, shape)
	local p = self:part(name, size, cf, color, mat, shape)
	self:joint(p0, p, cf.Position)
	return p
end

-- a cylinder running from a to b (both model-space points)
local function segCF(a, b)
	local d = b - a
	local mid = (a + b) / 2
	if d.Magnitude < 1e-3 then return CF(mid), 0.05 end
	local up = (math.abs(d.Unit.Y) > 0.98) and V3(0, 0, 1) or V3(0, 1, 0)
	return CFrame.lookAt(mid, b, up) * ANG(0, math.pi / 2, 0), d.Magnitude
end

-- limb segment from a to b, jointed to p0 at a (optionally animated)
function Rig:limb(p0, name, a, b, thick, color, mat, anim, amp, freq, phase, axis, reach)
	local cf, len = segCF(a, b)
	local p = self:part(name, V3(len, thick, thick), cf, color, mat, CYL)
	self:joint(p0, p, a, anim, amp, freq, phase, axis, reach)
	return p
end

function Rig:ball(p0, name, center, d, color, mat)
	return self:add(p0, name, V3(d, d, d), CF(center), color, mat, BALL)
end

function Rig:light(part, color, range, brightness)
	local l = Instance.new("PointLight")
	l.Color = color
	l.Range = range
	l.Brightness = brightness
	l.Shadows = false
	l.Parent = part
	return l
end

--========================================================================
-- GENERIC HUMANOID (used by most monsters with different proportions + extras)
--========================================================================
-- o: h, skin, mat, shirt, pants, shoes, legFrac, torsoFrac, shoulderW, depth, limbT, armFrac, hunch, headD,
--    headShape ("ball"|"block"|"long"), name (part name for EVERY part, e.g. "Body"/"Skin"), transp, reach, gait
local function humanoid(r, o)
	local h = o.h
	local nm = o.name
	local function N(def) return nm or def end
	local skin, mat = o.skin, o.mat or MAT.SmoothPlastic
	local shirt = o.shirt or skin
	local pants = o.pants or skin
	local legH = h * (o.legFrac or 0.46)
	local torsoH = h * (o.torsoFrac or 0.3)
	local sw = o.shoulderW or h * 0.2
	local depth = o.depth or sw * 0.55
	local t = o.limbT or h * 0.06
	local armL = h * (o.armFrac or 0.4)
	local hunch = rad(o.hunch or 0)
	local headD = o.headD or h * 0.13
	local gait = o.gait or 1
	local parts = {}

	local function mk(defName, size, cf, color, m, shape)
		local p = r:part(N(defName), size, cf, color, m or mat, shape)
		if o.transp then p.Transparency = o.transp end
		table.insert(parts, p)
		return p
	end
	local function attach(p0, defName, size, cf, color, m, shape)
		local p = mk(defName, size, cf, color, m, shape)
		r:joint(p0, p, cf.Position)
		return p
	end
	local function limbTo(p0, defName, a, b, thick, color, anim, amp, freq, phase, axis, reach)
		local cf, len = segCF(a, b)
		local p = mk(defName, V3(len, thick, thick), cf, color, mat, CYL)
		r:joint(p0, p, a, anim, amp, freq, phase, axis, reach)
		return p
	end

	-- pelvis (static, on the hitbox)
	local pelvis = mk("Pelvis", V3(sw * 0.85, h * 0.07, depth), CF(0, legH + h * 0.02, 0), pants)
	r:joint(r.hit, pelvis, pelvis.Position, "bob", h * 0.012, 1.2 * gait, 0, "Y")

	-- torso, leaning forward by `hunch`, breathing
	local waist = CF(0, legH + h * 0.05, 0)
	local torsoCF = waist * ANG(-hunch, 0, 0) * CF(0, torsoH / 2, 0)
	local torso = mk("Torso", V3(sw, torsoH, depth), torsoCF, shirt)
	r:joint(pelvis, torso, waist, "sway", 3, 1.6, 0, "X")
	local chestTop = waist * ANG(-hunch, 0, 0) * CF(0, torsoH, 0)
	-- shoulder cap for a rounder silhouette
	attach(torso, "Shoulders", V3(sw * 1.05, t * 1.3, depth * 1.05), chestTop * CF(0, -t * 0.55, 0), shirt, nil, CYL)

	-- neck + head
	local neckBase = chestTop * CF(0, 0, -depth * 0.1)
	local neck = limbTo(torso, "Neck", neckBase.Position, (neckBase * CF(0, headD * 0.35, -headD * 0.05)).Position, t * 0.9, skin)
	local headC = neckBase * CF(0, headD * 0.35 + headD * 0.5, -headD * 0.08)
	local head
	if o.headShape == "block" then
		head = mk("Head", V3(headD * 0.9, headD, headD * 0.95), headC, skin)
	elseif o.headShape == "long" then
		head = mk("Head", V3(headD * 0.8, headD * 1.45, headD * 0.85), headC * CF(0, headD * 0.2, 0), skin)
	else
		head = mk("Head", V3(headD, headD * 1.08, headD), headC, skin, nil, BALL)
	end
	r:joint(neck, head, (neckBase * CF(0, headD * 0.35, 0)).Position, "sway", o.headTilt or 6, 0.7, 1.3, "Z")

	-- legs: thigh (walk) -> shin (knee) -> foot
	local legs = {}
	for i, sx in ipairs({ -1, 1 }) do
		local hx = sx * sw * 0.28
		local hip = V3(hx, legH, 0)
		local knee = V3(hx, legH * 0.5, -t * 0.25)
		local ankle = V3(hx, t * 0.55, 0)
		local phase = (i == 1) and 0 or math.pi
		local thigh = limbTo(pelvis, "Thigh", hip, knee, t * 1.15, pants, "walk", 26, gait, phase)
		attach(thigh, "Knee", V3(t * 1.15, t * 1.15, t * 1.15), CF(knee), pants, nil, BALL)
		local shin = limbTo(thigh, "Shin", knee, ankle, t, pants, "knee", -30, gait, phase + 0.9)
		local foot = attach(shin, "Foot", V3(t * 1.3, t * 0.9, t * 2.6), CF(ankle + V3(0, -t * 0.1, -t * 0.6)), o.shoes or pants)
		legs[i] = { thigh = thigh, shin = shin, foot = foot }
	end

	-- arms: upper (arm swing, reaches forward when chasing) -> forearm -> hand
	local arms = {}
	for i, sx in ipairs({ -1, 1 }) do
		local sh = (chestTop * CF(sx * (sw / 2 + t * 0.45), -t * 0.6, 0)).Position
		local elbow = sh + V3(sx * t * 0.3, -armL * 0.5, -armL * 0.04)
		local wrist = elbow + V3(0, -armL * 0.48, -armL * 0.08)
		local phase = (i == 1) and math.pi or 0
		local upper = limbTo(torso, "UpperArm", sh, elbow, t * 0.95, shirt, "arm", 22, gait, phase, "X", o.reach or 0)
		attach(upper, "Elbow", V3(t * 0.95, t * 0.95, t * 0.95), CF(elbow), shirt, nil, BALL)
		local fore = limbTo(upper, "Forearm", elbow, wrist, t * 0.85, skin, "sway", 6, 1.1, phase, "X")
		local hand = attach(fore, "Hand", V3(t * 1.1, t * 1.4, t * 0.6), CF(wrist + V3(0, -t * 0.6, 0)), skin)
		arms[i] = { upper = upper, fore = fore, hand = hand, wrist = wrist + V3(0, -t * 1.1, 0) }
	end

	return {
		pelvis = pelvis, torso = torso, head = head, headC = headC, headD = headD, chestTop = chestTop,
		legs = legs, arms = arms, t = t, sw = sw, depth = depth, parts = parts,
	}
end

-- two glowing eyes on the front of a head
local function eyes(r, head, headC, headD, color, size, sep, y, name, transp)
	local out = {}
	for _, sx in ipairs({ -1, 1 }) do
		local p = r:add(head, name or "Eye", V3(size, size * 0.8, size * 0.5),
			headC * CF(sx * (sep or headD * 0.22), y or headD * 0.08, -headD * 0.46), color, MAT.Neon)
		if transp then p.Transparency = transp end
		table.insert(out, p)
	end
	return out
end

local function claws(r, hand, wrist, t, color, n, len, name, transp)
	for k = 1, n do
		local x = (k - (n + 1) / 2) * t * 0.45
		local a = wrist + V3(x, 0, 0)
		local b = a + V3(x * 0.3, -len, -len * 0.25)
		local p = r:limb(hand, name or "Claw", a, b, t * 0.22, color, MAT.SmoothPlastic, "twitch", 8, 1, k)
		if transp then p.Transparency = transp end
	end
end

--========================================================================
-- MONSTER BUILDERS
--========================================================================
local B = {}

-- WANDERER: tall, gaunt, too-long arms, small head, white pinprick eyes
B.Wanderer = function(r, h)
	r.hit.Size = V3(3, h, 3)
	local skin = C(14, 14, 17)
	local hb = humanoid(r, { h = h, skin = skin, mat = MAT.Fabric, legFrac = 0.48, torsoFrac = 0.29, shoulderW = 1.6,
		limbT = 0.36, armFrac = 0.56, hunch = 16, headD = 0.95, headTilt = 14, reach = 55, gait = 0.8 })
	eyes(r, hb.head, hb.headC, hb.headD, C(255, 255, 255), 0.18, 0.2)
	r:light(hb.head, C(220, 225, 255), 7, 0.5)
	for k = 1, 4 do -- ribs showing through the skin
		r:add(hb.torso, "Rib", V3(1.5, 0.08, 0.06), hb.chestTop * CF(0, -0.45 - k * 0.42, -hb.depth / 2 - 0.02) * ANG(0, 0, (k % 2 == 0) and 0.05 or -0.05), C(40, 40, 46))
	end
	for k = 1, 5 do -- spine knobs
		r:ball(hb.torso, "Spine", (hb.chestTop * CF(0, -0.3 - k * 0.42, hb.depth / 2)).Position, 0.22, C(30, 30, 34))
	end
	for _, arm in ipairs(hb.arms) do claws(r, arm.hand, arm.wrist, 0.36, C(20, 20, 24), 3, 0.9) end
end

-- PARTYGOER: yellow costume body, big pale head, painted red grin, party hat, a balloon on a string
B.Partygoer = function(r, h)
	r.hit.Size = V3(3, h, 3)
	local yellow = C(235, 205, 60)
	local hb = humanoid(r, { h = h, skin = C(250, 235, 160), shirt = yellow, pants = yellow, shoes = C(240, 60, 90), mat = MAT.Fabric,
		legFrac = 0.42, torsoFrac = 0.33, shoulderW = 1.9, limbT = 0.5, armFrac = 0.42, headD = 1.8, hunch = 4, headTilt = 18, reach = 75 })
	local hc, hd = hb.headC, hb.headD
	-- hollow black eyes
	for _, sx in ipairs({ -1, 1 }) do
		r:add(hb.head, "PartyEye", V3(0.36, 0.48, 0.12), hc * CF(sx * 0.38, 0.18, -hd * 0.47), C(5, 5, 5))
	end
	-- the painted smile: an arc of red segments
	for k = -4, 4 do
		local a = k / 4 * 1.05
		local x, y = math.sin(a) * 0.62, -0.32 + (1 - math.cos(a)) * 0.36
		r:add(hb.head, "Smile", V3(0.2, 0.1, 0.08), hc * CF(x, y, -hd * 0.49 + math.abs(x) * 0.12) * ANG(0, 0, a * 0.9), C(255, 25, 45), MAT.Neon)
	end
	-- polka dots on the costume
	for k = 1, 6 do
		local dx, dy = ((k * 37) % 10) / 10 - 0.5, ((k * 53) % 10) / 10
		r:add(hb.torso, "Dot", V3(0.32, 0.32, 0.04), hb.chestTop * CF(dx * 1.5, -0.4 - dy * 2.1, -hb.depth / 2 - 0.02), (k % 2 == 0) and C(255, 90, 140) or C(90, 180, 255))
	end
	-- party hat (stacked cylinders = cone)
	local hatBase = hc * CF(0, hd * 0.48, 0)
	for k = 0, 4 do
		local d = 1.0 - k * 0.19
		r:add(hb.head, "Hat", V3(0.36, d, d), hatBase * CF(0, 0.18 + k * 0.34, 0) * ANG(0, 0, math.pi / 2), (k % 2 == 0) and C(255, 80, 160) or C(80, 220, 255), MAT.SmoothPlastic, CYL)
	end
	r:ball(hb.head, "Pompom", (hatBase * CF(0, 1.95, 0)).Position, 0.35, C(255, 240, 90), MAT.Neon)
	-- balloon in the right hand
	local hand = hb.arms[2].hand
	local a = hb.arms[2].wrist
	local b = a + V3(0.4, 3.6, 0.3)
	local str = r:limb(hand, "BalloonString", a, b, 0.05, C(235, 235, 235), MAT.SmoothPlastic, "sway", 10, 0.9, 0, "Z")
	r:ball(str, "Balloon", b + V3(0, 0.9, 0), 1.6, C(255, 50, 80), MAT.SmoothPlastic)
end

-- WARDEN: a hulking armoured giant in old explorer boots, burning eyes, dragging a cleaver
B.Warden = function(r, h)
	r.hit.Size = V3(5.4, h, 5.4)
	local flesh, rust, leather = C(62, 14, 12), C(92, 66, 50), C(70, 48, 30)
	local hb = humanoid(r, { h = h, skin = flesh, shirt = flesh, pants = C(45, 30, 24), shoes = leather, mat = MAT.Slate,
		legFrac = 0.43, torsoFrac = 0.33, shoulderW = 4.4, depth = 2.4, limbT = 1.15, armFrac = 0.45, hunch = 12, headD = 2.0,
		headShape = "block", headTilt = 5, reach = 40, gait = 0.6 })
	local hc, hd, ct = hb.headC, hb.headD, hb.chestTop
	eyes(r, hb.head, hc, hd, C(255, 110, 0), 0.42, 0.45, 0.1)
	r:light(hb.head, C(255, 90, 20), 16, 1.2)
	-- helmet cage
	for k = -2, 2 do
		r:add(hb.head, "HelmBar", V3(0.18, hd * 1.15, 0.18), hc * CF(k * 0.38, 0.05, -hd * 0.5), C(60, 58, 55), MAT.CorrodedMetal)
	end
	r:add(hb.head, "HelmTop", V3(hd * 1.05, 0.3, hd * 1.05), hc * CF(0, hd * 0.55, 0), C(60, 58, 55), MAT.CorrodedMetal)
	for _, sx in ipairs({ -1, 1 }) do -- horns
		r:add(hb.head, "Horn", V3(0.35, 1.6, 0.35), hc * CF(sx * 0.9, hd * 0.75, 0) * ANG(0, 0, -sx * 0.5), C(210, 200, 180), MAT.SmoothPlastic)
	end
	-- chest plate + pauldrons with spikes
	r:add(hb.torso, "ChestPlate", V3(hb.sw * 0.9, h * 0.22, 0.4), ct * CF(0, -h * 0.13, -hb.depth / 2 - 0.15), rust, MAT.CorrodedMetal)
	for _, sx in ipairs({ -1, 1 }) do
		local pad = r:add(hb.torso, "Pauldron", V3(1.9, 1.1, 2.6), ct * CF(sx * (hb.sw / 2 + 0.5), 0.1, 0) * ANG(0, 0, -sx * 0.3), rust, MAT.CorrodedMetal)
		for k = -1, 1 do
			r:add(pad, "Spike", V3(0.3, 1.1, 0.3), ct * CF(sx * (hb.sw / 2 + 0.6), 0.9, k * 0.7) * ANG(0, 0, -sx * 0.35), C(170, 160, 150), MAT.Metal)
		end
	end
	-- the boots from Day 1 (laces + cuffs)
	for _, leg in ipairs(hb.legs) do
		local fp = leg.foot.Position
		r:add(leg.shin, "BootCuff", V3(1.55, 1.3, 1.55), CF(fp + V3(0, 1.0, 0.25)), leather, MAT.Leather)
		for k = 0, 2 do
			r:add(leg.shin, "Lace", V3(0.9, 0.08, 0.06), CF(fp + V3(0, 0.6 + k * 0.32, -0.55)), C(200, 190, 160))
		end
	end
	-- chain belt
	for k = 0, 9 do
		local a = k / 10 * math.pi * 2
		r:add(hb.pelvis, "Chain", V3(0.5, 0.25, 0.25), hb.pelvis.CFrame * CF(math.cos(a) * hb.sw * 0.5, -0.2, math.sin(a) * 1.3) * ANG(0, -a, 0), C(80, 80, 85), MAT.Metal)
	end
	-- the cleaver
	local hand = hb.arms[2].hand
	local w = hb.arms[2].wrist
	local handle = r:limb(hand, "Cleaver", w + V3(0, 0, 0.6), w + V3(0, 0, -3.2), 0.4, C(60, 40, 25), MAT.Wood)
	r:add(handle, "CleaverBlade", V3(0.25, 2.6, 3.4), CF(w + V3(0, -1.2, -3.6)), C(130, 120, 115), MAT.CorrodedMetal)
	claws(r, hb.arms[1].hand, hb.arms[1].wrist, 1.15, C(210, 200, 180), 3, 1.4)
end

-- FACELING: pale, blank smooth face, plain clothes. A hidden mouth (named "Mouth") shows when it turns hostile.
B.Faceling = function(r, h)
	r.hit.Size = V3(3, h, 3)
	local pale = C(205, 190, 175)
	local shirts = { C(90, 96, 110), C(120, 70, 60), C(70, 90, 75), C(150, 145, 135) }
	local hb = humanoid(r, { h = h, skin = pale, shirt = shirts[math.random(#shirts)], pants = C(48, 50, 60), shoes = C(25, 25, 28),
		mat = MAT.SmoothPlastic, legFrac = 0.46, torsoFrac = 0.31, shoulderW = 1.7, limbT = 0.42, armFrac = 0.41, headD = 1.45,
		headTilt = 4, reach = 50, gait = 0.9 })
	local hc, hd = hb.headC, hb.headD
	-- collar + buttons (ordinary, which is the point)
	r:add(hb.torso, "Collar", V3(1.0, 0.18, 0.5), hb.chestTop * CF(0, -0.15, -hb.depth / 2), C(225, 225, 225))
	for k = 1, 3 do
		r:add(hb.torso, "Button", V3(0.1, 0.1, 0.05), hb.chestTop * CF(0, -0.5 - k * 0.45, -hb.depth / 2 - 0.02), C(30, 30, 30))
	end
	local mouth = r:add(hb.head, "Mouth", V3(0.85, 0.55, 0.2), hc * CF(0, -0.2, -hd * 0.45), C(120, 0, 0), MAT.Neon)
	mouth.Transparency = 1
	for k = -3, 3 do
		local tooth = r:add(mouth, "Mouth", V3(0.09, 0.16, 0.06), hc * CF(k * 0.11, -0.02, -hd * 0.5), C(255, 250, 240), MAT.SmoothPlastic)
		tooth.Transparency = 1
	end
end

-- SKIN-STEALER: looks like a tired survivor in a jacket (every part named "Skin", slightly see-through).
-- On reveal the server blackens all "Skin" and shows "Eye" + "Reveal" (split jaw, long teeth, claws).
B.SkinStealer = function(r, h)
	r.hit.Size = V3(3, h, 3)
	local hb = humanoid(r, { h = h, skin = C(224, 188, 160), shirt = C(70, 95, 70), pants = C(60, 65, 90), shoes = C(50, 40, 32),
		mat = MAT.SmoothPlastic, legFrac = 0.45, torsoFrac = 0.31, shoulderW = 1.6, limbT = 0.4, armFrac = 0.4, headD = 1.2,
		name = "Skin", transp = 0.12, headTilt = 3, reach = 60 })
	local hc, hd = hb.headC, hb.headD
	local function skin(p0, size, cf, color, shape)
		local p = r:add(p0, "Skin", size, cf, color, MAT.SmoothPlastic, shape)
		p.Transparency = 0.12
		return p
	end
	skin(hb.head, V3(hd * 1.02, hd * 0.35, hd * 1.02), hc * CF(0, hd * 0.38, 0.05), C(80, 55, 35)) -- hair
	skin(hb.torso, V3(1.75, 0.5, hb.depth * 1.15), hb.chestTop * CF(0, -h * 0.29, 0), C(60, 80, 60)) -- jacket hem
	skin(hb.torso, V3(1.0, 1.2, 0.3), hb.chestTop * CF(0, -0.9, hb.depth / 2 + 0.2), C(110, 80, 50)) -- backpack
	for _, sx in ipairs({ -1, 1 }) do -- the "survivor" eyes
		skin(hb.head, V3(0.14, 0.14, 0.05), hc * CF(sx * 0.25, 0.08, -hd * 0.49), C(40, 30, 25))
	end
	-- revealed: white glowing eyes, a jaw split down to the chest, long teeth, claws
	eyes(r, hb.head, hc, hd, C(255, 255, 255), 0.2, 0.25, 0.1, "Eye", 1)
	local jaw = r:part("Reveal", V3(0.9, 1.1, 0.25), hc * CF(0, -hd * 0.5, -hd * 0.42), C(20, 0, 0), MAT.Neon)
	jaw.Transparency = 1
	r:joint(hb.head, jaw, hc * CF(0, -hd * 0.1, -hd * 0.42), "jaw", 18, 9)
	for k = -3, 3 do
		local tooth = r:add(jaw, "Reveal", V3(0.08, 0.45, 0.08), hc * CF(k * 0.12, -hd * 0.25, -hd * 0.56), C(240, 240, 230))
		tooth.Transparency = 1
	end
	for _, arm in ipairs(hb.arms) do claws(r, arm.hand, arm.wrist, 0.4, C(20, 18, 22), 4, 0.9, "Reveal", 1) end
end

-- DULLER: a glossy tar humanoid with long arms and a purple glow in its muscles. All visible parts are named "Body";
-- the separate "Puddle" is what you see while it hides.
B.Duller = function(r, h)
	r.hit.Size = V3(3, h, 3)
	local tar = C(24, 20, 30)
	local hb = humanoid(r, { h = h, skin = tar, mat = MAT.SmoothPlastic, legFrac = 0.44, torsoFrac = 0.3, shoulderW = 1.4,
		limbT = 0.36, armFrac = 0.62, hunch = 22, headD = 1.0, headShape = "long", name = "Body", headTilt = 16, reach = 80, gait = 1.2 })
	for _, p in ipairs(hb.parts) do p.Reflectance = 0.25 end
	local glow = C(190, 120, 255)
	-- glowing muscle lines
	for k = 1, 3 do
		local p = r:add(hb.torso, "Body", V3(0.12, 0.7, 0.06), hb.chestTop * CF((k - 2) * 0.35, -0.9 - (k % 2) * 0.3, -hb.depth / 2 - 0.02), glow, MAT.Neon)
		p.Reflectance = 0
	end
	for _, arm in ipairs(hb.arms) do
		local p = r:add(arm.fore, "Body", V3(0.1, 0.1, 0.9), arm.fore.CFrame * CF(0, 0, -0.2), glow, MAT.Neon)
		p.Reflectance = 0
		claws(r, arm.hand, arm.wrist, 0.36, tar, 3, 1.1, "Body")
		-- tar dripping from the arms
		for k = 1, 2 do
			local a = arm.fore.Position + V3(0, -0.3 * k, 0)
			r:limb(arm.fore, "Body", a, a + V3(0, -0.5 - k * 0.25, 0), 0.12, tar, MAT.SmoothPlastic, "sway", 12, 1.5, k)
		end
	end
	eyes(r, hb.head, hb.headC * CF(0, 0.25, 0), hb.headD, glow, 0.16, 0.18, 0, "Body")
	local pud = r:part("Puddle", V3(0.15, 5.5, 5.5), CF(0, 0.08, 0) * ANG(0, 0, math.pi / 2), tar, MAT.Glass, CYL)
	pud.Reflectance = 0.5
	r:joint(r.hit, pud, V3(0, 0.08, 0))
	local pud2 = r:part("Puddle", V3(0.14, 2.6, 3.4), CF(2.2, 0.07, 1.2) * ANG(0, 0.6, math.pi / 2), tar, MAT.Glass, CYL)
	pud2.Reflectance = 0.5
	r:joint(r.hit, pud2, V3(2.2, 0.07, 1.2))
end

-- SHRIEKER: thin, pale, hunched, with a jaw that unhinges almost to its chest
B.Shrieker = function(r, h)
	r.hit.Size = V3(2.6, h, 2.6)
	local pale = C(200, 190, 175)
	local hb = humanoid(r, { h = h, skin = pale, mat = MAT.SmoothPlastic, legFrac = 0.45, torsoFrac = 0.28, shoulderW = 1.2,
		limbT = 0.26, armFrac = 0.55, hunch = 28, headD = 1.15, headShape = "long", headTilt = 22, gait = 1.3 })
	local hc, hd = hb.headC, hb.headD
	eyes(r, hb.head, hc * CF(0, 0.45, 0), hd, C(255, 255, 255), 0.16, 0.22, 0)
	-- the mouth: dark throat + a hinged jaw that keeps working
	r:add(hb.head, "Throat", V3(0.75, 0.9, 0.1), hc * CF(0, -0.15, -hd * 0.42), C(90, 0, 0), MAT.Neon)
	local jaw = r:part("Jaw", V3(0.85, 0.25, 0.8), hc * CF(0, -hd * 0.62, -0.15), pale)
	r:joint(hb.head, jaw, hc * CF(0, -hd * 0.45, 0.2), "jaw", 35, 7)
	for k = -2, 2 do
		r:add(jaw, "Tooth", V3(0.08, 0.2, 0.08), hc * CF(k * 0.16, -hd * 0.5, -0.5), C(255, 250, 235))
		r:add(hb.head, "Tooth", V3(0.08, 0.2, 0.08), hc * CF(k * 0.16, -hd * 0.28, -hd * 0.47), C(255, 250, 235))
	end
	for k = 1, 5 do -- vertebrae
		r:ball(hb.torso, "Spine", (hb.chestTop * CF(0, -0.1 - k * 0.38, hb.depth / 2)).Position, 0.2, C(180, 170, 155))
	end
	for _, arm in ipairs(hb.arms) do claws(r, arm.hand, arm.wrist, 0.26, C(60, 55, 50), 3, 1.0) end
end

-- HOUND: a skinny, mangy quadruped with a snapping jaw, visible ribs, spine ridge and a whip tail
B.Hound = function(r, h)
	r.hit.Size = V3(2.6, h, 5.2)
	local fur, dark, bone = C(60, 35, 25), C(38, 22, 16), C(200, 185, 160)
	local backY = h * 0.72
	local body = r:part("Chest", V3(1.9, 1.5, 2.2), CF(0, backY, -0.9), fur, MAT.Slate)
	r:joint(r.hit, body, V3(0, backY, 0), "bob", 0.08, 2.2, 0, "Y")
	local hind = r:add(body, "Hind", V3(1.5, 1.25, 1.9), CF(0, backY + 0.05, 1.1), fur, MAT.Slate)
	r:add(body, "Belly", V3(1.2, 0.6, 2.8), CF(0, backY - 0.6, 0.1), dark, MAT.Slate)
	for k = 0, 3 do -- ribs
		r:add(body, "Rib", V3(2.0, 0.12, 0.12), CF(0, backY - 0.15, -1.6 + k * 0.42) * ANG(0, 0, 0), dark)
	end
	for k = 0, 6 do -- spine ridge
		r:add(body, "Spine", V3(0.18, 0.4, 0.3), CF(0, backY + 0.8, -1.7 + k * 0.55) * ANG(0.4, 0, 0), bone)
	end
	-- neck + head + jaw
	local neck = r:limb(body, "Neck", V3(0, backY + 0.3, -1.8), V3(0, backY + 0.55, -2.6), 0.8, fur, MAT.Slate, "sway", 6, 1.4, 0, "X")
	local hc = CF(0, backY + 0.6, -3.0)
	local head = r:part("Head", V3(1.15, 0.95, 1.2), hc, fur, MAT.Slate)
	r:joint(neck, head, V3(0, backY + 0.55, -2.6), "sway", 8, 0.8, 1, "Z")
	r:add(head, "Snout", V3(0.75, 0.5, 0.95), hc * CF(0, -0.1, -0.95), dark, MAT.Slate)
	r:add(head, "Nose", V3(0.3, 0.2, 0.12), hc * CF(0, 0.05, -1.42), C(10, 10, 10))
	local jaw = r:part("Jaw", V3(0.65, 0.22, 1.15), hc * CF(0, -0.45, -0.75), dark, MAT.Slate)
	r:joint(head, jaw, hc * CF(0, -0.35, -0.2), "jaw", 30, 14)
	for k = -1, 1, 2 do
		for j = 0, 2 do
			r:add(head, "Tooth", V3(0.07, 0.2, 0.07), hc * CF(k * 0.28, -0.4, -0.75 - j * 0.28), C(255, 250, 235), MAT.Neon)
			r:add(jaw, "Tooth", V3(0.07, 0.18, 0.07), hc * CF(k * 0.26, -0.28, -0.8 - j * 0.28), C(255, 250, 235), MAT.Neon)
		end
		r:add(head, "Eye", V3(0.2, 0.14, 0.1), hc * CF(k * 0.33, 0.2, -0.6), C(255, 40, 40), MAT.Neon)
		local ear = r:part("Ear", V3(0.2, 0.55, 0.35), hc * CF(k * 0.38, 0.65, 0.2) * ANG(-0.3, 0, k * 0.3), dark, MAT.Slate)
		r:joint(head, ear, hc * CF(k * 0.38, 0.45, 0.2), "twitch", 18, 1, k, "Z")
	end
	r:light(head, C(255, 40, 40), 5, 0.6)
	-- legs: diagonal pairs move together (trot)
	local legSpots = { { -0.75, -1.5, 0 }, { 0.75, -1.5, math.pi }, { -0.65, 1.55, math.pi }, { 0.65, 1.55, 0 } }
	for _, ls in ipairs(legSpots) do
		local x, z, ph = ls[1], ls[2], ls[3]
		local parent = (z < 0) and body or hind
		local top = V3(x, backY - 0.4, z)
		local knee = V3(x * 1.05, h * 0.3, z + ((z < 0) and -0.25 or 0.35))
		local paw = V3(x * 1.05, 0.12, z)
		local upper = r:limb(parent, "Leg", top, knee, 0.42, fur, MAT.Slate, "walk", 32, 1.5, ph)
		local lower = r:limb(upper, "Leg", knee, paw, 0.3, dark, MAT.Slate, "knee", (z < 0) and -25 or 25, 1.5, ph + 0.8)
		r:add(lower, "Paw", V3(0.45, 0.22, 0.6), CF(paw + V3(0, 0, -0.15)), dark, MAT.Slate)
	end
	-- tail
	local t1 = r:limb(hind, "Tail", V3(0, backY + 0.35, 2.0), V3(0, backY + 0.1, 3.0), 0.22, fur, MAT.Slate, "sway", 25, 3, 0, "Y")
	r:limb(t1, "Tail", V3(0, backY + 0.1, 3.0), V3(0, backY - 0.4, 3.8), 0.15, dark, MAT.Slate, "sway", 30, 3, 0.8, "Y")
end

-- SMILER: a floating shadow head with a grin far too wide and two slanted white eyes. Trails dark smoke.
B.Smiler = function(r, h)
	r.hit.Size = V3(4.4, h, 4.4)
	local cy = h * 0.5
	local core = r:part("Shadow", V3(4.2, 4.2, 4.2), CF(0, cy, 0), C(4, 4, 6), MAT.SmoothPlastic, BALL)
	r:joint(r.hit, core, V3(0, cy, 0), "sway", 6, 0.6, 0, "Z")
	local haze = r:add(core, "Haze", V3(5.2, 5.2, 5.2), CF(0, cy, 0), C(0, 0, 0), MAT.SmoothPlastic, BALL)
	haze.Transparency = 0.55
	local smoke = Instance.new("Smoke")
	smoke.Color = C(0, 0, 0)
	smoke.Opacity = 0.18
	smoke.Size = 4
	smoke.RiseVelocity = 0.6
	smoke.Parent = haze
	for _, sx in ipairs({ -1, 1 }) do
		local eye = r:part("Eye", V3(0.7, 1.05, 0.3), CF(sx * 0.95, cy + 0.85, -2.05) * ANG(0, 0, sx * 0.35), C(255, 255, 255), MAT.Neon)
		r:joint(core, eye, V3(sx * 0.95, cy + 0.85, -2.05), "twitch", 10, 1, sx, "Z")
		r:add(eye, "Pupil", V3(0.25, 0.3, 0.1), CF(sx * 0.95, cy + 0.8, -2.22), C(0, 0, 0))
	end
	-- the grin: two rows of teeth along a wide curve
	local grin = r:add(core, "GrinGap", V3(3.4, 0.55, 0.2), CF(0, cy - 0.65, -1.92), C(25, 0, 0), MAT.SmoothPlastic)
	r:joint(core, grin, V3(0, cy - 0.65, -1.92), "bob", 0.04, 9, 0, "Y")
	for row = 0, 1 do
		for k = -6, 6 do
			local a = k / 6
			local x = a * 1.75
			local y = cy - 0.55 - row * 0.32 - (1 - a * a) * 0.35 * (row == 0 and 1 or 0.7)
			local z = -1.98 + a * a * 0.55
			r:add(core, "Tooth", V3(0.22, 0.3, 0.12), CF(x, y, z) * ANG(0, a * 0.5, 0), C(255, 255, 250), MAT.Neon)
		end
	end
	r:light(core, C(255, 255, 255), 11, 0.9)
end

-- MIMIC: a supply box with a lid that is a mouth, rows of teeth, a tongue and four spider legs
B.Mimic = function(r, h)
	r.hit.Size = V3(3, h, 3)
	local white, red = C(235, 235, 235), C(200, 30, 35)
	local baseY = 1.2
	local box = r:part("Box", V3(3, 1.5, 3), CF(0, baseY, 0), white, MAT.SmoothPlastic)
	r:joint(r.hit, box, V3(0, baseY, 0), "bob", 0.12, 3, 0, "Y")
	-- medkit cross (it was pretending)
	r:add(box, "Cross", V3(1.0, 0.3, 0.06), CF(0, baseY, -1.53), red, MAT.Neon)
	r:add(box, "Cross", V3(0.3, 1.0, 0.06), CF(0, baseY, -1.53), red, MAT.Neon)
	r:add(box, "Gums", V3(2.9, 0.25, 2.9), CF(0, baseY + 0.8, 0), C(120, 10, 20))
	local tongue = r:part("Tongue", V3(0.9, 0.25, 1.8), CF(0, baseY + 0.95, -0.4), C(200, 60, 80))
	r:joint(box, tongue, V3(0, baseY + 0.95, 0.4), "sway", 15, 4, 0, "X")
	-- hinged lid (the upper jaw) at the back edge
	local lidCF = CF(0, baseY + 1.0, 0)
	local lid = r:part("Lid", V3(3.1, 0.45, 3.1), lidCF, C(215, 215, 215))
	r:joint(box, lid, V3(0, baseY + 0.85, 1.5), "jaw", 38, 10)
	for k = -4, 4 do
		local x = k * 0.32
		r:add(box, "Tooth", V3(0.18, 0.4, 0.18), CF(x, baseY + 0.95, -1.35), C(255, 255, 255), MAT.Neon)
		r:add(lid, "Tooth", V3(0.18, 0.4, 0.18), CF(x, baseY + 0.62, -1.4), C(255, 255, 255), MAT.Neon)
	end
	for _, sx in ipairs({ -1, 1 }) do
		r:add(lid, "Eye", V3(0.4, 0.4, 0.1), CF(sx * 0.8, baseY + 1.12, -1.58), C(255, 40, 40), MAT.Neon)
	end
	-- spider legs from the four corners
	local legs = { { -1, -1, 0 }, { 1, -1, math.pi }, { -1, 1, math.pi }, { 1, 1, 0 } }
	for _, lg in ipairs(legs) do
		local sx, sz, ph = lg[1], lg[2], lg[3]
		local top = V3(sx * 1.4, baseY, sz * 1.3)
		local knee = V3(sx * 2.6, baseY + 0.9, sz * 2.0)
		local foot = V3(sx * 3.0, 0.05, sz * 2.4)
		local a = r:limb(box, "Leg", top, knee, 0.22, C(60, 20, 25), MAT.SmoothPlastic, "walk", 25, 2.2, ph, "Y")
		r:limb(a, "Leg", knee, foot, 0.16, C(40, 12, 16), MAT.SmoothPlastic, "knee", 20, 2.2, ph + 1, "Z")
	end
end

-- DEATHMOTH: furry body, feathered antennae, four patterned wings flapping hard, glowing compound eyes
B.Deathmoth = function(r, h)
	r.hit.Size = V3(6, h, 3)
	local fur, wingC, eyeC = C(90, 70, 50), C(125, 100, 70), C(120, 255, 80)
	local cy = h * 0.5
	local thorax = r:part("Thorax", V3(1.3, 1.3, 1.5), CF(0, cy, 0), fur, MAT.Fabric, BALL)
	r:joint(r.hit, thorax, V3(0, cy, 0), "bob", 0.25, 5, 0, "Y")
	local prev, prevPos = thorax, V3(0, cy, 0.6)
	for k = 1, 3 do -- abdomen segments, droop toward the back
		local d = 1.15 - k * 0.2
		local pos = V3(0, cy - k * 0.25, 0.6 + k * 0.6)
		local seg = r:part("Abdomen", V3(d, d, d * 1.1), CF(pos), (k % 2 == 0) and C(70, 52, 36) or fur, MAT.Fabric, BALL)
		r:joint(prev, seg, prevPos, "sway", 6, 2, k, "X")
		prev, prevPos = seg, pos
	end
	local head = r:add(thorax, "Head", V3(0.85, 0.8, 0.8), CF(0, cy + 0.1, -0.95), fur, MAT.Fabric, BALL)
	for _, sx in ipairs({ -1, 1 }) do
		r:add(head, "Eye", V3(0.4, 0.4, 0.4), CF(sx * 0.3, cy + 0.15, -1.2), eyeC, MAT.Neon, BALL)
		local ant = r:limb(head, "Antenna", V3(sx * 0.18, cy + 0.45, -1.05), V3(sx * 0.75, cy + 1.5, -1.9), 0.07, C(60, 45, 30), MAT.SmoothPlastic, "sway", 12, 2.5, sx, "Z")
		for j = 1, 4 do -- feathery bits
			local p = V3(sx * (0.18 + j * 0.13), cy + 0.45 + j * 0.25, -1.05 - j * 0.2)
			r:add(ant, "Feather", V3(0.04, 0.3, 0.12), CF(p) * ANG(0, 0, sx * 0.8), C(90, 70, 45))
		end
		-- wings: forewing + hindwing, flapping about the forward axis (Z)
		local fw = r:part("Wing", V3(3.6, 0.08, 2.3), CF(sx * 2.25, cy + 0.25, -0.25) * ANG(0, sx * 0.25, 0), wingC, MAT.Fabric)
		r:joint(thorax, fw, V3(sx * 0.5, cy + 0.25, -0.2), "flap", 38 * sx, 13, 0, "Z")
		local hw = r:part("Wing", V3(2.5, 0.08, 1.8), CF(sx * 1.7, cy - 0.05, 0.9) * ANG(0, -sx * 0.2, 0), C(105, 82, 58), MAT.Fabric)
		r:joint(thorax, hw, V3(sx * 0.45, cy, 0.6), "flap", 34 * sx, 13, 0.4, "Z")
		-- eye-spots on the wings
		r:add(fw, "WingSpot", V3(0.06, 1.0, 1.0), CF(sx * 2.6, cy + 0.3, -0.3) * ANG(0, 0, math.pi / 2), C(20, 15, 10), MAT.SmoothPlastic, CYL)
		r:add(fw, "WingSpot", V3(0.07, 0.45, 0.45), CF(sx * 2.6, cy + 0.31, -0.3) * ANG(0, 0, math.pi / 2), eyeC, MAT.Neon, CYL)
		r:add(hw, "WingEdge", V3(2.4, 0.09, 0.15), CF(sx * 1.75, cy - 0.04, 1.75), C(60, 45, 30))
		for j = -1, 1 do -- dangling legs
			r:limb(thorax, "Leg", V3(sx * 0.4, cy - 0.5, j * 0.4), V3(sx * 0.65, cy - 1.3, j * 0.5 - 0.2), 0.07, C(45, 34, 24), MAT.SmoothPlastic, "sway", 15, 3, j + sx, "X")
		end
	end
	r:light(head, eyeC, 8, 0.7)
end

-- CLUMP: a heap of fused flesh, crowded with eyes that all look in different directions, dragging tendrils
B.Clump = function(r, h)
	r.hit.Size = V3(6, h, 6)
	local flesh, darkF = C(150, 70, 75), C(110, 45, 50)
	local cy = h * 0.5
	local core = r:part("Flesh", V3(5.4, 5.0, 5.4), CF(0, cy, 0), flesh, MAT.SmoothPlastic, BALL)
	r:joint(r.hit, core, V3(0, cy, 0), "bob", 0.18, 1.6, 0, "Y")
	local lumps = { { 1.8, -1.1, 1.3, 3.2 }, { -1.9, -0.7, -1.0, 3.0 }, { 0.6, 1.6, 1.4, 2.4 }, { -1.2, 1.4, 1.6, 2.2 }, { 1.5, 0.4, -1.8, 2.6 } }
	local blobs = { core }
	for i, l in ipairs(lumps) do
		local b = r:part("Flesh", V3(l[4], l[4] * 0.9, l[4]), CF(l[1], cy + l[2], l[3]), (i % 2 == 0) and darkF or flesh, MAT.SmoothPlastic, BALL)
		r:joint(core, b, V3(l[1] * 0.5, cy + l[2] * 0.5, l[3] * 0.5), "sway", 4, 1.3, i, (i % 2 == 0) and "Z" or "X")
		table.insert(blobs, b)
	end
	-- veins
	for k = 1, 8 do
		local a = k / 8 * math.pi * 2
		r:add(core, "Vein", V3(2.4, 0.1, 0.1), CF(math.cos(a) * 2.55, cy + math.sin(k * 1.7) * 1.2, math.sin(a) * 2.55) * ANG(0, -a, 0.6 * math.sin(k)), C(90, 20, 35))
	end
	-- eyes spread over the surface (golden-angle spiral), each twitching on its own
	local n = 18
	for i = 1, n do
		local y = 1 - (i - 0.5) / n * 1.6
		local rr = math.sqrt(1 - y * y)
		local th = i * 2.39996
		local dir = V3(math.cos(th) * rr, y, math.sin(th) * rr)
		if dir.Z > 0.6 then dir = V3(dir.X, dir.Y, -dir.Z * 0.5).Unit end -- bias toward the front
		local size = 0.55 + ((i * 7) % 5) * 0.09
		local pos = V3(0, cy, 0) + dir * 2.55
		local eye = r:part("Eye", V3(size, size, size), CFrame.lookAt(pos, pos + dir), C(250, 248, 240), MAT.SmoothPlastic, BALL)
		r:joint(core, eye, pos, "twitch", 25, 1, i, (i % 2 == 0) and "Y" or "X")
		r:add(eye, "Iris", V3(size * 0.5, size * 0.5, size * 0.2), CFrame.lookAt(pos + dir * size * 0.42, pos + dir * 2), (i % 3 == 0) and C(60, 140, 60) or C(70, 45, 30))
		r:add(eye, "Pupil", V3(size * 0.25, size * 0.25, size * 0.1), CFrame.lookAt(pos + dir * size * 0.5, pos + dir * 2), C(0, 0, 0))
	end
	-- two toothy gashes
	for _, m in ipairs({ { -0.9, cy - 0.6 }, { 1.0, cy + 0.9 } }) do
		local gash = r:add(core, "Gash", V3(1.6, 0.35, 0.3), CF(m[1], m[2], -2.55), C(60, 0, 10), MAT.SmoothPlastic)
		for k = -2, 2 do
			r:add(gash, "Tooth", V3(0.12, 0.25, 0.1), CF(m[1] + k * 0.3, m[2] + 0.12, -2.68), C(240, 235, 210))
		end
	end
	-- tendrils dragging on the floor
	for k = 1, 6 do
		local a = k / 6 * math.pi * 2 + 0.3
		local top = V3(math.cos(a) * 2.0, cy - 2.0, math.sin(a) * 2.0)
		local mid = V3(math.cos(a) * 3.2, 0.6, math.sin(a) * 3.2)
		local tip = V3(math.cos(a) * 4.0, 0.1, math.sin(a) * 4.0)
		local t1 = r:limb(core, "Tendril", top, mid, 0.5, darkF, MAT.SmoothPlastic, "sway", 12, 2, k, "X")
		r:limb(t1, "Tendril", mid, tip, 0.3, darkF, MAT.SmoothPlastic, "sway", 18, 2.4, k + 1, "Y")
	end
end

--========================================================================
-- PUBLIC API
--========================================================================
function M.has(name)
	return B[name] ~= nil
end

function M.build(name, model, hit)
	local fn = B[name]
	if not fn then return false end
	local h = hit.Size.Y
	local s = math.max(0.5, hit.Size.X / 3)
	local r = newRig(model, hit)
	fn(r, h, s)
	-- keep the hitbox centred where the server expects it
	hit.CFrame = CF(0, h / 2, 0)
	pcall(function() model.ModelStreamingMode = Enum.ModelStreamingMode.Atomic end) -- stream the whole rig at once
	model:SetAttribute("Rig", true)
	return true
end

return M
