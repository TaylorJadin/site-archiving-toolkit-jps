#!/usr/bin/env bash
#
# Installs or updates the Site Archiving Toolkit on a Docker Engine node.
#
# The toolkit is a single Go binary. It's built from source in a throwaway
# golang container, so the node only needs Docker and git. Running this again
# updates it: crawls, settings and the queue are left alone, and a crawl in
# progress keeps going (it runs in its own container).
#
# It also moves an install of the earlier script version (a git checkout in
# the toolkit's folder) over to the new app, keeping its crawls and its
# archive.ini settings.
#
# Usage:
#   install.sh [--ref BRANCH] [--url https://example.com] [--password PASSWORD]
#
#   --ref       branch or tag of the toolkit to build (default: master)
#   --url       the address people use to reach the web server
#   --password  a password for the web server (username "archive")
#
# --url and --password only apply when the toolkit's .env settings file is
# created, on a new install or when moving from the script version. After that,
# change them in the app (press s) or in /root/site-archiving-toolkit/.env.

set -euo pipefail

REPO=https://github.com/TaylorJadin/site-archiving-toolkit
REF=master
DATA_DIR=/root/site-archiving-toolkit
LIB_DIR=/usr/local/lib/site-archiving-toolkit
BIN=/usr/local/bin/site-archiving-toolkit
GO_IMAGE=golang:1
SERVER_URL=""
SERVER_PASSWORD=""

RUNNER_CONTAINER=site-archiving-toolkit-runner
SERVER_CONTAINER=site-archiving-toolkit-server

while [ $# -gt 0 ]; do
	case "$1" in
	--ref) REF=$2; shift 2 ;;
	--url) SERVER_URL=$2; shift 2 ;;
	--password) SERVER_PASSWORD=$2; shift 2 ;;
	-h | --help) sed -n '2,24p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
	*) echo "Unknown option: $1" >&2; exit 1 ;;
	esac
done

log() { printf '\n==> %s\n' "$*"; }

container_running() {
	[ -n "$(docker ps -q --filter "name=^$1\$")" ]
}

if ! docker version >/dev/null 2>&1; then
	echo "Docker isn't available. Start the Docker service and try again." >&2
	exit 1
fi

# ---- Move over from the script version -------------------------------------

if [ -d "$DATA_DIR/.git" ]; then
	log "Moving from the script version of the toolkit"
	# Stop its crawls and its web server (Apache on port 80, which the new
	# server needs).
	screen -S site-archiving-toolkit -X quit >/dev/null 2>&1 || true
	for name in httrack webrecorder; do
		docker rm -f "$name" >/dev/null 2>&1 || true
	done
	if [ "$(docker inspect -f '{{.Config.Image}}' apache 2>/dev/null || true)" = httpd ]; then
		docker rm -f apache >/dev/null
	fi
	docker image rm site-archiving-toolkit-webrecorder site-archiving-toolkit-httrack >/dev/null 2>&1 || true
	# Remove the scripts, keeping what git doesn't track: crawls and archive.ini
	# (which the new app copies its Browsertrix settings from).
	(cd "$DATA_DIR" && git ls-files -z | xargs -0 rm -f)
	rm -rf "$DATA_DIR/.git"
	find "$DATA_DIR" -mindepth 1 -maxdepth 1 -type d -empty -delete
fi

# ---- Build the app -----------------------------------------------------------

log "Building the Site Archiving Toolkit ($REF)"
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
git clone --quiet --depth 1 --branch "$REF" "$REPO" "$work/src"
version="$REF-$(git -C "$work/src" rev-parse --short HEAD)"
docker run --rm \
	-v "$work/src:/src" -w /src \
	-e CGO_ENABLED=0 -e GOFLAGS=-buildvcs=false \
	"$GO_IMAGE" \
	go build -trimpath -ldflags "-s -w -X main.version=$version" -o /src/site-archiving-toolkit .
# The Go image is large and only needed to build, so it doesn't stay.
docker image rm "$GO_IMAGE" >/dev/null 2>&1 || true

