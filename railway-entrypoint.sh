#!/bin/sh
# Railway wrapper for Conductor OSS. Conductor has no login of its own, so the public port is
# nginx with HTTP basic auth in front of the UI and the whole API; the server itself listens
# on 8080, which only the private network of the project reaches. The wrapper also checks the
# variables, maps DATABASE_URL onto Spring, sizes the JVM from the memory limit, and shows a
# page that says what is wrong instead of crash-looping.
set -u

log() { echo "[railway] $*"; }

PORT="${PORT:-5000}"
API_PORT=8080
CONF=/etc/nginx/http.d/default.conf
NOTICE_DIR=/run/railway-notice
child=""

# notice STATUS MESSAGE: nginx serves one page with MESSAGE on every path. STATUS is what
# /healthz answers: 200 keeps a deploy with a configuration problem up, 503 holds the
# healthcheck while Conductor is still starting.
notice() {
  mkdir -p "$NOTICE_DIR"
  msg=$(printf '%s' "$2" | sed 's/&/\&amp;/g; s/</\&lt;/g; s/>/\&gt;/g')
  title="Conductor is not running yet"
  [ "$1" = 503 ] && title="Conductor is starting"
  cat > "$NOTICE_DIR/notice.html" <<HTML
<!doctype html><meta charset=utf-8><meta name=viewport content="width=device-width,initial-scale=1">
<title>$title</title>
<style>body{font:16px/1.5 system-ui,sans-serif;max-width:40rem;margin:4rem auto;padding:0 1rem;color:#222}
h1{font-size:1.4rem}p.m{background:#fff4e5;border-left:4px solid #f08c00;padding:.8rem 1rem}</style>
<h1>$title</h1><p class=m>$msg</p>
<p>Fix it in the service's <b>Variables</b> or <b>Settings</b> tab on Railway and the service redeploys.
The deploy logs have the details. This page reloads every 15 seconds.</p>
<script>setTimeout(function(){location.reload()},15000)</script>
HTML
  cat > "$CONF" <<NGINX
server {
  listen $PORT default_server;
  listen [::]:$PORT default_server;
  server_tokens off;
  root $NOTICE_DIR;
  add_header Cache-Control "no-store" always;
  location = /healthz { default_type text/plain; return $1 "notice\n"; }
  location = /notice.html { internal; }
  error_page 503 /notice.html;
  location / { $(if [ "$1" = 503 ]; then echo 'return 503;'; else echo 'try_files /notice.html =404;'; fi) }
}
NGINX
  start_or_reload_nginx
}

start_or_reload_nginx() {
  if [ -s /run/nginx/nginx.pid ] && kill -0 "$(cat /run/nginx/nginx.pid)" 2>/dev/null; then
    nginx -s reload
  else
    nginx
  fi
}

# park MESSAGE: show the notice for good (the deploy stays healthy, the page explains).
park() {
  log "$1"
  notice 200 "$1"
  trap 'nginx -s quit 2>/dev/null; exit 0' TERM INT
  while :; do sleep 3600 & wait $!; done
}

mkdir -p /run/nginx
# One nginx worker per host CPU is far more than one service needs.
sed -i 's/^worker_processes .*/worker_processes 2;/' /etc/nginx/nginx.conf
# nginx errors go to the deploy logs.
ln -sf /dev/stderr /var/log/nginx/error.log

# --- variables -------------------------------------------------------------------------
case "$PORT" in
  ''|*[!0-9]*) PORT=5000; park "PORT must be a number. The template sets it to 5000; restore it." ;;
esac
[ "$PORT" = "$API_PORT" ] && { PORT=5000; park "PORT must not be $API_PORT: that is the private API port of the Conductor server. Set PORT back to 5000."; }

user="${CONDUCTOR_USER:-}"
pass="${CONDUCTOR_PASSWORD:-}"
case "$user" in
  ''|*:*|*' '*) park "CONDUCTOR_USER must be a user name without spaces or colons (it is set to: '$user'). It is the login for the UI and the API." ;;
esac
[ "${#pass}" -ge 12 ] ||
  park "CONDUCTOR_PASSWORD must be at least 12 characters. It is the only thing between the internet and your workflows: the template generates one; restore it or choose a long random value."

db="${DATABASE_URL:-}"
case "$db" in
  postgres://*|postgresql://*) ;;
  *) park "DATABASE_URL must be a Postgres URL (postgresql://user:password@host:5432/db). The template sets it to \${{Postgres.DATABASE_URL}}." ;;
