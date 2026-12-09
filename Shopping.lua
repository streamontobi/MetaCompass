local _, ns = ...
local L = ns.L

-- Einkaufsliste am Auktionshaus: was dir laut Meta fehlt UND im Auktionshaus kaufbar ist.
--   Verzauberungen : Schriftrolle der Meta-Verzauberung, wenn deine fehlt oder abweicht
--   Edelsteine     : leere Sockel und Steine, die nicht zur Meta gehören
--   Items          : Meta-Items aus dem Meta-Set, die du nicht trägst - nur wenn handelbar (BoE)
-- Bewusst NICHT dabei: alles Gebundene (beim Aufheben gebunden, Händler/Ruf), Verzauberungen ohne
-- Schriftrolle und hergestellte Items (laufen über Handwerksaufträge, nicht über das Auktionshaus).
-- Preise zeigt das Auktionshaus selbst bei der Suche.

local SLOTS = {
    HEAD = { 1 }, NECK = { 2 }, SHOULDER = { 3 }, BACK = { 15 }, CHEST = { 5 }, WRIST = { 9 }, HANDS = { 10 },
    WAIST = { 6 }, LEGS = { 7 }, FEET = { 8 }, FINGER = { 11, 12 }, TRINKET = { 13, 14 },
    MAIN_HAND = { 16 }, OFF_HAND = { 17 },
}
local ORDER = { "HEAD", "NECK", "SHOULDER", "BACK", "CHEST", "WRIST", "HANDS", "WAIST", "LEGS", "FEET",
                "FINGER", "TRINKET", "MAIN_HAND", "OFF_HAND" }
local SLOT_NAME = {
    [1] = "HEADSLOT", [2] = "NECKSLOT", [3] = "SHOULDERSLOT", [5] = "CHESTSLOT", [6] = "WAISTSLOT",
    [7] = "LEGSSLOT", [8] = "FEETSLOT", [9] = "WRISTSLOT", [10] = "HANDSSLOT", [11] = "FINGER0SLOT",
    [12] = "FINGER1SLOT", [13] = "TRINKET0SLOT", [14] = "TRINKET1SLOT", [15] = "BACKSLOT",
    [16] = "MAINHANDSLOT", [17] = "SECONDARYHANDSLOT",
}
local function SlotName(slot) return _G[SLOT_NAME[slot] or ""] or ("#" .. slot) end

local W, ROW_H, MAX_ROWS = 250, 20, 16
local GREY = "|cffa0a0a0"
local frame, rows
local pending  -- Itemdaten fehlten noch: nach ITEMS_LOADED erneut
-- Die Liste wird nur neu berechnet, wenn sich etwas ändert (Ausrüstung, Daten, Modus) - NICHT bei jedem
-- nachgeladenen Item. Beim Blättern im Auktionshaus lädt das Spiel ständig Itemdaten nach.
local cache, dirty, retries, retryQueued = nil, true, 0, false
local MAX_RETRIES = 5

-- Hilfen ------------------------------------------------------------------------------------------
-- im Auktionshaus kaufbar = ungebunden, beim Anlegen oder bei Benutzung gebunden
local TRADEABLE = { [0] = true, [2] = true, [3] = true }
local function Tradeable(id) -- true / false / nil = Itemdaten noch nicht geladen
    local name, _, _, _, _, _, _, _, _, _, _, _, _, bindType = C_Item.GetItemInfo(id)
    if not name then
        C_Item.RequestLoadItemDataByID(id)
        pending = true
        return nil
    end
    return TRADEABLE[bindType or 0] or false
end

-- Teile eines Item-Links: [1] Item-ID, [2] Verzauberung, [3..6] Edelsteine
local function Parts(link)
    local s = link and link:match("item:([%-%d:]*)")
    if not s then return nil end
    local t = { strsplit(":", s) }
    for i = 1, 6 do t[i] = tonumber(t[i]) or 0 end
    return t
end

-- Anzahl Sockel eines angelegten Items (über den Tooltip, sonst über die Itemwerte)
local function SocketCount(slot, link)
    local lineType = Enum.TooltipDataLineType and Enum.TooltipDataLineType.GemSocket
    local data = lineType and C_TooltipInfo and C_TooltipInfo.GetInventoryItem("player", slot)
    if data and data.lines then
        local n = 0
        for _, line in ipairs(data.lines) do
            if line.type == lineType then n = n + 1 end
        end
        return n
    end
    local n = 0
    local stats = C_Item.GetItemStats and C_Item.GetItemStats(link)
    for k, v in pairs(stats or {}) do
        if type(k) == "string" and k:find("^EMPTY_SOCKET_") then n = n + (tonumber(v) or 0) end
    end
    return n
