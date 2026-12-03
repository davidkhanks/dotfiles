-- Keep workspace numbers when a monitor goes away (lid closed into clamshell,
-- external display unplugged).
--
-- Omarchy gives every monitor its own workspaces 1-10 (default/hypr/
-- monitor-workspaces.lua): the laptop panel owns ids 1-10, the next monitor
-- 11-20. When a monitor goes away, its workspaces join the block of the one
-- they land on, but APPENDED after the highest id in use there, the way Niri
-- does it. So with the ROG showing its own 1, closing the lid turns the laptop's
-- terminal-on-1 / Slack-on-2 / browser-on-3 into 2/3/4 -- or 6/7/8 when the
-- external already had workspaces up to 5. Every dock means re-sorting windows.
--
-- This runs after each of Omarchy's reconciles and gives every merged workspace
-- its ORIGINAL slot in the new block when that slot is free:
--
--   * Only workspaces Omarchy recorded as merged are touched. The external's
--     own workspaces, and anything you moved by hand, are left alone.
--   * An occupied slot wins: a merged workspace whose number is already taken
--     by one with windows stays where Omarchy appended it.
--   * An EMPTY workspace sitting in the slot is only the placeholder a monitor
--     shows when it has nothing else (11 on the ROG, typically), so the merged
--     one is shown in its place first, which lets Hyprland drop the empty one.
--
-- It renumbers through Omarchy's own `renumber`, which carries the "came from"
-- record along, so when the lid opens (or the monitor is replugged) Omarchy's
-- restore still sends each workspace home under its old number.
--
-- HOW IT GETS IN. Those helpers are locals inside Omarchy's module, reached
-- through debug.getupvalue on o.workspaces.reconcile, looked up BY NAME and
-- re-read on every call (`merged` is reassigned at Hyprland start). If an
-- Omarchy update renames or removes any of them, this does nothing at all
-- rather than guessing: check for "workspace-slots:" in the Hyprland log, and
-- compare against /usr/share/omarchy/default/hypr/monitor-workspaces.lua.
--
-- Manual run (menu: System > Restore Workspace Numbers):
--   hyprctl eval 'o.workspaces.reslot()'
--
-- Loaded from bindings.lua, the only stowed hypr file that runs after
-- Omarchy's defaults. `omarchy refresh config hypr/bindings.lua` overwrites
-- that file, so re-add the require line after running it.

local W = o and o.workspaces
if type(W) ~= "table" or type(W.reconcile) ~= "function" or type(debug) ~= "table" then
  return
end

-- A config reload may re-run this file against the same module; wrap once.
if W.reslot_original_reconcile then
  return
end

local original = W.reconcile
local SLOTS = W.slots or 10

local function upvalue(fn, wanted)
  local i = 1
  while true do
    local name, value = debug.getupvalue(fn, i)
    if name == nil then
      return nil
    end
    if name == wanted then
      return value
    end
    i = i + 1
  end
end

local function log(msg)
  print("workspace-slots: " .. msg)
end

local function helpers()
  local h = {
    merged = upvalue(original, "merged"),
    renumber = upvalue(original, "renumber"),
    block_of_id = upvalue(original, "block_of_id"),
    regular = upvalue(original, "regular"),
  }
  if type(h.merged) ~= "table" or type(h.renumber) ~= "function"
    or type(h.block_of_id) ~= "function" or type(h.regular) ~= "function" then
    return nil
  end
  return h
end

-- Returns how many workspaces were renumbered.
local function reslot()
  local h = helpers()
  if not h then
    log("Omarchy's workspace module changed shape; doing nothing")
    return 0
  end

  local ids = {}
  for id in pairs(h.merged) do
    ids[#ids + 1] = id
  end
  table.sort(ids)

  local focused = hl.get_active_window()
  local moved = 0

  for _, id in ipairs(ids) do
    local origin = h.merged[id]
    local workspace = hl.get_workspace(id)
    if origin and origin.id and h.regular(workspace) and workspace.monitor then
      local want = h.block_of_id(id) * SLOTS + (origin.id - 1) % SLOTS + 1
      if want ~= id then
        local occupant = hl.get_workspace(want)

        if occupant and (occupant.windows or 0) == 0 and occupant.monitor
          and occupant.monitor.name == workspace.monitor.name then
          -- Show the merged workspace instead, so the empty placeholder in
          -- its slot is no longer visible and Hyprland removes it.
          hl.dispatch(hl.dsp.focus({ workspace = tostring(id) }))
          occupant = hl.get_workspace(want)
        end

        if not occupant then
          h.renumber(workspace, want)
          moved = moved + 1
        end
      end
    end
  end

  if moved > 0 and focused and hl.get_window("address:" .. focused.address) then
    hl.dispatch(hl.dsp.focus({ window = "address:" .. focused.address }))
  end

  return moved
end

W.reslot_original_reconcile = original

-- Omarchy's event handlers call W.reconcile through the module table at the
-- moment the event fires, so replacing the field is enough to run after them.
W.reconcile = function(...)
  original(...)
  local ok, err = pcall(reslot)
  if not ok then
    log("error: " .. tostring(err))
  end
end

W.reslot = function()
  local ok, result = pcall(reslot)
  if not ok then
    log("error: " .. tostring(result))
    return 0
  end
  return result
end
