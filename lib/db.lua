-- db.lua -- the installed-construct database.
--
-- State lives at <ZETA_ROOT>/var/db/zeta/ split into three registries:
--   constructs/<name>/    explicitly installed constructs (kind = "construct")
--   dependents/<name>/    constructs pulled in automatically as dependents
--                         (kind = "dependent")
--   isolated/<name>/      constructs installed into a /zeta/reserve store with
--                         --isolate; meta carries `reserve_root`. Shares no
--                         queries with the other two (a name may exist in
--                         both a system and an isolated registry).
-- Each entry contains:
--   meta.lua  -- a serialized manifest (return {...}), loaded under the sandbox
--   files     -- one owned relative path per line
--
-- A dependent's meta.lua also carries `dependents`, the list of installed
-- entries that depend on it. That back-reference is what lets -Delete decide
-- whether an entry is still required and lets the cascade safely.
--
-- Legacy databases are migrated lazily, once per state dir, in schema steps
-- recorded in <state_dir>/.migrated:
--   0 -> 1  entries directly under <state_dir>/<name> move into constructs/,
--            and `dependents` back-references are derived from `deps`
--   1 -> 2  the pre-rename registries packages/ and dependencies/ are
--            vacated into constructs/ and dependents/
-- The marker is written only after the new layout is verified: if an old
-- directory refuses to move, every command aborts with an error instead of
-- quietly reporting an empty database.
--
-- The "files" list is the authoritative set of what -Delete may touch: deletion
-- unlinks exactly those paths and then prunes now-empty parent directories.
-- Files are plain text / Lua for transparency and easy manual inspection.

local db = {}

local config = require("config")
local log = require("log")
local manifest = require("manifest")
local path = require("path")
local sandbox = require("sandbox")

-- Minimal Lua table serializer (for meta.lua)

