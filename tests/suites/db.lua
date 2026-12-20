-- db.lua suite -- the installed-construct database: metadata round-trip, file
-- lists, the constructs/dependents registries, dependents back-references,
-- legacy migration, and deletion.

local lib = require("lib")
local db = require("db")
local path = require("path")
local suite = lib.new_suite("db")

local function fresh()
  local root = lib.tmpdir("db")
  lib.use_root(root)
  return root
end

local function meta(name, over)
  local m = {
    name = name, version = "1.0", summary = "sum", url = "file:///x/" .. name .. ".tgz",
    sha256 = string.rep("a", 64), prefix = "/usr", deps = { { name = "libz" } },
    source = "local", installed_at = 1234567890,
  }
  if over then for k, v in pairs(over) do m[k] = v end end
  return m
end

suite:test("is_installed is false for an empty database", function()
  fresh()
  lib.assert_false(db.is_installed("nope"))
  lib.assert_eq(db.list(), {})
  lib.assert_eq(db.list_constructs(), {})
  lib.assert_eq(db.list_dependents(), {})
  lib.assert_nil(db.get("nope"))
  lib.assert_eq(db.files("nope"), {})
end)

suite:test("record + get round-trips the metadata", function()
  fresh()
  db.record("libz", meta("libz"), { "usr/lib/libz.so" })
  lib.assert_true(db.is_installed("libz"))
  local m = db.get("libz")
  lib.assert_true(m ~= nil)
  lib.assert_eq(m.name, "libz")
  lib.assert_eq(m.version, "1.0")
  lib.assert_eq(m.summary, "sum")
  lib.assert_eq(m.url, "file:///x/libz.tgz")
  lib.assert_eq(m.sha256, string.rep("a", 64))
  lib.assert_eq(m.prefix, "/usr")
  lib.assert_eq(m.deps[1], "libz") -- deps stored as plain names
  lib.assert_eq(m.source, "local")
  lib.assert_eq(type(m.installed_at), "number")
end)

suite:test("files round-trip line by line", function()
  fresh()
  db.record("libz", meta("libz"), { "usr/lib/libz.so", "usr/lib/libz.so.1" })
  lib.assert_eq(db.files("libz"), { "usr/lib/libz.so", "usr/lib/libz.so.1" })
end)

suite:test("list is sorted and includes multiple constructs", function()
  fresh()
  db.record("zlib", meta("zlib"), { "usr/lib/x" })
  db.record("abc", meta("abc"), { "usr/bin/x" })
  db.record("mno", meta("mno"), { "usr/bin/y" })
  lib.assert_eq(db.list(), { "abc", "mno", "zlib" })
end)

