-- Hyprland 0.57+ workstation configuration (loaded via HM extraLuaFiles).
-- Nix-driven values live in sibling vars.lua; gaming/media rules append via extraConfig.
local vars = require("vars")
local mod = "SUPER"

hl.monitor({
  output = "",
  mode = "highrr",
  position = "auto",
  scale = vars.monitor_scale,
})

hl.config({
  general = {
    gaps_in = 5,
    gaps_out = 10,
    border_size = 2,
    resize_on_border = true,
    extend_border_grab_area = 8,
    hover_icon_on_border = true,
    allow_tearing = false,
    layout = "dwindle",
  },
  decoration = {
    rounding = 0,
    shadow = { enabled = false },
    blur = { enabled = false },
  },
  group = {
    groupbar = {
      font_family = vars.groupbar.font_family,
      font_size = 12,
      font_weight_active = "ultraheavy",
      font_weight_inactive = "normal",
      height = 22,
      indicator_height = 1,
      indicator_gap = 5,
      gaps_in = 5,
      gaps_out = 0,
      gradients = true,
      gradient_rounding = 0,
    },
  },
  animations = { enabled = true },
  layout = {
    single_window_aspect_ratio = { 16, 10 },
    single_window_aspect_ratio_tolerance = 0,
  },
  dwindle = {
    preserve_split = true,
    force_split = 2,
  },
  scrolling = {
    column_width = 0.49,
    fullscreen_on_one_column = false,
  },
  input = {
    kb_layout = "us",
    -- CapsLock acts as a non-locking summon leader; both Shifts toggle CapsLock.
    kb_options = "caps:none,compose:ralt,shift:both_capslock_cancel",
    sensitivity = 0,
    follow_mouse = 1,
    numlock_by_default = true,
    -- Match macOS InitialKeyRepeat = 10 (150 ms) and KeyRepeat = 1 (~67/s).
    repeat_delay = 150,
    repeat_rate = 67,
  },
  misc = {
    force_default_wallpaper = 0,
    disable_hyprland_logo = true,
    disable_splash_rendering = true,
    disable_scale_notification = true,
    focus_on_activate = true,
    on_focus_under_fullscreen = 1,
    key_press_enables_dpms = true,
    mouse_move_enables_dpms = true,
    allow_session_lock_restore = true,
    bell_sound = hl.get_config("misc.bell_sound") ~= nil and "none" or nil,
  },
  cursor = {
    hide_on_key_press = true,
    warp_on_change_workspace = 1,
  },
  ecosystem = {
    no_update_news = true,
    no_donation_nag = true,
  },
  xwayland = { force_zero_scaling = true },
})

-- Border and groupbar colors for one theme; the only place they are set. `desktop-theme`
-- calls this on every change through
-- `hyprctl eval 'solforge_set_theme("solforge", "light")'`, so it must stay global.
function solforge_set_theme(family, mode)
  local colors = assert(
    (vars.colors[family] or {})[mode],
    "solforge_set_theme: unknown theme " .. tostring(family) .. " " .. tostring(mode)
  )
  hl.config({
    general = {
      col = {
        active_border = colors.active_border,
        inactive_border = colors.inactive_border,
      },
    },
    group = {
      col = {
        border_active = colors.active_border,
        border_inactive = colors.inactive_border,
      },
      groupbar = {
        text_color = colors.groupbar.text_color,
        text_color_inactive = colors.groupbar.text_color_inactive,
        col = {
          active = colors.groupbar.active,
          inactive = colors.groupbar.inactive,
        },
      },
    },
  })
end

-- At load, the theme that was applied last.
local function applied_theme()
  local pipe = io.popen("readlink '" .. vars.theme_link .. "'")
  if pipe then
    local family, mode = pipe:read("*a"):match("([^/]+)%-(%a+)%s*$")
    pipe:close()
    if family and (vars.colors[family] or {})[mode] then
      return family, mode
    end
  end
  return vars.theme_name, "dark"
end

solforge_set_theme(applied_theme())

-- Crisp Omarchy-style motion curves and animations (speeds in tenths of a second).
hl.curve("easeOutQuint", { type = "bezier", points = { { 0.23, 1 }, { 0.32, 1 } } })
hl.curve("linear", { type = "bezier", points = { { 0, 0 }, { 1, 1 } } })
hl.curve("almostLinear", { type = "bezier", points = { { 0.5, 0.5 }, { 0.75, 1.0 } } })
hl.curve("quick", { type = "bezier", points = { { 0.15, 0 }, { 0.1, 1 } } })

