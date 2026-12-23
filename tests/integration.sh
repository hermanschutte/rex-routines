#!/bin/sh
# Integration test. It starts three Rex servers of its own, each with rex-routines in its config: "m" keeps the
# routines and runs the scheduler, "c" uses host = m, as a Mac uses an always-on machine, and "h" uses hosts = { m },
# so it keeps routines of its own too. It checks the actions, the scheduler, host mode and hosts mode through the rex
# CLI, and touches only a temporary folder and its own servers.
#
#   tests/integration.sh [rex]
#
# It takes about ten minutes, because it waits for schedules that come due each minute, for a scheduler to see
# that the config left rex-routines out, and for a scheduler to give up on a server that stopped (5 minutes).
set -eu

repo=$(cd "$(dirname "$0")/.." && pwd)
rex=$(command -v "${1:-rex}")
unset REX_BLOCK REX_SESSION REX_CLIENT REX_SERVER
tmp=$(mktemp -d)
failed=0

ok() { echo "ok    $1"; }
fail() { echo "FAIL  $1"; failed=1; }
check() { # name, command...: the command must succeed
  name=$1; shift
  if out=$("$@" 2>&1); then ok "$name"; else fail "$name: $out"; fi
}
refuse() { # name, text, command...: the command must fail with text in its output
  name=$1 text=$2; shift 2
  if out=$("$@" 2>&1); then fail "$name: it did not fail: $out"
  elif printf '%s' "$out" | grep -qF -- "$text"; then ok "$name"
  else fail "$name: want \"$text\", got: $out"; fi
}
has() { printf '%s' "$1" | grep -qF -- "$2"; }
wait_for() { # seconds, command...: until the command succeeds
  n=$(($1 * 5)); shift
  while [ "$n" -gt 0 ]; do "$@" >/dev/null 2>&1 && return 0; n=$((n - 1)); sleep 0.2; done
  return 1
}

M() { "$rex" --autostart=false -S "unix://$tmp/m/s.sock" "$@"; }
C() { "$rex" --autostart=false -S "unix://$tmp/c/s.sock" "$@"; }
H() { "$rex" --autostart=false -S "unix://$tmp/h/s.sock" "$@"; }
schedulers() { ps -eo args | grep -F -- "$1/config/rex-routines/scheduler.lua" | grep -v grep | wc -l | tr -d ' '; }

start_server() { # name, host, hosts (empty for none)
  d=$tmp/$1
  mkdir -p "$d/config" "$d/a" "$d/b" "$d/c"
  ln -s "$repo" "$d/config/rex-routines"
  cat >"$d/config/init.lua" <<'EOF'
local dir = os.getenv("RR_DIR")
local host, hosts = os.getenv("RR_HOST"), os.getenv("RR_HOSTS") or ""
-- The test leaves setup{} out, or turns the scheduler off, with these files.
if io.open(dir .. "/no-setup") then return end
require("rex-routines").setup{
  file = dir .. "/routines.json",
  rex = os.getenv("RR_REX"),
  host = host ~= "" and host or nil,
  hosts = hosts ~= "" and { hosts } or nil,
  scheduler = io.open(dir .. "/no-scheduler") == nil,
  tz = "Africa/Johannesburg",
  agent = [[sh -c 'printf "%s|%s\n" "$PWD" "$1"; exec sleep 600' sh {prompt}]],
  projects = { { session = "gamma", folder = dir .. "/c" } },
}
EOF
  RR_DIR=$d RR_REX=$rex RR_HOST=$2 RR_HOSTS=$3 REX_SERVER=unix://$d/s.sock XDG_STATE_HOME=$d/xdg \
    "$rex" server run --listen "unix://$d/s.sock" --state-dir "$d/server" --config "$d/config/init.lua" \
    --restore=false >"$d/server.log" 2>&1 &
  echo $! >"$d/server.pid"
  wait_for 20 "$rex" --autostart=false -S "unix://$d/s.sock" ls || { echo "server $1 did not start"; cat "$d/server.log"; exit 1; }
}

cleanup() {
  for s in m c h; do
    [ -f "$tmp/$s/server.pid" ] && kill "$(cat "$tmp/$s/server.pid")" 2>/dev/null || true
    pid=$(cat "$tmp/$s/xdg/rex-routines/scheduler.pid" 2>/dev/null || true)
    [ -n "$pid" ] && kill "$pid" 2>/dev/null || true
  done
  sleep 1
  rm -rf "$tmp"
}
trap cleanup EXIT

