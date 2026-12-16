import QtQuick
import qs.Common
import qs.Modules.DDash
import "../KotaCards.js" as KotaCards

// The card types, the one place a card is registered. A type:
//   type      id; a placed card's id is "<type>#<n>" (many cards of one type, each with its own options)
//   text/icon the add menu's entry and the options sheet's title
//   component the card's body; it is given widgetId (the instance id), widgetOptions (its resolved
//             options, sizes and place), live, and kota (KotaWidget: providers, agTree, claudeGrid,
//             helper functions and the old card components)
//   w/h       default size in cells; minW/minH/maxW/maxH its bounds
//   options   Dux option specs (DashRegistry.toggle/choice/number/slider/toneOption)
//   tabs      the tabs that accept the type besides the Pano (the Pano takes every type)
//   initial   optional: (cards already placed) => first option values of a new card
QtObject {
    id: registry

    property var kota: null

    readonly property Component limitBody: Component {
        KotaLimitCard {}
    }
    readonly property Component limitChartBody: Component {
        KotaLimitChartCard {}
    }
    readonly property Component limitResetBody: Component {
        KotaResetCard {}
    }
    readonly property Component agentsBody: Component {
        KotaAgentsCard {}
    }
    readonly property Component agentsCanvasBody: Component {
        KotaAgentsCanvasCard {}
    }
    readonly property Component usageBody: Component {
        KotaUsageCard {}
    }
    readonly property Component usageTotalBody: Component {
        KotaUsageTotalCard {}
    }
    readonly property Component usageStreakBody: Component {
        KotaUsageStreakCard {}
    }
    readonly property Component usageModelsBody: Component {
        KotaUsageModelsCard {}
    }

    // The account choice: "" follows the default account (the Claude login in the default folder).
    // Rebuilt only when the accounts change: new state arrives every few seconds, and new definitions
    // would hand the grid new items, which cancels a drag in progress.
    readonly property string accountKey: JSON.stringify(kota ? kota.providers.map(p => [kota.accountId(p), kota.cardAccountName(p)]) : [])
    property var accountChoices: []
    // The chart's account choice: every account (each its own line), or one
    property var chartAccountChoices: []
    // The accounts' ids in the Accounts settings' order; the default layouts are built from them
    property var accountIds: []
    function accountOptions(first, accounts) {
        // DashOptionRow looks up a selected choice by its text, so every label must be unique.
        const names = new Set(accounts.map(a => a.text));
        const used = new Set([first.text]);
        return [first].concat(accounts.map(a => {
            let text = a.text;
            if (used.has(text)) {
                const format = I18n.trFor("kotaBar", "%1 (%2)");
                let n = 2;
                do {
                    text = format.replace(/%[12]/g, token => token === "%1" ? a.text : String(n));
                    n++;
                } while (names.has(text) || used.has(text));
            }
            used.add(text);
            return {"value": a.value, "text": text};
        }));
    }
    function buildAccountChoices() {
        const accounts = JSON.parse(accountKey).map(a => ({
                    "value": a[0],
                    "text": a[1]
                }));
        accountChoices = accountOptions({
                "value": "",
                "text": I18n.trFor("kotaBar", "Default account")
            }, accounts);
        chartAccountChoices = accountOptions({
                "value": "all",
                "text": I18n.trFor("kotaBar", "All accounts")
            }, accounts);
        buildAccountIds();
    }
    // The state lists accounts provider by provider; the default layouts follow Settings → Accounts
    readonly property string orderKey: JSON.stringify(kota ? kota.accountOrder : [])
    function buildAccountIds() {
        const ids = JSON.parse(accountKey).map(a => a[0]);
        const accounts = KotaCards.inAccountOrder(ids, JSON.parse(orderKey)).map(id => ({
                    "value": id
                }));
        accountIds = accounts.map(a => a.value);
    }
    onOrderKeyChanged: buildAccountIds()
    onAccountKeyChanged: buildAccountChoices()
    Component.onCompleted: buildAccountChoices()

    readonly property var types: [
        {
            "type": "limit",
            "text": I18n.trFor("kotaBar", "Limits"),
            "icon": "speed",
            "component": limitBody,
            "w": 2,
            "h": 2,
            "minW": 1,
            "minH": 1,
            // Four columns show the same rows as three, only with longer bars
            "maxW": 3,
            "maxH": 2,
            "options": [Object.assign(DashRegistry.choice("account", I18n.trFor("kotaBar", "Account"), "", accountChoices), {
                    "dynamic": true
                }), DashRegistry.toneOption()],
            "tabs": ["limit"],
            // A new limit card shows an account no other limit card shows yet (accounts in the helper's
            // order); when every account is shown, the default account
            "initial": placed => {
                if (!kota)
                    return {};
                const shown = placed.filter(w => w.id === "limit" || w.id.startsWith("limit#"))
                                    .map(w => kota.accountId(kota.limitProviderFor(w.account)));
                const free = kota.providers.map(p => kota.accountId(p)).find(a => shown.indexOf(a) < 0);
                return free ? {
                    "account": free
                } : {};
            }
        },
        {
            "type": "limit-chart",
            "text": I18n.trFor("kotaBar", "Limit chart"),
            "icon": "show_chart",
            "component": limitChartBody,
            "w": 4,
            "h": 2,
            // Narrower than three columns the chart has no title, labels or legend, so a line cannot be
            // told from another; taller than three rows it only gets more empty space
            "minW": 3,
            "minH": 2,
            "maxW": 4,
            "maxH": 3,
            "options": [Object.assign(DashRegistry.choice("account", I18n.trFor("kotaBar", "Account"), "all", chartAccountChoices), {
                    "dynamic": true
                }), DashRegistry.choice("range", I18n.trFor("kotaBar", "Range"), "5h", [
                    {
                        "value": "5h",
                        "text": I18n.trFor("kotaBar", "5 hours")
                    },
                    {
                        "value": "1w",
                        "text": I18n.trFor("kotaBar", "1 week")
                    },
                    {
                        "value": "1m",
                        "text": I18n.trFor("kotaBar", "1 month")
                    }
                ]), DashRegistry.toneOption()],
            "tabs": ["limit"]
        },
        {
            "type": "limit-reset",
            "text": I18n.trFor("kotaBar", "Reset countdown"),
            "icon": "timer",
            "component": limitResetBody,
            "w": 1,
            "h": 1,
            "minW": 1,
            "minH": 1,
            "maxW": 1,
            "maxH": 2,
            "options": [Object.assign(DashRegistry.choice("account", I18n.trFor("kotaBar", "Account"), "", accountChoices), {
                    "dynamic": true
                }), DashRegistry.choice("window", I18n.trFor("kotaBar", "Window"), "session", [
                    {
                        "value": "session",
                        "text": I18n.trFor("kotaBar", "5-hour")
                    },
                    {
                        "value": "weekly",
                        "text": I18n.trFor("kotaBar", "Weekly")
                    }
                ]), DashRegistry.toneOption()],
            "tabs": ["limit"]
        },
        {
            "type": "agents",
            "text": I18n.trFor("kotaBar", "Agents"),
            "icon": "smart_toy",
            "component": agentsBody,
            "w": 2,
            "h": 3,
            "minW": 1,
            "minH": 1,
            // The list is a few short rows: a larger card is mostly empty
            "maxW": 4,
            "maxH": 4,
            "options": [DashRegistry.toneOption()],
            "tabs": ["agent"]
        },
        {
            "type": "agents-canvas",
            "text": I18n.trFor("kotaBar", "Agent canvas"),
            "icon": "account_tree",
            "component": agentsCanvasBody,
            "w": DashMetrics.defaultGridColumns,
            "h": DashMetrics.defaultTabRows,
            "minW": 3,
            "minH": 3,
            "maxW": DashMetrics.maximumGridColumns,
            "maxH": 8,
            "options": [DashRegistry.toneOption()],
            "tabs": ["agent"]
        },
        {
            "type": "usage",
            "text": I18n.trFor("kotaBar", "Usage"),
            "icon": "calendar_view_month",
            "component": usageBody,
            "w": 3,
            "h": 2,
            "minW": 2,
            "minH": 2,
            // The grid is 7×5 squares: in a wider or taller card it leaves more room than it fills
            "maxW": 3,
            "maxH": 3,
            "options": [DashRegistry.toneOption()],
            "tabs": ["usage"]
        },
        {
            "type": "usage-total",
            "text": I18n.trFor("kotaBar", "Token total"),
            "icon": "functions",
            "component": usageTotalBody,
            "w": 2,
            "h": 1,
            "minW": 1,
            "minH": 1,
            "maxW": 3,
            "maxH": 2,
            "options": [DashRegistry.choice("period", I18n.trFor("kotaBar", "Period"), "current", [
                    {"value": "current", "text": I18n.trFor("kotaBar", "This period")},
                    {"value": "today", "text": I18n.trFor("kotaBar", "Today")},
                    {"value": "week", "text": I18n.trFor("kotaBar", "Last 7 days")}
                ]), DashRegistry.toneOption()],
            "tabs": ["usage"]
        },
        {
            "type": "usage-streak",
            "text": I18n.trFor("kotaBar", "Usage streak"),
            "icon": "local_fire_department",
            "component": usageStreakBody,
            "w": 2,
            "h": 1,
            "minW": 1,
            "minH": 1,
            // Three columns show the two columns' content with an empty right half
            "maxW": 2,
            "maxH": 2,
            "options": [DashRegistry.toneOption()],
            "tabs": ["usage"]
        },
        {
            "type": "usage-models",
            "text": I18n.trFor("kotaBar", "Model usage"),
            "icon": "stacked_bar_chart",
            "component": usageModelsBody,
            "w": 2,
            "h": 2,
            "minW": 2,
            "minH": 1,
            // Taller than two rows the content floats in the middle of an empty card
            "maxW": 4,
            "maxH": 2,
            "options": [DashRegistry.toneOption()],
            "tabs": ["usage"]
        }
    ]

    // The types a tab accepts: the Pano every type, another tab the types that list it
    function forTab(tabId) {
        return tabId === "pano" ? types : types.filter(t => (t.tabs || []).indexOf(tabId) >= 0);
    }

    // The tab's layout while nothing is saved (KotaCards.defaultLayout); null: one card of each type.
    // Reads accountIds, so a Limit tab without a saved layout follows the accounts as they come and go.
    function defaultsFor(tabId) {
        return KotaCards.defaultLayout(tabId, accountIds);
    }

    // The panel size { columns, rows } that goes with the default layout; null: Dux's default size
    function defaultPanelFor(tabId) {
        return KotaCards.defaultPanelSize(tabId, accountIds);
    }
}
