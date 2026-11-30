#!/bin/sh
# Launch kobo-browser using the Qt/WebKit libraries from Kobo's own firmware.
# Expects Nickel to NOT be running (KOReader has already stopped it).
DIR="$(cd "$(dirname "$0")" && pwd)"
LOG="$DIR/browser.log"
export LD_LIBRARY_PATH=/usr/local/Kobo:/usr/local/Qt-5.2.1-arm/lib:/usr/local/Trolltech/QtEmbedded-4.6.2-arm/lib

# Development knobs (dev mailbox drops this file): every default below uses ${VAR:-...},
# so values here win without editing this script. set -a so they also reach the browser
# binary (plain sourced assignments would be shell-local).
if [ -f "$DIR/run.env" ]; then set -a; . "$DIR/run.env"; set +a; fi

# The Kobo display plugin picks its backend (MediaTek / NXP / AllWinner) from Nickel's
# PLATFORM / PRODUCT variables. Take them from the running system if present.
if [ -z "$PLATFORM" ] || [ -z "$PRODUCT" ]; then
    for pid in $(pidof reader.lua nickel 2>/dev/null); do
        eval "$(tr '\0' '\n' < /proc/$pid/environ 2>/dev/null | grep -E '^(PLATFORM|PRODUCT)=' | sed 's/^/export /')"
        [ -n "$PLATFORM" ] && break
    done
fi
export PLATFORM="${PLATFORM:-mt8113t-ntx}"
export PRODUCT="${PRODUCT:-spaBW}"

