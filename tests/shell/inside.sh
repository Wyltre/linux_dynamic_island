#!/bin/bash
# Runs inside the container, in a private D-Bus session: starts a headless shell with the extension and checks it.
if [ -z "$DBUS_SESSION_BUS_ADDRESS" ]; then
    # Before the bus starts: dconf-service inherits it, and with another value the shell never sees settings change
    export XDG_RUNTIME_DIR=/tmp/run
    mkdir -p -m 700 $XDG_RUNTIME_DIR
    exec dbus-run-session -- bash "$0" 2>/tmp/bus.log
fi
# Only the test copy is changed, to unlock org.gnome.Shell.Eval so the island's real state can be asserted.
U=dynamic-island@bjagetic
SRC=/ext
E=$HOME/.local/share/gnome-shell/extensions/$U
LOG=/tmp/shell.log
FAILS=0
# No system bus in a container, and the shell won't start without one; nothing answers there, like on a bare system
export DBUS_SYSTEM_BUS_ADDRESS=$DBUS_SESSION_BUS_ADDRESS
mkdir -p "$E"
cp -r $SRC/extension.js $SRC/island.js $SRC/nook.js $SRC/nook $SRC/claude $SRC/nautilus $SRC/prefs.js $SRC/metadata.json $SRC/stylesheet.css $SRC/icons $SRC/sources $SRC/schemas "$E/"
glib-compile-schemas "$E/schemas"
sed -i 's/^    enable() {$/    enable() {\n        global.context.unsafe_mode = true;/' "$E/extension.js"
head -c 2000 /dev/urandom > /tmp/not-an-image; cp "$SRC/icon.png" /tmp/art.png; mkfifo /tmp/fifo

gsettings set org.gnome.shell disable-user-extensions false
gsettings set org.gnome.shell enabled-extensions "['$U']"
gsettings set org.gnome.shell welcome-dialog-last-shown-version '999'
# GNOME 47 crashes asking localed for the defaults when none are set, and a container has no localed
gsettings set org.gnome.desktop.input-sources sources "[('xkb', 'us')]"
NO_X11=$(gnome-shell --help 2>&1 | grep -q -- --no-x11 && echo --no-x11)
# GTK apps the shell starts (the drop target) need cairo here: no GPU in the container
GSK_RENDERER=cairo gnome-shell --headless --wayland $NO_X11 --virtual-monitor 1280x720 --wayland-display di-test > $LOG 2>&1 &
SP=$!

ISLAND="Main.extensionManager.lookup('$U').stateObj._island"
ev() { # prints the Eval result, or EVAL-FAILED
    local out
    out=$(gdbus call --session --dest org.gnome.Shell --object-path /org/gnome/Shell --method org.gnome.Shell.Eval --timeout 5 "$1" 2>&1)
    case "$out" in "(true, "*) out=${out#(true, \'}; echo "${out%\')}" ;; *) echo "EVAL-FAILED: $out" ;; esac
}
check() { # name js-expression expected
    local got; got=$(ev "$2")
    if [ "$got" = "$3" ]; then echo "  ok    $1"; else echo "  FAIL  $1: expected $3, got $got"; FAILS=$((FAILS + 1)); fi
}
player() { gjs -m /ext/tests/shell/fake-player.js "org.mpris.MediaPlayer2.$1" "$1" "$2" "$3" "$4" & }
ready() { for _ in $(seq 25); do [ "$(ev "typeof $ISLAND")" = '"object"' ] && return 0; sleep 1; done; return 1; }

echo "$(gnome-shell --version)"
if ! ready; then echo "  FAIL  shell or extension did not start"; ev "Main.extensionManager.lookup('$U')?.state + ' ' + Main.extensionManager.lookup('$U')?.error"; grep -v allocation $LOG | grep -iE 'island|extension|JS ERROR|Error:' | cut -c1-200 | tail -15; kill $SP; exit 1; fi
sleep 2
SHOWN="$ISLAND._shown"
BUS="$ISLAND._player?._busName"
STATE="Main.extensionManager.lookup('$U').state"
check 'extension is active' "Main.extensionManager.lookup('$U').state" 1

