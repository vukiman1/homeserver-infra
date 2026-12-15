#!/usr/bin/env bash
# Runs the playbook against the test VM and checks the resulting machine.
set -euo pipefail
# shellcheck source=tests/lib.sh
. "$(dirname "$0")/lib.sh"

PROBE_IMAGE=busybox:1.37.0
LOGIN_EMAIL=tester@example.com
LOGIN_PASSWORD=test-only-password
LOGIN_HEADER="Cf-Access-Authenticated-User-Email: $LOGIN_EMAIL"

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
for port in 8090 8765; do
  listeners="$(vm "ss -Hltn 'sport = :$port'" | awk '{print $4}')"
  [ "$listeners" = "$VM_IP:$port" ] || fail "port $port listens on '$listeners'"
done
[ -z "$(vm 'docker port dozzle')" ] || fail "Dozzle publishes a port, so anyone reaching it could forge the login header"
pass "ports bound to the bind IP only"

from_tunnel() { vm "docker run --rm --network tunnel $PROBE_IMAGE wget -q -O /dev/null $*"; }
from_tunnel "http://dozzle:8080/api/version" && fail "Dozzle answered without the Cloudflare login header"
from_tunnel "--header '$LOGIN_HEADER' http://dozzle:8080/api/version" || fail "Dozzle refused the Cloudflare login header"
pass "Dozzle answers only requests carrying the Cloudflare login"

vm "curl -s -o /dev/null -X POST -H 'Content-Type: application/json' -d '{\"email\":\"$LOGIN_EMAIL\",\"password\":\"$LOGIN_PASSWORD\"}' http://$VM_IP:8090/api/beszel/create-user"
from_tunnel "--post-data '' --header '$LOGIN_HEADER' http://beszel:8090/api/collections/users/auth-refresh" || fail "Beszel ignored the Cloudflare login header"
pass "Beszel signs in with the Cloudflare login header from the tunnel"

reach_from_outside() { curl -s -o /dev/null --max-time 5 "http://$VM_IP:8765/"; }
vm "curl -s -o /dev/null --max-time 5 http://$VM_IP:8765/" || fail "the machine itself cannot reach a published port"
reach_from_outside && fail "a machine outside the VPN reaches a published port"
vm 'sudo iptables -F DOCKER-USER'
reach_from_outside || fail "the port is closed even without the rule, so the check above proves nothing"
curl -sf -o /dev/null --max-time 5 -X POST -H "$LOGIN_HEADER" "http://$VM_IP:8090/api/collections/users/auth-refresh" \
  && fail "Beszel trusted the login header from a machine outside the tunnel network"
vm 'sudo systemctl restart restrict-published-ports && sudo systemctl restart docker'
sleep 15
vm "curl -s -o /dev/null --max-time 5 http://$VM_IP:8765/" || fail "udemy-studio did not come back after a Docker restart"
reach_from_outside && fail "the rule is lost when Docker restarts"
pass "published ports refuse machines outside the VPN, and Beszel ignores their login header"
for file in apps/beszel/.env apps/dozzle/.env; do
  [ "$(vm "sudo stat -c %a $file")" = 600 ] || fail "$file is not mode 600"
done
pass "secret files protected"
[ "$(vm 'systemctl is-enabled homeserver-heartbeat.timer')" = enabled ] || fail "heartbeat timer disabled"
vm 'test -x /usr/local/bin/thermal-log && ! systemctl is-enabled thermal-log.timer >/dev/null 2>&1' || fail "thermal timer must stay off without sensors"
vm 'systemctl is-enabled hardware-limits.service' >/dev/null 2>&1 && fail "hardware limits must stay off without the laptop sensors"
vm 'sudo /usr/local/sbin/apply-hardware-limits' >"$LOG" 2>&1 && fail "unavailable hardware limits were reported as applied"
for setting in max_perf_pct platform_profile charge_control_start_threshold charge_control_end_threshold charge_types; do
  grep -q "could not set .*/$setting" "$LOG" || fail "one unavailable limit stopped the others: $setting was not tried"
done
pass "timers"
echo "ALL PASSED"
