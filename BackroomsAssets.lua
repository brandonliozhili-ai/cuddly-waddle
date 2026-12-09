--[[
	BackroomsAssets  (ModuleScript)
	WHERE TO PUT IT:  ReplicatedStorage  (named exactly BackroomsAssets)

	Paste YOUR uploaded asset IDs here. Every value accepts 123456, "123456" or "rbxassetid://123456".
	Leave a value as "" and the game uses its built-in look / sound (or stays silent for that sound).

	WHY ALL EMPTY: since Roblox's 2022 audio privacy change most public audio IDs only play in the game that
	uploaded them, so any ID copied from somewhere else is likely to be silent in your place. Upload your own
	sounds/images (Creator Hub > Development Items > Audio / Decals, or Studio's Asset Manager > Bulk Import),
	then paste the numbers below. Audio from the Creator Store marked "Roblox" (uploaded by Roblox) is free to use
	in any experience: search the Toolbox > Audio for the words in each comment and paste the ID.
	None of the values below are filled in, so there is nothing unverified in this file.

	Who reads what:
	  Server (BackroomsServer): Shot Reload Pickup Blackout Scream Keycard Note Medkit Door Stinger Duller Stealer
	                            + monster voices (looped, 3D): Hound Wanderer Smiler Moth Clump Warden Faceling
	                            + Textures (laid over walls/floor/ceiling, tinted with each level's colour)
	  Client (BackroomsClient): ambience loops Hum Drone Water Cave Wind MusicBox (each level picks one)
	                            + Chase Heartbeat Chime Click HitMarker Death Ending TrueEnding Footstep Breath
]]

return {
	Sounds = {
		-------------------------------------------------------------- one-shots (server)
		Shot = "",       -- gunshot (pitched per gun). Empty = built-in sword slash, pitched down
		Reload = "",     -- magazine click
		Pickup = "",     -- generic pickup blip
		Blackout = "",   -- power-down thunk / electrical failure
		Scream = "",     -- Shrieker scream + Skin-Stealer reveal
		Keycard = "",    -- keycard beep / card reader
		Note = "",       -- paper rustle
		Medkit = "",     -- bandage / drink
		Door = "",       -- heavy door opening
		Stinger = "",    -- horror stinger (mimic jump scare)
		Duller = "",     -- wet tar rising
		Stealer = "",    -- a voice calling "help!"

		-------------------------------------------------------------- monster voices (server, looped on the monster)
		Hound = "",      -- growling / panting
		Wanderer = "",   -- slow heavy breathing
		Smiler = "",     -- low giggle / whisper
		Moth = "",       -- insect wing buzz
		Clump = "",      -- wet squelching
		Warden = "",     -- deep rumble
		Faceling = "",   -- soft murmuring crowd

		-------------------------------------------------------------- ambience loops (client, one per level)
		Hum = "",        -- fluorescent light hum (Level 0 - the classic)
		Drone = "",      -- dark industrial drone
		Water = "",      -- dripping water / pool ambience
		Cave = "",       -- cave drips + distant wind
		Wind = "",       -- outdoor wind
		MusicBox = "",   -- off-key music box (Level Fun)

		-------------------------------------------------------------- client effects
		Chase = "",      -- chase music loop (fades in while something hunts you)
		Heartbeat = "",  -- heartbeat loop (monster very close / low health)
		Chime = "",      -- intercom chime before an announcement. Empty = built-in electronic ping
		Click = "",      -- flashlight switch. Empty = built-in snap
		HitMarker = "",  -- hit tick. Empty = built-in electronic ping, pitched up
		Death = "",      -- you died
		Ending = "",     -- escape ending sting
		TrueEnding = "", -- true ending music
		Footstep = "",   -- optional replacement footstep while sprinting (Roblox already plays normal footsteps)
		Breath = "",     -- out-of-breath panting when stamina runs out
	},

	Textures = {
		Wallpaper = "",   -- yellow mono-yellow wallpaper (Level 0, Level 0.8, Level -011, Level 022, Level Fun)
		Carpet = "",      -- old damp carpet
		CeilingTile = "", -- drop ceiling tiles
		Concrete = "",
		Metal = "",
		Fabric = "",      -- office partition fabric
		Damask = "",      -- hotel damask wallpaper (Level 5, Level 477)
		Planks = "",      -- wood floor
		Tile = "",        -- white pool tile (Level 7, Level 37)
		Brick = "",       -- (Level 9, Level 11, Level 188)
	},
}
