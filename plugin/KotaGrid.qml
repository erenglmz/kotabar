// Adapted from DankMaterialShell Modules/DDash/DashWidgetGrid.qml (MIT)
//
// What changed: cards are instances ("limit#3") of a type; the definitions passed in are the tab's
// allowed types ({ type, text, icon, component, w, h, minW, minH, maxW, maxH, options, tabs }), the
// type part finds a card's definition, the whole id keys its place, selection and options. So every
// allowed type stays addable, the add menu gives each new card its own id, and the options sheet edits
// the one card it was opened for. The layout lives in kotaBar's plugin data (KotaWidget.tabLayouts /
// setTabLayout), not in Dux's dashOptions. The options sheet sits on `sheetParent` (the panel), so a
// small card or the pages' clip never cuts it. The column count follows the panel's width (as Dux's
// overview grid follows its panel columns). Keyboard focus walking between cards is left out (Dux's
// FocusNavigation.js cannot be imported from a plugin).
pragma ComponentBehavior: Bound

import QtQuick
import qs.Common
import qs.Widgets
import qs.Modules.ControlCenter.Widgets
import qs.Modules.Settings.Widgets
import qs.Modules.DDash
import qs.Modules.DDash.Overview
import "KotaCards.js" as KotaCards

Item {
    id: root

    property string tabId: ""
    property var kota: null
    property var definitions: []
    property bool editMode: false
    property bool live: Window.window?.visible ?? false
    property int columns: DashMetrics.defaultGridColumns
    property real cardRadius: Theme.cornerRadiusXL
    property var transientSurfaceTracker: null
    // Where the options sheet is drawn (the panel); the grid itself when none is given
    property Item sheetParent: null
    readonly property var savedLayout: kota && kota.tabLayouts ? (kota.tabLayouts[tabId] ?? null) : null
    readonly property var widgets: KotaCards.resolve(definitions, savedLayout)
    // One type can be placed many times: every allowed type stays addable
    readonly property var addable: definitions
    readonly property Item focusTarget: grid
    readonly property bool blocksTabNavigation: editMode || addMenu.open || optionsSheet.shown
    readonly property bool cardResizing: grid.sizePreview !== null
    readonly property bool cardInteracting: grid.interacting
    readonly property bool optionsShown: optionsSheet.shown
    // The panel's narrowest width in columns still holds every card (Dux's overview usedColumns)
    readonly property int usedColumns: grid.slotLayout.slots.reduce((used, slot) => slot ? Math.max(used, slot.col + slot.cols) : used, 0)

    implicitHeight: Math.max(DashMetrics.tabMinHeight, grid.implicitHeight)
    LayoutMirroring.enabled: I18n.isRtl
    LayoutMirroring.childrenInherit: true

    function save(items) {
        kota?.setTabLayout(tabId, items);
    }

    function resetWidgets() {
        kota?.setTabLayout(tabId, null);
    }

    function clearWidgets() {
        save([]);
    }

    function openAddMenu(anchor) {
        addMenu.openAt(anchor);
    }

    function dismissOptions() {
        addMenu.close();
        optionsSheet.dismiss();
    }

    function revealFocus() {
        const target = root.Window.window?.activeFocusItem;
        if (!target)
            return;
        let ancestor = target.parent;
        while (ancestor && ancestor !== root)
            ancestor = ancestor.parent;
        if (!ancestor)
            return;
        while (ancestor && !("contentY" in ancestor && "contentHeight" in ancestor))
            ancestor = ancestor.parent;
        if (!ancestor)
            return;
        if (typeof ancestor.revealRange === "function") {
            const inContent = target.mapToItem(ancestor.contentItem, 0, 0);
            ancestor.revealRange(inContent.y - Theme.spacingS, inContent.y + target.height + Theme.spacingS);
            return;
        }
        const point = target.mapToItem(ancestor, 0, 0);
        let offset = 0;
        if (point.y < Theme.spacingS)
            offset = point.y - Theme.spacingS;
        if (point.y + target.height > ancestor.height - Theme.spacingS)
            offset = point.y + target.height - ancestor.height + Theme.spacingS;
        ancestor.contentY = Math.max(0, Math.min(ancestor.contentHeight - ancestor.height, ancestor.contentY + offset));
    }

    readonly property Item windowFocusItem: Window.activeFocusItem
    onWindowFocusItemChanged: {
        if (live)
            revealFocus();
    }

    function specFor(id) {
        return KotaCards.specFor(definitions, id);
    }

    function updateWidget(index, changes) {
        grid.commitChange(index, changes);
    }

    // A new card: the type's next free instance id, and the type's own first option values (a limit
    // card takes an account no other card shows)
    function addCard(spec) {
        const item = {
            "id": KotaCards.newInstanceId(spec.type, root.widgets)
        };
        if (typeof spec.initial === "function")
            Object.assign(item, spec.initial(root.widgets));
        root.save(KotaCards.resolve(root.definitions, root.widgets.concat([item])));
    }

    function handleKeyEvent(event) {
        if (event.key !== Qt.Key_Escape || !(addMenu.open || optionsSheet.shown))
            return false;
        addMenu.close();
        optionsSheet.dismiss();
        return true;
    }

    onEditModeChanged: {
        addMenu.close();
        optionsSheet.dismiss();
    }

    DEditableGrid {
        id: grid
        width: parent.width
        editMode: root.editMode
        sourceItems: root.widgets
        slotLayout: KotaCards.packCards(layoutItems, placementOrder, root.columns, width, DashMetrics.gridGap, DashMetrics.gridRowUnit, I18n.isRtl, id => root.specFor(id) !== null)
        commitHandler: items => root.save(KotaCards.resolve(root.definitions, items))

        Repeater {
            id: slots
            model: grid.tileModel

            DEditableGridSlot {
                id: slot
                grid: grid
                readonly property var widget: JSON.parse(json)
                readonly property var spec: root.specFor(widget.id)

                onResizeRequested: (requestedWidth, requestedHeight) => {
                    const cellWidth = (grid.width + DashMetrics.gridGap) / root.columns;
                    grid.previewSize(index, {
                        w: KotaCards.dimension(Math.round((requestedWidth + DashMetrics.gridGap) / cellWidth), spec.minW, spec.maxW, spec.w),
                        h: KotaCards.dimension(Math.round((requestedHeight + DashMetrics.gridGap) / (DashMetrics.gridRowUnit + DashMetrics.gridGap)), spec.minH, spec.maxH, spec.h)
                    });
                }

                Loader {
                    id: content
                    anchors.fill: parent
                    sourceComponent: slot.spec?.component ?? null
                    active: root.live && slot.spec !== null
                    enabled: !root.editMode
                    clip: true
                    onLoaded: {
                        if ("kota" in item)
                            item.kota = root.kota;
                        if ("live" in item)
                            item.live = Qt.binding(() => root.live);
                        if ("widgetId" in item)
                            item.widgetId = slot.widget.id;
                        if ("widgetOptions" in item)
                            item.widgetOptions = Qt.binding(() => slot.widget);
                    }
                }

                Loader {
                    anchors.fill: parent
                    anchors.margins: -PopoutMetrics.editOverflow
                    z: 2
                    active: root.editMode || slot.resizing

                    sourceComponent: DashEditChrome {
                        visible: root.editMode
                        enabled: slot.interactionEnabled
                        cornerRadius: root.cardRadius
                        dragging: slot.dragging
                        resizing: slot.resizing
                        hasOptions: KotaCards.optionSpecs(slot.spec).length > 0
                        sizeText: (grid.sizePreview?.index === slot.index ? grid.sizePreview.changes.w : slot.widget.w) + "×" + (grid.sizePreview?.index === slot.index ? grid.sizePreview.changes.h : slot.widget.h)
                        onRemoveRequested: root.save(root.widgets.filter((w, i) => i !== slot.index))
                        onOptionsRequested: optionsSheet.presentFor(slot.widget.id)
                        onResizeStarted: (px, py) => slot.beginResize(px, py)
                        onResizeMoved: (px, py) => slot.resizeTo(px, py)
                        onResizeEnded: slot.finishResize()
                        onResizeCanceled: slot.cancelResize()
                    }
                }
            }
        }
    }

    CcEmptyState {
        anchors.centerIn: parent
        visible: root.widgets.length === 0
        iconName: "widgets"
        title: I18n.trFor("kotaBar", "No widgets")
        subtitle: I18n.trFor("kotaBar", "Add widget")
    }

    CcMenu {
        id: addMenu
        transientSurfaceTracker: root.transientSurfaceTracker
        items: root.addable.map(spec => ({
                    label: spec.text,
                    iconName: spec.icon,
                    action: () => root.addCard(spec)
                }))
    }

    CcSheetDialog {
        id: optionsSheet

        property string widgetId: ""
        readonly property int widgetIndex: root.widgets.findIndex(w => w.id === widgetId)
        readonly property var widget: root.widgets[widgetIndex] ?? {}
        readonly property var spec: root.specFor(widgetId)

        function presentFor(id) {
            widgetId = id;
            present();
        }

        parent: root.sheetParent ?? root
        backdrop: grid
        panelWidth: DashMetrics.optionSheetWidth
        iconName: spec?.icon ?? "tune"
        title: spec?.text ?? ""
        subtitle: I18n.trFor("kotaBar", "Options")
        showScrollBar: false

        SettingsGroup {
            width: parent.width
            slotColor: Theme.chipSurface

            Repeater {
                model: KotaCards.optionSpecs(optionsSheet.spec)

                DashOptionRow {
                    required property var modelData

                    spec: modelData
                    value: optionsSheet.widget[modelData.key]
                    onCommitted: next => root.updateWidget(optionsSheet.widgetIndex, {
                            [modelData.key]: next
                        })
                }
            }
        }
    }
}
