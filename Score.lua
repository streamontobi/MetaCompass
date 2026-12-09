local _, ns = ...

-- Bewertung nach Zielerreichung:
--   Zielerreichung = wie viel der Top-50-Zielwerte (Median: Primärwert, Krit, Tempo, Meisterschaft,
--   Vielseitigkeit) du insgesamt erreichst. Jeder Wert zählt höchstens bis zu seinem Ziel -
--   was darüber liegt, bringt dich nicht näher.
--   Item-Prozent = um wie viele Prozentpunkte sich die Zielerreichung durch den Tausch ändert.

local GetItemStats = (C_Item and C_Item.GetItemStats) or GetItemStats
local GetItemInfo = (C_Item and C_Item.GetItemInfo) or GetItemInfo
local GetItemInfoInstant = (C_Item and C_Item.GetItemInfoInstant) or GetItemInfoInstant

local SEC = { "crit", "haste", "mastery", "vers" }
ns.SEC = SEC

local THRESHOLD = 0.05       -- unter +/-0,05 Prozentpunkten = Sidegrade
local EFFECT_MARGIN = 0.5    -- Anlegen-/Benutzen-Effekt gleicht bis 0,5 Prozentpunkte Werteverlust aus
local KEYS = { "primary", "crit", "haste", "mastery", "vers" }

local STAT_KEYS = {
    ITEM_MOD_CRIT_RATING_SHORT = "crit",
    ITEM_MOD_HASTE_RATING_SHORT = "haste",
    ITEM_MOD_MASTERY_RATING_SHORT = "mastery",
    ITEM_MOD_VERSATILITY = "vers",
    ITEM_MOD_STRENGTH_SHORT = "str",
    ITEM_MOD_AGILITY_SHORT = "agi",
    ITEM_MOD_INTELLECT_SHORT = "int",
    ITEM_MOD_STRENGTH_AGILITY_INTELLECT_SHORT = "all",
    ITEM_MOD_AGILITY_INTELLECT_SHORT = "agiint",
    ITEM_MOD_STRENGTH_AGILITY_SHORT = "stragi",
    ITEM_MOD_STRENGTH_INTELLECT_SHORT = "strint",
}
-- 1 = Stärke, 2 = Beweglichkeit, 4 = Intelligenz (LE_UNIT_STAT_*)
local PRIMARY_MATCH = {
    [1] = { str = true, all = true, stragi = true, strint = true },
    [2] = { agi = true, all = true, agiint = true, stragi = true },
    [4] = { int = true, all = true, agiint = true, strint = true },
}

