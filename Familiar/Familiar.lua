-- Familiar: records what each character looks like, so tools outside the
-- game can read it from the saved-variables file after logout.
--
-- It only reads the game's own addon API and writes its saved variable. It
-- never moves, casts, buys, sells, posts or sends anything.

local ADDON = ...
local SCHEMA = 1

local frame = CreateFrame("Frame")
local pending = false

-- Each section runs on its own: one API this client lacks must not lose the
-- rest of the snapshot. A failed section keeps its previous value.
local function try(record, key, fn)
    local ok, value = pcall(fn)
    if ok and value ~= nil then
        record[key] = value
    elseif not ok then
        record.errors = record.errors or {}
        record.errors[key] = tostring(value)
    end
end

local function skills()
    local count, info
    if C_SkillInfo and C_SkillInfo.GetNumSkillLines then
        count = C_SkillInfo.GetNumSkillLines()
        info = function(i)
            local line = C_SkillInfo.GetSkillLineInfo(i)
            if not line then return nil end
            return line.name, line.isHeader, line.rank, line.maxRank or line.max, line.skillID
        end
    else
        count = GetNumSkillLines()
        info = function(i)
            local name, isHeader, _, rank, _, _, maxRank = GetSkillLineInfo(i)
            return name, isHeader, rank, maxRank
        end
    end
    local out, header = {}, ""
    for i = 1, count do
        local name, isHeader, rank, maxRank, id = info(i)
        if name then
            if isHeader then
                header = name
            else
                out[#out + 1] = { name = name, group = header, rank = rank or 0, max = maxRank or 0, id = id }
            end
        end
    end
    return out
end

local function objectives(questID)
    if not (C_QuestLog and C_QuestLog.GetQuestObjectives) then return nil end
    local out = {}
    for _, o in ipairs(C_QuestLog.GetQuestObjectives(questID) or {}) do
        out[#out + 1] = { text = o.text, done = o.finished and true or false,
                          have = o.numFulfilled, need = o.numRequired }
    end
    return out
end

local function questLog()
    local out, zone = {}, ""
    if C_QuestLog and C_QuestLog.GetInfo then
        for i = 1, (C_QuestLog.GetNumQuestLogEntries()) do
            local q = C_QuestLog.GetInfo(i)
            if q then
                if q.isHeader then
                    zone = q.title
                elseif q.questID and q.questID > 0 and not q.isHidden then
                    out[#out + 1] = {
                        id = q.questID, title = q.title, level = q.level, zone = zone,
                        complete = (C_QuestLog.IsComplete and C_QuestLog.IsComplete(q.questID)) and true or false,
                        objectives = objectives(q.questID),
                    }
                end
            end
        end
    else
        for i = 1, (GetNumQuestLogEntries()) do
            local title, level, _, isHeader, _, isComplete, _, questID = GetQuestLogTitle(i)
            if title then
                if isHeader then
                    zone = title
                elseif questID and questID > 0 then
                    out[#out + 1] = { id = questID, title = title, level = level, zone = zone,
                                      complete = isComplete == 1 or isComplete == true,
                                      objectives = objectives(questID) }
                end
            end
        end
    end
    return out
end

local function completedQuests()
    local ids = {}
    if C_QuestLog and C_QuestLog.GetAllCompletedQuestIDs then
        for _, id in ipairs(C_QuestLog.GetAllCompletedQuestIDs()) do ids[#ids + 1] = id end
    else
        for id in pairs(GetQuestsCompleted()) do ids[#ids + 1] = id end
    end
    table.sort(ids)
    return ids
end

-- What is worn, by inventory slot number (1 head ... 18 ranged, 19 tabard).
-- The name and the random-suffix id come from the item link, which is always
-- loaded for worn items.
local function gear()
    local out = {}
    for slot = 1, 19 do
        local id = GetInventoryItemID("player", slot)
        if id then
            local link = GetInventoryItemLink("player", slot) or ""
            local fields = {}
            for field in (link:match("item:([%-%d:]+)") or ""):gmatch("([^:]*):?") do
                fields[#fields + 1] = field
            end
            out[#out + 1] = { slot = slot, id = id, name = link:match("%[(.-)%]"),
                              enchant = tonumber(fields[2]), suffix = tonumber(fields[7]) }
        end
    end
    return out
end

-- What is carried: item id and how many, across the backpack and bags. The
-- bank is not included (it can only be read while its window is open).
local function bags()
    local slots = (C_Container and C_Container.GetContainerNumSlots) or GetContainerNumSlots
    local counts, order = {}, {}
    for bag = 0, 4 do
        for slot = 1, (slots(bag) or 0) do
            local id, count
            if C_Container and C_Container.GetContainerItemInfo then
                local info = C_Container.GetContainerItemInfo(bag, slot)
                if info then id, count = info.itemID, info.stackCount end
            else
                local _, n, _, _, _, _, _, _, _, itemID = GetContainerItemInfo(bag, slot)
                id, count = itemID, n
            end
            if id then
                if not counts[id] then order[#order + 1] = id end
                counts[id] = (counts[id] or 0) + (count or 1)
            end
        end
    end
    table.sort(order)
    local out = {}
    for _, id in ipairs(order) do out[#out + 1] = { id = id, count = counts[id] } end
    return out
end

-- Points spent in each talent tree, in the game's order. Clients differ.
-- The older ones have a function per tab.
local function tabTalents()
    local out = {}
    for tab = 1, (GetNumTalentTabs() or 0) do
        local a, b, c = GetTalentTabInfo(tab)
        -- Some answer name, icon, points; others id, name, description,
        -- icon, points.
        local name, points = a, c
        if type(a) == "number" then
            name, points = b, select(5, GetTalentTabInfo(tab))
        end
        out[#out + 1] = { name = name, points = tonumber(points) or 0 }
    end
    return out
end

-- WoW: Forever keeps talents as one tree of nodes, each belonging to a named
-- group (the three trees the talent window shows).
local function traitTalents()
    local configID = C_ClassTalents and C_ClassTalents.GetActiveConfigID
        and C_ClassTalents.GetActiveConfigID()
    local spec = C_SpecializationInfo
    if not configID and spec and spec.GetActiveSpecGroup and spec.GetCombatConfigIDForSpecGroup then
        configID = spec.GetCombatConfigIDForSpecGroup(spec.GetActiveSpecGroup())
    end
    if not configID then return {} end      -- no talents yet
    local config = C_Traits.GetConfigInfo(configID)
    local treeID = config and config.treeIDs and config.treeIDs[1]
    if not treeID then return {} end
    local trees, byGroup = {}, {}
    for i, shown in ipairs(C_Traits.GetGroupDisplayInfoByTreeID(treeID) or {}) do
        local tree = { name = shown.displayName or "", points = 0, order = shown.orderIndex or i }
        trees[#trees + 1] = tree
        byGroup[shown.groupID] = tree
    end
    for _, nodeID in ipairs(C_Traits.GetTreeNodes(treeID) or {}) do
        local node = C_Traits.GetNodeInfo(configID, nodeID) or {}
        local rank = tonumber(node.ranksPurchased) or 0
        if rank <= 0 then rank = tonumber(node.activeRank) or 0 end
        for _, groupID in ipairs(node.groupIDs or {}) do
            if byGroup[groupID] then
                byGroup[groupID].points = byGroup[groupID].points + rank
                break
            end
        end
    end
    table.sort(trees, function(x, y) return x.order < y.order end)
    local out = {}
    for _, tree in ipairs(trees) do out[#out + 1] = { name = tree.name, points = tree.points } end
    return out
end

local function talents()
    if GetNumTalentTabs and GetTalentTabInfo then return tabTalents() end
    if C_Traits and C_Traits.GetConfigInfo and C_Traits.GetTreeNodes and C_Traits.GetNodeInfo
        and C_Traits.GetGroupDisplayInfoByTreeID then
        return traitTalents()
    end
    error("this client has no talent functions the addon knows")
end

-- WoW: Forever has no realms: a character is "First Surname" on a ruleset
-- (PvP, PvE, ...). The key built here matches the one the Syndicator addon
-- uses, so both addons name a character the same way. Other clients keep
-- "Name-Realm".
local function identity()
    if RegionalUniqueNamesEnabled and RegionalUniqueNamesEnabled() then
        local first, surname = UnitName("player")
        if not first then return end
        local separator = Constants and Constants.CharacterNameSeparatorConsts
            and Constants.CharacterNameSeparatorConsts.CHARACTERNAME_SURNAME_SEPARATOR or " "
        local name = first
        if surname and surname ~= "" then name = first .. separator .. surname end
        local rules, active = "PvE", function(rule)
            return Enum.GameRule[rule] and C_GameRules.IsGameRuleActive(Enum.GameRule[rule])
        end
        if active("PvPRuleset") and active("RPRuleset") then rules = "RPPvP"
        elseif active("PvPRuleset") then rules = "PvP"
        elseif active("RPRuleset") then rules = "RP"
        elseif active("HardcoreRuleset") then rules = "HC" end
        return name, rules
    end
    return UnitName("player"), GetRealmName()
end

local function snapshot()
    pending = false
    local ok, name, realm = pcall(identity)
    if not ok or not name or not realm or realm == "" then return end
    -- While the game is closing (and for a moment at login) the character's
    -- data reads as zeros and empty lists. Keep the last good record then.
    local ready, xpMax, money = pcall(function() return UnitXPMax("player"), GetMoney() end)
    if ready and (xpMax or 0) == 0 and (money or 0) == 0 then return end
    FamiliarDB = FamiliarDB or {}
    FamiliarDB.schema = SCHEMA
    FamiliarDB.characters = FamiliarDB.characters or {}
    local key = name .. "-" .. realm
    -- Records an earlier version saved without a ruleset ("Puny-").
    for old, record in pairs(FamiliarDB.characters) do
        if type(record) == "table" and record.realm == "" then
            FamiliarDB.characters[old] = nil
        end
    end
    local c = FamiliarDB.characters[key] or {}
    FamiliarDB.characters[key] = c
    c.errors = nil
    c.name, c.realm = name, realm
    -- Whichever computer saw the character last has the newest record.
    c.updated = time()
    try(c, "class", function() return (select(2, UnitClass("player"))) end)
    try(c, "race", function() return (select(2, UnitRace("player"))) end)
    try(c, "faction", function() return (UnitFactionGroup("player")) end)
    try(c, "level", function() return UnitLevel("player") end)
    try(c, "xp", function() return UnitXP("player") end)
    try(c, "xpMax", function() return UnitXPMax("player") end)
    try(c, "restXP", function() return GetXPExhaustion() or 0 end)
    try(c, "money", function() return GetMoney() end)
    try(c, "zone", function() return GetRealZoneText() end)
    try(c, "subzone", function() return GetSubZoneText() end)
    try(c, "mapID", function() return C_Map.GetBestMapForUnit("player") end)
    try(c, "position", function()
        local map = C_Map.GetBestMapForUnit("player")
        local pos = map and C_Map.GetPlayerMapPosition(map, "player")
        if not pos then return nil end
        local x, y = pos:GetXY()
        return { x = math.floor(x * 1000 + 0.5) / 10, y = math.floor(y * 1000 + 0.5) / 10 }
    end)
    try(c, "hearth", function() return GetBindLocation() end)
    -- A character always has skills and never un-completes a quest, so an
    -- empty answer where there was a list means "not loaded", not "none".
    local hadSkills, hadCompleted, hadGear = c.skills, c.completed, c.gear
    try(c, "skills", skills)
    try(c, "quests", questLog)
    try(c, "completed", completedQuests)
    if hadSkills and #hadSkills > 0 and #(c.skills or {}) == 0 then c.skills = hadSkills end
    if hadCompleted and #(c.completed or {}) < #hadCompleted then c.completed = hadCompleted end
    try(c, "gear", gear)
    try(c, "bags", bags)
    try(c, "talents", talents)
    -- Worn gear reads as nothing at all while the game is closing.
    if hadGear and #hadGear > 0 and #(c.gear or {}) == 0 then c.gear = hadGear end
end

-- Several events arrive in a burst (a turn-in fires three); one snapshot a
-- few seconds later covers them all.
local function soon()
    if pending then return end
    pending = true
    C_Timer.After(3, snapshot)
end

local events = {
    "PLAYER_ENTERING_WORLD", "PLAYER_LEVEL_UP", "ZONE_CHANGED_NEW_AREA",
    "QUEST_ACCEPTED", "QUEST_TURNED_IN", "QUEST_REMOVED", "SKILL_LINES_CHANGED",
    "PLAYER_EQUIPMENT_CHANGED",
    "PLAYER_LOGOUT",
}
for _, event in ipairs(events) do
    -- An event name this client does not know raises; skip it.
    pcall(frame.RegisterEvent, frame, event)
end
frame:SetScript("OnEvent", function(_, event)
    if event == "PLAYER_LOGOUT" then
        -- Timers do not run after this; the file is written right after it.
        snapshot()
    else
        soon()
    end
end)

-- Export: the character you are on as one line of text, to copy out of the
-- game and paste into the Familiar page. "FAM1:" and then base64 of JSON.
-- Nothing is sent anywhere: the text sits in a box until you copy it.
local B64 = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/"

local function base64(text)
    local out = {}
    for i = 1, #text, 3 do
        local a, b, c = text:byte(i, i + 2)
        local n = a * 65536 + (b or 0) * 256 + (c or 0)
        local c1 = math.floor(n / 262144)
        local c2 = math.floor(n / 4096) % 64
        local c3 = math.floor(n / 64) % 64
        local c4 = n % 64
        out[#out + 1] = B64:sub(c1 + 1, c1 + 1) .. B64:sub(c2 + 1, c2 + 1)
            .. (b and B64:sub(c3 + 1, c3 + 1) or "=")
            .. (c and B64:sub(c4 + 1, c4 + 1) or "=")
    end
    return table.concat(out)
end

local function jsonString(text)
    return '"' .. text:gsub('[%c"\\]', function(ch)
        if ch == '"' then return '\\"' end
        if ch == "\\" then return "\\\\" end
        return ("\\u%04x"):format(ch:byte())
    end) .. '"'
end

-- A table with entries 1..n is a list; any other table is an object. An
-- empty table is written as a list, which is what every empty one here is.
local function json(value, out, depth)
    local kind = type(value)
    if kind == "string" then
        out[#out + 1] = jsonString(value)
    elseif kind == "number" then
        if value ~= value or value == math.huge or value == -math.huge then
            out[#out + 1] = "null"
        elseif value == math.floor(value) and math.abs(value) < 1e15 then
            out[#out + 1] = ("%d"):format(value)
        else
            out[#out + 1] = ("%.14g"):format(value)
        end
    elseif kind == "boolean" then
        out[#out + 1] = value and "true" or "false"
    elseif kind == "table" and depth < 8 then
        if #value > 0 or next(value) == nil then
            out[#out + 1] = "["
            for i = 1, #value do
                if i > 1 then out[#out + 1] = "," end
                json(value[i], out, depth + 1)
            end
            out[#out + 1] = "]"
        else
            local keys = {}
            for key in pairs(value) do
                if type(key) == "string" then keys[#keys + 1] = key end
            end
            table.sort(keys)
            out[#out + 1] = "{"
            for i, key in ipairs(keys) do
                if i > 1 then out[#out + 1] = "," end
                out[#out + 1] = jsonString(key) .. ":"
                json(value[key], out, depth + 1)
            end
            out[#out + 1] = "}"
        end
    else
        out[#out + 1] = "null"
    end
end

local function exportString(record)
    local out = {}
    json({ schema = SCHEMA, character = record }, out, 0)
    return "FAM1:" .. base64(table.concat(out))
end

local window
local function showExport(text)
    if not window then
        local f = CreateFrame("Frame", "FamiliarExportFrame", UIParent, "BasicFrameTemplateWithInset")
        f:SetSize(540, 240)
        f:SetPoint("CENTER")
        f:SetFrameStrata("DIALOG")
        f:EnableMouse(true)
        local title = f:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
        title:SetPoint("TOP", 0, -5)
        title:SetText("Familiar: press Ctrl+C, then paste into the Familiar page")
        local scroll = CreateFrame("ScrollFrame", "FamiliarExportScroll", f, "UIPanelScrollFrameTemplate")
        scroll:SetPoint("TOPLEFT", 12, -32)
        scroll:SetPoint("BOTTOMRIGHT", -32, 12)
        local box = CreateFrame("EditBox", nil, scroll)
        box:SetMultiLine(true)
        box:SetFontObject(ChatFontNormal)
        box:SetWidth(480)
        box:SetAutoFocus(false)
        box:SetScript("OnEscapePressed", function() f:Hide() end)
        -- The text is for copying: typing over it puts it back.
        box:SetScript("OnTextChanged", function(self, typed)
            if typed then
                self:SetText(f.text)
                self:HighlightText()
            end
        end)
        scroll:SetScrollChild(box)
        f.box = box
        -- Escape closes it, like the game's own windows.
        if UISpecialFrames then table.insert(UISpecialFrames, "FamiliarExportFrame") end
        window = f
    end
    window.text = text
    window.box:SetText(text)
    window:Show()
    window.box:SetFocus()
    window.box:HighlightText()
end

SLASH_FAMILIAR1 = "/familiar"
SlashCmdList["FAMILIAR"] = function(message)
    snapshot()
    if (message or ""):lower():match("^%s*export") then
        local ok, name, realm = pcall(identity)
        local record = ok and name and FamiliarDB and FamiliarDB.characters
            and FamiliarDB.characters[name .. "-" .. tostring(realm)]
        if not record then
            print("Familiar: nothing recorded for this character yet.")
            return
        end
        local text = exportString(record)
        local shown, err = pcall(showExport, text)
        if not shown then print("Familiar: could not open the export window: " .. tostring(err)) end
        return
    end
    local n, me = 0, nil
    for key, c in pairs(FamiliarDB.characters) do
        n = n + 1
        local ok, name, realm = pcall(identity)
        if ok and c.name == name and c.realm == realm then me = c end
    end
    print(("Familiar: %d character(s) recorded."):format(n))
    if me then
        print(("  %s: level %s, %s, %d quests in log, %d completed, %d skills."):format(
            me.name, tostring(me.level), tostring(me.zone), #(me.quests or {}),
            #(me.completed or {}), #(me.skills or {})))
        print(("  %d items worn, %d kinds of item in bags."):format(
            #(me.gear or {}), #(me.bags or {})))
        if me.errors then
            for key, err in pairs(me.errors) do print("  could not read " .. key .. ": " .. err) end
        end
    end
    print("  Saved to disk on logout or /reload. /familiar export shows this character as text to copy.")
end
