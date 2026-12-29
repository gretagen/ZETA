-- cli.lua suite -- command line parsing.

local lib = require("lib")
local cli = require("cli")
local suite = lib.new_suite("cli")

local function parse(args)
  local p, err = cli.parse(args)
  lib.assert_true(p ~= nil, "parse failed for " .. table.concat(args, " ") .. ": " .. tostring(err))
  return p
end

local function bad(args)
  local p, err = cli.parse(args)
  lib.assert_nil(p, "expected parse failure for " .. table.concat(args, " "))
  lib.assert_true(err ~= nil, "expected an error message")
end

suite:test("every documented command parses", function()
  for _, c in ipairs({ "-Provide", "-ReProvide", "-LocalProvide", "-Solve", "-Delete", "-Localize", "-Inspect", "-Test" }) do
    local p = parse({ c, "pkg" })
    lib.assert_eq(p.args[1], "pkg")
  end
  lib.assert_eq(parse({ "-List", "all" }).command, "list")
  lib.assert_eq(parse({ "-Help" }).command, "help")
end)

suite:test("commands are case-insensitive", function()
  lib.assert_eq(parse({ "-provide", "x" }).command, "provide")
  lib.assert_eq(parse({ "-PROVIDE", "x" }).command, "provide")
  lib.assert_eq(parse({ "-l" .. "ist", "all" }).command, "list")
end)

suite:test("-List requires one known registry", function()
  local p, err = cli.parse({ "-List" })
  lib.assert_nil(p)
  lib.assert_contains(err, "specify a registry")

  bad({ "-List", "bogus" })
  bad({ "-List", "constructs", "dependents" })

  lib.assert_eq(parse({ "-List", "all" }).args, { "all" })
  lib.assert_eq(parse({ "-List", "constructs" }).args, { "constructs" })
  lib.assert_eq(parse({ "-List", "dependents" }).args, { "dependents" })
  lib.assert_eq(parse({ "-List", "DEPENDENTS" }).args, { "dependents" })
  lib.assert_eq(parse({ "-List", "reserve" }).args, { "isolated" })

  -- the pre-rename aliases are gone
  bad({ "-List", "packages" })
  bad({ "-List", "deps" })
  bad({ "-List", "dependencies" })
  bad({ "-List", "depends" })
end)

suite:test("-h is an alias for help", function()
  lib.assert_eq(parse({ "-h" }).command, "help")
  lib.assert_eq(parse({ "--help" }).command, "help")
end)

suite:test("flags are recorded", function()
  local p = parse({ "-Provide", "hello", "--pass", "--force" })
  lib.assert_true(p.flags.pass)
  lib.assert_true(p.flags.force)
end)

suite:test("repository gate bypass flags are recorded", function()
  local p = parse({ "-Provide", "steam", "--allow-heavy-and-proprietaryslop", "--trust-thirdparty" })
  lib.assert_true(p.flags.allow_heavy)
  lib.assert_true(p.flags.trust_thirdparty)

  -- one without the other, and neither by default
  lib.assert_true(parse({ "-Provide", "x", "--trust-thirdparty" }).flags.trust_thirdparty)
  lib.assert_false(parse({ "-Provide", "x", "--trust-thirdparty" }).flags.allow_heavy)
  local bare = parse({ "-Provide", "x" }).flags
  lib.assert_false(bare.allow_heavy)
  lib.assert_false(bare.trust_thirdparty)
end)

suite:test("flags can appear before the command", function()
  local p = parse({ "--pass", "-Provide", "hello" })
  lib.assert_true(p.flags.pass)
  lib.assert_eq(p.command, "provide")
end)

suite:test("missing argument is rejected", function()
  bad({ "-Delete" })
  bad({ "-Provide" })
  bad({ "-ReProvide" })
  bad({ "-LocalProvide" })
  bad({ "-Solve" })
  bad({ "-Localize" })
  bad({ "-Inspect" })
  bad({ "-Test" })
end)

suite:test("too many arguments is rejected for single-argument commands", function()
  bad({ "-List", "extra" })
  bad({ "-Localize", "a", "b" })
  bad({ "-Inspect", "a", "b" })
  bad({ "-Test", "a", "b" })
end)

suite:test("install and delete commands accept multiple names", function()
  lib.assert_eq(parse({ "-Delete", "a", "b" }).args, { "a", "b" })
  lib.assert_eq(parse({ "-Provide", "a", "b", "c" }).args, { "a", "b", "c" })
  lib.assert_eq(parse({ "-ReProvide", "x", "y" }).args, { "x", "y" })
  lib.assert_eq(parse({ "-LocalProvide", "m", "n" }).args, { "m", "n" })
  lib.assert_eq(parse({ "-Solve", "m", "n" }).args, { "m", "n" })
end)

suite:test("-Solve is a command and pairs with --isolate", function()
  local p = parse({ "-Solve", "app", "--isolate" })
  lib.assert_eq(p.command, "solve")
  lib.assert_true(p.flags.isolate)
  lib.assert_eq(p.args[1], "app")
end)

suite:test("--with-deps is GONE", function()
  bad({ "-Delete", "app", "--with-deps" })
end)

suite:test("--detail, --dir, --files are GONE", function()
  bad({ "-Delete", "app", "--detail" })
  bad({ "-Delete", "app", "--dir=/tmp" })
  bad({ "-Delete", "app", "--files=/tmp/f" })
end)

suite:test("--silence is recorded", function()
  local p = parse({ "-Provide", "gcc", "--silence" })
  lib.assert_true(p.flags.silence)
  lib.assert_eq(p.command, "provide")
  lib.assert_false(parse({ "-Provide", "gcc" }).flags.silence)
end)

suite:test("unknown command is rejected", function()
  bad({ "-Nope" })
  bad({ "-Providex" })
end)

suite:test("unknown flag is rejected", function()
  bad({ "-Provide", "x", "--nope" })
end)

suite:test("a bare token before the command is rejected", function()
  bad({ "hello" })
end)

suite:test("no command is rejected", function()
  bad({})
end)

return suite
