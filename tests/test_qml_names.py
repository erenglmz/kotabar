import glob
import os
import pathlib
import re
import unittest

HERE = os.path.dirname(os.path.abspath(__file__))
PLUGIN = os.path.join(HERE, "..", "plugin")

# Item properties Qt marks FINAL: declaring one again stops the whole component from loading
# ("Cannot override FINAL property"), so the widget disappears from the bar.
FINAL = {"left", "right", "top", "bottom", "horizontalCenter", "verticalCenter", "baseline",
         "parent", "children", "data", "resources", "anchors", "x", "y", "z", "width", "height"}
DECL = re.compile(r"^\s*(?:readonly\s+|required\s+)*property\s+[\w<>.]+\s+(\w+)", re.M)


class QmlNameTests(unittest.TestCase):
    def test_no_declared_property_shadows_a_final_item_property(self):
        bad = []
        for path in glob.glob(os.path.join(PLUGIN, "**", "*.qml"), recursive=True):
            with open(path, encoding="utf-8") as fh:
                for name in DECL.findall(fh.read()):
                    if name in FINAL:
                        bad.append(f"{os.path.relpath(path, PLUGIN)}: {name}")
        self.assertEqual(bad, [])


def object_blocks(lines, opener):
    """Yield (first line number, text) of every `opener {` block, up to its closing brace."""
    for start, line in enumerate(lines):
        if not re.match(rf"\s*{opener}\s*\{{", line):
            continue
        depth, body = 0, []
        for text in lines[start:]:
            body.append(text)
            depth += text.count("{") - text.count("}")
            if depth <= 0:
                break
        yield start + 1, "\n".join(body)


