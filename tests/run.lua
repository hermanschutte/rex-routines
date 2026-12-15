-- Unit tests. They need a Rex server for `rex do`, and touch only temporary folders:
--
--   TZ=America/New_York rex do tests/run.lua
--
-- The daylight saving time tests need TZ=America/New_York and are skipped otherwise.

local src = debug.getinfo(1, "S").source:gsub("^@", "")
local repo = src:match("^(.*)/tests/[^/]+$") or "."
package.path = repo .. "/tests/?.lua;" .. package.path

local clock = assert(loadfile(repo .. "/clock.lua"))()
local cron = assert(loadfile(repo .. "/cron.lua"))(clock)
package.loaded["rex_agent_scheduler.clock"] = clock
package.loaded["rex_agent_scheduler.cron"] = cron
package.loaded["rex_routines.core"] = assert(loadfile(repo .. "/core.lua"))(clock, cron)

local t = require("testlib")
require("clock_test")(t)
require("cron_test")(t)
require("core_test")(t)
require("actions_test")(t, repo)
require("view_test")(t, repo)

local passed, failed = t.summary()
print(string.format("%d passed, %d failed", passed, failed))
if failed > 0 then rex.stop(1) end
