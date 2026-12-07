-- Every Hammerspoon menu-bar widget, for pal's "menubar" folder: a full bar on a notched MacBook hides the ones that
-- don't fit, this reaches them anyway. Must load before the modules that make widgets.
local M = {}
local bars = setmetatable({}, { __mode = "k" }) -- menubar → { menu = table|fn, click = fn }
local mt = hs.getObjectMetatable("hs.menubar")
for _, k in ipairs({ "setMenu", "setClickCallback" }) do
  local orig = mt[k]
  mt[k] = function(self, v, ...)
    local e = bars[self]
    if e then e[k == "setMenu" and "menu" or "click"] = v end
    return orig(self, v, ...)
  end
end
local new = hs.menubar.new
hs.menubar.new = function(...) -- pass args as given: new(nil) is an error, new() is not
  local m = new(...)
  if m and select(1, ...) ~= false then bars[m] = {} end
  return m
end

-- the widgets left to right, as on the bar: { {title, icon (hs.image|nil), open = fn, toggle = fn, shown}, … }.
-- open() shows the widget's own native menu (submenus and all) at the mouse, the same as clicking its icon;
-- toggle() takes it off the bar (so the rest fit beside the notch) or puts it back. all = also the ones taken off.
-- shortcut: hidden widgets come back on a Hammerspoon reload; persist them by module if that gets annoying
local popup = new(false)
function M.widgets(all)
  local list = {}
  for m, e in pairs(bars) do
    local shown = m:isInMenuBar()
    if (shown or (all and e.hidden)) and (e.menu or e.click) then
      list[#list + 1] = { m = m, e = e, shown = shown, x = shown and m:frame().x or math.huge }
    end
  end
  table.sort(list, function(a, b) return a.x < b.x end)
  local out = {}
  for _, b in ipairs(list) do
    local e = b.e
    local title = b.shown and ((b.m:title() or ""):gsub("%s+", " ")) or e.title -- an off-bar item has no title
    local icon = b.shown and b.m:icon() or e.icon
    out[#out + 1] = { m = b.m, shown = b.shown, title = title, icon = icon,
      toggle = function()
        e.hidden, e.title, e.icon = b.shown, title, icon
        if b.shown then return b.m:removeFromMenuBar() end
        -- macOS drops an off-bar item's title and icon, and owners skip setTitle when nothing changed: put them back
        b.m:returnToMenuBar():setTitle(title)
        if icon then b.m:setIcon(icon) end
      end, open = function()
      if not e.menu then return e.click({}) end
      popup:setMenu(type(e.menu) == "function" and e.menu({}) or e.menu)
      popup:popupMenu(hs.mouse.absolutePosition(), true)
    end }
  end
  return out
end
return M
