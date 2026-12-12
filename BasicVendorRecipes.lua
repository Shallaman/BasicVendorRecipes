local _, addon = ...
local visuals = BasicSeriesVisuals
if not (type(visuals) == "table" and visuals.version == 1
        and type(visuals.Surface) == "function" and type(visuals.Tab) == "function"
        and type(visuals.TabSelected) == "function" and type(visuals.Row) == "function"
        and type(visuals.Header) == "function" and type(visuals.Item) == "function"
        and type(visuals.ActionButton) == "function") then
    visuals = nil
end
local CONFIRM_PURCHASE = "BASIC_VENDOR_RECIPES_CONFIRM_PURCHASE"
local frame, browseTab, scroll, content, status, hideCheck, searchBox
local rows, closed = {}, {}
local active, refreshQueued = false, false
local hideLearned = false
local searchTerms = {}
local merchantWidth
local browseWidthScale = 1.5
local rowHeight = 32

local function merchantID()
    local guid = UnitGUID("npc")
    return guid and tonumber(guid:match("^Creature%-%d+%-%d+%-%d+%-%d+%-(%d+)%-"))
end

local function merchantInfo(index)
    if C_MerchantFrame and C_MerchantFrame.GetItemInfo then
        local info = C_MerchantFrame.GetItemInfo(index)
        if info and info.name then
            return info.name, info.price, info.hasExtendedCost, info.isUsable, info.isPurchasable, info.numAvailable
        end
    end
    local name, _, price, _, available, purchasable, usable, extended = GetMerchantItemInfo(index)
    return name, price, extended, usable, purchasable, available
end

