// Adapted from DankMaterialShell Modules/DDash/DDashPopout.qml, Modules/DDash/DashTabHost.qml,
// Modules/DDash/DashPageTitle.qml and Modules/DDash/DashPageActions.qml (MIT)
// DankMaterialShell: Copyright (c) 2025 Avenge Media LLC, MIT License.
//
// kotaBar's panel: Dux Dash's editable panel inside the plugin's own popout (Dux's PluginPopout).
// What changed from DDashPopout:
// - It is the popout's content, not a DPopout: the dash surface's own settings (input margin, hover
//   dismiss, resize motion, minimum surface width) are bound on the plugin popout it is given
//   (parentPopout). The plugin popout pads its content by
//   PopoutMetrics.contentPadding; the panel lays itself out on the whole surface (`surface`, reaching
//   over that padding) so its geometry is the dash's own (DashMetrics.contentPadding around).
// - Tabs, their order, position and spacing, the layouts and each tab's panel size come from kotaBar's
//   plugin data (KotaWidget), not from DashRegistry / SettingsData. The Pano is always there; the
//   user's own tabs are added with the tab bar's "+" while editing, and named in the edit panel.
// - Editing docks Dux's edit panel beside the popout as Dux's own dash does (DockedEditLayout), with
//   kotaBar's session, catalog and tab options (KotaEditSession, KotaEditPanel); without the room
//   for it the edit strip and add menu stay (the strip's popover mode is not used).
// - No detail tabs or tab actions. The empty state's Settings button opens kotaBar's settings page.
// - The opening deadline (present when ready) is left to the plugin popout.
pragma ComponentBehavior: Bound

import QtQuick
import qs.Common
import qs.Services
import qs.DCommon.Widgets
import qs.Widgets
import qs.Modules.ControlCenter
import qs.Modules.ControlCenter.Widgets
import qs.Modules.DDash
import qs.Modules.DDash.Overview
import "cards"
import "KotaCards.js" as KotaCards