echo '- players'
player music 'Set' 'file:///dev/zero' '100:Playing,230000:exit'
sleep 2
check 'music shows' "$SHOWN" true
check 'music is current' "$BUS" '"org.mpris.MediaPlayer2.music"'
check 'title shows' "$ISLAND._title.text" '"Set"'
check '/dev/zero cover refused' "$ISLAND._artBackground" '""'
player beep '' '' '100:Playing,1200:Stopped,4000:exit'
sleep 0.7
check 'silent app does not take over' "$BUS" '"org.mpris.MediaPlayer2.music"'
sleep 1.5
check 'island stays when silent app stops' "$SHOWN" true
player clip 'Clip' 'file:///tmp/art.png' '100:Playing,1500:Stopped,2500:exit'
sleep 0.9
check 'started player takes over' "$BUS" '"org.mpris.MediaPlayer2.clip"'
check 'real cover loads' "$ISLAND._artBackground.includes('art.png')" true
sleep 1.5
check 'back to music when it stops' "$BUS" '"org.mpris.MediaPlayer2.music"'
check 'still shown' "$SHOWN" true
player odd 'Odd' 'file:///tmp/fifo' '100:Playing,1000:exit'
sleep 0.7
check 'FIFO cover refused' "$ISLAND._artBackground" '""'
sleep 1.5
check 'player that exits falls back' "$BUS" '"org.mpris.MediaPlayer2.music"'

echo '- positions'
for pos in top-center top-left bottom-right panel-left panel-center-left panel-center-right panel-right panel-notch; do
    gsettings --schemadir "$E/schemas" set org.gnome.shell.extensions.dynamic-island position "$pos"
    sleep 0.4
    check "$pos applied" "$ISLAND._position" "\"$pos\""
    check "$pos shown" "$SHOWN && $ISLAND.visible && $ISLAND.get_parent() !== null" true
    ev "$ISLAND._setExpanded(true)" > /dev/null; sleep 0.8
    check "$pos expands" "$ISLAND._expanded && $ISLAND.get_transition('opacity') === null && $ISLAND.opacity === 255" true
    # The notch opens the nook instead of the title/artist row
    [ "$pos" = panel-notch ] || check "$pos stacks title over artist" "$ISLAND._title.get_transformed_position()[1] < $ISLAND._artist.get_transformed_position()[1]" true
    ev "$ISLAND._setExpanded(false)" > /dev/null; sleep 0.8
done

echo '- volume and brightness'
OSD=Main.osdWindowManager
ICON="new (imports.gi.Gio.ThemedIcon)({name: 'audio-volume-high-symbolic'})"
toast() { # name js-call
    ev "$ISLAND._toastActive = false" > /dev/null
    ev "$2" > /dev/null
    check "$1 goes to the island" "$ISLAND._toastActive" true
}
if [ "$(ev "typeof $OSD.showAll")" = '"function"' ]; then
    OSD_VOLUME="All($ICON, null, 0.5, 1.0)"
    toast 'volume' "$OSD.showAll($ICON, null, 0.5, 1.0)"
    toast 'brightness' "$OSD.show($ICON, null, {0: {level: 0.5}})"
    toast 'one monitor' "$OSD.showOne(0, $ICON, 'label', 0.5, 1.0)"
    check 'level reaches the bar' "$ISLAND._toastBar.visible" true
else
    OSD_VOLUME="(-1, $ICON, null, 0.5, 1.0)"
    toast 'volume' "$OSD.show(-1, $ICON, null, 0.5, 1.0)"
    toast 'labelled' "$OSD.show(0, $ICON, 'label')"
fi
sleep 2

echo '- progress'
gdbus emit --session --object-path /t --signal com.canonical.Unity.LauncherEntry.Update 'application://x.desktop' "{'progress-visible':<true>,'progress':<0.5>}" > /dev/null
sleep 1
check 'chip is gone after the sender left' "$ISLAND._indicators.size" 0