class QmlTextTests(unittest.TestCase):
    def test_busy_bar_logo_and_percentages_share_a_steady_color(self):
        with open(os.path.join(PLUGIN, "KotaWidget.qml"), encoding="utf-8") as fh:
            lines = fh.read().splitlines()
        _, logo = next(object_blocks(lines, "component Logo: DSVGIcon"))
        self.assertNotIn("Animation", logo)
        self.assertIn("tint ? tint : (busy && accentWhenBusy ? Theme.primary : Theme.widgetIconColor)", logo)
        _, pct = next(object_blocks(lines, "component Pct: NumericText"))
        self.assertIn("if (!steady && _prev >= 0 && value > _prev)", pct)
        self.assertRegex(pct, r"onSteadyChanged: \{\s*if \(steady\) \{\s*flashAnim.stop\(\);\s*glow.opacity = 0;")
        percentages = [block for _, block in object_blocks(lines, "Pct")]
        self.assertEqual(len(percentages), 2)
        for logo_id, group, cell in (("groupLogo", "group", "cell"), ("verticalLogo", "vgroup", "vcell")):
            with self.subTest(group=group):
                block = next(block for _, block in object_blocks(lines, "Logo") if f"id: {logo_id}" in block)
                self.assertIn(f"root.accountBusy({group}.prov)", block)
                percentage = next(block for block in percentages if f"steady: {logo_id}.busy" in block)
                self.assertIn(f"baseColor: root.levelColor({group}.prov, {cell}.win, steady ? {logo_id}.colorOverride : Theme.widgetTextColor)", percentage)

    def test_text_sized_by_its_own_implicit_width_never_wraps(self):
        # StyledText wraps at its width by default, and a wrapping text's implicitWidth follows its
        # width: `width: Math.min(implicitWidth, ...)` is then a binding loop (KotaLimitCard.qml:467)
        # and a name squeezed below its natural width breaks in two instead of eliding.
        bad = []
        for path in glob.glob(os.path.join(PLUGIN, "**", "*.qml"), recursive=True):
            with open(path, encoding="utf-8") as fh:
                lines = fh.read().splitlines()
            for number, block in object_blocks(lines, "StyledText"):
                own = "\n".join(line for line in block.splitlines()[1:] if not line.lstrip().startswith("//"))
                if re.search(r"\bwidth:.*(?<![.\w])implicitWidth", own) and "wrapMode: Text.NoWrap" not in own:
                    bad.append(f"{os.path.relpath(path, PLUGIN)}:{number}")
        self.assertEqual(bad, [])

    def test_the_agent_row_never_wraps_its_one_line_texts(self):
        with open(os.path.join(PLUGIN, "KotaWidget.qml"), encoding="utf-8") as fh:
            lines = fh.read().splitlines()
        start = next(i for i, line in enumerate(lines) if "component AgentRow:" in line)
        end = next(i for i, line in enumerate(lines) if i > start and line.startswith("    component "))
        blocks = list(object_blocks(lines[start:end], "StyledText"))
        self.assertGreaterEqual(len(blocks), 4)
        self.assertEqual([n for n, block in blocks if "wrapMode: Text.NoWrap" not in block and "text: \"└\"" not in block], [])

    def test_waiting_agent_row_shows_approval_status_only_once(self):
        with open(os.path.join(PLUGIN, "KotaWidget.qml"), encoding="utf-8") as fh:
            lines = fh.read().splitlines()
        _, row = next(object_blocks(lines, "component AgentRow: Item"))
        self.assertIn('ar.waiting ? I18n.trFor("kotaBar", "Awaiting approval")', row)
        self.assertNotIn('name: "pending"', row)
        self.assertNotIn("ar.waiting ? Theme.iconSizeSmall", row)

    def test_the_ring_percentage_fits_inside_the_ring(self):
        # The text box is the space inside the ring stroke: a three-digit value would otherwise run into the ring
        with open(os.path.join(PLUGIN, "cards", "KotaLimitCard.qml"), encoding="utf-8") as fh:
            lines = fh.read().splitlines()
        text = next(block for _, block in object_blocks(lines, "StyledText") if "pctText(cell.win.percent)" in block)
        self.assertIn("width: gauge.innerSize", text)
        self.assertIn("height: gauge.innerSize", text)
        self.assertIn("fontSizeMode: Text.Fit", text)

    def test_ring_stroke_scales_with_diameter_using_dux_metrics(self):
        lines = self.lines_of("KotaLimitCard")
        gauge = next(block for _, block in object_blocks(lines, "KotaRing") if "id: gauge" in block)
        self.assertIn("width: cell.ringSize", gauge)
        self.assertIn("height: cell.ringSize", gauge)
        self.assertRegex(gauge, r"strokeWidth: Math\.max\(Theme\.spacingXS \+ Theme\.spacingXXS,\s*"
                               r"cell\.ringSize \* MonitorMetrics\.ringStrokeSmall / MonitorMetrics\.ringSizeSmall\)")

    def test_a_ring_waves_only_while_its_account_works(self):
        ring = "\n".join(self.lines_of("KotaRing"))
        self.assertIn("wavy: ring.busy && !Theme.reduceMotion", ring)
        card = "\n".join(self.lines_of("KotaLimitCard"))
        self.assertIn("live && kota.accountBusy(provider)", card)
        self.assertEqual(card.count("busy: card.busy"), 2)

    def test_the_ring_uses_the_gauge_dux_still_ships(self):
        # Dux 2.2 removed MetricGauge; a card that names it fails to load and takes the whole widget with it
        with open(os.path.join(PLUGIN, "cards", "KotaLimitCard.qml"), encoding="utf-8") as fh:
            lines = fh.read().splitlines()
        self.assertEqual(len(list(object_blocks(self.lines_of("KotaRing"), "DCircularWavyProgress"))), 1)
        offenders = []
        for path in glob.glob(os.path.join(PLUGIN, "**", "*.qml"), recursive=True):
            with open(path, encoding="utf-8") as fh:
                if re.search(r"\bMetricGauge\s*\{", fh.read()):
                    offenders.append(os.path.relpath(path, PLUGIN))
        self.assertEqual(offenders, [])

    def test_requires_dms_covers_the_dux_modules_it_imports(self):
        # qs.Modules.Sysmon (MeterBehavior, MonitorMetrics) first shipped in Dux 2.2; on 2.1 the cards fail to load
        import json
        with open(os.path.join(PLUGIN, "plugin.json"), encoding="utf-8") as fh:
            required = json.load(fh)["requires_dms"]
        version = tuple(int(part) for part in re.match(r">=\s*(\d+)\.(\d+)\.(\d+)$", required).groups())
        uses_sysmon = any("import qs.Modules.Sysmon" in pathlib.Path(path).read_text(encoding="utf-8")
                          for path in glob.glob(os.path.join(PLUGIN, "**", "*.qml"), recursive=True))
        if uses_sysmon:
            self.assertGreaterEqual(version, (2, 2, 0))

    def test_the_clock_ticks_every_second_only_for_an_open_panel(self):
        # the bar shows minutes: with the panel closed a running agent must not re-evaluate it every second
        with open(os.path.join(PLUGIN, "KotaWidget.qml"), encoding="utf-8") as f:
            source = f.read()
        self.assertIn("interval: root.panelShown && root.agRunning > 0 ? 1000 : 15000", source)
        # and opening the panel sets it at once, instead of showing a duration up to 15 s behind
        self.assertRegex(source, r"onPanelShownChanged: \{[^}]*if \(panelShown\) \{\s*now = Date\.now\(\);")

    def test_nothing_runs_a_program_the_plugin_does_not_declare(self):
        # `dms` is the shell itself, sh is on every system and python3 a declared dependency (plugin.json)
        for path in glob.glob(os.path.join(PLUGIN, "**", "*.qml"), recursive=True):
            with open(path, encoding="utf-8") as f:
                for program in re.findall(r'(?:execDetached|runCommand)\((?:"[^"]*", )?\["([^"]+)"', f.read()):
                    self.assertIn(program, ("dms", "python3", "sh"), path)

    def test_only_the_javascript_that_qml_has(self):
        # Node runs these in the tests, QML's own engine does not have them
        missing = re.compile(r"\.(flat|flatMap|at|replaceAll|findLast|findLastIndex|toSorted)\(|Object\.(fromEntries|groupBy)\(|structuredClone\(")
        bad = []
        for path in glob.glob(os.path.join(PLUGIN, "**", "*.*"), recursive=True):
            if path.endswith((".qml", ".js")):
                with open(path, encoding="utf-8") as fh:
                    bad += [f"{os.path.relpath(path, PLUGIN)}:{n}" for n, line in enumerate(fh, 1) if missing.search(line)]
        self.assertEqual(bad, [])

    def test_font_weights_come_from_the_theme(self):
        # Font.Medium/Bold ignore the shell's font weight setting that Theme.fontWeightMedium/Bold follow
        bad = []
        for path in glob.glob(os.path.join(PLUGIN, "**", "*.qml"), recursive=True):
            with open(path, encoding="utf-8") as fh:
                for number, line in enumerate(fh.read().splitlines(), 1):
                    if re.search(r"font\.weight:\s*Font\.", line):
                        bad.append(f"{os.path.relpath(path, PLUGIN)}:{number}")
        self.assertEqual(bad, [])

    def test_cards_with_a_title_share_one_title_row(self):
        # Include all dashboard cards, the support page, and the loaded agent list.
        cards = {
            os.path.basename(path): pathlib.Path(path).read_text(encoding="utf-8").splitlines()
            for path in glob.glob(os.path.join(PLUGIN, "cards", "*Card.qml"))
        }
        widget = pathlib.Path(PLUGIN, "KotaWidget.qml").read_text(encoding="utf-8")
        _, agents = next(object_blocks(widget.splitlines(), "component AgentCard: StyledRect"))
        cards["AgentCard"] = agents.splitlines()
        for name, lines in cards.items():
            with self.subTest(card=name):
                headers = list(object_blocks(lines, "KotaCardHead"))
                self.assertEqual(len(headers), 1)
                _, header = headers[0]
                # A caption or button may reserve width but cannot resize or move the title row.
                self.assertNotRegex(header, r"(?m)^\s*(?:height|implicitHeight|y|anchors\.topMargin|anchors\.verticalCenter)\s*:")
                # The one exception: the 1×1 limit card is a ring alone, its title in the tooltip.
                allowed = "visible: !single.visible" if name == "KotaLimitCard.qml" else None
                self.assertNotIn("visible:", header.replace(allowed, "") if allowed else header)
                self.assertNotIn("showTitle:", header)

    def test_card_title_height_and_baseline_use_only_shared_theme_metrics(self):
        lines = self.lines_of("KotaCardHead")
        head = "\n".join(lines)
        self.assertIn("height: Math.max(Theme.iconSizeMedium, Math.ceil(titleFont.height))", head)
        _, font = next(object_blocks(lines, "FontMetrics"))
        self.assertIn("font: titleLabel.font", font)
        title = next(block for _, block in object_blocks(lines, "StyledText") if "id: titleLabel" in block)
        self.assertIn("font.pixelSize: Theme.fontSizeMedium", title)
        self.assertIn("font.weight: Theme.fontWeightMedium", title)
        self.assertIn("y: (head.height - titleFont.height) / 2 + titleFont.ascent - baselineOffset", title)
        self.assertNotIn("fontSizeMode:", title)
        self.assertIn("wrapMode: Text.NoWrap", title)
        detail = next(block for _, block in object_blocks(lines, "StyledText") if "id: detailLabel" in block)
        self.assertIn("anchors.baseline: titleLabel.baseline", detail)
        for icon_type in ("DIcon", "DSVGIcon"):
            _, icon = next(object_blocks(lines, icon_type))
            self.assertIn("size: Theme.iconSizeMedium", icon)
            self.assertIn("anchors.verticalCenter: parent.verticalCenter", icon)

    def test_card_titles_start_at_the_same_top_inset(self):
        for name in ("KotaLimitCard", "KotaLimitChartCard", "KotaUsageCard",
                     "KotaUsageTotalCard", "KotaForecastCard"):
            with self.subTest(card=name):
                lines = self.lines_of(name)
                self.assertIn("pad: Theme.spacingM", "\n".join(lines))
                _, header = next(object_blocks(lines, "KotaCardHead"))
                self.assertIn("anchors.top: parent.top", header)
        # Full-bleed cards give their header the same inset.
        for name in ("KotaAgentsCard", "KotaAgentsCanvasCard"):
            with self.subTest(card=name):
                lines = self.lines_of(name)
                self.assertIn("anchors.margins: Theme.spacingM", "\n".join(lines))
                _, header = next(object_blocks(lines, "KotaCardHead"))
                self.assertIn("anchors.top: parent.top", header)
        widget = pathlib.Path(PLUGIN, "KotaWidget.qml").read_text(encoding="utf-8")
        _, agents = next(object_blocks(widget.splitlines(), "component AgentCard: StyledRect"))
        self.assertIn("anchors.margins: Theme.spacingM", agents)

    def test_limit_and_usage_controls_do_not_determine_title_height(self):
        limit = "\n".join(self.lines_of("KotaLimitCard"))
        self.assertIn('detail: card.resetsShown || card.barsShown ? card.caption : ""', limit)
        self.assertNotIn("component AccountCaption:", limit)
        usage = self.lines_of("KotaUsageCard")
        nav = next(block for _, block in object_blocks(usage, "Row") if "id: nav" in block)
        self.assertIn("anchors.verticalCenter: header.verticalCenter", nav)
        _, header = next(object_blocks(usage, "KotaCardHead"))
        self.assertNotIn("nav.height", header)

    def test_card_titles_match_the_add_menu(self):
        registry = "\n".join(self.lines_of("KotaCardTypes"))
        components = dict(re.findall(r"property Component (\w+): Component \{\s*(\w+) \{", registry))
        definitions = re.findall(r'"type": "([^"]+)",\s*"text": I18n\.trFor\("kotaBar", "([^"]+)"\),\s*"icon": "[^"]+",\s*"component": (\w+)', registry)
        self.assertEqual(len(definitions), len(components))
        for kind, name, component in definitions:
            with self.subTest(kind=kind):
                source = "\n".join(self.lines_of(components[component]))
                if kind == "limit":
                    self.assertIn(f'property string cardTitle: I18n.trFor("kotaBar", "{name}")', source)
                    self.assertIn("title: card.cardTitle", source)
                else:
                    self.assertIn(f'title: I18n.trFor("kotaBar", "{name}")', source)
        with open(os.path.join(PLUGIN, "KotaWidget.qml"), encoding="utf-8") as fh:
            widget = fh.read()
        agent_card = next(block for _, block in object_blocks(widget.splitlines(), "component AgentCard: StyledRect"))
        self.assertRegex(agent_card, r'title: I18n\.trFor\("kotaBar", "Agents"\)\s*\n')

    def test_limit_chart_uses_the_header_row_and_the_full_plot_area(self):
        lines = self.lines_of("KotaLimitChartCard")
        source = "\n".join(lines)
        for removed in ("DButtonGroup", "selectedRange", "defaultRangeIndex", "legend"):
            self.assertNotIn(removed, source)
        _, header = next(object_blocks(lines, "KotaCardHead"))
        self.assertIn("anchors.top: parent.top", header)
        self.assertNotIn("height:", header)
        self.assertIn("detail: card.headerDetail", header)
        _, plot = next(object_blocks(lines, "KotaLimitChartView"))
        self.assertIn("anchors.top: header.bottom", plot)
        self.assertIn("anchors.bottom: parent.bottom", plot)
        _, empty = next(object_blocks(lines, "StyledText"))
        self.assertIn("anchors.bottom: parent.bottom", empty)
        head = self.lines_of("KotaCardHead")
        detail = next(block for _, block in object_blocks(head, "StyledText") if "id: detailLabel" in block)
        self.assertIn('property string detail: ""', "\n".join(head))
        self.assertIn('visible: head.showTitle && head.detail !== ""', detail)
        self.assertIn("property color detailColor: Theme.surfaceVariantText", "\n".join(head))
        self.assertIn("color: head.detailColor", detail)
        # Every card's detail ends at the card's right edge
        self.assertIn("horizontalAlignment: Text.AlignRight", detail)
        self.assertIn("wrapMode: Text.NoWrap", detail)
        chart = "\n".join(self.lines_of("KotaLimitChartView"))
        self.assertIn("reading.modelData.line.name", chart)
        self.assertIn("color: reading.modelData.line.color", chart)

    def test_token_total_reserves_space_for_its_title_and_period(self):
        source = "\n".join(self.lines_of("KotaUsageTotalCard"))
        self.assertIn("showIcon: card.wide", source)
        self.assertIn("readonly property bool showTrend: tall", source)
        texts = list(object_blocks(source.splitlines(), "StyledText"))
        period = next(block for _, block in texts if "text: card.periodLabel" in block)
        value = next(block for _, block in texts if "text: card.total.value" in block)
        self.assertIn("wrapMode: Text.WordWrap", period)
        self.assertIn("elide: Text.ElideNone", period)
        self.assertIn("summary.height - periodText.implicitHeight", value)
        self.assertIn("Text.Fit", value)
        self.assertIn("elide: Text.ElideNone", value)
        registry = "\n".join(self.lines_of("KotaCardTypes"))
        definition = registry.split('"type": "usage-total"')[1]
        self.assertIn('"minW": 1', definition)
        self.assertIn('"minH": 1', definition)
        self.assertIn('"maxW": 2', definition)
        self.assertIn('"maxH": 2', definition)

    def test_limit_tooltips_never_display_source_names(self):
        with open(os.path.join(PLUGIN, "KotaWidget.qml"), encoding="utf-8") as fh:
            widget = fh.read()
        self.assertNotIn("sourceName(", widget)
        self.assertIn("root.limitTip(group.prov, group.prov.windows)", widget)
        self.assertIn("root.limitTip(vgroup.prov, vgroup.prov.windows)", widget)
        self.assertIn('estimated ? "~" : ""', widget)
        self.assertIn("kota.limitTip(provider, windows)", "\n".join(self.lines_of("KotaLimitCard")))
        chart = "\n".join(self.lines_of("KotaLimitChartView"))
        self.assertNotIn("reading.pt[3]", chart)

    def test_the_edit_controls_add_button_has_our_own_turkish(self):
        # Dux's own "Add widget" has no Turkish: the panel binds the button's label to ours
        with open(os.path.join(PLUGIN, "KotaPanel.qml"), encoding="utf-8") as fh:
            source = fh.read()
        self.assertRegex(source, r'target: editControls\.actionButtons\[0\]\s+property: "label"\s+'
                                 r'value: I18n\.trFor\("kotaBar", "Add widget"\)')

    def test_freezing_a_default_panel_records_its_state_before_saving(self):
        # Saving emits pluginDataChanged synchronously and re-enters freezeDefaultPanels before the
        # stored size is read back; if the old state is still recorded it saves again, endlessly.
        with open(os.path.join(PLUGIN, "KotaPanel.qml"), encoding="utf-8") as fh:
            source = fh.read()
        start = source.index("function freezeDefaultPanels()")
        body = source[start:source.index("\n    }\n", start)]
        self.assertLess(body.index("layoutWasDefault = now"), body.index("setPanelSize("))

    def test_the_agents_card_keeps_recently_finished_agents_when_none_run(self):
        # The empty state replaces the agent list, so it may only show when nothing finished lately
        with open(os.path.join(PLUGIN, "cards", "KotaAgentsCard.qml"), encoding="utf-8") as fh:
            source = fh.read()
        self.assertRegex(source, r"readonly property bool idle: .*running\.length === 0 && .*agFresh")

    def lines_of(self, name):
        with open(os.path.join(PLUGIN, "cards", name + ".qml"), encoding="utf-8") as fh:
            return fh.read().splitlines()

    def test_the_agents_cards_empty_state_is_the_title_alone(self):
        lines = self.lines_of("KotaAgentsCard")
        block = next(block for _, block in object_blocks(lines, "KotaEmptyState"))
        self.assertIn("title:", block)
        self.assertNotIn("subtitle:", block)

    def test_a_cut_reason_on_the_limit_card_is_in_its_tooltip(self):
        card = "\n".join(self.lines_of("KotaLimitCard"))
        self.assertIn("wrapTitle: true", card)
        self.assertIn('fullText: card.tipText || (!card.hasWindows && (empty.cut || empty.title !== card.emptyReason) ? card.emptyReason : "")', card)
        empty = "\n".join(self.lines_of("KotaEmptyState"))
        self.assertIn("readonly property bool cut: tiny || (line ? lineText.truncated : titleText.truncated)", empty)
        self.assertIn("maximumLineCount: root.twoLineTitle ? 2 : 1", empty)

    def test_a_limit_bar_never_switches_anchors(self):
        # Anchors switched between the one-line and two-line forms left the reset over the window's name
        bar = "\n".join(self.lines_of("KotaLimitBar"))
        self.assertNotIn(": undefined", bar)
        self.assertNotRegex(bar, r"anchors\.(left|right|top|bottom|verticalCenter): [^\n]*\?")

    def test_the_hidden_measuring_row_counts_its_second_line(self):
        widget = pathlib.Path(PLUGIN, "KotaWidget.qml").read_text(encoding="utf-8")
        _, row = next(object_blocks(widget.splitlines(), "component AgentRow: Item"))
        self.assertIn("textHeight: arHeadLine.height + (noted ? arNote.height : 0)", row)
        self.assertIn("height: Math.max(mark, textHeight)", row)

    def test_tabs_are_read_afresh_before_they_change(self):
        widget = pathlib.Path(PLUGIN, "KotaWidget.qml").read_text(encoding="utf-8")
        for name in ("addTab()", "updateTab(id, changes)", "removeTab(id)", "setTabOrder(ids)"):
            body = widget[widget.index(f"function {name} {{"):]
            self.assertEqual(body.splitlines()[1].strip(), "reloadPanelData();", name)
        self.assertIn("KotaCards.normalizeTabs(saved)", widget[widget.index("function panelSnapshot()"):])
        # The id comes after the widget is created: until it is there every setting reads as its default
        self.assertIn("onPluginIdChanged: readSaved()", widget)
        read = widget[widget.index("function readSaved() {"):]
        read = read[:read.index("\n    }\n")]
        self.assertIn("reloadPanelData()", read)
        self.assertIn("readBarSettings()", read)
        reload = widget[widget.index("function reloadPanelData() {"):]
        self.assertLess(reload.index("panelSizes ="), reload.index("tabLayouts ="))
        settings = pathlib.Path(PLUGIN, "KotaSettings.qml").read_text(encoding="utf-8")
        for name in ("setTabOrder(ids)", "removeTab(id)"):
            body = settings[settings.index(f"function {name} {{"):]
            self.assertIn("readTabs()", body[:body.index("\n    }\n")], name)

    def test_a_limit_bars_eliding_texts_never_size_themselves(self):
        # A width bound to the text's own implicitWidth looped in the shell although it never wraps
        eliding = [block for _, block in object_blocks(self.lines_of("KotaLimitBar"), "StyledText") if "elide: Text.ElideRight" in block]
        self.assertEqual(len(eliding), 2)
        for block in eliding:
            self.assertIn("width: parent.width", block)



