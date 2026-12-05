-- DpadHeal
-- Controller healing for WoW Forever: d-pad Up/Down pick a party member to
-- heal (shown with a highlight on your party frames). Heals on your bars go
-- to that pick; attacks still go to your target.
--
-- How the d-pad works: DpadHeal doesn't take over any controller buttons.
-- It puts a small "previous / next party member" action into the d-pad Up
-- and Down slots of the gamepad bar. Forever keeps handling the d-pad as
-- usual, so trigger combos (and every other layer) are untouched.

local ADDON = ...
local DH = {}
_G.DpadHeal = DH

local KEYSETS = {
	-- in/out: raids only. "In" enters the current group, "Out" goes back to the groups.
	{ prev = "PADDUP",   next = "PADDDOWN",  ["in"] = "PADDRIGHT", out = "PADDLEFT", label = "D-pad Up / Down" },
	{ prev = "PADDDOWN", next = "PADDUP",    ["in"] = "PADDRIGHT", out = "PADDLEFT", label = "D-pad Down / Up (reversed)" },
	{ prev = "PADDLEFT", next = "PADDRIGHT", ["in"] = "PADDUP",    out = "PADDDOWN", label = "D-pad Left / Right" },
}

local MODES = {
	focus  = "Focus (heals go to your pick, attacks to your target)",
	target = "Target (your pick becomes your target)",
}

local DB_VERSION = 7

local DEFAULTS = {
	enabled = true,         -- on/off (your on/off key flips this)
	mode = "focus",         -- "focus" or "target"
	keyset = 1,
	hideFocusFrame = true,  -- hide the default focus frame (your focus is your heal pick)
	toggleKey = nil,        -- on/off key, applied by DpadHeal itself
	healAdd = {},           -- [spell name] = true: also send this spell to your pick
	healRemove = {},        -- [spell name] = true: never send this spell to your pick
}

-- Per character (bars and macros are per character).
local CHAR_DEFAULTS = {
	converted = {},   -- [action slot] = spellID swapped for a "heal my pick" macro
	autoHeals = true, -- automatically send heals on your bars to your pick
	dpad = {},        -- ["prev"/"next"] = { slot = n, orig = { kind, id/name } }
}

local DB, CDB
local TOGGLE_CMD = "CLICK DpadHealToggle:LeftButton"

local function notSecret(v)
	return not (issecretvalue and issecretvalue(v))
end

local function Print(msg)
	print("|cff33ccffDpadHeal:|r " .. msg)
end

-- Timing for /dph debug: how often each background job ran and how long it took.
DH.perf = {}
local function Timed(name, fn)
	return function(...)
		local t0 = debugprofilestop()
		local a, b, c = fn(...)
		local ms = debugprofilestop() - t0
		local p = DH.perf[name]
		if not p then p = { n = 0, ms = 0, max = 0 }; DH.perf[name] = p end
		p.n, p.ms = p.n + 1, p.ms + ms
		if ms > p.max then p.max = ms end
		return a, b, c
	end
end
DH.Timed = Timed

-- A plain /cast (or a secure button with no unit) only uses your hard
-- target; the gamepad bar's real spells also fall back to your soft friendly
-- target and yourself. DpadHeal's casts use the same fallbacks.
local FALLBACKS = "[@target,help,nodead][@softfriend,help,nodead][@player]"

local function CanChange()
	if InCombatLockdown() then
		Print("Settings can't be changed in combat. (Your on/off key still works.)")
		return false
	end
	return true
end

-- Keybinding menu labels: left out in this test build. The gamepad UI reads
-- these names when it shows button prompts, and a name set by an addon may
-- carry that addon's taint into the gamepad bindings.

---------------------------------------------------------------------------
-- On/off switch. A secure button (so your on/off key works in combat) that's
-- never seen. Turning OFF also clears your focus, so heals go to your target.
---------------------------------------------------------------------------
local toggle = CreateFrame("Button", "DpadHealToggle", UIParent, "SecureActionButtonTemplate, SecureHandlerBaseTemplate")
toggle:SetSize(1, 1)
toggle:SetPoint("BOTTOMLEFT", UIParent, "BOTTOMLEFT", 0, 0)
toggle:SetAlpha(0)
toggle:EnableMouse(false)
toggle:RegisterForClicks("AnyDown", "AnyUp")
toggle:SetAttribute("pressphase", true)

toggle:WrapScript(toggle, "OnClick", [[
	-- One flip per press, whether the game acts on key down or key up.
	if down ~= self:GetAttribute("pressphase") then return false end
	local on = not self:GetAttribute("enabled")
	-- Turning ON mid-fight waits for combat to end (it couldn't fully switch
	-- on until then). Pressing again before that cancels it. OFF works any time.
	if on and PlayerInCombat() then
		self:SetAttribute("pendingon", not self:GetAttribute("pendingon"))
		self:SetAttribute("type", nil)
		return
	end
	self:SetAttribute("pendingon", false)
	self:SetAttribute("enabled", on)
	if on then
		self:SetAttribute("type", nil)
	else
		self:SetAttribute("type", "macro")
		self:SetAttribute("macrotext", "/clearfocus")
	end
]])

---------------------------------------------------------------------------
-- The party cycle button. Pressed by the d-pad slot macros ("Up" = previous,
-- "Down" = next). Order: you, party1-4 (or raid1-40 in a raid).
-- While DpadHeal is off it does whatever the d-pad slot did before.
---------------------------------------------------------------------------
local btn = CreateFrame("Button", "DpadHealButton", UIParent, "SecureActionButtonTemplate, SecureHandlerBaseTemplate")
btn:RegisterForClicks("AnyDown", "AnyUp")
btn:SetAttribute("seltype", "focus")
btn:SetAttribute("idx", 0)
btn:SetAttribute("pressphase", true)
btn:SetFrameRef("toggle", toggle)

btn:WrapScript(btn, "OnClick", [[
	-- One step per press (keybinds send both down and up).
	if down ~= nil and down ~= self:GetAttribute("pressphase") then
		return false
	end
	local tag = (button == "Up") and "prev" or (button == "In") and "in" or (button == "Out") and "out" or "next"

	local tog = self:GetFrameRef("toggle")
	if not (tog and tog:GetAttribute("enabled")) then
		-- DpadHeal is off: do what this d-pad slot did before DpadHeal.
		self:SetAttribute("unit", nil)
		self:SetAttribute("type", self:GetAttribute("off" .. tag .. "type"))
		self:SetAttribute("spell", self:GetAttribute("off" .. tag .. "spell"))
		self:SetAttribute("macro", self:GetAttribute("off" .. tag .. "macro"))
		self:SetAttribute("item", self:GetAttribute("off" .. tag .. "item"))
		self:SetAttribute("macrotext", self:GetAttribute("off" .. tag .. "macrotext"))
		return
	end

	self:SetAttribute("type", self:GetAttribute("seltype"))
	local skipDead = PlayerInCombat()

	-- RAID MODE. Groups (Tanks, Group 1-8) are worked out out of combat and
	-- stored as attributes: "go<k>" = the k-th group shown, "g<g>n" = its size,
	-- "g<g>m<i>" = its i-th member. Up/Down move between groups ("group" level)
	-- or between members ("member" level); In/Out switch level.
	local gon = self:GetAttribute("gon") or 0
	if UnitExists("raid1") and gon > 0 then
		local level = self:GetAttribute("level") or "group"
		local gpos = self:GetAttribute("gpos") or 1
		if gpos > gon then gpos = 1 end
		local step = (tag == "prev") and -1 or 1
		if tag == "in" then
			level = "member"
		elseif tag == "out" then
			level = "group"
		elseif level == "group" then
			gpos = gpos + step
			if gpos < 1 then gpos = gon elseif gpos > gon then gpos = 1 end
		end
		local g = self:GetAttribute("go" .. gpos)
		if g == nil then return false end
		local n = self:GetAttribute("g" .. g .. "n") or 0
		if n == 0 then return false end
		local m = self:GetAttribute("mpos" .. g) or 1
		if m > n then m = 1 end
		local moveMember = (level == "member" and (tag == "prev" or tag == "next"))
		-- Find the member to pick: the next one along (inside a group), or the
		-- remembered one; in combat, skip anyone dead.
		local tries = 0
		while tries < n do
			if moveMember or tries > 0 then
				m = m + step
				if m < 1 then m = n elseif m > n then m = 1 end
			end
			local u = self:GetAttribute("g" .. g .. "m" .. m)
			if u and UnitExists(u) and not (skipDead and (UnitIsDead(u) or UnitIsGhost(u))) then break end
			tries = tries + 1
		end
		local u = self:GetAttribute("g" .. g .. "m" .. m)
		if not (u and UnitExists(u)) then return false end
		self:SetAttribute("mpos" .. g, m)
		self:SetAttribute("gpos", gpos)
		self:SetAttribute("level", level)
		self:SetAttribute("unit", u)
		return
	end
	if tag == "in" or tag == "out" then return false end

	-- In combat, skip dead members (out of combat they stay pickable, so you
	-- can select someone to resurrect).
	local list = newtable()
	local n = 0
	if UnitExists("raid1") then
		for i = 1, 40 do
			local u = "raid" .. i
			if UnitExists(u) and not (skipDead and (UnitIsDead(u) or UnitIsGhost(u))) then
				n = n + 1; list[n] = u
			end
		end
	else
		if not (skipDead and (UnitIsDead("player") or UnitIsGhost("player"))) then
			n = 1; list[1] = "player"
		end
		for i = 1, 4 do
			local u = "party" .. i
			if UnitExists(u) and not (skipDead and (UnitIsDead(u) or UnitIsGhost(u))) then
				n = n + 1; list[n] = u
			end
		end
	end
	if n == 0 then return false end

	local idx = self:GetAttribute("idx") or 0
	if idx > n then idx = 0 end
	if tag == "prev" then
		idx = idx - 1
		if idx < 1 then idx = n end
	else
		idx = idx + 1
		if idx > n then idx = 1 end
	end

	self:SetAttribute("idx", idx)
	self:SetAttribute("unit", list[idx])
]])

-- Shown on screen? Some frames (nameplates, protected ones) answer with a
-- "secret" value; testing that is blocked (and logged), so those count as
-- not visible.
local function Visible(f)
	if not (f and f.IsVisible) then return false end
	local v = f:IsVisible()
	return notSecret(v) and v and true or false
end

---------------------------------------------------------------------------
-- Heal-pick highlight: a soft green wash, a thin border, a gently pulsing
-- glow and a pointer on the left. Works on the default party/raid frames
-- and on frame addons (Cell, Grid2, VuhDo, ElvUI, ...): they're all secure
-- unit buttons that say which group member they show.
---------------------------------------------------------------------------
local HL = { r = 0.25, g = 1.0, b = 0.5 }

local function Gradient(tex, orient, a1, a2)
	tex:SetColorTexture(1, 1, 1, 1)
	if CreateColor and tex.SetGradient then
		tex:SetGradient(orient, CreateColor(HL.r, HL.g, HL.b, a1), CreateColor(HL.r, HL.g, HL.b, a2))
	elseif tex.SetGradientAlpha then
		tex:SetGradientAlpha(orient, HL.r, HL.g, HL.b, a1, HL.r, HL.g, HL.b, a2)
	else
		tex:SetColorTexture(HL.r, HL.g, HL.b, (a1 + a2) / 2)
	end
end

