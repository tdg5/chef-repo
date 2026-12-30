#!/usr/bin/env bash
#
# Test when a ups::client node would shut down: it takes the ups-event script from
# the recipe and upssched.conf from its template, and feeds them NUT's events with
# a stub `upsc` as the UPS and a stub `logger`. Nothing is installed or shut down,
# and no UPS, root or network is needed. Needs a ruby: the one on PATH, or the one
# Cinc brings.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
COOKBOOK="$SCRIPT_DIR/../cookbooks/ups"

RUBY=""
for candidate in ruby /opt/cinc-workstation/embedded/bin/ruby /opt/cinc/embedded/bin/ruby; do
  if command -v "$candidate" >/dev/null 2>&1; then
    RUBY="$candidate"
    break
  fi
done
[ -n "$RUBY" ] || { echo "FAIL: no ruby on PATH or in /opt/cinc*" >&2; exit 1; }

WORK_DIR="$(mktemp -d)"
trap 'rm -rf "$WORK_DIR"' EXIT
export LOG="$WORK_DIR/log"
STUBS="$WORK_DIR/stubs"
mkdir "$STUBS"

# Just enough of Chef's recipe DSL to write out the files the test needs.
cat > "$WORK_DIR/render.rb" <<'RUBY'
require 'erb'

COOKBOOK, OUT = ARGV
ATTRIBUTES = Hash.new { |hash, key| hash[key] = Hash.new(&hash.default_proc) }

def default
  ATTRIBUTES
end

def node
  ATTRIBUTES
end

class Resource
  def initialize(name)
    @out = File.join(OUT, File.basename(name))
  end

  def content(text)
    File.write(@out, text)
  end

  def source(name)
    @template = File.read("#{COOKBOOK}/templates/default/#{name}")
  end

  def variables(vars)
    context = Object.new
    vars.each { |key, value| context.instance_variable_set("@#{key}", value) }
    File.write(@out, ERB.new(@template, trim_mode: '-').result(context.instance_eval { binding }))
  end

  def method_missing(*); end

  def respond_to_missing?(*)
    true
  end
end

%i(package execute service).each { |type| define_method(type) { |*| } }
%i(file template).each do |type|
  define_method(type) { |name, &block| Resource.new(name).instance_eval(&block) }
end

ATTRIBUTES['root_user'] = { 'username' => 'root', 'group' => 'root' }
load "#{COOKBOOK}/attributes/default.rb"
load "#{COOKBOOK}/recipes/client.rb"
RUBY
"$RUBY" "$WORK_DIR/render.rb" "$COOKBOOK" "$WORK_DIR"
sh -n "$WORK_DIR/ups-event"

# UPS_STATUS is what the UPS reports; empty means it can't be read.
cat > "$STUBS/upsc" <<'STUB'
#!/bin/sh
[ "$*" = 'ups@192.168.1.23:3493 ups.status' ] || { echo "unexpected: upsc $*" >> "$LOG"; exit 1; }
[ -n "$UPS_STATUS" ] || { echo 'Error: Connection failure: Connection refused' >&2; exit 1; }
echo "$UPS_STATUS"
STUB
cat > "$STUBS/logger" <<'STUB'
#!/bin/sh
echo "$*" >> "$LOG"
STUB
chmod +x "$STUBS"/*

FAILED=0

# event <NUT event> <status>: run what upssched.conf has the event run at once.
event() {
  local action
  : > "$LOG"
  while read -r action; do
    UPS_STATUS="$2" PATH="$STUBS:$PATH" sh "$WORK_DIR/ups-event" "$action"
  done < <(sed -n "s/^AT $1 \* EXECUTE //p" "$WORK_DIR/upssched.conf")
}

# check <case> <acts|ignored|silent>
check() {
  local got=silent
  if grep -q 'unexpected\|unknown event' "$LOG"; then
    got=error
  elif grep -q 'would shut down now' "$LOG"; then
    got=acts
  elif grep -q 'not shutting down' "$LOG"; then
    got=ignored
  fi
  if [ "$got" = "$2" ]; then
    echo "ok: $1: $2"
  else
    echo "FAIL: $1: $got, want $2" >&2
    cat "$LOG" >&2
    FAILED=1
  fi
}

event LOWBATT 'OB DISCHRG LB'
check 'low battery during an outage' acts
event LOWBATT 'LB OB'
check 'low battery during an outage, words in another order' acts
event LOWBATT 'OL CHRG LB'
check 'low battery while recharging on mains power' ignored
event LOWBATT 'OL CHRG LB NOTOB OBX'
check 'a word that only contains OB' ignored
event LOWBATT ''
check 'low battery, then the status cannot be read' acts
event LOWBATT 'FSD OL LB'
check 'low battery with a forced shutdown, on mains power' acts

event ONBATT 'OB DISCHRG LB'
check 'the power goes out with the battery already low' acts
event ONBATT 'OB DISCHRG'
check 'the power goes out with a good battery' silent
event ONBATT 'OL CHRG LB'
check 'the power is back before the check' silent
event ONBATT ''
check 'the power goes out and the status cannot be read' silent

# The timer covers every outage, whatever the status says.
grep -qx 'AT ONBATT \* START-TIMER on-battery 300' "$WORK_DIR/upssched.conf" ||
  { echo 'FAIL: no on-battery timer' >&2; FAILED=1; }
for status in 'OB DISCHRG' ''; do
  : > "$LOG"
  UPS_STATUS="$status" PATH="$STUBS:$PATH" sh "$WORK_DIR/ups-event" on-battery
  check "the timer runs out, status '$status'" acts
done

exit "$FAILED"
