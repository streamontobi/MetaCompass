local _, ns = ...
local L = ns.L

-- Eigene Optionsseite (Optionen -> AddOns -> MetaCompass)

local page
local ShowPreview -- weiter unten definiert, aber schon vom Regler gebraucht

local function Header(parent, text, y)
    local fs = parent:CreateFontString(nil, "OVERLAY", "GameFontNormal")
    fs:SetPoint("TOPLEFT", 16, y)
    fs:SetText(text)
    local line = parent:CreateTexture(nil, "ARTWORK")
    line:SetPoint("TOPLEFT", fs, "BOTTOMLEFT", 0, -4)
    line:SetSize(560, 1)
    line:SetColorTexture(1, 1, 1, 0.12)
    return fs
end

local function Label(parent, text, y)
    local fs = parent:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
    fs:SetPoint("TOPLEFT", 24, y)
    fs:SetText(text)
    return fs
end

local function Checkbox(parent, key, text, y)
    local cb = CreateFrame("CheckButton", nil, parent, "UICheckButtonTemplate")
    cb:SetPoint("TOPLEFT", 18, y)
    local label = cb.Text or cb.text
    if label then
        label:SetFontObject("GameFontHighlight")
        label:SetText(text)
    end
    cb:SetScript("OnShow", function(self) self:SetChecked(ns.db[key]) end)
    cb:SetScript("OnClick", function(self)
        ns.db[key] = self:GetChecked() and true or false
        ns:Fire("CONFIG_CHANGED")
    end)
    return cb
end

-- Dropdown mit einer Auswahl aus festen Werten
local function Choice(parent, key, options, y, event)
    local dd = CreateFrame("DropdownButton", nil, parent, "WowStyle1DropdownTemplate")
    dd:SetPoint("TOPLEFT", 260, y + 4)
    dd:SetWidth(280)
    dd:SetupMenu(function(_, root)
        for _, o in ipairs(options) do
            root:CreateRadio(o[2], function() return ns.db[key] == o[1] end, function()
                ns.db[key] = o[1]
                ns:Fire(event or "CONFIG_CHANGED")
            end)
        end
    end)
    return dd
end

-- Schieberegler für die Fenstergröße: 60 % bis 160 %, Standard 100 % (= ursprüngliche Größe)
local SCALE_MIN, SCALE_MAX, SCALE_STEP = 0.6, 1.6, 0.05
local function ScaleSlider(parent, key, text, y)
    Label(parent, text, y)
    local s = CreateFrame("Slider", nil, parent, "MinimalSliderWithSteppersTemplate")
    s:SetPoint("TOPLEFT", 260, y + 4)
    s:SetWidth(240)
    local fmt = {}
    if MinimalSliderWithSteppersMixin and MinimalSliderWithSteppersMixin.Label then
        fmt[MinimalSliderWithSteppersMixin.Label.Right] = function(v) return ("%d %%"):format(v * 100 + 0.5) end
    end
    local steps = math.floor((SCALE_MAX - SCALE_MIN) / SCALE_STEP + 0.5)
    s:Init(ns.db[key] or 1, SCALE_MIN, SCALE_MAX, steps, fmt)
    s:RegisterCallback(MinimalSliderWithSteppersMixin.Event.OnValueChanged, function(_, v)
        v = math.floor(v / SCALE_STEP + 0.5) * SCALE_STEP
        if math.abs((ns.db[key] or 1) - v) < 0.001 then return end
        ns.db[key] = v
        ns:Fire("SCALE_CHANGED")
        ShowPreview(key)
    end, s)
    s.key = key
    s.Refresh = function() s:SetValue(ns.db[key] or 1) end
    -- aktueller Wert direkt vom Regler; übernimmt ihn, falls der Callback nicht kam
    s.Sync = function()
        local inner = s.Slider or s
        local v = inner.GetValue and inner:GetValue()
        if not v then return end
        v = math.floor(v / SCALE_STEP + 0.5) * SCALE_STEP
        if math.abs((ns.db[key] or 1) - v) >= 0.001 then
            ns.db[key] = v
            ns:Fire("SCALE_CHANGED")
        end
    end
    return s
end

