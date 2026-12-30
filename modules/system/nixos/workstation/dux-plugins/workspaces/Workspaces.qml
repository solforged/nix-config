import QtQuick
import qs.Common
import qs.Widgets
import qs.Modules.Plugins

PluginComponent {
    id: root

    // Dux's own list, focus and wheel logic; padding keeps 1-3 listed before they exist.
    WorkspaceSwitcherModel {
        id: workspaces
        screenName: root.parentScreen?.name ?? ""
        screen: root.parentScreen
        showPadding: true
        paddingCount: 3
    }

    pillWheelAction: wheel => workspaces.handleWheel(wheel)

    Component {
        id: cell

        Item {
            id: item
            required property var modelData
            readonly property var record: workspaces.recordOf(modelData)

            width: root.isVertical ? root.widgetThickness : label.implicitWidth + Theme.spacingM
            height: root.isVertical ? label.implicitHeight + Theme.spacingS : root.widgetThickness

            StyledText {
                id: label
                anchors.centerIn: parent
                text: item.record.id > 0 ? item.record.id : item.record.name ?? ""
                font.pixelSize: root.textSize
                wrapMode: Text.NoWrap
                color: workspaces.isActive(item.modelData) ? Theme.primary : workspaces.isOccupied(item.modelData) ? Theme.surfaceText : Theme.outline
            }

            MouseArea {
                anchors.fill: parent
                cursorShape: Qt.PointingHandCursor
                onClicked: workspaces.switchTo(item.modelData)
            }
        }
    }

    horizontalBarPill: Component {
        Row {
            Repeater {
                model: workspaces.workspaceList
                delegate: cell
            }
        }
    }

    verticalBarPill: Component {
        Column {
            Repeater {
                model: workspaces.workspaceList
                delegate: cell
            }
        }
    }
}