hl.animation({ leaf = "global", enabled = true, speed = 8, bezier = "default" })
hl.animation({ leaf = "border", enabled = true, speed = 4.31, bezier = "easeOutQuint" })
hl.animation({ leaf = "windows", enabled = true, speed = 3.03, bezier = "easeOutQuint" })
hl.animation({ leaf = "windowsIn", enabled = true, speed = 3.28, bezier = "easeOutQuint", style = "popin 87%" })
hl.animation({ leaf = "windowsOut", enabled = true, speed = 1.19, bezier = "linear", style = "popin 87%" })
hl.animation({ leaf = "fadeIn", enabled = true, speed = 1.38, bezier = "almostLinear" })
hl.animation({ leaf = "fadeOut", enabled = true, speed = 1.17, bezier = "almostLinear" })
hl.animation({ leaf = "fade", enabled = true, speed = 2.42, bezier = "quick" })
hl.animation({ leaf = "fadeSwitch", enabled = false })
hl.animation({ leaf = "layers", enabled = true, speed = 3.05, bezier = "easeOutQuint" })
hl.animation({ leaf = "layersIn", enabled = true, speed = 3.2, bezier = "easeOutQuint", style = "fade" })
hl.animation({ leaf = "layersOut", enabled = true, speed = 1.2, bezier = "linear", style = "fade" })
hl.animation({ leaf = "workspaces", enabled = false })
hl.animation({ leaf = "monitorAdded", enabled = false })

-- Helpers for tag checks, universal clipboard, and pop-out windows.
local function has_tag(win, name)
  for _, tag in ipairs(win and win.tags or {}) do
    if tag:gsub("%*$", "") == name then
      return true
    end
  end
  return false
end

local function layer_has_keyboard()
  for _, layer in ipairs(hl.get_layers()) do
    if layer.mapped and layer.layer >= 2 and layer.keyboard_interactivity ~= 0 then
      return true
    end
  end
  return false
end

local function dispatch_shortcut(mods, key)
  local win
  if not layer_has_keyboard() then
    win = hl.get_active_window()
    if not win then
      return
    end
  end
  hl.dispatch(hl.dsp.send_key_state({ mods = mods, key = key, state = "down", window = win }))
  hl.timer(function()
    hl.dispatch(hl.dsp.send_key_state({ mods = mods, key = key, state = "up", window = win }))
  end, { timeout = 50, type = "oneshot" })
end

local function clipboard_key(key)
  return function()
    local terminal = not layer_has_keyboard() and has_tag(hl.get_active_window(), "terminal")
    dispatch_shortcut(terminal and "CTRL SHIFT" or "CTRL", key)
  end
end

local function toggle_pop()
  local win = hl.get_active_window()
  if not win then
    return
  end
  if win.pinned then
    hl.dispatch(hl.dsp.window.pin({ window = win }))
    hl.dispatch(hl.dsp.window.float({ action = "off", window = win }))
    hl.dispatch(hl.dsp.window.tag({ tag = "-pop", window = win }))
    return
  end
  if not win.floating then
    hl.dispatch(hl.dsp.window.float({ action = "on", window = win }))
  end
  hl.dispatch(hl.dsp.window.resize({ x = 1300, y = 900, relative = false, window = win }))
  hl.dispatch(hl.dsp.window.center({ window = win }))
  hl.dispatch(hl.dsp.window.pin({ window = win }))
  hl.dispatch(hl.dsp.window.alter_zorder({ window = win, mode = "top" }))
  hl.dispatch(hl.dsp.window.tag({ tag = "+pop", window = win }))
end

hl.on("window.move_to_workspace", function(win, ws)
  if not (win and ws and win.monitor and ws.monitor) then
    return
  end
  if win.monitor.id == ws.monitor.id or not has_tag(win, "pop") then
    return
  end
  local target = "address:" .. win.address
  hl.timer(function()
    hl.dispatch(hl.dsp.window.center({ window = target }))
  end, { timeout = 1, type = "oneshot" })
end)

-- The dispatcher under Solforge Shell, and Dux Shell's counterpart under Dux.
local function by_shell(dispatcher, dux_call)
  if vars.shell == "solforge" then
    return dispatcher
  end
  return hl.dsp.exec_cmd("dms ipc call " .. dux_call)