-- Ausrüstungsplätze -------------------------------------------------------------------
local SLOTS = {
    INVTYPE_HEAD = { 1 }, INVTYPE_NECK = { 2 }, INVTYPE_SHOULDER = { 3 }, INVTYPE_CHEST = { 5 },
    INVTYPE_ROBE = { 5 }, INVTYPE_WAIST = { 6 }, INVTYPE_LEGS = { 7 }, INVTYPE_FEET = { 8 },
    INVTYPE_WRIST = { 9 }, INVTYPE_HAND = { 10 }, INVTYPE_FINGER = { 11, 12 }, INVTYPE_TRINKET = { 13, 14 },
    INVTYPE_CLOAK = { 15 }, INVTYPE_WEAPON = { 16, 17 }, INVTYPE_2HWEAPON = { 16 },
    INVTYPE_WEAPONMAINHAND = { 16 }, INVTYPE_WEAPONOFFHAND = { 17 }, INVTYPE_HOLDABLE = { 17 },
    INVTYPE_SHIELD = { 17 }, INVTYPE_RANGED = { 16 }, INVTYPE_RANGEDRIGHT = { 16 },
}
local ARMOR_SLOT = {
    INVTYPE_HEAD = true, INVTYPE_SHOULDER = true, INVTYPE_CHEST = true, INVTYPE_ROBE = true, INVTYPE_WAIST = true,
    INVTYPE_LEGS = true, INVTYPE_FEET = true, INVTYPE_WRIST = true, INVTYPE_HAND = true,
}
local ARMOR_TYPE = {
    WARRIOR = 4, PALADIN = 4, DEATHKNIGHT = 4, HUNTER = 3, SHAMAN = 3, EVOKER = 3,
    ROGUE = 2, DRUID = 2, MONK = 2, DEMONHUNTER = 2, MAGE = 1, PRIEST = 1, WARLOCK = 1,
}
local function set(...) local t = {} for i = 1, select("#", ...) do t[select(i, ...)] = true end return t end
-- Waffen-Unterklassen: 0 1H-Axt, 1 2H-Axt, 2 Bogen, 3 Gewehr, 4 1H-Kolben, 5 2H-Kolben, 6 Stangenwaffe,
-- 7 1H-Schwert, 8 2H-Schwert, 9 Kriegsgleve, 10 Stab, 13 Faust, 15 Dolch, 18 Armbrust, 19 Zauberstab
local WEAPONS = {
    WARRIOR = set(0, 1, 4, 5, 6, 7, 8, 10, 13, 15),
    PALADIN = set(0, 1, 4, 5, 6, 7, 8),
    DEATHKNIGHT = set(0, 1, 4, 5, 6, 7, 8),
    HUNTER = set(0, 1, 2, 3, 6, 7, 8, 10, 13, 15, 18),
    SHAMAN = set(0, 1, 4, 5, 10, 13, 15),
    EVOKER = set(0, 1, 4, 5, 7, 8, 10, 13, 15),
    ROGUE = set(0, 4, 7, 13, 15),
    DRUID = set(4, 5, 6, 10, 13, 15),
    MONK = set(0, 4, 6, 7, 10, 13),
    DEMONHUNTER = set(0, 7, 9, 13),
    MAGE = set(7, 10, 15, 19),
    PRIEST = set(4, 10, 15, 19),
    WARLOCK = set(7, 10, 15, 19),
}
local RANGED_SUB = set(2, 3, 18)
local SHIELD_SPECS = set(73, 66, 65, 262, 264)  -- Schutz-Krieger, Schutz-/Heilig-Pala, Ele-/Resto-Schami
local TITANS_GRIP = set(72)                       -- Furor: Zweihänder in beiden Händen

-- Zustand ----------------------------------------------------------------------------------
-- Cache je Spec + Modus ("70:mplus"), damit der Tooltip auch andere Specs bewerten kann
local cache = {}
local C                    -- aktuell ausgewählter Cache-Eintrag
local curSpec, curPrimary  -- Spec/Primärwert der laufenden Bewertung
local current              -- aktuelle Werte des Spielers (gleiches Gear für alle Specs)
local dirty = true

-- Daten eines Specs/Modus (Raid: Mythisch, sonst HC - es zählen die Maximalwerte)
local function ModeAll(mode, specID)
    local d = MetaCompassData and MetaCompassData.specs and MetaCompassData.specs[specID]
    if not d then return nil end
    if mode == "raid" then
        local x = ns.PickRaid(d.raid)
        return x and x.all
    end
    return d.mplus and d.mplus.all
end

-- Specs der eigenen Klasse: { [specID] = { name, icon, primary } }
ns.classSpecs = {}
local function LoadClassSpecs()
    wipe(ns.classSpecs)
    for i = 1, (GetNumSpecializations and GetNumSpecializations() or 0) do
        local id, name, _, icon, _, primary = GetSpecializationInfo(i)
        if id then ns.classSpecs[id] = { index = i, name = name, icon = icon, primary = primary } end
    end
end

local function IsSecret(v)
    return issecretvalue and issecretvalue(v)
end