local function merchantPrice(index, copper, extended)
    local parts = {}
    local signature = { tostring(copper or 0) }
    if copper and copper > 0 then
        parts[#parts + 1] = GetCoinTextureString(copper, 12)
    end
    if extended then
        local count = GetMerchantItemCostInfo(index) or 0
        if count == 0 then return nil end
        for costIndex = 1, count do
            local texture, amount, link, name = GetMerchantItemCostItem(index, costIndex)
            if not texture or not amount or amount <= 0 then return nil end
            parts[#parts + 1] = amount .. " |T" .. texture .. ":13|t"
            signature[#signature + 1] = tostring(amount) .. ":" .. (link or name or tostring(texture))
        end
    end
    local text = #parts > 0 and table.concat(parts, "  ") or "Free"
    return text, table.concat(signature, "\n")
end

local function canBuy(index, copper, purchasable, available)
    return purchasable ~= false and available ~= 0 and GetMoney() >= (copper or 0)
        and (not CanAffordMerchantItem or CanAffordMerchantItem(index))
end

local function purchaseMatches(offer)
    if not active or not frame:IsVisible() or UnitGUID("npc") ~= offer.vendor
            or GetMerchantItemLink(offer.index) ~= offer.link then
        return false
    end
    local _, copper, extended, _, purchasable, available = merchantInfo(offer.index)
    local _, signature = merchantPrice(offer.index, copper, extended)
    return signature == offer.signature and canBuy(offer.index, copper, purchasable, available)
end

local function buyRow(offer)
    if not offer or not purchaseMatches(offer) then
        UIErrorsFrame:AddMessage("This offer changed or is no longer available.", 1, .2, .2)
        return
    end
    GameTooltip:Hide()
    StaticPopup_Show(CONFIRM_PURCHASE, offer.name, offer.price, offer)
end

StaticPopupDialogs[CONFIRM_PURCHASE] = {
    text = "Buy one %s for %s?",
    button1 = BUY or "Buy",
    button2 = CANCEL,
    timeout = 0,
    hideOnEscape = true,
    OnAccept = function(_, offer)
        if purchaseMatches(offer) then
            BuyMerchantItem(offer.index, 1)
        else
            UIErrorsFrame:AddMessage("This offer changed or is no longer available.", 1, .2, .2)
        end
    end,
}

local function isRecipe(link, name)
    return (link and C_Item and C_Item.GetItemInfoInstant
            and select(6, C_Item.GetItemInfoInstant(link)) == 9)
        or (name and name:match("^%a+: ") and (
            name:match("^Plans:") or name:match("^Pattern:") or name:match("^Recipe:")
            or name:match("^Formula:") or name:match("^Schematic:")))
end

local function isLearned(index, link)
    if not C_TooltipInfo or not ITEM_SPELL_KNOWN then
        return false
    end
    local data = C_TooltipInfo.GetMerchantItem and C_TooltipInfo.GetMerchantItem(index)
    if not data and link and C_TooltipInfo.GetHyperlink then
        data = C_TooltipInfo.GetHyperlink(link)
    end
    for _, line in ipairs(data and data.lines or {}) do
        if (line.leftText and line.leftText:find(ITEM_SPELL_KNOWN, 1, true))
                or (line.rightText and line.rightText:find(ITEM_SPELL_KNOWN, 1, true)) then
            return true
        end
    end
    return false
end

local function recipeState(learned, usable, purchasable)
    if learned then return "Learned", .52, .78, .62 end
    if usable == false then return "Unusable", 1, .52, .50 end
    if purchasable == false then return "Unavailable", 1, .68, .38 end
    if usable == true then return "Usable", .9, .96, .87 end
    return "Usage unknown", .72, .72, .72
end

local function matchesSearch(name, category, slot)
    local text = (name .. " " .. category .. " " .. slot):lower()
    for _, term in ipairs(searchTerms) do
        if not text:find(term, 1, true) then return false end
    end
    return true
end

local function collectPlans()
    local groups, total, hidden = {}, 0, 0
    local vendor = UnitGUID("npc")
    for index = 1, GetMerchantNumItems() do
        local link = GetMerchantItemLink(index)
        local id = link and tonumber(link:match("item:(%d+)"))
        local plan = id and addon.plans[id]
        local name, copper, extended, usable, purchasable, available = merchantInfo(index)
        if name and (plan or isRecipe(link, name)) then
            local category = plan and plan[1] or "Unclassified recipes"
            local slot = plan and plan[2] or ""
            local matches = matchesSearch(name, category, slot)
            local learned = matches and isLearned(index, link)
            if matches and hideLearned and learned then
                hidden = hidden + 1
            elseif matches then
                local label, r, g, b = recipeState(learned, usable, purchasable)
                local slots = groups[category] or {}
                local recipes = slots[slot] or {}
                groups[category], slots[slot] = slots, recipes
                local price, signature = merchantPrice(index, copper, extended)
                local offer = link and signature and canBuy(index, copper, purchasable, available)
                    and { index = index, name = name, link = link, price = price, signature = signature, vendor = vendor }
                recipes[#recipes + 1] = {
                    name = name:gsub("^%a+:%s*", ""), level = plan and plan[3],
                    price = price or "See tooltip", index = index, offer = offer, icon = plan and plan[4],
                    label = label, r = r, g = g, b = b,
                }
                total = total + 1
            end
        end
    end
    return groups, total, hidden
end

local function sortedKeys(entries)
    local keys = {}
    for key in pairs(entries) do
        keys[#keys + 1] = key
    end
    table.sort(keys)
    return keys
end

local function sortRecipes(left, right)
    local leftLevel = left.level or math.huge
    local rightLevel = right.level or math.huge
    if leftLevel ~= rightLevel then
        return leftLevel < rightLevel
    end
    return left.name < right.name
end

local function render()
    if not active or not frame or not frame:IsShown() then
        return
    end
    local groups, total, hidden = collectPlans()
    local searching = #searchTerms > 0
    if searching then
        status:SetText(hidden > 0 and ("%d matches, %d learned hidden"):format(total, hidden)
            or (total == 0 and "No matching recipes" or ("%d matches"):format(total)))
    elseif hidden > 0 then
        status:SetText(("%d shown, %d learned hidden"):format(total, hidden))
    else
        status:SetText(total > 0 and ("%d recipes  |  Required level"):format(total) or "No recipes available yet.")
    end
    local used = 0

    local function getRow()
        used = used + 1
        local row = rows[used]
        if not row then
            row = CreateFrame("Button", nil, content)
            row:SetHeight(rowHeight)
            row:SetHighlightTexture("Interface\\QuestFrame\\UI-QuestTitleHighlight", "ADD")
            row.icon = row:CreateTexture(nil, "ARTWORK")
            row.icon:SetSize(25, 25)
            row.icon:SetPoint("LEFT", 31, 0)
            row.icon:SetTexCoord(.07, .93, .07, .93)
            row.main = row:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
            row.main:SetJustifyH("LEFT")
            row.price = row:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
            row.price:SetPoint("BOTTOMRIGHT", visuals and -71 or -61, 3)
            row.price:SetWidth(115)
            row.buy = CreateFrame("Button", nil, row, not visuals and "UIPanelButtonTemplate" or nil)
            row.buy:SetSize(visuals and 60 or 50, 22)
            row.buy:SetPoint("RIGHT", -4, 0)
            if visuals then visuals.ActionButton(row.buy) end
            row.buy:SetText(BUY or "Buy")
            row.buy:SetScript("OnClick", function()
                buyRow(row.offer)
            end)
            row.state = row:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
            row.price:SetJustifyH("RIGHT")
            row:SetScript("OnEnter", function(self)
                if self.merchantIndex then
                    GameTooltip:SetOwner(self, "ANCHOR_CURSOR_RIGHT")
                    GameTooltip:SetMerchantItem(self.merchantIndex)
                    GameTooltip:Show()
                end
            end)
            row:SetScript("OnLeave", function()
                GameTooltip:Hide()
            end)
            row:SetScript("OnClick", function(self)
                if self.group then
                    closed[self.group] = not closed[self.group]
                    render()
                end
            end)
            if visuals then visuals.Row(row) end
            rows[used] = row
        end
        row:ClearAllPoints()
        row:SetPoint("TOPLEFT", 0, -(used - 1) * rowHeight)
        row:SetPoint("RIGHT", content, "RIGHT", 0, 0)
        row:Show()
        return row
    end

    local function drawHeader(key, text, indent)
        local row = getRow()
        row.group, row.merchantIndex, row.offer = not searching and key or nil, nil, nil
        row.buy:Hide()
        row.icon:Hide()
        row.main:ClearAllPoints()
        row.main:SetPoint("LEFT", visuals and indent + 14 or indent, 0)
        row.main:SetPoint("RIGHT", row, "RIGHT", -5, 0)
        row.main:SetTextColor(1, .82, 0)
        row.main:SetText(visuals and text or (searching and text or (closed[key] and "+  " or "-  ") .. text))
        if visuals then visuals.Header(row, indent == 6 and 1 or 2, closed[key], not searching) end
        row.price:SetText("")
        row.state:SetText("")
    end

    local function drawRecipes(recipes)
        table.sort(recipes, sortRecipes)
        for _, recipe in ipairs(recipes) do
            local row = getRow()
            row.group, row.merchantIndex, row.offer = nil, recipe.index, recipe.offer
            row.buy:Show()
            row.buy:SetEnabled(not not recipe.offer)
            row.icon:SetTexture("Interface\\Icons\\" .. (recipe.icon or "INV_Misc_QuestionMark"))
            row.icon:Show()
            row.main:ClearAllPoints()
            row.main:SetPoint("TOPLEFT", 63, -2)
            row.main:SetPoint("RIGHT", row.buy, "LEFT", -5, 0)
            row.main:SetTextColor(recipe.r, recipe.g, recipe.b)
            row.state:ClearAllPoints()
            row.state:SetPoint("BOTTOMLEFT", 63, 3)
            row.state:SetPoint("RIGHT", row.price, "LEFT", -5, 0)
            row.state:SetJustifyH("LEFT")
            row.state:SetTextColor(recipe.r, recipe.g, recipe.b)
            row.state:SetText(recipe.label)
            local level = recipe.level and recipe.level > 0 and ("Lv %d  "):format(recipe.level) or ""
            row.main:SetText(level .. recipe.name)
            row.price:SetText(recipe.price)
            if visuals then visuals.Item(row, recipe.r, recipe.g, recipe.b) end
        end
    end

    for _, category in ipairs(sortedKeys(groups)) do
        local slots = groups[category]
        drawHeader(category, category, 6)
        if searching or not closed[category] then
            for _, slot in ipairs(sortedKeys(slots)) do
                local recipes = slots[slot]
                if slot == "" then
                    drawRecipes(recipes)
                else
                    local key = category .. "/" .. slot
                    drawHeader(key, ("%s (%d)"):format(slot, #recipes), 20)
                    if searching or not closed[key] then drawRecipes(recipes) end
                end
            end
        end
    end

    for index = used + 1, #rows do
        rows[index]:Hide()
    end
    content:SetHeight(math.max(1, used * rowHeight))
    scroll:SetVerticalScroll(math.min(scroll:GetVerticalScroll(), scroll:GetVerticalScrollRange()))
end

local function queueRefresh()
    if not active or refreshQueued then
        return
    end
    refreshQueued = true
    C_Timer.After(0, function()
        refreshQueued = false
        render()
    end)
end

local function restoreMerchantWidth()
    if merchantWidth then
        local width = merchantWidth
        merchantWidth = nil
        MerchantFrame:SetWidth(width)
        content:SetWidth(width - 42)
    end
end

local function setBrowserShown(shown)
    if shown then
        if not merchantWidth then
            merchantWidth = MerchantFrame:GetWidth()
            local width = merchantWidth * browseWidthScale
            MerchantFrame:SetWidth(width)
            content:SetWidth(width - 42)
        end
        frame:Show()
        if MerchantFrame_CloseStackSplitFrame then
            MerchantFrame_CloseStackSplitFrame()
        end
        PanelTemplates_DeselectTab(MerchantFrameTab1)
        PanelTemplates_DeselectTab(MerchantFrameTab2)
        PanelTemplates_SelectTab(browseTab)
        if visuals then visuals.TabSelected(browseTab, true) end
        queueRefresh()
    else
        frame:Hide()
        restoreMerchantWidth()
        PanelTemplates_DeselectTab(browseTab)
        if visuals then visuals.TabSelected(browseTab, false) end
        local stockTab = MerchantFrame.selectedTab == 2 and MerchantFrameTab2 or MerchantFrameTab1
        PanelTemplates_SelectTab(stockTab)
    end
end

local function createBrowser()
    local hub = BasicSeriesSettings
    if type(hub) == "table" and hub.version == 1 and type(hub.IsBasiclyEnabled) == "function"
            and hub.IsBasiclyEnabled() == false then
        visuals = nil
    end
    -- The stock frame considers every selectedTab other than 1 to be Buyback.
    -- Keep the third tab's selection local and leave Blizzard's tab count alone.
    local template = MerchantFrame.FilterDropdown and "PanelTabButtonTemplate" or "CharacterFrameTabButtonTemplate"
    browseTab = CreateFrame("Button", "BasicVendorRecipesMerchantTab", MerchantFrame, template)
    browseTab:SetPoint("LEFT", MerchantFrameTab2, "RIGHT", 6, 0)
    browseTab:SetText("Browse Plans")
    PanelTemplates_TabResize(browseTab, 0)
    PanelTemplates_DeselectTab(browseTab)
    if visuals then visuals.Tab(browseTab) end

    frame = CreateFrame("Frame", nil, MerchantFrame)
    frame:SetPoint("TOPLEFT", MerchantFrame, "TOPLEFT", 5, -25)
    frame:SetPoint("BOTTOMRIGHT", MerchantFrame, "BOTTOMRIGHT", -5, 6)
    frame:SetFrameLevel(MerchantFrame:GetFrameLevel() + 15)
    frame:EnableMouse(true)
    local fill = frame:CreateTexture(nil, "BACKGROUND")
    fill:SetAllPoints()
    fill:SetColorTexture(.075, .063, .050, 1)
    frame:Hide()

    hideCheck = CreateFrame("CheckButton", nil, frame, "UICheckButtonTemplate")
    hideCheck:SetSize(22, 22)
    hideCheck:SetPoint("TOPLEFT", 53, -4)
    hideCheck:SetChecked(hideLearned)
    local hideLabel = hideCheck:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
    hideLabel:SetPoint("LEFT", hideCheck, "RIGHT", 3, 0)
    hideLabel:SetText("Hide learned")
    hideCheck:SetScript("OnClick", function(self)
        hideLearned = self:GetChecked()
        GameTooltip:Hide()
        scroll:SetVerticalScroll(0)
        render()
    end)

    searchBox = CreateFrame("EditBox", nil, frame, "SearchBoxTemplate")
    searchBox:SetAutoFocus(false)
    searchBox:SetMaxLetters(80)
    searchBox:SetPoint("TOPLEFT", 13, -31)
    searchBox:SetPoint("TOPRIGHT", -13, -31)
    searchBox:SetHeight(22)
    searchBox.Instructions:SetText("Search recipe name, gear type, or slot")

    status = frame:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
    status:SetPoint("TOPRIGHT", -11, -9)
    status:SetPoint("LEFT", hideLabel, "RIGHT", 12, 0)
    status:SetJustifyH("RIGHT")
    local tip = frame:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    tip:SetPoint("BOTTOMLEFT", 9, 10)
    tip:SetText("Hover a plan for its requirements.")
    if visuals then visuals.Surface(frame, fill, searchBox, hideLabel, status, tip) end

    scroll = CreateFrame("ScrollFrame", nil, frame, "UIPanelScrollFrameTemplate")
    scroll:SetPoint("TOPLEFT", 6, -58)
    scroll:SetPoint("BOTTOMRIGHT", -26, 32)
    content = CreateFrame("Frame", nil, scroll)
    content:SetSize(MerchantFrame:GetWidth() - 42, 1)
    scroll:SetScrollChild(content)
    searchBox:HookScript("OnTextChanged", function(self)
        searchTerms = {}
        for term in self:GetText():lower():gmatch("%S+") do
            searchTerms[#searchTerms + 1] = term
        end
        GameTooltip:Hide()
        scroll:SetVerticalScroll(0)
        queueRefresh()
    end)
    searchBox:SetScript("OnEnterPressed", function(self) self:ClearFocus() end)
    searchBox:SetScript("OnEscapePressed", function(self)
        self:SetText("")
        self:ClearFocus()
    end)

    browseTab:SetScript("OnClick", function()
        if active then setBrowserShown(true) end
    end)
    for _, stockTab in ipairs({MerchantFrameTab1, MerchantFrameTab2}) do
        stockTab:HookScript("OnClick", function()
            if frame:IsShown() then setBrowserShown(false) end
        end)
    end
    frame:SetScript("OnHide", function()
        restoreMerchantWidth()
        searchBox:ClearFocus()
        StaticPopup_Hide(CONFIRM_PURCHASE)
        GameTooltip:Hide()
    end)
    hooksecurefunc("MerchantFrame_Update", function()
        if active and frame:IsShown() then
            PanelTemplates_DeselectTab(MerchantFrameTab1)
            PanelTemplates_DeselectTab(MerchantFrameTab2)
            PanelTemplates_SelectTab(browseTab)
            queueRefresh()
        end
    end)
end

local events = CreateFrame("Frame")
events:RegisterEvent("MERCHANT_SHOW")
events:RegisterEvent("MERCHANT_UPDATE")
events:RegisterEvent("MERCHANT_CLOSED")
events:RegisterEvent("SPELLS_CHANGED")
events:RegisterEvent("PLAYER_MONEY")
events:RegisterEvent("CURRENCY_DISPLAY_UPDATE")
events:RegisterEvent("BAG_UPDATE_DELAYED")
events:RegisterEvent("SKILL_LINES_CHANGED")
events:SetScript("OnEvent", function(_, event)
    if event == "MERCHANT_CLOSED" then
        active = false
        if frame then
            browseTab:Hide()
            setBrowserShown(false)
        end
    elseif event == "MERCHANT_SHOW" then
        active = addon.vendors[merchantID()] and MerchantFrame ~= nil and MerchantFrameTab1 ~= nil and MerchantFrameTab2 ~= nil
        if active then
            if not frame then
                createBrowser()
            end
            browseTab:Show()
            setBrowserShown(false)
            searchBox:SetText("")
            scroll:SetVerticalScroll(0)
        elseif frame then
            browseTab:Hide()
            setBrowserShown(false)
        end
    else
        queueRefresh()
    end
end)
