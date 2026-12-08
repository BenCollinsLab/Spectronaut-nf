#!/usr/bin/env bash
# ==============================================================================
# build_spectronaut_sif.sh
#
# Build a versioned Spectronaut Apptainer/Singularity (.sif) container directly
# on an HPC cluster (no root, Docker, or WSL2 required).
#
# Usage:
#   ./Container/build_spectronaut_sif.sh <spectronaut_version> [options]
#
# Example:
#   ./Container/build_spectronaut_sif.sh 21.0.260602.94842
# ==============================================================================

set -euo pipefail

# ==============================================================================
# Cluster-specific configuration (edit here or override via environment vars)
# ==============================================================================

# Environment module for Apptainer/Singularity (leave empty if on system PATH)
APPTAINER_MODULE="${APPTAINER_MODULE:-apps/apptainer/1.5.1}"

# Container runtime command ("apptainer" or "singularity")
CONTAINER_CMD="${CONTAINER_CMD:-apptainer}"

# Base output directory; each build creates:
#   ${OUTPUT_BASE_DIR}/${VERSION}/spectronaut_${VERSION}.sif
OUTPUT_BASE_DIR="${OUTPUT_BASE_DIR:-/opt/apps/sbs_prot_apps/Spectronaut-nf/Container}"

# Fast node-local temp directory for Apptainer build extraction
BUILD_TMP_BASE="${BUILD_TMP_BASE:-/tmp}"

# Cache directory for downloaded Docker/OCI base layers
APPTAINER_CACHE_BASE="${APPTAINER_CACHE_BASE:-${BUILD_TMP_BASE}/${USER}_apptainer_cache}"

# Command prefix for post-build verification on a compute node (e.g. "srun -p k2-hipri").
# Set to "" to run verification directly on the current host.
VERIFY_CMD_PREFIX="${VERIFY_CMD_PREFIX:-srun -p k2-hipri}"

# Permissions applied to the created version directory and .sif image
OUTPUT_CHMOD="${OUTPUT_CHMOD:-a+rX}"

# Base URL for Biognosys Spectronaut Linux .deb installers
# Final URL format: ${BIOGNOSYS_BASE_URL}/SN<major>/Spectronaut_<version>.deb
BIOGNOSYS_BASE_URL="${BIOGNOSYS_BASE_URL:-https://files.biognosys.com/058_Spectronaut/Installer}"

# Base OCI/Docker image (Ubuntu 22.04 with .NET 8 runtime & ASP.NET Core runtime
# preinstalled — avoids downloading dotnet-sdk-8.0 via apt-get)
BASE_IMAGE="${BASE_IMAGE:-mcr.microsoft.com/dotnet/aspnet:8.0-jammy}"

# Optional path to a custom Spectronaut modification repository to import after
# building (writes into $HOME/.config, which Nextflow bind-mounts at runtime).
MOD_REPOSITORY="${MOD_REPOSITORY:-}"

# ==============================================================================
# CLI argument parsing
# ==============================================================================

usage() {
    cat <<EOF
Usage: $(basename "$0") <spectronaut_version> [options]

Arguments:
  <spectronaut_version>   Exact Spectronaut version (e.g. 21.0.260602.94842).
                          Derives folder SN<major> (e.g. SN21) and downloads:
                            \${BIOGNOSYS_BASE_URL}/SN<major>/Spectronaut_<version>.deb

Options:
  --deb <path>            Use a local Spectronaut .deb file instead of downloading
  --mod-repo <path>       Import a custom modification repository after building
                          (runs SpectronautCMD.dll --importModRepository <path>)
  --output-base <dir>     Override base output directory (default: ${OUTPUT_BASE_DIR})
  --module <name>         Override Apptainer module name (pass "" to skip module load)
  --keep-deb              Keep a copy of the .deb installer in the output directory
  --skip-verify           Skip post-build verification test
  --force                 Overwrite existing .sif if present
  -h, --help              Show this help message

Environment overrides (for porting to other HPC clusters):
  APPTAINER_MODULE        Currently: '${APPTAINER_MODULE}'
  CONTAINER_CMD           Currently: '${CONTAINER_CMD}'
  OUTPUT_BASE_DIR         Currently: '${OUTPUT_BASE_DIR}'
  BUILD_TMP_BASE          Currently: '${BUILD_TMP_BASE}'
  APPTAINER_CACHE_BASE    Currently: '${APPTAINER_CACHE_BASE}'
  VERIFY_CMD_PREFIX       Currently: '${VERIFY_CMD_PREFIX}'
  BIOGNOSYS_BASE_URL      Currently: '${BIOGNOSYS_BASE_URL}'
  BASE_IMAGE              Currently: '${BASE_IMAGE}'
  MOD_REPOSITORY          Currently: '${MOD_REPOSITORY}'

Examples:
  $(basename "$0") 21.0.260602.94842
  $(basename "$0") 21.0.260602.94842 --mod-repo /path/to/modRepository --force
  APPTAINER_MODULE="" VERIFY_CMD_PREFIX="" $(basename "$0") 21.0.260602.94842 --output-base ./Container
EOF
}

