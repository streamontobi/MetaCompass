local _, ns = ...

-- Grüner Upgrade-Pfeil unten links auf Item-Icons (wie Baganator).
-- Taschen: Blizzard, Baganator (Ecken-Widget), ElvUI, EllesmereUI Bags, Bagnon/Combuctor/Bagnonium, AdiBags und - über eine allgemeine
-- Erkennung - alle Taschen-Addons, deren Item-Buttons Taschen- und Platznummer kennen (BetterBags, ArkInventory,
-- LiteBag, Inventorian, Sorted ...). Dazu Händler, Große Schatzkammer, Beute, Würfeln.
-- Öffentlich: MetaCompass.ApplyIcon(button, itemLink) - z. B. für Stashwise.

ns.ARROW_UP = "Interface\\AddOns\\MetaCompass\\Media\\ArrowUp"
ns.ARROW_DOWN = "Interface\\AddOns\\MetaCompass\\Media\\ArrowDown"

-- Das Item-Bild eines Buttons (manche Taschen-Addons haben einen größeren Button als das Bild)
local function IconOf(b)
    local i = b.icon or b.Icon or b.IconTexture
    if not i and b.GetName and b:GetName() then i = _G[b:GetName() .. "IconTexture"] end
    if type(i) == "table" and i.GetObjectType and i:GetObjectType() == "Texture" then return i end
end

-- Ecke für den Pfeil: Standard unten links (wie Baganator). Liegt dort schon ein Text (Itemstufe, Anzahl, BoE ...),
-- nimmt er die nächste freie Ecke: oben links, oben rechts, unten rechts.
local CORNERS = { "BOTTOMLEFT", "TOPLEFT", "TOPRIGHT", "BOTTOMRIGHT" }

-- sichtbarer Textkasten eines FontStrings (nicht der ganze Anker-Bereich)
local function TextBox(fs)
    local l, b, w, h = fs:GetRect()
    if not l then return end
    local sw, sh = math.min(w, fs:GetStringWidth() or w), math.min(h, fs:GetStringHeight() or h)
    local jh, jv = fs:GetJustifyH(), fs:GetJustifyV()
    if jh == "RIGHT" then l = l + w - sw elseif jh ~= "LEFT" then l = l + (w - sw) / 2 end
    if jv == "TOP" then b = b + h - sh elseif jv ~= "BOTTOM" then b = b + (h - sh) / 2 end
    return l, b, l + sw, b + sh
end