local function NewGlow()
	local glow = CreateFrame("Frame", nil, UIParent)
	glow:EnableMouse(false)
	glow:Hide()

	local fill = glow:CreateTexture(nil, "ARTWORK")
	fill:SetPoint("TOPLEFT", 1, -1)
	fill:SetPoint("BOTTOMRIGHT", -1, 1)
	fill:SetBlendMode("ADD")
	Gradient(fill, "HORIZONTAL", 0.35, 0.0)

	local function Line(p1, p2, w, h)
		local t = glow:CreateTexture(nil, "OVERLAY")
		t:SetColorTexture(HL.r, HL.g, HL.b, 0.95)
		t:SetPoint(p1)
		t:SetPoint(p2)
		if w then t:SetWidth(w) end
		if h then t:SetHeight(h) end
	end
	Line("TOPLEFT", "TOPRIGHT", nil, 1.5)
	Line("BOTTOMLEFT", "BOTTOMRIGHT", nil, 1.5)
	Line("TOPLEFT", "BOTTOMLEFT", 1.5, nil)
	Line("TOPRIGHT", "BOTTOMRIGHT", 1.5, nil)

	local pulse = CreateFrame("Frame", nil, glow)
	pulse:SetAllPoints()
	local G = 7
	local function Halo(orient, a1, a2, place)
		local t = pulse:CreateTexture(nil, "BACKGROUND")
		t:SetBlendMode("ADD")
		place(t)
		Gradient(t, orient, a1, a2)
	end
	Halo("VERTICAL", 0.5, 0, function(t)
		t:SetPoint("BOTTOMLEFT", glow, "TOPLEFT"); t:SetPoint("BOTTOMRIGHT", glow, "TOPRIGHT"); t:SetHeight(G)
	end)
	Halo("VERTICAL", 0, 0.5, function(t)
		t:SetPoint("TOPLEFT", glow, "BOTTOMLEFT"); t:SetPoint("TOPRIGHT", glow, "BOTTOMRIGHT"); t:SetHeight(G)
	end)
	Halo("HORIZONTAL", 0, 0.5, function(t)
		t:SetPoint("TOPRIGHT", glow, "TOPLEFT"); t:SetPoint("BOTTOMRIGHT", glow, "BOTTOMLEFT"); t:SetWidth(G)
	end)
	Halo("HORIZONTAL", 0.5, 0, function(t)
		t:SetPoint("TOPLEFT", glow, "TOPRIGHT"); t:SetPoint("BOTTOMLEFT", glow, "BOTTOMRIGHT"); t:SetWidth(G)
	end)

	local pointer = pulse:CreateTexture(nil, "OVERLAY")
	pointer:SetSize(18, 18)
	pointer:SetPoint("RIGHT", glow, "LEFT", -2, 0)
	pointer:SetTexture("Interface\\ChatFrame\\UI-ChatIcon-ScrollUp-Up")
	pointer:SetRotation(-math.pi / 2)
	pointer:SetVertexColor(HL.r, HL.g, HL.b)

	local anim = pulse:CreateAnimationGroup()
	anim:SetLooping("BOUNCE")
	local fade = anim:CreateAnimation("Alpha")
	fade:SetFromAlpha(1)
	fade:SetToAlpha(0.35)
	fade:SetDuration(0.9)
	fade:SetSmoothing("IN_OUT")
	glow:SetScript("OnShow", function() anim:Play() end)
	glow:SetScript("OnHide", function() anim:Stop() end)
	return glow
end

local glows = {}  -- pool, one per highlighted frame

local function IsGroupUnit(u)
	return type(u) == "string" and notSecret(u)
		and (u == "player" or u:match("^party%d$") or u:match("^raid%d+$")) and true or false
end

-- Which group member a frame shows: its secure "unit" attribute, or the
-- fields the default frames use.
local function FrameUnit(f)
	local u
	pcall(function()
		u = f.GetAttribute and f:GetAttribute("unit")
		if not IsGroupUnit(u) then u = rawget(f, "displayedUnit") or rawget(f, "unit") end
	end)
	return IsGroupUnit(u) and u or nil
end

