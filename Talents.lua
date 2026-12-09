local _, ns = ...
local L = ns.L

-- Panel im Talentfenster (unter dem Heldentalentbaum):
--   M+   : Gesamt + jeder Dungeon einzeln
--   Raid : Mythisch/HC, jeweils Gesamt + jeder Boss einzeln
-- Je Auswahl die 3 häufigsten Builds: Importieren (neues Loadout), Vergleichen (Markierung im Baum), Kopieren.

local panel, blocks
local viewMode, viewDiff  -- nil = automatisch
local subSel              -- nil = automatisch, "all" oder Dungeon-/Boss-ID
local compareCode
local overlays, decoded, encoded = {}, {}, {}

local function TF() return PlayerSpellsFrame and PlayerSpellsFrame.TalentsFrame end
local function Say(msg) print("|cff33ff99MetaCompass|r " .. msg) end

-- Kopieren ---------------------------------------------------------------------------------
StaticPopupDialogs.METACOMPASS_COPY = {
    text = L.COPY_PROMPT,
    button1 = OKAY,
    hasEditBox = true,
    editBoxWidth = 350,
    OnShow = function(self, data)
        local eb = (self.GetEditBox and self:GetEditBox()) or self.editBox or self.EditBox
        if eb then eb:SetText(data or ""); eb:HighlightText(); eb:SetFocus() end
    end,
    EditBoxOnEscapePressed = function(self) self:GetParent():Hide() end,
    EditBoxOnEnterPressed = function(self) self:GetParent():Hide() end,
    timeout = 0, whileDead = true, hideOnEscape = true,
}
local function Copy(code) if code then StaticPopup_Show("METACOMPASS_COPY", nil, nil, code) end end

-- Raid-Builds aus Warcraft Logs ("nodeID:entryID:rank;...", vom Daten-Skript vollständig zugeordnet)
-- in einen echten Importcode umwandeln -------------------------------------------------------------
local function Encode(str, kind)
    local key = ns.specID .. "|" .. (kind or "nodes") .. "|" .. str
    if encoded[key] ~= nil then return encoded[key] or nil end
    local tf = TF()
    local configID = C_ClassTalents.GetActiveConfigID()
    if not (tf and configID and ExportUtil and ExportUtil.MakeExportDataStream) then return nil end
    local ok, code = pcall(function()
        local treeID0 = C_ClassTalents.GetTraitTreeForSpec(ns.specID)
        local want = {}
        for nodeID, entryID, rank in str:gmatch("(%d+):(%d+):(%d+)") do
            want[tonumber(nodeID)] = { entry = tonumber(entryID), rank = tonumber(rank) }
        end
        -- Heldentalentbaum-Auswahl ergänzen, falls sie fehlt: der Baum, zu dem die gewählten Heldentalente gehören
        for _, nodeID in ipairs(C_Traits.GetTreeNodes(treeID0)) do
            local info = C_Traits.GetNodeInfo(configID, nodeID)
            if info and info.type == Enum.TraitNodeType.SubTreeSelection and not want[nodeID] then
                for i, e in ipairs(info.entryIDs or {}) do
                    local entry = C_Traits.GetEntryInfo(configID, e)
                    local sub = entry and entry.subTreeID
                    if sub then
                        for wn in pairs(want) do
                            local wi = C_Traits.GetNodeInfo(configID, wn)
                            if wi and wi.subTreeID == sub then want[nodeID] = { entry = e, choice = i, rank = 1 } break end
                        end
                    end
                    if want[nodeID] then break end
                end
            end
        end
        local version = C_Traits.GetLoadoutSerializationVersion and C_Traits.GetLoadoutSerializationVersion() or 2
        local treeID = C_ClassTalents.GetTraitTreeForSpec(ns.specID)
        local s = ExportUtil.MakeExportDataStream()
        s:AddValue(tf.bitWidthHeaderVersion or 8, version)
        s:AddValue(tf.bitWidthSpecID or 16, ns.specID)
        for _ = 1, 16 do s:AddValue(8, 0) end -- leerer Tree-Hash = keine Hash-Prüfung beim Import
        for _, nodeID in ipairs(C_Traits.GetTreeNodes(treeID)) do
            local w = want[nodeID]
            local info = w and C_Traits.GetNodeInfo(configID, nodeID)
            if w and info and info.ID ~= 0 and w.rank > 0 then
                local granted = (info.activeRank or 0) - (info.ranksPurchased or 0) > 0 and (info.ranksPurchased or 0) == 0
                s:AddValue(1, 1)
                if version >= 2 then s:AddValue(1, granted and 0 or 1) end
                if not granted or version < 2 then
                    local partial = w.rank < (info.maxRanks or 1)
                    s:AddValue(1, partial and 1 or 0)
                    if partial then s:AddValue(tf.bitWidthRanksPurchased or 6, w.rank) end
                    local choice = info.type == Enum.TraitNodeType.Selection or info.type == Enum.TraitNodeType.SubTreeSelection
                    s:AddValue(1, choice and 1 or 0)
                    if choice then
                        local idx = (w.choice and w.choice > 0) and w.choice or 1
                        if not (w.choice and w.choice > 0) then
                            for i, e in ipairs(info.entryIDs or {}) do if e == w.entry then idx = i end end
                        end
                        s:AddValue(2, idx - 1)
                    end
                end
            else
                s:AddValue(1, 0)
            end
        end
        return s:GetExportString()
    end)
    encoded[key] = ok and code or false
    return encoded[key] or nil
