-- fetch.lua suite -- the github.com -> raw.githubusercontent.com rewrite and
-- local file resolution (file:// and plain paths, no network).

local lib = require("lib")
local fetch = require("fetch")
local path = require("path")
local suite = lib.new_suite("fetch")

suite:test("github.com manifest url is rewritten to raw", function()
  lib.assert_eq(
    fetch.raw_github("https://github.com/gretagen/zeta-index/packages/hello/package.lua"),
    "https://raw.githubusercontent.com/gretagen/zeta-index/refs/heads/main/packages/hello/package.lua")
end)

suite:test("github.com repo root is rewritten too", function()
  lib.assert_eq(
    fetch.raw_github("https://github.com/gretagen/zeta-index"),
    "https://raw.githubusercontent.com/gretagen/zeta-index/refs/heads/main")
end)

suite:test("http and www github.com variants are rewritten", function()
  lib.assert_eq(
    fetch.raw_github("http://github.com/a/b/packages/x/package.lua"),
    "https://raw.githubusercontent.com/a/b/refs/heads/main/packages/x/package.lua")
  lib.assert_eq(
    fetch.raw_github("https://www.github.com/a/b/c.tgz"),
    "https://raw.githubusercontent.com/a/b/refs/heads/main/c.tgz")
end)

suite:test("non-github and local urls are unchanged", function()
  local u = "https://example.com/packages/x/package.lua"
  lib.assert_eq(fetch.raw_github(u), u)
  local f = "file:///tmp/x.tgz"
  lib.assert_eq(fetch.raw_github(f), f)
  lib.assert_eq(fetch.raw_github("/tmp/x.tgz"), "/tmp/x.tgz")
  lib.assert_eq(fetch.raw_github("x-1.0.tar.gz"), "x-1.0.tar.gz")
end)

suite:test("release asset urls are left untouched (no raw rewrite)", function()
  local u = "https://github.com/gretagen/zeta-deliverance/releases/download/libreoffice-26.2.5.2/libreoffice-26.2.5.2.deb"
  lib.assert_eq(fetch.raw_github(u), u)
end)

suite:test("github router segments (blob/tree/archive/raw/wiki) untouched", function()
  local cases = {
    "https://github.com/a/b/blob/main/src/main.c",
    "https://github.com/a/b/tree/main/src",
    "https://github.com/a/b/archive/refs/tags/v1.0.tar.gz",
    "https://github.com/a/b/raw/main/README.md",
    "https://github.com/a/b/wiki",
  }
  for _, u in ipairs(cases) do
    lib.assert_eq(fetch.raw_github(u), u, "expected unchanged: " .. u)
  end
end)

suite:test("fetch.get copies a local file, creating parents", function()
  local src = path.join(lib.tmpdir("fetch-src"), "a.txt")
  lib.write(src, "hello")
  local dst = path.join(lib.tmpdir("fetch-dst"), "sub", "a.txt")
  local got, err = fetch.get(src, dst)
  lib.assert_true(got ~= nil, tostring(err))
  lib.assert_eq(lib.read(dst), "hello")
end)

suite:test("fetch.get copies file:// urls", function()
  local src = path.join(lib.tmpdir("fetch-filesrc"), "b.txt")
  lib.write(src, "bytes")
  local dst = path.join(lib.tmpdir("fetch-filedst"), "b.txt")
  local got, err = fetch.get("file://" .. src, dst)
  lib.assert_true(got ~= nil, tostring(err))
  lib.assert_eq(lib.read(dst), "bytes")
end)

suite:test("fetch.read returns file contents", function()
  local src = path.join(lib.tmpdir("fetch-read"), "package.lua")
  lib.write(src, "return { name = 'x' }")
  local content, err = fetch.read("file://" .. src)
  lib.assert_true(content ~= nil, tostring(err))
  lib.assert_eq(content, "return { name = 'x' }")
end)

suite:test("fetch.read of a missing file errors", function()
  local content, err = fetch.read(path.join(lib.tmpdir("fetch-missing"), "nope.lua"))
  lib.assert_nil(content)
  lib.assert_true(err ~= nil)
end)

suite:test("fetch.get_parallel copies multiple local files", function()
  local src_dir = lib.tmpdir("fetch-para-src")
  lib.write(path.join(src_dir, "a.txt"), "alpha")
  lib.write(path.join(src_dir, "b.txt"), "bravo")
  lib.write(path.join(src_dir, "c.txt"), "charlie")

  local dst_dir = lib.tmpdir("fetch-para-dst")
  local items = {
    { url = path.join(src_dir, "a.txt"), dest = path.join(dst_dir, "a.txt") },
    { url = path.join(src_dir, "b.txt"), dest = path.join(dst_dir, "sub", "b.txt") },
    { url = path.join(src_dir, "c.txt"), dest = path.join(dst_dir, "c.txt") },
  }
  local results = fetch.get_parallel(items)
  lib.assert_eq(#results, 3)
  for i = 1, 3 do
    lib.assert_true(results[i].dest ~= nil, "item " .. i .. " should succeed")
  end
  lib.assert_eq(lib.read(path.join(dst_dir, "a.txt")), "alpha")
  lib.assert_eq(lib.read(path.join(dst_dir, "sub", "b.txt")), "bravo")
  lib.assert_eq(lib.read(path.join(dst_dir, "c.txt")), "charlie")
end)

suite:test("fetch.get_parallel handles missing local files", function()
  local src_dir = lib.tmpdir("fetch-para-fail-src")
  lib.write(path.join(src_dir, "ok.txt"), "data")

  local dst_dir = lib.tmpdir("fetch-para-fail-dst")
  local items = {
    { url = path.join(src_dir, "ok.txt"), dest = path.join(dst_dir, "ok.txt") },
    { url = path.join(src_dir, "nope.txt"), dest = path.join(dst_dir, "nope.txt") },
  }
  local results = fetch.get_parallel(items)
  lib.assert_eq(#results, 2)
  lib.assert_true(results[1].dest ~= nil, "first item should succeed")
  lib.assert_true(results[2].err ~= nil, "second item should fail")
end)

suite:test("fetch.get_parallel handles empty list", function()
  local results = fetch.get_parallel({})
  lib.assert_eq(#results, 0)
end)

suite:test("fetch.get_parallel fires on_complete for local items", function()
  local src_dir = lib.tmpdir("cb-src")
  lib.write(path.join(src_dir, "a.txt"), "alpha")
  local dst_dir = lib.tmpdir("cb-dst")
  local items = {
    { url = path.join(src_dir, "a.txt"), dest = path.join(dst_dir, "a.txt"), _name = "a" },
    { url = path.join(src_dir, "nope.txt"), dest = path.join(dst_dir, "b.txt"), _name = "b" },
  }
  local seen = {}
  fetch.get_parallel(items, {
    on_complete = function(item, res)
      seen[#seen + 1] = { name = item._name, dest = res.dest, err = res.err }
    end,
  })
  lib.assert_eq(#seen, 2)
  lib.assert_eq(seen[1].name, "a")
  lib.assert_true(seen[1].dest ~= nil, "success delivered to callback")
  lib.assert_eq(seen[2].name, "b")
  lib.assert_true(seen[2].err ~= nil, "failure delivered to callback")
end)

suite:test("fetch.get_parallel on_complete may abort the batch", function()
  local src_dir = lib.tmpdir("cb-abort-src")
  lib.write(path.join(src_dir, "a.txt"), "alpha")
  local dst_dir = lib.tmpdir("cb-abort-dst")
  local ok = pcall(fetch.get_parallel, {
    { url = path.join(src_dir, "a.txt"), dest = path.join(dst_dir, "a.txt"), _name = "a" },
  }, {
    on_complete = function() error("boom", 0) end,
  })
  lib.assert_true(not ok, "a throwing callback must propagate out of get_parallel")
end)

suite:test("fetch.settle_row is a no-op with no open row", function()
  fetch.settle_row()
  lib.assert_true(true)
end)

suite:test("slow ticker fires immediately when after=0, then stays quiet", function()
  local tick = fetch._slow_ticker(0, 15, true, { "quote-a", "quote-b" })
  local first = tick()
  lib.assert_true(first == "quote-a" or first == "quote-b",
    "fires on first tick with after=0")
  lib.assert_nil(tick(), "silent until the repeat window opens")
end)

suite:test("slow ticker never repeats the previous quote", function()
  -- after=0, every=0: each tick is due immediately.
  local tick = fetch._slow_ticker(0, 0, true, { "a", "b" })
  local prev = tick()
  for _ = 1, 10 do
    local cur = tick()
    lib.assert_true(cur ~= prev, "consecutive quotes must differ")
    prev = cur
  end
end)

suite:test("slow ticker is silent when inactive or the list is empty", function()
  local inactive = fetch._slow_ticker(0, 15, false, { "quote" })
  lib.assert_nil(inactive(), "inactive ticker never fires")
  local empty = fetch._slow_ticker(0, 15, true, {})
  lib.assert_nil(empty(), "empty list never fires")
  local no_list = fetch._slow_ticker(0, 15, true, nil)
  lib.assert_nil(no_list(), "nil list never fires")
end)

suite:test("slow ticker holds the threshold before first fire", function()
  local tick = fetch._slow_ticker(3600, 15, true, { "quote" })
  lib.assert_nil(tick(), "not due within the first hour")
end)

return suite