local function ReadItemStats(link)
    local raw = GetItemStats(link)
    if not raw then return nil end
    local s = { crit = 0, haste = 0, mastery = 0, vers = 0, primary = 0, offPrimary = false }
    local offValue = 0
    local match = PRIMARY_MATCH[curPrimary or ns.primaryStat or 0] or {}
    for k, v in pairs(raw) do
        local key = STAT_KEYS[k]
        if key == "crit" or key == "haste" or key == "mastery" or key == "vers" then
            s[key] = s[key] + v
        elseif key then
            if match[key] then
                s.primary = math.max(s.primary, v)
            else
                s.offPrimary = true
                offValue = math.max(offValue, v)
            end
        end
    end
    -- Das Spiel liefert Primärwerte nur für den aktiven Spec. Rüstung des eigenen Rüstungstyps
    -- hat aber immer die Primärwerte aller Specs der Klasse (Platte beim Paladin: Stärke + Int).
    if s.primary == 0 and s.offPrimary then
        local _, _, _, equipLoc, _, classID, subclassID = GetItemInfoInstant(link)
        if classID == 4 and ARMOR_SLOT[equipLoc] and subclassID == ARMOR_TYPE[ns.classFile] then
            s.primary, s.offPrimary = offValue, false
        end
    end
    return s
end

local function GearRatings()
    local t = { crit = 0, haste = 0, mastery = 0, vers = 0, primary = 0 }
    for slot = 1, 17 do
        local link = GetInventoryItemLink("player", slot)
        local s = link and ReadItemStats(link)
        if s then
            for _, k in ipairs(KEYS) do t[k] = t[k] + s[k] end
        end
    end
    return t
end

-- aktuelle Werte (außerhalb des Kampfes; im Kampf gilt der letzte Stand)
local function CurrentRatings()
    if InCombatLockdown() and current then return current end
    local ok, t = pcall(function()
        local _, primary = UnitStat("player", ns.primaryStat or 1)
        local r = {
            crit = GetCombatRating(CR_CRIT_MELEE or 9),
            haste = GetCombatRating(CR_HASTE_MELEE or 18),
            mastery = GetCombatRating(CR_MASTERY or 26),
            vers = GetCombatRating(CR_VERSATILITY_DAMAGE_DONE or 29),
            primary = primary,
        }
        for _, k in ipairs(KEYS) do
            if IsSecret(r[k]) or type(r[k]) ~= "number" then return nil end
        end
        return r
    end)
    return (ok and t) or GearRatings()
end
ns.CurrentRatings = CurrentRatings

-- Zielwerte eines Specs/Modus: { primary, crit, haste, mastery, vers } (Median der Top 50)
local function Targets(mode, specID)
    local data = ModeAll(mode, specID)
    local st = data and data.stats
    if not st then return nil end
    local T, any = {}, false
    for _, k in ipairs(KEYS) do
        if (st[k] or 0) > 0 then T[k] = st[k]; any = true end
    end
    return any and T or nil
end

-- Überschuss über dem Ziel zählt beim Item-Vergleich zur Hälfte: weniger wert, aber nicht wertlos
local SURPLUS = 0.5

-- Wert für den Item-Vergleich: bis zum Ziel voll, darüber zur Hälfte (geteilt durch die Zielsumme)
local function Value(stats, T)
    local got, need = 0, 0
    for k, t in pairs(T) do
        local v = math.max(stats[k] or 0, 0)
        need = need + t
        got = got + math.min(v, t) + SURPLUS * math.max(0, v - t)
    end
    return need > 0 and got / need or 0
end

-- Zielerreichung 0..1 (Anzeige): erreichte Anteile, jeder Wert gedeckelt auf sein Ziel
local function Fulfillment(stats, T)
    local got, need = 0, 0
    for k, t in pairs(T) do
        need = need + t
        got = got + math.min(math.max(stats[k] or 0, 0), t)
    end
    return need > 0 and got / need or 0
end