# Display backend (KB_DISPLAY): "linuxfb" (default) = Qt's own framebuffer plugin shipped in
# ./qt/platforms, with e-ink refreshes done through KOReader's fbink; "kobo" = Kobo's own
# platform plugin from the firmware (its own blit path doesn't work outside Nickel, so we copy
# its screen image to the framebuffer ourselves and refresh with fbink).
KB_DISPLAY="${KB_DISPLAY:-kobo}"
# KOReader's own folder (the plugin passes KOREADER_DIR); fbink and fbdepth come from it.
KOREADER_DIR="${KOREADER_DIR:-/mnt/onboard/.adds/koreader}"
# A relative KOREADER_DIR (e.g. ".") is useless after the cd below: fall back to the usual place.
case "$KOREADER_DIR" in /*) ;; *) KOREADER_DIR=/mnt/onboard/.adds/koreader ;; esac
[ -x "$KOREADER_DIR/fbink" ] || KOREADER_DIR=/mnt/onboard/.adds/koreader
export KOREADER_DIR
FBINK="$KOREADER_DIR/fbink"
FBDEPTH="$KOREADER_DIR/fbdepth"
if [ "$KB_DISPLAY" = "kobo" ]; then
    P=/tmp/kobo-browser-plugins
    rm -rf "$P"; mkdir -p "$P/imageformats"
    ln -s /usr/local/Kobo/platforms "$P/platforms"
    ln -s /usr/local/Kobo/generic "$P/generic"
    for f in /usr/local/Trolltech/QtEmbedded-4.6.2-arm/plugins/imageformats/*.so /usr/local/Kobo/imageformats/libkimg.so; do
        [ -e "$f" ] && ln -s "$f" "$P/imageformats/$(basename "$f")"
    done
    export QT_PLUGIN_PATH="$P" QT_QPA_PLATFORM_PLUGIN_PATH="$P"
    # e-ink refresh: "grab" = copy the plugin's screen image to /dev/fb0 ourselves + fbink refresh
    export KB_EINK="${KB_EINK:-grab}" KB_FBINK="$FBINK"
    PLATFORM_ARG="${KB_PLATFORM:-kobo}"
else
    P=/tmp/kobo-browser-plugins
    rm -rf "$P"; mkdir -p "$P/imageformats" "$P/platforms"
    cp "$DIR/qt/platforms/libqlinuxfb.so" "$P/platforms/"
    for f in /usr/local/Trolltech/QtEmbedded-4.6.2-arm/plugins/imageformats/*.so /usr/local/Kobo/imageformats/libkimg.so; do
        [ -e "$f" ] && ln -s "$f" "$P/imageformats/$(basename "$f")"
    done
    export QT_PLUGIN_PATH="$P" QT_QPA_PLATFORM_PLUGIN_PATH="$P"
    export KB_EINK=fbink KB_FBINK="$FBINK"
    PLATFORM_ARG="${KB_PLATFORM:-linuxfb:fb=/dev/fb0:nographicsmodeswitch}"
fi
# --- Fonts (Forma fix, 0.5.2) ---------------------------------------------------
# The Qt5 WebKit in the firmware takes its fonts from fontconfig (present on newer
# models' rootfs) or from QT_QPA_FONTDIR. On Qt4-era rootfs (e.g. Forma, 2018) the
# firmware fonts.conf and font dirs the plugin assumed may not exist at all, and
# then WebKit draws every glyph as an empty box. Bundle one family inside the
# plugin and hand fontconfig a file that layers the bundled fonts on top of
# whatever the system has; either backend then finds something to render with.
KB_FONTS="$DIR/fonts"
FCONF=""
if [ -d "$KB_FONTS" ]; then
    FCONF=/tmp/kb-fonts.conf
    {
        echo '<?xml version="1.0"?>'
        echo '<!DOCTYPE fontconfig SYSTEM "fonts.dtd">'
        echo '<fontconfig>'
        echo '  <include ignore_missing="yes">/etc/fonts/fonts.conf</include>'
        echo "  <dir>$KB_FONTS</dir>"
        echo '  <dir>/usr/share/fonts</dir>'
        echo '  <dir>/usr/local/Trolltech/QtEmbedded-4.6.2-arm/lib/fonts</dir>'
        echo '  <cachedir>/tmp/kb-fc-cache</cachedir>'
        echo '</fontconfig>'
    } > "$FCONF"
    export FONTCONFIG_FILE="$FCONF"
    export QT_QPA_FONTDIR="$KB_FONTS"
else
    export QT_QPA_FONTDIR=/usr/local/Trolltech/QtEmbedded-4.6.2-arm/lib/fonts
fi
# One-shot font probe: what can this device actually see? Written next to the KOReader
# folder so it can be opened and synced off the device when text renders as boxes.
{
    echo "--- kobo-browser font probe: $(date) ---"
    echo "platform/product: $PLATFORM / $PRODUCT"; cat /etc/version 2>&1
    echo "FONTCONFIG_FILE=${FONTCONFIG_FILE:-<unset>} QT_QPA_FONTDIR=${QT_QPA_FONTDIR:-<unset>}"
    for d in /etc/fonts /usr/share/fonts /usr/local/Trolltech/QtEmbedded-4.6.2-arm/lib/fonts /usr/local/Qt-5.2.1-arm/lib/fonts "$KB_FONTS"; do
        echo "== ls $d"; ls "$d" 2>&1 | head -n 12
    done
    [ -f /etc/fonts/fonts.conf ] && { echo "== /etc/fonts/fonts.conf dirs:"; grep -oE '<dir>[^<]*' /etc/fonts/fonts.conf | head -n 10; }
    echo "== fontconfig lib present? =="
    ls /usr/local/Kobo /usr/lib /usr/local/Qt-5.2.1-arm/lib 2>/dev/null | grep -iE 'fontconfig|freetype'
    echo "== fontconfig mentions inside Qt5Gui: $(grep -aic fontconfig /usr/local/Qt-5.2.1-arm/lib/libQt5Gui.so.5 2>/dev/null)"
    echo "== generated $FCONF:"; cat "$FCONF" 2>&1
    sleep 6; echo "== fc cache after startup:"; ls -l /tmp/kb-fc-cache 2>&1 | head -n 6
} > "$KOREADER_DIR/fontprobe.txt" 2>&1 &
# -----------------------------------------------------------------------------
export QT_QPA_PLATFORM=kobo
# Touch / button input devices (override with KB_TOUCH_DEV / KB_KEYS_DEV)
export KB_TOUCH_DEV="${KB_TOUCH_DEV:-/dev/input/event1}"
export KB_KEYS_DEV="${KB_KEYS_DEV:-}"   # Kobo keys plugin off by default (set to /dev/input/event0 to try)
# Which way the touch panel is mounted. The default (swap X/Y, mirror X) is the Clara BW's;
# the Libra Colour (monza) mirrors Y instead, as in KOReader's device table for Kobo_monza.
# Set KB_TOUCH_NOMIRRORX / KB_TOUCH_MIRRORY yourself to override.
case "$PRODUCT" in
    monza*)
        if [ -z "$KB_TOUCH_NOMIRRORX" ] && [ -z "$KB_TOUCH_MIRRORY" ]; then
            export KB_TOUCH_NOMIRRORX=1 KB_TOUCH_MIRRORY=1
        fi ;;
esac
# E-ink refresh waveforms for the NXP panels (Forma "dragon", "frost", mxc1650 & mx6sl
# boards). The default partial waveform is AUTO ("let the controller pick"), which is
# well-behaved on the MediaTek boards the browser was tuned on but ghosts badly on these:
# every frame of a menu slide-in or the keyboard's first paint stays visible as a ghost
# copy. Use the non-flashing grayscale waveform for ordinary and page-sized updates, and
# flash-clean sooner.
case "$PRODUCT/$PLATFORM" in
    dragon*|frost*|*mxc1650*|*mx6sl*|*mk7*)
        export KB_WF_PARTIAL="${KB_WF_PARTIAL:-GL16}"
        export KB_WF_PAGE="${KB_WF_PAGE:-GL16}"
        # Keystrokes and button presses default to DU (1-bit, cleanup deferred to a later
        # GL16 pass) — on this panel the bar stays garbled until the next grayscale pass
        # (sleep/wake proved it). A tiny GC16 flash per keystroke is readable at once.
        export KB_WF_FAST="${KB_WF_FAST:-GC16}"
        export KB_FULL_EVERY_PARTIALS="${KB_FULL_EVERY_PARTIALS:-6}"
        # While these panels are new territory, log the refresh calls so the next log
        # shows which waveform each screen change used (harmless; log self-trims).
        export KB_EINK_LOG="${KB_EINK_LOG:-1}"
        # Log what the CSS compatibility layer rewrites or refuses on heavy pages
        # (Wikipedia mobile skin and friends) - tells layout messes from refresh messes.
        export KB_CSS_COMPAT_LOG="${KB_CSS_COMPAT_LOG:-1}"
        ;;
esac
export KB_HOME="${KB_HOME:-https://lite.duckduckgo.com/lite/}"
# Where "Save" puts EPUBs: KOReader's home folder (settings.reader.lua home_dir) + /Web
if [ -z "$KB_LIBRARY_DIR" ]; then
    KO_HOME="$(sed -n 's/^ *\["home_dir"\] = "\([^"]*\)",*$/\1/p' $KOREADER_DIR/settings.reader.lua 2>/dev/null | head -n 1)"
    [ -d "$KO_HOME" ] || KO_HOME=/mnt/onboard/Books
    [ -d "$KO_HOME" ] || KO_HOME=/mnt/onboard
    KB_LIBRARY_DIR="$KO_HOME/Web"
fi
export KB_LIBRARY_DIR
# Saved/open-now EPUBs are reported to KOReader (kobo-webbrowser.koplugin) through this file
export KB_HANDOFF_FILE="${KB_HANDOFF_FILE:-$DIR/epub-handoff.txt}"
# glibc malloc: one arena (WebKit's helper threads would each keep their own heap),
# and give freed memory back to the kernel instead of keeping it cached in the heap.
export MALLOC_ARENA_MAX="${MALLOC_ARENA_MAX:-1}"
export MALLOC_TRIM_THRESHOLD_="${MALLOC_TRIM_THRESHOLD_:-262144}"
export MALLOC_MMAP_THRESHOLD_="${MALLOC_MMAP_THRESHOLD_:-262144}"
# Debug plugin loading: KB_DEBUG=1 sh run.sh
[ -n "$KB_DEBUG" ] && export QT_DEBUG_PLUGINS=1

# Keep the log small
[ -f "$LOG" ] && [ "$(wc -c < "$LOG")" -gt 500000 ] && tail -c 100000 "$LOG" > "$LOG.tmp" && mv "$LOG.tmp" "$LOG"
echo "=== $(date) starting kobo-browser $*" >> "$LOG"
cd "$DIR"
ORIG_BPP=""
if [ "$KB_DISPLAY" != "kobo" ] && [ -x "$FBDEPTH" ]; then
    ORIG_BPP="$($FBDEPTH -g 2>/dev/null)"
    [ "$ORIG_BPP" != "32" ] && "$FBDEPTH" -q -d 32 >> "$LOG" 2>&1
fi
# Run in the background and forward TERM/INT, so killing run.sh also stops the browser
# (it quits cleanly on SIGTERM and releases the touchscreen).
# Wipe whatever KOReader left on the panel (its clock/date strip ghosts through our first
# 1-bit updates otherwise): clear the framebuffer to white with a full flashing refresh.
[ -z "$KB_NO_CLEAR_AT_START" ] && [ -x "$FBINK" ] && "$FBINK" -q -c -f -W GC16 -w >> "$LOG" 2>&1
# Frozen-browser escape: kb-escape watches the power button outside the browser (it reads
# the device without grabbing it). Holding power for KB_ESCAPE_HOLD_SEC (5) seconds kills a
# hung browser (TERM, then KILL), which drops its touchscreen grab, and we return to KOReader.
# Optional: KB_HEARTBEAT_SEC=N also kills it when its UI thread stops ticking for N s.
ESCAPE_MARK=/tmp/kobo-browser.escaped
if [ "${KB_HEARTBEAT_SEC:-0}" -gt 0 ] 2>/dev/null; then
    export KB_HEARTBEAT_FILE="${KB_HEARTBEAT_FILE:-/tmp/kobo-browser.heartbeat}"
    rm -f "$KB_HEARTBEAT_FILE"
else
    unset KB_HEARTBEAT_FILE   # no per-second wakeups unless asked for
fi
rm -f "$ESCAPE_MARK"
"$DIR/kobo-browser" -platform "$PLATFORM_ARG" $KB_EXTRA_ARGS "$@" >> "$LOG" 2>&1 &
BPID=$!
WPID=""
if [ -z "$KB_NO_ESCAPE" ] && [ -x "$DIR/kb-escape" ]; then
    "$DIR/kb-escape" "$BPID" "$ESCAPE_MARK" >> "$LOG" 2>&1 &
    WPID=$!
fi
# KOReader restarted or crashed while we run (KB_KOREADER_PID from the plugin): nobody is
# left to take the screen back or to answer us, so stop instead of lingering in the background.
KPID=""
if [ -n "$KB_KOREADER_PID" ]; then
    ( while kill -0 "$KB_KOREADER_PID" 2>/dev/null && kill -0 $BPID 2>/dev/null; do sleep 5; done
      if kill -0 $BPID 2>/dev/null; then
          echo "=== KOReader ($KB_KOREADER_PID) is gone: stopping the browser" >> "$LOG"
          kill -TERM $BPID 2>/dev/null; sleep 5; kill -KILL $BPID 2>/dev/null
      fi ) &
    KPID=$!
fi
# Out of memory: a page that eats all the RAM freezes the whole Kobo (it has no swap) long
# before the kernel steps in. The browser stops such a page itself (memguard in its log);
# this is the last resort for when it can't: make the browser the first thing the kernel
# would kill, and end it when less than KB_MEM_KILL_MB (12) MB is left (0 = off).
echo 1000 > /proc/$BPID/oom_score_adj 2>/dev/null
MPID=""
if [ "${KB_MEM_KILL_MB:-12}" -gt 0 ] 2>/dev/null; then
    ( LIMIT=$(( ${KB_MEM_KILL_MB:-12} * 1024 ))
      while kill -0 $BPID 2>/dev/null; do
          AVAIL=$(sed -n 's/^MemAvailable: *\([0-9]*\) kB/\1/p' /proc/meminfo)
          if [ -n "$AVAIL" ] && [ "$AVAIL" -lt "$LIMIT" ]; then
              echo "out of memory ($AVAIL kB left): browser ended" > "$ESCAPE_MARK"
              kill -KILL $BPID 2>/dev/null
              break
          fi
          sleep 1
      done ) &
    MPID=$!
fi
trap 'kill -TERM $BPID 2>/dev/null' TERM INT
wait $BPID
RC=$?
# A trapped signal makes wait return early; wait again until the browser is really gone.
while kill -0 $BPID 2>/dev/null; do wait $BPID; RC=$?; done
trap - TERM INT
[ -n "$WPID" ] && kill -TERM $WPID 2>/dev/null
[ -n "$KPID" ] && kill -TERM $KPID 2>/dev/null
[ -n "$MPID" ] && kill -TERM $MPID 2>/dev/null
if [ -f "$ESCAPE_MARK" ]; then
    echo "=== escape: $(cat "$ESCAPE_MARK")" >> "$LOG"
    # The browser died without restoring the screen: wipe it with a full flashing refresh
    # before KOReader repaints.
    [ -x "$FBINK" ] && "$FBINK" -q -c -f -W GC16 -w >> "$LOG" 2>&1
    rm -f "$ESCAPE_MARK"
fi
[ -n "$KB_HEARTBEAT_FILE" ] && rm -f "$KB_HEARTBEAT_FILE"
if [ -n "$ORIG_BPP" ] && [ "$ORIG_BPP" != "32" ]; then
    "$FBDEPTH" -q -d "$ORIG_BPP" >> "$LOG" 2>&1
fi
echo "=== exit $RC" >> "$LOG"
exit $RC
