// ForgeDE's lock screen for KWin's screen locker. Plain QtQuick on purpose:
// no Plasma modules, so nothing can be missing when the screen has to unlock.
// kscreenlocker does the authentication (`authenticator`); leaving with
// Qt.quit() is what unlocks.
import QtQuick

Rectangle {
    id: root

    property bool locked: true
    property bool capsLockOn: false
    signal unlockRequested()

    property bool dark: true
    property color accent: "#7F8EF5"
    property string wallpaper: ""
    property string message: ""
    property bool submitted: false
    readonly property color ink: dark ? "#f4f5fa" : "#1f2140"

    color: dark ? "#10121f" : "#e9ebf6"

    // The user's theme and wallpaper, read at each lock.
    function read(path, then) {
        if (!path) {
            return;
        }
        const x = new XMLHttpRequest();
        x.onreadystatechange = function () {
            if (x.readyState === XMLHttpRequest.DONE && x.responseText) {
                then(x.responseText);
            }
        };
        x.open("GET", "file://" + encodeURI(path));
        x.send();
    }

    function submit() {
        if (field.text === "") {
            return;
        }
        root.message = "";
        authenticator.startAuthenticating();
        // Not asked for yet: it goes when PAM does ask.
        root.submitted = authenticator.promptForSecret === "";
        if (!root.submitted) {
            authenticator.respond(field.text);
        }
    }

    Component.onCompleted: {
        const settings = typeof config !== "undefined" ? config : null;
        read(settings ? settings.ThemeFile : "", function (text) {
            try {
                const t = JSON.parse(text);
                if (typeof t.dark === "boolean") {
                    root.dark = t.dark;
                }
                if (/^#[0-9a-fA-F]{6}$/.test(t.accent)) {
                    root.accent = t.accent;
                }
            } catch (e) {
                console.warn("theme.json: " + e);
            }
        });
        read(settings ? settings.WallpaperFile : "", function (text) {
            const path = text.trim();
            if (/\.(png|jpe?g|webp|bmp)$/i.test(path)) {
                root.wallpaper = "file://" + encodeURI(path);
            }
        });
        authenticator.startAuthenticating();
        field.forceActiveFocus();
    }

    Connections {
        target: authenticator
        function onSucceeded() {
            Qt.quit();
        }
        function onFailed(kind) {
            // Fingerprint and smartcard failures aren't about the password.
            if (kind !== 0) {
                return;
            }
            root.message = "Wrong password";
            root.submitted = false;
            field.text = "";
            again.restart();
        }
        function onPromptForSecretChanged() {
            // A password typed before PAM asked for it.
            if (root.submitted && authenticator.promptForSecret !== "") {
                root.submitted = false;
                authenticator.respond(field.text);
            }
        }
        function onErrorMessageChanged() {
            if (authenticator.errorMessage !== "") {
                root.message = authenticator.errorMessage;
            }
        }
    }

    Timer {
        id: again
        interval: 1500
        onTriggered: authenticator.startAuthenticating()
    }

    Image {
        anchors.fill: parent
        source: root.wallpaper
        fillMode: Image.PreserveAspectCrop
        sourceSize.width: root.width
    }
    Rectangle {
        anchors.fill: parent
        color: root.dark ? "#000000" : "#ffffff"
        opacity: root.wallpaper === "" ? 0 : 0.35
    }

    Column {
        anchors.centerIn: parent
        spacing: 14

        Text {
            id: clock
            anchors.horizontalCenter: parent.horizontalCenter
            color: root.ink
            font.pixelSize: 96
            font.weight: Font.Light
        }
        Text {
            id: date
            anchors.horizontalCenter: parent.horizontalCenter
            color: root.ink
            opacity: 0.75
            font.pixelSize: 20
        }
        Item {
            width: 1
            height: 24
        }
        Rectangle {
            anchors.horizontalCenter: parent.horizontalCenter
            width: 340
            height: 132
            radius: 22
            color: root.dark ? "#cc151728" : "#d9fafaff"

            Text {
                anchors.horizontalCenter: parent.horizontalCenter
                y: 22
                color: root.ink
                font.pixelSize: 17
                text: typeof kscreenlocker_userName !== "undefined" ? kscreenlocker_userName : ""
            }
            Rectangle {
                x: 24
                y: 60
                width: parent.width - 48
                height: 44
                radius: 14
                color: root.dark ? "#0d0f1a" : "#ffffff"
                border.width: 2
                border.color: root.message === "" ? root.accent : "#f27380"

                TextInput {
                    id: field
                    anchors.fill: parent
                    anchors.margins: 12
                    color: root.ink
                    echoMode: TextInput.Password
                    horizontalAlignment: TextInput.AlignHCenter
                    verticalAlignment: TextInput.AlignVCenter
                    font.pixelSize: 15
                    focus: true
                    clip: true
                    onAccepted: root.submit()
                    // The worker isn't ready as early as the screen is: ask
                    // again while typing (ignored once it's authenticating).
                    onTextChanged: if (text !== "") {
                        authenticator.startAuthenticating();
                    }
                    Keys.onEscapePressed: field.text = ""
                }
                Text {
                    anchors.centerIn: parent
                    visible: field.text === ""
                    color: root.ink
                    opacity: 0.55
                    font.pixelSize: 15
                    text: root.message !== "" ? root.message : "Password"
                }
            }
        }
    }

    Timer {
        interval: 1000
        repeat: true
        running: true
        triggeredOnStart: true
        onTriggered: {
            const now = new Date();
            clock.text = Qt.formatTime(now, "HH:mm");
            date.text = Qt.formatDate(now, "dddd, d MMMM");
        }
    }
}
