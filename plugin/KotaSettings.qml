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

// Settings → Plugins → kotabar, in Dux's settings look: titled cards of rows.
//
// Accounts: the logins kotabar follows. The list belongs to the helper (`kotabar.py accounts`, kept
// in its config.json) so the CLI and other tools see the same list; this page only runs its commands.
// An account turned off there is neither queried nor shown anywhere (agent tracking is unaffected).
// This is the only on/off switch for a provider: the old "claudeEnabled" and "codexEnabled" switches
// were dropped and their saved values are ignored (KotaDaemon.qml never reads them).
//
// Bar: what the bar pill shows, kept in the plugin's data ("barHidden", "barHideUnused",
// "barBusyColor", "barAccountMark", "barPace"), which the widget reads (KotaWidget.readBarSettings).
PluginSettings {
    id: root
    pluginId: "kotaBar"

    readonly property string helperPath: decodeURIComponent(Qt.resolvedUrl("helper/kotabar.py").toString().replace(/^file:\/\//, ""))
    property var listing: ({ accounts: [], found: [], colors: [] })
    property string editing: ""          // id of the account whose name/color editor is open
    property string failure: ""          // last command's error (from the helper, English)
    property var queue: []

    function accent(slot) {
        const a = Theme.accents ? Theme.accents[slot] : null;
        // On a light surface the slot's own dark tone: its light one can hardly be seen there
        return a ? (Theme.isLightMode ? a.onContainer : a.container) : Theme.primary;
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
            pluginService?.setGlobalVar(pluginId, "accountsChanged", Date.now());     // the daemon tells the helper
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

    function addFolder() {
        const folder = folderField.value.trim();
        if (folder === "")
            return;
        run(["add", "auto", folder]);
        folderField.value = "";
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

    // An account's color as a dot, the way the panel's cards and the account editor show it
    component AccountDot: Rectangle {
        property string slot: ""
        property bool on: true
        width: Theme.iconSizeSmall
        height: width
        radius: Theme.fullRadius(width, height)
        color: root.accent(slot)
        opacity: on ? 1 : SettingsMetrics.disabledOpacity
    }

    // ---------- accounts ----------
    SettingsCard {
        title: I18n.trFor("kotaBar", "Accounts")

        SettingsRow {
            subtitle: I18n.trFor("kotaBar", "Every Claude Code or Codex login has its own folder. kotabar only reads these folders; it never logs in or changes them.")
        }

        // Followed accounts: the switch turns an account off everywhere; the edit button opens its name and color
        Repeater {
            model: root.listing.accounts

            SettingsRow {
                id: row
                required property var modelData
                readonly property var acc: modelData
                readonly property bool open: root.editing === acc.id
                readonly property bool problem: !acc.logged_in || !!acc.duplicate_of

                title: acc.name === root.providerName(acc.provider) ? acc.name : acc.name + "  ·  " + root.providerName(acc.provider)
                subtitle: root.subtitle(acc)
                titleColor: acc.enabled ? Theme.surfaceText : Theme.surfaceVariantText
                leading: AccountDot {
                    slot: row.acc.color
                    on: row.acc.enabled
                }

                DActionButton {
                    anchors.verticalCenter: parent.verticalCenter
                    iconName: "edit"
                    tooltipText: I18n.trFor("kotaBar", "Name and color")
                    onClicked: root.editing = row.open ? "" : row.acc.id
                }
                DActionButton {
                    anchors.verticalCenter: parent.verticalCenter
                    iconName: "delete"
                    iconColor: Theme.error
                    tooltipText: I18n.trFor("kotaBar", "Stop following")
                    onClicked: root.run(["remove", row.acc.id])
                }
                DToggle {
                    anchors.verticalCenter: parent.verticalCenter
                    hideText: true
                    checked: row.acc.enabled
                    onToggled: on => root.run(["set", row.acc.id, "--enabled", on ? "true" : "false"])
                }

                body: Column {
                    width: parent.width
                    spacing: Theme.spacingS
                    visible: row.problem || row.open

                    // Problems with this login
                    StyledText {
                        visible: row.problem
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
                                    radius: Theme.fullRadius(width, height)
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
    }

    // ---------- logins found on this computer ----------
    SettingsCard {
        title: I18n.trFor("kotaBar", "Found on this computer")
        visible: root.listing.found.length > 0

        Repeater {
            model: root.listing.found

            SettingsRow {
                id: frow
                required property var modelData

                title: root.providerName(modelData.provider) + "  ·  " + (modelData.email || modelData.path)
                subtitle: modelData.duplicate_of
                          ? I18n.trFor("kotaBar", "Same login as another account; its usage would be counted twice.")
                          : root.subtitle(modelData)
                subtitleColor: modelData.duplicate_of ? Theme.warning : Theme.surfaceVariantText

                DButton {
                    anchors.verticalCenter: parent.verticalCenter
                    text: I18n.trFor("kotaBar", "Add")
                    iconName: "add"
                    variant: "tonal"
                    onClicked: root.run(["add", frow.modelData.provider, frow.modelData.path])
                }
            }
        }
    }

    // ---------- add by folder ----------
    SettingsCard {
        title: I18n.trFor("kotaBar", "Add an account")

        SettingsTextFieldRow {
            id: folderField
            text: I18n.trFor("kotaBar", "Login folder")
            placeholderText: I18n.trFor("kotaBar", "Another login folder, e.g. ~/.claude-work")
            description: root.failure !== ""
                         ? root.failure
                         : I18n.trFor("kotaBar", "To follow a second Claude subscription, log in to it once in a folder of its own:") + "  CLAUDE_CONFIG_DIR=~/.claude-second claude"
            isError: root.failure !== ""
            onAccepted: root.addFolder()

            actions: DButton {
                text: I18n.trFor("kotaBar", "Add")
                iconName: "create_new_folder"
                enabled: folderField.value.trim() !== ""
                onClicked: root.addFolder()
            }
        }
    }

    // ---------- bar ----------
    property var barHidden: KotaBar.cleanHiddenIds(loadValue("barHidden", []))
    property bool barHideUnused: loadValue("barHideUnused", false) === true
    property bool barBusyColor: loadValue("barBusyColor", true) !== false
    property bool barAccountMark: loadValue("barAccountMark", false) === true
    property bool barPace: loadValue("barPace", true) !== false

    function readBar() {
        barHidden = KotaBar.cleanHiddenIds(loadValue("barHidden", []));
        barHideUnused = loadValue("barHideUnused", false) === true;
        barBusyColor = loadValue("barBusyColor", true) !== false;
        barAccountMark = loadValue("barAccountMark", false) === true;
        barPace = loadValue("barPace", true) !== false;
    }

    // The accounts the bar can show: the followed ones that are turned on
    readonly property var barAccounts: (listing.accounts || []).filter(a => a.enabled)

    function setBarShown(id, shown) {
        const rest = barHidden.filter(x => x !== id);
        saveValue("barHidden", shown ? rest : rest.concat([id]));
    }

    SettingsCard {
        title: I18n.trFor("kotaBar", "Bar")

        SettingsToggleRow {
            text: I18n.trFor("kotaBar", "Hide unused accounts")
            description: I18n.trFor("kotaBar", "Hide an account whose 5-hour and weekly use are both 0% or unknown, unless one of its agents is running")
            checked: root.barHideUnused
            onToggled: checked => root.saveValue("barHideUnused", checked)
        }

        SettingsToggleRow {
            text: I18n.trFor("kotaBar", "Color the logo and percentages while an agent runs")
            description: I18n.trFor("kotaBar", "The logo and percentages of an account with a running agent take the theme color")
            checked: root.barBusyColor
            onToggled: checked => root.saveValue("barBusyColor", checked)
        }

        SettingsToggleRow {
            text: I18n.trFor("kotaBar", "Tell accounts apart")
            description: I18n.trFor("kotaBar", "With several accounts of one provider, show the first letter of each account's name beside its logo")
            checked: root.barAccountMark
            onToggled: checked => root.saveValue("barAccountMark", checked)
        }

        SettingsToggleRow {
            text: I18n.trFor("kotaBar", "Show pace arrows")
            description: I18n.trFor("kotaBar", "An arrow beside a percentage whose use runs 10 points or more ahead of (up) or behind (down) the time passed in its window")
            checked: root.barPace
            onToggled: checked => root.saveValue("barPace", checked)
        }
    }

    SettingsCard {
        title: I18n.trFor("kotaBar", "Accounts on the bar")
        visible: root.barAccounts.length > 0

        Repeater {
            model: root.barAccounts

            SettingsToggleRow {
                id: barRow
                required property var modelData

                text: modelData.name
                description: root.providerName(modelData.provider) + (modelData.email ? "  ·  " + modelData.email : "")
                checked: root.barHidden.indexOf(modelData.id) < 0
                leading: AccountDot {
                    slot: barRow.modelData.color
                }
                onToggled: checked => root.setBarShown(modelData.id, checked)
            }
        }
    }

    // ---------- notifications ----------
    property bool notifyWaiting: loadValue("notifyWaiting", false) === true
    property bool notifyHigh: loadValue("notifyHigh", false) === true
    property bool notifyReset: loadValue("notifyReset", false) === true

    function readNotify() {
        notifyWaiting = loadValue("notifyWaiting", false) === true;
        notifyHigh = loadValue("notifyHigh", false) === true;
        notifyReset = loadValue("notifyReset", false) === true;
    }

    SettingsCard {
        title: I18n.trFor("kotaBar", "Notifications")

        SettingsToggleRow {
            text: I18n.trFor("kotaBar", "An agent waits for you")
            description: I18n.trFor("kotaBar", "When an agent has been waiting for an approval or an answer for a few seconds")
            checked: root.notifyWaiting
            onToggled: checked => root.saveValue("notifyWaiting", checked)
        }

        SettingsToggleRow {
            text: I18n.trFor("kotaBar", "A limit is almost full")
            description: I18n.trFor("kotaBar", "When a limit passes 90 percent")
            checked: root.notifyHigh
            onToggled: checked => root.saveValue("notifyHigh", checked)
        }

        SettingsToggleRow {
            text: I18n.trFor("kotaBar", "A full limit resets")
            description: I18n.trFor("kotaBar", "Only for a limit that had passed 90 percent")
            checked: root.notifyReset
            onToggled: checked => root.saveValue("notifyReset", checked)
        }
    }

    // ---------- panel tabs ----------
    // DankMaterialShell: Copyright (c) 2025 Avenge Media LLC, MIT License.
    // Adapted from DankMaterialShell Modules/Settings/DDashTab.qml, the Tabs card (MIT): the tab bar's
    // position and spacing, and the user's own tabs in order (drag to reorder, remove). The Pano is
    // always first and is not listed; a tab is added with "+" in the panel's edit mode, where it is
    // also named. Kept in the plugin's data ("tabs", "tabPosition", "tabsEvenlySpaced").
    readonly property string repoUrl: "https://github.com/erenglmz/kotabar"
    property var tabs: readTabs()
    property string tabPosition: readTabPosition()
    property bool tabsEvenlySpaced: loadValue("tabsEvenlySpaced", true) !== false

    function readTabs() {
        const list = KotaCards.normalizeTabs(loadValue("tabs", null));
        return list.map((t, i) => Object.assign({}, t, {
                "text": t.name !== "" ? t.name : I18n.trFor("kotaBar", "Tab %1").arg(i + 1)
            }));
    }
    function readTabPosition() {
        const v = loadValue("tabPosition", "auto");
        return KotaCards.TAB_POSITIONS.indexOf(v) >= 0 ? v : "auto";
    }
    function saveTabs(list) {
        saveValue("tabs", list.map(t => ({
                    "id": t.id,
                    "name": t.name,
                    "icon": t.icon
                })));
    }
    function setTabOrder(ids) {
        const current = readTabs();     // as saved now: a tab added meanwhile must not be lost
        const ordered = ids.map(id => current.find(t => t.id === id)).filter(t => !!t);
        saveTabs(ordered.concat(current.filter(t => ids.indexOf(t.id) < 0)));
    }
    function removeTab(id) {
        saveValue("layout." + id, null);
        saveValue("panel." + id, null);
        saveTabs(readTabs().filter(t => t.id !== id));
    }
    function resetTabs() {
        for (const t of tabs) {
            saveValue("layout." + t.id, null);
            saveValue("panel." + t.id, null);
        }
        saveValue("tabs", []);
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
            root.readBar();
            root.readNotify();
        }
    }
    onPluginServiceChanged: {
        tabs = readTabs();
        tabPosition = readTabPosition();
        tabsEvenlySpaced = loadValue("tabsEvenlySpaced", true) !== false;
        readBar();
        readNotify();
    }

    SettingsCard {
        title: I18n.trFor("kotaBar", "Tabs")

        headerActions: DActionButton {
            iconName: "refresh"
            iconSize: Theme.iconSizeSmall
            tooltipText: I18n.trFor("kotaBar", "Reset to default")
            onClicked: root.resetTabs()
        }

        SettingsRow {
            subtitle: I18n.trFor("kotaBar", "The Dashboard is always there. Add a tab with + while editing the panel.")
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
                iconColor: Theme.primary
                titleColor: Theme.surfaceText
                title: modelData.text

                DActionButton {
                    anchors.verticalCenter: parent.verticalCenter
                    iconName: "delete"
                    iconSize: Theme.iconSizeSmall
                    tooltipText: I18n.trFor("kotaBar", "Remove tab")
                    onClicked: root.removeTab(tabRow.modelData.id)
                }
            }
        }
    }

    // ---------- support ----------
    // The project's page and its issue list (formerly the panel's Support tab)
    SettingsCard {
        title: I18n.trFor("kotaBar", "Support")

        SettingsRow {
            subtitle: I18n.trFor("kotaBar", "Free and open source. A star, a bug report or an idea on GitHub helps.")
        }

        Flow {
            width: parent.width
            spacing: Theme.spacingS

            DButton {
                text: I18n.trFor("kotaBar", "Open on GitHub")
                iconName: "open_in_new"
                onClicked: Qt.openUrlExternally(root.repoUrl)
            }
            DButton {
                text: I18n.trFor("kotaBar", "Report a problem")
                iconName: "bug_report"
                variant: "outlined"
                onClicked: Qt.openUrlExternally(root.repoUrl + "/issues")
            }
        }
    }
}