-- Vorschau der Fenstergröße ----------------------------------------------------------------------
-- Beim Zeigen auf einen Regler erscheint daneben ein Beispiel des Fensters in der gewählten Größe
-- (gleiche Breite, Schrift und Optik wie das echte Fenster, mit Beispielwerten).
local preview, mocks = nil, {}

-- Fenster, an dem das echte Panel hängt (dessen eigene Größe wirkt mit)
local PARENT = {
    scaleStat = function() return PaperDollFrame end,
    scaleTalent = function() return PlayerSpellsFrame or ClassTalentFrame end,
    scaleShop = function() return AuctionHouseFrame end,
    scaleSimc = function() return UIParent end,
}

local function MockFrame(w, h, title)
    local r, g, b = ns.ClassColor()
    local f = CreateFrame("Frame", nil, preview, "BackdropTemplate")
    f:SetSize(w, h)
    f:SetPoint("TOPLEFT")
    f:SetBackdrop({ bgFile = "Interface\\Buttons\\WHITE8X8", edgeFile = "Interface\\Buttons\\WHITE8X8", edgeSize = 1 })
    f:SetBackdropColor(0.05, 0.05, 0.07, 0.94)
    f:SetBackdropBorderColor(1, 1, 1, 0.08)
    local accent = f:CreateTexture(nil, "ARTWORK")
    accent:SetPoint("TOPLEFT", 1, -1)
    accent:SetPoint("TOPRIGHT", -1, -1)
    accent:SetHeight(2)
    accent:SetColorTexture(r, g, b, 0.9)
    if title then
        local t = f:CreateFontString(nil, "OVERLAY", "GameFontNormal")
        t:SetPoint("TOPLEFT", 10, -10)
        t:SetText(title)
    end
    return f
end

local function Text(f, font, text, x, y, justify, w)
    local fs = f:CreateFontString(nil, "OVERLAY", font)
    fs:SetPoint("TOPLEFT", x, y)
    if w then fs:SetWidth(w) end
    fs:SetJustifyH(justify or "LEFT")
    fs:SetText(text)
    return fs
end

local function Bar(f, x, y, w, frac, red)
    local bg = f:CreateTexture(nil, "ARTWORK")
    bg:SetPoint("TOPLEFT", x, y)
    bg:SetSize(w, 3)
    bg:SetColorTexture(1, 1, 1, 0.08)
    local fg = f:CreateTexture(nil, "OVERLAY")
    fg:SetPoint("TOPLEFT", x, y)
    fg:SetSize(math.max(1, w * frac), 3)
    if red then fg:SetColorTexture(0.9, 0.25, 0.2) else fg:SetColorTexture(0.26, 0.85, 0.3) end
end

