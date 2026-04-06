-- Initialize the database
LedgerLiteDB = LedgerLiteDB or {}

local frame = CreateFrame("Frame")
frame:RegisterEvent("ADDON_LOADED")
frame:RegisterEvent("PLAYER_LOGIN")
frame:RegisterEvent("PLAYER_MONEY") 

-- Trade Events
frame:RegisterEvent("TRADE_SHOW")
frame:RegisterEvent("TRADE_MONEY_CHANGED")
frame:RegisterEvent("UI_INFO_MESSAGE")

-- Quest Events
frame:RegisterEvent("QUEST_TURNED_IN")

-- Bank / Interaction Events
frame:RegisterEvent("PLAYER_INTERACTION_MANAGER_FRAME_SHOW")
frame:RegisterEvent("PLAYER_INTERACTION_MANAGER_FRAME_HIDE")

-- Optimization: Cache frequently used functions
local date = date
local time = time
local format = string.format
local floor = math.floor
local math_cos = math.cos
local math_sin = math.sin
local math_abs = math.abs
local tonumber = tonumber
local tinsert = table.insert
local tremove = table.remove
local table_concat = table.concat
local GetInboxInvoiceInfo = GetInboxInvoiceInfo
local GetInboxHeaderInfo = GetInboxHeaderInfo
local UnitName = UnitName
local GetRealmName = GetRealmName
local GetTargetTradeMoney = GetTargetTradeMoney
local GetMoney = GetMoney
local GetTime = GetTime

local playerName = "Unknown"
local playerRealm = "Unknown"
local playerKey = "Unknown-Unknown" 

-- Crafting Flags
local expectedCraftingOrder = nil 

-- Session Variables
local currentTradeMoney = 0
local currentTradeTarget = "Unknown"
local loginMoney = 0 
local lastPlayerMoney = 0 
local sessionEarned = 0
local sessionSpent = 0
local recentlyAccounted = {} 
local sessionCounter = 0 

-- Protection Flags
local isBankOpen = false
local isSendingMail = false
local lastMailActionTime = 0 

-------------------------------------------------------------------------------
-- Helper: Format Money
-------------------------------------------------------------------------------
local function FormatMoney(copper)
    local g = floor(copper / 10000)
    local s = floor((copper % 10000) / 100)
    local c = copper % 100
    return format("%dg %ds %dc", g, s, c)
end

-------------------------------------------------------------------------------
-- UI Styling (Dark Mode Only)
-------------------------------------------------------------------------------
local function ApplyFlatSkin(f, isButton, isEditBox)
    if not f.SetBackdrop then Mixin(f, BackdropTemplateMixin) end
    f:SetBackdrop({
        bgFile = "Interface\\ChatFrame\\ChatFrameBackground",
        edgeFile = "Interface\\ChatFrame\\ChatFrameBackground",
        edgeSize = 1,
    })
    if isButton then
        f:SetBackdropColor(0.2, 0.2, 0.2, 1)
        f:SetBackdropBorderColor(0, 0, 0, 1)
        f:SetScript("OnEnter", function(self) self:SetBackdropColor(0.3, 0.3, 0.3, 1) end)
        f:SetScript("OnLeave", function(self) 
            if self.isActive then self:SetBackdropColor(0.4, 0.4, 0.1, 1) 
            else self:SetBackdropColor(0.2, 0.2, 0.2, 1) end
        end)
        f:SetNormalTexture("")
        f:SetHighlightTexture("")
        f:SetPushedTexture("")
        local text = f:GetFontString()
        if text then text:SetFontObject("GameFontHighlightSmall") end
    elseif isEditBox then
        f:SetBackdropColor(0.05, 0.05, 0.05, 1)
        f:SetBackdropBorderColor(0.5, 0.5, 0.5, 1)
    else
        f:SetBackdropColor(0.1, 0.1, 0.1, 0.95)
        f:SetBackdropBorderColor(0, 0, 0, 1)
    end
end

-------------------------------------------------------------------------------
-- Session HUD Logic
-------------------------------------------------------------------------------
local hudFrame

local function UpdateSessionHUD()
    if not hudFrame then return end
    local currentMoney = GetMoney()
    local netWorth = currentMoney - loginMoney
    local isNegative = netWorth < 0
    local absNet = math_abs(netWorth)
    local gold = floor(absNet / 10000)
    local silver = floor((absNet % 10000) / 100)
    local copper = absNet % 100
    local colorPrefix = isNegative and "|cFFFF0000-|r" or "|cFF00FF00+|r"
    if netWorth == 0 then colorPrefix = "" end
    hudFrame.text:SetText(format("Session: %s |cFFFFFF00%dg|r |cFFCCCCCC%ds|r |cFFCC9933%dc|r", colorPrefix, gold, silver, copper))
    hudFrame:SetWidth(hudFrame.text:GetStringWidth() + 20)
end

