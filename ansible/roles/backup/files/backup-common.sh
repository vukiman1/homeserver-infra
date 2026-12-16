# Settings and container handling shared by the backup and restore scripts.
set -a
# shellcheck disable=SC1091
. /etc/homeserver/backup.env
set +a
# shellcheck disable=SC1091
. /etc/homeserver/backup.conf

SNAPSHOT_TAG=homeserver
BACKUP_MARKER=/var/lib/homeserver/backup-enabled
STOPPED_RECORD=/var/lib/homeserver/stopped-apps
RECORD_STOPPED_APPS=false
STOPPED_APPS=()

# usage: lock_backup_data [SECONDS], waiting that long for a backup, restore or release to finish.
lock_backup_data() {
  exec 9>/run/homeserver-backup.lock
  flock -w "${1:-0}" 9 || { echo "another backup, restore or release is running" >&2; exit 1; }
}

dump_postgres() {
  # shellcheck disable=SC2016
  docker compose --project-directory "$1" exec -T "$2" \
    sh -c 'pg_dump --format=custom --no-password --username "$POSTGRES_USER" --dbname "$POSTGRES_DB"'
}

# A dump replaces the previous one only when it succeeds, so a failure never leaves a partial file.
dump_databases() {
  local entry app service engine dir dump failed=0
  for entry in "${DATABASE_DUMPS[@]}"; do
    IFS=: read -r app service engine <<<"$entry"
    dir="$APPS_DIR/$app/$DUMP_DIR_NAME"
    dump="$dir/$service.$engine.dump"
    install -d -m 0700 "$dir"
    if (umask 077 && "dump_$engine" "$APPS_DIR/$app" "$service" >"$dump.partial"); then
      mv "$dump.partial" "$dump"
    else
      rm -f "$dump.partial"
      echo "could not dump the $engine database of $app ($service)" >&2
      failed=1
    fi
  done
  return "$failed"
}

stop_apps() {
  local app dir running
  for app in "$@"; do
    dir="$APPS_DIR/$app"
    [ -f "$dir/compose.yaml" ] || continue
    running="$(docker compose --project-directory "$dir" ps --status running -q)"
    [ -n "$running" ] || continue
    STOPPED_APPS+=("$app")
    [ "$RECORD_STOPPED_APPS" = false ] || echo "$app" >>"$STOPPED_RECORD"
    docker compose --project-directory "$dir" stop
  done
}

start_stopped_apps() {
  local app failed=0
  for app in "${STOPPED_APPS[@]}"; do
    docker compose --project-directory "$APPS_DIR/$app" start || failed=1
  done
  STOPPED_APPS=()
  if [ "$failed" -eq 0 ] && [ "$RECORD_STOPPED_APPS" = true ]; then
    rm -f "$STOPPED_RECORD"
  fi
  return "$failed"
}

# Docker keeps a stopped container stopped across reboots, so a killed backup has to be undone explicitly.
recover_interrupted_apps() {
  [ -f "$STOPPED_RECORD" ] || return 0
  local app failed=0
  while read -r app; do
    docker compose --project-directory "$APPS_DIR/$app" start || failed=1
  done <"$STOPPED_RECORD"
  [ "$failed" -eq 0 ] && rm -f "$STOPPED_RECORD"
}

# A frozen app cannot write, so its files are as consistent as after a crash, and its running jobs survive.
pause_apps() {
  local app dir
  for app in "${PAUSED_FOR_BACKUP[@]}"; do
    dir="$APPS_DIR/$app"
    [ -f "$dir/compose.yaml" ] || continue
    [ -z "$(docker compose --project-directory "$dir" ps --status running -q)" ] || docker compose --project-directory "$dir" pause
  done
}

unpause_apps() {
  local app dir failed=0
  for app in "${PAUSED_FOR_BACKUP[@]}"; do
    dir="$APPS_DIR/$app"
    [ -f "$dir/compose.yaml" ] || continue
    [ -z "$(docker compose --project-directory "$dir" ps --status paused -q)" ] || docker compose --project-directory "$dir" unpause || failed=1
  done
  return "$failed"
}
