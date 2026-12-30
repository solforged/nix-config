import QtQuick
import qs.Common
import qs.Services

// Pushes Dux's light/dark mode to Hyprland and the GTK 3 theme once the session file is read and on every change.
Item {
    id: root

    property string pluginId: ""
    property var pluginService: null

    readonly property var log: Log.scoped("solforgeMode")
    readonly property bool ready: SessionData._hasLoaded
    readonly property string mode: SessionData.isLightMode ? "light" : "dark"

    function run(id, command) {
        Proc.runCommand(id, command, (stdout, exitCode) => {
            if (exitCode !== 0)
                log.warn(command[0], "failed with exit code", exitCode, stdout.trim());
        }, 0);
    }

    function apply() {
        if (!ready)
            return;
        run("solforgeMode.hyprland", ["hyprctl", "eval", `solforge_set_mode("${mode}")`]);
        run("solforgeMode.gtk", ["dconf", "write", "/org/gnome/desktop/interface/gtk-theme", mode === "light" ? "'Adwaita'" : "'Adwaita-dark'"]);
    }

    onReadyChanged: apply()
    onModeChanged: apply()
    Component.onCompleted: apply()
}
