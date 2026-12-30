import QtQuick
import qs.Common
import qs.Widgets

// One panel line: dim label, bright value, optional dim detail. Rows with a click action get a hover fill.
Item {
    id: row

    property string label: ""
    property string value: ""
    property string detail: ""
    property bool clickable: false

    signal clicked

    readonly property real inset: Theme.spacingS

    height: Theme.fontSizeMedium + Theme.spacingM

    Rectangle {
        anchors.fill: parent
        color: area.containsMouse ? Theme.selectedContainer : "transparent"
    }

    MouseArea {
        id: area
        anchors.fill: parent
        enabled: row.clickable
        hoverEnabled: true
        cursorShape: Qt.PointingHandCursor
        onClicked: row.clicked()
    }

    StyledText {
        x: row.inset
        width: Math.round(row.width * 0.34) - row.inset
        anchors.verticalCenter: parent.verticalCenter
        text: row.label
        color: Theme.surfaceVariantText
        font.pixelSize: Theme.fontSizeMedium
        wrapMode: Text.NoWrap
    }

    StyledText {
        x: Math.round(row.width * 0.34)
        width: Math.round(row.width * 0.2)
        anchors.verticalCenter: parent.verticalCenter
        text: row.value
        color: Theme.surfaceText
        font.pixelSize: Theme.fontSizeMedium
        wrapMode: Text.NoWrap
    }

    StyledText {
        x: Math.round(row.width * 0.54)
        width: row.width - x - row.inset
        anchors.verticalCenter: parent.verticalCenter
        text: row.detail
        color: Theme.surfaceVariantText
        font.pixelSize: Theme.fontSizeMedium
        wrapMode: Text.NoWrap
    }
}
