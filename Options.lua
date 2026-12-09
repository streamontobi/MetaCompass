local _, ns = ...
local L = ns.L

-- Eigene Optionsseite (Optionen -> AddOns -> MetaCompass)

local page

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
    end, s)
    s.Refresh = function() s:SetValue(ns.db[key] or 1) end
    return s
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

    Header(page, L.OPT_SCALE_HEAD, -388)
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

    local cat = Settings.RegisterCanvasLayoutCategory(page, "MetaCompass")
    Settings.RegisterAddOnCategory(cat)
    ns.settingsCategory = cat
end
