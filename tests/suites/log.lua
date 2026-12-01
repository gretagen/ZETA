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

return suite