esac
rest=${db#*://}
creds=""
case "$rest" in *@*) creds=${rest%%@*}; rest=${rest#*@} ;; esac
hostport=${rest%%/*}
dbname=""
case "$rest" in */*) dbname=${rest#*/}; dbname=${dbname%%\?*} ;; esac
dbuser=${creds%%:*}
dbpass=""
case "$creds" in *:*) dbpass=${creds#*:} ;; esac
case "$hostport" in
  \[*\]:*) dbhost=${hostport%:*}; dbport=${hostport##*:} ;;
  \[*\]) dbhost=$hostport; dbport=5432 ;;
  *:*) dbhost=${hostport%:*}; dbport=${hostport##*:} ;;
  *) dbhost=$hostport; dbport=5432 ;;
esac
[ -n "$dbhost" ] && [ -n "$dbuser" ] && [ -n "$dbname" ] ||
  park "DATABASE_URL is missing the host, user or database name. It should look like postgresql://user:password@host:5432/db; the template sets it to \${{Postgres.DATABASE_URL}}."
# Spring reads these; a password with URL escapes (%40) is decoded first.
export SPRING_DATASOURCE_URL="jdbc:postgresql://$hostport/$dbname"
export SPRING_DATASOURCE_USERNAME="$dbuser"
SPRING_DATASOURCE_PASSWORD=$dbpass
case "$dbpass" in
  *%*) SPRING_DATASOURCE_PASSWORD=$(printf '%b' "$(printf '%s' "$dbpass" | sed 's/%\([0-9A-Fa-f][0-9A-Fa-f]\)/\\x\1/g')") ;;
esac
export SPRING_DATASOURCE_PASSWORD
unset DATABASE_URL

# --- memory ----------------------------------------------------------------------------
# Measured on Railway: the server needs about 0.3 GB besides its heap (classes, threads,
# code cache, the JavaScript engine), so the heap gets what is left of the limit, at most half
# of it once that is 340 MB or more, between 160 MB and 1 GB (CONDUCTOR_HEAP_MB for more). Live data after a collection
# was about 85 MB under steady load.
limit_mb=0
if [ -r /sys/fs/cgroup/memory.max ]; then
  m=$(cat /sys/fs/cgroup/memory.max)
  [ "$m" != max ] && limit_mb=$((m / 1024 / 1024))
fi
MIN_MB="${CONDUCTOR_MIN_MEMORY_MB:-400}"
if [ "$limit_mb" -gt 0 ] && [ "$limit_mb" -lt "$MIN_MB" ]; then
  park "This service has $limit_mb MB of memory; Conductor needs at least $MIN_MB MB. Raise the service's memory limit in Settings > Resources and redeploy."
fi
if [ -z "${JAVA_OPTS:-}" ]; then
  if [ -n "${CONDUCTOR_HEAP_MB:-}" ]; then
    heap=$CONDUCTOR_HEAP_MB
  elif [ "$limit_mb" -gt 0 ]; then
    heap=$((limit_mb - 340))
    half=$((limit_mb / 2))
    [ "$heap" -gt "$half" ] && [ "$half" -ge 340 ] && heap=$half
    [ "$heap" -lt 160 ] && heap=160
    [ "$heap" -gt 1024 ] && heap=1024
  else
    heap=1024
  fi
  # Serial GC gives memory back to the system between bursts and has the smallest overhead,
  # which suits one server on a metered plan; G1 above 2 GB of heap would buy little here.
  JAVA_OPTS="-Xms64m -Xmx${heap}m -XX:+UseSerialGC -XX:MaxHeapFreeRatio=30 -XX:MinHeapFreeRatio=10 -Xss512k -XX:+ExitOnOutOfMemoryError"
  # Under 1 GB only the quick JIT tier runs: about 75 MB less native memory (measured at a
  # 0.5 GB limit), and the server spends its time waiting on Postgres, not computing.
  if [ "$limit_mb" -gt 0 ] && [ "$limit_mb" -lt 1000 ]; then
    JAVA_OPTS="$JAVA_OPTS -XX:TieredStopAtLevel=1 -XX:ReservedCodeCacheSize=48m"
  else
    JAVA_OPTS="$JAVA_OPTS -XX:ReservedCodeCacheSize=96m"
  fi
  log "memory limit ${limit_mb} MB (0 = none): Java heap ${heap} MB"
fi
JAVA_OPTS="$JAVA_OPTS ${JAVA_OPTS_EXTRA:-}"

# --- volume ----------------------------------------------------------------------------
mkdir -p /data/files 2>/dev/null ||
  park "Cannot create /data/files for uploaded task files. Attach the volume at /data (the template does)."

# --- login ------------------------------------------------------------------------------
# Hashed on every boot, so the variable stays readable in Railway and a change takes effect
# on the next deploy.
mkdir -p /etc/nginx/railway
printf '%s:%s\n' "$user" "$(mkpasswd -m sha512 "$pass")" > /etc/nginx/railway/htpasswd
chown root:nginx /etc/nginx/railway/htpasswd
chmod 640 /etc/nginx/railway/htpasswd
unset CONDUCTOR_PASSWORD pass