VERSION=""
LOCAL_DEB=""
KEEP_DEB=false
SKIP_VERIFY=false
FORCE=false

while [[ $# -gt 0 ]]; do
    case "$1" in
        -h|--help)
            usage
            exit 0
            ;;
        --deb)
            LOCAL_DEB="${2:?ERROR: --deb requires a file path}"
            shift 2
            ;;
        --mod-repo)
            MOD_REPOSITORY="${2:?ERROR: --mod-repo requires a path}"
            shift 2
            ;;
        --output-base)
            OUTPUT_BASE_DIR="${2:?ERROR: --output-base requires a directory path}"
            shift 2
            ;;
        --module)
            APPTAINER_MODULE="${2-}"
            shift 2
            ;;
        --keep-deb)
            KEEP_DEB=true
            shift
            ;;
        --skip-verify)
            SKIP_VERIFY=true
            shift
            ;;
        --force)
            FORCE=true
            shift
            ;;
        -*)
            echo "ERROR: Unknown option: $1" >&2
            usage >&2
            exit 1
            ;;
        *)
            if [[ -z "$VERSION" ]]; then
                VERSION="$1"
                shift
            else
                echo "ERROR: Unexpected positional argument: $1" >&2
                usage >&2
                exit 1
            fi
            ;;
    esac
done

if [[ -z "$VERSION" ]]; then
    echo "ERROR: Spectronaut version is required." >&2
    usage >&2
    exit 1
fi

if [[ ! "$VERSION" =~ ^[0-9]+\.[0-9]+([.0-9A-Za-z_-]*)$ ]]; then
    echo "ERROR: Invalid version format '${VERSION}'. Expected e.g. 21.0.260602.94842" >&2
    exit 1
fi

if [[ -n "$MOD_REPOSITORY" && ! -e "$MOD_REPOSITORY" ]]; then
    echo "ERROR: Modification repository path not found: ${MOD_REPOSITORY}" >&2
    exit 1
fi

# ==============================================================================
# Derived paths and URLs
# ==============================================================================

MAJOR_VERSION="${VERSION%%.*}"
SN_SERIES="SN${MAJOR_VERSION}"
DEB_FILENAME="Spectronaut_${VERSION}.deb"
DOWNLOAD_URL="${BIOGNOSYS_BASE_URL%/}/${SN_SERIES}/${DEB_FILENAME}"

OUTPUT_DIR="${OUTPUT_BASE_DIR%/}/${VERSION}"
SIF_NAME="spectronaut_${VERSION}.sif"
SIF_PATH="${OUTPUT_DIR}/${SIF_NAME}"
DEF_SAVED_PATH="${OUTPUT_DIR}/spectronaut_${VERSION}.def"

if [[ -e "$SIF_PATH" && "$FORCE" != true ]]; then
    echo "ERROR: Target image already exists: ${SIF_PATH}" >&2
    echo "Re-run with --force to overwrite." >&2
    exit 1
fi

# ==============================================================================
# Load Apptainer / Singularity module
# ==============================================================================

if [[ -n "$APPTAINER_MODULE" ]]; then
    if ! type module >/dev/null 2>&1; then
        for init_script in /etc/profile.d/modules.sh /usr/share/Modules/init/bash; do
            if [[ -f "$init_script" ]]; then
                # shellcheck disable=SC1090
                source "$init_script"
                break
            fi
        done
    fi

    if type module >/dev/null 2>&1; then
        echo "Loading module: ${APPTAINER_MODULE}"
        module load "${APPTAINER_MODULE}"
    else
        echo "WARNING: 'module' command not found; assuming '${CONTAINER_CMD}' is already on PATH." >&2
    fi
fi

if ! command -v "$CONTAINER_CMD" >/dev/null 2>&1; then
    echo "ERROR: '${CONTAINER_CMD}' not found on PATH. Check APPTAINER_MODULE ('${APPTAINER_MODULE}')." >&2
    exit 1
fi