local function ser(v)
  local t = type(v)
  if t == "number" or t == "boolean" then return tostring(v) end
  if t == "string" then return string.format("%q", v) end
  if t == "table" then
    local parts = {}
    for k, val in pairs(v) do
      local key
      if type(k) == "number" then
        key = "[" .. tostring(k) .. "]"
      elseif type(k) == "string" and k:match("^[%a_][%w_]*$") then
        key = k
      else
        key = "[" .. string.format("%q", tostring(k)) .. "]"
      end
      parts[#parts + 1] = key .. " = " .. ser(val)
    end
    return "{ " .. table.concat(parts, ", ") .. " }"
  end
  return "nil"
end

-- Layout + lazy migration

function db.dir()
  return config.get().state_dir
end

function db.constructs_dir()
  return path.join(db.dir(), "constructs")
end

function db.dependents_dir()
  return path.join(db.dir(), "dependents")
end

-- Isolated installs (/zeta/reserve stores) live in a third registry so a
-- construct name can exist as both a system construct and an isolated store
-- without either view seeing the other.
function db.isolated_dir()
  return path.join(db.dir(), "isolated")
end

local migrated = {}
local migrating = {}

-- Marker left in <state_dir>/ after a successful walk so later invocations
-- skip it entirely. Carries a schema number so a layout change forces a
-- re-run by bumping MIGRATION_SCHEMA.
local MIGRATION_MARKER = ".migrated"
local MIGRATION_SCHEMA = 2

-- All registry directory spellings, old and new. Step 1 uses this to avoid
-- mistaking a registry (or a leftover pre-rename one) for a legacy flat
-- entry.
local REGISTRY_SET = {
  constructs = true, dependents = true, isolated = true,
  packages = true, dependencies = true,
}

-- Pre-schema-2 registry names and their replacements.
local RENAMES = {
  { "packages", "constructs" },
  { "dependencies", "dependents" },
}

-- Read an entry's meta straight from a registry we already know holds it.
-- Deliberately not db.get()/db.kind(): each of those stats twice and forks a
-- shell on every miss, which is what made a full walk cost ~30s on a
-- 600-construct database.
local function read_meta_at(dir, name)
  local chunk = sandbox.loadfile(path.join(dir, name, "meta.lua"))
  if not chunk then return nil end
  local ok, m = pcall(chunk)
  if not ok or type(m) ~= "table" then return nil end
  return m
end

-- Persist a meta into a registry we already know holds the entry, for the
-- same reason as read_meta_at (db.meta_path() would re-run the kind lookup).
local function write_meta_at(dir, name, m)
  local final = path.join(dir, name, "meta.lua")
  local tmp = final .. ".tmp"
  local f = io.open(tmp, "wb")
  if not f then return end
  f:write("return " .. ser(m) .. "\n")
  f:close()
  os.rename(tmp, final)
end

local function finish_migration(sd)
  migrating[sd] = nil
  migrated[sd] = true
end

-- Read the marker's schema number: nil when never migrated; an unparsable
-- file counts as 1, which every released marker contains, so the expensive
-- dependents walk stays skipped exactly like the old existence check did.
local function marker_schema(sd)
  -- io.open, not path.exists: a miss there forks a shell, and this check
  -- runs on every command that touches the database.
  local mf = io.open(path.join(sd, MIGRATION_MARKER), "rb")
  if not mf then return nil end
  local content = mf:read("*a")
  mf:close()
  return tonumber(content:match("schema%s*=%s*(%d+)")) or 1
end

local function write_marker(sd, schema)
  local tmp = path.join(sd, MIGRATION_MARKER .. ".tmp")
  local h = io.open(tmp, "wb")
  if not h then return end
  h:write("schema = " .. tostring(schema) .. "\n")
  h:close()
  os.rename(tmp, path.join(sd, MIGRATION_MARKER))
end

-- Vacate the pre-rename registry directories. When the new name is free
-- this is one plain mv, i.e. a single atomic rename(2): a concurrent reader
-- sees either the old or the new layout, never a mix. When both names exist
-- (an old binary ran after a previous migration) merge entry by entry:
-- names missing from the new registry move over, conflicts keep the new
-- copy and the old copy is discarded. The old directory is only ever
-- removed with rmdir, which refuses a non-empty directory, so a failed move
-- can never destroy data. Either way the old directory must be gone when
-- this returns: a survivor means queries would report an empty database
-- while the entries sit one directory over, so we refuse to run.
local function rename_registries(sd)
  local moved = false
  for _, pair in ipairs(RENAMES) do
    local old_dir = path.join(sd, pair[1])
    if path.exists(old_dir) then
      moved = true
      local new_dir = path.join(sd, pair[2])
      if not path.exists(new_dir) then
        -- Target absent: plain mv is rename(2), all-or-nothing.
        path.run("mv " .. path.quote(old_dir) .. " " .. path.quote(new_dir))
      else
        -- Mixed state: merge, new copy wins on conflict.
        local f = path.popen("ls -1 " .. path.quote(old_dir) .. " 2>/dev/null")
        if f then
          for line in f:lines() do
            if line ~= "" then
              local src = path.join(old_dir, line)
              local dst = path.join(new_dir, line)
              if not path.exists(dst) then
                path.run("mv " .. path.quote(src) .. " " .. path.quote(dst))
              else
                path.run("rm -rf " .. path.quote(src))
              end
            end
          end
          f:close()
        end
        path.run("rmdir " .. path.quote(old_dir)) -- only succeeds when empty
      end
    end
  end
  -- Fail loud: a surviving old directory must never be mistaken for an
  -- empty database.
  for _, pair in ipairs(RENAMES) do
    if path.exists(path.join(sd, pair[1])) then
      error(("zeta: could not migrate %s/ to %s/ in %s (permissions?); "
        .. "refusing to serve a database that would look empty"):format(
        pair[1], pair[2], sd), 0)
    end
  end
  return moved
end

-- Move legacy entries directly under <state_dir>/ into constructs/, mirror
-- every installed entry's `deps` into the `dependents` list of its
-- dependencies (schema 0 -> 1), then vacate the pre-rename registry names
-- (schema 1 -> 2, and again whenever a leftover reappears). Re-entrant
-- calls during a walk are a no-op; once the marker is current the walk is
-- skipped, because builder.commit_wire() keeps `dependents` current from
-- then on and the marker is only written after a complete, verified pass.
local function ensure_migrated()
  local sd = db.dir()
  if migrated[sd] or migrating[sd] then return end
  migrating[sd] = true

  local schema = marker_schema(sd) or 0

  if schema < 1 then
    -- 1) Relocate any legacy entries that sit directly under <state_dir>/.
    local f = path.popen("ls -1 " .. path.quote(sd) .. " 2>/dev/null")
    if f then
      for line in f:lines() do
        if line ~= "" and not REGISTRY_SET[line] then
          local entry = path.join(sd, line)
          if path.exists(path.join(entry, "meta.lua")) then
            local dst = path.join(db.constructs_dir(), line)
            if path.exists(dst) then
              error(("zeta: legacy entry %s collides with constructs/%s in %s; "
                .. "resolve manually"):format(line, line, sd), 0)
            end
            path.mkdir_p(db.constructs_dir())
            if not path.run("mv " .. path.quote(entry) .. " " .. path.quote(dst)) then
              error(("zeta: could not move legacy entry %s into constructs/ "
                .. "(permissions?) in %s"):format(line, sd), 0)
            end
          end
        end
      end
      f:close()
    end

    -- 2) One in-memory pass over both system registries: read each meta once,
    --    derive the dependents each entry should list, and persist only the
    --    entries that actually change. list_constructs()/list_dependents() are
    --    safe here -- they re-enter ensure_migrated(), which returns instantly
    --    on the migrating[sd] guard, then list the directory with io.open
    --    probes only (no forks for entries that are present).
    local constructs_dir, dependents_dir = db.constructs_dir(), db.dependents_dir()
    local reg_of, names, meta = {}, {}, {}
    local function take(reg, list)
      for _, n in ipairs(list) do
        if not reg_of[n] then
          local m = read_meta_at(reg, n)
          if m then
            reg_of[n] = reg
            meta[n] = m
            names[#names + 1] = n
          end
        end
      end
    end
    take(constructs_dir, db.list_constructs())
    take(dependents_dir, db.list_dependents())
    table.sort(names)

    -- Which dependents each entry should list, derived from every entry's deps.
    local wanted = {}
    for _, n in ipairs(names) do
      local deps = meta[n].deps
      if deps then
        for _, d in ipairs(deps) do
          -- Stored metas carry deps as plain names; builder feeds manifests
          -- whose deps are { name=... } tables. Accept both.
          local dn = type(d) == "table" and d.name or d
          -- Only installed entries can carry a back-reference.
          if dn and meta[dn] then
            local list = wanted[dn]
            if not list then list = {}; wanted[dn] = list end
            local seen = false
            for _, e in ipairs(list) do
              if e == n then seen = true break end
            end
            if not seen then list[#list + 1] = n end
          end
        end
      end
    end

    -- Merge rather than replace: an existing list can hold names this walk
    -- cannot derive, and dropping them would break -Delete's checks.
    for _, dep in ipairs(names) do
      local add = wanted[dep]
      if add then
        local m = meta[dep]
        local merged, present = {}, {}
        for _, e in ipairs(m.dependents or {}) do
          merged[#merged + 1] = e
          present[e] = true
        end
        local dirty = false
        for _, n in ipairs(add) do
          if not present[n] then
            merged[#merged + 1] = n
            present[n] = true
            dirty = true
          end
        end
        if dirty then
          m.dependents = merged
          write_meta_at(reg_of[dep], dep, m)
        end
      end
    end
  end

  -- 3) Vacate the old registry names. No-op on a healthy state dir; merges
  --    back-stray dirs otherwise; errors if anything refuses to move.
  if rename_registries(sd) then
    log.info("state registries renamed: packages -> constructs, dependencies -> dependents")
  end

  -- 4) Persist the marker. Best effort: a read-only state dir must not leave
  --    this process stuck re-running the walk on every call. The rename above
  --    is already verified, so a lost marker only costs a cheap re-probe.
  if schema < MIGRATION_SCHEMA then
    write_marker(sd, MIGRATION_SCHEMA)
  end

  finish_migration(sd)
end

-- Paths

-- The on-disk directory for `name`, resolved by its current kind. Entries
-- that are not installed yet default to the constructs registry (used when
-- recording a fresh construct).
function db.pkg_dir(name)
  if db.kind(name) == "dependent" then
    return path.join(db.dependents_dir(), name)
  end
  return path.join(db.constructs_dir(), name)
end

function db.meta_path(name)
  return path.join(db.pkg_dir(name), "meta.lua")
end

function db.files_path(name)
  return path.join(db.pkg_dir(name), "files")
end

-- Queries

-- "construct" for explicit installs, "dependent" for auto-installed ones,
-- nil when not installed.
function db.kind(name)
  ensure_migrated()
  if path.exists(path.join(db.constructs_dir(), name, "meta.lua")) then return "construct" end
  if path.exists(path.join(db.dependents_dir(), name, "meta.lua")) then return "dependent" end
  return nil
end

function db.is_installed(name)
  return db.kind(name) ~= nil
end

function db.get(name)
  if not db.is_installed(name) then return nil end
  local chunk = sandbox.loadfile(db.meta_path(name))
  if not chunk then return nil end
  local ok, m = pcall(chunk)
  if not ok or type(m) ~= "table" then return nil end
  return m
end

local function list_dir(dir)
  local names = {}
  local f = path.popen("ls -1 " .. path.quote(dir) .. " 2>/dev/null")
  if f then
    for line in f:lines() do
      if line ~= "" and path.exists(path.join(dir, line, "meta.lua")) then
        names[#names + 1] = line
      end
    end
    f:close()
  end
  table.sort(names)
  return names
end

function db.list_constructs()
  ensure_migrated()
  return list_dir(db.constructs_dir())
end

function db.list_dependents()
  ensure_migrated()
  return list_dir(db.dependents_dir())
end

-- Isolated registry queries. These intentionally do NOT participate in
-- db.kind / db.list / db.files: the same name may be installed both ways and
-- the two views must never mix.

function db.isolated(name)
  return path.exists(path.join(db.isolated_dir(), name, "meta.lua"))
end

function db.list_isolated()
  return list_dir(db.isolated_dir())
end

function db.isolated_meta(name)
  local chunk = sandbox.loadfile(path.join(db.isolated_dir(), name, "meta.lua"))
  if not chunk then return nil end
  local ok, m = pcall(chunk)
  if not ok or type(m) ~= "table" then return nil end
  return m
end

function db.isolated_files(name)
  local f = io.open(path.join(db.isolated_dir(), name, "files"), "rb")
  if not f then return {} end
  local content = f:read("*a")
  f:close()
  local files = {}
  for line in content:gmatch("[^\n]+") do
    if line ~= "" then files[#files + 1] = line end
  end
  return files
end

-- Every installed entry (constructs + dependents), sorted.
function db.list()
  local names = db.list_constructs()
  for _, n in ipairs(db.list_dependents()) do names[#names + 1] = n end
  table.sort(names)
  return names
end

function db.files(name)
  local f = io.open(db.files_path(name), "rb")
  if not f then return {} end
  local content = f:read("*a")
  f:close()
  local files = {}
  for line in content:gmatch("[^\n]+") do
    if line ~= "" then files[#files + 1] = line end
  end
  return files
end

-- Installed entries that depend on `name`, from the stored `dependents` list.
-- Each install maintains that list (see db.record); migration wires it for
-- pre-existing entries. Stale references to deleted entries are dropped.
function db.reverse_dependents(name)
  ensure_migrated()
  local m = db.get(name)
  local out = {}
  for _, d in ipairs(m and m.dependents or {}) do
    if type(d) == "string" and db.is_installed(d) then out[#out + 1] = d end
  end
  table.sort(out)
  return out
end

-- Return a list of installed constructs (excluding `name`) that also list
-- `file` in their files list. Used by -Delete to decide whether a shared
-- file can safely be deleted.
-- `index` is an optional prebuilt db.file_owner_index(): passing it turns
-- the call into an O(1) lookup instead of a full database rescan.
function db.other_owners(name, file, index)
  local others = {}
  if index then
    for n in pairs(index[file] or {}) do
      if n ~= name then others[#others + 1] = n end
    end
    table.sort(others)
    return others
  end
  for _, n in ipairs(db.list()) do
    if n ~= name then
      local files = db.files(n)
      for _, f in ipairs(files) do
        if f == file then
          others[#others + 1] = n
          break
        end
      end
    end
  end
  return others
end

-- One-pass ownership map: rel path -> { pkg = true, ... }.
-- -Delete builds this once per transaction; checking thousands of files then
-- costs a single hash lookup each instead of rescanning every construct's file
-- list per file (which dominated deletion time on large constructs).
function db.file_owner_index()
  ensure_migrated()
  local index = {}
  for _, n in ipairs(db.list()) do
    for _, f in ipairs(db.files(n)) do
      local e = index[f]
      if not e then e = {}; index[f] = e end
      e[n] = true
    end
  end
  return index
end

-- Mutation

-- Rewrite only the meta.lua of an installed entry (keeps `files` untouched).
local function write_meta(name, m)
  local t1 = db.meta_path(name) .. ".tmp"
  local f = io.open(t1, "wb")
  f:write("return " .. ser(m) .. "\n")
  f:close()
  os.rename(t1, db.meta_path(name))
end

-- Record an installed entry. Writes are atomic (write temp, then rename), so
-- an interrupted install never leaves a half-written database entry.
-- opts: { kind = "construct" | "dependent", isolated = bool, reserve_root }.
-- Isolated entries go to the isolated/ registry and carry their store path;
-- they never migrate between registries and never mix with system entries.
-- An existing entry's `dependents` list is preserved across reinstalls.
function db.record(name, meta, files, opts)
  opts = opts or {}
  local kind = opts.kind == "dependent" and "dependent" or "construct"
  ensure_migrated()

  local here, old
  if opts.isolated then
    here = db.isolated_dir()
    old = db.isolated_meta(name)
  else
    old = db.get(name)
    -- Re-classification moves the entry between registries; delete the stale
    -- location so a name never exists in both.
    here = kind == "dependent" and db.dependents_dir() or db.constructs_dir()
    local other = kind == "dependent" and db.constructs_dir() or db.dependents_dir()
    if path.exists(path.join(other, name, "meta.lua")) then
      path.run("rm -rf " .. path.quote(path.join(other, name)))
    end
  end
  local deps = {}
  for _, d in ipairs(meta.deps or {}) do
    deps[#deps + 1] = d.name
  end
  local m = {
    name = meta.name,
    version = meta.version,
    summary = meta.summary,
    url = meta.url,
    sha256 = meta.sha256,
    -- What lands on disk, fingerprinted: lets -Transcend spot a manifest
    -- change (e.g. a new install hook) on a same-version construct.
    file_hash = manifest.file_fingerprint(meta),
    arch = meta.arch,
    prefix = meta.prefix,
    deps = deps,
    dependents = (old and old.dependents) or {},
    source = meta.source or "remote",
    installed_at = os.time(),
  }
  if opts.isolated then
    m.isolated = true
    m.reserve_root = opts.reserve_root
  end
  path.mkdir_p(path.join(here, name))
  local t1 = path.join(here, name, "meta.lua.tmp")
  local t2 = path.join(here, name, "files.tmp")
  local f = io.open(t1, "wb")
  f:write("return " .. ser(m) .. "\n")
  f:close()
  local g = io.open(t2, "wb")
  g:write(table.concat(files, "\n") .. "\n")
  g:close()
  os.rename(t1, path.join(here, name, "meta.lua"))
  os.rename(t2, path.join(here, name, "files"))
end

-- Record the manifest fingerprint for an installed entry without touching
-- its files. -Transcend uses this to adopt a baseline for entries recorded
-- before file_hash existed, so the next sweep can skip them without a
-- manifest download.
function db.set_file_hash(name, fp)
  ensure_migrated()
  local m = db.get(name)
  if not m or not fp then return false end
  m.file_hash = fp
  write_meta(name, m)
  return true
end

-- Record that `pkg` depends on `dep`. No-op when `dep` is not installed (the
-- dependent may record it afterwards, or never) or is already listed.
function db.add_dependent(dep, pkg)
  ensure_migrated()
  if not db.is_installed(dep) then return end
  local m = db.get(dep)
  if not m then return end
  for _, d in ipairs(m.dependents or {}) do
    if d == pkg then return end
  end
  local list = m.dependents or {}
  list[#list + 1] = pkg
  m.dependents = list
  write_meta(dep, m)
end

-- Drop `pkg` from `dep`'s dependents list. No-op when `dep` is not installed.
function db.delete_dependent(dep, pkg)
  ensure_migrated()
  if not db.is_installed(dep) then return end
  local m = db.get(dep)
  if not m then return end
  local list = {}
  local changed = false
  for _, d in ipairs(m.dependents or {}) do
    if d ~= pkg then list[#list + 1] = d else changed = true end
  end
  if changed then
    m.dependents = list
    write_meta(dep, m)
  end
end

function db.delete(name)
  ensure_migrated()
  path.run("rm -rf " .. path.quote(db.pkg_dir(name)))
end

-- Delete an isolated registry entry (the store itself is deleted by the
-- caller, which owns the reserve path).
function db.delete_isolated(name)
  path.run("rm -rf " .. path.quote(path.join(db.isolated_dir(), name)))
end

-- Return the name of the construct that owns `rel`, or nil if untracked.
-- Used by hooks to validate that a hook's trigger targets its owning construct.
function db.file_owner(rel)
  ensure_migrated()
  for _, n in ipairs(db.list()) do
    for _, f in ipairs(db.files(n)) do
      if f == rel then return n end
    end
  end
  return nil
end

return db
