-- Holy Purpose Alert
-- Shows a big, animated popup in the middle of the screen (plus an optional louder sound and a golden
-- screen-edge flash) whenever the priest gains the "Holy Purpose" buff from the Searing Light talent.
--
-- On WoW Forever, Searing Light gives Holy Fire's periodic damage a chance to grant Holy Purpose: the next
-- Holy Nova costs no mana. In combat this client hides aura data from addons ("secret values"), so the buff
-- is detected through several independent signals; the alert shows while any of them says "active":
--   aura   - aura queries (learned/known spell ID, name, buff scan). Always works out of combat.
--   glow   - the game's proc glow on the Holy Nova action button (SPELL_ACTIVATION_OVERLAY_GLOW_SHOW/HIDE).
--   cost   - Holy Nova's mana cost dropping to 0 (polled; it goes back up when the buff is used or ends).
--   overlay- the game's spell activation overlay for the Holy Purpose spell itself.
--   cdm    - Blizzard's Cooldown Manager "Tracked Buffs" icon, if Holy Purpose has been added there.
-- Each signal is true, false or unknown; unknown keeps its last value. Out of combat, once the aura has been
-- seen at least once, the aura query is the final word and resets the others.
-- No combat log: on this client registering COMBAT_LOG_EVENT_UNFILTERED is Blizzard-only and triggers the
-- "blocked from an action only available to the Blizzard UI" popup.

local ADDON_NAME = ...

local DEFAULT_BUFF_NAME = "Holy Purpose"
local DEFAULT_NOVA_NAME = "Holy Nova"
local KNOWN_SPELL_ID = 1284536 -- Holy Purpose on WoW Forever (from the Icy Veins Forever database)
local FALLBACK_ICON = "Interface\\Icons\\Spell_Holy_SearingLightPriest"
local TICK = 0.15

local SOUNDS = {
    raidwarning = (SOUNDKIT and SOUNDKIT.RAID_WARNING) or 8959,
    readycheck = (SOUNDKIT and SOUNDKIT.READY_CHECK) or 8960,
    alarm = (SOUNDKIT and SOUNDKIT.ALARM_CLOCK_WARNING_3) or 12889,
}
local SOUND_ORDER = { "raidwarning", "readycheck", "alarm" }

local DEFAULTS = {
    point = "CENTER", relPoint = "CENTER", x = 0, y = 160,
    scale = 1.0,
    sound = true,
    soundKey = "raidwarning",
    flash = true,
    showText = true,
    buffName = DEFAULT_BUFF_NAME,
    novaName = DEFAULT_NOVA_NAME,
    useCost = true,
    spellID = nil,   -- learned the first time the buff is read with a readable spell ID
    duration = nil,  -- learned the first time the buff is read with a readable duration
    icon = nil,      -- learned icon (file ID or path)
    auraSeen = false,
    debug = false,
}

local db
local isPriest = false
local unlocked = false
local testing = false
local expires         -- GetTime() at which the shown buff should run out; nil when unknown
local lastSource = "none yet"
local lastAura        -- last readable aura table (icon, stacks, expiration)

local signals = { aura = false, glow = false, cost = false, overlay = false, cdm = false }
local SIGNAL_ORDER = { "aura", "glow", "cost", "overlay", "cdm" }

---------------------------------------------------------------------------
-- Helpers
---------------------------------------------------------------------------

local function isSecret(v)
    if type(issecretvalue) ~= "function" then return false end
    local ok, r = pcall(issecretvalue, v)
    return ok and r == true
end

local function plain(v, kind)
    return not isSecret(v) and type(v) == kind
end

local function say(msg)
    DEFAULT_CHAT_FRAME:AddMessage("|cffffd100Holy Purpose Alert:|r " .. tostring(msg))
end

local function debug(msg)
    if db and db.debug then say("|cff999999[debug]|r " .. tostring(msg)) end
end

-- Whether aura data may currently be hidden from addons (combat on clients with secret values).
local function restricted()
    if type(issecretvalue) ~= "function" then return false end
    if C_Secrets and C_Secrets.ShouldAurasBeSecret then
        local ok, r = pcall(C_Secrets.ShouldAurasBeSecret)
        if ok and plain(r, "boolean") then return r end
    end
    local ok, combat = pcall(InCombatLockdown)
    return ok and combat == true
