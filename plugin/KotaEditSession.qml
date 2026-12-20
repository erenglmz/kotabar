// Adapted from DankMaterialShell Modules/DDash/DashEditSession.qml (MIT).
// DankMaterialShell: Copyright (c) 2025 Avenge Media LLC, MIT License.
//
// What changed: the edit history covers kotaBar's own panel data (its tabs, layouts and panel sizes,
// KotaWidget.panelSnapshot) instead of Dux's dashCards/dashOptions, and a selection names a card by
// its instance id ("limit#2"). A "page" selection is a tab's own options (name and icon).
import QtQuick
import qs.Common
import qs.Services

QtObject {
    id: root

    property var kota: null
    property bool active: false
    property string pageId: ""
    property bool panel: false
    property var selection: null
    // The docked panel: a card dropped on it goes back into the widget list.
    property Item dock: null
    // The gap to the body counts as the dock, as the body clips a card dragged into it.
    property real dockGap: 0

    signal cardReturned
    readonly property bool canUndo: undoStack.length > 0
    // Dux's EditHistory keeps this many steps
    readonly property int maxSteps: 50
    property string snapshot: ""
    property string undoBase: ""
    property var undoStack: []

    onActiveChanged: begin()
    onPanelChanged: {
        if (!panel)
            selection = null;
    }
    Component.onCompleted: begin()

    function state() {
        return kota ? kota.panelSnapshot() : "";
    }

    function begin() {
        snapshot = active ? state() : "";
        undoBase = snapshot;
        undoStack = [];
        selection = null;
    }

    function track() {
        if (!active)
            return;
        const now = state();
        if (now === undoBase)
            return;
        undoStack = undoStack.concat([undoBase]).slice(-maxSteps);
        undoBase = now;
    }

    function undo() {
        if (undoStack.length === 0)
            return;
        undoBase = undoStack[undoStack.length - 1];
        undoStack = undoStack.slice(0, -1);
        kota?.restorePanelSnapshot(undoBase);
    }

    function discard() {
        if (snapshot !== "")
            kota?.restorePanelSnapshot(snapshot);
    }

    function overDock(scenePoint) {
        if (!dock)
            return false;
        const point = dock.mapFromItem(null, scenePoint.x, scenePoint.y);
        return point.y >= 0 && point.y <= dock.height && point.x >= -dockGap && point.x <= dock.width + dockGap;
    }

    function select(target) {
        if (active)
            selection = target;
    }

    function clearSelection() {
        selection = null;
    }

    function selectPage(entryId) {
        select({
            "kind": "page",
            "entryId": entryId,
            "key": entryId
        });
    }

    function isSelected(entryId, key) {
        const s = selection;
        return !!s && s.entryId === entryId && s.key === key;
    }

    // Deferred, so a write that saves several keys lands as one undo step.
    property Connections dataWatch: Connections {
        target: root.kota ? (root.kota.pluginService || PluginService) : null
        enabled: root.active && root.kota !== null

        function onPluginDataChanged(changedId) {
            if (changedId === root.kota.pluginId)
                Qt.callLater(root.track);
        }
    }
}
