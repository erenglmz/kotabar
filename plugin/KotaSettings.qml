import QtQuick
import Quickshell
import Quickshell.Io
import qs.Common
import qs.DCommon.Widgets
import qs.Widgets
import qs.Modules.Plugins
import qs.Modules.Settings.Widgets
import "KotaCards.js" as KotaCards
import "KotaBar.js" as KotaBar

// Settings → Plugins → kotabar. A disabled provider disappears from the bar and the panel; no
// request is ever sent for it (including token refresh and app-server). Agent tracking is unaffected.
//
// Accounts: the logins kotabar follows. The list belongs to the helper (`kotabar.py accounts`, kept
// in its config.json) so the CLI and other tools see the same list; this page only runs its commands.
PluginSettings {
    id: root
    pluginId: "kotaBar"

    readonly property string helperPath: Qt.resolvedUrl("helper/kotabar.py").toString().replace("file://", "")
    property var listing: ({ accounts: [], found: [], colors: [] })
    property string editing: ""          // id of the account whose name/color editor is open
    property string failure: ""          // last command's error (from the helper, English)
    property var queue: []

    function accent(slot) {
        const a = Theme.accents ? Theme.accents[slot] : null;
        return a ? a.container : Theme.primary;
    }

    function providerName(p) {
        return p === "codex" ? "Codex" : "Claude";
    }

    function subtitle(a) {
        const parts = [];
        if (a.email)
            parts.push(a.email);
        if (KotaBar.planName(a.plan))
            parts.push(KotaBar.planName(a.plan));
        parts.push(a.path);
        return parts.join("  ·  ");
    }

    // `error: CODE: message` from the helper → translated text ("" when the command succeeded)
    function errorText(stderr) {
        const m = /error: ([a-z_]+):/.exec(stderr || "");
        if (!m)
            return "";
        switch (m[1]) {
        case "no_login":
            return I18n.trFor("kotaBar", "There is no Claude Code or Codex login in this folder.");
        case "already_followed":
            return I18n.trFor("kotaBar", "This folder is already followed.");
        case "config_unreadable":
            return I18n.trFor("kotaBar", "The settings file could not be read; fix or remove it and try again.");
        default:
            return I18n.trFor("kotaBar", "The account list could not be changed.");
        }
    }

    // Commands run one at a time; the list is read again after the last one.
    function run(args) {
        queue = queue.concat([args]);
        if (!changer.running)
            next();
    }

    function next() {
        if (queue.length === 0) {
            reload();
            return;
        }
        changer.command = ["python3", "-I", helperPath, "accounts"].concat(queue[0]);
        queue = queue.slice(1);
        changer.running = true;
    }

    function reload() {
        lister.running = false;
        lister.running = true;
    }

    Component.onCompleted: reload()

    Process {
        id: lister
        command: ["python3", "-I", root.helperPath, "accounts", "--json"]
        stdout: StdioCollector {
            onStreamFinished: {
                try {
                    root.listing = JSON.parse(text);
                } catch (e) {
                    console.warn("kotaBar: could not read the account list:", e);
                }
            }
        }
    }

    Process {
        id: changer
        stderr: StdioCollector {
            onStreamFinished: root.failure = root.errorText(text)
        }
        onExited: root.next()
    }

    ToggleSetting {
        settingKey: "claudeEnabled"
        label: "Claude"
        description: I18n.trFor("kotaBar", "Show and query the Claude quota")
        defaultValue: true
    }

    ToggleSetting {
        settingKey: "codexEnabled"
        label: "Codex"
        description: I18n.trFor("kotaBar", "Show and query the Codex (ChatGPT) quota")
        defaultValue: true
    }

    // ---------- panel tabs ----------
    // DankMaterialShell: Copyright (c) 2025 Avenge Media LLC, MIT License.
    // Adapted from DankMaterialShell Modules/Settings/DDashTab.qml, the Tabs card (MIT): the panel's
    // tabs in order (drag to reorder), each turned on or off, the tab bar's position and spacing, and a
    // reset. Kept in the plugin's data ("tabs", "tabPosition", "tabsEvenlySpaced"), which the panel
    // reads. Dux's per-row edit button (it opens Dux Dash's editor) has no counterpart here.
    readonly property var tabDefaults: KotaCards.TAB_IDS.map(id => ({
                "id": id,
                "enabled": true
            }))
    property var tabs: readTabs()
    property string tabPosition: readTabPosition()
    property bool tabsEvenlySpaced: loadValue("tabsEvenlySpaced", true) !== false

    function tabText(id) {
        switch (id) {
        case "limit":
            return I18n.trFor("kotaBar", "Limit");
        case "agent":
            return I18n.trFor("kotaBar", "Agent");
        case "usage":
            return I18n.trFor("kotaBar", "Usage");
        case "support":
            return I18n.trFor("kotaBar", "Support");
        default:
            return I18n.trFor("kotaBar", "Dashboard");
        }
    }

    // As the panel reads them (KotaWidget.readTabs): the saved order, then any tab it does not list;
    // until "tabs" is first saved the old "supportTab" switch seeds the Support tab
    function readTabs() {
        const v = loadValue("tabs", null);
        const out = [];
        if (Array.isArray(v)) {
            for (const t of v)
                if (t && KotaCards.TAB_IDS.indexOf(t.id) >= 0 && !out.some(o => o.id === t.id))
                    out.push({ "id": t.id, "enabled": t.enabled !== false });
        } else if (loadValue("supportTab", true) === false) {
            out.push({ "id": "support", "enabled": false });
        }
        for (const id of KotaCards.TAB_IDS)
            if (!out.some(o => o.id === id))
                out.push({ "id": id, "enabled": true });
        if (!Array.isArray(v))
            out.sort((a, b) => KotaCards.TAB_IDS.indexOf(a.id) - KotaCards.TAB_IDS.indexOf(b.id));
        return out.map(t => Object.assign({
                "icon": KotaCards.TAB_ICONS[t.id],
                "text": tabText(t.id)
            }, t));
    }
    function readTabPosition() {
        const v = loadValue("tabPosition", "auto");
        return KotaCards.TAB_POSITIONS.indexOf(v) >= 0 ? v : "auto";
    }
    function saveTabs(list) {
        saveValue("tabs", list.map(t => ({
                    "id": t.id,
                    "enabled": t.enabled
                })));
    }
    // As SettingsData.setDashTabOrder / setDashTabEnabled
    function setTabOrder(ids) {
        const ordered = ids.map(id => tabs.find(t => t.id === id)).filter(t => !!t);
        saveTabs(ordered.concat(tabs.filter(t => ids.indexOf(t.id) < 0)));
    }
    function setTabEnabled(id, on) {
        saveTabs(tabs.map(t => t.id === id ? Object.assign({}, t, {
                "enabled": on
            }) : t));
    }
    function resetTabs() {
        saveValue("tabs", tabDefaults);
        saveValue("tabPosition", "auto");
        saveValue("tabsEvenlySpaced", true);
    }

    Connections {
        target: root.pluginService
        function onPluginDataChanged(changedId) {
            if (changedId !== root.pluginId)
                return;
            root.tabs = root.readTabs();
            root.tabPosition = root.readTabPosition();
            root.tabsEvenlySpaced = root.loadValue("tabsEvenlySpaced", true) !== false;
        }
    }
    onPluginServiceChanged: {
        tabs = readTabs();
        tabPosition = readTabPosition();
        tabsEvenlySpaced = loadValue("tabsEvenlySpaced", true) !== false;
    }

    SettingsCard {
        title: I18n.trFor("kotaBar", "Tabs")

        headerActions: DActionButton {
            iconName: "refresh"
            iconSize: Theme.iconSizeSmall
            tooltipText: I18n.trFor("kotaBar", "Reset to default")
            onClicked: root.resetTabs()
        }

        SettingsDropdownRow {
            text: I18n.trFor("kotaBar", "Position")
            readonly property var positions: [
                {
                    value: "auto",
                    text: I18n.trFor("kotaBar", "Auto")
                },
                {
                    value: "left",
                    text: I18n.trFor("kotaBar", "Left")
                },
                {
                    value: "right",
                    text: I18n.trFor("kotaBar", "Right")
                },
                {
                    value: "bottom",
                    text: I18n.trFor("kotaBar", "Bottom")
                },
                {
                    value: "center",
                    text: I18n.trFor("kotaBar", "Center")
                }
            ]
            currentValue: (positions.find(option => option.value === root.tabPosition) ?? positions[0]).text
            options: positions.map(option => option.text)
            onValueChanged: value => {
                const option = positions.find(option => option.text === value);
                if (option)
                    root.saveValue("tabPosition", option.value);
            }
        }

        SettingsToggleRow {
            text: I18n.trFor("kotaBar", "Evenly space tabs")
            checked: root.tabsEvenlySpaced
            onToggled: checked => root.saveValue("tabsEvenlySpaced", checked)
        }

        SettingsReorderList {
            id: tabList

            model: ScriptModel {
                values: root.tabs
                objectProp: "id"
            }
            onReordered: indices => root.setTabOrder(indices.map(i => root.tabs[i].id))

            delegate: SettingsReorderRow {
                id: tabRow

                required property var modelData

                reorderList: tabList

                iconName: modelData.icon
                iconColor: modelData.enabled ? Theme.primary : Theme.onSurface_38
                titleColor: Theme.surfaceText
                title: modelData.text
                clickable: true
                onClicked: root.setTabEnabled(modelData.id, !modelData.enabled)

                DToggle {
                    anchors.verticalCenter: parent.verticalCenter
                    hideText: true
                    checked: tabRow.modelData.enabled
                    onToggled: checked => root.setTabEnabled(tabRow.modelData.id, checked)
                }
            }
        }
    }

    Column {
        width: parent ? parent.width : 0
        spacing: Theme.spacingS
        topPadding: Theme.spacingM

        StyledText {
            text: I18n.trFor("kotaBar", "Accounts")
            font.pixelSize: Theme.fontSizeMedium
            font.weight: Theme.fontWeightMedium
            color: Theme.surfaceText
        }
        StyledText {
            width: parent.width
            wrapMode: Text.WordWrap
            text: I18n.trFor("kotaBar", "Every Claude Code or Codex login has its own folder. kotabar only reads these folders; it never logs in or changes them.")
            font.pixelSize: Theme.fontSizeSmall
            color: Theme.surfaceVariantText
        }

        // ---------- followed accounts ----------
        Repeater {
            model: root.listing.accounts

            StyledRect {
                id: row
                required property var modelData
                readonly property var acc: modelData
                readonly property bool open: root.editing === acc.id
                width: parent.width
                height: rowCol.implicitHeight + Theme.spacingM * 2
                radius: Theme.cornerRadius
                color: Theme.chipSurface

                Column {
                    id: rowCol
                    anchors.left: parent.left
                    anchors.right: parent.right
                    anchors.top: parent.top
                    anchors.margins: Theme.spacingM
                    spacing: Theme.spacingS

                    Item {
                        width: parent.width
                        height: Math.max(info.implicitHeight, actions.implicitHeight)

                        Rectangle {
                            id: dot
                            width: Theme.iconSizeSmall
                            height: width
                            radius: Theme.cornerRadiusFull
                            color: root.accent(row.acc.color)
                            opacity: row.acc.enabled ? 1 : 0.4
                            anchors.left: parent.left
                            anchors.verticalCenter: parent.verticalCenter
                        }
                        Column {
                            id: info
                            anchors.left: dot.right
                            anchors.leftMargin: Theme.spacingM
                            anchors.right: actions.left
                            anchors.rightMargin: Theme.spacingS
                            anchors.verticalCenter: parent.verticalCenter
                            spacing: Theme.spacingXXS

                            StyledText {
                                width: parent.width
                                elide: Text.ElideRight
                                text: row.acc.name + "  ·  " + root.providerName(row.acc.provider)
                                font.pixelSize: Theme.fontSizeMedium
                                color: row.acc.enabled ? Theme.surfaceText : Theme.surfaceVariantText
                            }
                            StyledText {
                                width: parent.width
                                elide: Text.ElideMiddle
                                text: root.subtitle(row.acc)
                                font.pixelSize: Theme.fontSizeSmall
                                color: Theme.surfaceVariantText
                            }
                        }
                        Row {
                            id: actions
                            spacing: Theme.spacingXS
                            anchors.right: parent.right
                            anchors.verticalCenter: parent.verticalCenter

                            DIconButton {
                                iconName: "edit"
                                tooltipText: I18n.trFor("kotaBar", "Name and color")
                                anchors.verticalCenter: parent.verticalCenter
                                onClicked: root.editing = row.open ? "" : row.acc.id
                            }
                            DIconButton {
                                iconName: "delete"
                                tooltipText: I18n.trFor("kotaBar", "Stop following")
                                anchors.verticalCenter: parent.verticalCenter
                                onClicked: root.run(["remove", row.acc.id])
                            }
                            DToggle {
                                checked: row.acc.enabled
                                anchors.verticalCenter: parent.verticalCenter
                                onToggled: on => root.run(["set", row.acc.id, "--enabled", on ? "true" : "false"])
                            }
                        }
                    }

                    // Problems with this login
                    StyledText {
                        visible: !row.acc.logged_in || !!row.acc.duplicate_of
                        width: parent.width
                        wrapMode: Text.WordWrap
                        text: !row.acc.logged_in
                              ? I18n.trFor("kotaBar", "Not logged in. Log in once in a terminal:") + "  "
                                + (row.acc.provider === "codex" ? "CODEX_HOME=" : "CLAUDE_CONFIG_DIR=") + row.acc.path
                                + (row.acc.provider === "codex" ? " codex" : " claude")
                              : I18n.trFor("kotaBar", "Same login as another account; its usage would be counted twice.")
                        font.pixelSize: Theme.fontSizeSmall
                        color: Theme.warning
                    }

                    // Name and color editor
                    Column {
                        visible: row.open
                        width: parent.width
                        spacing: Theme.spacingS

                        DTextField {
                            width: parent.width
                            labelText: I18n.trFor("kotaBar", "Name")
                            text: row.acc.name
                            maximumLength: 24
                            onEditingFinished: {
                                const v = text.trim();
                                if (v !== "" && v !== row.acc.name)
                                    root.run(["set", row.acc.id, "--name", v]);
                            }
                        }
                        Row {
                            spacing: Theme.spacingS
                            Repeater {
                                model: root.listing.colors
                                Rectangle {
                                    required property string modelData
                                    width: Theme.iconSize
                                    height: width
                                    radius: Theme.cornerRadiusFull
                                    color: root.accent(modelData)
                                    border.width: modelData === row.acc.color ? Theme.spacingXXS : 0
                                    border.color: Theme.surfaceText
                                    MouseArea {
                                        anchors.fill: parent
                                        cursorShape: Qt.PointingHandCursor
                                        onClicked: root.run(["set", row.acc.id, "--color", parent.modelData])
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }

        // ---------- logins found on this computer ----------
        StyledText {
            visible: root.listing.found.length > 0
            topPadding: Theme.spacingS
            text: I18n.trFor("kotaBar", "Found on this computer")
            font.pixelSize: Theme.fontSizeSmall
            font.weight: Theme.fontWeightMedium
            color: Theme.surfaceVariantText
        }
        Repeater {
            model: root.listing.found

            StyledRect {
                id: frow
                required property var modelData
                width: parent.width
                height: fcol.implicitHeight + Theme.spacingM * 2
                radius: Theme.cornerRadius
                color: Theme.withAlpha(Theme.chipSurface, 0.5)

                Column {
                    id: fcol
                    anchors.left: parent.left
                    anchors.right: addBtn.left
                    anchors.margins: Theme.spacingM
                    anchors.verticalCenter: parent.verticalCenter
                    spacing: Theme.spacingXXS

                    StyledText {
                        width: parent.width
                        elide: Text.ElideRight
                        text: root.providerName(frow.modelData.provider) + "  ·  " + (frow.modelData.email || frow.modelData.path)
                        font.pixelSize: Theme.fontSizeMedium
                        color: Theme.surfaceText
                    }
                    StyledText {
                        width: parent.width
                        elide: Text.ElideMiddle
                        text: frow.modelData.duplicate_of
                              ? I18n.trFor("kotaBar", "Same login as another account; its usage would be counted twice.")
                              : root.subtitle(frow.modelData)
                        font.pixelSize: Theme.fontSizeSmall
                        color: frow.modelData.duplicate_of ? Theme.warning : Theme.surfaceVariantText
                    }
                }
                DButton {
                    id: addBtn
                    text: I18n.trFor("kotaBar", "Add")
                    iconName: "add"
                    variant: "tonal"
                    anchors.right: parent.right
                    anchors.rightMargin: Theme.spacingM
                    anchors.verticalCenter: parent.verticalCenter
                    onClicked: root.run(["add", frow.modelData.provider, frow.modelData.path])
                }
            }
        }

        // ---------- add by folder ----------
        Row {
            width: parent.width
            spacing: Theme.spacingS
            topPadding: Theme.spacingS

            DTextField {
                id: folderField
                width: parent.width - addFolder.width - Theme.spacingS
                placeholderText: I18n.trFor("kotaBar", "Another login folder, e.g. ~/.claude-work")
                onAccepted: addFolder.clicked()
            }
            DButton {
                id: addFolder
                text: I18n.trFor("kotaBar", "Add")
                iconName: "create_new_folder"
                enabled: folderField.text.trim() !== ""
                anchors.verticalCenter: folderField.verticalCenter
                onClicked: {
                    root.run(["add", "auto", folderField.text.trim()]);
                    folderField.text = "";
                }
            }
        }
        StyledText {
            visible: root.failure !== ""
            width: parent.width
            wrapMode: Text.WordWrap
            text: root.failure
            font.pixelSize: Theme.fontSizeSmall
            color: Theme.error
        }
        StyledText {
            width: parent.width
            wrapMode: Text.WordWrap
            text: I18n.trFor("kotaBar", "To follow a second Claude subscription, log in to it once in a folder of its own:") + "  CLAUDE_CONFIG_DIR=~/.claude-second claude"
            font.pixelSize: Theme.fontSizeSmall
            color: Theme.surfaceVariantText
        }
    }
}
