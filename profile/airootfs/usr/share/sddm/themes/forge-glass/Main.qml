/*
 * Forge Glass SDDM theme (Qt 6 greeter): the desktop's lock screen.
 *
 * The wallpaper, the big thin clock and one glass password pill, with small
 * shapes picked at random standing for what's typed. The user, the session,
 * the keyboard layout and the power buttons stay small and quiet. The session
 * picker matters: it's how people reach the Gamescope/Steam session.
 *
 * Light or dark and the accent follow the desktop's Forge theme:
 * forge-theme-sync writes them (accent=, dark=, background=) to
 * theme.conf.user.
 */
import QtQuick
import QtQuick.Controls.Basic
import QtQuick.Effects

Rectangle {
    id: root
    width: 1920
    height: 1080
    color: dark ? "#1A1C33" : "#738C91"

    // SDDM hands config values over as strings (or, in some versions, booleans).
    readonly property bool dark: String(config.dark) === "true"
    readonly property color accent: config.accent ? config.accent : "#F4B08F"
    // Text over the wallpaper too: a pale morning sky swallows white.
    readonly property color ink: dark ? "#F3F1F6" : "#14302F"
    readonly property color pane: dark ? "#1F223D" : "#F4F9F8"
    function alpha(c, a) { return Qt.rgba(c.r, c.g, c.b, a) }
    readonly property real u: Math.max(1, height / 1080)   // 1 unit = 1px at 1080p
    property date now: new Date()
    property bool checking: false
    property string problem: ""
    // One shape per character, picked at random: they say nothing about it.
    property var shapes: []

    Timer {
        interval: 1000; running: true; repeat: true
        onTriggered: root.now = new Date()
    }
    Timer { id: forget; interval: 3000; onTriggered: root.problem = "" }
    // Never stuck on "Checking" if the daemon says nothing.
    Timer { interval: 30000; running: root.checking; onTriggered: root.checking = false }

    Image {
        id: bg
        anchors.fill: parent
        source: config.background
        fillMode: Image.PreserveAspectCrop
        sourceSize.width: root.width
        sourceSize.height: root.height
    }

    component Words: Text {
        color: root.ink
        font.family: config.font
        style: Text.Raised
        styleColor: root.dark ? "#401A1F44" : "#40FFFFFF"
    }

    // A small quiet thing to click.
    component Quiet: Words {
        id: quiet
        signal clicked
        font.pixelSize: 14 * root.u
        opacity: area.containsMouse || activeFocus ? 1 : 0.82
        activeFocusOnTab: true
        Keys.onReturnPressed: clicked()
        Keys.onSpacePressed: clicked()
        scale: area.pressed ? 0.97 : 1
        Behavior on opacity { NumberAnimation { duration: 120 } }
        Behavior on scale { NumberAnimation { duration: 120 } }
        MouseArea {
            id: area
            anchors.fill: parent
            anchors.margins: -8 * root.u
            hoverEnabled: true
            onClicked: quiet.clicked()
        }
    }

    // --- Clock ---------------------------------------------------------
    // Where the desktop and lock screen put it: digits centred 229 px down.
    Words {
        anchors.horizontalCenter: parent.horizontalCenter
        y: Math.min(149 * u, root.height * 0.14) + 75 * u - height / 2
        text: Qt.formatTime(root.now, "hh:mm")
        font.weight: Font.Light
        font.pixelSize: 148 * u
        font.letterSpacing: -148 * u * 0.045
    }
    Words {
        anchors.horizontalCenter: parent.horizontalCenter
        y: Math.min(149 * u, root.height * 0.14) + 171 * u - height / 2
        text: Qt.formatDate(root.now, "dddd, d MMMM")
        font.weight: Font.Medium
        font.pixelSize: 21 * u
    }

    // --- Who -------------------------------------------------------------
    TextInput {
        id: userField
        anchors.horizontalCenter: parent.horizontalCenter
        y: pill.y - height - 16 * u
        text: userModel.lastUser
        color: root.ink
        font.family: config.font
        font.pixelSize: 16 * u
        font.weight: Font.Medium
        horizontalAlignment: TextInput.AlignHCenter
        selectionColor: root.accent
        activeFocusOnTab: true
        onAccepted: passwordField.forceActiveFocus()
        Words {
            anchors.centerIn: parent
            visible: userField.text.length === 0 && !userField.activeFocus
            text: "Username"
            font.pixelSize: 16 * u
            opacity: 0.6
        }
    }

    // --- The glass pill ------------------------------------------------
    Item {
        id: pill
        width: 300 * u
        height: 52 * u
        property real shake: 0
        x: Math.round((root.width - width) / 2) + shake
        y: Math.round(root.height * 0.64 - height / 2)

        ShaderEffectSource {
            id: behind
            sourceItem: bg
            sourceRect: Qt.rect(pill.x, pill.y, pill.width, pill.height)
            visible: false
        }
        Rectangle {
            id: pillMask
            anchors.fill: parent
            radius: height / 2
            visible: false
            layer.enabled: true
        }
        // Without a GPU this draws nothing, and the tint below carries it.
        MultiEffect {
            anchors.fill: parent
            source: behind
            blurEnabled: true
            autoPaddingEnabled: false
            blur: 1.0
            blurMax: 48
            saturation: 0.3
            maskEnabled: true
            maskSource: pillMask
        }
        Rectangle {
            anchors.fill: parent
            radius: height / 2
            color: root.alpha(root.pane, root.dark ? 0.38 : 0.55)
            border.color: passwordField.activeFocus ? root.alpha(root.accent, 0.7) : "#40FFFFFF"
            border.width: 1
        }

        TextInput {
            id: passwordField
            anchors.fill: parent
            // Typed into, never shown: the shapes stand for it.
            echoMode: TextInput.Password
            passwordMaskDelay: 0
            color: "transparent"
            selectionColor: "transparent"
            selectedTextColor: "transparent"
            cursorDelegate: Item {}
            readOnly: root.checking
            focus: true
            activeFocusOnTab: true
            onAccepted: root.doLogin()
            onTextChanged: {
                var s = root.shapes.slice(0, text.length)
                while (s.length < text.length)
                    s.push(Math.floor(Math.random() * 5))
                root.shapes = s
                if (text.length > 0)
                    root.problem = ""
            }
        }

        Text {
            anchors.centerIn: parent
            visible: root.shapes.length === 0
            text: "Password"
            color: root.alpha(root.ink, 0.6)
            font.family: config.font
            font.pixelSize: 15 * u
        }

        // Circle, rounded square, triangle, diamond, spark; the last 13.
        Canvas {
            id: marks
            anchors.fill: parent
            property var shapes: root.shapes
            onShapesChanged: requestPaint()
            onPaint: {
                var c = getContext("2d")
                c.reset()
                c.fillStyle = root.ink
                var shown = shapes.slice(-13), step = 20 * root.u, r = 6 * root.u
                var x = width / 2 - step * (shown.length - 1) / 2, y = height / 2
                for (var i = 0; i < shown.length; i++, x += step) {
                    c.beginPath()
                    if (shown[i] === 0) {
                        c.arc(x, y, r * 0.92, 0, 2 * Math.PI)
                    } else if (shown[i] === 1) {
                        c.roundedRect(x - r * 0.83, y - r * 0.83, r * 1.66, r * 1.66, r * 0.4, r * 0.4)
                    } else if (shown[i] === 2) {
                        c.moveTo(x, y - r); c.lineTo(x + r * 1.05, y + r * 0.82); c.lineTo(x - r * 1.05, y + r * 0.82)
                    } else if (shown[i] === 3) {
                        c.moveTo(x, y - r * 1.12); c.lineTo(x + r * 1.12, y); c.lineTo(x, y + r * 1.12); c.lineTo(x - r * 1.12, y)
                    } else {
                        var s = r * 1.3
                        c.moveTo(x, y - s)
                        c.quadraticCurveTo(x, y, x + s, y); c.quadraticCurveTo(x, y, x, y + s)
                        c.quadraticCurveTo(x, y, x - s, y); c.quadraticCurveTo(x, y, x, y - s)
                    }
                    c.closePath()
                    c.fill()
                }
            }
        }

        SequentialAnimation {
            id: shaking
            NumberAnimation { target: pill; property: "shake"; to: 11 * root.u; duration: 50 }
            NumberAnimation { target: pill; property: "shake"; to: -9 * root.u; duration: 80 }
            NumberAnimation { target: pill; property: "shake"; to: 6 * root.u; duration: 80 }
            NumberAnimation { target: pill; property: "shake"; to: -3 * root.u; duration: 80 }
            NumberAnimation { target: pill; property: "shake"; to: 0; duration: 80 }
        }
    }

    // One plain line.
    Rectangle {
        visible: !root.dark && line.text !== ""
        anchors.fill: line
        anchors.margins: -4 * u
        anchors.leftMargin: -14 * u
        anchors.rightMargin: -14 * u
        radius: height / 2
        color: root.alpha(root.pane, 0.6)
    }
    Words {
        id: line
        anchors.horizontalCenter: parent.horizontalCenter
        y: pill.y + pill.height + 18 * u
        font.pixelSize: 14 * u
        text: root.checking ? "Checking…"
            : root.problem !== "" ? root.problem
            : keyboard.capsLock ? "Caps Lock is on" : ""
    }

    // --- Session, keyboard and power -----------------------------------
    ComboBox {
        id: session
        anchors.left: parent.left
        anchors.bottom: parent.bottom
        anchors.margins: 22 * u
        width: 220 * u
        height: 34 * u
        model: sessionModel
        textRole: "name"
        currentIndex: sessionModel.lastIndex
        font.family: config.font
        font.pixelSize: 14 * u
        indicator: Item {}
        contentItem: Words {
            leftPadding: 10 * u
            text: session.displayText + "  ▾"
            font: session.font
            verticalAlignment: Text.AlignVCenter
            elide: Text.ElideRight
        }
        background: Rectangle {
            radius: height / 2
            // In the light theme the dark ink needs glass over the water.
            color: session.hovered || session.activeFocus || session.popup.visible ? root.alpha(root.pane, root.dark ? 0.35 : 0.75)
                : root.alpha(root.pane, root.dark ? 0 : 0.55)
            Behavior on color { ColorAnimation { duration: 120 } }
        }
    }

    Rectangle {
        visible: !root.dark
        anchors.fill: bottomRow
        anchors.margins: -10 * u
        anchors.leftMargin: -16 * u
        anchors.rightMargin: -16 * u
        radius: height / 2
        color: root.alpha(root.pane, 0.55)
    }

    Row {
        id: bottomRow
        anchors.right: parent.right
        anchors.bottom: parent.bottom
        anchors.margins: 30 * u
        spacing: 22 * u

        Quiet {
            readonly property var layouts: keyboard.layouts
            readonly property var layout: layouts && layouts.length > 0 ? layouts[keyboard.currentLayout] : null
            visible: layout !== null && layout !== undefined
            text: visible ? layout.shortName.toUpperCase() : ""
            onClicked: keyboard.currentLayout = (keyboard.currentLayout + 1) % layouts.length
        }
        Quiet { text: "Sleep"; visible: sddm.canSuspend; onClicked: sddm.suspend() }
        Quiet { text: "Restart"; visible: sddm.canReboot; onClicked: sddm.reboot() }
        Quiet { text: "Shut down"; visible: sddm.canPowerOff; onClicked: sddm.powerOff() }
    }

    function doLogin() {
        if (root.checking || passwordField.text.length === 0)
            return
        root.problem = ""
        root.checking = true
        sddm.login(userField.text, passwordField.text, session.currentIndex)
    }

    function fail(line) {
        root.checking = false
        root.problem = line
        passwordField.text = ""
        passwordField.forceActiveFocus()
        shaking.restart()
        forget.restart()
    }

    Connections {
        target: sddm
        ignoreUnknownSignals: true
        function onLoginFailed() {
            // Keep faillock's line if it was the one that just came.
            root.fail(root.problem.indexOf("Too many") === 0 ? root.problem : "Wrong password")
        }
        function onLoginSucceeded() { root.checking = false }
        // PAM's own messages (SDDM 0.19 on): faillock says how long.
        function onInformationMessage(message) {
            var m = /(\d+) minutes? left to unlock/.exec(message)
            if (m)
                root.problem = "Too many tries. Try again in " + m[1] + " min"
            else if (message.indexOf("account is locked") >= 0)
                root.problem = "Too many tries. Try again later"
        }
    }

    Component.onCompleted: {
        if (userField.text.length === 0)
            userField.forceActiveFocus()
        else
            passwordField.forceActiveFocus()
    }
}
