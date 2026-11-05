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
cp -r $SRC/extension.js $SRC/island.js $SRC/prefs.js $SRC/metadata.json $SRC/stylesheet.css $SRC/icons $SRC/sources $SRC/schemas "$E/"
glib-compile-schemas "$E/schemas"
sed -i 's/^    enable() {$/    enable() {\n        global.context.unsafe_mode = true;/' "$E/extension.js"
head -c 2000 /dev/urandom > /tmp/not-an-image; cp "$SRC/icon.png" /tmp/art.png; mkfifo /tmp/fifo

gsettings set org.gnome.shell disable-user-extensions false
gsettings set org.gnome.shell enabled-extensions "['$U']"
gsettings set org.gnome.shell welcome-dialog-last-shown-version '999'
# GNOME 47 crashes asking localed for the defaults when none are set, and a container has no localed
gsettings set org.gnome.desktop.input-sources sources "[('xkb', 'us')]"
NO_X11=$(gnome-shell --help 2>&1 | grep -q -- --no-x11 && echo --no-x11)
gnome-shell --headless --wayland $NO_X11 --virtual-monitor 1280x720 --wayland-display di-test > $LOG 2>&1 &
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
    check "$pos stacks title over artist" "$ISLAND._title.get_transformed_position()[1] < $ISLAND._artist.get_transformed_position()[1]" true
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
check 'shell OSD restored' "Object.hasOwn($OSD, 'show') || Object.hasOwn($OSD, 'showAll')" false
check 'nothing left in the panel' "$PANEL_CHILDREN" $((WITH - 1))
gnome-extensions enable $U; sleep 2

echo '- all players gone'
pkill -f fake-player.js
sleep 2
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