echo '- nook'
gsettings --schemadir "$E/schemas" set org.gnome.shell.extensions.dynamic-island position panel-notch; sleep 0.4
ev "$ISLAND._setExpanded(true)" > /dev/null; sleep 0.8
check 'nook opens in the notch' "$ISLAND._nook.visible" true
check 'nook has its tabs' "$ISLAND._nook.tabCount" 5
check 'tray is off by default' "$ISLAND._nook._views.get('tray').button.visible" false
gsettings --schemadir "$E/schemas" set org.gnome.shell.extensions.dynamic-island nook-tray true; sleep 0.3
check 'tray tab can be turned on' "$ISLAND._nook.tabCount" 6
check 'music view first while playing' "$ISLAND._nook.current" '"music"'
check 'nook shows the track' "$ISLAND._nook.music._title.text" '"Set"'
ev "$ISLAND._nook._views.get('calendar').button.emit('clicked', 1)" > /dev/null; sleep 0.8
check 'calendar tab switches' "$ISLAND._nook.calendar.visible && !$ISLAND._nook.music.visible" true
check 'month grid is built' "$ISLAND._nook.calendar._month.get_n_children()" 2
ev "$ISLAND._nook._views.get('focus').button.emit('clicked', 1)" > /dev/null; sleep 0.8
check 'focus tab switches' "$ISLAND._nook.focus.visible" true
FOCUS="$ISLAND._nook.focus"
ev "$FOCUS._startEdit(); $FOCUS._entry.text = 'Ship 3.7'; $FOCUS._endEdit(true)" > /dev/null; sleep 0.3
check 'to-do is saved' "$FOCUS._todos()[0].text" '"Ship 3.7"'
check 'grab is released' "$FOCUS.editing" false
ev "$FOCUS._list.get_child_at_index(0).get_child_at_index(0).emit('clicked', 1)" > /dev/null; sleep 0.3
check 'to-do can be checked' "$FOCUS._todos()[0].done" true
ev "$FOCUS._setMinutes(200)" > /dev/null; sleep 0.2
check 'ruler clamps the length' "$FOCUS._minutes() === 90 && $FOCUS._ruler._value === 90" true
ev "$FOCUS._setMinutes(25)" > /dev/null; sleep 0.2
check 'idle shows the ruler' "$FOCUS._setup.visible && !$FOCUS._pauseButton.visible" true
ev "$FOCUS._start()" > /dev/null; sleep 1.5
check 'timer runs' "$FOCUS.running && $FOCUS._remaining < 1500" true
check 'countdown chip on the notch' "$ISLAND._indicators.has('focus')" true
check 'chip shows a progress ring' "$ISLAND._indicators.get('focus').child.get_child_at_index(0).visible" true
check 'running hides the ruler' "!$FOCUS._setup.visible && $FOCUS._pauseButton.visible" true
ev "$FOCUS._endAt = imports.gi.GLib.get_monotonic_time()" > /dev/null; sleep 1
check 'timer finishes into a break' "!$FOCUS.running && $FOCUS._mode === 'break'" true
check 'chip goes away' "$ISLAND._indicators.has('focus')" false
ev "$ISLAND._setExpanded(false)" > /dev/null; sleep 0.8
gdbus call --session -d org.freedesktop.Notifications -o /org/freedesktop/Notifications -m org.freedesktop.Notifications.Notify Mail 0 mail-unread-symbolic 'Hello there' 'First line of the mail' '[]' '{}' 5000 > /dev/null; sleep 1
ev "Main.panel.toggleCalendar()" > /dev/null; sleep 0.8
check 'clock opens our notifications' "$ISLAND._expanded && $ISLAND._nook.current === 'alerts' && !Main.panel.statusArea.dateMenu.menu.isOpen" true
check 'notification is listed' "$ISLAND._nook.alerts._list.get_child_at_index(0).child.get_child_at_index(1).get_child_at_index(0).get_child_at_index(0).text" '"Hello there"'
ev "$ISLAND._nook.alerts._clear.emit('clicked', 1)" > /dev/null; sleep 0.5
check 'clear dismisses them' "$ISLAND._nook.alerts.count" 0
ev "$ISLAND._setExpanded(false)" > /dev/null; sleep 0.8
gsettings --schemadir "$E/schemas" set org.gnome.shell.extensions.dynamic-island nook-notifications false; sleep 0.3
ev "Main.panel.toggleCalendar()" > /dev/null; sleep 0.8
check 'with the tab off the clock opens its menu' "Main.panel.statusArea.dateMenu.menu.isOpen && !$ISLAND._expanded" true
ev "Main.panel.statusArea.dateMenu.menu.close()" > /dev/null; sleep 0.5
gsettings --schemadir "$E/schemas" reset org.gnome.shell.extensions.dynamic-island nook-notifications
echo '- tray'
touch /tmp/notes.txt /tmp/gone.txt
NAUTILUS_SCRIPT_SELECTED_URIS=$'file:///tmp/art.png\nfile:///tmp/notes.txt\nfile:///tmp/gone.txt\n' "$E/nautilus/Send to notch"
sleep 1
check 'files reach the tray' "$ISLAND._nook.tray.count" 3
check 'tray opens by itself' "$ISLAND._expanded && $ISLAND._nook.current === 'tray'" true
rm /tmp/gone.txt
ev "$ISLAND._nook.tray._build()" > /dev/null; sleep 0.3
check 'missing files drop out' "$ISLAND._nook.tray.count" 2
ev "$ISLAND._nook.tray._tiles.get_child_at_index(0).get_child_at_index(1).get_child_at_index(2).emit('clicked', 1)" > /dev/null; sleep 0.3
check 'remove takes a file out' "$ISLAND._nook.tray.count" 1
ev "$ISLAND._setExpanded(false)" > /dev/null; sleep 0.8
ev "Main.xdndHandler.emit('drag-begin', 0)" > /dev/null; sleep 4
DROPWIN="global.get_window_actors().map(a => a.meta_window).find(w => w.title === 'dynamic-island-drop-target')"
check 'dragging opens the tray' "$ISLAND._expanded && $ISLAND._nook.current === 'tray'" true
check 'drop window sits over the tray' "$DROPWIN?.get_frame_rect().y === Main.panel.height && $DROPWIN.is_above()" true
ev "Main.xdndHandler.emit('drag-end')" > /dev/null; sleep 2.5
check 'drop window goes after the drag' "!$DROPWIN && !$ISLAND._nook.drop.active" true
ev "$ISLAND._setExpanded(false)" > /dev/null; sleep 0.8
HOOK="gjs -m $E/claude/notch-hook.js"
REQ='{"hook_event_name":"PermissionRequest","cwd":"/home/u/shop","tool_name":"Bash","tool_input":{"command":"npm test"}}'
echo "$REQ" | $HOOK > /tmp/hook-allow.out 2>/dev/null &
sleep 1.5
check 'claude request shows the bot on the notch' "!$ISLAND._expanded && $ISLAND._indicators.has('claude') && $ISLAND._indicatorBox.visible" true
ev "$ISLAND._indicators.get('claude').emit('clicked', 1)" > /dev/null; sleep 0.8
check 'the bot opens the request' "$ISLAND._expanded && $ISLAND._nook.current === 'agents'" true
check 'request card shows the command' "$ISLAND._nook.agents._list.get_child_at_index(0).get_child_at_index(0).get_child_at_index(1).text" '"npm test"'
check 'nook stays open while it waits' "$ISLAND._nook.busy" true
ev "$ISLAND._nook.agents._list.get_child_at_index(0).get_child_at_index(2).emit('clicked', 1)" > /dev/null; sleep 1
check 'allow reaches Claude Code' "$(grep -c '"hookEventName":"PermissionRequest","decision":{"behavior":"allow"}' /tmp/hook-allow.out)" 1
echo "$REQ" | $HOOK > /tmp/hook-deny.out 2>/dev/null &
sleep 1.5
ev "$ISLAND._nook.agents._list.get_child_at_index(0).get_child_at_index(1).emit('clicked', 1)" > /dev/null; sleep 1
check 'deny reaches Claude Code' "$(grep -c '"behavior":"deny"' /tmp/hook-deny.out)" 1
echo "$REQ" | $HOOK > /dev/null 2>&1 &
HP=$!; sleep 1.5; kill $HP; sleep 1
check 'card goes when the hook is gone' "$ISLAND._nook.agents.pending" 0
ev "$ISLAND._setExpanded(false)" > /dev/null; sleep 0.8
check 'nook closes' "$ISLAND._nook.visible" false
gsettings --schemadir "$E/schemas" set org.gnome.shell.extensions.dynamic-island notch-mode basic; sleep 0.5
ev "$ISLAND._setExpanded(true)" > /dev/null; sleep 0.8
check 'basic mode has no tabs' "!$ISLAND._nook.visible && $ISLAND._controls.visible" true
ev "$ISLAND._setExpanded(false)" > /dev/null; sleep 0.8
gsettings --schemadir "$E/schemas" reset org.gnome.shell.extensions.dynamic-island notch-mode; sleep 0.5
check 'notch stays shown' "$SHOWN" true

