#!/usr/bin/env bash
set -euo pipefail

# BlazingBlue Unified Egg - INSTALL SCRIPT (Unified + bullet-proof)
# Writes into the server files directory:
#   ./curseforge_install.sh
#   ./modrinth_install.sh
#   ./ftb_install.sh
#   ./switch_modpack.sh
# Pack install happens at runtime startup via switch_modpack.sh

detect_install_dir() {
  if [[ -d "/mnt/server" ]]; then echo "/mnt/server"; return 0; fi
  if [[ -d "/home/container" ]]; then echo "/home/container"; return 0; fi
  if [[ -n "${SERVER_DIR:-}" && -d "${SERVER_DIR}" ]]; then echo "${SERVER_DIR}"; return 0; fi
  echo "."; return 0
}

DIR="$(detect_install_dir)"
mkdir -p "$DIR"
cd "$DIR"

echo "[install] Server dir: $DIR"
echo "[install] Writing BlazingBlue Unified scripts..."

# =============================================================================
# curseforge_install.sh
# =============================================================================
cat > "$DIR/curseforge_install.sh" << 'EOF'
#!/usr/bin/env bash
set -euo pipefail

detect_runtime_dir() {
  if [[ -d "/home/container" ]]; then echo "/home/container"; return 0; fi
  if [[ -d "/mnt/server" ]]; then echo "/mnt/server"; return 0; fi
  if [[ -n "${SERVER_DIR:-}" && -d "${SERVER_DIR}" ]]; then echo "${SERVER_DIR}"; return 0; fi
  echo "."; return 0
}

: "${SERVER_DIR:=$(detect_runtime_dir)}"
: "${PACK_ID:=}"              # CurseForge Modpack Project ID
: "${VERSION_ID:=latest}"     # File ID or "latest"
: "${API_KEY:=}"

CURSEFORGE_API_URL="https://api.curseforge.com/v1/mods/"
CURSEFORGE_API_HEADERS=(--header="Accept: application/json" --header="x-api-key: ${API_KEY}")

die() { echo "[curseforge] ERROR: $*" >&2; exit 1; }
need_bin() { command -v "$1" >/dev/null 2>&1 || die "Missing required binary: $1"; }

need_bin wget
need_bin jq
need_bin unzip
need_bin tar

[[ -n "${PACK_ID}" ]] || die "PACK_ID is blank."
[[ -n "${API_KEY}" ]] || die "API_KEY is blank."

mkdir -p "${SERVER_DIR}"
cd "${SERVER_DIR}"

cleanup_tmp() { rm -rf "${SERVER_DIR}/.bb_tmp_unpack" "${SERVER_DIR}/.bb_tmp2" 2>/dev/null || true; }
cleanup_tmp
trap cleanup_tmp EXIT

get_download() {
  echo "[curseforge] Retrieving project info for ${PACK_ID}..."
  local PROJECT_DATA PROJECT_TITLE
  PROJECT_DATA="$(wget -q "${CURSEFORGE_API_HEADERS[@]}" "${CURSEFORGE_API_URL}${PACK_ID}" -O -)"
  PROJECT_TITLE="$(echo "$PROJECT_DATA" | jq -r '.data.name // empty')"
  [[ -n "$PROJECT_DATA" ]] || die "Failed to retrieve project data for '${PACK_ID}'"

  local IS_SERVER_PACK=false

  if [[ -z "${VERSION_ID}" || "${VERSION_ID}" == "latest" ]]; then
    echo "[curseforge] No file ID specified; using latest file"
    VERSION_ID="$(echo "$PROJECT_DATA" | jq -r '.data.mainFileId // empty')"

    local VERSION_SERVER_PACK VERSION_SERVER_ID
    VERSION_SERVER_PACK="$(echo "$PROJECT_DATA" | jq -r --arg VERSION_ID "$VERSION_ID" '.data.latestFiles[] | select(.id|tostring==$VERSION_ID) | .isServerPack')"
    VERSION_SERVER_ID="$(echo "$PROJECT_DATA" | jq -r --arg VERSION_ID "$VERSION_ID" '.data.latestFiles[] | select(.id|tostring==$VERSION_ID) | .serverPackFileId')"

    if [[ "${VERSION_SERVER_PACK}" == "false" && -n "${VERSION_SERVER_ID}" && "${VERSION_SERVER_ID}" != "null" ]]; then
      echo "[curseforge] Found server pack file id '${VERSION_SERVER_ID}'"
      VERSION_ID="$VERSION_SERVER_ID"
      IS_SERVER_PACK=true
    elif [[ "${VERSION_SERVER_PACK}" == "true" ]]; then
      IS_SERVER_PACK=true
    fi
  else
    echo "[curseforge] Checking file id '${VERSION_ID}' exists..."
    local FILE_DATA
    FILE_DATA="$(wget -q "${CURSEFORGE_API_HEADERS[@]}" "${CURSEFORGE_API_URL}${PACK_ID}/files/${VERSION_ID}" -O -)"
    [[ -n "$FILE_DATA" ]] || die "File id '${VERSION_ID}' not found for project '${PROJECT_TITLE}'"

    IS_SERVER_PACK="$(echo "$FILE_DATA" | jq -r '.data.isServerPack // "false"')"
    if [[ "$IS_SERVER_PACK" == "false" ]]; then
      local SERVER_PACK_ID
      SERVER_PACK_ID="$(echo "$FILE_DATA" | jq -r '.data.serverPackFileId // empty')"
      if [[ -n "$SERVER_PACK_ID" && "$SERVER_PACK_ID" != "null" ]]; then
        echo "[curseforge] Found server pack file id '${SERVER_PACK_ID}'"
        VERSION_ID="$SERVER_PACK_ID"
        IS_SERVER_PACK=true
      fi
    else
      IS_SERVER_PACK=true
    fi
  fi

  [[ -n "${VERSION_ID}" && "${VERSION_ID}" != "null" ]] || die "No usable VERSION_ID found."
  if [[ "${IS_SERVER_PACK}" != "true" ]]; then
    echo "[curseforge] WARNING: file '${VERSION_ID}' is not marked as server pack; continuing anyway."
  fi

  echo "[curseforge] Getting download url for file '${VERSION_ID}'..."
  local JSON_DATA DOWNLOAD_URL
  JSON_DATA="$(wget -q "${CURSEFORGE_API_HEADERS[@]}" "${CURSEFORGE_API_URL}${PACK_ID}/files/${VERSION_ID}/download-url" -O -)"
  DOWNLOAD_URL="$(echo "$JSON_DATA" | jq -r '.data // empty')"
  [[ -n "$DOWNLOAD_URL" && "$DOWNLOAD_URL" != "null" ]] || die "No download url returned for file '${VERSION_ID}'"

  echo "[curseforge] Downloading server pack..."
  rm -f serverpack.zip 2>/dev/null || true
  wget -q "$DOWNLOAD_URL" -O serverpack.zip || die "Download failed."
}

