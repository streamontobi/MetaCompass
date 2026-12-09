local _, ns = ...
local L = ns.L

-- Fenster am Charakterfenster mit zwei Reitern:
--   Zielwerte  : Ist / Ziel (Median der Top 50), Farbe nach Abstand zum Ziel, dazu die Zielerreichung
--   Ausrüstung : Meta-Item je Slot (Anteil der Top 50), Meta-Verzauberung, Meta-Edelsteine
-- Der Umschalter M+ | Raid legt auch fest, nach welchen Zielwerten Tooltip und Pfeile bewerten.
-- Ein kleiner Knopf im Charakterfenster blendet das Fenster ein/aus.

local NAMES = { crit = "CRIT", haste = "HASTE", mastery = "MASTERY", vers = "VERS", primary = "PRIMARY" }
local ROWS = { "primary", "crit", "haste", "mastery", "vers" }
local W = 280
local GREEN, ORANGE, GREY = "|cff42fd02", "|cffffb340", "|cffa0a0a0"
local CHECK = "|TInterface\\RaidFrame\\ReadyCheck-Ready:14:14|t"
local WARN = "|TInterface\\DialogFrame\\UI-Dialog-Icon-AlertNew:14:14|t"
local CRAFT = "|TInterface\\Icons\\Trade_BlackSmithing:12:12|t"

-- Slot-Gruppen wie im Daten-Skript (Blizzard-API-Namen) -> Ausrüstungsplätze im Spiel
local GEAR_SLOTS = {
    { "HEAD", { 1 } }, { "NECK", { 2 } }, { "SHOULDER", { 3 } }, { "BACK", { 15 } }, { "CHEST", { 5 } },
    { "WRIST", { 9 } }, { "HANDS", { 10 } }, { "WAIST", { 6 } }, { "LEGS", { 7 } }, { "FEET", { 8 } },
    { "FINGER", { 11, 12 }, 2 }, { "TRINKET", { 13, 14 }, 2 }, { "MAIN_HAND", { 16 } }, { "OFF_HAND", { 17 } },
}

local panel, rows, gearRows, toggle
local STATNAME = { crit = "CRIT", haste = "HASTE", mastery = "MASTERY", vers = "VERS" }

-- Hilfen ------------------------------------------------------------------------------------
local function Fmt(v) return BreakUpLargeNumbers(math.floor((v or 0) + 0.5)) end
local function Pct(s) return ("%d %%"):format((s or 0) * 100 + 0.5) end

local function ItemText(id)
    local name, _, quality = C_Item.GetItemInfo(id)
    if not name then
        C_Item.RequestLoadItemDataByID(id)
        return "…"
    end
    local c = ITEM_QUALITY_COLORS[quality or 1]
    return (c and c.hex or "|cffffffff") .. name .. "|r"
end

