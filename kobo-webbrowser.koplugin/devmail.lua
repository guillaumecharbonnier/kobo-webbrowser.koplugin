-- Development mailbox: watch my own gcbio WebDAV mailbox for commands and file
-- updates while the browser runs, and push logs/screenshots back. Credentials are
-- reused from the WebDAV autosync plugin's settings (G_reader_settings keys
-- "webdav_autosync_*"), so nothing new is ever written to disk. The whole module
-- stays dormant when autosync is not configured or Settings > "Dev mailbox" is off.
--
-- Loaded with dofile() from main.lua (no require / package.path games). Every
-- step writes a breadcrumb to bin/devmail.log, which every "log" command pushes
-- back - so even a dead mailbox leaves evidence of why.
--
-- Mailbox layout (under the mailbox root, discovered by probing):
--   to-kobo/dev.cmds      first line "seq <N>", then one command per line; run when N grows
--   to-kobo/dev.files     "sha256<TAB>target<TAB>source" lines; files fetched when the sha differs
--   from-kobo/dev-status.txt   written every poll (alive proof + last results)
--   from-kobo/<name>           everything pushLogs/push put back
--
-- Commands:
--   ping                          push status now
--   log [tag]                     push browser.log, crash.log tail, devinfo (tag names the files)
--   shot [name]                   framebuffer screenshot pushed as from-kobo/<name>.png
--   open <url>                    (re)launch the browser on the url
--   relaunch                      restart the browser on its last page
--   envrestart <url>              same as open: bin/run.env is synced before restarting
--   file <device path>            push any readable file back
--   filesync                      apply dev.files now
--
-- Targets dev.files may write (exact whitelist): main.lua, devmail.lua, _meta.lua,
-- bin/run.sh, bin/run.env, bin/wifi-sleep.sh.

local Devmail = {}
Devmail.__index = Devmail
Devmail.LOG = "/tmp/devmail.log"

local http, socketutil, ltn12, sha2, lfs, Device, UIManager

-- ssl.https.request() returns 1, code, headers, status (LuaSec style) - the leading 1
-- is success, the *second* value is the HTTP code. KOReader's own WebDAV provider
-- skips it the same way (socket.skip(1, ...)). Everything here goes through this
-- wrapper so the callers just get "code or nil, err".
local function req(t)
    local a, b, c = http.request(t)
    if tonumber(a) == 1 then
        if tonumber(b) then return tonumber(b) end
        return nil, c
    end
    if tonumber(a) then return tonumber(a) end
    return nil, tostring(b or a)
end

function Devmail.breadcrumb(s)
    local ok_log, logger = pcall(require, "logger")
    if ok_log then logger.warn("KoboWebBrowser devmail:", s) end
    local f = io.open(Devmail.LOG, "a")
    if f then f:write(os.date("%m-%d %H:%M:%S "), s, "\n"); f:close() end
end

-- KOReader ships all of these; loading them lazily keeps a missing one visible as a
-- breadcrumb instead of taking the plugin down at load time. (dofile gives us a fresh
-- chunk: everything, even UIManager and Device, must come through require.)
local function deps()
    if http and ltn12 then return true end
    local ok, err = pcall(function()
        socketutil = require("socketutil")
        ltn12 = require("ltn12")
        sha2 = require("ffi/sha2")
        http = require("ssl.https")
        lfs = require("libs/libkoreader-lfs")
        Device = require("device")
        UIManager = require("ui/uimanager")
    end)
    if not ok then Devmail.breadcrumb("deps failed: " .. tostring(err)) end
    return ok
end

local function autosync_creds()
    local url = G_reader_settings:readSetting("webdav_autosync_server_url") or ""
    url = url:gsub("%s+$", ""):gsub("/+$", "")
    local user = G_reader_settings:readSetting("webdav_autosync_username") or ""
    local pass = G_reader_settings:readSetting("webdav_autosync_password") or ""
    return url, user, pass
end

-- The autosync URL may be the WebDAV root or the mailbox folder itself: probe the
-- candidates with a plain GET of the (always-present) dev.cmds file and keep the
-- first that answers 200.
local function probe_base(user, pass)
    local url = autosync_creds()
    for _, base in ipairs({ url, url .. "/kobo-dev" }) do
        local body = {}
        socketutil:set_timeout(3, 8)
        local ok, code = pcall(function()
            return req({
                url = base .. "/to-kobo/dev.cmds",
                method = "GET",
                user = user, password = pass,
                sink = ltn12.sink.table(body),
            })
        end)
        socketutil:reset_timeout()
        Devmail.breadcrumb("probe " .. base .. " -> " .. tostring(ok and code or ("err " .. tostring(code))))
        if ok and tonumber(code) == 200 then return base end
    end
    return nil
