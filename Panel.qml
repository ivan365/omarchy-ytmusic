import QtQuick
import QtQuick.Controls
import Quickshell
import qs.Commons
import qs.Commons as Commons
import qs.Ui

// Compact YouTube Music popup panel anchored under the bar widget.
Panel {
  id: root
  moduleName: "io.github.ivan365.ytmusic"
  ipcTarget: "io.github.ivan365.ytmusic"
  manageIpc: false

  property var anchorItem: null
  property var hostWidget: null
  readonly property var barIdentity: hostWidget || root

  // Active tab: "library" | "search" | "queue"
  property string activeTab: "library"
  property bool searchFieldFocused: false

  Commons.Translations {
    id: strings
    directory: Qt.resolvedUrl("i18n")
  }

  readonly property color fg: bar ? bar.foreground : Commons.Color.foreground
  readonly property color bg: bar ? bar.background : Commons.Color.background
  readonly property color accent: Commons.Color.accent
  readonly property color mutedFg: Qt.rgba(fg.r, fg.g, fg.b, 0.62)
  readonly property color subtleFill: Qt.rgba(fg.r, fg.g, fg.b, 0.07)
  readonly property color hoverFill: Qt.rgba(fg.r, fg.g, fg.b, 0.14)
  readonly property color activeFill: Style.selectedFillFor(fg, accent)
  readonly property string fontFamily: bar ? bar.fontFamily : Style.font.family

  function formatTime(sec) {
    var s = Math.max(0, Math.floor(Number(sec) || 0))
    var m = Math.floor(s / 60)
    var rem = s % 60
    return m + ":" + (rem < 10 ? "0" + rem : String(rem))
  }

  function open() {
    root.controller.show()
    if (hostWidget && !hostWidget.libraryLoaded && !hostWidget.libraryLoading) {
      hostWidget.loadLibrary()
    }
    Qt.callLater(function() {
      if (root.opened) setCenterHoverRevealSuppressed(true)
    })
  }

  function close() {
    setCenterHoverRevealSuppressed(false)
    root.searchFieldFocused = false
    root.controller.hide()
  }

  function toggle() {
    if (root.opened) root.close()
    else root.open()
  }

  function switchPanel(direction) {
    if (root.bar && typeof root.bar.switchPanelFrom === "function")
      return root.bar.switchPanelFrom(root.barIdentity, direction)
    return false
  }

  function setCenterHoverRevealSuppressed(value) {
    if (root.bar && typeof root.bar.setCenterHoverRevealSuppressed === "function")
      root.bar.setCenterHoverRevealSuppressed(value)
    else if (root.bar && "centerHoverRevealSuppressed" in root.bar)
      root.bar.centerHoverRevealSuppressed = value
  }

  component IconBtn: Rectangle {
    id: iconBtn
    property string glyph: ""
    property bool active: false
    property bool primary: false
    property int btnSize: Style.space(32)
    property int glyphSize: Style.space(15)
    signal clicked()

    width: btnSize
    height: btnSize
    radius: primary ? btnSize / 2 : Style.cornerRadius
    color: {
      if (primary) return btnMouse.containsMouse ? Qt.lighter(root.accent, 1.12) : root.accent
      if (btnMouse.containsMouse) return root.hoverFill
      if (active) return root.activeFill
      return "transparent"
    }

    Behavior on color { ColorAnimation { duration: Style.duration(110); easing.type: Easing.OutCubic } }

    Text {
      anchors.centerIn: parent
      textFormat: Text.PlainText
      text: iconBtn.glyph
      font.family: root.fontFamily
      font.pixelSize: iconBtn.glyphSize
      color: {
        if (iconBtn.primary) return root.bg
        if (iconBtn.active) return root.accent
        return root.fg
      }
    }

    MouseArea {
      id: btnMouse
      anchors.fill: parent
      hoverEnabled: true
      cursorShape: Qt.PointingHandCursor
      onClicked: iconBtn.clicked()
    }
  }

  component TabBtn: Rectangle {
    id: tabBtn
    property string label: ""
    property string tabKey: ""
    readonly property bool isCurrent: root.activeTab === tabKey

    height: Style.space(28)
    radius: Style.cornerRadius
    color: isCurrent ? root.activeFill : (tabMouse.containsMouse ? root.hoverFill : "transparent")
    Behavior on color { ColorAnimation { duration: Style.duration(120); easing.type: Easing.OutCubic } }

    Text {
      anchors.centerIn: parent
      textFormat: Text.PlainText
      text: tabBtn.label
      font.family: root.fontFamily
      font.pixelSize: Style.font.caption
      font.weight: tabBtn.isCurrent ? Font.DemiBold : Font.Normal
      color: tabBtn.isCurrent ? root.fg : root.mutedFg
    }

    MouseArea {
      id: tabMouse
      anchors.fill: parent
      hoverEnabled: true
      cursorShape: Qt.PointingHandCursor
      onClicked: {
        root.activeTab = tabBtn.tabKey
        if (tabBtn.tabKey === "library" && root.hostWidget && !root.hostWidget.libraryLoaded && !root.hostWidget.libraryLoading) {
          root.hostWidget.loadLibrary()
        }
      }
    }
  }

  KeyboardPanel {
    id: panel
    anchorItem: root.anchorItem
    owner: root.barIdentity
    bar: root.bar
    open: root.opened
    centerOnBar: false
    focusTarget: panel.loadedContent
    contentWidth: panel.fittedContentWidth(Style.space(420))
    contentHeight: panel.fittedContentHeight(Style.space(510))

    content: PanelKeyCatcher {
      id: keyCatcher
      anchors.fill: parent
      implicitHeight: Style.space(510)
      blocked: root.searchFieldFocused
      onCloseRequested: root.close()
      onTabRequested: function(direction) { root.switchPanel(direction) }
      onTextKey: function(t) {
        if (t === " ") {
          if (root.hostWidget) root.hostWidget.togglePause()
        } else if (t === "n") {
          if (root.hostWidget) root.hostWidget.nextTrack()
        } else if (t === "p") {
          if (root.hostWidget) root.hostWidget.prevTrack()
        } else if (t === "/") {
          root.activeTab = "search"
          Qt.callLater(function() { searchInput.forceActiveFocus() })
        }
      }

      Column {
        id: mainCol
        anchors.fill: parent
        spacing: Style.space(10)

        // ==================== NOW PLAYING HEADER ====================
        Rectangle {
          width: parent.width
          height: Style.space(162)
          radius: Style.cornerRadius
          color: root.subtleFill

          Column {
            anchors.fill: parent
            anchors.margins: Style.space(10)
            spacing: Style.space(8)

            // Cover + Title + Artist
            Row {
              width: parent.width
              spacing: Style.space(12)

              Rectangle {
                width: Style.space(58)
                height: Style.space(58)
                radius: Style.cornerRadius
                color: Qt.rgba(root.fg.r, root.fg.g, root.fg.b, 0.1)
                clip: true

                Image {
                  anchors.fill: parent
                  source: (root.hostWidget && root.hostWidget.coverPath)
                    ? ("file://" + root.hostWidget.coverPath)
                    : ""
                  fillMode: Image.PreserveAspectCrop
                  asynchronous: true
                  smooth: true
                  visible: status === Image.Ready
                }

                Text {
                  anchors.centerIn: parent
                  visible: !root.hostWidget || !root.hostWidget.coverPath
                  textFormat: Text.PlainText
                  text: "󰎆"
                  font.family: root.fontFamily
                  font.pixelSize: Style.space(26)
                  color: root.mutedFg
                }
              }

              Column {
                width: parent.width - Style.space(70)
                anchors.verticalCenter: parent.verticalCenter
                spacing: Style.space(3)

                Text {
                  width: parent.width
                  textFormat: Text.PlainText
                  elide: Text.ElideRight
                  font.family: root.fontFamily
                  font.pixelSize: Style.font.body + 1
                  font.weight: Font.DemiBold
                  color: root.fg
                  text: (root.hostWidget && root.hostWidget.currentTrack && root.hostWidget.currentTrack.title)
                    ? String(root.hostWidget.currentTrack.title)
                    : strings.t("player.nothingPlaying")
                }

                Text {
                  width: parent.width
                  textFormat: Text.PlainText
                  elide: Text.ElideRight
                  font.family: root.fontFamily
                  font.pixelSize: Style.font.caption
                  color: root.mutedFg
                  text: {
                    if (!root.hostWidget) return ""
                    if (root.hostWidget.loading) return strings.t("player.loadingTrack")
                    if (root.hostWidget.lastError) return root.hostWidget.lastError
                    if (root.hostWidget.currentTrack && root.hostWidget.currentTrack.artist)
                      return String(root.hostWidget.currentTrack.artist)
                    return root.hostWidget.authenticated
                      ? ("YouTube Music • " + root.hostWidget.browserSource)
                      : strings.t("player.pickTrackHint")
                  }
                }
              }
            }

            // Seek Slider + Timestamps
            Row {
              width: parent.width
              spacing: Style.space(8)

              Text {
                width: Style.space(36)
                anchors.verticalCenter: parent.verticalCenter
                textFormat: Text.PlainText
                font.family: root.fontFamily
                font.pixelSize: Style.font.caption - 1
                color: root.mutedFg
                text: root.formatTime(seekSlider.dragging ? seekSlider.liveValue : (root.hostWidget ? root.hostWidget.position : 0))
              }

              PanelSlider {
                id: seekSlider
                bar: root.bar
                width: parent.width - Style.space(88)
                anchors.verticalCenter: parent.verticalCenter
                minimum: 0
                maximum: Math.max(1, root.hostWidget ? root.hostWidget.duration : 1)
                value: root.hostWidget ? Math.min(root.hostWidget.position, maximum) : 0
                fillColor: root.accent
                knobColor: root.fg
                onReleased: function(v) {
                  if (root.hostWidget && root.hostWidget.duration > 0) root.hostWidget.seekTo(v)
                }
              }

              Text {
                width: Style.space(36)
                anchors.verticalCenter: parent.verticalCenter
                horizontalAlignment: Text.AlignRight
                textFormat: Text.PlainText
                font.family: root.fontFamily
                font.pixelSize: Style.font.caption - 1
                color: root.mutedFg
                text: root.formatTime(root.hostWidget ? root.hostWidget.duration : 0)
              }
            }

            // Transport + Volume Row
            Row {
              width: parent.width
              spacing: Style.space(6)

              IconBtn {
                anchors.verticalCenter: parent.verticalCenter
                glyph: "󰒟"
                btnSize: Style.space(28)
                glyphSize: Style.space(13)
                active: root.hostWidget && root.hostWidget.shuffle
                onClicked: if (root.hostWidget) root.hostWidget.toggleShuffle()
              }

              IconBtn {
                anchors.verticalCenter: parent.verticalCenter
                glyph: "󰒮"
                btnSize: Style.space(30)
                glyphSize: Style.space(15)
                onClicked: if (root.hostWidget) root.hostWidget.prevTrack()
              }

              IconBtn {
                anchors.verticalCenter: parent.verticalCenter
                glyph: (root.hostWidget && root.hostWidget.playing && !root.hostWidget.paused) ? "󰏤" : "󰐊"
                primary: true
                btnSize: Style.space(34)
                glyphSize: Style.space(16)
                onClicked: if (root.hostWidget) root.hostWidget.togglePause()
              }

              IconBtn {
                anchors.verticalCenter: parent.verticalCenter
                glyph: "󰒭"
                btnSize: Style.space(30)
                glyphSize: Style.space(15)
                onClicked: if (root.hostWidget) root.hostWidget.nextTrack()
              }

              IconBtn {
                anchors.verticalCenter: parent.verticalCenter
                glyph: (root.hostWidget && root.hostWidget.repeatMode === "one") ? "󰑘" : "󰑖"
                btnSize: Style.space(28)
                glyphSize: Style.space(13)
                active: root.hostWidget && root.hostWidget.repeatMode !== "off"
                onClicked: if (root.hostWidget) root.hostWidget.toggleRepeat()
              }

              Item { width: Style.space(6); height: 1 }

              IconBtn {
                anchors.verticalCenter: parent.verticalCenter
                glyph: (root.hostWidget && (root.hostWidget.muted || root.hostWidget.volume === 0)) ? "󰖁" : "󰕾"
                btnSize: Style.space(26)
                glyphSize: Style.space(14)
                onClicked: if (root.hostWidget) root.hostWidget.toggleMute()
              }

              PanelSlider {
                id: volSlider
                bar: root.bar
                width: Math.max(Style.space(60), parent.width - Style.space(226))
                anchors.verticalCenter: parent.verticalCenter
                minimum: 0
                maximum: 100
                integer: true
                value: root.hostWidget ? root.hostWidget.volume : 80
                fillColor: root.fg
                knobColor: root.fg
                onMoved: function(v) {
                  if (root.hostWidget) root.hostWidget.setVolume(v)
                }
                onRightClicked: if (root.hostWidget) root.hostWidget.toggleMute()
              }
            }
          }
        }

        // ==================== TAB SWITCHER ====================
        Rectangle {
          width: parent.width
          height: Style.space(34)
          radius: Style.cornerRadius
          color: root.subtleFill

          Row {
            anchors.fill: parent
            anchors.margins: Style.space(3)
            spacing: Style.space(4)

            TabBtn {
              width: (parent.width - Style.space(8)) / 3
              label: strings.t("tab.library")
              tabKey: "library"
            }
            TabBtn {
              width: (parent.width - Style.space(8)) / 3
              label: strings.t("tab.search")
              tabKey: "search"
            }
            TabBtn {
              width: (parent.width - Style.space(8)) / 3
              label: {
                var n = (root.hostWidget && root.hostWidget.queue) ? root.hostWidget.queue.length : 0
                return n > 0 ? strings.t("tab.queueCount").arg(n) : strings.t("tab.queue")
              }
              tabKey: "queue"
            }
          }
        }

        // ==================== TAB CONTENT AREA ====================
        Item {
          width: parent.width
          height: mainCol.height - Style.space(216)

          // ---------- 1. LIBRARY TAB ----------
          Item {
            anchors.fill: parent
            visible: root.activeTab === "library"

            Column {
              anchors.fill: parent
              spacing: Style.space(6)
              visible: !root.hostWidget || root.hostWidget.activePlaylistId === ""

              Row {
                width: parent.width
                height: Style.space(26)
                spacing: Style.space(6)

                Text {
                  anchors.verticalCenter: parent.verticalCenter
                  width: parent.width - Style.space(34)
                  textFormat: Text.PlainText
                  elide: Text.ElideRight
                  font.family: root.fontFamily
                  font.pixelSize: Style.font.caption
                  color: root.mutedFg
                  text: {
                    if (!root.hostWidget) return ""
                    if (root.hostWidget.libraryLoading) return strings.t("library.loading")
                    if (root.hostWidget.authenticated)
                      return strings.t("library.connected").arg(root.hostWidget.browserSource).arg(root.hostWidget.playlists.length)
                    return strings.t("library.notFound")
                  }
                }

                IconBtn {
                  anchors.verticalCenter: parent.verticalCenter
                  glyph: "󰑐"
                  btnSize: Style.space(26)
                  glyphSize: Style.space(13)
                  onClicked: if (root.hostWidget) root.hostWidget.loadLibrary()
                }
              }

              Rectangle {
                width: parent.width
                height: Style.space(104)
                radius: Style.cornerRadius
                color: root.subtleFill
                visible: root.hostWidget && !root.hostWidget.libraryLoading && !root.hostWidget.authenticated

                Column {
                  anchors.centerIn: parent
                  width: parent.width - Style.space(24)
                  spacing: Style.space(8)

                  Text {
                    width: parent.width
                    horizontalAlignment: Text.AlignHCenter
                    wrapMode: Text.WordWrap
                    textFormat: Text.PlainText
                    font.family: root.fontFamily
                    font.pixelSize: Style.font.caption
                    color: root.fg
                    text: strings.t("library.loginPrompt")
                  }

                  Row {
                    anchors.horizontalCenter: parent.horizontalCenter
                    spacing: Style.space(8)

                    Button {
                      text: strings.t("library.openYtm")
                      onClicked: if (root.hostWidget) root.hostWidget.openLogin()
                    }
                    Button {
                      text: strings.t("library.refresh")
                      onClicked: if (root.hostWidget) root.hostWidget.loadLibrary()
                    }
                  }
                }
              }

              ListView {
                id: playlistsView
                width: parent.width
                height: parent.height - Style.space(32)
                clip: true
                spacing: Style.space(3)
                visible: root.hostWidget && root.hostWidget.authenticated
                model: root.hostWidget ? root.hostWidget.playlists : []

                delegate: Rectangle {
                  required property var modelData
                  required property int index
                  width: playlistsView.width
                  height: Style.space(42)
                  radius: Style.cornerRadius
                  color: plMouse.containsMouse ? root.hoverFill : "transparent"

                  Row {
                    anchors.fill: parent
                    anchors.leftMargin: Style.space(8)
                    anchors.rightMargin: Style.space(8)
                    spacing: Style.space(10)

                    Text {
                      anchors.verticalCenter: parent.verticalCenter
                      textFormat: Text.PlainText
                      text: modelData.browseId === "VLLM" ? "󰋑" : "󰲸"
                      font.family: root.fontFamily
                      font.pixelSize: Style.space(16)
                      color: modelData.browseId === "VLLM" ? root.accent : root.mutedFg
                    }

                    Column {
                      width: parent.width - Style.space(44)
                      anchors.verticalCenter: parent.verticalCenter
                      spacing: Style.space(1)

                      Text {
                        width: parent.width
                        textFormat: Text.PlainText
                        elide: Text.ElideRight
                        font.family: root.fontFamily
                        font.pixelSize: Style.font.body
                        color: root.fg
                        text: String(modelData.title || "")
                      }
                      Text {
                        width: parent.width
                        visible: text !== ""
                        textFormat: Text.PlainText
                        elide: Text.ElideRight
                        font.family: root.fontFamily
                        font.pixelSize: Style.font.caption - 1
                        color: root.mutedFg
                        text: String(modelData.subtitle || "")
                      }
                    }

                    Text {
                      anchors.verticalCenter: parent.verticalCenter
                      textFormat: Text.PlainText
                      text: "󰅂"
                      font.family: root.fontFamily
                      font.pixelSize: Style.space(14)
                      color: root.mutedFg
                    }
                  }

                  MouseArea {
                    id: plMouse
                    anchors.fill: parent
                    hoverEnabled: true
                    cursorShape: Qt.PointingHandCursor
                    onClicked: if (root.hostWidget) root.hostWidget.loadPlaylist(modelData.browseId, modelData.title)
                  }
                }
              }
            }

            Column {
              anchors.fill: parent
              spacing: Style.space(6)
              visible: root.hostWidget && root.hostWidget.activePlaylistId !== ""

              Row {
                width: parent.width
                height: Style.space(28)
                spacing: Style.space(6)

                IconBtn {
                  anchors.verticalCenter: parent.verticalCenter
                  glyph: "󰁍"
                  btnSize: Style.space(26)
                  glyphSize: Style.space(14)
                  onClicked: if (root.hostWidget) root.hostWidget.closePlaylistView()
                }

                Text {
                  anchors.verticalCenter: parent.verticalCenter
                  width: parent.width - Style.space(116)
                  textFormat: Text.PlainText
                  elide: Text.ElideRight
                  font.family: root.fontFamily
                  font.pixelSize: Style.font.body
                  font.weight: Font.DemiBold
                  color: root.fg
                  text: root.hostWidget ? root.hostWidget.activePlaylistTitle : ""
                }

                Rectangle {
                  anchors.verticalCenter: parent.verticalCenter
                  width: Style.space(82)
                  height: Style.space(26)
                  radius: Style.cornerRadius
                  color: playAllMouse.containsMouse ? Qt.lighter(root.accent, 1.12) : root.accent
                  visible: root.hostWidget && root.hostWidget.playlistTracks.length > 0

                  Text {
                    anchors.centerIn: parent
                    textFormat: Text.PlainText
                    font.family: root.fontFamily
                    font.pixelSize: Style.font.caption - 1
                    font.weight: Font.DemiBold
                    color: root.bg
                    text: "󰐊 " + strings.t("library.playAll")
                  }

                  MouseArea {
                    id: playAllMouse
                    anchors.fill: parent
                    hoverEnabled: true
                    cursorShape: Qt.PointingHandCursor
                    onClicked: if (root.hostWidget) root.hostWidget.playQueueFrom(root.hostWidget.playlistTracks, 0)
                  }
                }
              }

              Text {
                width: parent.width
                visible: root.hostWidget && (root.hostWidget.playlistLoading || root.hostWidget.playlistError !== "")
                textFormat: Text.PlainText
                font.family: root.fontFamily
                font.pixelSize: Style.font.caption
                color: root.mutedFg
                text: (root.hostWidget && root.hostWidget.playlistLoading)
                  ? strings.t("library.loadingTracks")
                  : (root.hostWidget ? root.hostWidget.playlistError : "")
              }

              ListView {
                id: plTracksView
                width: parent.width
                height: parent.height - Style.space(34)
                clip: true
                spacing: Style.space(2)
                model: root.hostWidget ? root.hostWidget.playlistTracks : []

                delegate: Rectangle {
                  required property var modelData
                  required property int index
                  readonly property bool isCurrent: root.hostWidget && root.hostWidget.currentTrack
                    && root.hostWidget.currentTrack.id === modelData.id

                  width: plTracksView.width
                  height: Style.space(42)
                  radius: Style.cornerRadius
                  color: isCurrent ? root.activeFill : (pltMouse.containsMouse ? root.hoverFill : "transparent")

                  Row {
                    anchors.fill: parent
                    anchors.leftMargin: Style.space(8)
                    anchors.rightMargin: Style.space(6)
                    spacing: Style.space(8)

                    Column {
                      width: parent.width - Style.space(70)
                      anchors.verticalCenter: parent.verticalCenter
                      spacing: Style.space(1)

                      Text {
                        width: parent.width
                        textFormat: Text.PlainText
                        elide: Text.ElideRight
                        font.family: root.fontFamily
                        font.pixelSize: Style.font.body - 1
                        font.weight: isCurrent ? Font.DemiBold : Font.Normal
                        color: isCurrent ? root.accent : root.fg
                        text: String(modelData.title || "")
                      }
                      Text {
                        width: parent.width
                        textFormat: Text.PlainText
                        elide: Text.ElideRight
                        font.family: root.fontFamily
                        font.pixelSize: Style.font.caption - 1
                        color: root.mutedFg
                        text: String(modelData.artist || "")
                      }
                    }

                    Text {
                      width: Style.space(34)
                      anchors.verticalCenter: parent.verticalCenter
                      horizontalAlignment: Text.AlignRight
                      textFormat: Text.PlainText
                      font.family: root.fontFamily
                      font.pixelSize: Style.font.caption - 1
                      color: root.mutedFg
                      text: String(modelData.durationText || "")
                    }

                    IconBtn {
                      anchors.verticalCenter: parent.verticalCenter
                      glyph: "󰐕"
                      btnSize: Style.space(24)
                      glyphSize: Style.space(13)
                      onClicked: if (root.hostWidget) root.hostWidget.enqueueTrack(modelData)
                    }
                  }

                  MouseArea {
                    id: pltMouse
                    anchors.fill: parent
                    anchors.rightMargin: Style.space(30)
                    hoverEnabled: true
                    cursorShape: Qt.PointingHandCursor
                    onClicked: if (root.hostWidget) root.hostWidget.playQueueFrom(root.hostWidget.playlistTracks, index)
                  }
                }
              }
            }
          }

          // ---------- 2. SEARCH TAB ----------
          Column {
            anchors.fill: parent
            spacing: Style.space(8)
            visible: root.activeTab === "search"

            Row {
              width: parent.width
              spacing: Style.space(6)

              TextField {
                id: searchInput
                width: parent.width - Style.space(38)
                placeholderText: strings.t("search.placeholder")
                foreground: root.fg
                accent: root.accent
                onActiveFocusChanged: root.searchFieldFocused = activeFocus
                onAccepted: {
                  if (root.hostWidget) root.hostWidget.searchSongs(text)
                  focus = false
                }
                Keys.onEscapePressed: {
                  focus = false
                }
              }

              IconBtn {
                anchors.verticalCenter: parent.verticalCenter
                glyph: "󰍉"
                btnSize: Style.space(32)
                glyphSize: Style.space(15)
                active: root.hostWidget && root.hostWidget.searching
                onClicked: {
                  if (root.hostWidget) root.hostWidget.searchSongs(searchInput.text)
                  searchInput.focus = false
                }
              }
            }

            Text {
              width: parent.width
              visible: root.hostWidget && (root.hostWidget.searching || root.hostWidget.searchError !== "" || (root.hostWidget.searchQuery !== "" && root.hostWidget.searchResults.length === 0))
              textFormat: Text.PlainText
              font.family: root.fontFamily
              font.pixelSize: Style.font.caption
              color: root.mutedFg
              text: {
                if (!root.hostWidget) return ""
                if (root.hostWidget.searching) return strings.t("search.searching")
                if (root.hostWidget.searchError) return strings.t("search.error").arg(root.hostWidget.searchError)
                return strings.t("search.empty")
              }
            }

            ListView {
              id: searchList
              width: parent.width
              height: parent.height - Style.space(42)
              clip: true
              spacing: Style.space(2)
              model: root.hostWidget ? root.hostWidget.searchResults : []

              delegate: Rectangle {
                required property var modelData
                required property int index
                readonly property bool isCurrent: root.hostWidget && root.hostWidget.currentTrack
                  && root.hostWidget.currentTrack.id === modelData.id

                width: searchList.width
                height: Style.space(42)
                radius: Style.cornerRadius
                color: isCurrent ? root.activeFill : (srMouse.containsMouse ? root.hoverFill : "transparent")

                Row {
                  anchors.fill: parent
                  anchors.leftMargin: Style.space(8)
                  anchors.rightMargin: Style.space(6)
                  spacing: Style.space(8)

                  Column {
                    width: parent.width - Style.space(70)
                    anchors.verticalCenter: parent.verticalCenter
                    spacing: Style.space(1)

                    Text {
                      width: parent.width
                      textFormat: Text.PlainText
                      elide: Text.ElideRight
                      font.family: root.fontFamily
                      font.pixelSize: Style.font.body - 1
                      font.weight: isCurrent ? Font.DemiBold : Font.Normal
                      color: isCurrent ? root.accent : root.fg
                      text: String(modelData.title || "")
                    }
                    Text {
                      width: parent.width
                      textFormat: Text.PlainText
                      elide: Text.ElideRight
                      font.family: root.fontFamily
                      font.pixelSize: Style.font.caption - 1
                      color: root.mutedFg
                      text: String(modelData.artist || "")
                    }
                  }

                  Text {
                    width: Style.space(34)
                    anchors.verticalCenter: parent.verticalCenter
                    horizontalAlignment: Text.AlignRight
                    textFormat: Text.PlainText
                    font.family: root.fontFamily
                    font.pixelSize: Style.font.caption - 1
                    color: root.mutedFg
                    text: String(modelData.durationText || "")
                  }

                  IconBtn {
                    anchors.verticalCenter: parent.verticalCenter
                    glyph: "󰐕"
                    btnSize: Style.space(24)
                    glyphSize: Style.space(13)
                    onClicked: if (root.hostWidget) root.hostWidget.enqueueTrack(modelData)
                  }
                }

                MouseArea {
                  id: srMouse
                  anchors.fill: parent
                  anchors.rightMargin: Style.space(30)
                  hoverEnabled: true
                  cursorShape: Qt.PointingHandCursor
                  onClicked: if (root.hostWidget) root.hostWidget.playTrackWithRadio(modelData)
                }
              }
            }
          }

          // ---------- 3. QUEUE TAB ----------
          Column {
            anchors.fill: parent
            spacing: Style.space(6)
            visible: root.activeTab === "queue"

            Row {
              width: parent.width
              height: Style.space(26)

              Text {
                anchors.verticalCenter: parent.verticalCenter
                width: parent.width - Style.space(76)
                textFormat: Text.PlainText
                font.family: root.fontFamily
                font.pixelSize: Style.font.caption
                color: root.mutedFg
                text: {
                  var n = (root.hostWidget && root.hostWidget.queue) ? root.hostWidget.queue.length : 0
                  return n > 0 ? strings.t("queue.count").arg(n) : strings.t("queue.empty")
                }
              }

              Rectangle {
                anchors.verticalCenter: parent.verticalCenter
                width: Style.space(72)
                height: Style.space(24)
                radius: Style.cornerRadius
                visible: root.hostWidget && root.hostWidget.queue.length > 0
                color: clearMouse.containsMouse ? root.hoverFill : root.subtleFill

                Text {
                  anchors.centerIn: parent
                  textFormat: Text.PlainText
                  font.family: root.fontFamily
                  font.pixelSize: Style.font.caption - 1
                  color: root.mutedFg
                  text: strings.t("queue.clear")
                }

                MouseArea {
                  id: clearMouse
                  anchors.fill: parent
                  hoverEnabled: true
                  cursorShape: Qt.PointingHandCursor
                  onClicked: if (root.hostWidget) root.hostWidget.clearQueue()
                }
              }
            }

            ListView {
              id: queueView
              width: parent.width
              height: parent.height - Style.space(32)
              clip: true
              spacing: Style.space(2)
              model: root.hostWidget ? root.hostWidget.queue : []

              delegate: Rectangle {
                required property var modelData
                required property int index
                readonly property bool isCurrent: root.hostWidget && root.hostWidget.queueIndex === index

                width: queueView.width
                height: Style.space(40)
                radius: Style.cornerRadius
                color: isCurrent ? root.activeFill : (qMouse.containsMouse ? root.hoverFill : "transparent")

                Row {
                  anchors.fill: parent
                  anchors.leftMargin: Style.space(8)
                  anchors.rightMargin: Style.space(6)
                  spacing: Style.space(8)

                  Text {
                    width: Style.space(18)
                    anchors.verticalCenter: parent.verticalCenter
                    textFormat: Text.PlainText
                    font.family: root.fontFamily
                    font.pixelSize: Style.font.caption
                    color: isCurrent ? root.accent : root.mutedFg
                    text: isCurrent ? "󰐊" : String(index + 1)
                  }

                  Column {
                    width: parent.width - Style.space(62)
                    anchors.verticalCenter: parent.verticalCenter
                    spacing: Style.space(1)

                    Text {
                      width: parent.width
                      textFormat: Text.PlainText
                      elide: Text.ElideRight
                      font.family: root.fontFamily
                      font.pixelSize: Style.font.body - 1
                      font.weight: isCurrent ? Font.DemiBold : Font.Normal
                      color: isCurrent ? root.accent : root.fg
                      text: String(modelData.title || "")
                    }
                    Text {
                      width: parent.width
                      textFormat: Text.PlainText
                      elide: Text.ElideRight
                      font.family: root.fontFamily
                      font.pixelSize: Style.font.caption - 1
                      color: root.mutedFg
                      text: String(modelData.artist || "")
                    }
                  }

                  IconBtn {
                    anchors.verticalCenter: parent.verticalCenter
                    glyph: "󰅖"
                    btnSize: Style.space(24)
                    glyphSize: Style.space(12)
                    onClicked: if (root.hostWidget) root.hostWidget.removeFromQueue(index)
                  }
                }

                MouseArea {
                  id: qMouse
                  anchors.fill: parent
                  anchors.rightMargin: Style.space(30)
                  hoverEnabled: true
                  cursorShape: Qt.PointingHandCursor
                  onClicked: if (root.hostWidget) root.hostWidget.playIndex(index)
                }
              }
            }
          }
        }
      }
    }
  }
}
