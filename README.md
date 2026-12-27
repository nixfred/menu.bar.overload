# MenuBar Overload

**The Omarchy bar with an endless carousel on each side, so it can hold more
plugins than fit on the screen.**

![The bar at rest: everything fits, so it looks exactly like the stock bar](docs/images/bar-dormant.png)

That is the whole bar on a 1920px laptop, 30 widgets, at rest. Nothing is
scrolling because everything fits. Add a few more plugins and the sides turn
into carousels:

![Scrolling the left strip with the wheel](docs/images/carousel-scroll-2x.gif)

## What it does

![Seven zones: corner, strip, inner, center, inner, strip, corner](docs/images/zones.svg)

Put as many widgets as you need on the left or right. There is no fixed
widget count. Each side scrolls only when it runs out of room. Offscreen
widgets stay mounted, so their timers and controls keep working. Adding a
widget brings it into view unless you've held the strip in place.

The center stays fixed and has to fit on the screen. An empty center lets
the busier side use space the other side leaves free.

### Scroll it

Mouse wheel or a two-finger trackpad swipe anywhere over a strip. Wheel down
or swipe right moves the widgets right to left; wheel up or swipe left brings
them back. Short steps keep wide widgets in reach. When one widget is too
wide for a seamless loop, you can pan to either end and wrap on the next
notch. This also works for a single oversized widget.

![The ring and the viewport](docs/images/ring.svg)

![Half way through a scroll: the latency widget arriving from the seam](docs/images/scroll-mid.png)

![Twelve notches later the ring has gone all the way round](docs/images/loop-around-2x.png)

### It magnifies like a dock

The widgets under the pointer swell and tilt in 3D as they pass, and spread
apart so they never overlap.

![The icon under the pointer swelling, its neighbours pushed apart](docs/images/magnify-dock-2x.png)

![Sweeping the pointer along a strip](docs/images/magnify-sweep-2x.gif)

![The magnification curve](docs/images/magnify.svg)

### It tells you there is more

Each arrow has its own space beside the widgets. Click it to scroll one
notch or right-click to go home. The arrows disappear when everything fits.

![A scrolling strip: fade and chevron at its inner edge](docs/images/left-scrolling-2x.png)

### It stays where you put it

A scrolled strip drifts back home after six idle seconds. Click any widget
on it and it stays where you left it until you scroll again.

### Give widgets a preferred position

Each side has two pinned zones, off the carousel. The **corner** holds the
launcher and workspaces on the far left, the bell, power and control center
on the far right. The **inner** zone sits beside the center, left of the
system indicators and the clock; Burn Bar and Beatdeck live there and
stretch into the free room exactly as they do on the stock bar.

If the pins would crowd out the entire strip, the innermost ones ride
the carousel temporarily. Corner widgets keep priority. The bar restores
the pins as room returns without writing to your settings. The status
command reports how many pins are riding each strip.

![Corner pins on the right: control center, display, power, bell stay put](docs/images/corner-pins-right-2x.png)

![Beatdeck and Burn Bar in the inner zone, beside the weather and clock](docs/images/inner-zone-left-2x.png)

Drag a widget into a zone to pin it there. While you drag, the zones light
up and an empty zone shows a well to drop into. Drag it back onto the strip
to unpin it.

![Dragging Pastey: the corner glows and the empty inner zone shows its well](docs/images/drag-zones-right-2x.png)

Drops are zone-aware: a widget let go left of the center content lands in
the left section, right of it in the right section, so nothing slips into
the center by accident.

### It is kind to widgets that change size

The bar measures the mounted widgets after each group of changes. Stretch
widgets such as Burn Bar and Beatdeck use their configured width while the
strip scrolls, so the space they occupy stays steady.

Hotkey-summoned panels (`omarchy-shell shell summon <id>`) scroll their
widget into view first.

## Install

```bash
git clone https://github.com/nixfred/menu.bar.overload ~/Projects/menu.bar.overload
~/Projects/menu.bar.overload/install.sh --use
```

`install.sh` symlinks `nixfred.menubar-overload` into
`~/.config/omarchy/plugins/` and, with `--use`, makes it the active bar.

If the checkout is on a network filesystem (NFS, SMB, sshfs), `install.sh`
copies the plugin instead of linking it, so the bar does not depend on the
share being reachable at login. Run `install.sh` again to refresh that copy
after a `git pull`. Refreshing saves the previous copy under
`${XDG_STATE_HOME:-$HOME/.local/state}/menubar-overload/`.

There is no daemon to run: the bar lives inside `omarchy-shell`, which
Hyprland starts at login, and the shell loads whichever bar `shell.json`
names. `install.sh --boot` adds a login-time safety net anyway, a oneshot
systemd user unit (`menubar-overload.service`) that re-links the plugin and
re-selects it if either was lost, so the carousel is there after every
reboot.

To switch back, disable the login unit if you installed it with `--boot`,
then select the built-in bar. Your widget layout stays in place.

```bash
systemctl --user disable menubar-overload.service  # only after --boot
omarchy bar use omarchy.bar
```

The bar is a clone of Omarchy's `omarchy.bar` engine, cut from Omarchy
4.5.0-3 (the "Locked Bar": no transparency or glassy background, no
drag-to-move or double-click gestures on empty bar space, no wheel-to-volume
on the microphone). Everything else in this repo is the carousel, the pinned
zones and `bar.screenScale`. The carousel runs on a bar along the top or
bottom edge. Vertical bars and layouts where a display notch moves the
center beside the right section use the stock flat sections.

## Known limit: widgets that need their own service

