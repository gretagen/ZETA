-- log.lua -- always-verbose logging.
--
-- Design decision: Zeta prints every operation (dependency resolution,
-- downloads, checksum verification, build steps, install steps, deletion) so
-- the user always knows what it is doing. Output is plain print() calls which
-- stream through a child process's stdout/stderr unchanged -- there are no
-- pipes or buffering layers, which keeps things fast.

local log = {}
local quotes = require("quotes")
local quiet = false

-- Per-file output suppression (--silence): kills the "provided file ..."
-- chatter and the tar -v extraction listing, without touching errors or the
-- normal step/ok/info summary lines. Zeta stays verbose by design; --silence
-- only trims per-file noise, primarily to speed up slow terminals.
local file_silent = false

-- Narration gate: step/detail chatter while a live progress row owns the
-- terminal line. A row is drawn with \r and no newline, so any print between
-- two redraws pushes it down and it repaints on the next line -- gating is
-- what lets the row genuinely rewrite in place. Only step/detail are gated:
-- error/warn/ok/info/abort stay live so a failure is never swallowed.
local narration = true

-- Settled before any non-gated output. Registered only while such a row is
-- actually live (see actions.lua), so it is a no-op everywhere else.
local settle_hook

function log.on_settle(fn)
  settle_hook = fn
end

local function settle()
  if settle_hook then settle_hook() end
end

-- Enable/disable per-phase narration. Returns the previous value.
function log.set_narration(on)
  local prev = narration
  narration = on and true or false
  return prev
end

-- Test harness hook: suppress all log output.
function log.set_quiet(q)
  quiet = q and true or false
end

-- Enable/disable per-file output suppression. Returns the previous value.
function log.set_file_silent(s)
  local prev = file_silent
  file_silent = s and true or false
  return prev
end

function log.is_file_silent()
  return file_silent
end

local function wants_color()
  local t = os.getenv("TERM")
  if not t or t == "" or t == "dumb" then return false end
  if os.getenv("NO_COLOR") then return false end
  return true
end

local COLOR = wants_color()

local C = {
  reset = "\27[0m",
  blue = "\27[34m",
  cyan = "\27[36m",
  green = "\27[32m",
  yellow = "\27[33m",
  red = "\27[31m",
  dim = "\27[2m",
}

-- Unknown colour names degrade to plain text instead of raising, so a typo
-- can never kill a run mid-install. Checking the key first also keeps that
-- fallback reachable when colour is off, which is how the tests see it.
local function paint(color, s)
  local code = C[color]
  if not code or not COLOR then return s end
  return code .. s .. C.reset
end

-- Public so progress rows outside this module share the same colour policy:
-- TERM/NO_COLOR aware, plain text when colour is off.
log.paint = paint

-- sstyle points
-- Yes I know you can not see them in a tty
-- that's on purpose (I wish it wasn't)
local QUOTE_BULLET = " 󱪈 - " -- for quotes
local TIMING_BULLET = " 󱪉 - " -- for timings
local DETAIL_BULLET = " 󰔷   " -- secondary lines, the default
local FETCH_BULLET = " 󰦗 | " -- transfers: manifests, index
local CHECK_BULLET = " 󱃲 - " -- dependency checks
local TARGET_BULLET = " 󰏗 - " -- one block of an install listing
local WARN_BULLET = " 󰀦 - " -- warnings
local ERROR_BULLET = " 󰂧 - " -- errors
local COMMIT_BULLET = " | 󰸞 " -- transaction summary
local ANNOYING_PIECE_OF_SHIT_BULLET = " 󰸞  " -- ONLY HERE TO MAKE OUTPUT LOOK PRETTY WHEN THE LINES CUT OFF
-- note to self : you just contradicted yourself you idiot, you use the bullet on top on almost every step
-- response to self : SHUT THE FUCK UP

local CHECKSUM_BULLET = " | 󰴄 - " -- payload digests
local PROVIDE_BULLET = " | " -- it's self explanatory

