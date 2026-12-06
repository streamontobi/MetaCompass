local _, ns = ...
local L = ns.L

-- Tooltip: je Spec eine Zeile mit M+ und Raid, nur Pfeil + Prozent.
--   [Icon] Vergeltung        M+ ▲ +89,2 %   Raid ▲ +98,0 %
-- Mit Shift: Vergleichsitem und Werteänderung.

local UP = "|TInterface\\AddOns\\MetaCompass\\Media\\ArrowUp:16:16|t"
local DOWN = "|TInterface\\AddOns\\MetaCompass\\Media\\ArrowDown:16:16|t"
local GREEN, RED, WHITE, GREY = "|cff42fd02", "|cffff4a3a", "|cffffffff", "|cffa0a0a0"
local NAMES = { crit = "CRIT", haste = "HASTE", mastery = "MASTERY", vers = "VERS" }

local function Short(res)
    if not res then return GREY .. "–|r" end
    if res.state == "up" and res.effect then return UP .. GREEN .. (" %+.1f %% + %s"):format(res.pct, L.EFFECT) .. "|r"
    elseif res.state == "up" then return UP .. GREEN .. (" +%.1f %%"):format(res.pct) .. "|r"
    elseif res.state == "down" then return DOWN .. RED .. (" %.1f %%"):format(res.pct) .. "|r"
    elseif res.state == "same" then return WHITE .. ("±%.1f %%"):format(math.abs(res.pct)) .. "|r"
    elseif res.state == "empty" then return UP .. GREEN .. " " .. L.EMPTY_SLOT .. "|r"
    elseif res.state == "equipped" then return WHITE .. L.EQUIPPED .. "|r"
    end
    return GREY .. "–|r"
end

function ns.UnusableText(res)
    if res.why == "armor" and res.armorName then return L.WRONG_ARMOR:format(res.armorName) end
    return L["WHY_" .. (res.why or ""):upper()] or L.NOT_USABLE
end

local function SpecLine(tooltip, specID, link)
    local info = ns.classSpecs[specID]
    local mplus = ns.GetUpgrade(link, "mplus", specID)
    local raid = ns.GetUpgrade(link, "raid", specID)
    local left = "  " .. (info and info.icon and ("|T" .. info.icon .. ":14:14|t ") or "") .. WHITE .. (info and info.name or "") .. "|r"
    if not mplus and not raid then
        -- angehakter Spec ohne Daten: sichtbar machen statt stillschweigend weglassen
        local d = MetaCompassData and MetaCompassData.specs and MetaCompassData.specs[specID]
        if not d then tooltip:AddDoubleLine(left, GREY .. L.NO_SPEC_DATA .. "|r") end
        return nil
    end
    local any = mplus or raid
    local right
    if any.state == "unusable" then
        right = GREY .. ns.UnusableText(any) .. "|r"
    elseif any.state == "equipped" then
        right = WHITE .. L.EQUIPPED .. "|r"
    elseif any.setBreak then
        right = DOWN .. RED .. " " .. L.SET_BREAK .. "|r"
    else
        right = GREY .. L.MPLUS .. "|r " .. Short(mplus) .. "    " .. GREY .. L.RAID .. "|r " .. Short(raid)
    end
    tooltip:AddDoubleLine(left, right)
    return any
end