end

local function CodeOf(build)
    if build.code then return build.code end
    if build.nodes then return Encode(build.nodes, "nodes") end
end

-- Dekodieren & Vergleichen -----------------------------------------------------------------
local function Decode(code)
    if not code then return nil end
    if decoded[code] ~= nil then return decoded[code] or nil end
    local tf = TF()
    if not (tf and ExportUtil and tf.ReadLoadoutHeader and tf.ReadLoadoutContent) then return nil end
    local ok, result = pcall(function()
        local stream = ExportUtil.MakeImportDataStream(code)
        local headerOK, _, specID = tf:ReadLoadoutHeader(stream)
        if not headerOK or specID ~= ns.specID then return false end
        local treeID = C_ClassTalents.GetTraitTreeForSpec(specID)
        local content = tf:ReadLoadoutContent(stream, treeID)
        local wanted = {}
        for i, nodeID in ipairs(C_Traits.GetTreeNodes(treeID)) do
            if content[i] then wanted[nodeID] = content[i] end
        end
        return wanted
    end)
    decoded[code] = ok and result or false
    return decoded[code] or nil
end

-- Name des Heldentalentbaums (lokalisiert, direkt aus dem Spiel)
local function HeroName(code)
    local wanted = Decode(code)
    local configID = C_ClassTalents.GetActiveConfigID()
    if not wanted or not configID then return nil end
    for nodeID, w in pairs(wanted) do
        local info = C_Traits.GetNodeInfo(configID, nodeID)
        if info and info.type == Enum.TraitNodeType.SubTreeSelection and w.isChoiceNode and info.entryIDs then
            local entry = C_Traits.GetEntryInfo(configID, info.entryIDs[w.choiceNodeSelection] or 0)
            local sub = entry and entry.subTreeID and C_Traits.GetSubTreeInfo(configID, entry.subTreeID)
            if sub and sub.name then return sub.name end
        end
    end
end

local function Diff(code)
    local wanted = Decode(code)
    local configID = C_ClassTalents.GetActiveConfigID()
    if not wanted or not configID then return nil, 0 end
    local out, n = {}, 0
    for nodeID, w in pairs(wanted) do
        local info = C_Traits.GetNodeInfo(configID, nodeID)
        if info and info.ID and info.ID ~= 0 and not w.isNodeGranted then
            local want = w.isNodeSelected and (w.isPartiallyRanked and w.partialRanksPurchased or info.maxRanks) or 0
            local have = info.ranksPurchased or 0
            local state
            if want > have then state = "add"
            elseif want < have then state = "remove"
            elseif want > 0 and w.isChoiceNode and info.entryIDs then
                local wantEntry = info.entryIDs[w.choiceNodeSelection]
                local haveEntry = info.activeEntry and info.activeEntry.entryID
                if wantEntry and wantEntry ~= haveEntry then state = "swap" end
            end
            if state then out[nodeID] = state; n = n + 1 end
        end
    end
    return out, n
end

local function ClearMarks() for _, o in pairs(overlays) do o:Hide() end end

