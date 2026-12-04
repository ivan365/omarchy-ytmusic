import QtQuick
import Quickshell
import Quickshell.Io
import qs.Commons
import qs.Commons as Commons
import qs.Ui

// YouTube Music bar button + host for the popup player panel and backend daemon.
// Left click toggles the player popup, middle click toggles play/pause,
// right click skips to the next track.
BarWidget {
  id: root
  moduleName: "io.github.ivan365.ytmusic"

  readonly property bool showTitle: setting("showTitle", true) === true
  readonly property int maxLabelWidth: Math.max(60, Number(setting("maxLabelWidth", 150)) || 150)

  // Shared reactive state fed by backend.py over NDJSON.
  property bool playing: false
  property bool paused: true
  property bool loading: false
  property var currentTrack: null
  property string coverPath: ""
  property real position: 0
  property real duration: 0
  property int volume: 80
  property bool muted: false
  property bool shuffle: false
  property string repeatMode: "off"
  property var queue: []
  property int queueIndex: -1
  property bool authenticated: false
  property string browserSource: "auto"
  property string lastError: ""

  // Search & Library state
  property bool searching: false
  property string searchQuery: ""
  property var searchResults: []
  property string searchError: ""

  property bool libraryLoading: false
  property bool libraryLoaded: false
  property var playlists: []
  property string libraryError: ""

  property bool playlistLoading: false
  property string activePlaylistId: ""
  property string activePlaylistTitle: ""
  property var playlistTracks: []
  property string playlistError: ""

  readonly property string backendScriptPath: {
    var url = Qt.resolvedUrl("backend.py").toString()
    if (url.indexOf("file://") === 0) return decodeURIComponent(url.slice(7))
    return Quickshell.env("HOME") + "/.config/omarchy/plugins/" + root.moduleName + "/backend.py"
  }

  readonly property string barGlyph: {
    if (root.loading) return "󰔟"
    if (root.playing && !root.paused) return "󰎈"
    if (root.currentTrack) return "󰏤"
    return "󰎆"
  }

  readonly property string barLabel: {
    if (root.vertical || !root.showTitle) return root.barGlyph
    if (!root.currentTrack || !root.currentTrack.title) return root.barGlyph
    var title = String(root.currentTrack.title)
    var maxChars = Math.max(10, Math.floor(root.maxLabelWidth / 7.5))
    if (title.length > maxChars) title = title.slice(0, maxChars - 1) + "…"
    return root.barGlyph + "  " + title
  }

  readonly property string tooltipTextValue: {
    if (root.currentTrack && root.currentTrack.title) {
      var artist = root.currentTrack.artist ? (" — " + root.currentTrack.artist) : ""
      return root.currentTrack.title + artist
    }
    return "YouTube Music"
  }

  // ---- Panel lifecycle contract ----
  readonly property bool opened: panelLoader.item ? panelLoader.item.opened === true : false
  readonly property bool popoutSwitchClosing: panelLoader.item ? panelLoader.item.popoutSwitchClosing === true : false
  readonly property real openPanelIndicatorWidth: button.labelWidth
  readonly property real openPanelIndicatorHeight: Math.max(Style.space(10), Math.round(Style.bar.iconSlot * 0.55))

  function open() {
    if (panelLoader.item) panelLoader.item.open()
  }

  function close() {
    if (panelLoader.item) panelLoader.item.close()
  }

  function closeForPopoutSwitch() {
    if (panelLoader.item) panelLoader.item.closeForPopoutSwitch()
  }

  function togglePanel() {
    if (panelLoader.item) panelLoader.item.toggle()
  }

  function sendCmd(obj) {
    if (!backendProc.running) {
      backendProc.running = true
    }
    try {
      backendProc.write(JSON.stringify(obj) + "\n")
    } catch (e) {
    }
  }

  function searchSongs(query) {
    var q = String(query || "").trim()
    root.searchQuery = q
    if (!q) {
      root.searchResults = []
      root.searchError = ""
      root.searching = false
      return
    }
    root.searching = true
    root.searchError = ""
    sendCmd({ cmd: "search", query: q })
  }

  function loadLibrary() {
    root.libraryLoading = true
    root.libraryError = ""
    sendCmd({ cmd: "load_library" })
  }

  function loadPlaylist(browseId, title) {
    root.playlistLoading = true
    root.activePlaylistId = String(browseId || "")
    root.activePlaylistTitle = String(title || "")
    root.playlistTracks = []
    root.playlistError = ""
    sendCmd({ cmd: "load_playlist", browseId: root.activePlaylistId, title: root.activePlaylistTitle })
  }

  function closePlaylistView() {
    root.activePlaylistId = ""
    root.activePlaylistTitle = ""
    root.playlistTracks = []
    root.playlistError = ""
    root.playlistLoading = false
  }

  function playTrackWithRadio(track) {
    sendCmd({ cmd: "play_track", track: track, radio: true })
  }

  function playQueueFrom(tracks, index) {
    sendCmd({ cmd: "play_track", queue: tracks, index: index, radio: false })
  }

  function enqueueTrack(track) {
    sendCmd({ cmd: "enqueue", track: track })
  }

  function playIndex(index) {
    sendCmd({ cmd: "play_index", index: index })
  }

  function removeFromQueue(index) {
    sendCmd({ cmd: "remove_queue", index: index })
  }

  function clearQueue() {
    sendCmd({ cmd: "clear_queue" })
  }

  function togglePause() { sendCmd({ cmd: "toggle_pause" }) }
  function nextTrack() { sendCmd({ cmd: "next" }) }
  function prevTrack() { sendCmd({ cmd: "prev" }) }
  function seekTo(seconds) { sendCmd({ cmd: "seek", seconds: seconds }) }
  function setVolume(vol) { sendCmd({ cmd: "set_volume", volume: Math.round(vol) }) }
  function toggleMute() { sendCmd({ cmd: "toggle_mute" }) }
  function toggleShuffle() { sendCmd({ cmd: "toggle_shuffle" }) }
  function toggleRepeat() { sendCmd({ cmd: "toggle_repeat" }) }
  function openLogin() { sendCmd({ cmd: "open_login" }) }

  function handleBackendMessage(line) {
    var msg
    try {
      msg = JSON.parse(line)
    } catch (e) {
      return
    }
    if (!msg || typeof msg !== "object") return

    if (msg.type === "state") {
      root.playing = msg.playing === true
      root.paused = msg.paused !== false
      root.loading = msg.loading === true
      root.currentTrack = msg.track || null
      root.coverPath = String(msg.coverPath || "")
      root.position = Number(msg.position) || 0
      root.duration = Number(msg.duration) || 0
      root.volume = Number(msg.volume) >= 0 ? Number(msg.volume) : 80
      root.muted = msg.muted === true
      root.shuffle = msg.shuffle === true
      root.repeatMode = String(msg.repeat || "off")
      root.queue = Array.isArray(msg.queue) ? msg.queue : []
      root.queueIndex = typeof msg.queueIndex === "number" ? msg.queueIndex : -1
      root.authenticated = msg.authenticated === true
      root.browserSource = String(msg.browser || "auto")
      root.lastError = String(msg.error || "")
    } else if (msg.type === "search_results") {
      if (String(msg.query || "") === root.searchQuery) {
        root.searching = false
        root.searchResults = Array.isArray(msg.items) ? msg.items : []
        root.searchError = String(msg.error || "")
      }
    } else if (msg.type === "library") {
      root.libraryLoading = false
      root.libraryLoaded = true
      root.authenticated = msg.authenticated === true
      root.browserSource = String(msg.browser || root.browserSource)
      root.playlists = Array.isArray(msg.playlists) ? msg.playlists : []
      root.libraryError = String(msg.error || "")
    } else if (msg.type === "playlist_tracks") {
      if (String(msg.browseId || "") === root.activePlaylistId) {
        root.playlistLoading = false
        root.playlistTracks = Array.isArray(msg.items) ? msg.items : []
        root.playlistError = String(msg.error || "")
      }
    }
  }

  function injectPanel() {
    var target = panelLoader.item
    if (!target) return
    if ("bar" in target) target.bar = root.bar
    if ("settings" in target) target.settings = root.settings
    if ("anchorItem" in target) target.anchorItem = button
    if ("hostWidget" in target) target.hostWidget = root
  }

  implicitWidth: button.implicitWidth
  implicitHeight: button.implicitHeight

  onBarChanged: injectPanel()
  onSettingsChanged: injectPanel()

  Process {
    id: backendProc
    command: ["/usr/bin/python3", "-u", root.backendScriptPath]
    running: true
    stdinEnabled: true
    stdout: SplitParser {
      onRead: function(line) { root.handleBackendMessage(line) }
    }
    onExited: {
      if (!restartTimer.running) restartTimer.start()
    }
  }

  Timer {
    id: restartTimer
    interval: 2500
    repeat: false
    onTriggered: {
      if (!backendProc.running) backendProc.running = true
    }
  }

  Loader {
    id: panelLoader
    active: true
    source: Qt.resolvedUrl("Panel.qml")
    visible: false
    onLoaded: {
      root.injectPanel()
      Qt.callLater(root.injectPanel)
    }
  }

  ShellIpc {
    target: "io.github.ivan365.ytmusic"

    function open(): void { root.open() }
    function close(): void { root.close() }
    function show(): void { root.open() }
    function hide(): void { root.close() }
    function toggle(): void { root.togglePanel() }
    function playPause(): void { root.togglePause() }
    function next(): void { root.nextTrack() }
    function prev(): void { root.prevTrack() }
  }

  WidgetButton {
    id: button
    anchors.fill: parent
    bar: root.bar
    text: root.vertical ? root.barGlyph : root.barLabel
    labelVisible: true
    hasVisualContent: true
    horizontalMargin: 8
    verticalPadding: 8
    tooltipText: root.tooltipTextValue

    onPressed: function(b) {
      if (b === Qt.MiddleButton) root.togglePause()
      else if (b === Qt.RightButton) root.nextTrack()
      else root.togglePanel()
    }
  }
}
