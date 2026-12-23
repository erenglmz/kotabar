// Adapted from DankMaterialShell Modules/DDash/DashEditPanel.qml (MIT).
// DankMaterialShell: Copyright (c) 2025 Avenge Media LLC, MIT License.
//
// What changed: the catalog, the cards' options and the history are kotaBar's (KotaGrid, KotaCardTypes,
// KotaEditSession), not DashRegistry's. A card's options are kotaBar's own option specs on Dux's
// DashOptionsForm. A tab's own options (its name and icon; the Pano has none) are kotaBar's own form,
// and removing a tab is the panel's Remove button while those options are shown.
pragma ComponentBehavior: Bound

import QtQuick
import qs.Common
import qs.DCommon.Widgets
import qs.Widgets
import qs.Modules.ControlCenter.Components
import qs.Modules.DDash.Overview
import "KotaCards.js" as KotaCards

CcDockedEditPanel {
    id: root

    required property var session
    property var kota: null
    property var tabItem: null
    property string entryId: ""
    property var categoryList: []

    readonly property var editGrid: tabItem?.editGrid ?? null
    readonly property bool userTab: entryId !== "" && entryId !== KotaCards.PANO
    readonly property var pageTarget: ({
            "kind": "page",
            "entryId": entryId,
            "key": entryId,
            "icon": kota ? kota.tabIcon(entryId) : "tune",
            "text": kota ? kota.tabText(entryId) : "",
            "remove": userTab ? (() => root.removeTab()) : undefined
        })
    readonly property var target: {
        const s = session.selection;
        if (s?.kind === "page")
            return pageTarget;
        return s ? (editGrid?.optionsTarget(s.key) ?? null) : null;
    }
    readonly property bool canGoBack: session.selection !== null
    readonly property bool selectionLost: {
        const s = session.selection;
        return !!s && s.kind !== "page" && !(editGrid?.hasItem(s.key) ?? false);
    }

    signal discardRequested
    signal tabRemoved

    function back() {
        if (!canGoBack)
            return false;
        session.clearSelection();
        return true;
    }

    function dropLostSelection() {
        if (selectionLost)
            session.clearSelection();
    }

    function removeTab() {
        const id = entryId;
        session.clearSelection();
        tabRemoved();
        Qt.callLater(() => root.kota?.removeTab(id));
    }

    widgets: editGrid?.catalog ?? []
    canAdd: id => editGrid?.canPlace(id) ?? false
    categories: categoryList
    grid: editGrid
    listShown: editGrid !== null
    canUndo: session.canUndo
    heightModes: false
    returnWidgetId: floating ? "" : KotaCards.typeOf(editGrid?.heldItem?.id ?? "")
    returnPoint: editGrid?.dragScenePoint ?? Qt.point(0, 0)
    returnRect: editGrid ? mapFromItem(editGrid, editGrid.dragRect) : Qt.rect(0, 0, 0, 0)
    clearable: (editGrid?.widgets.length ?? 0) > 0
    detail: target === null ? null : target.kind === "page" ? pageForm : widgetForm
    detailIcon: target?.icon ?? ""
    detailTitle: target?.text ?? ""
    detailSubtitle: target?.kind === "page" ? I18n.trFor("kotaBar", "Tab") : I18n.trFor("kotaBar", "Options")
    detailBack: canGoBack
    removable: target?.remove !== undefined
    menuItems: userTab ? [{
            "iconName": "tune",
            "label": I18n.trFor("kotaBar", "Tab options"),
            "action": () => root.session.selectPage(root.entryId)
        }] : []

    // Deferred: a write can remove the selected item while its own handlers still run.
    onSelectionLostChanged: {
        if (selectionLost)
            Qt.callLater(dropLostSelection);
    }
    // Deferred: adding a card rebuilds the list and destroys the clicked bubble.
    onAddRequested: id => Qt.callLater(() => root.editGrid?.addEntry(id))
    onUndoRequested: session.undo()
    onRemoveRequested: target?.remove()
    onResetRequested: tabItem?.resetWidgets()
    onClearRequested: tabItem?.clearWidgets()
    onCancelRequested: discardRequested()
    onBackRequested: back()
    onCloseRequested: session.clearSelection()

    Binding {
        target: root.session
        property: "dock"
        value: root
        when: !root.floating
    }

    Connections {
        target: root.session

        function onCardReturned() {
            root.landReturn();
        }
    }

    Component {
        id: widgetForm

        DashOptionsForm {
            // target is rebuilt on every commit; reading specs from it would recreate every row.
            specs: KotaCards.optionSpecs(root.editGrid?.specFor(root.session.selection?.key ?? ""))
            valueFor: root.target?.valueFor ?? (key => undefined)
            commit: root.target?.commit ?? ((key, value) => {})
            resettable: false
            settingsLink: false
        }
    }

    // A tab's name and icon
    Component {
        id: pageForm

        Column {
            id: form

            readonly property var entry: root.kota ? root.kota.tabEntry(root.entryId) : null
            readonly property var focusTargets: [nameField]

            spacing: Theme.spacingL

            DTextField {
                id: nameField

                width: parent.width
                labelText: I18n.trFor("kotaBar", "Name")
                placeholderText: root.kota ? root.kota.tabText(root.entryId) : ""
                maximumLength: KotaCards.TAB_NAME_MAX
                text: form.entry?.name ?? ""
                onEditingFinished: {
                    if (form.entry && text.trim() !== form.entry.name)
                        root.kota.updateTab(root.entryId, {"name": text.trim()});
                }
                onAccepted: focus = false
                Component.onCompleted: {
                    if ((form.entry?.name ?? "") === "")
                        Qt.callLater(() => nameField.forceActiveFocus());
                }
            }

            Column {
                width: parent.width
                spacing: Theme.spacingS

                StyledText {
                    text: I18n.trFor("kotaBar", "Icon")
                    font.pixelSize: Theme.fontSizeSmall
                    color: Theme.surfaceVariantText
                }

                Flow {
                    width: parent.width
                    spacing: Theme.spacingS

                    Repeater {
                        model: KotaCards.TAB_ICON_CHOICES

                        DActionButton {
                            required property string modelData
                            readonly property bool chosen: form.entry?.icon === modelData

                            buttonSize: Theme.iconButtonSize
                            iconName: modelData
                            iconSize: Theme.iconSize
                            iconFilled: chosen
                            iconColor: chosen ? Theme.onSecondaryContainer : Theme.onSurfaceVariant
                            backgroundColor: chosen ? Theme.secondaryContainer : "transparent"
                            onClicked: root.kota?.updateTab(root.entryId, {"icon": modelData})
                        }
                    }
                }
            }
        }
    }
}
