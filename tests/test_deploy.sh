#!/usr/bin/env bash
# Runs the playbook against the test VM and checks the resulting machine.
set -euo pipefail
# shellcheck source=tests/lib.sh
. "$(dirname "$0")/lib.sh"

if ! vm 'test -e apps'; then
  for value in unset empty; do
    if [ "$value" = unset ]; then
      if (unset BESZEL_KEY; play) >"$LOG" 2>&1; then fail "play succeeded with BESZEL_KEY unset"; fi
    else
      if BESZEL_KEY='' play >"$LOG" 2>&1; then fail "play succeeded with BESZEL_KEY empty"; fi
    fi
    grep -q BESZEL_KEY "$LOG" || fail "error does not name BESZEL_KEY ($value)"
    vm 'test ! -e apps && ! command -v docker' || fail "server changed although a secret is $value"
    pass "$value secret stops the play before any change"
  done
else
  skip "missing-secret checks need a fresh VM"
fi

play >"$LOG" 2>&1 || { tail -30 "$LOG"; fail "first run"; }
pass "first run"
assert_unchanged_run
pass "second run changes nothing"

sleep 15
for container in beszel beszel-agent dozzle udemy-studio; do
  [ "$(vm "docker inspect -f '{{.State.Running}} {{.RestartCount}}' $container")" = "true 0" ] || fail "$container is not running steadily"
done
pass "containers running"
vm 'docker ps -a --format {{.Names}}' | grep -qx cloudflared && fail "skipped app was deployed"
pass "skipped app not deployed"
for port in 8090 8080 8765; do
  listeners="$(vm "ss -Hltn 'sport = :$port'" | awk '{print $4}')"
  [ "$listeners" = "$VM_IP:$port" ] || fail "port $port listens on '$listeners'"
done
pass "ports bound to the bind IP only"

reach_from_outside() { curl -s -o /dev/null --max-time 5 "http://$VM_IP:8765/"; }
vm "curl -s -o /dev/null --max-time 5 http://$VM_IP:8765/" || fail "the machine itself cannot reach a published port"
reach_from_outside && fail "a machine outside the VPN reaches a published port"
vm 'sudo iptables -F DOCKER-USER'
reach_from_outside || fail "the port is closed even without the rule, so the check above proves nothing"
vm 'sudo systemctl restart restrict-published-ports && sudo systemctl restart docker'
sleep 15
vm "curl -s -o /dev/null --max-time 5 http://$VM_IP:8765/" || fail "udemy-studio did not come back after a Docker restart"
reach_from_outside && fail "the rule is lost when Docker restarts"
pass "published ports refuse machines outside the VPN"
for file in apps/beszel/.env apps/dozzle/.env apps/dozzle/data/users.yml; do
  [ "$(vm "sudo stat -c %a $file")" = 600 ] || fail "$file is not mode 600"
done
vm 'sudo cat apps/dozzle/data/users.yml' | grep -qF "$DOZZLE_PASSWORD_HASH" || fail "password hash was altered"
pass "secret files protected and intact"
[ "$(vm 'systemctl is-enabled homeserver-heartbeat.timer')" = enabled ] || fail "heartbeat timer disabled"
vm 'test -x /usr/local/bin/thermal-log && ! systemctl is-enabled thermal-log.timer >/dev/null 2>&1' || fail "thermal timer must stay off without sensors"
vm 'systemctl is-enabled hardware-limits.service' >/dev/null 2>&1 && fail "hardware limits must stay off without the laptop sensors"
vm 'sudo /usr/local/sbin/apply-hardware-limits' >"$LOG" 2>&1 && fail "unavailable hardware limits were reported as applied"
for setting in max_perf_pct platform_profile charge_control_start_threshold charge_control_end_threshold charge_types; do
  grep -q "could not set .*/$setting" "$LOG" || fail "one unavailable limit stopped the others: $setting was not tried"
done
pass "timers"
echo "ALL PASSED"
