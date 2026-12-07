--
-- Hammerspoon Config
-- All hotkeys use alt+shift as the modifier
-- Master toggle via menubar icon (hammer/stop)
--

require("hs.ipc") -- first of all: the `hs` CLI must work even when a module below fails to load
require("modules.stallprof") -- first: times every callback / sync call the modules below set up (>500 ms → deck-slow.log)
require("modules.axskip") -- before any window code: skip apps that never answer AX (Herdr Core froze HS + keyboard)
require("modules.allbars") -- before any widget: records each menubar for pal's menubar folder
local guard       = require("modules.guard")
local windows     = require("modules.windows")
local apps        = require("modules.apps")
local audio       = require("modules.audio")
local clipboard   = require("modules.clipboard")
local system      = require("modules.system")
local sidecar     = require("modules.sidecar")
local mirror      = require("modules.mirror")
local palette     = require("modules.palette")
local keyboard    = require("modules.keyboard")
local cheatsheets = require("modules.cheatsheets")
local mousefinder = require("modules.mousefinder")
local scratchpad  = require("modules.scratchpad")
local brightness  = require("modules.brightness")
local notetaker   = require("modules.notetaker")
local gitpanel    = require("modules.gitpanel")
local launcher    = require("modules.launcher")
local pomodoro    = require("modules.pomodoro")
local screenshot  = require("modules.screenshot")
local dropdown    = require("modules.dropdown")
local linear      = require("modules.linear")
local todoist     = require("modules.todoist")
local bookmarks   = require("modules.bookmarks")
local sysmonitor  = require("modules.sysmonitor")
local paperwm     = require("modules.paperwm")
local paperwmui   = require("modules.paperwmui")
local focusborder = require("modules.focusborder")
local paperwmfit  = require("modules.paperwmfit")

-- `hs -c "..."` CLI (binary comes from the hammerspoon brew formula)

-- ─── ESP32 deck ────────────────────────────────────────────────
-- HTTP :7777 for the ESP32-C5 touch board. Started first and in pcall: an error further down
-- (PaperWM, a module) must not take the board offline with it.
local deckOk, deckErr = pcall(function() require("modules.deck").start() end)
if not deckOk then print("deck: failed to start: " .. tostring(deckErr)) end

-- ─── Master toggle (integrated into sysmonitor menubar) ─────────
guard.start(true)

-- ─── Hyper modifier ─────────────────────────────────────────────
local hyper = { "alt", "shift" }

-- ─── App Launchers ──────────────────────────────────────────────
-- ` (backtick) = dropdown terminal (Quake-style Ghostty)
guard.bind(hyper, "`", dropdown.toggle)
guard.bind(hyper, "G", apps.toggle("Ghostty"))
guard.bind(hyper, "B", apps.toggle("Thorium"))
guard.bind(hyper, "S", apps.toggle("Safari"))

-- ─── Window Management ─────────────────────────────────────────
-- Halves
guard.bind(hyper, "Left",  windows.move("left_half"))
guard.bind(hyper, "Right", windows.move("right_half"))
guard.bind(hyper, "Up",    windows.maximize)
guard.bind(hyper, "Down",  windows.center)

-- Thirds (use ctrl+alt+shift for less common layouts)
local hyper2 = { "ctrl", "alt", "shift" }
guard.bind(hyper2, "Left",  windows.move("left_third"))
guard.bind(hyper2, "Right", windows.move("right_third"))
guard.bind(hyper2, "Up",    windows.move("left_two_thirds"))
guard.bind(hyper2, "Down",  windows.move("right_two_thirds"))

-- Move to other screen
guard.bind(hyper, "[", windows.screenLeft)
guard.bind(hyper, "]", windows.screenRight)

-- ─── PaperWM (scrollable tiling) ────────────────────────────────
-- Own chord: ctrl+alt+cmd (+shift). O = toggle tiling on/off, because while
-- tiling is on it re-tiles windows and overrides the halves/thirds above.
paperwm.start(true)
guard.bind(hyper, "O", paperwm.toggle)

-- U = flash the strip map (or unpin it); menubar shows position, e.g. 📄 3/6
paperwmui.start()
guard.bind(hyper, "U", paperwmui.show)

-- X = border around the focused window: blue when tiled, amber when floating
focusborder.start()
guard.bind(hyper, "X", focusborder.toggle)

-- Fit mode: squeeze the row to fit the screen instead of clipping at the edge
paperwmfit.start()

-- ctrl+alt+cmd+F = full WIDTH (stays in the row), and back to previous width
guard.bind({ "ctrl", "alt", "cmd" }, "F", paperwmui.toggleFullWidth)

-- ctrl+alt+cmd+Return = full SCREEN for the focused window, and back
guard.bind({ "ctrl", "alt", "cmd" }, "return", paperwmui.toggleFullscreen)

-- ─── Clipboard ──────────────────────────────────────────────────
clipboard.start()
guard.bind(hyper, "V", clipboard.toggle)

-- Paste bypass (type clipboard contents to defeat paste-blockers)
guard.bind(hyper, "K", apps.pasteBypass)

-- ─── Audio ──────────────────────────────────────────────────────
audio.start()
guard.bind(hyper, "M", audio.toggleMute)

-- ─── System ─────────────────────────────────────────────────────
guard.bind(hyper, "L", system.toggleDarkMode)
guard.bind(hyper, "T", system.emptyTrash)
guard.bind(hyper, "P", system.togglePinchZoom)

