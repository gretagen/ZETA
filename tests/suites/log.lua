-- log.lua suite -- bullet formatting: quotes, the timing receipt, and the
-- plain " -   " lines that must not change.

local lib = require("lib")
local log = require("log")
local quotes = require("quotes")
local suite = lib.new_suite("log")

-- log.* prints through the global print, so a temporary swap captures it.
local function capture(fn)
  local saved, out = print, nil
  print = function(s) out = s end
  local ok, err = pcall(fn)
  print = saved
  if not ok then error(err, 0) end
  return out
end

-- commit.lua forces quiet at load time and never restores it, so every test
-- here turns it back on for itself and leaves it in that same state.
local function loud(fn)
  log.set_quiet(false)
  local out = capture(fn)
  log.set_quiet(true)
  return out
end

-- The glyph bullets may carry a leading space, so compare them trimmed.
local function trim(s)
  return (s:gsub("^%s+", ""))
end

-- Colour depends on TERM/NO_COLOR, so strip escapes before comparing text.
local function unpaint(s)
  return (s:gsub("\27%[[%d;]*m", ""))
end

-- Same juggling as loud(), for log.warn and log.error, which write to
-- io.stderr instead of print.
local function loud_err(fn)
  log.set_quiet(false)
  local saved, buf = io.stderr, {}
  io.stderr = { write = function(_, s) buf[#buf + 1] = s end }
  local ok, err = pcall(fn)
  io.stderr = saved
  log.set_quiet(true)
  if not ok then error(err, 0) end
  return table.concat(buf)
end

suite:test("quote: glyph bullet and literal quotes", function()
  lib.assert_eq(trim(loud(function() log.quote("hi") end)), '󱪈 - "hi"')
end)

suite:test("quote: nil text prints nothing", function()
  lib.assert_nil(loud(function() log.quote(nil) end))
end)

suite:test("quote: suppressed under quiet", function()
  log.set_quiet(true)
  lib.assert_nil(capture(function() log.quote("hi") end))
end)

suite:test("timings: timing glyph keeps the timings word", function()
  lib.assert_eq(trim(loud(function() log.timings("resolve 1.00s") end)),
    '󱪉 - timings: resolve 1.00s')
end)

suite:test("timings: nil report prints nothing", function()
  lib.assert_nil(loud(function() log.timings(nil) end))
end)

suite:test("abort: a refusal quote uses the quote bullet", function()
  local out = trim(loud(function() log.abort("aborted by user") end))
  lib.assert_eq(out:find('󱪈 - "', 1, true), 1, "quote bullet expected: " .. out)
  lib.assert_eq(out:sub(-1), '"', "quote must close: " .. out)
end)

suite:test("abort: fallback keeps the plain bullet", function()
  quotes.set_enabled(false)
  local out = loud(function() log.abort("aborted by user") end)
  quotes.set_enabled(true)
  lib.assert_eq(out, " -   aborted by user")
end)

suite:test("info and banner keep the plain bullet", function()
  lib.assert_eq(loud(function() log.info("hello") end), " -   hello")
  lib.assert_eq(loud(function() log.banner("hello") end), " -   hello")
end)

suite:test("paint: unknown colour degrades to plain text", function()
  lib.assert_eq(log.paint("mauve", "x"), "x")
end)

suite:test("detail: an optional bullet replaces the default prefix", function()
  -- The default prefix is a style choice that gets restyled, so this pins the
  -- contract only: a bullet argument is printed instead of the default, and
  -- the message always survives. Colour is stripped so the assertion holds
  -- whether or not the terminal asked for it.
  lib.assert_eq(unpaint(loud(function() log.detail("x", log.FETCH_BULLET) end)),
    log.FETCH_BULLET .. "x")
  lib.assert_eq(unpaint(loud(function() log.detail("x", log.CHECK_BULLET) end)),
    log.CHECK_BULLET .. "x")
  lib.assert_eq(unpaint(loud(function() log.detail("x", log.CHECKSUM_BULLET) end)),
    log.CHECKSUM_BULLET .. "x")
  local def = unpaint(loud(function() log.detail("x") end))
  lib.assert_true(def:sub(-1) == "x", "message must survive the prefix: " .. def)
  lib.assert_true(def ~= log.FETCH_BULLET .. "x" and def ~= log.CHECK_BULLET .. "x",
    "the default must differ from the named bullets: " .. def)
end)

suite:test("warn: bullet, quote, then the message", function()
  quotes.set_enabled(false)
  local out = unpaint(loud_err(function() log.warn("something happened") end))
  quotes.set_enabled(true)
  lib.assert_eq(out, log.WARN_BULLET .. "warn something happened\n")
end)

suite:test("warn: quoted form keeps the message on the bullet's line", function()
  local out = unpaint(loud_err(function() log.warn("something happened") end))
  local bullet = out:find(log.WARN_BULLET, 1, true)
  local msg = out:find("something happened", 1, true)
  local nl = out:find("\n")
  lib.assert_true(bullet == 1, out)
  lib.assert_true(msg ~= nil and nl ~= nil and msg < nl,
    "message must sit on the same line as the bullet: " .. out)
end)

suite:test("error: bullet line, Cause: on the next", function()
  quotes.set_enabled(false)
  local out = unpaint(loud_err(function() log.error("boom") end))
  quotes.set_enabled(true)
  lib.assert_eq(out, log.ERROR_BULLET .. "error boom\n")
end)

suite:test("error: quoted form keeps Cause: under the bullet", function()
  local out = unpaint(loud_err(function() log.error("boom") end))
  lib.assert_true(out:find(log.ERROR_BULLET, 1, true) == 1, out)
  lib.assert_true(out:find("\nCause: boom\n", 1, true) ~= nil, out)
end)

suite:test("commit: transaction summary line", function()
  lib.assert_eq(loud(function() log.commit("committed 11 files to /") end),
    log.COMMIT_BULLET .. "committed 11 files to /")
end)

suite:test("provided: pipe bullet, green, no quote", function()
  local out = unpaint(loud(function() log.provided("provided a-1.0") end))
  lib.assert_eq(out, " | provided a-1.0")
end)

return suite
