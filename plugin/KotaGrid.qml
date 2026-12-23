// Adapted from DankMaterialShell Modules/DDash/DashWidgetGrid.qml and
// Modules/DDash/Overview/DashCardGrid.qml and DashCardSlot.qml (MIT).
// DankMaterialShell: Copyright (c) 2025 Avenge Media LLC, MIT License.
//
// What changed: cards are instances ("limit#3") of a type; the definitions passed in are the tab's
// allowed types ({ type, text, icon, component, w, h, minW, minH, maxW, maxH, options, category }), the
// type part finds a card's definition, the whole id keys its place, selection and options. A tab holds
// each type once (a limit card or chart once per account, KotaCardTypes.newOptionsFor), the add menu
// and the edit panel's catalog give each new card its own id, and the options edit the one card they
// were opened for. With Dux's docked edit panel (editSession.panel) the grid is the panel's editGrid,
// as Dux's DashWidgetGrid: catalog, canPlace, drag in from the panel and drag back onto it to remove. The layout lives in kotaBar's plugin data (KotaWidget.tabLayouts /
// setTabLayout), not in Dux's dashOptions. The options sheet sits on `sheetParent` (the panel), so a
// small card or the pages' clip never cuts it. The column count follows the panel's width (as Dux's
// overview grid follows its panel columns).
pragma ComponentBehavior: Bound

import QtQuick
import qs.Common
import qs.Widgets
import qs.Modules.ControlCenter
import qs.Modules.ControlCenter.Widgets
import qs.Modules.Settings.Widgets
import qs.Modules.DDash
import qs.Modules.DDash.Overview
import "cards"
import "KotaCards.js" as KotaCards

