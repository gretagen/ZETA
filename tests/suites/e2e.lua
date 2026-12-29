-- e2e.lua suite -- drives the real `zeta` binary offline: a generated fixture
-- repository (file:// urls), a fake ZETA_ROOT, and the local /packages tree.
-- Covers -Provide, -LocalProvide, -ReProvide, -Delete, -List, -Localize, dep
-- resolution, reverse-dependency protection, checksum failures, and
-- init-system paths.

local lib = require("lib")
local manifest = require("manifest")
local sha256 = require("sha256")
local path = require("path")
local suite = lib.new_suite("e2e")

local PKG = path.join(lib.root, "packages")

-- Fixture repository

local REPO = lib.tmpdir("e2e-repo")
local FIXT = lib.tmpdir("e2e-payloads")

local function tar_from(payload_root, top, out)
  os.execute("tar -czf " .. path.quote(out) .. " -C " .. path.quote(payload_root) .. " " .. path.quote(top) .. " 2>/dev/null")
end

local function make_payload(name, files)
  local root = path.join(FIXT, name .. "-root")
  for rel, content in pairs(files) do
    local full = path.join(root, rel)
    os.execute("mkdir -p " .. path.quote(path.dirname(full)))
    lib.write(full, content)
  end
  local tar = path.join(FIXT, name .. "-1.0.tar.gz")
  tar_from(path.dirname(root), path.basename(root), tar)
  return tar, sha256.file(tar)
end

-- app: tiny binary that depends on hello
local app_tar, app_sha = make_payload("app", { ["usr/bin/app"] = "#!/bin/sh\necho app\n" })

-- app2: depends on app (for construct-level reverse-dependency protection)
local app2_tar, app2_sha = make_payload("app2", { ["usr/bin/app2"] = "#!/bin/sh\necho app2\n" })

-- app3: shares hello with app (for shared-dependency cascade handling)
local app3_tar, app3_sha = make_payload("app3", { ["usr/bin/app3"] = "#!/bin/sh\necho app3\n" })

-- evil: carries an init-system file (installs normally; no blocklist)
local evil_tar, evil_sha = make_payload("evil", { ["etc/init.d/evil"] = "#init\n" })

local function file_url(p)
  return "file://" .. p
end

-- A repo manifest is a copy of the sample manifest but with an absolute,
-- offline-safe url.
local function repo_manifest(name, over)
  local m = assert(manifest.load(path.join(PKG, name, "package.lua")))
  local t = {
    name = m.name, version = m.version, summary = m.summary,
    url = over and over.url or file_url(path.join(PKG, name, m.url)),
    sha256 = over and over.sha256 or m.sha256,
    deps = over and over.deps or m.deps or {},
  }
  if m.archive then t.archive = m.archive end
  if m.build then t.build = m.build end
  return t
end

-- Write a file inside the fixture repo, creating parent dirs as needed.
-- The repo layout mirrors Zeta's contract: <repo>/packages/<name>/package.lua.
local function repo_write(rel, content)
  local full = path.join(REPO, "packages", rel)
  os.execute("mkdir -p " .. path.quote(path.dirname(full)))
  lib.write(full, content)
end

repo_write("hello/package.lua",
  "return " .. require("ser").encode(repo_manifest("hello")) .. "\n")
repo_write("libz/package.lua",
  "return " .. require("ser").encode(repo_manifest("libz")) .. "\n")
repo_write("app/package.lua",
  "return { name='app', version='1.0', summary='depends on hello', url='"
    .. file_url(app_tar) .. "', sha256='" .. app_sha .. "', deps={'hello'}, archive={strip=1} }\n")
repo_write("app2/package.lua",
  "return { name='app2', version='1.0', summary='depends on app', url='"
    .. file_url(app2_tar) .. "', sha256='" .. app2_sha .. "', deps={'app'}, archive={strip=1} }\n")
repo_write("app3/package.lua",
  "return { name='app3', version='1.0', summary='depends on hello', url='"
    .. file_url(app3_tar) .. "', sha256='" .. app3_sha .. "', deps={'hello'}, archive={strip=1} }\n")
repo_write("evil/package.lua",
  "return { name='evil', version='1.0', url='" .. file_url(evil_tar) .. "', sha256='"
    .. evil_sha .. "', deps={}, archive={strip=1} }\n")
repo_write("badsha/package.lua",
  "return { name='badsha', version='1.0', url='" .. file_url(path.join(PKG, "hello", "hello-1.0.tar.gz"))
    .. "', sha256='" .. string.rep("0", 64) .. "', deps={}, archive={strip=1} }\n")
-- repacked: same name, version, and URL whose payload gets rebuilt (new sha)
-- mid-test. Simulates an in-place construct repack, e.g. iproute2 dropping
-- arpd: the freshly served tarball must invalidate the download cache.
local rep_tar, rep_sha = make_payload("repacked", { ["usr/bin/repacked"] = "#!/bin/sh\necho v1\n" })
repo_write("repacked/package.lua",
  "return { name='repacked', version='1.0', url='" .. file_url(rep_tar) .. "', sha256='"
    .. rep_sha .. "', deps={}, archive={strip=1} }\n")

-- fallback: present in the index WITHOUT an origin, so -Localize must derive
-- the repository from its manifest url (a local file:// here).
repo_write("fallback/package.lua",
  "return { name='fallback', version='1.0', summary='origin fallback', url='"
    .. file_url(path.join(PKG, "hello", "hello-1.0.tar.gz")) .. "', sha256='"
    .. string.rep("0", 64) .. "', deps={}, archive={strip=1} }\n")

-- Repository-gate fixtures. Both payloads sit outside every repository ZETA
-- trusts. Their urls point at loopback port 1, which refuses instantly: the
-- gate refuses during resolution before anything is fetched, and when a test
-- opens a gate the download that follows fails fast instead of waiting on a
-- host that does not exist. Neither name is in the index, so -Localize never
-- sees them.
repo_write("heavyone/package.lua",
  "return { name='heavyone', version='1.0', summary='zeta-providence payload', url='"
    .. "https://127.0.0.1:1/zeta-providence/heavyone-1.0.tar.gz', sha256='"
    .. string.rep("0", 64) .. "', deps={}, archive={strip=1} }\n")
repo_write("stranger/package.lua",
  "return { name='stranger', version='1.0', summary='third party payload', url='"
    .. "https://127.0.0.1:1/stranger-1.0.tar.gz', sha256='"
    .. string.rep("0", 64) .. "', deps={}, archive={strip=1} }\n")
repo_write("index.lua",
  "return { {name='hello',version='1.0',summary='demo'}, {name='libz',version='1.3.1',summary='lib'}, "
    .. "{name='app',version='1.0',summary='needs hello'}, {name='app2',version='1.0',summary='needs app'}, "
     .. "{name='app3',version='1.0',summary='needs hello'}, {name='evil',version='1.0'}, {name='badsha',version='1.0'} }\n")

-- upgradable: v1.0 payload (what gets installed initially)
local upg1_tar, upg1_sha = make_payload("upgradable-v1", { ["usr/bin/upgradable"] = "#!/bin/sh\necho v1\n" })
-- upgradable: v2.0 payload (what -Transcend should upgrade to)
local upg2_tar, upg2_sha = make_payload("upgradable-v2", { ["usr/bin/upgradable"] = "#!/bin/sh\necho v2\n" })

-- shared1 and shared2: both install the same file (usr/lib/shared.so)
local shared_tar, shared_sha = make_payload("shared", { ["usr/lib/shared.so"] = "ELF shared lib\n" })

-- shrinking: v1 ships a second command and a shared library that v2 drops,
-- so an upgrade has real obsolete files to remove.
local shr1_tar, shr1_sha = make_payload("shrinking-v1", {
  ["usr/bin/shrinking"] = "#!/bin/sh\necho shrink v1\n",
  ["usr/bin/oldcmd"] = "#!/bin/sh\necho only in v1\n",
  ["usr/lib/shared.so"] = "ELF shared lib\n",
})
local shr2_tar, shr2_sha = make_payload("shrinking-v2", {
  ["usr/bin/shrinking"] = "#!/bin/sh\necho shrink v2\n",
})

-- Manifest forms the tests rewrite the shared repository with. Every test
-- resets what it touches first: all tests run against this one repo.
local upg_v1 = "return { name='upgradable', version='1.0', summary='upgrade test', url='"
  .. file_url(upg1_tar) .. "', sha256='" .. upg1_sha .. "', deps={}, archive={strip=1} }\n"
local upg_v2_app = "return { name='upgradable', version='2.0', summary='upgrade test v2', url='"
  .. file_url(upg2_tar) .. "', sha256='" .. upg2_sha .. "', deps={'app'}, archive={strip=1} }\n"
local shr_v1 = "return { name='shrinking', version='1.0', summary='drops files in v2', url='"
  .. file_url(shr1_tar) .. "', sha256='" .. shr1_sha .. "', deps={}, archive={strip=1} }\n"
local shr_v2 = "return { name='shrinking', version='2.0', summary='drops files in v2', url='"
  .. file_url(shr2_tar) .. "', sha256='" .. shr2_sha .. "', deps={}, archive={strip=1} }\n"
local app_v1 = "return { name='app', version='1.0', summary='depends on hello', url='"
  .. file_url(app_tar) .. "', sha256='" .. app_sha .. "', deps={'hello'}, archive={strip=1} }\n"
local app_v2_nodep = "return { name='app', version='2.0', summary='no dependencies', url='"
  .. file_url(app_tar) .. "', sha256='" .. app_sha .. "', deps={}, archive={strip=1} }\n"

repo_write("upgradable/package.lua",
  "return { name='upgradable', version='1.0', summary='upgrade test', url='"
    .. file_url(upg1_tar) .. "', sha256='" .. upg1_sha .. "', deps={}, archive={strip=1} }\n")
repo_write("upgradable-v2/package.lua",
  "return { name='upgradable', version='2.0', summary='upgrade test v2', url='"
    .. file_url(upg2_tar) .. "', sha256='" .. upg2_sha .. "', deps={}, archive={strip=1} }\n")
repo_write("shared1/package.lua",
  "return { name='shared1', version='1.0', summary='shared file test', url='"
    .. file_url(shared_tar) .. "', sha256='" .. shared_sha .. "', deps={}, archive={strip=1} }\n")
repo_write("shared2/package.lua",
  "return { name='shared2', version='1.0', summary='shared file test 2', url='"
    .. file_url(shared_tar) .. "', sha256='" .. shared_sha .. "', deps={}, archive={strip=1} }\n")
repo_write("shrinking/package.lua", shr_v1)

-- The fixture index, and write_index() to rewrite it: `over` bumps entries
-- by name so a test can advertise an upgrade the way a real repository
-- would, while everything else returns to its default state.
local INDEX = {
  { name = "hello", version = "1.0", summary = "demo", origin = "constructs" },
  { name = "libz", version = "1.3.1", summary = "lib" },
  { name = "app", version = "1.0", summary = "needs hello" },
  { name = "app2", version = "1.0", summary = "needs app" },
  { name = "app3", version = "1.0", summary = "needs hello" },
  { name = "evil", version = "1.0" },
  { name = "badsha", version = "1.0" },
  { name = "upgradable", version = "2.0", summary = "upgrade test" },
  { name = "shared1", version = "1.0", summary = "shared file test" },
  { name = "shared2", version = "1.0", summary = "shared file test 2" },
  { name = "repacked", version = "1.0", summary = "in-place repack test" },
  { name = "fallback", version = "1.0", summary = "origin fallback" },
  { name = "shrinking", version = "1.0", summary = "drops files in v2" },
}

local function write_index(over)
  local entries = {}
  for _, e in ipairs(INDEX) do
    local o = over and over[e.name]
    if o then
      local c = {}
      for k, v in pairs(e) do c[k] = v end
      for k, v in pairs(o) do c[k] = v end
      entries[#entries + 1] = c
    else
      entries[#entries + 1] = e
    end
  end
  repo_write("index.lua", "return " .. require("ser").encode(entries) .. "\n")
end

write_index()

-- Runner helpers

local function env(root)
  return {
    ZETA_ROOT = root,
    ZETA_REPO = REPO,
    ZETA_LOCAL_PACKAGES = PKG,
    ZETA_STATE = path.join(root, "var/db/zeta"),
    ZETA_CACHE = path.join(root, "var/cache/zeta"),
    ZETA_TMP = path.join(root, "var/tmp/zeta"),
    NO_COLOR = "1",
  }
end

local function fresh_env()
  return env(lib.tmpdir("e2e-root"))
end

-- env(root) with overrides merged in; a `false` value unsets the variable.
local function env_over(root, over)
  local e = env(root)
  for k, v in pairs(over or {}) do
    if v == false then e[k] = nil else e[k] = v end
  end
  return e
end

local function query_db(root)
  lib.use_root(root)
  return require("db")
end

-- A second, tiny local /packages tree with no test hooks (structural -Test)
-- and a construct whose dependency is missing locally.
local OFF = lib.tmpdir("e2e-offline")
local nh_tar, nh_sha = make_payload("nohook", { ["usr/bin/nohook"] = "#!/bin/sh\necho nohook\n" })
local function off_write(rel, content)
  local full = path.join(OFF, rel)
  os.execute("mkdir -p " .. path.quote(path.dirname(full)))
  lib.write(full, content)
end
off_write("nohook/package.lua",
  "return { name='nohook', version='1.0', url='" .. file_url(nh_tar) .. "', sha256='"
    .. nh_sha .. "', deps={}, archive={strip=1} }\n")
off_write("pkgwithdep/package.lua",
  "return { name='pkgwithdep', version='1.0', url='" .. file_url(nh_tar) .. "', sha256='"
    .. nh_sha .. "', deps={'ghost'}, archive={strip=1} }\n")

-- Tests

suite:test("-Localize searches the remote index", function()
  local code, out = lib.run_zeta({ "-Localize", "hello" }, fresh_env())
  lib.assert_eq(code, 0)
  lib.assert_contains(out, "hello")
end)

suite:test("-Inspect prints a remote manifest", function()
  local code, out = lib.run_zeta({ "-Inspect", "hello" }, fresh_env())
  lib.assert_eq(code, 0, out)
  lib.assert_contains(out, 'name = "hello"')
  lib.assert_contains(out, 'version = "1.0"')
  lib.assert_contains(out, "archive = {")
end)

suite:test("-Inspect fails for an unknown construct", function()
  local code, out = lib.run_zeta({ "-Inspect", "nosuchconstruct" }, fresh_env())
  lib.assert_eq(code, 1, out)
  lib.assert_contains(out, "nosuchconstruct")
end)

suite:test("-Localize shows the repository each construct comes from", function()
  local code, out = lib.run_zeta({ "-Localize", "demo" }, fresh_env())
  lib.assert_eq(code, 0)
  lib.assert_contains(out, "REPO")
  lib.assert_contains(out, "hello")
  lib.assert_contains(out, "constructs")
end)

suite:test("-Localize derives the repository from the manifest when the index omits it", function()
  local code, out = lib.run_zeta({ "-Localize", "fallback" }, fresh_env())
  lib.assert_eq(code, 0)
  lib.assert_contains(out, "fallback")
  -- the fixture manifest has a file:// url, so the derived origin is "local"
  lib.assert_contains(out, "local")
end)

suite:test("-Provide installs from the remote repository", function()
  local e = fresh_env()
  local code, out = lib.run_zeta({ "-Provide", "hello", "--pass" }, e)
  lib.assert_eq(code, 0, out)
  lib.assert_contains(out, "provided hello-1.0")
  -- file:// payloads are not a third party repository, so the gate stays quiet
  lib.assert_not_contains(out, "third party")
  lib.assert_not_contains(out, "hunfree")
  lib.assert_true(lib.exists(path.join(e.ZETA_ROOT, "usr/bin/hello")))
  local db = query_db(e.ZETA_ROOT)
  lib.assert_true(db.is_installed("hello"))
  lib.assert_eq(db.files("hello"), { "usr/bin/hello" })
end)

suite:test("a zeta-providence payload is refused until hunfree is set", function()
  local e = fresh_env()
  local code, out = lib.run_zeta({ "-Provide", "heavyone" }, e)
  lib.assert_eq(code, 1, out)
  lib.assert_contains(out, "zeta-providence")
  lib.assert_contains(out, "hunfree")
  lib.assert_contains(out, "is hunfree")
  -- refused during resolve: nothing listed, nothing installed
  lib.assert_not_contains(out, "will provide")
  lib.assert_false(query_db(e.ZETA_ROOT).is_installed("heavyone"))
end)

suite:test("a payload from an unknown repository is refused until thirdparty is set", function()
  local e = fresh_env()
  local code, out = lib.run_zeta({ "-Provide", "stranger" }, e)
  lib.assert_eq(code, 1, out)
  lib.assert_contains(out, "third party repository")
  lib.assert_contains(out, "YOU HAVE BEEN WARNED")
  lib.assert_contains(out, "--trust-thirdparty")
  lib.assert_not_contains(out, "will provide")
  lib.assert_false(query_db(e.ZETA_ROOT).is_installed("stranger"))
end)

suite:test("hunfree lets a providence payload through without a warning", function()
  local root = lib.tmpdir("e2e-root")
  local e = env_over(root, { ZETA_HUNFREE = "true" })
  local out = select(2, lib.run_zeta({ "-Provide", "heavyone", "--pass" }, e))
  lib.assert_not_contains(out, "hunfree")
  lib.assert_not_contains(out, "Refusing")
  -- past the gate: the listing printed before the (unreachable) fetch
  lib.assert_contains(out, "will provide heavyone-1.0")
end)

suite:test("thirdparty lets an unknown repository through without a warning", function()
  local root = lib.tmpdir("e2e-root")
  local e = env_over(root, { ZETA_THIRDPARTY = "true" })
  local out = select(2, lib.run_zeta({ "-Provide", "stranger", "--pass" }, e))
  lib.assert_not_contains(out, "third party")
  lib.assert_not_contains(out, "YOU HAVE BEEN WARNED")
  lib.assert_contains(out, "will provide stranger-1.0")
end)

suite:test("-Provide prints a phase timings receipt", function()
  local e = fresh_env()
  local code, out = lib.run_zeta({ "-Provide", "hello", "--pass" }, e)
  lib.assert_eq(code, 0, out)
  local line = out:match("timings: [^\n]+")
  lib.assert_true(line ~= nil, "expected a timings line in output:\n" .. out)
  -- All five phases in pipeline order, each with a duration.
  lib.assert_true(
    line:match("^timings: resolve %d+%.%d+s | fetch %d+%.%d+s | "
      .. "verify %d+%.%d+s | extract %d+%.%d+s | commit %d+%.%d+s %(count %d+%.%d+s, pool %d+%.%d+s%)$")
      ~= nil,
    "unexpected timings format: " .. line)
end)

suite:test("-Provide on an installed construct warns", function()
  local e = fresh_env()
  lib.run_zeta({ "-Provide", "hello", "--pass" }, e)
  local code, out = lib.run_zeta({ "-Provide", "hello", "--pass" }, e)
  lib.assert_eq(code, 0)
  lib.assert_contains(out, "has already been provided")
end)

suite:test("dependency resolution pulls and orders constructs", function()
  local e = fresh_env()
  local code, out = lib.run_zeta({ "-Provide", "app", "--pass" }, e)
  lib.assert_eq(code, 0, out)
  -- even a single target gets the block header
  lib.assert_contains(out, "󰏗 - app-1.0")
  lib.assert_contains(out, "will provide hello-1.0")
  lib.assert_contains(out, "will provide app-1.0")
  local db = query_db(e.ZETA_ROOT)
  lib.assert_true(db.is_installed("hello"))
  lib.assert_true(db.is_installed("app"))
  lib.assert_true(lib.exists(path.join(e.ZETA_ROOT, "usr/bin/app")))
end)

suite:test("-Provide asks once for several targets", function()
  local e = fresh_env()
  local code, out = lib.run_zeta({ "-Provide", "app", "hello" }, e, "y\n")
  lib.assert_eq(code, 0, out)
  local prompts = 0
  for _ in out:gmatch("Proceed%?") do prompts = prompts + 1 end
  lib.assert_eq(prompts, 1, "expected one confirmation for the whole batch:\n" .. out)
  -- one run, one closing receipt
  local receipts = 0
  for _ in out:gmatch("timings:") do receipts = receipts + 1 end
  lib.assert_eq(receipts, 1, "expected a single timings receipt:\n" .. out)
  local db = query_db(e.ZETA_ROOT)
  lib.assert_true(db.is_installed("app"))
  lib.assert_true(db.is_installed("hello"))
end)

suite:test("a refused batch prompt installs nothing", function()
  local e = fresh_env()
  -- --no-quote so log.abort prints its message instead of a random quote
  local code, out = lib.run_zeta({ "-Provide", "app", "hello", "--no-quote" }, e, "n\n")
  lib.assert_eq(code, 0, out)
  local prompts = 0
  for _ in out:gmatch("Proceed%?") do prompts = prompts + 1 end
  lib.assert_eq(prompts, 1, "expected one confirmation for the whole batch:\n" .. out)
  lib.assert_contains(out, "aborted by user")
  local db = query_db(e.ZETA_ROOT)
  lib.assert_false(db.is_installed("app"))
  lib.assert_false(db.is_installed("hello"))
end)

suite:test("a target that does not resolve aborts the whole batch", function()
  local e = fresh_env()
  local code, out = lib.run_zeta({ "-Provide", "hello", "no-such-construct" }, e, "y\n")
  lib.assert_eq(code, 1, out)
  lib.assert_contains(out, "cannot resolve dependent")
  -- nothing was confirmed, so nothing was installed
  lib.assert_false(query_db(e.ZETA_ROOT).is_installed("hello"))
end)

suite:test("a shared dependency is listed once and marked", function()
  local e = fresh_env()
  -- app needs hello, app2 needs app: hello and app appear under both targets
  local code, out = lib.run_zeta({ "-Provide", "app", "app2" }, e, "y\n")
  lib.assert_eq(code, 0, out)
  lib.assert_contains(out, "󰏗 - app-1.0")
  lib.assert_contains(out, "󰏗 - app2-1.0")
  lib.assert_contains(out, "will provide hello-1.0 (shared)")
  lib.assert_contains(out, "will provide app-1.0 (shared)")
  -- blocks are separated by a blank line
  lib.assert_true(out:find("will provide app-1.0\n\n", 1, true) ~= nil,
    "expected a blank line between the target blocks:\n" .. out)
  -- three unique constructs across two targets, no target count in the prompt
  lib.assert_contains(out, "Provide 3 construct(s)?")
  lib.assert_not_contains(out, "for 2 targets")
  local db = query_db(e.ZETA_ROOT)
  lib.assert_true(db.is_installed("app2"))
  lib.assert_true(lib.exists(path.join(e.ZETA_ROOT, "usr/bin/app2")))
end)

suite:test("dependents are tracked separately from constructs", function()
  local e = fresh_env()
  lib.run_zeta({ "-Provide", "app", "--pass" }, e)
  local db = query_db(e.ZETA_ROOT)
  lib.assert_eq(db.kind("app"), "construct")
  lib.assert_eq(db.kind("hello"), "dependent")
  lib.assert_eq(db.list_constructs(), { "app" })
  lib.assert_eq(db.list_dependents(), { "hello" })
end)

suite:test("a construct still required by another construct is protected", function()
  local e = fresh_env()
  lib.run_zeta({ "-Provide", "app", "--pass" }, e)
  lib.run_zeta({ "-Provide", "app2", "--pass" }, e) -- app2 depends on app
  local code, out = lib.run_zeta({ "-Delete", "app", "--pass" }, e)
  lib.assert_eq(code, 1)
  lib.assert_contains(out, "still required by")
  lib.assert_contains(out, "app2")
  lib.assert_true(lib.exists(path.join(e.ZETA_ROOT, "usr/bin/app")))
  local code2, out2 = lib.run_zeta({ "-Delete", "app", "--pass", "--force" }, e)
  lib.assert_eq(code2, 0, out2)
  lib.assert_false(lib.exists(path.join(e.ZETA_ROOT, "usr/bin/app")))
end)

suite:test("a dependent still required is protected like a construct", function()
  local e = fresh_env()
  lib.run_zeta({ "-Provide", "app", "--pass" }, e)
  local code, out = lib.run_zeta({ "-Delete", "hello", "--pass" }, e)
  lib.assert_eq(code, 1)
  lib.assert_contains(out, "still required by")
  lib.assert_contains(out, "app")
  lib.assert_true(lib.exists(path.join(e.ZETA_ROOT, "usr/bin/hello")))
end)

suite:test("a dependent of several constructs names all of them", function()
  local e = fresh_env()
  lib.run_zeta({ "-Provide", "app", "--pass" }, e)
  lib.run_zeta({ "-Provide", "app3", "--pass" }, e) -- both depend on hello
  local code, out = lib.run_zeta({ "-Delete", "hello", "--pass" }, e)
  lib.assert_eq(code, 1)
  lib.assert_contains(out, "app, app3")
  lib.assert_true(lib.exists(path.join(e.ZETA_ROOT, "usr/bin/hello")))
end)

suite:test("--force overrides the guard but still confirms", function()
  local e = fresh_env()
  lib.run_zeta({ "-Provide", "app", "--pass" }, e)
  -- --force bypasses the reverse-dependency guard, but the plan must
  -- still be confirmed: empty Enter cancels and nothing is deleted.
  -- --no-quote so log.abort prints its message instead of a random quote.
  local code, out = lib.run_zeta({ "-Delete", "hello", "--force", "--no-quote" }, e, "\n")
  lib.assert_eq(code, 0)
  lib.assert_contains(out, "will delete hello-1.0")
  lib.assert_contains(out, "breaks: app")
  lib.assert_contains(out, "aborted by user")
  lib.assert_true(lib.exists(path.join(e.ZETA_ROOT, "usr/bin/hello")))
  -- an explicit yes proceeds.
  local code2, out2 = lib.run_zeta({ "-Delete", "hello", "--force", "--no-quote" }, e, "y\n")
  lib.assert_eq(code2, 0, out2)
  lib.assert_false(lib.exists(path.join(e.ZETA_ROOT, "usr/bin/hello")))
end)

suite:test("a cascade plan still confirms before deletion", function()
  local e = fresh_env()
  lib.run_zeta({ "-Provide", "app", "--pass" }, e)
  -- empty Enter cancels (default NO): the whole cascade survives.
  -- --no-quote so log.abort prints its message instead of a random quote.
  local code, out = lib.run_zeta({ "-Delete", "app", "--no-quote" }, e, "\n")
  lib.assert_eq(code, 0, out)
  lib.assert_contains(out, "Delete 2 constructs")
  lib.assert_contains(out, "aborted by user")
  lib.assert_true(lib.exists(path.join(e.ZETA_ROOT, "usr/bin/app")))
  lib.assert_true(lib.exists(path.join(e.ZETA_ROOT, "usr/bin/hello")))
  -- explicit yes deletes the target and the orphaned dependent
  local code2, out2 = lib.run_zeta({ "-Delete", "app", "--no-quote" }, e, "y\n")
  lib.assert_eq(code2, 0, out2)
  lib.assert_contains(out2, "deleted app")
  lib.assert_contains(out2, "deleted hello")
  lib.assert_false(lib.exists(path.join(e.ZETA_ROOT, "usr/bin/app")))
  lib.assert_false(lib.exists(path.join(e.ZETA_ROOT, "usr/bin/hello")))
end)

suite:test("-Delete shows the file plan before confirming", function()
  local e = fresh_env()
  lib.run_zeta({ "-Provide", "hello", "--pass" }, e)
  -- --no-quote so log.abort prints its message instead of a random quote.
  local code, out = lib.run_zeta({ "-Delete", "hello", "--no-quote" }, e, "n\n")
  lib.assert_eq(code, 0)
  lib.assert_contains(out, "will delete hello-1.0")
  lib.assert_contains(out, "usr/bin/hello")
  lib.assert_contains(out, "Delete 1 construct")
  lib.assert_contains(out, "aborted by user")
  lib.assert_true(lib.exists(path.join(e.ZETA_ROOT, "usr/bin/hello")))
end)

suite:test("deleting a construct cascades into orphaned dependents", function()
  local e = fresh_env()
  lib.run_zeta({ "-Provide", "app", "--pass" }, e)
  local code, out = lib.run_zeta({ "-Delete", "app", "--pass" }, e)
  lib.assert_eq(code, 0, out)
  lib.assert_contains(out, "deleted app")
  lib.assert_contains(out, "deleted hello")
  lib.assert_false(lib.exists(path.join(e.ZETA_ROOT, "usr/bin/app")))
  lib.assert_false(lib.exists(path.join(e.ZETA_ROOT, "usr/bin/hello")))
end)

suite:test("deleting keeps dependents shared with installed constructs", function()
  local e = fresh_env()
  lib.run_zeta({ "-Provide", "app", "--pass" }, e)
  lib.run_zeta({ "-Provide", "app3", "--pass" }, e) -- both depend on hello
  local code, out = lib.run_zeta({ "-Delete", "app", "--pass" }, e)
  lib.assert_eq(code, 0, out)
  lib.assert_contains(out, "keep hello (still required by app3)")
  lib.assert_true(lib.exists(path.join(e.ZETA_ROOT, "usr/bin/hello")))
  lib.assert_false(lib.exists(path.join(e.ZETA_ROOT, "usr/bin/app")))
  lib.run_zeta({ "-Delete", "app3", "--pass" }, e)
  lib.assert_false(lib.exists(path.join(e.ZETA_ROOT, "usr/bin/hello")))
end)

suite:test("-Delete refuses to remove base", function()
  local e = fresh_env()
  local code, out = lib.run_zeta({ "-Delete", "base", "--pass" }, e)
  lib.assert_eq(code, 1)
  lib.assert_contains(out, "You can't just remove the base, that's literally just the base")
end)

suite:test("-Provide installs multiple constructs", function()
  local e = fresh_env()
  local code, out = lib.run_zeta({ "-Provide", "hello", "libz", "--pass" }, e)
  lib.assert_eq(code, 0, out)
  lib.assert_true(lib.exists(path.join(e.ZETA_ROOT, "usr/bin/hello")))
  lib.assert_true(lib.exists(path.join(e.ZETA_ROOT, "usr/lib/libz.so")))
  local db = query_db(e.ZETA_ROOT)
  lib.assert_eq(db.kind("hello"), "construct") -- explicit targets stay constructs
  lib.assert_eq(db.kind("libz"), "construct")
end)

suite:test("-Delete deletes multiple constructs", function()
  local e = fresh_env()
  lib.run_zeta({ "-Provide", "hello", "libz", "--pass" }, e)
  local code, out = lib.run_zeta({ "-Delete", "hello", "libz", "--pass" }, e)
  lib.assert_eq(code, 0, out)
  lib.assert_false(lib.exists(path.join(e.ZETA_ROOT, "usr/bin/hello")))
  lib.assert_false(lib.exists(path.join(e.ZETA_ROOT, "usr/lib/libz.so")))
  local db = query_db(e.ZETA_ROOT)
  lib.assert_false(db.is_installed("hello"))
  lib.assert_false(db.is_installed("libz"))
end)

suite:test("-Delete validates all names before deleting anything", function()
  local e = fresh_env()
  lib.run_zeta({ "-Provide", "hello", "--pass" }, e)
  local code, out = lib.run_zeta({ "-Delete", "hello", "ghost", "--pass" }, e)
  lib.assert_eq(code, 1)
  lib.assert_contains(out, "ghost has not been provided")
  lib.assert_true(lib.exists(path.join(e.ZETA_ROOT, "usr/bin/hello")))
end)

suite:test("-List all prints every section", function()
  local e = fresh_env()
  lib.run_zeta({ "-Provide", "app", "--pass" }, e)
  local code, out = lib.run_zeta({ "-List", "all" }, e)
  lib.assert_eq(code, 0)
  lib.assert_contains(out, "CONSTRUCTS (1)")
  lib.assert_contains(out, "DEPENDENTS (1)")
  lib.assert_contains(out, "app")
  lib.assert_contains(out, "hello")
end)

suite:test("-List <registry> prints only that section", function()
  local e = fresh_env()
  lib.run_zeta({ "-Provide", "app", "--pass" }, e)

  local code, out = lib.run_zeta({ "-List", "constructs" }, e)
  lib.assert_eq(code, 0, out)
  lib.assert_contains(out, "CONSTRUCTS (1)")
  lib.assert_not_contains(out, "DEPENDENTS (")
  lib.assert_not_contains(out, "ISOLATED")

  code, out = lib.run_zeta({ "-List", "dependents" }, e)
  lib.assert_eq(code, 0, out)
  lib.assert_contains(out, "DEPENDENTS (1)")
  lib.assert_not_contains(out, "CONSTRUCTS")

  -- an empty registry still answers with its header
  code, out = lib.run_zeta({ "-List", "isolated" }, e)
  lib.assert_eq(code, 0, out)
  lib.assert_contains(out, "ISOLATED (0)")
end)

suite:test("-List without a registry or with a bad one fails cleanly", function()
  local e = fresh_env()
  local code, out = lib.run_zeta({ "-List" }, e)
  lib.assert_eq(code, 1)
  lib.assert_contains(out, "specify a registry")
  lib.assert_contains(out, "zeta -Help")

  code, out = lib.run_zeta({ "-List", "bogus" }, e)
  lib.assert_eq(code, 1)
  lib.assert_contains(out, "part of your delusion")
end)

suite:test("-LocalProvide installs a binary construct with symlinks", function()
  local e = fresh_env()
  local code, out = lib.run_zeta({ "-LocalProvide", "libz", "--pass" }, e)
  lib.assert_eq(code, 0, out)
  lib.assert_true(lib.is_symlink(path.join(e.ZETA_ROOT, "usr/lib/libz.so")))
  lib.assert_true(lib.is_symlink(path.join(e.ZETA_ROOT, "usr/lib/libz.so.1")))
  lib.assert_true(lib.exists(path.join(e.ZETA_ROOT, "usr/lib/libz.so.1.3.1")))
end)

suite:test("-LocalProvide builds from source", function()
  local e = fresh_env()
  local code, out = lib.run_zeta({ "-LocalProvide", "libffi", "--pass" }, e)
  lib.assert_eq(code, 0, out)
  lib.assert_true(lib.exists(path.join(e.ZETA_ROOT, "usr/lib/libffi.so")))
  lib.assert_true(lib.exists(path.join(e.ZETA_ROOT, "usr/include/ffi/ffi.h")))
end)

suite:test("-ReProvide reinstalls an installed construct", function()
  local e = fresh_env()
  lib.run_zeta({ "-Provide", "hello", "--pass" }, e)
  local code, out = lib.run_zeta({ "-ReProvide", "hello", "--pass" }, e)
  lib.assert_eq(code, 0, out)
  lib.assert_true(lib.exists(path.join(e.ZETA_ROOT, "usr/bin/hello")))
end)

suite:test("-Solve reinstalls a construct's dependencies, leaving the construct intact", function()
  local e = fresh_env()
  lib.run_zeta({ "-Provide", "app", "--pass" }, e)   -- app depends on hello
  lib.assert_true(lib.exists(path.join(e.ZETA_ROOT, "usr/bin/app")))
  lib.assert_true(lib.exists(path.join(e.ZETA_ROOT, "usr/bin/hello")))

  -- Simulate a damaged dependency, then repair it without touching app.
  os.remove(path.join(e.ZETA_ROOT, "usr/bin/hello"))

  local code, out = lib.run_zeta({ "-Solve", "app", "--pass" }, e)
  lib.assert_eq(code, 0, out)
  lib.assert_contains(out, "will reprovide hello")
  lib.assert_not_contains(out, "will reprovide app", "the target must not be reinstalled")
  lib.assert_true(lib.exists(path.join(e.ZETA_ROOT, "usr/bin/hello")), "hello restored")
end)

suite:test("-Solve reinstalls only the target's direct dependencies", function()
  local e = fresh_env()
  lib.run_zeta({ "-Provide", "app2", "--pass" }, e)   -- app2 -> app -> hello
  lib.assert_true(lib.exists(path.join(e.ZETA_ROOT, "usr/bin/app2")))
  lib.assert_true(lib.exists(path.join(e.ZETA_ROOT, "usr/bin/app")))
  lib.assert_true(lib.exists(path.join(e.ZETA_ROOT, "usr/bin/hello")))

  os.remove(path.join(e.ZETA_ROOT, "usr/bin/app"))

  local code, out = lib.run_zeta({ "-Solve", "app2", "--pass" }, e)
  lib.assert_eq(code, 0, out)
  lib.assert_contains(out, "will reprovide app-1.0")
  lib.assert_not_contains(out, "will reprovide hello-1.0", "transitive deps must be left alone")
  lib.assert_not_contains(out, "will reprovide app2-1.0", "the target must not be reinstalled")
  lib.assert_true(lib.exists(path.join(e.ZETA_ROOT, "usr/bin/app")), "direct dep restored")
end)

suite:test("-Solve --isolate rebuilds the reserved store", function()
  local e = fresh_env()
  lib.run_zeta({ "-Provide", "app", "--pass", "--isolate" }, e)
  local store = path.join(e.ZETA_ROOT, "zeta/reserve/app-1.0")
  lib.assert_true(lib.exists(path.join(store, "usr/bin/hello")), "dep lives in the store")

  os.remove(path.join(store, "usr/bin/hello"))

  local code, out = lib.run_zeta({ "-Solve", "app", "--pass", "--isolate" }, e)
  lib.assert_eq(code, 0, out)
  lib.assert_contains(out, "isolated at")
  lib.assert_true(lib.exists(path.join(store, "usr/bin/hello")), "store dependency restored")
end)

suite:test("-Solve refuses a construct that is not installed", function()
  local code, out = lib.run_zeta({ "-Solve", "ghost", "--pass" }, fresh_env())
  lib.assert_eq(code, 1)
  lib.assert_contains(out, "has not been provided")
end)

suite:test("-Solve points at --isolate for an isolated-only construct", function()
  local e = fresh_env()
  lib.run_zeta({ "-Provide", "hello", "--pass", "--isolate" }, e)
  local code, out = lib.run_zeta({ "-Solve", "hello", "--pass" }, e)
  lib.assert_eq(code, 1)
  lib.assert_contains(out, "is provided as isolated")
end)

suite:test("-List reports installed constructs", function()
  local e = fresh_env()
  lib.run_zeta({ "-Provide", "hello", "--pass" }, e)
  lib.run_zeta({ "-LocalProvide", "libz", "--pass" }, e)
  local code, out = lib.run_zeta({ "-List", "all" }, e)
  lib.assert_eq(code, 0)
  lib.assert_contains(out, "hello")
  lib.assert_contains(out, "libz")
end)

suite:test("-Delete of a nonexistent construct fails", function()
  local code, out = lib.run_zeta({ "-Delete", "ghost", "--pass" }, fresh_env())
  lib.assert_eq(code, 1)
  lib.assert_contains(out, "has not been provided")
end)

suite:test("checksum mismatch aborts the install", function()
  local code, out = lib.run_zeta({ "-Provide", "badsha", "--pass" }, fresh_env())
  lib.assert_eq(code, 1)
  lib.assert_contains(out, "sha256 mismatch")
end)

suite:test("a repackaged construct (same name/version, new sha) refreshes the cached payload", function()
  local e = fresh_env()
  local code, out = lib.run_zeta({ "-Provide", "repacked", "--pass" }, e)
  lib.assert_eq(code, 0, out)
  lib.assert_true(lib.exists(path.join(e.ZETA_ROOT, "usr/bin/repacked")))

  -- Rebuild the payload in place: same URL, new contents (new sha256), like a
  -- construct repack. The v1 payload must not be reused from the cache.
  local _, new_sha = make_payload("repacked", { ["usr/bin/repacked"] = "#!/bin/sh\necho v2\n" })
  lib.assert_true(new_sha ~= rep_sha)
  repo_write("repacked/package.lua",
    "return { name='repacked', version='1.0', url='" .. file_url(rep_tar) .. "', sha256='"
      .. new_sha .. "', deps={}, archive={strip=1} }\n")

  local code2, out2 = lib.run_zeta({ "-ReProvide", "repacked", "--pass" }, e)
  lib.assert_eq(code2, 0, out2)
  lib.assert_eq(lib.read(path.join(e.ZETA_ROOT, "usr/bin/repacked")), "#!/bin/sh\necho v2\n")
end)

suite:test("init-system paths are installed normally", function()
  local e = fresh_env()
  local code, out = lib.run_zeta({ "-Provide", "evil", "--pass" }, e)
  lib.assert_eq(code, 0, out)
  lib.assert_true(lib.exists(path.join(e.ZETA_ROOT, "etc/init.d/evil")))
end)

suite:test("-Delete unlinks exactly the owned files", function()
  local e = fresh_env()
  lib.run_zeta({ "-Provide", "hello", "--pass" }, e)
  lib.run_zeta({ "-Delete", "hello", "--pass" }, e)
  lib.assert_false(lib.exists(path.join(e.ZETA_ROOT, "usr/bin/hello")))
  local db = query_db(e.ZETA_ROOT)
  lib.assert_false(db.is_installed("hello"))
end)

-- Offline discovery + -Test

suite:test("-LocalProvide works offline via script_dir discovery", function()
  -- No ZETA_LOCAL_PACKAGES and no network: the binary must find the real
  -- sample /packages tree next to zeta.lua.
  local root = lib.tmpdir("e2e-root")
  local e = env_over(root, { ZETA_LOCAL_PACKAGES = false })
  local code, out = lib.run_zeta({ "-LocalProvide", "hello", "--pass" }, e)
  lib.assert_eq(code, 0, out)
  lib.assert_contains(out, "provided hello-1.0")
  lib.assert_not_contains(out, "falling back to remote")
  lib.assert_true(lib.exists(path.join(root, "usr/bin/hello")))
end)

suite:test("-Test hello passes offline and installs nothing", function()
  local e = fresh_env()
  local code, out = lib.run_zeta({ "-Test", "hello" }, e)
  lib.assert_eq(code, 0, out)
  lib.assert_contains(out, "test passed for hello-1.0")
  lib.assert_true(lib.exists(path.join(e.ZETA_ROOT, "var/tmp/zeta")))
  lib.assert_false(lib.exists(path.join(e.ZETA_ROOT, "usr/bin/hello")))
  lib.assert_false(lib.exists(path.join(e.ZETA_ROOT, "var/db/zeta/hello")))
end)

suite:test("-Test runs the construct test hook (libz symlinks)", function()
  local e = fresh_env()
  local code, out = lib.run_zeta({ "-Test", "libz" }, e)
  lib.assert_eq(code, 0, out)
  lib.assert_contains(out, "test passed for libz-1.3.1")
end)

suite:test("-Test is structural without a test hook", function()
  local root = lib.tmpdir("e2e-root")
  local e = env_over(root, { ZETA_LOCAL_PACKAGES = OFF })
  local code, out = lib.run_zeta({ "-Test", "nohook" }, e)
  lib.assert_eq(code, 0, out)
  lib.assert_contains(out, "test passed for nohook-1.0")
end)

suite:test("-Test of a missing construct fails offline", function()
  local e = fresh_env()
  local code, out = lib.run_zeta({ "-Test", "ghost" }, e)
  lib.assert_eq(code, 1)
  lib.assert_contains(out, "offline test")
  lib.assert_contains(out, "not found in local tree")
  lib.assert_not_contains(out, "https://")
end)

suite:test("-Test refuses a remote-url construct (strictly offline)", function()
  local e = fresh_env()
  local code, out = lib.run_zeta({ "-Test", "glib" }, e)
  lib.assert_eq(code, 1)
  lib.assert_contains(out, "offline test refused")
  lib.assert_contains(out, "remote url")
end)

suite:test("-Test fails when a dependency is missing locally", function()
  local root = lib.tmpdir("e2e-root")
  local e = env_over(root, { ZETA_LOCAL_PACKAGES = OFF })
  local code, out = lib.run_zeta({ "-Test", "pkgwithdep" }, e)
  lib.assert_eq(code, 1)
  lib.assert_contains(out, "ghost")
  lib.assert_contains(out, "not found in local tree")
end)

-- -Transcend tests

suite:test("-Transcend upgrades constructs to newer versions", function()
  local e = fresh_env()
  lib.run_zeta({ "-Provide", "upgradable", "--pass" }, e)
  local db = query_db(e.ZETA_ROOT)
  lib.assert_eq(db.get("upgradable").version, "1.0")
  repo_write("upgradable/package.lua",
    "return { name='upgradable', version='2.0', summary='upgrade test v2', url='"
      .. file_url(upg2_tar) .. "', sha256='" .. upg2_sha .. "', deps={}, archive={strip=1} }\n")
  local code, out = lib.run_zeta({ "-Transcend", "--pass" }, e)
  lib.assert_eq(code, 0, out)
  lib.assert_contains(out, "will transcend upgradable 1.0 to 2.0")
  local db2 = query_db(e.ZETA_ROOT)
  lib.assert_eq(db2.get("upgradable").version, "2.0")
  lib.assert_true(lib.exists(path.join(e.ZETA_ROOT, "usr/bin/upgradable")))
end)

suite:test("-Transcend announces the new dependents an upgrade pulls in", function()
  local e = fresh_env()
  -- Install v1.0, which declares no dependency at all (the repo may still
  -- serve whatever the previous test left behind, so pin v1 first)
  repo_write("upgradable/package.lua", upg_v1)
  lib.run_zeta({ "-Provide", "upgradable", "--pass" }, e)
  -- v2.0 demands hello, nothing on this system has ever seen it
  repo_write("upgradable/package.lua",
    "return { name='upgradable', version='2.0', summary='upgrade test v2', url='"
      .. file_url(upg2_tar) .. "', sha256='" .. upg2_sha .. "', deps={'hello'}, archive={strip=1} }\n")
  local code, out = lib.run_zeta({ "-Transcend", "--pass" }, e)
  lib.assert_eq(code, 0, out)
  -- one transcend line, then the heads-up naming the construct and its list
  lib.assert_contains(out, "will transcend upgradable 1.0 to 2.0")
  lib.assert_contains(out, "there are new dependents to the upgradable construct.")
  lib.assert_contains(out, "new dependents : hello")
  lib.assert_not_contains(out, "(new dependency)", "fresh deps are announced by the heads-up now")
  -- the count only covers the constructs actually transcended
  local db = query_db(e.ZETA_ROOT)
  lib.assert_eq(db.get("upgradable").version, "2.0")
  lib.assert_eq(db.kind("hello"), "dependent")
  lib.assert_true(lib.exists(path.join(e.ZETA_ROOT, "usr/bin/hello")))
end)

suite:test("-Transcend reports up-to-date when nothing to upgrade", function()
  local e = fresh_env()
  lib.run_zeta({ "-Provide", "upgradable", "--pass" }, e)
  -- Upgrade to v2.0 via a second provide (repo has v2.0)
  repo_write("upgradable/package.lua",
    "return { name='upgradable', version='2.0', summary='upgrade test v2', url='"
      .. file_url(upg2_tar) .. "', sha256='" .. upg2_sha .. "', deps={}, archive={strip=1} }\n")
  lib.run_zeta({ "-ReProvide", "upgradable", "--pass" }, e)
  local code, out = lib.run_zeta({ "-Transcend", "--pass" }, e)
  lib.assert_eq(code, 0, out)
  lib.assert_contains(out, "all constructs are up to date")
end)

suite:test("-Transcend with no constructs installed does nothing", function()
  local e = fresh_env()
  local code, out = lib.run_zeta({ "-Transcend", "--pass" }, e)
  lib.assert_eq(code, 0, out)
  lib.assert_contains(out, "no constructs provided")
end)

-- What transcending has to do beyond a version bump: carry the new
-- manifest's dependencies along, and stop shipping what it dropped.

suite:test("-Transcend provides dependencies the new manifest adds", function()
  repo_write("upgradable/package.lua", upg_v1)
  write_index()
  local e = fresh_env()
  local code, out = lib.run_zeta({ "-Provide", "upgradable", "--pass" }, e)
  lib.assert_eq(code, 0, out)
  local db1 = query_db(e.ZETA_ROOT)
  lib.assert_eq(db1.get("upgradable").version, "1.0")
  lib.assert_false(db1.is_installed("app"))

  -- v2 declares a dependency v1 never had, and app itself pulls in hello, so
  -- the whole new closure has to arrive with the upgrade.
  repo_write("upgradable/package.lua", upg_v2_app)

  local code2, out2 = lib.run_zeta({ "-Transcend", "--pass" }, e)
  lib.assert_eq(code2, 0, out2)
  lib.assert_contains(out2, "will transcend upgradable 1.0 to 2.0")
  lib.assert_contains(out2, "there are new dependents to the upgradable construct.")
  lib.assert_contains(out2, "new dependents : hello, app")
  lib.assert_contains(out2, "provided 2 new dependents")

  local db2 = query_db(e.ZETA_ROOT)
  lib.assert_eq(db2.get("upgradable").version, "2.0")
  lib.assert_eq(db2.get("upgradable").deps, { "app" })
  lib.assert_eq(db2.kind("app"), "dependent")
  lib.assert_eq(db2.kind("hello"), "dependent")
  lib.assert_true(lib.exists(path.join(e.ZETA_ROOT, "usr/bin/app")))
  lib.assert_true(lib.exists(path.join(e.ZETA_ROOT, "usr/bin/hello")))
  -- Wired as dependents, so -Delete still sees who requires what.
  lib.assert_eq(db2.reverse_dependents("app"), { "upgradable" })
  lib.assert_eq(db2.reverse_dependents("hello"), { "app" })
end)

suite:test("-Transcend removes files the new version no longer ships", function()
  repo_write("shrinking/package.lua", shr_v1)
  write_index()
  local e = fresh_env()
  local code, out = lib.run_zeta({ "-Provide", "shrinking", "shared1", "shared2", "--pass" }, e)
  lib.assert_eq(code, 0, out)
  lib.assert_true(lib.exists(path.join(e.ZETA_ROOT, "usr/bin/oldcmd")))

  -- v2 drops oldcmd (only shrinking ever owned it) and shared.so (shared1
  -- and shared2 still claim it).
  repo_write("shrinking/package.lua", shr_v2)
  write_index({ shrinking = { version = "2.0" } })

  local code2, out2 = lib.run_zeta({ "-Transcend", "--pass" }, e)
  lib.assert_eq(code2, 0, out2)
  lib.assert_contains(out2, "will transcend shrinking 1.0 to 2.0")
  lib.assert_contains(out2, "removed 1 obsolete file")

  lib.assert_false(lib.exists(path.join(e.ZETA_ROOT, "usr/bin/oldcmd")),
    "a command the new version dropped must not survive the upgrade")
  lib.assert_true(lib.exists(path.join(e.ZETA_ROOT, "usr/bin/shrinking")))
  lib.assert_true(lib.exists(path.join(e.ZETA_ROOT, "usr/lib/shared.so")),
    "a file other constructs still own must survive")

  local db2 = query_db(e.ZETA_ROOT)
  local files = {}
  for _, f in ipairs(db2.files("shrinking")) do files[f] = true end
  lib.assert_false(files["usr/bin/oldcmd"])
  lib.assert_false(files["usr/lib/shared.so"])
  lib.assert_true(files["usr/bin/shrinking"])
end)

suite:test("-ReProvide removes files the new version no longer ships", function()
  repo_write("shrinking/package.lua", shr_v1)
  write_index()
  local e = fresh_env()
  local code, out = lib.run_zeta({ "-Provide", "shrinking", "--pass" }, e)
  lib.assert_eq(code, 0, out)
  lib.assert_true(lib.exists(path.join(e.ZETA_ROOT, "usr/bin/oldcmd")))

  -- Nothing else claims either dropped path here, so both go.
  repo_write("shrinking/package.lua", shr_v2)
  local code2, out2 = lib.run_zeta({ "-ReProvide", "shrinking", "--pass" }, e)
  lib.assert_eq(code2, 0, out2)
  lib.assert_contains(out2, "removed 2 obsolete file")
  lib.assert_false(lib.exists(path.join(e.ZETA_ROOT, "usr/bin/oldcmd")))
  lib.assert_false(lib.exists(path.join(e.ZETA_ROOT, "usr/lib/shared.so")))
  lib.assert_eq(lib.read(path.join(e.ZETA_ROOT, "usr/bin/shrinking")),
    "#!/bin/sh\necho shrink v2\n")
end)

suite:test("-Transcend clears the back-reference of a dropped dependency", function()
  repo_write("app/package.lua", app_v1)
  write_index()
  local e = fresh_env()
  local code, out = lib.run_zeta({ "-Provide", "app", "--pass" }, e)
  lib.assert_eq(code, 0, out)
  local db1 = query_db(e.ZETA_ROOT)
  lib.assert_eq(db1.reverse_dependents("hello"), { "app" })

  -- v2 ships the same payload but drops the dependency entirely.
  repo_write("app/package.lua", app_v2_nodep)
  write_index({ app = { version = "2.0" } })

  local code2, out2 = lib.run_zeta({ "-Transcend", "--pass" }, e)
  lib.assert_eq(code2, 0, out2)
  lib.assert_contains(out2, "will transcend app 1.0 to 2.0")

  local db2 = query_db(e.ZETA_ROOT)
  lib.assert_eq(db2.get("app").version, "2.0")
  lib.assert_eq(db2.kind("app"), "construct", "an upgrade must not change the registry")
  lib.assert_eq(db2.get("app").deps, {})
  lib.assert_true(db2.is_installed("hello"), "a dropped dependency stays installed")
  lib.assert_eq(db2.reverse_dependents("hello"), {},
    "the dropped dependent left a stale back-reference")
end)

-- Multi-ownership tests

suite:test("two constructs can own the same file without conflict", function()
  local e = fresh_env()
  local code, out = lib.run_zeta({ "-Provide", "shared1", "shared2", "--pass" }, e)
  lib.assert_eq(code, 0, out)
  lib.assert_true(lib.exists(path.join(e.ZETA_ROOT, "usr/lib/shared.so")))
  local db = query_db(e.ZETA_ROOT)
  lib.assert_true(db.is_installed("shared1"))
  lib.assert_true(db.is_installed("shared2"))
end)

suite:test("deleting one owner of a shared file keeps the file", function()
  local e = fresh_env()
  lib.run_zeta({ "-Provide", "shared1", "shared2", "--pass" }, e)
  local code, out = lib.run_zeta({ "-Delete", "shared1", "--pass" }, e)
  lib.assert_eq(code, 0, out)
  -- File should still exist because shared2 owns it
  lib.assert_true(lib.exists(path.join(e.ZETA_ROOT, "usr/lib/shared.so")))
  local db = query_db(e.ZETA_ROOT)
  lib.assert_false(db.is_installed("shared1"))
  lib.assert_true(db.is_installed("shared2"))
end)

suite:test("deleting the last owner of a shared file deletes it", function()
  local e = fresh_env()
  lib.run_zeta({ "-Provide", "shared1", "shared2", "--pass" }, e)
  lib.run_zeta({ "-Delete", "shared1", "--pass" }, e)
  lib.run_zeta({ "-Delete", "shared2", "--pass" }, e)
  lib.assert_false(lib.exists(path.join(e.ZETA_ROOT, "usr/lib/shared.so")))
  local db = query_db(e.ZETA_ROOT)
  lib.assert_false(db.is_installed("shared1"))
  lib.assert_false(db.is_installed("shared2"))
end)

suite:test("shared file is skipped with detail log during deletion", function()
  local e = fresh_env()
  lib.run_zeta({ "-Provide", "shared1", "shared2", "--pass" }, e)
  local code, out = lib.run_zeta({ "-Delete", "shared1", "--pass" }, e)
  lib.assert_eq(code, 0, out)
  lib.assert_contains(out, "skipping")
  lib.assert_contains(out, "shared with")
end)

return suite
