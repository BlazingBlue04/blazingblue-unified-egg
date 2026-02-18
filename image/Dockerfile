# BlazingBlue multi-java yolk for Pterodactyl
# Includes: jq, unzip, curl, wget, tar, rsync + Java JREs (8/11/17/21)
# Base: Debian Bookworm slim

FROM debian:bookworm-slim AS base

ENV DEBIAN_FRONTEND=noninteractive \
    LANG=C.UTF-8 \
    LC_ALL=C.UTF-8

RUN apt-get update && apt-get install -y --no-install-recommends \
      ca-certificates \
      bash \
      coreutils \
      curl \
      wget \
      jq \
      unzip \
      tar \
      gzip \
      xz-utils \
      rsync \
      procps \
      tzdata \
    && rm -rf /var/lib/apt/lists/*

# ---- download JREs from Adoptium (Temurin) ----
RUN mkdir -p /opt/java

RUN bash -lc 'set -euo pipefail; \
  fetch_java() { \
    v="$1"; \
    echo "Downloading Temurin ${v}..."; \
    mkdir -p "/opt/java/${v}"; \
    for kind in jre jdk; do \
      url="https://api.adoptium.net/v3/binary/latest/${v}/ga/linux/x64/${kind}/hotspot/normal/eclipse"; \
      echo "  -> trying ${kind}: ${url}"; \
      if curl -fsSL "$url" -o "/tmp/java${v}.tar.gz"; then \
        tar -xzf "/tmp/java${v}.tar.gz" -C "/opt/java/${v}" --strip-components=1; \
        rm -f "/tmp/java${v}.tar.gz"; \
        "/opt/java/${v}/bin/java" -version; \
        return 0; \
      fi; \
    done; \
    echo "ERROR: Could not download Temurin ${v}"; \
    exit 1; \
  }; \
  fetch_java 21; \
  fetch_java 17; \
  fetch_java 11; \
  fetch_java 8; \
  true'

# ---- java selector ----
RUN cat > /usr/local/bin/bb-java-select <<'EOF'
#!/usr/bin/env bash
set -euo pipefail

mc_version="${1:-}"
loader="${2:-}"

choose_from_mc() {
  local v="$1" major minor patch
  major="$(echo "$v" | cut -d. -f1)"
  minor="$(echo "$v" | cut -d. -f2)"
  patch="$(echo "$v" | cut -d. -f3 2>/dev/null || true)"
  patch="${patch:-0}"

  if [[ "$major" != "1" ]]; then echo 17; return; fi
  if (( minor > 20 )); then echo 21; return; fi
  if (( minor == 20 && patch >= 5 )); then echo 21; return; fi
  if (( minor >= 18 && minor <= 20 )); then echo 17; return; fi
  if (( minor == 17 )); then echo 17; return; fi
  echo 8
}

wanted="${JAVA_MAJOR:-}"
if [[ -z "$wanted" ]]; then
  if [[ -n "$mc_version" ]]; then
    wanted="$(choose_from_mc "$mc_version")"
  else
    wanted=17
  fi
fi

jhome="/opt/java/${wanted}"
if [[ ! -x "${jhome}/bin/java" ]]; then
  echo "[bb-java-select] ERROR: Java ${wanted} not present at ${jhome}" >&2
  exit 1
fi

export JAVA_HOME="$jhome"
export PATH="$JAVA_HOME/bin:$PATH"

echo "[bb-java-select] Using Java ${wanted} (mc=${mc_version:-unknown}, loader=${loader:-unknown})"
java -version
EOF

RUN chmod +x /usr/local/bin/bb-java-select

# =========================
# Installer target (ROOT)
# =========================
FROM base AS installer
USER root
WORKDIR /home/server
CMD ["bash"]

# =========================
# Runtime target (UID 988)
# =========================
FROM base AS runtime

RUN groupadd -g 988 container \
 && useradd -m -d /home/container -s /bin/bash -u 988 -g 988 container \
 && mkdir -p /home/container \
 && chown -R 988:988 /home/container

USER container
WORKDIR /home/container

# IMPORTANT: run switch_modpack automatically if Wings doesn't override the command
CMD ["bash","-lc","cd /home/container && exec bash ./switch_modpack.sh"]
