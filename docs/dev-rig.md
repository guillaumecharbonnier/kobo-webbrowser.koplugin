# Dev rig (mailbox-driven iteration)

The Forma is iterated on entirely over WebDAV - no USB, no SSH. The plugin's
`devmail.lua` polls `https://…/kobo-dev/` while the browser runs:

    to-kobo/dev.cmds    "seq N" + one command per line (ping|log|shot|open|relaunch|file|filesync|env)
    to-kobo/dev.files   "sha256 <TAB> target <TAB> src" lines; targets whitelisted to
                        main.lua, devmail.lua, _meta.lua, bin/run.sh, bin/run.env, bin/wifi-sleep.sh
    to-kobo/run.env     sourced by run.sh under set -a -> reaches the browser's environment
    from-kobo/…         status heartbeat (15 s), screenshots, log dumps the device pushed back

Host side: `scripts/devmail.sh cmds|file|env|ls|status|fetch`. Commands/files land within
~15 s of the browser running; after the browser exits the mailbox keeps answering for
10 minutes (remote `open` can relaunch it). devmail.lua hot-swaps itself when the mailbox
updates it - only main.lua changes still need a KOReader restart.

Hard rules learned the expensive way (all live in git history):

* `ssl.https.request` returns `1, code, headers, status` - the HTTP code is the SECOND
  return value (LuaSec style, same skip KOReader's own WebDAV provider does).
* KOReader's `ffi/sha2` is pure-Lua sha2.lua: `sha256(data)` already returns hex; there
  is no `sha256hex`.
* SIGTERM is the browser's sleep-handoff signal - a remote "stop" must SIGKILL, or the
  device goes to sleep instead of restarting.
* Never run browser-managing mailbox commands during launch(): the launch-request file
  would race the 3 s launch watcher into two browsers on one framebuffer. `in_launch`
  defers them; `launch_in_flight` guards the watcher.
* `KB_AUTOSLEEP_MIN=0` means "sleep now" to the shipped binary, not "never".
* run.env needs `set -a` when sourced or its variables never reach the browser.
* Every gate and failure mode writes a breadcrumb to bin/devmail.log: the rig must never
  fail silently (three blind installs was the tuition for that rule).

## Known browser bugs needing a rebuilt binary (C++ cross-build spike)

1. URL bar and title/clock strip paint new text over the old without erasing: the strips
   accumulate stale text after any change (the "bugged top bar"). Verified identical in
   fb screenshots and panel photos, survives page loads within a session.
2. Built-in keyboard assumes 1072-px width (Forma is 1440 wide in portrait).
3. Wikipedia mobile skin renders at whatever zoom the handoff carried (2.69 in the field);
   consider resetting zoom at session start and rewriting the mobileVariant skin rules.