proxy() {
  cat <<NGINX
  location $1 {
    proxy_pass http://127.0.0.1:$API_PORT;
    proxy_http_version 1.1;
    proxy_set_header Host \$http_host;
    proxy_set_header X-Forwarded-For \$proxy_add_x_forwarded_for;
    proxy_set_header X-Forwarded-Proto https;
    proxy_set_header Upgrade \$http_upgrade;
    proxy_set_header Connection \$connection_upgrade;
    proxy_set_header Authorization "";
    proxy_read_timeout 300s;
    proxy_buffering off;
  }
NGINX
}

write_app_conf() {
  {
    cat <<NGINX
server {
  listen $PORT default_server;
  listen [::]:$PORT default_server;
  server_tokens off;
  client_max_body_size 110m;
  # Railway's HTTP logs already list every request; workers polling would flood the deploy logs.
  access_log off;

  # Railway's healthcheck sends no password; it learns only whether the server is up.
  location = /healthz {
    auth_basic off;
    proxy_pass http://127.0.0.1:$API_PORT/health;
    access_log off;
  }

  # Browsers attach a saved login to requests that other sites trigger, so a request that
  # carries another site's Origin is refused. Workers and curl send no Origin.
  set \$origin_ok 0;
  if (\$http_origin = "") { set \$origin_ok 1; }
  if (\$http_origin = "https://\$host") { set \$origin_ok 1; }
  if (\$origin_ok = 0) { return 403 "Cross-site request refused\n"; }

  # Everything else, the UI and the whole API, needs the login.
  auth_basic "Conductor";
  auth_basic_user_file /etc/nginx/railway/htpasswd;

  location / {
    add_header Referrer-Policy "strict-origin";
    add_header X-Frame-Options "SAMEORIGIN";
    add_header X-Content-Type-Options "nosniff";
    root /usr/share/nginx/html;
    try_files \$uri /index.html;
  }
NGINX
    for p in /api /api-docs /v3/api-docs /swagger-ui /actuator /a2a /health; do proxy "$p"; done
    echo "}"
  } > "$CONF"
}

# --- run ------------------------------------------------------------------------------
cleanup() {
  [ -n "$child" ] && kill -TERM "$child" 2>/dev/null && wait "$child"
  nginx -s quit 2>/dev/null
  exit 0
}
trap cleanup TERM INT

notice 503 "Waiting for Postgres at $dbhost:$dbport. If this page stays, check that the Postgres service is running and that DATABASE_URL points at it."
dbhost_nc=$(echo "$dbhost" | tr -d '[]')
until nc -z -w 3 "$dbhost_nc" "$dbport" 2>/dev/null; do
  log "waiting for Postgres at $dbhost_nc:$dbport"
  sleep 3 & wait $!
done

cd /app/libs
# Alpine/musl: upstream preloads the glibc shims for grpc-java's native netty (see its startup.sh).
export LD_PRELOAD=/lib/libgcompat.so.0:/usr/lib/libunwind.so.8
tries=0
while :; do
  started=$(date +%s)
  notice 503 "Conductor is starting (about a minute; the first boot also creates the database tables). This page turns into the Conductor UI by itself."
  log "starting Conductor ${CONDUCTOR_VERSION:-} with: $JAVA_OPTS"
  # shellcheck disable=SC2086
  java $JAVA_OPTS -DCONDUCTOR_CONFIG_FILE=/opt/railway/railway.properties -jar conductor-server.jar &
  child=$!
  while kill -0 "$child" 2>/dev/null; do
    if wget -q -O /dev/null "http://127.0.0.1:$API_PORT/health" 2>/dev/null; then
      write_app_conf
      start_or_reload_nginx
      log "Conductor is up: UI and API on port $PORT behind the login, API without login on port $API_PORT inside the project"
      break
    fi
    sleep 2
  done
  wait "$child"
  code=$?
  child=""
  [ $(( $(date +%s) - started )) -gt 600 ] && tries=0
  tries=$((tries + 1))
  pause=$((tries * 30)); [ "$pause" -gt 300 ] && pause=300
  log "Conductor stopped with exit code $code (attempt $tries); showing the notice page and starting again in ${pause}s."
  if [ "$code" = 137 ] || [ "$code" = 3 ]; then
    why="It ran out of memory: raise the service's memory limit in Settings > Resources (the Java heap follows it)."
  else
    why="The reason is in this service's deploy logs just above this message: most often the database password in DATABASE_URL is wrong, or the database was reset."
  fi
  notice 200 "Conductor stopped with exit code $code (attempt $tries). $why It starts again by itself in $pause seconds."
  sleep "$pause" & wait $!
done
