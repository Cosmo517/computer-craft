-- version: 1
-- The whole module lives inside this factory so every call to it produces a
-- fully independent instance (own monitor, controls, theme, activeModal,
-- etc.) -- see the bottom of the file for how this is exposed.
local function createButtonManagerInstance()

local ButtonManager = {}

ButtonManager.controls = {}

ButtonManager.dirtyControls = {}

-- Theme: an optional table of per-control-type color overrides, e.g.
-- { button = { on = colors.lime, off = colors.orange }, panel = { background = colors.gray } }.
-- Every color lookup in this file follows the same priority order:
--   1. a property set directly on the control (e.g. control.onColor)
--   2. ButtonManager.theme[controlType][key]
--   3. the library's own hardcoded default
-- Set via ButtonManager.setTheme(theme) or init()'s optional 4th argument.
ButtonManager.theme = {}

local renderers = {}
local clickHandlers = {}
local defaults = {}

-- Forward declarations: these are assigned further down, but some functions
-- defined earlier in the file (e.g. setText) need to call them. Without this,
-- Lua's lexical scoping would silently resolve them to an undefined global.
local fireEvent
local invalidate

-- Tier 2 of the color priority chain described above: theme, falling back
-- to `fallback` (the library's hardcoded default) if the theme doesn't
-- specify this category/key. Callers combine this with the control's own
-- property for tier 1, e.g.: control.onColor or themeColor("button", "on", colors.green)
local function themeColor(category, key, fallback)
    local categoryTheme = ButtonManager.theme[category]

    if categoryTheme and categoryTheme[key] ~= nil then
        return categoryTheme[key]
    end

    return fallback
end

function ButtonManager.setTheme(theme)
    ButtonManager.theme = theme or {}
end

ButtonManager.batchDepth = 0

ButtonManager.monitor = nil

local function save(filename, data)
    local handle, err = fs.open(filename, "w")

    if handle then
        handle.write(textutils.serialise(data))

        handle.close()
    else
        error("Failed to save data: " .. tostring(err), 2)
    end
end

local function load(filename, default_value)
    local handle = fs.open(filename, "r")

    if handle then
        local data = handle.readAll()

        handle.close()

        return textutils.unserialize(data)
    end

    return default_value
end

local function getControl(id)
    return ButtonManager.controlMap[id]
end

function ButtonManager.beginUpdate()
    ButtonManager.batchDepth = ButtonManager.batchDepth + 1
end

function ButtonManager.endUpdate()
    ButtonManager.batchDepth = ButtonManager.batchDepth - 1

    if ButtonManager.batchDepth < 0 then
        ButtonManager.batchDepth = 0
    end

    if ButtonManager.batchDepth == 0 then
        ButtonManager.update()
    end
end

defaults.button = function(control)
    control.enabled = control.enabled ~= false
    control.state = control.defaultState or false
    control.toggle = control.toggle ~= false
end

defaults.checkbox = function(control)
    control.enabled = control.enabled ~= false
    control.state = control.defaultChecked or control.state or false
end

defaults.progress = function(control)
    control.max = control.max or 100
    control.value = control.value or 0
    control.showPercent = control.showPercent ~= false
end

defaults.tabs = function(control)
    control.enabled = control.enabled ~= false
    control.selected = control.selected or 1
end

defaults.slider = function(control)
    control.enabled = control.enabled ~= false
    control.min = control.min or 0
    control.max = control.max or 100
    control.value = control.value or control.min
    control.step = control.step or 1
end

defaults.dropdown = function(control)
    control.enabled = control.enabled ~= false
    control.options = control.options or {}
    control.selected = control.selected or (control.options[1] and 1 or nil)
    control.open = false
end

defaults.list = function(control)
    control.enabled = control.enabled ~= false
    control.items = control.items or {}
    control.scrollOffset = control.scrollOffset or 0
    control.selectable = control.selectable ~= false
    control.autoScroll = control.autoScroll ~= false
end

defaults.label = function(control)
end

defaults.panel = function(control)
end

local function applyDefaults(control)
    control.align = control.align or "center"
    control.valign = control.valign or "middle"
    control.padding = control.padding or 0
    control.visible = control.visible ~= false

    local fn = defaults[control.type]

    if fn then
        fn(control)
    end
end

local function wrapText(text, width)
    local lines = {}

    for paragraph in (text .. "\n"):gmatch("(.-)\n") do
        local line = ""

        for word in paragraph:gmatch("%S+") do
            if #line == 0 then
                line = word
            elseif #line + #word + 1 <= width then
                line = line .. " " .. word
            else
                table.insert(lines, line)

                line = word
            end
        end

        if line ~= "" then
            table.insert(lines, line)
        end
    end

    return lines
end

function ButtonManager.setText(id, text)
    local control = getControl(id)

    if not control then
        return false
    end

    control.text = text

    invalidate(control)

    fireEvent(control, "textChanged", text)

    return true
end

local function getAbsoluteBounds(control)
    local x1 = control.x1
    local y1 = control.y1
    local x2 = control.x2
    local y2 = control.y2

    local parent = control.parent

    while parent do
        local border = parent.border and 1 or 0
        local padding = parent.padding or 0

        local offsetX = parent.x1 + border + padding
        local offsetY = parent.y1 + border + padding

        x1 = x1 + offsetX
        y1 = y1 + offsetY
        x2 = x2 + offsetX
        y2 = y2 + offsetY

        parent = parent.parent
    end

    return x1, y1, x2, y2
end

local function getControlLayout(control)
    local x1, y1, x2, y2 = control.absoluteX1, control.absoluteY1, control.absoluteX2, control.absoluteY2

    local width = x2 - x1 + 1
    local height = y2 - y1 + 1

    local padding = control.padding or 0
    local borderOffset = control.border and 1 or 0

    local textWidth = math.max(1, width - borderOffset * 2 - padding * 2)
    local textHeight = math.max(1, height - borderOffset * 2)

    return {
        width = width,
        height = height,
        padding = padding,
        borderOffset = borderOffset,
        textWidth = textWidth,
        textHeight = textHeight,
        left = x1 + borderOffset + padding,
        right = x2 - borderOffset - padding,
        top = y1 + borderOffset,
        bottom = y2 - borderOffset
    }
end

local function getControlColors(control)
    if control.type == "label" then
        return {
            background = control.backgroundColor or themeColor("label", "background", colors.black),
            text = control.textColor or themeColor("label", "text", colors.white),
            border = control.borderColor or themeColor("label", "border", colors.white)
        }
    elseif control.type == "button" then
        if control.enabled == false then
            return {
                background = control.disabledColor or themeColor("button", "disabled", colors.gray),
                text = control.disabledTextColor or themeColor("button", "disabledText", colors.lightGray),
                border = control.disabledBorderColor or themeColor("button", "disabledBorder", colors.lightGray)
            }
        end

        return {
            background = control.state and (control.onColor or themeColor("button", "on", colors.green))
                or (control.offColor or themeColor("button", "off", colors.red)),
            text = control.textColor or themeColor("button", "text", colors.white),
            border = control.borderColor or themeColor("button", "border", colors.white)
        }
    elseif control.type == "panel" then
        return {
            background = control.backgroundColor or themeColor("panel", "background", colors.black),
            text = control.textColor or themeColor("panel", "text", colors.white),
            border = control.borderColor or themeColor("panel", "border", colors.white)
        }
    elseif control.type == "checkbox" then
        if control.enabled == false then
            return {
                background = control.disabledColor or themeColor("checkbox", "disabled", colors.black),
                text = control.disabledTextColor or themeColor("checkbox", "disabledText", colors.lightGray),
                border = control.disabledBorderColor or themeColor("checkbox", "disabledBorder", colors.lightGray)
            }
        end

        return {
            background = control.backgroundColor or themeColor("checkbox", "background", colors.black),
            text = control.textColor or themeColor("checkbox", "text", colors.white),
            border = control.borderColor or themeColor("checkbox", "border", colors.white)
        }
    elseif control.type == "dropdown" then
        if control.enabled == false then
            return {
                background = control.disabledColor or themeColor("dropdown", "disabled", colors.gray),
                text = control.disabledTextColor or themeColor("dropdown", "disabledText", colors.lightGray),
                border = control.disabledBorderColor or themeColor("dropdown", "disabledBorder", colors.lightGray)
            }
        end

        return {
            background = control.backgroundColor or themeColor("dropdown", "background", colors.gray),
            text = control.textColor or themeColor("dropdown", "text", colors.white),
            border = control.borderColor or themeColor("dropdown", "border", colors.white)
        }
    end
end

local function registerControls(list, parent)
    for _, control in ipairs(list) do
        control.parent = parent

        applyDefaults(control)

        if control.id then
            if ButtonManager.controlMap[control.id] then
                error("Duplicate control id '" .. tostring(control.id) .. "' - ids must be unique across the whole control tree.", 2)
            end

            ButtonManager.controlMap[control.id] = control
        end

        local x1, y1, x2, y2 = getAbsoluteBounds(control)

        control.absoluteX1 = x1
        control.absoluteY1 = y1
        control.absoluteX2 = x2
        control.absoluteY2 = y2

        if control.callback then
            control.events = control.events or {}
            control.events.click = control.events.click or {}
            table.insert(control.events.click, control.callback)
            control.callback = nil
        end

        if control.children then
            registerControls(control.children, control)
        end
    end
end

function ButtonManager.addControl(parentId, controlDef)
    if type(controlDef) ~= "table" or not controlDef.type then
        return false, "addControl requires a control definition with a 'type'"
    end

    local parent = nil

    if parentId then
        parent = getControl(parentId)

        if not parent then
            return false, "Parent control '" .. tostring(parentId) .. "' not found"
        end
    end

    -- Reuse registerControls for everything it already does: defaults,
    -- absolute bounds, the callback -> events.click shorthand, duplicate-id
    -- checking, and recursively registering any nested `children`. It
    -- error()s on a duplicate id, so wrap it to return (false, message)
    -- instead of crashing the whole program over a runtime mistake.
    local ok, err = pcall(registerControls, { controlDef }, parent)

    if not ok then
        return false, err
    end

    if parent then
        parent.children = parent.children or {}
        table.insert(parent.children, controlDef)
    else
        table.insert(ButtonManager.controls, controlDef)
    end

    invalidate(controlDef)

    return true
end

function ButtonManager.removeControl(id)
    local control = getControl(id)

    if not control then
        return false
    end

    -- Recursively detach this control and everything under it: free up
    -- their ids for reuse, drop them from batching/modal/dropdown tracking,
    -- and mark them so a stale invalidate() call from mid-flight code
    -- (e.g. a button removing itself from its own click handler) becomes a
    -- safe no-op instead of redrawing a ghost. See invalidate()'s
    -- __removed check.
    local function forget(c)
        if c.id then
            ButtonManager.controlMap[c.id] = nil
        end

        c.__removed = true

        ButtonManager.dirtyControls[c] = nil

        if ButtonManager.activeModal == c then
            ButtonManager.activeModal = nil
        end

        if ButtonManager.activeDropdown == c then
            ButtonManager.activeDropdown = nil
        end

        if c.children then
            for _, child in ipairs(c.children) do
                forget(child)
            end
        end
    end

    forget(control)

    local siblings = control.parent and control.parent.children or ButtonManager.controls

    for i, sibling in ipairs(siblings) do
        if sibling == control then
            table.remove(siblings, i)
            break
        end
    end

    -- The removed control's old screen area isn't automatically erased by
    -- redrawing the remaining tree (nothing necessarily covers exactly
    -- that rectangle), so do a full clear+redraw -- same reasoning as
    -- closeDropdown().
    ButtonManager.monitor.setBackgroundColor(ButtonManager.rootBackgroundColor)
    ButtonManager.monitor.clear()
    ButtonManager.drawAll()

    return true
end

function ButtonManager.init(monitor, controls, backgroundColor, theme)
    ButtonManager.activeModal = nil

    ButtonManager.activeDropdown = nil

    ButtonManager.monitor = monitor

    -- Used whenever we need to fully clear the monitor (currently just
    -- closeDropdown). monitor.clear() fills the whole screen with whatever
    -- background color was last set, so we need a known color to reset to
    -- first, rather than whatever a control happened to leave behind.
    ButtonManager.rootBackgroundColor = backgroundColor or colors.black

    -- Only overwrite the theme if one was actually passed, so a prior
    -- ButtonManager.setTheme(...) call isn't silently reset by init().
    if theme then
        ButtonManager.theme = theme
    end

    ButtonManager.controls = controls

    ButtonManager.controlMap = {}

    registerControls(controls)
end

local function drawBackground(control)
    local mon = ButtonManager.monitor

    local colors = getControlColors(control)

    mon.setBackgroundColor(colors.background)

    local x1, y1, x2, y2 = control.absoluteX1, control.absoluteY1, control.absoluteX2, control.absoluteY2

    for y = y1, y2 do
        mon.setCursorPos(x1, y)

        mon.write(string.rep(" ", x2 - x1 + 1))
    end
end

local function drawBorder(control)
    if not control.border then
        return
    end

    local mon = ButtonManager.monitor

    local colors = getControlColors(control)

    mon.setBackgroundColor(colors.background)

    mon.setTextColor(colors.border)

    local x1, y1, x2, y2 = control.absoluteX1, control.absoluteY1, control.absoluteX2, control.absoluteY2

    local width = x2 - x1 + 1

    -- Top
    mon.setCursorPos(x1, y1)

    mon.write("+" .. string.rep("-", width - 2) .. "+")

    -- Sides
    for y = y1 + 1, y2 - 1 do
        mon.setCursorPos(x1, y)

        mon.write("|")

        mon.setCursorPos(x2, y)

        mon.write("|")
    end

    -- Bottom
    mon.setCursorPos(x1, y2)

    mon.write("+" .. string.rep("-", width - 2) .. "+")
end

local function isActuallyVisible(control)
    while control do
        if not control.visible then
            return false
        end

        control = control.parent
    end

    return true
end

local function drawText(control)
    local mon = ButtonManager.monitor

    local layout = getControlLayout(control)

    local colors = getControlColors(control)

    mon.setTextColor(colors.text)

    local lines = wrapText(control.text, layout.textWidth)

    while #lines > layout.textHeight do
        table.remove(lines)
    end

    local startY

    if control.valign == "top" then
        startY = layout.top
    elseif control.valign == "bottom" then
        startY = layout.bottom - #lines + 1
    else
        startY = layout.top + math.floor((layout.textHeight - #lines) / 2)
    end

    for i, line in ipairs(lines) do
        local x

        if control.align == "left" then
            x = layout.left
        elseif control.align == "right" then
            x = layout.right - #line + 1
        else
            x = layout.left + math.floor((layout.textWidth - #line) / 2)
        end

        mon.setCursorPos(x, startY + i - 1)

        mon.write(line)
    end
end

local function drawCheckbox(control)
    local mon = ButtonManager.monitor
    local colors = getControlColors(control)

    local x1, y1 = control.absoluteX1, control.absoluteY1

    mon.setBackgroundColor(colors.background)
    mon.setTextColor(colors.text)

    local mark = control.state and "X" or " "

    mon.setCursorPos(x1, y1)
    mon.write("[" .. mark .. "] " .. (control.text or ""))
end

local function drawButton(control)
    drawBackground(control)
    drawBorder(control)

    if control.text then
        drawText(control)
    end
end

renderers.button = drawButton
renderers.checkbox = drawCheckbox

local function drawLabel(control)
    drawBackground(control)

    if control.text then
        drawText(control)
    end
end

renderers.label = drawLabel

local function drawPanel(control)
    drawBackground(control)
    drawBorder(control)

    if control.text then
        drawText(control)
    end
end

renderers.panel = drawPanel

local function drawProgress(control)
    local mon = ButtonManager.monitor

    local x1 = control.absoluteX1
    local y1 = control.absoluteY1
    local x2 = control.absoluteX2

    local width = x2 - x1 + 1

    local value = math.max(0, math.min(control.value or 0, control.max or 100))
    local max = control.max or 100

    local percent = value / max
    local filled = math.floor(width * percent + 0.5)

    for i = 1, width do
        mon.setCursorPos(x1 + i - 1, y1)

        if i <= filled then
            mon.setBackgroundColor(control.fillColor or themeColor("progress", "fill", colors.green))
        else
            mon.setBackgroundColor(control.emptyColor or themeColor("progress", "empty", colors.gray))
        end

        mon.write(" ")
    end

    if control.showPercent then
        local text = ("%d%%"):format(percent * 100)

        mon.setCursorPos(x1 + math.floor((width - #text) / 2), y1)

        mon.setBackgroundColor(control.percentBackgroundColor or themeColor("progress", "textBackground", colors.black))
        mon.setTextColor(control.percentTextColor or themeColor("progress", "text", colors.white))

        mon.write(text)
    end
end

renderers.progress = drawProgress

local function drawSlider(control)
    local mon = ButtonManager.monitor

    local x1 = control.absoluteX1
    local y1 = control.absoluteY1
    local x2 = control.absoluteX2

    local width = x2 - x1 + 1

    local min = control.min
    local max = control.max
    local value = math.max(min, math.min(control.value, max))

    local percent = (max > min) and ((value - min) / (max - min)) or 0
    local knobPos = math.floor((width - 1) * percent + 0.5)

    for i = 1, width do
        mon.setCursorPos(x1 + i - 1, y1)

        if control.enabled == false then
            mon.setBackgroundColor(control.disabledColor or themeColor("slider", "disabled", colors.gray))
        elseif i - 1 == knobPos then
            mon.setBackgroundColor(control.knobColor or themeColor("slider", "knob", colors.white))
        elseif i - 1 < knobPos then
            mon.setBackgroundColor(control.fillColor or themeColor("slider", "fill", colors.blue))
        else
            mon.setBackgroundColor(control.emptyColor or themeColor("slider", "empty", colors.gray))
        end

        mon.write(" ")
    end

    if control.showValue then
        local text = control.valueFormat and control.valueFormat(value) or tostring(math.floor(value + 0.5))

        mon.setCursorPos(x1 + math.floor((width - #text) / 2), y1)

        mon.setBackgroundColor(control.valueBackgroundColor or themeColor("slider", "textBackground", colors.black))
        mon.setTextColor(control.valueTextColor or themeColor("slider", "text", colors.white))

        mon.write(text)
    end
end

renderers.slider = drawSlider

local function drawDropdown(control)
    drawBackground(control)
    drawBorder(control)

    local mon = ButtonManager.monitor
    local layout = getControlLayout(control)
    local col = getControlColors(control)

    local selectedText = "Select..."

    if control.selected and control.options[control.selected] then
        selectedText = control.options[control.selected]
    end

    local available = math.max(0, layout.textWidth - 2)

    if #selectedText > available then
        selectedText = selectedText:sub(1, available)
    end

    mon.setTextColor(col.text)
    mon.setBackgroundColor(col.background)

    mon.setCursorPos(layout.left, layout.top)
    mon.write(selectedText)

    mon.setCursorPos(layout.right, layout.top)
    mon.write(control.open and "^" or "v")
end

renderers.dropdown = drawDropdown

-- Decides where a dropdown's option list should render: below the box
-- (the common case), flipped above it if there isn't enough room below but
-- there is above, or clipped to whichever side has more room if neither
-- side can fit every option. Returns the first Y row to draw at and how
-- many options are actually visible.
local function getDropdownOptionsLayout(control)
    local _, monitorHeight = ButtonManager.monitor.getSize()

    local totalOptions = #control.options

    local spaceBelow = monitorHeight - control.absoluteY2
    local spaceAbove = control.absoluteY1 - 1

    if totalOptions <= spaceBelow then
        return control.absoluteY2 + 1, totalOptions
    elseif totalOptions <= spaceAbove then
        return control.absoluteY1 - totalOptions, totalOptions
    elseif spaceBelow >= spaceAbove then
        local visibleCount = math.max(0, spaceBelow)
        return control.absoluteY2 + 1, visibleCount
    else
        local visibleCount = math.max(0, spaceAbove)
        return control.absoluteY1 - visibleCount, visibleCount
    end
end

local function drawDropdownOptions(control)
    local mon = ButtonManager.monitor

    local x1 = control.absoluteX1
    local x2 = control.absoluteX2
    local width = x2 - x1 + 1

    local startY, visibleCount = getDropdownOptionsLayout(control)

    -- Cached so handleClick hit-tests the exact same rows that were
    -- actually drawn (which may be fewer than #control.options, and may
    -- be above the box instead of below it).
    control.optionsStartY = startY
    control.optionsVisibleCount = visibleCount

    local y = startY

    for i = 1, visibleCount do
        local option = control.options[i]

        mon.setCursorPos(x1, y)

        if i == control.selected then
            mon.setBackgroundColor(control.selectedOptionColor or themeColor("dropdown", "selectedOption", colors.lightBlue))
            mon.setTextColor(control.selectedOptionTextColor or themeColor("dropdown", "selectedOptionText", colors.black))
        else
            mon.setBackgroundColor(control.optionColor or themeColor("dropdown", "option", colors.gray))
            mon.setTextColor(control.optionTextColor or themeColor("dropdown", "optionText", colors.white))
        end

        local text = tostring(option)

        if #text > width then
            text = text:sub(1, width)
        end

        mon.write(text .. string.rep(" ", width - #text))

        y = y + 1
    end
end

function ButtonManager.openDropdown(id)
    local control = getControl(id)

    if not control or control.type ~= "dropdown" or control.enabled == false then
        return false
    end

    if ButtonManager.activeDropdown and ButtonManager.activeDropdown ~= control then
        ButtonManager.closeDropdown()
    end

    control.open = true
    ButtonManager.activeDropdown = control

    invalidate(control)
    drawDropdownOptions(control)

    fireEvent(control, "opened")

    return true
end

function ButtonManager.closeDropdown()
    local control = ButtonManager.activeDropdown

    if not control then
        return false
    end

    control.open = false
    ButtonManager.activeDropdown = nil

    -- The options list is drawn outside the normal control tree, so a
    -- full clear+redraw is the simplest reliable way to erase it.
    -- monitor.clear() fills the whole screen with whatever background color
    -- was last set (e.g. the last dropdown option row's color), so reset
    -- it to a known color first or the entire monitor gets tinted.
    ButtonManager.monitor.setBackgroundColor(ButtonManager.rootBackgroundColor)
    ButtonManager.monitor.clear()
    ButtonManager.drawAll()

    fireEvent(control, "closed")

    return true
end

function ButtonManager.setRootBackgroundColor(color)
    ButtonManager.rootBackgroundColor = color
end

function ButtonManager.toggleDropdown(id)
    if ButtonManager.activeDropdown and ButtonManager.activeDropdown.id == id then
        ButtonManager.closeDropdown()
    else
        ButtonManager.openDropdown(id)
    end
end

function ButtonManager.getSelectedOption(id)
    local control = getControl(id)

    if not control or control.type ~= "dropdown" or not control.selected then
        return nil
    end

    return control.options[control.selected], control.selected
end

-- Computes each tab's width. With no padding (the default), this is the
-- exact original behavior: split the control's width evenly by tab count.
-- With padding set, each tab instead gets at least #text + 2*padding, and
-- any leftover width is shared out evenly so the tabs still fill the whole
-- control -- unless there isn't enough room for that, in which case it
-- falls back to the even split. Shared with tabsClick via control.tabWidths
-- so hit-testing always matches what was actually drawn.
local function getTabsLayout(control)
    local width = control.absoluteX2 - control.absoluteX1 + 1
    local tabCount = #control.tabs
    local padding = control.padding or 0

    local widths = {}

    local function evenSplit()
        local tabWidth = math.floor(width / tabCount)

        for i = 1, tabCount do
            widths[i] = tabWidth
        end
    end

    if padding <= 0 then
        evenSplit()
        return widths
    end

    local minWidths = {}
    local totalMin = 0

    for i, tab in ipairs(control.tabs) do
        local w = #tab.text + padding * 2

        minWidths[i] = w
        totalMin = totalMin + w
    end

    if totalMin > width then
        -- Not enough room to honor the padding at all -- fall back rather
        -- than producing degenerate (possibly negative) widths.
        evenSplit()
        return widths
    end

    local extra = width - totalMin
    local base = math.floor(extra / tabCount)
    local remainder = extra - base * tabCount

    for i = 1, tabCount do
        -- Spread the leftover-division remainder across the first few
        -- tabs so the widths always sum to exactly `width`.
        widths[i] = minWidths[i] + base + (i <= remainder and 1 or 0)
    end

    return widths
end

local function drawTabs(control)
    local mon = ButtonManager.monitor

    local x1 = control.absoluteX1
    local y1 = control.absoluteY1

    local widths = getTabsLayout(control)
    control.tabWidths = widths

    local left = x1

    for i, tab in ipairs(control.tabs) do
        local w = widths[i]

        local selected = i == control.selected

        mon.setCursorPos(left, y1)

        if selected then
            mon.setBackgroundColor(control.selectedColor or themeColor("tabs", "selected", colors.white))
            mon.setTextColor(control.selectedTextColor or themeColor("tabs", "selectedText", colors.black))
        else
            mon.setBackgroundColor(control.tabColor or themeColor("tabs", "tab", colors.gray))
            mon.setTextColor(control.tabTextColor or themeColor("tabs", "tabText", colors.white))
        end

        mon.write(string.rep(" ", w))

        local text = tab.text

        if #text > w then
            text = text:sub(1, w)
        end

        mon.setCursorPos(left + math.max(0, math.floor((w - #text) / 2)), y1)

        mon.write(text)

        left = left + w
    end
end

renderers.tabs = drawTabs

local function drawList(control)
    local mon = ButtonManager.monitor

    local x1, y1, x2, y2 = control.absoluteX1, control.absoluteY1, control.absoluteX2, control.absoluteY2

    local width = x2 - x1 + 1
    local height = y2 - y1 + 1

    local items = control.items or {}
    local total = #items

    local needsScroll = total > height and height >= 3

    local itemStartY = y1
    local itemRows = height

    if needsScroll then
        itemStartY = y1 + 1
        itemRows = height - 2
    end

    -- Clamp scrollOffset so we never scroll past the last page of items.
    local maxOffset = math.max(0, total - itemRows)
    control.scrollOffset = math.max(0, math.min(control.scrollOffset or 0, maxOffset))

    if needsScroll then
        mon.setCursorPos(x1, y1)
        mon.setBackgroundColor(control.scrollIndicatorColor or themeColor("list", "scrollIndicator", colors.gray))
        mon.setTextColor(control.scrollIndicatorTextColor or themeColor("list", "scrollIndicatorText", colors.white))

        if control.scrollOffset > 0 then
            mon.write("^" .. string.rep(" ", width - 1))
        else
            mon.write(string.rep(" ", width))
        end
    end

    for row = 1, itemRows do
        local index = control.scrollOffset + row
        local y = itemStartY + row - 1
        local item = items[index]

        mon.setCursorPos(x1, y)

        if item then
            if control.selectable and index == control.selected then
                mon.setBackgroundColor(control.selectedItemColor or themeColor("list", "selectedItem", colors.lightBlue))
                mon.setTextColor(control.selectedItemTextColor or themeColor("list", "selectedItemText", colors.black))
            else
                mon.setBackgroundColor(control.itemColor or themeColor("list", "item", colors.black))
                -- Optional per-row text colour: control.itemColors[index]
                -- (unselected rows only; absent = the normal list colour).
                mon.setTextColor((control.itemColors and control.itemColors[index])
                    or control.itemTextColor or themeColor("list", "itemText", colors.white))
            end

            local text = tostring(item)

            if #text > width then
                text = text:sub(1, width)
            end

            mon.write(text .. string.rep(" ", width - #text))
        else
            mon.setBackgroundColor(control.itemColor or themeColor("list", "item", colors.black))
            mon.write(string.rep(" ", width))
        end
    end

    if needsScroll then
        mon.setCursorPos(x1, y2)
        mon.setBackgroundColor(control.scrollIndicatorColor or themeColor("list", "scrollIndicator", colors.gray))
        mon.setTextColor(control.scrollIndicatorTextColor or themeColor("list", "scrollIndicatorText", colors.white))

        if (control.scrollOffset + itemRows) < total then
            mon.write("v" .. string.rep(" ", width - 1))
        else
            mon.write(string.rep(" ", width))
        end
    end
end

renderers.list = drawList

-- True if the list's current scroll position is already showing the last
-- page of items (or doesn't need to scroll at all). Used by appendListItem
-- to decide whether adding a new item should pull the view along with it.
local function isListNearBottom(control)
    local y1, y2 = control.absoluteY1, control.absoluteY2
    local height = y2 - y1 + 1
    local total = #(control.items or {})

    local needsScroll = total > height and height >= 3
    local itemRows = needsScroll and (height - 2) or height

    local maxOffset = math.max(0, total - itemRows)

    return (control.scrollOffset or 0) >= maxOffset
end

function ButtonManager.appendListItem(id, item)
    local control = getControl(id)

    if not control or control.type ~= "list" then
        return false
    end

    -- Check BEFORE inserting: if the view was already at the bottom (or
    -- didn't need to scroll yet), follow the new item. If the user had
    -- scrolled up to read older entries, leave their position alone.
    local wasAtBottom = isListNearBottom(control)

    table.insert(control.items, item)

    if control.autoScroll ~= false and wasAtBottom then
        control.scrollOffset = math.huge -- clamped down to the real max by drawList
    end

    invalidate(control)

    return true
end

function ButtonManager.setListAutoScroll(id, enabled)
    local control = getControl(id)

    if not control or control.type ~= "list" then
        return false
    end

    control.autoScroll = enabled

    return true
end

function ButtonManager.setListItems(id, items)
    local control = getControl(id)

    if not control or control.type ~= "list" then
        return false
    end

    control.items = items
    control.scrollOffset = 0
    control.selected = nil

    invalidate(control)

    return true
end

function ButtonManager.scrollList(id, delta)
    local control = getControl(id)

    if not control or control.type ~= "list" then
        return false
    end

    control.scrollOffset = (control.scrollOffset or 0) + delta

    invalidate(control)

    return true
end

function ButtonManager.getSelectedItem(id)
    local control = getControl(id)

    if not control or control.type ~= "list" or not control.selected then
        return nil
    end

    return control.items[control.selected], control.selected
end

local function drawControl(control)
    if control.__removed or not control.visible then
        return
    end

    local renderer = renderers[control.type]

    if renderer then
        renderer(control)
    end

    if control.children then
        table.sort(
            control.children,
            function(a, b)
                return (a.layer or 0) < (b.layer or 0)
            end
        )

        for _, child in ipairs(control.children) do
            drawControl(child)
        end
    end
end

function ButtonManager.drawAll()
    table.sort(
        ButtonManager.controls,
        function(a, b)
            return (a.layer or 0) < (b.layer or 0)
        end
    )

    for _, control in ipairs(ButtonManager.controls) do
        drawControl(control)
    end
end

function fireEvent(control, eventName, ...)
    if not control.events then
        return
    end

    local handlers = control.events[eventName]

    if not handlers then
        return
    end

    for _, handler in ipairs(handlers) do
        handler(control, ...)
    end
end

function invalidate(control)
    if control.__removed then
        -- The control was detached (ButtonManager.removeControl) since
        -- whatever queued this invalidate call was set up -- most commonly
        -- a momentary button's own click handler removing it, followed by
        -- buttonClick's post-click reset trying to redraw it. Removal
        -- already did a full clear+redraw without this control, so drawing
        -- it now would just paint a stale ghost back onto the screen.
        return
    end

    if ButtonManager.batchDepth > 0 then
        ButtonManager.dirtyControls[control] = true
    elseif ButtonManager.activeModal then
        -- A modal is covering part of the screen. Drawing just this one
        -- control could paint over the modal if their bounds overlap, so
        -- redraw everything instead (the modal has the highest layer and
        -- is drawn last, so it stays on top).
        ButtonManager.drawAll()
    else
        drawControl(control)
    end
end

function ButtonManager.update()
    if ButtonManager.activeModal then
        -- Same reasoning as invalidate(): with a modal open, a batch of
        -- individually-redrawn dirty controls could each punch a hole in
        -- it. One full redraw covers every pending change at once.
        ButtonManager.drawAll()
    else
        for control in pairs(ButtonManager.dirtyControls) do
            drawControl(control)
        end
    end

    ButtonManager.dirtyControls = {}
end

local function inside(control, x, y)
    local x1, y1, x2, y2 = control.absoluteX1, control.absoluteY1, control.absoluteX2, control.absoluteY2

    return x >= x1 and x <= x2 and y >= y1 and y <= y2
end

local function findClicked(control, x, y)
    if not isActuallyVisible(control) then
        return nil
    end

    if control.children then
        -- Search children first (front to back)
        for i = #control.children, 1, -1 do
            local result = findClicked(control.children[i], x, y)

            if result then
                return result
            end
        end
    end

    local clickableTypes = {
        button = true,
        tabs = true,
        checkbox = true,
        slider = true,
        dropdown = true,
        list = true
    }

    local isClickable = clickableTypes[control.type] or (control.type == "panel" and control.clickable)

    if isClickable and control.enabled ~= false and inside(control, x, y) then
        return control
    end

    return nil
end

function ButtonManager.setTab(id, index)
    local control = getControl(id)

    if not control then
        return false
    end

    if control.selected == index then
        return true
    end

    control.selected = index

    ------------------------------------------------
    -- Hide all panels
    ------------------------------------------------

    for _, tab in ipairs(control.tabs) do
        ButtonManager.hide(tab.panel)
    end

    ------------------------------------------------
    -- Show selected panel
    ------------------------------------------------

    ButtonManager.show(control.tabs[index].panel)

    invalidate(control)

    fireEvent(control, "tabChanged", index, control.tabs[index])

    return true
end

local function buttonClick(control)
    if control.toggle ~= false then
        control.state = not control.state
        invalidate(control)
        fireEvent(control, "toggle", control.state)
    else
        control.state = true
        invalidate(control)
    end

    fireEvent(control, "click")

    if control.toggle == false then
        control.state = false
        invalidate(control)
    end
end

clickHandlers.button = buttonClick

local function checkboxClick(control)
    control.state = not control.state

    invalidate(control)

    fireEvent(control, "toggle", control.state)
    fireEvent(control, "click")

    if control.callback then
        control.callback(control)
    end
end

clickHandlers.checkbox = checkboxClick

local function tabsClick(control, touchX)
    local widths = control.tabWidths or getTabsLayout(control)

    local x = control.absoluteX1

    for i = 1, #control.tabs do
        local w = widths[i] or 0

        if touchX >= x and touchX < x + w then
            ButtonManager.setTab(control.id, i)
            return
        end

        x = x + w
    end
end

clickHandlers.tabs = tabsClick

local function sliderClick(control, touchX)
    if control.enabled == false then
        return
    end

    local x1 = control.absoluteX1
    local width = control.absoluteX2 - x1 + 1

    local percent = math.max(0, math.min((touchX - x1) / math.max(1, width - 1), 1))

    local raw = control.min + percent * (control.max - control.min)

    local step = control.step or 1

    if step > 0 then
        raw = control.min + math.floor((raw - control.min) / step + 0.5) * step
    end

    local old = control.value

    control.value = math.max(control.min, math.min(raw, control.max))

    invalidate(control)

    fireEvent(control, "sliderChanged", control.value, old)
    fireEvent(control, "valueChanged", control.value, old)
end

clickHandlers.slider = sliderClick

local function dropdownClick(control)
    if control.enabled == false then
        return
    end

    ButtonManager.openDropdown(control.id)
end

clickHandlers.dropdown = dropdownClick

local function listClick(control, touchX, touchY)
    if control.enabled == false then
        return
    end

    local y1, y2 = control.absoluteY1, control.absoluteY2
    local height = y2 - y1 + 1
    local total = #(control.items or {})

    local needsScroll = total > height and height >= 3

    local itemStartY = y1
    local itemRows = height

    if needsScroll then
        itemStartY = y1 + 1
        itemRows = height - 2

        if touchY == y1 then
            ButtonManager.scrollList(control.id, -1)
            return
        elseif touchY == y2 then
            ButtonManager.scrollList(control.id, 1)
            return
        end
    end

    if not control.selectable then
        return
    end

    local index = control.scrollOffset + (touchY - itemStartY) + 1

    if control.items[index] then
        local old = control.selected

        control.selected = index

        invalidate(control)

        fireEvent(control, "itemSelected", index, control.items[index], old)
        fireEvent(control, "valueChanged", index, old)
    end
end

clickHandlers.list = listClick

local function panelClick(control)
    fireEvent(control, "click")

    if control.callback then
        control.callback(control)
    end
end

clickHandlers.panel = panelClick

function ButtonManager.handleClick(x, y)
    if ButtonManager.activeDropdown then
        local control = ButtonManager.activeDropdown

        local optionsX1, optionsX2 = control.absoluteX1, control.absoluteX2
        local optionsY1 = control.optionsStartY or (control.absoluteY2 + 1)
        local optionsVisibleCount = control.optionsVisibleCount or #control.options
        local optionsY2 = optionsY1 + optionsVisibleCount - 1

        if x >= optionsX1 and x <= optionsX2 and y >= optionsY1 and y <= optionsY2 then
            local index = y - optionsY1 + 1

            if control.options[index] then
                local old = control.selected

                control.selected = index

                fireEvent(control, "changed", index, control.options[index], old)
                fireEvent(control, "valueChanged", index, old)
            end
        end

        ButtonManager.closeDropdown()

        return control
    end

    local clicked

    if ButtonManager.activeModal then
        clicked = findClicked(ButtonManager.activeModal, x, y)

        if not clicked then
            return nil
        end
    else
        for i = #ButtonManager.controls, 1, -1 do
            clicked = findClicked(ButtonManager.controls[i], x, y)

            if clicked then
                break
            end
        end

        if not clicked then
            return nil
        end
    end

    local handler = clickHandlers[clicked.type]

    if handler then
        handler(clicked, x, y)
    end

    if clicked.closeModal then
        ButtonManager.closeModal()
    end

    return clicked
end

function ButtonManager.getState(id)
    local control = getControl(id)

    if control and control.type == "button" then
        return control.state
    end

    return nil
end

local interactiveTypes = {
    button = true,
    checkbox = true,
    tabs = true,
    slider = true,
    dropdown = true,
    list = true
}

function ButtonManager.setEnabled(id, enabled)
    local control = getControl(id)

    if control and interactiveTypes[control.type] then
        control.enabled = enabled

        invalidate(control)

        fireEvent(control, "enabledChanged", enabled)

        return true
    end

    return false
end

function ButtonManager.isEnabled(id)
    local control = getControl(id)

    if not control then
        return false
    end

    if interactiveTypes[control.type] then
        return control.enabled ~= false
    end

    return false
end

local function forEachControl(list, callback)
    table.sort(
        list,
        function(a, b)
            return (a.layer or 0) < (b.layer or 0)
        end
    )

    for _, control in ipairs(list) do
        callback(control)

        if control.children then
            forEachControl(control.children, callback)
        end
    end
end

local function setVisibleRecursive(control, visible)
    control.visible = visible

    if control.children then
        for _, child in ipairs(control.children) do
            setVisibleRecursive(child, visible)
        end
    end
end

function ButtonManager.show(id)
    return ButtonManager.setVisible(id, true)
end

function ButtonManager.hide(id)
    return ButtonManager.setVisible(id, false)
end

-- Maps a control type to the property that holds its "value" for
-- persistence purposes, and (where one exists) the property holding its
-- original/default value to fall back to when a saved value isn't used.
local persistableTypes = {
    button = { field = "state", defaultField = "defaultState" },
    checkbox = { field = "state", defaultField = "defaultChecked" },
    tabs = { field = "selected" },
    slider = { field = "value" },
    dropdown = { field = "selected" },
    list = { field = "selected" }
}

function ButtonManager.save(filename)
    local data = {}

    forEachControl(
        ButtonManager.controls,
        function(control)
            local info = persistableTypes[control.type]
            local isInteractive = interactiveTypes[control.type]

            if (info or isInteractive) and control.id and control.rememberState ~= false then
                local entry = {}

                if info then
                    entry.value = control[info.field]
                end

                -- Persisted independently of `value` -- a control can have
                -- a saveable value, an enabled flag, both, or (for label/
                -- panel/progress, which aren't in persistableTypes at all)
                -- neither.
                if isInteractive then
                    entry.enabled = control.enabled
                end

                if next(entry) ~= nil then
                    data[control.id] = entry
                end
            end
        end
    )

    save(filename, data)
end

function ButtonManager.load(filename)
    local states = load(filename, {})

    forEachControl(
        ButtonManager.controls,
        function(control)
            local info = persistableTypes[control.type]
            local isInteractive = interactiveTypes[control.type]
            local saved = control.id and states[control.id]

            -- Restore `enabled` first and independently of the main value
            -- below -- a control can be disabled regardless of whether its
            -- type has a persistable value at all.
            if isInteractive and control.rememberState ~= false
                and saved and saved.enabled ~= nil and saved.enabled ~= control.enabled then
                control.enabled = saved.enabled

                invalidate(control)

                if control.fireOnLoad ~= false then
                    fireEvent(control, "enabledChanged", saved.enabled)
                end
            end

            if info then
                local value
                local hasValue = true

                if control.rememberState == false then
                    if info.defaultField then
                        value = control[info.defaultField]
                    else
                        -- Types without a tracked default (tabs/slider/
                        -- dropdown/list) simply keep whatever value they
                        -- already had from init.
                        hasValue = false
                    end
                elseif saved and saved.value ~= nil then
                    value = saved.value
                elseif info.defaultField then
                    value = control[info.defaultField]
                else
                    hasValue = false
                end

                if hasValue then
                    if control.type == "tabs" then
                        -- setTab has side effects (hiding every other tab's
                        -- panel, showing the restored one) that a plain
                        -- field assignment would skip entirely, leaving
                        -- the panels stuck on whatever was hardcoded as
                        -- visible=true/false in the control tree.
                        local previousSelected = control.selected
                        control.selected = nil -- forces setTab to treat this as a real change
                        ButtonManager.setTab(control.id, value or previousSelected)
                    else
                        local old = control[info.field]

                        control[info.field] = value

                        -- Re-fire the same event real interaction would, so
                        -- any app logic wired to it (e.g. a button's
                        -- "toggle" handler disabling other controls)
                        -- reapplies after a restart, instead of only the
                        -- raw property being restored with no side effects.
                        -- NOTE: for this to actually reach anything, event
                        -- handlers must be registered with ButtonManager.on
                        -- BEFORE calling load(). Opt a specific control out
                        -- with `fireOnLoad = false` on its definition.
                        if control.fireOnLoad ~= false and value ~= old then
                            if control.type == "button" or control.type == "checkbox" then
                                fireEvent(control, "toggle", value)
                            elseif control.type == "slider" then
                                fireEvent(control, "sliderChanged", value, old)
                            elseif control.type == "dropdown" then
                                fireEvent(control, "changed", value, control.options[value], old)
                            end

                            fireEvent(control, "valueChanged", value, old)
                        end
                    end
                end
            end
        end
    )
end

-- APIS

function ButtonManager.on(id, eventName, handler)
    local control = getControl(id)

    if not control then
        return false
    end

    control.events = control.events or {}
    control.events[eventName] = control.events[eventName] or {}

    table.insert(control.events[eventName], handler)

    return true
end

function ButtonManager.off(id, eventName, handler)
    local control = getControl(id)

    if not control or not control.events then
        return false
    end

    local handlers = control.events[eventName]

    if not handlers then
        return false
    end

    for i, fn in ipairs(handlers) do
        if fn == handler then
            table.remove(handlers, i)
            return true
        end
    end

    return false
end

function ButtonManager.isVisible(id)
    local control = getControl(id)

    if not control then
        return false
    end

    if control then
        return control.visible
    end

    return false
end

function ButtonManager.getText(id)
    local control = getControl(id)

    if not control then
        return false
    end

    if control then
        return control.text
    end
end

function ButtonManager.setBackgroundColor(id, color)
    local control = getControl(id)

    if not control then
        return false
    end

    if control then
        control.backgroundColor = color

        invalidate(control)
    end
end

function ButtonManager.setBorderColor(id, color)
    local control = getControl(id)

    if not control then
        return false
    end

    if control then
        control.borderColor = color

        invalidate(control)
    end
end

function ButtonManager.setTextColor(id, color)
    local control = getControl(id)

    if not control then
        return false
    end

    if control then
        control.textColor = color

        invalidate(control)
    end
end

function ButtonManager.setProperty(id, property, value)
    local control = getControl(id)

    if not control then
        return false
    end

    if control then
        control[property] = value

        invalidate(control)
    end
end

function ButtonManager.setCallback(id, callback)
    local control = getControl(id)

    if not control then
        return false
    end

    if control then
        control.callback = callback
    end
end

function ButtonManager.getControl(id)
    return getControl(id)
end

function ButtonManager.toggle(id)
    local control = getControl(id)

    if not control then
        return false
    end

    if control and control.type == "button" then
        control.state = not control.state

        invalidate(control)
    end
end

function ButtonManager.redraw(id)
    local control = getControl(id)

    if not control then
        return false
    end

    if control then
        invalidate(control)
    end
end

function ButtonManager.updateControl(id, properties)
    local control = getControl(id)

    if not control then
        return false
    end

    for key, value in pairs(properties) do
        control[key] = value
    end

    invalidate(control)

    return true
end

function ButtonManager.showModal(id)
    local control = getControl(id)

    if not control then
        return false
    end

    if control.type ~= "panel" then
        error("Only panels can be modals.")
    end

    if not control.modal then
        error("Panel '" .. id .. "' is not marked as a modal.")
    end

    control.visible = true

    ButtonManager.activeModal = control

    ButtonManager.drawAll()

    fireEvent(control, "opened")

    return true
end

function ButtonManager.closeModal()
    if not ButtonManager.activeModal then
        return false
    end

    local modal = ButtonManager.activeModal

    modal.visible = false

    ButtonManager.activeModal = nil

    ButtonManager.drawAll()

    fireEvent(modal, "closed")

    return true
end

function ButtonManager.getActiveModal()
    if ButtonManager.activeModal then
        return ButtonManager.activeModal.id
    end

    return nil
end

local confirmCounter = 0

-- Builds a throwaway "are you sure?" modal with Yes/No buttons, shows it,
-- and calls onYes or onNo depending on the answer. The modal (and its
-- children) are fully removed from the tree afterward via removeControl,
-- so repeated confirm() calls don't leave orphaned controls behind or
-- collide on id. Optional 4th argument overrides: { yesText, noText, width }.
function ButtonManager.confirm(message, onYes, onNo, opts)
    opts = opts or {}

    confirmCounter = confirmCounter + 1
    local id = "__confirm_" .. confirmCounter

    local monitorWidth, monitorHeight = ButtonManager.monitor.getSize()

    local width = opts.width or math.min(monitorWidth - 4, math.max(20, #message + 4))
    local height = 9

    local x1 = math.max(2, math.floor((monitorWidth - width) / 2))
    local y1 = math.max(2, math.floor((monitorHeight - height) / 2))
    local x2 = math.min(monitorWidth - 1, x1 + width - 1)
    local y2 = math.min(monitorHeight - 1, y1 + height - 1)

    local outerWidth = x2 - x1 + 1
    local outerHeight = y2 - y1 + 1

    -- The modal has border=true. getAbsoluteBounds() shifts a bordered
    -- parent's children inward automatically, but only on the LEFT/TOP
    -- (via `parent.x1/y1 + border` in the offset) -- nothing stops a child
    -- from choosing an x2/y2 that lands on or past the parent's own
    -- right/bottom border, which draws it outside the box. With a
    -- 1-column/row margin inside the border on each side, the safe
    -- relative range is 1 .. outerWidth-4 (horizontally) and 1 ..
    -- outerHeight-4 (vertically) -- outerWidth/outerHeight-3 would land
    -- exactly on the last interior column/row with zero margin.
    --
    -- outerHeight is computed from the actual (possibly monitor-edge-
    -- clamped) y1/y2 above, not the requested `height`, so this still
    -- holds even if the modal had to shrink to fit a small monitor.
    local contentX1 = 1
    local contentX2 = math.max(contentX1, outerWidth - 4)
    local contentWidth = contentX2 - contentX1 + 1

    local contentY1 = 1
    local contentY2 = math.max(contentY1, outerHeight - 4)

    local halfWidth = math.floor(contentWidth / 2)
    local yesX2 = contentX1 + math.max(1, halfWidth - 2)
    local noX1 = math.min(contentX2, yesX2 + 2)

    -- Buttons always sit on the last safe content row (a single row is
    -- enough for a borderless button); the message gets everything above
    -- that, minus one blank row as a gap where there's room for one.
    local buttonY = contentY2
    local messageY2 = math.max(contentY1, buttonY - 2)

    local function cleanup()
        -- removeControl already clears activeModal (it's part of the
        -- control tree being detached) and does the full clear+redraw
        -- needed to erase the modal, so there's no need to also call
        -- closeModal() here.
        ButtonManager.removeControl(id)
    end

    local modalDef = {
        id = id,
        type = "panel",
        modal = true,
        visible = false,
        border = true,
        x1 = x1, y1 = y1, x2 = x2, y2 = y2,
        layer = 200,
        children = {
            {
                id = id .. "_message", type = "label",
                x1 = contentX1, y1 = contentY1, x2 = contentX2, y2 = messageY2,
                text = message, layer = 200
            },
            {
                id = id .. "_yes", type = "button", toggle = false,
                x1 = contentX1, y1 = buttonY, x2 = yesX2, y2 = buttonY,
                text = opts.yesText or "Yes", layer = 200,
                callback = function()
                    cleanup()

                    if onYes then
                        onYes()
                    end
                end
            },
            {
                id = id .. "_no", type = "button", toggle = false,
                x1 = noX1, y1 = buttonY, x2 = contentX2, y2 = buttonY,
                text = opts.noText or "No", layer = 200,
                callback = function()
                    cleanup()

                    if onNo then
                        onNo()
                    end
                end
            }
        }
    }

    local ok, err = ButtonManager.addControl(nil, modalDef)

    if not ok then
        return false, err
    end

    ButtonManager.showModal(id)

    return true
end

function ButtonManager.isModalOpen()
    return ButtonManager.activeModal ~= nil
end

function ButtonManager.toggleModal(id)
    if ButtonManager.activeModal then
        ButtonManager.closeModal()
    else
        ButtonManager.showModal(id)
    end
end

function ButtonManager.setVisible(id, visible)
    local control = getControl(id)

    if not control then
        return false
    end

    if control.visible == visible then
        return true
    end

    setVisibleRecursive(control, visible)

    fireEvent(control, "visibilityChanged", visible)

    if visible then
        fireEvent(control, "shown")
    else
        fireEvent(control, "hidden")
    end

    if control.modal then
        if visible then
            ButtonManager.activeModal = control
        elseif ButtonManager.activeModal == control then
            ButtonManager.activeModal = nil
        end

        ButtonManager.drawAll()
    elseif visible then
        invalidate(control)
    else
        -- Something underneath may now be exposed.
        ButtonManager.drawAll()
    end

    return true
end

function ButtonManager.emit(id, eventName, ...)
    local control = getControl(id)

    if control then
        fireEvent(control, eventName, ...)
    end
end

function ButtonManager.setProgress(id, value)
    local control = getControl(id)

    if control and control.type == "progress" then
        local old = control.value

        control.value = math.max(0, math.min(value, control.max))

        invalidate(control)

        fireEvent(control, "progressChanged", control.value, old)
        fireEvent(control, "valueChanged", control.value, old)
    end
end

function ButtonManager.getProgress(id)
    local control = getControl(id)

    if control and control.type == "progress" then
        return control.value
    end
end

function ButtonManager.setSlider(id, value)
    local control = getControl(id)

    if not control or control.type ~= "slider" then
        return false
    end

    local old = control.value

    control.value = math.max(control.min, math.min(value, control.max))

    invalidate(control)

    fireEvent(control, "sliderChanged", control.value, old)
    fireEvent(control, "valueChanged", control.value, old)

    return true
end

function ButtonManager.getSlider(id)
    local control = getControl(id)

    if control and control.type == "slider" then
        return control.value
    end

    return nil
end

function ButtonManager.incrementProgress(id, amount)
    local control = getControl(id)

    if control and control.type == "progress" then
        local old = control.value

        control.value = math.max(0, math.min(control.value + amount, control.max))

        invalidate(control)

        fireEvent(control, "progressChanged", control.value, old)
        fireEvent(control, "valueChanged", control.value, old)
    end
end

function ButtonManager.setValue(id, value)
    local control = getControl(id)

    if not control then
        return false
    end

    local oldValue = ButtonManager.getValue(id)

    if control.type == "button" then
        control.state = value
    elseif control.type == "checkbox" then
        control.state = value
    elseif control.type == "tabs" then
        control.selected = value
    elseif control.type == "progress" then
        control.value = value
    elseif control.type == "slider" then
        control.value = math.max(control.min, math.min(value, control.max))
    elseif control.type == "dropdown" then
        control.selected = value
    elseif control.type == "list" then
        control.selected = value
    else
        return false
    end

    invalidate(control)

    fireEvent(control, "valueChanged", value, oldValue)

    return true
end

function ButtonManager.getValue(id, value)
    local control = getControl(id)

    if not control then
        return nil
    end

    if control.type == "button" then
        return control.state
    elseif control.type == "checkbox" then
        return control.state
    elseif control.type == "tabs" then
        return control.selected
    elseif control.type == "progress" then
        return control.value
    elseif control.type == "slider" then
        return control.value
    elseif control.type == "dropdown" then
        return control.selected
    elseif control.type == "list" then
        return control.selected
    else
        return nil
    end
end

    return ButtonManager

end -- createButtonManagerInstance

-- `require("ButtonManager")` returns this default instance directly, so
-- existing scripts using it as a singleton (ButtonManager.init(...), etc.)
-- keep working unchanged. Call ButtonManager.new() to create a second,
-- fully independent instance -- e.g. for a UI on a different monitor --
-- with its own controls, theme, monitor reference, and modal/dropdown state.
local defaultInstance = createButtonManagerInstance()

defaultInstance.new = createButtonManagerInstance

return defaultInstance