local BUILD = {
    scaleStat = function()
        local f = MockFrame(280, 168)
        local t1 = ns.FlatButton(f, L.STAT_TARGETS, 72, 18); t1:SetPoint("TOPLEFT", 8, -8); t1:SetActive(true)
        local t2 = ns.FlatButton(f, L.GEAR, 72, 18); t2:SetPoint("LEFT", t1, "RIGHT", 1, 0); t2:SetActive(false)
        local raid = ns.FlatButton(f, L.RAID, 44, 18); raid:SetPoint("TOPRIGHT", -8, -8); raid:SetActive(true)
        local mp = ns.FlatButton(f, L.MPLUS, 36, 18); mp:SetPoint("RIGHT", raid, "LEFT", -1, 0); mp:SetActive(false)
        Text(f, "GameFontDisableSmall", L.CURRENT, 150, -36, "RIGHT", 50)
        Text(f, "GameFontDisableSmall", L.TARGET_TOP50:format(ns.TopN and ns.TopN() or 100), 196, -36, "RIGHT", 76)
        local rows = {
            { L.PRIMARY, "1.043", "2.633", 0.40 }, { STAT_CRITICAL_STRIKE or "Crit", "460", "865", 0.53 },
            { STAT_HASTE or "Haste", "374", "1.002", 0.37 }, { STAT_MASTERY or "Mastery", "204", "1.179", 0.17 },
            { STAT_VERSATILITY or "Versatility", "146", "121", 1 },
        }
        for i, row in ipairs(rows) do
            local y = -50 - (i - 1) * 20
            Text(f, "GameFontHighlightSmall", row[1], 10, y)
            Text(f, "GameFontHighlightSmall", (row[4] < 1 and "|cffff5050" or "|cff42fd02") .. row[2] .. "|r", 150, y, "RIGHT", 50)
            Text(f, "GameFontHighlightSmall", row[3], 196, y, "RIGHT", 76)
            Bar(f, 10, y - 13, 110, row[4], row[4] < 1)
        end
        Text(f, "GameFontNormal", L.FULFILLMENT .. "  |cffff505036.1 %|r", 10, -154)
        return f
    end,
    scaleTalent = function()
        local f = MockFrame(232, 150, L.META_BUILDS)
        for i, share in ipairs({ "62 %", "31 %" }) do
            local y = -34 - (i - 1) * 54
            Text(f, "GameFontHighlight", L.BUILD_N:format(i), 10, y)
            Text(f, "GameFontDisableSmall", share, 160, y, "RIGHT", 62)
            local x = 10
            for _, label in ipairs({ L.IMPORT, L.COMPARE, L.COPY }) do
                local b = ns.FlatButton(f, label, 68, 18)
                b:SetPoint("TOPLEFT", x, y - 20)
                b:SetActive(false)
                x = x + 71
            end
        end
        return f
    end,
    scaleShop = function()
        local f = MockFrame(250, 112, L.SHOP_TITLE)
        local rows = {
            { "Interface\\Icons\\INV_Misc_Gem_01", "|cff0070dd" .. (L.GEMS or "Gems") .. "|r", "2x" },
            { "Interface\\Icons\\INV_Scroll_05", "|cff1eff00" .. (L.META_ENCHANT or "Enchant") .. "|r", "" },
            { "Interface\\Icons\\INV_Misc_Gem_02", "|cff0070dd" .. (L.GEMS or "Gems") .. "|r", "" },
        }
        for i, row in ipairs(rows) do
            local y = -34 - (i - 1) * 20
            local ic = f:CreateTexture(nil, "ARTWORK")
            ic:SetSize(16, 16)
            ic:SetPoint("TOPLEFT", 8, y)
            ic:SetTexture(row[1])
            ic:SetTexCoord(0.08, 0.92, 0.08, 0.92)
            Text(f, "GameFontHighlightSmall", row[2], 29, y - 2)
            Text(f, "GameFontHighlightSmall", "|cffa0a0a0" .. row[3] .. "|r", 200, y - 2, "RIGHT", 40)
        end
        Text(f, "GameFontDisableSmall", L.SHOP_NOTE, 10, -98, "LEFT", 230)
        return f
    end,
    scaleSimc = function()
        local f = MockFrame(600, 460, L.SIMC_TITLE)
        local x = 12
        for _, label in ipairs({ L.SIMC_BAGS, L.SIMC_VAULT, L.SIMC_OFFSPEC }) do
            local cb = f:CreateTexture(nil, "ARTWORK")
            cb:SetSize(24, 24)
            cb:SetPoint("TOPLEFT", x, -30)
            cb:SetTexture("Interface\\Buttons\\UI-CheckBox-Up")
            local mark = f:CreateTexture(nil, "OVERLAY")
            mark:SetAllPoints(cb)
            mark:SetTexture("Interface\\Buttons\\UI-CheckBox-Check")
            Text(f, "GameFontHighlightSmall", label or "", x + 24, -36)
            x = x + 195
        end
        local box = f:CreateTexture(nil, "BACKGROUND", nil, 1)
        box:SetPoint("TOPLEFT", 8, -58)
        box:SetPoint("BOTTOMRIGHT", -8, 32)
        box:SetColorTexture(0, 0, 0, 0.35)
        local lines = { '# Aurelian - Retribution - EU/Morgenhain', 'paladin="Aurelian"', "level=90", "race=human",
            "region=eu", "role=attack", "spec=retribution", "", "talents=CYEAzbn3egSOtoSwvPw1U1vTLAAAAAwoZbb...", "",
            "head=,id=000000,enchant_id=0000,bonus_id=0000/0000/0000", "neck=,id=000000,gem_id=000000/000000",
            "shoulder=,id=000000,enchant_id=0000,bonus_id=0000/0000" }
        local fs = Text(f, "ChatFontNormal", table.concat(lines, "\n"), 14, -64, "LEFT", 570)
        fs:SetSpacing(2)
        Text(f, "GameFontHighlight", "|cffffd100" .. L.SIMC_HINT .. "|r", 12, -438, "LEFT", 576)
        return f
    end,
}

