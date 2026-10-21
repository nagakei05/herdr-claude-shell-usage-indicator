#!/bin/zsh -f
# Self-test for herdr-shell-indicator.zsh. Run it in any herdr pane: it feeds the hook
# synthetic Claude Code events and checks the $claude_shell value herdr then holds for
# that pane. Markers go to a throwaway directory, and the value is left cleared.
# It covers the bookkeeping, not the detection of a real background shell, which needs
# a running Claude Code.

[[ $HERDR_ENV == 1 && -n $HERDR_PANE_ID ]] || { print -u2 "Run this inside a herdr pane."; exit 1 }
zmodload zsh/datetime

script=${0:A:h}/herdr-shell-indicator.zsh
export XDG_RUNTIME_DIR=$(mktemp -d)
trap 'rm -rf $XDG_RUNTIME_DIR' EXIT
dir=$XDG_RUNTIME_DIR/herdr-claude-shell-$UID/${HERDR_SOCKET_PATH//[^A-Za-z0-9_-]/_}/${HERDR_PANE_ID//[^A-Za-z0-9_-]/_}
S=11111111-2222-3333-4444-555555555555
failed=0

check() {  # check <label> <condition>
  if eval $2; then print "ok   $1"; else print "FAIL $1"; failed=1; fi
}
hook() {  # the hook must stay silent and exit 0 whatever it gets
  local out rc
  out=$(print -r -- $1 | zsh -f $script); rc=$?
  [[ -z $out && $rc == 0 ]] || { print "FAIL hook printed '$out' and exited $rc for $1"; failed=1 }
}
pre()  { hook "{\"hook_event_name\":\"PreToolUse\",\"session_id\":\"$S\",\"tool_use_id\":\"$1\",\"tool_input\":{\"command\":\"x\"$3}${2:+,\"agent_id\":\"$2\"}}" }
post() { hook "{\"hook_event_name\":\"$2\",\"session_id\":\"$S\",\"tool_use_id\":\"$1\",\"tool_response\":{}}" }
ev()   { hook "{\"hook_event_name\":\"$1\",\"session_id\":\"$S\"${2:+,\"agent_id\":\"$2\"}}" }
expect() {  # expect <label> <value, or - for none> <marker count>
  local value=$(herdr pane get $HERDR_PANE_ID | jq -r '.result.pane.tokens.claude_shell // "-"') m=($dir/*(N))
  if [[ $value == $2 && $#m == $3 ]]; then print "ok   $1"
  else print "FAIL $1: got '$value' with $#m markers, want '$2' with $3"; failed=1; fi
}
deadline_in() {  # seconds until the deadline of call $1's marker
  local m=($dir/*.$1(N))
  print $(( ${${(s:.:)${m[1]:t}}[2]} - EPOCHSECONDS ))
}

pre A;                        expect "a call shows"                   '$ shell' 1
pre B;                        expect "parallel calls are counted"     '$ 2 shells' 2
pre C '' ',"run_in_background":true'
                              expect "a background call waits for its shell" '$ 2 shells' 2
post A PostToolUse;           expect "PostToolUse removes its call"   '$ shell' 1
post B PostToolUseFailure;    expect "PostToolUseFailure too"         - 0

pre D agentX; pre E;          expect "subagent and main agent"        '$ 2 shells' 2
ev PostToolBatch;             expect "a batch clears only its agent"  '$ shell' 1
ev PostToolBatch agentX;      expect "the subagent's batch"           - 0
pre F; ev UserPromptSubmit;   expect "a prompt clears a call Esc left" - 0
pre G agentY; ev Notification; expect "idle_prompt clears the session" - 0
pre H; ev SessionEnd;         expect "SessionEnd clears the session"  - 0

: >$dir/999999.$(( EPOCHSECONDS + 600 )).$S.main.dead; ev SessionStart
                              expect "a crashed Claude's call goes"   - 0
: >$dir/0.$(( EPOCHSECONDS - 1 )).$S.main.old; pre I
                              expect "a call past its deadline goes"  '$ shell' 1
check "deadline is timeout + grace (240 s by default)" '(( $(deadline_in I) >= 238 && $(deadline_in I) <= 241 ))'
pre J '' ',"timeout":600000'
check "deadline follows the call's timeout (720 s)" '(( $(deadline_in J) >= 718 && $(deadline_in J) <= 721 ))'
ev PostToolBatch;             expect "batch clears both"              - 0

sleep 30 & shell=$!
: >$dir/$shell.0.$S.bg.task1; ev ShellExited
                              expect "a background shell shows"       '$ shell' 1
pre K; ev PostToolBatch; ev UserPromptSubmit; ev Notification; ev SessionEnd
                              expect "sweeps keep the background shell" '$ shell' 1
kill $shell; wait $shell 2>/dev/null; ev ShellExited
                              expect "it goes when its process exits" - 0

for i in {1..20}; do pre P$i & done; wait
                              expect "20 concurrent calls"            '$ 20 shells' 20
for i in {1..20}; do post P$i PostToolUse & done; for i in {1..5}; do pre Q$i & done; wait
                              expect "posts racing new calls"         '$ 5 shells' 5
for i in {1..5}; do post Q$i PostToolUseFailure & done; wait
                              expect "all done"                       - 0

check "silent outside herdr" '[[ -z $(print "{\"hook_event_name\":\"PreToolUse\",\"session_id\":\"s\",\"tool_use_id\":\"t\"}" | HERDR_ENV= zsh -f $script) ]]'
check "silent on bad input" '[[ -z $(print "not json" | zsh -f $script) ]]'

print; (( failed )) && print "Some checks failed." || print "All checks passed."
exit $failed