end

local function spellName(id)
    if not plain(id, "number") then return nil end
    local ok, name
    if C_Spell and C_Spell.GetSpellName then
        ok, name = pcall(C_Spell.GetSpellName, id)
    elseif GetSpellInfo then
        ok, name = pcall(GetSpellInfo, id)
    end
    if ok and plain(name, "string") then return name end
    return nil
end

local function spellIcon(id)
    if not plain(id, "number") then return nil end
    local ok, tex
    if C_Spell and C_Spell.GetSpellTexture then
        ok, tex = pcall(C_Spell.GetSpellTexture, id)
    elseif GetSpellTexture then
        ok, tex = pcall(GetSpellTexture, id)
    end
    if ok and not isSecret(tex) and tex then return tex end
    return nil
end

local function idText(id)
    if plain(id, "number") then return tostring(id) end
    if isSecret(id) then return "secret" end
    return tostring(id)
end

local function nameMatches(name)
    return plain(name, "string") and name == db.buffName
end

local function learnID(id)
    if plain(id, "number") and db.spellID ~= id then
        db.spellID = id
        debug("learned Holy Purpose spell ID " .. id)
    end
end

-- True when the spell ID is Holy Purpose (learned ID, known ID, or by name; a name match teaches the ID).
local function isHolyPurposeID(id)
    if not plain(id, "number") then return false end
    if (db.spellID and id == db.spellID) or id == KNOWN_SPELL_ID then return true end
    if nameMatches(spellName(id)) then
        learnID(id)
        return true
    end
    return false
end

local function isNovaID(id)
    return plain(id, "number") and spellName(id) == db.novaName
end

---------------------------------------------------------------------------
-- The popup
---------------------------------------------------------------------------

local ICON_SIZE = 80

local alert = CreateFrame("Frame", "HolyPurposeAlertFrame", UIParent)
alert:SetSize(ICON_SIZE, ICON_SIZE)
alert:SetFrameStrata("HIGH")
alert:SetClampedToScreen(true)
alert:Hide()

-- Spinning golden burst behind the icon.
local burst = alert:CreateTexture(nil, "BACKGROUND")
burst:SetTexture("Interface\\Cooldown\\star4")
burst:SetBlendMode("ADD")
burst:SetVertexColor(1, 0.85, 0.3, 0.9)
burst:SetPoint("CENTER")
burst:SetSize(ICON_SIZE * 2.6, ICON_SIZE * 2.6)

local spin = burst:CreateAnimationGroup()
spin:SetLooping("REPEAT")
local rot = spin:CreateAnimation("Rotation")
rot:SetDegrees(-360)
rot:SetDuration(6)

-- The buff icon.
local icon = alert:CreateTexture(nil, "ARTWORK")
icon:SetAllPoints()
icon:SetTexCoord(0.07, 0.93, 0.07, 0.93)
icon:SetTexture(FALLBACK_ICON)

-- Pulsing glow ring around the icon.
local glow = alert:CreateTexture(nil, "OVERLAY")
glow:SetTexture("Interface\\Buttons\\UI-ActionButton-Border")
glow:SetBlendMode("ADD")
glow:SetVertexColor(1, 0.9, 0.4)
glow:SetPoint("CENTER")
glow:SetSize(ICON_SIZE * 1.9, ICON_SIZE * 1.9)

local pulse = glow:CreateAnimationGroup()
pulse:SetLooping("BOUNCE")
local pulseAlpha = pulse:CreateAnimation("Alpha")
pulseAlpha:SetFromAlpha(1)
pulseAlpha:SetToAlpha(0.25)
pulseAlpha:SetDuration(0.45)

-- Big text above, timer and stacks on the icon.
local title = alert:CreateFontString(nil, "OVERLAY")
title:SetFont(STANDARD_TEXT_FONT or "Fonts\\FRIZQT__.TTF", 30, "THICKOUTLINE")
title:SetTextColor(1, 0.85, 0.25)
title:SetPoint("BOTTOM", alert, "TOP", 0, 22)
title:SetText("HOLY PURPOSE!")

