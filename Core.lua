local ADDON, ns = ...
local L = ns.L

MetaCompass = ns -- öffentliche API, z. B. für Stashwise: MetaCompass.GetUpgrade(itemLink), MetaCompass.ApplyIcon(button, itemLink)

local DEFAULTS = { mode = "auto", tooltip = true, icons = true, panel = true }

-- kleines Callback-System -------------------------------------------------------
local listeners = {}
function ns:On(evt, fn)
    listeners[evt] = listeners[evt] or {}
    table.insert(listeners[evt], fn)
end
function ns:Fire(evt, ...)
    for _, fn in ipairs(listeners[evt] or {}) do
        local ok, err = pcall(fn, ...)
        if not ok then geterrorhandler()(err) end
    end
end

-- Anzahl Top-Spieler, aus denen die Daten stammen (ältere Daten: 50)
function ns.TopN() return (MetaCompassData and MetaCompassData.top) or 50 end

-- Spec / Modus -------------------------------------------------------------------
ns.specID, ns.primaryStat, ns.classFile = nil, nil, select(2, UnitClass("player"))

-- Klassen-Daten: liegen je Klasse in einem eigenen Load-on-Demand-Addon (MetaCompass_WARRIOR ...).
-- Geladen wird nur die eigene Klasse - spart Speicher und Ladezeit.
ns.dataAddon = "MetaCompass_" .. (ns.classFile or "")
function ns.LoadClassData()
    if ns.dataLoaded then return true end
    if not (C_AddOns and C_AddOns.LoadAddOn) then return false end
    if C_AddOns.DoesAddOnExist and not C_AddOns.DoesAddOnExist(ns.dataAddon) then
        ns.dataProblem = "MISSING"
        return false
    end
    -- gehört zu MetaCompass: falls in der Addon-Liste abgewählt, trotzdem mitladen
    pcall(function()
        if C_AddOns.GetAddOnEnableState(ns.dataAddon, UnitName("player")) == 0 then
            C_AddOns.EnableAddOn(ns.dataAddon, UnitName("player"))
        end
    end)
    local ok, reason = C_AddOns.LoadAddOn(ns.dataAddon)
    ns.dataLoaded, ns.dataProblem = ok and true or false, (not ok) and (reason or "?") or nil
    return ns.dataLoaded
end

function ns:UpdateSpec()
    local idx = GetSpecialization and GetSpecialization()
    if not idx then return end
    local id, _, _, _, _, primary = GetSpecializationInfo(idx)
    if id ~= self.specID or primary ~= self.primaryStat then
        self.specID, self.primaryStat = id, primary
        self:Fire("DATA_CHANGED")
    end
end

function ns:GetMode()
    if self.db.mode ~= "auto" then return self.db.mode end
    local _, instanceType = IsInInstance()
    return instanceType == "raid" and "raid" or "mplus"
end

-- Raid-Schwierigkeit: im Raid automatisch nach Instanz (16 = Mythisch), sonst Mythisch
function ns:GetRaidDiff()
    local _, instanceType, difficultyID = GetInstanceInfo()
    if instanceType == "raid" and difficultyID ~= 16 then return "heroic" end
    return "mythic"
end

function ns:ModeLabel(mode, diff)
    if mode == "raid" then
        return L.RAID .. " " .. ((diff or self:GetRaidDiff()) == "heroic" and L.HEROIC or L.MYTHIC)
    end
    return L.MPLUS
end

-- Rohdaten eines Modus: M+ -> { all, dungeons }, Raid -> { all, bosses } der gewählten Schwierigkeit
function ns:GetModeData(mode, diff)
    local spec = self.specID and MetaCompassData and MetaCompassData.specs and MetaCompassData.specs[self.specID]
    if not spec then return nil end
    if mode == "raid" then
        local r = spec.raid
        if not r then return nil end
        diff = diff or self:GetRaidDiff()
        return r[diff] or r[diff == "heroic" and "mythic" or "heroic"]
    end
    return spec.mplus
end

-- Daten für Zielwerte/Bewertung: M+ direkt, Raid nach PickRaid
function ns:GetTargetData(mode)
    if mode == "raid" then
        local spec = self.specID and MetaCompassData and MetaCompassData.specs and MetaCompassData.specs[self.specID]
        return spec and ns.PickRaid(spec.raid)
    end
    return self:GetModeData("mplus")
end

-- Raid-Zielwerte: gemeinsamer Pool (alle Mythisch-Spieler, aufgefüllt mit HC bis Top 100).
-- Ältere Daten ohne Pool: Mythisch, sobald genug Spieler dahinterstehen, sonst HC.
ns.MIN_SAMPLE = 20
function ns.PickRaid(r)
    if not r then return nil end
    if r.pool and r.pool.all then return r.pool end
    local m, h = r.mythic, r.heroic
    if m and m.all and (m.all.n or 0) >= ns.MIN_SAMPLE then return m end
    if h and h.all and (h.all.n or 0) > ((m and m.all and m.all.n) or 0) then return h end
    return m or h
end

