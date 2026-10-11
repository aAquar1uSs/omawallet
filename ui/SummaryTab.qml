pragma ComponentBehavior: Bound

import QtQuick
import QtQuick.Layouts
import qs.Commons
import qs.Ui
import "charts" as Charts

// Month summary for one currency at a time, or "All in <main>" (every entry
// converted at its day's rate, when rates are saved): income / expenses /
// balance cards, a by-category donut (expenses or income) and daily bars.
Item {
    id: root

    property QtObject db: null
    property color foreground: Color.foreground

    signal navigate(string tab)                   // mini-cards open Debts / Recurring / Savings

    readonly property string allKey: "__all"
    property string currency: ""                  // "" = default selection
    property string breakdown: "expense"          // donut: expense | income

    readonly property var currencies: root.db ? root.db.monthCurrencies : []
    readonly property string mainCurrency: root.db ? root.db.mainCurrency : ""
    // Conversion is worth offering once anything isn't already in the main currency.
    readonly property bool canConvert: root.db !== null && root.db.hasRates
        && root.currencies.some(function(c) { return c !== root.mainCurrency })
    readonly property var selectorOptions: (root.canConvert ? [{ value: root.allKey, label: "All in " + root.mainCurrency }] : [])
        .concat(root.currencies)
    readonly property string selection: {
        if (root.currency === root.allKey && root.canConvert) return root.allKey
        if (root.currencies.indexOf(root.currency) >= 0) return root.currency
        if (root.canConvert) return root.allKey
        return root.currencies[0] || (root.db ? root.db.defaultCurrency : "")
    }
    readonly property bool converted: root.selection === root.allKey
    readonly property string activeCurrency: root.converted ? root.mainCurrency : root.selection

    readonly property var convTotals: root.converted && root.db ? root.db.convertedTotals() : null
    readonly property var totals: !root.db ? ({ income: 0, expense: 0, balance: 0 })
        : (root.converted ? root.convTotals : root.db.totalsFor(root.activeCurrency))
    readonly property var slices: !root.db ? []
        : (root.converted ? root.db.convertedSlices(root.breakdown) : root.db.categorySlices(root.activeCurrency, root.breakdown))
    readonly property var series: !root.db ? ({ income: [], expense: [] })
        : (root.converted ? root.db.convertedDaily() : root.db.dailySeries(root.activeCurrency))
    readonly property real savingsRate: Number(root.totals.income) > 0 ? Number(root.totals.balance) / Number(root.totals.income) : NaN

    function money(v, opts) { return root.db ? root.db.format(v, root.activeCurrency, opts) : "" }
    function mainMoney(v) { return root.db ? root.db.format(v, root.db.mainCurrency, { compact: true }) : "" }

    // Debts are open balances (not income/expense) until a payment is confirmed;
    // recurring shows this month's added vs. upcoming amounts. Both in the main currency.
    readonly property var debtInfo: root.db ? root.db.debtTotals() : null
    readonly property var recurInfo: root.db ? root.db.recurringMonth() : null
    readonly property var saveInfo: root.db ? root.db.savingsStatus() : null

    component MiniCard: Rectangle {
        id: mini
        property string title: ""
        property string line: ""
        property string glyph: ""
        property color lineColor: root.foreground
        signal activated()
        Layout.fillWidth: true
        implicitHeight: miniRow.implicitHeight + Style.space(12)
        radius: Style.cornerRadius
        color: miniMouse.containsMouse
            ? Qt.rgba(root.foreground.r, root.foreground.g, root.foreground.b, 0.09)
            : Qt.rgba(root.foreground.r, root.foreground.g, root.foreground.b, 0.04)
        border.width: 1
        border.color: Qt.rgba(root.foreground.r, root.foreground.g, root.foreground.b, 0.10)
        RowLayout {
            id: miniRow
            anchors.fill: parent
            anchors.margins: Style.space(6)
            spacing: Style.space(8)
            Text {
                text: mini.glyph
                color: Qt.darker(root.foreground, 1.3)
                font.family: Style.font.family
                font.pixelSize: Style.font.iconLarge
            }
            ColumnLayout {
                Layout.fillWidth: true
                spacing: 0
                Text {
                    text: mini.title
                    color: Qt.darker(root.foreground, 1.5)
                    font.family: Style.font.family
                    font.pixelSize: Style.font.caption
                }
                Text {
                    Layout.fillWidth: true
                    text: mini.line
                    color: mini.lineColor
                    font.family: Style.font.family
                    font.pixelSize: Style.font.body
                    elide: Text.ElideRight
                }
            }
        }
        MouseArea {
            id: miniMouse
            anchors.fill: parent
            hoverEnabled: true
            cursorShape: Qt.PointingHandCursor
            onClicked: mini.activated()
        }
    }

    component StatCard: Rectangle {
        id: card
        property string title: ""
        property string value: ""
        property string caption: ""
        property color valueColor: root.foreground
        Layout.fillWidth: true
        Layout.fillHeight: true
        implicitHeight: cardColumn.implicitHeight + Style.space(16)
        radius: Style.cornerRadius
        color: Qt.rgba(root.foreground.r, root.foreground.g, root.foreground.b, 0.05)
        border.width: 1
        border.color: Qt.rgba(root.foreground.r, root.foreground.g, root.foreground.b, 0.10)
        Column {
            id: cardColumn
            anchors.fill: parent
            anchors.margins: Style.space(8)
            spacing: Style.space(2)
            Text {
                text: card.title
                color: Qt.darker(root.foreground, 1.5)
                font.family: Style.font.family
                font.pixelSize: Style.font.caption
            }
            Text {
                width: parent.width
                text: card.value
                color: card.valueColor
                font.family: Style.font.family
                font.pixelSize: Style.font.heading
                font.bold: true
                fontSizeMode: Text.HorizontalFit
                minimumPixelSize: Style.font.body
            }
            Text {
                visible: card.caption !== ""
                text: card.caption
                color: Qt.darker(root.foreground, 1.5)
                font.family: Style.font.family
                font.pixelSize: Style.font.caption
            }
        }
    }

    ColumnLayout {
        anchors.fill: parent
        spacing: Style.space(10)

        ButtonGroup {
            visible: root.selectorOptions.length > 1
            options: root.selectorOptions
            value: root.selection
            foreground: root.foreground
            onChanged: function(v) { root.currency = v }
        }

        RowLayout {
            Layout.fillWidth: true
            Layout.fillHeight: false        // cards fill the row, the row stays compact
            spacing: Style.space(8)
            StatCard {
                title: "Income"
                value: root.money(root.totals.income)
                valueColor: root.db ? root.db.incomeColor : root.foreground
            }
            StatCard {
                title: "Expenses"
                value: root.money(root.totals.expense)
                valueColor: root.db ? root.db.expenseColor : root.foreground
            }
            StatCard {
                title: "Balance"
                value: root.money(root.totals.balance, { sign: true })
                caption: isNaN(root.savingsRate) ? "" : Math.round(root.savingsRate * 100) + "% saved"
            }
        }

        Text {
            Layout.fillWidth: true
            visible: root.converted
            text: "≈ each entry converted at its day's rate (" + (root.db ? root.db.ratesDate : "") + " latest)"
                + (root.convTotals && root.convTotals.unconvertible > 0
                    ? " · " + root.convTotals.unconvertible + " without a rate, not counted" : "")
            color: Qt.darker(root.foreground, 1.5)
            font.family: Style.font.family
            font.pixelSize: Style.font.caption
            elide: Text.ElideRight
        }

        RowLayout {
            Layout.fillWidth: true
            Layout.fillHeight: false
            spacing: Style.space(8)

            MiniCard {
                title: "Debts" + (root.debtInfo && root.debtInfo.overdue > 0 ? " · " + root.debtInfo.overdue + " overdue" : "")
                glyph: root.db ? root.db.debtGlyph : ""
                lineColor: root.debtInfo && root.debtInfo.overdue > 0 && root.db ? root.db.expenseColor : root.foreground
                line: {
                    var d = root.debtInfo
                    if (!d || d.openCount === 0) return "No open debts"
                    var parts = []
                    if (d.owe > 0) parts.push("you owe ≈" + root.mainMoney(d.owe))
                    if (d.owed > 0) parts.push("owed to you ≈" + root.mainMoney(d.owed))
                    if (d.nextDue) parts.push(d.nextDue.person + " " + root.db.dueLabel(d.nextDue.dueDate))
                    return parts.join(" · ")
                }
                onActivated: root.navigate("debts")
            }
            MiniCard {
                title: "Recurring this month"
                glyph: root.db ? root.db.recurGlyph : ""
                line: {
                    var r = root.recurInfo
                    if (!r || (r.addedCount === 0 && r.upcomingCount === 0)) return "Nothing scheduled"
                    var parts = []
                    if (r.addedExpense > 0 || r.addedIncome > 0)
                        parts.push("added \u2212" + root.mainMoney(r.addedExpense) + (r.addedIncome > 0 ? " +" + root.mainMoney(r.addedIncome) : ""))
                    if (r.upcomingCount > 0)
                        parts.push("upcoming \u2212" + root.mainMoney(r.upcomingExpense) + (r.upcomingIncome > 0 ? " +" + root.mainMoney(r.upcomingIncome) : ""))
                    return parts.join(" · ")
                }
                onActivated: root.navigate("recurring")
            }
            MiniCard {
                title: "Savings"
                glyph: root.db ? root.db.savingsGlyph : ""
                line: {
                    var s = root.saveInfo
                    if (!s) return ""
                    var parts = []
                    if (s.targetAmount !== null && s.targetAmount === 0) parts.push("no income yet")
                    else if (s.targetAmount !== null)
                        parts.push(Math.round(s.fraction * 100) + "% of " + root.mainMoney(s.targetAmount) + " target")
                    else parts.push("no target set")
                    if (s.goalCount > 0) parts.push(root.mainMoney(s.inGoals) + " in goals")
                    return parts.join(" · ")
                }
                onActivated: root.navigate("savings")
            }
        }

        RowLayout {
            Layout.fillWidth: true
            Layout.preferredHeight: Style.space(170)
            spacing: Style.space(14)

            Charts.DonutChart {
                id: donut
                Layout.preferredWidth: Style.space(180)
                Layout.fillHeight: true
                slices: root.slices
                foreground: root.foreground
                centerText: donut.hoveredIndex >= 0
                    ? root.money(root.slices[donut.hoveredIndex].amount, { compact: true })
                    : root.money(root.breakdown === "expense" ? root.totals.expense : root.totals.income, { compact: true })
                centerCaption: donut.hoveredIndex >= 0
                    ? root.slices[donut.hoveredIndex].label
                    : (root.breakdown === "expense" ? "spent" : "earned")
            }

            ColumnLayout {
                Layout.fillWidth: true
                Layout.fillHeight: true
                spacing: Style.space(6)

                ButtonGroup {
                    options: [
                        { value: "expense", label: "Spending" },
                        { value: "income", label: "Income" }
                    ]
                    value: root.breakdown
                    foreground: root.foreground
                    onChanged: function(v) { root.breakdown = v }
                }

                ListView {
                    id: legend
                    Layout.fillWidth: true
                    Layout.fillHeight: true
                    clip: true
                    model: root.slices
                    boundsBehavior: Flickable.StopAtBounds

                    readonly property real sum: {
                        var s = 0
                        for (var i = 0; i < root.slices.length; ++i) s += root.slices[i].value
                        return s
                    }

                    delegate: Item {
                        id: legendRow
                        required property var modelData
                        required property int index
                        width: legend.width
                        height: Style.space(22)
                        opacity: donut.hoveredIndex < 0 || donut.hoveredIndex === index ? 1 : 0.5

                        RowLayout {
                            anchors.fill: parent
                            spacing: Style.space(6)
                            Rectangle {
                                Layout.preferredWidth: Style.space(10)
                                Layout.preferredHeight: Style.space(10)
                                radius: 2
                                color: legendRow.modelData.color
                            }
                            Text {
                                Layout.fillWidth: true
                                text: legendRow.modelData.label
                                color: root.foreground
                                font.family: Style.font.family
                                font.pixelSize: Style.font.body
                                elide: Text.ElideRight
                            }
                            Text {
                                text: (legend.sum > 0 ? Math.round(legendRow.modelData.value / legend.sum * 100) : 0) + "%"
                                color: Qt.darker(root.foreground, 1.5)
                                font.family: Style.font.family
                                font.pixelSize: Style.font.caption
                            }
                            Text {
                                Layout.preferredWidth: Style.space(90)
                                horizontalAlignment: Text.AlignRight
                                text: root.money(legendRow.modelData.amount)
                                color: root.foreground
                                font.family: Style.font.family
                                font.pixelSize: Style.font.body
                            }
                        }
                        MouseArea {
                            anchors.fill: parent
                            hoverEnabled: true
                            onEntered: donut.hoveredIndex = legendRow.index
                            onExited: donut.hoveredIndex = -1
                        }
                    }

                    Text {
                        anchors.centerIn: parent
                        visible: legend.count === 0
                        text: root.breakdown === "expense" ? "No spending this month" : "No income this month"
                        color: Qt.darker(root.foreground, 1.6)
                        font.family: Style.font.family
                        font.pixelSize: Style.font.body
                    }
                }
            }
        }

        RowLayout {
            Layout.fillWidth: true
            spacing: Style.space(10)
            Text {
                text: "Daily"
                color: Qt.darker(root.foreground, 1.4)
                font.family: Style.font.family
                font.pixelSize: Style.font.caption
                font.bold: true
                Layout.fillWidth: true
            }
            Rectangle { Layout.preferredWidth: Style.space(8); Layout.preferredHeight: Style.space(8); radius: 2; color: root.db ? root.db.incomeColor : Color.accent }
            Text { text: "income"; color: Qt.darker(root.foreground, 1.5); font.family: Style.font.family; font.pixelSize: Style.font.caption }
            Rectangle { Layout.preferredWidth: Style.space(8); Layout.preferredHeight: Style.space(8); radius: 2; color: root.db ? root.db.expenseColor : Color.urgent }
            Text { text: "expenses"; color: Qt.darker(root.foreground, 1.5); font.family: Style.font.family; font.pixelSize: Style.font.caption }
        }

        Charts.BarChart {
            Layout.fillWidth: true
            Layout.fillHeight: true
            Layout.minimumHeight: Style.space(80)
            income: root.series.income
            expense: root.series.expense
            incomeColor: root.db ? root.db.incomeColor : Color.accent
            expenseColor: root.db ? root.db.expenseColor : Color.urgent
            foreground: root.foreground
            highlightDay: root.db && root.db.isCurrentMonth ? new Date().getDate() : -1
            formatValue: function(v) { return root.money(v, { compact: true }) }
        }
    }
}
