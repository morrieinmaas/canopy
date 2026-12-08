# Resume rules

## Rulings

- 2026-12-08, trimmed scope: the file takes only `trust <command> [dir=...]`, `deny <command>` and `defaults off`. `drop=`, `refuse=` and `unknown-flags` are out, with their tests (`rules_drop_flag`, `rules_refuse_flag`, `rules_duplicate_warns`, `rules_perf_1000_panes`, `rules_crlf`). Line number is the rule number.
- `canopy install` does not create the file, so `canopy restore --all` has nothing to remove and the two uninstall tests go.

## Goal

- One small rules file decides which programs canopy brings back after a reboot, where, and with which flags, the same idea as grofe's `[resume.trust]` table, so non-agent programs (nvim, lazygit) come back too and agents can be limited to chosen folders.

## Decisions

- Rules only, no OSC 7577: tmux does not pass unknown escape codes to canopy, so programs cannot report how to resume themselves (user decision 2026-12-07).
- File: `~/.config/canopy/resume.rules`, line based, POSIX-shell parseable, owned by the user; canopy never writes it after `canopy install` creates an empty commented one when it is missing.
- Agent adapters keep their `resume_template`; a rule can restrict or turn off an adapter's resume, never invent a session id.
- Rules feed what canopy already hands tmux-resurrect (`@resurrect-processes` and the stagger wrapper in `lib/resume.sh`); no new daemon, no new save format.
- Vocabulary matches grofe's: `trust`, `dir`, `keep`, `drop`, `refuse`, `unknown-flags`, so a user moving between the two reads the same words.

## File shape

```
# trust <command> [dir=<path>[,<path>...]] [drop=<flag>[,...]] [refuse=<flag>[,...]] [unknown-flags=keep|drop|refuse]
trust claude dir=~/code,~/personal drop=--model
trust lazygit
trust nvim
deny codex                      # turns off the adapter's resume
defaults off                    # optional: no built-in rules at all
```

## Acceptance criteria

- With no rules file, behaviour is today's exactly: the shipped adapters resume, nothing else does.
- `trust lazygit` makes a pane running `lazygit` come back running `lazygit` in its saved directory after `canopy restore`.
- `trust claude dir=~/code` resumes claude only for panes whose cwd is under `~/code`; others come back as a shell in their directory.
- `drop=--model` removes `--model` and its value from the saved command line; `refuse=--dangerously-skip-permissions` makes a pane carrying that flag come back as a shell.
- `deny codex` stops codex panes from resuming even though the adapter can.
- `defaults off` turns off every adapter's resume unless a `trust` line names it.
- `~` means the home of the user running tmux.
- A malformed line is skipped and `canopy doctor` reports it with file and line number; the rest still apply.
- `canopy reboot-check` names, per pane, the rule that allowed or refused it (`rule 3: dir`, `no rule`).
- `canopy restore --all` (uninstall) removes the empty rules file canopy created, and leaves a file the user edited alone, naming it.
- docs/04-configuration.md documents the file with the examples above.

## Edge cases

- Empty file, file with only comments: today's behaviour.
- Two `trust` lines for the same command: the later wins; doctor warns.
- Path with spaces in `dir=` is rejected by doctor with a hint (rules use comma separated paths without spaces); `~/My Code` cannot be listed in this version.
- Command with unicode name (`ñvim`) works.
- CRLF line endings are accepted.
- Program started via absolute path `/opt/homebrew/bin/nvim` matches `trust nvim`.
- Rules file unreadable (permissions): doctor reports it; restore behaves as with no file.
- A thousand panes: rule evaluation at save time stays under 1 s (one pass of awk, not one process per pane per rule).

## Test list

- bats `rules_absent_today`: fixture save with claude and lazygit panes, no file, lazygit not resumed, claude resumed.
- bats `rules_trust_lazygit`: same with `trust lazygit`, both resumed.
- bats `rules_dir_limit`: claude in `~/code/x` resumed, in `/tmp` not.
- bats `rules_drop_flag`: saved command `claude --model opus --resume X` becomes `claude --resume X`.
- bats `rules_refuse_flag`: pane comes back as shell.
- bats `rules_deny_adapter`, `rules_defaults_off`.
- bats `rules_malformed_line_doctor`: doctor exit and message with line number; other rules applied.
- bats `rules_reboot_check_names_rule`.
- bats `rules_uninstall_keeps_user_file`, `rules_uninstall_removes_untouched_file`.
- bats `rules_crlf`, `rules_absolute_path_match`, `rules_duplicate_warns`.
- bats `rules_perf_1000_panes`: under 1 s.
- Every test runs on Linux and macOS in CI, as the restore tests do today.

## Out of scope

- OSC 7577 reports from programs.
- Sharing one rules file between grofe and canopy (grofe reads TOML; a converter can come later).
- Detect rules for ssh and other programs that never report.
