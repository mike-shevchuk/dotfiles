-- axskip.lua — apps that never answer Accessibility, skipped by every window scan.
-- Herdr Core (dev.herdr.core, 2 background helpers of the Herdr app) makes each AX query wait 1.5 s, so one
-- hs.window.allWindows() took 3 s instead of ~30 ms; PaperWM's strip ran it 2–4× per window switch → 6–12 s
-- main-thread stalls, and the keyDown eventtaps (Ctrl→Esc, hotkeys) froze typing and dropped keys (04.12).
-- hs.window only skips a fixed built-in list, so allWindows is replaced by the same loop with ours added.
-- Check an app: hs -c 'local t=hs.timer.absoluteTime(); hs.application.get("X"):allWindows(); return (hs.timer.absoluteTime()-t)/1e6'
local M = {}

M.SKIP = {
  ["dev.herdr.core"] = true,
  -- hs.window's own list
  ["com.apple.WebKit.WebContent"] = true, ["com.apple.qtserver"] = true, ["com.google.Chrome.helper"] = true,
  ["org.pqrs.Karabiner-AXNotifier"] = true, ["com.adobe.PDApp.AAMUpdatesNotifier"] = true,
  ["com.adobe.csi.CS5.5ServiceManager"] = true, ["com.mcafee.McAfeeReporter"] = true,
}

hs.window.allWindows = function()
  local r = {}
  for _, app in ipairs(hs.application.runningApplications()) do
    local bid = app:bundleID() or "N/A"
    if app:kind() >= 0 and not M.SKIP[bid] then
      for _, w in ipairs(app:allWindows()) do
        if bid ~= "com.apple.finder" or w:role() == "AXWindow" then r[#r + 1] = w end -- not the desktop "window"
      end
    end
  end
  return r
end

-- window filters (PaperWM, window switcher) watch apps by name: never subscribe to it at all
hs.window.filter.ignoreAlways["Herdr Core"] = true

return M
