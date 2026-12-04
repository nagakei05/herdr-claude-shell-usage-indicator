# Claude Code shell indicator for herdr

Shows `$ shell` next to Claude Code in [herdr](https://herdr.dev)'s agent sidebar while Claude is running a shell command, so you can tell a long build or test run apart from Claude thinking.

```
● my-project · main
  claude · $ shell
```

<sub>Illustration: herdr draws the row in your theme's colors.</sub>

- **Parallel commands are counted:** `$ 2 shells`.
- **Background shells count too:** `run_in_background`, Ctrl+B, and commands that hit their timeout, which Claude Code moves to the background instead of killing.
- **It doesn't get stuck** when a command is denied, interrupted with Esc, or its Claude session crashes.
- **Every herdr window on the machine shows it,** because the value lives on the herdr server. Named herdr sessions work too.

## Requirements

- herdr with custom sidebar tokens and per-agent rows (tested with 0.9.3)
- Claude Code with the `PostToolBatch` hook event (tested with 2.1.306)
- zsh, jq, and the standard `ps`, `pgrep` and `lsof`. Tested on macOS; Linux is untested.

## Install

1. Copy the hook script:

   ```sh
   mkdir -p ~/.claude/hooks
   cp herdr-shell-indicator.zsh ~/.claude/hooks/
   ```

   `hooks.json` expects it at that path; edit the paths there if you put it elsewhere.

2. Add the hooks to `~/.claude/settings.json`. This keeps a backup and your other hooks, and is safe to run again:

   ```sh
   f=~/.claude/settings.json
   [ -f "$f" ] || echo '{}' > "$f"
   cp "$f" "$f.bak-shell-indicator"
   jq --slurpfile add hooks.json '
     reduce ($add[0].hooks | to_entries[]) as $e (.;
       .hooks[$e.key] = [(.hooks[$e.key] // [])[]
         | select(tostring | contains("herdr-shell-indicator") | not)] + $e.value)
   ' "$f" > "$f.tmp" && mv "$f.tmp" "$f"
   ```

   Running Claude Code sessions normally pick up the change on their own. `/hooks` in Claude Code lists what is loaded.

3. Add the token to herdr's sidebar in `~/.config/herdr/config.toml`:

   ```toml
   [ui.sidebar.agents.rows_by_agent]
   claude = [
     ["state_icon", "machine", "workspace", "tab"],
     ["agent", { token = "$claude_shell", fg = "#7fb4ca", bold = true }],
   ]
   ```

   This is herdr's default agent layout plus the token, for Claude rows only. An override replaces the whole layout, so if you have customized `[ui.sidebar.agents] rows`, start from your own rows instead. Then apply it:

   ```sh
   herdr config check && herdr server reload-config
   ```

   A herdr window that was already open may also need its reload config action (`ctrl+b R` by default).

To try it, ask Claude to run `sleep 10`. To check the script on its own, run `zsh test.zsh` in any herdr pane.

## How it works

herdr keeps named values per pane, which sidebar rows can show as `$name`. The script sets `claude_shell` with `herdr pane report-metadata` and clears it when no shell is left.

The obvious version, set on `PreToolUse` and clear on `PostToolUse`, goes wrong in practice. Parallel calls clear each other, and a call that is denied or interrupted with Esc fires `PreToolUse` but never `PostToolUse`, so the indicator stays on. Instead, each running call gets a marker file under `${XDG_RUNTIME_DIR:-$TMPDIR}/herdr-claude-shell-$UID/<herdr socket>/<pane>/`. The sidebar shows how many markers are live, and several hook events clean them up:

| Hook event | What the script does |
|---|---|
| `PreToolUse` (Bash) | Adds a marker for the call. It expires after the call's Bash timeout plus 2 minutes of grace for its permission prompt. |
| `PostToolUse`, `PostToolUseFailure` (Bash) | Removes the call's marker. If the call went to the background, adds one for its background shell instead. |
| `PostToolBatch` | Removes markers the agent left behind. A denied call fires no post hook. |
| `UserPromptSubmit` | Removes markers the main agent left behind. Esc mid-command fires no post hook and no `Stop`. |
| `Notification` (`idle_prompt`) | Removes the session's foreground markers once Claude has been idle for about a minute. |
| `SessionStart` | Reports again, dropping markers of Claude processes that no longer exist. |
| `SessionEnd` | Removes the session's foreground markers. |

When a call goes to the background, `PostToolUse` carries its `backgroundTaskId`. The script uses `lsof` to find the child process of Claude Code that holds the task's `…/tasks/<id>.output` file. A background agent runs in a Claude Code process of its own (`claude bg-spare`), and its shells are found the same way. No hook fires when that shell exits, so a small detached loop waits for the process and reports again once it's gone.

Markers record which agent made the call, so a subagent's cleanup never clears the main agent's running command. A lock around counting and reporting keeps parallel hooks from ending on a stale value.

## Customize

- **Label:** the `case $#markers` block at the end of the script.
- **Color and style:** `fg`, `bold` and `dim` in the TOML.
- **Token name:** `token=` in the script and `$claude_shell` in the TOML.
- **`grace=120`:** how many seconds a call may wait on its permission prompt before its marker counts as stale.

## Limitations

- **Permission prompts:** the indicator also shows while a command waits for approval. `PreToolUse` fires before the prompt, and nothing fires when you approve it. herdr's state icon shows the agent as blocked meanwhile.
- **Esc mid-command:** the indicator stays on until your next prompt, or at most the command's timeout plus 2 minutes.
- **Claude Code internals:** finding background shells depends on how Claude Code runs them. An update could break that part; foreground commands would still show.
- **Long-running background jobs:** a dev server, say, keeps the indicator on for as long as it runs.
- **Bash only:** only Bash tool calls are tracked.
- **Expanded sidebar only:** custom rows appear only in the expanded desktop sidebar, not the collapsed rail or the narrow mobile layout.
- **Remote clients:** a client attached from another machine (`herdr --remote`, saved SSH machines) draws the sidebar from its own config, so add the TOML there too.
- **Overhead:** about 20 ms per hook around each Bash call, and about 10 ms after each batch of tool calls.

## Troubleshooting

- **Is Claude in a herdr pane?** In its shell, `echo $HERDR_ENV $HERDR_PANE_ID` should print `1` and a pane id.
- **The value herdr holds:** `herdr pane get <pane-id> | jq .result.pane.tokens`. Run from Claude's Bash tool, it shows `$ shell` for that very call.
- **The markers:** `ls "${XDG_RUNTIME_DIR:-$TMPDIR}"/herdr-claude-shell-$UID/*/*/`
- **The hooks:** `/hooks` in Claude Code lists them; `herdr config check` validates the TOML.

## Uninstall

```sh
f=~/.claude/settings.json
cp "$f" "$f.bak-shell-indicator"
jq '.hooks |= with_entries(.value |= map(select(tostring | contains("herdr-shell-indicator") | not))
      | select(.value | length > 0))' "$f" > "$f.tmp" && mv "$f.tmp" "$f"
rm ~/.claude/hooks/herdr-shell-indicator.zsh
```

Then remove the `rows_by_agent` block from `~/.config/herdr/config.toml` and run `herdr server reload-config`.

## Files

- `herdr-shell-indicator.zsh`: the hook script
- `hooks.json`: hook entries for `~/.claude/settings.json`
- `test.zsh`: self-test, run inside a herdr pane

## License

MIT. See [LICENSE](LICENSE).