Some third-party widgets are two plugins in one: a `service` that runs in the
shell and a `bar-widget` that finds it with `bar.shell.serviceFor(...)`
(OmaPop is one). A widget that is dead on this bar while its collector keeps
running is a suspect. Omarchy 4 hands live service objects only to
its own built-in bar. A third-party replacement bar, this one included,
receives a service-less facade, so `serviceFor()` returns `null` for every
other plugin. The widget draws, but each control gated on the service is
inert: a panel that opens and does nothing, a strip that stays empty.
That is deliberate. The stock bar says why in a comment in
`shell/plugins/bar/Bar.qml`: "Replacement bars receive a service-less entry
facade. Giving an untrusted bar a generic facade factory would let it retrieve
another third-party plugin's live service object." The bar has no way to lift
that from the plugin side, because the lookup is refused in the shell, before
it reaches `Bar.qml` (read in Omarchy 4.5.0-3).

Widgets that read no other plugin's service are not hit by that limit. As of
0.10 this bar is cut from Omarchy 4.5.0-3, so it hands each third-party
widget its own `pluginBarApi` object as `bar`, exactly as the stock bar does
(first-party widgets still get the whole bar). In 0.11, the Test Drive
starter widget received clicks and kept its state through layout and
resolution changes in an isolated Quickshell session.

What you can do:

- Use the stock bar while you need such a widget: `omarchy bar use
  omarchy.bar`. `omarchy bar use nixfred.menubar-overload` brings the
  carousel back. Back up `shell.json` before switching.
- Or carry a local patch to the shell that trusts this one bar for service
  lookup (the scoped-shell `_serviceLookup` in `shell.qml` is where the
  refusal lives; not tried here). That is a change to a file Omarchy owns, so it has to be
  re-applied after every Omarchy update, and it widens what this bar can
  reach. Only do it if you accept that.
- Or ask upstream for a user-granted "trusted bar" capability, which is the
  proper long-term fix.

## Driving it

`bin/menubar-overload` wraps the bar's IPC target and settings:

```
menubar-overload                          state of both strips
menubar-overload scroll left|right [PX]   scroll PX pixels (negative = back)
menubar-overload home [left|right]        scroll home
menubar-overload hold left|right on|off   keep a strip where it is / let it drift
menubar-overload pin <plugin> [outer|inner|off]
                                          pin a widget to a corner or beside the center
menubar-overload pinned                   list pinned widgets by zone
menubar-overload add <plugin> [left|right]
menubar-overload set wheel on|off
menubar-overload set invert-wheel on|off
menubar-overload set step <px>            pixels per wheel notch (64)
menubar-overload set animation <ms>       easing per scroll (240, 0 = instant)
menubar-overload set return <seconds>     drift home after N idle seconds (6, 0 = never)
menubar-overload set magnify <factor>     dock magnification (0.35, 0 = off)
menubar-overload set radius <px>          reach of the magnification (84)
menubar-overload set tilt <degrees>       3D tilt at the edge of the reach (16)
menubar-overload set edge-hints on|off    edge arrows
```

The raw IPC surface, for keybindings:

```
omarchy-shell menubar-overload scroll right 64
omarchy-shell menubar-overload scroll right -64
omarchy-shell menubar-overload home all
omarchy-shell menubar-overload status
```

Settings live in the `bar.carousel` block of `~/.config/omarchy/shell.json`:

```json
"carousel": { "wheel": true, "invertWheel": false, "step": 64, "animation": 240,
              "returnAfter": 6, "magnify": 0.35, "radius": 84, "tilt": 16,
              "edgeHints": true }
```

### One screen smaller, or larger

`bar.screenScale` draws the bar at its own size on the screens you name, matched
by connector (`HDMI-A-1`) or by model (`C49RG9x`, which still matches when a
cable moves to another port). A connector match wins over a model match. On such
a screen the bar is laid out at the normal size in a canvas `1/factor` bigger and
drawn at `factor`, so a narrow screen fits more before a strip overflows, icons
stop colliding, and the bar is `factor` as thick. Other screens are untouched.
Factors run from 0.4 to 3.

```
menubar-overload screen-scale                  list the scales that are set
menubar-overload screen-scale C49RG9x 0.8      that screen's bar 20% smaller
menubar-overload screen-scale C49RG9x off      back to normal
```

```json
"screenScale": { "C49RG9x": 0.8 }
```

A widget's zone is the `zone` key on its layout entry (`"outer"` or
`"inner"`), which `omarchy bar set <id> zone inner` also writes. The key
is deliberately not `pinned`: the tray widget keeps its pinned icon ids
there.

On a strip that overflows, the wheel scrolls the strip even over a widget
that normally takes the wheel (volume, brightness); hold Ctrl to reach the
widget. When everything fits, widgets keep the wheel as before.

## How it works

`Bar.qml` lays each side out as corner list, `ScrollDeck`, inner list. Each
slot reports its width; `BarModel.ringView` turns the widths, the viewport,
the scroll offset and the pointer position into an x, scale and tilt for
every entry. The offset is a plain number the deck eases toward a target the
bar shares across monitors, so a scroll is a translation and the ring wraps
by arithmetic, always outside the viewport. Magnified widgets are re-packed
outward from the one nearest the pointer at their scaled widths, which is
what keeps them from overlapping.

The layout model assigns each instance a stable key, including repeated
widgets such as spacers. Each zone retains the original section indexes
for drag and drop even while the visible pins change.

Bar plugin code is not hot-reloaded by the shell the way widget plugins are;
after editing `Bar.qml` run `omarchy restart shell`.

Run `node --test tests/` for layout and navigation, then
`bash tests/install.test.sh` for the installer and disabled IPC behavior.
