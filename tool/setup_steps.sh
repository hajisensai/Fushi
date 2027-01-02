# shellcheck shell=bash
# Sourced, not run. What tool/setup_steps.ps1 does, for bash: a record of each
# step of a checkout's setup, when it began and what it waits for, in
# <checkout>/.dart_tool/fushi_setup_steps.jsonl. Read by
# fushi/tool/test_flow/setup_steps.dart, which has the format.

_setup_ms() {
  local now="${EPOCHREALTIME:-}"
  if [ -n "$now" ]; then
    now="${now/[.,]/}"
    printf '%s' "${now%???}"
  else # bash 3.2 (macOS)
    printf '%s000' "$(date +%s)"
  fi
}

_setup_text() { printf '%s' "$1" | tr -d '\000-\037' | sed 's/[\\"]/\\&/g'; }

# setup_begin <checkout> <what>: opens a record, unless one is open already.
setup_begin() {
  [ -z "${FUSHI_SETUP_STEPS:-}" ] || return 0
  mkdir -p "$1/.dart_tool"
  export FUSHI_SETUP_STEPS="$1/.dart_tool/fushi_setup_steps.jsonl"
  printf '{"at":%s,"ev":"setup","pid":%s,"what":"%s"}\n' \
    "$(_setup_ms)" "$$" "$(_setup_text "$2")" > "$FUSHI_SETUP_STEPS"
  trap 'setup_end $?' EXIT
}

# setup_step <name> [<what it waits for when it is slow>]: ends the one before.
setup_step() {
  [ -n "${FUSHI_SETUP_STEPS:-}" ] || return 0
  printf '{"at":%s,"ev":"step","step":"%s","on":"%s"}\n' \
    "$(_setup_ms)" "$(_setup_text "$1")" "$(_setup_text "${2:-}")" >> "$FUSHI_SETUP_STEPS"
}

setup_end() {
  printf '{"at":%s,"ev":"done","exit":%s}\n' "$(_setup_ms)" "$1" >> "$FUSHI_SETUP_STEPS"
}
