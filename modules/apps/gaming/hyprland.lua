-- Gaming window rules (modules/apps/gaming/nixos.nix), required from the end of
-- the generated Hyprland config so they load after workstation rules.
-- Nix-driven values live in sibling gaming_vars.lua.
local vars = require("gaming_vars")

-- Shared class regex for game windows; launchers add themselves for workspace routing.
local game_class_pattern = "steam_app_.*|steam_proton|gamescope|.*\\.exe|openmw|org\\.openmw\\.openmw"

local function has_tag(win, name)
  for _, tag in ipairs(win and win.tags or {}) do
    if tag:gsub("%*$", "") == name then
      return true
    end
  end
  return false
end

if vars.workspace ~= nil then
  -- Open launchers and games silently on the gaming workspace so active work stays undisturbed.
  local gaming_workspace = tostring(vars.workspace) .. " silent"

  hl.window_rule({
    name = "gaming-workspace",
    match = { class = "^(" .. game_class_pattern .. "|net\\.lutris\\.Lutris|lutris|openmw-launcher)$" },
    workspace = gaming_workspace,
  })

  -- Leave untitled XWayland dropdowns and tray menus on the active workspace.
  hl.window_rule({
    name = "gaming-workspace-steam",
    match = {
      class = "^steam$",
      title = ".+",
    },
    workspace = gaming_workspace,
  })

  -- Catch Wayland or native games that declare wp_content_type_v1 = game.
  hl.window_rule({
    name = "gaming-workspace-content",
    match = { content = "game" },
    workspace = gaming_workspace,
  })
end

-- Tag every game window so idle-inhibit and cursor rules target one tag.
hl.window_rule({
  name = "tag-games-content",
  match = { content = "game" },
  tag = "+game",
})

hl.window_rule({
  name = "tag-games-class",
  match = { class = "^(" .. game_class_pattern .. ")$" },
  tag = "+game",
})

-- Keep the screen awake during fullscreen games and Steam Big Picture.
hl.window_rule({
  name = "game-idle-inhibit",
  match = { tag = "game" },
  idle_inhibit = "fullscreen",
})

hl.window_rule({
  name = "steam-idle-inhibit",
  match = { class = "^steam$" },
  idle_inhibit = "fullscreen",
})

-- Keep Steam's main window tiled; float dialogs, Friends List, and toasts.
hl.window_rule({
  name = "float-steam-subwindows",
  match = {
    class = "^steam$",
    title = "negative:^Steam$",
  },
  float = true,
})

hl.window_rule({
  name = "steam-toasts-no-focus",
  match = {
    class = "^steam$",
    title = "^notificationtoasts_.*$",
  },
  no_initial_focus = true,
})

-- Friends List size, and Proton games (steam_app_<id>) float instead of
-- tiling beside other windows.
hl.window_rule({
  name = "steam-friends-size",
  match = { class = "^steam$", title = "Friends List" },
  size = "460 800",
})

hl.window_rule({
  name = "float-proton-games",
  match = { class = "^steam_app_\\d+$" },
  float = true,
})

-- Controller play generates no pointer movement, so hide an idle cursor
-- after 2 seconds while a game is focused and restore the default on leave.
local saved_cursor_timeout = nil
local function update_game_cursor(win)
  local focused_game = has_tag(win, "game")
  if focused_game and saved_cursor_timeout == nil then
    saved_cursor_timeout = hl.get_config("cursor.inactive_timeout")
    if saved_cursor_timeout == 0 then
      hl.config({ cursor = { inactive_timeout = 2 } })
    end
  elseif not focused_game and saved_cursor_timeout ~= nil then
    if saved_cursor_timeout == 0 then
      hl.config({ cursor = { inactive_timeout = 0 } })
    end
    saved_cursor_timeout = nil
  end
end

-- Native Linux Steam games keep their own window class instead of
-- steam_app_<id>; Steam exports SteamGameId only to launched games.
local function steam_game_id(pid)
  local file = pid and pid > 0 and io.open("/proc/" .. tostring(pid) .. "/environ", "rb")
  if not file then
    return nil
  end
  local env = "\0" .. (file:read("*a") or "")
  file:close()
  local id = env:match("%zSteamGameId=(%d+)%z")
  return id ~= "0" and id or nil
end

hl.on("window.open", function(win)
  if not win or win.floating or has_tag(win, "game") then
    return
  end
  local class = win.class or ""
  if class == "steam" or class:match("browser") or has_tag(win, "terminal") then
    return
  end
  if not steam_game_id(win.pid) then
    return
  end
  hl.dispatch(hl.dsp.window.tag({ tag = "+game", window = win }))
  -- Native games open fullscreen.
  if (win.fullscreen or 0) == 0 then
    hl.dispatch(hl.dsp.window.fullscreen({ mode = "fullscreen", action = "set", window = win }))
  end
  if vars.workspace ~= nil then
    hl.dispatch(hl.dsp.window.move({ workspace = vars.workspace, follow = false, window = win }))
  end
  update_game_cursor(hl.get_active_window())
end)

hl.on("window.active", update_game_cursor)
hl.on("config.reloaded", function()
  saved_cursor_timeout = nil
  update_game_cursor(hl.get_active_window())
end)