end

-- Dux Shell calls verified against dux-shell 2.2.0 IpcHandlers. None needs a bar
-- button; `control-center toggle` would, so that chord opens the status panel.
hl.bind(mod .. " + space", by_shell(hl.dsp.global("solforge:menu"), "launcher toggle"), { description = "Launcher" })
hl.bind(mod .. " + ALT + space", by_shell(hl.dsp.global("solforge:panel"), "widget toggle solforgeStatus"), { description = "Status panel" })
hl.bind(mod .. " + SHIFT + T", by_shell(hl.dsp.exec_cmd("solforge-shell ipc call theme toggle"), "theme toggle"), { description = "Toggle light and dark" })
hl.bind(mod .. " + CTRL + V", by_shell(hl.dsp.global("solforge:clipboard"), "clipboard toggle"), { description = "Clipboard history" })
hl.bind(mod .. " + Escape", by_shell(hl.dsp.global("solforge:power"), "powermenu toggle"), { description = "Power menu" })
hl.bind(mod .. " + CTRL + L", hl.dsp.exec_cmd(vars.lock_cmd), { description = "Lock screen" })
hl.bind(mod .. " + CTRL + N", by_shell(hl.dsp.global("solforge:notices"), "notifications toggle"), { description = "Notifications" })
hl.bind(mod .. " + slash", by_shell(hl.dsp.global("solforge:keys"), "hypr toggleBinds"), { description = "Keyboard shortcuts" })
if vars.shell == "solforge" then
  hl.bind(mod .. " + CTRL + T", hl.dsp.global("solforge:tailscale"), { description = "Tailscale and Mullvad" })
  hl.bind(mod .. " + CTRL + space", hl.dsp.global("solforge:style"), { description = "Theme and wallpaper" })
  hl.bind(mod .. " + CTRL + C", hl.dsp.global("solforge:capture"), { description = "Capture menu" })
  hl.bind("ALT + Print", hl.dsp.global("solforge:record"), { description = "Start or stop recording" })
end

-- Universal clipboard (Ctrl+Shift in terminals, Ctrl elsewhere).
hl.bind(mod .. " + C", clipboard_key("C"), { description = "Copy" })
hl.bind(mod .. " + V", clipboard_key("V"), { description = "Paste" })
hl.bind(mod .. " + X", function() dispatch_shortcut("CTRL", "X") end, { description = "Cut" })
hl.bind(mod .. " + A", function() dispatch_shortcut("CTRL", "A") end, { description = "Select all" })

-- Terminal and screenshots.
hl.bind(mod .. " + Return", hl.dsp.exec_cmd(vars.terminal_cmd), { description = "Terminal" })
local function capture(what)
  if vars.shell == "solforge" then
    return hl.dsp.global("solforge:capture-" .. what)
  end
  return hl.dsp.exec_cmd(vars.capture_cmd .. " " .. what)
end
hl.bind("Print", capture("region"), { description = "Screenshot region" })
hl.bind("SHIFT + Print", capture("screen"), { description = "Screenshot full screen" })
hl.bind(mod .. " + Print", capture("color"), { description = "Pick a color" })
hl.bind(mod .. " + CTRL + Print", capture("text"), { description = "Copy text from the screen" })

-- Window management and layout controls.
hl.bind(mod .. " + W", hl.dsp.window.close(), { description = "Close window" })
hl.bind(mod .. " + Q", hl.dsp.window.close(), { description = "Close window" })
hl.bind(mod .. " + F", hl.dsp.window.fullscreen({ mode = "fullscreen" }), { description = "Full screen" })
hl.bind(mod .. " + ALT + F", hl.dsp.window.fullscreen({ mode = "maximized" }), { description = "Maximize" })
hl.bind(mod .. " + T", hl.dsp.window.float({ action = "toggle" }), { description = "Toggle floating" })
hl.bind(mod .. " + O", toggle_pop, { description = "Pop out window" })
hl.bind(mod .. " + P", hl.dsp.layout("togglesplit"), { description = "Toggle split" })
hl.bind(mod .. " + BackSpace", function()
  local ws = hl.get_active_workspace()
  if not ws or not ws.id or ws.id < 1 then
    return
  end
  local next_layout = ws.tiled_layout == "scrolling" and "dwindle" or "scrolling"
  hl.workspace_rule({ workspace = tostring(ws.id), layout = next_layout })
  local label = next_layout == "scrolling" and "Scrolling layout" or "Dwindle layout"
  hl.exec_cmd("notify-send -t 1500 'Workspace layout' '" .. label .. "'")
end, { description = "Toggle dwindle / scrolling layout" })