echo '- click'
CLICK="$ISLAND.vfunc_button_release_event({get_button: () => 1})"
ev "$ISLAND._setExpanded(false)" > /dev/null; sleep 0.5
ev "$CLICK" > /dev/null; sleep 0.8
check 'first click opens the details' "$ISLAND._expanded" true
ev "$CLICK" > /dev/null; sleep 0.3
check 'second click keeps them open' "$ISLAND._expanded" true
ev "$ISLAND._setExpanded(false)" > /dev/null; sleep 0.8

echo '- fullscreen'
export WAYLAND_DISPLAY=di-test GDK_BACKEND=wayland GSK_RENDERER=cairo
POSITION="gsettings --schemadir $E/schemas set org.gnome.shell.extensions.dynamic-island position"
$POSITION top-center; sleep 0.8
gjs -m /ext/tests/shell/fullscreen-window.js > /dev/null 2>&1 &
FS=$!
sleep 3
check 'window really is fullscreen' "Main.layoutManager.primaryMonitor.inFullscreen" true
check 'floating island steps aside' "$SHOWN" false
ev "$OSD.show$OSD_VOLUME" > /dev/null; sleep 0.3
check 'volume still shows on the floating island' "$SHOWN && $ISLAND._toastActive" true
sleep 2.2
check 'and steps aside again' "$SHOWN" false
$POSITION panel-notch; sleep 0.8
check 'top bar island knows it is hidden' "$ISLAND.hiddenByFullscreen" true
ev "$ISLAND._toastActive = false" > /dev/null
ev "$OSD.show$OSD_VOLUME" > /dev/null; sleep 0.3
check 'volume uses the shell OSD with the panel hidden' "$ISLAND._toastActive" false
kill $FS; sleep 1.5
check 'back after fullscreen' "$SHOWN && $ISLAND.visible && $ISLAND.opacity === 255" true
unset GDK_BACKEND GSK_RENDERER