-- Gesamtwerte (Zielwerte) für Spec+Modus; fällt auf den anderen Modus zurück
-- Für Zielwerte zählt beim Raid nur das Maximum: Mythisch, falls vorhanden, sonst HC
function ns:GetSpecData(mode)
    mode = mode or self:GetMode()
    local d = self:GetTargetData(mode)
    if d and d.all then return d.all, mode end
    local other = mode == "raid" and "mplus" or "raid"
    d = self:GetTargetData(other)
    if d and d.all then return d.all, other end
end

-- Slash ----------------------------------------------------------------------------
SLASH_METACOMPASS1 = "/metacompass"
SLASH_METACOMPASS2 = "/mco"
SlashCmdList.METACOMPASS = function(msg)
    local cmd, arg = strsplit(" ", (msg or ""):lower(), 2)
    if cmd == "mode" and (arg == "auto" or arg == "mplus" or arg == "raid") then
        ns.db.mode = arg
        ns:Fire("DATA_CHANGED")
        print("|cff33ff99MetaCompass|r " .. (arg == "auto" and L.MODE_AUTO:format(ns:ModeLabel(ns:GetMode())) or L.MODE_SET:format(ns:ModeLabel(arg))))
    elseif cmd == "panel" then
        ns.db.panel = not ns.db.panel
        ns:Fire("CONFIG_CHANGED")
    elseif cmd == "status" then
        local P = "|cff33ff99MetaCompass|r "
        print(P .. L.ST_DATA:format((MetaCompassData and MetaCompassData.generated) or "?"))
        print("  " .. ns.dataAddon .. ": " .. (ns.dataLoaded and "|cff42fd02OK|r"
            or ("|cffff5050" .. (ns.dataProblem or "?") .. "|r")))
        local classID = select(3, UnitClass("player"))
        for i = 1, GetNumSpecializationsForClassID(classID) do
            local id, name = GetSpecializationInfoForClassID(classID, i)
            local d = MetaCompassData and MetaCompassData.specs and MetaCompassData.specs[id]
            local m = d and d.mplus and d.mplus.all
            local r = d and ns.PickRaid(d.raid)
            r = r and r.all
            print(("  %s (%d): M+ %s, %s %s, Tooltip %s"):format(name, id,
                m and ("n=" .. (m.n or 0)) or ("|cffff5050" .. L.ST_NODATA .. "|r"), L.RAID,
                r and ("n=" .. (r.n or 0)) or ("|cffff5050" .. L.ST_NODATA .. "|r"),
                (id == ns.specID or ns.db.tooltipSpecs["s" .. id]) and L.ST_ON or L.ST_OFF))
        end
        print("  Baganator: " .. (not C_AddOns.IsAddOnLoaded("Baganator") and L.ST_BAG_NONE
            or (ns.baganator and ("|cff42fd02" .. L.ST_BAG_OK .. "|r") or ("|cffff5050" .. L.ST_BAG_FAIL .. "|r"))))
    elseif cmd == "options" and ns.settingsCategory then
        Settings.OpenToCategory(ns.settingsCategory:GetID())
    else
        print("|cff33ff99MetaCompass|r " .. L.HELP)
    end
end

-- Events ---------------------------------------------------------------------------
local f = CreateFrame("Frame")
f:RegisterEvent("ADDON_LOADED")
f:RegisterEvent("PLAYER_LOGIN")
f:RegisterEvent("PLAYER_SPECIALIZATION_CHANGED")
f:RegisterEvent("PLAYER_EQUIPMENT_CHANGED")
f:RegisterEvent("ZONE_CHANGED_NEW_AREA")
f:RegisterEvent("PLAYER_DIFFICULTY_CHANGED")
f:RegisterEvent("GET_ITEM_INFO_RECEIVED")

local itemInfoPending
f:SetScript("OnEvent", function(_, event, arg1)
    if event == "ADDON_LOADED" then
        if arg1 == ADDON then
            MetaCompassDB = MetaCompassDB or {}
            for k, v in pairs(DEFAULTS) do
                if MetaCompassDB[k] == nil then MetaCompassDB[k] = v end
            end
            ns.db = MetaCompassDB
            ns.db.tooltipSpecs = ns.db.tooltipSpecs or {}
            ns.LoadClassData()
            ns.RegisterOptions()
        end
        ns:Fire("ADDON_LOADED", arg1)
    elseif event == "PLAYER_LOGIN" then
        ns:UpdateSpec()
        ns:Fire("DATA_CHANGED")
    elseif event == "PLAYER_SPECIALIZATION_CHANGED" then
        if arg1 == "player" then ns:UpdateSpec() end
    elseif event == "PLAYER_EQUIPMENT_CHANGED" then
        ns:Fire("GEAR_CHANGED")
    elseif event == "ZONE_CHANGED_NEW_AREA" or event == "PLAYER_DIFFICULTY_CHANGED" then
        ns:Fire("DATA_CHANGED")
    elseif event == "GET_ITEM_INFO_RECEIVED" then
        -- gebündelt, damit Taschen nicht bei jedem Item neu zeichnen
        if not itemInfoPending then
            itemInfoPending = true
            C_Timer.After(0.3, function()
                itemInfoPending = false
                ns:Fire("ITEMS_LOADED")
            end)
        end
    end
end)
