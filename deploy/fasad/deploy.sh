#!/usr/bin/env bash
# Update the online server (game.kykyrudza.com): copies the game code (src, data, project.godot) and the
# lobby to /opt/apps/fasad, rebuilds the container and restarts it. Rooms that are open close.
# Run from the project root in Git Bash:  bash deploy/fasad/deploy.sh
# The Godot binary for the server (Linux ARM64) stays in /opt/apps/fasad/godot/godot on the server.
set -euo pipefail
KEY="${FASAD_SSH_KEY:-/d/ssh-key-2026-08-22.key}"
HOST="${FASAD_HOST:-ubuntu@92.5.180.56}"
DIR=/opt/apps/fasad

tar -cf - -C deploy/fasad Dockerfile docker-compose.yml lobby | ssh -i "$KEY" "$HOST" "mkdir -p $DIR/game && tar -xf - -C $DIR"
tar -cf - --exclude='*.import' src data project.godot icon.svg | ssh -i "$KEY" "$HOST" "rm -rf $DIR/game/src $DIR/game/data && tar -xf - -C $DIR/game"
ssh -i "$KEY" "$HOST" "cd $DIR && docker compose up -d --build 2>&1 | tail -3"
sleep 5
curl -fsS https://game.kykyrudza.com/api/health && echo
