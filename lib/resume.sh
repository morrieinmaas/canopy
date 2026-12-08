# shellcheck shell=sh
# shellcheck disable=SC3043  # `local` is explicitly permitted (plan's Global Constraints): universally supported by dash/ash/bash, used here so callers never see this file's internals

# The stagger wrapper that canopy puts in front of a saved resume command.
#
# Ten agent panes restored at once launch ten agents at once, and an agent
# is not a cheap process. The command resurrect saves therefore carries a
# small wait in front of it, so the launches spread out instead of landing
# together on a machine that has just finished booting.
#
# The wrapper ends up in the command line a human may later read in the
# save file, or type again by hand. That is why it is a plain `sleep` and
# an `&&`: whoever reads it should need no explanation and no lookup.
#
# The functions here are written together because they have to agree about
# that shape, and there are three of them, in three languages: a printf
# format that emits the wrapper, a shell glob that takes it back off, and an
# extended regex that recognises it inside @resurrect-processes. Each has
# exactly one caller, so none of them checks the others.
#
# The regex is the one that can fail silently. Let it drift from the format
# and canopy keeps writing perfect resume commands while resurrect never
# replays them: the pane comes back a bare shell, the conversation is gone,
# and nothing reports anything. What stands between those literals is a
# test, "the wrapper a save writes matches the pattern the restore list
# carries" in test/stagger.bats, which matches one against the other with
# bash's own `=~`, the same operator resurrect matches with. Change any of
# the three and that test is what tells you the other two still agree.

# canopy_resume_stagger_prefix <pane pid> <@canopy_resume_stagger_ms>
# Prints the wrapper for that pane, or nothing at all when the option is
# exactly 0, which is how the feature is turned off rather than left
# emitting a wrapper that waits for nothing. An unset option, or one
# holding something that is not a number, takes the shipped default: there
# is nobody to report a bad value to from inside a save.
canopy_resume_stagger_prefix() {
  local bound delay
  # Long enough that ten panes come up about a tenth of a second apart,
  # short enough that a single restored pane is not noticeably late.
  bound=1000
  # A leading zero makes shell arithmetic read the value as octal, so 0500
  # would be 320 and 0900 is not a number at all: "value too great for
  # base", which fails the function and silently drops the stagger. Both
  # fall back to the default instead. Plain 0 still means off, because
  # that is the documented way to disable the wrapper.
  case "${2-}" in
    '' | *[!0-9]*) ;;
    0[0-9]*) ;;
    *) bound="$2" ;;
  esac
  [ "$bound" -gt 0 ] || return 0
  case "${1-}" in
    '' | *[!0-9]*) return 0 ;;
    *) ;;
  esac

  # The pid is multiplied by a prime before the modulo because panes opened
  # together get consecutive pids: taking the pid modulo the bound directly
  # would hand ten panes ten waits within a few milliseconds of each other,
  # which is the herd this exists to break up. The pid is reduced first so
  # the product cannot overflow a 32 bit shell's arithmetic.
  delay=$(((($1 % 100000) * 7919) % bound + 1))
  printf 'sleep %d.%03d && ' "$((delay / 1000))" "$((delay % 1000))"
}

# canopy_resume_stagger_strip <command>
# The command without its wrapper, for a caller comparing a saved command
# against the resume command it should hold.
canopy_resume_stagger_strip() {
  case "$1" in
    'sleep '*' && '*) printf '%s\n' "${1#*' && '}" ;;
    *) printf '%s\n' "$1" ;;
  esac
}

# canopy_resume_stagger_pattern
# The wrapper as the extended regular expression resurrect matches saved
# commands against. The third statement of the same shape, and the reason
# all three live in this file: a pattern that stops agreeing with the
# prefix is a pane that silently comes back as a bare shell.
canopy_resume_stagger_pattern() { printf '^sleep [0-9.]* && \n'; }

# canopy_resume_processes_add <command>
# Appends one command's entries to $out, skipping what is not a plain word,
# what is already in $seen, and what a rule turns off (`deny`; a dir limit
# is applied per pane by the save strategy). Shares the caller's variables.
canopy_resume_processes_add() {
  case "$1" in
    '' | *[!A-Za-z0-9._-]*) return 0 ;;
    *) ;;
  esac
  case " $seen " in
    *" $1 "*) return 0 ;;
    *) ;;
  esac
  seen="$seen $1"
  case "$(canopy_resume_rule "$1")" in
    *' deny '*) return 0 ;;
    *) ;;
  esac
  out="$out $1 \"~$(canopy_resume_stagger_pattern)$1\""
}

