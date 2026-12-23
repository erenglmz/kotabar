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
//   w/h       default size in cells; minW/minH/maxW/maxH its bounds; sizes: the only sizes allowed
//             within them (none: all)
//   options   Dux option specs (DashRegistry.toggle/choice/number/slider/toneOption)
//   category  the edit panel's group (categories below)
//   perAccount a tab holds the card once per account; any other type once (KotaCards.newCardOptions)
QtObject {
    id: registry

    property var kota: null

    readonly property Component limitBody: Component {
        KotaLimitCard {}
    }
    readonly property Component limitChartBody: Component {
        KotaLimitChartCard {
            accountChoices: registry.chartAccountChoices
        }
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
    readonly property Component forecastBody: Component {
        KotaForecastCard {}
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
            // Four columns show the same rows as three, only with longer bars; one row three columns
            // wide says no more than two columns do
            "maxW": 3,
            "maxH": 2,
            "sizes": [[1, 1], [2, 1], [1, 2], [2, 2], [3, 2]],
            "options": [Object.assign(DashRegistry.choice("account", I18n.trFor("kotaBar", "Account"), "", accountChoices), {
                    "dynamic": true
                }), DashRegistry.toneOption()],
            "category": "limits",
            "perAccount": true        },
        {
            "type": "limit-chart",
            "text": I18n.trFor("kotaBar", "Limit chart"),
            "icon": "show_chart",
            "component": limitChartBody,
            "w": 4,
            "h": 2,
            // Narrower than three columns the chart has no percentage labels;
            // taller than three rows it only gets more empty space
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
            "category": "limits",
            "perAccount": true
        },
        {
            "type": "forecast",
            "text": I18n.trFor("kotaBar", "Will it last?"),
            "icon": "hourglass_bottom",
            "component": forecastBody,
            "w": 2,
            "h": 1,
            "minW": 2,
            "minH": 1,
            // One row: the answer; two rows: each window's own. Wider or taller shows nothing more
            "maxW": 2,
            "maxH": 2,
            "options": [Object.assign(DashRegistry.choice("account", I18n.trFor("kotaBar", "Account"), "", accountChoices), {
                    "dynamic": true
                }), DashRegistry.toneOption()],
            "category": "limits",
            "perAccount": true
        },
        {
            "type": "agents",
            "text": I18n.trFor("kotaBar", "Agents"),
            "icon": "smart_toy",
            "component": agentsBody,
            "w": 2,
            "h": 3,
            "minW": 2,
            "minH": 2,
            // Two rows leave room for the title and list; above four rows the card is mostly empty
            "maxW": 4,
            "maxH": 4,
            "options": [DashRegistry.toneOption()],
            "category": "agents"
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
            "category": "agents"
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
            // Wider: more weeks in the strip; three rows: a calendar of weeks. The squares never grow.
            "maxW": DashMetrics.maximumGridColumns,
            "maxH": 3,
            "options": [DashRegistry.toneOption()],
            "category": "usage"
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
            "maxW": 2,
            "maxH": 2,
            // The second row is for the columns, and a month of them needs two columns of width
            "sizes": [[1, 1], [2, 1], [2, 2]],
            "options": [DashRegistry.choice("period", I18n.trFor("kotaBar", "Period"), "current", [
                    {"value": "current", "text": I18n.trFor("kotaBar", "This period")},
                    {"value": "today", "text": I18n.trFor("kotaBar", "Today")},
                    {"value": "week", "text": I18n.trFor("kotaBar", "Last 7 days")}
                ]), DashRegistry.toneOption()],
            "category": "usage"
        }
    ]

    // Every tab takes every type
    function forTab(tabId) {
        return types;
    }

    // The edit panel's groups (Dux's widget categories)
    readonly property var categories: [
        {"id": "limits", "title": I18n.trFor("kotaBar", "Limits"), "icon": "speed"},
        {"id": "agents", "title": I18n.trFor("kotaBar", "Agents"), "icon": "smart_toy"},
        {"id": "usage", "title": I18n.trFor("kotaBar", "Usage"), "icon": "calendar_view_month"}
    ]

    // A new card's first option values among the cards already placed, or null when the tab already
    // holds it (for a limit card, forecast or chart: one per account, the chart also once for all accounts)
    function newOptionsFor(spec, placed) {
        if (spec.type === "limit" || spec.type === "forecast")
            return KotaCards.newCardOptions(spec, placed, accountIds,
                w => kota ? kota.accountId(kota.limitProviderFor(w.account)) : w.account);
        if (spec.type === "limit-chart")
            return KotaCards.newCardOptions(spec, placed, ["all"].concat(accountIds), w => w.account ?? "all");
        return KotaCards.newCardOptions(spec, placed, [], null);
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
