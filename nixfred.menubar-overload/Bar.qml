import Quickshell
import Quickshell.Hyprland
import Quickshell.Io
import Quickshell.Wayland
import QtQuick
import QtQuick.Effects
import QtQuick.Layouts
import QtQml.Models
import qs.Commons
import qs.Commons as Commons
import qs.Ui
import "BarModel.js" as BarModel

Item {
  id: root

  // The omarchy-shell host injects omarchyPath from OMARCHY_PATH.
  property string omarchyPath: Quickshell.env("OMARCHY_PATH")
  // Injected by the host shell so bar slots can resolve enabled widgets.
  property var barWidgetRegistry: fallbackBarWidgetRegistry
  // Read-only registry view for third-party full bars; the built-in bar does
  // not otherwise need it, but declaring it keeps clone construction atomic.
  property var pluginRegistry: null
  // Injected by the host shell every time shell.json is reloaded. Holds the
  // `bar:` subtree: position, background, layout. The host owns file IO;
  // the bar just renders whatever it's handed. The bar font follows the
  // OS-level fontconfig monospace binding — it is not stored in shell.json.
  property var barConfig: ({})
  // Injected by the host shell. Used for shell-wide actions such as opening
  // settings and persisting inline widget state.
  property var shell: null
  // Manifest for the active bar option. Present for custom bars and useful for
  // diagnostics; the built-in bar does not otherwise need it.
  property var manifest: null
  QtObject {
    id: fallbackBarWidgetRegistry
    property var widgets: ({})
    property int revision: 0
    function metadataFor(id) { return null }
  }
  // Mirrors the on-disk `bar-off` flag so the user can hide the bar without
  // killing the entire shell. Hidden panels stay mapped but park off-screen
  // without an exclusion zone; updated by the FileView watcher further down.
  property bool barHidden: false
  readonly property bool sessionLocked: !!(root.shell && root.shell.sessionLocked)
  function motion(ms) { return typeof Style.duration === "function" ? Style.duration(ms) : ms }
  property string home: Quickshell.env("HOME")
  property string stateHome: home + "/.local/state"
  property string omarchyConfigDir: home + "/.config/omarchy"
  property var fallbackBarConfig: ({
    position: "top",
    background: "opaque",
    layout: { left: [], centerBegin: [], center: [], centerEnd: [], right: [] }
  })
  property var layoutConfig: fallbackBarConfig.layout
  property bool requestedTransparent: false
  property bool useTransparentForeground: false
  property bool transparent: false
  // A see-through bar that Hyprland blurs behind (the bar-glassy toggle), so
  // its theme background stays faintly. A transparent bar wins over it.
  property bool glassy: false
  // The look the blur behind the bar was last synced for. A background set by
  // editing shell.json skips the CLI, so the bar syncs Hyprland's blur itself.
  property string glassSyncedLook: ""
  // One bar surface exists per monitor and each reports into this count, so a
  // pointer crossing from one monitor's bar to another's stays counted however
  // the enter and leave interleave. A single shared bool would be left false by
  // whichever event landed last.
  property int barHoverCount: 0
  // True while the pointer is over any bar, widgets included.
  readonly property bool barHovered: barHoverCount > 0
  // The indicator peek, open while the pointer is on any bar. Plugins read it
  // by this name through their bar API.
  property bool centerSectionRevealHeld: false
  property bool centerHoverRevealSuppressed: false
  property string position: "top"
  // Resolves through fontconfig at paint time (Style.font.family defaults
  // to "monospace"), so changing the system font (via `omarchy-font-set`)
  // updates the bar without a reload.
  property string fontFamily: Style.font.family
  // Bound to the central Color singleton so the bar tracks shell.toml's
  // [bar] section. Property names kept for the rest of this file's bindings.
  property color themeForeground: Commons.Color.bar.text
  property color themeContrastForeground: Commons.Color.background
  property color transparentForeground: Commons.Color.bar.text
  property color foreground: themeForeground
  property color barForeground: useTransparentForeground ? transparentForeground : themeForeground
  property bool foregroundAnimationEnabled: true
  property color background: Commons.Color.bar.background
  readonly property color glassBackground: Qt.rgba(background.r, background.g, background.b, Math.min(background.a, 0.35))
  property color urgent: Commons.Color.bar.active

  // A theme change cross-fades the bar's colors. Cycling the background
  // between opaque, glassy and clear jumps, text color included.
  Behavior on barForeground { enabled: root.foregroundAnimationEnabled; ColorAnimation { duration: root.motion(250); easing.type: Easing.OutCubic } }
  Behavior on background { ColorAnimation { duration: root.motion(250); easing.type: Easing.OutCubic } }
  Behavior on urgent { ColorAnimation { duration: root.motion(250); easing.type: Easing.OutCubic } }
  property var tooltipTarget: null
  property var pendingTooltipTarget: null
  property string tooltipText: ""
  property string pendingTooltipText: ""
  property bool tooltipShown: false
  property int tooltipRequest: 0
  property var activePopout: null
  // Where the open panel's card stands, and in which section of the bar, so
  // a panel taking over in the same section can start its card from there.
  property var popoutCard: null

  // The section a panel's widget sits in, the center's pieces counted as one,
  // as keyboard switching between panels counts them.
  function popoutSectionOf(owner) {
    for (var i = 0; i < moduleSlots.length; i++) {
      var slot = moduleSlots[i]
      if (slot && slot.activeItem === owner) return BarModel.navigationRegions(slot.region).join(" ")
    }
    return ""
  }

  // Reported by the open panel. Only a screen name and four numbers are kept,
  // whoever reports them; the section comes from the bar's own layout.
  function notePopoutCard(card) {
    popoutCard = card ? { screen: String(card.screen || ""), section: popoutSectionOf(activePopout),
                          x: Number(card.x) || 0, y: Number(card.y) || 0,
                          width: Number(card.width) || 0, height: Number(card.height) || 0 } : null
  }

  // The last card, copied, for a panel taking over in the same section: one
  // switching across the bar opens fresh instead of flying the card over it.
  function popoutCardFor(owner) {
    var card = popoutCard
    if (!card || !card.section || card.section !== popoutSectionOf(owner)) return null
    return { screen: card.screen, x: card.x, y: card.y, width: card.width, height: card.height }
  }
  // A widget is being dragged that could go into the tray section, so the
  // tray's drawer opens to show where.
  readonly property bool traySectionDragActive: !!barDragSource && !barDragSource.hostsTraySection
  // An open panel from a widget in the tray section keeps the tray's drawer
  // open, so the panel's widget stays on screen under it.
  readonly property bool traySectionPopoutOpen: {
    var owner = activePopout
    if (!owner) return false
    for (var i = 0; i < moduleSlots.length; i++) {
      var slot = moduleSlots[i]
      if (slot && slot.activeItem === owner) return slot.region === "tray"
    }
    return false
  }
  property var barDragSource: null
  // Where the dragged widget would land: { slot, after } beside a widget, or
  // { region, after } at an end of a section (see BarModel.centerDropTarget
  // and BarModel.traySectionDropTarget).
  property var barDragTarget: null
  readonly property string barDragRegion: barDragTarget ? (barDragTarget.slot ? barDragTarget.slot.region : barDragTarget.region) : ""
  // Where room is open for the dragged widget (BarModel.dropRoom), and that
  // room's length along the bar.
  property var barDragRoom: null
  property real barDragExtent: 0
  // The room as the dragged widget's ghost draws it: its length along the
  // bar, and across it the widget's own size, as its spacers have.
  readonly property real barDragGhostWidth: vertical ? (barDragSource ? barDragSource.widgetWidth : 0) : barDragExtent
  readonly property real barDragGhostHeight: vertical ? barDragExtent : (barDragSource ? barDragSource.widgetHeight : 0)
  // How much of the room each place holds, keyed "region:index"
  // (BarModel.fadeShares), and so its length there in whole pixels
  // (BarModel.roomLengths). The places holding some of it, as one string,
  // change only as a place opens or closes, so a section's rows aren't worked
  // out again on every frame of a move. The dragged widget's own place is
  // `barDragHome`, where it keeps its room in its slot.
  property var barDragShares: ({})
  readonly property var barDragLengths: BarModel.roomLengths(barDragExtent, barDragShares)
  readonly property string barDragPlaces: Object.keys(barDragShares).filter(function(place) { return barDragShares[place] > 0 }).sort().join(",")
  property string barDragHome: ""
  // The keys each section showed as the drag started (layoutWidgets). They
  // hold while no widget moves about.
  property string barDragKeys: ""
  // The spacers a drag has put in the sections, where a released widget can
  // land (DragSpacer).
  property var dragSpacers: []
  // A released widget's ghost gliding from the pointer to where it lands
  // (settleBarDrag), and how far along it is.
  property var barSettle: null
  property real barSettleProgress: 0
  property var barDragWindow: null
  property var barDragScreen: null
  property url barDragImageUrl: ""
  property real barDragSceneX: 0
  property real barDragSceneY: 0
  property real barDragScreenX: 0
  property real barDragScreenY: 0
  property real barDragOffsetX: 0
  property real barDragOffsetY: 0
  // True once the drag has pulled far enough off the bar that letting go
  // removes the widget instead of moving it. Its room closes meanwhile, as
  // though it were gone already (fadeDragRoom).
  property bool barDragRemoveArmed: false
  // Pulling a widget this far past the bar arms its removal. Generous enough
  // that overshooting a drop keeps reading as a move.
  readonly property real barDragRemoveDistance: Style.spaceReal(48)
  // A widget let go of past that, until its entry is written out of the
  // layout once its poof has played: { key, region, id }.
  property var barRemoval: null
  // The poof a removed widget vanishes in, while it plays: { screen, x, y,
  // width, height, image, seed }, the ghost as it was let go (its center,
  // size and picture) and a seed that lays each poof out a little
  // differently.
  property var barPoof: null
  property bool barMoveActive: false
  property string barMoveCandidate: ""
  property var barMoveWindow: null
  property var barMoveScreen: null
  property var clickTargets: []
  // Every widget's place on every bar surface (ModuleSlot), and every widget
  // itself (WidgetHost), which its slot borrows from its surface's pool.
  property var moduleSlots: []
  property var widgetHosts: []
  property var centerBoxes: []
  property var pluginBarApis: ({})
  // target -> { target, pluginId, clickTarget, popout }. Keyed by object so a
  // registration edits one entry in place instead of copying and rescanning an
  // array in QML; Qt's Map still finds a key by a native linear scan.
  readonly property var pluginObjectOwners: new Map()
  property bool pluginBarApiSyncQueued: false

  // ------------------------------------------------------------- carousel
  //
  // MenuBar Overload: the Omarchy bar engine with an endless, dock-magnified
  // carousel on the left and right sections (see README.md).
  //
  // The left and right sections are strips that scroll inside the room the
  // center sections leave. A strip whose widgets fit is laid out flat and
  // stays dormant. One that overflows becomes an endless ring: widgets that
  // do not fit stay mounted (timers, IPC and services keep running) and sit
  // past the edge of a clipped viewport until the ring scrolls them in, and
  // the widgets under the pointer swell and tilt like a dock. The center
  // never scrolls.
  //
  // What is shared across monitors is the distance from home, in pixels:
  // zero on every screen means home, whatever each screen's viewport makes
  // home in absolute terms. Each deck adds its own home offset and eases
  // toward that on its own.
  property var decks: []
  property var pinWells: []
  property var deltas: ({ left: 0, right: 0 })
  // A strip a click has held in place (it will not drift home).
  property var holds: ({ left: false, right: false })
  property var lastScrollAt: ({ left: 0, right: 0 })
  readonly property var carouselConfig: Util.isPlainObject(barConfig) && Util.isPlainObject(barConfig.carousel) ? barConfig.carousel : ({})
  readonly property bool wheelScrolling: carouselConfig.wheel !== false
  readonly property bool invertWheel: carouselConfig.invertWheel === true
  // Pixels one wheel notch scrolls.
  readonly property real scrollStep: carouselConfig.step === undefined ? Style.space(64) : Math.max(4, Number(carouselConfig.step) || 0)
  readonly property int scrollAnimationMs: carouselConfig.animation === undefined ? 240 : Math.max(0, Number(carouselConfig.animation) || 0)
  readonly property int returnAfter: carouselConfig.returnAfter === undefined ? 6 : Math.max(0, Number(carouselConfig.returnAfter) || 0)
  // Dock magnification: extra scale under the pointer, its reach, and the
  // 3D tilt at the edge of that reach.
  readonly property real magnify: carouselConfig.magnify === undefined ? 0.35 : Math.max(0, Number(carouselConfig.magnify) || 0)
  readonly property real magnifyRadius: carouselConfig.radius === undefined ? Style.space(84) : Math.max(1, Number(carouselConfig.radius) || 1)
  readonly property real tilt: carouselConfig.tilt === undefined ? 16 : Math.max(0, Number(carouselConfig.tilt) || 0)
  readonly property bool edgeHints: carouselConfig.edgeHints !== false
  readonly property int carouselGap: Style.space(8)
  readonly property int loopGap: Style.space(14)
  readonly property int edgeHintWidth: Style.space(16)
  readonly property string version: "0.11.0"
  property int pointerCount: 0
  property var pendingSummon: null

  function isScrollingRegion(region) { return region === "left" || region === "right" }
  function deltaOf(region) { return Number(deltas[region]) || 0 }
  function isHeld(region) { return holds[region] === true }

  // Each side has three zones. Entries with `"zone": "outer"` sit fixed at
  // the bar's corner (the launcher and workspaces, the bell and power);
  // entries with `"zone": "inner"` sit fixed beside the center content
  // (Burn Bar and Beatdeck, left of the indicators and clock); everything
  // else rides the carousel strip between them. `omarchy bar set <id> zone
  // outer|inner` flags one, and so does dropping it into a zone. (`pinned`
  // is not used: the tray keeps its pinned icon ids under that key.)
  function pinKind(entry) { return BarModel.pinKind(entry) }

  // The zone of a widget by its key (layoutWidgets), "outer", "inner" or "".
  function zoneOf(key) { return pinKind(layoutWidgets.entries[key]) }

  // The widget ids pinned in each zone of a section, for the IPC status.
  function pinnedIdsFor(region) {
    var out = { outer: [], inner: [] }
    var keys = layoutWidgets.sections[region] || []
    for (var i = 0; i < keys.length; i++) {
      var kind = zoneOf(keys[i])
      if (kind) out[kind].push(entryId(layoutWidgets.entries[keys[i]]))
    }
    return out
  }

  // The key a drag room's place is filed under: a place in a section, and
  // for the left and right sections the zone it is in, since each zone is a
  // list of its own and shows its own spacer (see ModuleList).
  function roomPlaceKey(room) {
    return room ? room.region + (room.zone ? "/" + room.zone : "") + ":" + room.index : ""
  }

  function registerDeck(deck) {
    if (!deck || decks.indexOf(deck) !== -1) return
    var next = decks.slice()
    next.push(deck)
    decks = next
  }

  function unregisterDeck(deck) {
    decks = decks.filter(function(item) { return item !== deck })
  }

  function registerPinWell(well) {
    if (!well || pinWells.indexOf(well) !== -1) return
    var next = pinWells.slice()
    next.push(well)
    pinWells = next
  }

  function unregisterPinWell(well) {
    pinWells = pinWells.filter(function(item) { return item !== well })
  }

  // The deck for a region, preferring the copy on `window` (each monitor has
  // its own bar) and falling back to the first built one for IPC callers.
  function deckFor(region, window) {
    var fallback = null
    for (var i = 0; i < decks.length; i++) {
      var deck = decks[i]
      if (!deck || deck.region !== region || !deck.built) continue
      if (window && sameWindow(targetWindow(deck), window)) return deck
      if (!fallback || (!fallback.overflowing && deck.overflowing)) fallback = deck
    }
    return window ? null : fallback
  }

  function setDelta(region, value, byUser) {
    if (!isScrollingRegion(region)) return false
    var next = Number(value)
    if (!isFinite(next)) return false
    var stamp = Util.cloneJson(lastScrollAt)
    stamp[region] = Date.now()
    lastScrollAt = stamp
    // Scrolling again releases a click's hold; the strip drifts home once idle.
    if (byUser) setHeld(region, false)
    if (Math.abs(next - deltaOf(region)) < 0.01) return false
    var copy = Util.cloneJson(deltas)
    copy[region] = next
    deltas = copy
    return true
  }

  function scrollBy(region, pixels, sourceDeck) {
    var deck = sourceDeck || deckFor(region)
    if (!deck || !deck.overflowing || !isFinite(pixels) || !pixels) return false
    var next = deltaOf(region) + pixels
    if (deck.panning)
      next = BarModel.panOffset(deck.targetOffset, pixels, deck.total - deck.viewport) - deck.homeOffset
    return setDelta(region, next, true)
  }

  // Clear stale state only once the last overflowing screen has settled.
  function resetFlatStrips() {
    for (var region of ["left", "right"]) {
      var deck = deckFor(region)
      if ((!deck || !deck.overflowing) && (deltaOf(region) || isHeld(region)))
        scrollHome(region, true)
    }
  }

  function isHome(region) {
    var deck = deckFor(region)
    if (!deck || !deck.overflowing) return true
    return Math.abs(deltaOf(region)) < 0.5
  }

  // Home is delta zero on every screen; each deck takes the short way round
  // its own ring to get there (see ScrollDeck.onTargetOffsetChanged).
  function scrollHome(region, byUser) {
    if (!isScrollingRegion(region)) return false
    return setDelta(region, 0, byUser === true)
  }

  function setHeld(region, value) {
    if (!isScrollingRegion(region) || isHeld(region) === (value === true)) return
    var copy = Util.cloneJson(holds)
    copy[region] = value === true
    holds = copy
  }

  // A click on a scrolled strip keeps it where you left it.
  function holdFromClick(region) {
    if (isScrollingRegion(region) && !isHome(region)) setHeld(region, true)
  }

  // Wheel down or swipe right moves the widgets right to left, wheel up or
  // swipe left moves them back. Touchpads report pixel deltas and scroll by
  // exactly that; a mouse wheel notch scrolls `scrollStep` pixels.
  function scrollWheel(region, wheel, sourceDeck) {
    if (!wheelScrolling || !isScrollingRegion(region) || (wheel.modifiers & Qt.ControlModifier)) return false
    var deck = sourceDeck || deckFor(region)
    if (!deck || !deck.overflowing) return false
    var pixels = 0
    if (wheel.pixelDelta && (wheel.pixelDelta.x !== 0 || wheel.pixelDelta.y !== 0)) {
      pixels = -(wheel.pixelDelta.y !== 0 ? wheel.pixelDelta.y : wheel.pixelDelta.x)
    } else {
      var delta = wheel.angleDelta.y !== 0 ? wheel.angleDelta.y : wheel.angleDelta.x
      pixels = -delta / 120 * scrollStep
    }
    if (invertWheel) pixels = -pixels
    if (pixels === 0) return true
    scrollBy(region, deck.stepFor(pixels), deck)
    return true
  }

  function slotForItem(item) {
    if (!item) return null
    for (var i = 0; i < moduleSlots.length; i++) {
      if (moduleSlots[i] && moduleSlots[i].activeItem === item) return moduleSlots[i]
    }
    return null
  }

  function carouselStatus() {
    var out = { version: version }
    var regions = ["left", "right"]
    for (var i = 0; i < regions.length; i++) {
      var region = regions[i]
      var deck = deckFor(region)
      out[region] = {
        overflowing: deck ? deck.overflowing : false,
        offset: Math.round(deltaOf(region)),
        home: isHome(region),
        held: isHeld(region),
        hidden: deck ? deck.hiddenCount : 0,
        released: deck ? deck.released : 0,
        pinned: pinnedIdsFor(region),
        viewport: deck ? Math.round(deck.viewport) : 0,
        total: deck ? Math.round(deck.total) : 0
      }
    }
    out.wheel = wheelScrolling
    out.invertWheel = invertWheel
    out.step = Math.round(scrollStep)
    out.animation = scrollAnimationMs
    out.returnAfter = returnAfter
    out.magnify = magnify
    out.radius = Math.round(magnifyRadius)
    out.tilt = tilt
    out.edgeHints = edgeHints
    return out
  }

  // Drift home after `returnAfter` idle seconds unless the strip was pinned
  // by a click, the pointer is on the bar, a drag is live or a panel is open.
  Timer {
    interval: 1000
    repeat: true
    running: root.returnAfter > 0
    onTriggered: {
      if (root.pointerCount > 0 || root.barDragSource || root.activePopout) return
      var now = Date.now()
      var regions = ["left", "right"]
      for (var i = 0; i < regions.length; i++) {
        var region = regions[i]
        if (root.isHome(region) || root.isHeld(region)) continue
        if (now - Number(root.lastScrollAt[region] || 0) >= root.returnAfter * 1000) root.scrollHome(region, false)
      }
    }
  }

  // A summoned panel whose widget is off the strip opens once the scroll has
  // landed, so its popup anchors to where the widget ends up.
  Timer {
    id: summonTimer
    interval: root.scrollAnimationMs + 60
    onTriggered: {
      var item = root.pendingSummon
      root.pendingSummon = null
      if (item && typeof item.open === "function") item.open()
    }
  }

  IpcHandler {
    target: "menubar-overload"

    function scroll(region: string, pixels: real): string {
      root.scrollBy(region, pixels)
      return String(Math.round(root.deltaOf(region)))
    }
    function home(region: string): string {
      if (region === "" || region === "all") { root.scrollHome("left", true); root.scrollHome("right", true) }
      else root.scrollHome(region, true)
      return "ok"
    }
    function hold(region: string, value: string): string {
      root.setHeld(region, value === "true" || value === "on" || value === "1")
      return root.isHeld(region) ? "held" : "released"
    }
    function status(): string { return JSON.stringify(root.carouselStatus()) }
  }

  // Per-screen bar scale. `bar.screenScale` maps a screen's connector name ("HDMI-A-1")
  // or its model ("C49RG9x") to a factor; unset or 1 leaves that screen alone. The bar
  // on a scaled screen is laid out at the normal size in a space 1/factor larger and
  // drawn at `factor`: a narrow screen holds more before the strips overflow, nothing
  // collides, and the panel is `factor` as thick. Every other screen is untouched.
  readonly property var screenScaleConfig: Util.isPlainObject(barConfig) && Util.isPlainObject(barConfig.screenScale) ? barConfig.screenScale : ({})
  function screenScaleFor(screen) {
    if (!screen) return 1
    var raw = screenScaleConfig[String(screen.name || "")]
    if (raw === undefined) raw = screenScaleConfig[String(screen.model || "")]
    var n = Number(raw)
    if (!isFinite(n) || n <= 0) return 1
    return Math.max(0.4, Math.min(3, n))
  }

  Component {
    id: pluginBarApiComponent
    PluginBarApi { }
  }

  function publicLayoutConfig() {
    return JSON.parse(JSON.stringify(root.layoutConfig || {}))
  }

  function bindPluginBarApi(api) {
    if (!api) return
    api.foreground = Qt.binding(function() { return root.foreground })
    api.barForeground = Qt.binding(function() { return root.barForeground })
    api.background = Qt.binding(function() { return root.background })
    api.urgent = Qt.binding(function() { return root.urgent })
    api.fontFamily = Qt.binding(function() { return root.fontFamily })
    api.position = Qt.binding(function() { return root.position })
    api.vertical = Qt.binding(function() { return root.vertical })
    api.barSize = Qt.binding(function() { return root.barSize })
    api.transparent = Qt.binding(function() { return root.transparent })
    api.foregroundAnimationEnabled = Qt.binding(function() { return root.foregroundAnimationEnabled })
    // Bind only capabilities advertised by the running shell. The peek API
    // disappeared in 4.6, and older shells predate tray sections and cards.
    if ("barHidden" in api) api.barHidden = Qt.binding(function() { return root.barHidden })
    if ("sessionLocked" in api) api.sessionLocked = Qt.binding(function() { return root.sessionLocked })
    if ("centerSectionRevealHeld" in api) api.centerSectionRevealHeld = Qt.binding(function() { return root.centerSectionRevealHeld })
    if ("_centerHoverRevealSuppressed" in api) {
      api._centerHoverRevealSuppressed = Qt.binding(function() { return root.centerHoverRevealSuppressed })
      api._setCenterHoverRevealSuppressed = function(value) { root.setCenterHoverRevealSuppressed(value) }
    }
    if ("traySectionDragActive" in api) api.traySectionDragActive = Qt.binding(function() { return root.traySectionDragActive })
    if ("traySectionPopoutOpen" in api) api.traySectionPopoutOpen = Qt.binding(function() { return root.traySectionPopoutOpen })
    if ("_notePopoutCard" in api) api._notePopoutCard = function(card) { root.notePopoutCard(card) }
    if ("_popoutCardFor" in api) api._popoutCardFor = function(owner) { return root.popoutCardFor(owner) }
    root.syncPluginBarApiObjects(api)
  }

  // Each api keeps its own detached copy of the layout. A flush serialises
  // the layout once and passes the string in so it is not re-serialised for
  // every plugin.
  function syncPluginBarApiObjects(api, layoutSnapshot) {
    if (!api) return
    api.activePopout = root.pluginOwnsBarObject(api.pluginId, root.activePopout)
      ? root.activePopout : (root.activePopout ? api.foreignPopoutMarker : null)
    api.clickTargets = root.pluginClickTargets(api.pluginId)
    api.layoutConfig = layoutSnapshot !== undefined
      ? JSON.parse(layoutSnapshot) : root.publicLayoutConfig()
  }

  function pluginObjectRecord(target) {
    return target ? (pluginObjectOwners.get(target) || null) : null
  }

  function markPluginObject(pluginId, target, role) {
    var key = String(pluginId || "")
    if (!key || !target) return false
    var record = root.pluginObjectRecord(target)
    if (record && record.pluginId !== key) return false
    if (!record) {
      record = { target: target, pluginId: key, clickTarget: false, popout: false }
      pluginObjectOwners.set(target, record)
    }
    record[role] = true
    return true
  }

  function unmarkPluginObject(pluginId, target, role) {
    var key = String(pluginId || "")
    var record = root.pluginObjectRecord(target)
    if (!record || record.pluginId !== key) return
    record[role] = false
    if (!record.clickTarget && !record.popout) pluginObjectOwners.delete(target)
  }

  function pluginOwnsBarObject(pluginId, target) {
    var record = target ? root.pluginObjectRecord(target) : null
    return !!record && record.pluginId === String(pluginId || "")
  }

  function pluginClickTargets(pluginId) {
    var out = []
    for (var i = 0; i < root.clickTargets.length; i++) {
      var target = root.clickTargets[i]
      if (root.pluginOwnsBarObject(pluginId, target)) out.push(target)
    }
    return out
  }

  // Every click target registration, popout change and layout change used to
  // resync every plugin api synchronously. Startup alone is hundreds of
  // registrations, each walking every api and every target, so coalesce them
  // into one resync per event-loop turn (as onWidgetHostsChanged already does
  // for prunePluginBarApis). bindPluginBarApi still syncs a brand-new api
  // directly so a widget never sees an empty api on its first read.
  function schedulePluginBarApiSync() {
    if (pluginBarApiSyncQueued) return
    pluginBarApiSyncQueued = true
    Qt.callLater(root.syncAllPluginBarApiObjects)
  }

  function syncAllPluginBarApiObjects() {
    pluginBarApiSyncQueued = false
    var layoutSnapshot = JSON.stringify(root.layoutConfig || {})
    for (var id in pluginBarApis) {
      var api = pluginBarApis[id]
      if (api) root.syncPluginBarApiObjects(api, layoutSnapshot)
    }
  }

  function registerPluginClickTarget(pluginId, target) {
    if (!root.markPluginObject(pluginId, target, "clickTarget")) return
    root.registerClickTarget(target)
  }

  function unregisterPluginClickTarget(pluginId, target) {
    if (!root.pluginOwnsBarObject(pluginId, target)) return
    root.unregisterClickTarget(target)
    root.unmarkPluginObject(pluginId, target, "clickTarget")
  }

  // A plugin may read api.activePopout right after asking for its popout, so
  // its own api is brought up to date inline; everyone else waits for the
  // coalesced resync.
  function requestPluginPopout(pluginId, owner) {
    if (!root.markPluginObject(pluginId, owner, "popout")) return
    root.requestPopout(owner)
    root.syncPluginBarApiObjects(pluginBarApis[String(pluginId || "")])
  }

  function releasePluginPopout(pluginId, owner) {
    if (!root.pluginOwnsBarObject(pluginId, owner)) return
    root.releasePopout(owner)
    root.unmarkPluginObject(pluginId, owner, "popout")
    root.syncPluginBarApiObjects(pluginBarApis[String(pluginId || "")])
  }

  function pluginBarApiFor(pluginId, moduleName, registered) {
    var key = String(pluginId || "")
    if (!key) return null

    var pluginShell = null
    if (registered && root.shell && typeof root.shell.pluginShellForId === "function") {
      // Only the trusted built-in bar receives ShellRoot and can request a
      // service-capable facade for the widget it is instantiating.
      pluginShell = root.shell.pluginShellForId(moduleName)
    } else if (root.shell && typeof root.shell.pluginShellForBarEntry === "function") {
      // Replacement bars receive a service-less entry facade. Giving an
      // untrusted bar a generic facade factory would let it retrieve another
      // third-party plugin's live service object.
      pluginShell = root.shell.pluginShellForBarEntry(key, moduleName)
    }

    if (pluginBarApis[key]) {
      pluginBarApis[key].shell = pluginShell
      return pluginBarApis[key]
    }

    var api = pluginBarApiComponent.createObject(null, {
      pluginId: key,
      moduleName: String(moduleName || ""),
      shell: pluginShell,
      _showTooltip: function(target, text) { root.showTooltip(target, text) },
      _hideTooltip: function(target) { root.hideTooltip(target) },
      _registerClickTarget: function(target) { root.registerPluginClickTarget(key, target) },
      _unregisterClickTarget: function(target) { root.unregisterPluginClickTarget(key, target) },
      _requestPopout: function(owner) { root.requestPluginPopout(key, owner) },
      _releasePopout: function(owner) { root.releasePluginPopout(key, owner) },
      _switchPanelFrom: function(owner, direction) { return root.switchPanelFrom(owner, direction) },
      _targetBelongsToWindow: function(target, window) { return root.targetBelongsToWindow(target, window) },
      _moduleWidgets: function(requestedId) {
        return String(requestedId || "") === String(moduleName || "")
          ? root.moduleWidgets(moduleName) : []
      },
      _run: function(command) { root.run(command) }
    })
    if (!api) return null
    root.bindPluginBarApi(api)

    var next = ({})
    for (var id in pluginBarApis) next[id] = pluginBarApis[id]
    next[key] = api
    pluginBarApis = next
    return api
  }

  function pluginBarApiUsed(pluginId) {
    for (var i = 0; i < widgetHosts.length; i++) {
      var host = widgetHosts[i]
      if (host && host.pluginApiId === pluginId) return true
    }
    return false
  }

  function releasePluginObjects(pluginId) {
    var owned = Array.from(pluginObjectOwners.values())
    for (var i = 0; i < owned.length; i++) {
      var record = owned[i]
      if (!record || record.pluginId !== pluginId) continue
      if (record.clickTarget) root.unregisterClickTarget(record.target)
      if (record.popout && root.activePopout === record.target) root.releasePopout(record.target)
      pluginObjectOwners.delete(record.target)
    }
  }

  function prunePluginBarApis() {
    var next = ({})
    for (var id in pluginBarApis) {
      var api = pluginBarApis[id]
      if (root.pluginBarApiUsed(id)) {
        next[id] = api
        continue
      }
      root.releasePluginObjects(id)
      if (api && typeof api.destroy === "function") api.destroy()
    }
    pluginBarApis = next
  }

  onActivePopoutChanged: schedulePluginBarApiSync()
  onClickTargetsChanged: schedulePluginBarApiSync()
  onLayoutConfigChanged: schedulePluginBarApiSync()
  // A layout written from elsewhere that moves widgets about mid-drag leaves
  // the drag's room in the wrong places, so the drag lets go and the layout
  // stands as written. A widget whose settings change keeps its key
  // (BarModel.layoutWidgets), so that alone leaves the drag be. Later, since
  // the change is still reaching the sections' models.
  onLayoutWidgetsChanged: {
    if (barDragSource && JSON.stringify(layoutWidgets.sections) !== barDragKeys) Qt.callLater(clearBarDrag)
    if (layoutWidgets.added.left || layoutWidgets.added.right) revealAdded.restart()
  }

  // Wait for the new widget to mount and report its width. Startup, resizes
  // and pin changes reuse keys and leave the current view alone.
  Timer {
    id: revealAdded
    interval: 150
    onTriggered: {
      if (root.barDragSource) return
      for (var side of ["left", "right"]) {
        var key = root.layoutWidgets.added[side]
        var deck = root.deckFor(side)
        if (!key || !deck || !deck.overflowing || root.isHeld(side)) continue
        var i = deck.rowIndexOf(key)
        if (i >= 0 && deck.measured[i] > 0 && !deck.view.shown[i])
          root.setDelta(side, deck.offsetToReveal(i) - deck.homeOffset, false)
      }
    }
  }
  onWidgetHostsChanged: Qt.callLater(prunePluginBarApis)

  Component.onDestruction: {
    for (var id in pluginBarApis) {
      root.releasePluginObjects(id)
      if (pluginBarApis[id] && typeof pluginBarApis[id].destroy === "function")
        pluginBarApis[id].destroy()
    }
    pluginBarApis = ({})
  }

  function registerClickTarget(target) {
    if (!target || clickTargets.indexOf(target) !== -1) return
    var next = clickTargets.slice()
    next.push(target)
    clickTargets = next
  }

  function unregisterClickTarget(target) {
    var next = clickTargets.filter(function(item) { return item !== target })
    clickTargets = next
  }

  function registerModuleSlot(slot) {
    if (!slot || moduleSlots.indexOf(slot) !== -1) return
    var next = moduleSlots.slice()
    next.push(slot)
    moduleSlots = next
  }

  function unregisterModuleSlot(slot) {
    var next = moduleSlots.filter(function(item) { return item !== slot })
    moduleSlots = next
  }

  function registerWidgetHost(host) {
    if (!host || widgetHosts.indexOf(host) !== -1) return
    widgetHosts = widgetHosts.concat([host])
  }

  function unregisterWidgetHost(host) {
    widgetHosts = widgetHosts.filter(function(item) { return item !== host })
  }

  function registerCenterBox(box) {
    if (!box || centerBoxes.indexOf(box) !== -1) return
    centerBoxes = centerBoxes.concat([box])
  }

  function unregisterCenterBox(box) {
    centerBoxes = centerBoxes.filter(function(item) { return item !== box })
  }

  // The center box drawn on a bar surface. Each surface declares one in the
  // middle of the bar and one beside the right section, and draws one of them.
  function centerBoxFor(window) {
    for (var i = 0; i < centerBoxes.length; i++) {
      var box = centerBoxes[i]
      if (box && box.active && root.sameWindow(box.window, window)) return box
    }
    return null
  }

  // Where a drop lands in the box, in scene coordinates. During a drag it
  // takes in any room the box has opened for the dragged widget, so a drop
  // that lands in the box keeps landing there until the pointer leaves that
  // room, and it reaches the bar's thickness at least, so an empty box,
  // which takes no room, can still be hit.
  function centerBoxDropRect(box) {
    if (!box) return null
    try {
      var rect = box.mapToItem(null, 0, 0, box.width, box.height)
      return BarModel.centerDropZone(rect, root.vertical ? rect.width : rect.height, root.vertical)
    } catch (e) {
      return null
    }
  }

  function debugBarGeometry() {
    var out = []
    for (var i = 0; i < moduleSlots.length; i++) {
      var slot = moduleSlots[i]
      if (!slot || !slot.activeItem) continue
      var point = { x: slot.x, y: slot.y }
      try {
        point = slot.mapToItem(null, 0, 0)
      } catch (e) {
      }
      out.push({
        id: slot.moduleName,
        section: slot.region,
        x: Math.round(point.x),
        y: Math.round(point.y),
        width: Math.round(slot.width),
        height: Math.round(slot.height),
        visible: slot.visible === true && slot.width > 0 && slot.height > 0,
        shown: slot.shown === true,
        scrolling: slot.deck !== null,
        itemVisible: slot.activeItem.visible === true,
        itemWidth: Math.round(slot.activeItem.implicitWidth || 0),
        itemHeight: Math.round(slot.activeItem.implicitHeight || 0)
      })
    }
    return out
  }

  function targetWindow(target) {
    return target && target.QsWindow ? target.QsWindow.window : null
  }

  function targetBelongsToWindow(target, window) {
    return !!target && !!window && targetWindow(target) === window
  }

  function slotWindow(slot) {
    if (!slot) return null
    return targetWindow(slot.activeItem) || targetWindow(slot)
  }

  function sameScreen(left, right) {
    if (!left || !right) return false
    if (left === right) return true
    return !!left.name && !!right.name && left.name === right.name
  }

  function sameWindow(left, right) {
    if (!left || !right) return false
    if (left === right) return true
    return sameScreen(left.screen, right.screen)
  }

  function targetTooltipHovered(target) {
    return !!target && target.visible !== false && target.opacity !== 0 && target.tooltipHovered === true
  }

  function clearTooltip() {
    tooltipTimer.stop()
    if (tooltipShown) tooltipWarmTimer.restart()
    pendingTooltipTarget = null
    pendingTooltipText = ""
    tooltipTarget = null
    tooltipText = ""
    tooltipShown = false
  }

  function clearBarDrag() {
    barDragSource = null
    barDragWindow = null
    barDragScreen = null
    barDragImageUrl = ""
    barDragTarget = null
    barDragRoom = null
    barDragExtent = 0
    barDragKeys = ""
    barDragRemoveArmed = false
    barDragRegrab.stop()
    barSettle = null
    barSettleAnimation.stop()
    // The room closes at once: a drop now fills it, and anything else is
    // already back in place.
    barDragShares = {}
    barDragHome = ""
    roomFader.stop()
    barDragSceneX = 0
    barDragSceneY = 0
    barDragScreenX = 0
    barDragScreenY = 0
    barDragOffsetX = 0
    barDragOffsetY = 0
  }

  function windowScreenPoint(scenePoint, window) {
    var x = scenePoint ? scenePoint.x : 0
    var y = scenePoint ? scenePoint.y : 0
    if (!window || !window.screen) return { x: x, y: y }

    if (root.position === "bottom")
      y += Math.max(0, window.screen.height - window.height)
    else if (root.position === "right")
      x += Math.max(0, window.screen.width - window.width)

    return { x: x, y: y }
  }

  function barDragScreenPoint(scenePoint) {
    return windowScreenPoint(scenePoint, barDragWindow)
  }

  // Split the screen along its diagonals (in normalized space, so widescreens
  // don't bias toward left/right): whichever triangle holds the cursor names
  // the candidate edge.
  function nearestScreenEdge(point, screen) {
    var nx = screen.width > 0 ? Util.clamp(point.x / screen.width, 0, 1) : 0.5
    var ny = screen.height > 0 ? Util.clamp(point.y / screen.height, 0, 1) : 0.5

    var edge = "top"
    var best = ny
    if (1 - ny < best) { edge = "bottom"; best = 1 - ny }
    if (nx < best) { edge = "left"; best = nx }
    if (1 - nx < best) { edge = "right"; best = 1 - nx }
    return edge
  }

  function beginBarMove(window) {
    barMoveWindow = window
    barMoveScreen = window ? window.screen : null
    barMoveCandidate = position
    barMoveActive = true
  }

  function updateBarMove(screenPoint) {
    if (!barMoveActive || !barMoveScreen) return
    barMoveCandidate = nearestScreenEdge(screenPoint, barMoveScreen)
  }

  function clearBarMove() {
    barMoveActive = false
    barMoveCandidate = ""
    barMoveWindow = null
    barMoveScreen = null
  }

  function finishBarMove() {
    var edge = barMoveCandidate
    if (!barMoveActive || !edge || edge === position) {
      clearBarMove()
      return
    }

    clearBarMove()
    setBarPosition(edge)
  }

  function setBarPosition(value) {
    var next = normalizePosition(value)
    if (root.shell && typeof root.shell.mutateShellConfig === "function") {
      root.shell.mutateShellConfig(function(config) {
        if (!Util.isPlainObject(config.bar)) config.bar = {}
        config.bar.position = next
      })
    } else {
      root.position = next
    }
  }

  // A copy of the widget for its ghost and its room to show. A widget that
  // changes size mid-drag is copied again, keeping the last copy until then.
  function captureBarDragGhost(slot) {
    var item = slot && slot.activeItem ? slot.activeItem : null
    if (!item || typeof item.grabToImage !== "function") return

    var grabWidth = Math.max(1, Math.ceil(slot.widgetWidth))
    var grabHeight = Math.max(1, Math.ceil(slot.widgetHeight))
    item.grabToImage(function(result) {
      if (root.barDragSource !== slot || !result || !result.url) return
      root.barDragImageUrl = result.url
    }, Qt.size(grabWidth, grabHeight))
  }

  function requestPopout(owner) {
    if (activePopout === owner) return
    if (activePopout) {
      if ("closeForPopoutSwitch" in activePopout) activePopout.closeForPopoutSwitch()
      else if ("close" in activePopout) activePopout.close()
    }
    activePopout = owner
  }

  function releasePopout(owner) {
    if (activePopout === owner) activePopout = null
  }

  readonly property bool vertical: position === "left" || position === "right"
  readonly property int barSize: vertical ? Style.bar.sizeVertical : Style.bar.sizeHorizontal

  // Display cutouts (a camera notch) the platform's own package describes in
  // the fixed platform root, which no environment variable moves. Most machines
  // have none. It is read as the shell starts (blockLoading), so a bar surface
  // knows before it maps whether its screen may have one. See
  // BarModel.parseCutouts.
  // Read synchronously at startup (the FileView blocks loading, so the bar
  // knows before it maps whether its screen may have a cutout), then kept
  // current by its load handlers below. Binding this to the missing flag
  // the handlers write — as it was — loops on every shell start.
  property var displayCutouts: BarModel.parseCutouts(displayCutoutsFile.text())
  FileView {
    id: displayCutoutsFile

    // A file that went away describes nothing, whatever text() still holds.
    property bool missing: false

    path: "/usr/share/omarchy-platform/display-cutouts.json"
    blockLoading: true
    watchChanges: true
    printErrors: false
    onLoaded: {
      missing = false
      root.displayCutouts = BarModel.parseCutouts(text())
    }
    onLoadFailed: {
      missing = true
      root.displayCutouts = []
    }
    onFileChanged: reload()
  }

  // The physical mode Hyprland reports for a screen, as hyprctl monitors does.
  // Qt's whole-number devicePixelRatio can't rebuild it at a fractional scale.
  function panelModeFor(screen) {
    var monitor = screen ? Hyprland.monitorFor(screen) : null
    return monitor ? ({
      width: monitor.width,
      height: monitor.height,
      transform: monitor.lastIpcObject ? monitor.lastIpcObject.transform : 0
    }) : null
  }

  // How thick the bar is on a screen. A top bar shorter than a panel's camera
  // cutout leaves a sliver of every window peeking out beside the camera, so
  // the cutout is this panel's minimum sensible top-bar height. An
  // intentionally taller bar still wins.
  function thicknessFor(screen) {
    // bar.screenScale draws this screen's bar at a factor of its normal size.
    var scaled = Math.max(1, Math.round(root.barSize * root.screenScaleFor(screen)))
    if (root.vertical || !screen) return scaled
    return Math.max(scaled, BarModel.notchFloor(root.displayCutouts, root.position, screen.name, screen.width, screen.height, screen.devicePixelRatio, root.panelModeFor(screen), Style.bar.notchHeight))
  }

  // Each screen's bar thickness, by screen name: barSize, or more where a notch
  // floor raises a top bar. Toasts and plugins clear the bar by it; barSize
  // stays the configured size the widgets are drawn at.
  readonly property var screenBarSizes: {
    var sizes = ({})
    var screens = Quickshell.screens
    for (var i = 0; i < screens.length; i++) sizes[screens[i].name] = root.thicknessFor(screens[i])
    return sizes
  }

  function barSizeFor(screenName) {
    return BarModel.barSizeFor(root.screenBarSizes, screenName, root.barSize)
  }

  function normalizePosition(value) {
    return BarModel.normalizePosition(value)
  }

  // The shared layout normalization, so the bar host and scriptable config
  // helpers can't drift on entry shape.
  function normalizeLayout(layout) {
    return Util.normalizeLayout(Util.isPlainObject(layout) ? layout : fallbackBarConfig.layout)
  }

  function applyBarConfig() {
    var config = Util.isPlainObject(barConfig) ? barConfig : fallbackBarConfig

    // Locked bar, macOS-style: opacity stays invariant, but the edge is the
    // user's call. Hardcoding position here silently ate every `omarchy bar
    // position` write -- shell.json said "bottom" and the bar stayed on top,
    // with no error anywhere. normalizePosition falls back to "top" for an
    // unset or bogus value, so top is still the default.
    position = normalizePosition(config.position)
    // The bar is always opaque: whatever `bar.background` or the old
    // `bar.transparent` say, it is neither clear nor glassy, so no setting or
    // `omarchy bar background` cycle can take its background away.
    setRequestedTransparency(false)
    glassy = false

    // Each widget keeps its key while it stays in the layout, wherever it
    // moves and whatever its settings, so a config write builds just the
    // widgets it adds (layoutWidgets).
    layoutConfig = normalizeLayout(config.layout)
  }

  // Every widget on the bar, each under a key it keeps wherever it moves
  // (BarModel.layoutWidgets): the keys each section shows, in order, and each
  // key's entry. Every bar surface keeps one widget per key in its pool and
  // hands it to the slot of whichever section shows it (WidgetPool).
  property var widgetMemo: ({})
  readonly property var layoutWidgets: BarModel.layoutWidgets(layoutConfig, widgetMemo)

  onBarConfigChanged: applyBarConfig()

  // Tab order for the panels in one bar region, with the three center
  // sections taken as one. Scoped to a single bar surface so tabbing walks the
  // bar the open panel belongs to instead of hopping the panel to another
  // monitor's copy of the same widget.
  function panelNavigationSlots(region, window) {
    var regions = BarModel.navigationRegions(region)
    var slots = []
    for (var r = 0; r < regions.length; r++) {
      var keys = layoutWidgets.sections[regions[r]] || []
      for (var i = 0; i < keys.length; i++) {
        for (var j = 0; j < moduleSlots.length; j++) {
          var slot = moduleSlots[j]
          if (!slot || slot.widgetKey !== keys[i]) continue
          if (!slot.shown) continue
          if (window && !sameWindow(slotWindow(slot), window)) continue
          var item = slot.activeItem
          if (!item || item.visible !== true || slot.visible !== true || slot.width <= 0 || slot.height <= 0) continue
          if (typeof item.open !== "function" || typeof item.close !== "function" || item.opened === undefined) continue
          slots.push(slot)
          break
        }
      }
    }
    return slots
  }

  // The Nth panel in a bar region, counted the way the bar reads: layout order,
  // and only the panels actually on screen. A widget with no panel (the tray)
  // and one that is hiding itself are passed over, so the number lands on the
  // Nth panel icon the user can see rather than the Nth layout entry.
  // One-based, because it exists for hotkeys; anything else lands on no slot.
  //
  // Counting any bar surface is enough: every monitor lays its bar out from the
  // one layout, and summoning the id routes through pickPanelSlot, which opens
  // the focused monitor's copy whichever surface was counted.
  function panelWidgetIdAt(region, index) {
    var slots = panelNavigationSlots(String(region || ""), null)
    var slot = slots[Math.round(Number(index)) - 1]
    return slot ? String(slot.moduleName || "") : ""
  }

  function switchPanelFrom(owner, direction) {
    if (!owner) return false

    var currentSlot = null
    for (var i = 0; i < moduleSlots.length; i++) {
      var slot = moduleSlots[i]
      if (slot && slot.activeItem === owner) {
        currentSlot = slot
        break
      }
    }
    if (!currentSlot) return false

    var slots = panelNavigationSlots(currentSlot.region, slotWindow(currentSlot))
    if (slots.length < 2) return false

    var currentIndex = -1
    for (var j = 0; j < slots.length; j++) {
      if (slots[j] === currentSlot) {
        currentIndex = j
        break
      }
    }
    if (currentIndex < 0) return false

    var step = direction < 0 ? -1 : 1
    var nextSlot = slots[(currentIndex + step + slots.length) % slots.length]
    if (!nextSlot || !nextSlot.activeItem || nextSlot.activeItem === owner) return false

    nextSlot.activeItem.open()
    return true
  }

  // Every live instance of a widget id. A bar surface is built per monitor, so
  // a widget that appears once in the layout is still live once per screen.
  function moduleWidgets(pluginId) {
    var id = String(pluginId || "")
    var items = []
    if (!id) return items
    for (var i = 0; i < widgetHosts.length; i++) {
      var host = widgetHosts[i]
      if (!host || !host.activeItem || host.moduleName !== id) continue
      items.push(host.activeItem)
    }
    return items
  }

  function slotScreenName(slot) {
    var window = slotWindow(slot)
    return window && window.screen ? String(window.screen.name || "") : ""
  }

  // The output Hyprland has focused, which is where a keyboard-summoned panel
  // belongs. Empty until Hyprland reports one, which leaves panel routing on
  // its per-monitor fallback rather than guessing at an output.
  function focusedScreenName() {
    var monitor = Hyprland.focusedMonitor
    return monitor ? String(monitor.name || "") : ""
  }

  // Resolve the live bar-widget instance for a plugin id (e.g. "omarchy.bluetooth").
  // Only widgets that expose popup open/close methods count; plain indicators
  // (clock, workspaces, tray) return null. Used by shell.summon/toggle so
  // panel hotkeys route through the bar instead of a per-target IPC handler
  // that only reaches whichever per-monitor instance claimed the target.
  function findPanelWidget(pluginId) {
    var id = String(pluginId || "")
    if (!id) return null
    var candidates = []
    for (var i = 0; i < moduleSlots.length; i++) {
      var slot = moduleSlots[i]
      if (!slot || !slot.activeItem) continue
      if (slot.moduleName !== id) continue
      var item = slot.activeItem
      if (typeof item.open !== "function" || typeof item.close !== "function" || item.opened === undefined) continue
      candidates.push({ slot: slot, screenName: slotScreenName(slot), opened: item.opened === true })
    }
    // One copy per monitor, some of which may not be drawn. See
    // BarModel.pickPanelSlot for which one a hotkey acts on.
    var chosen = BarModel.pickPanelSlot(candidates, focusedScreenName())
    return chosen ? chosen.activeItem : null
  }

  function summonBarWidget(pluginId) {
    var item = findPanelWidget(pluginId)
    if (!item || typeof item.open !== "function") return false
    summonTimer.stop()
    pendingSummon = null
    // A widget scrolled off its strip is brought into view first, and its
    // panel opens once the scroll has landed, so it anchors where the widget
    // ends up.
    var slot = slotForItem(item)
    if (slot && slot.deck && slot.deck.overflowing && !slot.shown) {
      var target = slot.deck.offsetToReveal(slot.deckIndex)
      if (setDelta(slot.region, target - slot.deck.homeOffset, false)) {
        pendingSummon = item
        summonTimer.restart()
        return true
      }
    }
    item.open()
    return true
  }

  function hideBarWidget(pluginId) {
    var item = findPanelWidget(pluginId)
    if (!item || typeof item.close !== "function") return false
    if (pendingSummon === item) {
      pendingSummon = null
      summonTimer.stop()
    }
    item.close()
    return true
  }

  function isBarWidgetOpen(pluginId) {
    var item = findPanelWidget(pluginId)
    return !!item && item.opened === true
  }

  function entrySettings(entry) {
    return BarModel.entrySettings(entry)
  }

  function entryId(entry) {
    return BarModel.entryId(entry)
  }

  function moduleString(entry, key, fallback) {
    return BarModel.moduleString(entry, key, fallback)
  }

  function canonicalWidgetId(name) {
    return Util.canonicalWidgetId(name)
  }

  function expandPath(path) {
    return BarModel.expandPath(path, home)
  }

  function customModuleSafeName(name) {
    return BarModel.customModuleSafeName(name)
  }

  function customModuleType(entry) {
    return BarModel.customModuleType(entry)
  }

  function customModuleSource(entry) {
    var source = BarModel.customModulePath(entry, home, omarchyConfigDir)
    return source ? Util.fileUrl(source) : ""
  }

  Component.onCompleted: applyBarConfig()

  // The indicator peek opens as the pointer comes onto the bar and holds until
  // it leaves, or crosses onto the clock at the start of the center box
  // (BarModel.peeksAt). Revealing the indicators widens their section, which
  // can slide a widget under a stationary pointer, so nothing narrower than the
  // stretch of bar up to that edge, held still while the peek is open
  // (BarModel.nextPeekEdge), can hold it without opening and closing it in a
  // loop.
  function setBarHovered(hovered) {
    barHoverCount = Math.max(0, barHoverCount + (hovered ? 1 : -1))
    if (barHoverCount > 0) {
      centerSectionRevealTimer.stop()
      centerSectionRevealHeld = true
    } else {
      centerSectionRevealTimer.restart()
    }
  }

  function setCenterHoverRevealSuppressed(value) {
    centerHoverRevealSuppressed = !!value
  }

  Timer {
    id: centerSectionRevealTimer
    interval: 120
    // A pointer that dips off the bar and straight back leaves the peek open.
    onTriggered: if (!root.barHovered) root.centerSectionRevealHeld = false
  }

  function run(command) {
    if (!command) return

    Util.execDetached(command)
  }

  // Steps the bar background from clear to glassy to opaque and around. Through
  // omarchy-bar, which keeps Hyprland's blur behind a glassy bar in step.
  function cycleBackground() {
    Util.execDetached("omarchy-bar background cycle")
  }

  function moduleDropAtScene(scenePoint, sourceSlot) {
    var sourceWindow = root.slotWindow(sourceSlot) || root.barDragWindow
    // A drop lands only over the bar strip. The window spans its whole
    // screen, so its own bounds are not the bar's.
    if (moduleRemoveDistance(windowScreenPoint(scenePoint, sourceWindow)) > 0) return null

    // The tray cannot go into its own drawer.
    var intoTraySection = !sourceSlot || !sourceSlot.hostsTraySection
    var traySlot = null
    // Each widget's own room; spacers are not widgets. The dragged widget
    // counts too: over its own room it would land back there, and folded
    // away, it still answers at the point it left, which the section's layout
    // keeps placing.
    var candidates = []
    for (var i = 0; i < moduleSlots.length; i++) {
      var slot = moduleSlots[i]
      // Only widgets on screen: one scrolled off its strip cannot be dropped
      // beside. To move a widget onto a hidden part of a strip, scroll it into
      // view first (the wheel works while dragging), then drop.
      if (!slot || !slot.shown || !slot.visible || slot.widgetWidth <= 0 || slot.widgetHeight <= 0) continue
      if (sourceWindow && !root.sameWindow(root.slotWindow(slot), sourceWindow)) continue
      if (slot.region === "tray" && !intoTraySection) continue
      if (intoTraySection && slot.hostsTraySection) traySlot = slot

      var rect = slot.mapToItem(null, 0, 0, slot.width, slot.height)
      candidates.push({
        slot: slot,
        region: slot.region,
        x: rect.x,
        y: rect.y,
        width: rect.width,
        height: rect.height
      })
    }

    // The tray's drawer section works as the center box does: over it, a
    // drop lands among the widgets in it, or in it, and off it they are out
    // of reach.
    var drawer = BarModel.traySectionDropTarget(candidates, root.traySectionDropRect(traySlot, sourceWindow), scenePoint, root.vertical, sourceSlot)
    if (drawer) return drawer
    var onBar = candidates.filter(function(row) { return row.region !== "tray" })
    // An empty pinned zone has no widget to drop beside; its well stands in.
    for (var w = 0; w < pinWells.length; w++) {
      var well = pinWells[w]
      if (!well || !well.visible || well.width <= 0) continue
      if (sourceWindow && !root.sameWindow(root.targetWindow(well), sourceWindow)) continue
      var bounds = well.mapToItem(null, 0, 0, well.width, well.height)
      onBar.push({ slot: well, region: well.region, x: bounds.x, y: bounds.y, width: bounds.width, height: bounds.height })
    }
    var box = sourceWindow ? root.centerBoxFor(sourceWindow) : null
    return zonedDropTarget(BarModel.centerDropTarget(onBar, root.centerBoxDropRect(box), scenePoint, root.vertical, sourceSlot))
  }

  // Which zone a drop lands in, where it lands on a left or right section:
  // beside a pinned widget it pins, beside a strip widget it unpins, and on an
  // empty zone's well it pins to that zone. A corner well on the left, or an
  // inner well on the right, is the head of its section; the other two are
  // the tail. Every other drop leaves the zone unset, which is no zone.
  function zonedDropTarget(target) {
    if (!target) return target
    var slot = target.slot
    if (slot && slot.isPinWell === true) {
      var atHead = (slot.region === "left") === (slot.kind === "outer")
      return { well: slot, region: slot.region, after: !atHead, zone: slot.kind }
    }
    if (slot && slot.widgetKey && isScrollingRegion(slot.region))
      return { slot: slot, after: target.after, zone: slot.deck ? "" : zoneOf(slot.widgetKey) }
    return target
  }

  // Where a drop lands in the tray's drawer section on a bar surface, in
  // scene coordinates: the section, any room a drag has opened there
  // included, reaching past it by half the bar's thickness either way, short
  // of the tray's own ends (BarModel.sectionDropZone).
  function traySectionDropRect(slot, window) {
    var shown = slot ? slot.traySectionNow() : null
    if (!shown || !window || !window.contentItem) return null
    try {
      var area = slot.widgetRoom
      var section = area.mapToItem(null, shown.x, shown.y, shown.width, shown.height)
      var tray = area.mapToItem(null, 0, 0, area.width, area.height)
      var reach = thicknessFor(window.screen)
      return BarModel.sectionDropZone(section, reach, vertical, tray)
    } catch (e) {
      return null
    }
  }

  // Lifts a widget off the bar by the point it was pressed at. Its room is the
  // length the section's layout gives it, which is whole pixels. Its panel
  // closes: placed when it opened, it wouldn't follow the widget anywhere.
  function beginBarDrag(sourceSlot, pressX, pressY) {
    // A widget still poofing away is written out first, so the drag starts
    // from the layout as it will be.
    commitBarRemoval()
    var item = sourceSlot.activeItem
    if (item && item.opened === true && typeof item.close === "function") item.close()
    barDragWindow = targetWindow(sourceSlot.activeItem) || targetWindow(sourceSlot)
    barDragScreen = barDragWindow ? barDragWindow.screen : null
    barDragOffsetX = pressX
    barDragOffsetY = pressY
    captureBarDragGhost(sourceSlot)
    barDragExtent = Math.ceil(vertical ? sourceSlot.widgetHeight : sourceSlot.widgetWidth)
    startDragRoom(sourceSlot)
    barDragSource = sourceSlot
  }

  // A dragged widget that changes size, as a clock ticking over or the
  // indicator peek does, takes its room and its ghost with it. The ghost's
  // copy of it is taken again once the size settles, rather than on every
  // frame of a widget animating its size.
  function resizeBarDrag() {
    var slot = barDragSource
    if (!slot) return
    var extent = Math.ceil(vertical ? slot.widgetHeight : slot.widgetWidth)
    if (extent === barDragExtent) return
    barDragExtent = extent
    barDragRegrab.restart()
  }

  Timer {
    id: barDragRegrab
    interval: 120
    onTriggered: root.captureBarDragGhost(root.barDragSource)
  }

  Connections {
    target: root.barDragSource
    function onWidgetWidthChanged() { root.resizeBarDrag() }
    function onWidgetHeightChanged() { root.resizeBarDrag() }
  }

  // The room opens where the dragged widget is, which keeps all of it until
  // the room moves away.
  function startDragRoom(sourceSlot) {
    barDragKeys = JSON.stringify(layoutWidgets.sections)
    barDragRoom = roomFor(null, sourceSlot)
    barDragHome = dragShareKey(barDragRoom)
    var shares = {}
    shares[barDragHome] = 1
    barDragShares = shares
  }

  // Moves the room for the dragged widget to where a drop would land. The
  // place it leaves hands its room over to the new one (fadeDragRoom).
  function moveDragRoom(drop) {
    var source = barDragSource
    if (!source) return
    var next = roomFor(drop, source)
    var last = barDragRoom
    barDragRoom = next
    // A widget showing itself just before the dragged one moves where home is.
    if (next.home) barDragHome = dragShareKey(next)
    if (!next || (last && dragShareKey(last) === dragShareKey(next))) return
    fadeDragRoom(0)
    roomFader.start()
  }

  // The keys of the widgets a bar surface draws, as they are now.
  function drawnKeys(window) {
    var drawn = {}
    for (var i = 0; i < moduleSlots.length; i++) {
      var slot = moduleSlots[i]
      if (slot && slot.visible && slot.widgetWidth > 0 && slot.widgetHeight > 0 && sameWindow(slotWindow(slot), window)) drawn[slot.widgetKey] = true
    }
    return drawn
  }

  function dragShareKey(room) {
    return roomPlaceKey(room)
  }

  // BarModel.dropRoom, with the zone the room is in: on a left or right
  // section each zone is a list of its own, so the room is filed under the
  // zone as well as the place (roomPlaceKey). Over its own place in another
  // zone it is a move, not a return (a pin change).
  function roomFor(drop, source) {
    var room = BarModel.dropRoom(drop, { key: source.widgetKey, region: source.region }, layoutWidgets.sections, drawnKeys(barDragWindow))
    var own = isScrollingRegion(source.region) && !source.deck ? zoneOf(source.widgetKey) : ""
    var zone = ""
    if (isScrollingRegion(room.region)) zone = drop && drop.zone !== undefined ? drop.zone : own
    room.zone = zone
    if (room.home && zone !== own) room.home = false
    return room
  }

  // A frame of the room moving, at an even pace: a place hands over the
  // whole room in 120ms.
  // Armed for removal, there is no target: every place gives its room up.
  function fadeDragRoom(seconds) {
    var duration = root.motion(120)
    var step = duration > 0 ? seconds * 1000 / duration : 1
    var target = barDragRemoveArmed ? "" : dragShareKey(barDragRoom)
    barDragShares = BarModel.fadeShares(barDragShares, target, step)
    if (target ? barDragShares[target] >= 1 : Object.keys(barDragShares).length === 0) roomFader.stop()
  }

  FrameAnimation {
    id: roomFader
    onTriggered: root.fadeDragRoom(frameTime)
  }

  // Where a section's list on a bar surface opens room for the dragged
  // widget, while it is dragged on that surface: each place holding some of
  // the room but the dragged widget's own, which keeps its room in its slot.
  function sectionSpacers(region, window) {
    if (!barDragSource || !barDragPlaces || !window || !sameWindow(barDragWindow, window)) return []
    var places = []
    var held = barDragPlaces.split(",")
    for (var i = 0; i < held.length; i++) {
      var split = held[i].lastIndexOf(":")
      if (held[i] !== barDragHome && held[i].slice(0, split) === region) places.push(Number(held[i].slice(split + 1)))
    }
    return places
  }

  function registerDragSpacer(spacer) {
    dragSpacers = dragSpacers.concat([spacer])
  }

  function unregisterDragSpacer(spacer) {
    dragSpacers = dragSpacers.filter(function(item) { return item !== spacer })
  }

  // Where a released widget lands: the room its drop opened, or its own room
  // when it goes back where it was.
  function dropLandingItem(sourceSlot, room) {
    if (!sourceSlot) return null
    if (!room || room.home) return sourceSlot.widgetRoom
    var sourceWindow = slotWindow(sourceSlot) || barDragWindow
    for (var i = 0; i < dragSpacers.length; i++) {
      var spacer = dragSpacers[i]
      if (spacer && spacer.region === room.region && (spacer.zone || "") === (room.zone || "") && spacer.place === room.index && sameWindow(spacer.window, sourceWindow)) return spacer
    }
    return null
  }

  // Where letting go of the dragged widget now would move its entry
  // (BarModel.moveEntry): to before the widget the room is before, or the end
  // of the section. Null when it would go back where it was.
  function dragMove() {
    var room = barDragRoom
    var source = barDragSource
    if (!room || room.home || !source) return null
    var sections = layoutWidgets.sections
    var count = (sections[room.region] || []).length
    return {
      key: source.widgetKey,
      from: { region: source.region, index: (sections[source.region] || []).indexOf(source.widgetKey), id: entryId(source.entry) },
      to: { region: room.region, index: room.index < count ? room.index : -1, zone: room.zone || "" },
      keys: barDragKeys
    }
  }

  // Lets go of a dragged widget: its ghost glides from the pointer into where
  // it lands, and the move is written once it gets there, so the widget takes
  // its place from where it was let go rather than sliding in from the side.
  function settleBarDrag(sourceSlot) {
    var move = dragMove()
    if (root.motion(180) === 0) {
      landBarDrag(move)
      return
    }
    barSettle = { source: sourceSlot, move: move, room: move ? barDragRoom : null, fromX: barDragScreenX, fromY: barDragScreenY }
    barSettleProgress = 0
    barSettleAnimation.restart()
  }

  // The ghost follows the landing as it moves, so it arrives where the room
  // ends up even while the room is still moving there. Until the room
  // reaches the landing place, which has no spacer yet, it holds still.
  onBarSettleProgressChanged: {
    var settle = barSettle
    if (!settle) return
    var landing = dropLandingItem(settle.source, settle.room)
    if (!landing) return
    var center = null
    try {
      center = barDragScreenPoint(landing.mapToItem(null, landing.width / 2, landing.height / 2))
    } catch (e) {
      return
    }
    var toX = center.x - barDragGhostWidth / 2 + barDragOffsetX
    var toY = center.y - barDragGhostHeight / 2 + barDragOffsetY
    barDragScreenX = settle.fromX + (toX - settle.fromX) * barSettleProgress
    barDragScreenY = settle.fromY + (toY - settle.fromY) * barSettleProgress
  }

  NumberAnimation {
    id: barSettleAnimation
    target: root
    property: "barSettleProgress"
    from: 0
    to: 1
    duration: root.motion(180)
    easing.type: Easing.OutCubic
    onFinished: root.finishBarSettle()
  }

  // Lands a settling widget now: when its ghost arrives, or when a new press
  // can't wait for it.
  function finishBarSettle() {
    var settle = barSettle
    if (!settle) return
    barSettle = null
    barSettleAnimation.stop()
    landBarDrag(settle.move)
  }

  // Writes where a dragged widget landed, unless widgets have moved about
  // since the drag started: a write from elsewhere that the drag hasn't let
  // go for yet (onLayoutWidgetsChanged) would put it in the wrong place. Every
  // widget keeps its own instance through the move, the dragged one too,
  // whatever else shares its id (BarModel.layoutWidgets).
  function landBarDrag(move) {
    clearBarDrag()
    if (!move || JSON.stringify(layoutWidgets.sections) !== move.keys) return
    var expected = JSON.parse(move.keys)
    var into = expected[move.to.region]
    var before = move.to.index >= 0 ? into[move.to.index] : null
    // Letting go in its own place in another zone changes the zone only: the
    // widgets stay in their order.
    var inPlace = move.from.region === move.to.region && (move.to.index === move.from.index || move.to.index === move.from.index + 1)
    if (!inPlace) {
      expected[move.from.region].splice(move.from.index, 1)
      into.splice(before ? into.indexOf(before) : into.length, 0, move.key)
    }
    // The zone it lands in is written with the move: beside a pinned widget
    // or on a zone's well it pins, beside a strip widget it unpins.
    writeLayout(expected, function(config) {
      BarModel.moveEntryZoned(config, move, function(entry) { return Util.normalizeLayoutEntry(entry) }, move.to.zone)
    })
  }

  // Writes a layout edit to shell.json. Widgets keep their instances through
  // the write as long as the sections come out as `expected`.
  function writeLayout(expected, edit) {
    if (!root.shell || typeof root.shell.mutateShellConfig !== "function") return
    widgetMemo.expected = expected
    try {
      root.shell.mutateShellConfig(edit)
    } finally {
      widgetMemo.expected = null
    }
  }

  // How far past the bar the drag point sits, in screen coordinates: past
  // the strip its screen's bar surface draws, thickness deep along its edge.
  // The strip, not the window, is the boundary: the window spans the whole
  // screen (BarPanel).
  function moduleRemoveDistance(screenPoint) {
    var screen = barDragScreen
    if (!screen) return 0
    var thickness = thicknessFor(screen)
    var x = screenPoint.x
    var y = screenPoint.y
    if (vertical) {
      if (position === "right") x -= Math.max(0, screen.width - thickness)
      return BarModel.dragDistanceOutside({ x: x, y: y }, thickness, screen.height)
    }
    if (position === "bottom") y -= Math.max(0, screen.height - thickness)
    return BarModel.dragDistanceOutside({ x: x, y: y }, screen.width, thickness)
  }

  // Arming closes the dragged widget's room, and disarming opens it again
  // where a drop would land, as a move of the room does (moveDragRoom).
  function setBarDragRemoveArmed(armed) {
    if (barDragRemoveArmed === armed) return
    barDragRemoveArmed = armed
    fadeDragRoom(0)
    roomFader.start()
  }

  // Lets go of a widget pulled off the bar. It vanishes in a poof where it
  // was let go, its slot closing at once (ModuleSlot.removalPending), and
  // its entry leaves the layout once the poof has played.
  function removeBarDrag(sourceSlot) {
    barRemoval = { key: sourceSlot.widgetKey, region: sourceSlot.region, id: entryId(sourceSlot.entry) }
    // Up before the drag clears, so the ghost's surface never unmaps
    // between the ghost and the poof.
    playPoof()
    clearBarDrag()
    if (!barPoof) commitBarRemoval()
  }

  // Writes a removed widget out of the layout. Every other widget keeps its
  // instance through the write (BarModel.layoutWidgets), as with a move.
  function commitBarRemoval() {
    var removal = barRemoval
    barRemoval = null
    if (!removal) return
    var expected = JSON.parse(JSON.stringify(layoutWidgets.sections))
    var list = expected[removal.region] || []
    var index = list.indexOf(removal.key)
    if (index < 0) return
    list.splice(index, 1)
    writeLayout(expected, function(config) {
      BarModel.removeEntry(config, { region: removal.region, index: index, id: removal.id }, function(entry) { return Util.normalizeLayoutEntry(entry) })
    })
  }

  // Bursts out of the ghost where it was let go, so it runs before
  // clearBarDrag wipes the drag. With motion reduced there is nothing to play.
  function playPoof() {
    if (root.motion(620) === 0) return
    barPoof = {
      screen: barDragScreen,
      x: barDragScreenX - barDragOffsetX + barDragGhostWidth / 2,
      y: barDragScreenY - barDragOffsetY + barDragGhostHeight / 2,
      width: barDragGhostWidth,
      height: barDragGhostHeight,
      image: barDragImageUrl,
      seed: Math.random()
    }
    poofTimer.restart()
  }

  // Outlives the poof's animation a little so its last frames aren't cut
  // off by the ghost's surface unmapping, and only then writes the removal:
  // persisting shell.json stalls the render loop for long enough to swallow
  // a poof still playing.
  Timer {
    id: poofTimer
    interval: root.motion(620)
    onTriggered: {
      root.barPoof = null
      root.commitBarRemoval()
    }
  }

  function isPendingRemoval(key) {
    return !!barRemoval && barRemoval.key === key
  }

  function moduleTargetClickable(target) {
    return target
      && target.visible !== false
      && target.opacity !== 0
      && target.interactive !== false
      && target.pressable !== false
      && target.concealed !== true
      && typeof target.triggerPress === "function"
  }

  function moduleClickTargetAt(slot, localX, localY) {
    for (var i = clickTargets.length - 1; i >= 0; i--) {
      var target = clickTargets[i]
      if (!moduleTargetClickable(target)) continue

      if (typeof Util.itemContainsPoint === "function"
          ? Util.itemContainsPoint(target, slot, localX, localY)
          : target.contains(target.mapFromItem(slot, localX, localY))) {
        return target
      }
    }

    if (moduleTargetClickable(slot.activeItem)) return slot.activeItem
    return null
  }

  function pressModuleClickTarget(slot, button, localX, localY) {
    var target = moduleClickTargetAt(slot, localX, localY)
    if (!target) return false

    target.triggerPress(button)
    return true
  }

  function colorHex(colorValue) {
    var c = colorValue
    if (typeof c === "string") c = Qt.color(c)
    function hexChannel(value) {
      var s = Math.round(Util.clamp(value, 0, 1) * 255).toString(16)
      return s.length < 2 ? "0" + s : s
    }
    return "#" + hexChannel(c.r) + hexChannel(c.g) + hexChannel(c.b)
  }

  function setRequestedTransparency(value) {
    var nextTransparent = value === true
    requestedTransparent = nextTransparent
    if (!nextTransparent) {
      foregroundAnimationEnabled = false
      useTransparentForeground = false
      transparent = false
      transparentForeground = themeForeground
      restoreForegroundAnimation()
      return
    }
    scheduleTransparentForegroundRefresh()
  }

  function restoreForegroundAnimation() {
    Qt.callLater(function() {
      Qt.callLater(function() { root.foregroundAnimationEnabled = true })
    })
  }

  function scheduleTransparentForegroundRefresh() {
    if (!requestedTransparent) {
      transparentForeground = themeForeground
      return
    }
    transparentForegroundTimer.restart()
  }

  function refreshTransparentForeground() {
    if (!requestedTransparent || transparentForegroundProc.running) return

    transparentForegroundProc.command = [
      "omarchy-bar-text-color",
      root.position,
      String(root.barSize),
      colorHex(root.themeForeground),
      colorHex(root.themeContrastForeground)
    ]
    transparentForegroundProc.running = true
  }

  onRequestedTransparentChanged: scheduleTransparentForegroundRefresh()
  onPositionChanged: scheduleTransparentForegroundRefresh()
  onThemeForegroundChanged: scheduleTransparentForegroundRefresh()
  onThemeContrastForegroundChanged: scheduleTransparentForegroundRefresh()

  Timer {
    id: transparentForegroundTimer
    interval: 120
    repeat: false
    onTriggered: root.refreshTransparentForeground()
  }

  Process {
    id: transparentForegroundProc
    stdout: SplitParser {
      onRead: function(line) {
        var value = String(line || "").trim()
        if (!/^#[0-9A-Fa-f]{6}$/.test(value)) return

        root.foregroundAnimationEnabled = false
        root.transparentForeground = value
        if (root.requestedTransparent) {
          root.useTransparentForeground = true
          root.transparent = true
        }
        root.restoreForegroundAnimation()
      }
    }
  }

  // FileView also fires for any change in its path's parent directory, so watch
  // a path inside current/: every plugin writes to ~/.local/state/omarchy.
  FileView {
    path: root.stateHome + "/omarchy/current/theme"
    watchChanges: true
    printErrors: false
    onFileChanged: root.scheduleTransparentForegroundRefresh()
  }

  function runProcess(process) {
    if (!process.running)
      process.running = true
  }

  function showTooltip(target, text) {
    // The delay only guards the first tooltip against a passing pointer. Once
    // one is up, or was a moment ago, the next icon's shows at once, so
    // sliding along the bar reads each label without waiting on every one.
    var warm = tooltipShown || tooltipWarmTimer.running
    clearTooltip()

    if (!targetTooltipHovered(target) || !text) {
      tooltipRequest += 1
      return
    }

    var request = tooltipRequest + 1
    tooltipRequest = request
    pendingTooltipTarget = target
    pendingTooltipText = text

    Qt.callLater(function() {
      if (request !== tooltipRequest) return
      if (!targetTooltipHovered(pendingTooltipTarget)) {
        clearTooltip()
        return
      }
      tooltipTarget = pendingTooltipTarget
      tooltipText = pendingTooltipText
      pendingTooltipTarget = null
      pendingTooltipText = ""
      if (warm) tooltipShown = true
      else tooltipTimer.restart()
    })
  }

  function hideTooltip(target) {
    if (tooltipTarget !== target && pendingTooltipTarget !== target) return

    tooltipRequest += 1
    clearTooltip()
  }

  Timer {
    id: tooltipTimer
    interval: 400
    onTriggered: {
      if (root.targetTooltipHovered(root.tooltipTarget)) root.tooltipShown = true
      else root.clearTooltip()
    }
  }

  // How long after a tooltip hides the next one still skips the delay. Long
  // enough to cross the gap between two icons, short enough that coming back
  // to the bar later waits again.
  Timer {
    id: tooltipWarmTimer
    interval: 400
  }

  Timer {
    interval: 100
    running: root.tooltipShown
    repeat: true
    onTriggered: if (!root.targetTooltipHovered(root.tooltipTarget)) root.hideTooltip(root.tooltipTarget)
  }

  // Presence of the `bar-off` flag = bar hidden. Watching the parent toggles
  // directory because FileView can't observe a file that doesn't exist yet,
  // and the flag is created/removed by `omarchy-toggle-bar`.
  Process {
    id: barHiddenProbe
    running: true
    command: ["bash", "-c", "[[ -f $HOME/.local/state/omarchy/toggles/bar-off ]] && echo yes || echo no"]
    stdout: SplitParser { onRead: function(line) { root.barHidden = String(line).trim() === "yes" } }
  }
  FileView {
    path: root.home + "/.local/state/omarchy/toggles"
    watchChanges: true
    printErrors: false
    onFileChanged: barHiddenProbe.running = true
  }

  // The directory watch can permanently stop delivering events after flag
  // changes land in quick succession, stranding the bar off screen until the
  // shell restarts. `omarchy-toggle-bar` nudges this after flipping the flag
  // so the probe re-reads it even when the watch has gone quiet.
  IpcHandler {
    target: "omarchy.bar"

    // Start rather than restart: a probe already in flight was launched by the
    // directory watch after the flag flipped, so its answer is current, and
    // killing it here can swallow the result entirely.
    function syncHidden(): void {
      barHiddenProbe.running = true
    }
  }

  // Hyprland's window list does not follow fullscreen on its own, and each
  // BarPanel reads it to drop its input under a fullscreen window.
  Connections {
    target: Hyprland
    function onRawEvent(event) {
      if (event && String(event.name) === "fullscreen") Hyprland.refreshToplevels()
    }
  }

  Variants {
    model: Quickshell.screens

    delegate: Component {
      BarPanel {
        required property var modelData

        screen: modelData
      }
    }
  }

  Variants {
    model: Quickshell.screens

    delegate: Component {
      DragGhostPanel {
        required property var modelData

        screen: modelData
        ghostScreen: modelData
      }
    }
  }

  Variants {
    model: Quickshell.screens

    delegate: Component {
      BarMoveGhostPanel {
        required property var modelData

        screen: modelData
        ghostScreen: modelData
      }
    }
  }

  component BarPanel: PanelWindow {
    id: barWindow

    // Hiding parks the bar just past its screen edge instead of unmapping it.
    // Unmapping frees the layer surface and the whole scene graph, so every
    // reveal has to rebuild them — new surface, re-shaped glyphs, re-uploaded
    // textures — which measures ~150ms against ~20ms to tear down. Parking
    // keeps the surface alive, so showing is only a margin change.
    //
    // A top bar that can't tell its notch floor yet waits for Hyprland's mode
    // before it maps (see BarModel.cutoutPending), so it maps at its floor
    // instead of growing once the windows are laid out. The wait ends once, for
    // good: when the mode settles it, or after two seconds without one.
    visible: !remapping && (cutoutWaitOver || !cutoutPending)
    // An explicit zone instead of Auto: the reserved area stays the strip's
    // thickness though the window spans its screen.
    exclusionMode: root.barHidden ? ExclusionMode.Ignore : ExclusionMode.Normal
    exclusiveZone: thickness

    // While this window's widget or bar-move drag is live, the whole surface
    // takes input (mask below), so the pointer never leaves the bar surface
    // however far the drag goes. That is what keeps the gesture alive: while
    // nothing on the workspace holds keyboard focus (an empty workspace),
    // Hyprland picks a pointer target again on a surface commit, and a
    // pointer that has strayed onto another surface is pulled off the bar
    // mid-drag, ending the gesture with a synthesized release.
    // sameWindow, not identity: the drag records the QsWindow interface of
    // the slot's window, which is not this PanelWindow object itself.
    readonly property bool dragActive: (root.barDragSource !== null && root.sameWindow(root.barDragWindow, barWindow)) ||
      (root.barMoveActive && root.sameWindow(root.barMoveWindow, barWindow))

    // Older compositors leave a mapped surface at its previous origin on
    // undock. Keep the remap local: 4.6 no longer exports ScreenMoveRemap.
    property bool remapping: false
    Connections {
      target: barWindow.screen
      function onXChanged() { settleScreen.restart() }
      function onYChanged() { settleScreen.restart() }
    }
    Timer { id: settleScreen; interval: 200; onTriggered: barWindow.remapping = true }
    Timer { interval: 50; running: barWindow.remapping; onTriggered: barWindow.remapping = false }

    // Parked by the whole surface, which spans its screen, so none of it
    // stays on screen: not the strip, however thick a notch floor makes it,
    // nor the clear rest that a drag takes input on.
    readonly property real parkDistance: root.vertical ? implicitWidth : implicitHeight
    margins {
      top: root.barHidden && root.position === "top" ? -barWindow.parkDistance : 0
      bottom: root.barHidden && root.position === "bottom" ? -barWindow.parkDistance : 0
      left: root.barHidden && root.position === "left" ? -barWindow.parkDistance : 0
      right: root.barHidden && root.position === "right" ? -barWindow.parkDistance : 0
    }

    anchors {
      top: root.position === "top" || root.vertical
      bottom: root.position === "bottom" || root.vertical
      left: root.position === "left" || !root.vertical
      right: root.position === "right" || !root.vertical
    }

    readonly property var panelMode: root.panelModeFor(screen)

    readonly property bool centerBesideRight: BarModel.centerBesideRight(root.displayCutouts, root.position, screen.name, screen.width, screen.height, screen.devicePixelRatio, panelMode)

    readonly property bool cutoutPending: BarModel.cutoutPending(root.displayCutouts, root.position, screen.name, screen.width, screen.height, screen.devicePixelRatio, panelMode)
    property bool cutoutWaitOver: false
    onCutoutPendingChanged: if (!cutoutPending) cutoutWaitOver = true
    Component.onCompleted: if (!cutoutPending) cutoutWaitOver = true

    Timer {
      interval: 2000
      running: barWindow.cutoutPending && !barWindow.cutoutWaitOver
      onTriggered: barWindow.cutoutWaitOver = true
    }

    // The same thickness the bar publishes for its screen (screenBarSizes). It
    // follows this screen's scale (bar.screenScale): the content below is laid
    // out at the normal bar size in a space 1/scaleFactor larger and drawn
    // scaled, so the strip is `thickness` px thick and keeps its proportions.
    readonly property real scaleFactor: root.screenScaleFor(screen)
    readonly property int thickness: root.thicknessFor(screen)
    // Where the center box starts along the bar, set by the drawn center
    // sections. Hovering past it, over the clock, its trailing widgets and the
    // right section, leaves the indicator peek shut.
    property real peekEdge: 0

    // The surface spans its screen at all times, transparent past the strip
    // it paints; a drag toggles only its input region. Growing the surface
    // for a drag instead flashes the strip's stale buffer stretched across
    // the new size until the next frame lands, and the size can't come from
    // anchoring all four edges either, which would void the exclusive zone
    // (layer-shell reserves space from the one anchored edge) and drop tiled
    // windows behind the bar. Glassy blur stays on the strip: Hyprland's
    // ignore_alpha leaves the clear rest of the surface unblurred.
    implicitWidth: root.vertical ? (screen ? screen.width : thickness) : 0
    implicitHeight: root.vertical ? 0 : (screen ? screen.height : thickness)
    color: "transparent"
    surfaceFormat.opaque: false
    WlrLayershell.namespace: "omarchy-bar"
    WlrLayershell.layer: WlrLayer.Top

    // Whether the active workspace on this screen holds a real fullscreen
    // window, which fades the bar out.
    readonly property bool underFullscreen: {
      var monitor = Hyprland.monitorFor(screen)
      var workspace = monitor ? monitor.activeWorkspace : null
      return !!workspace && BarModel.fullscreenOn(Hyprland.toplevels.values, workspace.id)
    }

    // Idle, only the strip takes input, so the clear expanse passes clicks
    // through to the windows and desktop below. Under a fullscreen window
    // nothing does: Hyprland 0.56 passes the pointer through a faded top
    // layer only while it holds the layer below fullscreen, and it lifts
    // every layer on the monitor back above whenever a window on any other
    // workspace leaves fullscreen, or the layer remaps. The invisible strip
    // would then take the clicks meant for the top of the fullscreen window.
    mask: dragActive ? null : (underFullscreen ? noInputRegion : stripInputRegion)

    Region {
      id: stripInputRegion
      item: barStrip
    }

    Region {
      id: noInputRegion
    }

    // The bar itself, along its screen edge.
    Item {
      id: barStrip

      x: root.position === "right" ? parent.width - barWindow.thickness : 0
      y: root.position === "bottom" ? parent.height - barWindow.thickness : 0
      width: root.vertical ? barWindow.thickness : parent.width
      height: root.vertical ? parent.height : barWindow.thickness

      Rectangle {
        anchors.fill: parent
        color: root.transparent ? "transparent" : (root.glassy ? root.glassBackground : root.background)
      }

      Loader {
        // Not anchors.fill: with a scale the content gets 1/scaleFactor the room and is
        // drawn at scaleFactor from the top-left corner. At 1 this is exactly a fill.
        x: 0
        y: 0
        width: parent.width / barWindow.scaleFactor
        height: parent.height / barWindow.scaleFactor
        scale: barWindow.scaleFactor
        transformOrigin: Item.TopLeft
        sourceComponent: root.vertical ? verticalBar : horizontalBar

        // A child of the loader, not a sibling of the sections: an ancestor stays
        // hovered while the pointer is over a widget, where a sibling would lose
        // hover to the section the pointer entered.
        HoverHandler {
          // Indicator peek is limited to one part of the bar. Idle return
          // must pause over either strip, even with magnification disabled.
          onHoveredChanged: root.pointerCount = Math.max(0, root.pointerCount + (hovered ? 1 : -1))
          readonly property bool peeking: hovered && BarModel.peeksAt(point.position, barWindow.peekEdge, root.vertical)
          onPeekingChanged: root.setBarHovered(peeking)
          // Unplugging a monitor destroys its bar without a leave event, which
          // would strand this surface's tally and hold the peek open for good.
          Component.onDestruction: {
            if (hovered) root.pointerCount = Math.max(0, root.pointerCount - 1)
            if (peeking) root.setBarHovered(false)
          }
        }
      }
    }

    PopupWindow {
      id: tooltipWindow

      visible: root.tooltipShown && root.tooltipTarget !== null && root.tooltipText !== "" && root.targetBelongsToWindow(root.tooltipTarget, barWindow)
      color: "transparent"
      implicitWidth: Math.ceil(tooltipBubble.implicitWidth)
      implicitHeight: Math.ceil(tooltipBubble.implicitHeight)

      // Each show maps a fresh surface at a whole-number scale before Qt receives
      // the output's fractional one. Keep the bubble transparent until it matches the bar.
      readonly property bool scaleReady: visible && Math.round(devicePixelRatio * 120) === Math.round(barWindow.devicePixelRatio * 120)
      property bool revealed: false

      // Only hiding resets it: at a whole-number scale the ratio dips to 1 after the first frame.
      onVisibleChanged: if (!visible) revealed = false
      onScaleReadyChanged: if (scaleReady) Qt.callLater(function() {
        if (tooltipWindow.scaleReady) tooltipWindow.revealed = true
      })

      anchor {
        id: tooltipAnchor
        window: barWindow
        adjustment: PopupAdjustment.Slide
        edges: Edges.Top | Edges.Left
        gravity: Edges.Bottom | Edges.Right
        rect.width: 1
        rect.height: 1

        onAnchoring: {
          var target = root.tooltipTarget
          if (!root.targetBelongsToWindow(target, barWindow)) return

          var popupWidth = tooltipWindow.implicitWidth
          var popupHeight = tooltipWindow.implicitHeight
          // The target's corners in window space, so the offsets stay real pixels on a
          // screen whose bar is drawn scaled. At scale 1 this is the old placement.
          var topLeft = barWindow.contentItem.mapFromItem(target, 0, 0)
          var bottomRight = barWindow.contentItem.mapFromItem(target, target.width, target.height)
          var midX = (topLeft.x + bottomRight.x) / 2
          var midY = (topLeft.y + bottomRight.y) / 2
          var pointX = midX - popupWidth / 2
          var pointY = bottomRight.y + 6

          if (root.position === "bottom") {
            pointY = topLeft.y - popupHeight - 6
          } else if (root.position === "left") {
            pointX = bottomRight.x + 6
            pointY = midY - popupHeight / 2
          } else if (root.position === "right") {
            pointX = topLeft.x - popupWidth - 6
            pointY = midY - popupHeight / 2
          }

          tooltipAnchor.rect.x = Math.round(pointX)
          tooltipAnchor.rect.y = Math.round(pointY)
        }
      }

      BorderSurface {
        id: tooltipBubble
        opacity: tooltipWindow.revealed ? 1 : 0
        implicitWidth: tooltipLabel.implicitWidth + 20
        implicitHeight: tooltipLabel.implicitHeight + 14
        color: Commons.Color.tooltip.background
        borderSpec: Border.surfaceSpec("tooltip", "border", Commons.Color.tooltip.border, 1)
        radius: Style.cornerRadius

        Text {
          id: tooltipLabel
          textFormat: Text.PlainText
          anchors.centerIn: parent
          text: root.tooltipText
          color: Commons.Color.tooltip.text
          font.family: root.fontFamily
          font.pixelSize: Style.font.body
          horizontalAlignment: Text.AlignHCenter
          verticalAlignment: Text.AlignVCenter
        }
      }
    }

    Component {
      id: horizontalBar

      Item {
        id: horizontalRoot
        anchors.fill: parent

        // The carousel runs the left and right sections on a bar across the
        // top or bottom. Where a display notch moves the center sections
        // beside the right one (centerBesideRight), the right section's room
        // is whatever those sections leave, which the strips' own sizing would
        // chase round in a circle; both sides then run as the stock flat lists.
        readonly property bool carousel: !barWindow.centerBesideRight

        WidgetPool { id: horizontalPool }

        readonly property var space: BarModel.barSpace(root.layoutWidgets.sections,
          horizontalPool.widths, width, 2 * root.carouselGap, root.edgeHintWidth * 6)
        function planSide(side, room) {
          return BarModel.sideZones(carousel ? root.layoutWidgets.sections[side] : [],
            root.layoutWidgets.entries, horizontalPool.widths, room - 2 * root.carouselGap,
            side === "right", root.edgeHints ? root.edgeHintWidth : 0)
        }
        readonly property var leftPlan: planSide("left", space.start)
        readonly property var rightPlan: planSide("right", width - space.end)

        CenterModules {
          id: centerModules
          anchors.fill: parent
          window: barWindow
          pool: horizontalPool
          drawn: !barWindow.centerBesideRight
          space: horizontalRoot.space
        }

        // The stock flat sides, used where the carousel is off.
        LeftModules {
          flat: !horizontalRoot.carousel
          window: barWindow
          pool: horizontalPool
          anchors.left: parent.left
          anchors.leftMargin: Style.space(8)
          anchors.verticalCenter: parent.verticalCenter
        }

        RightModules {
          flat: !horizontalRoot.carousel
          window: barWindow
          pool: horizontalPool
          id: rightModules
          anchors.right: parent.right
          anchors.rightMargin: Style.space(8)
          anchors.verticalCenter: parent.verticalCenter
        }

        // Each side strip gets the room between the bar edge and the center
        // content, minus a gap. Three zones a side: pinned widgets hold the
        // corner, the strip takes the middle, inner-pinned widgets sit beside
        // the center. While a drag is live the zones show as drop targets: an
        // empty zone shows a well.
        Item {
          id: carouselRoot
          anchors.fill: parent
          visible: horizontalRoot.carousel

          PinWell {
            id: leftWell
            region: "left"
            kind: "outer"
            list: leftPinned
            anchors.left: parent.left
            anchors.leftMargin: Style.space(8)
            anchors.verticalCenter: parent.verticalCenter
          }

          ModuleList {
            id: leftPinned
            keys: horizontalRoot.leftPlan.outer.keys
            indices: horizontalRoot.leftPlan.outer.indices
            blockStretch: leftDeck.overflowing
            region: "left"
            zone: "outer"
            fixedEdge: "start"
            window: barWindow
            pool: horizontalPool
            anchors.left: parent.left
            anchors.leftMargin: Style.space(8)
            anchors.verticalCenter: parent.verticalCenter
          }

          ScrollDeck {
            id: leftDeck
            keys: horizontalRoot.leftPlan.strip.keys
            indices: horizontalRoot.leftPlan.strip.indices
            released: horizontalRoot.leftPlan.released
            region: "left"
            fixedEdge: "start"
            fromEnd: false
            window: barWindow
            pool: horizontalPool
            anchors.left: leftPinned.keys.length > 0 ? leftPinned.right : leftWell.right
            anchors.leftMargin: rail
            anchors.verticalCenter: parent.verticalCenter
            // Actual room, with the inner widgets at whatever width they have.
            budget: Math.max(0, centerModules.contentStart - (leftPinned.keys.length > 0 ? leftPinned.x + leftPinned.width : leftWell.x + leftWell.width) - leftInner.width - leftInnerWell.width - root.carouselGap)
          }

          ModuleList {
            id: leftInner
            keys: horizontalRoot.leftPlan.inner.keys
            indices: horizontalRoot.leftPlan.inner.indices
            region: "left"
            zone: "inner"
            fixedEdge: "start"
            window: barWindow
            pool: horizontalPool
            // Stretchers beside a scrolling strip would chase its edge; hold
            // them at their configured width until the strip is flat again.
            blockStretch: leftDeck.overflowing
            anchors.left: leftDeck.right
            anchors.leftMargin: leftDeck.rail
            anchors.verticalCenter: parent.verticalCenter
          }

          PinWell {
            id: leftInnerWell
            region: "left"
            kind: "inner"
            list: leftInner
            anchors.left: leftDeck.right
            anchors.leftMargin: leftDeck.rail
            anchors.verticalCenter: parent.verticalCenter
          }

          PinWell {
            id: rightWell
            region: "right"
            kind: "outer"
            list: rightPinned
            anchors.right: parent.right
            anchors.rightMargin: Style.space(8)
            anchors.verticalCenter: parent.verticalCenter
          }

          ModuleList {
            id: rightPinned
            keys: horizontalRoot.rightPlan.outer.keys
            indices: horizontalRoot.rightPlan.outer.indices
            blockStretch: rightDeck.overflowing
            region: "right"
            zone: "outer"
            fixedEdge: "end"
            window: barWindow
            pool: horizontalPool
            anchors.right: parent.right
            anchors.rightMargin: Style.space(8)
            anchors.verticalCenter: parent.verticalCenter
          }

          ScrollDeck {
            id: rightDeck
            keys: horizontalRoot.rightPlan.strip.keys
            indices: horizontalRoot.rightPlan.strip.indices
            released: horizontalRoot.rightPlan.released
            region: "right"
            fixedEdge: "end"
            fromEnd: true
            window: barWindow
            pool: horizontalPool
            anchors.right: rightPinned.keys.length > 0 ? rightPinned.left : rightWell.left
            anchors.rightMargin: rail
            anchors.verticalCenter: parent.verticalCenter
            budget: Math.max(0, (rightPinned.keys.length > 0 ? rightPinned.x : rightWell.x) - centerModules.contentEnd - rightInner.width - rightInnerWell.width - root.carouselGap)
          }

          ModuleList {
            id: rightInner
            keys: horizontalRoot.rightPlan.inner.keys
            indices: horizontalRoot.rightPlan.inner.indices
            region: "right"
            zone: "inner"
            fixedEdge: "end"
            window: barWindow
            pool: horizontalPool
            blockStretch: rightDeck.overflowing
            anchors.right: rightDeck.left
            anchors.rightMargin: rightDeck.rail
            anchors.verticalCenter: parent.verticalCenter
          }

          PinWell {
            id: rightInnerWell
            region: "right"
            kind: "inner"
            list: rightInner
            anchors.right: rightDeck.left
            anchors.rightMargin: rightDeck.rail
            anchors.verticalCenter: parent.verticalCenter
          }

          PinZoneGlow { zone: leftPinned }
          PinZoneGlow { zone: leftInner }
          PinZoneGlow { zone: rightPinned }
          PinZoneGlow { zone: rightInner }

          // "There is more this way" at both ends of a scrolling strip: the
          // widgets fade under a wash of bar colour and a chevron breathes.
          EdgeHint { deck: leftDeck; atEnd: false }
          EdgeHint { deck: leftDeck; atEnd: true }
          EdgeHint { deck: rightDeck; atEnd: false }
          EdgeHint { deck: rightDeck; atEnd: true }
        }

        // Where a display notch covers the middle of the bar, the center
        // sections run on just left of the right one. They keep their regions,
        // so settings pushes, drag and drop, and panel routing still address
        // them. The gap lets a drop at the seam land in the section the pointer
        // is nearer to.
        CenterSections {
          window: barWindow
          pool: horizontalPool
          active: barWindow.centerBesideRight
          besideRight: true
          anchors.right: rightModules.left
          anchors.rightMargin: Style.space(4)
          anchors.top: parent.top
          anchors.bottom: parent.bottom
        }
      }
    }

    Component {
      id: verticalBar

      Item {
        anchors.fill: parent

        WidgetPool { id: verticalPool }

        CenterModules {
          anchors.fill: parent
          window: barWindow
          pool: verticalPool
        }

        LeftModules {
          window: barWindow
          pool: verticalPool
          anchors.top: parent.top
          anchors.topMargin: Style.space(8)
          anchors.horizontalCenter: parent.horizontalCenter
        }

        RightModules {
          window: barWindow
          pool: verticalPool
          anchors.bottom: parent.bottom
          anchors.bottomMargin: Style.space(8)
          anchors.horizontalCenter: parent.horizontalCenter
        }
      }
    }
  }

  Component { id: emptyModuleComponent; Item { implicitWidth: 0; implicitHeight: 0; visible: false } }

  component DragGhostPanel: PanelWindow {
    id: ghostWindow

    required property var ghostScreen
    readonly property bool active: !!root.barDragSource && root.sameScreen(root.barDragScreen, ghostScreen)
    readonly property var sourceItem: root.barDragSource ? root.barDragSource.activeItem : null
    readonly property bool poofShown: !!root.barPoof && root.sameScreen(root.barPoof.screen, ghostScreen)

    visible: (active && sourceItem !== null) || poofShown
    color: "transparent"
    exclusionMode: ExclusionMode.Ignore
    WlrLayershell.namespace: "omarchy-bar-drag-ghost"
    WlrLayershell.layer: WlrLayer.Overlay
    WlrLayershell.keyboardFocus: WlrKeyboardFocus.None

    anchors {
      top: true
      bottom: true
      left: true
      right: true
    }

    // Visual-only drag feedback. Keep the input region empty so the ghost can
    // sit under the cursor without stealing the MouseArea's active pointer grab.
    mask: Region {}

    // The widget at its size in the bar, outlined like the room it leaves
    // and the room it would land in (DragSpacer).
    Item {
      visible: ghostWindow.active && ghostWindow.sourceItem !== null
      x: Math.round(root.barDragScreenX - root.barDragOffsetX)
      y: Math.round(root.barDragScreenY - root.barDragOffsetY)
      width: root.barDragGhostWidth
      height: root.barDragGhostHeight
      // Pulled past the removal threshold, the ghost shrinks and dims: let
      // go now and the widget poofs away instead of moving.
      scale: root.barDragRemoveArmed ? 0.82 : 1
      opacity: root.barDragRemoveArmed ? 0.55 : 1

      Behavior on scale { NumberAnimation { duration: root.motion(140); easing.type: Easing.OutCubic } }
      Behavior on opacity { NumberAnimation { duration: root.motion(140); easing.type: Easing.OutCubic } }

      RoomOutline { opacity: root.transparent ? 0.45 : 0.94 }

      Image {
        anchors.fill: parent
        source: root.barDragImageUrl
        fillMode: Image.Stretch
        smooth: true
        opacity: 0.84
      }
    }

    // The puff of smoke a widget pulled off the bar vanishes in. Its ghost
    // pops, swelling as it fades, while a cloud billows out of the space it
    // filled and thins away, throwing off a few specks. The cloud takes the
    // widget's own footprint, so a wide widget leaves a wide cloud, and is
    // laid out afresh for each poof so no two look alike.
    Item {
      id: poof

      // 0 to 1 through the poof. Each part runs on its own stretch of it.
      property real progress: 1
      // The poof playing here, kept through its last frames.
      property var spec: ({ x: 0, y: 0, width: 0, height: 0, image: "", seed: 0 })

      readonly property real spanX: Math.max(Style.spaceReal(16), poof.spec.width / 2)
      readonly property real spanY: Math.max(Style.spaceReal(16), poof.spec.height / 2)
      readonly property real puffSize: Util.clamp(Math.min(poof.spec.width, poof.spec.height) * 1.1, Style.spaceReal(16), Style.spaceReal(34))
      // Room around the puffs at their furthest, so the blur isn't clipped.
      readonly property real margin: puffSize * 1.4 + Style.spaceReal(16)

      // A steady pseudo-random 0 to 1 for part n of this poof.
      function noise(n) {
        var v = Math.sin(n * 12.9898 + poof.spec.seed * 78.233) * 43758.5453
        return v - Math.floor(v)
      }
      // How far along a part starting `from` and ending `to` is.
      function phase(from, to) {
        return Util.clamp((progress - from) / (to - from), 0, 1)
      }
      function outCubic(t) { return 1 - Math.pow(1 - t, 3) }
      function outBack(t) { return 1 + 2.4 * Math.pow(t - 1, 3) + 1.4 * Math.pow(t - 1, 2) }

      visible: ghostWindow.poofShown
      x: Math.round(poof.spec.x)
      y: Math.round(poof.spec.y)

      Connections {
        target: root
        function onBarPoofChanged() {
          if (!root.barPoof || !root.sameScreen(root.barPoof.screen, ghostWindow.ghostScreen)) return
          poof.spec = root.barPoof
          poofAnimation.restart()
        }
      }

      NumberAnimation {
        id: poofAnimation
        target: poof
        property: "progress"
        from: 0
        to: 1
        duration: root.motion(560)
      }

      // The ghost, picking up as the drag left it.
      Image {
        readonly property real t: poof.outCubic(poof.phase(0, 0.3))

        width: poof.spec.width
        height: poof.spec.height
        x: -width / 2
        y: -height / 2
        source: poof.spec.image
        fillMode: Image.Stretch
        smooth: true
        scale: 0.82 + 0.45 * t
        opacity: 0.84 * 0.55 * (1 - t)
      }

      // Overlapping puffs blurred into one soft cloud, ringed faintly in the
      // bar's background so it reads over light windows and dark alike.
      Item {
        id: cloud

        width: (poof.spanX + poof.margin) * 2
        height: (poof.spanY + poof.margin) * 2
        x: -width / 2
        y: -height / 2
        // Built with the ghost's surface rather than at the release, which
        // would cost the poof its first frames while the effect sets up.
        // Until the poof plays the cloud holds nothing to draw.
        layer.enabled: ghostWindow.visible
        layer.effect: MultiEffect {
          blurEnabled: true
          blur: 0.6
          blurMax: 20
          shadowEnabled: true
          shadowColor: root.background
          shadowBlur: 0.9
          shadowOpacity: 0.7
          shadowHorizontalOffset: 0
          shadowVerticalOffset: 0
        }

        Repeater {
          model: 14

          Rectangle {
            required property int index
            // The first sits in the middle; the rest ring it unevenly.
            readonly property real angle: Math.PI * 2 * (index + poof.noise(index) * 0.7) / 13
            readonly property real reach: index === 0 ? 0 : 0.3 + 0.7 * poof.noise(index + 20)
            readonly property real begin: index === 0 ? 0 : 0.1 * poof.noise(index + 40)
            readonly property real end: 0.82 + 0.18 * poof.noise(index + 60)
            readonly property real t: poof.phase(begin, end)
            // Billows out fast, overshooting a touch, then drifts, rises and
            // swells as it thins, the way smoke spreads.
            readonly property real grow: poof.outBack(Math.min(1, t / 0.4))
            readonly property real size: poof.puffSize * (index === 0 ? 1.25 : 0.6 + 0.55 * poof.noise(index + 80)) * (0.3 + 0.8 * grow + 0.4 * t)
            readonly property real drift: 0.55 + 0.55 * poof.outCubic(t)

            width: size
            height: size
            radius: size / 2
            x: cloud.width / 2 + Math.cos(angle) * poof.spanX * reach * drift - size / 2
            y: cloud.height / 2 + Math.sin(angle) * poof.spanY * reach * drift - Style.spaceReal(10) * poof.outCubic(t) - size / 2
            color: root.barForeground
            // In at once, holding while it billows, thinning away after.
            opacity: Math.min(1, t / 0.08) * (1 - Math.pow(Math.max(0, t - 0.3) / 0.7, 1.4)) * 0.9
          }
        }
      }

      Repeater {
        model: 7

        Rectangle {
          required property int index
          readonly property real angle: Math.PI * 2 * (index + 0.5 + poof.noise(index + 100) * 0.6) / 7
          readonly property real reach: 1.15 + 0.6 * poof.noise(index + 120)
          readonly property real t: poof.phase(0.04, 0.7 + 0.2 * poof.noise(index + 140))
          readonly property real fly: poof.outCubic(t)
          readonly property real size: Style.spaceReal(2) + Style.spaceReal(1.5) * poof.noise(index + 160)

          width: size
          height: size
          radius: size / 2
          x: Math.cos(angle) * (poof.spanX + poof.puffSize * 0.6) * reach * fly - size / 2
          y: Math.sin(angle) * (poof.spanY + poof.puffSize * 0.6) * reach * fly - size / 2
          color: root.barForeground
          opacity: (t > 0 ? 1 : 0) * (1 - t) * 0.9
        }
      }
    }
  }

  component BarMoveGhostPanel: PanelWindow {
    id: moveGhostWindow

    required property var ghostScreen
    visible: root.barMoveActive && root.sameScreen(root.barMoveScreen, ghostScreen)
    color: "transparent"
    exclusionMode: ExclusionMode.Ignore
    WlrLayershell.namespace: "omarchy-bar-move-ghost"
    WlrLayershell.layer: WlrLayer.Overlay
    WlrLayershell.keyboardFocus: WlrKeyboardFocus.None

    anchors {
      top: true
      bottom: true
      left: true
      right: true
    }

    // Visual-only preview of the candidate edge. Keep the input region empty
    // so the overlay never steals the gesture area's active pointer grab.
    mask: Region {}

    // One fixed-geometry slab per edge, crossfaded on candidate changes.
    // Resizing a single slab between edges repaints mid-transition and
    // flickers; fading between static ones does not.
    Repeater {
      model: ["top", "bottom", "left", "right"]

      BorderSurface {
        id: edgeSlab

        required property string modelData
        readonly property bool edgeVertical: modelData === "left" || modelData === "right"
        readonly property int edgeSize: edgeVertical ? Style.bar.sizeVertical : Style.bar.sizeHorizontal

        x: modelData === "right" ? parent.width - edgeSize : 0
        y: modelData === "bottom" ? parent.height - edgeSize : 0
        width: edgeVertical ? edgeSize : parent.width
        height: edgeVertical ? parent.height : edgeSize
        color: root.transparent ? "transparent" : root.background
        borderSpec: Border.flat(root.barForeground, 1)
        visible: opacity > 0
        opacity: root.barMoveCandidate === modelData ? (root.transparent ? 0.45 : 0.7) : 0

        Behavior on opacity {
          NumberAnimation { duration: root.motion(140); easing.type: Easing.OutCubic }
        }
      }
    }
  }

  // The stock left and right sections: the whole section as one flat list.
  // The vertical bar uses them, and the horizontal one where the carousel is
  // off (`flat` false shows nothing, the carousel's zone lists take over).
  component LeftModules: ModuleList {
    property bool flat: true
    keys: flat ? root.layoutWidgets.sections.left : []
    spacers: flat
    region: "left"
    fixedEdge: "start"
  }

  component RightModules: ModuleList {
    property bool flat: true
    keys: flat ? root.layoutWidgets.sections.right : []
    spacers: flat
    region: "right"
    fixedEdge: "end"
  }

  // The gesture area under the whole bar, with the center sections drawn over
  // it in the middle of it.
  component CenterModules: Item {
    id: centerRoot

    property var window: null
    property var pool: null
    // False where a display notch has moved the center sections beside the
    // right one.
    property bool drawn: true

    // Where the center content starts and ends along the bar; the side strips
    // size themselves to the room outside these. With nothing drawn in the
    // middle both are the middle of the bar.
    property var space: null
    readonly property real contentStart: space && !centerSections.implicitWidth ? space.start : centerSections.x + centerSections.contentStart
    readonly property real contentEnd: space && !centerSections.implicitWidth ? space.end : centerSections.x + centerSections.contentEnd

    CenterGestureArea {
      anchors.fill: parent
      contentStart: centerRoot.contentStart
      contentEnd: centerRoot.contentEnd
    }

    CenterSections {
      id: centerSections
      width: parent.width
      height: parent.height
      x: centerRoot.space ? centerRoot.space.shift : 0
      window: centerRoot.window
      pool: centerRoot.pool
      active: centerRoot.drawn
    }
  }

  // The center box and the two sections hanging off its edges. In the middle
  // of the bar the box is centered, and centerBegin and centerEnd grow away
  // from it. Beside the right section the three run on as one, growing toward
  // the start of the bar. Placed by hand rather than by a Row or Column, which
  // cannot center one child and hang the others off it.
  component CenterSections: Item {
    id: sections

    property var window: null
    property var pool: null
    // Only one set of center sections per bar surface is active; the other
    // shows nothing.
    property bool active: true
    property bool besideRight: false

    implicitWidth: root.vertical ? root.barSize : beginList.width + centerBox.width + endList.width
    implicitHeight: root.vertical ? beginList.height + centerBox.height + endList.height : root.barSize

    // The stretch of the bar the three pieces cover, in the sections' own
    // coordinates (the whole bar when they fill it). A piece with nothing in it
    // takes no room, and an empty center leaves the middle of the bar.
    readonly property real contentStart: {
      var middle = (root.vertical ? height : width) / 2
      if (!active) return middle
      var begin = root.vertical ? beginList.y : beginList.x
      var box = root.vertical ? centerBox.y : centerBox.x
      var boxLength = root.vertical ? centerBox.height : centerBox.width
      var beginLength = root.vertical ? beginList.height : beginList.width
      if (beginLength > 0) return begin
      return boxLength > 0 ? box : (root.vertical ? endList.y : endList.x)
    }
    readonly property real contentEnd: {
      var middle = (root.vertical ? height : width) / 2
      if (!active) return middle
      var endStart = root.vertical ? endList.y : endList.x
      var endLength = root.vertical ? endList.height : endList.width
      var box = root.vertical ? centerBox.y : centerBox.x
      var boxLength = root.vertical ? centerBox.height : centerBox.width
      if (endLength > 0) return endStart + endLength
      return boxLength > 0 ? box + boxLength : (root.vertical ? beginList.y + beginList.height : beginList.x + beginList.width)
    }

    // Both placements sit at the bar surface's origin or anchor off its edge,
    // so the box's start in the sections is its start on the surface.
    readonly property real boxStart: root.vertical ? y + centerBox.y : x + centerBox.x
    onBoxStartChanged: syncPeekEdge()
    onActiveChanged: syncPeekEdge()
    onWindowChanged: syncPeekEdge()
    Component.onCompleted: syncPeekEdge()

    function syncPeekEdge() {
      if (active && window) window.peekEdge = BarModel.nextPeekEdge(window.peekEdge, boxStart, root.centerSectionRevealHeld)
    }

    Connections {
      target: root
      function onCenterSectionRevealHeldChanged() { sections.syncPeekEdge() }
    }

    ModuleList {
      id: beginList
      keys: sections.active ? root.layoutWidgets.sections.centerBegin : []
      window: sections.active ? sections.window : null
      pool: sections.pool
      region: "centerBegin"
      fixedEdge: "end"
      x: root.vertical ? Math.round((sections.width - width) / 2) : centerBox.x - width
      y: root.vertical ? centerBox.y - height : Math.round((sections.height - height) / 2)
    }

    ModuleList {
      id: endList
      keys: sections.active ? root.layoutWidgets.sections.centerEnd : []
      window: sections.active ? sections.window : null
      pool: sections.pool
      region: "centerEnd"
      fixedEdge: sections.besideRight ? "end" : "start"
      x: root.vertical ? Math.round((sections.width - width) / 2) : centerBox.x + centerBox.width
      y: root.vertical ? centerBox.y + centerBox.height : Math.round((sections.height - height) / 2)
    }

    CenterBox {
      id: centerBox
      window: sections.window
      pool: sections.pool
      active: sections.active
      fixedEdge: sections.besideRight ? "end" : "center"
      crossSize: root.vertical ? sections.width : sections.height
      x: root.vertical ? 0 : (sections.besideRight ? beginList.width : Math.round((sections.width - width) / 2))
      y: root.vertical ? Math.round((sections.height - height) / 2) : 0
    }
  }

  // The middle of the bar: the center section's widgets, centered as one
  // group. Empty, it takes no room and the sections beside it meet in the
  // middle of the bar. During a drag on its bar it is outlined like the
  // widgets, around what it holds, a spacer for the dragged widget included,
  // and empty it shows as a line across the bar. A drop lands in it anywhere
  // within the bar's thickness of its middle (BarModel.centerDropZone).
  component CenterBox: Item {
    id: box

    property var window: null
    property var pool: null
    property bool active: true
    property string fixedEdge: "center"
    // The bar's thickness: the least length along the bar a drop into the
    // box reaches.
    property real crossSize: 0
    readonly property bool dragHere: active && !!root.barDragSource && root.sameWindow(root.barDragWindow, window)
    readonly property bool dropInto: dragHere && root.barDragRegion === "center"
    readonly property real extent: root.vertical ? boxList.height : boxList.width

    width: root.vertical ? crossSize : extent
    height: root.vertical ? extent : crossSize

    Component.onCompleted: root.registerCenterBox(box)
    Component.onDestruction: root.unregisterCenterBox(box)

    ModuleList {
      id: boxList
      keys: box.active ? root.layoutWidgets.sections.center : []
      window: box.active ? box.window : null
      pool: box.pool
      region: "center"
      fixedEdge: box.fixedEdge
      firstEdge: box.fixedEdge === "center" ? "end" : ""
      lastEdge: box.fixedEdge === "center" ? "start" : ""
      x: Math.round((box.width - width) / 2)
      y: Math.round((box.height - height) / 2)
    }

    DropOutline {
      visible: box.dragHere
      length: box.extent
      dropInto: box.dropInto
      x: root.vertical ? Math.round((box.width - across) / 2) : 0
      y: root.vertical ? 0 : Math.round((box.height - across) / 2)
    }
  }

  // The outline of a dragged widget's room, inset from its edges: on the
  // ghost, on the room it leaves, and on the room it would land in.
  component RoomOutline: BorderSurface {
    anchors.fill: parent
    anchors.margins: Style.space(1)
    color: root.transparent ? "transparent" : root.background
    borderSpec: Border.flat(root.barForeground, 1)
    radius: Math.min(Style.cornerRadius, Math.min(width, height) / 2)
    opacity: root.transparent ? 0.22 : 0.32
  }

  // The outline of a section a drop can go into, the center box or the tray
  // section, during a drag: as wide across the bar as the dragged widget's
  // outline, and `length` along it, or a line where that is nothing.
  component DropOutline: BorderSurface {
    property real length: 0
    property bool dropInto: false
    readonly property real across: Math.max(1, (root.vertical ? root.barDragGhostWidth : root.barDragGhostHeight) - Style.space(1) * 2)

    width: root.vertical ? across : Math.max(1, length)
    height: root.vertical ? Math.max(1, length) : across
    color: "transparent"
    borderSpec: Border.flat(dropInto ? Commons.Color.accent : root.barForeground, 1)
    radius: Math.min(Style.cornerRadius, Math.min(width, height) / 2)
    opacity: dropInto ? 1 : 0.5
  }

  // A section's share of the room a drag has opened at one place, with a
  // faint copy of the dragged widget in it. It lives in the section's model
  // only while the room covers its place, and its length follows the room.
  component DragSpacer: Item {
    id: spacer

    required property var modelData
    property string region: ""
    // The zone of a left or right section this list is, "" for any other.
    property string zone: ""
    property var window: null
    readonly property int place: modelData.place
    readonly property var dragged: root.barDragSource
    // How much of the room is open here, along the bar.
    readonly property real length: dragged ? (root.barDragLengths[root.roomPlaceKey({ region: region, zone: zone, index: place })] || 0) : 0

    clip: true
    implicitWidth: root.vertical ? (dragged ? dragged.widgetWidth : 0) : length
    implicitHeight: root.vertical ? length : (dragged ? dragged.widgetHeight : 0)
    Layout.preferredWidth: implicitWidth
    Layout.preferredHeight: implicitHeight
    Layout.alignment: Qt.AlignLeft | Qt.AlignTop

    Component.onCompleted: root.registerDragSpacer(spacer)
    Component.onDestruction: root.unregisterDragSpacer(spacer)

    RoomOutline {}

    Image {
      anchors.centerIn: parent
      width: spacer.dragged ? spacer.dragged.widgetWidth : 0
      height: spacer.dragged ? spacer.dragged.widgetHeight : 0
      source: root.barDragImageUrl
      fillMode: Image.Stretch
      smooth: true
      opacity: 0.22
    }
  }

  component CenterGestureArea: MouseArea {
    id: gestureArea

    // Where the center content starts and ends along the bar (CenterModules).
    property real contentStart: width / 2
    property real contentEnd: width / 2
    property bool dragging: false
    property bool suppressClick: false
    property real pressedX: 0
    property real pressedY: 0
    readonly property real dragThreshold: Style.space(4)

    // Keep the desktop bar fixed like a macOS menu bar. The stock bar accepts
    // left-button gestures here to drag it between edges and double-click to
    // cycle its background; accepting no buttons makes both settings immutable
    // from accidental pointer gestures while preserving widget interactions.
    // (A MouseArea that accepts no buttons still gets the wheel, below.)
    acceptedButtons: Qt.NoButton
    cursorShape: Qt.ArrowCursor
    pressAndHoldInterval: 200

    function startDrag(x, y) {
      if (dragging) return
      dragging = true
      root.beginBarMove(root.targetWindow(gestureArea))
      var scenePoint = gestureArea.mapToItem(null, x, y)
      root.updateBarMove(root.windowScreenPoint(scenePoint, root.barMoveWindow))
    }

    onPressed: function(mouse) {
      dragging = false
      suppressClick = false
      pressedX = mouse.x
      pressedY = mouse.y
    }

    onPressAndHold: function(mouse) {
      // A widget above us propagates its composed press-and-hold down here without
      // ever handing over the grab, so we'd get no release or cancel to end the move.
      if (!gestureArea.pressed) return
      startDrag(mouse.x, mouse.y)
    }

    onPositionChanged: function(mouse) {
      if (!(mouse.buttons & Qt.LeftButton)) return

      if (!dragging) {
        var distance = Math.abs(mouse.x - pressedX) + Math.abs(mouse.y - pressedY)
        if (distance < dragThreshold) return
        startDrag(mouse.x, mouse.y)
        return
      }

      var scenePoint = gestureArea.mapToItem(null, mouse.x, mouse.y)
      root.updateBarMove(root.windowScreenPoint(scenePoint, root.barMoveWindow))
    }

    onReleased: function(mouse) {
      if (!dragging) return
      dragging = false
      suppressClick = true
      root.finishBarMove()
      mouse.accepted = true
    }

    onCanceled: {
      dragging = false
      suppressClick = false
      root.clearBarMove()
    }

    onClicked: function(mouse) {
      if (suppressClick) {
        suppressClick = false
        mouse.accepted = true
      }
    }

    onDoubleClicked: function(mouse) {
      if (suppressClick) {
        suppressClick = false
        return
      }
      if (mouse.button === Qt.LeftButton) {
        root.cycleBackground()
        mouse.accepted = true
      }
    }

    // Empty bar space beside a strip scrolls that strip; over the center
    // nothing scrolls.
    onWheel: function(wheel) {
      var along = root.vertical ? wheel.y : wheel.x
      var region = ""
      if (!root.vertical) {
        if (along < gestureArea.contentStart) region = "left"
        else if (along > gestureArea.contentEnd) region = "right"
      }
      wheel.accepted = region !== "" && root.scrollWheel(region, wheel, root.deckFor(region, root.targetWindow(gestureArea)))
    }
  }

  // A layout rather than a Row or Column: sizes drive it, so spacers and a
  // folding dragged widget move their neighbours as they grow and shrink,
  // and it keeps placing a widget folded to nothing where it left.
  component ModuleList: GridLayout {
    id: moduleListRoot

    // The widgets the list shows, by their keys (root.layoutWidgets).
    property var keys: []
    property string region: ""
    // The left and right sections are split into zones, each a list of its
    // own over a subset of the section's keys: "outer" (the bar's corner),
    // "inner" (beside the center), and the carousel strip (ScrollDeck, zone
    // ""). `indices` gives each key's index in the whole section, so a drag's
    // room (filed by section index) lands in the zone it belongs to. Every
    // other list shows a whole section: no zone, no indices.
    property string zone: ""
    property var indices: []
    // The edge of each module that stays put when the module grows: the side
    // this list is anchored by. The centered box grows both ways.
    property string fixedEdge: "center"
    // The edges the first and last of several modules grow from instead, if
    // not the list's own: the centered box's outer modules grow away from the
    // middle of the bar, as centerBegin's and centerEnd's do
    // (BarModel.slotEdge).
    property string firstEdge: ""
    property string lastEdge: ""
    // The bar surface the list is drawn on, where a drag opens room in it.
    // Null for a list that isn't drawn.
    property var window: null
    // The bar surface's widgets, which the list's slots show (WidgetPool).
    property var pool: null
    // Whether a drag opens room in this list. A zone with nothing in it shows
    // its well instead (PinWell), and a section drawn flat by LeftModules or
    // RightModules while the carousel runs shows nothing at all.
    property bool spacers: true
    // Tell stretch widgets in this list to hold their configured width (a
    // scrolling strip beside them would have them chase its edge).
    property bool blockStretch: false
    // Kept between updates, so a row stays the same object for as long as it
    // is shown (BarModel.zoneRows).
    property var rowMemo: ({})
    readonly property var listRows: BarModel.zoneRows(keys, indices,
      spacers && !(zone !== "" && keys.length === 0) ? root.sectionSpacers(region + (zone ? "/" + zone : ""), window) : [], rowMemo)

    visible: listRows.length > 0
    flow: root.vertical ? GridLayout.TopToBottom : GridLayout.LeftToRight
    rowSpacing: 0
    columnSpacing: 0

    Repeater {
      // Keyed rows, so a config change or a drag only adds, moves and removes
      // the slots and spacers that changed. A list makes no slots while it is
      // hidden, where they would hold their widgets out of sight, or before it
      // has the pool its slots take their widgets from, as the tray's drawer
      // section until its slot hands it one.
      model: ScriptModel {
        objectProp: "key"
        values: moduleListRoot.visible && moduleListRoot.pool ? moduleListRoot.listRows : []
      }

      delegate: DelegateChooser {
        role: "kind"

        DelegateChoice {
          roleValue: "spacer"

          DragSpacer {
            region: moduleListRoot.region
            zone: moduleListRoot.zone
            window: moduleListRoot.window
          }
        }

        DelegateChoice {
          ModuleSlot {
            required property var modelData
            widgetKey: modelData.key
            region: moduleListRoot.region
            fixedEdge: BarModel.slotEdge(moduleListRoot.keys.length, moduleListRoot.keys.indexOf(modelData.key), moduleListRoot.fixedEdge, moduleListRoot.firstEdge, moduleListRoot.lastEdge)
            pool: moduleListRoot.pool
            window: moduleListRoot.window
            blockStretch: moduleListRoot.blockStretch
          }
        }
      }
    }
  }

  // A side section as a carousel strip. Every widget is mounted and given an
  // x from BarModel.ringView: flat when everything fits, otherwise on an
  // endless ring scrolled by `offset`, with the widgets under the pointer
  // magnified and tilted like a dock. Its rows are a ModuleList's: the
  // strip's widgets and the room a drag opens among them.
  component ScrollDeck: Item {
    id: strip

    property var keys: []
    property var indices: []
    property string region: ""
    property string fixedEdge: "start"
    property var window: null
    property var pool: null
    // Right-side decks are home showing their tail, so the corner widgets
    // keep their corner and scrolling reveals the ones nearer the center.
    property bool fromEnd: false
    property real budget: 0
    property int released: 0
    // Arrow hit targets live outside the clipping rectangle. Never put
    // an invisible mouse area on top of a real widget.
    readonly property real rail: overflowing && root.edgeHints ? Math.min(root.edgeHintWidth, Math.floor(budget / 5)) : 0

    property var rowMemo: ({})
    readonly property var rows: BarModel.zoneRows(keys, indices, root.sectionSpacers(region, window), rowMemo)
    // Each row's place in the ring; rows come and go as a drag opens room.
    readonly property var rowIndexByKey: {
      var map = ({})
      for (var i = 0; i < rows.length; i++) map[rows[i].key] = i
      return map
    }
    function rowIndexOf(key) {
      var at = rowIndexByKey[key]
      return at === undefined ? -1 : at
    }

    readonly property bool built: visible && rows.length > 0 && !!pool
    // Gather a whole batch of resize events in one pass. The old cache
    // copied a growing map for every delegate and retained departed keys.
    property var measured: []
    onRowsChanged: Qt.callLater(measure)
    function measure() {
      var next = []
      for (var i = 0; i < delegates.count; i++) {
        var item = delegates.itemAt(i)
        next.push(item ? item.reportedWidth : 0)
      }
      measured = next
    }
    readonly property real total: BarModel.cumulativeWidths(measured)[measured.length] || 0
    readonly property bool overflowing: total > budget
    onOverflowingChanged: if (!overflowing) Qt.callLater(root.resetFlatStrips)
    readonly property real viewport: overflowing ? Math.max(0, budget - 2 * rail) : total
    readonly property real circumference: overflowing ? BarModel.ringLength(total, viewport, root.loopGap, measured) : 0
    readonly property bool panning: overflowing && (viewport <= root.loopGap || circumference > total + root.loopGap)
    readonly property real ring: panning ? 0 : circumference
    function stepFor(pixels) {
      return BarModel.scrollStep(measured, viewport, ring, targetOffset, pixels)
    }
    readonly property real homeOffset: BarModel.homeOffset(total, viewport, fromEnd)
    // The bar shares a distance from home; this deck's target is its own
    // home plus that distance, so a moving home (the center breathing) and
    // a different viewport on another monitor both come out right.
    readonly property real targetOffset: {
      if (!overflowing) return 0
      var target = homeOffset + root.deltaOf(region)
      return panning ? Util.clamp(target, 0, total - viewport) : target
    }
    property real offset: 0
    property bool easing: true
    property bool hovering: false
    property real focalX: 0
    // 0 → 1 as the pointer arrives, so magnification fades in and out.
    property real magnifyLevel: 0

    readonly property var view: BarModel.ringView(measured, viewport, ring, offset, overflowing,
      hovering ? focalX : null, root.magnify * magnifyLevel, root.magnifyRadius, root.tilt)
    readonly property int hiddenCount: {
      var count = 0
      for (var i = 0; i < view.shown.length; i++) if (measured[i] > 0 && !view.shown[i]) count++
      return count
    }

    function offsetToReveal(index) {
      return BarModel.offsetToReveal(measured, viewport, ring, offset, index)
    }

    // Positions repeat every `ring` pixels, so any target plus a whole number
    // of rings draws the same frame. Ease to the equivalent nearest the
    // current offset: a long way home after many loops becomes the short
    // way round, and a change that is exactly whole rings is a silent jump.
    onTargetOffsetChanged: syncOffset()
    onRingChanged: syncOffset()
    function syncOffset() {
      var target = ring > 0 ? BarModel.nearestHome(offset, targetOffset, ring) : targetOffset
      if (!overflowing || Math.abs(target - offset) < 0.5) {
        easing = false
        offset = target
        easing = true
      } else {
        offset = target
      }
    }

    Behavior on offset {
      enabled: strip.easing && root.scrollAnimationMs > 0
      NumberAnimation { duration: root.scrollAnimationMs; easing.type: Easing.OutCubic }
    }
    Behavior on magnifyLevel {
      NumberAnimation { duration: 160; easing.type: Easing.OutCubic }
    }

    visible: rows.length > 0
    implicitWidth: viewport
    implicitHeight: root.barSize
    width: implicitWidth
    height: implicitHeight
    clip: overflowing

    Component.onCompleted: root.registerDeck(strip)
    Component.onDestruction: root.unregisterDeck(strip)

    HoverHandler {
      id: stripHover
      enabled: strip.overflowing && root.magnify > 0
      onPointChanged: strip.focalX = point.position.x
      onHoveredChanged: {
        strip.hovering = hovered
        strip.magnifyLevel = hovered ? 1 : 0
      }
    }

    Repeater {
      id: delegates
      model: ScriptModel {
        objectProp: "key"
        values: strip.built ? strip.rows : []
      }

      delegate: DelegateChooser {
        role: "kind"

        DelegateChoice {
          roleValue: "spacer"

          DragSpacer {
            readonly property int rowIndex: strip.rowIndexOf(modelData.key)
            region: strip.region
            zone: ""
            window: strip.window
            x: strip.view.x[rowIndex] || 0
            anchors.verticalCenter: parent.verticalCenter
            readonly property real reportedWidth: implicitWidth
            onReportedWidthChanged: Qt.callLater(strip.measure)
          }
        }

        DelegateChoice {
          ModuleSlot {
            id: deckSlot
            required property var modelData
            readonly property int rowIndex: strip.rowIndexOf(modelData.key)

            widgetKey: modelData.key
            region: strip.region
            fixedEdge: strip.fixedEdge
            pool: strip.pool
            window: strip.window
            deck: strip
            deckIndex: rowIndex
            shown: rowIndex >= 0 && strip.view.shown[rowIndex] === true
            x: strip.view.x[rowIndex] || 0
            anchors.verticalCenter: parent.verticalCenter
            magnifyScale: strip.view.s[rowIndex] || 1
            tiltAngle: strip.view.a[rowIndex] || 0

            reportedWidth: implicitWidth
            onReportedWidthChanged: Qt.callLater(strip.measure)
          }
        }
      }
    }
  }

  // The drop target for an empty pinned zone, shown only while a drag is
  // live. Dropping here pins the widget to this corner.
  component PinWell: Item {
    id: well

    property string region: ""
    property string kind: "outer"
    property var list: null
    readonly property bool isPinWell: true
    readonly property bool active: root.barDragSource !== null && list !== null && list.keys.length === 0

    visible: active
    width: active ? Style.space(30) : 0
    height: root.barSize
    z: 5

    Component.onCompleted: root.registerPinWell(well)
    Component.onDestruction: root.unregisterPinWell(well)

    Rectangle {
      anchors.fill: parent
      anchors.margins: Style.space(4)
      radius: Math.min(Style.cornerRadius, height / 2)
      color: Commons.Color.accent
      opacity: root.barDragTarget && root.barDragTarget.well === well ? 0.35 : 0.14
      border.width: 1
      border.color: Commons.Color.accent

      Behavior on opacity {
        NumberAnimation { duration: 120 }
      }
    }

    Text {
      anchors.centerIn: parent
      textFormat: Text.PlainText
      text: well.kind === "inner" ? "◉" : "⊙"
      color: Commons.Color.accent
      font.family: root.fontFamily
      font.pixelSize: Style.font.body
      renderType: Text.NativeRendering
    }
  }

  // A soft outline around a corner's pinned widgets while a drag is live, so
  // the corner reads as the place to drop things that should stay put.
  component PinZoneGlow: Rectangle {
    property var zone: null

    visible: root.barDragSource !== null && zone !== null && zone.keys.length > 0
    x: zone ? zone.x - Style.space(3) : 0
    y: zone ? zone.y - Style.space(2) : 0
    width: zone ? zone.width + Style.space(6) : 0
    height: zone ? zone.height + Style.space(4) : 0
    radius: Math.min(Style.cornerRadius, height / 2)
    color: Commons.Color.accent
    opacity: 0.12
    border.width: 1
    border.color: Commons.Color.accent
    z: -1
  }

  // The chevron has a dedicated hit target just outside the moving strip.
  component EdgeHint: Item {
    id: hint

    property var deck: null
    property bool atEnd: false
    readonly property bool active: root.edgeHints && deck !== null && deck.built && deck.overflowing
    readonly property bool tooltipHovered: false

    visible: active && width > 0
    clip: true
    width: deck ? deck.rail : 0
    height: root.barSize
    x: deck ? (atEnd ? deck.x + deck.width : deck.x - width) : 0
    y: deck ? deck.y : 0
    z: 20

    Text {
      id: chevron
      anchors.verticalCenter: parent.verticalCenter
      anchors.horizontalCenter: parent.horizontalCenter
      textFormat: Text.PlainText
      text: hint.atEnd ? "›" : "‹"
      color: Commons.Color.accent
      font.family: root.fontFamily
      font.pixelSize: Style.font.body + 6
      font.bold: true
      renderType: Text.NativeRendering

      SequentialAnimation on opacity {
        running: hint.visible
        loops: Animation.Infinite
        NumberAnimation { from: 0.35; to: 1; duration: 900; easing.type: Easing.InOutSine }
        NumberAnimation { from: 1; to: 0.35; duration: 900; easing.type: Easing.InOutSine }
      }
    }

    MouseArea {
      anchors.fill: parent
      acceptedButtons: Qt.LeftButton | Qt.RightButton
      cursorShape: Qt.PointingHandCursor

      onClicked: function(mouse) {
        if (!hint.deck) return
        if (mouse.button === Qt.RightButton) { root.scrollHome(hint.deck.region, true); return }
        root.scrollBy(hint.deck.region, hint.deck.stepFor(hint.atEnd ? root.scrollStep : -root.scrollStep), hint.deck)
      }

      onWheel: function(wheel) {
        wheel.accepted = !!hint.deck && root.scrollWheel(hint.deck.region, wheel, hint.deck)
      }
    }
  }

  // The tray section's list, which the tray's slot draws inside the tray's
  // drawer and hands its bar surface's pool and window.
  Component {
    id: traySectionComponent

    ModuleList {
      keys: root.layoutWidgets.sections.tray
      region: "tray"
    }
  }

  // A bar surface's widgets: one for each entry in the layout, under the key
  // it keeps wherever it moves (root.layoutWidgets), and lent to the slot
  // that shows it in whichever section that is. A widget moved to another
  // section goes from the slot it leaves to the one made for it there,
  // rather than being built again. Between the two, as one section's list
  // lets go of it and the other's takes it up, it waits here, out of sight
  // and out of the pointer's way. It goes when its entry leaves the layout,
  // and with its bar surface.
  component WidgetPool: Item {
    id: widgetPool

    // Key -> its WidgetHost, and the ModuleSlot showing it.
    property var hosts: ({})
    property var slots: ({})
    // Widgets survive moves between lists. Measure once per event-loop turn
    // from those stable hosts, never from a list we just emptied. Freeze
    // the partition during a drag so the pointer keeps its original grab.
    property var widths: ({})
    function measure() {
      if (root.vertical || root.barDragSource) return
      var next = {}
      var changed = false
      for (var key in hosts) {
        var host = hosts[key]
        if (!host) continue
        next[key] = host.widgetWidth
        if (next[key] !== widths[key]) changed = true
      }
      if (changed || Object.keys(next).length !== Object.keys(widths).length) widths = next
    }
    Connections {
      target: root
      function onBarDragSourceChanged() { Qt.callLater(widgetPool.measure) }
    }

    width: 0
    height: 0
    clip: true

    // A slot for a key takes its widget, from the pool or from the slot that
    // had it, whichever of the two lists changes first.
    function claim(slot) {
      var key = slot.widgetKey
      var last = slots[key]
      if (last && last !== slot) last.host = null
      slots[key] = slot
      var host = hosts[key] || null
      slot.host = host
      if (host) host.owner = slot
    }

    function release(slot) {
      var key = slot.widgetKey
      if (slots[key] !== slot) return
      delete slots[key]
      slot.host = null
      if (hosts[key]) hosts[key].owner = null
    }

    function addHost(host) {
      hosts[host.key] = host
      Qt.callLater(widgetPool.measure)
      var slot = slots[host.key] || null
      host.owner = slot
      if (slot) slot.host = host
    }

    function removeHost(host) {
      if (hosts[host.key] !== host) return
      delete hosts[host.key]
      Qt.callLater(widgetPool.measure)
      var slot = slots[host.key]
      if (slot) slot.host = null
    }

    // Keys alone, in a fixed order: a widget's row never moves or changes,
    // and is added and removed with its entry.
    Instantiator {
      model: ScriptModel { values: root.layoutWidgets.keys }
      delegate: WidgetHost { pool: widgetPool }
    }
  }

  // One widget on a bar surface, loaded from its entry, and drawn in the slot
  // that holds it (WidgetPool). It hands the widget its settings, the bar,
  // and the edge its slot's section grows from.
  component WidgetHost: Item {
    id: host

    required property string modelData
    property var pool: null
    readonly property string key: modelData
    readonly property var entry: root.layoutWidgets.entries[key] || null
    // The slot showing it, set by the pool; null while it waits there.
    property var owner: null
    // Whether a slot has held it yet. The widget is loaded only then, so it
    // knows the edge its section grows from before it has a bar.
    property bool placed: false
    readonly property bool dragSource: !!owner && owner.dragSource
    property bool inTraySection: false
    readonly property bool underFullscreen: !!owner && !!owner.window && !!owner.window.underFullscreen
    // The edge it grows from, as the slot that last held it says.
    property string fixedEdge: "center"
    readonly property string moduleName: root.entryId(entry)
    // Widgets that stretch to fill their section's free room (Burn Bar,
    // Beatdeck) measure that room from screen positions, which a scrolling
    // ring keeps changing. On an overflowing strip, or beside one, they are
    // told not to stretch and settle at their configured width; on a flat
    // strip they fill the room exactly as they do on the stock bar.
    readonly property var moduleSettings: {
      var settings = root.entrySettings(entry)
      if (!owner || owner.stripScrolling !== true) return settings
      var copy = {}
      for (var key in settings) copy[key] = settings[key]
      copy.stretch = false
      return copy
    }
    readonly property string customType: root.customModuleType(entry)
    readonly property var registryMetadata: root.barWidgetRegistry.metadataFor(root.canonicalWidgetId(moduleName))
    readonly property bool firstParty: registryMetadata && registryMetadata.firstParty === true
    readonly property string pluginApiId: registered ? root.canonicalWidgetId(moduleName) : "bar-entry:" + moduleName
    // Re-evaluate when the registry mutates (Component reference changes,
    // plugin enabled/disabled, etc.). Reading the `widgets` property creates
    // the binding dependency — the wrapped function call alone wouldn't.
    readonly property var registryComponent: {
      var w = root.barWidgetRegistry.widgets
      if (customType) return null
      var registryName = root.canonicalWidgetId(moduleName)
      return w[registryName] ? w[registryName].component : null
    }
    readonly property bool qmlCustom: customType === "qml"
    readonly property bool commandCustom: customType === "command"
    readonly property bool registered: registryComponent !== null
    readonly property var activeItem: {
      if (registered) return registryLoader.item
      if (qmlCustom) return qmlLoader.item
      return componentLoader.item
    }
    readonly property real widgetWidth: activeItem && activeItem.visible ? (root.vertical ? root.barSize : activeItem.implicitWidth) : 0
    onWidgetWidthChanged: if (pool) Qt.callLater(pool.measure)
    readonly property real widgetHeight: activeItem && activeItem.visible ? activeItem.implicitHeight : 0

    parent: owner ? owner.widgetHolder : pool
    width: widgetWidth
    height: widgetHeight

    Component.onCompleted: {
      if (pool) pool.addHost(host)
      root.registerWidgetHost(host)
    }
    Component.onDestruction: {
      if (pool) pool.removeHost(host)
      root.unregisterWidgetHost(host)
    }

    // Waiting in the pool, it keeps the edge it had, so a widget handed from
    // one section to another hears only of the edge it lands with.
    onOwnerChanged: {
      if (!owner) {
        unplaced.restart()
        return
      }
      fixedEdge = owner.fixedEdge
      inTraySection = owner.region === "tray"
      placed = true
    }
    // Resizing a display can leave a regular widget without a slot for
    // several frames. Keep it mounted until its key leaves the pool. Only
    // the tray drawer may retain entries with no surface to display them.
    Timer {
      id: unplaced
      interval: 0
      onTriggered: if (!host.owner && root.layoutWidgets.sections.tray.indexOf(host.key) !== -1) host.placed = false
    }
    Connections {
      target: host.owner
      function onFixedEdgeChanged() { host.fixedEdge = host.owner.fixedEdge }
    }

    Loader {
      id: componentLoader
      active: host.placed && !host.qmlCustom && !host.registered
      sourceComponent: host.commandCustom ? customCommandModuleComponent : emptyModuleComponent
      width: host.widgetWidth
      height: host.widgetHeight
      opacity: host.dragSource ? 0.22 : 1.0
      onLoaded: {
        host.injectProps()
        Qt.callLater(host.injectProps)
      }
    }

    Loader {
      id: registryLoader
      active: host.placed && host.registered
      sourceComponent: host.registered ? host.registryComponent : null
      width: host.widgetWidth
      height: host.widgetHeight
      opacity: host.dragSource ? 0.22 : 1.0
      onLoaded: {
        host.injectProps()
        Qt.callLater(host.injectProps)
      }
    }

    Loader {
      id: qmlLoader
      active: host.placed && host.qmlCustom
      source: host.qmlCustom ? root.customModuleSource(host.entry) : ""
      width: host.widgetWidth
      height: host.widgetHeight
      opacity: host.dragSource ? 0.22 : 1.0
      onLoaded: {
        host.injectProps()
        Qt.callLater(host.injectProps)
      }
    }

    onActiveItemChanged: Qt.callLater(injectProps)
    onModuleSettingsChanged: injectProps()
    onFixedEdgeChanged: injectProps()
    onInTraySectionChanged: injectProps()
    onUnderFullscreenChanged: injectProps()

    function injectProps() {
      var target = activeItem
      if (!target) return
      // Ahead of bar: a widget can start laying itself out the moment it has
      // a bar, as the indicators do by reporting which are already active.
      if ("fixedEdge" in target) target.fixedEdge = fixedEdge
      if ("inTraySection" in target) target.inTraySection = inTraySection
      if ("bar" in target) target.bar = firstParty
        ? root : root.pluginBarApiFor(pluginApiId, moduleName, registered)
      if ("moduleName" in target) target.moduleName = moduleName
      if ("settings" in target) target.settings = moduleSettings
      if ("underFullscreen" in target && ((registered && firstParty) || target.acceptsUnderFullscreen === true))
        target.underFullscreen = underFullscreen
    }

    Component {
      id: customCommandModuleComponent
      CustomCommandModule { entry: host.entry }
    }
  }

  // A widget's place in its section. It shows the widget its bar surface
  // keeps under its key, lent by the pool (WidgetPool), is sized by it, and
  // takes the pointer: clicks, the open-panel mark, and drags.
  component ModuleSlot: Item {
    id: slot

    property string widgetKey: ""
    property string region: ""
    property string fixedEdge: "center"
    property var pool: null
    // The bar surface its section is drawn on.
    property var window: null
    // The widget, while the slot holds it (WidgetPool.claim).
    property var host: null
    // Set by the ScrollDeck that owns the slot, on a side strip: deck is the
    // strip, `shown` is false while the slot is scrolled past its edge, and
    // magnifyScale/tiltAngle carry the dock effect. Any other slot is always
    // shown, with none of it.
    property var deck: null
    property int deckIndex: -1
    property bool shown: true
    property real magnifyScale: 1
    property real tiltAngle: 0
    // The width the strip lays out with. It eases toward the real width, so
    // a widget that changes size (Burn Bar, a now-playing title) flows the
    // strip to its new shape instead of jumping every neighbour at once.
    property real reportedWidth: 0
    // Growth is reserved at once so a growing widget never paints over its
    // neighbour; only shrinking eases, which closes the gap smoothly.
    Behavior on reportedWidth {
      enabled: slot.deck !== null && root.scrollAnimationMs > 0 && slot.implicitWidth < slot.reportedWidth
      NumberAnimation { duration: 180; easing.type: Easing.OutCubic }
    }
    // Held by the list that shows a pinned zone beside a scrolling strip.
    property bool blockStretch: false
    readonly property bool stripScrolling: (deck !== null && deck.overflowing) || blockStretch
    readonly property var entry: host ? host.entry : null
    readonly property string moduleName: host ? host.moduleName : ""
    readonly property var activeItem: host ? host.activeItem : null
    readonly property bool hovered: moduleHover.hovered
    readonly property bool dragSource: root.barDragSource === slot
    // A widget let go of past the removal threshold leaves the bar the
    // moment its poof starts, though its entry stays in the layout until
    // the poof has played.
    readonly property bool removalPending: root.isPendingRemoval(widgetKey)
    readonly property bool panelOpen: root.activePopout === slot.activeItem
    // Modules bigger than the mark they want (a text label in a padded slot,
    // a multi-line stack on a vertical bar) can say how long the open-panel
    // dot should be along the bar, so it tracks what the module paints
    // instead of a fraction of whatever slot it happens to fill.
    readonly property real panelIndicatorExtent: {
      var mark = panelIndicatorItem
      if (mark) return Math.max(Style.space(10), Math.round((root.vertical ? mark.height : mark.width) * 0.55))
      var key = root.vertical ? "openPanelIndicatorHeight" : "openPanelIndicatorWidth"
      var hint = activeItem && key in activeItem ? activeItem[key] : undefined
      if (hint !== undefined && hint !== null && hint > 0) return Math.round(hint)
      return Math.max(Style.space(10), Math.round((root.vertical ? slot.widgetHeight : slot.widgetWidth) * 0.55))
    }
    // A module holding several things a panel can open from (the tray's
    // icons) names the one whose panel is open, and the mark sits under it
    // rather than under the middle of the module.
    readonly property Item panelIndicatorItem: activeItem && "openPanelIndicatorItem" in activeItem ? activeItem.openPanelIndicatorItem : null
    readonly property real panelIndicatorCenter: {
      var mark = panelIndicatorItem
      if (!mark) return (root.vertical ? widgetArea.height : widgetArea.width) / 2
      // A menu opened while the drawer is still sliding open moves with it;
      // mapToItem alone would not re-run as the item moves.
      var reveal = "revealProgress" in activeItem ? activeItem.revealProgress : 0
      var point = mark.mapToItem(widgetArea, mark.width / 2, mark.height / 2)
      return root.vertical ? point.y : point.x
    }
    // The tray, or a clone of it, hosts the tray section in its drawer; one
    // inside the drawer does not, so the section never holds itself.
    readonly property bool hostsTraySection: region !== "tray" && !!activeItem && "sectionHost" in activeItem
    // Its drawer section is outlined while a widget that could go in it is
    // dragged on this bar, as the center box is.
    readonly property bool traySectionShown: hostsTraySection && root.traySectionDragActive && root.sameWindow(root.barDragWindow, window)
    // The part of the section the drawer shows, in the slot's widget area,
    // or null while the drawer hides all of it (the tray's sectionShown).
    readonly property var traySectionGeometry: {
      var shown = hostsTraySection ? activeItem.sectionShown : null
      if (!shown) return null
      return { x: holder.x + shown.x, y: holder.y + shown.y, width: shown.width, height: shown.height }
    }
    // Where the section is now, for a drop: as traySectionGeometry, or for a
    // tray cloned before trays said how much of it shows, the whole section.
    function traySectionNow() {
      if (!hostsTraySection) return null
      if ("sectionShown" in activeItem) return traySectionGeometry
      var area = activeItem.sectionHost
      if (!area) return null
      var point = area.mapToItem(widgetArea, 0, 0)
      return { x: point.x, y: point.y, width: area.width, height: area.height }
    }

    function traySectionContains(x, y) {
      var area = hostsTraySection ? activeItem.sectionHost : null
      if (!area || !area.visible || area.width <= 0 || area.height <= 0) return false
      var point = slot.mapToItem(area, x, y)
      return point.x >= 0 && point.y >= 0 && point.x <= area.width && point.y <= area.height
    }
    readonly property real widgetWidth: host ? host.widgetWidth : 0
    readonly property real widgetHeight: host ? host.widgetHeight : 0
    // Its length along the bar. The dragged widget keeps its place's share
    // of the room: all of it until the room moves away.
    readonly property real alongLength: removalPending ? 0 : dragSource
      ? (root.barDragLengths[root.barDragHome] || 0)
      : (root.vertical ? widgetHeight : widgetWidth)

    // Where the dragged widget lands when it goes back where it was.
    readonly property Item widgetRoom: widgetArea
    // Where the pool puts the widget.
    readonly property Item widgetHolder: holder
    // The section's layout sizes the slot by these, and lines slots up at
    // their start across the bar rather than centering them.
    // Handed to it as preferred sizes, since a layout left to read a size
    // that drops from a fraction of a pixel to nothing keeps the old size,
    // leaving a hole where a widget hid itself.
    implicitWidth: root.vertical ? widgetWidth : alongLength
    implicitHeight: root.vertical ? alongLength : widgetHeight
    Layout.preferredWidth: implicitWidth
    Layout.preferredHeight: implicitHeight
    Layout.alignment: Qt.AlignLeft | Qt.AlignTop
    z: modulePointer.dragging ? 100 : (magnifyScale > 1.001 ? 1 + magnifyScale : 0)

    // The dock effect: swell toward the pointer and tilt away from it around
    // the vertical axis, so the strip reads as a ring curving into the bar.
    transform: [
      Rotation {
        origin.x: slot.width / 2
        origin.y: slot.height / 2
        axis { x: 0; y: 1; z: 0 }
        angle: slot.tiltAngle
      },
      Scale {
        origin.x: slot.width / 2
        origin.y: slot.height / 2
        xScale: slot.magnifyScale
        yScale: slot.magnifyScale
      }
    ]

    Component.onCompleted: {
      if (pool) pool.claim(slot)
      root.registerModuleSlot(slot)
    }
    Component.onDestruction: {
      if (root.pendingSummon && root.pendingSummon === slot.activeItem) root.pendingSummon = null
      // Later, since a slot goes while its section's model is being changed,
      // which the drag's room feeds.
      if (root.barDragSource === slot) Qt.callLater(root.clearBarDrag)
      if (pool) pool.release(slot)
      root.unregisterModuleSlot(slot)
    }

    HoverHandler { id: moduleHover }

    // The widget at its own size. Lifted out by a drag, it folds away with
    // its room.
    Item {
      id: widgetArea

      width: root.vertical ? slot.widgetWidth : slot.alongLength
      height: root.vertical ? slot.alongLength : slot.widgetHeight
      clip: slot.dragSource || slot.removalPending

      RoomOutline { visible: slot.dragSource }

      // Folding away under a drag, the slot keeps the widget centred, like
      // the copy in the room it opens (DragSpacer).
      Item {
        id: holder
        anchors.centerIn: parent
        width: slot.widgetWidth
        height: slot.widgetHeight
      }

      // The tray section's outline, as the center box's: around what it
      // holds, the room for the dragged widget included, or a line where it
      // holds nothing. Drawn over the tray rather than in its drawer, whose
      // clip would hide an empty section's line.
      DropOutline {
        readonly property var section: slot.traySectionGeometry || { x: 0, y: 0, width: 0, height: 0 }

        visible: slot.traySectionShown && !!slot.traySectionGeometry
        length: root.vertical ? section.height : section.width
        dropInto: root.barDragRegion === "tray"
        x: root.vertical ? Math.round((parent.width - across) / 2) : section.x
        y: root.vertical ? section.y : Math.round((parent.height - across) / 2)
        z: 40
      }

      Rectangle {
        id: openPanelIndicator

        readonly property int inset: Style.space(2)

        visible: opacity > 0
        opacity: slot.panelOpen && !slot.dragSource ? 0.9 : 0
        color: Commons.Color.accent
        radius: Math.min(width, height) / 2
        width: root.vertical ? Style.space(2) : slot.panelIndicatorExtent
        height: root.vertical ? slot.panelIndicatorExtent : Style.space(2)
        // The mark sits on the module's inner edge — the one facing the
        // desktop — so it underlines a top bar, overlines a bottom one, and
        // points inward from a left or right one. It reads as pointing at the
        // panel that opens on that side.
        // Snap toward the start of the slot, matching native glyph rendering.
        x: root.vertical
          ? (root.position === "left" ? parent.width - width - inset : inset)
          : Math.floor(slot.panelIndicatorCenter - width / 2)
        y: root.vertical
          ? Math.floor(slot.panelIndicatorCenter - height / 2)
          : (root.position === "top" ? parent.height - height - inset : inset)
        z: 50

        Behavior on opacity {
          NumberAnimation { duration: root.motion(120); easing.type: Easing.OutCubic }
        }
      }
    }

    // The tray section's widgets, drawn inside the tray's drawer. They are
    // ordinary module slots of their own region, so they open panels, drag
    // and keep settings the way widgets on the bar do.
    // Built through a Component outside ModuleSlot: a module list holds
    // module slots, so one declared in here would make the types a cycle.
    Loader {
      id: traySectionLoader
      readonly property Item host: slot.hostsTraySection ? slot.activeItem.sectionHost : null
      parent: host || slot
      active: !!host
      sourceComponent: traySectionComponent
    }
    Binding { target: traySectionLoader.item; property: "window"; value: slot.window }
    Binding { target: traySectionLoader.item; property: "pool"; value: slot.pool }
    // Its widgets grow from the edge the tray anchors the section by.
    Binding { target: traySectionLoader.item; property: "fixedEdge"; value: slot.hostsTraySection && slot.activeItem.sectionEdge || "center" }

    MouseArea {
      id: modulePointer

      property bool dragging: false
      property bool suppressClick: false
      // This area sits over the slot's widget and takes its press, so the
      // widget never sees itself held; it's told, for its press feedback.
      property var heldTarget: null
      property real pressedX: 0
      property real pressedY: 0
      readonly property bool canReorder: root.shell && typeof root.shell.mutateShellConfig === "function"
      readonly property real dragThreshold: Style.space(4)

      anchors.fill: parent
      acceptedButtons: Qt.LeftButton
      // Sized by the widget, not the slot, which a drag can shrink to nothing
      // under the pointer that holds it. A drag must survive its own strip
      // scrolling under it (wheel while pressed), so the area only follows
      // `shown` when idle.
      enabled: slot.visible && slot.widgetWidth > 0 && slot.widgetHeight > 0 && (slot.shown || slot.deck === null || dragging || slot.deck.view.on[slot.deckIndex] === true)
      propagateComposedEvents: true
      // Only the hovered slot needs the hit test; without the guard every
      // slot on every monitor re-ran it on each click target change.
      cursorShape: moduleHover.hovered && root.moduleClickTargetAt(slot, mouseX, mouseY) ? Qt.PointingHandCursor : Qt.ArrowCursor
      // Do not assign drag.target here: the section's layout places
      // ModuleSlot, and moving slot.x/slot.y by hand fights it. The ghost
      // follows the pointer instead.

      onPressed: function(mouse) {
        // A press on a widget in the tray's drawer belongs to that widget's
        // own slot, underneath this one, so it drags that widget, not the tray.
        if (slot.traySectionContains(mouse.x, mouse.y)) {
          mouse.accepted = false
          return
        }
        dragging = false
        suppressClick = false
        pressedX = mouse.x
        pressedY = mouse.y
        hold(root.moduleClickTargetAt(slot, mouse.x, mouse.y), mouse.button)
        root.finishBarSettle()
        root.clearBarDrag()
        root.holdFromClick(slot.region)
      }

      function hold(target, button) {
        if (heldTarget && heldTarget !== target && "heldButtons" in heldTarget) heldTarget.heldButtons = Qt.NoButton
        heldTarget = target && "heldButtons" in target ? target : null
        if (heldTarget) heldTarget.heldButtons = button
      }

      onPositionChanged: function(mouse) {
        if (!canReorder || !(mouse.buttons & Qt.LeftButton)) return

        var distance = Math.abs(mouse.x - pressedX) + Math.abs(mouse.y - pressedY)
        if (distance >= dragThreshold) {
          if (!dragging) root.beginBarDrag(slot, pressedX, pressedY)
          dragging = true
          hold(null)
          root.hideTooltip(slot.activeItem)
        }

        // A drag let go of from elsewhere (onLayoutWidgetsChanged) stays let
        // go of until the button comes up.
        if (dragging && root.barDragSource === slot) {
          var scenePoint = slot.mapToItem(null, mouse.x, mouse.y)
          var screenPoint = root.barDragScreenPoint(scenePoint)
          root.barDragSceneX = scenePoint.x
          root.barDragSceneY = scenePoint.y
          root.barDragScreenX = screenPoint.x
          root.barDragScreenY = screenPoint.y

          var drop = root.moduleDropAtScene(scenePoint, slot)
          root.barDragTarget = drop
          root.moveDragRoom(drop)
          root.setBarDragRemoveArmed(!drop && root.moduleRemoveDistance(screenPoint) >= root.barDragRemoveDistance)
        }
      }

      onReleased: function(mouse) {
        var wasDragging = dragging
        hold(null)

        dragging = false

        if (wasDragging) {
          suppressClick = true
          if (root.barDragSource === slot && root.barDragRemoveArmed) root.removeBarDrag(slot)
          else if (root.barDragSource === slot) root.settleBarDrag(slot)
          mouse.accepted = true
        } else {
          root.clearBarDrag()
          mouse.accepted = false
        }
      }

      onCanceled: {
        dragging = false
        suppressClick = false
        hold(null)
        root.clearBarDrag()
      }

      onClicked: function(mouse) {
        if (suppressClick) {
          suppressClick = false
          mouse.accepted = true
          return
        }

        if (!root.pressModuleClickTarget(slot, mouse.button, mouse.x, mouse.y)) mouse.accepted = false
      }

      // On a strip that overflows, the wheel scrolls the strip even over a
      // widget that would otherwise take it (volume, brightness). Hold Ctrl
      // to reach the widget instead. When everything fits, the widget keeps
      // the wheel as before.
      onWheel: function(wheel) {
        var strip = slot.deck
        if (!strip || !strip.overflowing || !root.wheelScrolling || (wheel.modifiers & Qt.ControlModifier)) {
          wheel.accepted = false
          return
        }
        wheel.accepted = root.scrollWheel(strip.region, wheel, strip)
      }
    }
  }

  component CustomCommandModule: WidgetButton {
    id: customRoot

    required property var entry
    // Writable, as on any widget: its host hands it the same values.
    property string moduleName: root.entryId(entry)
    property var settings: root.entrySettings(entry)
    property string outputText: ""
    property string outputTooltip: ""
    property bool outputActive: false

    function setting(name, fallback) {
      var value = settings ? settings[name] : undefined
      return value === undefined || value === null ? fallback : value
    }

    function update(raw) {
      var data = Util.parseModuleJson(raw)
      var klass = data.class || data.alt || ""

      outputText = data.text || String(raw || "").trim()
      outputTooltip = data.tooltip || String(setting("tooltip", ""))
      outputActive = klass === "active" || (Array.isArray(klass) && klass.indexOf("active") !== -1)
    }

    bar: root
    text: outputText || String(setting("text", ""))
    tooltipText: outputTooltip || String(setting("tooltip", ""))
    active: outputActive
    keepSpace: setting("keepSpace", false) === true
    horizontalMargin: Number(setting("horizontalMargin", 7.5))
    verticalPadding: Number(setting("verticalPadding", 6))
    fontSize: Number(setting("fontSize", 12))

    onPressed: function(button) {
      var command = ""
      if (button === Qt.RightButton)
        command = String(setting("onRightClick", ""))
      else if (button === Qt.MiddleButton)
        command = String(setting("onMiddleClick", ""))
      else
        command = String(setting("onClick", ""))

      if (command) root.run(command)
    }

    Process {
      id: customProc
      command: ["bash", "-lc", String(customRoot.setting("exec", ""))]
      stdout: StdioCollector {
        waitForEnd: true
        onStreamFinished: customRoot.update(text)
      }
    }

    Timer {
      interval: Math.max(1, Number(customRoot.setting("interval", 5))) * 1000
      running: String(customRoot.setting("exec", "")) !== ""
      repeat: true
      triggeredOnStart: true
      onTriggered: root.runProcess(customProc)
    }
  }
}
