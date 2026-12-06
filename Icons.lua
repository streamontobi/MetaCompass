local _, ns = ...

-- Grüner Upgrade-Pfeil oben links auf Item-Icons (wie Pawn).
-- Taschen, Händler, Baganator (Ecken-Widget), Große Schatzkammer, Beute, Würfeln. Öffentlich: MetaCompass.ApplyIcon(button, itemLink) - z. B. für Stashwise.

ns.ARROW_UP = "Interface\\AddOns\\MetaCompass\\Media\\ArrowUp"
ns.ARROW_DOWN = "Interface\\AddOns\\MetaCompass\\Media\\ArrowDown"

local function Arrow(button)
    local t = button.MetaCompassArrow
    if not t then
        t = button:CreateTexture(nil, "OVERLAY", nil, 7)
        t:SetTexture(ns.ARROW_UP)
        t:SetSize(22, 22)
        t:SetPoint("TOPLEFT", -4, 4)
        button.MetaCompassArrow = t
    end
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

-- Baganator: Ecken-Widget (so zeigt Baganator auch den Pawn-Pfeil) ------------------------------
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
            t:SetSize(22, 22)
            return t
        end,
        { corner = "top_left", priority = 1 })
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
ns:On("CONFIG_CHANGED", Later)
ns:On("ADDON_LOADED", function(name)
    if name == "MetaCompass" then
        HookBags()
        if MerchantFrame_UpdateMerchantInfo then hooksecurefunc("MerchantFrame_UpdateMerchantInfo", UpdateMerchant) end
        if C_AddOns.IsAddOnLoaded("Baganator") then HookBaganator() end
    elseif name == "Baganator" then
        HookBaganator()
    elseif name == "Blizzard_WeeklyRewards" and WeeklyRewardsFrame then
        WeeklyRewardsFrame:HookScript("OnShow", function() C_Timer.After(0.2, function() pcall(UpdateVault) end) end)
    end
end)