-- Markierung je Zustand: Farbe + Symbol in der Ecke
local MARK = {
    add    = { 0.2, 1, 0.2,   "Interface\\Buttons\\UI-PlusButton-Up" },    -- fehlt dir: nehmen
    remove = { 1, 0.15, 0.15, "Interface\\Buttons\\UI-MinusButton-Up" },   -- nicht im Build: raus
    swap   = { 1, 0.85, 0.1,  "Interface\\Buttons\\UI-RefreshButton" },    -- Wahltalent: andere Seite
}

local function Overlay(btn)
    local o = overlays[btn]
    if o then return o end
    o = CreateFrame("Frame", nil, btn)
    o:SetAllPoints()
    o:SetFrameLevel(btn:GetFrameLevel() + 10)
    -- doppelter Leuchtrahmen, damit er auch auf hellen Symbolen auffällt
    o.glow1 = o:CreateTexture(nil, "OVERLAY")
    o.glow1:SetTexture("Interface\\Buttons\\UI-ActionButton-Border")
    o.glow1:SetBlendMode("ADD")
    o.glow1:SetPoint("CENTER")
    o.glow2 = o:CreateTexture(nil, "OVERLAY")
    o.glow2:SetTexture("Interface\\Buttons\\UI-ActionButton-Border")
    o.glow2:SetBlendMode("ADD")
    o.glow2:SetPoint("CENTER")
    -- Farbschleier über dem Symbol (bei "raus" rot)
    o.tint = o:CreateTexture(nil, "ARTWORK")
    o.tint:SetPoint("TOPLEFT", 4, -4)
    o.tint:SetPoint("BOTTOMRIGHT", -4, 4)
    -- Symbol oben rechts
    o.badgeBg = o:CreateTexture(nil, "OVERLAY", nil, 6)
    o.badgeBg:SetSize(18, 18)
    o.badgeBg:SetPoint("CENTER", o, "TOPRIGHT", -3, -3)
    o.badgeBg:SetTexture("Interface\\CharacterFrame\\TempPortraitAlphaMask")
    o.badgeBg:SetVertexColor(0, 0, 0, 0.85)
    o.badge = o:CreateTexture(nil, "OVERLAY", nil, 7)
    o.badge:SetSize(16, 16)
    o.badge:SetPoint("CENTER", o.badgeBg, "CENTER")
    -- Pulsieren
    local ag = o:CreateAnimationGroup()
    ag:SetLooping("BOUNCE")
    local a = ag:CreateAnimation("Alpha")
    a:SetFromAlpha(1)
    a:SetToAlpha(0.45)
    a:SetDuration(0.7)
    a:SetSmoothing("IN_OUT")
    o:SetScript("OnShow", function() ag:Play() end)
    o:SetScript("OnHide", function() ag:Stop() end)
    overlays[btn] = o
    return o
end

local function Mark()
    ClearMarks()
    local tf = TF()
    if not compareCode or not tf or not tf:IsVisible() then return end
    local diffs = Diff(compareCode)
    if not diffs then return end
    for nodeID, state in pairs(diffs) do
        local btn = tf.GetTalentButtonByNodeID and tf:GetTalentButtonByNodeID(nodeID)
        if btn then
            local o = Overlay(btn)
            local m = MARK[state]
            local size = btn:GetWidth() * 1.9
            o.glow1:SetSize(size, size)
            o.glow2:SetSize(size, size)
            o.glow1:SetVertexColor(m[1], m[2], m[3])
            o.glow2:SetVertexColor(m[1], m[2], m[3])
            o.tint:SetColorTexture(m[1], m[2], m[3], state == "remove" and 0.35 or 0)
            o.badge:SetTexture(m[4])
            o:Show()
        end
    end
end