function ShowPreview(key)
    if not preview then
        preview = CreateFrame("Frame", nil, UIParent)
        preview:SetFrameStrata("FULLSCREEN_DIALOG")
        preview:SetClampedToScreen(true)
        preview.label = preview:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
        preview.label:SetPoint("BOTTOMLEFT", preview, "TOPLEFT", 2, 4)
    end
    for k, m in pairs(mocks) do m:SetShown(k == key) end
    mocks[key] = mocks[key] or BUILD[key]()
    local m = mocks[key]
    m:Show()
    local parent = PARENT[key]()
    local base = parent and parent.GetEffectiveScale and (parent:GetEffectiveScale() / UIParent:GetEffectiveScale()) or 1
    local scale = base * (ns.db[key] or 1)
    preview:SetSize(m:GetWidth(), m:GetHeight())
    preview:SetScale(scale)
    -- Position in UIParent-Einheiten berechnen, damit die Ecke beim Vergrößern fest bleibt
    preview:ClearAllPoints()
    if SettingsPanel and SettingsPanel:IsShown() then
        local x, y = SettingsPanel:GetRight(), SettingsPanel:GetTop()
        local s = SettingsPanel:GetEffectiveScale() / preview:GetEffectiveScale()
        preview:SetPoint("TOPLEFT", UIParent, "BOTTOMLEFT", (x + 12) * s, (y - 40) * s)
    else
        preview:SetPoint("CENTER", UIParent, "CENTER", 0, 0)
    end
    preview.label:SetText(("%s  %d %%"):format(L.OPT_PREVIEW, (ns.db[key] or 1) * 100 + 0.5))
    preview:Show()
end

local function HidePreview()
    if preview then preview:Hide() end
end

