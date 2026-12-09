local _, ns = ...
local L = ns.L

-- SimulationCraft-Export für Raidbots: Charakter, Talente und Ausrüstung im SimC-Format.
-- Wählbar dazu: Items aus den Taschen und die Auswahl der Großen Schatzkammer (für "Top Gear").
-- Eigener Code nach dem öffentlich dokumentierten SimC-Profilformat.

local CLASS = {
    WARRIOR = "warrior", PALADIN = "paladin", HUNTER = "hunter", ROGUE = "rogue", PRIEST = "priest",
    DEATHKNIGHT = "deathknight", SHAMAN = "shaman", MAGE = "mage", WARLOCK = "warlock", MONK = "monk",
    DRUID = "druid", DEMONHUNTER = "demonhunter", EVOKER = "evoker",
}
local SPEC = {
    [250] = "blood", [251] = "frost", [252] = "unholy",
    [577] = "havoc", [581] = "vengeance", [1480] = "devourer",
    [102] = "balance", [103] = "feral", [104] = "guardian", [105] = "restoration",
    [1467] = "devastation", [1468] = "preservation", [1473] = "augmentation",
    [253] = "beast_mastery", [254] = "marksmanship", [255] = "survival",
    [62] = "arcane", [63] = "fire", [64] = "frost",
    [268] = "brewmaster", [269] = "windwalker", [270] = "mistweaver",
    [65] = "holy", [66] = "protection", [70] = "retribution",
    [256] = "discipline", [257] = "holy", [258] = "shadow",
    [259] = "assassination", [260] = "outlaw", [261] = "subtlety",
    [262] = "elemental", [263] = "enhancement", [264] = "restoration",
    [265] = "affliction", [266] = "demonology", [267] = "destruction",
    [71] = "arms", [72] = "fury", [73] = "protection",
}
local RACE = { Scourge = "undead", EarthenDwarf = "earthen" }
local PROF = {
    [171] = "alchemy", [164] = "blacksmithing", [333] = "enchanting", [202] = "engineering",
    [182] = "herbalism", [773] = "inscription", [755] = "jewelcrafting", [165] = "leatherworking",
    [186] = "mining", [393] = "skinning", [197] = "tailoring",
}
local SLOTS = {
    { 1, "head" }, { 2, "neck" }, { 3, "shoulder" }, { 15, "back" }, { 5, "chest" }, { 9, "wrist" },
    { 10, "hands" }, { 6, "waist" }, { 7, "legs" }, { 8, "feet" }, { 11, "finger1" }, { 12, "finger2" },
    { 13, "trinket1" }, { 14, "trinket2" }, { 16, "main_hand" }, { 17, "off_hand" },
}
local INVTYPE = {
    INVTYPE_HEAD = "head", INVTYPE_NECK = "neck", INVTYPE_SHOULDER = "shoulder", INVTYPE_CLOAK = "back",
    INVTYPE_CHEST = "chest", INVTYPE_ROBE = "chest", INVTYPE_WRIST = "wrist", INVTYPE_HAND = "hands",
    INVTYPE_WAIST = "waist", INVTYPE_LEGS = "legs", INVTYPE_FEET = "feet", INVTYPE_FINGER = "finger1",
    INVTYPE_TRINKET = "trinket1", INVTYPE_WEAPON = "main_hand", INVTYPE_2HWEAPON = "main_hand",
    INVTYPE_WEAPONMAINHAND = "main_hand", INVTYPE_RANGED = "main_hand", INVTYPE_RANGEDRIGHT = "main_hand",
    INVTYPE_WEAPONOFFHAND = "off_hand", INVTYPE_SHIELD = "off_hand", INVTYPE_HOLDABLE = "off_hand",
}
-- Zusatzinfos für Raidbots (Upgrade-/Katalysator-Optionen in Top Gear, Bonuswürfe).
-- Dieselben Währungs-, Item- und Erfolgs-IDs, die auch das SimulationCraft-Addon ausliest.
local CATALYST_CURRENCIES = { 2813, 3116, 3269, 3378, 3465 }
local UPGRADE_CURRENCIES = { 1191, 1792, 1813, 1931, 2122, 3008, 3284, 3286, 3288, 3290, 3341, 3343, 3345, 3347,
                             3383, 3442, 3443, 3444, 3445, 3446 }