start_server m "" ""
start_server c "unix://$tmp/m/s.sock" ""
start_server h "" "unix://$tmp/m/s.sock"
m=$tmp/m
ms=$m/xdg/rex-routines
h=$tmp/h
hs=$h/xdg/rex-routines
on_m=unix://$m/s.sock

echo "== the actions on m"
out=$(M do list_routines)
if has "$out" '"session":"gamma"'; then ok "list offers the projects option"; else fail "list: $out"; fi
check "add t1" M do add_routine --args "{\"name\":\"t1\",\"prompt\":\"hello \\\"world\\\" -x\",\"projects\":[{\"session\":\"alpha\",\"folder\":\"$m/a\"},{\"session\":\"beta\",\"folder\":\"$m/b\"}]}"
if [ "$(ls -l "$m/routines.json" | cut -c1-10)" = "-rw-------" ]; then ok "only you can read the file"; else fail "mode: $(ls -l "$m/routines.json")"; fi
refuse "a name is new in any case" "there is a routine t1 already" M do add_routine --args "{\"name\":\"T1\",\"prompt\":\"p\",\"projects\":[\"$m/a\"]}"
refuse "a schedule must parse" "want 5 fields" M do add_routine --args "{\"name\":\"t9\",\"prompt\":\"p\",\"projects\":[\"$m/a\"],\"schedule\":\"daily\"}"
refuse "a project needs a folder" "needs a session and a folder" M do add_routine --args '{"name":"t9","prompt":"p","projects":[{"session":"x"}]}'
check "run t1 in all its projects" M do run_routine --args '{"name":"t1","project":"*"}'
if wait_for 10 sh -c "'$rex' --autostart=false -S 'unix://$m/s.sock' capture -s alpha | tr -d '\\n' | grep -qF -- '$m/a|hello \"world\" -x'"; then
  ok "the alpha tab runs the agent in its folder with the prompt"
else fail "alpha: $(M capture -s alpha 2>&1)"; fi
if wait_for 10 sh -c "'$rex' --autostart=false -S 'unix://$m/s.sock' capture -s beta | grep -qF -- '$m/b|hello'"; then
  ok "the beta tab too"; else fail "beta: $(M capture -s beta 2>&1)"; fi
check "run t1 in beta only" M do run_routine --args '{"name":"t1","project":"beta"}'
refuse "an unknown project" "t1 has no project gamma" M do run_routine --args '{"name":"t1","project":"gamma"}'
refuse "an unknown routine" "No routine named nope" M do run_routine --args '{"name":"nope","project":"*"}'
refuse "without answers and without an app, the questions fail" "No answer" M do --timeout 20s run_routine

echo "== replace on m"
# Agents that say they are done (rd, rk) or that they work (rw). rd and rw have replace, rk has not.
M do add_routine --args - >/dev/null <<'EOF' && ok "add rd" || fail "add rd"
{"name":"rd","prompt":"p","replace":true,"projects":[{"session":"rs","folder":"/"}],
 "agent":"sh -c 'printf \"\\033]7501;state=done\\033\\\\\"; exec sleep 600' sh {prompt}"}
EOF
M do add_routine --args - >/dev/null <<'EOF' && ok "add rw" || fail "add rw"
{"name":"rw","prompt":"p","replace":true,"projects":[{"session":"rs","folder":"/"}],
 "agent":"sh -c 'printf \"\\033]7501;state=working\\033\\\\\"; exec sleep 600' sh {prompt}"}
EOF
M do add_routine --args - >/dev/null <<'EOF' && ok "add rk" || fail "add rk"
{"name":"rk","prompt":"p","projects":[{"session":"rs","folder":"/"}],
 "agent":"sh -c 'printf \"\\033]7501;state=done\\033\\\\\"; exec sleep 600' sh {prompt}"}
EOF
tabs() { M window ls -s rs --json | tr -d ' \n' | grep -o "\"label\":\"$1\"" | wc -l | tr -d ' '; }
for r in rd rw rk; do check "start $r" M do run_routine --args "{\"name\":\"$r\"}"; done
first=$(M window ls -s rs --json | tr -d ' \n' | grep -oE '"window_id":"[^"]*","label":"rd"')
sleep 2
for r in rd rw rk; do check "start $r again" M do run_routine --args "{\"name\":\"$r\"}"; done
if [ "$(tabs rd)" = 1 ] && ! M window ls -s rs --json | tr -d ' \n' | grep -qF "$first"; then
  ok "the new start of rd closes the tab whose agent is done"; else fail "rd tabs: $(M window ls -s rs)"; fi
