#!/usr/bin/env bats
load helper

# $CANOPY_CONFIG/resume.rules: which programs come back after a reboot, and
# where. Every tmux here runs on its own named socket with a scratch $HOME.
setup() {
  setup_canopy_env
  setup_canopy_home
  . "$CANOPY_STORE/lib/env.sh"
  . "$CANOPY_STORE/lib/adapter.sh"
  . "$CANOPY_STORE/lib/pane.sh"
  . "$CANOPY_STORE/lib/resume.sh"
  canopy_paths
  fixtures="$BATS_TEST_DIRNAME/fixtures"
  strategy="$CANOPY_STORE/plugins/strategies/canopy_save_command.sh"
  FAKE_AGENT_HOME="$BATS_TEST_TMPDIR/agent-home"
  export FAKE_AGENT_HOME
  mkdir -p "$FAKE_AGENT_HOME" "$CANOPY_CONFIG/adapters" "$BATS_TEST_TMPDIR/agentbin"
  cp -R "$fixtures/fake-agent-adapter" "$CANOPY_CONFIG/adapters/fake-agent"
  ln -sf "$fixtures/fake-agent" "$BATS_TEST_TMPDIR/agentbin/fake-agent"
  PATH="$BATS_TEST_TMPDIR/agentbin:$PATH"
  export PATH
  sock=""
}

teardown() {
  [ -n "${sock:-}" ] && kill_tmux_server "$sock"
  return 0
}

rules() { printf '%s\n' "$@" >"$CANOPY_CONFIG/resume.rules"; }

# start [dir]: a scratch server, $TMUX pointing at it, one pane in <dir>.
start() {
  sock="cnp-rules-$$-${BATS_TEST_NUMBER}"
  tmux -L "$sock" -f /dev/null new-session -d -s main -c "${1:-$HOME}"
  hold_off_boot_restore "$sock"
  tmux -L "$sock" set -g @canopy_resume_stagger_ms 0
  pane="$(tmux -L "$sock" list-panes -a -F '#{pane_id}' | head -1)"
  TMUX="$(tmux -L "$sock" display-message -p '#{socket_path}'),0,0"
  export TMUX
}

# saved <dir>: sets $got to what the save strategy records for an agent pane
# in <dir>. Not run through `run`, so the server it starts is cleaned up.
saved() {
  mkdir -p "$1"
  start "$1"
  tmux -L "$sock" set -p -t "$pane" @canopy_agent_session abc
  tmux -L "$sock" set -p -t "$pane" @canopy_agent_source fake-agent
  got="$("$strategy" "$(tmux -L "$sock" display-message -p -t "$pane" '#{pane_pid}')")"
}

@test "no rules file: adapters resume, lazygit does not" {
  run canopy_resume_processes_option
  [[ "$output" == *"fake-agent"* ]]
  [[ "$output" != *"lazygit"* ]]
  saved "$HOME/code"
  [ "$got" = "fake-agent --resume abc" ]
}

@test "trust lazygit lets lazygit resume" {
  rules '# mine' '' 'trust lazygit'
  run canopy_resume_processes_option
  [[ "$output" == *"lazygit"* ]]
  [[ "$output" == *"fake-agent"* ]]
}

@test "dir= limits a trusted command by cwd prefix, with ~ expanded" {
  mkdir -p "$HOME/code"
  # tmux reports the physical path, and macOS's temp dir is a symlink.
  physical="$(cd "$HOME/code" && pwd -P)"
  HOME="${physical%/code}"
  rules 'trust fake-agent dir=~/code'
  saved "$HOME/code/x"
  [ "$got" = "fake-agent --resume abc" ]
  kill_tmux_server "$sock"
  saved "$BATS_TEST_TMPDIR/elsewhere"
  [ -z "$got" ]
}

@test "deny turns an adapter's resume off" {
  rules 'deny fake-agent'
  run canopy_resume_processes_option
  [[ "$output" != *"fake-agent"* ]]
  saved "$HOME"
  [ -z "$got" ]
}

@test "defaults off turns adapters off unless trusted" {
  rules 'defaults off'
  run canopy_resume_processes_option
  [[ "$output" != *"fake-agent"* ]]
  rules 'defaults off' 'trust fake-agent'
  run canopy_resume_processes_option
  [[ "$output" == *"fake-agent"* ]]
}

@test "absolute-path commands match by basename, and the later line wins" {
  rules 'trust nvim'
  run canopy_resume_rule "/opt/homebrew/bin/nvim -u x"
  [ "$output" = "1 allow trust" ]
  rules 'trust /opt/bin/fake-agent' 'deny fake-agent'
  run canopy_resume_rule "fake-agent --resume x"
  [ "$output" = "2 deny deny" ]
}

@test "doctor reports a malformed line with file and line number" {
  rules 'trust lazygit' 'bogus line here' 'trust nvim dir=/a b'
  run canopy-doctor
  [[ "$output" == *"resume.rules:2: bogus line here"* ]]
  [[ "$output" == *"resume.rules:3: trust nvim dir=/a b"* ]]
  run canopy_resume_rule "lazygit"
  [ "$output" = "1 allow trust" ]
  run canopy_resume_rule "nvim"
  [ "$output" = "0 none no rule" ]
}

@test "reboot-check names the rule per pane" {
  start
  tmux -L "$sock" source-file "$CANOPY_STORE/tmux/conf.d/30-plugins.conf"
  tmux -L "$sock" send-keys -t "$pane" "fake-agent --session-id abc" Enter
  for _ in $(seq 50); do
    case "$(canopy_pane_command "$pane")" in *fake-agent*) break ;; *) sleep 0.1 ;; esac
  done
  tmux -L "$sock" set -p -t "$pane" @canopy_agent_session abc
  tmux -L "$sock" set -p -t "$pane" @canopy_agent_source fake-agent
  tmux -L "$sock" run-shell "$CANOPY_STORE/plugins/tmux-resurrect/scripts/save.sh quiet"
  for _ in $(seq 50); do [ -e "$CANOPY_STATE/resurrect/last" ] && break; sleep 0.1; done
  run canopy-reboot-check
  [[ "$output" == *"(no rule)"* ]]
  rules '# c' 'trust fake-agent'
  run canopy-reboot-check
  [[ "$output" == *"(rule 2: trust)"* ]]
}

@test "an adapter command with a space is still dropped from the list" {
  mkdir -p "$CANOPY_CONFIG/adapters/spacey"
  printf 'id=spacey\ncommand=foo bar\nresume_template=foo --resume {id}\n' >"$CANOPY_CONFIG/adapters/spacey/manifest"
  rules 'trust lazygit'
  run canopy_resume_processes_option
  [[ "$output" != *"foo"* ]]
  [[ "$output" == *"lazygit"* ]]
}

@test "empty dir entries are malformed, and ~/code does not match ~/code2" {
  rules 'trust nvim dir=~/code,' 'trust vim dir=,' 'trust lazygit dir=~/code'
  run canopy_resume_rules_awk "$CANOPY_CONFIG/resume.rules" bad
  [[ "$output" == *"1: trust nvim"* ]]
  [[ "$output" == *"2: trust vim"* ]]
  run canopy_resume_rule "nvim" "/anywhere"
  [ "$output" = "0 none no rule" ]
  run canopy_resume_rule "lazygit" "$HOME/code2"
  [ "$output" = "3 deny dir" ]
  run canopy_resume_rule "lazygit" "$HOME/code/x"
  [ "$output" = "3 allow trust" ]
}