-- Link wie bei den Top-Spielern: richtige Itemstufe (Bonus-IDs) und Handwerks-Werte (Modifikatoren 29/30)
local function MetaLink(it)
    if not (it.b or it.m) then return nil end
    local bonus = it.b and { strsplit(":", it.b) } or {}
    local mods = {}
    for k, stat in ipairs(it.m and { strsplit(":", it.m) } or {}) do
        if k <= 2 then mods[#mods + 1] = (28 + k) .. ":" .. stat end
    end
    local spec = ns.specID or 0
    local s = ("item:%d::::::::%d:%d:::%d"):format(it.id, UnitLevel("player"), spec, #bonus)
    if #bonus > 0 then s = s .. ":" .. table.concat(bonus, ":") end
    s = s .. ":" .. #mods
    if #mods > 0 then s = s .. ":" .. table.concat(mods, ":") end
    return s
end

-- Item-Eigenschaften aus dem Tooltip des Spiels (sprachunabhängig über Blizzards Texte/Zeilentypen):
--   emb     = Kategorie-Name, wenn "Einzigartig angelegt: <Name> (2)" -> verziert, max. 2 gleichzeitig
--   crafted = Zeile mit Handwerksqualität ("Gezeitengefertigt" o. ä.) oder verziert
local EMB_MAX = 2
local infoCache = {}
local LIMIT_PATTERN
local function ItemProps(link)
    if not link then return {} end
    local c = infoCache[link]
    if c then return c end
    if not C_Item.GetItemInfo(link) then return {} end -- Item noch nicht geladen: später erneut
    local data = C_TooltipInfo and C_TooltipInfo.GetHyperlink(link)
    if not (data and data.lines) then return {} end
    if not LIMIT_PATTERN and ITEM_LIMIT_CATEGORY_MULTIPLE then
        LIMIT_PATTERN = "^" .. ITEM_LIMIT_CATEGORY_MULTIPLE:gsub("([%(%)%.%-%+%*%?%[%]%^%$])", "%%%1")
            :gsub("%%s", "(.+)"):gsub("%%d", "(%%d+)") .. "$"
    end
    local qualityType = Enum.TooltipDataLineType and Enum.TooltipDataLineType.ProfessionCraftingQuality
    c = {}
    for _, line in ipairs(data.lines) do
        if qualityType and line.type == qualityType then c.crafted = true end
        local t = line.leftText
        if LIMIT_PATTERN and type(t) == "string" then
            local name, max = t:match(LIMIT_PATTERN)
            if name and tonumber(max) == EMB_MAX then c.emb = name end
        end
    end
    if c.emb then c.crafted = true end
    infoCache[link] = c
    return c
end

-- Verzauberung in der Sprache des Spiels: über die Schriftrolle, sonst aus dem Tooltip eines
-- Items mit genau dieser Verzauberung ("Verzaubert: ..."). Englischer Name nur als letzte Rückfallebene.
local enchCache = {}
local function EnchantName(ench, itemID)
    if ench.item and ench.item > 0 and C_Item.GetItemInfo(ench.item) then return ItemText(ench.item) end
    if enchCache[ench.id] then return enchCache[ench.id] end
    if itemID and C_TooltipInfo and C_Item.GetItemInfo(itemID) then
        local data = C_TooltipInfo.GetHyperlink(("item:%d:%d"):format(itemID, ench.id))
        local enchType = Enum.TooltipDataLineType and Enum.TooltipDataLineType.ItemEnchantmentPermanent
        local prefix = ENCHANTED_TOOLTIP_LINE and (ENCHANTED_TOOLTIP_LINE:gsub("%%s", ""))
        for _, line in ipairs(data and data.lines or {}) do
            local t = line.leftText
            if type(t) == "string" and ((enchType and line.type == enchType)
                or (prefix and prefix ~= "" and t:find(prefix, 1, true) == 1)) then
                if prefix and prefix ~= "" and t:find(prefix, 1, true) == 1 then t = t:sub(#prefix + 1) end
                enchCache[ench.id] = t
                return t
            end
        end
    end
    if ench.item and ench.item > 0 then C_Item.RequestLoadItemDataByID(ench.item) end
    return ench.name or L.ENCHANT_ID:format(ench.id)
end

-- Item-ID und Verzauberungs-ID aus einem Item-Link
local function LinkInfo(link)
    if not link then return nil end
    local itemString = link:match("item:([%-%d:]+)")
    if not itemString then return nil end
    local id, ench = strsplit(":", itemString)
    return tonumber(id), tonumber(ench) or 0
end

local function ModeData()
    local d = ns:GetTargetData(ns:GetMode())
    return d and d.all
end

-- Aufbau -------------------------------------------------------------------------------------
local function Build()
    local r, g, b = ns.ClassColor()
    panel = CreateFrame("Frame", "MetaCompassStatPanel", PaperDollFrame, "BackdropTemplate")
    ns.UseScale(panel, "scaleStat")
    panel:SetWidth(W)
    panel:SetPoint("TOPLEFT", CharacterFrame, "TOPRIGHT", 6, -24)
    panel:SetFrameStrata("HIGH")
    panel:EnableMouse(true)
    panel:SetBackdrop({ bgFile = "Interface\\Buttons\\WHITE8X8", edgeFile = "Interface\\Buttons\\WHITE8X8", edgeSize = 1 })
    panel:SetBackdropColor(0.05, 0.05, 0.07, 0.94)
    panel:SetBackdropBorderColor(1, 1, 1, 0.08)

    local accent = panel:CreateTexture(nil, "ARTWORK")
    accent:SetPoint("TOPLEFT", 1, -1)
    accent:SetPoint("TOPRIGHT", -1, -1)
    accent:SetHeight(2)
    accent:SetColorTexture(r, g, b, 0.9)

    -- Reiter links, Modus rechts
    local function setTab(tab) return function() ns.db.panelTab = tab; ns.UpdateStatPanel() end end
    panel.tabStats = ns.FlatButton(panel, L.STAT_TARGETS, 72, 18)
    panel.tabStats:SetPoint("TOPLEFT", 8, -8)
    panel.tabStats:SetScript("OnClick", setTab("stats"))
    panel.tabGear = ns.FlatButton(panel, L.GEAR, 72, 18)
    panel.tabGear:SetPoint("LEFT", panel.tabStats, "RIGHT", 1, 0)
    panel.tabGear:SetScript("OnClick", setTab("gear"))

    local function setMode(mode) return function()
        ns.db.mode = mode
        ns:Fire("DATA_CHANGED")
    end end
    panel.raid = ns.FlatButton(panel, L.RAID, 44, 18)
    panel.raid:SetPoint("TOPRIGHT", -8, -8)
    panel.raid:SetScript("OnClick", setMode("raid"))
    panel.mplus = ns.FlatButton(panel, L.MPLUS, 36, 18)
    panel.mplus:SetPoint("RIGHT", panel.raid, "LEFT", -1, 0)
    panel.mplus:SetScript("OnClick", setMode("mplus"))

    -- SimulationCraft-Export für Raidbots
    panel.simc = ns.FlatButton(panel, "SimC", 30, 18)
    panel.simc:SetPoint("RIGHT", panel.mplus, "LEFT", -4, 0)
    panel.simc:SetScript("OnClick", function() ns.ShowSimc() end)
    panel.simc:SetScript("OnEnter", function(self)
        GameTooltip:SetOwner(self, "ANCHOR_BOTTOM")
        GameTooltip:SetText("SimulationCraft", 1, 1, 1)
        GameTooltip:AddLine(L.SIMC_TIP, nil, nil, nil, true)
        GameTooltip:Show()
    end)
    panel.simc:SetScript("OnLeave", GameTooltip_Hide)

    -- Reiter "Zielwerte"
    panel.stats = CreateFrame("Frame", nil, panel)
    panel.stats:SetPoint("TOPLEFT", 0, -30)
    panel.stats:SetSize(W, 150)
    local function header(text, x)
        local fs = panel.stats:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
        fs:SetPoint("TOPRIGHT", panel.stats, "TOPLEFT", x, -4)
        fs:SetText(text)
    end
    header(L.CURRENT, 160)
    header(L.TARGET_TOP50:format(ns.TopN()), W - 10)
    rows = {}
    for i, k in ipairs(ROWS) do
        local y = -2 - i * 22
        local row = CreateFrame("Frame", nil, panel.stats)
        row:SetPoint("TOPLEFT", 4, y + 8)
        row:SetSize(W - 8, 22)
        row:EnableMouse(true)
        row.hl = row:CreateTexture(nil, "HIGHLIGHT")
        row.hl:SetAllPoints()
        row.hl:SetColorTexture(1, 1, 1, 0.05)
        row.name = panel.stats:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
        row.name:SetPoint("TOPLEFT", 10, y + 4)
        row.name:SetText(L[NAMES[k]])
        row.barBg = panel.stats:CreateTexture(nil, "ARTWORK")
        row.barBg:SetPoint("TOPLEFT", 10, y - 10)
        row.barBg:SetSize(W - 20, 2)
        row.barBg:SetColorTexture(1, 1, 1, 0.08)
        row.bar = panel.stats:CreateTexture(nil, "OVERLAY")
        row.bar:SetPoint("TOPLEFT", row.barBg, "TOPLEFT")
        row.bar:SetHeight(2)
        row.cur = panel.stats:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
        row.cur:SetPoint("TOPRIGHT", panel.stats, "TOPLEFT", 160, y + 4)
        row.tgt = panel.stats:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
        row.tgt:SetPoint("TOPRIGHT", panel.stats, "TOPLEFT", W - 10, y + 4)
        row:SetScript("OnLeave", GameTooltip_Hide)
        rows[k] = row
    end

    panel.total = panel.stats:CreateFontString(nil, "OVERLAY", "GameFontNormal")
    panel.total:SetPoint("TOPLEFT", 10, -2 - (#ROWS + 1) * 22 + 6)
    panel.total:SetPoint("RIGHT", -10, 0)
    panel.total:SetJustifyH("LEFT")

    -- Reiter "Ausrüstung"
    panel.gear = CreateFrame("Frame", nil, panel)
    panel.gear:SetPoint("TOPLEFT", 0, -30)
    panel.gear:SetWidth(W)
    gearRows = {}
    local function row(i)
        local f = CreateFrame("Button", nil, panel.gear)
        f:SetSize(W - 16, 18)
        f:SetPoint("TOPLEFT", 8, -(i - 1) * 19 - 20)
        f.hl = f:CreateTexture(nil, "HIGHLIGHT")
        f.hl:SetAllPoints()
        f.hl:SetColorTexture(1, 1, 1, 0.06)
        f.icon = f:CreateTexture(nil, "ARTWORK")
        f.icon:SetSize(16, 16)
        f.icon:SetPoint("LEFT", 0, 0)
        f.icon:SetTexCoord(0.08, 0.92, 0.08, 0.92)
        f.share = f:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
        f.share:SetPoint("RIGHT", -2, 0)
        f.share:SetWidth(36)
        f.share:SetJustifyH("RIGHT")
        f.mark = f:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
        f.mark:SetPoint("RIGHT", f.share, "LEFT", -2, 0)
        f.mark:SetWidth(34)
        f.mark:SetJustifyH("RIGHT")
        f.name = f:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
        f.name:SetPoint("LEFT", f.icon, "RIGHT", 5, 0)
        f.name:SetPoint("RIGHT", f.mark, "LEFT", -4, 0)
        f.name:SetJustifyH("LEFT")
        f.name:SetWordWrap(false)
        -- Shift (Vergleich) live wie bei Blizzard: drücken = Vergleich an, loslassen = aus
        f:SetScript("OnEvent", function(self, event)
            if event == "MODIFIER_STATE_CHANGED" and GameTooltip:IsOwned(self) and self.tip then self.tip(self) end
        end)
        f:SetScript("OnEnter", function(self)
            self:RegisterEvent("MODIFIER_STATE_CHANGED")
            if self.tip then self.tip(self) end
        end)
        f:SetScript("OnLeave", function(self)
            self:UnregisterEvent("MODIFIER_STATE_CHANGED")
            GameTooltip_Hide()
        end)
        return f
    end
    for i = 1, 18 do gearRows[i] = row(i) end

    panel.summary = panel.gear:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    panel.summary:SetPoint("TOPLEFT", 10, -2)
    panel.summary:SetPoint("RIGHT", -10, 0)
    panel.summary:SetJustifyH("LEFT")

    panel.gems = CreateFrame("Frame", nil, panel.gear)
    panel.gems:SetSize(W - 16, 20)
    panel.gems.label = panel.gems:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
    panel.gems.label:SetPoint("LEFT", 0, 0)
    panel.gems.label:SetText(L.GEMS)
    panel.gems.icons = {}

    panel.empty = panel:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
    panel.empty:SetPoint("TOPLEFT", 10, -36)
    panel.empty:SetPoint("RIGHT", -10, 0)
    panel.empty:SetJustifyH("LEFT")
    panel.empty:SetText(L.NO_DATA)

    panel:SetScript("OnShow", function() ns.UpdateStatPanel() end)
end

-- kleiner Knopf im Charakterfenster: Fenster ein/aus
local function BuildToggle()
    toggle = CreateFrame("Button", nil, PaperDollFrame)
    toggle:SetSize(22, 22)
    local close = CharacterFrame.CloseButton or CharacterFrameCloseButton
    if close then
        toggle:SetPoint("RIGHT", close, "LEFT", -4, 0)
    else
        toggle:SetPoint("TOPRIGHT", CharacterFrame, "TOPRIGHT", -30, -2)
    end
    toggle:SetFrameStrata("HIGH")
    toggle.icon = toggle:CreateTexture(nil, "ARTWORK")
    toggle.icon:SetAllPoints()
    toggle.icon:SetTexture("Interface\\Icons\\INV_Misc_Spyglass_03")
    toggle.icon:SetTexCoord(0.08, 0.92, 0.08, 0.92)
    toggle.border = toggle:CreateTexture(nil, "OVERLAY")
    toggle.border:SetPoint("TOPLEFT", -1, 1)
    toggle.border:SetPoint("BOTTOMRIGHT", 1, -1)
    toggle.border:SetColorTexture(1, 1, 1, 0)
    toggle:SetHighlightTexture("Interface\\Buttons\\ButtonHilight-Square", "ADD")
    toggle:SetScript("OnClick", function()
        ns.db.panel = not ns.db.panel
        ns:Fire("CONFIG_CHANGED")
    end)
    toggle:SetScript("OnEnter", function(self)
        GameTooltip:SetOwner(self, "ANCHOR_BOTTOM")
        GameTooltip:SetText("MetaCompass", 1, 1, 1)
        GameTooltip:AddLine(L.TOGGLE_TIP, nil, nil, nil, true)
        GameTooltip:Show()
    end)
    toggle:SetScript("OnLeave", GameTooltip_Hide)
end

-- Reiter "Zielwerte" füllen -----------------------------------------------------------------------
-- Farbe nach Abstand zum Ziel: bis ±5 % grün, ab ±30 % rot, dazwischen fließend über Gelb.
-- Gilt in beide Richtungen: zu viel ist genauso verschenkt wie zu wenig.
local function DistanceColor(frac)
    local off = math.abs(frac - 1)
    local t = math.min(1, math.max(0, (off - 0.05) / 0.25))   -- 0 = im Ziel, 1 = weit weg
    if t < 0.5 then return 0.26 + t * 2 * 0.74, 0.99, 0.01 + t * 2 * 0.19 end   -- grün -> gelb
    return 1, 0.99 - (t - 0.5) * 2 * 0.71, 0.2 - (t - 0.5) * 2 * 0.05            -- gelb -> rot
end

local function UpdateStats(data)
    local cur = ns.CurrentRatings()
    for _, k in ipairs(ROWS) do
        local row = rows[k]
        local target = data.stats and data.stats[k] or 0   -- Ziel = Median der Top 50
        local show = target > 0
        for _, w in ipairs({ row, row.name, row.barBg, row.bar, row.cur, row.tgt }) do w:SetShown(show) end
        if show then
            local frac = cur[k] / target
            local r, g, b = DistanceColor(frac)
            row.cur:SetText(Fmt(cur[k]))
            row.cur:SetTextColor(r, g, b)
            row.tgt:SetText(Fmt(target))
            row.bar:SetWidth(math.max(1, (W - 20) * math.min(frac, 1)))
            row.bar:SetColorTexture(r, g, b, 0.9)
            row:SetScript("OnEnter", function(self)
                GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
                GameTooltip:SetText(L[NAMES[k]], 1, 1, 1)
                GameTooltip:AddDoubleLine(L.CURRENT, Fmt(cur[k]), nil, nil, nil, r, g, b)
                GameTooltip:AddDoubleLine(L.TARGET, Fmt(target), nil, nil, nil, 1, 1, 1)
                local diff = math.floor(cur[k] - target + 0.5)
                GameTooltip:AddDoubleLine(L.DIFFERENCE, (diff >= 0 and "+" or "") .. BreakUpLargeNumbers(diff),
                    nil, nil, nil, r, g, b)
                GameTooltip:Show()
            end)
        end
    end
    -- Zielerreichung gesamt (dieselbe Größe, auf der die Item-Prozente beruhen)
    local f = ns.GetFulfillment()
    if f then
        local r, g, b = DistanceColor(f)
        local text = ("%s  |cff%02x%02x%02x%.1f %%|r"):format(L.FULFILLMENT, r * 255, g * 255, b * 255, f * 100)
        panel.total:SetText(text)
    else
        panel.total:SetText("")
    end
    return 30 + 150
end

-- Reiter "Ausrüstung" füllen ------------------------------------------------------------------------
local function EnchantState(group, slots, ench)
    if not ench then return nil end
    local bad = false
    for _, slot in ipairs(slots) do
        local link = GetInventoryItemLink("player", slot)
        if link then
            local _, e = LinkInfo(link)
            if e ~= ench.id then bad = true end
        end
    end
    return bad
end

-- Meta-Set -------------------------------------------------------------------------------------------
-- Die Liste ist die Meta der Top-Spieler (meistgetragen je Platz) - daraus kommen auch die Zielwerte.
-- Einzige Korrektur: höchstens 2 verzierte Items. Es bleiben die 2 meistgetragenen verzierten,
-- auf allen anderen Plätzen steht das meistgetragene NICHT verzierte Item.

local function Plan(gear, mode)
    local T, cur = ns.SetContext(mode)
    if not T or not cur then return nil end
    local KEYS = ns.STAT_KEYS
    -- Grundwerte: deine Werte ohne die Items der geplanten Plätze (Schmuck bleibt, wie er ist)
    local base = {}
    for _, k in ipairs(KEYS) do base[k] = cur[k] or 0 end
    for _, def in ipairs(GEAR_SLOTS) do
        if def[1] ~= "TRINKET" then
            for _, slot in ipairs(def[2]) do
                local link = GetInventoryItemLink("player", slot)
                local st = link and ns.ItemStatsFor(link, mode)
                if link and not st then return nil end -- Itemdaten noch nicht geladen
                if st then for _, k in ipairs(KEYS) do base[k] = base[k] - (st[k] or 0) end end
            end
        end
    end
    -- Plätze und Kandidaten
    local pos = {}
    for _, def in ipairs(GEAR_SLOTS) do
        local group, count = def[1], def[3] or 1
        if group ~= "TRINKET" then
            local cands = {}
            for idx, it in ipairs(gear[group] or {}) do
                local link = MetaLink(it) or ("item:" .. it.id)
                local st = ns.ItemStatsFor(link, mode)
                if st then
                    local e = { it = it, link = link, st = st, idx = idx, props = ItemProps(link),
                                set = ns.SetIDOf(link), twoHand = ns.IsTwoHandLink(link), group = group }
                    cands[#cands + 1] = e
                end
            end
            for k = 1, count do pos[#pos + 1] = { group = group, k = k, cands = cands } end
        end
    end
    local pick, fixed = {}, {}
    -- 1. zwei verzierte Items nach Trageanteil
    local embs = {}
    for pi, p in ipairs(pos) do
        if p.k == 1 then
            for _, e in ipairs(p.cands) do if e.props.emb then embs[#embs + 1] = { e = e, pi = pi } end end
        end
    end
    table.sort(embs, function(a, b) return a.e.it.s > b.e.it.s end)
    local usedPos, nEmb = {}, 0
    for _, x in ipairs(embs) do
        if nEmb >= 2 then break end
        -- Ringe: zweiter Ring-Platz, falls der erste schon belegt ist
        local pi = x.pi
        while usedPos[pi] and pos[pi + 1] and pos[pi + 1].group == pos[pi].group do pi = pi + 1 end
        if not usedPos[pi] then
            local dup = false
            for q, e in pairs(pick) do if pos[q].group == pos[pi].group and e.it.id == x.e.it.id then dup = true end end
            if not dup then
                pick[pi], fixed[pi], usedPos[pi], nEmb = x.e, true, true, nEmb + 1
            end
        end
    end

    local function Allowed(pi, e)
        if e.props.emb then return false end -- nur die zwei festgelegten verzierten Items
        for q, o in pairs(pick) do
            if q ~= pi and pos[q].group == pos[pi].group and o.it.id == e.it.id then return false end
        end
        return true
    end
    local function Eval()
        local st = {}
        for _, k in ipairs(KEYS) do st[k] = base[k] end
        local mh
        for pi, e in pairs(pick) do if pos[pi].group == "MAIN_HAND" then mh = e end end
        local skipOH = mh and mh.twoHand and not ns.HasTitansGrip()
        for pi, e in pairs(pick) do
            if not (skipOH and pos[pi].group == "OFF_HAND") then
                for _, k in ipairs(KEYS) do st[k] = st[k] + (e.st[k] or 0) end
            end
        end
        return ns.SetValue(st, T)
    end
    -- übrige Plätze: meistgetragenes erlaubtes (nicht verziertes) Item
    for pi, p in ipairs(pos) do
        if not fixed[pi] then
            for _, e in ipairs(p.cands) do
                if Allowed(pi, e) then pick[pi] = e break end
            end
        end
    end
    -- Hergestellte Items mit wählbaren Werten: welche zwei Sekundärwerte bringen dich am weitesten?
    for pi, e in pairs(pick) do
        if e.it.m then
            local amounts = {}
            for _, k in ipairs(ns.SEC) do if (e.st[k] or 0) > 0 then amounts[#amounts + 1] = e.st[k] end end
            table.sort(amounts, function(a, b) return a > b end)
            if #amounts == 2 then
                local orig, bestV, bestPair = e.st, -1, nil
                for _, x in ipairs(ns.SEC) do
                    for _, y in ipairs(ns.SEC) do
                        if x ~= y then
                            local st = { primary = orig.primary, crit = 0, haste = 0, mastery = 0, vers = 0 }
                            st[x], st[y] = amounts[1], amounts[2]
                            pick[pi] = { it = e.it, st = st, set = e.set, twoHand = e.twoHand, props = e.props }
                            local v = Eval()
                            if v > bestV then bestV, bestPair = v, { x, y } end
                        end
                    end
                end
                pick[pi] = e
                e.craftStats = bestPair
            end
        end
    end

    local rows = {}
    for pi, p in ipairs(pos) do
        rows[p.group] = rows[p.group] or {}
        rows[p.group][p.k] = pick[pi]
    end
    local mh = rows.MAIN_HAND and rows.MAIN_HAND[1]
    if mh and mh.twoHand and not ns.HasTitansGrip() then rows.OFF_HAND = nil end
    local chosen = {}
    for _, e in pairs(pick) do chosen[e] = true end
    return { rows = rows, gain = (Eval() - ns.SetValue(cur, T)) * 100, chosen = chosen, nEmb = nEmb }
end

ns.MetaPlan = Plan -- für Tests

local function UpdateGear(data)
    local gear, enchants, embs = data.gear or {}, data.ench or {}, data.emb or {}
    local equipped = {}
    for slot = 1, 17 do
        local id = LinkInfo(GetInventoryItemLink("player", slot))
        if id then equipped[id] = true end
    end

    local plan = Plan(gear, ns:GetMode())
    if plan then
        panel.summary:SetText(plan.gain >= 0.5 and (GREEN .. L.SET_GAIN:format(plan.gain) .. "|r")
            or (GREY .. L.SET_DONE .. "|r"))
    else
        panel.summary:SetText(GREY .. "…|r")
    end

    local i = 0
    for _, def in ipairs(GEAR_SLOTS) do
        local group, slots, count = def[1], def[2], def[3] or 1
        local list = gear[group]
        local ench = enchants[group]
        local emb = embs[group]
        local enchBad = EnchantState(group, slots, ench)
        -- Schmuck: nach Trageanteil (Effekt entscheidet), sonst aus dem Meta-Set für dich
        local chosen = {}
        if group == "TRINKET" then
            for n = 1, count do
                local it = list and list[n]
                if it then
                    local link = MetaLink(it)
                    chosen[n] = { it = it, link = link, props = ItemProps(link or ("item:" .. it.id)) }
                end
            end
        elseif plan then
            chosen = plan.rows[group] or {}
        else
            -- Daten noch nicht geladen: vorerst nach Trageanteil
            for n = 1, count do
                local it = list and list[n]
                if it then
                    local link = MetaLink(it)
                    chosen[n] = { it = it, link = link, props = ItemProps(link or ("item:" .. it.id)) }
                end
            end
        end
        -- übrige Meta-Items dieses Platzes (für die Alternativen)
        local rest = {}
        for _, it in ipairs(list or {}) do
            local taken = false
            for _, c in pairs(chosen) do if c.it == it then taken = true end end
            if not taken then rest[#rest + 1] = it end
        end
        for n = 1, count do
            local r = chosen[n]
            if r then
                local it, link = r.it, r.link
                i = i + 1
                local f = gearRows[i]
                f.icon:SetTexture(C_Item.GetItemIconByID(it.id))
                -- Itemstufe wie bei den Top-Spielern, Handwerkssymbol vorn (wird nicht abgeschnitten)
                local lvl = link and C_Item.GetDetailedItemLevelInfo(link)
                f.name:SetText((lvl and (GREY .. lvl .. "|r ") or "") .. (r.props.crafted and (CRAFT .. " ") or "")
                    .. ItemText(it.id))
                f.share:SetText(GREY .. Pct(it.s) .. "|r")
                local mark = equipped[it.id] and CHECK or ""
                if n == 1 and enchBad then mark = WARN .. mark end
                f.mark:SetText(mark)
                f.tip = function(self)
                    GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
                    if link then GameTooltip:SetHyperlink(link) else GameTooltip:SetItemByID(it.id) end
                    GameTooltip:AddLine(" ")
                    GameTooltip:AddLine(L.WORN_BY:format(Pct(it.s), ns.TopN()), 0.26, 0.99, 0.01)
                    if r.craftStats then
                        GameTooltip:AddLine(L.CRAFT_WITH:format(L[STATNAME[r.craftStats[1]]], L[STATNAME[r.craftStats[2]]]),
                            1, 0.82, 0.2, true)
                    end
                    -- Alternativen: die übrigen Meta-Items dieses Platzes
                    if rest[1] then
                        GameTooltip:AddLine(L.ALTERNATIVES, 1, 1, 1)
                        for _, o in ipairs(rest) do
                            local olink = MetaLink(o)
                            local emb = ItemProps(olink or ("item:" .. o.id)).emb
                            local txt = (emb and plan and plan.nEmb >= 2 and group ~= "TRINKET")
                                and (GREY .. (C_Item.GetItemInfo(o.id) or "…") .. " (" .. L.EMB_SHORT .. ")|r")
                                or ItemText(o.id)
                            GameTooltip:AddDoubleLine("  " .. txt, Pct(o.s))
                        end
                    end
                    -- Verzierungen der Top-Spieler an diesem Platz (Name aus dem Spiel = Deutsch)
                    if emb and emb[1] and r.props.emb then -- nur, wenn die Liste hier ein verziertes Item hat
                        GameTooltip:AddLine(" ")
                        GameTooltip:AddLine(L.EMBELLISH, 1, 1, 1)
                        for _, e in ipairs(emb) do
                            local name = (C_Spell and C_Spell.GetSpellName and C_Spell.GetSpellName(e.id)) or ("#" .. e.id)
                            GameTooltip:AddDoubleLine("  " .. name, Pct(e.s))
                        end
                    end
                    if ench then
                        local name = EnchantName(ench, it.id)
                        GameTooltip:AddLine(" ")
                        GameTooltip:AddDoubleLine(L.META_ENCHANT .. " " .. name, Pct(ench.s), 1, 1, 1)
                        GameTooltip:AddLine(enchBad and (ORANGE .. L.ENCHANT_DIFFERS .. "|r") or (GREEN .. L.ENCHANT_OK .. "|r"))
                    end
                    GameTooltip:Show()
                    -- Vergleich mit dem getragenen Item nur, solange Shift gedrückt ist
                    if link and IsModifiedClick("COMPAREITEMS") and GameTooltip_ShowCompareItem then
                        GameTooltip_ShowCompareItem(GameTooltip)
                    elseif GameTooltip_HideShoppingTooltips then
                        GameTooltip_HideShoppingTooltips(GameTooltip)
                    end
                end
                f:Show()
            end
        end
    end
    for k = i + 1, #gearRows do gearRows[k]:Hide() end

    -- Edelsteine
    local gems = data.gems or {}
    for _, ic in ipairs(panel.gems.icons) do ic:Hide() end
    local x = panel.gems.label:GetStringWidth() + 8
    for n, gem in ipairs(gems) do
        local b = panel.gems.icons[n]
        if not b then
            b = CreateFrame("Button", nil, panel.gems)
            b:SetSize(18, 18)
            b.tex = b:CreateTexture(nil, "ARTWORK")
            b.tex:SetAllPoints()
            b.tex:SetTexCoord(0.08, 0.92, 0.08, 0.92)
            b.txt = b:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
            b.txt:SetPoint("LEFT", b, "RIGHT", 3, 0)
            b:SetScript("OnLeave", GameTooltip_Hide)
            panel.gems.icons[n] = b
        end
        b:ClearAllPoints()
        b:SetPoint("LEFT", panel.gems, "LEFT", x, 0)
        b.tex:SetTexture(C_Item.GetItemIconByID(gem.id))
        b.txt:SetText(Pct(gem.s))
        b:SetScript("OnEnter", function(self)
            GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
            GameTooltip:SetItemByID(gem.id)
            GameTooltip:AddLine(L.WORN_BY:format(Pct(gem.s), ns.TopN()), 0.26, 0.99, 0.01)
            GameTooltip:Show()
        end)
        b:Show()
        x = x + 18 + 3 + b.txt:GetStringWidth() + 10
    end
    local y = -i * 19 - 26
    panel.gems:ClearAllPoints()
    panel.gems:SetPoint("TOPLEFT", 8, y)
    panel.gems:SetShown(#gems > 0)
    if #gems > 0 then y = y - 22 end

    local h = -y + 4
    panel.gear:SetHeight(h)
    return 30 + h
end

-- Aktualisieren -------------------------------------------------------------------------------------
function ns.UpdateStatPanel()
    if not panel then return end
    if toggle then toggle.icon:SetDesaturated(not ns.db.panel) end
    if not (ns.db and ns.db.panel and PaperDollFrame and PaperDollFrame:IsVisible()) then
        panel:Hide()
        return
    end
    panel:Show()
    local mode, tab = ns:GetMode(), ns.db.panelTab or "stats"
    panel.mplus:SetActive(mode == "mplus")
    panel.raid:SetActive(mode == "raid")
    panel.tabStats:SetActive(tab == "stats")
    panel.tabGear:SetActive(tab == "gear")

    local data = ModeData()
    local hasGear = data and data.gear and next(data.gear)
    local show = data and (tab == "stats" or hasGear)
    panel.empty:SetShown(not show)
    panel.stats:SetShown(show and tab == "stats")
    panel.gear:SetShown(show and tab == "gear")
    if not show then
        panel:SetHeight(64)
        return
    end
    panel:SetHeight(tab == "stats" and UpdateStats(data) or UpdateGear(data))
end

ns:On("ADDON_LOADED", function(name)
    if name ~= "MetaCompass" or not CharacterFrame then return end
    Build()
    BuildToggle()
    PaperDollFrame:HookScript("OnShow", ns.UpdateStatPanel)
    PaperDollFrame:HookScript("OnHide", ns.UpdateStatPanel)
    panel:Hide()
end)
ns:On("SCORES_CHANGED", function() ns.UpdateStatPanel() end)
ns:On("CONFIG_CHANGED", function() ns.UpdateStatPanel() end)