if [ "$(tabs rw)" = 2 ]; then ok "a tab whose agent works stays"; else fail "rw tabs: $(M window ls -s rs)"; fi
if [ "$(tabs rk)" = 2 ]; then ok "without replace, the done tab stays"; else fail "rk tabs: $(M window ls -s rs)"; fi
for r in rd rw rk; do M do delete_routine --args "{\"name\":\"$r\"}" >/dev/null; done
M kill rs >/dev/null 2>&1 || true

echo "== the scheduler on m"
if [ "$(schedulers "$m")" = 1 ]; then ok "one scheduler runs"; else fail "schedulers: $(schedulers "$m")"; fi
if grep -qF "time zone Africa/Johannesburg" "$ms/scheduler.log"; then ok "it logs its start"; else fail "log: $(cat "$ms/scheduler.log")"; fi
check "a session c with its own tab" M new c --window first --json -- sleep 600
check "add t2, each minute" M do add_routine --args "{\"name\":\"t2\",\"prompt\":\"tick\",\"projects\":[\"$m/c\"],\"schedule\":\"* * * * *\"}"
if has "$(M do list_routines)" '"next":"'; then ok "list shows the next run"; else fail "no next run: $(M do list_routines)"; fi
once=$(TZ=Africa/Johannesburg date -d '+2 minutes' '+%Y-%m-%d %H:%M' 2>/dev/null || TZ=Africa/Johannesburg date -v+2M '+%Y-%m-%d %H:%M')
check "add t3, one start" M do add_routine --args "{\"name\":\"t3\",\"prompt\":\"once\",\"projects\":[\"$m/c\"],\"schedule\":\"$once\"}"
refuse "a one-time start in the past is refused" "has passed" M do add_routine --args "{\"name\":\"t4\",\"prompt\":\"p\",\"projects\":[\"$m/c\"],\"schedule\":\"2020-01-01 09:00\"}"
if wait_for 100 grep -qF "started t2" "$ms/scheduler.log"; then ok "t2 started on its schedule"; else fail "t2: $(cat "$ms/scheduler.log")"; fi
if wait_for 10 sh -c "'$rex' --autostart=false -S 'unix://$m/s.sock' capture -s c -w t2 | grep -qF -- '$m/c|tick'"; then
  ok "in the session named after its folder"; else fail "session c: $(M ls 2>&1)"; fi
active=$(M window ls -s c --json | tr -d ' \n' | sed 's/.*"active_window_id":"\([^"]*\)".*/\1/')
if M window ls -s c --json | tr -d ' \n' | grep -qF "\"window_id\":\"$active\",\"label\":\"first\""; then
  ok "the scheduled tab does not take the focus"; else fail "active window: $(M window ls -s c --json)"; fi
if wait_for 180 grep -qF "deleted t3" "$ms/scheduler.log" && grep -qF "started t3" "$ms/scheduler.log" && ! grep -qF '"t3"' "$m/routines.json"; then
  ok "t3 started once, then the scheduler deleted it"; else fail "t3: $(cat "$ms/scheduler.log")"; fi
if wait_for 10 sh -c "'$rex' --autostart=false -S 'unix://$m/s.sock' capture -s c -w t3 | grep -qF -- '$m/c|once'"; then
  ok "t3 ran its agent"; else fail "t3 tab: $(M window ls -s c --json)"; fi
out=$(M do pause_routine --args '{"name":"t2"}')
if has "$out" '"paused":true'; then ok "pause t2"; else fail "pause: $out"; fi
if has "$(M do list_routines)" '"next":"paused"'; then ok "list shows it paused"; else fail "list after pause"; fi
refuse "only a scheduled routine pauses" "t1 has no schedule" M do pause_routine --args '{"name":"t1"}'
out=$(M do schedule_routine --args '{"name":"t1","schedule":"0 7 * * 1-5"}')
if has "$out" '"schedule":"0 7 * * 1-5"' && has "$out" '07:00 Africa/Johannesburg'; then ok "schedule t1"; else fail "schedule: $out"; fi
refuse "a new schedule must parse" "Not changed: t1: cron schedule" M do schedule_routine --args '{"name":"t1","schedule":"7am"}'
out=$(M do schedule_routine --args '{"name":"t1","schedule":""}')
if has "$out" '"name":"t1"' && ! has "$out" '"schedule"' && ! grep -qF '0 7 * * 1-5' "$m/routines.json"; then ok "an empty schedule removes it"; else fail "unschedule: $out"; fi
out=$(M do edit_routine --args '{"name":"t1","new_name":"t1b","icon":"🧪"}')
if has "$out" '"name":"t1b"' && grep -qF '"t1b"' "$m/routines.json" && grep -qF '🧪' "$m/routines.json"; then
  ok "edit renames t1 and gives it an icon"; else fail "edit: $out"; fi
