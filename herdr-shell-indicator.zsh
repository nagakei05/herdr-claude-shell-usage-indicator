#!/bin/zsh -f
# Shows "$ shell" in Herdr's agent sidebar while Claude Code runs a Bash tool call,
# in the foreground or the background.
#
# ~/.claude/settings.json runs this from several hook events. Each in-flight Bash call
# gets a marker file, so parallel calls share one token. The other events remove the
# markers no post hook will: a call that was denied or interrupted with Esc fires
# PreToolUse but neither PostToolUse nor PostToolUseFailure. A call that goes to the
# background (run_in_background, Ctrl+B, or past its timeout) keeps a marker for as long
# as its shell process lives.
# ~/.config/herdr/config.toml renders the token as $claude_shell.

[[ $HERDR_ENV == 1 && -n $HERDR_PANE_ID && -n $HERDR_SOCKET_PATH ]] || exit 0
(( $+commands[jq] )) && zmodload zsh/system zsh/datetime zsh/files zsh/zselect 2>/dev/null || exit 0
setopt extended_glob

self=${0:A}
token=claude_shell
source_id=user:claude-shell
grace=120  # seconds a call may also spend on its permission prompt

{ read -r event; read -r session; read -r agent; read -r call; read -r background; read -r timeout; read -r task } <<<"$(
  jq -r '(.hook_event_name, .session_id, .agent_id, .tool_use_id, .tool_input.run_in_background,
          .tool_input.timeout, .tool_response.backgroundTaskId) | . // ""' 2>/dev/null)"
session=${session//[^A-Za-z0-9_-]/} agent=${${agent//[^A-Za-z0-9_-]/}:-main}
call=${call//[^A-Za-z0-9_-]/} task=${task//[^A-Za-z0-9_-]/}
[[ -n $session ]] || exit 0

# One directory per Herdr server and pane, since pane ids repeat across named sessions.
# Markers are named <pid>.<deadline>.<session>.<agent>.<id>. A foreground call's marker
# carries Claude Code's pid and a deadline (the call's Bash timeout plus grace) past which
# no post hook can still be coming. A background shell's marker carries the shell's own
# pid, deadline 0 and agent "bg", and goes when that process does.
dir=${XDG_RUNTIME_DIR:-${TMPDIR:-/tmp}}
dir=${dir%/}/herdr-claude-shell-$UID/${HERDR_SOCKET_PATH//[^A-Za-z0-9_-]/_}/${HERDR_PANE_ID//[^A-Za-z0-9_-]/_}

# The Claude Code process that ran this hook, so markers of a crashed session can be dropped.
# A background agent runs in a process of its own, which names itself "claude bg-spare".
claude_pid() {
  local pid=$PPID line i
  for i in 1 2 3; do
    line=$(ps -o ppid=,comm= -p $pid 2>/dev/null) || break
    [[ $line == *[[:space:]/](claude|node)(|[[:space:]]bg-spare) ]] && { print -r -- $pid; return }
    pid=${${=line}[1]}
  done
  print 0
}

# The shell of background task $1: the child of Claude Code holding the task's output file.
# Any fd, not just 1: a command ending in "> log" points the shell's own stdout at the log,
# while fd 2 and zsh's saved copy of the old stdout still hold the output file.
task_pid() {
  local claude=$(claude_pid) kids line pid=0
  (( claude )) && kids=(${(f)"$(pgrep -P $claude)"}) && (( $#kids )) || { print 0; return }
  for line in ${(f)"$(lsof -a -p ${(j:,:)kids} -Fpn 2>/dev/null)"}; do
    case $line in
      (p*) pid=${line#p} ;;
      (n*/tasks/$1.output) print -r -- $pid; return ;;
    esac
  done
  print 0
}

changed=0
drop() { (( $# )) || return 0; rm -f -- $@; changed=1 }

case $event in
  (PreToolUse)
    [[ -n $call && $background != true ]] || exit 0
    limit=${timeout//[^0-9]/}
    [[ -n $limit ]] || limit=${${BASH_DEFAULT_TIMEOUT_MS//[^0-9]/}:-120000}
    mkdir -p $dir 2>/dev/null &&
      : >$dir/$(claude_pid).$(( EPOCHSECONDS + limit / 1000 + grace )).$session.$agent.$call && changed=1 ;;
  (PostToolUse|PostToolUseFailure)
    [[ -n $call ]] && drop $dir/*.$call(N)
    if [[ -n $task ]] && shell=$(task_pid $task) && (( shell )) && mkdir -p $dir 2>/dev/null; then
      : >$dir/$shell.0.$session.bg.$task && changed=1
      # No hook fires when a background shell ends, so a detached loop republishes then.
      ( while kill -0 $shell 2>/dev/null; do zselect -t 100; done
        print -r -- "{\"hook_event_name\":\"ShellExited\",\"session_id\":\"$session\"}" | zsh -f $self
      ) </dev/null >/dev/null 2>&1 &!
    fi ;;
  (PostToolBatch)  # every call in the agent's batch has resolved, denied ones included
    drop $dir/*.$session.$agent.*(N) ;;
  (UserPromptSubmit)  # an Esc interrupt fires neither a post hook nor Stop
    drop $dir/*.$session.main.*(N) ;;
  (Notification|SessionEnd)  # idle_prompt: no turn or background agent is running
    drop $dir/*.$session.*~*.bg.*(N) ;;
  (SessionStart|ShellExited)  # republish: after a crash, or once a background shell ends
    changed=1 ;;
esac
(( changed )) || exit 0

# Every change is followed by a count, so serializing count and publish is enough for
# the last report to reflect them all.
mkdir -p $dir 2>/dev/null && : >>$dir/.lock || exit 0
zsystem flock -t 2 -i 0.01 $dir/.lock 2>/dev/null  # best effort; released when this process exits

markers=() latest=0 lasting=0
for m in $dir/*.*.*.*.*(N); do
  f=(${(s:.:)${m:t}})
  if (( f[2] && f[2] < EPOCHSECONDS )) || { (( f[1] )) && ! kill -0 $f[1] 2>/dev/null }; then
    rm -f -- $m
  else
    markers+=($m)
    (( f[2] )) || lasting=1
    (( f[2] > latest )) && latest=$f[2]
  fi
done

case $#markers in
  (0) args=(--clear-token $token) ;;
  (1) args=(--token "$token=\$ shell") ;;
  (*) args=(--token "$token=\$ $#markers shells") ;;
esac
# Foreground markers alone: the token expires with the last deadline, in case nothing is
# left to clear it. A background shell's token has no deadline and stays until it exits.
(( $#markers && ! lasting )) && args+=(--ttl-ms $(( (latest - EPOCHSECONDS + 1) * 1000 )))
${HERDR_BIN_PATH:-herdr} pane report-metadata $HERDR_PANE_ID --source $source_id $args >/dev/null 2>&1
exit 0