-- Wartet eine Bewertung auf Itemdaten? Nur dann lohnt ein Neuberechnen, wenn Daten nachkommen.
-- (Im Auktionshaus lädt das Spiel ständig Itemdaten fremder Items nach - die betreffen uns nicht.)
local waitingForItems = false
ns:On("DATA_CHANGED", function() dirty = true; ns:Fire("SCORES_CHANGED") end)
ns:On("GEAR_CHANGED", function() dirty = true; ns:Fire("SCORES_CHANGED") end)
ns:On("ITEMS_LOADED", function()
    if not waitingForItems then return end
    waitingForItems = false
    for _, c in pairs(cache) do wipe(c.results) end
    ns:Fire("SCORES_CHANGED")
end)

local function Ensure(mode, specID)
    specID = specID or ns.specID
    if dirty and not InCombatLockdown() then
        dirty = false
        LoadClassSpecs()
        current = CurrentRatings()
        wipe(cache)
    end
    if not current or not specID then return nil end
    local key = specID .. ":" .. mode
    if not cache[key] then
        cache[key] = { T = Targets(mode, specID), items = {}, results = {} }
    end
    C = cache[key]
    curSpec = specID
    curPrimary = (ns.classSpecs[specID] and ns.classSpecs[specID].primary) or ns.primaryStat
    return C.T and C or nil
end

function ns:GetWeights(mode, specID) return Ensure(mode or ns:GetMode(), specID) end

-- deine aktuelle Zielerreichung (0..1) für das Zielwerte-Fenster
function ns.GetFulfillment(mode)
    local c = Ensure(mode or ns:GetMode())
    if not c then return nil end
    return Fulfillment(current, c.T)
end

-- Item-Werte ---------------------------------------------------------------------------------
local function ItemValue(link)
    if not link then return nil end
    local v = C.items[link]
    if v then return v end
    if not GetItemInfo(link) then
        local id = GetItemInfoInstant(link)
        if id and C_Item.RequestLoadItemDataByID then C_Item.RequestLoadItemDataByID(id) end
        waitingForItems = true
        return nil
    end
    local s = ReadItemStats(link)
    if not s then return nil end
    v = { stats = s, link = link }
    C.items[link] = v
    return v
end

local function Scaled(v, f)
    local s = { stats = {}, link = v.link, scaled = f }
    for _, k in ipairs(KEYS) do s.stats[k] = v.stats[k] * f end
    return s
end

local function Sum(a, b)
    if not a then return b end
    if not b then return a end
    local s = { stats = {}, link = a.link, link2 = b.link }
    for _, k in ipairs(KEYS) do s.stats[k] = a.stats[k] + b.stats[k] end
    return s
end

local EMPTY = { stats = { primary = 0, crit = 0, haste = 0, mastery = 0, vers = 0 }, empty = true }

local function Equipped(slot)
    local link = GetInventoryItemLink("player", slot)
    if not link then return EMPTY end
    return ItemValue(link) or false   -- false = Itemdaten noch nicht geladen
end

local function IsTwoHand(link)
    return link and select(4, GetItemInfoInstant(link)) == "INVTYPE_2HWEAPON"
end

-- nil = nutzbar, sonst Grund: "armor" (falscher Rüstungstyp), "weapon", "shield", "level"
local function Unusable(link, equipLoc, classID, subclassID)
    local cls = ns.classFile
    local _, _, _, _, minLevel = GetItemInfo(link)
    if minLevel and minLevel > UnitLevel("player") then return "level" end
    if classID == 4 then
        -- Stoff/Leder/Kette/Platte: nur der Rüstungstyp der Klasse (Umhang, Schmuck, Ringe gelten für alle)
        if ARMOR_SLOT[equipLoc] and subclassID ~= ARMOR_TYPE[cls] then return "armor" end
        if subclassID == 6 and not SHIELD_SPECS[curSpec] then return "shield" end
    elseif classID == 2 then
        if not (WEAPONS[cls] and WEAPONS[cls][subclassID]) then return "weapon" end
        if cls == "HUNTER" then
            local wantsRanged = curSpec ~= 255
            if wantsRanged ~= (RANGED_SUB[subclassID] or false) then return "weapon" end
        end
    end
    return nil
end

-- Set-Teile: bricht der Tausch einen 2er- oder 4er-Bonus? (nur wenn das alte Teil zum Set gehört)
local function SetID(link)
    return link and select(16, GetItemInfo(link)) or nil