-- Focus, swap, and group movement (Vim keys and arrows).
for _, d in ipairs({
  { "H", "left" },
  { "J", "down" },
  { "K", "up" },
  { "L", "right" },
  { "left", "left" },
  { "down", "down" },
  { "up", "up" },
  { "right", "right" },
}) do
  hl.bind(mod .. " + " .. d[1], hl.dsp.focus({ direction = d[2] }), { description = "Focus " .. d[2] })
  hl.bind(mod .. " + SHIFT + " .. d[1], hl.dsp.window.swap({ direction = d[2] }), { description = "Swap " .. d[2] })
  hl.bind(mod .. " + ALT + " .. d[1], hl.dsp.window.move({ into_group = d[2] }), { description = "Move into group " .. d[2] })
end

-- Workspaces 1..9 (number row code:10..18).
for i = 1, 9 do
  local key = "code:" .. (i + 9)
  hl.bind(mod .. " + " .. key, hl.dsp.focus({ workspace = i }), { description = "Workspace " .. i })
  hl.bind(mod .. " + SHIFT + " .. key, hl.dsp.window.move({ workspace = i }), { description = "Move to workspace " .. i })
  hl.bind(mod .. " + SHIFT + ALT + " .. key, hl.dsp.window.move({ workspace = i, follow = false }), { description = "Move silently to workspace " .. i })
end

-- Resize (minus/equal: code:20/21; SHIFT vertical, ALT fine step).
hl.bind(mod .. " + code:20", hl.dsp.window.resize({ x = -100, y = 0, relative = true }), { description = "Shrink width" })
hl.bind(mod .. " + code:21", hl.dsp.window.resize({ x = 100, y = 0, relative = true }), { description = "Grow width" })
hl.bind(mod .. " + SHIFT + code:20", hl.dsp.window.resize({ x = 0, y = -100, relative = true }), { description = "Shrink height" })
hl.bind(mod .. " + SHIFT + code:21", hl.dsp.window.resize({ x = 0, y = 100, relative = true }), { description = "Grow height" })
hl.bind(mod .. " + ALT + code:20", hl.dsp.window.resize({ x = -25, y = 0, relative = true }), { description = "Shrink width fine" })
hl.bind(mod .. " + ALT + code:21", hl.dsp.window.resize({ x = 25, y = 0, relative = true }), { description = "Grow width fine" })

-- Window cycling and mouse move/resize.
hl.bind("ALT + Tab", function()
  hl.dispatch(hl.dsp.window.cycle_next())
  hl.dispatch(hl.dsp.window.bring_to_top())
end, { description = "Next window" })
hl.bind("ALT + SHIFT + Tab", function()
  hl.dispatch(hl.dsp.window.alter_zorder({ mode = "bottom" }))
  hl.dispatch(hl.dsp.window.cycle_next({ next = false }))
end, { description = "Previous window" })
hl.bind(mod .. " + mouse:272", hl.dsp.window.drag(), { mouse = true, description = "Move window" })
hl.bind(mod .. " + mouse:273", hl.dsp.window.resize(), { mouse = true, description = "Resize window" })

-- Audio, brightness, and media keys. Volume goes straight to PipeWire, and Solforge
-- shows what changed. Changing it also unmutes, as it does in Dux.
local function volume(step)
  local sign, dux = "+", "increment "
  if step < 0 then
    sign, dux = "-", "decrement "
  end
  local size = math.abs(step)
  local set = "wpctl set-mute @DEFAULT_AUDIO_SINK@ 0; wpctl set-volume -l 1 @DEFAULT_AUDIO_SINK@ " .. size .. "%" .. sign
  return by_shell(hl.dsp.exec_cmd(set), "audio " .. dux .. size)
end
local function brightness(step)
  local dux = (step < 0 and "decrement " or "increment ") .. math.abs(step)
  return by_shell(hl.dsp.exec_cmd("solforge-shell ipc call brightness change " .. step), "brightness " .. dux .. ' ""')
end
local function media(call, dux_call)
  return by_shell(hl.dsp.exec_cmd("solforge-shell ipc call media " .. call), "mpris " .. dux_call)