FocusScope {
    id: root

    // KotaWidget: data, helpers and the plugin data the panel reads and writes
    property var kota: null
    // Set by Dux's PluginPopout when the content is loaded
    property var parentPopout: null
    property var closePopout: null

    readonly property var popout: parentPopout
    readonly property bool presented: popout ? (popout.shouldBeVisible || popout.isClosing) : true

    property string currentTabId: defaultTabId
    property bool editMode: false
    // A panel size being dragged: { id, columns, rows } (Dux's DashMetrics.panelPreview)
    property var panelPreview: null

    // ---------- tabs ----------
    readonly property var visibleTabIds: kota ? kota.tabIds : [KotaCards.PANO]
    readonly property string defaultTabId: visibleTabIds[0] ?? ""
    property var focusedCards: ({})
    readonly property bool editablePage: activeTabId !== ""
    readonly property string activeTabId: currentTabId
    readonly property int currentTabIndex: visibleTabIds.indexOf(currentTabId)
    // While editing with the docked panel the tab bar stays, with its "+" (a new tab) at the end
    readonly property bool addTabShown: editMode && docked && !!kota && kota.canAddTab
    readonly property bool showTabs: (visibleTabIds.length > 1 || addTabShown) && currentTabIndex >= 0
    readonly property bool showHeader: true
    readonly property var tabBarModel: visibleTabIds.map(id => ({
                "icon": root.kota ? root.kota.tabIcon(id) : KotaCards.PANO_ICON,
                "text": root.tabText(id),
                "action": false
            })).concat(addTabShown ? [{
                    "icon": "add",
                    "text": I18n.trFor("kotaBar", "New tab"),
                    "action": true
                }] : [])

    // "+": the new tab opens at once with its options (name and icon) in the edit panel
    function addTab() {
        const id = kota ? kota.addTab() : "";
        if (id === "")
            return;
        Qt.callLater(() => {
            root.currentTabId = id;
            root.editSession.selectPage(id);
        });
    }

    function tabText(id) {
        return kota ? kota.tabText(id) : "";
    }

    readonly property string visibleTabKey: visibleTabIds.join("\n")
    onVisibleTabKeyChanged: {
        if (visibleTabIds.indexOf(currentTabId) < 0)
            currentTabId = defaultTabId;
    }

    // auto: a side bar puts the tabs on the far side, a top or bottom bar on its own edge
    readonly property int effectiveBarPosition: popout ? popout.effectiveBarPosition : SettingsData.Top
    readonly property int navigationEdge: {
        switch (kota ? kota.tabPosition : "auto") {
        case "left":
            return SettingsData.Left;
        case "right":
            return SettingsData.Right;
        case "bottom":
            return SettingsData.Bottom;
        case "center":
            return SettingsData.Top;
        }
        switch (effectiveBarPosition % 4) {
        case SettingsData.Left:
            return SettingsData.Right;
        case SettingsData.Right:
            return SettingsData.Left;
        default:
            return effectiveBarPosition % 4;
        }
    }
    readonly property bool verticalNavigation: showTabs && (navigationEdge === SettingsData.Left || navigationEdge === SettingsData.Right)
    readonly property real navigationWidth: verticalNavigation ? Theme.navigationRailWidth + DashMetrics.contentGap : 0

    // ---------- panel size ----------
    readonly property var popoutScreen: popout ? popout.screen : null
    readonly property real screenWidth: popoutScreen ? popoutScreen.width : NaN
    readonly property real screenHeight: popoutScreen ? popoutScreen.height : NaN
    readonly property int baseColumnCap: DashMetrics.columnCapFor(screenWidth - navigationWidth, false)
    // While docked the cap keeps the edit panel's room free (DockedEditLayout.cap)
    readonly property int columnCap: dock.cap
    readonly property real editGutter: editMode ? PopoutMetrics.editOverflow : 0
    readonly property real popupWidth: panelWidthFor(panelColumnsFor(activeTabId))
    readonly property int widestPanelColumns: Math.max(DashMetrics.defaultGridColumns, ...visibleTabIds.map(id => panelColumnsFor(id)))
    readonly property real dpr: popout ? popout.dpr : 1

    function panelWidthFor(columns) {
        return DashMetrics.widthFor(false, screenWidth - navigationWidth, columns) + navigationWidth;
    }

    function storedPanel(id) {
        const all = kota ? kota.panelSizes : null;
        const mine = all ? all[id] : null;
        return mine && typeof mine === "object" ? mine : {};
    }

    // A tab with no saved layout shows its own default layout (KotaCardTypes.defaultsFor) and, with
    // it, its own default panel size; once the layout is saved the size is Dux's default again (the
    // size is then written down first, see freezeDefaultPanels).
    function tabDefaultPanel(id) {
        const saved = kota && kota.tabLayouts ? kota.tabLayouts[id] : null;
        return Array.isArray(saved) ? null : cardTypes.defaultPanelFor(id);
    }

    function defaultColumnsFor(id) {
        return Math.min(columnCap, tabDefaultPanel(id)?.columns ?? DashMetrics.defaultGridColumns);
    }

    function defaultRowsFor(id) {
        return tabDefaultPanel(id)?.rows ?? DashMetrics.defaultTabRows;
    }

    function storedColumnsFor(id) {
        const value = Number(storedPanel(id).columns);
        return Math.min(columnCap, Number.isFinite(value) && value > 0 ? DashMetrics.clampColumns(value) : defaultColumnsFor(id));
    }

    function panelColumnsFor(id) {
        return panelPreview?.id === id ? panelPreview.columns : storedColumnsFor(id);
    }

    function panelFloorRowsFor(id) {
        if (panelPreview && panelPreview.id === id)
            return panelPreview.rows;
        const value = Number(storedPanel(id).rows);
        return Number.isFinite(value) && value > 0 ? DashMetrics.clampRows(value) : defaultRowsFor(id);
    }

    // As DashMetrics.panelRowsToStore: a height the content itself sets is not stored
    function panelRowsToStore(rows, contentRows) {
        const base = defaultRowsFor(activeTabId);
        if (rows < base || rows > Math.max(base, contentRows))
            return rows;
        return base;
    }

    // As DashRegistry.setOptions for panelColumns/panelRows: the tab's default value is dropped from
    // the data
    function setPanelSize(id, values) {
        const mine = Object.assign({}, storedPanel(id));
        if ("columns" in values) {
            if (values.columns === defaultColumnsFor(id))
                delete mine.columns;
            else
                mine.columns = values.columns;
        }
        if ("rows" in values) {
            if (values.rows === defaultRowsFor(id))
                delete mine.rows;
            else
                mine.rows = values.rows;
        }
        kota?.setPanelSize(id, Object.keys(mine).length > 0 ? mine : null);
    }

    // The tabs that had no saved layout when the layouts last changed
    property var layoutWasDefault: ({})

    // A tab whose default layout the user has just edited keeps the panel size it had, so the panel
    // does not jump to Dux's default size under the cards.
    function freezeDefaultPanels() {
        const was = layoutWasDefault;
        const now = {};
        const pending = [];
        for (const id of visibleTabIds) {
            const saved = kota && kota.tabLayouts ? kota.tabLayouts[id] : null;
            now[id] = !Array.isArray(saved);
            const size = was[id] && !now[id] ? cardTypes.defaultPanelFor(id) : null;
            if (!size)
                continue;
            const stored = storedPanel(id);
            const values = {};
            if (!("columns" in stored))
                values.columns = size.columns;
            if (!("rows" in stored))
                values.rows = size.rows;
            if (Object.keys(values).length > 0)
                pending.push([id, values]);
        }
        // Record the new state before saving: saving emits pluginDataChanged synchronously, which
        // can re-enter here while the stored size is not read back yet, and must not save again.
        layoutWasDefault = now;
        for (const [id, values] of pending)
            setPanelSize(id, values);
    }

    Connections {
        target: root.kota
        function onTabLayoutsChanged() {
            root.freezeDefaultPanels();
        }
    }

    function resetPanelSize(id) {
        const stored = storedPanel(id);
        if (!("columns" in stored) && !("rows" in stored))
            return;
        kota?.setPanelSize(id, null);
    }

    // ---------- the docked edit panel (Dux's DDashPopout) ----------
    readonly property KotaEditSession editSession: KotaEditSession {
        kota: root.kota
        active: root.editMode
        pageId: root.activeTabId
        dockGap: dock.gap
        panel: dock.fits
    }
    readonly property bool docked: dock.fits
    // Clears the panel chrome's resize grips, which reach past the body edge.
    readonly property real dockChromeReach: PopoutMetrics.editOverflow + Theme.spacingS

    DockedEditLayout {
        id: dock
        popout: root.popout ?? dockFallback
        editMode: root.editMode && root.popout !== null
        wanted: SettingsData.controlCenterEditLayout === "docked"
        panelWidth: CcMetrics.dockedPanelWidth
        panelGap: Math.max(CcMetrics.dockedPanelGap, root.dockChromeReach)
        connectedPanelGap: Math.max(CcMetrics.dockedPanelConnectedGap, root.dockChromeReach)
        minHeight: CcMetrics.dockedPanelMinHeight
        minBodyHeight: DashMetrics.tabMinHeight + DashMetrics.contentPadding * 2 + Theme.navigationHeight + DashMetrics.contentGap
        availableHeight: root.popout ? root.popout.maxBodyHeight : 0
        baseCap: root.baseColumnCap
        pickColumns: root.panelColumnsFor(root.activeTabId)
        keepColumns: root.panelColumnsFor(root.activeTabId)
        widthFor: columns => root.panelWidthFor(columns)
    }
    // DockedEditLayout reads its popout before the plugin popout is handed over
    QtObject {
        id: dockFallback
        readonly property bool usesConnectedSurfaceChrome: false
        readonly property int effectiveBarPosition: SettingsData.Top
        readonly property real popupHeight: 0
        readonly property real alignedX: 0
        readonly property real alignedWidth: 0
        readonly property real screenWidth: 0
        function roomLeftFor(width) {
            return 0;
        }
        function roomRightFor(width) {
            return 0;
        }
        function alignedYFor(overTop, overBottom, height) {
            return 0;
        }
    }

    readonly property real hostInset: PopoutMetrics.contentPadding
    readonly property real horizontalChromeHeight: verticalNavigation || !showHeader ? 0 : (showTabs ? tabBar.implicitHeight : Theme.minimumTouchTargetSize) + DashMetrics.contentGap
    readonly property real surfaceImplicitHeight: horizontalChromeHeight + pages.implicitHeight + DashMetrics.contentPadding * 2
    readonly property bool navigationFocused: tabBar.activeFocus
    readonly property real surfaceRadius: popout ? Math.max(popout.surfaceCornerRadii.x, popout.surfaceCornerRadii.y, popout.surfaceCornerRadii.z, popout.surfaceCornerRadii.w) : Theme.cornerRadiusL

    readonly property bool panelResizing: panelResizer.resizing
    readonly property bool cardResizing: pages.currentItem?.cardResizing ?? false
    property int cardResizeColumns: 0
    property int cardResizeRows: 0
    readonly property bool panelShifted: cardResizing && (panelColumns !== cardResizeColumns || panelRows !== cardResizeRows)
    onCardResizingChanged: {
        if (!cardResizing)
            return;
        cardResizeColumns = panelColumns;
        cardResizeRows = panelRows;
    }
    readonly property int panelColumns: panelColumnsFor(activeTabId)
    readonly property int contentRows: Math.min(pages.rowBudget, DashMetrics.rowsForHeight(pages.currentHostImplicitHeight))
    readonly property int panelRows: Math.min(pages.rowBudget, Math.max(panelFloorRowsFor(activeTabId), contentRows))
    readonly property bool panelAtDefault: panelColumns === defaultColumnsFor(activeTabId) && panelRows === Math.max(defaultRowsFor(activeTabId), contentRows)
    readonly property DPanelResizer panelResizer: DPanelResizer {
        popout: root.popout
        stepWidth: DashMetrics.preferredColumnWidth + DashMetrics.gridGap
        widthFor: columns => root.panelWidthFor(columns)
        currentStep: () => root.panelColumns
        currentRows: () => root.panelRows
        minStep: Math.max(DashMetrics.minimumGridColumns, pages.currentItem?.usedColumns ?? 0)
        maxStep: root.columnCap
        rowUnit: DashMetrics.gridRowUnit + DashMetrics.gridGap
        minRows: root.contentRows
        maxRows: pages.rowBudget
        onPreview: (columns, rows) => root.panelPreview = {
                "id": root.activeTabId,
                "columns": columns,
                "rows": rows
            }
        onCommitted: (columns, rows, columnsChanged, rowsChanged) => {
            const values = {};
            if (columnsChanged)
                values.columns = columns;
            if (rowsChanged)
                values.rows = root.panelRowsToStore(rows, root.contentRows);
            root.setPanelSize(root.activeTabId, values);
            root.panelPreview = null;
        }
        onCanceled: root.panelPreview = null
    }

    implicitHeight: surfaceImplicitHeight - hostInset * 2
    LayoutMirroring.enabled: I18n.isRtl
    LayoutMirroring.childrenInherit: true
    focus: true

    // ---------- what the dash sets on its own popout ----------
    Binding {
        target: root.kota
        property: "popoutWidth"
        value: root.popupWidth
        when: root.kota !== null
    }
    Binding {
        target: root.popout
        property: "contentHandlesKeys"
        value: true
        when: root.popout !== null
    }
    Binding {
        target: root.popout
        property: "closesWithSource"
        value: false
        when: root.popout !== null
    }
    Binding {
        target: root.popout
        property: "inputMargin"
        value: root.editGutter * 2
        when: root.popout !== null
    }
    Binding {
        target: root.popout
        property: "hoverDismissSuspended"
        value: root.editMode
        when: root.popout !== null
    }
    Binding {
        target: root.popout
        property: "resizing"
        value: root.panelResizing
        when: root.popout !== null
    }
    Binding {
        target: root.popout
        property: "minimumSurfaceWidth"
        value: root.panelWidthFor(root.editMode ? root.columnCap : root.widestPanelColumns)
        when: root.popout !== null
    }
    Binding {
        target: root.popout
        property: "resizeMotion"
        value: true
        when: root.popout !== null
    }
    Binding {
        target: root.popout
        property: "leftOverflow"
        value: dock.leftOverflow
        when: root.popout !== null
    }
    Binding {
        target: root.popout
        property: "rightOverflow"
        value: dock.rightOverflow
        when: root.popout !== null
    }
    Binding {
        target: root.popout
        property: "sideTopOverflow"
        value: dock.sideTopOverflow
        when: root.popout !== null
    }
    Binding {
        target: root.popout
        property: "sideBottomOverflow"
        value: dock.sideBottomOverflow
        when: root.popout !== null
    }
    Binding {
        target: root.popout
        property: "sideBlurItem"
        value: root.docked && editPanelLoader.item ? editPanelLoader : null
        when: root.popout !== null
    }
    Binding {
        target: root.popout
        property: "sideBlurRadius"
        value: root.surfaceRadius
        when: root.popout !== null
    }

    // The tab shown and whether the panel is on screen, for KotaWidget's own timers
    Binding {
        target: root.kota
        property: "currentTab"
        value: root.activeTabId
        when: root.kota !== null
    }
    Binding {
        target: root.kota
        property: "panelShown"
        value: root.visible
        when: root.kota !== null
    }

    // ---------- open, close, focus ----------
    function cycleTab(dir) {
        const ids = visibleTabIds;
        if (ids.length === 0)
            return;
        const pos = ids.indexOf(currentTabId);
        const next = pos < 0 ? (dir > 0 ? 0 : ids.length - 1) : (pos + dir + ids.length) % ids.length;
        currentTabId = ids[next];
    }

    function close() {
        if (typeof closePopout === "function")
            closePopout();
        else
            popout?.close();
    }

    function focusInitial() {
        if (activeTabId === "") {
            emptySettings.forceActiveFocus(Qt.OtherFocusReason);
            return;
        }
        tabBar.focus = false;
        titleIcon.focus = false;
        editControls.clearFocus();
        if (pages.currentHost)
            pages.currentHost.focus = false;
        root.forceActiveFocus(Qt.OtherFocusReason);
        if (!editMode)
            pages.currentItem?.restoreFocus?.();
    }

    // Discard: back to how the panel was when editing began, and out of edit mode
    function discardEdits() {
        editSession.discard();
        editMode = false;
    }

    function dismissOptions() {
        pages.currentItem?.dismissOptions?.();
        editControls.cancelConfirmation();
    }

    onEditModeChanged: {
        if (!editMode)
            panelResizer.cancel();
        if (!presented)
            return;
        Qt.callLater(() => root.focusInitial());
    }

    // With the panel, edit mode spans tabs; its undo and Discard cover all of them.
    onActiveTabIdChanged: {
        if (editSession.panel)
            panelResizer.cancel();
        else
            editMode = false;
        dismissOptions();
        pages.contentY = 0;
        if (presented && !navigationFocused)
            focusInitial();
    }

    // Dux's PluginPopout takes the focus itself a moment after it opens; the panel takes it back after
    // that, so the dash's keys (F2, Escape in its order) reach it.
    Timer {
        id: focusTimer
        interval: 0
        onTriggered: {
            if (root.popout?.shouldBeVisible ?? true)
                root.focusInitial();
        }
    }

    Connections {
        target: root.popout
        ignoreUnknownSignals: true

        function onShouldBeVisibleChanged() {
            if (root.popout.shouldBeVisible) {
                root.currentTabId = root.defaultTabId;
                Qt.callLater(() => focusTimer.restart());
                return;
            }
            // Leave the closing page in place through its exit animation.
            root.editMode = false;
            root.dismissOptions();
            root.kota?.markSeen();
        }

        function onOpened() {
            focusTimer.restart();
        }
    }

    Component.onCompleted: {
        freezeDefaultPanels();
        if (kota)
            kota.settleLayout(root);
        focusTimer.restart();
    }
    // On a reload `kota` may already be gone
    Component.onDestruction: {
        if (kota)
            kota.markSeen();
    }

    Keys.onPressed: event => event.accepted = keyboard.handleKeyEvent(event)

    DashKeyboard {
        id: keyboard

        active: root.popout?.shouldBeVisible ?? true
        editable: root.editablePage
        editMode: root.editMode
        optionsShown: pages.currentItem?.optionsShown ?? false
        menuOpen: pages.currentItem?.menuOpen ?? false
        tabItem: pages.currentItem
        contentScope: pages.currentHost
        contentTarget: pages.focusTarget
        headerTargets: root.editMode && !root.docked ? editControls.focusTargets : [tabBar, titleIcon]
        panelTargets: editPanelLoader.item?.focusTargets ?? []
        panelDetailShown: (editPanelLoader.item?.menuOpen ?? false) || (editPanelLoader.item?.canGoBack ?? false)
        canUndo: root.editSession.canUndo
        panelResizing: root.panelResizing
        onPanelBackRequested: {
            if (editPanelLoader.item?.menuOpen)
                editPanelLoader.item.closeMenu();
            else
                editPanelLoader.item?.back();
        }
        onDiscardRequested: root.discardEdits()
        onUndoRequested: root.editSession.undo()
        tabsShown: root.showTabs
        headerEdge: root.verticalNavigation ? (root.navigationEdge === SettingsData.Right ? "right" : "left") : (root.navigationEdge === SettingsData.Bottom ? "down" : "up")
        onTabCycleRequested: direction => {
            root.cycleTab(direction);
            if (!root.navigationFocused)
                root.focusInitial();
        }
        onEditModeRequested: on => root.editMode = on
        onLeaveRequested: root.focusInitial()
        onCloseRequested: root.close()
    }

    KotaCardTypes {
        id: cardTypes
        kota: root.kota
    }

    // The whole popout surface (the plugin popout's padding included): laid out as the dash's own
    Item {
        id: surface

        x: -root.hostInset
        y: -root.hostInset
        width: root.width + root.hostInset * 2
        height: root.height + root.hostInset * 2

        DGridEditChrome {
            id: panelChrome

            anchors.fill: parent
            anchors.margins: -(contentInset + Theme.spacingS)
            z: 2
            visible: root.editMode
            edgeResize: root.popout !== null && (root.panelResizing || root.panelResizer.sideMovable(-1, root.panelColumns))
            cornerResize: root.popout !== null && (root.panelResizing || root.panelResizer.sideMovable(1, root.panelColumns))
            removable: false
            cornerRadius: Theme.windowRadius + Theme.spacingS
            handleOverhang: contentInset
            buttonSize: PopoutMetrics.chromeButtonSize
            iconSize: PopoutMetrics.chromeIconSize
            resizing: root.panelResizing || root.panelShifted
            atDefault: root.panelAtDefault
            sizeText: root.panelColumns + "×" + root.panelRows
            onResizeStarted: (px, py, signX) => root.panelResizer.begin(px, py, signX)
            onResizeMoved: (px, py) => root.panelResizer.move(px, py)
            onResizeEnded: root.panelResizer.end()
            onResizeCanceled: root.panelResizer.cancel()
        }

        // Dux's DDashPopout editPanelLoader: beside the body on the side DockedEditLayout picked
        Loader {
            id: editPanelLoader

            readonly property real barInset: dock.inset
            readonly property bool insetTop: barInset > 0 && root.effectiveBarPosition === SettingsData.Position.Top

            x: dock.side === "left" ? -(width + dock.gap) : surface.width + dock.gap
            y: {
                if (dock.dockAbove)
                    return surface.height - (insetTop ? 0 : barInset) - height;
                return insetTop ? barInset : 0;
            }
            width: CcMetrics.dockedPanelWidth
            height: Math.max(surface.height - barInset, CcMetrics.dockedPanelMinHeight)
            z: CcMetrics.overlayZ
            active: root.editMode && root.docked

            sourceComponent: KotaEditPanel {
                session: root.editSession
                kota: root.kota
                tabItem: pages.currentItem
                entryId: root.activeTabId
                categoryList: cardTypes.categories
                fadeOut: pages.currentItem?.cardInteracting ?? false
                // Opaque where blur can't reach.
                surfaceColor: {
                    const base = root.popout ? root.popout.surfaceColor : Theme.readableSurface;
                    return root.popout?.surfaceBlurred ? base : Theme.withAlpha(base, 1);
                }
                radius: root.surfaceRadius
                transientSurfaceTracker: root.popout ? root.popout.transientSurfaceTracker ?? null : null
                onDiscardRequested: root.discardEdits()
                onFinishRequested: root.editMode = false
                onTabRemoved: root.currentTabId = KotaCards.PANO
            }
        }

        Item {
            id: contentClip

            anchors.fill: parent
            clip: surface.width < Theme.px(root.popupWidth, root.dpr) || surface.height < Theme.px(root.surfaceImplicitHeight, root.dpr)

            Item {
                id: contentColumn

                anchors.top: parent.top
                anchors.bottom: parent.bottom
                anchors.left: parent.left
                anchors.topMargin: DashMetrics.contentPadding
                anchors.leftMargin: DashMetrics.contentPadding
                anchors.bottomMargin: DashMetrics.contentPadding
                width: root.popupWidth - DashMetrics.contentPadding * 2
                LayoutMirroring.enabled: false
                LayoutMirroring.childrenInherit: true

                Item {
                    id: headerRow
                    visible: root.showHeader
                    enabled: !(pages.currentItem?.optionsShown ?? false)

                    x: root.verticalNavigation && root.navigationEdge === SettingsData.Right ? parent.width - width : 0
                    y: !root.verticalNavigation && root.navigationEdge === SettingsData.Bottom ? parent.height - height : 0
                    width: root.verticalNavigation ? Theme.navigationRailWidth : parent.width
                    height: root.verticalNavigation ? parent.height : root.horizontalChromeHeight - DashMetrics.contentGap

                    DNavigationBar {
                        id: tabBar

                        width: parent.width
                        height: parent.height
                        editable: root.editablePage && !root.editMode
                        evenlySpaced: root.kota ? root.kota.tabsEvenlySpaced : true
                        onEditRequested: root.editMode = true
                        visible: root.showTabs && (!root.editMode || root.docked)
                        orientation: root.verticalNavigation ? Qt.Vertical : Qt.Horizontal
                        currentIndex: root.currentTabIndex
                        nextFocusTarget: editControls.focusTargets[0] ?? pages.focusTarget
                        previousFocusTarget: pages.focusTarget
                        model: root.tabBarModel
                        onActivated: index => {
                            const id = root.visibleTabIds[index];
                            if (id !== undefined)
                                root.currentTabId = id;
                            else if (root.addTabShown)
                                root.addTab();
                        }
                    }

                    // One tab shown: its title, its icon a button into edit mode (Dux's DashPageTitle)
                    Item {
                        id: pageTitle

                        readonly property bool editable: root.editablePage

                        anchors.verticalCenter: parent.verticalCenter
                        width: parent.width
                        height: Theme.buttonHeightS
                        visible: !root.showTabs && (!root.editMode || root.docked)
                        LayoutMirroring.enabled: I18n.isRtl
                        LayoutMirroring.childrenInherit: true

                        StyledButton {
                            id: titleIcon
                            anchors.left: parent.left
                            anchors.verticalCenter: parent.verticalCenter
                            width: Theme.buttonHeightS
                            height: Theme.buttonHeightS
                            radius: Theme.fullRadius(width, height)
                            color: Theme.secondaryContainer
                            Accessible.name: pageTitle.editable ? I18n.trFor("kotaBar", "Edit") : I18n.trFor("kotaBar", "Dashboard")
                            enabled: pageTitle.editable
                            onClicked: root.editMode = true

                            DIcon {
                                anchors.centerIn: parent
                                name: pageTitle.editable && titleIcon.hovered ? "edit" : (root.kota ? root.kota.tabIcon(root.activeTabId) : KotaCards.PANO_ICON)
                                size: Theme.iconSize
                                color: Theme.onSecondaryContainer
                            }

                            StateLayer {
                                control: titleIcon
                                disabled: !pageTitle.editable
                                stateColor: Theme.onSecondaryContainer
                            }
                        }

                        StyledText {
                            anchors.left: titleIcon.right
                            anchors.right: parent.right
                            anchors.leftMargin: Theme.spacingS
                            anchors.verticalCenter: parent.verticalCenter
                            text: root.activeTabId !== "" ? root.tabText(root.activeTabId) : I18n.trFor("kotaBar", "Dashboard")
                            font.pixelSize: Theme.fontSizeLarge
                            font.weight: Theme.fontWeightMedium
                            color: Theme.surfaceText
                            horizontalAlignment: Text.AlignLeft
                            elide: Text.ElideRight
                        }
                    }

                    // Edit mode: Add widget, Reset to default, Clear All, Finish (Dux's DashPageActions)
                    DashEditControls {
                        id: editControls

                        x: root.verticalNavigation ? 0 : (parent.width - width) / 2
                        y: (parent.height - height) / 2
                        width: Math.min(parent.width, root.verticalNavigation ? Theme.navigationRailWidth : implicitWidth)
                        height: Math.min(parent.height, implicitHeight)
                        availableWidth: parent.width
                        visible: root.editMode && !root.docked
                        vertical: root.verticalNavigation
                        canAdd: (pages.currentItem?.addable?.length ?? 0) > 0
                        hasWidgets: root.activeTabId !== ""
                        hasOptions: false
                        hasCustomActions: false
                        onAddRequested: anchor => pages.currentItem?.openAddMenu(anchor)
                        onResetRequested: {
                            root.resetPanelSize(root.activeTabId);
                            pages.currentItem?.resetWidgets();
                        }
                        onClearRequested: pages.currentItem?.clearWidgets()
                        onFinished: root.editMode = false
                    }
                    // Dux has no Turkish for "Add widget"; the button takes our own translation
                    Binding {
                        target: editControls.actionButtons[0]
                        property: "label"
                        value: I18n.trFor("kotaBar", "Add widget")
                    }
                }

                DFlickable {
                    id: pages
                    enabled: !(pages.currentItem?.optionsShown ?? false)
                    showScrollBar: false

                    property var currentHost: null
                    property real settledHeight: DashMetrics.tabDefaultHeight
                    readonly property var currentItem: root.activeTabId !== "" ? currentHost?.item ?? null : null
                    readonly property Item focusTarget: root.activeTabId === "" ? emptySettings : currentHost?.focusTarget ?? null
                    readonly property bool currentSettled: !!currentHost && (!!currentHost.item || currentHost.failed)
                    readonly property real currentHostImplicitHeight: currentHost?.implicitHeight ?? 0
                    readonly property real targetHeight: root.activeTabId === "" ? emptyContent.implicitHeight : currentSettled && currentHost.isCurrent ? DashMetrics.heightForRows(root.panelRows) : -1
                    readonly property real bodyHeight: root.activeTabId === "" ? emptyContent.implicitHeight : Math.max(settledHeight, currentHostImplicitHeight)
                    readonly property real availableHeight: Number.isFinite(root.screenHeight) ? root.screenHeight - root.horizontalChromeHeight - DashMetrics.contentPadding * 2 - Theme.barHeight - Theme.spacingL * 2 : contentHeight
                    readonly property int rowBudget: Number.isFinite(root.screenHeight) ? Math.min(DashMetrics.maximumGridRows, DashMetrics.rowCapFor(availableHeight)) : DashMetrics.maximumGridRows
                    // Growing a panel not hung from a top bar moves the grid under a held card, which retargets the drop.
                    readonly property bool heightHeld: (currentItem?.cardInteracting ?? false) && root.effectiveBarPosition % 4 !== SettingsData.Top

                    x: (root.verticalNavigation && root.navigationEdge === SettingsData.Left ? root.navigationWidth : 0) - root.editGutter
                    y: (!root.verticalNavigation && root.navigationEdge !== SettingsData.Bottom ? root.horizontalChromeHeight : 0) - root.editGutter
                    width: parent.width - root.navigationWidth + root.editGutter * 2
                    height: Math.max(0, surface.height - root.horizontalChromeHeight - DashMetrics.contentPadding * 2) + root.editGutter * 2
                    implicitHeight: Math.min(settledHeight, Math.max(DashMetrics.gridRowUnit, availableHeight))
                    contentWidth: width
                    contentHeight: bodyHeight + root.editGutter * 2
                    clip: contentHeight > height

                    function updateContentHeight() {
                        if (targetHeight < 0 || heightHeld)
                            return;
                        settledHeight = targetHeight;
                    }

                    onTargetHeightChanged: Qt.callLater(updateContentHeight)
                    onHeightHeldChanged: Qt.callLater(updateContentHeight)

                    // Every tab turned off in the settings
                    Column {
                        id: emptyContent
                        width: parent.width
                        spacing: Theme.spacingM
                        visible: root.activeTabId === ""

                        KotaEmptyState {
                            width: parent.width
                            height: Theme.iconSizeLarge * 3
                            iconName: "dashboard"
                            title: I18n.trFor("kotaBar", "No tabs enabled")
                        }

                        DButton {
                            id: emptySettings
                            anchors.horizontalCenter: parent.horizontalCenter
                            text: I18n.trFor("kotaBar", "Settings")
                            iconName: "settings"
                            onClicked: {
                                const id = root.kota ? root.kota.pluginId : "kotaBar";
                                root.close();
                                PopoutService.openSettingsWithTab(SettingsTabs.pluginPrefix + id);
                            }
                        }
                    }

                    // One host per tab (Dux's DashTabHost): its grid is built while it is shown or fading out
                    Repeater {
                        model: root.visibleTabIds

                        FocusScope {
                            id: host

                            required property string modelData
                            readonly property bool isCurrent: root.activeTabId === modelData
                            property bool animatingOut: false
                            readonly property bool failed: loader.active && (loader.status === Loader.Error || loader.sourceComponent === null)
                            readonly property var item: loader.item
                            readonly property Item focusTarget: loader.item?.focusTarget ?? loader.item ?? null

                            width: pages.width
                            height: pages.height + Math.max(0, pages.bodyHeight - pages.implicitHeight)
                            implicitHeight: loader.item?.implicitHeight ?? DashMetrics.tabMinHeight
                            visible: isCurrent || animatingOut
                            enabled: isCurrent
                            z: isCurrent ? 1 : 0
                            opacity: 0
                            clip: true

                            function enter() {
                                if (!DashMetrics.animationsEnabled || !(root.popout?.shouldBeVisible ?? true)) {
                                    enterAnim.stop();
                                    opacity = 1;
                                    return;
                                }
                                enterAnim.restart();
                            }

                            onIsCurrentChanged: {
                                if (isCurrent) {
                                    pages.currentHost = host;
                                    animatingOut = false;
                                    exitAnim.stop();
                                    if (loader.item)
                                        enter();
                                    return;
                                }
                                if (pages.currentHost === host)
                                    pages.currentHost = null;
                                enterAnim.stop();
                                if (!loader.item || !DashMetrics.animationsEnabled) {
                                    opacity = 0;
                                    return;
                                }
                                animatingOut = true;
                                exitAnim.restart();
                            }

                            Component.onCompleted: {
                                if (isCurrent)
                                    pages.currentHost = host;
                            }

                            Component.onDestruction: {
                                if (pages.currentHost === host)
                                    pages.currentHost = null;
                            }

                            NumberAnimation {
                                id: enterAnim
                                target: host
                                property: "opacity"
                                from: 0
                                to: 1
                                duration: DashMetrics.fadeDuration
                                easing.type: Easing.BezierSpline
                                easing.bezierCurve: Theme.expressiveCurves.expressiveEffects
                            }

                            NumberAnimation {
                                id: exitAnim
                                target: host
                                property: "opacity"
                                to: 0
                                duration: DashMetrics.fadeDuration
                                easing.type: Easing.BezierSpline
                                easing.bezierCurve: Theme.expressiveCurves.expressiveEffects
                                onFinished: host.animatingOut = false
                            }

                            Loader {
                                id: loader

                                anchors.fill: parent
                                anchors.margins: root.editGutter
                                focus: true
                                active: host.isCurrent || host.animatingOut
                                sourceComponent: editableGrid
                                Component {
                                    id: editableGrid
                                    KotaGrid {
                                        tabId: host.modelData
                                        kota: root.kota
                                        definitions: cardTypes.forTab(host.modelData)
                                        cardTypes: cardTypes
                                        editSession: root.editSession
                                        defaults: cardTypes.defaultsFor(host.modelData)
                                        editMode: root.editMode
                                        live: (host.isCurrent || host.animatingOut) && root.presented
                                        columns: root.panelColumnsFor(host.modelData)
                                        storedColumns: root.storedColumnsFor(host.modelData)
                                        columnCap: root.columnCap
                                        rowBudget: pages.rowBudget
                                        preferredFocusId: root.focusedCards[host.modelData] ?? ""
                                        onCardFocused: id => {
                                            if (preferredFocusId !== id)
                                                root.focusedCards = Object.assign({}, root.focusedCards, {[host.modelData]: id});
                                        }
                                        onNavFocusRequested: backwards => keyboard.focusHeader(backwards)
                                        onEditRequested: root.editMode = true
                                        onPanelColumnPreview: count => {
                                            if (count)
                                                root.panelPreview = {id: host.modelData, columns: count, rows: root.panelFloorRowsFor(host.modelData)};
                                            else if (root.panelPreview?.id === host.modelData)
                                                root.panelPreview = null;
                                        }
                                        onPanelColumnCommit: count => root.setPanelSize(host.modelData, {columns: count})
                                        transientSurfaceTracker: root.popout ? root.popout.transientSurfaceTracker ?? null : null
                                        sheetParent: surface
                                    }
                                }

                                onLoaded: {
                                    if (host.isCurrent)
                                        host.enter();
                                }
                            }
                        }
                    }
                }
            }
        }
    }
}