local function CreateSessionHUD()
    if hudFrame then return end
    hudFrame = CreateFrame("Frame", "LedgerLiteHUD", UIParent)
    hudFrame:SetHeight(24)
    ApplyFlatSkin(hudFrame, false)
    hudFrame:SetMovable(true)
    hudFrame:EnableMouse(true)
    hudFrame:RegisterForDrag("LeftButton")
    hudFrame:SetScript("OnDragStart", hudFrame.StartMoving)
    hudFrame:SetScript("OnDragStop", function(self)
        self:StopMovingOrSizing()
        local point, _, relativePoint, xOfs, yOfs = self:GetPoint()
        LedgerLiteDB.hudPos = {p = point, rp = relativePoint, x = xOfs, y = yOfs}
    end)
    hudFrame:SetScript("OnEnter", function(self)
        GameTooltip:SetOwner(self, "ANCHOR_BOTTOM", 0, -5)
        GameTooltip:AddLine("Session Summary", 1, 0.82, 0)
        GameTooltip:AddLine(" ")
        GameTooltip:AddDoubleLine("Gross Income:", "|cFF00FF00+" .. FormatMoney(sessionEarned) .. "|r", 1, 1, 1)
        GameTooltip:AddDoubleLine("Expenses:", "|cFFFF0000-" .. FormatMoney(sessionSpent) .. "|r", 1, 1, 1)
        local net = GetMoney() - loginMoney
        local prefix = net < 0 and "|cFFFF0000-|r" or "|cFF00FF00+|r"
        if net == 0 then prefix = "" end
        GameTooltip:AddLine(" ")
        GameTooltip:AddDoubleLine("Net Worth:", prefix .. FormatMoney(math_abs(net)), 1, 1, 1)
        GameTooltip:Show()
    end)
    hudFrame:SetScript("OnLeave", function() GameTooltip:Hide() end)
    hudFrame.text = hudFrame:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    hudFrame.text:SetPoint("CENTER", hudFrame, "CENTER", 0, 0)
    local pos = LedgerLiteDB.hudPos
    if pos and pos.p then
        hudFrame:SetPoint(pos.p, UIParent, pos.rp, pos.x, pos.y)
    else
        hudFrame:SetPoint("TOP", UIParent, "TOP", 0, -150)
    end
    UpdateSessionHUD()
    if LedgerLiteDB.showHUD then hudFrame:Show() else hudFrame:Hide() end
end

local function ToggleSessionHUD()
    LedgerLiteDB.showHUD = not LedgerLiteDB.showHUD
    if not hudFrame then CreateSessionHUD() end
    if LedgerLiteDB.showHUD then
        hudFrame:Show()
        print("|cFF00FF00LedgerLite:|r Session Tracker Enabled.")
    else
        hudFrame:Hide()
        print("|cFF00FF00LedgerLite:|r Session Tracker Disabled.")
    end
end

local function ResetSession()
    loginMoney = GetMoney()
    sessionEarned = 0
    sessionSpent = 0
    if LedgerLiteDB.showHUD and hudFrame then UpdateSessionHUD() end
    print("|cFF00FF00LedgerLite:|r Session trackers have been manually reset.")
end