if grep -qF '"t1b"' "$ms/runs.json" && ! grep -qF '"t1"' "$ms/runs.json"; then ok "and moves its last start"; else fail "runs: $(cat "$ms/runs.json")"; fi
check "rename t1b back to t1" M do edit_routine --args '{"name":"t1b","new_name":"t1"}'
refuse "edit refuses a name that t2 has" "there is a routine t2 already" M do edit_routine --args '{"name":"t1","new_name":"T2"}'
pid=$(cat "$ms/scheduler.pid")
check "reload the config" M config reload
if wait_for 10 sh -c "[ \"\$(cat '$ms/scheduler.pid')\" != '$pid' ] && ! kill -0 $pid 2>/dev/null"; then
  ok "a reload replaces the scheduler"; else fail "after reload: old $pid, new $(cat "$ms/scheduler.pid")"; fi
if wait_for 10 sh -c "[ \"\$(ps -eo args | grep -F -- '$m/config/rex-routines/scheduler.lua' | grep -v grep | wc -l | tr -d ' ')\" = 1 ]"; then
  ok "and one scheduler runs"; else fail "schedulers after reload: $(schedulers "$m")"; fi
before=$(cat "$ms/scheduler.pid")
RR_DIR=$m RR_REX=$rex RR_HOST="" REX_SERVER=unix://$m/s.sock XDG_STATE_HOME=$m/xdg "$rex" config check "$m/config/init.lua" >/dev/null 2>&1 || true
sleep 3
if [ "$(cat "$ms/scheduler.pid")" = "$before" ] && [ "$(schedulers "$m")" = 1 ]; then
  ok "rex config check leaves the scheduler alone"; else fail "config check changed the scheduler"; fi