local UPGRADE_ITEMS = { 173381, 180055, 180057, 180058, 180059, 180060, 204276, 204681, 204682, 204697, 206366,
                        210221, 210232, 210233, 211296, 224069, 224072, 224073, 228338, 228339, 228368, 229388,
                        229389, 229390, 230285, 230286, 230287, 230906, 230935, 230936, 230937, 231756, 231767,
                        231768, 231769, 232875, 239146, 239203, 251993, 251994, 256559, 256607, 256608, 274476,
                        275380, 275383, 275385, 268552, 280562 }
local UPGRADE_ACHIEVEMENTS = { 19326, 19397, 19398, 19577, 19578, 19579, 40107, 40115, 40118, 40939, 40942, 40943,
                               40944, 40945, 41886, 41887, 41888, 41892, 42767, 42768, 42769, 42770, 61809, 62410,
                               62411, 62412, 62414, 62416 }
local BONUS_ROLL_CURRENCIES = { 3418, 3511 }

-- Hilfen -----------------------------------------------------------------------------------------------
local function Snake(s) -- "NightElf" -> "night_elf"
    return (s:gsub("(%l)(%u)", "%1_%2"):lower())
end

local function Slug(s) -- Realm-/Namensteile für SimC: klein, ohne Leer- und Sonderzeichen
    return (s or ""):lower():gsub("'", ""):gsub("%s+", "_")
end