class DockedEditTests(unittest.TestCase):
    """Editing docks Dux's edit panel beside the popout, as Dux's own dash does."""

    def test_panel_docks_the_edit_panel_and_hands_the_grid_its_session(self):
        panel = pathlib.Path(PLUGIN, "KotaPanel.qml").read_text(encoding="utf-8")
        for needed in ("DockedEditLayout {", "KotaEditSession {", "sourceComponent: KotaEditPanel {",
                       'property: "leftOverflow"', 'property: "rightOverflow"',
                       "editSession: root.editSession", "cardTypes: cardTypes"):
            self.assertIn(needed, panel)
        self.assertNotIn("KotaSupportCard", panel)

    def test_grid_offers_what_the_edit_panel_reads(self):
        grid = pathlib.Path(PLUGIN, "KotaGrid.qml").read_text(encoding="utf-8")
        for name in ("catalog", "editGrid", "heldItem", "dragScenePoint", "dragRect"):
            self.assertRegex(grid, r"readonly property \w+ %s:" % name)
        for name in ("canPlace", "addEntry", "hoverNew", "dropNew", "clearExternal", "hasItem", "optionsTarget", "specFor"):
            self.assertIn("function %s(" % name, grid)


class UsageTotalTests(unittest.TestCase):
    def test_token_total_draws_daily_columns_not_a_line(self):
        source = pathlib.Path(PLUGIN, "cards", "KotaUsageTotalCard.qml").read_text(encoding="utf-8")
        self.assertNotIn("DSparkline", source)
        self.assertIn("columns.height * value / columns.peak", source)
        # a fitted text sized by its own implicit height loops; the tall value uses font metrics
        self.assertIn("height: card.tall ? Math.ceil(valueMetrics.height)", source)