end

local function BreaksSet(oldLink, newLink)
    local set = SetID(oldLink)
    if not set or set == 0 or SetID(newLink) == set then return false end
    local count = 0
    for slot = 1, 17 do
        if SetID(GetInventoryItemLink("player", slot)) == set then count = count + 1 end
    end
    return count == 2 or count == 4   -- ein Teil weniger -> Bonus weg
end

-- Für das Meta-Set im Gear-Check: Werte, Ziele, Set-Teile -------------------------------------------
function ns.SetContext(mode)
    local c = Ensure(mode or ns:GetMode())
    if not c then return nil end
    return c.T, current
end
function ns.ItemStatsFor(link, mode)
    if not Ensure(mode or ns:GetMode()) then return nil end
    local v = ItemValue(link)
    return v and v.stats
end
function ns.SetValue(stats, T) return Value(stats, T) end
ns.SetIDOf = SetID
ns.IsTwoHandLink = IsTwoHand
function ns.HasTitansGrip() return TITANS_GRIP[ns.specID] or false end
ns.STAT_KEYS = KEYS

-- Welche ausgerüsteten Items könnte das neue ersetzen? (mehrere Möglichkeiten -> bester Tausch zählt)
local function Candidates(equipLoc)
    local mhLink = GetInventoryItemLink("player", 16)
    local titan = TITANS_GRIP[curSpec]
    local mh, oh = Equipped(16), Equipped(17)
    if equipLoc == "INVTYPE_FINGER" then return { Equipped(11), Equipped(12) } end
    if equipLoc == "INVTYPE_TRINKET" then return { Equipped(13), Equipped(14) } end
    if equipLoc == "INVTYPE_2HWEAPON" and not titan then
        if IsTwoHand(mhLink) or mh == EMPTY then return { mh } end
        return { mh and oh and Sum(mh ~= EMPTY and mh or nil, oh ~= EMPTY and oh or nil) or nil }
    end
    if equipLoc == "INVTYPE_WEAPON" or equipLoc == "INVTYPE_2HWEAPON" then
        if IsTwoHand(mhLink) and not titan then return { mh and Scaled(mh, 0.5) } end
        if CanDualWield() then return { mh, oh } end
        return { mh }
    end
    if equipLoc == "INVTYPE_WEAPONOFFHAND" or equipLoc == "INVTYPE_HOLDABLE" or equipLoc == "INVTYPE_SHIELD" then
        if oh == EMPTY and IsTwoHand(mhLink) then return { mh and Scaled(mh, 0.5) } end
        return { oh }
    end
    if equipLoc == "INVTYPE_WEAPONMAINHAND" and IsTwoHand(mhLink) then return { mh and Scaled(mh, 0.5) } end
    if equipLoc == "INVTYPE_WEAPONMAINHAND" or equipLoc == "INVTYPE_RANGED" or equipLoc == "INVTYPE_RANGEDRIGHT" then
        return { mh }
    end
    return { Equipped(SLOTS[equipLoc][1]) }
end

-- Hat das Item einen Anlegen- oder Benutzen-Effekt? (Tooltip-Zeilen, sprachunabhängig über Blizzard-Texte)
local function HasEffect(link)
    if C_Item.GetItemSpell and C_Item.GetItemSpell(link) then return true end
    local data = C_TooltipInfo and C_TooltipInfo.GetHyperlink(link)
    if not (data and data.lines) then return false end
    local equip, use = ITEM_SPELL_TRIGGER_ONEQUIP, ITEM_SPELL_TRIGGER_ONUSE
    for _, line in ipairs(data.lines) do
        local t = line.leftText
        if type(t) == "string" and ((equip and t:find(equip, 1, true) == 1) or (use and t:find(use, 1, true) == 1)) then
            return true
        end
    end
    return false
end