# canopy_resume_processes_option
# The value for @resurrect-processes: the list of saved commands resurrect
# is allowed to type back into a restored pane.
#
# Generated from the adapters canopy has rather than written out anywhere,
# so installing an adapter is what makes its panes restorable, and a
# machine with no adapters gets an empty list and leaves resurrect's own
# defaults exactly as they were.
#
# Two entries per command. The plain one is resurrect's own form, anchored
# by resurrect at the start of the saved command. The second is a regular
# expression for the same command behind the stagger wrapper, which the
# first would no longer match.
#
# Quoting is not decoration: resurrect splits this value with `eval set`,
# so the regular expression has to arrive as one word and anything a shell
# would act on has to stay inert. A command that is not a plain word is
# dropped rather than quoted harder, because the safe answer for a pane is
# to come back without its conversation and the unsafe one is to run an
# adapter's manifest as code.
canopy_resume_processes_option() {
  local id command old_ifs rules
  seen=""
  out=""
  rules="$(canopy_resume_rules_file)"
  # Adapter commands first, then the commands a rules file trusts.
  for id in $(canopy_adapter_list); do
    command="$(canopy_adapter_get "$id" command 2>/dev/null)" || continue
    canopy_resume_processes_add "$command"
  done
  if [ -r "$rules" ]; then
    set -f
    old_ifs="$IFS"
    IFS='
'
    for command in $(canopy_resume_rules_awk "$rules" trusted); do
      canopy_resume_processes_add "$command"
    done
    IFS="$old_ifs"
    set +f
  fi
  printf '%s\n' "${out# }"
}

# The resume rules file, $CANOPY_CONFIG/resume.rules. Lines:
#   trust <command> [dir=<path>[,<path>...]]
#   deny <command>
#   defaults off
# Comments and blank lines are ignored, CRLF is accepted. One awk program
# parses it for both callers below, so what doctor calls malformed is
# exactly what evaluation skips.
# shellcheck disable=SC2154  # CANOPY_CONFIG is exported by lib/env.sh's canopy_paths
canopy_resume_rules_file() { printf '%s\n' "$CANOPY_CONFIG/resume.rules"; }

# canopy_resume_rules_awk <file> <mode> [command cwd is_adapter]
# mode "bad": prints "<line>: <text>" per malformed line.
# mode "trusted": prints each trusted command.
# mode "eval": prints "<line> <allow|deny|none> <reason>" for the command.
# The later of two lines naming a command wins. An empty cwd skips the dir
# limit, which is how the list for @resurrect-processes is built.
canopy_resume_rules_awk() {
  awk -v mode="$2" -v cmd="${3-}" -v cwd="${4-}" -v adapter="${5-0}" -v home="${HOME-}" '
    function base(s) { sub(/.*\//, "", s); return s }
    {
      raw = $0
      sub(/\r$/, ""); sub(/[ \t]+#.*$/, ""); sub(/^[ \t]+/, ""); sub(/[ \t]+$/, "")
      if ($0 == "" || $0 ~ /^#/) next
    }
    ($1 == "defaults" && NF == 2 && $2 == "off") { doff = NR; next }
    ($1 == "deny" && NF == 2) {
      if (base($2) == cmd) { last = NR; kind = "deny"; dirs = "" }
      next
    }
    ($1 == "trust" && (NF == 2 || (NF == 3 && $3 ~ /^dir=(~|~?\/[^ ,]*)(,(~|~?\/[^ ,]*))*$/))) {
      if (mode == "trusted") print base($2)
      if (base($2) == cmd) { last = NR; kind = "trust"; dirs = (NF == 3 ? substr($3, 5) : "") }
      next
    }
    { if (mode == "bad") { sub(/\r$/, "", raw); print NR ": " raw } }
    END {
      if (mode == "bad" || mode == "trusted") exit
      if (last) {
        ok = (dirs == "" || cwd == "")
        n = split(dirs, d, ",")
        for (i = 1; i <= n && !ok; i++) {
          p = d[i]; sub(/^~/, home, p); sub(/\/$/, "", p)
          if (cwd == p || index(cwd, p "/") == 1) ok = 1
        }
        if (kind == "deny") print last, "deny", "deny"
        else if (ok) print last, "allow", "trust"
        else print last, "deny", "dir"
      } else if (doff && adapter == 1) print doff, "deny", "defaults off"
      else print 0, "none", "no rule"
    }
  ' "$1"
}

# canopy_resume_rule <command line or word> [cwd]
# One line, "<line> <allow|deny|none> <reason>", for the program a pane
# runs. With no rules file, or one that cannot be read, always "none".
canopy_resume_rule() {
  local file word is_adapter id
  file="$(canopy_resume_rules_file)"
  word="${1%% *}"
  word="${word##*/}"
  if [ ! -r "$file" ] || [ -z "$word" ]; then
    printf '0 none no rule\n'
    return 0
  fi
  is_adapter=0
  for id in $(canopy_adapter_list); do
    [ "$(canopy_adapter_get "$id" command 2>/dev/null)" = "$word" ] && is_adapter=1
  done
  canopy_resume_rules_awk "$file" eval "$word" "${2-}" "$is_adapter"
}