end

-- Edelstein nur einmal tragbar? ("Einzigartig anlegbar" / "Einzigartig angelegt: ... (1)")
local uniqueCache = {}
local function IsUniqueGem(id)
    if uniqueCache[id] ~= nil then return uniqueCache[id] end
    if not C_Item.GetItemInfo(id) then
        C_Item.RequestLoadItemDataByID(id)
        pending = true
        return nil
    end
    local data = C_TooltipInfo and C_TooltipInfo.GetItemByID(id)
    local unique = false
    for _, line in ipairs(data and data.lines or {}) do
        local t = line.leftText
        if type(t) == "string" and ((ITEM_UNIQUE_EQUIPPABLE and t == ITEM_UNIQUE_EQUIPPABLE)
            or (ITEM_UNIQUE and t == ITEM_UNIQUE) or t:find("%(1%)$")) then
            unique = true
        end
    end
    uniqueCache[id] = unique
    return unique
end

-- Liste berechnen -----------------------------------------------------------------------------------
local function Build(data)
    local list, byID = {}, {}
    local function add(id, why, link)
        local e = byID[id]
        if not e then
            e = { id = id, count = 0, why = {}, link = link }
            byID[id] = e
            list[#list + 1] = e
        end
        e.count = e.count + 1
        e.why[#e.why + 1] = why
    end

    local equipped = {}
    for slot = 1, 17 do
        local p = Parts(GetInventoryItemLink("player", slot))
        if p then equipped[p[1]] = true end
    end

    -- 1. Verzauberungen (nur mit kaufbarer Schriftrolle)
    for _, group in ipairs(ORDER) do
        local ench = data.ench and data.ench[group]
        if ench and ench.item and ench.item > 0 and Tradeable(ench.item) then
            for _, slot in ipairs(SLOTS[group]) do
                local p = Parts(GetInventoryItemLink("player", slot))
                if p and p[2] ~= ench.id then
                    add(ench.item, L.SHOP_ENCHANT_FOR:format(SlotName(slot)))
                end
            end
        end
    end

    -- 2. Edelsteine: leere Sockel + Steine, die nicht zur Meta gehören
    local metaGems, isMeta = data.gems or {}, {}
    for _, g in ipairs(metaGems) do isMeta[g.id] = true end
    if metaGems[1] then
        local empty, wrong, worn = 0, 0, {}
        for slot = 1, 17 do
            local link = GetInventoryItemLink("player", slot)
            local p = Parts(link)
            if p then
                local filled = 0
                for i = 3, 6 do
                    if p[i] > 0 then
                        filled = filled + 1
                        worn[p[i]] = true
                        if not isMeta[p[i]] then wrong = wrong + 1 end
                    end
                end
                empty = empty + math.max(0, SocketCount(slot, link) - filled)
            end
        end
        local need = empty + wrong
        if need > 0 then
            local reason = {}
            if empty > 0 then reason[#reason + 1] = L.SHOP_GEM_EMPTY:format(empty) end
            if wrong > 0 then reason[#reason + 1] = L.SHOP_GEM_WRONG:format(wrong) end
            reason = table.concat(reason, ", ")
            -- einzigartige Meta-Steine, die du noch nicht trägst: je einer
            local filler
            for _, g in ipairs(metaGems) do
                local unique = IsUniqueGem(g.id)
                if unique == nil then break end -- Daten fehlen noch -> nächster Durchlauf
                if unique then
                    if need > 0 and not worn[g.id] and g.s >= 0.5 and Tradeable(g.id) then
                        add(g.id, reason)
                        need = need - 1
                    end
                elseif not filler and Tradeable(g.id) then
                    filler = g.id -- meistgetragener Stein ohne Limit für die übrigen Sockel
                end
            end
            if filler then
                for _ = 1, need do add(filler, reason) end
            end
        end
    end

    -- 3. Meta-Items, die du nicht trägst - nur handelbare, keine hergestellten
    local plan = ns.MetaPlan and ns.MetaPlan(data.gear or {}, ns:GetMode())
    local candidates = {}
    if plan then
        for group, picks in pairs(plan.rows) do
            for k, e in pairs(picks) do
                candidates[#candidates + 1] = { it = e.it, link = e.link, crafted = e.props and e.props.crafted,
                                                slot = SLOTS[group] and SLOTS[group][k] }
            end
        end
    end
    for k, it in ipairs((data.gear and data.gear.TRINKET) or {}) do
        if k > 2 then break end
        candidates[#candidates + 1] = { it = it, slot = SLOTS.TRINKET[k] }
    end
    for _, c in ipairs(candidates) do
        local id = c.it.id
        if not equipped[id] and not c.it.c and not c.crafted and not byID[id] and Tradeable(id) then
            add(id, L.SHOP_ITEM:format(c.slot and SlotName(c.slot) or ""), c.link)
        end
    end
    return list
end

-- Im Auktionshaus nach dem Namen suchen -------------------------------------------------------------
local function Search(id)
    local name = C_Item.GetItemInfo(id)
    local bar = AuctionHouseFrame and AuctionHouseFrame.SearchBar
    if not (name and bar and bar.SearchBox) then return end
    if AuctionHouseFrame.SetDisplayMode and AuctionHouseFrameDisplayMode then
        pcall(AuctionHouseFrame.SetDisplayMode, AuctionHouseFrame, AuctionHouseFrameDisplayMode.Buy)
    end
    bar.SearchBox:SetText(name)
    if bar.StartSearch then bar:StartSearch() end
end

-- Fenster ----------------------------------------------------------------------------------------------
local function CreateUI()
    local r, g, b = ns.ClassColor()
    frame = CreateFrame("Frame", "MetaCompassShoppingList", AuctionHouseFrame, "BackdropTemplate")
    ns.UseScale(frame, "scaleShop")
    frame:SetWidth(W)
    frame:SetPoint("TOPLEFT", AuctionHouseFrame, "TOPRIGHT", 4, -24)
    frame:SetFrameStrata("HIGH")
    frame:EnableMouse(true)
    frame:SetBackdrop({ bgFile = "Interface\\Buttons\\WHITE8X8", edgeFile = "Interface\\Buttons\\WHITE8X8", edgeSize = 1 })
    frame:SetBackdropColor(0.05, 0.05, 0.07, 0.94)
    frame:SetBackdropBorderColor(1, 1, 1, 0.08)

    local accent = frame:CreateTexture(nil, "ARTWORK")
    accent:SetPoint("TOPLEFT", 1, -1)
    accent:SetPoint("TOPRIGHT", -1, -1)
    accent:SetHeight(2)
    accent:SetColorTexture(r, g, b, 0.9)

    frame.title = frame:CreateFontString(nil, "OVERLAY", "GameFontNormal")
    frame.title:SetPoint("TOPLEFT", 10, -10)

    local function setMode(mode) return function()
        ns.db.mode = mode
        ns:Fire("DATA_CHANGED")
    end end
    frame.raid = ns.FlatButton(frame, L.RAID, 44, 18)
    frame.raid:SetPoint("TOPRIGHT", -8, -8)
    frame.raid:SetScript("OnClick", setMode("raid"))
    frame.mplus = ns.FlatButton(frame, L.MPLUS, 36, 18)
    frame.mplus:SetPoint("RIGHT", frame.raid, "LEFT", -1, 0)
    frame.mplus:SetScript("OnClick", setMode("mplus"))

    rows = {}
    for i = 1, MAX_ROWS do
        local f = CreateFrame("Button", nil, frame)
        f:SetSize(W - 16, ROW_H - 1)
        f:SetPoint("TOPLEFT", 8, -32 - (i - 1) * ROW_H)
        f.hl = f:CreateTexture(nil, "HIGHLIGHT")
        f.hl:SetAllPoints()
        f.hl:SetColorTexture(1, 1, 1, 0.06)
        f.icon = f:CreateTexture(nil, "ARTWORK")
        f.icon:SetSize(16, 16)
        f.icon:SetPoint("LEFT", 0, 0)
        f.icon:SetTexCoord(0.08, 0.92, 0.08, 0.92)
        f.count = f:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
        f.count:SetPoint("RIGHT", -2, 0)
        f.count:SetWidth(28)
        f.count:SetJustifyH("RIGHT")
        f.name = f:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
        f.name:SetPoint("LEFT", f.icon, "RIGHT", 5, 0)
        f.name:SetPoint("RIGHT", f.count, "LEFT", -4, 0)
        f.name:SetJustifyH("LEFT")
        f.name:SetWordWrap(false)
        f:SetScript("OnClick", function(self)
            if not self.entry then return end
            -- Shift-Klick wie gewohnt (Link in den Chat o. ä.), sonst im Auktionshaus suchen
            if IsShiftKeyDown() and HandleModifiedItemClick then
                local link = self.entry.link or select(2, C_Item.GetItemInfo(self.entry.id))
                if link and HandleModifiedItemClick(link) then return end
            end
            Search(self.entry.id)
        end)
        f:SetScript("OnEnter", function(self)
            local e = self.entry
            if not e then return end
            GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
            if e.link then GameTooltip:SetHyperlink(e.link) else GameTooltip:SetItemByID(e.id) end
            GameTooltip:AddLine(" ")
            for _, w in ipairs(e.why) do GameTooltip:AddLine(w, 1, 0.82, 0.2, true) end
            GameTooltip:AddLine(L.SHOP_CLICK, 0.26, 0.99, 0.01)
            GameTooltip:Show()
        end)
        f:SetScript("OnLeave", GameTooltip_Hide)
        rows[i] = f
    end

    frame.empty = frame:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    frame.empty:SetPoint("TOPLEFT", 10, -36)
    frame.empty:SetPoint("RIGHT", -10, 0)
    frame.empty:SetJustifyH("LEFT")

    frame.note = frame:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
    frame.note:SetPoint("RIGHT", -10, 0)
    frame.note:SetJustifyH("LEFT")
    frame.note:SetText(L.SHOP_NOTE)
end

local function Update()
    if not frame then return end
    if not (ns.db and ns.db.shopping and AuctionHouseFrame and AuctionHouseFrame:IsShown()) then
        frame:Hide()
        return
    end
    local mode = ns:GetMode()
    frame.mplus:SetActive(mode == "mplus")
    frame.raid:SetActive(mode == "raid")
    frame.title:SetText(L.SHOP_TITLE)

    local d = ns:GetTargetData(mode)
    local data = d and d.all
    if dirty or not cache then
        pending = false
        cache = data and Build(data) or {}
        dirty = false
        retries = pending and (retries + 1) or 0
    end
    local list = cache
    local n = math.min(#list, MAX_ROWS)
    for i, f in ipairs(rows) do
        local e = list[i]
        f.entry = e
        if e and i <= n then
            local name, _, quality = C_Item.GetItemInfo(e.id)
            local c = ITEM_QUALITY_COLORS[quality or 1]
            f.icon:SetTexture(C_Item.GetItemIconByID(e.id))
            f.name:SetText(name and ((c and c.hex or "|cffffffff") .. name .. "|r") or "…")
            f.count:SetText(e.count > 1 and (GREY .. e.count .. "x|r") or "")
            f:Show()
        else
            f:Hide()
        end
    end
    frame.empty:SetShown(n == 0)
    frame.empty:SetText(data and L.SHOP_EMPTY or L.NO_DATA)
    local y = -32 - math.max(n, 1) * ROW_H - 6
    frame.note:ClearAllPoints()
    frame.note:SetPoint("TOPLEFT", 10, y)
    frame.note:SetPoint("RIGHT", -10, 0)
    frame:SetHeight(-y + frame.note:GetStringHeight() + 10)
    frame:Show()
end

-- Events ------------------------------------------------------------------------------------------------
local ev = CreateFrame("Frame")
ev:RegisterEvent("AUCTION_HOUSE_SHOW")
ev:RegisterEvent("AUCTION_HOUSE_CLOSED")
ev:SetScript("OnEvent", function(_, event)
    if event == "AUCTION_HOUSE_SHOW" then
        if not frame and AuctionHouseFrame then CreateUI() end
        dirty, retries = true, 0
        C_Timer.After(0.3, Update) -- erst das Auktionshaus aufbauen lassen
    elseif frame then
        frame:Hide()
    end
end)

local function Refresh()
    dirty = true
    if frame and frame:IsShown() then Update() end
end
ns:On("GEAR_CHANGED", Refresh)
ns:On("DATA_CHANGED", Refresh)
ns:On("CONFIG_CHANGED", function()
    dirty = true
    if AuctionHouseFrame and AuctionHouseFrame:IsShown() then
        if not frame then CreateUI() end
        Update()
    end
end)
-- fehlende Itemdaten: höchstens alle 2 Sek. und nur ein paar Mal neu rechnen
ns:On("ITEMS_LOADED", function()
    if not (pending and frame and frame:IsShown()) or retryQueued or retries >= MAX_RETRIES then return end
    retryQueued = true
    C_Timer.After(2, function()
        retryQueued = false
        Refresh()
    end)
end)
