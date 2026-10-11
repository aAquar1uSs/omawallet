pragma ComponentBehavior: Bound

import QtQuick
import QtQuick.Layouts
import qs.Commons
import qs.Ui

// Quick add: type · amount · currency · category · note · date.
// Enter in any text field saves; Tab walks amount → currency search → note →
// date. After saving, the amount and note are cleared and focus returns to
// the amount.
Item {
    id: root

    property QtObject db: null
    property var toast: null
    property color foreground: Color.foreground

    property string type: "expense"
    property string currency: ""
    property string categoryId: ""
    property bool _keyboardPick: false     // currency search opened with Tab

    readonly property var categoryOptions: {
        if (!root.db) return []
        var cats = root.db.categoriesOf(root.type, false)
        return cats.map(function(c) { return { value: String(c.id), label: String(c.name) } })
    }
    readonly property string previewAmount: root.db ? root.db.parseAmount(amountField.text, root.currency) : ""

    // Keep the pickers valid as data loads or the type flips. Dropdown writes
    // its own `value` on selection, so it is driven imperatively from here.
    function syncPickers() {
        if (!root.db) return
        if (root.currency === "" || root.db.currencyOptions.indexOf(root.currency) < 0)
            root.currency = root.db.defaultCurrency
        currencyPicker.value = root.currency
        var ids = root.categoryOptions.map(function(o) { return o.value })
        if (ids.indexOf(root.categoryId) < 0) root.categoryId = ids.length > 0 ? ids[0] : ""
        categoryPicker.value = root.categoryId
    }
    onCategoryOptionsChanged: syncPickers()
    onTypeChanged: syncPickers()
    Connections {
        target: root.db
        function onChanged() { root.syncPickers() }
    }

    function resetFocus() {
        root.syncPickers()
        if (dateField.text === "") dateField.text = root.db.isoDate(new Date())
        amountField.forceActiveFocus()
        amountField.selectAll()
    }

    function setDayOffset(days) {
        var d = new Date()
        d.setDate(d.getDate() - days)
        dateField.text = root.db.isoDate(d)
    }

    function save() {
        if (!root.db) return
        var amount = root.db.parseAmount(amountField.text, root.currency)
        if (amount === "") {
            var dec = root.db.currencyDecimals(root.currency)
            if (root.toast) root.toast.show(dec === 0 ? "Enter a whole amount, e.g. 1500 (" + root.currency + " has no decimals)"
                : "Enter an amount, e.g. 12." + "50".substring(0, Math.min(2, dec)) + (dec > 2 ? " (up to " + dec + " decimals)" : ""))
            amountField.forceActiveFocus()
            return
        }
        var at = root.db.parseDate(dateField.text)
        if (at < 0) {
            if (root.toast) root.toast.show("Date must be YYYY-MM-DD")
            dateField.forceActiveFocus()
            return
        }
        var cat = root.categoryId === "" ? -1 : Number(root.categoryId)
        if (!root.db.addTransaction(root.type, amount, root.currency, cat, noteField.text, at)) return
        amountField.text = ""
        noteField.text = ""
        amountField.forceActiveFocus()
    }

    ColumnLayout {
        anchors.fill: parent
        spacing: Style.space(12)

        ButtonGroup {
            id: typePicker
            options: [
                { value: "expense", label: "Expense", icon: "" },
                { value: "income", label: "Income", icon: "" }
            ]
            value: root.type
            foreground: root.foreground
            onChanged: function(v) { root.type = v }
        }

        RowLayout {
            Layout.fillWidth: true
            spacing: Style.spacing.controlGap

            TextField {
                id: amountField
                Layout.fillWidth: true
                placeholderText: "0.00"
                foreground: root.foreground
                font.pixelSize: Style.font.display
                inputMethodHints: Qt.ImhFormattedNumbersOnly
                validator: RegularExpressionValidator { regularExpression: /[0-9 .,']{0,16}/ }
                onAccepted: root.save()
                // Tab opens the searchable currency picker (search focused);
                // Enter/Esc there continues to the note.
                Keys.onTabPressed: function(event) {
                    root._keyboardPick = true
                    currencyPicker.open()
                    event.accepted = true
                }
            }
            SearchableDropdown {
                id: currencyPicker
                showLabel: false
                implicitWidth: Style.space(170)
                placeholderText: "Code or name…"
                options: root.db ? root.db.currencyPickerOptions : []
                onChanged: function(v) { root.currency = v }
                onPopupOpenChanged: {
                    if (popupOpen || !root._keyboardPick) return
                    root._keyboardPick = false
                    Qt.callLater(function() { noteField.forceActiveFocus() })
                }
            }
        }

        Text {
            text: root.previewAmount !== ""
                ? (root.type === "expense" ? "−" : "+") + root.db.format(root.previewAmount, root.currency)
                : " "
            color: root.type === "expense" ? root.db.expenseColor : root.db.incomeColor
            font.family: Style.font.family
            font.pixelSize: Style.font.body
        }

        Dropdown {
            id: categoryPicker
            Layout.fillWidth: true
            label: "Category"
            options: root.categoryOptions
            onChanged: function(v) { root.categoryId = v }
        }

        TextField {
            id: noteField
            Layout.fillWidth: true
            placeholderText: "Note (optional)"
            foreground: root.foreground
            onAccepted: root.save()
            KeyNavigation.tab: dateField
        }

        RowLayout {
            Layout.fillWidth: true
            spacing: Style.spacing.controlGap

            TextField {
                id: dateField
                Layout.preferredWidth: Style.space(130)
                placeholderText: "YYYY-MM-DD"
                foreground: root.foreground
                onAccepted: root.save()
                KeyNavigation.tab: amountField
            }
            Button {
                text: "Today"
                bordered: true
                foreground: root.foreground
                onClicked: root.setDayOffset(0)
            }
            Button {
                text: "Yesterday"
                bordered: true
                foreground: root.foreground
                onClicked: root.setDayOffset(1)
            }
            Item { Layout.fillWidth: true }
            Button {
                text: root.type === "expense" ? "Add expense" : "Add income"
                iconText: ""
                bordered: true
                selected: true
                foreground: root.foreground
                onClicked: root.save()
            }
        }

        Text {
            Layout.fillWidth: true
            text: "Enter saves · Tab: amount → currency (type to search) → note → date · Ctrl+1–8 tabs · Esc closes"
            color: Qt.darker(root.foreground, 1.6)
            font.family: Style.font.family
            font.pixelSize: Style.font.caption
        }

        Item { Layout.fillHeight: true }
    }
}