echo "Container runtime : $(command -v "$CONTAINER_CMD") ($("$CONTAINER_CMD" --version))"
echo "Spectronaut ver.  : ${VERSION} (${SN_SERIES})"
echo "Base image        : ${BASE_IMAGE}"
echo "Output directory  : ${OUTPUT_DIR}"
echo "Output SIF        : ${SIF_PATH}"

# ==============================================================================
# Prepare temporary workspace & cleanup trap
# ==============================================================================

WORK_TMP="$(mktemp -d "${BUILD_TMP_BASE%/}/${USER}_sn_build_${VERSION}_XXXXXX")"
BUILD_TMP="${WORK_TMP}/apptainer_tmp"
mkdir -p "$BUILD_TMP" "$APPTAINER_CACHE_BASE" "$OUTPUT_DIR"

export APPTAINER_TMPDIR="$BUILD_TMP"
export SINGULARITY_TMPDIR="$BUILD_TMP"
export APPTAINER_CACHEDIR="$APPTAINER_CACHE_BASE"
export SINGULARITY_CACHEDIR="$APPTAINER_CACHE_BASE"

cleanup() {
    rm -rf "$WORK_TMP"
}
trap cleanup EXIT

# ==============================================================================
# Obtain Spectronaut .deb installer
# ==============================================================================

STAGED_DEB="${WORK_TMP}/${DEB_FILENAME}"

if [[ -n "$LOCAL_DEB" ]]; then
    if [[ ! -f "$LOCAL_DEB" ]]; then
        echo "ERROR: Local .deb file not found: ${LOCAL_DEB}" >&2
        exit 1
    fi
    echo "Using local installer: ${LOCAL_DEB}"
    cp -v "$LOCAL_DEB" "$STAGED_DEB"
else
    echo "Downloading installer: ${DOWNLOAD_URL}"
    if command -v wget >/dev/null 2>&1; then
        wget -O "$STAGED_DEB" "$DOWNLOAD_URL"
    elif command -v curl >/dev/null 2>&1; then
        curl -fL -o "$STAGED_DEB" "$DOWNLOAD_URL"
    else
        echo "ERROR: Neither wget nor curl is available to download the installer." >&2
        exit 1
    fi
fi

if [[ ! -s "$STAGED_DEB" ]]; then
    echo "ERROR: Downloaded .deb file is empty: ${STAGED_DEB}" >&2
    exit 1
fi

# ==============================================================================
# Generate HPC-compatible Apptainer definition file
# ==============================================================================

DEF_FILE="${WORK_TMP}/spectronaut_${VERSION}.def"

cat > "$DEF_FILE" <<EOF
Bootstrap: docker
From: ${BASE_IMAGE}

%files
    ${STAGED_DEB} /opt/${DEB_FILENAME}

