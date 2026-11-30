#!/usr/bin/env bash
# Dev-mailbox helper (this host side): talk to the Kobo browser plugin's dev channel
# on the gcbio WebDAV. See kobo-webbrowser.koplugin/devmail.lua for the protocol.
#
#   devmail.sh cmds            <- stdin: command lines; bumps seq, pushes dev.cmds
#   devmail.sh file LOCAL TARGET   push a plugin file (e.g. bin/run.env) + dev.files line
#   devmail.sh env 'K=V' ...       write a run.env from KEY=VALUE args and push it
#   devmail.sh ls              list from-kobo/ (what the device has pushed back)
#   devmail.sh status          show from-kobo/dev-status.txt
#   devmail.sh fetch NAME [OUT]    download from-kobo/NAME
set -euo pipefail
set -a; . "$HOME/.config/opencode/secrets/gcbio-dav.env"; set +a
BASE="${GCBIO_DAV_BASE%/}/kobo-dev"
C() { curl -sk --connect-timeout 15 --user "$GCBIO_DAV_USER:$GCBIO_DAV_PASSWORD" "$@"; }

case "${1:-}" in
cmds)
    shift; [ $# -eq 0 ] || { cat > /tmp/opencode/dev-cmds.txt; exec "$0" cmds < /tmp/opencode/dev-cmds.txt; }
    seq=$(C "$BASE/to-kobo/dev.cmds" 2>/dev/null | sed -n 's/^seq \([0-9]*\).*/\1/p' | head -1)
    seq=$(( ${seq:-0} + 1 ))
    { echo "seq $seq"; cat; } | C -T - "$BASE/to-kobo/dev.cmds" >/dev/null
    echo "dev.cmds seq $seq pushed"
    ;;
file)
    local_=$2; target=$3
    src=$(basename "$local_"); sha=$(sha256sum "$local_" | cut -d' ' -f1)
    C -T "$local_" "$BASE/to-kobo/$src" >/dev/null
    C "$BASE/to-kobo/dev.files" 2>/dev/null | grep -v "	$target	" | grep -v '^[[:space:]]*$' > /tmp/opencode/dev-files.txt || true
    printf '%s\t%s\t%s\n' "$sha" "$target" "$src" >> /tmp/opencode/dev-files.txt
    C -T /tmp/opencode/dev-files.txt "$BASE/to-kobo/dev.files" >/dev/null
    echo "$target <= $src ($sha)"
    ;;
env)
    shift
    : > /tmp/opencode/run.env
    echo "# dev-pushed $(date '+%F %T')" >> /tmp/opencode/run.env
    for kv in "$@"; do echo "export $kv" >> /tmp/opencode/run.env; done
    exec "$0" file /tmp/opencode/run.env bin/run.env
    ;;
ls)
    C -X PROPFIND -H 'Depth: 1' "$BASE/from-kobo" | grep -oE '<[Dd]:href>[^<]+' | sed -E 's#.*>##' | grep -v '/$'
    ;;
status)
    C "$BASE/from-kobo/dev-status.txt"
    ;;
fetch)
    C -o "${3:-${2:-$2}}" "$BASE/from-kobo/$2" && echo "got $2 -> ${3:-${2:-$2}}"
    ;;
*)
    grep '^#   ' "$0" | sed 's/^#   //'
    ;;
esac