-- ─── Displays ───────────────────────────────────────────────────
-- I = pick a display to set as main (via displayplacer)
-- N = toggle mirror <-> extended display
guard.bind(hyper, "I", sidecar.showDisplayChooser)
guard.bind(hyper, "N", sidecar.toggleMirror)

-- hyper2 (ctrl+alt+shift), because every hyper letter is already spoken for:
--   M = mirror this screen onto the iPad and back (wireless Sidecar, so the
--       iPad can be in another room); P = pick any offered device instead
-- Menubar: 📱 idle / 🪞 attached / ⏳ connecting, click for mirror/extend/disconnect
guard.bind(hyper2, "M", function() mirror.toggleDefault("mirror") end)
guard.bind(hyper2, "P", mirror.showChooser)
mirror.startWidget()

-- ─── Command palette / cheatsheet ───────────────────────────────
--
-- ONE key to remember. Everything else in this file is reachable through it —
-- by category, or by typing a name, a chord or a module — so nothing has to be
-- memorised twice. Space, to join the other two pickers: alt+shift+Space is the
-- app launcher and ctrl+alt+cmd+Space jumps to a window, so the thumb stays put
-- and only the modifier says which list you want.
--
-- ctrl+alt+shift+Space = every command there is, and the cheatsheet for them
-- ctrl+alt+shift+F     = click anything by keyboard (needs to be instant, so it
--                        keeps its own chord instead of living in the palette)
guard.bind(hyper2, "Space", palette.open)
guard.bind(hyper2, "F", keyboard.clickHints)

-- ctrl+alt+cmd+Space opens the palette too. It used to be the window jumper,
-- which the Windows tab now covers — so the chord keeps meaning "show me a
-- list", and there is one list instead of two.
guard.bind({ "ctrl", "alt", "cmd" }, "Space", palette.open)
-- ctrl+alt+shift+H     = open any cheatsheet — README sections, zettelkasten
--                        sheets, and a generated one for the palette itself
guard.bind(hyper2, "H", cheatsheets.show)

-- ─── Mouse Finder ───────────────────────────────────────────────
-- F = flash crosshair at mouse position
guard.bind(hyper, "F", mousefinder.find)

-- ─── Scratchpad ─────────────────────────────────────────────────
-- J = toggle floating notepad (persists across reloads)
guard.bind(hyper, "J", scratchpad.toggle)

-- ─── Brightness ─────────────────────────────────────────────────
-- D = brightness sliders for all monitors
guard.bind(hyper, "D", brightness.toggle)

-- ─── Notetaker (Zettelkasten) ────────────────────────────────────
-- Y = daily/weekly note panel (saves to ~/zettelkasten/comb-notes/)
guard.bind(hyper, "Y", notetaker.toggle)

-- ─── Git Panel ───────────────────────────────────────────────────
-- Z = floating git panel: status, commit msg, pull/commit/push buttons
guard.bind(hyper, "Z", gitpanel.toggle)

-- ─── Launcher (command palette) ─────────────────────────────────
-- Space = app launcher + commands with fuzzy search
guard.bind(hyper, "Space", require("modules.pal").toggle) -- webview palette (pal/); chooser palette stays on hyper2/⌃⌥⌘ Space

-- ─── Bookmarks ──────────────────────────────────────────────────
-- Q = quick URL bookmarks with fuzzy search
guard.bind(hyper, "Q", bookmarks.show)

-- ─── Pomodoro ───────────────────────────────────────────────────
-- W = start/stop pomodoro timer (integrated into sysmonitor menubar)
guard.bind(hyper, "W", pomodoro.toggle)

-- ─── Screenshot + Annotate ──────────────────────────────────────
-- A = capture area, annotate with arrows/rects/text, copy
guard.bind(hyper, "A", screenshot.capture)

-- ─── Task Widgets (Linear + Todoist) ────────────────────────────
-- Menubar: "Tasks" dropdown to toggle/switch individual widgets
-- E = toggle both widgets at once
linear.start()
todoist.start(linear)
guard.bind(hyper, "E", function()
  linear.toggle()
  todoist.toggle()
end)

-- ─── Show Desktop ───────────────────────────────────────────────
-- C = toggle show desktop (minimize all / restore all)
local _minimizedWindows = {}
guard.bind(hyper, "C", function()
  if #_minimizedWindows > 0 then
    -- Restore previously minimized windows
    for _, w in ipairs(_minimizedWindows) do
      if w:isMinimized() then w:unminimize() end
    end
    _minimizedWindows = {}
  else
    -- Minimize all visible windows
    local wins = hs.window.orderedWindows()
    _minimizedWindows = wins
    for _, w in ipairs(wins) do w:minimize() end
  end
end)

-- ─── System Monitor ────────────────────────────────────────────
-- Menubar: RAM% | pomodoro | caffeine, click for processes + controls
sysmonitor.start()


-- ─── Ctrl-tap-as-Escape ────────────────────────────────────────
system.startCtrlEscape()

-- ─── Brightness on AC power ────────────────────────────────────
system.startPowerWatcher()

-- ─── Console & Reload ───────────────────────────────────────────
guard.bind(hyper, "H", hs.toggleConsole)
-- Reload is NOT guarded (always available even when disabled)
hs.hotkey.bind(hyper, "R", hs.reload)

-- ─── Shift+Backspace → Forward Delete ──────────────────────────
guard.addHotkey(hs.hotkey.bind({ "shift" }, "delete", function()
  hs.eventtap.keyStroke({}, "forwarddelete", 0)
end))

-- Stop watchers cleanly before config reload to avoid stale callbacks
hs.shutdownCallback = function()
  audio.stop()
end

hs.alert.show("🔨 Hammerspoon loaded", 1.5)