local function Details(tooltip, res)
    if not res.vs then return end
    if not IsShiftKeyDown() then
        tooltip:AddLine("  " .. GREY .. L.SHIFT_HINT .. "|r")
        return
    end
    local vs = res.vs .. (res.vs2 and (" + " .. res.vs2) or "") .. (res.vsScaled and " (½)" or "")
    tooltip:AddLine("  " .. GREY .. L.VERSUS .. "|r " .. vs, 1, 1, 1, true)
    local parts = {}
    if res.delta.primary ~= 0 then
        parts[#parts + 1] = (res.delta.primary > 0 and GREEN or RED) .. ("%+d %s"):format(res.delta.primary, L.PRIMARY) .. "|r"
    end
    for _, k in ipairs(ns.SEC) do
        local d = math.floor(res.delta[k] + 0.5)
        if d ~= 0 then parts[#parts + 1] = (d > 0 and GREEN or RED) .. ("%+d %s"):format(d, L[NAMES[k]]) .. "|r" end
    end
    if #parts > 0 then tooltip:AddLine("  " .. table.concat(parts, "  "), 1, 1, 1, true) end
end

-- Meta-Item: wie viele der Top-Spieler (aktiver Spec) dieses Item tragen -> Text oder nil
local function MetaText(link)
    local itemID = C_Item.GetItemInfoInstant(link)
    local d = itemID and MetaCompassData.specs and MetaCompassData.specs[ns.specID]
    if not d then return nil end
    local m = d.mplus and d.mplus.all and d.mplus.all.items and d.mplus.all.items[itemID]
    local rr = ns.PickRaid(d.raid)
    rr = rr and rr.all and rr.all.items and rr.all.items[itemID]
    if not (m or rr) then return nil end
    local parts = {}
    if m then parts[#parts + 1] = L.MPLUS .. " " .. GREEN .. ("%d %%"):format(m * 100 + 0.5) .. "|r" end
    if rr then parts[#parts + 1] = L.RAID .. " " .. GREEN .. ("%d %%"):format(rr * 100 + 0.5) .. "|r" end
    return "  " .. GREY .. L.META_ITEM:format(ns.TopN()) .. "|r " .. table.concat(parts, GREY .. "  ·  |r")
end

local function MetaLine(tooltip, link)
    local text = MetaText(link)
    if text then tooltip:AddLine(text) end
end

local function OnItemTooltip(tooltip)
    if not ns.db or not ns.db.tooltip or not ns.specID then return end
    if tooltip ~= GameTooltip and tooltip ~= ItemRefTooltip then return end -- keine Vergleichs-Tooltips
    local _, link = TooltipUtil.GetDisplayedItem(tooltip)
    if not link then return end
    local equipLoc = select(4, C_Item.GetItemInfoInstant(link))
    if not equipLoc or equipLoc == "" or equipLoc == "INVTYPE_NON_EQUIP_IGNORE" or equipLoc == "INVTYPE_BAG" then return end

    ns:GetWeights("mplus") -- lädt bei Bedarf Gewichte und Spec-Liste
    -- aktiver Spec zuerst, dann die in den Optionen gewählten
    local specs = { ns.specID }
    for id in pairs(ns.classSpecs) do
        if id ~= ns.specID and ns.db.tooltipSpecs["s" .. id] then specs[#specs + 1] = id end
    end

    local r, g, b = ns.ClassColor()
    local header = ("|cff%02x%02x%02xMetaCompass|r"):format(r * 255, g * 255, b * 255)

    -- Schmuckstücke: nicht bewertet, nur der Hinweis und wie viele der Top-Spieler es tragen
    local probe = ns.GetUpgrade(link, "mplus") or ns.GetUpgrade(link, "raid")
    if probe and probe.state == "trinket" then
        -- Schmuckstücke werden nicht bewertet: nur zeigen, wie viele der Top-Spieler es tragen
        local text = MetaText(link)
        if text then
            tooltip:AddLine(" ")
            tooltip:AddLine(header)
            tooltip:AddLine(text)
        end
        return
    end

    local first, wrote = nil, false
    for i, id in ipairs(specs) do
        if not wrote then
            -- Überschrift erst, wenn es auch etwas anzuzeigen gibt
            local probe = ns.GetUpgrade(link, "mplus", id) or ns.GetUpgrade(link, "raid", id)
                or (i > 1 and not (MetaCompassData.specs or {})[id])
            if probe then
                tooltip:AddLine(" ")
                tooltip:AddLine(header)
                wrote = true
            end
        end
        local res = wrote and SpecLine(tooltip, id, link)
        if i == 1 then first = res end
    end
    if not wrote then
        if not ns:GetSpecData() then tooltip:AddLine(header .. " " .. GREY .. L.NO_DATA .. "|r") end
        return
    end
    MetaLine(tooltip, link)
    if first and first.state ~= "equipped" and first.state ~= "unusable" then Details(tooltip, first) end
end

if TooltipDataProcessor and Enum.TooltipDataType then
    TooltipDataProcessor.AddTooltipPostCall(Enum.TooltipDataType.Item, OnItemTooltip)
end

-- Tooltip bei Shift neu aufbauen, damit die Details sofort erscheinen
local f = CreateFrame("Frame")
f:RegisterEvent("MODIFIER_STATE_CHANGED")
f:SetScript("OnEvent", function(_, key)
    if (key == "LSHIFT" or key == "RSHIFT") and GameTooltip:IsShown() and GameTooltip.RefreshData then
        local _, link = TooltipUtil.GetDisplayedItem(GameTooltip)
        if link then GameTooltip:RefreshData() end
    end
end)
