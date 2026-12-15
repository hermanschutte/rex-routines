# rex-routines

Saved prompts for coding agents in [Rex](https://www.superlogical.com/rex). A routine has a name, a first prompt
and one or more projects. When it starts, it opens a tab in the Rex session of each project and runs your agent
there with the prompt. Start a routine from the command palette, or give it a schedule and it starts on its own.

For example, `morning-triage` runs `/morning-triage` in two projects at 07:00 on weekdays, and `seo-check` runs
`/seo-check` in three projects when you choose it.

## Install

```sh
git clone https://github.com/hermanschutte/rex-routines ~/.config/rex/rex-routines
```

Add this line to `~/.config/rex/init.lua`, then run `rex config reload`:

```lua
require("rex-routines").setup{}
```

The actions are in the command palette, under Routines. To start a routine with a key:

```lua
require("rex-routines").setup{ key = "shift+cmd+r" }
```

To update, run `git pull` in `~/.config/rex/rex-routines` and reload the config.

Tested with the Rex servers of Rex for Mac 1.0.1 and Rex 1.0.1 on Linux. A Rex server on Windows does not work: the
plugin starts programs through `sh`. Schedules with a time zone need `zdump`, which macOS and most Linux systems have.

## Routines

**Add Routine…** asks for a name, the projects, the first prompt and a [cron schedule](#schedules). It offers the
projects of your other routines and of the `projects` option, and **Other Folder…** for a new one. **Schedule
Routine…** changes the schedule later. The routines are in
`~/.config/rex/routines.json`, and you can also change that file:

```json
[
  {
    "name": "morning-triage",
    "prompt": "/morning-triage",
    "projects": [
      { "session": "app", "folder": "~/code/app" },
      { "session": "api", "folder": "~/code/api" }
    ],
    "schedule": "0 7 * * 1-5",
    "tz": "Europe/Berlin"
  }
]
```

| Field | | |
| --- | --- | --- |
| `name` | required | Unique in any case. It names the tab, and Claude Code's session. |
| `prompt` | required | The first prompt, such as `/morning-triage` or `Check the open pull requests`. |
| `projects` | required | Each has a `folder` and a `session`: the label of a Rex session. A routine opens a tab in that session, and makes the session when there is none. |
| `schedule` | none | A cron line. Without one, the routine starts only when you start it. |
| `tz` | the `tz` option | The time zone of the schedule, such as `America/New_York`. Without it, the server's own. |
| `agent` | the `agent` option | The command that runs in each tab. See [Agents](#agents). |
| `paused` | `false` | `true` stops the schedule. You can still start the routine yourself. |
| `icon` | none | An emoji or a short text before the name in the [routines view](#the-routines-view). |
| `color` | by place | The color of the routine in the routines view: `yellow`, `blue`, `cyan`, `green`, `magenta` or `red`. These are the colors of your terminal theme. |

A routine starts the agent in a new tab each time. It does not close earlier tabs or wait for the agent to finish.
Every user of the machine can see the prompt with `ps` while the agent runs, so keep secrets out of it.

## Schedules

`setup{}` starts the scheduler each time the Rex server loads its config. It is a `rex do` script that runs in the
background, because `init.lua` cannot use timers. Every 30 seconds it reads the routines file and starts each routine
whose schedule came due. When a time passes while the machine sleeps or the server is off, the routine starts once
when the scheduler is back. A scheduled routine opens its tabs without making them active, so it does not get your
keys. A config reload restarts the scheduler, and it stops when the server stops. A reload stops it when the config
has `host` or `scheduler = false`, and within 30 seconds when the config no longer calls `setup{}`.

Schedules run only while the Rex server runs. A laptop that sleeps starts its routines late. For runs on time, keep
the routines on a machine that stays on, and use it from your laptop with the [`host`](#use-a-routine-machine) option.

A schedule is a cron line of five fields: minute, hour, day of month, month and day of week. Each field is `*`, a
number, a range `1-5`, a list `1,15` or a step `*/15`. Months and days also take names (`JAN`, `MON`). The shorthands
are `@hourly`, `@daily`, `@weekly`, `@monthly` and `@yearly`. Some examples:

| Schedule | Starts |
| --- | --- |
| `0 7 * * 1-5` | 07:00 on weekdays |
| `30 8 * * MON` | 08:30 on Mondays |
| `0 */4 * * *` | every 4 hours |
| `0 9 1 * *` | 09:00 on the first day of each month |

When the day of month or the day of week starts with `*`, a day must match both fields, so `0 7 */2 * *` starts on
odd days. Otherwise a day must match one of them: `0 7 1 * MON` starts on the first of the month and on each Monday.
This is how Vixie cron and cronie work.

When daylight saving time starts, a time that does not exist that day is skipped. When it ends, a time that occurs
twice starts the routine once.

The scheduler writes what it starts, and each problem, to `~/.local/state/rex-routines/scheduler.log`
(`$XDG_STATE_HOME/rex-routines` when you set `XDG_STATE_HOME`).

## Agents

The agent is a shell command that runs in the project's folder. `{prompt}` is the prompt and `{name}` is the routine's
name, each as one argument. When the command has no `{prompt}`, the prompt goes last. The default is:

```
claude --name {name} -- {prompt}
```

Set a different default with the `agent` option, or a command for one routine with its `agent` field:

```lua
require("rex-routines").setup{ agent = "codex {prompt}" }
```

Rex runs the command in the login environment of your shell, so it finds the programs of your own tabs.

## The routines view

**Show Routines** opens the tab Routines in the session `routines`, or goes to it when it is open. After a config
reload, it opens a new view in place of the old one. The view shows each routine with its schedule in words, its next
start and its last start. When the tabs of a routine have an agent that reports its status to Rex, the view also
shows that status. Claude Code reports its status. The view draws again every 5 seconds.

```
  Routines                                                    Tue 15 Dec 10:00
  4 routines · 2 running · next 🔎 review in 30m
  ────────────────────────────────────────────────────────────────────────────

  ▍ 🧹 triage                                                       ◐ working
  ▍    daily 07:00 · next in 21h 0m (tomorrow 07:00)
  ▍    last today 09:00 by hand

  ▍ 🔎 review                                        ● needs you · permission
  ▍    */30 9-17 * * 1-5 · next in 30m (today 10:30) · last Sun 13 Dec 10:00
```

The status is one of `● needs you` (with `permission`, `question` or `auth`), `✕ error`, `◐ working`, `✓ done` and
`○ idle`. A routine with more than one tab shows the status that needs you most. Give a routine an `icon`
and a `color` in the routines file to find it fast. To open the view with a key, add this line after `setup{}`:

```lua
rex.bind("shift+cmd+o", "show_routines")
```

Run Routine and the scheduler write the last start of each routine to `runs.json`, next to the scheduler log.
Delete Routine removes the record.

## Use a routine machine

With `host`, the routines are on another Rex server, such as a Linux box that is always on. The actions ask their
questions on this machine, then run on the host. The tabs open there, and the schedules run there.

On the host, in its `~/.config/rex/init.lua`:

```lua
require("rex-routines").setup{ tz = "Europe/Berlin" }
```

On your laptop, with the host's label from `rex hosts`:

```lua
require("rex-routines").setup{ host = "devbox", key = "shift+cmd+r" }
```

Rex for iOS runs an action on the server of the session you are in, from that server's config. In a session on the
host, the iPhone and the iPad get the same actions and the same routines.

## Actions

| Action | Arguments | |
| --- | --- | --- |
| `run_routine` | `name`, `project` | Run Routine…: start a routine. `project` is the session of one project, or `*` for all. |
| `add_routine` | `name`, `projects`, `prompt`, `schedule`, `tz`, `agent`, `icon`, `color` | Add Routine…. A project can also be a folder alone: its session is then the folder's name. |
| `delete_routine` | `name` | Delete Routine…. The tabs it started keep running. |
| `schedule_routine` | `name`, `schedule`, `tz` | Schedule Routine…: give a routine a schedule, or change it. An empty `schedule` removes it. |
| `pause_routine` | `name`, `paused` | Pause or Resume Routine…: without `paused`, it changes the routine to the other state. |
| `show_routines` | | Show Routines: open the [routines view](#the-routines-view). |
| `list_routines` | | Every routine with its next run, and the projects that Add Routine offers. |

An action asks only for what its arguments leave out, so scripts and agents can use them with `rex do`:

```sh
rex do add_routine --args '{"name": "deps", "prompt": "/update-deps", "projects": ["~/code/app"], "schedule": "0 6 * * MON"}'
rex do run_routine name=deps
rex do list_routines
```

## Options

All are optional.

| Option | Default | |
| --- | --- | --- |
| `file` | `~/.config/rex/routines.json` | The routines file. |
| `agent` | `claude --name {name} -- {prompt}` | The agent of routines without their own. |
| `tz` | the server's time zone | The time zone of schedules without their own. |
| `projects` | none | A list of `{ session = "...", folder = "..." }` for Add Routine, or a function that returns one. With `host`, set it on the host: Add Routine offers the host's projects. |
| `key` | none | A key for Run Routine, such as `"shift+cmd+r"`. |
| `host` | none | Keep the routines on that Rex host, and start them there. |
| `scheduler` | `true` | `false`: no schedules on this server. |
| `rex` | found | The `rex` program. The plugin looks where Rex installs it. |

## Tests

```sh
TZ=America/New_York rex do tests/run.lua   # unit tests
tests/integration.sh                       # two Rex servers of its own; about three minutes
```

## Credits

`cron.lua`, `clock.lua` and their tests come from
[rex-agent-scheduler](https://github.com/jamespatedev/rex-agent-scheduler) by James Pate, under the MIT License.

## License

MIT. See [LICENSE](LICENSE).