end
local mute = by_shell(hl.dsp.exec_cmd("wpctl set-mute @DEFAULT_AUDIO_SINK@ toggle"), "audio mute")
local mic_mute = by_shell(hl.dsp.exec_cmd("wpctl set-mute @DEFAULT_AUDIO_SOURCE@ toggle"), "audio micmute")
hl.bind("XF86AudioRaiseVolume", volume(5), { locked = true, repeating = true, description = "Volume up" })
hl.bind("XF86AudioLowerVolume", volume(-5), { locked = true, repeating = true, description = "Volume down" })
hl.bind("ALT + XF86AudioRaiseVolume", volume(1), { locked = true, repeating = true, description = "Volume up fine" })
hl.bind("ALT + XF86AudioLowerVolume", volume(-1), { locked = true, repeating = true, description = "Volume down fine" })
hl.bind("XF86AudioMute", mute, { locked = true, description = "Toggle mute" })
hl.bind("XF86AudioMicMute", mic_mute, { locked = true, description = "Toggle mic mute" })
hl.bind("XF86MonBrightnessUp", brightness(5), { locked = true, repeating = true, description = "Brightness up" })
hl.bind("XF86MonBrightnessDown", brightness(-5), { locked = true, repeating = true, description = "Brightness down" })
hl.bind("ALT + XF86MonBrightnessUp", brightness(1), { locked = true, repeating = true, description = "Brightness up fine" })
hl.bind("ALT + XF86MonBrightnessDown", brightness(-1), { locked = true, repeating = true, description = "Brightness down fine" })
hl.bind("CTRL + XF86AudioRaiseVolume", brightness(5), { locked = true, repeating = true, description = "Brightness up (knob)" })
hl.bind("CTRL + XF86AudioLowerVolume", brightness(-5), { locked = true, repeating = true, description = "Brightness down (knob)" })
hl.bind("XF86AudioPlay", media("toggle", "playPause"), { locked = true, description = "Play / pause" })
hl.bind("XF86AudioPause", media("toggle", "playPause"), { locked = true, description = "Play / pause" })
hl.bind("XF86AudioNext", media("next", "next"), { locked = true, description = "Next track" })
hl.bind("XF86AudioPrev", media("previous", "previous"), { locked = true, description = "Previous track" })

-- Window rules.
hl.window_rule({ name = "suppress-maximize-events", match = { class = ".*" }, suppress_event = "maximize" })
hl.window_rule({
  name = "fix-xwayland-drags",
  match = { class = "^$", title = "^$", xwayland = true, float = true, fullscreen = false, pin = false },
  no_focus = true,
})
hl.window_rule({
  name = "tag-terminals",
  match = { class = "^(so\\.stencil\\.tern|com\\.mitchellh\\.ghostty|ghostty|Alacritty|kitty|foot|org\\.codeberg\\.dnkl\\.foot|wezterm)$" },
  tag = "+terminal",
})
hl.window_rule({
  name = "tile-chromium-browsers",
  match = { class = "^((google-)?[cC]hrom(e|ium)|[bB]rave-(browser|origin)|[mM]icrosoft-edge|Vivaldi-stable)$" },
  tile = true,
})
hl.window_rule({
  name = "onepassword-dialog",
  match = { class = "^(com\\.onepassword\\.OnePassword|1[pP]assword)$" },
  float = true,
  center = true,
  size = "875 600",
  no_screen_share = true,
})
hl.window_rule({
  name = "floating-dialogs",
  match = {
    class = "^(org\\.pulseaudio\\.pavucontrol|pavucontrol|\\.?blueman-manager(-wrapped)?|hyprpolkitagent|\\.?nm-connection-editor(-wrapped)?|xdg-desktop-portal-gtk|org\\.freedesktop\\.impl\\.portal\\.desktop\\..*)$",
  },
  float = true,
  center = true,
  size = "875 600",
})
hl.window_rule({ name = "pop-rounding", match = { tag = "pop" }, rounding = 8 })

-- Gaming workspace/float/idle-inhibit rules live in modules/apps/gaming/nixos.nix;
-- keep Proton/Wine focus-steal suppression here alongside compositor rules.
if vars.enable_gaming then
  hl.window_rule({
    name = "steam-games-no-focus-steal",
    match = { class = "^steam_app_.*$", title = "negative:^Battle\\.net.*" },
    focus_on_activate = false,
  })
end

require("summon")