copy_unpacked_to_root() {
  local src="$1"
  shopt -s dotglob nullglob
  local items=("${src}"/*)
  if (( ${#items[@]} == 1 )) && [[ -d "${items[0]}" ]]; then
    echo "[curseforge] Flattening single top-level folder: $(basename "${items[0]}")"
    cp -a "${items[0]}/." "${SERVER_DIR}/"
  else
    cp -a "${src}/." "${SERVER_DIR}/"
  fi
}

find_best_server_subdir() {
  local base="$1"
  local hit=""
  hit="$(find "$base" -maxdepth 4 -type f \( \
      -iname "start.sh" -o -iname "run.sh" -o -iname "startserver.sh" -o -iname "server_start.sh" -o -iname "launch.sh" -o \
      -iname "unix_args.txt" -o -iname "run.bat" -o -iname "start.bat" -o \
      -iname "*.jar" \
    \) -print 2>/dev/null | head -n1 || true)"
  [[ -n "$hit" ]] && { dirname "$hit"; return 0; }
  echo ""
}

unzip_into_tmp() {
  local zip="$1" out="$2"
  rm -rf "$out" 2>/dev/null || true
  mkdir -p "$out"
  unzip -q "$zip" -d "$out" || die "Unzip failed: $zip"
}

maybe_unzip_nested_zips() {
  local found=""
  found="$(find "${SERVER_DIR}" -maxdepth 4 -type f \( -iname "server.zip" -o -iname "*server*.zip" \) -print 2>/dev/null | head -n1 || true)"
  if [[ -n "$found" ]]; then
    echo "[curseforge] Found nested zip: $found"
    unzip_into_tmp "$found" "${SERVER_DIR}/.bb_tmp2"
    rm -f "$found" 2>/dev/null || true
    copy_unpacked_to_root "${SERVER_DIR}/.bb_tmp2"
  fi
}

finalize_perms() {
  chmod -R u+rwX "${SERVER_DIR}" || true
  for s in start.sh run.sh startserver.sh server_start.sh launch.sh; do
    [[ -f "${SERVER_DIR}/${s}" ]] && chmod +x "${SERVER_DIR}/${s}" || true
  done
}

unpack_serverpack() {
  echo "[curseforge] Unpacking serverpack.zip..."
  unzip_into_tmp "serverpack.zip" "${SERVER_DIR}/.bb_tmp_unpack"
  rm -f "serverpack.zip" 2>/dev/null || true

  copy_unpacked_to_root "${SERVER_DIR}/.bb_tmp_unpack"

  local best_dir=""
  best_dir="$(find_best_server_subdir "${SERVER_DIR}")"
  if [[ -n "${best_dir}" && "${best_dir}" != "${SERVER_DIR}" ]]; then
    if [[ ! -f "${SERVER_DIR}/start.sh" && ! -f "${SERVER_DIR}/run.sh" && ! -f "${SERVER_DIR}/unix_args.txt" ]] && \
       ! ls -1 "${SERVER_DIR}"/*.jar >/dev/null 2>&1; then
      echo "[curseforge] Detected likely server files in subdir: ${best_dir}"
      cp -a "${best_dir}/." "${SERVER_DIR}/"
    fi
  fi

  maybe_unzip_nested_zips
  finalize_perms
}

get_download
unpack_serverpack

echo "[curseforge] Install completed."
echo "[curseforge] Top-level files after install:"
ls -la "${SERVER_DIR}" || true
EOF

# =============================================================================
# modrinth_install.sh
# =============================================================================
cat > "$DIR/modrinth_install.sh" << 'EOF'
#!/usr/bin/env bash
set -euo pipefail

umask 002

detect_runtime_dir() {
  if [[ -d "/home/container" ]]; then echo "/home/container"; return 0; fi
  if [[ -d "/mnt/server" ]]; then echo "/mnt/server"; return 0; fi
  if [[ -n "${SERVER_DIR:-}" && -d "${SERVER_DIR}" ]]; then echo "${SERVER_DIR}"; return 0; fi
  echo "."; return 0
}

: "${SERVER_DIR:=$(detect_runtime_dir)}"
: "${PACK_ID:=}"
: "${VERSION_ID:=latest}"
: "${PACK_URL:=}"

die() { echo "[modrinth] ERROR: $*" >&2; exit 1; }
need_bin() { command -v "$1" >/dev/null 2>&1 || die "Missing required binary: $1"; }

need_bin wget
need_bin jq
need_bin unzip
need_bin tar
need_bin sha1sum

mkdir -p "${SERVER_DIR}"
cd "${SERVER_DIR}"

cleanup_tmp() { rm -rf "${SERVER_DIR}/.bb_mr_tmp" "${SERVER_DIR}/.bb_mr_unpack" 2>/dev/null || true; }
cleanup_tmp
trap cleanup_tmp EXIT

normalize_unpacked_perms() {
  local p="$1"
  [[ -n "$p" && -e "$p" ]] || return 0
  echo "[modrinth] Normalizing permissions under: $p"
  chmod -R u+rwX "$p" 2>/dev/null || true
  find "$p" -type d -exec chmod 755 {} \; 2>/dev/null || true
  find "$p" -type f -exec chmod 644 {} \; 2>/dev/null || true
}

download_to() {
  local url="$1" out="$2"
  rm -f "$out" 2>/dev/null || true
  wget -q "$url" -O "$out" || die "Download failed: $url"
}

pick_modrinth_download_url() {
  if [[ -n "${PACK_URL}" ]]; then
    echo "${PACK_URL}"
    return 0
  fi

  [[ -n "${PACK_ID}" ]] || die "PACK_ID is blank (need Modrinth project id) or set PACK_URL."

  local url=""
  if [[ -z "${VERSION_ID}" || "${VERSION_ID}" == "latest" ]]; then
    local versions_json
    versions_json="$(wget -q "https://api.modrinth.com/v2/project/${PACK_ID}/version" -O -)"
    url="$(echo "$versions_json" | jq -r '
      sort_by(.date_published) | reverse
      | map(select(.files and (.files|length>0)))[0].files
      | (map(select(.primary==true)) + .)[0].url
      // empty
    ')"
  else
    local ver_json
    ver_json="$(wget -q "https://api.modrinth.com/v2/version/${VERSION_ID}" -O -)"
    url="$(echo "$ver_json" | jq -r '(.files | (map(select(.primary==true)) + .)[0].url) // empty')"
  fi

  [[ -n "$url" && "$url" != "null" ]] || die "Could not determine Modrinth download URL (check PACK_ID / VERSION_ID)."
  echo "$url"
}

flatten_single_top_folder() {
  local src="$1"
  shopt -s dotglob nullglob
  local items=("${src}"/*)
  if (( ${#items[@]} == 1 )) && [[ -d "${items[0]}" ]]; then
    cp -a "${items[0]}/." "${SERVER_DIR}/"
  else
    cp -a "${src}/." "${SERVER_DIR}/"
  fi
}

install_mrpack() {
  local mrpack="$1"

  echo "[modrinth] Installing .mrpack (overrides + file downloads)..."
  rm -rf "${SERVER_DIR}/.bb_mr_unpack" 2>/dev/null || true
  mkdir -p "${SERVER_DIR}/.bb_mr_unpack"
  unzip -q "$mrpack" -d "${SERVER_DIR}/.bb_mr_unpack" || die "Unzip failed: $mrpack"

  normalize_unpacked_perms "${SERVER_DIR}/.bb_mr_unpack"

  [[ -f "${SERVER_DIR}/.bb_mr_unpack/modrinth.index.json" ]] || die "mrpack missing modrinth.index.json"

  if [[ -d "${SERVER_DIR}/.bb_mr_unpack/overrides" ]]; then
    echo "[modrinth] Copying overrides/ into server root..."
    cp -a "${SERVER_DIR}/.bb_mr_unpack/overrides/." "${SERVER_DIR}/" || true
  fi

  cp -a "${SERVER_DIR}/.bb_mr_unpack/modrinth.index.json" "${SERVER_DIR}/modrinth.index.json" 2>/dev/null || true

  local files_json="${SERVER_DIR}/.bb_mr_unpack/modrinth.index.json"
  local count
  count="$(jq -r '.files | length' "$files_json" 2>/dev/null || echo 0)"
  [[ "$count" =~ ^[0-9]+$ ]] || count=0
  echo "[modrinth] Files listed: $count"

  jq -c '.files[]' "$files_json" | while read -r item; do
    local path url sha1
    path="$(echo "$item" | jq -r '.path // empty')"
    url="$(echo "$item"  | jq -r '.downloads[0] // empty')"
    sha1="$(echo "$item" | jq -r '.hashes.sha1 // empty')"
    [[ -n "$path" && -n "$url" ]] || continue

    mkdir -p "$(dirname "${SERVER_DIR}/${path}")" || true

    if [[ -f "${SERVER_DIR}/${path}" && -n "$sha1" ]]; then
      local got
      got="$(sha1sum "${SERVER_DIR}/${path}" | awk '{print $1}' || true)"
      if [[ "$got" == "$sha1" ]]; then
        continue
      fi
    fi

    echo "[modrinth] Downloading: ${path}"
    download_to "$url" "${SERVER_DIR}/${path}"

    if [[ -n "$sha1" ]]; then
      local got
      got="$(sha1sum "${SERVER_DIR}/${path}" | awk '{print $1}' || true)"
      [[ "$got" == "$sha1" ]] || die "SHA1 mismatch for ${path}"
    fi
  done

  echo "[modrinth] mrpack install done."
}

install_zip_like() {
  local zip="$1"
  echo "[modrinth] Installing zip..."
  rm -rf "${SERVER_DIR}/.bb_mr_tmp" 2>/dev/null || true
  mkdir -p "${SERVER_DIR}/.bb_mr_tmp"
  unzip -q "$zip" -d "${SERVER_DIR}/.bb_mr_tmp" || die "Unzip failed: $zip"

  normalize_unpacked_perms "${SERVER_DIR}/.bb_mr_tmp"

  flatten_single_top_folder "${SERVER_DIR}/.bb_mr_tmp"
}

finalize_perms() {
  chmod -R u+rwX "${SERVER_DIR}" || true
  for s in start.sh run.sh startserver.sh server_start.sh launch.sh; do
    [[ -f "${SERVER_DIR}/${s}" ]] && chmod +x "${SERVER_DIR}/${s}" || true
  done
}

echo "[modrinth] Starting Modrinth install..."
url="$(pick_modrinth_download_url)"
echo "[modrinth] Download URL: $url"

base="${SERVER_DIR}/modrinth_pack"
case "$url" in
  *.mrpack*) fname="${base}.mrpack" ;;
  *.zip*)    fname="${base}.zip" ;;
  *)         fname="${base}.zip" ;;
esac

download_to "$url" "$fname"

if [[ "$fname" == *.mrpack ]]; then
  install_mrpack "$fname"
else
  install_zip_like "$fname"
fi

rm -f "$fname" 2>/dev/null || true
finalize_perms

echo "[modrinth] Install completed."
echo "[modrinth] Top-level files after install:"
ls -la "${SERVER_DIR}" || true
EOF

# =============================================================================
# ftb_install.sh
# =============================================================================
cat > "$DIR/ftb_install.sh" << 'EOF'
#!/usr/bin/env bash
set -euo pipefail

detect_runtime_dir() {
  if [[ -d "/home/container" ]]; then echo "/home/container"; return 0; fi
  if [[ -d "/mnt/server" ]]; then echo "/mnt/server"; return 0; fi
  if [[ -n "${SERVER_DIR:-}" && -d "${SERVER_DIR}" ]]; then echo "${SERVER_DIR}"; return 0; fi
  echo "."; return 0
}

: "${SERVER_DIR:=$(detect_runtime_dir)}"
: "${PACK_ID:=}"
: "${VERSION_ID:=latest}"

die() { echo "[ftb] ERROR: $*" >&2; exit 1; }
need_bin() { command -v "$1" >/dev/null 2>&1 || die "Missing required binary: $1"; }

need_bin wget
need_bin chmod
need_bin uname

[[ -n "${PACK_ID}" ]] || die "PACK_ID is blank (FTB modpack id)."

mkdir -p "${SERVER_DIR}"
cd "${SERVER_DIR}"

arch="$(uname -m)"
case "$arch" in
  x86_64|amd64) FTB_TYPE="linux" ;;
  aarch64|arm64) FTB_TYPE="arm/linux" ;;
  *) die "Unsupported arch: $arch" ;;
esac

echo "[ftb] Downloading FTB serversetup for type=${FTB_TYPE}..."
rm -f serversetup 2>/dev/null || true
wget -q "https://api.feed-the-beast.com/v1/modpacks/public/modpack/0/0/server/${FTB_TYPE}" -O serversetup \
  || die "Failed to download FTB serversetup binary"
chmod +x serversetup

echo "[ftb] Running serversetup..."
args=( -pack "${PACK_ID}" -no-java -auto -force )
if [[ -n "${VERSION_ID}" && "${VERSION_ID}" != "latest" ]]; then
  args+=( -version "${VERSION_ID}" )
fi

./serversetup "${args[@]}" || die "FTB serversetup failed"

chmod -R u+rwX "${SERVER_DIR}" || true
for s in start.sh run.sh startserver.sh server_start.sh launch.sh; do
  [[ -f "${SERVER_DIR}/${s}" ]] && chmod +x "${SERVER_DIR}/${s}" || true
done

echo "[ftb] Install completed."
echo "[ftb] Top-level files after install:"
ls -la "${SERVER_DIR}" || true
EOF

# =============================================================================
# switch_modpack.sh (unified runtime)
# Adds: bedrock + base forge/neoforge/fabric loaders
# Wipe world: ALWAYS wipes on startup while WIPE_WORLD=true
# =============================================================================
cat > "$DIR/switch_modpack.sh" << 'EOF'
#!/usr/bin/env bash
set -euo pipefail

detect_runtime_dir() {
  if [[ -d /home/container ]]; then echo /home/container; return 0; fi
  if [[ -n "${SERVER_DIR:-}" && -d "${SERVER_DIR}" ]]; then echo "${SERVER_DIR}"; return 0; fi
  if [[ -d /mnt/server ]]; then echo /mnt/server; return 0; fi
  echo .
}

SERVER_DIR="$(detect_runtime_dir)"
LOCK_FILE="${SERVER_DIR}/.modpack.lock"
LOG_FILE="${SERVER_DIR}/startup.log"

mkdir -p "${SERVER_DIR}" || true
touch "${LOG_FILE}" || true
exec > >(tee -a "${LOG_FILE}") 2>&1

norm_bool() {
  case "$(echo "${1:-}" | tr '[:upper:]' '[:lower:]' | xargs)" in
    1|true|yes|y|on)  echo "true" ;;
    0|false|no|n|off|"") echo "false" ;;
    *) echo "false" ;;
  esac
}
DEBUG="$(norm_bool "${DEBUG:-false}")"
if [[ "${DEBUG}" == "true" ]]; then set -x; fi

trap 'rc=$?; echo; echo "[switch] ERROR: command failed (rc=${rc}) at line ${LINENO}: ${BASH_COMMAND}"; echo "[switch] Tip: open ${LOG_FILE} for full log"; exit $rc' ERR

PACK_PROVIDER="${PACK_PROVIDER:-curseforge}"   # curseforge|modrinth|ftb|zip|vanilla|paper|bedrock|forge|neoforge|fabric
PACK_ID="${PACK_ID:-}"
VERSION_ID="${VERSION_ID:-latest}"
API_KEY="${API_KEY:-}"
PACK_URL="${PACK_URL:-}"
MC_VERSION="${MC_VERSION:-latest}"             # used by vanilla/paper/loaders
UPDATE_PACK="$(norm_bool "${UPDATE_PACK:-false}")"
PRESERVE_WORLD="$(norm_bool "${PRESERVE_WORLD:-false}")"
BACKUP_WORLD="$(norm_bool "${BACKUP_WORLD:-false}")"
WIPE_WORLD="$(norm_bool "${WIPE_WORLD:-false}")"
JAVA_MAJOR="${JAVA_MAJOR:-}"                  # blank = auto

# Base loader knobs (for "bring your own mods" servers)
# Forge:    set FORGE_VERSION like "1.20.1-47.2.0" (required unless you hardcode)
# NeoForge: set NEOFORGE_VERSION like "1.20.4-20.4.237" (required unless you hardcode)
# Fabric:   can be "latest" for both loader + installer
FABRIC_LOADER_VERSION="${FABRIC_LOADER_VERSION:-latest}"
FABRIC_INSTALLER_VERSION="${FABRIC_INSTALLER_VERSION:-latest}"

# Bedrock: optional override if Mojang page parsing ever breaks
BEDROCK_URL="${BEDROCK_URL:-}"

ts() { date +"%F_%H-%M-%S"; }
die() { echo "[switch] ERROR: $*" >&2; exit 1; }
need_bin() { command -v "$1" >/dev/null 2>&1 || die "Missing required binary: $1"; }

# Temp dir on mounted disk (avoid container /tmp "no space left")
export TMPDIR="${SERVER_DIR}/.bb_tmp"
mkdir -p "${TMPDIR}" >/dev/null 2>&1 || true
export _JAVA_OPTIONS="-Djava.io.tmpdir=${TMPDIR} ${_JAVA_OPTIONS:-}"
export JAVA_TOOL_OPTIONS="-Djava.io.tmpdir=${TMPDIR} ${JAVA_TOOL_OPTIONS:-}"
export TEMP="${TMPDIR}"
export TMP="${TMPDIR}"

echo "[switch] SERVER_DIR: ${SERVER_DIR}"
echo "[switch] PACK_PROVIDER: ${PACK_PROVIDER}"
echo "[switch] PACK_ID: ${PACK_ID:-<blank>}"
echo "[switch] VERSION_ID: ${VERSION_ID}"
echo "[switch] PACK_URL: ${PACK_URL:-<blank>}"
echo "[switch] MC_VERSION: ${MC_VERSION}"
echo "[switch] UPDATE_PACK: ${UPDATE_PACK}"
echo "[switch] PRESERVE_WORLD: ${PRESERVE_WORLD}"
echo "[switch] BACKUP_WORLD: ${BACKUP_WORLD}"
echo "[switch] WIPE_WORLD: ${WIPE_WORLD}"
echo "[switch] JAVA_MAJOR: ${JAVA_MAJOR:-<auto>}"
echo "[switch] Log: ${LOG_FILE}"

case "${PACK_PROVIDER}" in
  curseforge)
    [[ -n "${PACK_ID}" ]] || die "PACK_ID is blank."
    [[ -n "${API_KEY}" ]] || die "API_KEY is blank (CurseForge)."
    ;;
  modrinth)
    [[ -n "${PACK_ID}" || -n "${PACK_URL}" ]] || die "For modrinth, set PACK_ID (project id) or PACK_URL."
    ;;
  ftb)
    [[ -n "${PACK_ID}" ]] || die "PACK_ID is blank (FTB modpack id)."
    ;;
  zip)
    [[ -n "${PACK_URL}" ]] || die "PACK_URL is blank (zip provider)."
    ;;
  vanilla|paper|bedrock|forge|neoforge|fabric)
    : ;;
  *)
    die "PACK_PROVIDER='${PACK_PROVIDER}' not supported."
    ;;
esac

normalize_unpacked_perms() {
  local p="$1"
  [[ -n "$p" && -e "$p" ]] || return 0
  echo "[switch] Normalizing permissions under: $p"
  chmod -R u+rwX "$p" 2>/dev/null || true
  find "$p" -type d -exec chmod 755 {} \; 2>/dev/null || true
  find "$p" -type f -exec chmod 644 {} \; 2>/dev/null || true
}

# -----------------------------------------------------------------------------
# WORLD HELPERS (level-name aware for Java; Bedrock uses "worlds/")
# -----------------------------------------------------------------------------
world_dir_name() {
  # Bedrock Dedicated Server always uses ./worlds/
  if [[ "${PACK_PROVIDER}" == "bedrock" ]]; then
    echo "worlds"
    return 0
  fi

  local name="world"
  if [[ -f "${SERVER_DIR}/server.properties" ]]; then
    local ln
    ln="$(grep -E '^[[:space:]]*level-name=' "${SERVER_DIR}/server.properties" | tail -n1 | cut -d= -f2- | tr -d '\r' || true)"
    if [[ -n "${ln}" ]]; then
      name="${ln}"
    fi
  fi
  echo "${name}"
}

WORLD_REINSTALL_BACKUP=""

make_world_backup() {
  local reason="${1:-manual}"
  local outvar="${2:-WORLD_REINSTALL_BACKUP}"
  local wname; wname="$(world_dir_name)"
  local wpath="${SERVER_DIR}/${wname}"

  if [[ -d "${wpath}" ]]; then
    local out="${SERVER_DIR}/world-backup-${wname}-${reason}-$(ts).tgz"
    echo "[switch] Backing up world '${wname}' (${reason}) -> ${out}"
    tar -czf "${out}" -C "${SERVER_DIR}" "${wname}"
    printf -v "${outvar}" '%s' "${out}"
  else
    echo "[switch] No world folder '${wname}' to back up."
    printf -v "${outvar}" '%s' ""
  fi
}

restore_world_from_backup() {
  local src="${1:-}"
  [[ -n "${src}" && -f "${src}" ]] || return 0

  if [[ "${WIPE_WORLD}" == "true" ]]; then
    echo "[switch] WIPE_WORLD=true; skipping world restore from ${src}"
    return 0
  fi

  local wname; wname="$(world_dir_name)"
  local wpath="${SERVER_DIR}/${wname}"

  echo "[switch] Restoring world from ${src} ..."
  if [[ -d "${wpath}" ]]; then
    local moved="${wpath}.before-restore-$(ts)"
    echo "[switch] Moving existing '${wname}' -> ${moved}"
    mv "${wpath}" "${moved}" || true
  fi

  tar -xzf "${src}" -C "${SERVER_DIR}" || true
}

wipe_world_if_requested() {
  if [[ "${WIPE_WORLD}" != "true" ]]; then
    return 0
  fi
  local wname; wname="$(world_dir_name)"
  local wpath="${SERVER_DIR}/${wname}"
  echo "[switch] WIPE_WORLD=true; wiping world '${wname}' EVERY START..."
  rm -rf "${wpath}" 2>/dev/null || true
}

# IMPORTANT ORDER:
# 1) BACKUP_WORLD (if enabled) captures world BEFORE wipe
# 2) wipe_world_if_requested runs next, every start while enabled
if [[ "${BACKUP_WORLD}" == "true" ]]; then
  __bb_tmp_restart_backup=""
  make_world_backup "restart" __bb_tmp_restart_backup
  echo "[switch] Restart world backup: ${__bb_tmp_restart_backup:-<none>}"
fi
wipe_world_if_requested

# -----------------------------------------------------------------------------
# Preserve/Restore (only-if-missing restore behavior)
# -----------------------------------------------------------------------------
preserve_files() {
  local keep="${SERVER_DIR}/.switch_keep"
  echo "[switch] Preserving files -> ${keep}"
  rm -rf "${keep}" || true
  mkdir -p "${keep}"

  for f in ops.json whitelist.json banned-ips.json banned-players.json; do
    [[ -f "${SERVER_DIR}/${f}" ]] && cp -a "${SERVER_DIR}/${f}" "${keep}/" || true
  done

  [[ -f "${SERVER_DIR}/server.properties" ]] && cp -a "${SERVER_DIR}/server.properties" "${keep}/" || true

  for f in eula.txt user_jvm_args.txt unix_args.txt run.sh start.sh .serverjar; do
    [[ -f "${SERVER_DIR}/${f}" ]] && cp -a "${SERVER_DIR}/${f}" "${keep}/" || true
  done

  if [[ -d "${SERVER_DIR}/libraries" ]]; then
    echo "[switch] Preserving libraries/"
    cp -a "${SERVER_DIR}/libraries" "${keep}/" || true
  fi
  if [[ -d "${SERVER_DIR}/versions" ]]; then
    echo "[switch] Preserving versions/"
    cp -a "${SERVER_DIR}/versions" "${keep}/" || true
  fi

  # Bedrock: keep permissions + config
  for f in server.properties allowlist.json permissions.json; do
    [[ -f "${SERVER_DIR}/${f}" ]] && cp -a "${SERVER_DIR}/${f}" "${keep}/" || true
  done
}

restore_files() {
  local keep="${SERVER_DIR}/.switch_keep"
  [[ -d "${keep}" ]] || return 0

  echo "[switch] Restoring preserved files (only if missing)..."
  shopt -s nullglob
  for f in "${keep}/"*; do
    local base; base="$(basename "$f")"

    if [[ -d "$f" ]]; then
      case "$base" in
        libraries|versions)
          if [[ ! -d "${SERVER_DIR}/${base}" ]]; then
            echo "[switch] Restoring ${base}/"
            cp -a "$f" "${SERVER_DIR}/" || true
          fi
          ;;
      esac
    else
      if [[ ! -f "${SERVER_DIR}/${base}" ]]; then
        echo "[switch] Restoring ${base}"
        cp -a "$f" "${SERVER_DIR}/" || true
      fi
    fi
  done

  rm -rf "${keep}" || true
}

wipe_pack() {
  echo "[switch] Wiping pack folders..."
  rm -rf \
    "${SERVER_DIR}/mods" \
    "${SERVER_DIR}/config" \
    "${SERVER_DIR}/kubejs" \
    "${SERVER_DIR}/defaultconfigs" \
    "${SERVER_DIR}/resourcepacks" \
    "${SERVER_DIR}/shaderpacks" \
    "${SERVER_DIR}/scripts" \
    "${SERVER_DIR}/logs" \
    "${SERVER_DIR}/crash-reports" \
    "${SERVER_DIR}/tmp" \
    "${SERVER_DIR}/.jabba" \
    "${SERVER_DIR}/.bb_mr_tmp" \
    "${SERVER_DIR}/.bb_mr_unpack" \
    "${SERVER_DIR}/.bb_tmp_unpack" \
    "${SERVER_DIR}/.bb_tmp2" \
    "${SERVER_DIR}/.bb_zip_unpack" \
    "${SERVER_DIR}/serversetup" \
    "${SERVER_DIR}/neoforge-"*"-installer.jar" \
    "${SERVER_DIR}/forge-"*"-installer.jar" \
    "${SERVER_DIR}/fabric-server-launch.jar" \
    2>/dev/null || true

  rm -f \
    "${SERVER_DIR}/.serverjar" \
    "${SERVER_DIR}/manifest.json" \
    "${SERVER_DIR}/client.manifest.json" \
    "${SERVER_DIR}/modrinth.index.json" \
    "${SERVER_DIR}/serverpack.zip" \
    "${SERVER_DIR}/server.zip" \
    "${SERVER_DIR}/client.zip" \
    "${SERVER_DIR}/modrinth_pack.zip" \
    "${SERVER_DIR}/modrinth_pack.mrpack" \
    "${SERVER_DIR}/server.jar" \
    "${SERVER_DIR}/paper.jar" \
    "${SERVER_DIR}/minecraft_server."*".jar" \
    "${SERVER_DIR}/bedrock-server.zip" \
    "${SERVER_DIR}/bedrock_server" \
    2>/dev/null || true
}

# -----------------------------------------------------------------------------
# Vanilla/Paper installers
# -----------------------------------------------------------------------------
resolve_latest_release_mc() {
  need_bin wget
  need_bin jq
  local manifest
  manifest="$(wget -q "https://launchermeta.mojang.com/mc/game/version_manifest.json" -O -)"
  echo "$manifest" | jq -r '.latest.release // empty'
}

write_resolved_mc_file() {
  local v="$1"
  [[ -n "$v" ]] || return 0
  echo "$v" > "${SERVER_DIR}/.bb_mc_version" 2>/dev/null || true
}

install_vanilla() {
  need_bin wget
  need_bin jq

  local v="${MC_VERSION:-latest}"
  if [[ -z "$v" || "$v" == "latest" ]]; then
    v="$(resolve_latest_release_mc)"
  fi
  [[ -n "$v" ]] || die "Could not resolve MC_VERSION (vanilla)."

  echo "[switch] Vanilla version: ${v}"
  write_resolved_mc_file "$v"

  local manifest meta_url server_url
  manifest="$(wget -q "https://launchermeta.mojang.com/mc/game/version_manifest.json" -O -)"
  meta_url="$(echo "$manifest" | jq -r --arg v "$v" '.versions[] | select(.id==$v) | .url' | head -n1)"
  [[ -n "$meta_url" && "$meta_url" != "null" ]] || die "Could not find Mojang metadata URL for version ${v}"

  server_url="$(wget -q "$meta_url" -O - | jq -r '.downloads.server.url // empty')"
  [[ -n "$server_url" && "$server_url" != "null" ]] || die "Could not find server download URL for ${v}"

  echo "[switch] Downloading vanilla server jar..."
  rm -f "${SERVER_DIR}/server.jar" 2>/dev/null || true
  wget -q "$server_url" -O "${SERVER_DIR}/server.jar" || die "Vanilla server download failed"

  echo "server.jar" > "${SERVER_DIR}/.serverjar"
  chmod -R u+rwX "${SERVER_DIR}" || true
}

install_paper() {
  need_bin wget
  need_bin jq

  local v="${MC_VERSION:-latest}"
  if [[ -z "$v" || "$v" == "latest" ]]; then
    v="$(resolve_latest_release_mc)"
  fi
  [[ -n "$v" ]] || die "Could not resolve MC_VERSION (paper)."

  echo "[switch] Paper MC version: ${v}"
  write_resolved_mc_file "$v"

  local versions_json builds_json build dl_name
  versions_json="$(wget -q "https://api.papermc.io/v2/projects/paper" -O -)"
  if ! echo "$versions_json" | jq -e --arg v "$v" '.versions | index($v) != null' >/dev/null 2>&1; then
    die "Paper does not list MC version '${v}' (check MC_VERSION)."
  fi

  builds_json="$(wget -q "https://api.papermc.io/v2/projects/paper/versions/${v}" -O -)"
  build="$(echo "$builds_json" | jq -r '.builds[-1] // empty')"
  [[ -n "$build" && "$build" != "null" ]] || die "Could not determine latest Paper build for ${v}"

  dl_name="$(wget -q "https://api.papermc.io/v2/projects/paper/versions/${v}/builds/${build}" -O - | jq -r '.downloads.application.name // empty')"
  [[ -n "$dl_name" && "$dl_name" != "null" ]] || die "Could not determine Paper download name for ${v} build ${build}"

  local url="https://api.papermc.io/v2/projects/paper/versions/${v}/builds/${build}/downloads/${dl_name}"
  echo "[switch] Downloading Paper: ${dl_name}"
  rm -f "${SERVER_DIR}/paper.jar" 2>/dev/null || true
  wget -q "$url" -O "${SERVER_DIR}/paper.jar" || die "Paper download failed"

  echo "paper.jar" > "${SERVER_DIR}/.serverjar"
  chmod -R u+rwX "${SERVER_DIR}" || true
}

# -----------------------------------------------------------------------------
# Bedrock installer (BDS)
# -----------------------------------------------------------------------------
pick_bedrock_url() {
  # Source of truth: kittizz/bedrock-server-downloads (tracks official Mojang links)
  # - release vs preview channels
  # - per-version linux URL
  #
  # Env:
  #   BEDROCK_CHANNEL=release|preview   (default release)
  #   BEDROCK_VERSION=latest|1.21.60.10 (default latest)
  local channel="${BEDROCK_CHANNEL:-release}"
  local ver="${BEDROCK_VERSION:-latest}"

  case "$channel" in
    release|preview) : ;;
    *) die "BEDROCK_CHANNEL must be 'release' or 'preview' (got: $channel)" ;;
  esac

  need_bin wget
  need_bin jq

  local json_url="https://raw.githubusercontent.com/kittizz/bedrock-server-downloads/main/bedrock-server-downloads.json"
  local data
  data="$(wget -q "$json_url" -O - || true)"
  [[ -n "$data" ]] || die "Failed to fetch Bedrock download index (network or GitHub down)."

  if [[ -z "$ver" || "$ver" == "latest" ]]; then
    ver="$(echo "$data" | jq -r --arg c "$channel" '
      .[$c] | keys
      | sort_by(split(".") | map(tonumber))
      | last // empty
    ')"
    [[ -n "$ver" && "$ver" != "null" ]] || die "Could not determine latest Bedrock version for channel=$channel"
  fi

  local url
  url="$(echo "$data" | jq -r --arg c "$channel" --arg v "$ver" '.[$c][$v].linux.url // empty')"
  [[ -n "$url" && "$url" != "null" ]] || die "Could not find Bedrock Linux URL for channel=$channel version=$ver"

  echo "[switch] Bedrock channel=${channel} version=${ver}" >&2
  echo "$url"
}

install_bedrock() {
  need_bin wget
  need_bin unzip
  need_bin jq
  need_bin tar

  echo "[switch] Installing Bedrock Dedicated Server..."

  local url zip tmp
  url="$(pick_bedrock_url)"
  echo "[switch] Bedrock download URL: ${url}"

  zip="${SERVER_DIR}/bedrock-server.zip"
  tmp="${SERVER_DIR}/.bb_bedrock_unpack"

  rm -f "$zip" 2>/dev/null || true
  rm -rf "$tmp" 2>/dev/null || true
  mkdir -p "$tmp"

  echo "[switch] Downloading Bedrock..."
  wget -q --timeout=30 --tries=3 "$url" -O "$zip" || die "Bedrock download failed."

  echo "[switch] Unpacking Bedrock..."
  unzip -q "$zip" -d "$tmp" || die "Bedrock unzip failed."
  rm -f "$zip" 2>/dev/null || true

  # Bedrock zip is typically flat; but we still flatten if a single folder exists.
  shopt -s dotglob nullglob
  local items
  items=("$tmp"/*)
  if (( ${#items[@]} == 1 )) && [[ -d "${items[0]}" ]]; then
    cp -a "${items[0]}/." "${SERVER_DIR}/"
  else
    cp -a "$tmp/." "${SERVER_DIR}/"
  fi
  rm -rf "$tmp" 2>/dev/null || true

  chmod -R u+rwX "${SERVER_DIR}" || true
  chmod +x "${SERVER_DIR}/bedrock_server" 2>/dev/null || true

  # Marker used by start_server to choose bedrock path
  echo "bedrock" > "${SERVER_DIR}/.bb_server_mode" 2>/dev/null || true

  echo "[switch] Bedrock installed."
}

# -----------------------------------------------------------------------------
# Base loaders: Fabric / Forge / NeoForge
# -----------------------------------------------------------------------------
install_fabric() {
  need_bin wget
  need_bin jq

  local mc="${MC_VERSION:-latest}"
  if [[ -z "$mc" || "$mc" == "latest" ]]; then
    mc="$(resolve_latest_release_mc)"
  fi
  [[ -n "$mc" ]] || die "Could not resolve MC_VERSION (fabric)."
  write_resolved_mc_file "$mc"

  local loader="${FABRIC_LOADER_VERSION:-latest}"
  local installer="${FABRIC_INSTALLER_VERSION:-latest}"

  if [[ "$loader" == "latest" ]]; then
    loader="$(wget -q "https://meta.fabricmc.net/v2/versions/loader/${mc}" -O - | jq -r '.[0].loader.version // empty')"
  fi
  [[ -n "$loader" ]] || die "Could not resolve FABRIC_LOADER_VERSION for MC ${mc}"

  if [[ "$installer" == "latest" ]]; then
    installer="$(wget -q "https://meta.fabricmc.net/v2/versions/installer" -O - | jq -r '.[0].version // empty')"
  fi
  [[ -n "$installer" ]] || die "Could not resolve FABRIC_INSTALLER_VERSION"

  local url="https://meta.fabricmc.net/v2/versions/loader/${mc}/${loader}/${installer}/server/jar"
  echo "[switch] Downloading Fabric server jar..."
  rm -f "${SERVER_DIR}/fabric-server-launch.jar" 2>/dev/null || true
  wget -q "$url" -O "${SERVER_DIR}/fabric-server-launch.jar" || die "Fabric download failed"

  echo "fabric-server-launch.jar" > "${SERVER_DIR}/.serverjar"
  chmod -R u+rwX "${SERVER_DIR}" || true
  echo "[switch] Fabric installed (MC=${mc}, loader=${loader}, installer=${installer})."
}

install_forge() {
  need_bin wget
  need_bin java

  local fv="${FORGE_VERSION:-}"
  [[ -n "$fv" ]] || die "FORGE_VERSION is required for PACK_PROVIDER=forge (example: 1.20.1-47.2.0)"

  # Forge maven layout: net/minecraftforge/forge/<forge_version>/forge-<forge_version>-installer.jar
  local url="https://maven.minecraftforge.net/net/minecraftforge/forge/${fv}/forge-${fv}-installer.jar"
  local out="${SERVER_DIR}/forge-${fv}-installer.jar"

  echo "[switch] Downloading Forge installer: ${fv}"
  rm -f "$out" 2>/dev/null || true
  wget -q "$url" -O "$out" || die "Forge installer download failed (check FORGE_VERSION)."

  echo "[switch] Running Forge installer..."
  (cd "${SERVER_DIR}" && java -jar "$out" --installServer) || die "Forge installer failed"
  chmod -R u+rwX "${SERVER_DIR}" || true
  echo "[switch] Forge installed."
}

install_neoforge() {
  need_bin wget
  need_bin java

  local v="${MC_VERSION:-latest}"
  [[ -n "$v" && "$v" != "latest" ]] || die "For NeoForge base, set MC_VERSION explicitly (e.g. 1.20.4)."

  local nv="${NEOFORGE_VERSION:-latest}"
  nv="$(echo "$nv" | tr -d '\r' | xargs || true)"
  if [[ -z "$nv" || "$nv" == "latest" ]]; then
    # Best-effort: try to resolve latest from NeoForged maven metadata
    need_bin curl
    local meta latest
    meta="$(curl -fsSL "https://maven.neoforged.net/releases/net/neoforged/neoforge/maven-metadata.xml" || true)"
    latest="$(echo "$meta" | grep -Eo '<version>[^<]+</version>' | sed -E 's#</?version>##g' | tail -n1 || true)"
    nv="${latest:-}"
    [[ -n "$nv" ]] || die "Could not resolve latest NeoForge version. Set NEOFORGE_VERSION explicitly (e.g. 1.20.4-20.4.237)."
  fi

  echo "[switch] Installing NeoForge for MC ${v} (NEOFORGE_VERSION=${nv})"

  # Some users provide "20.4.237" while maven often uses the full "1.20.4-20.4.237".
  # We'll try both forms.
  local cand1 cand2 tried=()
  cand1="${nv}"
  cand2="${nv#*-}"   # strip leading mc prefix if present (no-op if none)

  for cand in "$cand1" "$cand2"; do
    [[ -n "$cand" ]] || continue
    # de-dupe
    if printf '%s\n' "${tried[@]}" | grep -qx "$cand"; then
      continue
    fi
    tried+=("$cand")

    local base="https://maven.neoforged.net/releases/net/neoforged/neoforge/${cand}"
    local jar="neoforge-${cand}-installer.jar"
    local url="${base}/${jar}"

    echo "[switch] Trying NeoForge installer: ${jar}"
    rm -f "${SERVER_DIR}/${jar}" 2>/dev/null || true
    if wget -q "$url" -O "${SERVER_DIR}/${jar}" ; then
      echo "[switch] Downloaded NeoForge installer: ${jar}"
      # Run installer (server) into current dir
      java -jar "${jar}" --installServer || die "NeoForge installer failed"
      # NeoForge typically creates run.sh / user_jvm_args.txt / libraries, etc.
      echo "run.sh" > "${SERVER_DIR}/.bb_start_prefer" 2>/dev/null || true
      chmod -R u+rwX "${SERVER_DIR}" || true
      return 0
    fi
  done

  die "NeoForge installer download failed (check NEOFORGE_VERSION)."
}

# -----------------------------------------------------------------------------
# Provider installers
# -----------------------------------------------------------------------------
run_installer() {
  echo "[switch] Running installer for provider=${PACK_PROVIDER}..."
  case "${PACK_PROVIDER}" in
    curseforge)
      [[ -x "${SERVER_DIR}/curseforge_install.sh" ]] || die "Missing: curseforge_install.sh"
      SERVER_DIR="${SERVER_DIR}" PACK_ID="${PACK_ID}" VERSION_ID="${VERSION_ID}" API_KEY="${API_KEY}" \
        bash "${SERVER_DIR}/curseforge_install.sh"
      ;;
    modrinth)
      [[ -x "${SERVER_DIR}/modrinth_install.sh" ]] || die "Missing: modrinth_install.sh"
      SERVER_DIR="${SERVER_DIR}" PACK_ID="${PACK_ID}" VERSION_ID="${VERSION_ID}" PACK_URL="${PACK_URL}" \
        bash "${SERVER_DIR}/modrinth_install.sh"
      ;;
    ftb)
      [[ -x "${SERVER_DIR}/ftb_install.sh" ]] || die "Missing: ftb_install.sh"
      SERVER_DIR="${SERVER_DIR}" PACK_ID="${PACK_ID}" VERSION_ID="${VERSION_ID}" \
        bash "${SERVER_DIR}/ftb_install.sh"
      ;;
    zip)
      need_bin wget
      need_bin unzip
      echo "[switch] Downloading zip from PACK_URL..."
      rm -f "${SERVER_DIR}/serverpack.zip" 2>/dev/null || true
      wget -q "${PACK_URL}" -O "${SERVER_DIR}/serverpack.zip" || die "Download failed: PACK_URL"
      rm -rf "${SERVER_DIR}/.bb_zip_unpack" 2>/dev/null || true
      mkdir -p "${SERVER_DIR}/.bb_zip_unpack"
      unzip -q "${SERVER_DIR}/serverpack.zip" -d "${SERVER_DIR}/.bb_zip_unpack" || die "Unzip failed"
      rm -f "${SERVER_DIR}/serverpack.zip" 2>/dev/null || true

      normalize_unpacked_perms "${SERVER_DIR}/.bb_zip_unpack"

      shopt -s dotglob nullglob
      local items
      items=("${SERVER_DIR}/.bb_zip_unpack"/*)
      if (( ${#items[@]} == 1 )) && [[ -d "${items[0]}" ]]; then
        cp -a "${items[0]}/." "${SERVER_DIR}/"
      else
        cp -a "${SERVER_DIR}/.bb_zip_unpack/." "${SERVER_DIR}/"
      fi
      rm -rf "${SERVER_DIR}/.bb_zip_unpack" 2>/dev/null || true
      chmod -R u+rwX "${SERVER_DIR}" || true
      ;;
    vanilla) install_vanilla ;;
    paper)   install_paper ;;
    bedrock) install_bedrock ;;
    fabric)  install_fabric ;;
    forge)   install_forge ;;
    neoforge) install_neoforge ;;
  esac
}

# -----------------------------------------------------------------------------
# Java selection helpers
# -----------------------------------------------------------------------------
detect_mc_version() {
  local v=""

  if [[ -f "${SERVER_DIR}/.bb_mc_version" ]]; then
    v="$(cat "${SERVER_DIR}/.bb_mc_version" 2>/dev/null || true)"
    [[ -n "$v" ]] && { echo "$v"; return 0; }
  fi

  if [[ -n "${MC_VERSION:-}" && "${MC_VERSION}" != "latest" ]]; then
    echo "${MC_VERSION}"
    return 0
  fi

  if [[ -f "${SERVER_DIR}/variables.txt" ]]; then
    v="$(grep -E '^MINECRAFT_VERSION=' "${SERVER_DIR}/variables.txt" | head -n1 | cut -d= -f2- | tr -d '"' | tr -d "'" | tr -d ' ' || true)"
    [[ -n "$v" ]] && { echo "$v"; return 0; }
  fi

  if [[ -f "${SERVER_DIR}/modrinth.index.json" ]]; then
    v="$(jq -r '.dependencies.minecraft // empty' "${SERVER_DIR}/modrinth.index.json" 2>/dev/null || true)"
    [[ -n "$v" ]] && { echo "$v"; return 0; }
  fi

  if [[ -f "${SERVER_DIR}/manifest.json" ]]; then
    v="$(jq -r '(.minecraft.version? // .minecraftVersion? // empty) | strings' "${SERVER_DIR}/manifest.json" 2>/dev/null \
      | grep -E '^1\.' | head -n1 || true)"
    [[ -n "$v" ]] && { echo "$v"; return 0; }
  fi

  v="$(ls -1 "${SERVER_DIR}"/minecraft_server.*.jar 2>/dev/null | sed -n 's/.*minecraft_server\.\([0-9][0-9.]*\)\.jar/\1/p' | head -n1 || true)"
  [[ -n "$v" ]] && { echo "$v"; return 0; }

  echo ""
}

choose_java_from_mc() {
  local mc="${1:-}" major minor patch
  if [[ -z "$mc" ]]; then echo 21; return 0; fi

  major="$(echo "$mc" | cut -d. -f1)"
  minor="$(echo "$mc" | cut -d. -f2)"
  patch="$(echo "$mc" | cut -d. -f3 2>/dev/null || true)"; patch="${patch:-0}"

  if [[ "$major" != "1" ]]; then echo 21; return 0; fi
  if (( minor > 20 )); then echo 21; return 0; fi
  if (( minor == 20 && patch >= 5 )); then echo 21; return 0; fi
  if (( minor >= 18 && minor <= 20 )); then echo 17; return 0; fi
  if (( minor == 17 )); then echo 17; return 0; fi
  echo 8
}

export_java() {
  local wanted="${1:-}"
  [[ -n "$wanted" ]] || die "export_java called with empty version"
  local jhome="/opt/java/${wanted}"
  [[ -x "${jhome}/bin/java" ]] || die "Java ${wanted} missing in image: ${jhome}/bin/java"

  export JAVA_HOME="${jhome}"
  export PATH="${JAVA_HOME}/bin:${PATH}"
  export JAVA="${JAVA_HOME}/bin/java"
  export JAVACMD="${JAVA_HOME}/bin/java"

  export SKIP_JAVA_INSTALL=true
  export DISABLE_JABBA=true
  export SKIP_JAVA_CHECK=true

  echo "[switch] JAVA_HOME=${JAVA_HOME}"
  echo "[switch] Effective java: ${JAVA}"
  "${JAVA}" -version || true
}

maybe_select_java() {
  echo "[switch] Selecting Java runtime..."
  if [[ -n "${JAVA_MAJOR}" ]]; then
    echo "[switch] Java override requested: ${JAVA_MAJOR}"
    export_java "${JAVA_MAJOR}"
    return 0
  fi

  local mc wanted
  mc="$(detect_mc_version || true)"
  wanted="$(choose_java_from_mc "${mc}")"

  if [[ "$wanted" == "8" && -f "${SERVER_DIR}/unix_args.txt" ]]; then
    echo "[switch] unix_args.txt detected; bumping Java from 8 -> 17 (argfile support)"
    wanted="17"
  fi

  echo "[switch] Detected MC version: ${mc:-<unknown>}"
  echo "[switch] Auto-selected Java: ${wanted}"
  export_java "${wanted}"
}

has_any_start_artifact() {
  # Bedrock
  [[ -x "${SERVER_DIR}/bedrock_server" ]] && return 0

  for s in start.sh run.sh startserver.sh server_start.sh launch.sh; do
    [[ -f "${SERVER_DIR}/${s}" ]] && return 0
  done
  [[ -f "${SERVER_DIR}/unix_args.txt" ]] && return 0
  [[ -f "${SERVER_DIR}/.serverjar" ]] && return 0
  ls -1 "${SERVER_DIR}"/*.jar >/dev/null 2>&1 && return 0
  [[ -f "${SERVER_DIR}/start.bat" || -f "${SERVER_DIR}/run.bat" ]] && return 0
  return 1
}

ensure_eula_true() {
  if [[ ! -f "${SERVER_DIR}/eula.txt" ]]; then
    echo "eula=true" > "${SERVER_DIR}/eula.txt"
    return 0
  fi
  if grep -qi '^eula=false' "${SERVER_DIR}/eula.txt"; then
    sed -i 's/^eula=false/eula=true/i' "${SERVER_DIR}/eula.txt" || true
  fi
  if ! grep -qi '^eula=true' "${SERVER_DIR}/eula.txt"; then
    echo "eula=true" >> "${SERVER_DIR}/eula.txt"
  fi
}

patch_restart_loops_if_needed() {
  for f in "${SERVER_DIR}/start.sh" "${SERVER_DIR}/run.sh"; do
    [[ -f "$f" ]] || continue
    if grep -qiE "restart(ing)? (server )?(in|after) [0-9]+" "$f" && grep -qE "while[[:space:]]+true" "$f"; then
      if [[ -f "${SERVER_DIR}/.bb_restartloop_patched" ]]; then
        return 0
      fi
      echo "[switch] Detected auto-restart loop in $(basename "$f"); patching to single-run..."
      cp -a "$f" "${f}.bak.$(ts)" || true
      sed -i '0,/while[[:space:]]\+true[[:space:]]*;[[:space:]]*do/s//for __bb_once in 1; do/' "$f" 2>/dev/null || true
      sed -i '0,/while[[:space:]]\+true[[:space:]]*$/s//for __bb_once in 1/' "$f" 2>/dev/null || true
      chmod +x "$f" 2>/dev/null || true
      touch "${SERVER_DIR}/.bb_restartloop_patched" || true
      echo "[switch] Restart loop patched."
      return 0
    fi
  done
  return 0
}

start_server() {
  cd "${SERVER_DIR}"

  # Bedrock start
  if [[ -x "./bedrock_server" ]]; then
    echo "[switch] Starting Bedrock Dedicated Server..."
    exec ./bedrock_server
  fi

  maybe_select_java
  ensure_eula_true
  patch_restart_loops_if_needed

  if [[ -f "./start.sh" ]]; then
    chmod +x ./start.sh 2>/dev/null || true
    echo "[switch] Starting via ./start.sh (JAVA=${JAVA})"
    exec bash ./start.sh
  fi

  if [[ -f "./run.sh" ]]; then
    chmod +x ./run.sh 2>/dev/null || true
    echo "[switch] Starting via ./run.sh (JAVA=${JAVA})"
    exec bash ./run.sh
  fi

  for s in startserver.sh server_start.sh launch.sh; do
    if [[ -f "./${s}" ]]; then
      chmod +x "./${s}" 2>/dev/null || true
      echo "[switch] Starting via ./${s} (JAVA=${JAVA})"
      exec bash "./${s}"
    fi
  done

  if [[ -f "unix_args.txt" ]]; then
    echo "[switch] Starting via @unix_args.txt"
    sed -i 's/\r$//' unix_args.txt 2>/dev/null || true
    exec java \
      $([[ -f user_jvm_args.txt ]] && printf %s "@user_jvm_args.txt") \
      -Xms128M -Xmx${SERVER_MEMORY:-2048}M \
      -Djava.io.tmpdir="${TMPDIR}" \
      -Dterminal.jline=false -Dterminal.ansi=true \
      @unix_args.txt
  fi

  if [[ -f ".serverjar" ]]; then
    local jar
    jar="$(cat .serverjar || true)"
    [[ -n "${jar}" ]] || die ".serverjar exists but is empty"
    echo "[switch] Starting via -jar ${jar}"
    exec java \
      $([[ -f user_jvm_args.txt ]] && printf %s "@user_jvm_args.txt") \
      -Xms128M -Xmx${SERVER_MEMORY:-2048}M \
      -Djava.io.tmpdir="${TMPDIR}" \
      -Dterminal.jline=false -Dterminal.ansi=true \
      -jar "${jar}" nogui
  fi

  local guess=""
  guess="$(ls -1 *.jar 2>/dev/null | head -n 1 || true)"
  if [[ -n "${guess}" ]]; then
    echo "[switch] No known start files found; guessing jar: ${guess}"
    exec java \
      $([[ -f user_jvm_args.txt ]] && printf %s "@user_jvm_args.txt") \
      -Xms128M -Xmx${SERVER_MEMORY:-2048}M \
      -Djava.io.tmpdir="${TMPDIR}" \
      -Dterminal.jline=false -Dterminal.ansi=true \
      -jar "${guess}" nogui
  fi

  echo "[switch] Debug listing (top-level):"
  ls -la "${SERVER_DIR}" || true
  die "No runnable start method found after install."
}

# -----------------------------------------------------------------------------
# Install decision
# -----------------------------------------------------------------------------
DESIRED_KEY="${PACK_PROVIDER}:${PACK_ID}:${VERSION_ID}:${PACK_URL}:${MC_VERSION}:${FORGE_VERSION:-}:${NEOFORGE_VERSION:-}:${FABRIC_LOADER_VERSION:-}:${FABRIC_INSTALLER_VERSION:-}"
CURRENT_KEY=""
[[ -f "${LOCK_FILE}" ]] && CURRENT_KEY="$(cat "${LOCK_FILE}" || true)"

echo "[switch] Current key: ${CURRENT_KEY:-<none>}"
echo "[switch] Desired key: ${DESIRED_KEY}"

needs_reinstall_due_to_missing_start=false
if [[ "${CURRENT_KEY}" == "${DESIRED_KEY}" ]]; then
  if ! has_any_start_artifact; then
    echo "[switch] Pack lock matches but start artifacts are missing; forcing reinstall."
    needs_reinstall_due_to_missing_start=true
  fi
fi

if [[ "${UPDATE_PACK}" == "true" || "${CURRENT_KEY}" != "${DESIRED_KEY}" || "${needs_reinstall_due_to_missing_start}" == "true" ]]; then
  echo "[switch] Reinstall triggered."

  if [[ "${UPDATE_PACK}" == "true" ]]; then
    make_world_backup "update" WORLD_REINSTALL_BACKUP
  elif [[ "${PRESERVE_WORLD}" == "true" ]]; then
    make_world_backup "reinstall" WORLD_REINSTALL_BACKUP
  fi

  preserve_files
  wipe_pack

  # If we are reinstalling AND WIPE_WORLD is on, ensure it stays wiped (including after installer)
  if [[ "${WIPE_WORLD}" == "true" ]]; then
    wipe_world_if_requested
  fi

  # Ensure Java exists for installers that need it
  case "${PACK_PROVIDER}" in
    forge|neoforge|fabric|vanilla|paper|curseforge|modrinth|ftb|zip)
      maybe_select_java
      ;;
  esac

  run_installer

  # Wipe world AGAIN after installer (covers packs/installers that generate a fresh world folder)
  if [[ "${WIPE_WORLD}" == "true" ]]; then
    wipe_world_if_requested
  fi

  restore_files
  restore_world_from_backup "${WORLD_REINSTALL_BACKUP}"

  ensure_eula_true

  if ! has_any_start_artifact; then
    echo "[switch] After reinstall, still no start artifacts."
    echo "[switch] Top-level files:"
    ls -la "${SERVER_DIR}" || true
    die "Install completed but pack does not include a runnable start method."
  fi

  echo "${DESIRED_KEY}" > "${LOCK_FILE}"
  echo "[switch] Install complete. Lock updated."
else
  echo "[switch] Pack unchanged; no reinstall."
fi

start_server
EOF

# =============================================================================
# Bullet-proofing: normalize CRLF, chmod, and syntax-check
# =============================================================================
echo "[install] Normalizing line endings + permissions..."
for f in "$DIR/curseforge_install.sh" "$DIR/modrinth_install.sh" "$DIR/ftb_install.sh" "$DIR/switch_modpack.sh"; do
  sed -i 's/\r$//' "$f" 2>/dev/null || true
  chmod +x "$f" 2>/dev/null || true
done

echo "[install] Optional syntax check (won't fail install if bash -n is unavailable)..."
if command -v bash >/dev/null 2>&1; then
  for f in "$DIR/curseforge_install.sh" "$DIR/modrinth_install.sh" "$DIR/ftb_install.sh" "$DIR/switch_modpack.sh"; do
    bash -n "$f" 2>/dev/null || echo "[install] WARN: bash -n failed for $(basename "$f")"
  done
fi

echo "[install] Done."
echo "[install] Startup should be:"
echo "[install]   bash -lc 'cd /home/container && exec bash ./switch_modpack.sh'"
exit 0