import QtQuick
import qs.Common
import qs.Services
import qs.Widgets

// Panel body. `status` is the bar widget, which owns the readiness checks and shared values.
Item {
    id: panel

    required property var status

    readonly property int unread: NotificationService.unreadCount
    readonly property string netKind: {
        if (!status.networkReady)
            return "";
        if (NetworkService.ethernetConnected)
            return "wired";
        if (NetworkService.wifiConnected)
            return "wifi";
        return NetworkService.networkStatus === "disconnected" ? "offline" : NetworkService.networkStatus;
    }

    function percent(value) {
        return value >= 0 ? Math.round(value) + "%" : "—";
    }

    // dgop reports memory in KB.
    function gb(kb) {
        return Math.round(kb / 1048576);
    }

    function used(usedKB, totalKB) {
        return gb(usedKB) + " of " + gb(totalKB) + " GB";
    }

    implicitHeight: body.implicitHeight

    Column {
        id: body
        width: parent.width
        spacing: Theme.spacingS

        Column {
            width: parent.width

            PanelRow {
                width: parent.width
                label: "cpu"
                value: panel.percent(panel.status.cpuPercent)
            }

            PanelRow {
                width: parent.width
                label: "memory"
                value: panel.percent(panel.status.memPercent)
                detail: DgopService.totalMemoryKB > 0 ? panel.used(DgopService.usedMemoryKB, DgopService.totalMemoryKB) : ""
            }

            PanelRow {
                width: parent.width
                label: "gpu"
                value: panel.percent(panel.status.gpuPercent)
                detail: panel.status.gpu ? panel.used(panel.status.gpu.memoryUsed ?? 0, panel.status.gpu.memoryTotal) : ""
            }
        }

        Rectangle {
            width: parent.width
            height: 1
            color: Theme.outlineVariant
        }

        Column {
            width: parent.width

            PanelRow {
                width: parent.width
                label: "volume"
                value: panel.status.outputVolume < 0 ? "—" : panel.status.outputMuted ? "muted" : panel.status.outputVolume + "%"
                detail: AudioService.displayName(AudioService.sink)
                clickable: true
                onClicked: panel.status.openShell("controlCenter", "audioOutput")
            }

            PanelRow {
                width: parent.width
                label: "microphone"
                value: panel.status.micLive ? "live" : panel.status.micMuted ? "muted" : "off"
                clickable: true
                onClicked: panel.status.openShell("controlCenter", "audioInput")
            }

            PanelRow {
                width: parent.width
                label: "network"
                value: panel.netKind || "—"
                detail: panel.netKind === "wired" ? NetworkService.ethernetInterface : panel.netKind === "wifi" ? NetworkService.currentWifiSSID : ""
                clickable: true
                onClicked: panel.status.openShell("controlCenter", "wifi")
            }

            PanelRow {
                width: parent.width
                label: "tailscale"
                value: !TailscaleService.available ? "n/a" : !panel.status.tailscaleReady ? "—" : TailscaleService.connected ? "connected" : "off"
            }
        }

        Rectangle {
            width: parent.width
            height: 1
            color: Theme.outlineVariant
        }

        PanelRow {
            width: parent.width
            label: "notifications"
            value: panel.unread > 0 ? panel.unread + " new" : "none"
            detail: panel.status.unreadApps.join(", ")
            clickable: true
            onClicked: panel.status.openShell("notificationCenter")
        }
    }
}