local function CollectTexts(list, skip, ...)
    for i = 1, select("#", ...) do
        local r = select(i, ...)
        if r and r ~= skip and r.GetObjectType then
            if r:GetObjectType() == "FontString" then
                local txt = r:IsVisible() and r:GetText()
                if txt and txt ~= "" then list[#list + 1] = r end
            elseif r.GetRegions then
                CollectTexts(list, skip, r:GetRegions())
            end
        end
    end
end

local function FreeCorner(button, anchor, size, skip)
    local l, b, w, h = anchor:GetRect()
    if not l then return CORNERS[1] end
    local texts = {}
    CollectTexts(texts, skip, button:GetRegions())
    CollectTexts(texts, skip, button:GetChildren())
    for _, corner in ipairs(CORNERS) do
        local cl = corner:find("LEFT") and l or (l + w - size)
        local cb = corner:find("BOTTOM") and b or (b + h - size)
        local free = true
        for _, fs in ipairs(texts) do
            local tl, tb, tr, tt = TextBox(fs)
            if tl and tl < cl + size and tr > cl and tb < cb + size and tt > cb then free = false break end
        end
        if free then return corner end
    end
    return CORNERS[1]
end

local function PlaceArrow(holder, t, button, anchor)
    local size = math.max(14, math.floor((anchor:GetHeight() or 37) * 0.48 + 0.5))
    local ok, corner = pcall(FreeCorner, button, anchor, size, holder)
    corner = ok and corner or CORNERS[1]
    if holder.corner == corner and holder.size == size then return end
    holder.corner, holder.size = corner, size
    t:SetSize(size, size)
    t:ClearAllPoints()
    t:SetPoint(corner, holder, corner, corner:find("LEFT") and 1 or -1, corner:find("BOTTOM") and 1 or -1)
end

-- Texte anderer Addons kommen oft erst kurz nach uns: im nächsten Frame die Ecke noch einmal prüfen
local recheck, recheckPending = {}, false
local function Recheck(holder, t, button, anchor)
    recheck[t] = { holder, button, anchor }
    if recheckPending then return end
    recheckPending = true
    C_Timer.After(0, function()
        recheckPending = false
        local list = recheck
        recheck = {}
        for tex, a in pairs(list) do
            if tex:IsShown() then pcall(PlaceArrow, a[1], tex, a[2], a[3]) end
        end
    end)
end

local function Arrow(button)
    local t = button.MetaCompassArrow
    local anchor = IconOf(button) or button
    if not t then
        local holder = CreateFrame("Frame", nil, button)
        holder:SetAllPoints(anchor)
        holder:SetFrameLevel(button:GetFrameLevel() + 6)
        t = holder:CreateTexture(nil, "OVERLAY", nil, 7)
        t:SetTexture(ns.ARROW_UP)
        button.MetaCompassHolder, button.MetaCompassArrow = holder, t
    end
    local holder = button.MetaCompassHolder
    PlaceArrow(holder, t, button, anchor)
    Recheck(holder, t, button, anchor)
    return t
end

local function IsUpgrade(link)
    if not link or not (ns.db and ns.db.icons) then return false end
    local res = ns.GetUpgrade(link)
    return res and (res.state == "up" or res.state == "empty") or false
end
ns.IsUpgrade = IsUpgrade

function ns.ApplyIcon(button, link)
    if not button then return end
    if IsUpgrade(link) then
        Arrow(button):Show()
    elseif button.MetaCompassArrow then
        button.MetaCompassArrow:Hide()
    end
end

-- Standard-Taschen ---------------------------------------------------------------------------
local function BagButtonLink(btn)
    local bag, slot = btn.GetBagID and btn:GetBagID(), btn:GetID()
    return bag and slot and C_Container.GetContainerItemLink(bag, slot)
end

local bagFrames = {}

local function UpdateBagFrame(frame)
    if not frame:IsShown() or not frame.EnumerateValidItems then return end
    for _, btn in frame:EnumerateValidItems() do
        ns.ApplyIcon(btn, BagButtonLink(btn))
    end
end

local function HookBags()
    -- 1) jeder Taschen-Button, der sein Upgrade-Symbol aktualisiert (greift auch für später erzeugte Buttons)
    if ContainerFrameItemButtonMixin and ContainerFrameItemButtonMixin.UpdateItemUpgradeIcon then
        hooksecurefunc(ContainerFrameItemButtonMixin, "UpdateItemUpgradeIcon", function(btn)
            ns.ApplyIcon(btn, BagButtonLink(btn))
        end)
    end
    -- 2) komplette Taschenfenster beim Aktualisieren
    local list = { ContainerFrameCombinedBags }
    for i = 1, (NUM_CONTAINER_FRAMES or 13) do list[#list + 1] = _G["ContainerFrame" .. i] end
    for _, fr in ipairs(list) do
        if fr and fr.UpdateItems and not bagFrames[fr] then
            bagFrames[fr] = true
            hooksecurefunc(fr, "UpdateItems", UpdateBagFrame)
            fr:HookScript("OnShow", UpdateBagFrame)
        end
    end
end

-- Fremde Taschen-Addons ------------------------------------------------------------------------
-- Gemeinsame Hilfe: Taschen- und Platznummer eines beliebigen Item-Buttons herausfinden.
local function Num(v) return type(v) == "number" and v or nil end
local function Call(btn, name)
    local f = btn[name]
    if type(f) ~= "function" then return nil end
    local ok, v = pcall(f, btn)
    return ok and Num(v) or nil
end

local function SlotOf(btn)
    local bag = Call(btn, "GetBagID") or Num(btn.bagID) or Num(btn.bagId) or Num(btn.bag)
    if bag == nil then
        local parent = btn.GetParent and btn:GetParent()
        bag = parent and (Num(parent.bagID) or Call(parent, "GetBagID"))
    end
    local slot = Num(btn.slotID) or Num(btn.slotId) or Num(btn.slot) or Call(btn, "GetSlotID") or Call(btn, "GetID")
    if bag and slot and slot > 0 then return bag, slot end
end

local function LinkOf(btn)
    local bag, slot = SlotOf(btn)
    if bag then return C_Container.GetContainerItemLink(bag, slot), true end
end

-- Buttons fremder Taschen merken (schwach), damit sie bei neuen Zielwerten mit aktualisiert werden
local foreign = setmetatable({}, { __mode = "k" })
local function MarkForeign(btn, link)
    foreign[btn] = link or false
    ns.ApplyIcon(btn, link)
end

-- 1) ElvUI: B:UpdateSlot(frame, bagID, slotID)
local function HookElvUI()
    if ns.hookedElvUI or not ElvUI then return end
    local E = unpack(ElvUI)
    local B = E and E.GetModule and E:GetModule("Bags", true)
    if not (B and B.UpdateSlot) then return end
    ns.hookedElvUI = true
    hooksecurefunc(B, "UpdateSlot", function(_, frame, bagID, slotID)
        local bag = frame and frame.Bags and frame.Bags[bagID]
        local btn = bag and bag[slotID]
        if btn then MarkForeign(btn, C_Container.GetContainerItemLink(bagID, slotID)) end
    end)