-- Specs der aktuell gespielten Klasse; der aktive Spec ist immer an
local function ClassSpecs()
    local out = {}
    local classID = select(3, UnitClass("player"))
    for i = 1, GetNumSpecializationsForClassID(classID) do
        local id, name, _, icon = GetSpecializationInfoForClassID(classID, i)
        if id then out[#out + 1] = { id = id, name = name, icon = icon } end
    end
    return out
end

local function SpecSummary()
    local names = {}
    for _, s in ipairs(ClassSpecs()) do
        if s.id == ns.specID or ns.db.tooltipSpecs["s" .. s.id] then names[#names + 1] = s.name end
    end
    return #names > 0 and table.concat(names, ", ") or "-"
end

local function SpecDropdown(parent, y)
    local dd = CreateFrame("DropdownButton", nil, parent, "WowStyle1DropdownTemplate")
    dd:SetPoint("TOPLEFT", 260, y + 4)
    dd:SetWidth(280)
    local function refreshText()
        if dd.OverrideText then dd:OverrideText(SpecSummary()) end
    end
    dd:SetupMenu(function(_, root)
        for _, s in ipairs(ClassSpecs()) do
            local label = "|T" .. s.icon .. ":16:16|t " .. s.name
            if s.id == ns.specID then
                local cb = root:CreateCheckbox(label .. "  |cff9d9d9d(" .. L.ACTIVE_SPEC .. ")|r", function() return true end, function() end)
                if cb.SetEnabled then cb:SetEnabled(false) end
            else
                root:CreateCheckbox(label, function() return ns.db.tooltipSpecs["s" .. s.id] end, function()
                    local k = "s" .. s.id
                    ns.db.tooltipSpecs[k] = not ns.db.tooltipSpecs[k]
                    refreshText()
                    ns:Fire("CONFIG_CHANGED")
                end)
            end
        end
    end)
    dd.RefreshSummary = refreshText
    return dd
end

function ns.RegisterOptions()
    if not (Settings and Settings.RegisterCanvasLayoutCategory) then return end
    page = CreateFrame("Frame")
    page.name = "MetaCompass"

    local r, g, b = ns.ClassColor()
    local title = page:CreateFontString(nil, "OVERLAY", "GameFontNormalHuge")
    title:SetPoint("TOPLEFT", 16, -16)
    title:SetText(("|cff%02x%02x%02xMetaCompass|r"):format(r * 255, g * 255, b * 255))
    local sub = page:CreateFontString(nil, "OVERLAY", "GameFontDisable")
    sub:SetPoint("TOPLEFT", title, "BOTTOMLEFT", 0, -4)
    sub:SetText(L.OPT_SUBTITLE:format(ns.TopN()))

    Header(page, L.OPT_RATING, -72)
    Label(page, L.OPT_MODE, -100)
    Choice(page, "mode", {
        { "auto", L.OPT_AUTO }, { "mplus", L.MPLUS }, { "raid", L.RAID },
    }, -100, "DATA_CHANGED")

    Header(page, L.OPT_TOOLTIP_HEAD, -144)
    Checkbox(page, "tooltip", L.OPT_TOOLTIP, -168)
    Label(page, L.OPT_SPECS, -204)
    local specDD = SpecDropdown(page, -204)
    local hint = page:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
    hint:SetPoint("TOPLEFT", 260, -230)
    hint:SetWidth(300)
    hint:SetJustifyH("LEFT")
    hint:SetText(L.OPT_SPEC_TIP)

    Header(page, L.OPT_DISPLAY, -268)
    Checkbox(page, "icons", L.OPT_ICONS, -292)
    Checkbox(page, "panel", L.OPT_PANEL, -320)
    Checkbox(page, "shopping", L.OPT_SHOPPING, -348)

    local head = Header(page, L.OPT_SCALE_HEAD, -388)
    local tip = page:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
    tip:SetPoint("LEFT", head, "RIGHT", 12, 0)
    tip:SetText(L.OPT_PREVIEW_HINT)
    local sliders = {
        ScaleSlider(page, "scaleStat", L.OPT_SCALE_STAT, -416),
        ScaleSlider(page, "scaleTalent", L.OPT_SCALE_TALENT, -446),
        ScaleSlider(page, "scaleShop", L.OPT_SCALE_SHOP, -476),
        ScaleSlider(page, "scaleSimc", L.OPT_SCALE_SIMC, -506),
    }
    local reset = ns.FlatButton(page, L.OPT_SCALE_RESET, 120, 20)
    reset:SetPoint("TOPLEFT", 260, -538)
    reset:SetScript("OnClick", function()
        for _, k in ipairs({ "scaleStat", "scaleTalent", "scaleShop", "scaleSimc" }) do ns.db[k] = 1 end
        for _, s in ipairs(sliders) do s.Refresh() end
        ns:Fire("SCALE_CHANGED")
    end)

    page:SetScript("OnShow", function()
        specDD:GenerateMenu()
        specDD.RefreshSummary()
        for _, s in ipairs(sliders) do s.Refresh() end
    end)
    page:SetScript("OnHide", HidePreview)
    -- Vorschau zeigen, solange die Maus über einem Regler ist
    local elapsed, hoverKey, lost = 0, nil, 0
    page:SetScript("OnUpdate", function(_, dt)
        elapsed = elapsed + dt
        if elapsed < 0.1 then return end
        lost = lost + elapsed
        elapsed = 0
        local over
        for _, s in ipairs(sliders) do
            if s:IsMouseOver(4, -4, -240, 40) then over = s.key end -- inkl. Beschriftung links
        end
        if over then
            lost = 0
            for _, s in ipairs(sliders) do
                if s.key == over then s.Sync() end
            end
            ShowPreview(over) -- jedes Mal: folgt der Größe sofort
            hoverKey = over
        elseif hoverKey and lost > 0.6 then
            hoverKey = nil
            HidePreview()
        end
    end)

    local cat = Settings.RegisterCanvasLayoutCategory(page, "MetaCompass")
    Settings.RegisterAddOnCategory(cat)
    ns.settingsCategory = cat
end
