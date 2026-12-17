import qs.services
import qs.modules.common
import qs.modules.common.functions
import qs.modules.common.widgets
import QtQml
import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
import Quickshell
import Quickshell.Io

Item {
    id: root
    signal closeRequested()

    property bool selectorOpen: false
    property var unlockedIds: ({})

    property bool passwordPromptVisible: false
    property string passwordProfileId: ""
    property string passwordAction: ""
    property bool passwordError: false
    property bool passwordBusy: false

    property bool setPasswordPromptVisible: false
    property string setPasswordProfileId: ""
    property bool setPasswordError: false
    property bool setPasswordBusy: false

    readonly property bool dialogOpen: root.passwordPromptVisible || root.setPasswordPromptVisible

    // Closing the selector should not throw away the current draft either.
    onCloseRequested: {
        if (root.passwordPromptVisible) {
            root.cancelPasswordPrompt();
            return;
        }
        if (root.setPasswordPromptVisible) {
            root.cancelSetPasswordPrompt();
            return;
        }
        if (root.dirty && !root.busy) root.saveDraft();
    }

    onSelectorOpenChanged: {
        if (root.selectorOpen) root.prepareForOpen();
        else root.lockSensitiveState();
    }

    focus: true
    Keys.onPressed: event => {
        if (event.key === Qt.Key_Escape) {
            root.handleEscape();
            event.accepted = true;
        }
    }

    property string selectedId: ""
    property var draft: null
    property bool dirty: false
    property bool busy: false
    property bool deleteArmed: false

    function handleEscape() {
        if (root.passwordPromptVisible) {
            root.cancelPasswordPrompt();
        } else if (root.setPasswordPromptVisible) {
            root.cancelSetPasswordPrompt();
        } else {
            root.closeRequested();
        }
    }

    function profileLocked(profile) {
        return profile?.hasPassword === true;
    }

    function isProfileAccessible(profile) {
        if (!profile) return false;
        return !root.profileLocked(profile) || root.unlockedIds[profile.id] === true;
    }

    function isPrivacyMasked(profile) {
        if (!profile || profile.privacy !== true) return false;
        if (profile.hasPassword === true && root.unlockedIds[profile.id] === true) return false;
        return true;
    }

    function profileDisplayName(profile) {
        if (!profile) return "";
        if (root.isPrivacyMasked(profile) && profile.privacyHideName === true) return "----";
        return profile.name ?? "";
    }

    function passwordTargetName() {
        const profile = ProfileManager.profileById(root.passwordProfileId);
        return profile ? root.profileDisplayName(profile) : "";
    }

    function lockSensitiveState() {
        root.unlockedIds = ({});
        root.cancelPasswordPrompt();
        root.cancelSetPasswordPrompt();
        root.deleteArmed = false;
    }

    function prepareForOpen() {
        root.unlockedIds = ({});
        root.cancelPasswordPrompt();
        root.cancelSetPasswordPrompt();
        const current = ProfileManager.profileById(root.selectedId);
        if (!root.isProfileAccessible(current)) {
            root.selectedId = "";
            root.draft = null;
            root.dirty = false;
            root.deleteArmed = false;
        }
        root.ensureInitialSelection();
    }

    function ensureInitialSelection() {
        if (ProfileManager.profileList.length === 0) return;
        if (root.selectedId.length > 0 && ProfileManager.profileById(root.selectedId)) return;
        const active = ProfileManager.profileById(ProfileManager.activeId);
        if (active && root.isProfileAccessible(active)) {
            root.selectProfile(active.id);
            return;
        }
        const firstAccessible = ProfileManager.profileList.find(profile => root.isProfileAccessible(profile));
        if (firstAccessible) {
            root.selectProfile(firstAccessible.id);
            return;
        }
        root.selectedId = "";
        root.draft = null;
        root.dirty = false;
    }

    function cloneProfile(profile) {
        return JSON.parse(JSON.stringify(profile));
    }

    function loadProfile(profileId) {
        const profile = ProfileManager.profileById(profileId);
        if (!profile) return;
        root.selectedId = profileId;
        root.draft = root.cloneProfile(profile);
        root.dirty = false;
        root.deleteArmed = false;
    }

    function requestProfileAccess(profileId, action) {
        const profile = ProfileManager.profileById(profileId);
        if (!profile) return;
        if (!root.isProfileAccessible(profile)) {
            root.openPasswordPrompt(profileId, action);
            return;
        }
        if (action === "apply") {
            if (!root.draft || root.draft.id !== profileId) root.loadProfile(profileId);
            root.applyDraftAuthorized();
        } else {
            root.selectProfile(profileId);
        }
    }

    function openPasswordPrompt(profileId, action) {
        root.passwordProfileId = profileId;
        root.passwordAction = action;
        root.passwordError = false;
        root.passwordBusy = false;
        passwordField.text = "";
        root.passwordPromptVisible = true;
        Qt.callLater(() => passwordField.forceActiveFocus());
    }

    function cancelPasswordPrompt() {
        root.passwordPromptVisible = false;
        root.passwordProfileId = "";
        root.passwordAction = "";
        root.passwordError = false;
        root.passwordBusy = false;
        passwordField.text = "";
    }

    function submitPassword() {
        if (root.passwordBusy || !root.passwordPromptVisible) return;
        if (root.passwordProfileId.length === 0) return;
        const password = passwordField.text;
        if (password.length === 0) {
            root.passwordError = true;
            return;
        }
        root.passwordBusy = true;
        root.passwordError = false;
        const profileId = root.passwordProfileId;
        const action = root.passwordAction;
        ProfileManager.verifyPassword(profileId, password, (valid, exitCode) => {
            root.passwordBusy = false;
            if (!valid) {
                root.passwordError = true;
                passwordField.selectAll();
                passwordField.forceActiveFocus();
                return;
            }
            root.unlockedIds = Object.assign({}, root.unlockedIds, { [profileId]: true });
            root.cancelPasswordPrompt();
            if (action === "apply") {
                if (!root.draft || root.draft.id !== profileId) {
                    root.loadProfile(profileId);
                }
                root.applyDraftAuthorized();
            } else {
                root.selectProfile(profileId);
            }
        });
    }

    function openSetPasswordDialog() {
        if (!root.draft) return;
        root.setPasswordProfileId = root.draft.id;
        root.setPasswordError = false;
        root.setPasswordBusy = false;
        setPasswordField.text = "";
        setPasswordConfirmField.text = "";
        root.setPasswordPromptVisible = true;
        Qt.callLater(() => setPasswordField.forceActiveFocus());
    }

    function cancelSetPasswordPrompt() {
        root.setPasswordPromptVisible = false;
        root.setPasswordProfileId = "";
        root.setPasswordError = false;
        root.setPasswordBusy = false;
        setPasswordField.text = "";
        setPasswordConfirmField.text = "";
    }

    function submitSetPassword() {
        if (root.setPasswordBusy || !root.setPasswordPromptVisible) return;
        if (root.setPasswordProfileId.length === 0) return;
        const password = setPasswordField.text;
        if (password.length === 0 || password !== setPasswordConfirmField.text) {
            root.setPasswordError = true;
            return;
        }
        root.setPasswordBusy = true;
        root.setPasswordError = false;
        const profileId = root.setPasswordProfileId;
        ProfileManager.setProfilePassword(profileId, password, (updated, exitCode) => {
            root.setPasswordBusy = false;
            if (exitCode !== 0 || !updated || updated.error) {
                root.setPasswordError = true;
                return;
            }
            root.unlockedIds = Object.assign({}, root.unlockedIds, { [profileId]: true });
            if (root.draft && root.draft.id === profileId) {
                root.draft = Object.assign({}, root.draft, { hasPassword: updated.hasPassword === true });
            }
            root.cancelSetPasswordPrompt();
        });
    }

    function clearProfilePassword() {
        if (!root.draft || !root.draft.hasPassword) return;
        const profileId = root.draft.id;
        root.busy = true;
        ProfileManager.clearProfilePassword(profileId, (updated, exitCode) => {
            root.busy = false;
            if (exitCode === 0 && updated && !updated.error) {
                if (root.draft && root.draft.id === profileId) {
                    root.draft = Object.assign({}, root.draft, { hasPassword: false });
                }
                root.unlockedIds = Object.assign({}, root.unlockedIds, { [profileId]: true });
            }
        });
    }

    function selectProfile(profileId) {
        // Selecting another mode must not silently discard the edits made to
        // the previous one. Persist the draft first, then load the target.
        if (root.dirty && root.draft && root.draft.id !== profileId && !root.busy) {
            const targetId = profileId;
            const draft = root.cloneProfile(root.draft);
            root.busy = true;
            ProfileManager.updateProfile(draft.id, draft, (updated, exitCode) => {
                root.busy = false;
                if (exitCode === 0 && updated && !updated.error) {
                    root.replaceDraft(updated);
                }
                root.loadProfile(targetId);
            });
            return;
        }
        root.loadProfile(profileId);
    }

    function replaceDraft(profile) {
        if (!profile) return;
        root.selectedId = profile.id;
        root.draft = profile;
        root.dirty = false;
    }

    function updateDraft(patch) {
        if (!root.draft) return;
        root.draft = Object.assign({}, root.draft, patch);
        root.dirty = true;
    }

    function draftTab(key) {
        return root.draft?.tabs?.[key] !== false;
    }

    function setDraftTab(key, value) {
        const tabs = Object.assign({}, root.draft?.tabs ?? {}, { [key]: value });
        root.updateDraft({ tabs: tabs });
    }

    function draftTargets() {
        const targets = root.draft?.isolatedTargets;
        return Array.isArray(targets) ? targets.slice() : [];
    }

    function draftIsolateAll() {
        return root.draft?.isolateAll !== false;
    }

    function hasIsolatedTarget(target) {
        return root.draftTargets().includes(target);
    }

    function browserIsolated(browserId) {
        const targets = root.draftTargets();
        return targets.includes("browsers") || targets.includes("browser:" + browserId);
    }

    function allBrowsersIsolated() {
        const browsers = ProfileManager.availableApps?.browsers ?? [];
        if (browsers.length === 0) return root.hasIsolatedTarget("browsers");
        return browsers.every(browser => root.browserIsolated(browser.id));
    }

    function toggleIsolatedTarget(target) {
        const targets = root.draftTargets();
        const index = targets.indexOf(target);
        if (index >= 0) targets.splice(index, 1);
        else targets.push(target);
        root.updateDraft({ isolatedTargets: targets });
    }

    function toggleAllBrowsers() {
        const browsers = ProfileManager.availableApps?.browsers ?? [];
        const allSelected = root.allBrowsersIsolated();
        let targets = root.draftTargets().filter(target => target !== "browsers" && !target.startsWith("browser:"));
        if (!allSelected) {
            if (browsers.length > 0) {
                for (const browser of browsers) targets.push("browser:" + browser.id);
            } else {
                targets.push("browsers");
            }
        }
        root.updateDraft({ isolatedTargets: targets });
    }

    function toggleBrowserIsolation(browserId) {
        const browsers = ProfileManager.availableApps?.browsers ?? [];
        let targets = root.draftTargets();
        if (targets.includes("browsers")) {
            targets = targets.filter(target => target !== "browsers");
            for (const browser of browsers) {
                const key = "browser:" + browser.id;
                if (browser.id !== browserId && !targets.includes(key)) targets.push(key);
            }
        } else {
            const key = "browser:" + browserId;
            const index = targets.indexOf(key);
            if (index >= 0) targets.splice(index, 1);
            else targets.push(key);
        }
        root.updateDraft({ isolatedTargets: targets });
    }

    function saveDraft(callback) {
        if (!root.draft) return;
        root.busy = true;
        ProfileManager.updateProfile(root.draft.id, root.draft, (updated, exitCode) => {
            root.busy = false;
            if (exitCode === 0 && updated && !updated.error) {
                root.draft = updated;
                root.dirty = false;
                if (callback) callback();
            }
        });
    }

    function applyDraft() {
        if (!root.draft) return;
        if (!root.isProfileAccessible(root.draft)) {
            root.openPasswordPrompt(root.draft.id, "apply");
            return;
        }
        root.applyDraftAuthorized();
    }

    function applyDraftAuthorized() {
        if (!root.draft) return;
        root.saveDraft(() => {
            root.busy = true;
            ProfileManager.applyProfile(root.draft.id, (text, exitCode) => {
                root.busy = false;
                if (exitCode === 0) root.closeRequested();
            });
        });
    }

    function createMode() {
        root.busy = true;
        ProfileManager.createProfile("New mode", (profile, exitCode) => {
            root.busy = false;
            if (exitCode === 0 && profile && !profile.error) {
                root.selectedId = profile.id;
                root.draft = profile;
                root.dirty = false;
                ProfileManager.reload();
            }
        });
    }

    function deleteMode() {
        if (!root.draft) return;
        if (ProfileManager.profileList.length <= 1) return;
        if (!root.deleteArmed) {
            root.deleteArmed = true;
            deleteResetTimer.restart();
            return;
        }
        root.busy = true;
        ProfileManager.deleteProfile(root.draft.id, (remaining, exitCode) => {
            root.busy = false;
            root.deleteArmed = false;
            if (exitCode === 0 && remaining && !remaining.error) {
                root.selectedId = remaining.id;
                root.draft = remaining;
                root.dirty = false;
                ProfileManager.reload();
            }
        });
    }

    function shellQuotedPath(value) {
        const text = String(value ?? "").trim();
        return text.length > 0 ? `'${StringUtils.shellSingleQuoteEscape(text)}'` : '"$HOME"';
    }

    function pickerCommand(folder, title) {
        return ["bash", "-c",
            `mkdir -p ${root.shellQuotedPath(folder)}; `
            + `kdialog --title ${root.shellQuotedPath(title)} `
            + `--getopenfilename ${root.shellQuotedPath(folder)} `
            + `"Images (*.png *.jpg *.jpeg *.webp *.gif *.avif *.bmp)"`
        ];
    }

    function browseImage() {
        pickImageProcess.command = root.pickerCommand(root.draft?.wallpaperFolder, "Select wallpaper");
        pickImageProcess.running = true;
    }

    function browseVesktopImage() {
        pickVesktopImageProcess.command = root.pickerCommand(root.draft?.vesktopFolder, "Select Vesktop background");
        pickVesktopImageProcess.running = true;
    }

    function setVesktopBackground(path) {
        if (!root.draft || path.length === 0) return;
        root.busy = true;
        ProfileManager.setVesktopBackground(root.draft.id, path, (updated, exitCode) => {
            root.busy = false;
            if (exitCode === 0 && updated && !updated.error) {
                root.draft = Object.assign({}, root.draft, {
                    vesktopBackground: updated.vesktopBackground,
                    vesktopBackgroundEnabled: updated.vesktopBackgroundEnabled,
                });
            }
        });
    }

    function clearVesktopBackground() {
        if (!root.draft) return;
        root.busy = true;
        ProfileManager.clearVesktopBackground(root.draft.id, (updated, exitCode) => {
            root.busy = false;
            if (exitCode === 0 && updated && !updated.error) {
                root.draft = Object.assign({}, root.draft, {
                    vesktopBackground: updated.vesktopBackground,
                    vesktopBackgroundEnabled: updated.vesktopBackgroundEnabled,
                });
            }
        });
    }

    function browseSpotifastImage() {
        pickSpotifastImageProcess.command = root.pickerCommand(root.draft?.spotifastFolder, "Select Spotifast background");
        pickSpotifastImageProcess.running = true;
    }

    function setSpotifastBackground(path) {
        if (!root.draft || path.length === 0) return;
        root.busy = true;
        ProfileManager.setSpotifastBackground(root.draft.id, path, (updated, exitCode) => {
            root.busy = false;
            if (exitCode === 0 && updated && !updated.error) {
                root.draft = Object.assign({}, root.draft, {
                    spotifastBackground: updated.spotifastBackground,
                    spotifastBackgroundEnabled: updated.spotifastBackgroundEnabled,
                });
            }
        });
    }

    function clearSpotifastBackground() {
        if (!root.draft) return;
        root.busy = true;
        ProfileManager.clearSpotifastBackground(root.draft.id, (updated, exitCode) => {
            root.busy = false;
            if (exitCode === 0 && updated && !updated.error) {
                root.draft = Object.assign({}, root.draft, {
                    spotifastBackground: updated.spotifastBackground,
                    spotifastBackgroundEnabled: updated.spotifastBackgroundEnabled,
                });
            }
        });
    }

    function browseNotificationImage() {
        pickNotificationImageProcess.command = root.pickerCommand(root.draft?.notificationsFolder, "Select notification art");
        pickNotificationImageProcess.running = true;
    }

    function setNotificationImage(path) {
        if (!root.draft || path.length === 0) return;
        root.busy = true;
        ProfileManager.setNotificationImage(root.draft.id, path, (updated, exitCode) => {
            root.busy = false;
            if (exitCode === 0 && updated && !updated.error) {
                root.draft = Object.assign({}, root.draft, {
                    notificationImage: updated.notificationImage,
                    notificationImageEnabled: updated.notificationImageEnabled,
                });
            }
        });
    }

    function clearNotificationImage() {
        if (!root.draft) return;
        root.busy = true;
        ProfileManager.clearNotificationImage(root.draft.id, (updated, exitCode) => {
            root.busy = false;
            if (exitCode === 0 && updated && !updated.error) {
                root.draft = Object.assign({}, root.draft, {
                    notificationImage: updated.notificationImage,
                    notificationImageEnabled: updated.notificationImageEnabled,
                });
            }
        });
    }

    Connections {
        target: ProfileManager
        function onProfileListChanged() {
            if (!root.selectorOpen) return;
            if (ProfileManager.profileList.length === 0) return;
            if (root.selectedId.length === 0 || !ProfileManager.profileById(root.selectedId)) {
                root.ensureInitialSelection();
                return;
            }
            if (!root.dirty) {
                const profile = ProfileManager.profileById(root.selectedId);
                if (profile && root.isProfileAccessible(profile)) {
                    root.draft = root.cloneProfile(profile);
                }
            }
        }
    }

    Component.onCompleted: {
        if (root.selectorOpen) root.prepareForOpen();
    }

    Timer {
        id: deleteResetTimer
        interval: 3500
        onTriggered: root.deleteArmed = false
    }

    Process {
        id: pickImageProcess
        running: false
        command: ["bash", "-c", `kdialog --getopenfilename "$HOME" "Images (*.png *.jpg *.jpeg *.webp *.gif *.avif *.bmp)"`]
        stdout: StdioCollector {
            onStreamFinished: {
                const path = text.trim();
                if (path.length > 0) root.updateDraft({ wallpaper: path });
            }
        }
    }

    Process {
        id: pickVesktopImageProcess
        running: false
        command: ["bash", "-c", `kdialog --getopenfilename "$HOME" "Images (*.png *.jpg *.jpeg *.webp *.gif *.avif *.bmp)"`]
        stdout: StdioCollector {
            onStreamFinished: {
                const path = text.trim();
                if (path.length > 0) root.setVesktopBackground(path);
            }
        }
    }

    Process {
        id: pickSpotifastImageProcess
        running: false
        command: ["bash", "-c", `kdialog --getopenfilename "$HOME" "Images (*.png *.jpg *.jpeg *.webp *.gif *.avif *.bmp)"`]
        stdout: StdioCollector {
            onStreamFinished: {
                const path = text.trim();
                if (path.length > 0) root.setSpotifastBackground(path);
            }
        }
    }

    Process {
        id: pickNotificationImageProcess
        running: false
        command: ["bash", "-c", `kdialog --getopenfilename "$HOME" "Images (*.png *.jpg *.jpeg *.webp *.gif *.avif *.bmp)"`]
        stdout: StdioCollector {
            onStreamFinished: {
                const path = text.trim();
                if (path.length > 0) root.setNotificationImage(path);
            }
        }
    }

    Rectangle {
        anchors.fill: parent
        color: "#00000077"
        z: -2
    }

    MouseArea {
        anchors.fill: parent
        acceptedButtons: Qt.LeftButton
        z: -1
        onClicked: root.closeRequested()
    }

    Rectangle {
        id: panel
        anchors.centerIn: parent
        z: 1
        implicitWidth: Math.min(parent.width - 80, 1240)
        implicitHeight: Math.min(parent.height - 40, 1000)
        radius: Appearance.rounding.screenRounding - Appearance.sizes.hyprlandGapsOut + 1
        color: Appearance.colors.colLayer0
        border.width: 1
        border.color: Appearance.colors.colLayer0Border

        Keys.onPressed: event => {
            if (event.key === Qt.Key_Escape) {
                root.handleEscape();
                event.accepted = true;
            }
        }

        StyledRectangularShadow {
            target: panel
            z: -1
        }

        MouseArea {
            anchors.fill: parent
            acceptedButtons: Qt.LeftButton
            z: 0
            onClicked: {}
        }

        ColumnLayout {
            anchors {
                fill: parent
                margins: 20
            }
            z: 10
            spacing: 14

            RowLayout {
                Layout.fillWidth: true
                spacing: 10

                MaterialSymbol {
                    text: "palette"
                    iconSize: Appearance.font.pixelSize.huge
                    color: Appearance.colors.colPrimary
                }

                ColumnLayout {
                    Layout.fillWidth: true
                    spacing: 0

                    StyledText {
                        text: Translation.tr("Desktop modes")
                        color: Appearance.colors.colOnSurface
                        font {
                            weight: Font.Medium
                            pixelSize: Appearance.font.pixelSize.larger
                        }
                    }
                    StyledText {
                        text: Translation.tr("Choose a profile or create your own desktop setup")
                        color: Appearance.colors.colSubtext
                        font.pixelSize: Appearance.font.pixelSize.small
                    }
                }

                Item {
                    Layout.fillWidth: true
                }

                IconToolbarButton {
                    Layout.alignment: Qt.AlignRight | Qt.AlignVCenter
                    implicitHeight: 36
                    text: "close"
                    onClicked: root.closeRequested()
                }
            }

            RowLayout {
                Layout.fillWidth: true
                Layout.fillHeight: true
                spacing: 16

                ColumnLayout {
                    Layout.preferredWidth: 360
                    Layout.fillHeight: true
                    spacing: 8

                    RippleButton {
                        Layout.fillWidth: true
                        implicitHeight: 38
                        buttonRadius: Appearance.rounding.small
                        colBackground: Appearance.colors.colPrimaryContainer
                        onClicked: root.createMode()

                        contentItem: RowLayout {
                            anchors.centerIn: parent
                            spacing: 6

                            MaterialSymbol {
                                text: "add"
                                iconSize: Appearance.font.pixelSize.normal
                                color: Appearance.colors.colOnPrimaryContainer
                            }
                            StyledText {
                                text: Translation.tr("New mode")
                                color: Appearance.colors.colOnPrimaryContainer
                                font.pixelSize: Appearance.font.pixelSize.small
                            }
                        }
                    }

                    StyledListView {
                        id: profileList
                        Layout.fillWidth: true
                        Layout.fillHeight: true
                        spacing: 6
                        model: ProfileManager.profileList

                        delegate: RippleButton {
                            id: profileCard
                            required property var modelData

                            width: profileList.width
                            implicitHeight: 88
                            buttonRadius: Appearance.rounding.small
                            toggled: root.selectedId === profileCard.modelData.id
                            colBackground: Appearance.colors.colLayer1
                            colBackgroundToggled: Appearance.colors.colSecondaryContainer
                            onClicked: root.requestProfileAccess(profileCard.modelData.id, "select")

                            contentItem: RowLayout {
                                anchors {
                                    fill: parent
                                    margins: 8
                                }
                                spacing: 10

                                ModePreview {
                                    width: 118
                                    height: 68
                                    radius: Appearance.rounding.small
                                    compact: true
                                    profile: profileCard.modelData
                                    privacyMasked: root.isPrivacyMasked(profileCard.modelData)
                                }

                                ColumnLayout {
                                    Layout.fillWidth: true
                                    spacing: 2

                                    RowLayout {
                                        Layout.fillWidth: true

                                        StyledText {
                                            Layout.fillWidth: true
                                            text: root.profileDisplayName(profileCard.modelData)
                                            color: root.selectedId === profileCard.modelData.id
                                                ? Appearance.colors.colOnSecondaryContainer
                                                : Appearance.colors.colOnSurface
                                            font {
                                                weight: Font.Medium
                                                pixelSize: Appearance.font.pixelSize.normal
                                            }
                                            elide: Text.ElideRight
                                        }

                                        MaterialSymbol {
                                            visible: profileCard.modelData.hasPassword === true
                                            text: "lock"
                                            iconSize: 16
                                            color: root.selectedId === profileCard.modelData.id
                                                ? Appearance.colors.colOnSecondaryContainer
                                                : Appearance.colors.colSubtext
                                        }

                                        MaterialSymbol {
                                            visible: profileCard.modelData.id === ProfileManager.activeId
                                            text: "check_circle"
                                            iconSize: 16
                                            color: root.selectedId === profileCard.modelData.id
                                                ? Appearance.colors.colOnSecondaryContainer
                                                : Appearance.colors.colPrimary
                                        }
                                    }

                                    StyledText {
                                        Layout.fillWidth: true
                                        text: profileCard.modelData.wallpaperFolder.split("/").filter(Boolean).pop() ?? ""
                                        color: root.selectedId === profileCard.modelData.id
                                            ? Appearance.colors.colOnSecondaryContainer
                                            : Appearance.colors.colSubtext
                                        font.pixelSize: Appearance.font.pixelSize.smaller
                                        elide: Text.ElideRight
                                    }

                                    RowLayout {
                                        spacing: 4

                                        StyledText {
                                            text: profileCard.modelData.weebPolicy ? "weeb" : "sober"
                                            color: Appearance.colors.colPrimary
                                            font.pixelSize: Appearance.font.pixelSize.smaller
                                        }
                                        StyledText {
                                            visible: profileCard.modelData.floatingImages
                                            text: "• floating"
                                            color: Appearance.colors.colSubtext
                                            font.pixelSize: Appearance.font.pixelSize.smaller
                                        }
                                        StyledText {
                                            visible: profileCard.modelData.privacy === true
                                            text: "• private"
                                            color: Appearance.colors.colSubtext
                                            font.pixelSize: Appearance.font.pixelSize.smaller
                                        }
                                        StyledText {
                                            visible: profileCard.modelData.isolated === true
                                            text: "• isolated"
                                            color: Appearance.colors.colSubtext
                                            font.pixelSize: Appearance.font.pixelSize.smaller
                                        }
                                    }
                                }
                            }
                        }
                    }
                }

                ColumnLayout {
                    Layout.fillWidth: true
                    Layout.fillHeight: true
                    spacing: 6

                    ModePreview {
                        Layout.fillWidth: true
                        Layout.preferredHeight: 160
                        profile: root.draft
                        privacyMasked: root.isPrivacyMasked(root.draft)
                    }

                    StyledText {
                        text: Translation.tr("Name")
                        color: Appearance.colors.colSubtext
                        font.pixelSize: Appearance.font.pixelSize.smaller
                    }
                    ToolbarTextField {
                        Layout.fillWidth: true
                        Layout.preferredHeight: 36
                        Layout.fillHeight: false
                        placeholderText: Translation.tr("Profile name")
                        onEditingFinished: root.updateDraft({ name: text })
                        onAccepted: root.updateDraft({ name: text })

                        Binding on text {
                            value: root.draft?.name ?? ""
                        }
                    }

                    StyledText {
                        text: Translation.tr("Privacy & access")
                        color: Appearance.colors.colSubtext
                        font.pixelSize: Appearance.font.pixelSize.smaller
                    }
                    Flow {
                        Layout.fillWidth: true
                        spacing: 6

                        ToggleChip {
                            label: Translation.tr("Privacy")
                            iconName: "visibility_off"
                            value: root.draft?.privacy === true
                            onClicked: {
                                const enable = !(root.draft?.privacy === true);
                                root.updateDraft(enable ? { privacy: true } : { privacy: false, privacyHideName: false });
                            }
                        }
                        ToggleChip {
                            label: Translation.tr("Hide name")
                            iconName: "label_off"
                            value: root.draft?.privacy === true && root.draft?.privacyHideName === true
                            enabled: root.draft?.privacy === true
                            onClicked: root.updateDraft({ privacyHideName: !(root.draft?.privacyHideName === true) })
                        }
                        ActionChip {
                            label: root.draft?.hasPassword === true ? Translation.tr("Change password") : Translation.tr("Set password")
                            iconName: "key"
                            onClicked: root.openSetPasswordDialog()
                        }
                        ActionChip {
                            visible: root.draft?.hasPassword === true
                            label: Translation.tr("Remove password")
                            iconName: "lock_open"
                            onClicked: root.clearProfilePassword()
                        }
                    }
                    StyledText {
                        Layout.fillWidth: true
                        text: Translation.tr("Privacy masks the preview and name while locked. Entering the password reveals them, or toggle Privacy off to keep them visible without a password.")
                        color: Appearance.colors.colSubtext
                        font.pixelSize: Appearance.font.pixelSize.smaller
                        wrapMode: Text.Wrap
                    }

                    StyledText {
                        text: Translation.tr("Isolated")
                        color: Appearance.colors.colSubtext
                        font.pixelSize: Appearance.font.pixelSize.smaller
                    }
                    Flow {
                        Layout.fillWidth: true
                        spacing: 6

                        ToggleChip {
                            label: Translation.tr("Isolated")
                            iconName: "shield"
                            value: root.draft?.isolated === true
                            onClicked: root.updateDraft({ isolated: !(root.draft?.isolated === true) })
                        }
                        ToggleChip {
                            visible: root.draft?.isolated === true
                            label: Translation.tr("Everything")
                            iconName: "select_all"
                            value: root.draftIsolateAll()
                            onClicked: root.updateDraft({ isolateAll: !root.draftIsolateAll() })
                        }
                    }
                    Flow {
                        visible: root.draft?.isolated === true && !root.draftIsolateAll()
                        Layout.fillWidth: true
                        spacing: 6

                        ToggleChip {
                            visible: (ProfileManager.availableApps?.browsers ?? []).length > 0
                            label: Translation.tr("All browsers")
                            iconName: "public"
                            value: root.allBrowsersIsolated()
                            onClicked: root.toggleAllBrowsers()
                        }
                        ToggleChip {
                            visible: ProfileManager.availableApps?.vesktop === true
                            label: "Vesktop"
                            iconName: "forum"
                            value: root.hasIsolatedTarget("vesktop")
                            onClicked: root.toggleIsolatedTarget("vesktop")
                        }
                        Repeater {
                            model: ProfileManager.availableApps?.browsers ?? []
                            delegate: ToggleChip {
                                required property var modelData
                                label: modelData.name
                                iconName: "language"
                                value: root.browserIsolated(modelData.id)
                                onClicked: root.toggleBrowserIsolation(modelData.id)
                            }
                        }
                    }
                    StyledText {
                        visible: root.draft?.isolated === true
                        Layout.fillWidth: true
                        text: root.draftIsolateAll()
                            ? Translation.tr("Everything: supported apps use separate per-mode data and logins.")
                            : Translation.tr("Only the selected apps use separate per-mode data and logins.")
                        color: Appearance.colors.colSubtext
                        font.pixelSize: Appearance.font.pixelSize.smaller
                        wrapMode: Text.Wrap
                    }

                    StyledText {
                        text: Translation.tr("Wallpaper folder")
                        color: Appearance.colors.colSubtext
                        font.pixelSize: Appearance.font.pixelSize.smaller
                    }
                    ToolbarTextField {
                        Layout.fillWidth: true
                        Layout.preferredHeight: 36
                        Layout.fillHeight: false
                        readOnly: true
                        placeholderText: Translation.tr("Managed automatically")

                        Binding on text {
                            value: root.draft?.wallpaperFolder ?? ""
                        }
                    }

                    StyledText {
                        text: Translation.tr("Wallpaper")
                        color: Appearance.colors.colSubtext
                        font.pixelSize: Appearance.font.pixelSize.smaller
                    }
                    RowLayout {
                        Layout.fillWidth: true
                        spacing: 4

                        ToolbarTextField {
                            Layout.fillWidth: true
                            Layout.preferredHeight: 36
                            Layout.fillHeight: false
                            placeholderText: Translation.tr("Choose an image from this mode")
                            onEditingFinished: root.updateDraft({ wallpaper: text })
                            onAccepted: root.updateDraft({ wallpaper: text })

                            Binding on text {
                                value: root.draft?.wallpaper ?? ""
                            }
                        }
                        IconToolbarButton {
                            implicitHeight: 36
                            text: "image"
                            onClicked: root.browseImage()
                        }
                    }

                    RowLayout {
                        Layout.fillWidth: true
                        spacing: 4

                        StyledText {
                            Layout.preferredWidth: 120
                            text: Translation.tr("Vesktop")
                            color: Appearance.colors.colSubtext
                            font.pixelSize: Appearance.font.pixelSize.smaller
                            elide: Text.ElideRight
                        }
                        ToolbarTextField {
                            Layout.fillWidth: true
                            Layout.preferredHeight: 36
                            Layout.fillHeight: false
                            readOnly: true
                            placeholderText: Translation.tr("No Vesktop background")

                            Binding on text {
                                value: root.draft?.vesktopBackground ?? ""
                            }
                        }
                        IconToolbarButton {
                            implicitHeight: 36
                            text: "image"
                            onClicked: root.browseVesktopImage()

                            StyledToolTip {
                                text: Translation.tr("Choose the Vesktop background for this mode.\nThe image is stored in this mode's vesktop folder.")
                            }
                        }
                        IconToolbarButton {
                            implicitHeight: 36
                            text: "delete"
                            enabled: (root.draft?.vesktopBackground ?? "").length > 0
                            onClicked: root.clearVesktopBackground()

                            StyledToolTip {
                                text: Translation.tr("Disable the Vesktop background for this mode")
                            }
                        }
                    }

                    RowLayout {
                        Layout.fillWidth: true
                        spacing: 4

                        StyledText {
                            Layout.preferredWidth: 120
                            text: Translation.tr("Spotifast")
                            color: Appearance.colors.colSubtext
                            font.pixelSize: Appearance.font.pixelSize.smaller
                            elide: Text.ElideRight
                        }
                        ToolbarTextField {
                            Layout.fillWidth: true
                            Layout.preferredHeight: 36
                            Layout.fillHeight: false
                            readOnly: true
                            placeholderText: Translation.tr("No Spotifast background")

                            Binding on text {
                                value: root.draft?.spotifastBackground ?? ""
                            }
                        }
                        IconToolbarButton {
                            implicitHeight: 36
                            text: "image"
                            onClicked: root.browseSpotifastImage()

                            StyledToolTip {
                                text: Translation.tr("Choose the Spotifast background for this mode.\nThe image is stored in this mode's spotifast folder.")
                            }
                        }
                        IconToolbarButton {
                            implicitHeight: 36
                            text: "delete"
                            enabled: (root.draft?.spotifastBackground ?? "").length > 0
                            onClicked: root.clearSpotifastBackground()

                            StyledToolTip {
                                text: Translation.tr("Disable the Spotifast background for this mode")
                            }
                        }
                    }

                    RowLayout {
                        Layout.fillWidth: true
                        spacing: 4

                        StyledText {
                            Layout.preferredWidth: 120
                            text: Translation.tr("Notifications")
                            color: Appearance.colors.colSubtext
                            font.pixelSize: Appearance.font.pixelSize.smaller
                            elide: Text.ElideRight
                        }
                        ToolbarTextField {
                            Layout.fillWidth: true
                            Layout.preferredHeight: 36
                            Layout.fillHeight: false
                            readOnly: true
                            placeholderText: Translation.tr("No notification art")

                            Binding on text {
                                value: root.draft?.notificationImage ?? ""
                            }
                        }
                        IconToolbarButton {
                            implicitHeight: 36
                            text: "image"
                            onClicked: root.browseNotificationImage()

                            StyledToolTip {
                                text: Translation.tr("Choose the art for the notification panel.\nThe image is stored in this mode's notifications folder.")
                            }
                        }
                        IconToolbarButton {
                            implicitHeight: 36
                            text: "delete"
                            enabled: (root.draft?.notificationImage ?? "").length > 0
                            onClicked: root.clearNotificationImage()

                            StyledToolTip {
                                text: Translation.tr("Disable the notification panel art for this mode")
                            }
                        }
                    }

                    StyledText {
                        text: Translation.tr("Wallpaper rotation (0 disables it)")
                        color: Appearance.colors.colSubtext
                        font.pixelSize: Appearance.font.pixelSize.smaller
                    }
                    ConfigSpinBox {
                        Layout.fillWidth: true
                        icon: "timer"
                        text: Translation.tr("Change wallpaper every N seconds")
                        from: 0
                        to: 86400
                        stepSize: 30
                        onValueChanged: {
                            if (!root.draft) return;
                            if (value === (root.draft.wallpaperInterval ?? 0)) return;
                            root.updateDraft({ wallpaperInterval: value });
                        }

                        // Use a Binding element instead of a property binding.
                        // Editing a SpinBox breaks a regular binding, which
                        // made the interval look shared by every profile.
                        Binding on value {
                            value: root.draft?.wallpaperInterval ?? 0
                        }
                    }

                    StyledText {
                        text: Translation.tr("Desktop style")
                        color: Appearance.colors.colSubtext
                        font.pixelSize: Appearance.font.pixelSize.smaller
                    }
                    Flow {
                        Layout.fillWidth: true
                        spacing: 6

                        ToggleChip {
                            label: Translation.tr("Weeb shell")
                            iconName: "auto_awesome"
                            value: root.draft?.weebPolicy === true
                            onClicked: root.updateDraft({ weebPolicy: !(root.draft?.weebPolicy === true) })
                        }
                        ToggleChip {
                            label: Translation.tr("Floating images")
                            iconName: "imagesmode"
                            value: root.draft?.floatingImages === true
                            onClicked: root.updateDraft({ floatingImages: !(root.draft?.floatingImages === true) })
                        }
                        ToggleChip {
                            label: Translation.tr("Colored icons")
                            iconName: "palette"
                            value: root.draft?.coloredIcons === true
                            onClicked: root.updateDraft({ coloredIcons: !(root.draft?.coloredIcons === true) })
                        }
                        ToggleChip {
                            label: "Pokemon"
                            iconName: "pets"
                            value: root.draft?.terminal === "pokemon"
                            onClicked: root.updateDraft({ terminal: "pokemon" })
                        }
                        ToggleChip {
                            label: "CachyOS"
                            iconName: "terminal"
                            value: root.draft?.terminal !== "pokemon"
                            onClicked: root.updateDraft({ terminal: "cachyos" })
                        }
                    }

                    StyledText {
                        text: Translation.tr("Sidebar tabs")
                        color: Appearance.colors.colSubtext
                        font.pixelSize: Appearance.font.pixelSize.smaller
                    }
                    Flow {
                        Layout.fillWidth: true
                        spacing: 6

                        ToggleChip {
                            label: Translation.tr("AI Chat")
                            iconName: "neurology"
                            value: root.draftTab("ai")
                            onClicked: root.setDraftTab("ai", !root.draftTab("ai"))
                        }
                        ToggleChip {
                            label: Translation.tr("Translator")
                            iconName: "translate"
                            value: root.draftTab("translator")
                            onClicked: root.setDraftTab("translator", !root.draftTab("translator"))
                        }
                        ToggleChip {
                            label: Translation.tr("Anime")
                            iconName: "bookmark_heart"
                            value: root.draftTab("anime")
                            onClicked: root.setDraftTab("anime", !root.draftTab("anime"))
                        }
                        ToggleChip {
                            label: "Reddit"
                            iconName: "dynamic_feed"
                            value: root.draftTab("social")
                            onClicked: root.setDraftTab("social", !root.draftTab("social"))
                        }
                        ToggleChip {
                            label: Translation.tr("Music")
                            iconName: "music_note"
                            value: root.draftTab("lyrics")
                            onClicked: root.setDraftTab("lyrics", !root.draftTab("lyrics"))
                        }
                    }

                    Item {
                        Layout.fillHeight: true
                    }

                    RowLayout {
                        Layout.fillWidth: true
                        spacing: 8

                        RippleButton {
                            implicitHeight: 36
                            horizontalPadding: 14
                            buttonRadius: Appearance.rounding.small
                            enabled: ProfileManager.profileList.length > 1 && !root.busy && root.draft !== null
                            colBackground: root.deleteArmed ? Appearance.colors.colErrorContainer : Appearance.colors.colLayer2
                            onClicked: root.deleteMode()

                            contentItem: StyledText {
                                anchors.centerIn: parent
                                text: root.deleteArmed ? Translation.tr("Confirm delete") : Translation.tr("Delete")
                                color: root.deleteArmed ? Appearance.colors.colOnErrorContainer : Appearance.colors.colOnSurface
                                font.pixelSize: Appearance.font.pixelSize.small
                            }
                        }

                        Item {
                            Layout.fillWidth: true
                        }

                        StyledText {
                            visible: root.busy
                            text: Translation.tr("Applying...")
                            color: Appearance.colors.colSubtext
                            font.pixelSize: Appearance.font.pixelSize.small
                        }

                        RippleButton {
                            implicitHeight: 36
                            horizontalPadding: 14
                            buttonRadius: Appearance.rounding.small
                            enabled: !root.busy && root.draft !== null
                            onClicked: root.saveDraft()

                            contentItem: StyledText {
                                anchors.centerIn: parent
                                text: Translation.tr("Save")
                                color: Appearance.colors.colOnSurface
                                font.pixelSize: Appearance.font.pixelSize.small
                            }
                        }

                        RippleButton {
                            implicitHeight: 36
                            horizontalPadding: 16
                            buttonRadius: Appearance.rounding.small
                            toggled: true
                            enabled: !root.busy && root.draft !== null
                            onClicked: root.applyDraft()

                            contentItem: StyledText {
                                anchors.centerIn: parent
                                text: Translation.tr("Apply mode")
                                color: Appearance.colors.colOnPrimary
                                font.pixelSize: Appearance.font.pixelSize.small
                            }
                        }
                    }
                }
            }
        }
    }

    Rectangle {
        id: passwordDialog
        anchors.fill: parent
        z: 100
        visible: root.passwordPromptVisible
        color: "#88000000"

        MouseArea {
            anchors.fill: parent
            acceptedButtons: Qt.LeftButton
            onClicked: {}
        }

        Rectangle {
            anchors.centerIn: parent
            width: Math.min(parent.width - 80, 440)
            height: passwordLayout.implicitHeight + 40
            radius: Appearance.rounding.normal
            color: Appearance.colors.colLayer1
            border.width: 1
            border.color: Appearance.colors.colLayer0Border

            StyledRectangularShadow {
                target: parent
                z: -1
            }

            ColumnLayout {
                id: passwordLayout
                anchors {
                    left: parent.left
                    right: parent.right
                    top: parent.top
                    margins: 20
                }
                spacing: 10

                RowLayout {
                    Layout.fillWidth: true
                    spacing: 8

                    MaterialSymbol {
                        text: "lock"
                        iconSize: 24
                        color: Appearance.colors.colPrimary
                    }
                    StyledText {
                        Layout.fillWidth: true
                        text: Translation.tr("Password required")
                        color: Appearance.colors.colOnSurface
                        font {
                            weight: Font.Medium
                            pixelSize: Appearance.font.pixelSize.larger
                        }
                    }
                }

                StyledText {
                    Layout.fillWidth: true
                    text: Translation.tr("Enter the password to access \"%1\"").arg(root.passwordTargetName())
                    color: Appearance.colors.colSubtext
                    font.pixelSize: Appearance.font.pixelSize.small
                    wrapMode: Text.Wrap
                }

                ToolbarTextField {
                    id: passwordField
                    Layout.fillWidth: true
                    Layout.preferredHeight: 38
                    Layout.fillHeight: false
                    placeholderText: Translation.tr("Password")
                    echoMode: TextInput.Password
                    inputMethodHints: Qt.ImhSensitiveData
                    onTextChanged: root.passwordError = false
                    onAccepted: root.submitPassword()
                    Keys.onPressed: event => {
                        if (event.key === Qt.Key_Escape) {
                            root.cancelPasswordPrompt();
                            event.accepted = true;
                        }
                    }
                }

                StyledText {
                    visible: root.passwordError
                    text: Translation.tr("Incorrect password")
                    color: Appearance.colors.colError
                    font.pixelSize: Appearance.font.pixelSize.small
                }

                RowLayout {
                    Layout.fillWidth: true
                    spacing: 8

                    Item {
                        Layout.fillWidth: true
                    }

                    RippleButton {
                        implicitHeight: 36
                        horizontalPadding: 14
                        buttonRadius: Appearance.rounding.small
                        enabled: !root.passwordBusy
                        colBackground: Appearance.colors.colLayer2
                        onClicked: root.cancelPasswordPrompt()

                        contentItem: StyledText {
                            anchors.centerIn: parent
                            text: Translation.tr("Cancel")
                            color: Appearance.colors.colOnSurface
                            font.pixelSize: Appearance.font.pixelSize.small
                        }
                    }

                    RippleButton {
                        implicitHeight: 36
                        horizontalPadding: 16
                        buttonRadius: Appearance.rounding.small
                        toggled: true
                        enabled: !root.passwordBusy
                        onClicked: root.submitPassword()

                        contentItem: StyledText {
                            anchors.centerIn: parent
                            text: root.passwordBusy ? Translation.tr("Checking...") : Translation.tr("Unlock")
                            color: Appearance.colors.colOnPrimary
                            font.pixelSize: Appearance.font.pixelSize.small
                        }
                    }
                }
            }
        }
    }

    Rectangle {
        id: setPasswordDialog
        anchors.fill: parent
        z: 100
        visible: root.setPasswordPromptVisible
        color: "#88000000"

        MouseArea {
            anchors.fill: parent
            acceptedButtons: Qt.LeftButton
            onClicked: {}
        }

        Rectangle {
            anchors.centerIn: parent
            width: Math.min(parent.width - 80, 440)
            height: setPasswordLayout.implicitHeight + 40
            radius: Appearance.rounding.normal
            color: Appearance.colors.colLayer1
            border.width: 1
            border.color: Appearance.colors.colLayer0Border

            StyledRectangularShadow {
                target: parent
                z: -1
            }

            ColumnLayout {
                id: setPasswordLayout
                anchors {
                    left: parent.left
                    right: parent.right
                    top: parent.top
                    margins: 20
                }
                spacing: 10

                RowLayout {
                    Layout.fillWidth: true
                    spacing: 8

                    MaterialSymbol {
                        text: "key"
                        iconSize: 24
                        color: Appearance.colors.colPrimary
                    }
                    StyledText {
                        Layout.fillWidth: true
                        text: Translation.tr("Set mode password")
                        color: Appearance.colors.colOnSurface
                        font {
                            weight: Font.Medium
                            pixelSize: Appearance.font.pixelSize.larger
                        }
                    }
                }

                StyledText {
                    Layout.fillWidth: true
                    text: Translation.tr("A password will be required before this mode can be selected or applied.")
                    color: Appearance.colors.colSubtext
                    font.pixelSize: Appearance.font.pixelSize.small
                    wrapMode: Text.Wrap
                }

                ToolbarTextField {
                    id: setPasswordField
                    Layout.fillWidth: true
                    Layout.preferredHeight: 38
                    Layout.fillHeight: false
                    placeholderText: Translation.tr("New password")
                    echoMode: TextInput.Password
                    inputMethodHints: Qt.ImhSensitiveData
                    onTextChanged: root.setPasswordError = false
                    onAccepted: setPasswordConfirmField.forceActiveFocus()
                    Keys.onPressed: event => {
                        if (event.key === Qt.Key_Escape) {
                            root.cancelSetPasswordPrompt();
                            event.accepted = true;
                        }
                    }
                }

                ToolbarTextField {
                    id: setPasswordConfirmField
                    Layout.fillWidth: true
                    Layout.preferredHeight: 38
                    Layout.fillHeight: false
                    placeholderText: Translation.tr("Confirm password")
                    echoMode: TextInput.Password
                    inputMethodHints: Qt.ImhSensitiveData
                    onTextChanged: root.setPasswordError = false
                    onAccepted: root.submitSetPassword()
                    Keys.onPressed: event => {
                        if (event.key === Qt.Key_Escape) {
                            root.cancelSetPasswordPrompt();
                            event.accepted = true;
                        }
                    }
                }

                StyledText {
                    visible: root.setPasswordError
                    text: Translation.tr("Passwords must be identical and cannot be empty")
                    color: Appearance.colors.colError
                    font.pixelSize: Appearance.font.pixelSize.small
                }

                RowLayout {
                    Layout.fillWidth: true
                    spacing: 8

                    Item {
                        Layout.fillWidth: true
                    }

                    RippleButton {
                        implicitHeight: 36
                        horizontalPadding: 14
                        buttonRadius: Appearance.rounding.small
                        enabled: !root.setPasswordBusy
                        colBackground: Appearance.colors.colLayer2
                        onClicked: root.cancelSetPasswordPrompt()

                        contentItem: StyledText {
                            anchors.centerIn: parent
                            text: Translation.tr("Cancel")
                            color: Appearance.colors.colOnSurface
                            font.pixelSize: Appearance.font.pixelSize.small
                        }
                    }

                    RippleButton {
                        implicitHeight: 36
                        horizontalPadding: 16
                        buttonRadius: Appearance.rounding.small
                        toggled: true
                        enabled: !root.setPasswordBusy
                        onClicked: root.submitSetPassword()

                        contentItem: StyledText {
                            anchors.centerIn: parent
                            text: root.setPasswordBusy ? Translation.tr("Saving...") : Translation.tr("Save password")
                            color: Appearance.colors.colOnPrimary
                            font.pixelSize: Appearance.font.pixelSize.small
                        }
                    }
                }
            }
        }
    }

    component ActionChip: RippleButton {
        id: chip
        required property string label
        required property string iconName

        implicitHeight: 34
        implicitWidth: chipContent.implicitWidth + 24
        buttonRadius: height / 2
        colBackground: Appearance.colors.colLayer1
        colBackgroundHover: Appearance.colors.colLayer1Hover
        colRipple: Appearance.colors.colLayer1Active

        contentItem: RowLayout {
            id: chipContent
            anchors.centerIn: parent
            spacing: 5

            MaterialSymbol {
                text: chip.iconName
                iconSize: 16
                color: Appearance.colors.colOnSurfaceVariant
            }
            StyledText {
                text: chip.label
                color: Appearance.colors.colOnSurfaceVariant
                font.pixelSize: Appearance.font.pixelSize.smaller
            }
        }
    }

    component ToggleChip: RippleButton {
        id: chip
        required property string label
        required property string iconName
        required property bool value

        implicitHeight: 34
        implicitWidth: chipContent.implicitWidth + 24
        buttonRadius: height / 2
        toggled: value
        colBackground: Appearance.colors.colLayer1
        colBackgroundToggled: Appearance.colors.colSecondaryContainer

        contentItem: RowLayout {
            id: chipContent
            anchors.centerIn: parent
            spacing: 5

            MaterialSymbol {
                text: chip.iconName
                iconSize: 16
                color: chip.value ? Appearance.colors.colOnSecondaryContainer : Appearance.colors.colOnSurfaceVariant
            }
            StyledText {
                text: chip.label
                color: chip.value ? Appearance.colors.colOnSecondaryContainer : Appearance.colors.colOnSurfaceVariant
                font.pixelSize: Appearance.font.pixelSize.smaller
            }
        }
    }
}