local timer = alert:CreateFontString(nil, "OVERLAY")
timer:SetFont(STANDARD_TEXT_FONT or "Fonts\\FRIZQT__.TTF", 22, "THICKOUTLINE")
timer:SetTextColor(1, 1, 1)
timer:SetPoint("TOP", alert, "BOTTOM", 0, -10)

local stacks = alert:CreateFontString(nil, "OVERLAY")
stacks:SetFont(STANDARD_TEXT_FONT or "Fonts\\FRIZQT__.TTF", 20, "THICKOUTLINE")
stacks:SetPoint("BOTTOMRIGHT", alert, "BOTTOMRIGHT", -3, 3)

-- "Pop in" when it appears.
local pop = alert:CreateAnimationGroup()
local popAlpha = pop:CreateAnimation("Alpha")
popAlpha:SetFromAlpha(0)
popAlpha:SetToAlpha(1)
popAlpha:SetDuration(0.15)
local popScale = pop:CreateAnimation("Scale")
if popScale.SetScaleFrom then
    popScale:SetScaleFrom(2.2, 2.2)
    popScale:SetScaleTo(1, 1)
else
    popScale:SetScale(1, 1)
end
popScale:SetDuration(0.25)
popScale:SetSmoothing("OUT")

-- Golden flash around the edges of the screen.
local flash = CreateFrame("Frame", nil, UIParent)
flash:SetAllPoints(UIParent)
flash:SetFrameStrata("BACKGROUND")
flash:Hide()
local flashTex = flash:CreateTexture(nil, "BACKGROUND")
flashTex:SetAllPoints()
flashTex:SetTexture("Interface\\FullScreenTextures\\LowHealth")
flashTex:SetBlendMode("ADD")
flashTex:SetVertexColor(1, 0.8, 0.2)
local flashAnim = flash:CreateAnimationGroup()
local fIn = flashAnim:CreateAnimation("Alpha")
fIn:SetFromAlpha(0); fIn:SetToAlpha(1); fIn:SetDuration(0.15); fIn:SetOrder(1)
local fOut = flashAnim:CreateAnimation("Alpha")
fOut:SetFromAlpha(1); fOut:SetToAlpha(0); fOut:SetDuration(0.9); fOut:SetOrder(2)
flashAnim:SetScript("OnFinished", function() flash:Hide() end)

local function applyLayout()
    alert:ClearAllPoints()
    alert:SetPoint(db.point, UIParent, db.relPoint, db.x, db.y)
    alert:SetScale(db.scale)
    title:SetShown(db.showText)
end

local function playSound()
    if not db.sound then return end
    local kit = SOUNDS[db.soundKey] or SOUNDS.raidwarning
    pcall(PlaySound, kit, "Master")
end

local function setIcon(aura)
    local tex
    if aura and aura.icon ~= nil then
        tex = aura.icon -- widget setters accept secret values
        if not isSecret(tex) then db.icon = tex end
    end
    tex = tex or db.icon or spellIcon(db.spellID or KNOWN_SPELL_ID) or FALLBACK_ICON
    pcall(icon.SetTexture, icon, tex)
end

local function setStacks(aura)
    local n = aura and aura.applications
    if plain(n, "number") and n > 1 then
        stacks:SetText(n)
    else
        stacks:SetText("")
    end
end

local function showAlert(aura, source)
    lastSource = source
    setIcon(aura)
    setStacks(aura)

    local exp = aura and aura.expirationTime
    if plain(exp, "number") and exp > GetTime() then
        expires = exp
    elseif not alert:IsShown() then
        expires = db.duration and (GetTime() + db.duration) or nil
    end

    if alert:IsShown() then return end
    debug("SHOWN by " .. source)
    alert:Show()
    pop:Play()
    pulse:Play()
    spin:Play()
    if db.flash then
        flash:Show()
        flashAnim:Stop()
        flashAnim:Play()
    end
    playSound()
end

local function hideAlert(source)
    if unlocked or testing then return end
    if alert:IsShown() then debug("hidden by " .. source) end
    expires = nil
    lastAura = nil
    alert:Hide()
    pulse:Stop()
    spin:Stop()
