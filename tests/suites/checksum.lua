-- checksum.lua suite -- sha256 verification through the native-tool path and
-- the forced pure-Lua path.

local lib = require("lib")
local checksum = require("checksum")
local log = require("log")
local path = require("path")
local suite = lib.new_suite("checksum")

local PAYLOAD = path.join(lib.root, "packages", "hello", "hello-1.0.tar.gz")
-- Local fixture GOOD digest (regenerated fixture, gitignored /packages/).
local GOOD = "14086da83aa3001be9bf61076502ce8230efcad67dce1c2cf35a29c4154e47fc"

suite:test("native tool verifies a real payload", function()
  local ok, got = checksum.verify(PAYLOAD, GOOD)
  lib.assert_true(ok, "verification failed")
  lib.assert_eq(got, GOOD)
end)

suite:test("pure-Lua path verifies the same payload", function()
  local ok, got = checksum.verify(PAYLOAD, GOOD, { pure = true })
  lib.assert_true(ok, "pure-Lua verification failed")
  lib.assert_eq(got, GOOD)
end)

suite:test("mismatched digest is reported", function()
  local ok, err = checksum.verify(PAYLOAD, string.rep("0", 64))
  lib.assert_nil(ok)
  lib.assert_contains(err, "sha256 mismatch")
end)

suite:test("missing file is reported", function()
  local ok, err = checksum.verify(path.join(lib.tmp_root, "nope.tar.gz"), GOOD)
  lib.assert_nil(ok)
end)

suite:test("expected digest is lowercased before comparison", function()
  local ok = checksum.verify(PAYLOAD, GOOD:upper())
  lib.assert_true(ok, "uppercase expected digest should verify")
end)

suite:test("silent skips the detail line", function()
  local file = path.join(lib.tmp_root, "silent-payload")
  lib.write(file, "payload")
  local digest = require("sha256").file(file)
  local saved, out = print, nil
  print = function(s) out = s end
  log.set_quiet(false)
  local ok = checksum.verify(file, digest)
  local loud = out
  out = nil
  local ok2 = checksum.verify(file, digest, { silent = true })
  local quiet = out
  print = saved
  log.set_quiet(false)
  lib.assert_true(ok and ok2, "verification failed")
  lib.assert_true(loud ~= nil, "default must print the detail line")
  lib.assert_nil(quiet, "silent must not print the detail line")
end)

return suite
