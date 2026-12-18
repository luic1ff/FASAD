# ФАСАД online: the lobby (Node, no dependencies) and the headless Godot it starts for every room.
# Debian-based Node image: the official Godot Linux build needs glibc (Alpine's musl will not run it).
# Build context: deploy/fasad, with godot/godot (Linux ARM64 or x86_64 binary) and game/ (src, data,
# project.godot) copied in by deploy.sh.
FROM node:22-bookworm-slim

ENV HOME=/tmp \
    GODOT_BIN=/opt/godot/godot \
    GAME_DIR=/opt/fasad \
    PORT=8080

COPY godot/godot /opt/godot/godot
COPY game/ /opt/fasad/
COPY lobby/ /opt/lobby/

# Warm the project once so every room starts fast (scripts parsed, .godot cache written).
RUN chmod +x /opt/godot/godot && (/opt/godot/godot --headless --path /opt/fasad --import || true) \
    && chown -R node:node /tmp /opt/fasad

USER node
EXPOSE 8080
CMD ["node", "/opt/lobby/server.js"]
