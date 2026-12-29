#!/usr/bin/env bash
# Runs the playbook against the test VM and checks the resulting machine.
set -euo pipefail
# shellcheck source=tests/lib.sh
. "$(dirname "$0")/lib.sh"

PROBE_IMAGE=busybox:1.37.0
LOGIN_EMAIL=tester@example.com
LOGIN_PASSWORD=test-only-password
LOGIN_HEADER="Cf-Access-Authenticated-User-Email: $LOGIN_EMAIL"
HOMEPAGE_HOST_HEADER="Host: home.kimanlab.online"
HOMEPAGE_NETWORK=homepage_default
SITE_MONITOR_CARDS=("Apps|Udemy Studio" "Apps|FileBrowser" "System|Beszel" "System|Dozzle")
SITE_MONITOR_UP_MAX_STATUS=403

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
for container in beszel beszel-agent dozzle filebrowser udemy-studio homepage docker-proxy; do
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
[ -z "$(vm 'docker port filebrowser')" ] || fail "FileBrowser publishes a port, so anyone reaching it could forge the login header"
[ -z "$(vm 'docker port homepage')" ] || fail "Homepage publishes a port, so it is reachable without the Cloudflare login"
pass "ports bound to the bind IP only"

from_tunnel() { vm "docker run --rm --network tunnel $PROBE_IMAGE wget -q -O /dev/null $*"; }
from_tunnel "http://dozzle:8080/api/version" && fail "Dozzle answered without the Cloudflare login header"
from_tunnel "--header '$LOGIN_HEADER' http://dozzle:8080/api/version" || fail "Dozzle refused the Cloudflare login header"
pass "Dozzle answers only requests carrying the Cloudflare login"

FILES_URL="'http://filebrowser/api/resources?source=Drives&path=/'"
from_tunnel "$FILES_URL" && fail "FileBrowser answered without the Cloudflare login header"
from_tunnel "--header '$LOGIN_HEADER' $FILES_URL" || fail "FileBrowser refused the Cloudflare login header"
pass "FileBrowser answers only requests carrying the Cloudflare login"

vm "curl -s -o /dev/null -X POST -H 'Content-Type: application/json' -d '{\"email\":\"$LOGIN_EMAIL\",\"password\":\"$LOGIN_PASSWORD\"}' http://$VM_IP:8090/api/beszel/create-user"
from_tunnel "--post-data '' --header '$LOGIN_HEADER' http://beszel:8090/api/collections/users/auth-refresh" || fail "Beszel ignored the Cloudflare login header"
pass "Beszel signs in with the Cloudflare login header from the tunnel"

homepage_api() {
  vm "docker run --rm --network tunnel $PROBE_IMAGE wget -q -O - --header '$HOMEPAGE_HOST_HEADER' 'http://homepage:3000/api/$1'"
}
from_tunnel "--header '$HOMEPAGE_HOST_HEADER' http://homepage:3000/" || fail "Homepage refused its own hostname"
homepage_api 'docker/statuses?server=local' | grep -q '"udemy-studio":{"status":"running"' || fail "Homepage cannot list containers through the proxy"
homepage_api 'docker/stats?server=local' | grep -q '"udemy-studio":{"cpu":' || fail "Homepage cannot read container stats through the proxy"
pass "Homepage answers on its hostname and reads container status and stats"

json_field() { python3 -c 'import json, sys; print(json.load(sys.stdin)[sys.argv[1]])' "$1"; }
site_monitor_query() {
  python3 -c 'import sys, urllib.parse; group, service = sys.argv[1].split("|"); print(urllib.parse.urlencode({"groupName": group, "serviceName": service}))' "$1"
}
for card in "${SITE_MONITOR_CARDS[@]}"; do
  status="$(homepage_api "siteMonitor?$(site_monitor_query "$card")" | json_field status)" || fail "the $card card has no working site monitor"
  [ "$status" -le "$SITE_MONITOR_UP_MAX_STATUS" ] || fail "the $card site monitor reports $status, so its card shows the app as down"
done
pass "every monitored card shows its app as up"

disk_size() { python3 -c 'import json, sys; print(json.load(sys.stdin)["drive"]["size"])'; }
host_disk_size="$(vm "df -B1 --output=size / | tail -1" | tr -d ' ')"
[ "$(homepage_api 'widgets/resources?type=disk&target=/' | disk_size)" = "$host_disk_size" ] \
  || fail "Homepage reports a disk size other than the machine's root disk"
pass "Homepage reports the machine's root disk"

from_tunnel "http://docker-proxy:2375/version" && fail "the Docker proxy is reachable from the tunnel network"
from_homepage_network() { vm "docker run --rm --network $HOMEPAGE_NETWORK $PROBE_IMAGE wget -q -O /dev/null $*"; }
from_homepage_network "http://docker-proxy:2375/containers/json" && fail "the Docker proxy answers containers other than Homepage"
from_homepage() { vm "docker exec homepage wget -q -O /dev/null $*"; }
from_homepage "http://docker-proxy:2375/containers/json" || fail "Homepage cannot reach the Docker proxy, so the refusals below prove nothing"
from_homepage "http://docker-proxy:2375/containers/udemy-studio/json" && fail "the Docker proxy lets Homepage read container settings, which hold secrets"
from_homepage "'http://docker-proxy:2375/containers/udemy-studio/archive?path=/'" && fail "the Docker proxy lets Homepage download container files"
from_homepage "--post-data '' http://docker-proxy:2375/containers/udemy-studio/stop" && fail "the Docker proxy accepted a write"
pass "the Docker proxy only lets Homepage list containers and read their stats"

vm 'echo "title: drifted" >> apps/homepage/config/settings.yaml'
play >"$LOG" 2>&1 || { tail -30 "$LOG"; fail "run after config drift"; }
vm 'grep -q drifted apps/homepage/config/settings.yaml' && fail "the drifted config file was not restored"
vm 'docker exec homepage grep -q drifted /app/config/settings.yaml' && fail "Homepage still reads the drifted config"
pass "a changed config file is restored and the app reads the restored copy"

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