out=$(cd "$m/config" && RR_DIR=$m RR_REX=$rex RR_HOST="" REX_SERVER=unix://$m/s.sock XDG_STATE_HOME=$m/xdg "$rex" --autostart=false do "$m/config/init.lua" --action list_routines 2>&1 || true)
sleep 3
if has "$out" '"name":"t1"' && [ "$(cat "$ms/scheduler.pid")" = "$before" ] && [ "$(schedulers "$m")" = 1 ]; then
  ok "rex do with the config leaves the scheduler alone"; else fail "rex do with the config: $out; $(schedulers "$m") schedulers"; fi
M config reload >/dev/null 2>&1 & r1=$!
M config reload >/dev/null 2>&1 & r2=$!
wait $r1 $r2 || true
sleep 3
if [ "$(schedulers "$m")" = 1 ]; then ok "two reloads at the same time leave one scheduler"; else fail "$(schedulers "$m") schedulers after two reloads"; fi
touch "$m/no-scheduler"
check "reload with scheduler = false" M config reload
if wait_for 10 sh -c "[ \"\$(ps -eo args | grep -F -- '$m/config/rex-routines/scheduler.lua' | grep -v grep | wc -l | tr -d ' ')\" = 0 ]" && [ ! -e "$ms/scheduler.pid" ]; then
  ok "it stops the scheduler"; else fail "scheduler = false: $(schedulers "$m") schedulers"; fi
rm "$m/no-scheduler"
check "reload with the scheduler again" M config reload
if wait_for 10 sh -c "[ \"\$(ps -eo args | grep -F -- '$m/config/rex-routines/scheduler.lua' | grep -v grep | wc -l | tr -d ' ')\" = 1 ]"; then
  ok "it starts one"; else fail "$(schedulers "$m") schedulers"; fi
touch "$m/no-setup"
check "reload without setup{}" M config reload
if wait_for 45 sh -c "[ \"\$(ps -eo args | grep -F -- '$m/config/rex-routines/scheduler.lua' | grep -v grep | wc -l | tr -d ' ')\" = 0 ]"; then
  ok "the scheduler stops on its own"; else fail "without setup: $(schedulers "$m") schedulers"; fi
rm "$m/no-setup"
check "reload with setup{} again" M config reload
if wait_for 10 sh -c "[ \"\$(ps -eo args | grep -F -- '$m/config/rex-routines/scheduler.lua' | grep -v grep | wc -l | tr -d ' ')\" = 1 ]"; then
  ok "and one scheduler runs again"; else fail "$(schedulers "$m") schedulers"; fi
if grep -qxE 'running: [0-9]+ timers?; Ctrl-C to stop|Error: interrupted' "$ms/scheduler.log"; then
  fail "the log has lines of the rex CLI: $(cat "$ms/scheduler.log")"
elif ls "$ms"/stderr.* >/dev/null 2>&1; then
  fail "a filter left its pipe: $(ls "$ms")"
else
  ok "after the reloads, the log has no lines of the rex CLI"
fi
M do add_routine --args "{\"name\":\"t5\",\"prompt\":\"p\",\"projects\":[\"$m/a\"]}" >/dev/null 2>&1 & a1=$!
M do add_routine --args "{\"name\":\"t6\",\"prompt\":\"p\",\"projects\":[\"$m/b\"]}" >/dev/null 2>&1 & a2=$!
wait $a1 $a2 || true
if grep -qF '"t5"' "$m/routines.json" && grep -qF '"t6"' "$m/routines.json"; then
  ok "two adds at the same time both stay"; else fail "two adds: $(cat "$m/routines.json")"; fi
check "delete t5" M do delete_routine --args '{"name":"t5"}'
check "delete t6" M do delete_routine --args '{"name":"t6"}'

echo "== the routines view on m"
view_has() { M capture -s routines -w Routines 2>/dev/null | grep -qF -- "$1"; }
routines_tabs() { M window ls -s routines --json | tr -d ' \n' | grep -o '"label":"Routines"' | wc -l | tr -d ' '; }
check "a tab t1 whose agent waits for you" M window new -s alpha t1 --json -- sh -c 'printf "\033]7501;state=blocked:kind=permission\033\\\\"; exec sleep 600'
check "show the routines" M do show_routines
if wait_for 15 view_has "scheduler running"; then ok "the view opens in the session routines"; else fail "view: $(M capture -s routines -w Routines 2>&1)"; fi
if view_has "NEEDS YOU" && view_has "LAST 24 HOURS"; then
  ok "it shows the routines in groups"; else fail "view: $(M capture -s routines -w Routines 2>&1)"; fi
if wait_for 10 view_has "It waits: permission" && view_has "waiting "; then ok "it shows the status of the newest t1 tab"; else fail "status: $(M capture -s routines -w Routines 2>&1)"; fi
check "show the routines again" M do show_routines
if [ "$(routines_tabs)" = 1 ]; then ok "a second Show Routines adds no tab"; else fail "$(routines_tabs) Routines tabs"; fi
routines_tab() { M window ls -s routines --json | tr -d ' \n' | grep -oE '"window_id":"[^"]*","label":"Routines"'; }
before=$(routines_tab)
check "reload the config for the view" M config reload
check "show the routines after the reload" M do show_routines
if [ "$(routines_tabs)" = 1 ] && [ "$(routines_tab)" != "$before" ] && wait_for 15 view_has "scheduler running"; then
  ok "after a reload, Show Routines replaces the view"; else fail "after reload: $(routines_tabs) tabs; before $before, now $(routines_tab)"; fi
if wait_for 5 sh -c "[ \"\$(ls '$ms' | grep -c '^keys\.')\" = 1 ]"; then ok "the old view removed its FIFO"; else fail "FIFOs: $(ls "$ms")"; fi
view_block=$(M window ls -s routines --json | tr -d ' \n' | grep -oE '"label":"Routines","focused_block_id":"[^"]*"' | sed 's/.*:"//; s/"$//')
M block call -s routines -b "$view_block" resize '{"columns":80,"rows":10}' >/dev/null
if wait_for 10 view_has "▼"; then ok "in a small tab, the routines scroll"; else fail "small: $(M capture -s routines -w Routines 2>&1)"; fi
M block call -s routines -b "$view_block" resize '{"columns":80,"rows":40}' >/dev/null
press() { M block call -s routines -b "$view_block" write "{\"data\":\"$1\"}" >/dev/null; }
starts() { M window ls -s alpha --json | tr -d ' \n' | grep -o '"label":"t1"' | wc -l | tr -d ' '; }
press '\u001b[B'
if wait_for 5 view_has "⏎  open" && view_has "by hand only · last"; then
  ok "↓ selects t1 and shows its details"; else fail "after ↓: $(M capture -s routines -w Routines 2>&1)"; fi
M window focus -s alpha 1 >/dev/null
press '\r'
if wait_for 10 view_has "The tab of t1 is the active tab" && active_label=$(M window ls -s alpha --json | tr -d ' \n') \
  && printf '%s' "$active_label" | grep -qF "\"window_id\":\"$(printf '%s' "$active_label" | sed 's/.*"active_window_id":"\([^"]*\)".*/\1/')\",\"label\":\"t1\""; then
  ok "Enter makes the tab of t1 active"; else fail "after Enter: $(M capture -s routines -w Routines 2>&1)"; fi
had=$(starts)
press 'r'
if wait_for 5 view_has "Run t1 now? Press R again." && [ "$(starts)" = "$had" ]; then
  ok "R asks first"; else fail "after R: $(M capture -s routines -w Routines 2>&1)"; fi
sleep 1
press 'r'
if wait_for 15 view_has "Started t1." && [ "$(starts)" = $((had + 1)) ]; then
  ok "the second R runs t1"; else fail "after R R: $(starts) tabs, had $had; $(M capture -s routines -w Routines 2>&1)"; fi
sleep 1
had=$(starts)
press 'rrrr'
sleep 0.2
press 'r'
sleep 3
if [ "$(starts)" = "$had" ]; then ok "a held R does not start it"; else fail "after rrrr: $(starts) tabs, had $had"; fi
press '\u001b[F'
press 'p'
if wait_for 10 view_has "Resumed t2."; then
  ok "P resumes the paused t2"; else fail "after P: $(M capture -s routines -w Routines 2>&1)"; fi
M do pause_routine --args '{"name":"t2","paused":true}' >/dev/null
check "add t7, whose folder is not there" M do add_routine --args '{"name":"t7","prompt":"p","projects":[{"session":"alpha","folder":"/no/such/folder"}]}'
check "run t7" M do run_routine --args '{"name":"t7"}'
if wait_for 15 view_has "✕ 1 failed" && view_has "/no/such/folder"; then
  ok "a tab that could not start its agent shows as failed, with the reason"; else fail "t7: $(M capture -s routines -w Routines 2>&1)"; fi
M do delete_routine --args '{"name":"t7"}' >/dev/null
press 'o'
if wait_for 5 view_has "in file order" && [ "$(cat "$ms/view-order" 2>/dev/null)" = file ]; then
  ok "O changes the order, and the view keeps it"; else fail "order: $(M capture -s routines -w Routines 2>&1)"; fi

echo "== host mode: c keeps nothing and runs everything on m"
if [ ! -e "$tmp/c/xdg/rex-routines/scheduler.pid" ]; then ok "c runs no scheduler"; else fail "c started a scheduler"; fi
out=$(C do list_routines)
if has "$out" '"name":"t1"' && has "$out" '"name":"t2"'; then ok "c lists the routines of m"; else fail "c list: $out"; fi
check "c adds t3 on m" C do add_routine --args "{\"name\":\"t3\",\"prompt\":\"from c\",\"projects\":[{\"session\":\"delta\",\"folder\":\"$m/a\"}]}"
if grep -qF '"t3"' "$m/routines.json" && [ ! -e "$tmp/c/routines.json" ]; then ok "t3 is in the file of m"; else fail "t3 file"; fi
check "c runs t3 on m" C do run_routine --args '{"name":"t3"}'
if wait_for 10 sh -c "'$rex' --autostart=false -S 'unix://$m/s.sock' capture -s delta | grep -qF -- '$m/a|from c'"; then
  ok "the tab opens on m"; else fail "delta: $(M ls 2>&1)"; fi
if C ls --json | grep -qF '"delta"'; then fail "the tab opened on c"; else ok "and not on c"; fi
if grep -qF '"t3"' "$ms/runs.json"; then ok "m records the start"; else fail "no run record of t3: $(cat "$ms/runs.json")"; fi
refuse "an error on m reaches c" "No routine named nope" C do run_routine --args '{"name":"nope","project":"*"}'
out=$(C do schedule_routine --args '{"name":"t3","schedule":"@daily","tz":"UTC"}')
if has "$out" '00:00 UTC' && grep -qF '"@daily"' "$m/routines.json"; then ok "c schedules t3 on m"; else fail "c schedule: $out"; fi
check "c edits t3 on m" C do edit_routine --args '{"name":"t3","icon":"🚀","prompt":"from c, edited"}'
if grep -qF '🚀' "$m/routines.json" && grep -qF 'from c, edited' "$m/routines.json"; then ok "the edit is in the file of m"; else fail "c edit"; fi
out=$(C do pause_routine --args '{"name":"t2","paused":false}')
if has "$out" '"paused":false'; then ok "c resumes t2"; else fail "resume: $out"; fi
check "c deletes t3" C do delete_routine --args '{"name":"t3"}'
check "c shows the routines" C do show_routines
if [ "$(routines_tabs)" = 1 ] && ! C ls --json | grep -qF '"routines"'; then ok "the view of m, not a new one on c"; else fail "c view: $(routines_tabs) tabs on m; c: $(C ls --json)"; fi
if grep -qF '"t3"' "$m/routines.json"; then fail "t3 still in the file"; else ok "t3 is gone"; fi
if grep -qF '"t3"' "$ms/runs.json"; then fail "the run record of t3 stays: $(cat "$ms/runs.json")"; else ok "and its run record"; fi

echo "== hosts mode: h keeps its own routines, and reaches those of m"
if [ "$(schedulers "$h")" = 1 ]; then ok "h runs its own scheduler"; else fail "$(schedulers "$h") schedulers on h"; fi
check "add h1 on h" H do add_routine --args "{\"name\":\"h1\",\"prompt\":\"own\",\"projects\":[{\"session\":\"eta\",\"folder\":\"$h/a\"}]}"
if grep -qF '"h1"' "$h/routines.json" && ! grep -qF '"h1"' "$m/routines.json"; then ok "without a host, it stays on h"; else fail "h1: $(cat "$h/routines.json")"; fi
out=$(H do list_routines)
if has "$out" '"name":"h1"' && has "$out" '"name":"t2"' && has "$out" '"host":"local"' && has "$out" "\"host\":\"$on_m\""; then
  ok "h lists the routines of both"; else fail "h list: $out"; fi
out=$(H do list_routines host=local)
if has "$out" '"name":"h1"' && ! has "$out" '"name":"t2"'; then ok "or only its own"; else fail "h list local: $out"; fi
check "h adds h2 on m, each minute" H do add_routine --args "{\"name\":\"h2\",\"prompt\":\"moves\",\"projects\":[{\"session\":\"theta\",\"folder\":\"$m/a\"}],\"schedule\":\"* * * * *\",\"icon\":\"🚀\",\"host\":\"$on_m\"}"
if grep -qF '"h2"' "$m/routines.json" && ! grep -qF '"h2"' "$h/routines.json"; then ok "h2 is in the file of m"; else fail "h2 file"; fi
check "h runs h2 by its name" H do run_routine --args '{"name":"h2","project":"*"}'
if wait_for 10 sh -c "'$rex' --autostart=false -S '$on_m' capture -s theta | grep -qF -- '$m/a|moves'" && ! H ls --json | grep -qF '"theta"'; then
  ok "its tab opens on m"; else fail "theta: $(M ls 2>&1)"; fi
check "h runs h1 by its name" H do run_routine --args '{"name":"h1","project":"*"}'
if wait_for 10 sh -c "'$rex' --autostart=false -S 'unix://$h/s.sock' capture -s eta | grep -qF -- '$h/a|own'" && ! M ls --json | grep -qF '"eta"'; then
  ok "its tab opens on h"; else fail "eta: $(H ls 2>&1)"; fi
refuse "an unknown host" "No host nope in the setup" H do run_routine --args '{"name":"h1","host":"nope"}'
check "a routine h1 on m too" M do add_routine --args "{\"name\":\"h1\",\"prompt\":\"p\",\"projects\":[\"$m/a\"]}"
refuse "a name on both needs a host" "h1 is on local and $on_m: give the host too" H do delete_routine --args '{"name":"h1"}'
refuse "a move to a machine that has the name" "Not moved: there is a routine h1 on $on_m already" H do edit_routine --args "{\"name\":\"h1\",\"host\":\"local\",\"new_host\":\"$on_m\"}"
if grep -qF '"h1"' "$h/routines.json"; then ok "which leaves h1 on h"; else fail "h1 is gone from h"; fi
check "with the host, h deletes the h1 of m" H do delete_routine --args "{\"name\":\"h1\",\"host\":\"$on_m\"}"
if grep -qF '"h1"' "$h/routines.json" && ! grep -qF '"h1"' "$m/routines.json"; then ok "and only that one"; else fail "h1 after the delete"; fi
out=$(H do edit_routine --args "{\"name\":\"h2\",\"new_host\":\"local\",\"projects\":[{\"session\":\"theta\",\"folder\":\"$h/b\"}]}")
if has "$out" '"host":"local"' && grep -qF '"h2"' "$h/routines.json" && ! grep -qF '"h2"' "$m/routines.json"; then
  ok "h2 moves to h"; else fail "move: $out"; fi
if has "$(tr -d ' \n' <"$h/routines.json")" '"schedule":"*****"' && grep -qF '🚀' "$h/routines.json" && ! has "$(cat "$h/routines.json")" '"next"'; then
  ok "with its schedule and its icon"; else fail "moved h2: $(cat "$h/routines.json")"; fi
if wait_for 100 grep -qF "started h2" "$hs/scheduler.log"; then ok "the scheduler of h starts it"; else fail "h2 on h: $(cat "$hs/scheduler.log")"; fi
if wait_for 10 sh -c "'$rex' --autostart=false -S 'unix://$h/s.sock' capture -s theta | grep -qF -- '$h/b|moves'"; then
  ok "in its new folder on h"; else fail "theta on h: $(H ls 2>&1)"; fi
check "pause h2" H do pause_routine --args '{"name":"h2"}'
check "move h2 back to m" H do edit_routine --args "{\"name\":\"h2\",\"new_host\":\"$on_m\"}"
if has "$(M do list_routines)" '"next":"paused"' && ! grep -qF '"h2"' "$h/routines.json"; then ok "a paused routine stays paused"; else fail "h2 back on m: $(M do list_routines)"; fi
check "h shows its own routines" H do show_routines host=local
if H ls --json | grep -qF '"routines"'; then ok "in a view on h"; else fail "no view on h: $(H ls)"; fi
check "h shows the routines of m" H do show_routines --args "{\"host\":\"$on_m\"}"
if [ "$(routines_tabs)" = 1 ]; then ok "in the view of m"; else fail "$(routines_tabs) Routines tabs on m"; fi

echo "== a host that connects and then hangs"
cat >"$tmp/slow-rex" <<EOF
#!/bin/sh
case "\$*" in *"$on_m"*) exec sleep 60 ;; esac
exec "$rex" "\$@"
EOF
chmod +x "$tmp/slow-rex"
cat >"$tmp/slow.lua" <<EOF
rex.action = (function(define) return function(a)
  if a.name == "list_routines" then a.name = "list_slow" define(a) end
end end)(rex.action)
assert(loadfile("$repo/init.lua"))().setup{ file = "$h/routines.json", rex = "$tmp/slow-rex", hosts = { "$on_m" } }
local r = assert(rex.invoke("list_slow"))
return { own = r.routines[1].name, err = r.no_answer[1].err }
EOF
began=$(date +%s)
out=$(H do "$tmp/slow.lua" 2>&1 || true)
took=$(($(date +%s) - began))
if has "$out" '"own":"h1"' && has "$out" "no answer in 10 seconds" && [ "$took" -lt 20 ]; then
  ok "h still lists its own routines"; else fail "a slow m, after $took s: $out"; fi

echo "== the scheduler stops with its server"
pid=$(cat "$ms/scheduler.pid")
kill "$(cat "$m/server.pid")"
if wait_for 400 sh -c "! kill -0 $pid 2>/dev/null"; then ok "the scheduler stopped"; else fail "the scheduler still runs"; fi
out=$(H do list_routines)
if has "$out" '"name":"h1"' && has "$out" '"no_answer":[{'; then ok "without m, h lists its own routines and says that m gave no answer"; else fail "h without m: $out"; fi
check "and h runs its own" H do run_routine --args '{"name":"h1","project":"*","host":"local"}'
refuse "but not by the name alone, which m can have too" "h1 is on local, but it can be on $on_m too" H do delete_routine --args '{"name":"h1"}'
refuse "a routine of m is not found, with the reason" "Not searched: $on_m" H do run_routine --args '{"name":"t2"}'

[ "$failed" = 0 ] && echo "all passed" || { echo "some failed"; echo "--- m server log"; tail -20 "$m/server.log"; exit 1; }
