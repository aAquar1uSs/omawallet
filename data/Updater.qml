import QtQuick
import Quickshell
import Quickshell.Io

// "Check for updates" for a git-installed plugin (`omarchy plugin add <url>`
// clones it into ~/.config/omarchy/plugins/<id>).
//
// check()  — fetches origin/HEAD (read-only for the working tree) and compares
//            versions and commits. Runs only when asked; nothing is automatic.
// update() — delegates to `omarchy plugin update <id> --yes`, which
//            fast-forwards, validates the manifest and rolls back on failure.
// New QML only loads after `omarchy restart shell` (compiled files are cached).
QtObject {
    id: root

    property string pluginId: ""
    // The plugin root (one level above data/), as a filesystem path.
    readonly property string pluginDir: decodeURIComponent(String(Qt.resolvedUrl("..")).replace(/^file:\/\//, "")).replace(/\/$/, "")

    // idle | checking | up-to-date | available | dirty | ahead | dev | not-git | failed | updating | updated
    property string state: "idle"
    property string localVersion: ""
    property string remoteVersion: ""
    property string origin: ""
    property int behind: 0
    property var changes: []                    // ["abc123 Fix …", …] newest first
    property string error: ""
    property string checkedAt: ""

    readonly property bool busy: root.state === "checking" || root.state === "updating"

    // key=value lines; "log=" lines accumulate into `changes`.
    readonly property string checkScript: '
        export GIT_TERMINAL_PROMPT=0 GIT_SSH_COMMAND="${GIT_SSH_COMMAND:-ssh -oBatchMode=yes}"
        dir=$(readlink -f -- "$1")
        echo "local=$(jq -r ".version // empty" "$dir/manifest.json" 2>/dev/null)"
        if ! git -C "$dir" rev-parse --is-inside-work-tree >/dev/null 2>&1; then echo "state=not-git"; exit 0; fi
        if ! origin=$(git -C "$dir" remote get-url origin 2>/dev/null); then echo "state=dev"; exit 0; fi
        echo "origin=$origin"
        if ! err=$(git -C "$dir" fetch --quiet origin HEAD 2>&1); then
            msg=$(printf "%s\n" "$err" | grep -m1 -E "^(fatal|error):" || printf "%s\n" "$err" | head -n 1)
            echo "error=${msg#fatal: }"; echo "state=failed"; exit 0
        fi
        echo "behind=$(git -C "$dir" rev-list --count HEAD..FETCH_HEAD)"
        echo "ahead=$(git -C "$dir" rev-list --count FETCH_HEAD..HEAD)"
        echo "dirty=$(git -C "$dir" status --porcelain --untracked-files=no | wc -l)"
        echo "remote=$(git -C "$dir" show FETCH_HEAD:manifest.json 2>/dev/null | jq -r ".version // empty")"
        git -C "$dir" log --format="log=%h %s" -8 HEAD..FETCH_HEAD
        echo "state=ok"'

    property Process checkProcess: Process {
        stdout: StdioCollector { id: checkOut; waitForEnd: true }
        stderr: StdioCollector { id: checkErr; waitForEnd: true }
        onExited: function(exitCode) {
            var kv = { log: [] }
            var lines = String(checkOut.text || "").split("\n")
            for (var i = 0; i < lines.length; ++i) {
                var eq = lines[i].indexOf("=")
                if (eq <= 0) continue
                var k = lines[i].substring(0, eq), v = lines[i].substring(eq + 1)
                if (k === "log") kv.log.push(v)
                else kv[k] = v
            }
            root.localVersion = kv.local || root.localVersion
            root.origin = kv.origin || ""
            root.remoteVersion = kv.remote || ""
            root.behind = Number(kv.behind) || 0
            root.changes = kv.log
            root.checkedAt = Qt.formatDateTime(new Date(), "yyyy-MM-dd HH:mm")
            root.error = kv.error || (exitCode !== 0 ? (String(checkErr.text || "").trim() || "check failed") : "")
            if (exitCode !== 0) root.state = "failed"
            else if (kv.state !== "ok") root.state = kv.state || "failed"
            else if (root.behind === 0) root.state = "up-to-date"
            else if (Number(kv.dirty) > 0) root.state = "dirty"
            else if (Number(kv.ahead) > 0) root.state = "ahead"
            else root.state = "available"
        }
    }

    property Process updateProcess: Process {
        stdout: StdioCollector { id: updOut; waitForEnd: true }
        stderr: StdioCollector { id: updErr; waitForEnd: true }
        onExited: function(exitCode) {
            if (exitCode === 0) {
                root.state = "updated"
                root.localVersion = root.remoteVersion || root.localVersion
                root.behind = 0
            } else {
                root.state = "failed"
                var msg = String(updErr.text || updOut.text || "").trim().split("\n")
                root.error = msg[msg.length - 1] || ("update exited " + exitCode)
            }
        }
    }

    function check() {
        if (root.busy) return
        root.state = "checking"
        root.error = ""
        root.checkProcess.command = ["bash", "-c", root.checkScript, "omawallet-check", root.pluginDir]
        root.checkProcess.running = true
    }

    function update() {
        if (root.busy || root.state !== "available" || root.pluginId === "") return
        root.state = "updating"
        root.updateProcess.command = ["omarchy", "plugin", "update", root.pluginId, "--yes"]
        root.updateProcess.running = true
    }

    function restartShell() {
        Quickshell.execDetached(["omarchy", "restart", "shell"])
    }

    // One-line status for the UI.
    function statusText() {
        switch (root.state) {
        case "checking": return "Checking for updates…"
        case "updating": return "Updating…"
        case "up-to-date": return "You're on the latest version (" + root.localVersion + ")."
        case "available":
            return "Update available: " + root.localVersion + " → " + (root.remoteVersion || "new")
                + " · " + root.behind + (root.behind === 1 ? " change" : " changes")
        case "dirty": return "An update exists, but the plugin folder has local changes, so it can't be updated automatically."
        case "ahead": return "An update exists, but this copy has local commits that aren't upstream."
        case "dev": return "No update source: this is a development checkout without an origin remote."
        case "not-git": return "Installed without git. Reinstall with “omarchy plugin add <repo-url>” to get updates."
        case "failed": return "Couldn't check for updates" + (root.error ? ": " + root.error : ".")
        case "updated": return "Updated to " + root.localVersion + ". Restart the shell to load it."
        default: return ""
        }
    }

    // Installed version, read locally (no network).
    property FileView versionFile: FileView {
        path: root.pluginDir + "/manifest.json"
        printErrors: false
        onLoaded: {
            try { root.localVersion = String(JSON.parse(text()).version || "") } catch (e) { }
        }
    }
}