# Replace the binary with a rename, so a copy of the app that's open keeps
# running.
mkdir -p "$LIB_DIR"
install -m 0755 "$work/src/site-archiving-toolkit" "$LIB_DIR/site-archiving-toolkit.new"
mv -f "$LIB_DIR/site-archiving-toolkit.new" "$LIB_DIR/site-archiving-toolkit"

# A wrapper on the PATH that always uses the toolkit's folder, so the app finds
# its settings and crawls wherever it's run from.
cat >"$BIN" <<EOF
#!/bin/sh
exec $LIB_DIR/site-archiving-toolkit --dir $DATA_DIR "\$@"
EOF
chmod 0755 "$BIN"

# ---- Shell aliases -----------------------------------------------------------

# Earlier installs appended aliases that ran the old scripts.
touch /root/.bashrc
sed -i -E \
	-e '/^# Site Archiving Toolkit aliases$/d' \
	-e '/^alias (archive|attach|quit-crawlers|start-server|stop-server)="cd \/root\/site-archiving-toolkit && \.\/[a-z-]+\.sh"/d' \
	-e '/^# >>> site-archiving-toolkit >>>$/,/^# <<< site-archiving-toolkit <<<$/d' \
	/root/.bashrc
if [ -n "$(tail -c 1 /root/.bashrc)" ]; then echo >>/root/.bashrc; fi
cat >>/root/.bashrc <<'EOF'
# >>> site-archiving-toolkit >>>
# Shortcuts for the Site Archiving Toolkit. Run site-archiving-toolkit help for
# everything it can do.
alias sat='site-archiving-toolkit'
alias archive='site-archiving-toolkit archive'
alias attach='site-archiving-toolkit'
alias quit-crawlers='site-archiving-toolkit stop'
alias start-server='site-archiving-toolkit server start'
alias stop-server='site-archiving-toolkit server stop'
# <<< site-archiving-toolkit <<<
EOF

# ---- Settings ----------------------------------------------------------------

# quote_value quotes a value the way the toolkit writes it in .env.
quote_value() {
	case "$1" in
	'' | *[[:space:]\"\'\#\\\$\`=]*)
		local v=${1//\\/\\\\}
		printf '"%s"' "${v//\"/\\\"}"
		;;
	*) printf '%s' "$1" ;;
	esac
}

set_setting() {
	local line
	line="$1=$(quote_value "$2")"
	LINE=$line awk -v key="$1" \
		'index($0, key "=") == 1 { print ENVIRON["LINE"]; next } { print }' \
		"$DATA_DIR/.env" >"$DATA_DIR/.env.new"
	mv -f "$DATA_DIR/.env.new" "$DATA_DIR/.env"
}

new_settings=false
if [ ! -f "$DATA_DIR/.env" ]; then
	new_settings=true
	mkdir -p "$DATA_DIR"
	# The app makes .env with the default settings (and copies the ones in an
	# old archive.ini) the first time it runs.
	"$BIN" status >/dev/null
	if [ -n "$SERVER_URL" ]; then
		set_setting SERVER_URL "$SERVER_URL"
		# The platform's load balancer handles HTTPS in front of the server.
		set_setting SERVER_HTTPS false
	fi
	if [ -n "$SERVER_PASSWORD" ]; then
		set_setting SERVER_PASSWORD "$SERVER_PASSWORD"
	fi
fi

# ---- Docker images and the web server ---------------------------------------

if container_running "$RUNNER_CONTAINER"; then
	log "Skipping the Browsertrix Crawler update while a crawl is running"
	echo "Run site-archiving-toolkit update when it's done."
else
	# Build the crawler now, with the newest Browsertrix Crawler, so the first
	# crawl doesn't have to wait for it.
	log "Updating Browsertrix Crawler"
	"$BIN" update
fi

# Start the server on a new install, and restart one that's running so it uses
# the new version. (server start serves every archive.)
if $new_settings || container_running "$SERVER_CONTAINER"; then
	log "Starting the web server"
	"$BIN" server start
fi

docker image prune -f >/dev/null

log "Site Archiving Toolkit $version is ready"
echo "Run site-archiving-toolkit to open it, or site-archiving-toolkit help for its commands."
echo "Settings and crawls are in $DATA_DIR."