end

-- 2) Bagnon, Combuctor, Bagnonium (gemeinsamer Kern von Jaliborc): Item-Klasse mit :Update()
local function HookJaliborc()
    for _, name in ipairs({ "Bagnon", "Combuctor", "Bagnonium" }) do
        local A = _G[name]
        local cls = A and (A.Item or A.ItemSlot)
        if cls and type(cls.Update) == "function" and not (ns.hookedItemClass and ns.hookedItemClass[cls]) then
            ns.hookedItemClass = ns.hookedItemClass or {}
            ns.hookedItemClass[cls] = true
            hooksecurefunc(cls, "Update", function(btn)
                local info = btn.info
                local link = info and (info.hyperlink or info.link)
                if not link then link = LinkOf(btn) end
                MarkForeign(btn, link)
            end)
        end
    end
end

-- 3) AdiBags: schickt bei jedem Button-Update die Nachricht "AdiBags_UpdateButton"
local function HookAdiBags()
    if ns.hookedAdi or not C_AddOns.IsAddOnLoaded("AdiBags") then return end
    local AceEvent = LibStub and LibStub("AceEvent-3.0", true)
    if not AceEvent then return end
    ns.hookedAdi = true
    local listener = {}
    AceEvent:Embed(listener)
    listener:RegisterMessage("AdiBags_UpdateButton", function(_, btn)
        if not btn then return end
        local link = btn.itemLink
        if not link and btn.bag and btn.slot then link = C_Container.GetContainerItemLink(btn.bag, btn.slot) end
        MarkForeign(btn, link)
    end)
end

-- 4) Allgemein: fast jedes Taschen-Addon setzt das Item-Bild über SetItemButtonTexture.
--    Kennt der Button seine Tasche und seinen Platz, bekommt er den Pfeil (BetterBags, ArkInventory, EllesmereUI ...).
local function HookGeneric()
    if ns.hookedGeneric or not SetItemButtonTexture then return end
    ns.hookedGeneric = true
    hooksecurefunc("SetItemButtonTexture", function(btn, texture)
        if not btn or bagFrames[btn:GetParent() or false] then return end -- Blizzard-Taschen laufen schon oben
        if not texture then
            if btn.MetaCompassArrow then btn.MetaCompassArrow:Hide() end
            return
        end
        local link, known = LinkOf(btn)
        if known then MarkForeign(btn, link) end
    end)
end

-- 5) Allgemein: SetItemButtonQuality bekommt meist den Item-Link direkt mit (BetterBags u. a.)
local function HookQuality()
    if ns.hookedQuality or not SetItemButtonQuality then return end
    ns.hookedQuality = true
    hooksecurefunc("SetItemButtonQuality", function(btn, _, itemIDOrLink)
        if not btn or type(btn) ~= "table" or not btn.GetParent then return end
        if bagFrames[btn:GetParent() or false] then return end
        if type(itemIDOrLink) == "string" and itemIDOrLink:find("item:", 1, true) then
            MarkForeign(btn, itemIDOrLink)
        elseif not itemIDOrLink and btn.MetaCompassArrow then
            btn.MetaCompassArrow:Hide()
        end
    end)
end

