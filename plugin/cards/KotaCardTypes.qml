import QtQuick
import qs.Common
import qs.Modules.DDash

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

    readonly property Component supportBody: Component {
        KotaSupportCard {}
    }
    readonly property Component limitBody: Component {
        KotaLimitCard {}
    }
    readonly property Component agentsBody: Component {
        KotaAgentsCard {}
    }
    readonly property Component usageBody: Component {
        KotaUsageCard {}
    }

    // The account choice: "" follows the default account (the Claude login in the default folder).
    // Rebuilt only when the accounts change: new state arrives every few seconds, and new definitions
    // would hand the grid new items, which cancels a drag in progress.
    readonly property string accountKey: JSON.stringify(kota ? kota.providers.map(p => [kota.accountId(p), kota.provTitle(p)]) : [])
    property var accountChoices: []
    function buildAccountChoices() {
        accountChoices = [{
                "value": "",
                "text": I18n.trFor("kotaBar", "Default account")
            }].concat(JSON.parse(accountKey).map(a => ({
                    "value": a[0],
                    "text": a[1]
                })));
    }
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
            "maxW": 4,
            "maxH": 4,
            "options": [Object.assign(DashRegistry.choice("account", I18n.trFor("kotaBar", "Account"), "", accountChoices), {
                    "dynamic": true
                }), DashRegistry.toneOption()],
            "tabs": ["limit"],
            // A new limit card shows an account no other limit card shows yet (accounts in the helper's
            // order); when every account is shown, the default account
            "initial": placed => {
                const shown = placed.filter(w => String(w.id).startsWith("limit#")).map(w => w.account || "");
                const free = (kota ? kota.providers : []).map(p => kota.accountId(p)).find(a => shown.indexOf(a) < 0);
                return free ? {
                    "account": free
                } : {};
            }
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
            "maxW": 6,
            "maxH": 6,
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
            "maxW": 4,
            "maxH": 4,
            "options": [DashRegistry.toneOption()],
            "tabs": ["usage"]
        },
        {
            "type": "support",
            "text": I18n.trFor("kotaBar", "Support"),
            "icon": "favorite",
            "component": supportBody,
            "w": 2,
            "h": 2,
            "minW": 1,
            "minH": 1,
            "maxW": 4,
            "maxH": 3,
            "options": [DashRegistry.toneOption()],
            "tabs": ["support"]
        }
    ]

    // The types a tab accepts: the Pano every type, another tab the types that list it
    function forTab(tabId) {
        return tabId === "pano" ? types : types.filter(t => (t.tabs || []).indexOf(tabId) >= 0);
    }
}