-- Unit frames currently on screen (cached; rebuilt when the group or the
-- layout changes, or when the pick can't be found).
local unitFrames = {}
local lastScan = 0

-- Buff/debuff displays also say which unit they show ("player"), so skip
-- anything that is part of one: aura buttons (an "index"), aura headers
-- (a "filter"), and anything inside them or named like them.
local function IsAuraThing(f)
	local depth = 0
	while f and depth < 4 do
		if f.GetAttribute then
			local filter, index = f:GetAttribute("filter"), f:GetAttribute("index")
			if not (notSecret(filter) and notSecret(index)) then return true end  -- can't tell: skip it
			if filter or index then return true end
		end
		local name = f.GetName and f:GetName()
		if not notSecret(name) then return true end
		if name and (name:find("Buff") or name:find("Debuff") or name:find("Aura")) then return true end
		f = f.GetParent and f:GetParent()
		depth = depth + 1
	end
	return false
end

local ScanUnitFrames
ScanUnitFrames = function()
	lastScan = GetTime()
	wipe(unitFrames)
	if DB and DB.testOff and DB.testOff.glow then return end  -- test switch
	local f = EnumerateFrames()
	while f do
		pcall(function()
			-- Unit frames are buttons at least party-frame sized (not icons,
			-- not the containers that hold them).
			-- Every value is checked for "secret" before it's tested: testing a
			-- secret value is blocked and floods the taint log.
			if f == btn or f == toggle then return end
			local t = f:GetObjectType()
			if not notSecret(t) or (t ~= "Button" and t ~= "CheckButton") then return end
			if not Visible(f) or not FrameUnit(f) then return end
			local w, h = f:GetSize()
			if not (notSecret(w) and notSecret(h)) then return end
			if w and h and w >= 40 and w <= 400 and h >= 16 and h <= 200 and not IsAuraThing(f) then
				unitFrames[#unitFrames + 1] = f
			end
		end)
		f = EnumerateFrames(f)
	end
end
ScanUnitFrames = Timed("frame search", ScanUnitFrames)

function DH.RescanFrames()
	ScanUnitFrames()
	DH.UpdateGlow()
end

local function Matches(sel)
	local hits, playerFrameHit = {}, nil
	for _, f in ipairs(unitFrames) do
		local u = Visible(f) and FrameUnit(f)
		if u then
			local same = UnitIsUnit(sel, u)
			if notSecret(same) and same then
				if f == PlayerFrame then playerFrameHit = f else hits[#hits + 1] = f end
			end
		end
	end
	-- The player frame only counts if no party frame shows you.
	if #hits == 0 and playerFrameHit then hits[1] = playerFrameHit end
	return hits
end

-- Frames currently showing a unit (used for the raid group outline).
function DH.FramesForUnit(u)
	if #unitFrames == 0 then ScanUnitFrames() end
	return Matches(u)
end

function DH.UpdateGlow()
	for _, g in ipairs(glows) do g:Hide() end
	if DB and DB.testOff and DB.testOff.glow then return end  -- test switch
	local sel = DB and DB.mode or "focus"
	if not (DB and DB.enabled) or not UnitExists(sel) then return end
	local hits = Matches(sel)
	if #hits == 0 and GetTime() - lastScan > 10 then
		ScanUnitFrames()  -- frames may have been rebuilt; look again (at most every 2s)
		hits = Matches(sel)
	end
	for i, f in ipairs(hits) do
		local g = glows[i] or NewGlow()
		glows[i] = g
		g:ClearAllPoints()
		g:SetPoint("TOPLEFT", f, "TOPLEFT", -1, 1)
		g:SetPoint("BOTTOMRIGHT", f, "BOTTOMRIGHT", 1, -1)
		g:SetFrameStrata(f:GetFrameStrata())
		g:SetFrameLevel(f:GetFrameLevel() + 10)
		g:Show()
	end
	DH.glowReport = #hits
	if DH.UpdateGroupOutline then DH.UpdateGroupOutline() end
end

if CompactUnitFrame_SetUnit then
	hooksecurefunc("CompactUnitFrame_SetUnit", function() DH.UpdateGlow() end)
end

---------------------------------------------------------------------------
-- Finding the d-pad slots on Forever's gamepad bar. The d-pad and face
-- buttons are "...TopBarActionButton1-8" in two groups of four; the group
-- on the left is the d-pad, and up = highest, down = lowest, and so on.
---------------------------------------------------------------------------
local function ButtonSized(f)
	if not Visible(f) then return false end
	local w, h = f:GetSize()
	return w and h and w >= 8 and h >= 8 and w <= 100 and h <= 100
end

local function FindDpadButton(key)
	local groups = {}
	local f = EnumerateFrames()
	while f do
		pcall(function()
			local name = f:GetName()
			local n = name and name:match("^GamepadMainActionBarFrame.*TopBarActionButton(%d+)$")
			if n and ButtonSized(f) then
				local g = math.floor((tonumber(n) - 1) / 4) + 1
				groups[g] = groups[g] or {}
				local x, y = f:GetCenter()
				if x and y then table.insert(groups[g], { f = f, x = x, y = y }) end
			end
		end)
		f = EnumerateFrames(f)
	end
	local dpad, dpadX
	for _, g in pairs(groups) do
		if #g >= 2 then
			local sx = 0
			for _, b in ipairs(g) do sx = sx + b.x end
			sx = sx / #g
			if not dpadX or sx < dpadX then dpad, dpadX = g, sx end
		end
	end
	if not dpad then return nil end
	local best
	for _, b in ipairs(dpad) do
		if not best
			or (key == "PADDUP" and b.y > best.y)
			or (key == "PADDDOWN" and b.y < best.y)
			or (key == "PADDLEFT" and b.x < best.x)
			or (key == "PADDRIGHT" and b.x > best.x) then
			best = b
		end
	end
	return best and best.f
end

-- Action slot number used by a d-pad direction on the gamepad bar's normal layer.
-- Found once, then remembered: the gamepad bar's buttons stay the same all
-- session, even while the bar is briefly hidden (e.g. with a menu open). The
-- full search runs at most every 5 seconds, and only until it succeeds.
local dpadFrames = {}
local lastDpadSearch = {}
local function SlotForKey(key)
	local f = dpadFrames[key]
	if not f and GetTime() - (lastDpadSearch[key] or -10) >= 5 then
		lastDpadSearch[key] = GetTime()
		f = FindDpadButton(key)
		dpadFrames[key] = f
	end
	local a = f and rawget(f, "action")
	if type(a) == "number" and a > 0 then return a, f end
	return nil, f
end

---------------------------------------------------------------------------
-- The d-pad slot macros. Each holds "/click DpadHealButton Up|Down". While
-- on, the icon is an arrow; while off, it shows what the slot held before.
---------------------------------------------------------------------------
local CYCLE_MACRO = { prev = "DpadHeal Prev", next = "DpadHeal Next", ["in"] = "DpadHeal In", out = "DpadHeal Out" }
local CYCLE_BUTTON = { prev = "Up", next = "Down", ["in"] = "In", out = "Out" }
local OUR_MACROS = { ["DpadHeal Prev"] = true, ["DpadHeal Next"] = true, ["DpadHeal In"] = true, ["DpadHeal Out"] = true }
local ARROWS = {
	PADDUP = "Misc_ArrowLUp", PADDDOWN = "Misc_ArrowDown",
	PADDLEFT = "Misc_ArrowLeft", PADDRIGHT = "Misc_ArrowRight",
}
local dpadPending = false
local lastIcon = {}

local function Pickup(kind, idOrName)
	if kind == "spell" then
		((C_Spell and C_Spell.PickupSpell) or PickupSpell)(idOrName)
	elseif kind == "macro" then
		local i = GetMacroIndexByName(idOrName)
		if i and i > 0 then PickupMacro(i) end
	elseif kind == "item" then
		((C_Item and C_Item.PickupItem) or PickupItem)(idOrName)
	end
end

local function ReadSlot(slot)
	if not HasAction(slot) then return { kind = "empty" } end
	local kind, id = GetActionInfo(slot)
	if kind == "spell" then return { kind = "spell", id = id } end
	if kind == "macro" then
		local name = GetActionText(slot)
		if OUR_MACROS[name] then return { kind = "empty" } end
		return { kind = "macro", name = name }
	end
	if kind == "item" then return { kind = "item", id = id } end
	return { kind = kind or "unknown", id = id }
end

local function IsOurs(slot, tag)
	return HasAction(slot) and GetActionInfo(slot) == "macro" and GetActionText(slot) == CYCLE_MACRO[tag]
end

-- Name of what the original slot held (for the off icon and messages).
local function OrigName(o)
	if not o then return nil end
	if o.kind == "spell" then return C_Spell.GetSpellName(o.id) end
	if o.kind == "item" then return "item:" .. tostring(o.id) end
	if o.kind == "macro" then
		local i = GetMacroIndexByName(o.name or "")
		local sid = i and i > 0 and GetMacroSpell and GetMacroSpell(i)
		return (sid and C_Spell.GetSpellName(sid)) or o.name
	end
end

-- How the slot should look while DpadHeal is off: like the original.
-- Returns the "#showtooltip" line to use (or nil) and a fixed icon (or nil).
local function OffLook(orig)
	if not orig or orig.kind == "empty" then return nil, nil end
	if orig.kind == "macro" then
		-- Copy the original macro's look: its own #showtooltip line if it has
		-- one, otherwise its icon.
		local i = GetMacroIndexByName(orig.name or "")
		if not i or i == 0 then return nil, nil end
		local _, icon, body = GetMacroInfo(i)
		local st = body and body:match("^(#showtooltip[^\n]*)")
		if st then return st, nil end
		return nil, icon
	end
	local n = OrigName(orig)
	if n then return "#showtooltip " .. n, nil end
	return nil, nil
end

local function CycleMacroBody(tag, orig)
	local phase = GetCVarBool("ActionButtonUseKeyDown") and " true" or ""
	local click = "/click DpadHealButton " .. CYCLE_BUTTON[tag] .. phase
	if not DB.enabled then
		local st = OffLook(orig)
		if st then return st .. "\n" .. click end
	end
	return click
end

local function EnsureCycleMacro(tag, key, orig)
	local name = CYCLE_MACRO[tag]
	local body = CycleMacroBody(tag, orig)
	local icon = ARROWS[key] or "INV_MISC_QUESTIONMARK"
	if not DB.enabled then
		local st, origIcon = OffLook(orig)
		if st then
			icon = "INV_MISC_QUESTIONMARK"  -- the #showtooltip line sets the picture
		elseif origIcon then
			icon = origIcon
		end
	end
	local idx = GetMacroIndexByName(name)
	if idx and idx > 0 then
		local _, _, curBody = GetMacroInfo(idx)
		if curBody ~= body or lastIcon[tag] ~= icon then
			EditMacro(idx, name, icon, body)
			lastIcon[tag] = icon
		end
		return idx
	end
	lastIcon[tag] = icon
	local _, numChar = GetNumMacros()
	if numChar >= (MAX_CHARACTER_MACROS or 30) then return nil end
	return CreateMacro(name, icon, body, true)
end

-- What the cycle button does while DpadHeal is off: the slot's original action.
local function SetOffAttrs(tag, o)
	local t, spell, macro, item, macrotext
	if o and o.kind == "spell" then
		-- Cast it the way the gamepad bar would: helpful spells fall back to
		-- your soft friendly target and yourself when you have no friendly target.
		local name = C_Spell.GetSpellName(o.id)
		local ok, help = pcall(C_Spell.IsSpellHelpful, o.id)
		help = ok and notSecret(help) and help
		if name and notSecret(name) then
			t, macrotext = "macro", "/cast " .. (help and (FALLBACKS .. " ") or "") .. name
		else
			t, spell = "spell", o.id
		end
	elseif o and o.kind == "macro" then
		-- Run a copy of the macro's text. Starting the macro by name doesn't
		-- work here: the d-pad slot is itself a macro, and WoW won't let one
		-- macro start another. (For DpadHeal's own DH: macros this is the
		-- /cast with the targeting fallbacks.)
		local i = GetMacroIndexByName(o.name or "")
		local body = i and i > 0 and GetMacroBody and GetMacroBody(i)
		if body and body ~= "" then
			t, macrotext = "macro", body
		else
			t, macro = "macro", o.name
		end
	elseif o and o.kind == "item" then t, item = "item", "item:" .. tostring(o.id) end
	btn:SetAttribute("off" .. tag .. "type", t)
	btn:SetAttribute("off" .. tag .. "spell", spell)
	btn:SetAttribute("off" .. tag .. "macro", macro)
	btn:SetAttribute("off" .. tag .. "item", item)
	btn:SetAttribute("off" .. tag .. "macrotext", macrotext)
end

-- Put the slot back the way it was before DpadHeal (keeps the record unless asked).
local function RestoreSlot(tag, forget)
	if DB and DB.testNoSlots then return end
	local rec = CDB.dpad[tag]
	if not rec or not rec.slot then return end
	if IsOurs(rec.slot, tag) then
		local o = rec.orig or { kind = "empty" }
		if GetCursorInfo() then ClearCursor() end
		if o.kind == "empty" then
			PickupAction(rec.slot)
		else
			Pickup(o.kind, o.kind == "macro" and o.name or o.id)
			PlaceAction(rec.slot)
		end
		ClearCursor()
	end
	if forget then CDB.dpad[tag] = nil end
end

-- Make sure both d-pad slots hold DpadHeal's macros, remembering what was
-- there before. Out of combat only.
function DH.SyncDpad()
	if not DB then return end
	if DB.testNoSlots then return 99 end  -- test switch (/dph noslots)
	if InCombatLockdown() then dpadPending = true; return end
	if GetCursorInfo() then C_Timer.After(0.5, DH.SyncDpad); return end
	dpadPending = false
	local ks = KEYSETS[DB.keyset] or KEYSETS[1]
	-- In a raid DpadHeal also uses the In/Out slots; outside one it gives them back.
	local tags = IsInRaid() and { "prev", "next", "in", "out" } or { "prev", "next" }
	if not IsInRaid() then
		RestoreSlot("in", true)
		RestoreSlot("out", true)
	end
	local slots = {}
	for _, tag in ipairs(tags) do slots[tag] = SlotForKey(ks[tag]) end
	-- Buttons setting changed: give the old slots back first.
	for _, tag in ipairs(tags) do
		local rec = CDB.dpad[tag]
		if rec and rec.slot and slots[tag] and rec.slot ~= slots[tag] then
			for _, t in ipairs({ "prev", "next", "in", "out" }) do RestoreSlot(t, true) end
			wipe(lastIcon)
			break
		end
	end
	local found = 0
	for _, tag in ipairs(tags) do
		local key = ks[tag]
		local slot = slots[tag]
		local rec = CDB.dpad[tag]
		if slot and not DB.enabled then
			-- Off: put the real original back in the slot (an empty one is
			-- emptied). The record is kept; switching on records the slot again.
			found = found + 1
			if rec then
				if IsOurs(slot, tag) then RestoreSlot(tag) end
				SetOffAttrs(tag, rec.orig)
			end
		elseif slot then
			found = found + 1
			rec = CDB.dpad[tag] or {}
			CDB.dpad[tag] = rec
			rec.slot = slot
			if not IsOurs(slot, tag) then
				-- Whatever is there now becomes "what this slot does when off" --
				-- except an empty slot never replaces a real original already
				-- recorded (the slot was cleared, not changed on purpose).
				local now = ReadSlot(slot)
				if not (now.kind == "empty" and rec.orig and rec.orig.kind ~= "empty") then
					rec.orig = now
				end
				local idx = EnsureCycleMacro(tag, key, rec.orig)
				if idx then
					PickupMacro(idx)
					PlaceAction(slot)
					ClearCursor()
				else
					Print("Your character macro slots are full; free one so DpadHeal can use the d-pad.")
				end
			else
				EnsureCycleMacro(tag, key, rec.orig)
			end
			SetOffAttrs(tag, rec.orig)
		elseif rec then
			SetOffAttrs(tag, rec.orig)
		end
	end
	DH.dpadFound = found
	return found
end

---------------------------------------------------------------------------
-- Raid groups. Worked out out of combat (the game doesn't let secure code
-- read raid groups) and handed to the party button as attributes. Changes
-- to the raid during a fight are picked up when it ends.
---------------------------------------------------------------------------
local rosterGroups, rosterOrder = {}, {}
local rosterPending = false
local GROUP_ATTR_MAX = 40

local function GroupLabel(g)
	return g == 0 and "Tanks" or ("Group " .. tostring(g))
end

function DH.UpdateRaidRoster()
	if not DB or DB.testOff.attrs then return end  -- (test switch)
	if InCombatLockdown() then rosterPending = true; return end
	rosterPending = false
	-- Clear the old layout.
	for g = 0, 8 do
		for m = 1, (btn:GetAttribute("g" .. g .. "n") or 0) do btn:SetAttribute("g" .. g .. "m" .. m, nil) end
		btn:SetAttribute("g" .. g .. "n", nil)
	end
	for k = 1, 9 do btn:SetAttribute("go" .. k, nil) end
	wipe(rosterGroups); wipe(rosterOrder)
	if not IsInRaid() then
		btn:SetAttribute("gon", 0)
		btn:SetAttribute("gpos", nil)
		btn:SetAttribute("level", nil)
		DH.firstRaidLayout = nil
		return
	end
	local myGroup
	local tanks = {}
	for i = 1, math.min(GetNumGroupMembers(), GROUP_ATTR_MAX) do
		local u = "raid" .. i
		local _, _, subgroup, _, _, _, _, _, _, role = GetRaidRosterInfo(i)
		if type(subgroup) == "number" and notSecret(subgroup) then
			rosterGroups[subgroup] = rosterGroups[subgroup] or {}
			table.insert(rosterGroups[subgroup], u)
			if UnitIsUnit(u, "player") then myGroup = subgroup end
		end
		local assigned = UnitGroupRolesAssigned and UnitGroupRolesAssigned(u)
		if (notSecret(role) and role == "MAINTANK") or (notSecret(assigned) and assigned == "TANK") then
			table.insert(tanks, u)
		end
	end
	if #tanks > 0 then rosterGroups[0] = tanks; rosterOrder[1] = 0 end
	for g = 1, 8 do
		if rosterGroups[g] and #rosterGroups[g] > 0 then rosterOrder[#rosterOrder + 1] = g end
	end
	for _, g in ipairs(rosterOrder) do
		btn:SetAttribute("g" .. g .. "n", #rosterGroups[g])
		for m, u in ipairs(rosterGroups[g]) do btn:SetAttribute("g" .. g .. "m" .. m, u) end
	end
	for k, g in ipairs(rosterOrder) do btn:SetAttribute("go" .. k, g) end
	btn:SetAttribute("gon", #rosterOrder)
	-- First layout in this raid: start at your own group, choosing groups.
	if not DH.firstRaidLayout then
		DH.firstRaidLayout = true
		btn:SetAttribute("level", "group")
		for k, g in ipairs(rosterOrder) do
			if g == myGroup then btn:SetAttribute("gpos", k) end
		end
	end
end

-- Faint outline round the current group's frames while choosing groups.
local outlines = {}
local function NewOutline()
	local o = CreateFrame("Frame", nil, UIParent)
	o:EnableMouse(false)
	o:Hide()
	local function Line(p1, p2, w, h)
		local t = o:CreateTexture(nil, "OVERLAY")
		t:SetColorTexture(HL.r, HL.g, HL.b, 0.55)
		t:SetPoint(p1); t:SetPoint(p2)
		if w then t:SetWidth(w) end
		if h then t:SetHeight(h) end
	end
	Line("TOPLEFT", "TOPRIGHT", nil, 1)
	Line("BOTTOMLEFT", "BOTTOMRIGHT", nil, 1)
	Line("TOPLEFT", "BOTTOMLEFT", 1, nil)
	Line("TOPRIGHT", "BOTTOMRIGHT", 1, nil)
	return o
end

function DH.UpdateGroupOutline()
	for _, o in ipairs(outlines) do o:Hide() end
	if not (DB and DB.enabled and IsInRaid()) then return end
	if (btn:GetAttribute("level") or "group") ~= "group" then return end
	local g = btn:GetAttribute("go" .. (btn:GetAttribute("gpos") or 1))
	local members = g and rosterGroups[g]
	if not members then return end
	local i = 0
	for _, u in ipairs(members) do
		for _, f in ipairs(DH.FramesForUnit(u)) do
			i = i + 1
			local o = outlines[i] or NewOutline()
			outlines[i] = o
			o:ClearAllPoints()
			o:SetPoint("TOPLEFT", f, "TOPLEFT", -2, 2)
			o:SetPoint("BOTTOMRIGHT", f, "BOTTOMRIGHT", 2, -2)
			o:SetFrameStrata(f:GetFrameStrata())
			o:SetFrameLevel(f:GetFrameLevel() + 9)
			o:Show()
		end
	end
end

-- Short message when you move between groups or in/out of one.
local lastLevel, lastGroup
btn:HookScript("OnAttributeChanged", function(_, name)
	if name ~= "unit" or not DH.ready or not IsInRaid() then return end
	local level = btn:GetAttribute("level") or "group"
	local g = btn:GetAttribute("go" .. (btn:GetAttribute("gpos") or 1))
	if g == nil then return end
	if level ~= lastLevel or g ~= lastGroup then
		local text = (level == "member") and ("Inside " .. GroupLabel(g)) or GroupLabel(g)
		UIErrorsFrame:AddMessage(text, HL.r, HL.g, HL.b)
	end
	lastLevel, lastGroup = level, g
	C_Timer.After(0, DH.UpdateGroupOutline)
end)

function DH.RosterPending() return rosterPending end

---------------------------------------------------------------------------
-- Focus heals: heals on your bars become small macros that cast on your
-- pick (focus), or on your target if you have no friendly pick. Automatic.
---------------------------------------------------------------------------
local MAX_SLOT = 200
local MACRO_PREFIX = "DH:"

-- Spells DpadHeal sends to your pick: heals, heals over time, shields,
-- cleanses, buffs you cast on others, and a few other helpful spells. Listed by spell
-- ID (rank 1); every rank counts, matched by name in the game's language.
-- Not listed = stays a normal spell (totems, self-buffs, utility). Spells
-- that also hit enemies (Holy Shock, Penance) are left out on purpose.
local HEAL_SPELL_IDS = {
	-- Priest
	2050, 2054, 2060, 2061, 139, 17, 33076, 32546, 528, 552, 6346, 10060,
	1277371, -- Divine Grace (WoW Forever)
	-- Shaman
	331, 8004, 1064, 974, 526, 2870,
	-- Druid
	5185, 8936, 774, 18562, 33763, 2782, 2893, 8946, 29166,
	-- Paladin
	635, 19750, 633, 1022, 1044, 6940, 4987, 1152,
	-- Buffs you cast on others (raid buffing goes to your pick too)
	1243, 21562, 14752, 976, 1706,                  -- Priest: Power Word: Fortitude, Prayer of Fortitude, Divine Spirit, Shadow Protection, Levitate
	1126, 467,                                      -- Druid: Mark of the Wild, Thorns
	19740, 19742, 20217, 1038, 19977, 20911,        -- Paladin: Blessings of Might, Wisdom, Kings, Salvation, Light, Sanctuary
	1459, 1008, 604,                                -- Mage: Arcane Intellect, Amplify Magic, Dampen Magic
	546, 131,                                       -- Shaman: Water Walking, Water Breathing
	5697,                                           -- Warlock: Unending Breath
}

local healNames
local function HealNames()
	if healNames then return healNames end
	local names, count = {}, 0
	for _, id in ipairs(HEAL_SPELL_IDS) do
		local n = C_Spell.GetSpellName(id)
		if n and notSecret(n) then names[n] = true; count = count + 1 end
	end
	if count > 0 then healNames = names end  -- spell data not loaded yet: try again later
	return names
end

local function IsHealSpell(spellID)
	local name = C_Spell.GetSpellName(spellID)
	if not name or not notSecret(name) then return false end
	if DB and DB.healRemove and DB.healRemove[name] then return false end
	if DB and DB.healAdd and DB.healAdd[name] then return true end
	return HealNames()[name] or false
end

local function FocusMacroBody(name)
	if DB and (not DB.enabled or DB.mode ~= "focus") then
		return "#showtooltip " .. name .. "\n/cast " .. FALLBACKS .. " " .. name
	end
	-- Your d-pad pick first.
	return "#showtooltip " .. name .. "\n/cast [@focus,help,nodead]" .. FALLBACKS .. " " .. name
end

local syncPending = false
function DH.SyncMacroBodies()
	if DB and DB.testOff and DB.testOff.macros then return end  -- test switch
	if InCombatLockdown() then syncPending = true; return end
	syncPending = false
	for i = (MAX_ACCOUNT_MACROS or 120) + (MAX_CHARACTER_MACROS or 30), 1, -1 do
		local name, icon, body = GetMacroInfo(i)
		if name and name:sub(1, #MACRO_PREFIX) == MACRO_PREFIX and body then
			local line = body:match("/cast[^\n]*")
			local spell = line and line:gsub("%b[]", ""):match("^/cast%s+(.-)%s*$")
			if spell and spell ~= "" then
				local want = FocusMacroBody(spell)
				if body ~= want then EditMacro(i, name, icon, want) end
			end
		end
	end
end

local function GetOrCreateHealMacro(name)
	local mname = (MACRO_PREFIX .. name):sub(1, 16)
	local idx = GetMacroIndexByName(mname)
	local body = FocusMacroBody(name)
	if idx and idx > 0 then
		EditMacro(idx, mname, "INV_MISC_QUESTIONMARK", body)
		return idx
	end
	local _, numChar = GetNumMacros()
	if numChar >= (MAX_CHARACTER_MACROS or 30) then return nil end
	return CreateMacro(mname, "INV_MISC_QUESTIONMARK", body, true)
end

local function FindHeals()
	local found = {}
	for slot = 1, MAX_SLOT do
		if HasAction(slot) then
			local kind, id = GetActionInfo(slot)
			if kind == "spell" and id and IsHealSpell(id) then
				found[#found + 1] = { slot = slot, spellID = id }
			end
		end
	end
	return found
end

-- Heal macros DpadHeal must keep even though they aren't on a bar
-- (they're what a d-pad slot does while DpadHeal is off).
local function KeptMacroNames()
	local keep = {}
	for _, rec in pairs(CDB.dpad) do
		if rec.orig and rec.orig.kind == "macro" and rec.orig.name then keep[rec.orig.name] = true end
	end
	return keep
end

function DH.ConvertHeals(quiet)
	if InCombatLockdown() then return false end
	if DB and DB.testNoSlots then return false end  -- test switch (/dph noslots)
	if GetCursorInfo() then
		if quiet then return false end
		ClearCursor()
	end
	-- Put back any spell that was switched but doesn't count as a heal now
	-- (e.g. self-only buffs switched by an older version).
	for slot, spellID in pairs(CDB.converted) do
		if not IsHealSpell(spellID) then
			local kind = GetActionInfo(slot)
			local name = kind == "macro" and GetActionText(slot)
			if name and name:sub(1, #MACRO_PREFIX) == MACRO_PREFIX then
				Pickup("spell", spellID)
				PlaceAction(slot)
				ClearCursor()
			end
			CDB.converted[slot] = nil
		end
	end
	local done, full = 0, false
	for _, h in ipairs(FindHeals()) do
		local name = C_Spell.GetSpellName(h.spellID)
		if name and notSecret(name) then
			local idx = GetOrCreateHealMacro(name)
			if not idx then full = true; break end
			PickupMacro(idx)
			PlaceAction(h.slot)
			ClearCursor()
			CDB.converted[h.slot] = h.spellID
			done = done + 1
		end
	end
	-- Delete DpadHeal heal macros no longer in use (keeps macro slots free).
	local inUse = KeptMacroNames()
	for slot = 1, MAX_SLOT do
		if HasAction(slot) and GetActionInfo(slot) == "macro" then
			local t = GetActionText(slot)
			if t then inUse[t] = true end
		end
	end
	for i = (MAX_ACCOUNT_MACROS or 120) + (MAX_CHARACTER_MACROS or 30), 1, -1 do
		local name = GetMacroInfo(i)
		if name and name:sub(1, #MACRO_PREFIX) == MACRO_PREFIX and not inUse[name] then DeleteMacro(i) end
	end
	if not quiet and done == 0 then Print("No new heals found on your action bars.") end
	if full then
		Print("Your character macro slots are full, so some heals weren't switched to your pick. Free a few macro slots.")
	end
	return true
end

function DH.UndoHeals(quiet)
	if not CanChange() then return false end
	if GetCursorInfo() then ClearCursor() end
	local restored = 0
	for slot, spellID in pairs(CDB.converted) do
		local kind = GetActionInfo(slot)
		local name = kind == "macro" and GetActionText(slot)
		if name and name:sub(1, #MACRO_PREFIX) == MACRO_PREFIX then
			Pickup("spell", spellID)
			PlaceAction(slot)
			ClearCursor()
			restored = restored + 1
		end
	end
	wipe(CDB.converted)
	-- A d-pad slot's "off" action that was a heal macro becomes the plain spell.
	for tag, rec in pairs(CDB.dpad) do
		local o = rec.orig
		if o and o.kind == "macro" and o.name and o.name:sub(1, #MACRO_PREFIX) == MACRO_PREFIX then
			local i = GetMacroIndexByName(o.name)
			local sid = i and i > 0 and GetMacroSpell and GetMacroSpell(i)
			if sid then rec.orig = { kind = "spell", id = sid } end
			SetOffAttrs(tag, rec.orig)
		end
	end
	for i = (MAX_ACCOUNT_MACROS or 120) + (MAX_CHARACTER_MACROS or 30), 1, -1 do
		local name = GetMacroInfo(i)
		if name and name:sub(1, #MACRO_PREFIX) == MACRO_PREFIX then DeleteMacro(i) end
	end
	if not quiet then Print(restored .. " heal button(s) put back to normal spells.") end
	return true
end

-- Automatic: when your bars change (a heal dragged from the spellbook, or
-- a newly learned spell placed by the game), switch new heals, and keep the
-- d-pad slots set up.
local convertQueued, convertPending = false, false

local function AutoOn()
	return CDB and CDB.autoHeals and DB.mode == "focus" and DB.enabled
end

function DH.QueueConvert(delay)
	if convertQueued then return end
	convertQueued = true
	C_Timer.After(delay or 0.3, function()
		convertQueued = false
		if not DB then return end
		if InCombatLockdown() then convertPending = true; return end
		if GetCursorInfo() then DH.QueueConvert(0.5); return end
		convertPending = false
		DH.SyncDpad()
		if AutoOn() then DH.ConvertHeals(true) end
	end)
end

---------------------------------------------------------------------------
-- Hide the default focus frame.
---------------------------------------------------------------------------
local hiddenParent = CreateFrame("Frame")
hiddenParent:Hide()

-- Moving the focus frame from addon code can taint Edit Mode's layout (and
-- with it the buff bar, loot window and gamepad bindings), so only touch it
-- when hiding is on, or to undo our own move.
local focusMoved = false
local function ApplyFocusFrame()
	if not FocusFrame then return end
	if DB.hideFocusFrame then
		if not focusMoved then
			FocusFrame:SetParent(hiddenParent)
			focusMoved = true
		end
	elseif focusMoved then
		FocusFrame:SetParent(UIParent)
		focusMoved = false
	end
end

---------------------------------------------------------------------------
-- On/off key: saved by DpadHeal and applied as a top-priority binding.
---------------------------------------------------------------------------
local keyOwner = CreateFrame("Frame")
local appliedToggleKeys

function DH.ApplyToggleKeyOverride()
	if InCombatLockdown() or not DB then return end
	-- Test switch (/dph nokey): set no override binding at all.
	if DB.testNoKey then
		if appliedToggleKeys then ClearOverrideBindings(keyOwner); appliedToggleKeys = nil end
		return
	end
	local keys = { GetBindingKey(TOGGLE_CMD) }
	if DB.toggleKey then table.insert(keys, 1, DB.toggleKey) end
	local sig = table.concat(keys, ",")
	if sig == appliedToggleKeys then return end
	appliedToggleKeys = sig
	ClearOverrideBindings(keyOwner)
	for _, k in ipairs(keys) do
		SetOverrideBindingClick(keyOwner, true, k, "DpadHealToggle", "LeftButton")
	end
end

function DH.GetToggleKeyText()
	local k = (DB and DB.toggleKey) or GetBindingKey(TOGGLE_CMD)
	return k and GetBindingText(k) or "Not bound"
end

function DH.SetToggleKey(key)
	if not CanChange() then return false end
	local old = GetBindingKey(TOGGLE_CMD)
	while old do
		SetBinding(old)
		old = GetBindingKey(TOGGLE_CMD)
	end
	DB.toggleKey = key
	if key then
		Print("On/off is now " .. GetBindingText(key) .. ".")
	else
		Print("On/off key cleared.")
	end
	SaveBindings(GetCurrentBindingSet())
	DH.ApplyToggleKeyOverride()
	return true
end

---------------------------------------------------------------------------
-- Reacting to on/off
---------------------------------------------------------------------------
local function ApplyPhase()
	if DB and DB.testOff and DB.testOff.attrs then return end  -- test switch
	local phase = GetCVarBool("ActionButtonUseKeyDown") and true or false
	btn:SetAttribute("pressphase", phase)
	toggle:SetAttribute("pressphase", phase)
end

toggle:HookScript("OnAttributeChanged", function(_, name, value)
	if name == "pendingon" then
		if DH.ready and not DH.applyingPending then
			if value then
				UIErrorsFrame:AddMessage("DpadHeal on after combat", 1, 0.82, 0)
			else
				UIErrorsFrame:AddMessage("DpadHeal stays off", 0.7, 0.7, 0.7)
			end
		end
		return
	end
	if name ~= "enabled" or not DB then return end
	DB.enabled = value and true or false
	if DH.Did then DH.Did(DB.enabled and "turned on" or "turned off") end
	DH.UpdateGlow()
	if DH.ready then
		UIErrorsFrame:AddMessage(DB.enabled and "DpadHeal on" or "DpadHeal off",
			DB.enabled and 0.3 or 0.7, DB.enabled and 1 or 0.7, DB.enabled and 0.5 or 0.7)
		-- Icons and heal macros follow on/off (after combat if in a fight).
		DH.SyncMacroBodies()
		DH.SyncDpad()
		if DB.enabled then DH.QueueConvert() end
	end
end)

---------------------------------------------------------------------------
-- Setup
---------------------------------------------------------------------------
local pendingInit = false

local function Init()
	if InCombatLockdown() then pendingInit = true; return end
	pendingInit = false
	ApplyPhase()
	if not DB.testOff.attrs then  -- test switch
		btn:SetAttribute("seltype", DB.mode)
		toggle:SetAttribute("enabled", DB.enabled)
	end
	ApplyFocusFrame()
	DH.ApplyToggleKeyOverride()
	DH.UpdateGlow()
	DH.SyncMacroBodies()
	DH.ready = true
	-- The gamepad bar finishes setting up a moment after login.
	DH.SyncDpad()
	C_Timer.After(2, function() if not DH.dpadFound or DH.dpadFound < 2 then DH.SyncDpad() end end)
	C_Timer.After(6, function()
		if (not DH.dpadFound or DH.dpadFound < 2) and DH.SyncDpad() == 0 then
			Print("Couldn't find the gamepad bar's d-pad slots. Is the gamepad UI on?")
		end
	end)
	DH.QueueConvert(2)
end

function DH.SetEnabled(v)
	if InCombatLockdown() then
		Print("Use your on/off key during combat (it can turn DpadHeal off any time, or on after the fight).")
		return false
	end
	toggle:SetAttribute("enabled", v and true or false)
	return true
end

function DH.NextMode()
	if not CanChange() then return false end
	DB.mode = (DB.mode == "target") and "focus" or "target"
	btn:SetAttribute("seltype", DB.mode)
	if DB.mode == "focus" then
		if CDB.autoHeals then DH.ConvertHeals(true) end
	else
		DH.UndoHeals(true)
	end
	DH.SyncMacroBodies()
	DH.UpdateGlow()
	return true
end

function DH.NextKeyset()
	if not CanChange() then return false end
	DB.keyset = (DB.keyset % #KEYSETS) + 1
	DH.SyncDpad()
	return true
end

function DH.SetHideFocusFrame(v)
	if not CanChange() then return false end
	DB.hideFocusFrame = v and true or false
	ApplyFocusFrame()
	return true
end

---------------------------------------------------------------------------
-- Reset: put everything back the way it was before DpadHeal and turn it off.
---------------------------------------------------------------------------
function DH.Reset()
	if InCombatLockdown() then
		Print("Can't reset during combat; try again after the fight.")
		return false
	end
	if GetCursorInfo() then ClearCursor() end
	-- Heals back to normal spells first (this also turns a heal macro that a
	-- d-pad slot held into the plain spell, so the slot gets the spell back).
	DH.UndoHeals(true)
	for _, t in ipairs({ "prev", "next", "in", "out" }) do RestoreSlot(t, true) end
	wipe(CDB.dpad)
	for name in pairs(OUR_MACROS) do
		local i = GetMacroIndexByName(name)
		if i and i > 0 then DeleteMacro(i) end
	end
	toggle:SetAttribute("pendingon", false)
	toggle:SetAttribute("type", nil)
	toggle:SetAttribute("enabled", false)
	DB.hideFocusFrame = false
	ApplyFocusFrame()
	Print("Everything DpadHeal changed has been put back, and it's now off. "
		.. "Press your on/off key (or tick Enabled in /dph) to set it up again.")
	return true
end

-- Reset confirmation. DpadHeal's own small window, not a game popup: adding
-- an entry to the game's popup list (StaticPopupDialogs) taints that list,
-- and with the gamepad UI on, the game then blocks its own gamepad bindings,
-- loot window and buff timers until the next /reload.
local resetDialog
function DH.ConfirmReset()
	if not resetDialog then
		local d = CreateFrame("Frame", nil, UIParent, "BackdropTemplate")
		d:SetSize(340, 130)
		d:SetPoint("CENTER", 0, 120)
		d:SetFrameStrata("DIALOG")
		d:SetBackdrop({
			bgFile = "Interface\\DialogFrame\\UI-DialogBox-Background",
			edgeFile = "Interface\\DialogFrame\\UI-DialogBox-Border",
			tile = true, tileSize = 32, edgeSize = 32,
			insets = { left = 11, right = 12, top = 12, bottom = 11 },
		})
		d:EnableMouse(true)
		local text = d:CreateFontString(nil, "ARTWORK", "GameFontHighlight")
		text:SetPoint("TOP", 0, -22)
		text:SetWidth(300)
		text:SetText("Reset DpadHeal?\n\nYour d-pad slots and heals go back to how they were before DpadHeal, "
			.. "its macros are deleted, and it's turned off.")
		local yes = CreateFrame("Button", nil, d, "UIPanelButtonTemplate")
		yes:SetSize(110, 24)
		yes:SetPoint("BOTTOMRIGHT", d, "BOTTOM", -6, 18)
		yes:SetText("Reset")
		yes:SetScript("OnClick", function() d:Hide(); DH.Reset() end)
		local no = CreateFrame("Button", nil, d, "UIPanelButtonTemplate")
		no:SetSize(110, 24)
		no:SetPoint("BOTTOMLEFT", d, "BOTTOM", 6, 18)
		no:SetText("Cancel")
		no:SetScript("OnClick", function() d:Hide() end)
		resetDialog = d
	end
	resetDialog:Show()
end

---------------------------------------------------------------------------
-- Settings panel (Options > AddOns > DpadHeal)
---------------------------------------------------------------------------
local category

local function BuildSettings()
	local panel = CreateFrame("Frame")
	panel:Hide()  -- the Settings window shows it; never leave it "visible" on its own
	panel.name = "DpadHeal"

	local title = panel:CreateFontString(nil, "ARTWORK", "GameFontNormalLarge")
	title:SetPoint("TOPLEFT", 16, -16)
	title:SetText("DpadHeal")

	local sub = panel:CreateFontString(nil, "ARTWORK", "GameFontHighlightSmall")
	sub:SetPoint("TOPLEFT", title, "BOTTOMLEFT", 0, -6)
	sub:SetText("D-pad party selection for controller healing. Settings can't be changed in combat.")

	local refreshers = {}
	local y = -70

	local function Check(label, tip, get, set)
		local cb = CreateFrame("CheckButton", nil, panel, "UICheckButtonTemplate")
		cb:SetPoint("TOPLEFT", 16, y)
		local t = cb:CreateFontString(nil, "ARTWORK", "GameFontHighlight")
		t:SetPoint("LEFT", cb, "RIGHT", 4, 0)
		t:SetText(label)
		if tip then
			local d = cb:CreateFontString(nil, "ARTWORK", "GameFontDisableSmall")
			d:SetPoint("TOPLEFT", t, "BOTTOMLEFT", 0, -2)
			d:SetText(tip)
		end
		cb:SetScript("OnClick", function(s)
			if not set(s:GetChecked()) then s:SetChecked(get()) end
		end)
		refreshers[#refreshers + 1] = function() cb:SetChecked(get()) end
		y = y - 40
	end

	local function Cycler(label, tip, getText, onClick)
		local l = panel:CreateFontString(nil, "ARTWORK", "GameFontHighlight")
		l:SetPoint("TOPLEFT", 20, y - 6)
		l:SetText(label)
		local b = CreateFrame("Button", nil, panel, "UIPanelButtonTemplate")
		b:SetSize(340, 24)
		b:SetPoint("TOPLEFT", 120, y - 2)
		b:SetScript("OnClick", function(s) onClick(); s:SetText(getText()) end)
		refreshers[#refreshers + 1] = function() b:SetText(getText()) end
		if tip then
			local d = panel:CreateFontString(nil, "ARTWORK", "GameFontDisableSmall")
			d:SetPoint("TOPLEFT", l, "BOTTOMLEFT", 0, -10)
			d:SetText(tip)
		end
		y = y - 56
	end

	Check("Enabled",
		"When off, your d-pad slots do what they did before DpadHeal.",
		function() return toggle:GetAttribute("enabled") and true or false end,
		DH.SetEnabled)

	-- On/off key capture
	do
		local l = panel:CreateFontString(nil, "ARTWORK", "GameFontHighlight")
		l:SetPoint("TOPLEFT", 20, y - 6)
		l:SetText("On/off key:")
		local b = CreateFrame("Button", nil, panel, "UIPanelButtonTemplate")
		b:SetSize(220, 24)
		b:SetPoint("TOPLEFT", 120, y - 2)
		local clear = CreateFrame("Button", nil, panel, "UIPanelButtonTemplate")
		clear:SetSize(70, 24)
		clear:SetPoint("LEFT", b, "RIGHT", 6, 0)
		clear:SetText("Clear")

		local IGNORE = {
			LSHIFT = true, RSHIFT = true, LCTRL = true, RCTRL = true, LALT = true, RALT = true,
			LMETA = true, RMETA = true, UNKNOWN = true,
		}
		-- Key handlers are attached ONLY while waiting for a press; attached at
		-- other times they'd swallow Esc/Start.
		local Capture
		local function StopListening()
			b.listening = false
			b:SetScript("OnKeyDown", nil)
			if b.HasScript and b:HasScript("OnGamePadButtonDown") then
				b:SetScript("OnGamePadButtonDown", nil)
			end
			b:EnableKeyboard(false)
			if b.SetPropagateKeyboardInput then b:SetPropagateKeyboardInput(true) end
			if b.EnableGamePadButton then b:EnableGamePadButton(false) end
			b:SetText(DH.GetToggleKeyText())
		end
		Capture = function(_, key)
			if not b.listening then return end
			if IGNORE[key] or key == GetCVar("GamePadEmulateShift") or key == GetCVar("GamePadEmulateCtrl")
				or key == GetCVar("GamePadEmulateAlt") then
				return
			end
			if key == "ESCAPE" then StopListening(); return end
			local combo = (IsAltKeyDown() and "ALT-" or "") .. (IsControlKeyDown() and "CTRL-" or "")
				.. (IsShiftKeyDown() and "SHIFT-" or "") .. key
			StopListening()
			DH.SetToggleKey(combo)
			b:SetText(DH.GetToggleKeyText())
		end
		b:SetScript("OnClick", function()
			if InCombatLockdown() then Print("Can't change keybinds in combat."); return end
			b.listening = true
			b:SetText("|cffffd100Press a key or button...|r")
			b:SetScript("OnKeyDown", Capture)
			b:EnableKeyboard(true)
			if b.SetPropagateKeyboardInput then b:SetPropagateKeyboardInput(false) end
			if b.HasScript and b:HasScript("OnGamePadButtonDown") then
				b:SetScript("OnGamePadButtonDown", Capture)
				if b.EnableGamePadButton then b:EnableGamePadButton(true) end
			end
		end)
		StopListening()
		b:SetScript("OnHide", StopListening)
		clear:SetScript("OnClick", function()
			DH.SetToggleKey(nil)
			b:SetText(DH.GetToggleKeyText())
		end)
		refreshers[#refreshers + 1] = function() if not b.listening then b:SetText(DH.GetToggleKeyText()) end end
		local d = panel:CreateFontString(nil, "ARTWORK", "GameFontDisableSmall")
		d:SetPoint("TOPLEFT", l, "BOTTOMLEFT", 0, -10)
		d:SetText("Click, then press the key or controller button. Esc cancels. Works in combat.")
		y = y - 56
	end

	Cycler("Selection:", nil,
		function() return MODES[DB.mode] end,
		DH.NextMode)

	Cycler("Buttons:",
		"Which d-pad slots on your gamepad bar pick the previous / next member.",
		function() return (KEYSETS[DB.keyset] or KEYSETS[1]).label end,
		DH.NextKeyset)

	Check("Send heals to my pick automatically",
		"Heals on your bars go to the member you pick; attacks still go to your target.",
		function() return CDB.autoHeals end,
		DH.SetAutoHeals)

	Check("Hide the default focus frame",
		"Your focus is your heal pick, so the focus frame is usually just clutter.",
		function() return DB.hideFocusFrame end,
		DH.SetHideFocusFrame)

	local reset = CreateFrame("Button", nil, panel, "UIPanelButtonTemplate")
	reset:SetSize(200, 24)
	reset:SetPoint("TOPLEFT", 16, y - 4)
	reset:SetText("Reset DpadHeal...")
	reset:SetScript("OnClick", function() DH.ConfirmReset() end)
	local resetTip = panel:CreateFontString(nil, "ARTWORK", "GameFontDisableSmall")
	resetTip:SetPoint("LEFT", reset, "RIGHT", 10, 0)
	resetTip:SetText("Puts your bars back the way they were and turns DpadHeal off.")
	y = y - 40

	local help = panel:CreateFontString(nil, "ARTWORK", "GameFontHighlightSmall")
	help:SetPoint("TOPLEFT", 16, y - 10)
	help:SetWidth(580)
	help:SetJustifyH("LEFT")
	help:SetText(
		"DpadHeal puts a Prev/Next party action in your gamepad bar's d-pad slots. Trigger combos on the "
		.. "d-pad are untouched. Whatever was in those slots runs while DpadHeal is off.\n\n"
		.. "Choose which spells go to your pick under DpadHeal > Healing spells.\n"
		.. "Slash commands: /dph (this page), /dph toggle, /dph heals, /dph reset, /dph debug")

	panel:SetScript("OnShow", function()
		for _, f in ipairs(refreshers) do f() end
	end)

	category = Settings.RegisterCanvasLayoutCategory(panel, "DpadHeal")
	Settings.RegisterAddOnCategory(category)
end

---------------------------------------------------------------------------
-- Debug window (selectable text)
---------------------------------------------------------------------------
local debugFrame

local function Describe(o)
	if not o then return "nothing recorded" end
	if o.kind == "empty" then return "empty" end
	return o.kind .. " " .. tostring(o.name or o.id) .. " (" .. tostring(OrigName(o)) .. ")"
end

-- A window with copyable text (click the text, Ctrl+A, Ctrl+C).
function DH.ShowTextWindow(title, text)
	if not debugFrame then
		debugFrame = CreateFrame("Frame", "DpadHealDebug", UIParent, "BackdropTemplate")
		debugFrame:SetSize(600, 260)
		debugFrame:SetPoint("CENTER")
		debugFrame:SetFrameStrata("DIALOG")
		debugFrame:SetBackdrop({ bgFile = "Interface\\Buttons\\WHITE8X8", edgeFile = "Interface\\Buttons\\WHITE8X8", edgeSize = 1 })
		debugFrame:SetBackdropColor(0, 0, 0, 0.9)
		debugFrame:SetBackdropBorderColor(0.2, 1, 0.2, 1)
		local close = CreateFrame("Button", nil, debugFrame, "UIPanelCloseButton")
		close:SetPoint("TOPRIGHT")
		local sf = CreateFrame("ScrollFrame", nil, debugFrame, "UIPanelScrollFrameTemplate")
		sf:SetPoint("TOPLEFT", 10, -28)
		sf:SetPoint("BOTTOMRIGHT", -30, 10)
		local eb = CreateFrame("EditBox", nil, sf)
		eb:SetMultiLine(true)
		eb:SetFontObject(ChatFontNormal)
		eb:SetWidth(550)
		eb:SetAutoFocus(false)
		eb:SetScript("OnEscapePressed", function() debugFrame:Hide() end)
		debugFrame:SetScript("OnHide", function() eb:ClearFocus() end)
		sf:SetScrollChild(eb)
		debugFrame.eb = eb
		local t = debugFrame:CreateFontString(nil, "OVERLAY", "GameFontNormal")
		t:SetPoint("TOPLEFT", 10, -8)
		debugFrame.title = t
	end
	debugFrame.title:SetText(title .. " (click text, Ctrl+A, Ctrl+C)")
	debugFrame.eb:SetText(text)
	debugFrame:Show()
end

function DH.ShowDebug()
	DH.Did("opened debug window")
	local lines = { "DpadHeal debug" }
	if DH.blocked and #DH.blocked > 0 then
		lines[#lines + 1] = "BLOCKED ACTIONS (newest last):"
		for _, b in ipairs(DH.blocked) do lines[#lines + 1] = "  " .. b end
	end
	do
		local parts = {}
		for name, p in pairs(DH.perf) do
			parts[#parts + 1] = string.format("%s: %d runs, %.0f ms total, slowest %.1f ms", name, p.n, p.ms, p.max)
		end
		table.sort(parts)
		lines[#lines + 1] = "Timing since login: " .. (#parts > 0 and table.concat(parts, " | ") or "nothing yet")
	end
	lines[#lines + 1] = "Enabled: " .. tostring(DB.enabled) .. "  Mode: " .. DB.mode
		.. "  Buttons: " .. (KEYSETS[DB.keyset] or KEYSETS[1]).label
	local ks = KEYSETS[DB.keyset] or KEYSETS[1]
	for _, tag in ipairs(IsInRaid() and { "prev", "next", "in", "out" } or { "prev", "next" }) do
		local key = ks[tag]
		local slot, f = SlotForKey(key)
		local rec = CDB.dpad[tag]
		lines[#lines + 1] = string.format("%s (%s): bar button %s, slot %s, holds DpadHeal macro: %s",
			tag, key, f and (f:GetName() or "?") or "not found", tostring(slot),
			tostring(slot and IsOurs(slot, tag)))
		lines[#lines + 1] = "    when off does: " .. Describe(rec and rec.orig)
			.. " [type=" .. tostring(btn:GetAttribute("off" .. tag .. "type")) .. "]"
		local mi = GetMacroIndexByName(CYCLE_MACRO[tag])
		if mi and mi > 0 then
			local _, _, body = GetMacroInfo(mi)
			lines[#lines + 1] = "    macro: " .. (body or ""):gsub("\n", " | ")
		end
	end
	if IsInRaid() then
		local parts = {}
		for k = 1, (btn:GetAttribute("gon") or 0) do
			local g = btn:GetAttribute("go" .. k)
			parts[#parts + 1] = string.format("%s(%d)", GroupLabel(g), btn:GetAttribute("g" .. g .. "n") or 0)
		end
		lines[#lines + 1] = "Raid: " .. table.concat(parts, " ") .. " | level: " .. tostring(btn:GetAttribute("level"))
			.. " | current: " .. tostring(btn:GetAttribute("gpos"))
	end
	lines[#lines + 1] = "Trigger settings: shift=" .. tostring(GetCVar("GamePadEmulateShift")) .. " ctrl="
		.. tostring(GetCVar("GamePadEmulateCtrl")) .. " alt=" .. tostring(GetCVar("GamePadEmulateAlt"))
	do
		local names = {}
		for _, f in ipairs(unitFrames) do
			names[#names + 1] = (f:GetName() or "unnamed") .. "=" .. tostring(FrameUnit(f))
		end
		lines[#lines + 1] = string.format("Party frames found: %d (highlighting %d): %s", #unitFrames,
			DH.glowReport or 0, table.concat(names, ", "):sub(1, 600))
	end
	lines[#lines + 1] = "On/off key: " .. DH.GetToggleKeyText()
	lines[#lines + 1] = "Act on key down: " .. tostring(GetCVarBool("ActionButtonUseKeyDown"))

	DH.ShowTextWindow("DpadHeal debug", table.concat(lines, "\n"))
	-- No automatic focus: a focused text box makes the gamepad UI react, which
	-- has caused "blocked" messages. Click the text to copy it.
end

---------------------------------------------------------------------------
-- Heal list: see and adjust which spells go to your pick.
---------------------------------------------------------------------------
function DH.ListHeals()
	local onBars, seen = {}, {}
	for slot = 1, MAX_SLOT do
		if HasAction(slot) then
			local kind, id = GetActionInfo(slot)
			local spellID = (kind == "spell" and id) or (kind == "macro" and CDB.converted[slot])
			local name = spellID and C_Spell.GetSpellName(spellID)
			if name and not seen[name] and IsHealSpell(spellID) then
				seen[name] = true
				onBars[#onBars + 1] = name
			end
		end
	end
	table.sort(onBars)
	Print("Heals on your bars that go to your pick: " .. (#onBars > 0 and table.concat(onBars, ", ") or "none"))
	local add, rem = {}, {}
	for n in pairs(DB.healAdd) do add[#add + 1] = n end
	for n in pairs(DB.healRemove) do rem[#rem + 1] = n end
	if #add > 0 then Print("Added by you: " .. table.concat(add, ", ")) end
	if #rem > 0 then Print("Removed by you: " .. table.concat(rem, ", ")) end
	Print("Change with /dph heal add <spell>, /dph heal remove <spell>, /dph heal reset")
end

function DH.EditHealList(op, typed)
	if not typed or typed == "" then return end
	-- Find the spell's proper name (the slash command arrives lower-cased).
	local info = C_Spell.GetSpellInfo and C_Spell.GetSpellInfo(typed)
	local name = info and info.name
	if not name then
		Print("Couldn't find a spell called \"" .. typed .. "\". Check the spelling (as in your spellbook).")
		return
	end
	if op == "add" then
		DB.healRemove[name] = nil
		DB.healAdd[name] = true
		Print(name .. " will go to your pick.")
	elseif op == "remove" then
		DB.healAdd[name] = nil
		DB.healRemove[name] = true
		Print(name .. " will stay a normal spell.")
	else
		return
	end
	DH.QueueConvert()  -- applies it (after combat if you're in a fight)
end

-- Turn one spell on or off for your pick from the settings page. If that
-- matches DpadHeal's built-in list, your override is simply cleared.
function DH.SetHealSpell(name, on)
	if not name then return end
	local builtIn = HealNames()[name] and true or false
	DB.healAdd[name], DB.healRemove[name] = nil, nil
	if on ~= builtIn then
		if on then DB.healAdd[name] = true else DB.healRemove[name] = true end
	end
	DH.QueueConvert()  -- applies it (after combat if you're in a fight)
end

---------------------------------------------------------------------------
-- Settings sub-page: Healing spells (tick = goes to your pick)
---------------------------------------------------------------------------
local function HelpfulSpell(id)
	local ok, help = pcall(C_Spell.IsSpellHelpful, id)
	return ok and notSecret(help) and help and true or false
end

-- Spells worth listing: helpful spells on your bars, anything on the
-- built-in list, and anything you've added or removed.
local function CandidateSpells()
	local list, seen = {}, {}
	local function add(name, icon)
		if name and notSecret(name) and not seen[name] then
			seen[name] = true
			list[#list + 1] = { name = name, icon = icon }
		end
	end
	for slot = 1, MAX_SLOT do
		if HasAction(slot) then
			local kind, id = GetActionInfo(slot)
			local spellID = (kind == "spell" and id) or (kind == "macro" and CDB.converted[slot])
			if spellID and (HelpfulSpell(spellID) or IsHealSpell(spellID)) then
				local name = C_Spell.GetSpellName(spellID)
				add(name, C_Spell.GetSpellTexture and C_Spell.GetSpellTexture(spellID))
			end
		end
	end
	for name in pairs(DB.healAdd) do
		local info = C_Spell.GetSpellInfo and C_Spell.GetSpellInfo(name)
		add(name, info and info.iconID)
	end
	for name in pairs(DB.healRemove) do
		local info = C_Spell.GetSpellInfo and C_Spell.GetSpellInfo(name)
		add(name, info and info.iconID)
	end
	table.sort(list, function(a, b) return a.name < b.name end)
	return list
end

local function BuildHealSettings(parent)
	local panel = CreateFrame("Frame")
	panel:Hide()
	panel.name = "Healing spells"

	local title = panel:CreateFontString(nil, "ARTWORK", "GameFontNormalLarge")
	title:SetPoint("TOPLEFT", 16, -16)
	title:SetText("Healing spells")
	local sub = panel:CreateFontString(nil, "ARTWORK", "GameFontHighlightSmall")
	sub:SetPoint("TOPLEFT", title, "BOTTOMLEFT", 0, -6)
	sub:SetWidth(580)
	sub:SetJustifyH("LEFT")
	sub:SetText("Ticked spells go to the member you pick with the d-pad; unticked ones stay normal spells. "
		.. "Shown: helpful spells on your bars. Changes apply out of combat.")

	local sf = CreateFrame("ScrollFrame", nil, panel, "UIPanelScrollFrameTemplate")
	sf:SetPoint("TOPLEFT", 12, -70)
	sf:SetPoint("BOTTOMRIGHT", -34, 70)
	local content = CreateFrame("Frame", nil, sf)
	content:SetSize(540, 10)
	sf:SetScrollChild(content)

	local empty = content:CreateFontString(nil, "ARTWORK", "GameFontDisable")
	empty:SetPoint("TOPLEFT", 8, -8)
	empty:SetText("No helpful spells on your bars yet.")

	local rows = {}
	local function Row(i)
		if rows[i] then return rows[i] end
		local r = CreateFrame("Frame", nil, content)
		r:SetSize(540, 28)
		r:SetPoint("TOPLEFT", 0, -(i - 1) * 30)
		r.cb = CreateFrame("CheckButton", nil, r, "UICheckButtonTemplate")
		r.cb:SetPoint("LEFT", 0, 0)
		r.icon = r:CreateTexture(nil, "ARTWORK")
		r.icon:SetSize(22, 22)
		r.icon:SetPoint("LEFT", r.cb, "RIGHT", 4, 0)
		r.label = r:CreateFontString(nil, "ARTWORK", "GameFontHighlight")
		r.label:SetPoint("LEFT", r.icon, "RIGHT", 8, 0)
		r.tag = r:CreateFontString(nil, "ARTWORK", "GameFontDisableSmall")
		r.tag:SetPoint("LEFT", r.label, "RIGHT", 10, 0)
		rows[i] = r
		return r
	end

	local function Refresh()
		local list = CandidateSpells()
		local builtIn = HealNames()
		for _, r in ipairs(rows) do r:Hide() end
		empty:SetShown(#list == 0)
		for i, sp in ipairs(list) do
			local r = Row(i)
			local name = sp.name
			r.icon:SetTexture(sp.icon or 134400)
			r.label:SetText(name)
			local on
			if DB.healAdd[name] then on = true; r.tag:SetText("added by you")
			elseif DB.healRemove[name] then on = false; r.tag:SetText("removed by you")
			else on = builtIn[name] and true or false; r.tag:SetText(on and "default" or "") end
			r.cb:SetChecked(on)
			r.cb:SetScript("OnClick", function(cb)
				DH.SetHealSpell(name, cb:GetChecked() and true or false)
				Refresh()
			end)
			r:Show()
		end
		content:SetHeight(math.max(10, #list * 30))
	end

	-- Add a spell that isn't on your bars yet.
	local addLabel = panel:CreateFontString(nil, "ARTWORK", "GameFontHighlight")
	addLabel:SetPoint("BOTTOMLEFT", 16, 36)
	addLabel:SetText("Add a spell by name:")
	local box = CreateFrame("EditBox", nil, panel, "InputBoxTemplate")
	box:SetSize(220, 24)
	box:SetPoint("LEFT", addLabel, "RIGHT", 12, 0)
	box:SetAutoFocus(false)
	local addBtn = CreateFrame("Button", nil, panel, "UIPanelButtonTemplate")
	addBtn:SetSize(80, 24)
	addBtn:SetPoint("LEFT", box, "RIGHT", 8, 0)
	addBtn:SetText("Add")
	local function DoAdd()
		local text = box:GetText():match("^%s*(.-)%s*$")
		if text ~= "" then
			DH.EditHealList("add", text)
			box:SetText("")
			Refresh()
		end
		box:ClearFocus()
	end
	addBtn:SetScript("OnClick", DoAdd)
	box:SetScript("OnEnterPressed", DoAdd)
	box:SetScript("OnEscapePressed", function(b) b:ClearFocus() end)

	local resetBtn = CreateFrame("Button", nil, panel, "UIPanelButtonTemplate")
	resetBtn:SetSize(160, 24)
	resetBtn:SetPoint("BOTTOMLEFT", 16, 8)
	resetBtn:SetText("Undo my changes")
	resetBtn:SetScript("OnClick", function()
		wipe(DB.healAdd); wipe(DB.healRemove)
		DH.QueueConvert()
		Refresh()
	end)

	panel:SetScript("OnShow", Refresh)
	panel:SetScript("OnHide", function() box:ClearFocus() end)

	if Settings.RegisterCanvasLayoutSubcategory then
		Settings.RegisterCanvasLayoutSubcategory(parent, panel, "Healing spells")
	end
end

---------------------------------------------------------------------------
-- Slash commands
---------------------------------------------------------------------------
SLASH_DPADHEAL1 = "/dpadheal"
SLASH_DPADHEAL2 = "/dph"
---------------------------------------------------------------------------
-- Taint finder (test builds): looks through the game's global tables for
-- values that DpadHeal's code left behind (the game marks each one with the
-- addon that wrote it). Results go to chat and to DpadHealDB.taintFindings.
---------------------------------------------------------------------------
local scanRunning = false
local function OwnName(k)
	return type(k) == "string" and (k:find("^DpadHeal") or k:find("DPADHEAL") or k:find("DpadHeal"))
end
function DH.TaintScan(label, quiet)
	if scanRunning or not issecurevariable then return end
	scanRunning = true
	DB.taintFindings = DB.taintFindings or {}
	local seen = {}
	for _, f in ipairs(DB.taintFindings) do seen[f.where] = true end
	local keys = {}
	for k in pairs(_G) do keys[#keys + 1] = k end
	local newCount, i, nodes = 0, 0, 0
	local function record(where)
		if seen[where] then return end
		seen[where] = true
		newCount = newCount + 1
		table.insert(DB.taintFindings, { when = date("%H:%M:%S"), scan = label, where = where, last = DH.lastDid })
	end
	local function check(t, k, where)
		local ok, sec, who = pcall(issecurevariable, t, k)
		if ok and not sec and who == ADDON then record(where) end
	end
	local visited = {}
	local function walk(t, path, depth)
		if visited[t] or nodes > 300000 then return end
		visited[t] = true
		local n = 0
		local ok = pcall(function()
			for k, v in next, t do
				n = n + 1
				if n > 400 then break end
				nodes = nodes + 1
				local kname = (type(k) == "string" or type(k) == "number") and tostring(k) or ("<" .. type(k) .. ">")
				check(t, k, path .. "." .. kname)
				if depth < 3 and type(v) == "table" and not OwnName(k) then walk(v, path .. "." .. kname, depth + 1) end
			end
		end)
	end
	local ticker
	ticker = C_Timer.NewTicker(0, function()
		local stop = math.min(i + 300, #keys)
		for j = i + 1, stop do
			local k = keys[j]
			if type(k) == "string" and not OwnName(k) then
				local ok, sec, who = pcall(issecurevariable, k)
				if ok and not sec and who == ADDON then record("_G." .. k) end
				local v = rawget(_G, k)
				if type(v) == "table" then walk(v, k, 1) end
			end
		end
		i = stop
		if i >= #keys then
			ticker:Cancel()
			scanRunning = false
			if not quiet or newCount > 0 then
				Print(("Taint scan (%s): %d new place(s) marked by DpadHeal, %d total. /dph scan list shows them."):format(label, newCount, #DB.taintFindings))
			end
		end
	end)
end

local scanWatch = CreateFrame("Frame")
scanWatch:RegisterEvent("PLAYER_LOGIN")
scanWatch:RegisterEvent("PLAYER_REGEN_DISABLED")
scanWatch:RegisterEvent("LOOT_OPENED")
local scannedCombat, scannedLoot = false, false
scanWatch:SetScript("OnEvent", function(_, event)
	if not DB then return end
	if event == "PLAYER_LOGIN" then
		DB.taintFindings = {}
		C_Timer.After(10, function() DH.TaintScan("10s after login") end)
	elseif event == "PLAYER_REGEN_DISABLED" and not scannedCombat then
		scannedCombat = true
		DH.TaintScan("first fight")
	elseif event == "LOOT_OPENED" and not scannedLoot then
		scannedLoot = true
		DH.TaintScan("first loot")
	end
end)

SlashCmdList.DPADHEAL = function(msg)
	msg = (msg or ""):lower():match("^%s*(.-)%s*$")
	if msg == "toggle" then
		DH.SetEnabled(not toggle:GetAttribute("enabled"))
	elseif msg == "heals" then
		DH.ListHeals()
	elseif msg:match("^heal add ") or msg:match("^heal remove ") then
		local op, spell = msg:match("^heal (%a+) (.+)$")
		DH.EditHealList(op, spell)
	elseif msg == "heal reset" then
		wipe(DB.healAdd); wipe(DB.healRemove)
		Print("Your heal list changes were cleared.")
		DH.QueueConvert()
	elseif msg == "reset" then
		DH.ConfirmReset()
	elseif msg == "scan" then
		DH.TaintScan("by hand")
	elseif msg == "scan list" then
		local list = DB.taintFindings or {}
		local lines = { ("%d place(s) marked by DpadHeal:"):format(#list) }
		for _, f in ipairs(list) do
			lines[#lines + 1] = ("%s [%s] %s  (DpadHeal last: %s)"):format(f.when, f.scan, f.where, tostring(f.last))
		end
		DH.ShowTextWindow("DpadHeal taint scan", table.concat(lines, "\n"))
	elseif msg == "debug" then
		DH.ShowDebug()
	elseif msg == "switches" then
		local o = DB.testOff or {}
		local function f(v) return v and "|cffff5555OFF|r" or "|cff55ff55on|r" end
		Print(("Test switches - key: %s, slots: %s, glow: %s, ui: %s, init: %s, macros: %s"):format(
			f(DB.testNoKey), f(DB.testNoSlots), f(o.glow), f(o.ui), f(o.init), f(o.macros)) .. ", attrs: " .. f(o.attrs))
		Print("Hide focus frame: " .. (DB.hideFocusFrame and "|cffff5555yes|r" or "no")
			.. ", DpadHeal " .. (DB.enabled and "on" or "off"))
	elseif msg:match("^off ") then
		local what = msg:match("^off (%a+)$")
		if what == "glow" or what == "ui" or what == "init" or what == "macros" or what == "attrs" then
			DB.testOff[what] = not DB.testOff[what] or nil
			Print(("Test: %s is now %s. Quit the game fully and log back in to test."):format(
				what, DB.testOff[what] and "OFF" or "back ON"))
		else
			Print("Test switches: /dph off glow, /dph off ui, /dph off init, /dph off macros, /dph off attrs")
		end
	elseif msg == "noslots" then
		DB.testNoSlots = not DB.testNoSlots or nil
		Print(DB.testNoSlots
			and "Test: DpadHeal won't touch your action bars at all now. Quit the game fully and log back in to test."
			or "Test: action bar changes are back ON. /reload to set things up again.")
	elseif msg == "nokey" then
		DB.testNoKey = not DB.testNoKey or nil
		Print(DB.testNoKey
			and "Test: the on/off key is now OFF (use /dph toggle). Log out fully and back in to test."
			or "Test: the on/off key is back ON.")
		DH.ApplyToggleKeyOverride()
	elseif category then
		DH.Did("opened settings (/dph)")
		Settings.OpenToCategory(category:GetID())
	end
end

-- Minimap addon menu entry (see the .toc): opens the settings page.
function DpadHeal_OnAddonCompartmentClick()
	DH.Did("opened settings (minimap menu)")
	if category then Settings.OpenToCategory(category:GetID()) end
end

function DpadHeal_OnAddonCompartmentEnter(_, menuButton)
	GameTooltip:SetOwner(menuButton, "ANCHOR_LEFT")
	GameTooltip:SetText("DpadHeal")
	GameTooltip:AddLine(DB and DB.enabled and "|cff33ff33On|r" or "|cff999999Off|r", 1, 1, 1)
	GameTooltip:AddLine("Click to open settings.", 0.8, 0.8, 0.8)
	GameTooltip:Show()
end

function DpadHeal_OnAddonCompartmentLeave()
	GameTooltip:Hide()
end

---------------------------------------------------------------------------
-- Events
---------------------------------------------------------------------------
local ev = CreateFrame("Frame")
for _, e in ipairs({ "ADDON_LOADED", "PLAYER_LOGIN", "PLAYER_LOGOUT", "PLAYER_REGEN_ENABLED", "CVAR_UPDATE",
	"PLAYER_TARGET_CHANGED", "PLAYER_FOCUS_CHANGED", "GROUP_ROSTER_UPDATE", "PLAYER_ENTERING_WORLD",
	"UPDATE_BINDINGS", "ACTIONBAR_SLOT_CHANGED" }) do
	ev:RegisterEvent(e)
end

ev:SetScript("OnEvent", function(_, event, arg1)
	if event == "ADDON_LOADED" then
		if arg1 ~= ADDON then return end
		DpadHealDB = DpadHealDB or {}
		DB = DpadHealDB
		for k, v in pairs(DEFAULTS) do
			if DB[k] == nil then DB[k] = (type(v) == "table") and {} or v end
		end
		DpadHealCharDB = DpadHealCharDB or {}
		CDB = DpadHealCharDB
		for k, v in pairs(CHAR_DEFAULTS) do
			if CDB[k] == nil then CDB[k] = (type(v) == "table") and {} or v end
		end
		if (DB.version or 0) < DB_VERSION then
			-- Pre-release test builds changed the trigger settings; put them back.
			if DB.emuSaved then
				for cv, v in pairs(DB.emuSaved) do pcall(SetCVar, cv, v) end
				DB.emuSaved = nil
			end
			DB.showButton, DB.locked, DB.point, DB.showDpadIcons = nil, nil, nil, nil
			DB.version = DB_VERSION
		end
		if DB.mode ~= "target" and DB.mode ~= "focus" then DB.mode = "focus" end
		if DB.toggleKey == "PADSOCIAL" then DB.toggleKey = nil end
		DB.healMethod = nil  -- setting from a pre-release test build
		DB.testOff = DB.testOff or {}
		if not DB.testOff.ui then
			BuildSettings()
			BuildHealSettings(category)
		end
	elseif DB and DB.testOff and DB.testOff.init then
		return  -- test switch (/dph off init): do nothing after loading
	elseif event == "PLAYER_LOGIN" then
		Init()
	elseif event == "PLAYER_LOGOUT" then
		-- Leave the d-pad slots as they were, so disabling the addon is clean.
		-- They're set up again on the next login.
		if DB and not InCombatLockdown() then
			for _, t in ipairs({ "prev", "next", "in", "out" }) do RestoreSlot(t) end
		end
	elseif event == "PLAYER_REGEN_ENABLED" then
		if pendingInit then Init() end
		-- "On" was pressed during the fight: switch on now.
		if toggle:GetAttribute("pendingon") and not InCombatLockdown() then
			DH.applyingPending = true
			toggle:SetAttribute("pendingon", false)
			DH.applyingPending = false
			toggle:SetAttribute("type", nil)
			toggle:SetAttribute("enabled", true)
		end
		if convertPending or dpadPending then DH.QueueConvert() end
		if syncPending then DH.SyncMacroBodies() end
		if DH.RosterPending() then DH.UpdateRaidRoster() end
	elseif event == "CVAR_UPDATE" then
		if not InCombatLockdown() and DB then
			ApplyPhase()
			if DH.ready then DH.SyncDpad() end
		end
	elseif event == "UPDATE_BINDINGS" then
		if DB then DH.ApplyToggleKeyOverride() end
	elseif event == "ACTIONBAR_SLOT_CHANGED" then
		-- The game sends this for many small reasons; only react when what's
		-- in a slot actually changed.
		if DH.ready and DH.SlotContentsChanged(arg1) then DH.QueueConvert() end
	elseif DB then
		if event == "GROUP_ROSTER_UPDATE" or event == "PLAYER_ENTERING_WORLD" then
			-- Battlegrounds send bursts of these: handle the burst once, a moment
			-- after it settles (frame addons rebuild their frames by then too).
			DH.QueueRosterRefresh()
		elseif event == "PLAYER_TARGET_CHANGED" and DB.mode == "focus" then
			-- In Focus mode your pick is your focus; target changes don't matter.
		else
			DH.UpdateGlow()
			C_Timer.After(0, DH.UpdateGlow)
		end
	end
end)

-- What DpadHeal last did (named in blocked-action records).
DH.lastDid = "nothing yet"
function DH.Did(what) DH.lastDid = date("%H:%M:%S") .. " " .. what end

-- When the game blocks something DpadHeal tried, record what and where
-- (shown at the top of /dph debug).
DH.blocked = {}
local blockWatch = CreateFrame("Frame")
blockWatch:RegisterEvent("ADDON_ACTION_BLOCKED")
blockWatch:RegisterEvent("ADDON_ACTION_FORBIDDEN")
blockWatch:SetScript("OnEvent", function(_, event, addon, func)
	if addon ~= ADDON then return end
	local where = (debugstack and debugstack(3, 6, 0)) or ""
	where = where:gsub("Interface/AddOns/", ""):gsub("\n", " < ")
	table.insert(DH.blocked, string.format("%s: %s blocked (combat=%s; DpadHeal last: %s) at %s",
		date("%H:%M:%S"), tostring(func), tostring(InCombatLockdown()), DH.lastDid, where:sub(1, 300)))
	while #DH.blocked > 5 do table.remove(DH.blocked, 1) end
end)

-- One refresh per burst of group changes.
local rosterQueued = false
function DH.QueueRosterRefresh()
	if rosterQueued then return end
	rosterQueued = true
	C_Timer.After(1, function()
		rosterQueued = false
		DH.UpdateRaidRoster()
		if DH.ready then DH.QueueConvert() end  -- raid joined/left: set up or give back Left/Right
		DH.RescanFrames()
	end)
end

-- Remember each slot's contents so repeat "slot changed" reports are ignored.
local slotSig = {}
function DH.SlotContentsChanged(slot)
	if type(slot) ~= "number" or slot < 1 then
		wipe(slotSig)
		return true  -- "everything changed" (e.g. a bar page or spec swap)
	end
	local sig = "empty"
	if HasAction(slot) then
		local kind, id = GetActionInfo(slot)
		-- GetActionText can return nothing at all (not even nil) early in a
		-- fresh login; tostring() with no argument is a Lua error, and an error
		-- here ran the game's error handler from DpadHeal's code, which tainted
		-- the gamepad UI until /reload.
		local text = GetActionText(slot)
		sig = tostring(kind) .. ":" .. tostring(id) .. ":" .. tostring(text)
	end
	if slotSig[slot] == sig then return false end
	slotSig[slot] = sig
	return true
end

-- Time the background jobs (shown in /dph debug).
DH.SyncDpad = DH.Timed("d-pad slots", DH.SyncDpad)
DH.ConvertHeals = DH.Timed("heal swap", DH.ConvertHeals)
DH.UpdateRaidRoster = DH.Timed("raid groups", DH.UpdateRaidRoster)
DH.UpdateGlow = DH.Timed("highlight", DH.UpdateGlow)