end

---------------------------------------------------------------------------
-- Signals
---------------------------------------------------------------------------

local function refresh(source)
    for _, name in ipairs(SIGNAL_ORDER) do
        if signals[name] then
            showAlert(lastAura, source or name)
            return
        end
    end
    hideAlert(source or "all signals off")
end

-- value: true / false / nil (unknown: keep the last value).
local function setSignal(name, value)
    if value == nil or signals[name] == value then return end
    signals[name] = value
    debug("signal " .. name .. " = " .. tostring(value))
    refresh(name)
end

local function clearSignals()
    for name in pairs(signals) do signals[name] = false end
end

alert:SetScript("OnUpdate", function(self)
    if unlocked then timer:SetText(""); return end
    if expires then
        local left = expires - GetTime()
        if left <= 0 then
            testing = false
            clearSignals()
            hideAlert("timed out")
            return
        end
        timer:SetText(left >= 10 and string.format("%d", left) or string.format("%.1f", left))
    else
        timer:SetText("")
    end
end)

-- Dragging while unlocked.
alert:SetMovable(true)
alert:RegisterForDrag("LeftButton")
alert:SetScript("OnDragStart", function(self) if unlocked then self:StartMoving() end end)
alert:SetScript("OnDragStop", function(self)
    self:StopMovingOrSizing()
    local point, _, relPoint, x, y = self:GetPoint()
    db.point, db.relPoint, db.x, db.y = point, relPoint, x, y
end)

---------------------------------------------------------------------------
-- Signal: aura queries
---------------------------------------------------------------------------

local function findAura()
    if C_UnitAuras then
        if C_UnitAuras.GetPlayerAuraBySpellID then
            for _, id in ipairs({ db.spellID, KNOWN_SPELL_ID }) do
                if id then
                    local ok, a = pcall(C_UnitAuras.GetPlayerAuraBySpellID, id)
                    if ok and a then return a end
                end
            end
        end
        if C_UnitAuras.GetAuraDataBySpellName then
            local ok, a = pcall(C_UnitAuras.GetAuraDataBySpellName, "player", db.buffName, "HELPFUL")
            if ok and a then return a end
        end
        if C_UnitAuras.GetAuraDataByIndex then
            for i = 1, 40 do
                local ok, a = pcall(C_UnitAuras.GetAuraDataByIndex, "player", i, "HELPFUL")
                if not ok or not a then break end
                if nameMatches(a.name) or isHolyPurposeID(a.spellId) then return a end
            end
        end
        return nil
    end
    -- Old-style API.
    for i = 1, 40 do
        local name, tex, count, _, duration, expirationTime, _, _, _, id = UnitBuff("player", i)
        if not name then break end
        if nameMatches(name) or isHolyPurposeID(id) then
            return { name = name, icon = tex, applications = count, duration = duration,
                     expirationTime = expirationTime, spellId = id }
        end
    end
    return nil
end

local function learnFrom(aura)
    if plain(aura.spellId, "number") then learnID(aura.spellId) end
    local d = aura.duration
    if plain(d, "number") and d > 0 and db.duration ~= d then
        db.duration = d
        debug(string.format("learned duration %.1fs", d))
    end
    if not db.auraSeen then
        db.auraSeen = true
        debug("Holy Purpose buff seen for the first time")
    end
end

local function checkAura()
    local ok, aura = pcall(findAura)
    if not ok then return end
    if aura then
        pcall(learnFrom, aura)
        lastAura = aura
        setSignal("aura", true)
        if alert:IsShown() then showAlert(aura, "aura") end -- refresh icon, stacks, timer
    elseif not restricted() then
        lastAura = nil
        if db.auraSeen then
            -- Out of combat the aura query is reliable: nothing else may keep the alert up.
            clearSignals()
            refresh("aura gone")
        else
            setSignal("aura", false)
        end
    end
    -- Restricted and not found: unknown.
end

---------------------------------------------------------------------------
-- Signal: Holy Nova costs no mana
---------------------------------------------------------------------------

local novaHadCost = false -- seen Holy Nova with a real mana cost (so a 0 means "free", not "unreadable")