-- Niedrigere Itemstufe als das ersetzte Item? Dann zählt der Effekt nicht.
local GetLevel = (C_Item and C_Item.GetDetailedItemLevelInfo) or GetDetailedItemLevelInfo
local function LowerLevel(link, old)
    if not old or old.empty or not old.link then return false end
    local new, cur = GetLevel(link), GetLevel(old.link)
    return new and cur and new < cur or false
end

--[[ Ergebnis:
  state  = "up" | "down" | "same" | "equipped" | "unusable" | "trinket" (nicht bewertet)
  effect = Werte etwa gleich (bis -EFFECT_MARGIN), aber das Item hat einen Effekt -> zählt als Upgrade
  pct    = Änderung des Werts in Prozentpunkten (bis zum Ziel voll, Überschuss halb)
  setBreak = true, wenn ein 2er-/4er-Set-Bonus verloren ginge
  vs/vs2 = verglichenes Item, delta = Werteänderung, trinket = Schmuck (Effekt nicht bewertet) ]]
function ns.GetUpgrade(link, mode, specID)
    mode = mode or ns:GetMode()
    if not link or not Ensure(mode, specID) then return nil end
    local cached = C.results[link]
    if cached then return cached end

    local _, _, _, equipLoc, _, classID, subclassID = GetItemInfoInstant(link)
    if not SLOTS[equipLoc] then return nil end
    local res = { mode = mode, trinket = equipLoc == "INVTYPE_TRINKET" }

    for _, slot in ipairs(SLOTS[equipLoc]) do
        if GetInventoryItemLink("player", slot) == link then res.state = "equipped" end
    end
    -- Schmuckstücke: der Effekt entscheidet, nicht die Werte -> nicht bewerten (kein Pfeil, kein Prozent)
    if not res.state and equipLoc == "INVTYPE_TRINKET" then res.state = "trinket" end
    if not res.state then
        res.why = Unusable(link, equipLoc, classID, subclassID)
        if res.why then
            res.state = "unusable"
            -- Rüstungstyp im Klartext (Stoff, Leder, Kette, Platte) aus dem Spiel
            if res.why == "armor" then res.armorName = C_Item.GetItemSubClassInfo(4, subclassID) end
        end
    end
    local new = not res.state and ItemValue(link)
    if not res.state and not new then return nil end -- Itemdaten noch nicht geladen
    if new and new.stats.offPrimary and new.stats.primary == 0 then res.state, res.why = "unusable", "primary" end
    if res.state then
        C.results[link] = res
        return res
    end

    -- bester möglicher Tausch
    local before = Value(current, C.T)
    local best, bestOld
    for _, old in ipairs(Candidates(equipLoc)) do
        if old == false then return nil end -- Vergleichsitem noch nicht geladen
        local after = {}
        for _, k in ipairs(KEYS) do after[k] = (current[k] or 0) - old.stats[k] + new.stats[k] end
        local gain = Value(after, C.T) - before
        if not best or gain > best then best, bestOld = gain, old end
    end
    if not best then return nil end

    res.pct = best * 100
    res.state = res.pct > THRESHOLD and "up" or (res.pct < -THRESHOLD and "down" or "same")
    -- Gleichstand bei den Zielwerten: ein Effekt (Proc, Benutzen) entscheidet, ein echter Verlust bleibt rot
    if res.state ~= "up" and res.pct >= -EFFECT_MARGIN and not LowerLevel(link, bestOld) and HasEffect(link) then
        res.state, res.effect = "up", true
    end
    -- Set-Bonus ginge verloren: kein Upgrade, egal was die Werte sagen
    if not bestOld.empty and BreaksSet(bestOld.link, link) then
        res.setBreak = true
        if res.state ~= "down" then res.state = "down" end
    end
    if not bestOld.empty then
        res.vs, res.vs2, res.vsScaled = bestOld.link, bestOld.link2, bestOld.scaled
        res.delta = {}
        for _, k in ipairs(KEYS) do res.delta[k] = new.stats[k] - bestOld.stats[k] end
    end
    C.results[link] = res
    return res
end