Item {
    id: root

    property string tabId: ""
    property var kota: null
    property var definitions: []
    // KotaCardTypes: newOptionsFor (what a new card starts with, or null: already on the tab)
    property var cardTypes: null
    property var editSession: null
    // The tab's default layout while nothing is saved (null: one card of each allowed type)
    property var defaults: null
    property bool editMode: false
    property bool live: Window.window?.visible ?? false
    property int columns: DashMetrics.defaultGridColumns
    property int columnCap: DashMetrics.maximumGridColumns
    property int rowBudget: DashMetrics.maximumGridRows
    property int storedColumns: DashMetrics.defaultGridColumns
    property int previewColumns: 0
    signal panelColumnPreview(int columns)
    signal panelColumnCommit(int columns)
    signal navFocusRequested(bool backwards)
    property string preferredFocusId: ""
    signal cardFocused(string id)
    signal editRequested()
    property real cardRadius: Theme.cornerRadiusXL
    property var transientSurfaceTracker: null
    // Where the options sheet is drawn (the panel); the grid itself when none is given
    property Item sheetParent: null
    readonly property var savedLayout: kota && kota.tabLayouts ? (kota.tabLayouts[tabId] ?? null) : null
    readonly property var widgets: KotaCards.resolve(definitions, savedLayout ?? defaults)
    // A type can be placed while the tab does not hold it yet and a new instance fits the panel.
    readonly property var candidates: definitions.map(spec => {
        const options = cardTypes ? cardTypes.newOptionsFor(spec, widgets) : {};
        return {
            spec: spec,
            options: options,
            size: options === null ? null : KotaCards.fitNewCard(widgets, columns, rowBudget, spec.type, spec,
                {w: spec.minW, h: spec.minH, sizes: spec.sizes}, isAvailable)
        };
    })
    readonly property var addable: candidates.filter(candidate => candidate.size !== null)
    // The edit panel's list (Dux's catalog): one entry per type; "added" once the tab holds all it can
    readonly property var catalog: candidates.map(candidate => ({
                "id": candidate.spec.type,
                "text": candidate.spec.text,
                "icon": candidate.spec.icon,
                "category": candidate.spec.category ?? "limits",
                "description": "",
                "added": candidate.options === null
            }))
    readonly property var editGrid: root
    readonly property bool panelOptions: editSession?.panel ?? false
    readonly property var heldItem: grid.heldItem
    readonly property point dragScenePoint: grid.dragScenePoint
    // The grid fills this item, so its coordinates are this item's.
    readonly property rect dragRect: grid.dragRect
    readonly property Item focusTarget: root
    readonly property Item previousFocusTarget: lastFocusEntry
    readonly property bool blocksTabNavigation: editMode || addMenu.open || optionsSheet.shown
        || keyboardSlots().some(slot => slot.keyboardFocused && slot.cardItem.blocksTabNavigation)
    readonly property bool cardResizing: grid.sizePreview !== null
    readonly property bool cardInteracting: grid.interacting
    readonly property bool optionsShown: optionsSheet.shown
    readonly property bool menuOpen: addMenu.open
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

    function isAvailable(id) {
        return specFor(id) !== null;
    }

    function previewPanelColumns(startCol, width) {
        const wanted = Math.min(columnCap, startCol + width);
        const next = wanted > storedColumns ? wanted : 0;
        if (next === previewColumns)
            return;
        previewColumns = next;
        panelColumnPreview(next);
    }

    function clearColumnPreview() {
        if (!previewColumns)
            return;
        previewColumns = 0;
        panelColumnPreview(0);
    }

    function updateWidget(index, changes) {
        grid.commitChange(index, changes);
    }

    // A new card: the type's next free instance id, and the type's own first option values (a limit
    // card takes an account no other card shows)
    function addCard(candidate) {
        const spec = candidate.spec;
        const item = Object.assign({
            "id": KotaCards.newInstanceId(spec.type, root.widgets),
            "w": candidate.size.w,
            "h": candidate.size.h
        }, candidate.options);
        root.save(KotaCards.resolve(root.definitions, root.widgets.concat([item])));
    }

    // ---------- the edit panel's side (Dux's DashWidgetGrid) ----------
    function candidateFor(type) {
        return addable.find(candidate => candidate.spec.type === type) ?? null;
    }

    function canPlace(type) {
        return candidateFor(type) !== null;
    }

    function addEntry(type) {
        const candidate = candidateFor(type);
        if (!candidate)
            return false;
        addCard(candidate);
        return true;
    }

    property var externalOptions: ({})

    function hoverNew(type, scenePoint) {
        const candidate = candidateFor(type);
        if (!candidate) {
            grid.clearExternal();
            return false;
        }
        externalOptions = candidate.options;
        return grid.hoverExternalAt({
            "id": KotaCards.newInstanceId(type, widgets),
            "w": candidate.size.w,
            "h": candidate.size.h
        }, scenePoint, DashMetrics.gridGap);
    }

    function dropNew(type) {
        const id = grid.externalItem?.id ?? "";
        if (KotaCards.typeOf(id) !== type)
            return false;
        const options = externalOptions;
        Qt.callLater(() => {
            const items = grid.takeExternal();
            if (items)
                grid.commitHandler(items.map(item => item.id === id ? Object.assign({}, item, options) : item));
        });
        return true;
    }

    function clearExternal() {
        grid.clearExternal();
    }

    function hasItem(key) {
        return widgets.some(w => w.id === key);
    }

    function optionsTarget(key) {
        const spec = specFor(key);
        if (!spec || !hasItem(key))
            return null;
        const index = () => widgets.findIndex(w => w.id === key);
        return {
            "kind": "widget",
            "entryId": tabId,
            "key": key,
            "icon": spec.icon,
            "text": spec.text,
            "remove": () => save(widgets.filter(w => w.id !== key)),
            "valueFor": k => widgets[index()]?.[k],
            "commit": (k, value) => updateWidget(index(), {
                    [k]: value
                })
        };
    }

    function selectWidget(id) {
        if (KotaCards.optionSpecs(specFor(id)).length > 0)
            editSession.select({
                "kind": "widget",
                "entryId": tabId,
                "key": id
            });
    }

    function requestOptions(id) {
        if (panelOptions)
            selectWidget(id);
        else
            optionsSheet.presentFor(id);
    }

    // From the empty tab: edit mode first (which closes any menu), then the add menu once that change
    // has settled
    function addFromEmpty() {
        if (!addable.length)
            return;
        if (!editMode)
            editRequested();
        // The docked edit panel lists the cards itself
        if (editSession?.panel || editSession?.dock)
            return;
        Qt.callLater(() => {
            if (root.editMode && root.addable.length && !addMenu.open)
                addMenu.openAt(emptyMenuAnchor);
        });
    }

    function keyboardSlots() {
        const result = [];
        for (let i = 0; i < slots.count; ++i) {
            const slot = slots.itemAt(i);
            if (slot?.visible && slot.enabled && slot.focusTarget?.visible && slot.focusTarget.enabled)
                result.push(slot);
        }
        return result.sort((a, b) => a.y - b.y || (I18n.isRtl ? b.x - a.x : a.x - b.x));
    }

    function focusSlot(slot, reason) {
        if (!slot)
            return false;
        const changed = slot.widget.id !== preferredFocusId;
        slot.focusTarget.forceActiveFocus(reason);
        cardFocused(slot.widget.id);
        if (changed && reason !== Qt.OtherFocusReason)
            ringHold.restart();
        return true;
    }

    function preferredSlot(items) {
        return items.find(slot => slot.widget.id === preferredFocusId) ?? items[0];
    }

    function requestFocus(backwards) {
        const items = keyboardSlots();
        if (!editMode && !items.length && emptyAction.enabled) {
            emptyAction.forceActiveFocus(backwards ? Qt.BacktabFocusReason : Qt.TabFocusReason);
            return;
        }
        if (editMode || !focusSlot(backwards ? items[items.length - 1] : preferredSlot(items),
                                  backwards ? Qt.BacktabFocusReason : Qt.TabFocusReason))
            navFocusRequested(backwards);
    }

    function restoreFocus() {
        ringHold.stop();
        return !editMode && focusSlot(preferredSlot(keyboardSlots()), Qt.OtherFocusReason);
    }

    function moveCardFocus(direction) {
        if (editMode)
            return false;
        const items = keyboardSlots();
        const index = items.findIndex(slot => slot.keyboardFocused);
        if (index < 0)
            return focusSlot(preferredSlot(items), Qt.TabFocusReason);
        const next = KotaCards.neighborInDirection(items.map(slot => slot.slot), index, direction);
        return focusSlot(items[next], Qt.TabFocusReason);
    }

    function cycleCardFocus(backwards, wrap = true) {
        const items = keyboardSlots();
        if (editMode || !items.length)
            return false;
        const index = items.findIndex(slot => slot.keyboardFocused);
        const next = index < 0 && backwards ? items.length - 1 : index + (backwards ? -1 : 1);
        const slot = items[wrap ? (next + items.length) % items.length : next];
        return focusSlot(slot, backwards ? Qt.BacktabFocusReason : Qt.TabFocusReason);
    }

    function handleKeyEvent(event) {
        if (addMenu.open || optionsSheet.shown) {
            if (event.key !== Qt.Key_Escape)
                return false;
            dismissOptions();
            return true;
        }
        if (editMode)
            return false;
        const focused = keyboardSlots().find(slot => slot.keyboardFocused);
        if (!focused)
            return false;
        if (focused.cardItem.handleKeyEvent?.(event) === true)
            return true;
        if (focused.cardItem.blocksTabNavigation || (event.key !== Qt.Key_Tab && event.key !== Qt.Key_Backtab))
            return false;
        const backwards = event.key === Qt.Key_Backtab || !!(event.modifiers & Qt.ShiftModifier);
        if (!cycleCardFocus(backwards, false))
            navFocusRequested(backwards);
        return true;
    }

    Item {
        id: lastFocusEntry
        function requestFocus() {
            root.requestFocus(true);
        }
    }

    Timer {
        id: ringHold
        interval: DashMetrics.focusFlashHold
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
        dropHeight: parent?.height ?? 0
        dragsOutside: (index, scenePoint) => root.editSession?.overDock(scenePoint) ?? false
        // Deferred: removing now would destroy the card inside its own release handler.
        dropHandler: (index, scenePoint) => {
            if (!grid.heldOutside)
                return false;
            root.editSession.cardReturned();
            Qt.callLater(() => {
                root.save(root.widgets.filter((w, i) => i !== index));
                grid.cancelInteraction();
            });
            return true;
        }
        slotLayout: KotaCards.packCards(layoutItems, placementOrder, root.columns, width, DashMetrics.gridGap, DashMetrics.gridRowUnit, I18n.isRtl, id => root.specFor(id) !== null)
        commitHandler: items => {
            // kotaBar's own: a drop that would push a card below the panel's last row snaps back
            // (Dux keeps it and lets the layout outgrow the panel).
            const before = root.widgets.map((w, i) => i);
            const limit = KotaCards.rowLimit(root.widgets, before, root.columns, root.rowBudget, root.isAvailable);
            if (KotaCards.packCells(items, items.map((w, i) => i), root.columns, root.isAvailable).rows > limit) {
                root.clearColumnPreview();
                return;
            }
            if (root.previewColumns)
                root.panelColumnCommit(root.previewColumns);
            root.clearColumnPreview();
            root.save(KotaCards.resolve(root.definitions, items));
        }
        onSizePreviewChanged: {
            if (!sizePreview)
                root.clearColumnPreview();
        }

        Repeater {
            id: slots
            model: grid.tileModel

            DEditableGridSlot {
                id: slot
                grid: grid
                readonly property var widget: JSON.parse(json)
                readonly property var spec: root.specFor(widget.id)

                hoverMargin: DashMetrics.gridGap / 2
                hideOutside: true
                selected: root.editSession?.isSelected(root.tabId, widget.id) ?? false
                onClicked: if (root.panelOptions)
                    root.selectWidget(widget.id)
                onPressAndHold: if (root.panelOptions)
                    root.selectWidget(widget.id)

                readonly property Item cardItem: content.item
                readonly property Item focusTarget: cardItem?.focusTarget ?? cardItem
                readonly property bool keyboardFocused: content.activeFocus
                property int startCol: 0
                property real startPitch: DashMetrics.preferredColumnWidth + DashMetrics.gridGap

                function startResize(px, py) {
                    startCol = slot.slot?.col ?? 0;
                    startPitch = (grid.width + DashMetrics.gridGap) / root.columns;
                    beginResize(px, py);
                }

                onResizeRequested: (requestedWidth, requestedHeight) => {
                    const w = Math.round((requestedWidth + DashMetrics.gridGap) / startPitch);
                    const h = Math.round((requestedHeight + DashMetrics.gridGap) / (DashMetrics.gridRowUnit + DashMetrics.gridGap));
                    const wanted = KotaCards.nearestSize(spec,
                        KotaCards.dimension(w, spec.minW, Math.min(spec.maxW, root.columnCap - startCol), spec.w),
                        KotaCards.dimension(h, spec.minH, spec.maxH, spec.h));
                    const min = {w: spec.minW, h: spec.minH, sizes: spec.sizes};
                    root.previewPanelColumns(startCol, wanted.w);
                    // kotaBar's own: check the size against the layout the preview will show. Dux checks the
                    // first move against the unpinned items in their stored order, while its preview pins
                    // them and places the resized card first, so a size that fitted could still push
                    // another card past the panel's last row.
                    if (!grid.pinnedCells)
                        grid.pin();
                    const fit = (size) => KotaCards.fitResizeFirst(grid.pinnedItems, grid.placementOrder, root.columns,
                        root.rowBudget, index, size, min, root.isAvailable);
                    let size = fit(wanted) ?? {w: slot.slot.cols, h: slot.slot.rows};
                    if (size.w !== wanted.w) {
                        root.previewPanelColumns(startCol, size.w);
                        size = fit(size) ?? {w: slot.slot.cols, h: slot.slot.rows};
                    }
                    grid.previewSize(index, size);
                }

                Loader {
                    id: content
                    anchors.fill: parent
                    sourceComponent: slot.spec?.component ?? null
                    active: root.live && slot.spec !== null
                    enabled: !root.editMode
                    activeFocusOnTab: enabled && active
                    onActiveFocusChanged: if (activeFocus) root.cardFocused(slot.widget.id)
                    clip: true
                    onLoaded: {
                        if ("kota" in item)
                            item.kota = root.kota;
                        if ("live" in item)
                            item.live = Qt.binding(() => root.live);
                        if ("widgetId" in item)
                            item.widgetId = slot.widget.id;
                        // The card types on the same tab, for cards that defer to a neighbour
                        if ("tabTypes" in item)
                            item.tabTypes = Qt.binding(() => root.widgets.map(w => KotaCards.typeOf(w.id)));
                        if ("widgetOptions" in item)
                            item.widgetOptions = Qt.binding(() => {
                                const cell = slot.slot;
                                return cell ? Object.assign({}, slot.widget, {w: cell.cols, h: cell.rows}) : slot.widget;
                            });
                    }
                }

                Rectangle {
                    anchors.fill: parent
                    z: 2
                    radius: DashMetrics.cardRadius
                    color: "transparent"
                    border.width: Theme.focusRingWidth
                    border.color: Theme.focusRingColor
                    opacity: slot.keyboardFocused && ringHold.running ? 1 : 0
                    Behavior on opacity {
                        enabled: DashMetrics.animationsEnabled
                        NumberAnimation {
                            duration: DashMetrics.fadeDuration
                            easing.type: Easing.BezierSpline
                            easing.bezierCurve: Theme.expressiveCurves.expressiveEffects
                        }
                    }
                }

                Loader {
                    anchors.fill: parent
                    anchors.margins: -PopoutMetrics.editOverflow
                    z: 2
                    active: root.editMode || slot.resizing

                    sourceComponent: DashEditChrome {
                        id: chrome
                        // With the edit panel a click on the card opens its options.
                        optionsButtonAllowed: !root.panelOptions
                        visible: root.editMode && (!root.panelOptions || slot.selected || slot.chromeActive || chrome.keyboardFocused)
                        selected: slot.selected
                        buttonsShown: !root.panelOptions || slot.chromeActive || chrome.buttonFocused
                        enabled: slot.interactionEnabled
                        cornerRadius: root.cardRadius
                        dragging: slot.dragging
                        resizing: slot.resizing
                        hasOptions: KotaCards.optionSpecs(slot.spec).length > 0
                        sizeText: (grid.sizePreview?.index === slot.index ? grid.sizePreview.changes.w : slot.widget.w) + "×" + (grid.sizePreview?.index === slot.index ? grid.sizePreview.changes.h : slot.widget.h)
                        onRemoveRequested: root.save(root.widgets.filter((w, i) => i !== slot.index))
                        onOptionsRequested: root.requestOptions(slot.widget.id)
                        onResizeStarted: (px, py) => slot.startResize(px, py)
                        onResizeMoved: (px, py) => slot.resizeTo(px, py)
                        onResizeEnded: slot.finishResize()
                        onResizeCanceled: slot.cancelResize()
                    }
                }
            }
        }
    }

    // The empty tab's hint is also its action: a click (or Enter/Space) turns on edit mode and opens
    // the add menu right away.
    Item {
        id: emptyAction

        anchors.centerIn: parent
        width: parent.width
        height: emptyState.height
        visible: !root.widgets.some(w => root.specFor(w.id) !== null)
        enabled: visible && root.addable.length > 0

        Keys.onPressed: event => {
            if (event.key === Qt.Key_Return || event.key === Qt.Key_Enter || event.key === Qt.Key_Space) {
                root.addFromEmpty();
                event.accepted = true;
            } else if (event.key === Qt.Key_Tab || event.key === Qt.Key_Backtab) {
                root.navFocusRequested(event.key === Qt.Key_Backtab || !!(event.modifiers & Qt.ShiftModifier));
                event.accepted = true;
            }
        }

        KotaEmptyState {
            id: emptyState
            width: parent.width
            height: Theme.iconSizeLarge * 4
            iconName: "widgets"
            title: I18n.trFor("kotaBar", "No cards")
        }

        MouseArea {
            anchors.fill: parent
            cursorShape: Qt.PointingHandCursor
            onClicked: root.addFromEmpty()
        }

        // The menu opens under the hint, centred on it
        Item {
            id: emptyMenuAnchor
            anchors.horizontalCenter: parent.horizontalCenter
            anchors.bottom: parent.bottom
            anchors.bottomMargin: Theme.spacingL
            width: CcMetrics.menuMinWidth
            height: 0
        }

        Rectangle {
            anchors.fill: parent
            radius: root.cardRadius
            color: "transparent"
            border.width: Theme.focusRingWidth
            border.color: Theme.focusRingColor
            visible: emptyAction.activeFocus
        }
    }

    CcMenu {
        id: addMenu
        transientSurfaceTracker: root.transientSurfaceTracker
        items: root.addable.map(candidate => ({
                    label: candidate.spec.text,
                    iconName: candidate.spec.icon,
                    action: () => root.addCard(candidate)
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