local function novaSpellID()
    if C_Spell and C_Spell.GetSpellInfo then
        local ok, info = pcall(C_Spell.GetSpellInfo, db.novaName)
        if ok and plain(info, "table") and plain(info.spellID, "number") then return info.spellID end
    end
    if GetSpellInfo then
        local ok, _, _, _, _, _, _, id = pcall(GetSpellInfo, db.novaName)
        if ok and plain(id, "number") then return id end
    end
    return nil
end

-- Holy Nova's mana cost, nil when unknown/unreadable.
local function novaManaCost()
    local id = novaSpellID()
    if not id then return nil end
    local fn = (C_Spell and C_Spell.GetSpellPowerCost) or GetSpellPowerCost
    if not fn then return nil end
    local ok, costs = pcall(fn, id)
    if not ok or not plain(costs, "table") then return nil end
    local manaType = (Enum and Enum.PowerType and Enum.PowerType.Mana) or 0
    for _, c in ipairs(costs) do
        if plain(c, "table") then
            local t, n = c.type, c.name
            if (plain(t, "number") and t == manaType) or (plain(n, "string") and n == "MANA") then
                local cost = c.cost
                if plain(cost, "number") then return cost end
                return nil
            end
        end
    end
    if #costs == 0 then return 0 end -- no cost entries at all: free
    return nil
end

local function checkCost()
    if not db.useCost then return end
    local ok, cost = pcall(novaManaCost)
    if not ok or cost == nil then return end
    if cost > 0 then
        novaHadCost = true
        setSignal("cost", false)
    elseif novaHadCost then
        setSignal("cost", true)
    end
end

---------------------------------------------------------------------------
-- Signal: Cooldown Manager tracked buffs
---------------------------------------------------------------------------

local CDM_VIEWERS = { "BuffIconCooldownViewer", "BuffBarCooldownViewer" }

