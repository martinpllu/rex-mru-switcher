# rex-mru-switcher

A most-recently-used tab switcher for [Rex](https://www.superlogical.com/rex).
Press a key to open a menu of every tab in every session, on every host the
app is connected to, most recent first.
Use the arrow keys and Return to switch, or type to filter.

The tab you're in is left out, so the first row is the tab you were in before.
A tab you've never looked at, such as one a script created, is placed by when
it was created and marked "new".

## How it works

Rex has no API that lists tabs by recent use, so there are two parts:

- `mru_watch.lua` runs in the background and records when the Rex app shows
  each tab, in `~/.local/state/rex-mru/tabs.json`. Rex has no event for "the
  app is showing this tab", but each time the app shows a tab the server sends
  `terminal.size_changed` with the app as owner, and the watcher uses that.
  It also keeps the list of tabs and their titles in the same file, updated
  from Rex's events and listed again each minute.
- `mru_tabs.lua` defines the `mru_tabs` action, which reads that file, shows
  the menu, and switches to the tab you choose.

Listing a server's tabs takes a request for each session and for each tab's
title, one at a time. On another host that adds up to a second or more, so
the menu uses the watcher's list. If the list is missing or more than three
minutes old, the menu asks the server instead.

## Install

Requires macOS and Rex.

1. Clone this repo.
2. Load the menu from `~/.config/rex/init.lua`, with the path to your clone:

   ```lua
   package.path = os.getenv("HOME") .. "/src/rex-mru-switcher/?.lua;" .. package.path
   require("mru_tabs").setup{ key = "cmd+\\" }
   ```

   Then run `rex config reload`. Pass `key = false` to bind no key and run
   "Recent Tabs…" from the command palette instead.
3. Start the watcher at login, from a Rex terminal:

   ```sh
   ./install-watcher.sh
   ```

   It writes `~/Library/LaunchAgents/local.rex-mru-watch.plist` and logs to
   `~/Library/Logs/rex-mru-watch.log`. Run it again if you move the clone.

## Remote hosts

The menu lists tabs on every host the Rex app is connected to, and switches
to them.

- Turn on Remote Control in Rex's Settings under General. Switching to a tab
  on another host goes through the app's connection to that host, which
  needs it.
- Run a watcher for each host, on this machine:

  ```sh
  rex -S HOST do mru_watch.lua --all host=NAME
  ```

  HOST is the host's label in `rex hosts`. NAME is the app's name for the
  host, as the session switcher (Cmd+.) shows it above the host's sessions.
  The two can differ. With the wrong NAME, that host's tabs still appear but
  are marked "new" and ordered by when they were created. `install-watcher.sh`
  doesn't set these up yet.

When you open the menu from a tab on another host, Rex gives the action no way
to call this machine's server, so the menu runs the `rex` command to list and
switch to local tabs. If it can't find `rex`, pass its path:
`setup{ rex = "/path/to/rex" }`.

Pass `debug = true` to `setup` to log each run to
`~/.local/state/rex-mru/debug.log`.

## Limits

- Without the watcher the menu still opens, but the order stops updating and
  the menu is slower to open, most of all with tabs on other hosts.
- A tab the watcher hasn't heard about yet, such as one opened in the last
  moment, may be missing from the menu for a second or so.
- Only tabs the Rex app shows count as used. A tab a script focuses in the
  background doesn't move up.
- A shortcut recorded in Rex's settings takes priority over one in
  `init.lua`. If the key does nothing, check it isn't bound there.
- The watcher depends on how the app behaves today, not on a documented
  guarantee, so a Rex update could break the ordering.
