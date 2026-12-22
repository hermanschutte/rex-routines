# rex-routines

Stop typing the same prompt into the same projects every morning. A routine for [Rex](https://www.superlogical.com/rex)
keeps the prompt and the projects. When it starts, it opens a tab in the Rex session of each project and runs your
coding agent there with the prompt. Start a routine from the command palette or with a key, or give it a cron
schedule and it starts on its own. Give it a date and time, and it starts once, then goes away.

For example, `morning-triage` runs `/morning-triage` in two projects at 07:00 on weekdays, `seo-check` runs
`/seo-check` in three projects when you choose it, and `deploy-check` looks at Monday's release on Wednesday at
09:00, also when you closed every tab since Monday.

**Show Routines** shows which agents wait for you, which failed, which work and what starts next. Go to a routine's
tab, run it or pause it from there:

![The routines view: routines in groups, such as Needs you, Failed, Working and Next, with the selected routine open](docs/routines-view.png)

## What you need

- Rex 1.0.1: Rex for Mac, or the Rex server on Linux. A Rex server on Windows does not work, because the plugin
  starts programs through `sh`.
- A coding agent with a command line. The default is [Claude Code](https://claude.com/claude-code): the `claude`
  command must be on the `PATH` of your shell. For another agent, see [Agents](#agents).
- `zdump`, for schedules with a time zone. macOS and most Linux systems have it.
- For the statuses in the routines view: an agent that reports its status to Rex. Claude Code does. With an
  agent that does not, the view shows the schedules and the starts, but no status.

## Install

Give your coding agent this prompt, and it installs the plugin for you:

```
Install the Rex plugin rex-routines. Follow "Steps for agents" in
https://github.com/hermanschutte/rex-routines/blob/main/README.md
```

Or install it yourself:

1. Get the plugin:

   ```sh
   git clone https://github.com/hermanschutte/rex-routines ~/.config/rex/rex-routines
   ```

2. Add this line to `~/.config/rex/init.lua`. Make the file if you do not have one.

   ```lua
   require("rex-routines").setup{ key = "shift+cmd+r" }
   ```

   `key` is optional. It starts **Run Routine…**. Use any key that Rex does not use for something else.

3. Load the new config:

   ```sh
   rex config reload
   ```

4. Open the command palette and type `routine`. You see **Add Routine…**, **Run Routine…**, **Show Routines** and the
   other actions of the Routines group.

To update, run `git -C ~/.config/rex/rex-routines pull`, then `rex config reload`.

### Steps for agents

Do these steps in order. When a step fails, stop and tell the user what failed. Change only what a step says: do
not change other lines of the user's Rex config, and do not add, change or delete routines.

1. Find the `rex` command with `command -v rex`. When there is none, use the first of these that exists:
   `$REX_BIN_DIR/rex`; on macOS
   `~/Library/Application Support/com.superlogical.rex/RexServer/Versions/Current/Rex Server.app/Contents/MacOS/rex`;
   on Linux `~/.local/bin/rex`. When none exists, stop: the user must install [Rex](https://www.superlogical.com/rex)
   first. Below, `rex` is the path that you found.
2. Run `rex config check`. Its `path:` line is the user's config file, and the folder of that file is the config
   folder. When the next line is `exists: no`, you make the file in step 4.
3. Put the plugin in the folder `rex-routines` of the config folder:
   - When that folder does not exist: `git clone https://github.com/hermanschutte/rex-routines "<config folder>/rex-routines"`.
   - When it exists and `git -C "<config folder>/rex-routines" remote get-url origin` is this repository:
     `git -C "<config folder>/rex-routines" pull --ff-only`.
   - Otherwise, stop and ask the user.
4. When the config file has no `require("rex-routines")`, ask the user which key starts Run Routine, and suggest
   `shift+cmd+r` on a Mac. Then add this line at the end of the file, before a last `return` if the file has one.
   Leave out `key = ...` when the user wants no key. When the file has the line, do not change it.

   ```lua
   require("rex-routines").setup{ key = "shift+cmd+r" }
   ```

5. Run `rex config check`. It must exit with status 0. When it does not, show its output to the user, and stop.
6. Run `rex config reload`.
7. Check the install: `rex actions` lists `run_routine`, `add_routine` and `edit_routine`, and
   `rex do list_routines` prints JSON with a `routines` field.
8. Check the programs that routines use, and tell the user about each one that is missing: `command -v claude`
   (Claude Code, the default agent) and `command -v zdump` (for time zones).
9. Tell the user that the actions are in the command palette under Routines, and that **Add Routine…** makes the
   first routine. Point to [Your first routine](#your-first-routine).

When the user wants the routines on another machine, or on two machines, follow
[Use a routine machine](#use-a-routine-machine) and do these steps on both machines. To update an install, do steps 1,
2, 3, 5 and 6.

## Your first routine

1. Open the command palette and choose **Add Routine…**. It asks six questions:

   - **New routine**: a name, such as `morning-triage`. Each routine has a different name, in any case. The name
     is also the label of the tabs that the routine opens.
   - **Projects of morning-triage**: the folders the agent works in. For your first routine, it asks for a
     **Folder** (such as `~/code/app`) and a **Session**: the label of the Rex session for that folder. The folder's
     name is the default. For the next routines, it shows the projects of your other routines. Pick one or more,
     then choose **Use these projects**. Choose **Other Folder…** to add a new one.
   - **First prompt of morning-triage**: what the agent gets first, such as `/morning-triage` or `Check the open
     pull requests`.
   - **Cron schedule of morning-triage**: when it starts on its own, such as `0 7 * * 1-5` for 07:00 on weekdays,
     or a date and time such as `2026-12-24 09:00` for one start. Leave it empty to start the routine only when you
     choose it. See [Schedules](#schedules).
   - **Model of morning-triage**: the model that the agent uses. **Default** is the default model of Claude Code. Pick
     another one, or choose **Other Model…** to type its name. See [Models](#models).
   - **Icon of morning-triage**: the icon of the routine in the routines view. Pick an emoji from the list, or type
     a word such as `tests` to find one. Choose **Other Icon…** to type your own emoji or short text, or **No Icon**.

2. Choose **Run Routine…**, or press your key, and pick the routine. When it has more than one project, choose
   **All N projects** or one project. In each project's session, the routine opens a new tab and starts the agent
   with the prompt. When there is no session with that label, the routine makes one.

3. Choose **Show Routines** to see all your routines in one tab.

To change a routine later:

| Action | What it does |
| --- | --- |
| **Edit Routine…** | Changes the name, the projects, the first prompt, the schedule, the model, the icon or the color of a routine, or turns **Replace Done Tabs** on or off. Pick the routine, then what to change. Each item shows its current value. |
| **Schedule Routine…** | Gives a routine a schedule, or changes it. An empty schedule removes it. |
| **Pause or Resume Routine…** | Stops the schedule of a routine, or starts it again. You can still start the routine yourself. |
| **Delete Routine…** | Removes a routine. The tabs it started keep running. |

To change the time zone or the agent of a routine, change the [routines file](#the-routines-file). To run some
routines on your laptop and others on a machine that stays on, see [Routines on two machines](#routines-on-two-machines).

## The routines view

**Show Routines** opens the tab Routines in the session `routines`. When the view is open, it goes to it. After a
config reload, it opens a new view in place of the old one. The view reads the routines file again every 5 seconds,
so a change to the file shows without a reload.

The view puts the routines in groups, with the ones that need you first:

| Group | Routines |
| --- | --- |
| `● NEEDS YOU` | The agent waits for you. The routine that waits longest comes first. |
| `✕ FAILED` | The routine could not start, for example because its folder or its agent is not there, or its agent reports an error. |
| `◐ WORKING` | The agent works. |
| `NEXT` | Did not start in the last 24 hours. The next start comes first. |
| `LAST 24 HOURS` | Started in the last 24 hours. The last start comes first. `✓` means that the agent finished its turn, and `○` that it waits for a prompt. |
| `PAUSED OR BY HAND` | No next start. |

Under the name of each routine you see the first line of its prompt. Under that you see what the agent last said, such
as its question or its result. A failed routine shows the reason. A tab that is wide enough also shows the schedule.
A failed start goes away when the routine starts again. A failed tab stays in the list until you close it. When an
agent crashes after it started, Rex closes its tab, so the view does not show that failure.

Select a routine to see more of its prompt, its schedule, its next and last start, and its model. `by hand`
after the last start means that someone started it with Run Routine or in the view.

| Input | What it does |
| --- | --- |
| `↑` and `↓`, also the arrows of the key bar on iPhone and iPad | Select a routine |
| `Enter`, or a click or tap on a routine | Open the tab of the routine. A routine without an open tab is only selected. |
| `R`, then `R` again after half a second | Run the selected routine in all its projects |
| `P` | Pause the schedule of the selected routine, or resume it |
| `O` | Show the routines in the order of the routines file, or in groups again. The view remembers your choice. |
| Mouse wheel or trackpad | Scroll |
| `Page Up` and `Page Down`, or a click or tap on `▲ more` or `▼ more` | One page |
| `Home` and `End` | The first or the last routine |

You can also click or tap the keys at the bottom of the view.

The status comes from the tabs of the routine: each tab in the routine's sessions whose label is the routine's
name. A routine with more than one tab shows the status that needs you most, and `Enter` opens that tab. When you
rename a tab, the view does not find it. When you give a routine a new name, the view finds only the tabs that the
routine opens after that. The view knows only the starts since you installed the plugin.

At the bottom, the view shows `● scheduler running` when there is room for it. `✕ no scheduler` in red means that
routines have a schedule, but nothing starts them.

The view turns on mouse reports in its tab, so a drag there does not select text. To copy text from the view, use
**Enter Copy Mode**.

To open the view with a key, add this line after `setup{}`:

```lua
rex.bind("shift+cmd+o", "show_routines")
```

## The routines file

**Add Routine…** and the other actions write `~/.config/rex/routines.json`. You can also change the file yourself.
The scheduler and the view read it again each time, so you do not need a reload.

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
    "tz": "Europe/Berlin",
    "icon": "☀️",
    "color": "yellow"
  }
]
```

| Field | Default | |
| --- | --- | --- |
| `name` | required | Different for each routine, in any case. It names the tabs, and Claude Code's session. |
| `prompt` | required | The first prompt, such as `/morning-triage` or `Check the open pull requests`. |
| `projects` | required | Each has a `folder` and a `session`: the label of a Rex session. A routine opens a tab in that session, and makes the session when there is none. |
| `schedule` | none | A [cron line](#schedules), or a date and time for [one start](#one-start). Without one, the routine starts only when you start it. |
| `tz` | the `tz` option | The time zone of the schedule, such as `America/New_York`. Without it, the server's own. |
| `agent` | the `agent` option | The command that runs in each tab. See [Agents](#agents). |
| `model` | the `model` option | The model of the agent, such as `fable` or `claude-fable-5-2`. See [Models](#models). |
| `paused` | `false` | `true` stops the schedule. You can still start the routine yourself. |
| `icon` | none | An emoji or a short text before the name in the routines view. |
| `replace` | `false` | `true` closes the routine's earlier tabs when it starts again, if their agents are done. A tab whose agent works, waits for you or failed stays, and so does a tab with a pane that reports no status, such as a shell. With Claude Code, a closed session opens again with `claude --resume`. |
| `color` | none | The color of the routine's name in the routines view: `yellow`, `blue`, `cyan`, `green`, `magenta` or `red`. These are the colors of your terminal theme, so they look right in dark and light themes. |

A routine starts the agent in a new tab each time. It does not close earlier tabs or wait for the agent to finish.
Every user of the machine can see the prompt with `ps` while the agent runs, so keep secrets out of it.

## Schedules

A schedule is a cron line of five fields: minute, hour, day of month, month and day of week. Each field is `*`, a
number, a range `1-5`, a list `1,15` or a step `*/15`. Months and days also take names (`JAN`, `MON`). The shorthands
are `@hourly`, `@daily`, `@weekly`, `@monthly` and `@yearly`.

| Schedule | Starts |
| --- | --- |
| `0 7 * * 1-5` | 07:00 on weekdays |
| `30 8 * * MON` | 08:30 on Mondays |
| `0 8 * * 1,3,5` | 08:00 on Mondays, Wednesdays and Fridays |
| `0 */4 * * *` | every 4 hours |
| `0 9 1 * *` | 09:00 on the first day of each month |

When the day of month or the day of week starts with `*`, a day must match both fields, so `0 7 */2 * *` starts on
odd days. Otherwise a day must match one of them: `0 7 1 * MON` starts on the first of the month and on each Monday.
This is how Vixie cron and cronie work.

When daylight saving time starts, a time that does not exist that day is skipped. When it ends, a time that occurs
twice starts the routine once.

### One start

A date and time, `YYYY-MM-DD HH:MM`, is a schedule with one start. Use it for work that must happen later, once:
check a deploy in two days, look at a pull request again on Monday. The scheduler starts the routine at that time
and then deletes it, so the list keeps only what is still to come. **Show Routines** shows it as `once`, with the
time it starts.

| Schedule | Starts |
| --- | --- |
| `2026-12-24 09:00` | once, at 09:00 on 24 December 2026, then the routine is deleted |

The time must be in the future when you add the routine, resume it, or give it a new name. A routine that was paused
at its time does not start: give it a new time, or delete it. When the machine sleeps or the server is off at that time,
the routine starts once when the scheduler is back, as other schedules do. When it cannot start, it stays in the list,
and the routines view and `scheduler.log` say why.

An agent can add a one-time routine for itself, so that a check it plans for later does not depend on its own
session:

```sh
rex do add_routine --args '{"name":"deploy-check","prompt":"Check the error rate since the release at 14:00 and report.",
  "projects":[{"session":"app","folder":"~/code/app"}],"schedule":"2026-12-24 09:00"}'
```

### How the scheduler runs

`setup{}` starts the scheduler each time the Rex server loads its config. It is a `rex do` script that runs in the
background. Every 30 seconds it reads the routines file and starts each routine whose time came. A scheduled routine
opens its tabs without making them active, so it does not take your keys.

Schedules run only while the Rex server runs. When a time passes while the machine sleeps or the server is off, the
routine starts once when the scheduler is back. So a laptop that sleeps starts its routines late. For starts on
time, keep the routines on a machine that stays on, and use it from your laptop. See
[Use a routine machine](#use-a-routine-machine).

A config reload restarts the scheduler. It stops when the server gives no status for 5 minutes, so a busy server that
lets one call time out does not stop it. A reload stops it when the config has `host` or `scheduler = false`, and
within 30 seconds when the config no longer calls `setup{}`.

## Agents

The agent is a shell command that runs in the project's folder. `{prompt}` is the prompt, `{name}` is the routine's
name and `{model}` is its [model](#models), each as one argument. When the command has no `{prompt}`, the prompt goes
last. The default is:

```
claude --model {model} --name {name} -- {prompt}
```

Set a different default with the `agent` option, or a command for one routine with its `agent` field:

```lua
require("rex-routines").setup{ agent = "codex {prompt}" }
```

Rex runs the command in the login environment of your shell, so it finds the same programs as your own tabs.

### Models

With the standard agent command, a routine without a `model` starts with `claude --model default`: the default model
of Claude Code for your account.
So the model that you last chose with `/model` in another session does not change your routines. To use another model,
give the routine a `model`: an alias such as `fable`, `opus` or `sonnet`, or a full name such as `claude-fable-5-2`.

To change the model of every routine without its own, set the `model` option:

```lua
require("rex-routines").setup{ model = "opus" }
```

The model reaches the agent through `{model}` in the agent command. When you write your own command, put `{model}` in
it, such as `claude --model {model} --remote-control {name} -- {prompt}`. A `claude` command without `--model` starts
with the model that you last chose with `/model`. A routine with a `model` whose command has no `{model}` does not
start, and the error says so: put `{model}` in the command, or set the model to **Default** with **Edit Routine…**.

## Use a routine machine

With `host`, the routines are on another Rex server, such as a Linux box that is always on. The actions ask their
questions on your laptop, then run on the host. The tabs open there, the schedules run there, and **Show Routines**
opens the view there.

1. Install the plugin on both machines, as in [Install](#install).

2. On the host, in its `~/.config/rex/init.lua`:

   ```lua
   require("rex-routines").setup{ tz = "Europe/Berlin" }
   ```

3. On your laptop, with the host's label from `rex hosts`:

   ```lua
   require("rex-routines").setup{ host = "devbox", key = "shift+cmd+r" }
   ```

4. Run `rex config reload` on both machines.

The routines file, the scheduler and the log are then on the host. Your laptop has no scheduler.

Rex for iOS runs an action on the server of the session you are in, from that server's config. In a session on the
host, the iPhone and the iPad get the same actions and the same routines.

### Routines on two machines

Some routines need a folder on your laptop. Others must start on time while the laptop sleeps. With `hosts` in place of
`host`, you choose the machine for each routine:

```lua
require("rex-routines").setup{ hosts = { "devbox" }, key = "shift+cmd+r" }
```

The machine you choose has the routine in its routines file, starts it on its schedule and opens its tabs. From your
laptop, you work with the routines of both:

- **Add Routine…** first asks which machine runs the routine, then offers the projects of that machine. Your laptop
  is **This Machine**.
- **Edit Routine…** has the field **Run On**, which moves a routine to the other machine. It asks for the projects
  again, because the folders can be different there. A schedule without a time zone then uses the time zone of the
  new machine. The view there shows no last start until the routine starts again.
- **Run Routine…**, **Schedule Routine…**, **Pause or Resume Routine…** and **Delete Routine…** list the routines of
  both machines, with the machine next to each one. Two routines on different machines can have the same name.
- **Show Routines** asks which machine to show.

When the other machine does not answer within 10 seconds, the list says so and shows the routines of your laptop.
Install the same version of the plugin on both machines. `hosts` can have more than one label.

A laptop that sleeps starts its routines late, as [How the scheduler runs](#how-the-scheduler-runs) explains. On the
iPhone and the iPad, you see only the routines of the machine whose session you are in.

## Actions

| Action | Arguments | |
| --- | --- | --- |
| `run_routine` | `name`, `project` | Run Routine…: start a routine. `project` is the session of one project, or `*` for all. |
| `add_routine` | `name`, `projects`, `prompt`, `schedule`, `tz`, `agent`, `model`, `icon`, `color`, `paused`, `replace` | Add Routine…. A project can also be a folder alone: its session is then the folder's name. |
| `edit_routine` | `name`, `new_name`, `projects`, `prompt`, `schedule`, `tz`, `model`, `icon`, `color`, `replace` | Edit Routine…: change the fields that the arguments give. Without one, it asks which field to change. An empty `schedule`, `tz`, `model`, `icon` or `color` removes it. |
| `delete_routine` | `name` | Delete Routine…. The tabs it started keep running. |
| `schedule_routine` | `name`, `schedule`, `tz` | Schedule Routine…: give a routine a schedule, or change it. An empty `schedule` removes it. |
| `pause_routine` | `name`, `paused` | Pause or Resume Routine…: without `paused`, it changes the routine to the other state. |
| `show_routines` | | Show Routines: open the [routines view](#the-routines-view). |
| `list_routines` | | Every routine with its next start, and the projects that Add Routine offers. |

An action asks only for what its arguments leave out, so scripts and agents can use them with `rex do`:

```sh
rex do add_routine --args '{"name": "deps", "prompt": "/update-deps", "projects": ["~/code/app"], "schedule": "0 6 * * MON", "icon": "📦"}'
rex do edit_routine --args '{"name": "deps", "new_name": "update-deps", "color": "green"}'
rex do run_routine name=update-deps
rex do list_routines
```

With [`hosts`](#routines-on-two-machines), each action also takes `host`: a label, or `local` for this machine.
Without `host`:

- `add_routine` adds the routine on this machine when the arguments have its name, projects and prompt.
- `list_routines` returns the routines of every machine, each with its `host`. `no_answer` has the machines that did
  not answer.
- `show_routines` asks which machine to show.
- The other actions look for the routine by its name on every machine. When two machines have that name, or when a
  machine does not answer, the action fails and tells you to give the host.

`edit_routine` also takes `new_host`, which moves the routine. Without `projects`, it keeps the same sessions and
folders:

```sh
rex do edit_routine --args '{"name": "deps", "new_host": "devbox", "projects": ["~/work/app"]}'
```

## Options

All are optional.

| Option | Default | |
| --- | --- | --- |
| `file` | `~/.config/rex/routines.json` | The routines file. |
| `agent` | `claude --model {model} --name {name} -- {prompt}` | The agent of routines without their own. |
| `model` | `default` | The model of routines without their own. See [Models](#models). |
| `tz` | the server's time zone | The time zone of schedules without their own. |
| `projects` | none | A list of `{ session = "...", folder = "..." }` for Add Routine, or a function that returns one. With `host`, set it on the host: Add Routine offers the host's projects. |
| `key` | none | A key for Run Routine, such as `"shift+cmd+r"`. |
| `host` | none | Keep the routines on that Rex host, and start them there. See [Use a routine machine](#use-a-routine-machine). |
| `hosts` | none | A list of Rex hosts, such as `{ "devbox" }`: keep routines on this machine and on each host. Use `host` or `hosts`, not both. See [Routines on two machines](#routines-on-two-machines). |
| `scheduler` | `true` | `false`: no schedules on this server. |
| `rex` | found | The `rex` program. The plugin looks where Rex installs it. |

## Logs and problems

The plugin keeps its state in `~/.local/state/rex-routines` (`$XDG_STATE_HOME/rex-routines` when you set
`XDG_STATE_HOME`). With `host`, this folder is on the host.

- `scheduler.log`: each routine that the scheduler starts, and each problem.
- `runs.json`: the last start of each routine, and a failed start after it, for the routines view. Delete Routine removes the record.

When something does not work:

- **The actions are not in the command palette.** Make sure that the plugin is in `~/.config/rex/rex-routines`
  and that `~/.config/rex/init.lua` has the `setup{}` line. Then run `rex config reload`.
- **A routine does not start on time.** Look at the bottom of the routines view. `no scheduler` means that no
  scheduler runs on the view's server: run `rex config reload` there. Then read `scheduler.log`. `rex do list_routines` shows
  the next start of each routine.
- **A tab opens, but the agent does not start.** Run the agent command yourself in the project's folder. The
  `claude` command, or your own agent, must be on the `PATH` of your login shell.
- **The view shows no status.** The status comes only from tabs whose label is the routine's name, and only from
  agents that report their status to Rex.

## Uninstall

1. Remove the `setup{}` line, and the `rex.bind` line if you added one, from `~/.config/rex/init.lua`.
2. Run `rex config reload`. The scheduler stops within 30 seconds. Close the Routines tab.
3. Delete the plugin: `rm -rf ~/.config/rex/rex-routines`.
4. If you do not want your routines and their state any more, also delete `~/.config/rex/routines.json` and
   `~/.local/state/rex-routines`.

## Tests

```sh
TZ=America/New_York rex do tests/run.lua   # unit tests
tests/integration.sh                       # three Rex servers of its own; about ten minutes
```

## Credits

`cron.lua`, `clock.lua` and their tests come from
[rex-agent-scheduler](https://github.com/jamespatedev/rex-agent-scheduler) by James Pate, under the MIT License.
This copy of `cron.lua` uses the Vixie cron rule for days (see [Schedules](#schedules)).

## License

MIT. See [LICENSE](LICENSE).
