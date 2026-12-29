-- quotes.lua -- random quotes the zeta manager has, one group per file
-- under lib/quotes/ so adding quotes never means scrolling a 700-line file.
-- quotes change based on what action you are currently running.
-- these are quotes for flags or states
-- you can disable quotes using the --no-quote flag or in the config

math.randomseed(os.time()) -- Needed for quotes to be randomized (I'm sure you know that if you know how to read Lua code)

-- register new quote groups here, the file must be lib/quotes/<name>.lua
local GROUPS = {
  "transcend", "delete", "forget", "list", "inspect", "default",
  "localize", "help", "reprovide", "slowdownload", "isolate", "solve",
  "error", "warn", "okay", "success", "userno",
}

local quotes = {}
for _, name in ipairs(GROUPS) do
  quotes[name] = require("quotes." .. name)
end

-- Runtime API

-- Global switch: zeta.lua calls set_enabled() from --no-quote and the quotes
-- config so runtime quotes (slow downloads) honor both.

local enabled = true

function quotes.set_enabled(v)
  enabled = (v == true)
end

function quotes.is_enabled()
  return enabled
end

-- Random element of `list`; nil when the list is empty or not a table.
function quotes.pick(list)
  if type(list) ~= "table" or #list == 0 then return nil end
  return list[math.random(#list)]
end

-- Selection rule for the startup banner. Only -Provide --isolate gets the
-- isolate quotes: -ReProvide/--LocalProvide with --isolate keep their own
-- command quotes, and -Delete --isolate keeps the delete quotes.
function quotes.for_command(cmd, isolate)
  if isolate and cmd == "provide" and quotes.isolate then
    return quotes.isolate
  end
  return quotes[cmd] or quotes.default
end

return quotes