-------------------------------------------------------------------------------
-- Top 3 Bestsellers Logic
-------------------------------------------------------------------------------
local function PrintTopSellers()
    local aggregated = {}
    for _, entry in ipairs(LedgerLiteDB) do
        if entry.s ~= "Loot / Other" then 
            aggregated[entry.n] = (aggregated[entry.n] or 0) + entry.p
        end
    end
    local sorted = {}
    for name, total in pairs(aggregated) do
        if total >= 50000000 then tinsert(sorted, {n = name, p = total}) end
    end
    table.sort(sorted, function(a, b) return a.p > b.p end)

    print("|cFFFFFF00LedgerLite - Top Bestsellers (5k+):|r")
    if #sorted == 0 then
        print("No specific items found over 5,000g.")
        return
    end
    for i = 1, math.min(3, #sorted) do
        local gold = floor(sorted[i].p / 10000)
        print(format("%d. %s - |cFFFFFF00%dg|r", i, sorted[i].n, gold))
    end
end

-------------------------------------------------------------------------------
-- Database & Core Logic
-------------------------------------------------------------------------------
local function GetEntryTimestamp(entry)
    if entry.t then return entry.t end
    local y, m, d, h, min = entry.d:match("(%d+)-(%d+)-(%d+) (%d+):(%d+)")
    if y then return time({year=y, month=m, day=d, hour=h, min=min}) end
    return 0
end

local function RecordSale(name, price, source, isGeneric, profession, quantity, client)
    if not isGeneric then
        recentlyAccounted[price] = (recentlyAccounted[price] or 0) + 1
        C_Timer.After(3, function()
            if recentlyAccounted[price] then
                recentlyAccounted[price] = recentlyAccounted[price] - 1
                if recentlyAccounted[price] <= 0 then recentlyAccounted[price] = nil end
            end
        end)
    end

    sessionCounter = sessionCounter + 1
    local uniqueID = time() .. "-" .. sessionCounter

    tinsert(LedgerLiteDB, {
        id = uniqueID,
        t = time(),
        d = date("%Y-%m-%d %H:%M"),
        c = playerName,
        r = playerRealm,            
        n = name,
        q = quantity or 1, 
        p = price,
        s = source or "Mail",
        pf = profession or "N/A",
        cl = client or "Unknown" 
    })
end

local function PurgeOldData()
    local retentionDays = LedgerLiteDB.retentionDays or 60
    if retentionDays <= 0 then return end 
    local cutoffTime = time() - (retentionDays * 86400)
    local purgedCount = 0
    for i = #LedgerLiteDB, 1, -1 do
        if GetEntryTimestamp(LedgerLiteDB[i]) < cutoffTime then
            tremove(LedgerLiteDB, i)
            purgedCount = purgedCount + 1
        end
    end
    if purgedCount > 0 then
        print(format("|cFF00FF00LedgerLite:|r Auto-purged %d entries older than %d days to save memory.", purgedCount, retentionDays))
    end
end

-------------------------------------------------------------------------------
-- Protection Hooks & Crafting Logic
-------------------------------------------------------------------------------
local processedMails = {}

local function CheckMailExtraction(index)
    -- Fetch mail data including daysLeft to create a highly unique hash
    local _, _, _, subject, money, _, daysLeft = GetInboxHeaderInfo(index)
    
    -- Ignore mails without gold to save processing time
    if not money or money <= 0 then return end 

    -- Create a unique fingerprint (hash) using daysLeft instead of index
    -- daysLeft ticks down constantly, preventing issues when looting shifts the inbox index
    local hashTime = daysLeft and string.format("%.3f", daysLeft) or "0"
    local mailKey = tostring(subject) .. "_" .. tostring(money) .. "_" .. hashTime
    
    -- Check if THIS SPECIFIC mail has already been processed
    if processedMails[mailKey] then return end
    
    lastMailActionTime = GetTime()

    local invoiceType = GetInboxInvoiceInfo(index)
    if invoiceType == "seller" then
        -- Lock the unique mail key for 60 seconds to prevent double counting from lag/addons
        processedMails[mailKey] = true
        C_Timer.After(60, function() processedMails[mailKey] = nil end)

        local itemName = GetInboxInvoiceInfo(index) and select(2, GetInboxInvoiceInfo(index)) or "Unknown"
        local qtyStr = subject and subject:match("%((%d+)%)%s*$")
        local quantity = tonumber(qtyStr) or 1
        
        -- Record AH mail with "Auction House" as the client
        RecordSale(itemName, money, "Mail", false, "N/A", quantity, "Auction House")
    end
end

hooksecurefunc("TakeInboxMoney", CheckMailExtraction)
hooksecurefunc("AutoLootMailItem", CheckMailExtraction)

hooksecurefunc("SendMail", function()
    isSendingMail = true
    C_Timer.After(1, function() isSendingMail = false end)
end)

if C_CraftingOrders then
    local professionNames = {
        [164] = "Blacksmithing", [165] = "Leatherworking", [171] = "Alchemy",
        [185] = "Cooking", [197] = "Tailoring", [202] = "Engineering",
        [333] = "Enchanting", [755] = "Jewelcrafting", [773] = "Inscription"
    }

    hooksecurefunc(C_CraftingOrders, "FulfillOrder", function(orderID)
        local order = C_CraftingOrders.GetClaimedOrder()
        if order then
            local itemName = "Crafted Item"
            if order.outputItemHyperlink then 
                itemName = order.outputItemHyperlink:match("%[(.-)%]") or itemName 
            end
            
            local profName = "Unknown Profession"
            if C_TradeSkillUI then
                local baseInfo = C_TradeSkillUI.GetBaseProfessionInfo and C_TradeSkillUI.GetBaseProfessionInfo()
                if baseInfo and baseInfo.professionID then
                    profName = professionNames[baseInfo.professionID] or baseInfo.professionName or profName
                else
                    local currentSkill = C_TradeSkillUI.GetTradeSkillLine and C_TradeSkillUI.GetTradeSkillLine()
                    if currentSkill then
                        profName = professionNames[currentSkill] or ("ID: " .. tostring(currentSkill))
                    end
                end
            end
            
            local sourceType = "Personal Work Order"
            local customerName = order.customerName or "Unknown"

            if Enum.CraftingOrderType.Npc and order.orderType == Enum.CraftingOrderType.Npc then
                sourceType = "Patron Work Order"
                customerName = "NPC Patron"
            elseif order.orderType == Enum.CraftingOrderType.Public then
                sourceType = "Public Work Order"
            elseif order.orderType == Enum.CraftingOrderType.Guild then
                sourceType = "Guild Work Order"
            elseif order.orderType == Enum.CraftingOrderType.Personal then
                sourceType = "Personal Work Order"
            end
            
            expectedCraftingOrder = {
                name = itemName,
                source = sourceType,
                prof = profName,
                client = customerName, 
                ts = GetTime()
            }
        end
    end)
end

-------------------------------------------------------------------------------
-- UI Elements & Filtering
-------------------------------------------------------------------------------
local uiFrame
local currentFilter = "All Time"
local currentSourceFilter = "All"
local timeBtns = {}
local sourceBtns = {}

local function UpdateTabColors()
    for _, btn in ipairs(timeBtns) do
        btn.isActive = (btn:GetText() == currentFilter)
        btn:GetScript("OnLeave")(btn)
    end
    for _, btn in ipairs(sourceBtns) do
        btn.isActive = (btn:GetText() == currentSourceFilter)
        btn:GetScript("OnLeave")(btn)
    end
end

local function GetTimeBoundaries()
    local now = time()
    local tInfo = date("*t", now)
    tInfo.hour, tInfo.min, tInfo.sec = 0, 0, 0
    local startOfToday = time(tInfo)
    local startOfYesterday = startOfToday - 86400
    local wday = tInfo.wday
    local offset = (wday == 1) and 6 or (wday - 2)
    local startOfWeek = startOfToday - (offset * 86400)
    tInfo.day = 1
    local startOfMonth = time(tInfo)
    return startOfToday, startOfYesterday, startOfWeek, startOfMonth
end

local function UpdateView()
    if not uiFrame then return end

    local startOfToday, startOfYesterday, startOfWeek, startOfMonth = GetTimeBoundaries()
    
    local d = LedgerLiteDB.csvDelimiter or ","
    local csvLines = {}
    if LedgerLiteDB.showCSVHeader then
        tinsert(csvLines, format("Date%sCharacter%sRealm%sProfession%sSource%sItem_Name%sQuantity%sGold%sSilver%sCopper%sClient%sID\n", d,d,d,d,d,d,d,d,d,d,d))
    end
    
    local rowFormat = format("%%s%s%%s%s%%s%s%%s%s%%s%s\"%%s\"%s%%d%s%%d%s%%d%s%%d%s\"%%s\"%s%%s\n", d,d,d,d,d,d,d,d,d,d,d)
    local totalCopper = 0

    for _, data in ipairs(LedgerLiteDB) do
        local entryTime = GetEntryTimestamp(data)
        local timeInclude = false
        local sourceInclude = false

        if currentFilter == "Today" and entryTime >= startOfToday then timeInclude = true
        elseif currentFilter == "Yesterday" and entryTime >= startOfYesterday and entryTime < startOfToday then timeInclude = true
        elseif currentFilter == "This Week" and entryTime >= startOfWeek then timeInclude = true
        elseif currentFilter == "This Month" and entryTime >= startOfMonth then timeInclude = true
        elseif currentFilter == "All Time" then timeInclude = true end

        local entrySource = data.s or "Mail"
        if currentSourceFilter == "All" then sourceInclude = true
        elseif currentSourceFilter == "Mail" and entrySource == "Mail" then sourceInclude = true
        elseif currentSourceFilter == "Public WO" and entrySource == "Public Work Order" then sourceInclude = true
        elseif currentSourceFilter == "Guild WO" and entrySource == "Guild Work Order" then sourceInclude = true
        elseif currentSourceFilter == "Personal" and entrySource == "Personal Work Order" then sourceInclude = true
        elseif currentSourceFilter == "Patron WO" and entrySource == "Patron Work Order" then sourceInclude = true
        elseif currentSourceFilter == "Trade" and entrySource == "Trade" then sourceInclude = true
        elseif currentSourceFilter == "Quest" and entrySource == "Quest" then sourceInclude = true
        elseif currentSourceFilter == "Other" and entrySource == "Loot / Other" then sourceInclude = true end

        if timeInclude and sourceInclude then
            local gold = floor(data.p / 10000)
            local silver = floor((data.p % 10000) / 100)
            local copper = data.p % 100
            local charName = data.c or "Unknown"
            local realmName = data.r or "Unknown"
            local profName = data.pf or "N/A" 
            local entryID = data.id or "LEGACY" 
            local quantity = data.q or 1
            local clientName = data.cl or "Unknown"
            
            local dStr = data.d
            if data.t then
                if LedgerLiteDB.dateFormat == "US" then dStr = date("%m/%d/%Y %H:%M", data.t)
                elseif LedgerLiteDB.dateFormat == "EU" then dStr = date("%d/%m/%Y %H:%M", data.t)
                else dStr = date("%Y-%m-%d %H:%M", data.t) end
            end
            
            tinsert(csvLines, rowFormat:format(dStr, charName, realmName, profName, entrySource, data.n, quantity, gold, silver, copper, clientName, entryID))
            totalCopper = totalCopper + data.p
        end
    end

    uiFrame.eb:SetText(table_concat(csvLines))
    uiFrame.totalText:SetText("Total (" .. currentFilter .. " - " .. currentSourceFilter .. "): " .. FormatMoney(totalCopper))
end

local function ShowHistoryWindow()
    if not uiFrame then
        uiFrame = CreateFrame("Frame", "LedgerLiteMainFrame", UIParent)
        uiFrame:SetSize(860, 480) 
        uiFrame:SetPoint("CENTER")
        uiFrame:SetMovable(true)
        uiFrame:EnableMouse(true)
        uiFrame:RegisterForDrag("LeftButton")
        uiFrame:SetScript("OnDragStart", uiFrame.StartMoving)
        uiFrame:SetScript("OnDragStop", uiFrame.StopMovingOrSizing)
        uiFrame:SetResizable(true)
        uiFrame:SetResizeBounds(600, 300, 1200, 800)
        
        ApplyFlatSkin(uiFrame, false)

        uiFrame.title = uiFrame:CreateFontString(nil, "OVERLAY", "GameFontNormal")
        uiFrame.title:SetPoint("TOP", uiFrame, "TOP", 0, -8)
        uiFrame.title:SetText("LedgerLite Export")

        local closeBtn = CreateFrame("Button", nil, uiFrame)
        closeBtn:SetSize(20, 20)
        closeBtn:SetPoint("TOPRIGHT", uiFrame, "TOPRIGHT", -4, -4)
        ApplyFlatSkin(closeBtn, true)
        closeBtn:SetText("X")
        closeBtn:SetScript("OnClick", function() uiFrame:Hide() end)

        LedgerLiteDB.uiScale = LedgerLiteDB.uiScale or 1.0
        uiFrame:SetScale(LedgerLiteDB.uiScale)

        local scaleUpBtn = CreateFrame("Button", nil, uiFrame)
        scaleUpBtn:SetSize(20, 20)
        scaleUpBtn:SetPoint("RIGHT", closeBtn, "LEFT", -2, 0)
        ApplyFlatSkin(scaleUpBtn, true)
        scaleUpBtn:SetText("+")
        scaleUpBtn:SetScript("OnClick", function()
            LedgerLiteDB.uiScale = math.min(2.0, LedgerLiteDB.uiScale + 0.1)
            uiFrame:SetScale(LedgerLiteDB.uiScale)
        end)

        local scaleDownBtn = CreateFrame("Button", nil, uiFrame)
        scaleDownBtn:SetSize(20, 20)
        scaleDownBtn:SetPoint("RIGHT", scaleUpBtn, "LEFT", -2, 0)
        ApplyFlatSkin(scaleDownBtn, true)
        scaleDownBtn:SetText("-")
        scaleDownBtn:SetScript("OnClick", function()
            LedgerLiteDB.uiScale = math.max(0.5, LedgerLiteDB.uiScale - 0.1)
            uiFrame:SetScale(LedgerLiteDB.uiScale)
        end)

        local filters = {"Today", "Yesterday", "This Week", "This Month", "All Time"}
        local lastBtn = nil
        for i, filterName in ipairs(filters) do
            local btn = CreateFrame("Button", nil, uiFrame)
            btn:SetSize(85, 22)
            btn:SetText(filterName)
            if lastBtn then
                btn:SetPoint("LEFT", lastBtn, "RIGHT", 5, 0)
            else
                btn:SetPoint("TOPLEFT", uiFrame, "TOPLEFT", 125, -35)
            end
            ApplyFlatSkin(btn, true)
            btn:SetScript("OnClick", function()
                currentFilter = filterName
                UpdateTabColors()
                UpdateView()
            end)
            tinsert(timeBtns, btn)
            lastBtn = btn
        end

        local wipeBtn = CreateFrame("Button", nil, uiFrame)
        wipeBtn:SetSize(90, 22)
        wipeBtn:SetPoint("TOPRIGHT", uiFrame, "TOPRIGHT", -12, -35)
        wipeBtn:SetText("Wipe Data")
        ApplyFlatSkin(wipeBtn, true)
        wipeBtn.confirm = false
        wipeBtn:SetScript("OnClick", function(self)
            if not self.confirm then
                self:SetText("|cFFFF0000Confirm?|r")
                self.confirm = true
                C_Timer.After(3, function() 
                    if self then self:SetText("Wipe Data"); self.confirm = false end
                end)
            else
                table.wipe(LedgerLiteDB)
                LedgerLiteDB.charThresholds = LedgerLiteDB.charThresholds or {} 
                LedgerLiteDB.showCSVHeader = uiFrame.headerBtn and (uiFrame.headerBtn:GetText() == "Header: ON")
                LedgerLiteDB.minimapPos = LedgerLiteMinimapBtn.minimapPos
                LedgerLiteDB.showHUD = hudFrame and hudFrame:IsShown()
                LedgerLiteDB.hudPos = hudFrame and {p=hudFrame:GetPoint()}
                LedgerLiteDB.csvDelimiter = uiFrame.delimBtn and uiFrame.delimBtn.delimValue or ","
                LedgerLiteDB.dateFormat = uiFrame.dateFmtBtn and uiFrame.dateFmtBtn.fmtValue or "ISO"
                LedgerLiteDB.retentionDays = uiFrame.retBox and tonumber(uiFrame.retBox:GetText()) or 60
                LedgerLiteDB.hideMinimap = LedgerLiteDB.hideMinimap or false
                
                self:SetText("Wipe Data")
                self.confirm = false
                UpdateView()
                print("|cFFFF0000LedgerLite:|r All data wiped.")
            end
        end)
        
        local hudBtn = CreateFrame("Button", nil, uiFrame)
        hudBtn:SetSize(90, 22)
        hudBtn:SetPoint("RIGHT", wipeBtn, "LEFT", -5, 0)
        hudBtn:SetText("Toggle HUD")
        ApplyFlatSkin(hudBtn, true)
        hudBtn:SetScript("OnClick", function() ToggleSessionHUD() end)

        local mmToggleBtn = CreateFrame("Button", nil, uiFrame)
        mmToggleBtn:SetSize(100, 22)
        mmToggleBtn:SetPoint("RIGHT", hudBtn, "LEFT", -5, 0)
        mmToggleBtn:SetText(LedgerLiteDB.hideMinimap and "Minimap: OFF" or "Minimap: ON")
        ApplyFlatSkin(mmToggleBtn, true)
        mmToggleBtn:SetScript("OnClick", function(self)
            LedgerLiteDB.hideMinimap = not LedgerLiteDB.hideMinimap
            self:SetText(LedgerLiteDB.hideMinimap and "Minimap: OFF" or "Minimap: ON")
            if LedgerLiteMinimapBtn then
                if LedgerLiteDB.hideMinimap then LedgerLiteMinimapBtn:Hide() else LedgerLiteMinimapBtn:Show() end
            end
        end)

        local sourceFilters = {"All", "Mail", "Public WO", "Guild WO", "Personal", "Patron WO", "Trade", "Quest", "Other"}
        local lastSourceBtn = nil
        for i, filterName in ipairs(sourceFilters) do
            local btn = CreateFrame("Button", nil, uiFrame)
            btn:SetSize(100, 22) 
            btn:SetText(filterName)
            if lastSourceBtn then
                btn:SetPoint("TOP", lastSourceBtn, "BOTTOM", 0, -5)
            else
                btn:SetPoint("TOPLEFT", uiFrame, "TOPLEFT", 12, -70)
            end
            ApplyFlatSkin(btn, true)
            btn:SetScript("OnClick", function()
                currentSourceFilter = filterName
                UpdateTabColors()
                UpdateView()
            end)
            tinsert(sourceBtns, btn)
            lastSourceBtn = btn
        end
        
        local threshLabel = uiFrame:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
        threshLabel:SetPoint("TOPLEFT", lastSourceBtn, "BOTTOMLEFT", 0, -15)
        threshLabel:SetText("Min Loot (g):")
        
        local threshBox = CreateFrame("EditBox", nil, uiFrame)
        threshBox:SetSize(50, 20)
        threshBox:SetPoint("TOPLEFT", threshLabel, "BOTTOMLEFT", 0, -5)
        threshBox:SetFontObject("ChatFontNormal")
        threshBox:SetNumeric(true)
        threshBox:SetAutoFocus(false)
        threshBox:SetTextInsets(5, 0, 0, 0)
        ApplyFlatSkin(threshBox, false, true) 
        
        local isCharSpecific = LedgerLiteDB.charThresholds[playerKey] ~= nil
        local scopeBtn = CreateFrame("Button", nil, uiFrame)
        scopeBtn:SetSize(65, 20)
        scopeBtn:SetPoint("LEFT", threshBox, "RIGHT", 5, 0)
        scopeBtn:SetText(isCharSpecific and "Char" or "Account")
        ApplyFlatSkin(scopeBtn, true)

        local function UpdateThreshBox()
            if isCharSpecific then
                threshBox:SetText(tostring(LedgerLiteDB.charThresholds[playerKey] or 10))
            else
                threshBox:SetText(tostring(LedgerLiteDB.minGoldThreshold or 10))
            end
        end
        UpdateThreshBox()

        scopeBtn:SetScript("OnClick", function(self)
            isCharSpecific = not isCharSpecific
            self:SetText(isCharSpecific and "Char" or "Account")
            if isCharSpecific then
                LedgerLiteDB.charThresholds[playerKey] = tonumber(threshBox:GetText()) or 10
            else
                LedgerLiteDB.charThresholds[playerKey] = nil
            end
            UpdateThreshBox()
        end)
        
        threshBox:SetScript("OnTextChanged", function(self)
            local val = tonumber(self:GetText())
            if val then 
                if isCharSpecific then
                    LedgerLiteDB.charThresholds[playerKey] = val
                else
                    LedgerLiteDB.minGoldThreshold = val 
                end
            end
        end)
        threshBox:SetScript("OnEscapePressed", function(self) self:ClearFocus() end)
        threshBox:SetScript("OnEnterPressed", function(self) self:ClearFocus() end)
        uiFrame.threshBox = threshBox

        local headerBtn = CreateFrame("Button", nil, uiFrame)
        headerBtn:SetSize(100, 22)
        headerBtn:SetPoint("TOPLEFT", threshBox, "BOTTOMLEFT", 0, -10)
        headerBtn:SetText(LedgerLiteDB.showCSVHeader and "Header: ON" or "Header: OFF")
        ApplyFlatSkin(headerBtn, true)
        headerBtn:SetScript("OnClick", function(self)
            LedgerLiteDB.showCSVHeader = not LedgerLiteDB.showCSVHeader
            self:SetText(LedgerLiteDB.showCSVHeader and "Header: ON" or "Header: OFF")
            UpdateView()
        end)
        uiFrame.headerBtn = headerBtn

        local delimBtn = CreateFrame("Button", nil, uiFrame)
        delimBtn:SetSize(100, 22)
        delimBtn:SetPoint("TOPLEFT", headerBtn, "BOTTOMLEFT", 0, -5)
        delimBtn.delimValue = LedgerLiteDB.csvDelimiter or ","
        
        local function UpdateDelimText()
            if delimBtn.delimValue == "\t" then delimBtn:SetText("Delim: Tab")
            elseif delimBtn.delimValue == ";" then delimBtn:SetText("Delim: Semi (;)")
            else delimBtn:SetText("Delim: Comma (,)") end
        end
        UpdateDelimText()
        ApplyFlatSkin(delimBtn, true)
        delimBtn:SetScript("OnClick", function(self)
            if self.delimValue == "," then self.delimValue = ";"
            elseif self.delimValue == ";" then self.delimValue = "\t"
            else self.delimValue = "," end
            LedgerLiteDB.csvDelimiter = self.delimValue
            UpdateDelimText()
            UpdateView()
        end)
        uiFrame.delimBtn = delimBtn
        
        local dateFmtBtn = CreateFrame("Button", nil, uiFrame)
        dateFmtBtn:SetSize(100, 22)
        dateFmtBtn:SetPoint("TOPLEFT", delimBtn, "BOTTOMLEFT", 0, -5)
        dateFmtBtn.fmtValue = LedgerLiteDB.dateFormat or "ISO"
        
        local function UpdateDateFmtText()
            if dateFmtBtn.fmtValue == "US" then dateFmtBtn:SetText("Date: US")
            elseif dateFmtBtn.fmtValue == "EU" then dateFmtBtn:SetText("Date: EU")
            else dateFmtBtn:SetText("Date: ISO") end
        end
        UpdateDateFmtText()
        ApplyFlatSkin(dateFmtBtn, true)
        dateFmtBtn:SetScript("OnClick", function(self)
            if self.fmtValue == "ISO" then self.fmtValue = "US"
            elseif self.fmtValue == "US" then self.fmtValue = "EU"
            else self.fmtValue = "ISO" end
            LedgerLiteDB.dateFormat = self.fmtValue
            UpdateDateFmtText()
            UpdateView()
        end)
        uiFrame.dateFmtBtn = dateFmtBtn
        
        local retLabel = uiFrame:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
        retLabel:SetPoint("TOPLEFT", dateFmtBtn, "BOTTOMLEFT", 0, -10)
        retLabel:SetText("Keep Days (0=All):")

        local retBox = CreateFrame("EditBox", nil, uiFrame)
        retBox:SetSize(50, 20)
        retBox:SetPoint("TOPLEFT", retLabel, "BOTTOMLEFT", 0, -5)
        retBox:SetFontObject("ChatFontNormal")
        retBox:SetNumeric(true)
        retBox:SetAutoFocus(false)
        retBox:SetTextInsets(5, 0, 0, 0)
        ApplyFlatSkin(retBox, false, true) 
        retBox:SetText(tostring(LedgerLiteDB.retentionDays or 60))
        retBox:SetScript("OnTextChanged", function(self)
            local val = tonumber(self:GetText())
            if val then LedgerLiteDB.retentionDays = val end
        end)
        retBox:SetScript("OnEscapePressed", function(self) self:ClearFocus() end)
        retBox:SetScript("OnEnterPressed", function(self) self:ClearFocus() end)
        uiFrame.retBox = retBox

        uiFrame.totalText = uiFrame:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
        uiFrame.totalText:SetPoint("BOTTOMLEFT", uiFrame, "BOTTOMLEFT", 125, 12)
        
        local hintText = uiFrame:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
        hintText:SetPoint("BOTTOMRIGHT", uiFrame, "BOTTOMRIGHT", -15, 12)
        hintText:SetText("Click inside: Ctrl+A, Ctrl+C")

        local sfContainer = CreateFrame("Frame", nil, uiFrame)
        sfContainer:SetPoint("TOPLEFT", 125, -70)
        sfContainer:SetPoint("BOTTOMRIGHT", -12, 35) 
        ApplyFlatSkin(sfContainer, false)

        local sf = CreateFrame("ScrollFrame", nil, sfContainer, "UIPanelScrollFrameTemplate")
        sf:SetPoint("TOPLEFT", 5, -5)
        sf:SetPoint("BOTTOMRIGHT", -25, 5)

        local eb = CreateFrame("EditBox", nil, sf)
        eb:SetMultiLine(true)
        eb:SetFontObject("ChatFontNormal")
        eb:SetWidth(670) 
        eb:SetAutoFocus(false)
        sf:SetScrollChild(eb)
        
        eb:SetScript("OnEscapePressed", function() uiFrame:Hide() end)
        eb:SetScript("OnEditFocusGained", function(self) self:HighlightText() end)
        uiFrame.eb = eb

        local resizeGrip = CreateFrame("Button", nil, uiFrame)
        resizeGrip:SetSize(16, 16)
        resizeGrip:SetPoint("BOTTOMRIGHT", uiFrame, "BOTTOMRIGHT", -2, 2)
        resizeGrip:SetNormalTexture("Interface\\ChatFrame\\UI-ChatIM-SizeGrabber-Up")
        resizeGrip:SetHighlightTexture("Interface\\ChatFrame\\UI-ChatIM-SizeGrabber-Highlight")
        resizeGrip:SetPushedTexture("Interface\\ChatFrame\\UI-ChatIM-SizeGrabber-Down")
        resizeGrip:SetScript("OnMouseDown", function(self, button) if button == "LeftButton" then uiFrame:StartSizing("BOTTOMRIGHT") end end)
        resizeGrip:SetScript("OnMouseUp", function(self, button) uiFrame:StopMovingOrSizing() end)

        uiFrame:SetScript("OnSizeChanged", function(self, width, height)
            if sf and eb then eb:SetWidth(sf:GetWidth() - 20) end
        end)

        tinsert(UISpecialFrames, "LedgerLiteMainFrame")
    end

    UpdateTabColors()
    UpdateView()
    uiFrame:Show()
end

-------------------------------------------------------------------------------
-- Minimap Button Logic
-------------------------------------------------------------------------------
local function CreateMinimapIcon()
    LedgerLiteDB.minimapPos = LedgerLiteDB.minimapPos or 45

    local mmBtn = CreateFrame("Button", "LedgerLiteMinimapBtn", Minimap)
    mmBtn:SetSize(32, 32)
    mmBtn:SetFrameStrata("MEDIUM")
    mmBtn:SetFrameLevel(8)
    
    local icon = mmBtn:CreateTexture(nil, "BACKGROUND")
    icon:SetTexture("Interface\\Icons\\INV_Misc_Coin_01")
    icon:SetSize(20, 20)
    icon:SetPoint("CENTER", mmBtn, "CENTER", 0, 0)

    local border = mmBtn:CreateTexture(nil, "OVERLAY")
    border:SetTexture("Interface\\Minimap\\MiniMap-TrackingBorder")
    border:SetSize(54, 54)
    border:SetPoint("TOPLEFT", mmBtn, "TOPLEFT", 0, 0)

    mmBtn.minimapPos = LedgerLiteDB.minimapPos

    local function UpdateMinimapPos()
        local angle = math.rad(mmBtn.minimapPos)
        local radius = 88 
        local x = math_cos(angle) * radius
        local y = math_sin(angle) * radius
        mmBtn:SetPoint("CENTER", Minimap, "CENTER", x, y)
    end

    mmBtn:RegisterForDrag("LeftButton")
    mmBtn:SetScript("OnDragStart", function(self)
        self:LockHighlight()
        self:SetScript("OnUpdate", function(self)
            local mx, my = Minimap:GetCenter()
            local px, py = GetCursorPosition()
            local scale = Minimap:GetEffectiveScale()
            px, py = px / scale, py / scale
            local angle = math.deg(math.atan2(py - my, px - mx))
            self.minimapPos = angle
            LedgerLiteDB.minimapPos = angle
            UpdateMinimapPos()
        end)
    end)
    mmBtn:SetScript("OnDragStop", function(self)
        self:UnlockHighlight()
        self:SetScript("OnUpdate", nil)
    end)
    mmBtn:SetScript("OnClick", function(self, button)
        if button == "LeftButton" then
            if uiFrame and uiFrame:IsShown() then uiFrame:Hide()
            else ShowHistoryWindow() end
        end
    end)
    mmBtn:SetScript("OnEnter", function(self)
        GameTooltip:SetOwner(self, "ANCHOR_LEFT")
        GameTooltip:AddLine("LedgerLite")
        GameTooltip:AddLine("Click to toggle export window.", 1, 1, 1)
        GameTooltip:AddLine("Drag to move this icon.", 0.5, 0.5, 0.5)
        GameTooltip:Show()
    end)
    mmBtn:SetScript("OnLeave", function() GameTooltip:Hide() end)

    UpdateMinimapPos()
    
    if LedgerLiteDB.hideMinimap then mmBtn:Hide() end
end

-------------------------------------------------------------------------------
-- Initialization & Event Handling
-------------------------------------------------------------------------------
frame:SetScript("OnEvent", function(self, event, ...)
    if event == "ADDON_LOADED" then
        local addonName = ...
        if addonName == "LedgerLite" then
            LedgerLiteDB.charThresholds = LedgerLiteDB.charThresholds or {}
            LedgerLiteDB.showHUD = LedgerLiteDB.showHUD or false
            LedgerLiteDB.minGoldThreshold = LedgerLiteDB.minGoldThreshold or 10
            LedgerLiteDB.showCSVHeader = LedgerLiteDB.showCSVHeader == nil and true or LedgerLiteDB.showCSVHeader
            LedgerLiteDB.csvDelimiter = LedgerLiteDB.csvDelimiter or ","
            LedgerLiteDB.dateFormat = LedgerLiteDB.dateFormat or "ISO"
            LedgerLiteDB.retentionDays = LedgerLiteDB.retentionDays or 60
            CreateMinimapIcon()
            print("|cFF00FF00LedgerLite loaded.|r Click the minimap icon, type /ll, or /ll top.")
        end
        
    elseif event == "PLAYER_LOGIN" then
        self:UnregisterEvent("PLAYER_LOGIN")
        playerName = UnitName("player")
        playerRealm = GetRealmName()
        playerKey = playerName .. "-" .. playerRealm 
        
        loginMoney = GetMoney() 
        lastPlayerMoney = loginMoney 
        
        PurgeOldData()
        CreateSessionHUD()
        
    elseif event == "PLAYER_INTERACTION_MANAGER_FRAME_SHOW" then
        local type = ...
        if type == Enum.PlayerInteractionType.Banker or 
           type == Enum.PlayerInteractionType.GuildBanker or 
           type == Enum.PlayerInteractionType.AccountBanker then
            isBankOpen = true
        end
    elseif event == "PLAYER_INTERACTION_MANAGER_FRAME_HIDE" then
        local type = ...
        if type == Enum.PlayerInteractionType.Banker or 
           type == Enum.PlayerInteractionType.GuildBanker or 
           type == Enum.PlayerInteractionType.AccountBanker then
            isBankOpen = false
        end
        
    elseif event == "PLAYER_MONEY" then
        local currentMoney = GetMoney()
        local diff = currentMoney - lastPlayerMoney
        lastPlayerMoney = currentMoney
        
        if isBankOpen or isSendingMail or (GetTime() - lastMailActionTime < 3) then
            loginMoney = loginMoney + diff 
            if LedgerLiteDB.showHUD and hudFrame then UpdateSessionHUD() end
            return
        end
        
        if diff > 0 then
            sessionEarned = sessionEarned + diff
            local currentThreshold = (LedgerLiteDB.charThresholds and LedgerLiteDB.charThresholds[playerKey]) or LedgerLiteDB.minGoldThreshold or 10
            local minCopperThreshold = currentThreshold * 10000
            
            C_Timer.After(0.5, function()
                if recentlyAccounted[diff] and recentlyAccounted[diff] > 0 then
                    recentlyAccounted[diff] = recentlyAccounted[diff] - 1
                    if recentlyAccounted[diff] <= 0 then recentlyAccounted[diff] = nil end
                    
                elseif expectedCraftingOrder and (GetTime() - expectedCraftingOrder.ts < 3) then
                    RecordSale(expectedCraftingOrder.name, diff, expectedCraftingOrder.source, true, expectedCraftingOrder.prof, 1, expectedCraftingOrder.client)
                    expectedCraftingOrder = nil 
                    
                elseif diff >= minCopperThreshold then
                    RecordSale("Loot / Vendor / Bag", diff, "Loot / Other", true, "N/A", 1, "System")
                end
            end)
        elseif diff < 0 then
            sessionSpent = sessionSpent + math_abs(diff)
        end
        
        if LedgerLiteDB.showHUD and hudFrame then
            UpdateSessionHUD()
        end

    elseif event == "TRADE_SHOW" then
        currentTradeTarget = UnitName("npc") or "Unknown"
        currentTradeMoney = GetTargetTradeMoney() or 0
    elseif event == "TRADE_MONEY_CHANGED" then
        currentTradeMoney = GetTargetTradeMoney() or 0
    elseif event == "UI_INFO_MESSAGE" then
        local messageType, msg = ...
        if msg == ERR_TRADE_COMPLETE then
            if currentTradeMoney > 0 then
                RecordSale("Trade with " .. currentTradeTarget, currentTradeMoney, "Trade", false, "N/A", 1, currentTradeTarget)
            end
            currentTradeMoney = 0
            currentTradeTarget = "Unknown"
        end
        
    elseif event == "QUEST_TURNED_IN" then
        local questID, xpReward, moneyReward = ...
        if moneyReward and moneyReward > 0 then
            local questName = C_QuestLog.GetTitleForQuestID(questID) or ("Quest #" .. questID)
            RecordSale(questName, moneyReward, "Quest", false, "N/A", 1, "Quest Giver")
        end
    end
end)

SLASH_LEDGERLITE1 = "/ledgerlite"
SLASH_LEDGERLITE2 = "/ll"
SLASH_LEDGERLITE3 = "/ledger"
SlashCmdList["LEDGERLITE"] = function(msg)
    msg = string.lower(msg or "")
    if msg == "hud" or msg == "session" then ToggleSessionHUD()
    elseif msg == "top" then PrintTopSellers()
    elseif msg == "reset" then ResetSession()
    else ShowHistoryWindow() end
end