-- Import -----------------------------------------------------------------------------------
-- Loadouts dieses Specs mit genau diesem Namen
local function LoadoutsNamed(name)
    local out = {}
    for _, id in ipairs(C_ClassTalents.GetConfigIDsBySpecID(ns.specID) or {}) do
        local info = C_Traits.GetConfigInfo(id)
        if info and info.name == name then out[#out + 1] = id end
    end
    return out
end

-- Immer dasselbe Loadout ("MetaCompass M+" / "MetaCompass Raid") statt jedes Mal ein neues:
-- erst den neuen Build importieren, dann das alte Loadout gleichen Namens löschen.
-- Schlägt der Import fehl, bleibt das alte erhalten.
local function Import(code, name)
    if InCombatLockdown() then Say(L.IN_COMBAT) return end
    local tf = TF()
    local old = LoadoutsNamed(name)
    local ok, res = false, nil
    if tf and tf.ImportLoadout and code then ok, res = pcall(tf.ImportLoadout, tf, code, name) end
    if ok and res ~= false then
        for _, id in ipairs(old) do pcall(C_ClassTalents.DeleteConfig, id) end
        Say((#old > 0 and L.IMPORT_UPDATED or L.IMPORT_DONE):format(name))
    else
        Say(L.IMPORT_FAIL)
        Copy(code)
    end
end

-- Auswahl ----------------------------------------------------------------------------------
local function Mode() return viewMode or ns:GetMode() end
local function RaidDiff() return viewDiff or ns:GetRaidDiff() end

-- Bossnamen in der Sprache des Spiels: Warcraft-Logs-Boss-ID = Encounter-ID des Spiels,
-- der Name kommt aus dem Dungeonkompendium (einmal aufgebaut, dann gemerkt)
local bossNames
local function BossName(b)
    if not bossNames and EJ_GetNumTiers and EJ_SelectTier and EJ_GetInstanceByIndex and not InCombatLockdown() then
        local found = {}
        local prev = EJ_GetCurrentTier and EJ_GetCurrentTier()
        pcall(function()
            EJ_SelectTier(EJ_GetNumTiers())
            local i = 1
            while true do
                local inst = EJ_GetInstanceByIndex(i, true)
                if not inst then break end
                EJ_SelectInstance(inst)
                local j = 1
                while true do
                    local name, _, _, _, _, _, encounterID = EJ_GetEncounterInfoByIndex(j, inst)
                    if not name then break end
                    if encounterID then found[encounterID] = name end
                    j = j + 1
                end
                i = i + 1
            end
        end)
        if prev then pcall(EJ_SelectTier, prev) end
        if next(found) then bossNames = found end
    end
    return (bossNames and bossNames[b.id]) or b.name
end

local function DungeonName(d)
    local name = C_ChallengeMode and C_ChallengeMode.GetMapUIInfo and C_ChallengeMode.GetMapUIInfo(d.id)
    return name or d.name
end

-- automatische Vorauswahl: im Dungeon dieser Dungeon, sonst Gesamt
local function AutoSub(md)
    if Mode() ~= "mplus" or not md or not md.dungeons then return "all" end
    local active = C_ChallengeMode.GetActiveChallengeMapID and C_ChallengeMode.GetActiveChallengeMapID()
    local instanceMapID = select(8, GetInstanceInfo())
    for _, d in ipairs(md.dungeons) do
        if d.id == active then return d.id end
        local mapID = select(6, C_ChallengeMode.GetMapUIInfo(d.id))
        if mapID and mapID == instanceMapID then return d.id end
    end
    return "all"
end

-- liefert Block (mit .builds), Anzeigename
local function Selected()
    local md = ns:GetModeData(Mode(), RaidDiff())
    if not md then return nil end
    local sel = subSel or AutoSub(md)
    if sel ~= "all" then
        for _, b in ipairs((Mode() == "raid" and md.bosses) or md.dungeons or {}) do
            if b.id == sel then
                return b, Mode() == "raid" and BossName(b) or DungeonName(b), md
            end
        end
    end
    return md.all, Mode() == "raid" and L.ALL_BOSSES or L.ALL_DUNGEONS, md
end

-- Panel ------------------------------------------------------------------------------------
local Refresh

local ClassColor, FlatButton = ns.ClassColor, ns.FlatButton

local function Tooltip(btn, text)
    btn:SetScript("OnEnter", function(self)
        GameTooltip:SetOwner(self, "ANCHOR_TOP")
        GameTooltip:SetText(text, 1, 1, 1, 1, true)
        GameTooltip:Show()
    end)
    btn:SetScript("OnLeave", GameTooltip_Hide)
end

local function Position()
    local tf = TF()
    local hero = tf.HeroTalentsContainer
    local x = 0
    if hero and hero:GetCenter() and tf:GetCenter() then x = hero:GetCenter() - tf:GetCenter() end
    panel:ClearAllPoints()
    panel:SetPoint("BOTTOM", tf, "BOTTOM", x, 84)
end

local function SetupDropdown(dd)
    dd:SetupMenu(function(_, root)
        local md = ns:GetModeData(Mode(), RaidDiff())
        if not md then return end
        local cur = subSel or AutoSub(md)
        local function radio(text, id)
            root:CreateRadio(text, function() return cur == id end, function()
                subSel = id; Refresh()
            end)
        end
        if Mode() == "raid" then
            radio(L.ALL_BOSSES, "all")
            for _, b in ipairs(md.bosses or {}) do radio(BossName(b), b.id) end
        else
            radio(L.ALL_DUNGEONS, "all")
            for _, d in ipairs(md.dungeons or {}) do radio(DungeonName(d), d.id) end
        end
    end)
end

local W = 232

local function Build()
    local tf = TF()
    panel = CreateFrame("Frame", "MetaCompassTalentPanel", tf, "BackdropTemplate")
    ns.UseScale(panel, "scaleTalent")
    panel:SetSize(W, 200)
    -- über dem Talentbaum, damit die Klicks nicht von dessen Ebenen geschluckt werden
    panel:SetFrameStrata("HIGH")
    panel:SetToplevel(true)
    panel:EnableMouse(true)
    panel:SetBackdrop({ bgFile = "Interface\\Buttons\\WHITE8X8", edgeFile = "Interface\\Buttons\\WHITE8X8", edgeSize = 1 })
    panel:SetBackdropColor(0.05, 0.05, 0.07, 0.94)
    panel:SetBackdropBorderColor(1, 1, 1, 0.08)

    local r, g, b = ClassColor()
    panel.accent = panel:CreateTexture(nil, "ARTWORK")
    panel.accent:SetPoint("TOPLEFT", 1, -1)
    panel.accent:SetPoint("TOPRIGHT", -1, -1)
    panel.accent:SetHeight(2)
    panel.accent:SetColorTexture(r, g, b, 0.9)

    panel.title = panel:CreateFontString(nil, "OVERLAY", "GameFontNormal")
    panel.title:SetPoint("TOPLEFT", 10, -11)
    panel.title:SetText(L.META_BUILDS)
    panel.title:SetTextColor(1, 1, 1)

    local function switch(field, value) return function()
        if field == "mode" then viewMode = value else viewDiff = value end
        subSel = nil
        Refresh()
    end end

    -- Segment-Umschalter M+ | Raid
    panel.raid = FlatButton(panel, L.RAID, 44, 18)
    panel.raid:SetPoint("TOPRIGHT", -8, -8)
    panel.raid:SetScript("OnClick", switch("mode", "raid"))
    panel.mplus = FlatButton(panel, L.MPLUS, 36, 18)
    panel.mplus:SetPoint("RIGHT", panel.raid, "LEFT", -1, 0)
    panel.mplus:SetScript("OnClick", switch("mode", "mplus"))

    -- Segment-Umschalter Mythisch | HC (nur Raid)
    panel.myth = FlatButton(panel, L.MYTHIC, 62, 22)
    panel.myth:SetPoint("TOPLEFT", 8, -34)
    panel.myth:SetScript("OnClick", switch("diff", "mythic"))
    panel.hc = FlatButton(panel, L.HEROIC, 34, 22)
    panel.hc:SetPoint("LEFT", panel.myth, "RIGHT", 1, 0)
    panel.hc:SetScript("OnClick", switch("diff", "heroic"))

    local ok, dd = pcall(CreateFrame, "DropdownButton", nil, panel, "WowStyle1DropdownTemplate")
    if ok and dd then
        panel.dd = dd
        dd:SetHeight(22)
        SetupDropdown(dd)
    end

    panel.info = panel:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
    panel.info:SetPoint("TOPLEFT", 10, -62)
    panel.info:SetPoint("RIGHT", -10, 0)
    panel.info:SetJustifyH("LEFT")

    blocks = {}
    -- je Heldentalentbaum eine Karte
    for i = 1, 3 do
        local c = CreateFrame("Frame", nil, panel)
        c:SetSize(W - 16, 60)
        c:SetPoint("TOPLEFT", 8, -76 - (i - 1) * 64)
        c.bg = c:CreateTexture(nil, "BACKGROUND")
        c.bg:SetAllPoints()
        c.bg:SetColorTexture(1, 1, 1, 0.04)

        c.rank = c:CreateFontString(nil, "OVERLAY", "GameFontNormalLarge")
        c.rank:SetPoint("TOPLEFT", 8, -5)
        c.rank:SetTextColor(r, g, b)
        c.rank:SetText(i)

        -- Anteil groß und gut lesbar rechts
        c.pct = c:CreateFontString(nil, "OVERLAY", "GameFontNormal")
        c.pct:SetPoint("TOPRIGHT", -8, -6)
        c.pct:SetTextColor(0.26, 0.99, 0.01)
        c.label = c:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
        c.label:SetPoint("TOPLEFT", 26, -7)
        c.label:SetPoint("RIGHT", c.pct, "LEFT", -6, 0)
        c.label:SetJustifyH("LEFT")
        c.label:SetWordWrap(false)

        -- Anteil als dünner Balken, darunter die Abweichung zu deiner Skillung
        c.barBg = c:CreateTexture(nil, "ARTWORK")
        c.barBg:SetPoint("TOPLEFT", 26, -23)
        c.barBg:SetPoint("TOPRIGHT", -8, -23)
        c.barBg:SetHeight(2)
        c.barBg:SetColorTexture(1, 1, 1, 0.08)
        c.bar = c:CreateTexture(nil, "OVERLAY")
        c.bar:SetPoint("TOPLEFT", c.barBg, "TOPLEFT")
        c.bar:SetHeight(2)
        c.bar:SetColorTexture(r, g, b, 0.9)
        c.diff = c:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
        c.diff:SetPoint("TOPLEFT", 26, -28)

        local bw = math.floor((W - 16 - 34 - 4) / 3)
        c.import = FlatButton(c, L.IMPORT, bw, 18)
        c.import:SetPoint("BOTTOMLEFT", 26, 4)
        Tooltip(c.import, L.TIP_IMPORT)
        c.compare = FlatButton(c, L.COMPARE, bw, 18)
        c.compare:SetPoint("LEFT", c.import, "RIGHT", 2, 0)
        Tooltip(c.compare, L.TIP_COMPARE)
        c.copy = FlatButton(c, L.COPY, bw, 18)
        c.copy:SetPoint("LEFT", c.compare, "RIGHT", 2, 0)
        Tooltip(c.copy, L.TIP_COPY)
        blocks[i] = c
    end

    panel:SetScript("OnShow", function() Position(); Refresh() end)
    Position()
end

Refresh = function()
    if not panel or not panel:IsVisible() then return end
    local mode, diff = Mode(), RaidDiff()
    panel.mplus:SetActive(mode == "mplus")
    panel.raid:SetActive(mode == "raid")
    panel.myth:SetShown(mode == "raid")
    panel.hc:SetShown(mode == "raid")
    panel.myth:SetActive(diff == "mythic")
    panel.hc:SetActive(diff == "heroic")
    if panel.dd then
        panel.dd:ClearAllPoints()
        if mode == "raid" then
            panel.dd:SetPoint("LEFT", panel.hc, "RIGHT", 4, 0)
        else
            panel.dd:SetPoint("TOPLEFT", 8, -34)
        end
        panel.dd:SetPoint("RIGHT", panel, "RIGHT", -8, 0)
        panel.dd:GenerateMenu()
    end

    local block, label = Selected()
    if not block or not block.builds or #block.builds == 0 then
        panel.info:SetText(L.NO_DATA)
        for _, c in ipairs(blocks) do c:Hide() end
        panel:SetHeight(78)
        compareCode = nil
        ClearMarks()
        return
    end
    if (block.n or 0) < 5 then
        panel.info:SetText("|cffffb340" .. L.FEW_PLAYERS:format(block.n or 0) .. "|r")
    else
        panel.info:SetText(L.SAMPLE:format(block.n or 0))
    end

    -- Builds nach Heldentalentbaum zusammenfassen: je Baum der stärkste Build, Anteile addiert
    local groups, byHero = {}, {}
    for i, build in ipairs(block.builds) do
        local code = CodeOf(build)
        if code then
            local hero = HeroName(code) or L.BUILD_N:format(i)
            local grp = byHero[hero]
            if not grp then
                grp = { hero = hero, build = build, code = code, share = 0, n = 0 }
                byHero[hero] = grp
                groups[#groups + 1] = grp
            end
            grp.share = grp.share + (build.share or 0)
            grp.n = grp.n + (build.n or math.floor((build.share or 0) * (block.n or 0) + 0.5))
        end
    end
    table.sort(groups, function(x, y) return x.share > y.share end)
    -- Prozent = Aufteilung zwischen den Heldentalentbäumen (zusammen 100 %)
    local total = 0
    for _, grp in ipairs(groups) do total = total + grp.share end
    for _, grp in ipairs(groups) do grp.share = total > 0 and grp.share / total or 0 end
    -- Anzeige so runden, dass die Summe genau 100 % ergibt; unter 1 % steht "<1 %"
    local rest = 100
    for i = #groups, 2, -1 do
        local g = groups[i]
        g.pctText = g.share < 0.01 and "<1 %" or ("%d %%"):format(math.floor(g.share * 100 + 0.5))
        rest = rest - (g.share < 0.01 and 0 or math.floor(g.share * 100 + 0.5))
    end
    if groups[1] then groups[1].pctText = ("%d %%"):format(math.max(0, rest)) end

    -- Vergleich bleibt dauerhaft an (gespeichert): markiert wird der gemerkte Heldentalentbaum,
    -- gibt es den in dieser Auswahl nicht, der stärkste Build
    compareCode = nil
    if ns.db.compare then
        for _, grp in ipairs(groups) do
            if grp.hero == ns.db.compare then compareCode = grp.code end
        end
        if not compareCode and groups[1] then compareCode = groups[1].code end
    end

    local shown = 0
    for i, c in ipairs(blocks) do
        local grp = groups[i]
        if grp then
            shown = i
            local build, code, hero, share = grp.build, grp.code, grp.hero, grp.share
            c.label:SetText(hero)
            c.pct:SetText(grp.pctText)
            c.bar:SetWidth(math.max(1, (c.barBg:GetWidth() > 0 and c.barBg:GetWidth() or (W - 50)) * share))
            local _, n = Diff(code)
            if not Decode(code) then
                c.diff:SetText("")
            elseif n == 0 then
                c.diff:SetText("|cff42fd02" .. L.DIFF_NONE .. "|r")
            else
                c.diff:SetText("|cffffb340" .. L.DIFF:format(n) .. "|r")
            end
            local name = mode == "raid" and "MetaCompass Raid" or "MetaCompass M+"
            c.import:SetScript("OnClick", function() Import(code, name) end)
            c.copy:SetScript("OnClick", function() Copy(code) end)
            c.compare:SetScript("OnClick", function()
                -- an/aus; aktiv bleibt er, bis du ihn wieder ausklickst
                ns.db.compare = (compareCode ~= code) and hero or nil
                Refresh()
            end)
            c.compare:SetActive(compareCode == code)
            c.bg:SetColorTexture(1, 1, 1, compareCode == code and 0.08 or 0.04)
            c:Show()
        else
            c:Hide()
        end
    end
    panel:SetHeight(80 + shown * 64)
    Mark()
end

-- Events ------------------------------------------------------------------------------------
local pending
local function Later()
    if pending then return end
    pending = true
    C_Timer.After(0.15, function() pending = false; Refresh() end)
end

local ev = CreateFrame("Frame")
ev:RegisterEvent("TRAIT_CONFIG_UPDATED")
ev:RegisterEvent("TRAIT_NODE_CHANGED")
ev:RegisterEvent("ACTIVE_COMBAT_CONFIG_CHANGED")
ev:RegisterEvent("CHALLENGE_MODE_START")
ev:SetScript("OnEvent", Later)

local function Setup()
    if panel or not TF() then return end
    Build()
    TF():HookScript("OnShow", Later)
    TF():HookScript("OnHide", function() ClearMarks() end)
end

ns:On("ADDON_LOADED", function(name)
    if name == "Blizzard_PlayerSpells" or (name == "MetaCompass" and C_AddOns.IsAddOnLoaded("Blizzard_PlayerSpells")) then
        Setup()
    end
end)
ns:On("DATA_CHANGED", function()
    wipe(decoded); wipe(encoded)
    subSel = nil
    Later()
end)