echo '- settings window'
# Up to GNOME 48 the prefs app is D-Bus activated and only sees the activation environment
gdbus call --session --dest org.freedesktop.DBus --object-path /org/freedesktop/DBus --method org.freedesktop.DBus.UpdateActivationEnvironment "{'WAYLAND_DISPLAY': 'di-test', 'GSK_RENDERER': 'cairo'}" > /dev/null
gnome-extensions prefs $U > /dev/null 2>&1 &
sleep 5
check 'settings window opens' "global.display.list_all_windows().some(w => w.get_title()?.includes('Dynamic Island'))" true
pkill -f org.gnome.Shell.Extensions; sleep 1
unset WAYLAND_DISPLAY

echo '- lock screen'
ev "Main.sessionMode.pushMode('unlock-dialog')" > /dev/null; sleep 1.5
check 'off while locked' "$STATE === 1" false
ev "Main.sessionMode.popMode('unlock-dialog')" > /dev/null; sleep 2
check 'on after unlock' "$STATE" 1
check 'music back after unlock' "$BUS" '"org.mpris.MediaPlayer2.music"'
check 'visible after unlock' "$SHOWN && $ISLAND.visible" true

echo '- disable and enable'
for _ in 1 2 3; do
    gnome-extensions disable $U; sleep 0.6
    check 'really disabled' "$STATE === 1" false
    gnome-extensions enable $U; sleep 0.6
done
sleep 2
check 'active after cycles' "Main.extensionManager.lookup('$U').state" 1
check 'music back after cycles' "$BUS" '"org.mpris.MediaPlayer2.music"'
PANEL_CHILDREN="Main.panel._centerBox.get_children().length"
WITH=$(ev "$PANEL_CHILDREN")
gnome-extensions disable $U; sleep 1
check 'clock menu restored' "Object.hasOwn(Main.panel.statusArea.dateMenu.menu, 'open')" false
check 'shell OSD restored' "Object.hasOwn($OSD, 'show') || Object.hasOwn($OSD, 'showAll')" false
check 'nothing left in the panel' "$PANEL_CHILDREN" $((WITH - 1))
gnome-extensions enable $U; sleep 2

echo '- all players gone'
pkill -f fake-player.js
sleep 2
check 'notch stays when nothing plays' "$SHOWN" true
gsettings --schemadir "$E/schemas" set org.gnome.shell.extensions.dynamic-island position top-center; sleep 1
check 'hides when nothing plays' "$SHOWN" false
check 'nothing current' "$ISLAND._player === null" true
sleep 1
check 'visualizer timer survived' "$ISLAND._eqId > 0" true

echo '- shell log'
ERRS=$(grep -E 'island\.js|sources/[a-z]+\.js|extension\.js|dynamic-island|JS ERROR' $LOG | grep -vE "needs an allocation|Can't update stage views" )
ERRS="$ERRS$(grep -E 'prefs\.js|JS ERROR|TypeError|ReferenceError|SyntaxError|ImportError' /tmp/bus.log | grep -E 'dynamic-island|prefs\.js' )"
if [ -n "$ERRS" ]; then echo "  FAIL  errors in the shell log:"; echo "$ERRS" | cut -c1-200 | sort | uniq -c | head -20; FAILS=$((FAILS + 1)); else echo '  ok    no extension errors'; fi

kill $SP 2>/dev/null
echo "failures: $FAILS"
exit $((FAILS > 0))
