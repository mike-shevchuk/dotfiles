-- System Monitor Menubar Widget
-- Shows RAM, processes, pomodoro, and caffeine in one menubar item
-- Refreshes every 10 seconds (pomodoro updates every 1s via callback)

local M = {}

local pomodoro = require("modules.pomodoro")
local guard    = require("modules.guard")
local system   = require("modules.system")
local allbars  = require("modules.allbars")
local menubar
local timer
local REFRESH_INTERVAL = 10
local totalMemoryBytes = 0
local cachedRamPct = 0
local caffeineState = false
local PATH = "/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin"
local FONT = { name = "Menlo", size = 12 }

-- vm_stat / swap / ps come from one async task (M.refresh): three sync forks every 10 s could stall all of HS
local cached = {}
local function shellExec(cmd)
    if cached[cmd] then return cached[cmd] end
    return hs.execute(string.format("export PATH='%s'; %s", PATH, cmd))
end

local function utf8sub(str, n)
    str = tostring(str or "")
    local ok, len = pcall(utf8.len, str)
    if not ok or not len or len <= n then return str end
    return str:sub(1, (utf8.offset(str, n) or #str + 1) - 1) .. "…"
end

local function styled(text)
    return hs.styledtext.new(text, { font = FONT })
end

local function formatGB(bytes)
    if not bytes then return "?" end
    return string.format("%.1f GB", bytes / 1073741824)
end

local function formatMB(mb)
    if mb >= 1024 then
        return string.format("%.1f GB", mb / 1024)
    else
        return string.format("%.0f MB", mb)
    end
end

local function getMemoryUsage()
    local output = shellExec("vm_stat")
    if not output then return 0, totalMemoryBytes, {} end

    local pageSize = tonumber(output:match("page size of (%d+) bytes")) or 16384
    local active = tonumber(output:match("Pages active:%s+(%d+)")) or 0
    local inactive = tonumber(output:match("Pages inactive:%s+(%d+)")) or 0
    local wired = tonumber(output:match("Pages wired down:%s+(%d+)")) or 0
    local compressed = tonumber(output:match("Pages occupied by compressor:%s+(%d+)")) or 0
    local free = tonumber(output:match("Pages free:%s+(%d+)")) or 0
    local purgeable = tonumber(output:match("Pages purgeable:%s+(%d+)")) or 0

    local usedBytes = (active + wired + compressed) * pageSize

    local details = {
        active = active * pageSize,
        wired = wired * pageSize,
        compressed = compressed * pageSize,
        inactive = inactive * pageSize,
        free = free * pageSize,
        purgeable = purgeable * pageSize,
    }

    return usedBytes, totalMemoryBytes, details
end

local function getSwap()
    local output = shellExec("sysctl vm.swapusage")
    if not output then return nil end
    local used = output:match("used = ([%d.]+)M")
    local total = output:match("total = ([%d.]+)M")
    if used and total then
        return tonumber(used), tonumber(total)
    end
    return nil
end

local function formatUptime(etimeStr)
    if not etimeStr then return "?" end
    local days, h, m = etimeStr:match("(%d+)-(%d+):(%d+)")
    if days then return string.format("%dd %dh", tonumber(days), tonumber(h)) end
    h, m = etimeStr:match("(%d+):(%d+):%d+")
    if h then return string.format("%dh %dm", tonumber(h), tonumber(m)) end
    m = etimeStr:match("(%d+):%d+")
    if m then return string.format("%dm", tonumber(m)) end
    return etimeStr
end

-- memory tree (footprint incl. compressed + swapped; claude sessions named by tmux window): bin/topmem.py → JSON
local TOPMEM_CMD = "/usr/bin/python3 -I " .. os.getenv("HOME") .. "/.hammerspoon/bin/topmem.py"

local function getMemTree()
    local output = shellExec(TOPMEM_CMD)
    local ok, data = pcall(hs.json.decode, output or "")
    return (ok and type(data) == "table" and data.groups) or {}
end

-- apps the Mac (or this menu) needs: quitting them logs out, kills the board's Mac side, or just respawns
local KEEP_APPS = { Hammerspoon = true, Finder = true, Dock = true, SystemUIServer = true, ControlCenter = true,
    NotificationCenter = true, loginwindow = true, WindowServer = true }

local function quitApp(name)
    local app = hs.application.get(name)
    if not app then return hs.alert.show(name .. ": не знайдено (вже закрито?)", 2) end
    if hs.dialog.blockAlert("Закрити весь " .. name .. "?", "Як ⌘Q: застосунок збереже стан і закриється разом з усіма своїми процесами.", "Закрити", "Скасувати") ~= "Закрити" then return end
    app:kill()
    hs.timer.doAfter(4, function()
        local still = hs.application.get(name)
        if still and still:isRunning() and hs.dialog.blockAlert(name .. " не закрився за 4 с", "Закрити примусово (kill -9 усіх процесів)?", "Примусово", "Скасувати") == "Примусово" then
            still:kill9()
        end
        M.refresh()
    end)
end

-- ── battery: energy hogs (top POWER column), sleep blockers, battery power mode — refreshed with the 60 s tick
local POWER_CMDS = { "top -l 2 -s 1 -o power -n 6 -stats pid,command,power", "pmset -g assertions", "pmset -g custom" }
local cachedBatt

local function battTitle()
    local pct = hs.battery.percentage()
    if not pct then return nil end
    if hs.battery.powerSource() == "AC Power" then return string.format("%s%d%%", hs.battery.isCharging() and "⚡" or "🔌", pct) end
    return string.format("%d%% %.0fW", pct, math.abs(hs.battery.watts() or 0))
end

-- the battery as a drawn icon filled to its charge (no emoji has levels); template = follows the bar's colour,
-- red under 20 % off the charger
local battIconKey
local function setBattIcon()
    local pct = hs.battery.percentage()
    local low = pct and pct < 20 and hs.battery.powerSource() ~= "AC Power"
    local key = pct and (math.floor(pct / 5) .. tostring(low)) or "none"
    if key == battIconKey then return end
    battIconKey = key
    if not pct then return menubar:setIcon(nil) end
    local col = low and { red = 1, green = 0.25, blue = 0.2 } or { white = 0 }
    local c = hs.canvas.new({ x = 0, y = 0, w = 24, h = 12 })
    c[1] = { type = "rectangle", action = "stroke", strokeColor = col, strokeWidth = 1,
        frame = { x = 0.5, y = 0.5, w = 20, h = 11 }, roundedRectRadii = { xRadius = 3, yRadius = 3 } }
    c[2] = { type = "rectangle", action = "fill", fillColor = col, frame = { x = 21.5, y = 4, w = 2, h = 4 } }
    c[3] = { type = "rectangle", action = "fill", fillColor = col,
        frame = { x = 2.5, y = 2.5, w = math.max(1, 16 * pct / 100), h = 7 }, roundedRectRadii = { xRadius = 1, yRadius = 1 } }
    menubar:setIcon(c:imageFromCanvas(), not low)
    c:delete()
end

-- fans over the SMC (bin/fans.c, built on the first refresh): "actual min max" RPM per fan
local FANS = hs.configdir .. "/bin/fans"
local FAN_CMD = string.format("[ -x %s ] || clang -O2 -framework IOKit -o %s %s.c 2>/dev/null; %s", FANS, FANS, FANS, FANS)
local function getFans()
    local fans = {}
    for ac, mn, mx in (cached[FAN_CMD] or ""):gmatch("(%-?%d+) (%-?%d+) (%-?%d+)") do
        ac, mn, mx = tonumber(ac), tonumber(mn), tonumber(mx)
        -- 0 % at the idle floor (or stopped), 100 % at max
        local pct = mx > mn and math.max(0, math.min(100, (ac - mn) / (mx - mn) * 100)) or 0
        table.insert(fans, { rpm = ac, min = mn, max = mx, pct = pct })
    end
    return fans
end
local function fanPct()
    local top = 0
    for _, f in ipairs(getFans()) do top = math.max(top, f.pct) end
    return top
end

-- kern.memorystatus_vm_pressure_level: 1 normal, 2 warning, 4 critical — the same colours Activity Monitor uses
local PRESSURE_CMD = "sysctl -n kern.memorystatus_vm_pressure_level"
local function pressureDot()
    return ({ ["2"] = "🟡", ["4"] = "🔴" })[(cached[PRESSURE_CMD] or ""):match("%d")] or "🟢"
end

local function getEnergyTop()
    -- the first top sample has no deltas: parse only the block after the LAST header
    local block = (cached[POWER_CMDS[1]] or ""):match(".*\nPID[^\n]*\n(.*)$") or ""
    local rows = {}
    for line in block:gmatch("[^\n]+") do
        local pid, name, power = line:match("^(%d+)%s+(.-)%s+([%d.]+)%+?%s*$")
        if pid then table.insert(rows, { pid = tonumber(pid), name = name, power = tonumber(power) }) end
    end
    return rows
end

local function getSleepBlockers()
    local rows = {}
    for pid, name, kind, what in (cached[POWER_CMDS[2]] or ""):gmatch("pid (%d+)%(([^)]+)%):[^\n]-(Prevent%w-Sleep) named: \"([^\"]*)\"") do
        if name ~= "powerd" then -- powerd always holds "Prevent sleep while display is on"
            table.insert(rows, { pid = tonumber(pid), name = name, display = kind:find("Display") ~= nil, what = what })
        end
    end
    return rows
end

-- pmset -b powermode: 0 auto, 1 low power, 2 high power (only the battery profile; AC stays as is)
local function battPowerMode()
    local sect = (cached[POWER_CMDS[3]] or ""):match("Battery Power:(.-)AC Power:") or ""
    return tonumber(sect:match("powermode%s+(%d)"))
end

local function killProcess(pid, name)
    local btn = hs.dialog.blockAlert(
        string.format("Kill process: %s (PID %d)?", name, pid),
        "Send SIGTERM to this process.",
        "Kill", "Cancel"
    )
    if btn ~= "Kill" then return end

    local ok = os.execute(string.format("kill -15 %d", pid))
    if ok then
        hs.alert.show(string.format("Killed %s (PID %d)", name, pid), 2)
    else
        -- SIGTERM failed, offer force kill
        local forceBtn = hs.dialog.blockAlert(
            string.format("Failed to kill %s (PID %d)", name, pid),
            "Try force kill (SIGKILL)?",
            "Force Kill", "Cancel"
        )
        if forceBtn == "Force Kill" then
            os.execute(string.format("kill -9 %d", pid))
            hs.alert.show(string.format("Force killed %s (PID %d)", name, pid), 2)
        end
    end

    hs.timer.doAfter(2, M.refresh)
end

-- Update only the menubar title (called by pomodoro every second)
-- Uses cached RAM percentage to avoid spawning vm_stat subprocess each time
local lastTitle
local function updateTitle()
    if not menubar then return end

    local parts = {}
    if cachedBatt then table.insert(parts, cachedBatt) end -- right of the drawn battery icon
    table.insert(parts, guard.enabled and "🔨" or "⛔")
    table.insert(parts, string.format("%sRAM %d%%", pressureDot(), cachedRamPct))
    local fp = fanPct()
    if fp >= 10 then table.insert(parts, string.format("🌀%d%%", fp)) end -- only when it spins up: notch space is scarce

    local pomoTitle = pomodoro.getTitle()
    if pomoTitle then
        table.insert(parts, pomoTitle)
    end

    table.insert(parts, caffeineState and "☕️" or "💤")

    local title = table.concat(parts, " | ")
    if title ~= lastTitle then lastTitle = title; menubar:setTitle(title) end -- setTitle redraws the menubar
end

local buildMenu
local REFRESH_CMDS = { "vm_stat", "sysctl vm.swapusage", PRESSURE_CMD, FAN_CMD }
-- the process table (top -l 1: ~0.6 s CPU) only every 6th tick = 60 s; the title needs just vm_stat
local TOP_EVERY, tick = 6, 0
local refreshTask
function M.refresh()
    if not menubar or (refreshTask and refreshTask:isRunning()) then return end
    local cmds = { table.unpack(REFRESH_CMDS) }
    if tick % TOP_EVERY == 0 or not cached[TOPMEM_CMD] then
        table.insert(cmds, TOPMEM_CMD)
        for _, c in ipairs(POWER_CMDS) do table.insert(cmds, c) end
    end
    tick = tick + 1
    refreshTask = hs.task.new("/bin/sh", function(_, out)
        local i = 0
        for part in ((out or "") .. "\1\n"):gmatch("(.-)\1\n") do
            i = i + 1
            if cmds[i] then cached[cmds[i]] = part end
        end
        local used, total = getMemoryUsage()
        cachedRamPct = total > 0 and math.floor(used / total * 100) or 0
        cachedBatt = battTitle()
        setBattIcon()
        updateTitle()
    end, { "-c", "export PATH='" .. PATH .. "'; " .. table.concat(cmds, "; printf '\\1\\n'; ") })
    refreshTask:start()
end

-- the menu is built only when it opens (setMenu(fn)), from the last async refresh: no styledtext every 10 s
buildMenu = function()

    local used, total, details = getMemoryUsage()
    local tree = getMemTree()
    local swapUsed, swapTotal = getSwap()

    local pct = total > 0 and math.floor(used / total * 100) or 0
    cachedRamPct = pct

    local menu = {}

    -- every widget, also the ones the notch hides: click opens its menu, ⌥-click hides it from the bar / brings it back
    local wl = {}
    for _, w in ipairs(allbars.widgets(true)) do
        if w.m ~= menubar then
            table.insert(wl, { title = (w.shown and "" or "🙈 ") .. (w.title ~= "" and w.title or "•"), image = w.icon,
                fn = function(mods) if mods.alt then w.toggle() else w.open() end end })
        end
    end
    table.insert(wl, { title = "-" })
    table.insert(wl, { title = "клік — відкрити, ⌥-клік — сховати / показати в барі", disabled = true })
    table.insert(menu, { title = string.format("▦ Усі віджети (%d, і за шторкою) →", #wl - 2), menu = wl })
    table.insert(menu, { title = "-" })

    -- Battery: status, who drains it (click → kill), who keeps the Mac awake, battery power mode
    local bpct, w, left = hs.battery.percentage(), hs.battery.watts() or 0, hs.battery.timeRemaining() or -1
    if bpct then
        local onAC = hs.battery.powerSource() == "AC Power"
        table.insert(menu, { title = styled(onAC
            and string.format("⚡ %d%%  від мережі  %+.0f Вт у батарею", bpct, w)
            or string.format("🔋 %d%%  від батареї  −%.0f Вт%s", bpct, math.abs(w),
                left > 0 and string.format("  ≈ %dг %02dхв", left // 60, left % 60) or "")), disabled = true })
        local hogs = {}
        for _, r in ipairs(getEnergyTop()) do
            -- WindowServer / launchd (pid 1) / kernel_task (pid 0): a kill logs out or panics — show, don't offer
            table.insert(hogs, { title = styled(string.format("%-28s %6.1f", utf8sub(r.name, 28), r.power)),
                disabled = r.pid <= 1 or KEEP_APPS[r.name] or false,
                fn = function() killProcess(r.pid, r.name) end })
        end
        if #hogs > 0 then
            table.insert(menu, { title = styled("  Хто їсть енергію (клік — kill) →"), menu = hogs })
        end
        local blockers = {}
        for _, b in ipairs(getSleepBlockers()) do
            -- only a bare `caffeinate` is safe to kill; system daemons (coreaudiod, runningboardd…) just show who asked
            table.insert(blockers, { title = styled(string.format("%s %-16s %s", b.display and "🖥" or "💻",
                utf8sub(b.name, 16), utf8sub(b.what, 50))), disabled = b.name ~= "caffeinate",
                fn = function() killProcess(b.pid, b.name) end })
        end
        table.insert(menu, { title = styled(string.format("  Не дають спати: %d →", #blockers)),
            menu = #blockers > 0 and blockers or nil, disabled = #blockers == 0 })
        local mode = battPowerMode()
        table.insert(menu, {
            title = mode == 1 and "🐢 Low Power від батареї: ON (клік — вимкнути)" or "🐇 Low Power від батареї: OFF (клік — увімкнути)",
            fn = function()
                -- pmset needs root: macOS asks for the admin password once per click
                hs.osascript.applescript(string.format('do shell script "pmset -b powermode %d" with administrator privileges', mode == 1 and 0 or 1))
                tick = 0; M.refresh()
            end,
        })
    end
    for i, f in ipairs(getFans()) do
        table.insert(menu, { title = styled(string.format("🌀 Вентилятор %d: %4d об/хв  %3.0f%%  (мін %d · макс %d)",
            i, f.rpm, f.pct, f.min, f.max)), disabled = true })
    end
    table.insert(menu, { title = "-" })

    -- Memory overview
    table.insert(menu, {
        title = styled(string.format("RAM:  %s / %s (%d%%)", formatGB(used), formatGB(total), pct)),
        disabled = true,
    })
    table.insert(menu, {
        title = styled(string.format("  Active: %-8s  Wired: %-8s  Compressed: %s",
            formatGB(details.active), formatGB(details.wired), formatGB(details.compressed))),
        disabled = true,
    })
    table.insert(menu, {
        title = styled(string.format("  Free:   %-8s  Inactive: %-5s  Purgeable: %s",
            formatGB(details.free), formatGB(details.inactive), formatGB(details.purgeable))),
        disabled = true,
    })

    -- Swap
    if swapUsed and swapTotal then
        local swapStr
        if swapTotal > 0 then
            swapStr = string.format("Swap: %s / %s (%.0f%%)",
                formatMB(swapUsed), formatMB(swapTotal), swapUsed / swapTotal * 100)
        else
            swapStr = "Swap: 0 MB"
        end
        table.insert(menu, { title = styled(swapStr), disabled = true })
    end

    table.insert(menu, { title = "-" })

    -- Memory tree: group → process/session → its children; click a process to kill it
    table.insert(menu, {
        title = styled(string.format("%-34s %8s %6s  %s", "ГРУПА (наведи — розгорнути)", "RAM", "CPU", "×")),
        disabled = true,
    })
    for _, g in ipairs(tree) do
        local sub = {}
        if g.desc ~= "" then table.insert(sub, { title = styled(g.desc), disabled = true }) end
        if g.taskman then
            -- only the browser knows which tab lives in which renderer: open its own task manager (⇧Esc)
            table.insert(sub, { title = "🔎 Назви вкладок → диспетчер задач браузера (⇧Esc): ПКМ по заголовку → «Process ID», звір PID", fn = function()
                local app = hs.application.find(g.name) or hs.application.launchOrFocus(g.name)
                if type(app) == "userdata" then app:activate() end
                hs.timer.doAfter(0.4, function() hs.eventtap.keyStroke({ "shift" }, "escape") end)
            end })
        end
        if g.app and not KEEP_APPS[g.name] then
            -- the whole app at once (Brave ×24 helpers): ⌘Q-style quit first, force only if it is still up
            table.insert(sub, { title = string.format("⏻ Закрити весь %s (×%d процесів, %s)", g.name, g.n, formatMB(g.kb / 1024)),
                fn = function() quitApp(g.name) end })
        end
        if #sub > 0 then table.insert(sub, { title = "-" }) end
        for _, it in ipairs(g.items) do
            local kidsMenu = {}
            for _, k in ipairs(it.kids or {}) do
                table.insert(kidsMenu, { title = styled(string.format("  %-28s %8s  ×%d", k.name, formatMB(k.kb / 1024), k.n)), disabled = true })
            end
            if #kidsMenu > 0 then table.insert(kidsMenu, { title = "-" }) end
            table.insert(kidsMenu, {
                title = string.format("Kill PID %d (%s, uptime %s)", it.pid, it.label, formatUptime(it.etime)),
                fn = function() killProcess(it.pid, it.label) end,
            })
            table.insert(sub, {
                title = styled(string.format("%-44s %8s %5.1f%%  %s", utf8sub(it.label, 44), formatMB(it.kb / 1024), it.cpu, formatUptime(it.etime))),
                menu = kidsMenu,
            })
        end
        table.insert(menu, {
            title = styled(string.format("%-34s %8s %5.1f%%  ×%d", utf8sub(g.name, 34), formatMB(g.kb / 1024), g.cpu, g.n)),
            menu = sub,
        })
    end

    -- Pomodoro section
    table.insert(menu, { title = "-" })
    table.insert(menu, { title = "Pomodoro", disabled = true })
    local pomoItems = pomodoro.getMenuItems()
    for _, item in ipairs(pomoItems) do
        table.insert(menu, item)
    end

    -- Trackpad section
    table.insert(menu, { title = "-" })
    table.insert(menu, { title = "Trackpad", disabled = true })
    table.insert(menu, {
        title = system.isPinchZoomBlocked()
            and "🤏 Pinch Zoom: BLOCKED  (click to allow)"
            or  "🤏 Pinch Zoom: allowed  (click to block)",
        fn = function()
            system.togglePinchZoom()
            M.refresh()
        end,
    })
    local currentMult = system.getScrollMultiplier()
    table.insert(menu, {
        title = string.format("↕  Scroll Speed: %.1fx  →  (slider)", currentMult),
        fn    = function() system.showScrollPanel() end,
    })
    for _, mult in ipairs({ 0.5, 1.0, 1.5, 2.0, 3.0 }) do
        table.insert(menu, {
            title = string.format("↕  Scroll %.1fx%s", mult, currentMult == mult and " ✓" or ""),
            fn = function()
                system.setScrollMultiplier(mult)
                M.refresh()
            end,
        })
    end

    -- Toggles section
    table.insert(menu, { title = "-" })
    table.insert(menu, {
        title = guard.enabled and "🔨 Hotkeys: ON (click to disable)" or "⛔ Hotkeys: OFF (click to enable)",
        fn = function()
            guard.toggle()
            updateTitle()
        end,
    })
    table.insert(menu, {
        title = caffeineState and "☕️ Caffeine: ON (click to disable)" or "💤 Caffeine: OFF (click to enable)",
        fn = function()
            caffeineState = hs.caffeinate.toggle("displayIdle")
            hs.alert.show(caffeineState and "Caffeine ON" or "Caffeine OFF", 1)
            updateTitle()
        end,
    })

    table.insert(menu, { title = "-" })
    table.insert(menu, { title = "Refresh Now", fn = M.refresh })

    return menu
end

function M.ramPct() return cachedRamPct end
M.menu = function() return buildMenu() end -- debug / test: the items the menubar shows when it opens

-- caffeine on a schedule: on at CAFF_FROM, off at CAFF_TO, and only on AC power — on battery a screen that never
-- dims was the biggest drain. It flips only at those boundaries (hour or plug/unplug), so a manual toggle in
-- between holds until the next one (the board has the same 10–19 window for its screen)
local CAFF_FROM, CAFF_TO = 10, 19
local caffInWindow
local function caffeineSchedule()
    local h = tonumber(os.date("%H"))
    local inWin = h >= CAFF_FROM and h < CAFF_TO and hs.battery.powerSource() == "AC Power"
    if inWin ~= caffInWindow then
        caffInWindow = inWin
        hs.caffeinate.set("displayIdle", inWin)
        caffeineState = inWin
        updateTitle()
    end
end

function M.start()
    local memStr = shellExec("sysctl -n hw.memsize")
    totalMemoryBytes = tonumber(memStr) or 0
    caffeineState = hs.caffeinate.get("displayIdle") or false

    -- Start pomodoro and guard without their own menubars
    pomodoro.start(true)
    pomodoro.onUpdate = updateTitle
    guard.onUpdate = updateTitle

    menubar = hs.menubar.new()
    menubar:setMenu(buildMenu)
    M.refresh()
    timer = hs.timer.doEvery(REFRESH_INTERVAL, M.refresh)
    caffeineSchedule()
    M.caffTimer = hs.timer.doEvery(60, caffeineSchedule)
    M.battWatcher = hs.battery.watcher.new(caffeineSchedule):start() -- plug/unplug flips caffeine at once
end

return M