-- 6) EllesmereUI Bags (Standalone und Komplettpaket): offizielle Schnittstelle EUI_Bags.RegisterItemOverlayIcon.
--    Deren Buttons sind gesichert: nichts am Button speichern, Pfeil auf btn._textOverlay, Zustand in eigener Tabelle.
local euiArrows = setmetatable({}, { __mode = "k" })
local function HookEllesmere()
    local B = _G.EUI_Bags
    if ns.hookedEUI or not (type(B) == "table" and B.RegisterItemOverlayIcon) then return end
    ns.hookedEUI = true
    B.RegisterItemOverlayIcon("MetaCompass", function(btn, data)
        local t = euiArrows[btn]
        local link = data and data.itemLink
        if link and IsUpgrade(link) then
            if not t then
                -- eigene Ebene über dem Text-Overlay; Zustand nur in unserer Tabelle
                local base = btn._textOverlay or btn
                local holder = CreateFrame("Frame", nil, base)
                holder:SetAllPoints(btn)
                holder:SetFrameLevel(base:GetFrameLevel() + 2)
                t = holder:CreateTexture(nil, "OVERLAY", nil, 7)
                t:SetTexture(ns.ARROW_UP)
                euiArrows[btn] = t
            end
            local holder = t:GetParent()
            PlaceArrow(holder, t, btn, btn)
            Recheck(holder, t, btn, btn)
            t:Show()
        elseif t then
            t:Hide()
        end
    end)
end

local function RefreshEllesmere()
    local B = _G.EUI_Bags
    if ns.hookedEUI and B and B.IsVisible and B:IsVisible() and B.RefreshInventory then B:RefreshInventory() end
end

local function HookBagAddons()
    for _, fn in ipairs({ HookElvUI, HookJaliborc, HookAdiBags, HookEllesmere, HookGeneric, HookQuality }) do
        local ok, err = pcall(fn)
        if not ok then geterrorhandler()("MetaCompass: Taschen-Anbindung: " .. tostring(err)) end
    end
end

local function UpdateForeign()
    for btn, last in pairs(foreign) do
        if btn:IsVisible() then
            local info = btn.info -- Bagnon: zeigt evtl. einen anderen Charakter -> dessen Link nehmen
            local link = (type(info) == "table" and info.hyperlink) or LinkOf(btn) or last or nil
            if link or btn.MetaCompassArrow then ns.ApplyIcon(btn, link) end
        end
    end
end

-- Händler ---------------------------------------------------------------------------------------
local function UpdateMerchant()
    if not MerchantFrame or not MerchantFrame:IsShown() or MerchantFrame.selectedTab ~= 1 then return end
    local perPage = MERCHANT_ITEMS_PER_PAGE or 10
    for i = 1, perPage do
        local btn = _G["MerchantItem" .. i .. "ItemButton"]
        if btn then
            ns.ApplyIcon(btn, GetMerchantItemLink(((MerchantFrame.page or 1) - 1) * perPage + i))
        end
    end
end

-- Baganator: Ecken-Widget, Standard unten links (Ecke in Baganators Icon-Einstellungen änderbar) --------
local function HookBaganator()
    local api = Baganator and Baganator.API
    if ns.baganator or not (api and api.RegisterCornerWidget) then return end
    local ok, err = pcall(api.RegisterCornerWidget, "MetaCompass", "metacompass_upgrade",
        function(_, details)  -- onUpdate: true = Pfeil zeigen
            local link = details and details.itemLink
            if not link or not IsUpgrade(link) then return false end
            return true
        end,
        function(itemButton)  -- onInit: der Pfeil selbst
            local t = itemButton:CreateTexture(nil, "OVERLAY")
            t:SetTexture(ns.ARROW_UP)
            -- gleiche Größe wie in allen anderen Taschen (knapp die Hälfte des Icons)
            local size = math.max(14, math.floor((itemButton:GetHeight() or 37) * 0.48 + 0.5))
            t:SetSize(size, size)
            return t
        end,
        { corner = "bottom_left", priority = 1 })
    if ok then
        ns.baganator = api
    else
        geterrorhandler()("MetaCompass: Baganator-Anbindung fehlgeschlagen: " .. tostring(err))
    end
end

-- Pfeil auf Item-Buttons außerhalb der Taschen
local function Mark(button, link)
    ns.ApplyIcon(button, link)
end