class AgentDetailTests(unittest.TestCase):
    def test_an_agents_details_are_a_three_line_hover_box(self):
        widget = pathlib.Path(PLUGIN, "KotaWidget.qml").read_text(encoding="utf-8")
        self.assertIn("text: root.wrapTip(root.agentDetail(slot.node))", widget)
        detail = widget[widget.index("function agentDetail(n)"):]
        detail = detail[:detail.index("\n    }\n")]
        self.assertIn("agentDur(n)", detail)
        self.assertIn("fmtTokens(n.tokens)", detail)
        self.assertIn("nodeAccountName(n)", detail)
        # No side panel with labelled rows or a start time
        self.assertNotIn("component StatLine", widget)
        self.assertNotIn("started_at).toLocaleTimeString", widget)

    def test_agent_shapes_come_from_duxs_material_catalog(self):
        widget = pathlib.Path(PLUGIN, "KotaWidget.qml").read_text(encoding="utf-8")
        node = widget[widget.index("component AgentNode: Item {"):]
        node = node[:node.index("\n    }\n")]
        self.assertIn('tier === 0 ? "triangle" : tier === 1 ? "square" : "cookie4"', node)
        self.assertIn("path: outline.pathData", node)
        # No hand-drawn geometry: no perfect circle or sharp triangle
        self.assertNotIn("Math.sqrt(3)", node)
        self.assertNotIn("width / 2", node)

    def test_the_empty_canvas_stays_quiet_beside_the_agents_list(self):
        canvas = pathlib.Path(PLUGIN, "cards", "KotaAgentsCanvasCard.qml").read_text(encoding="utf-8")
        grid = pathlib.Path(PLUGIN, "KotaGrid.qml").read_text(encoding="utf-8")
        self.assertIn('item.tabTypes = Qt.binding(() => root.widgets.map(w => KotaCards.typeOf(w.id)))', grid)
        self.assertIn('tabTypes.indexOf("agents") >= 0', canvas)
        self.assertIn("&& !card.listBeside", canvas)

