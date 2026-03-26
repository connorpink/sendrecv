# sendrecv

Yazi plugin for background `sendrecv` transfers.

This plugin solves one specific problem: selecting a configured `sendrecv` host inside Yazi and then launching `sendrecv send --remote-host ...` as a normal Yazi shell task, so Yazi returns immediately and the transfer remains visible in the task manager.

## Requirements

- Yazi `>= 25.5.28`
- `sendrecv` installed on your `PATH`
- `sendrecv` version with `sendrecv hosts --json`
- Optional: `fzf` on your `PATH` for a live-updating host picker

## Installation

With Yazi's package manager:

```bash
ya pkg add connorpink/sendrecv
```

## Keymap

Add this to your `keymap.toml`:

```toml
[[mgr.prepend_keymap]]
on = [ "g", "s" ]
run = "plugin sendrecv"
desc = "Pick a host and send selection with sendrecv"
```

## Behavior

- If no hosts are configured, the plugin shows an error.
- If one host is configured, it uses that host directly.
- If multiple hosts are configured and `fzf` is installed, the plugin opens a live-updating fuzzy picker in the terminal.
- If multiple hosts are configured and `fzf` is not installed, the plugin prompts for a search query and filters by:
  - host name
  - `ssh_target`
  - `remote_dir`
- If the fallback query matches multiple hosts, the plugin opens a `ya.which()` chooser for the filtered results.
- The transfer itself runs as a standard Yazi shell task, so you can return to Yazi immediately and inspect progress with `w`.

## Notes

- The plugin does not parse `sendrecv` config directly.
- The plugin does not implement transfer logic itself.
- It delegates all transfer behavior to `sendrecv send --remote-host ...`.
