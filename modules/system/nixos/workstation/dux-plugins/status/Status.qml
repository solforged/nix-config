import QtQuick
import qs.Common
import qs.Services
import qs.Widgets
import qs.Modules.Plugins

PluginComponent {
    id: root

    property var popoutService: null

    // true once `value` has stayed at 90 or more for 30 seconds without a break
    component Sustain: QtObject {
        id: sustain
        property real value: -1
        property bool sustained: false
        readonly property bool high: value >= 90
        onHighChanged: if (!high)
            sustained = false
        readonly property Timer timer: Timer {
            interval: 30000
            running: sustain.high
            onTriggered: sustain.sustained = true
        }
    }

    // References keep the services collecting data while this widget exists; they are released on destruction.
    Ref {
        service: PrivacyService
    }
    Ref {
        service: TailscaleService
    }
    Ref {
        service: DgopService
        modules: ["cpu", "memory", "gpu"]
    }

    // dgop only reads the GPUs it was told about, and only reads memory sizes for those.
    property var heldGpuIds: []
    readonly property var gpus: DgopService.availableGpus ?? []
    readonly property string gpuIdsKey: gpus.map(g => g.pciId).join(",")

    function syncGpus() {
        const wanted = gpus.map(g => g.pciId).filter((id, i, all) => id && all.indexOf(id) === i);
        const old = heldGpuIds;
        heldGpuIds = wanted;
        wanted.forEach(id => {
            if (old.indexOf(id) < 0)
                DgopService.addGpuPciId(id);
        });
        old.forEach(id => {
            if (wanted.indexOf(id) < 0)
                DgopService.removeGpuPciId(id);
        });
    }

    onGpuIdsKeyChanged: syncGpus()
    Component.onCompleted: syncGpus()
    Component.onDestruction: heldGpuIds.forEach(id => DgopService.removeGpuPciId(id))

    // dgop has no discrete flag, so the card with the most memory stands in for the discrete one.
    readonly property var gpu: {
        let best = null;
        for (const g of gpus) {
            if (g.state === "active" && g.memoryTotal > 0 && (!best || g.memoryTotal > best.memoryTotal))
                best = g;
        }
        return best;
    }

    // -1 means not known yet
    readonly property real cpuPercent: DgopService.cpuSampleCount > 1 ? DgopService.cpuUsage : -1
    readonly property real memPercent: DgopService.totalMemoryKB > 0 ? DgopService.memoryUsage : -1
    readonly property real gpuPercent: gpu && gpu.usage != null ? gpu.usage : -1
    readonly property real vramPercent: gpu && gpu.memoryUsed != null ? gpu.memoryUsed / gpu.memoryTotal * 100 : -1

    Sustain {
        id: cpuHigh
        value: root.cpuPercent
    }
    Sustain {
        id: memHigh
        value: root.memPercent
    }
    Sustain {
        id: gpuHigh
        value: root.gpuPercent
    }
    Sustain {
        id: vramHigh
        value: root.vramPercent
    }

    readonly property bool micLive: PrivacyService.microphoneActive
    readonly property bool micMuted: AudioService.source?.audio?.muted ?? false

    readonly property var sinkAudio: AudioService.sink?.audio ?? null
    readonly property bool outputMuted: sinkAudio?.muted ?? false
    readonly property int outputVolume: sinkAudio ? AudioService.sinkVolumePercent : -1

    // Volume is only announced once the sink has settled, so startup and device switches stay quiet.
    property bool volumeArmed: false
    property bool volumeRecent: false

    onSinkAudioChanged: {
        volumeArmed = false;
        volumeRecent = false;
        armTimer.restart();
    }
    onOutputVolumeChanged: {
        if (!volumeArmed || outputVolume < 0)
            return;
        volumeRecent = true;
        recentTimer.restart();
    }

    Timer {
        id: armTimer
        interval: 2000
        running: true
        onTriggered: root.volumeArmed = true
    }
    Timer {
        id: recentTimer
        interval: 3000
        onTriggered: root.volumeRecent = false
    }

    // backend is empty until the first real state arrives
    readonly property bool networkReady: NetworkService.networkAvailable && NetworkService.backend !== ""
    readonly property bool offline: networkReady && NetworkService.networkStatus === "disconnected"

    readonly property bool tailscaleReady: TailscaleService.available && TailscaleService.backendState !== ""
    readonly property bool tailscaleDown: tailscaleReady && !TailscaleService.connected

    readonly property var unreadApps: {
        if (NotificationService.unreadCount === 0)
            return [];
        const seen = NotificationService.seenNotifications;
        const apps = [];
        for (const n of NotificationService.notifications) {
            if (seen.indexOf(n) < 0 && apps.indexOf(n.appName) < 0)
                apps.push(n.appName);
        }
        return apps.slice(0, 2);
    }

    readonly property var entries: {
        const list = [];
        const add = (text, color) => list.push({
                "text": text,
                "color": color
            });
        if (micLive)
            add("mic live", Theme.warning);
        if (outputMuted)
            add("muted", Theme.surfaceText);
        if (volumeRecent)
            add("vol " + outputVolume, Theme.surfaceText);
        if (offline)
            add("offline", Theme.error);
        if (tailscaleDown)
            add("tailscale off", Theme.warning);
        if (cpuHigh.sustained)
            add("cpu " + Math.round(cpuPercent) + "%", Theme.warning);
        if (memHigh.sustained)
            add("mem " + Math.round(memPercent) + "%", Theme.warning);
        if (gpuHigh.sustained)
            add("gpu " + Math.round(gpuPercent) + "%", Theme.warning);
        if (vramHigh.sustained)
            add("vram " + Math.round(vramPercent) + "%", Theme.warning);
        if (NotificationService.unreadCount > 0)
            add(NotificationService.unreadCount + " new", Theme.surfaceText);
        if (list.length === 0)
            add("ok", Theme.outline);
        return list;
    }

    // The bar has no Control Center or notification button, so open their popouts from here.
    // `section` is a Control Center section id, applied when the popout opens.
    property var pendingShell: null

    function openShell(kind, section) {
        const loader = kind === "controlCenter" ? popoutService?.controlCenterLoader : popoutService?.notificationCenterLoader;
        if (!loader)
            return;
        loader.active = true;
        const popout = loader.item;
        if (!popout) {
            pendingShell = {
                "loader": loader,
                "kind": kind,
                "section": section
            };
            return;
        }
        const anchor = pillAnchor();
        if (!anchor)
            return;
        popout.setTriggerPosition(anchor.trigger.x, anchor.trigger.y, anchor.trigger.width, anchor.section, anchor.screen, anchor.position, anchor.thickness, anchor.spacing, anchor.config, root);
        popout.triggerScreen = anchor.screen;
        if (section)
            popout.pendingSection = section;
        PopoutManager.requestPopout(popout, undefined, kind);
    }

    Connections {
        target: root.pendingShell ? root.pendingShell.loader : null
        function onLoaded() {
            const request = root.pendingShell;
            root.pendingShell = null;
            root.openShell(request.kind, request.section);
        }
    }

    // The same line for both bar orientations; a vertical bar turns it on its side.
    Component {
        id: line

        Item {
            id: pill
            readonly property bool vertical: root.isVertical

            implicitWidth: vertical ? root.widgetThickness : words.implicitWidth
            implicitHeight: vertical ? words.implicitWidth : root.widgetThickness

            Row {
                id: words
                anchors.centerIn: parent
                rotation: pill.vertical ? 90 : 0
                spacing: Theme.spacingM

                Repeater {
                    model: root.entries

                    StyledText {
                        required property var modelData
                        text: modelData.text
                        color: modelData.color
                        font.pixelSize: root.textSize
                        wrapMode: Text.NoWrap
                    }
                }
            }
        }
    }

    horizontalBarPill: line
    verticalBarPill: line

    popoutWidth: 480
    popoutContent: Component {
        StatusPanel {
            status: root
        }
    }
}