-- Public so a call site can pass the bullet that matches what it is saying
-- (log.detail's second argument); every other detail line keeps the default.
log.FETCH_BULLET = FETCH_BULLET
log.CHECK_BULLET = CHECK_BULLET
log.TARGET_BULLET = TARGET_BULLET
log.WARN_BULLET = WARN_BULLET
log.ERROR_BULLET = ERROR_BULLET
log.COMMIT_BULLET = COMMIT_BULLET
log.CHECKSUM_BULLET = CHECKSUM_BULLET
log.PROVIDE_BULLET = PROVIDE_BULLET
log.ANNOYING_PIECE_OF_SHIT_BULLET = ANNOYING_PIECE_OF_SHIT_BULLET


-- A random quote on its own line: glyph bullet, text in literal quotes so it
-- reads as a spoken line instead of a system message. nil text prints nothing,
-- so an empty quote list can never print a bare bullet.
function log.quote(text)
  if quiet or not text then return end
  settle()
  print(QUOTE_BULLET .. '"' .. text .. '"')
end

-- Phase-timing receipt (zeta.lua): same bullet shape, timing glyph, no quotes.
-- Keeps the "timings: " word because the e2e suite matches on it.
function log.timings(report)
  if quiet or not report then return end
  settle()
  print(TIMING_BULLET .. "timings: " .. report)
end

function log.step(msg)
  if quiet or not narration then return end
  print(paint("blue", "===󰽜 " .. msg))
end

function log.ok(msg, bullet)
  if quiet then return end
  settle()
  if bullet then
    print(paint("green", bullet .. msg))
    return
  end
  local q = quotes.is_enabled() and quotes.pick(quotes.okay) or nil
  print(paint("green", " " .. (q or "ok") .. "  " .. msg))
end

function log.prov(msg)
  if quiet then return end
  settle()
  print(paint("green", PROVIDE_BULLET .. msg))
end

-- I hate myself
function log.annoyance(msg)
  if quiet then return end
  settle()
  print(paint("green", ANNOYING_PIECE_OF_SHIT_BULLET .. msg))
end


-- Warnings and errors keep their colour split (bullet + quote painted,
-- message plain) and both stay on stderr; the terminal shows them inline.
function log.warn(msg)
  if quiet then return end
  settle()
  local q = quotes.is_enabled() and quotes.pick(quotes.warn) or nil
  -- warn quotes already carry their own " :", the message follows it
  io.stderr:write(paint("yellow", WARN_BULLET .. (q or "warn")) .. " " .. msg .. "\n")
end

function log.error(msg)
  if quiet then return end
  settle()
  local q = quotes.is_enabled() and quotes.pick(quotes.error) or nil
  if q then
    io.stderr:write(paint("red", ERROR_BULLET .. q) .. "\nCause: " .. msg .. "\n")
  else
    io.stderr:write(paint("red", ERROR_BULLET .. "error") .. " " .. msg .. "\n")
  end
end

-- A refused confirmation: a random userno quote ("User refused.",
-- "A wise decision.", ...) stands in for the message. `msg` is only the
-- fallback shown when quotes are disabled (--no-quote / quotes = false).
function log.abort(msg)
  if quiet then return end
  settle()
  local q = quotes.is_enabled() and quotes.pick(quotes.userno) or nil
  if q then
    print(QUOTE_BULLET .. '"' .. q .. '"')
  else
    print(" -   " .. (msg or "aborted by user"))
  end
end

function log.info(msg)
  if quiet then return end
  settle()
  print(" -   " .. msg)
end

-- Transaction summary: what actually landed, printed once the entry counter
-- has settled. Separate from log.info so notices keep their plain bullet.
function log.commit(msg)
  if quiet then return end
  settle()
  print(COMMIT_BULLET .. msg)
end

-- `bullet` optionally replaces the default " .   " prefix: transfers and
-- dependency checks carry their own glyph (see FETCH_BULLET/CHECK_BULLET),
-- everything else stays on the default so the line means "aside".
function log.detail(msg, bullet)
  if quiet or not narration then return end
  print(paint("dim", (bullet or DETAIL_BULLET) .. msg))
end

-- Print multiple detail messages in a single print() call for instant output.
function log.detail_batch(msgs)
  if quiet or not narration or #msgs == 0 then return end
  local buf = {}
  for _, msg in ipairs(msgs) do
    buf[#buf + 1] = DETAIL_BULLET .. msg
  end
  print(paint("dim", table.concat(buf, "\n")))
end

-- Always print, even under --silence. Used for the startup banner so the user
-- always sees where Zeta will operate regardless of output suppression.
function log.banner(msg)
  print(" -   " .. msg)
end

return log