%post
    set -eu
    export DEBIAN_FRONTEND=noninteractive

    # Disable apt's _apt sandbox privilege drop so builds work in unprivileged
    # HPC root-mapped user namespaces (without /etc/subuid or fakeroot).
    APT_OPTS="-o APT::Sandbox::User=root"

    apt-get \$APT_OPTS update
    apt-get \$APT_OPTS install -y --no-install-recommends libgomp1 libnuma1

    # Extract Spectronaut files directly with --no-same-owner (the Biognosys .deb
    # stores non-root ownership on entries like ./bin/spectronaut, which fails
    # with EINVAL in single-UID root-mapped namespaces) while preserving Ubuntu
    # 22.04 directory symlinks (/bin -> usr/bin). .NET 8 is already provided by
    # the base image.
    dpkg-deb --fsys-tarfile "/opt/${DEB_FILENAME}" | tar -x --no-same-owner --keep-directory-symlink -C /

    # Run package postinst script if present
    mkdir -p /tmp/sn_ctrl
    dpkg-deb -e "/opt/${DEB_FILENAME}" /tmp/sn_ctrl
    if [ -f /tmp/sn_ctrl/postinst ]; then
        chmod +x /tmp/sn_ctrl/postinst
        /tmp/sn_ctrl/postinst configure || true
    fi
    rm -rf /tmp/sn_ctrl

    chmod -R a+rX /usr/lib/spectronaut
    [ -f /usr/bin/spectronaut ] && chmod a+rx /usr/bin/spectronaut || true

    rm -f "/opt/${DEB_FILENAME}"
    apt-get \$APT_OPTS clean
    rm -rf /var/lib/apt/lists/*

    test -f /usr/lib/spectronaut/SpectronautCMD.dll

%environment
    export LC_ALL=C.UTF-8
    export LANG=C.UTF-8

%runscript
    exec dotnet /usr/lib/spectronaut/SpectronautCMD.dll "\$@"

%labels
    Author Collins_Lab
    Software Spectronaut
    Version ${VERSION}
    BaseImage ${BASE_IMAGE}
EOF

cp "$DEF_FILE" "$DEF_SAVED_PATH"

if [[ "$KEEP_DEB" == true ]]; then
    cp "$STAGED_DEB" "${OUTPUT_DIR}/${DEB_FILENAME}"
fi

# ==============================================================================
# Build SIF image
# ==============================================================================

echo "Building ${SIF_PATH} ..."
if [[ "$FORCE" == true ]]; then
    "$CONTAINER_CMD" build --force "$SIF_PATH" "$DEF_FILE"
else
    "$CONTAINER_CMD" build "$SIF_PATH" "$DEF_FILE"
fi

if [[ -n "$OUTPUT_CHMOD" ]]; then
    chmod -R "$OUTPUT_CHMOD" "$OUTPUT_DIR" || true
fi

echo "Build complete: ${SIF_PATH}"

# Reset TMPDIR variables so compute nodes (via srun) use their own local /tmp
# instead of the login-node-specific build temp directory.
unset APPTAINER_TMPDIR SINGULARITY_TMPDIR

# ==============================================================================
# Helper for compute-node execution (verification & mod repository import)
# ==============================================================================

VERIFY_PREFIX_ARR=()
if [[ -n "$VERIFY_CMD_PREFIX" ]]; then
    read -r -a VERIFY_PREFIX_ARR <<< "$VERIFY_CMD_PREFIX"
    if ! command -v "${VERIFY_PREFIX_ARR[0]}" >/dev/null 2>&1; then
        echo "WARNING: '${VERIFY_PREFIX_ARR[0]}' not found; running container commands locally." >&2
        VERIFY_PREFIX_ARR=()
    fi
fi

run_in_exec_env() {
    if [[ ${#VERIFY_PREFIX_ARR[@]} -gt 0 ]]; then
        "${VERIFY_PREFIX_ARR[@]}" "$@"
    else
        "$@"
    fi
}

# ==============================================================================
# Post-build verification & optional modification repository import
# (combined into a single container invocation to avoid repeated SIF unpacking)
# ==============================================================================

EXEC_BINDS=()
MOD_REPO_ABS=""
if [[ -n "$MOD_REPOSITORY" ]]; then
    MOD_REPO_ABS="$(readlink -f "$MOD_REPOSITORY")"
    MOD_REPO_PARENT="$(dirname "$MOD_REPO_ABS")"
    mkdir -p "${HOME}/.config"
    EXEC_BINDS+=(--bind "${MOD_REPO_PARENT}:${MOD_REPO_PARENT}" --bind "${HOME}/.config:${HOME}/.config")
fi

if [[ "$SKIP_VERIFY" != true || -n "$MOD_REPO_ABS" ]]; then
    echo "Running post-build checks inside container..."

    POST_CMD="set -e"
    if [[ "$SKIP_VERIFY" != true ]]; then
        POST_CMD+="
echo '--- .NET runtimes ---'
dotnet --list-runtimes
echo '--- Spectronaut executable ---'
ls -lh /usr/lib/spectronaut/SpectronautCMD.dll
echo '--- Spectronaut startup check ---'
set +e
SN_OUT=\$(dotnet /usr/lib/spectronaut/SpectronautCMD.dll 2>&1)
SN_RC=\$?
set -e
echo \"\$SN_OUT\"
if [ \$SN_RC -ne 0 ] && ! echo \"\$SN_OUT\" | grep -qi 'license'; then
    echo \"WARNING: SpectronautCMD.dll exited with code \$SN_RC without expected license prompt.\" >&2
else
    echo 'Verification succeeded: SpectronautCMD.dll started cleanly.'
fi"
    fi

    if [[ -n "$MOD_REPO_ABS" ]]; then
        POST_CMD+="
echo '--- Importing custom modification repository ---'
dotnet /usr/lib/spectronaut/SpectronautCMD.dll --importModRepository '${MOD_REPO_ABS}'
echo 'Custom modification repository imported into ${HOME}/.config'"
    fi

    if [[ ${#EXEC_BINDS[@]} -gt 0 ]]; then
        run_in_exec_env "$CONTAINER_CMD" exec "${EXEC_BINDS[@]}" "$SIF_PATH" /bin/bash -c "$POST_CMD"
    else
        run_in_exec_env "$CONTAINER_CMD" exec "$SIF_PATH" /bin/bash -c "$POST_CMD"
    fi
fi

cat <<EOF

================================================================================
Spectronaut ${VERSION} container is ready!
Add this to your params.yaml:

  image_path: "${SIF_PATH}"
================================================================================
EOF