-- Item-Link -> SimC-Zeile "slot=,id=...,enchant_id=...,gem_id=...,bonus_id=...,crafted_stats=..."
-- Aufbau eines Item-Strings: id:enchant:gem1:gem2:gem3:gem4:suffix:unique:linkLevel:spec:modMask:context:
--                            numBonus[:bonus...]:numMods[:typ:wert...]:...
local function ItemLine(slotName, link)
    local s = link and link:match("item:([%-%d:]*)")
    if not s then return nil end
    local t = { strsplit(":", s) }
    local function n(i) return tonumber(t[i]) or 0 end
    if n(1) == 0 then return nil end
    local out = { slotName .. "=,id=" .. n(1) }
    if n(2) > 0 then out[#out + 1] = "enchant_id=" .. n(2) end
    local gems = {}
    for i = 3, 6 do if n(i) > 0 then gems[#gems + 1] = n(i) end end
    if #gems > 0 then out[#out + 1] = "gem_id=" .. table.concat(gems, "/") end
    local numBonus = n(13)
    local bonus = {}
    for i = 1, numBonus do bonus[#bonus + 1] = n(13 + i) end
    if #bonus > 0 then out[#out + 1] = "bonus_id=" .. table.concat(bonus, "/") end
    local p = 14 + numBonus
    local mods = {}
    for i = 0, n(p) - 1 do mods[n(p + 1 + i * 2)] = n(p + 2 + i * 2) end
    -- Item-Modifikatoren: 9 = Stufe beim Erhalt, 28 = Content-Tuning, 29/30 = gewählte Handwerks-Werte,
    -- 64 = umgeleitete Grundwerte (z. B. Set-Teile aus dem Katalysator)
    if (mods[9] or 0) > 0 then out[#out + 1] = "drop_level=" .. mods[9] end
    if (mods[28] or 0) > 0 then out[#out + 1] = "content_tuning=" .. mods[28] end
    local crafted = {}
    if (mods[29] or 0) > 0 then crafted[#crafted + 1] = mods[29] end
    if (mods[30] or 0) > 0 then crafted[#crafted + 1] = mods[30] end
    if #crafted > 0 then out[#out + 1] = "crafted_stats=" .. table.concat(crafted, "/") end
    local quality = C_TradeSkillUI and C_TradeSkillUI.GetItemCraftedQualityByItemInfo
        and C_TradeSkillUI.GetItemCraftedQualityByItemInfo(link)
    if (quality or 0) > 0 then out[#out + 1] = "crafting_quality=" .. quality end
    if (mods[64] or 0) > 0 then out[#out + 1] = "redirected_base_stats=" .. mods[64] end
    return table.concat(out, ",")
end

-- Kommentar-Block für ein wählbares Item (Taschen/Schatzkammer): "# Name (Stufe)" + "# slot=,id=..."
local function Choice(lines, link)
    local equipLoc = select(4, C_Item.GetItemInfoInstant(link))
    local slotName = equipLoc and INVTYPE[equipLoc]
    local line = slotName and ItemLine(slotName, link)
    if not line then return false end
    local name = C_Item.GetItemInfo(link) or link:match("%[(.-)%]") or "?"
    local ilvl = C_Item.GetDetailedItemLevelInfo(link)
    lines[#lines + 1] = "#"
    lines[#lines + 1] = ("# %s (%s)"):format(name, ilvl or "?")
    lines[#lines + 1] = "# " .. line
    return true
end

-- alle anlegbaren Items aus den Taschen (wie beim SimC-Addon - Raidbots filtert selbst)
local function BagItems(lines)
    local found = 0
    for bag = 0, NUM_BAG_SLOTS or 4 do
        for slot = 1, C_Container.GetContainerNumSlots(bag) do
            local info = C_Container.GetContainerItemInfo(bag, slot)
            local link = info and info.hyperlink
            if link and C_Item.IsEquippableItem(link) and Choice(lines, link) then
                found = found + 1
            end
        end
    end
    return found
end

local function VaultItems(lines)
    local found = 0
    if not (C_WeeklyRewards and C_WeeklyRewards.GetActivities and C_WeeklyRewards.GetItemHyperlink) then return 0 end
    for _, activity in ipairs(C_WeeklyRewards.GetActivities() or {}) do
        for _, reward in ipairs(activity.rewards or {}) do
            local isItem = not (Enum.CachedRewardType and reward.type) or reward.type == Enum.CachedRewardType.Item
            if isItem and reward.itemDBID then
                local link = C_WeeklyRewards.GetItemHyperlink(reward.itemDBID)
                if link and Choice(lines, link) then found = found + 1 end
            end
        end
    end
    return found
end

-- Skillung eines Trait-Systems als "entryID:rang/..." (z. B. Omniumfoliant)
local function TraitString(configID)
    local info = configID and C_Traits.GetConfigInfo(configID)
    if not info then return nil end
    local out = {}
    for _, treeID in ipairs(info.treeIDs or {}) do
        for _, nodeID in ipairs(C_Traits.GetTreeNodes(treeID) or {}) do
            local node = C_Traits.GetNodeInfo(configID, nodeID)
            if node and (node.ranksPurchased or 0) > 0 and node.activeEntry then
                out[#out + 1] = node.activeEntry.entryID .. ":" .. ((node.currentRank or 0) > 0 and node.currentRank
                    or node.ranksPurchased)
            end
        end
    end
    return #out > 0 and table.concat(out, "/") or nil
end
local OMNIUM_SYSTEM = 48 -- Trait-System des Omniumfolianten (seit 12.0.7)

local B64 = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/"
local function SetLoadoutSpec(code, specID)
    if not code or #code < 4 then return code end
    local v = {}
    for i = 1, 4 do
        v[i] = (B64:find(code:sub(i, i), 1, true) or 1) - 1
    end
    v[2] = (v[2] % 4) + (specID % 16) * 4
    v[3] = math.floor(specID / 16) % 64
    v[4] = math.floor(specID / 1024) % 64
    local head = ""
    for i = 1, 4 do head = head .. B64:sub(v[i] + 1, v[i] + 1) end
    return head .. code:sub(5)
end

local function CurrencyAmount(id)
    local info = C_CurrencyInfo and C_CurrencyInfo.GetCurrencyInfo(id)
    return info and info.quantity
end

-- Bonuswürfe dieser Season (pro Charakter gespeichert, siehe Aufzeichnung unten)
local function SeasonID()
    local s = C_SeasonInfo and C_SeasonInfo.GetCurrentDisplaySeasonID and C_SeasonInfo.GetCurrentDisplaySeasonID()
    if not s or s == 0 then s = C_MythicPlus and C_MythicPlus.GetCurrentSeason and C_MythicPlus.GetCurrentSeason() end
    return s or 0
end

local function BonusRollItems()
    local out, season = {}, SeasonID()
    for _, r in ipairs((MetaCompassCharDB and MetaCompassCharDB.bonusRolls) or {}) do
        if r.season == season then
            out[#out + 1] = ("%d:%d:%d:%d:%d:%d"):format(r.currency or 0, r.source or 0, r.context or 0,
                r.keyLevel or 0, r.itemId or 0, r.spec or 0)
        end
    end
    table.sort(out)
    return table.concat(out, "/")
end

local function AdditionalInfo(lines)
    lines[#lines + 1] = ""
    lines[#lines + 1] = "### Additional Character Info"
    local function add(text)
        lines[#lines + 1] = "#"
        lines[#lines + 1] = "# " .. text
    end
    local list = {}
    for _, id in ipairs(CATALYST_CURRENCIES) do
        local q = CurrencyAmount(id)
        if q then list[#list + 1] = id .. ":" .. q end
    end
    add("catalyst_currencies=" .. table.concat(list, "/"))

    list = {}
    for _, id in ipairs(UPGRADE_CURRENCIES) do
        local q = CurrencyAmount(id)
        if (q or 0) > 0 then list[#list + 1] = "c:" .. id .. ":" .. q end
    end
    for _, id in ipairs(UPGRADE_ITEMS) do
        local q = C_Item.GetItemCount(id, true, true, true)
        if (q or 0) > 0 then list[#list + 1] = "i:" .. id .. ":" .. q end
    end
    add("upgrade_currencies=" .. table.concat(list, "/"))

    if C_ItemUpgrade and C_ItemUpgrade.GetHighWatermarkForSlot then
        list = {}
        for slot = 0, 16 do -- Enum.ItemRedundancySlot, nicht Ausrüstungsplätze
            local char, account = C_ItemUpgrade.GetHighWatermarkForSlot(slot)
            if char or account then list[#list + 1] = slot .. ":" .. (char or 0) .. ":" .. (account or 0) end
        end
        add("slot_high_watermarks=" .. table.concat(list, "/"))
    end

    list = {}
    for _, id in ipairs(UPGRADE_ACHIEVEMENTS) do
        local completed = select(4, GetAchievementInfo(id))
        if completed then list[#list + 1] = id end
    end
    add("upgrade_achievements=" .. table.concat(list, "/"))

    list = {}
    for _, id in ipairs(BONUS_ROLL_CURRENCIES) do
        local q = CurrencyAmount(id)
        if q then list[#list + 1] = id .. ":" .. q end
    end
    add("bonus_roll_currencies=" .. table.concat(list, "/"))

    local rolls = BonusRollItems()
    if rolls ~= "" then add("bonus_roll_items=" .. rolls) end
end

-- Prüfsumme (Adler-32) über den Profiltext - zeigt Raidbots, dass der Text unverändert ist
local function Adler32(s)
    local a, b = 1, 0
    for i = 1, #s do
        a = (a + s:byte(i)) % 65521
        b = (b + a) % 65521
    end
    return b * 65536 + a
end

local function Title(s) -- "beast_mastery" -> "Beast Mastery"
    return (s:gsub("_", " "):gsub("(%a)([%w]*)", function(f, r) return f:upper() .. r end))
end

-- Profil zusammenbauen -------------------------------------------------------------------------------
function ns.SimcProfile(withBags, withVault, withOffspec)
    local name = UnitName("player")
    local _, classFile = UnitClass("player")
    local _, raceFile = UnitRace("player")
    local specIdx = GetSpecialization()
    local specID, specName, _, _, role, primary = GetSpecializationInfo(specIdx or 1)
    local simRole = role == "TANK" and "tank" or role == "HEALER" and "heal"
        or (primary == LE_UNIT_STAT_INTELLECT and "spell" or "attack")
    local version = (C_AddOns and C_AddOns.GetAddOnMetadata("MetaCompass", "Version")) or ""
    local region = (GetCurrentRegionName and GetCurrentRegionName() or "eu"):lower()

    local lines = {}
    lines[#lines + 1] = ("# %s - %s - %s - %s/%s"):format(name, Title(SPEC[specID] or specName or "?"),
        date("%Y-%m-%d %H:%M"),
        region:upper(), GetRealmName() or "?")
    lines[#lines + 1] = "# MetaCompass " .. version
    local wowVersion, build, _, toc = GetBuildInfo()
    lines[#lines + 1] = ("# WoW %s.%s, TOC %s"):format(wowVersion or "?", build or "?", toc or "?")
    lines[#lines + 1] = "# Requires SimulationCraft 1000-01 or newer"
    lines[#lines + 1] = ""
    lines[#lines + 1] = ('%s="%s"'):format(CLASS[classFile] or Slug(classFile), name)
    lines[#lines + 1] = "level=" .. UnitLevel("player")
    lines[#lines + 1] = "race=" .. (RACE[raceFile] or Snake(raceFile or "human"))
    lines[#lines + 1] = "region=" .. region
    lines[#lines + 1] = "server=" .. Slug(GetRealmName())
    lines[#lines + 1] = "role=" .. simRole
    local profs = {}
    local profIdx = { GetProfessions() } -- Lücken möglich (keine zweite Hauptprofession)
    for i = 1, 5 do
        local idx = profIdx[i]
        if idx then
            local _, _, rank, _, _, _, skillLine = GetProfessionInfo(idx)
            if PROF[skillLine] then profs[#profs + 1] = PROF[skillLine] .. "=" .. (rank or 0) end
        end
    end
    lines[#lines + 1] = "professions=" .. table.concat(profs, "/")
    lines[#lines + 1] = "spec=" .. (SPEC[specID] or Slug(specName))
    local lootSpec = GetLootSpecialization and GetLootSpecialization() or 0
    if lootSpec == 0 then lootSpec = specID end
    local lootName = lootSpec and select(2, GetSpecializationInfoByID(lootSpec))
    lines[#lines + 1] = "# loot_spec=" .. (SPEC[lootSpec] or Slug(lootName or "?"))
    lines[#lines + 1] = ""
    local configID = C_ClassTalents and C_ClassTalents.GetActiveConfigID()
    local talents = configID and C_Traits.GenerateImportString(configID)
    if talents and talents ~= "" then
        lines[#lines + 1] = "talents=" .. talents
        lines[#lines + 1] = ""
    end
    -- gespeicherte Talent-Loadouts als Kommentar (Raidbots kann sie zum Vergleich anbieten)
    local saved = 0
    for _, id in ipairs((C_ClassTalents and specID and C_ClassTalents.GetConfigIDsBySpecID(specID)) or {}) do
        local info = C_Traits.GetConfigInfo(id)
        local code = info and C_Traits.GenerateImportString(id)
        if code and code ~= "" and code ~= talents then
            lines[#lines + 1] = "# Saved Loadout: " .. (info.name or "?")
            lines[#lines + 1] = "# talents=" .. code
            saved = saved + 1
        end
    end
    if saved > 0 then lines[#lines + 1] = "" end
    -- Loadouts der anderen Specs (wählbar)
    if withOffspec and C_ClassTalents then
        for idx = 1, GetNumSpecializations() do
            local otherID, otherName = GetSpecializationInfo(idx)
            if otherID and otherID ~= specID then
                local block = {}
                local active = C_ClassTalents.GetLastSelectedSavedConfigID
                    and C_ClassTalents.GetLastSelectedSavedConfigID(otherID)
                for _, id in ipairs(C_ClassTalents.GetConfigIDsBySpecID(otherID) or {}) do
                    local info = C_Traits.GetConfigInfo(id)
                    local code = info and SetLoadoutSpec(C_Traits.GenerateImportString(id), otherID)
                    if code and code ~= "" then
                        if id == active then
                            table.insert(block, 1, "offspec_talents=" .. code)
                        else
                            block[#block + 1] = "# Offspec Loadout: " .. (info.name or "?")
                            block[#block + 1] = "# offspec_talents=" .. code
                        end
                    end
                end
                if block[1] then
                    lines[#lines + 1] = "### Offspec Loadouts: " .. Title(SPEC[otherID] or otherName or "?")
                    for _, l in ipairs(block) do lines[#lines + 1] = l end
                    lines[#lines + 1] = ""
                end
            end
        end
    end
    -- Omniumfoliant
    local omnium = C_Traits.GetConfigIDBySystemID and TraitString(C_Traits.GetConfigIDBySystemID(OMNIUM_SYSTEM))
    if omnium then
        lines[#lines + 1] = "omnium_talents=" .. omnium
        lines[#lines + 1] = ""
    end

    for _, s in ipairs(SLOTS) do
        local link = GetInventoryItemLink("player", s[1])
        local line = ItemLine(s[2], link)
        if line then
            local itemName = C_Item.GetItemInfo(link) or link:match("%[(.-)%]") or "?"
            lines[#lines + 1] = ("# %s (%s)"):format(itemName, C_Item.GetDetailedItemLevelInfo(link) or "?")
            lines[#lines + 1] = line
        end
    end

    local notes = {}
    if withBags then
        local block = {}
        if BagItems(block) > 0 then
            lines[#lines + 1] = ""
            lines[#lines + 1] = "### Gear from Bags"
            for _, l in ipairs(block) do lines[#lines + 1] = l end
        end
    end
    if withVault then
        local block = {}
        if VaultItems(block) > 0 then
            lines[#lines + 1] = ""
            lines[#lines + 1] = "### Weekly Reward Choices"
            for _, l in ipairs(block) do lines[#lines + 1] = l end
            lines[#lines + 1] = "#"
            lines[#lines + 1] = "### End of Weekly Reward Choices"
        else
            notes[#notes + 1] = L.SIMC_VAULT_NONE
        end
    end
    AdditionalInfo(lines)
    local text = table.concat(lines, "\n") .. "\n\n"
    -- als zwei Hälften formatieren: "%x" läuft in WoW-Lua bei Werten ab 2^31 über
    local sum = Adler32(text)
    local hi, lo = math.floor(sum / 65536), sum % 65536
    local hex = hi > 0 and ("%x%04x"):format(hi, lo) or ("%x"):format(lo)
    return text .. "# Checksum: " .. hex, notes
end

-- Fenster ----------------------------------------------------------------------------------------------
local win
local function CreateWindow()
    local r, g, b = ns.ClassColor()
    win = CreateFrame("Frame", "MetaCompassSimcFrame", UIParent, "BackdropTemplate")
    ns.UseScale(win, "scaleSimc")
    win:SetSize(600, 460)
    win:SetPoint("CENTER")
    win:SetFrameStrata("DIALOG")
    win:SetClampedToScreen(true)
    win:EnableMouse(true)
    win:SetMovable(true)
    win:RegisterForDrag("LeftButton")
    win:SetScript("OnDragStart", win.StartMoving)
    win:SetScript("OnDragStop", win.StopMovingOrSizing)
    win:SetBackdrop({ bgFile = "Interface\\Buttons\\WHITE8X8", edgeFile = "Interface\\Buttons\\WHITE8X8", edgeSize = 1 })
    win:SetBackdropColor(0.05, 0.05, 0.07, 0.97)
    win:SetBackdropBorderColor(1, 1, 1, 0.1)
    tinsert(UISpecialFrames, "MetaCompassSimcFrame") -- Esc schließt

    local accent = win:CreateTexture(nil, "ARTWORK")
    accent:SetPoint("TOPLEFT", 1, -1)
    accent:SetPoint("TOPRIGHT", -1, -1)
    accent:SetHeight(2)
    accent:SetColorTexture(r, g, b, 0.9)

    local title = win:CreateFontString(nil, "OVERLAY", "GameFontNormal")
    title:SetPoint("TOPLEFT", 12, -12)
    title:SetText(L.SIMC_TITLE)

    local close = CreateFrame("Button", nil, win, "UIPanelCloseButton")
    close:SetPoint("TOPRIGHT", 2, 2)

    local function check(key, text, x)
        local cb = CreateFrame("CheckButton", nil, win, "UICheckButtonTemplate")
        cb:SetSize(24, 24)
        cb:SetPoint("TOPLEFT", x, -32)
        local label = cb.Text or cb.text
        if label then
            label:SetFontObject("GameFontHighlightSmall")
            label:SetText(text)
        end
        cb:SetChecked(ns.db[key])
        cb:SetScript("OnClick", function(self)
            ns.db[key] = self:GetChecked() and true or false
            win:Refresh()
        end)
        return cb
    end
    win.bags = check("simcBags", L.SIMC_BAGS, 10)
    win.vault = check("simcVault", L.SIMC_VAULT, 210)
    win.offspec = check("simcOffspec", L.SIMC_OFFSPEC, 400)

    local scroll = CreateFrame("ScrollFrame", nil, win, "UIPanelScrollFrameTemplate")
    scroll:SetPoint("TOPLEFT", 12, -62)
    scroll:SetPoint("BOTTOMRIGHT", -32, 36)
    local bg = win:CreateTexture(nil, "BACKGROUND", nil, 1)
    bg:SetPoint("TOPLEFT", scroll, -4, 4)
    bg:SetPoint("BOTTOMRIGHT", scroll, 24, -4)
    bg:SetColorTexture(0, 0, 0, 0.35)

    local eb = CreateFrame("EditBox", nil, scroll)
    eb:SetMultiLine(true)
    eb:SetAutoFocus(false)
    eb:SetFontObject(ChatFontNormal)
    eb:SetWidth(540)
    eb:SetScript("OnEscapePressed", function() win:Hide() end)
    -- Strg+C: kopieren lassen, dann Fenster zu und Bestätigung im Chat
    eb:SetScript("OnKeyDown", function(_, key)
        if key == "C" and IsControlKeyDown() then
            C_Timer.After(0.1, function()
                win:Hide()
                print("|cff33ff99MetaCompass|r " .. L.SIMC_COPIED)
            end)
        end
    end)
    -- nur zum Kopieren: Änderungen von Hand werden zurückgesetzt
    eb:SetScript("OnTextChanged", function(self, user)
        if user and win.text then
            self:SetText(win.text)
            self:HighlightText()
        end
    end)
    eb:SetScript("OnEditFocusGained", function(self) self:HighlightText() end)
    scroll:SetScrollChild(eb)
    win.eb = eb
    -- Klick irgendwo in den Textbereich: alles wieder markieren
    local function selectAll()
        eb:SetFocus()
        eb:HighlightText()
    end
    scroll:EnableMouse(true)
    scroll:SetScript("OnMouseDown", selectAll)
    eb:SetScript("OnMouseUp", selectAll)

    win.hint = win:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
    win.hint:SetPoint("BOTTOMLEFT", 12, 14)
    win.hint:SetPoint("RIGHT", -12, 0)
    win.hint:SetJustifyH("LEFT")

    function win:Refresh()
        local text, notes = ns.SimcProfile(ns.db.simcBags, ns.db.simcVault, ns.db.simcOffspec)
        self.text = text
        self.eb:SetText(text)
        self.eb:HighlightText()
        self.eb:SetFocus()
        local hint = "|cffffd100" .. L.SIMC_HINT .. "|r"
        if notes[1] then hint = hint .. "  " .. table.concat(notes, "  ") end
        self.hint:SetText(hint)
    end
end

function ns.ShowSimc()
    if not win then CreateWindow() end
    win:Show()
    win:Refresh()
end

-- Bonuswürfe aufzeichnen (für "bonus_roll_items" - Raidbots rechnet damit Bonuswurf-Chancen) ------------
local pendingRoll
local rollFrame = CreateFrame("Frame")
rollFrame:RegisterEvent("SPELL_CONFIRMATION_PROMPT")
rollFrame:RegisterEvent("BONUS_ROLL_RESULT")
rollFrame:SetScript("OnEvent", function(_, event, ...)
    if event == "SPELL_CONFIRMATION_PROMPT" then
        local spellID = ...
        for _, e in ipairs((GetSpellConfirmationPromptsInfo and GetSpellConfirmationPromptsInfo()) or {}) do
            if e.spellID == spellID then
                pendingRoll = { currency = e.currencyID, source = e.displayItemID, context = e.itemContext,
                                keyLevel = e.treasureContextLevel }
            end
        end
    else
        local typeIdentifier, itemLink, _, specID = ...
        if typeIdentifier ~= "item" or not itemLink then return end
        local p = pendingRoll or {}
        pendingRoll = nil
        local context = p.context
        if not context then
            local s = itemLink:match("item:([%-%d:]*)")
            context = s and tonumber((select(12, strsplit(":", s)))) or 0
        end
        local spec = (GetLootSpecialization and GetLootSpecialization()) or 0
        if spec == 0 then spec = specID or 0 end
        if spec == 0 then spec = GetSpecializationInfo(GetSpecialization() or 1) or 0 end
        MetaCompassCharDB = MetaCompassCharDB or {}
        MetaCompassCharDB.bonusRolls = MetaCompassCharDB.bonusRolls or {}
        table.insert(MetaCompassCharDB.bonusRolls, {
            season = SeasonID(), spec = spec, currency = p.currency or 0, source = p.source or 0,
            context = context or 0, keyLevel = p.keyLevel or 0,
            itemId = tonumber(itemLink:match("item:(%d+)")) or 0,
        })
    end
end)
