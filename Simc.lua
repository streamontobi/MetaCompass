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
local BAG_ILVL_RANGE = 30 -- Taschen: nur Items bis so viele Stufen unter deinem Schnitt (kein Altkram)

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
    local context, numBonus = n(12), n(13)
    local bonus = {}
    for i = 1, numBonus do bonus[#bonus + 1] = n(13 + i) end
    if #bonus > 0 then out[#out + 1] = "bonus_id=" .. table.concat(bonus, "/") end
    if context > 0 then out[#out + 1] = "context=" .. context end
    local p = 14 + numBonus
    local mods = {}
    for i = 0, n(p) - 1 do mods[n(p + 1 + i * 2)] = n(p + 2 + i * 2) end
    if (mods[9] or 0) > 0 then out[#out + 1] = "drop_level=" .. mods[9] end -- Stufe beim Erhalt
    local crafted = {}
    if (mods[29] or 0) > 0 then crafted[#crafted + 1] = mods[29] end   -- gewählte Handwerks-Werte
    if (mods[30] or 0) > 0 then crafted[#crafted + 1] = mods[30] end
    if #crafted > 0 then out[#out + 1] = "crafted_stats=" .. table.concat(crafted, "/") end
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

local function BagItems(lines)
    local _, avg = GetAverageItemLevel()
    local min = (avg or 0) - BAG_ILVL_RANGE
    local found = 0
    for bag = 0, NUM_BAG_SLOTS or 4 do
        for slot = 1, C_Container.GetContainerNumSlots(bag) do
            local info = C_Container.GetContainerItemInfo(bag, slot)
            local link = info and info.hyperlink
            if link and C_Item.IsEquippableItem(link) then
                local _, _, quality = C_Item.GetItemInfo(link)
                local ilvl = C_Item.GetDetailedItemLevelInfo(link)
                local id = C_Item.GetItemInfoInstant(link)
                local usable = not (C_PlayerInfo and C_PlayerInfo.CanUseItem) or C_PlayerInfo.CanUseItem(id)
                if (quality or 0) >= 2 and (ilvl or 0) >= min and usable and Choice(lines, link) then
                    found = found + 1
                end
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

-- Profil zusammenbauen -------------------------------------------------------------------------------
function ns.SimcProfile(withBags, withVault)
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
    lines[#lines + 1] = ("# %s - %s - %s - %s/%s"):format(name, specName or "?", date("%Y-%m-%d %H:%M"),
        region:upper(), GetRealmName() or "?")
    lines[#lines + 1] = "# MetaCompass " .. version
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
    lines[#lines + 1] = ""
    local configID = C_ClassTalents and C_ClassTalents.GetActiveConfigID()
    local talents = configID and C_Traits.GenerateImportString(configID)
    if talents and talents ~= "" then
        lines[#lines + 1] = "talents=" .. talents
        lines[#lines + 1] = ""
    end

    for _, s in ipairs(SLOTS) do
        local line = ItemLine(s[2], GetInventoryItemLink("player", s[1]))
        if line then lines[#lines + 1] = line end
    end

    local notes = {}
    if withBags then
        lines[#lines + 1] = ""
        lines[#lines + 1] = "### Gear from Bags"
        BagItems(lines)
        lines[#lines + 1] = "#"
    end
    if withVault then
        lines[#lines + 1] = ""
        lines[#lines + 1] = "### Weekly Reward Choices"
        if VaultItems(lines) == 0 then notes[#notes + 1] = L.SIMC_VAULT_NONE end
        lines[#lines + 1] = "#"
        lines[#lines + 1] = "### End of Weekly Reward Choices"
    end
    return table.concat(lines, "\n"), notes
end

-- Fenster ----------------------------------------------------------------------------------------------
local win
local function CreateWindow()
    local r, g, b = ns.ClassColor()
    win = CreateFrame("Frame", "MetaCompassSimcFrame", UIParent, "BackdropTemplate")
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
    win.vault = check("simcVault", L.SIMC_VAULT, 220)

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
        local text, notes = ns.SimcProfile(ns.db.simcBags, ns.db.simcVault)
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
