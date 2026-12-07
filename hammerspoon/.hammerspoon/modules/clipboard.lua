-- Clipboard manager with history
local M = {}

local HISTORY_SIZE = 50
local IMAGE_LIMIT = 20
local IMAGE_DIR = os.getenv("HOME") .. "/.cache/hs/clip/"
local history = hs.settings.get("clipboard_history") or {}
-- copy times (s) parallel to history; legacy entries without one sort below images
local times = hs.settings.get("clipboard_history_t") or {}
local images = {} -- newest first: { path, t, w, h, thumb }
local lastChange = hs.pasteboard.changeCount()

-- Every image step runs off the main thread: a Retina screenshot is tens of MB, and hashing, PNG-encoding and
-- decoding it for a thumbnail in Lua froze Hammerspoon 0.5–15 s per copy — the keyboard taps froze with it, so the
-- ⌘V right after a screenshot got lost (deck-slow.log, 04.12). Files: <ms>.png + <ms>-<w>x<h>.thumb.png (96 px high).
local THUMB_SH = [[
src=$1 png=$2 prefix=$3 last=$4
hash=$(/sbin/md5 -q "$src") || exit 1
[ "$hash" = "$last" ] && { rm -f "$src"; exit 3; }
if [ "$src" != "$png" ]; then /usr/bin/sips -s format png "$src" --out "$png" >/dev/null || exit 1; rm -f "$src"; fi
set -- $(/usr/bin/sips -g pixelWidth -g pixelHeight "$png" | awk '/pixel/{print $2}')
/usr/bin/sips --resampleHeight 96 "$png" --out "$prefix$1x$2.thumb.png" >/dev/null || exit 1
echo "$hash $1 $2"
]]

local function imageItem(ms, w, h)
  local thumbPath = string.format("%s%d-%sx%s.thumb.png", IMAGE_DIR, ms, w, h)
  return { path = IMAGE_DIR .. ms .. ".png", thumbPath = thumbPath, t = ms / 1000, w = tonumber(w), h = tonumber(h),
           thumb = hs.image.imageFromPath(thumbPath) }
end

local function trimImages()
  while #images > IMAGE_LIMIT do
    local old = table.remove(images)
    os.remove(old.path)
    if old.thumbPath then os.remove(old.thumbPath) end
  end
end

local updateChooser

-- src: the raw file (png/tiff) → <ms>.png + thumbnail in the background, then the chooser gets the item.
-- last: the previous image's hash (same picture copied again → dropped); "-" for files already in history.
local function thumbnail(src, ms, last, done)
  hs.task.new("/bin/sh", function(code, out)
    local hash, w, h = (out or ""):match("(%x+) (%d+) (%d+)")
    if code ~= 0 or not w then
      if code ~= 3 then print("clipboard: thumbnail failed (" .. code .. ") for " .. src) end
      return
    end
    done(imageItem(ms, w, h), hash)
  end, { "-c", THUMB_SH, "thumb", src, IMAGE_DIR .. ms .. ".png", IMAGE_DIR .. ms .. "-", last }):start()
end

local function insertImage(item)
  table.insert(images, 1, item)
  table.sort(images, function(a, b) return a.t > b.t end)
  trimImages()
  updateChooser()
end