end

function Devmail.new(owner)
    local self = setmetatable({}, Devmail)
    self.owner = owner
    self.seq = -1
    self.notes = {}
    if owner and owner.bin then Devmail.LOG = owner.bin .. "/devmail.log" end
    if not deps() then return nil end
    local url, user, pass = autosync_creds()
    if url == "" then Devmail.breadcrumb("autosync has no server_url") return nil end
    if user == "" then Devmail.breadcrumb("autosync has no username") return nil end
    self.user, self.pass = user, pass
    local base = probe_base(user, pass)
    if not base then
        Devmail.breadcrumb("probe failed, mailbox disabled for now")
        return nil
    end
    self.base = base
    Devmail.breadcrumb("mailbox live at " .. base)
    return self
end

function Devmail:lognote(s)
    Devmail.breadcrumb(s)
    self.notes[#self.notes + 1] = os.date("%H:%M:%S") .. " " .. s
    while #self.notes > 12 do table.remove(self.notes, 1) end
end

function Devmail:get(remote)
    local body = {}
    socketutil:set_timeout(5, 20)
    local ok, code = pcall(function()
        return req({
            url = self.base .. "/" .. remote,
            method = "GET",
            user = self.user, password = self.pass,
            sink = ltn12.sink.table(body),
        })
    end)
    socketutil:reset_timeout()
    if not ok then return nil, code end
    return tonumber(code) or code, table.concat(body)
end

function Devmail:put_bytes(data, remote)
    socketutil:set_timeout(5, 60)
    local ok, code = pcall(function()
        return req({
            url = self.base .. "/" .. remote,
            method = "PUT",
            user = self.user, password = self.pass,
            headers = { ["Content-Length"] = #data },
            source = ltn12.source.string(data),
        })
    end)
    socketutil:reset_timeout()
    if not ok then return nil, code end
    return tonumber(code)
end

function Devmail:put_file(local_path, remote)
    local size = lfs.attributes(local_path, "size")
    if not size then return nil, "missing " .. local_path end
    local f = io.open(local_path, "rb")
    if not f then return nil, "unreadable " .. local_path end
    socketutil:set_timeout(5, 120)
    local ok, code = pcall(function()
        return req({
            url = self.base .. "/" .. remote,
            method = "PUT",
            user = self.user, password = self.pass,
            headers = { ["Content-Length"] = size },
            source = ltn12.source.file(f),
        })
    end)
    socketutil:reset_timeout()
    pcall(function() f:close() end)
    if not ok then return nil, code end
    return tonumber(code)
end

------------------------------------------------------------------ files

local OK_TARGETS = {
    ["main.lua"] = true, ["devmail.lua"] = true, ["_meta.lua"] = true,
    ["bin/run.sh"] = true, ["bin/run.env"] = true, ["bin/wifi-sleep.sh"] = true,
}

-- KOReader's ffi/sha2 is pure-Lua sha2.lua: sha256(data) returns lowercase hex (64).
-- Older/luaossl-style builds expose sha256hex or return raw bytes instead - cover all
-- three; if none works, return nil and let the caller decide (dev rig: accept + note).
local function sha256_hex(data)
    if sha2 and sha2.sha256hex then
        local ok, r = pcall(sha2.sha256hex, data)
        if ok and type(r) == "string" then return r end
    end
    if sha2 and sha2.sha256 then
        local ok, r = pcall(sha2.sha256, data)
        if ok and r then
            r = tostring(r)
            if #r == 64 and not r:match("[^0-9a-fA-F]") then return r:lower() end
            if #r == 32 then
                return (r:gsub(".", function(c) return string.format("%02x", c:byte()) end))
            end
        end
    end
    return nil
end

function Devmail:applyFiles()
    local code, list = self:get("to-kobo/dev.files")
    if code ~= 200 or not list then self:lognote("dev.files: HTTP " .. tostring(code)); return end
    for line in list:gmatch("[^\n]+") do
        local want, target, source = line:match("^(%x+)%s+(.-)%s+(.+)$")
        if want and target and OK_TARGETS[target] then
            local code2, data = self:get("to-kobo/" .. source)
            local got = code2 == 200 and data and sha256_hex(data)
            if code2 == 200 and data and (got == want or got == nil) then
                if got == nil then self:lognote("sha256 unavailable: installing " .. target .. " UNVERIFIED") end
                local full = self.owner.path .. "/" .. target
                local old = nil
                local f = io.open(full, "r")
                if f then old = f:read("*a"); f:close() end
                if old ~= data then
                    local out = io.open(full, "w")
                    if out then
                        out:write(data); out:close()
                        os.execute("chmod 755 " .. string.format("%q", full))
                        self:lognote("updated " .. target)
                        if target:match("%.lua$") then self.lua_updated = true end
                        if target == "devmail.lua" then self.hotswap = true end
                    end
                end
            else
                self:lognote("skipped " .. target .. " (HTTP " .. tostring(code2) .. " or sha mismatch)")
            end
        end
    end
    -- If this very module was updated, reload it now: the mailbox must start running the
    -- new code with the next tick, not at the next KOReader restart.
    if self.hotswap then
        self.hotswap = nil
        local ok, Fresh = pcall(dofile, self.owner.path .. "/devmail.lua")
        if ok and type(Fresh) == "table" and Fresh.new then
            local ok2, nd = pcall(Fresh.new, self.owner)
            if ok2 and nd then
                nd.LOG = self.LOG
                nd.seq = self.seq          -- do not replay already-run command sets
                self.owner.devmail = nd
                nd:lognote("hot-swapped to fresh devmail.lua")
                return
            end
        end
        self:lognote("hotswap failed, old module stays")
    end
end

------------------------------------------------------------------ commands

function Devmail:cmd(line)
    local cmd, arg = line:match("^(%S+)%s*(.-)$")
    local owner = self.owner
    -- Commands that restart the browser must never fire DURING a launch: pollCmds runs
    -- inside launch() itself, where owner.job is still nil. Writing the launch-request
    -- file from there makes the global 3 s launch watcher start a SECOND browser beside
    -- the one launch() is about to start - they fight over the framebuffer and both die
    -- (this was the "tap Open -> straight back to file explorer" when Wi-Fi was already
    -- on). Defer instead; by then the real job exists (or the launch failed and the
    -- normal job==nil path applies).
    if self.in_launch and owner and not owner.job
       and (cmd == "open" or cmd == "relaunch" or cmd == "envrestart") then
        self:lognote("deferred (launch in progress): " .. line)
        UIManager:scheduleIn(4, function() pcall(self.cmd, self, line) end)
        return
    end
    if cmd == "ping" then
        self:pushStatus()
    elseif cmd == "log" then
        self:pushLogs(arg ~= "" and arg or os.date("log-%H%M%S"))
    elseif cmd == "shot" then
        self:shot(arg ~= "" and arg or os.date("shot-%H%M%S"))
    elseif cmd == "open" or cmd == "envrestart" then
        local url = arg:match("^%S+")
        if not url or not url:match("^https?://") then self:lognote("bad url: " .. arg); return end
        if owner.job then
            self:lognote("restarting browser on " .. url)
            pcall(owner.stopBrowser, owner, 9)     -- SIGKILL on purpose: SIGTERM is the browser's sleep-handoff signal, and a remote "open" must not put the device to sleep
            UIManager:scheduleIn(1.5, function()
                if not owner.job then
                    local f = io.open("/tmp/kobo-webbrowser-launch", "w")
                    if f then f:write(url); f:close() end
                end
            end)
        else
            local f = io.open("/tmp/kobo-webbrowser-launch", "w")
            if f then f:write(url); f:close() end
        end
    elseif cmd == "relaunch" then
        if owner.job then
            pcall(owner.stopBrowser, owner, 9)   -- SIGKILL: SIGTERM would trigger the sleep handoff
            UIManager:scheduleIn(1.5, function()
                if not owner.job then
                    local f = io.open("/tmp/kobo-webbrowser-launch", "w")
                    if f then f:write("\n"); f:close() end
                end
            end)
        else
            local f = io.open("/tmp/kobo-webbrowser-launch", "w")
            if f then f:write("\n"); f:close() end
        end
    elseif cmd == "file" then
        local path = arg:match("^%S+")
        if path and path:match("^/") then
            local name = path:gsub(".*/", "")
            local code = self:put_file(path, "from-kobo/" .. name)
            self:lognote("file " .. name .. " -> " .. tostring(code))
        end
    elseif cmd == "filesync" then
        self:applyFiles()
    else
        self:lognote("unknown command: " .. line)
    end
end

function Devmail:pollCmds()
    local code, data = self:get("to-kobo/dev.cmds")
    if code ~= 200 or not data then return end
    local seq = tonumber(data:match("^seq%s+(%d+)"))
    if not seq or seq <= self.seq then return end
    self.seq = seq
    self:lognote("running command set " .. seq)
    for line in data:gmatch("[^\n]+") do
        line = line:gsub("^%s+", ""):gsub("%s+$", "")
        if line ~= "" and not line:match("^#") and not line:match("^seq%s") then
            local ok, err = pcall(self.cmd, self, line)
            if not ok then self:lognote("command failed: " .. line .. ": " .. tostring(err)) end
        end
    end
end

------------------------------------------------------------------ pushes

function Devmail:tail(path, n)
    local f = io.open(path, "r")
    if not f then return nil end
    local ring, count = {}, 0
    for line in f:lines() do
        count = count + 1
        ring[(count - 1) % n + 1] = line
    end
    f:close()
    if count == 0 then return "" end
    local out = {}
    for i = (count > n and count - n + 1 or 1), count do
        out[#out + 1] = ring[(i - 1) % n + 1]
    end
    return table.concat(out, "\n")
end

function Devmail:dataDir()
    local d = os.getenv("KOREADER_DIR")
    if d and d ~= "" then return d end
    return "/mnt/onboard/.adds/koreader"
end

function Devmail:devinfo(tag)
    local parts = {
        "tag: " .. tostring(tag),
        "time: " .. os.date("%F %T"),
        "model: " .. tostring(Device.model),
        "device: " .. tostring(Device:info()),
        "base: " .. tostring(self.base),
        "seq: " .. tostring(self.seq),
    }
    local f = io.open("/proc/uptime", "r")
    if f then parts[#parts + 1] = "uptime: " .. (f:read("*l") or ""); f:close() end
    -- Wi-Fi state: the interface is not wlan0 on all Rev E boards; take the first
    -- non-loopback entry under /sys/class/net (KOReader's INTERFACE env wins if set).
    local iface = os.getenv("INTERFACE")
    if not iface and lfs then
        local ok_dir, entries = pcall(function()
            local t = {}
            for name in lfs.dir("/sys/class/net") do t[#t + 1] = name end
            return t
        end)
        if ok_dir then
            table.sort(entries)
            for _, name in ipairs(entries) do
                if name ~= "lo" then iface = name; break end
            end
        end
    end
    iface = iface or "wlan0"
    local wf = io.open("/sys/class/net/" .. iface .. "/operstate", "r")
    parts[#parts + 1] = "wifi: " .. iface .. "=" .. ((wf and wf:read("*l")) or "?")
    if wf then wf:close() end
    parts[#parts + 1] = "notes:"
    for _, n in ipairs(self.notes) do parts[#parts + 1] = "  " .. n end
    return table.concat(parts, "\n")
end

function Devmail:pushStatus()
    local code = self:put_bytes(self:devinfo("status"), "from-kobo/dev-status.txt")
    if not self.status_seen then
        self.status_seen = true
        self:lognote("pushed first status -> " .. tostring(code))
    end
end

function Devmail:shot(name)
    local Screen = Device.screen
    local path = "/tmp/opencode-shot.png"
    os.remove(path)
    local saved_bb = Screen.bb
    -- The browser's hooks swap Screen.bb for an offscreen scratch buffer; shoot the
    -- real one instead (the scratch only ever holds KOReader's suppressed widgets).
    local hooks = self.owner.hooks
    if hooks and hooks.bb then Screen.bb = hooks.bb end
    local ok, err = pcall(function() Screen:shot(path) end)
    Screen.bb = saved_bb
    if not ok then self:lognote("shot failed: " .. tostring(err)); return end
    if lfs.attributes(path, "size") then
        local code = self:put_file(path, "from-kobo/" .. name .. ".png")
        self:lognote("shot " .. name .. " -> " .. tostring(code))
    else
        self:lognote("shot produced no file")
    end
end

function Devmail:pushLogs(tag)
    local owner = self.owner
    self:put_file(owner.bin .. "/devmail.log", "from-kobo/" .. tag .. "-devmail.log")
    local code = self:put_file(owner.bin .. "/browser.log", "from-kobo/" .. tag .. "-browser.log")
    self:lognote("browser.log -> " .. tostring(code))
    local crash = self:dataDir() .. "/crash.log"
    local tail_txt = self:tail(crash, 4000)
    if tail_txt then
        code = self:put_bytes(tail_txt, "from-kobo/" .. tag .. "-crash.log")
        self:lognote("crash.log -> " .. tostring(code))
    end
    code = self:put_file(owner.log_file, "from-kobo/" .. tag .. "-launcher.log")
    self:lognote("launcher.log -> " .. tostring(code))
    self:put_bytes(self:devinfo(tag), "from-kobo/" .. tag .. "-devinfo.txt")
end

------------------------------------------------------------------ entry point (called from the poll loop)

function Devmail:tick()
    -- Separate guards: one step failing (a bad file update, say) must not silence the
    -- commands or the status heartbeat below it.
    local ok, err = pcall(self.applyFiles, self)
    if not ok then self:lognote("applyFiles error: " .. tostring(err)) end
    local ok2, err2 = pcall(self.pollCmds, self)
    if not ok2 then self:lognote("poll error: " .. tostring(err2)) end
    local ok3, err3 = pcall(self.pushStatus, self)
    if not ok3 then self:lognote("status error: " .. tostring(err3)) end
end

return Devmail
