local _, ns = ...

-- Gemeinsame UI-Bausteine (flacher, moderner Look)

function ns.ClassColor()
    local c = (C_ClassColor and C_ClassColor.GetClassColor(ns.classFile)) or RAID_CLASS_COLORS[ns.classFile]
    if c then return c.r, c.g, c.b end
    return 0.2, 0.6, 1
end

-- flacher, moderner Button mit Hover und Aktiv-Zustand
function ns.FlatButton(parent, text, w, h)
    local b = CreateFrame("Button", nil, parent)
    b:SetSize(w, h or 20)
    b.bg = b:CreateTexture(nil, "BACKGROUND")
    b.bg:SetAllPoints()
    b.hl = b:CreateTexture(nil, "HIGHLIGHT")
    b.hl:SetAllPoints()
    b.hl:SetColorTexture(1, 1, 1, 0.08)
    b.text = b:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    b.text:SetPoint("CENTER")
    b:SetFontString(b.text)
    b:SetText(text)
    b:SetPushedTextOffset(0, -1)
    function b:SetActive(on)
        local r, g, bl = ns.ClassColor()
        if on then
            self.bg:SetColorTexture(r, g, bl, 0.35)
            self.text:SetTextColor(1, 1, 1)
        else
            self.bg:SetColorTexture(1, 1, 1, 0.06)
            self.text:SetTextColor(0.75, 0.75, 0.75)
        end
    end
    b:SetActive(false)
    return b
end

