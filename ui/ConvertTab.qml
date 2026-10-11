import QtQuick
import QtQuick.Layouts
import qs.Commons
import qs.Ui

// Quick currency converter at the newest saved rates. Nothing is recorded.
// Keys: type the amount · Tab opens the "From" search, then "To" · Enter in a
// search takes the top match · Ctrl+S (or the ⇄ button) swaps.
Item {
    id: root

    property QtObject db: null
    property color foreground: Color.foreground

    property string fromCurrency: ""
    property string toCurrency: ""
    property int _keyboardStep: 0          // 1 = From search open via Tab, 2 = To

    readonly property string amount: root.db ? root.db.parseAmount(amountField.text, root.fromCurrency) : ""
    // Number in `to` units, or null without a rate.
    readonly property var result: root.db && root.amount !== "" && root.db.hasRates
        ? root.db.convertLatest(root.amount, root.fromCurrency, root.toCurrency) : null
    // Units of `to` per 1 `from`, from the same snapshot (-1 when unknown).
    readonly property real rate: root.db && root.db.hasRates
        ? root.db.rateLatest(root.fromCurrency, root.toCurrency) : -1

    function formatRate(r) {
        if (!(r > 0)) return "?"
        if (r >= 100) return r.toFixed(2)
        if (r >= 1) return r.toFixed(4)
        return r.toPrecision(4)
    }

    // Defaults: last used currency → main currency (or USD/EUR when equal).
    function ensureDefaults() {
        if (!root.db) return
        if (root.fromCurrency === "") root.fromCurrency = root.db.defaultCurrency
        if (root.toCurrency === "") {
            var main = root.db.mainCurrency
            root.toCurrency = main !== root.fromCurrency ? main : (root.fromCurrency === "USD" ? "EUR" : "USD")
        }
        fromPicker.value = root.fromCurrency
        toPicker.value = root.toCurrency
    }

    function swap() {
        var f = root.fromCurrency
        root.fromCurrency = root.toCurrency
        root.toCurrency = f
        fromPicker.value = root.fromCurrency
        toPicker.value = root.toCurrency
    }

    function resetFocus() {
        root.ensureDefaults()
        amountField.forceActiveFocus()
        amountField.selectAll()
    }

    Connections {
        target: root.db
        function onChanged() { root.ensureDefaults() }
    }
    Component.onCompleted: ensureDefaults()

    ColumnLayout {
        anchors.fill: parent
        spacing: Style.space(12)

        TextField {
            id: amountField
            Layout.fillWidth: true
            text: "100"
            placeholderText: "Amount"
            foreground: root.foreground
            font.pixelSize: Style.font.display
            inputMethodHints: Qt.ImhFormattedNumbersOnly
            validator: RegularExpressionValidator { regularExpression: /[0-9 .,']{0,16}/ }
            Keys.onTabPressed: function(event) {
                root._keyboardStep = 1
                fromPicker.open()
                event.accepted = true
            }
            Keys.onPressed: function(event) {
                if (event.key === Qt.Key_S && (event.modifiers & Qt.ControlModifier)) {
                    root.swap()
                    event.accepted = true
                }
            }
        }

        RowLayout {
            Layout.fillWidth: true
            spacing: Style.spacing.controlGap

            SearchableDropdown {
                id: fromPicker
                Layout.fillWidth: true
                label: "From"
                placeholderText: "Code or name…"
                options: root.db ? root.db.mainCurrencyOptions : []
                onChanged: function(v) { root.fromCurrency = v }
                onPopupOpenChanged: {
                    if (popupOpen || root._keyboardStep !== 1) return
                    root._keyboardStep = 2
                    Qt.callLater(function() { toPicker.open() })
                }
            }
            Button {
                Layout.alignment: Qt.AlignBottom
                iconText: ""
                tooltipText: "Swap (Ctrl+S)"
                bordered: true
                foreground: root.foreground
                onClicked: root.swap()
            }
            SearchableDropdown {
                id: toPicker
                Layout.fillWidth: true
                label: "To"
                placeholderText: "Code or name…"
                options: root.db ? root.db.mainCurrencyOptions : []
                onChanged: function(v) { root.toCurrency = v }
                onPopupOpenChanged: {
                    if (popupOpen || root._keyboardStep !== 2) return
                    root._keyboardStep = 0
                    Qt.callLater(function() { amountField.forceActiveFocus() })
                }
            }
        }

        // Result card
        Rectangle {
            Layout.fillWidth: true
            implicitHeight: resultColumn.implicitHeight + Style.space(24)
            radius: Style.cornerRadius
            color: Qt.rgba(root.foreground.r, root.foreground.g, root.foreground.b, 0.05)
            border.width: 1
            border.color: Qt.rgba(root.foreground.r, root.foreground.g, root.foreground.b, 0.10)

            ColumnLayout {
                id: resultColumn
                anchors.fill: parent
                anchors.margins: Style.space(12)
                spacing: Style.space(4)

                Text {
                    Layout.fillWidth: true
                    text: root.amount !== "" && root.db ? root.db.format(root.amount, root.fromCurrency) + " =" : " "
                    color: Qt.darker(root.foreground, 1.4)
                    font.family: Style.font.family
                    font.pixelSize: Style.font.subtitle
                }
                Text {
                    Layout.fillWidth: true
                    text: {
                        if (!root.db) return ""
                        if (!root.db.hasRates) return "No exchange rates yet"
                        if (root.amount === "") return "Enter an amount"
                        if (root.result === null) return "No rate for " + root.fromCurrency + " → " + root.toCurrency
                        return root.db.format(root.result, root.toCurrency)
                    }
                    color: root.foreground
                    font.family: Style.font.family
                    font.pixelSize: Style.font.displayLarge
                    font.bold: true
                    fontSizeMode: Text.HorizontalFit
                    minimumPixelSize: Style.font.title
                }
                Text {
                    Layout.fillWidth: true
                    visible: root.db !== null && root.db.hasRates && root.rate > 0
                    text: "1 " + root.fromCurrency + " = " + root.formatRate(root.rate) + " " + root.toCurrency
                        + "   ·   1 " + root.toCurrency + " = " + root.formatRate(1 / root.rate) + " " + root.fromCurrency
                    color: Qt.darker(root.foreground, 1.5)
                    font.family: Style.font.family
                    font.pixelSize: Style.font.caption
                    elide: Text.ElideRight
                }
            }
        }

        RowLayout {
            Layout.fillWidth: true
            spacing: Style.spacing.controlGap
            Text {
                Layout.fillWidth: true
                wrapMode: Text.WordWrap
                text: {
                    if (!root.db) return ""
                    if (root.db.ratesBusy) return "Downloading rates…"
                    if (root.db.ratesError !== "") return root.db.ratesError
                    if (!root.db.hasRates)
                        return root.db.ratesAuto ? "Rates haven't been downloaded yet." : "Rate downloads are off (Settings)."
                    return "Rates from " + root.db.ratesDate + " · reference mid-market rates; banks and cards add their own margin."
                }
                color: root.db && root.db.ratesError !== "" ? root.db.expenseColor : Qt.darker(root.foreground, 1.5)
                font.family: Style.font.family
                font.pixelSize: Style.font.caption
            }
            Button {
                text: "Update now"
                iconText: ""
                bordered: true
                foreground: root.foreground
                onClicked: if (root.db) root.db.updateRatesNow()
            }
        }

        Text {
            Layout.fillWidth: true
            text: "Tab: amount → From → To (type to search, Enter picks) · Ctrl+S swaps · nothing is saved"
            color: Qt.darker(root.foreground, 1.6)
            font.family: Style.font.family
            font.pixelSize: Style.font.caption
            elide: Text.ElideRight
        }

        Item { Layout.fillHeight: true }
    }
}