suite:test("no .tmp files remain after record", function()
  fresh()
  db.record("x", meta("x"), { "a" })
  local dir = db.pkg_dir("x")
  local f = io.popen("ls -1 " .. path.quote(dir))
  local entries = {}
  for line in f:lines() do entries[#entries + 1] = line end
  f:close()
  lib.assert_eq(entries, { "files", "meta.lua" })
end)

suite:test("kind=dependent records into the dependents registry", function()
  local root = fresh()
  db.record("hello", meta("hello", { deps = {} }), { "usr/bin/hello" }, { kind = "dependent" })
  lib.assert_false(lib.exists(path.join(root, "var/db/zeta/constructs", "hello")))
  lib.assert_true(lib.exists(path.join(root, "var/db/zeta/dependents", "hello")))
end)

suite:test("kind resolves constructs vs dependents", function()
  fresh()
  db.record("glib", meta("glib", { deps = {} }), { "usr/lib/x" })
  db.record("hello", meta("hello", { deps = {} }), { "usr/bin/hello" }, { kind = "dependent" })
  lib.assert_eq(db.kind("glib"), "construct")
  lib.assert_eq(db.kind("hello"), "dependent")
  lib.assert_nil(db.kind("nope"))
  lib.assert_eq(db.list_constructs(), { "glib" })
  lib.assert_eq(db.list_dependents(), { "hello" })
  lib.assert_eq(db.list(), { "glib", "hello" })
end)

suite:test("add_dependent is idempotent and reverse_dependents reads the list", function()
  fresh()
  db.record("hello", meta("hello", { deps = {} }), { "usr/bin/hello" }, { kind = "dependent" })
  db.record("app", meta("app", { deps = {} }), { "usr/bin/app" })
  db.record("other", meta("other", { deps = {} }), { "usr/bin/other" })
  db.add_dependent("hello", "app")
  db.add_dependent("hello", "app")
  db.add_dependent("hello", "other")
  lib.assert_eq(db.reverse_dependents("hello"), { "app", "other" })
  lib.assert_eq(db.reverse_dependents("nope"), {})
end)

suite:test("add_dependent is a no-op for an uninstalled dependency", function()
  fresh()
  db.record("app", meta("app", { deps = {} }), { "usr/bin/app" })
  db.add_dependent("ghost", "app")
  lib.assert_eq(db.reverse_dependents("ghost"), {})
end)

suite:test("delete_dependent drops a dependent and leaves the rest", function()
  fresh()
  db.record("hello", meta("hello", { deps = {} }), { "usr/bin/hello" }, { kind = "dependent" })
  db.record("app", meta("app", { deps = {} }), { "usr/bin/app" })
  db.record("other", meta("other", { deps = {} }), { "usr/bin/other" })
  db.add_dependent("hello", "app")
  db.add_dependent("hello", "other")
  db.delete_dependent("hello", "app")
  lib.assert_eq(db.reverse_dependents("hello"), { "other" })
  db.delete_dependent("ghost", "app") -- no-op
end)

suite:test("reverse_dependents skips stale references to deleted entries", function()
  fresh()
  db.record("hello", meta("hello", { deps = {} }), { "usr/bin/hello" }, { kind = "dependent" })
  db.record("app", meta("app", { deps = {} }), { "usr/bin/app" })
  db.record("gone", meta("gone", { deps = {} }), { "usr/bin/gone" })
  db.add_dependent("hello", "app")
  db.add_dependent("hello", "gone")
  db.delete("gone")
  lib.assert_eq(db.reverse_dependents("hello"), { "app" })
end)

suite:test("record preserves dependents on reinstall", function()
  fresh()
  db.record("hello", meta("hello", { deps = {} }), { "usr/bin/hello" }, { kind = "dependent" })
  db.add_dependent("hello", "app")
  db.record("hello", meta("hello", { deps = {} }), { "usr/bin/hello" }, { kind = "dependent" })
  local m = db.get("hello")
  lib.assert_eq(m.dependents, { "app" })
end)

suite:test("legacy database is migrated into constructs/ with dependents wired", function()
  local root = fresh()
  local sd = path.join(root, "var/db/zeta")
  local function legacy(name, deps)
    local dir = path.join(sd, name)
    path.mkdir_p(dir)
    lib.write(path.join(dir, "meta.lua"),
      "return { name='" .. name .. "', version='1.0', deps=" .. deps .. ", installed_at=0 }\n")
    lib.write(path.join(dir, "files"), "usr/bin/" .. name .. "\n")
  end
  legacy("libz", "{}")
  legacy("app", "{ [1]='libz' }") -- stored metas carry deps as plain names

  db.list() -- triggers the lazy migration

  lib.assert_eq(db.list_constructs(), { "app", "libz" })
  lib.assert_eq(db.list_dependents(), {})
  lib.assert_eq(db.kind("libz"), "construct")
  lib.assert_eq(db.reverse_dependents("libz"), { "app" })
  lib.assert_false(lib.exists(path.join(sd, "app")))
  lib.assert_false(lib.exists(path.join(sd, "libz")))
  lib.assert_true(lib.exists(path.join(sd, "constructs", "app")))
  lib.assert_false(lib.exists(path.join(sd, "packages")))
end)

suite:test("schema 1 state dir is renamed to constructs/ and dependents/", function()
  local root = fresh()
  local sd = path.join(root, "var/db/zeta")
  path.mkdir_p(path.join(sd, "packages", "libz"))
  path.mkdir_p(path.join(sd, "dependencies", "hello"))
  lib.write(path.join(sd, "packages", "libz", "meta.lua"),
    "return { name='libz', version='1.0', deps={}, installed_at=0 }\n")
  lib.write(path.join(sd, "packages", "libz", "files"), "usr/lib/libz.so\n")
  lib.write(path.join(sd, "dependencies", "hello", "meta.lua"),
    "return { name='hello', version='1.0', deps={}, installed_at=0 }\n")
  lib.write(path.join(sd, "dependencies", "hello", "files"), "usr/bin/hello\n")
  lib.write(path.join(sd, ".migrated"), "schema = 1\n")

  db.list() -- first db call for this state dir: triggers the rename

  lib.assert_eq(db.list_constructs(), { "libz" })
  lib.assert_eq(db.list_dependents(), { "hello" })
  lib.assert_eq(db.kind("libz"), "construct")
  lib.assert_eq(db.kind("hello"), "dependent")
  lib.assert_false(lib.exists(path.join(sd, "packages")))
  lib.assert_false(lib.exists(path.join(sd, "dependencies")))
  lib.assert_true(lib.exists(path.join(sd, "constructs", "libz")))
  lib.assert_true(lib.exists(path.join(sd, "dependents", "hello")))
  local mf = io.open(path.join(sd, ".migrated"), "rb")
  local marker = mf:read("*a"); mf:close()
  lib.assert_true(marker:find("schema = 2", 1, true) ~= nil)
end)

suite:test("legacy dirs recreated after migration are merged back", function()
  local root = fresh()
  local sd = path.join(root, "var/db/zeta")
  -- A complete, healthy schema-2 state, built by hand so this process has
  -- not seen the state dir yet (the in-memory migration guard keys on it).
  path.mkdir_p(path.join(sd, "constructs", "libz"))
  lib.write(path.join(sd, "constructs", "libz", "meta.lua"),
    "return { name='libz', version='1.0', deps={}, installed_at=0 }\n")
  path.mkdir_p(path.join(sd, "dependents"))
  lib.write(path.join(sd, ".migrated"), "schema = 2\n")
  -- An old binary recreated the pre-rename dirs afterwards: one new entry
  -- and one conflict against the existing constructs/libz.
  path.mkdir_p(path.join(sd, "packages", "ghost"))
  lib.write(path.join(sd, "packages", "ghost", "meta.lua"),
    "return { name='ghost', version='1.0', deps={}, installed_at=0 }\n")
  path.mkdir_p(path.join(sd, "packages", "libz"))
  lib.write(path.join(sd, "packages", "libz", "meta.lua"),
    "return { name='libz', version='9.9', deps={}, installed_at=0 }\n")

  db.list() -- triggers the mixed-state merge

  lib.assert_eq(db.kind("ghost"), "construct")
  lib.assert_eq(db.kind("libz"), "construct")
  lib.assert_eq(db.get("libz").version, "1.0") -- new copy won the conflict
  lib.assert_false(lib.exists(path.join(sd, "packages")))
  lib.assert_false(lib.exists(path.join(sd, "dependencies")))
end)

suite:test("delete deletes the construct directory and metadata", function()
  local root = fresh()
  db.record("gone", meta("gone"), { "usr/bin/gone" })
  lib.assert_true(db.is_installed("gone"))
  db.delete("gone")
  lib.assert_false(db.is_installed("gone"))
  lib.assert_eq(db.list(), {})
  lib.assert_false(lib.exists(path.join(root, "var/db/zeta/constructs", "gone")))
end)

suite:test("db.get on a corrupt meta file returns nil", function()
  local root = fresh()
  db.record("broken", meta("broken"), {})
  local p = db.meta_path("broken")
  lib.write(p, "this is not lua")
  lib.assert_nil(db.get("broken"))
end)

suite:test("file_owner_index maps files to their owners", function()
  fresh()
  db.record("a", meta("a"), { "usr/bin/a", "usr/lib/shared.so" })
  db.record("b", meta("b"), { "usr/bin/b", "usr/lib/shared.so" })
  local index = db.file_owner_index()

  lib.assert_eq(db.other_owners("a", "usr/bin/a", index), {}, "private file has no other owners")
  lib.assert_eq(db.other_owners("a", "usr/lib/shared.so", index), { "b" }, "shared file lists b")
  lib.assert_eq(db.other_owners("a", "never-tracked", index), {}, "untracked file has no owners")
  -- Parity with the non-indexed rescan path.
  lib.assert_eq(db.other_owners("a", "usr/lib/shared.so", index),
    db.other_owners("a", "usr/lib/shared.so"), "index path matches scan path")
end)

suite:test("file_owner_index is a snapshot that must be rebuilt after deletions", function()
  fresh()
  db.record("a", meta("a"), { "usr/lib/shared.so" })
  db.record("b", meta("b"), { "usr/lib/shared.so" })
  local index = db.file_owner_index()
  lib.assert_eq(db.other_owners("a", "usr/lib/shared.so", index), { "b" })

  db.delete("b")
  local rebuilt = db.file_owner_index()
  lib.assert_eq(db.other_owners("a", "usr/lib/shared.so", rebuilt), {},
    "rebuilt index drops the deleted owner")
  lib.assert_eq(db.other_owners("a", "usr/lib/shared.so", index), { "b" },
    "old index is an immutable snapshot")
end)

return suite