-- Große Schatzkammer --------------------------------------------------------------------------------------
local function UpdateVault()
    local f = WeeklyRewardsFrame
    if not (f and f:IsShown() and f.Activities) then return end
    for _, act in pairs(f.Activities) do
        local item = act.ItemFrame
        local dbid = item and item.displayedItemDBID
        if dbid and C_WeeklyRewards.GetItemHyperlink then
            Mark(item, C_WeeklyRewards.GetItemHyperlink(dbid))
        end
    end
end

-- Beute-Fenster ---------------------------------------------------------------------------------------------
local function UpdateLoot()
    if not (LootFrame and LootFrame:IsShown() and LootFrame.ScrollBox) then return end
    LootFrame.ScrollBox:ForEachFrame(function(frame)
        local slot = frame.GetSlotIndex and frame:GetSlotIndex()
        local btn = frame.Item or frame
        if slot then Mark(btn, GetLootSlotLink(slot)) end
    end)
end

-- Würfel-Fenster (Bedarf/Gier) ------------------------------------------------------------------------------
local function UpdateRolls()
    for i = 1, (NUM_GROUP_LOOT_FRAMES or 4) do
        local f = _G["GroupLootFrame" .. i]
        if f and f:IsShown() and f.rollID then
            Mark(f.IconFrame or f, GetLootRollItemLink(f.rollID))
        end
    end
end

local function SafeAll()
    for _, fn in ipairs({ UpdateVault, UpdateLoot, UpdateRolls }) do pcall(fn) end
end

local function RefreshAll()
    for fr in pairs(bagFrames) do UpdateBagFrame(fr) end
    pcall(UpdateForeign)
    UpdateMerchant()
    SafeAll()
    if ns.baganator and ns.baganator.RequestItemButtonsRefresh then
        local reason = Baganator.Constants and Baganator.Constants.RefreshReason
        pcall(ns.baganator.RequestItemButtonsRefresh, reason and { reason.ItemWidgets } or nil)
    end
end

local pending
local function Later()
    if pending then return end
    pending = true
    C_Timer.After(0.2, function() pending = false; RefreshAll() end)
end

local ev = CreateFrame("Frame")
for _, e in ipairs({ "BAG_UPDATE_DELAYED", "LOOT_OPENED", "LOOT_SLOT_CHANGED", "START_LOOT_ROLL",
                     "WEEKLY_REWARDS_UPDATE", "WEEKLY_REWARDS_ITEM_CHANGED" }) do
    pcall(ev.RegisterEvent, ev, e)
end
ev:SetScript("OnEvent", Later)

ns:On("SCORES_CHANGED", Later)
-- EllesmereUI zeichnet bei Taschen-Updates selbst neu; nur bei neuen Zielwerten/Optionen anstoßen
ns:On("SCORES_CHANGED", function() C_Timer.After(0.2, function() pcall(RefreshEllesmere) end) end)
ns:On("CONFIG_CHANGED", function() C_Timer.After(0.2, function() pcall(RefreshEllesmere) end) end)
ns:On("ITEMS_LOADED", function() pcall(RefreshEllesmere) end)
local login = CreateFrame("Frame")
login:RegisterEvent("PLAYER_LOGIN")
login:SetScript("OnEvent", function() HookBagAddons(); Later() end)
ns:On("CONFIG_CHANGED", Later)
ns:On("ADDON_LOADED", function(name)
    if name == "MetaCompass" then
        HookBags()
        if MerchantFrame_UpdateMerchantInfo then hooksecurefunc("MerchantFrame_UpdateMerchantInfo", UpdateMerchant) end
        if C_AddOns.IsAddOnLoaded("Baganator") then HookBaganator() end
        HookBagAddons()
    elseif name == "Baganator" then
        HookBaganator()
    elseif name == "ElvUI" or name == "Bagnon" or name == "Combuctor" or name == "Bagnonium" or name == "AdiBags"
        or name == "EUIStandaloneBags" or name == "EllesmereUIBags" or name == "EllesmereUI" then
        HookBagAddons()
    elseif name == "Blizzard_WeeklyRewards" and WeeklyRewardsFrame then
        WeeklyRewardsFrame:HookScript("OnShow", function() C_Timer.After(0.2, function() pcall(UpdateVault) end) end)
    end
end)