local function viewerFrames(viewer)
    local list = {}
    if viewer.itemFramePool and viewer.itemFramePool.EnumerateActive then
        for frame in viewer.itemFramePool:EnumerateActive() do list[#list + 1] = frame end
    elseif viewer.GetChildren then
        list = { viewer:GetChildren() }
    end
    return list
end

local function frameIsHolyPurpose(frame)
    local id = frame.cooldownID
    if not plain(id, "number") then return false end
    local ok, info = pcall(C_CooldownViewer.GetCooldownViewerCooldownInfo, id)
    if not ok or not plain(info, "table") then return false end
    if isHolyPurposeID(info.spellID) or isHolyPurposeID(info.overrideSpellID) then return true end
    local linked = info.linkedSpellIDs
    if plain(linked, "table") then
        for _, sid in ipairs(linked) do
            if isHolyPurposeID(sid) then return true end
        end
    end
    return false
end

local function frameActive(frame)
    if not frame:IsVisible() then return false end
    local inst = frame.auraInstanceID
    if isSecret(inst) or inst ~= nil then return true end
    local active = frame.isActive
    return plain(active, "boolean") and active
end

-- true = active, false = tracked but inactive, nil = not tracked/unreadable.
local function cdmState()
    if not (C_CooldownViewer and C_CooldownViewer.GetCooldownViewerCooldownInfo) then return nil end
    local state = nil
    for _, name in ipairs(CDM_VIEWERS) do
        local viewer = _G[name]
        if viewer then
            for _, frame in ipairs(viewerFrames(viewer)) do
                local ok, isHP = pcall(frameIsHolyPurpose, frame)
                if ok and isHP then
                    local ok2, active = pcall(frameActive, frame)
                    if ok2 and active then return true end
                    if ok2 then state = false end
                end
            end
        end
    end
    return state
end

local function checkCDM()
    local ok, state = pcall(cdmState)
    if ok then setSignal("cdm", state) end
end

---------------------------------------------------------------------------
-- Events
---------------------------------------------------------------------------

local events = CreateFrame("Frame")
local ticker

local function poll()
    if not isPriest then return end
    checkAura()
    checkCost()
    checkCDM()
end

local function startWatching()
    events:RegisterUnitEvent("UNIT_AURA", "player")
    events:RegisterEvent("PLAYER_REGEN_ENABLED")
    events:RegisterEvent("PLAYER_REGEN_DISABLED")
    events:RegisterEvent("PLAYER_ENTERING_WORLD")
    events:RegisterEvent("SPELLS_CHANGED")
    pcall(events.RegisterEvent, events, "SPELL_ACTIVATION_OVERLAY_SHOW")
    pcall(events.RegisterEvent, events, "SPELL_ACTIVATION_OVERLAY_HIDE")
    pcall(events.RegisterEvent, events, "SPELL_ACTIVATION_OVERLAY_GLOW_SHOW")
    pcall(events.RegisterEvent, events, "SPELL_ACTIVATION_OVERLAY_GLOW_HIDE")
    pcall(events.RegisterEvent, events, "SPELL_UPDATE_USABLE")
    if not ticker then ticker = C_Timer.NewTicker(TICK, poll) end
end

events:SetScript("OnEvent", function(self, event, ...)
    if event == "ADDON_LOADED" then
        if ... ~= ADDON_NAME then return end
        HolyPurposeAlertDB = HolyPurposeAlertDB or {}
        db = HolyPurposeAlertDB
        for k, v in pairs(DEFAULTS) do
            if db[k] == nil then db[k] = v end
        end
        applyLayout()
        self:UnregisterEvent("ADDON_LOADED")
    elseif event == "PLAYER_LOGIN" then
        local _, class = UnitClass("player")
        isPriest = class == "PRIEST"
        if isPriest then
            startWatching()
            poll()
        end
    elseif event == "SPELL_ACTIVATION_OVERLAY_GLOW_SHOW" then
        local spellID = ...
        if isNovaID(spellID) then
            setSignal("glow", true)
        else
            debug("button glow ON for spell " .. idText(spellID) .. " (" .. (spellName(spellID) or "?") .. ")")
        end
    elseif event == "SPELL_ACTIVATION_OVERLAY_GLOW_HIDE" then
        local spellID = ...
        if isNovaID(spellID) then setSignal("glow", false) end
    elseif event == "SPELL_ACTIVATION_OVERLAY_SHOW" then
        local spellID = ...
        if isHolyPurposeID(spellID) then
            setSignal("overlay", true)
        else
            debug("proc overlay ON for spell " .. idText(spellID) .. " (" .. (spellName(spellID) or "?") .. ")")
        end
    elseif event == "SPELL_ACTIVATION_OVERLAY_HIDE" then
        local spellID = ...
        if spellID == nil or isHolyPurposeID(spellID) then setSignal("overlay", false) end
    elseif event == "PLAYER_REGEN_DISABLED" then
        poll()
    else
        -- UNIT_AURA, PLAYER_REGEN_ENABLED, PLAYER_ENTERING_WORLD, SPELLS_CHANGED, SPELL_UPDATE_USABLE
        poll()
    end
end)
events:RegisterEvent("ADDON_LOADED")
events:RegisterEvent("PLAYER_LOGIN")

---------------------------------------------------------------------------
-- Slash commands
---------------------------------------------------------------------------

local function onOff(v) return v and "|cff00ff00on|r" or "|cffff4040off|r" end

local function help()
    say("commands (/hpa or /holypurpose):")
    say("  /hpa test - preview the alert for 8 seconds")
    say("  /hpa unlock - show the alert so you can drag it;  /hpa lock - save position")
    say("  /hpa scale <0.5-3> - size of the alert (now " .. db.scale .. ")")
    say("  /hpa sound - toggle sound (" .. onOff(db.sound) .. ");  /hpa soundtype - cycle sound (" .. db.soundKey .. ")")
    say("  /hpa flash - toggle screen-edge flash (" .. onOff(db.flash) .. ")")
    say("  /hpa text - toggle the HOLY PURPOSE! text (" .. onOff(db.showText) .. ")")
    say("  /hpa cost - toggle the free-Holy-Nova check (" .. onOff(db.useCost) .. ")")
    say("  /hpa name <buff name> - buff name for non-English clients (now \"" .. db.buffName .. "\")")
    say("  /hpa nova <spell name> - Holy Nova's name for non-English clients (now \"" .. db.novaName .. "\")")
    say("  /hpa status - what the addon sees right now;  /hpa debug - toggle debug messages")
    say("  /hpa reset - restore default settings")
end

local function status()
    say("priest: " .. tostring(isPriest) .. ", auras hidden right now: " .. tostring(restricted()))
    say("buff \"" .. db.buffName .. "\": spell ID " .. tostring(db.spellID or (KNOWN_SPELL_ID .. " (default)"))
        .. ", seen: " .. tostring(db.auraSeen) .. ", duration: "
        .. (db.duration and string.format("%.1fs", db.duration) or "unknown"))
    local okCost, cost = pcall(novaManaCost)
    say(db.novaName .. ": spell ID " .. tostring(novaSpellID() or "not found") .. ", mana cost now: "
        .. tostring(okCost and cost or "unreadable") .. ", real cost seen: " .. tostring(novaHadCost))
    local okCdm, state = pcall(cdmState)
    say("Cooldown Manager tracking Holy Purpose: " .. ((okCdm and state ~= nil) and "yes" or "no"))
    local parts = {}
    for _, name in ipairs(SIGNAL_ORDER) do parts[#parts + 1] = name .. "=" .. tostring(signals[name]) end
    say("signals: " .. table.concat(parts, ", ") .. "; last trigger: " .. lastSource)
end

SLASH_HOLYPURPOSEALERT1 = "/hpa"
SLASH_HOLYPURPOSEALERT2 = "/holypurpose"
SlashCmdList.HOLYPURPOSEALERT = function(msg)
    local cmd, rest = (msg or ""):match("^%s*(%S*)%s*(.-)%s*$")
    cmd = (cmd or ""):lower()

    if cmd == "test" then
        testing = true
        alert:Hide()
        showAlert(nil, "test")
        expires = GetTime() + 8
    elseif cmd == "unlock" then
        unlocked = true
        alert:EnableMouse(true)
        showAlert(nil, "unlock")
        expires = nil
        say("unlocked - drag the alert where you want it, then type /hpa lock")
    elseif cmd == "lock" then
        unlocked = false
        alert:EnableMouse(false)
        hideAlert("lock")
        refresh()
        say("locked")
    elseif cmd == "scale" then
        local n = tonumber(rest)
        if n and n >= 0.5 and n <= 3 then
            db.scale = n
            applyLayout()
            say("scale set to " .. n)
        else
            say("usage: /hpa scale 1.5  (between 0.5 and 3)")
        end
    elseif cmd == "sound" then
        db.sound = not db.sound
        say("sound " .. onOff(db.sound))
    elseif cmd == "soundtype" then
        local idx = 1
        for i, k in ipairs(SOUND_ORDER) do if k == db.soundKey then idx = i end end
        db.soundKey = SOUND_ORDER[idx % #SOUND_ORDER + 1]
        say("sound type: " .. db.soundKey)
        local was = db.sound
        db.sound = true
        playSound()
        db.sound = was
    elseif cmd == "flash" then
        db.flash = not db.flash
        say("screen flash " .. onOff(db.flash))
    elseif cmd == "text" then
        db.showText = not db.showText
        applyLayout()
        say("text " .. onOff(db.showText))
    elseif cmd == "cost" then
        db.useCost = not db.useCost
        if not db.useCost then setSignal("cost", false) end
        say("free Holy Nova check " .. onOff(db.useCost))
    elseif cmd == "name" then
        if rest ~= "" then
            db.buffName = rest
            db.spellID, db.duration, db.icon, db.auraSeen = nil, nil, nil, false
            say("watching for buff \"" .. rest .. "\"")
        else
            say("usage: /hpa name Holy Purpose")
        end
    elseif cmd == "nova" then
        if rest ~= "" then
            db.novaName = rest
            novaHadCost = false
            say("watching spell \"" .. rest .. "\" for the free cast")
        else
            say("usage: /hpa nova Holy Nova")
        end
    elseif cmd == "status" then
        status()
    elseif cmd == "debug" then
        db.debug = not db.debug
        say("debug " .. onOff(db.debug))
    elseif cmd == "reset" then
        for k, v in pairs(DEFAULTS) do db[k] = v end
        applyLayout()
        say("settings reset")
    else
        help()
    end
end