local function loadImages()
  hs.fs.mkdir(os.getenv("HOME") .. "/.cache/hs")
  hs.fs.mkdir(IMAGE_DIR)
  local pngs, thumbs = {}, {}
  for f in hs.fs.dir(IMAGE_DIR) do
    local ms = f:match("^(%d+)%.png$")
    if ms then pngs[#pngs + 1] = tonumber(ms) end
    local tms, w, h = f:match("^(%d+)%-(%d+)x(%d+)%.thumb%.png$")
    if tms then thumbs[tonumber(tms)] = { w, h } end
  end
  table.sort(pngs, function(a, b) return a > b end)
  for n, ms in ipairs(pngs) do
    if n > IMAGE_LIMIT then
      os.remove(IMAGE_DIR .. ms .. ".png")
    elseif thumbs[ms] then
      images[#images + 1] = imageItem(ms, thumbs[ms][1], thumbs[ms][2])
    else -- saved before thumbnails were files: make one once, in the background
      thumbnail(IMAGE_DIR .. ms .. ".png", ms, "-", insertImage)
    end
  end
end

local function addImage()
  local data, ext = hs.pasteboard.readDataForUTI(nil, "public.png"), "png"
  if not data then data, ext = hs.pasteboard.readDataForUTI(nil, "public.tiff"), "tiff" end
  if not data then return end
  local ms = math.floor(hs.timer.secondsSinceEpoch() * 1000)
  local src = IMAGE_DIR .. ms .. (ext == "png" and ".png" or ".raw.tiff")
  local f = io.open(src, "wb")
  if not f then return end
  f:write(data)
  f:close()
  thumbnail(src, ms, hs.settings.get("clipboard_img_hash") or "-", function(item, hash)
    hs.settings.set("clipboard_img_hash", hash)
    insertImage(item)
  end)
end

local function formatItem(text)
  if not text then return "" end
  local display = text:gsub("[\r\n]+", " "):gsub("%s+", " ")
  if #display > 100 then
    display = display:sub(1, 97) .. "..."
  end
  return display
end

function updateChooser()
  local items = {}
  local ti, ii = 1, 1
  -- merge two newest-first lists by time
  while history[ti] or images[ii] do
    local img = images[ii]
    if img and (not history[ti] or img.t > (times[ti] or 0)) then
      items[#items + 1] = {
        text = string.format("🖼 %dx%d · %s", math.floor(img.w), math.floor(img.h), os.date("%H:%M", math.floor(img.t))), -- Retina sizes can be fractional
        subText = img.path,
        image = img.thumb,
        imagePath = img.path,
      }
      ii = ii + 1
    else
      local item = history[ti]
      items[#items + 1] = {
        text = formatItem(item),
        fullText = item,
        subText = string.format("#%d  (%d chars)", ti, #item),
      }
      ti = ti + 1
    end
  end
  if #items == 0 then
    items[#items + 1] = { text = "No clipboard history", unusable = true }
  end
  M.chooser:choices(items)
end

M.chooser = hs.chooser.new(function(choice)
  if not choice or choice.unusable then return end
  if choice.imagePath then
    local img = hs.image.imageFromPath(choice.imagePath)
    if not img then return end
    hs.pasteboard.writeObjects(img)
    lastChange = hs.pasteboard.changeCount() -- our own write: don't re-save it
    hs.alert.show("картинка в буфері — Ctrl+V", 1)
    return
  end
  hs.pasteboard.setContents(choice.fullText)
  hs.timer.doAfter(0.1, function()
    hs.eventtap.keyStroke({ "cmd" }, "v")
  end)
end)

local function addItem(text)
  if not text or text:match("^%s*$") then return end
  -- Remove duplicate
  for i, existing in ipairs(history) do
    if existing == text then
      table.remove(history, i)
      if i <= #times then table.remove(times, i) end
      break
    end
  end
  table.insert(history, 1, text)
  table.insert(times, 1, hs.timer.secondsSinceEpoch())
  while #history > HISTORY_SIZE do
    table.remove(history)
  end
  while #times > #history do
    table.remove(times)
  end
  hs.settings.set("clipboard_history", history)
  hs.settings.set("clipboard_history_t", times)
  updateChooser()
end

function M.start()
  M.timer = hs.timer.doEvery(0.5, function()
    local count = hs.pasteboard.changeCount()
    if count ~= lastChange then
      lastChange = count
      local text = hs.pasteboard.getContents()
      if text and text ~= "" then
        addItem(text)
      else
        local types = hs.pasteboard.contentTypes() or {}
        for _, t in ipairs(types) do
          if t == "public.png" or t == "public.tiff" then
            addImage() -- the chooser updates when the background thumbnail is ready
            break
          end
        end
      end
    end
  end)
  loadImages()
  updateChooser()
end

function M.toggle()
  if M.chooser:isVisible() then
    M.chooser:hide()
  else
    updateChooser()
    M.chooser:show()
  end
end

function M.clear()
  history = {}
  times = {}
  hs.settings.set("clipboard_history", history)
  hs.settings.set("clipboard_history_t", times)
  updateChooser()
  hs.alert.show("Clipboard history cleared", 1)
end

M.images = images

return M
