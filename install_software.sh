#!/usr/bin/env bash
# install_software.sh — 下载安装 PostgreSQL 目标版本软件并初始化空壳集群（本地执行版）
# 替代原 install_software.py：剥离 AWS SSM 外壳；目标版本不再硬编码，
# 改为读取 bed.sh 生成的决策 JSON（/tmp/next_postgres_version.json）
set -Eeuo pipefail
trap 'rc=$?; echo "ERROR: command failed at shell line ${LINENO}: ${BASH_COMMAND}"; exit ${rc}' ERR

# ---------- 读取 bed.sh 决策结果 ----------
DECISION_FILE="/tmp/next_postgres_version.json"
if ! command -v jq >/dev/null 2>&1; then
    echo 'ERROR: 缺少依赖 jq，请先安装（如 sudo dnf install -y jq）'
    exit 1
fi
if [ ! -f "$DECISION_FILE" ]; then
    echo "ERROR: 未找到决策文件 ${DECISION_FILE}，请先运行 bed.sh"
    exit 1
fi
NEXT_VERSION=$(jq -r '.next_higher_version // empty' "$DECISION_FILE")
if [ -z "$NEXT_VERSION" ]; then
    echo 'ERROR: 决策结果为"无更高主版本"，没有可升级的目标版本，流程终止'
    exit 1
fi
if [[ ! "$NEXT_VERSION" =~ ^[0-9]+\.[0-9]+$ ]]; then
    echo "ERROR: 决策文件中的目标版本格式非法: ${NEXT_VERSION}"
    exit 1
fi
NEW_VER="${NEXT_VERSION%%.*}"    # 主版本号，如 17
RPM_DIR="/opt/postgresql${NEW_VER}_${NEXT_VERSION}_rpms"

echo "=== PostgreSQL ${NEW_VER} Shell Cluster Automation (local) ==="
echo "Target version (from ${DECISION_FILE}): ${NEXT_VERSION}"
echo 'Goal: download, install PostgreSQL software, and create empty shell cluster.'

echo 'Detecting operating system and architecture...'
cat /etc/os-release
EL_MAJOR=$(rpm -E '%{rhel}')
ARCH=$(uname -m)
echo "Detected Enterprise Linux major version: ${EL_MAJOR}"
echo "Detected architecture: ${ARCH}"

if [ "${EL_MAJOR}" != "9" ] && [ "${EL_MAJOR}" != "10" ]; then
    echo "ERROR: Unsupported Enterprise Linux version: ${EL_MAJOR}"
    exit 1
fi

if [ "${ARCH}" != "x86_64" ] && [ "${ARCH}" != "aarch64" ]; then
    echo "ERROR: Unsupported architecture: ${ARCH}"
    exit 1
fi

echo "Preparing RPM directory: ${RPM_DIR}"
sudo mkdir -p "${RPM_DIR}"
sudo find "${RPM_DIR}" -maxdepth 1 -type f -name '*.rpm' -delete

echo 'Installing download tools...'
sudo dnf install -y dnf-plugins-core curl ca-certificates

echo 'Downloading matching PostgreSQL PGDG repository RPM...'
cd "${RPM_DIR}"

sudo curl \
    --fail \
    --location \
    --show-error \
    --silent \
    --output pgdg-redhat-repo-latest.noarch.rpm \
    "https://download.postgresql.org/pub/repos/yum/reporpms/EL-${EL_MAJOR}-${ARCH}/pgdg-redhat-repo-latest.noarch.rpm"

echo 'Downloading and importing the official PGDG signing key...'
if [ "${ARCH}" = "aarch64" ]; then
    PGDG_KEY_NAME="PGDG-RPM-GPG-KEY-AARCH64-RHEL"
else
    PGDG_KEY_NAME="PGDG-RPM-GPG-KEY-RHEL"
fi
sudo curl \
    --fail \
    --location \
    --show-error \
    --silent \
    --output "/tmp/${PGDG_KEY_NAME}" \
    "https://download.postgresql.org/pub/repos/yum/keys/${PGDG_KEY_NAME}"
sudo rpmkeys --import "/tmp/${PGDG_KEY_NAME}"

echo 'Verifying downloaded PGDG repository RPM signature...'
rpmkeys --checksig --verbose "${RPM_DIR}/pgdg-redhat-repo-latest.noarch.rpm"

echo 'Removing old or mismatched PGDG repository configuration...'
sudo dnf remove -y pgdg-redhat-repo || true

echo 'Removing stale PGDG repository files and metadata...'
sudo rm -f /etc/yum.repos.d/pgdg*.repo.rpmnew
sudo rm -rf /var/cache/dnf/pgdg*

echo 'Installing matching PostgreSQL PGDG repository...'
sudo dnf install -y "${RPM_DIR}/pgdg-redhat-repo-latest.noarch.rpm"

echo 'Installed PGDG repository package:'
rpm -q pgdg-redhat-repo

echo 'Disabling default PostgreSQL module if supported...'
if sudo dnf module list postgresql >/dev/null 2>&1; then
    sudo dnf -qy module disable postgresql || true
else
    echo 'DNF module support or PostgreSQL module not present; skipping.'
fi

echo 'Refreshing repository metadata...'
sudo dnf clean all
sudo rm -rf /var/cache/dnf/pgdg*
sudo dnf -y clean all
sudo rm -rf /var/cache/dnf/pgdg*
sudo dnf -y --setopt=repo_gpgcheck=0 makecache --refresh
echo 'Enabled PGDG repositories:'
sudo dnf repolist --enabled | grep -i pgdg || true

echo "Confirming PostgreSQL ${NEW_VER} packages are available..."
sudo dnf repoquery \
    --available \
    --queryformat '%{name}|%{version}|%{release}|%{arch}|%{repoid}' \
    "postgresql${NEW_VER}" \
    "postgresql${NEW_VER}-server" \
    "postgresql${NEW_VER}-libs" \
    "postgresql${NEW_VER}-contrib" \
    | sort -u

echo "Downloading PostgreSQL ${NEW_VER} RPMs and dependencies..."
sudo dnf download \
    --refresh \
    --resolve \
    --alldeps \
    --destdir="${RPM_DIR}" \
    "postgresql${NEW_VER}" \
    "postgresql${NEW_VER}-server" \
    "postgresql${NEW_VER}-libs" \
    "postgresql${NEW_VER}-contrib"

echo "Listing downloaded RPM files in ${RPM_DIR}"
ls -lh "${RPM_DIR}"

if ! compgen -G "${RPM_DIR}/postgresql${NEW_VER}*.rpm" >/dev/null; then
    echo "ERROR: No PostgreSQL ${NEW_VER} RPM files downloaded into ${RPM_DIR}"
    exit 1
fi

echo 'Verifying downloaded RPMs match the host EL major version...'
MISMATCHED=$(find "${RPM_DIR}" -maxdepth 1 -type f \
    -name "postgresql${NEW_VER}*.rpm" \
    ! -name "*rhel${EL_MAJOR}*" || true)
if [ -n "${MISMATCHED}" ]; then
    echo 'ERROR: Downloaded PostgreSQL RPMs do not match the host OS.'
    echo "${MISMATCHED}"
    exit 1
fi

echo "Installing PostgreSQL ${NEW_VER} RPMs..."
mapfile -t PG_RPMS < <(
    find "${RPM_DIR}" \
        -maxdepth 1 \
        -type f \
        -name "postgresql${NEW_VER}*.rpm" \
        -print | sort
)

if [ "${#PG_RPMS[@]}" -eq 0 ]; then
    echo "ERROR: No PostgreSQL ${NEW_VER} RPMs found for installation."
    exit 1
fi

sudo dnf install -y "${PG_RPMS[@]}"

echo "Installed PostgreSQL ${NEW_VER} packages:"
rpm -qa | grep "^postgresql${NEW_VER}" | sort

echo "Verifying PostgreSQL ${NEW_VER} binaries..."
"/usr/pgsql-${NEW_VER}/bin/postgres" --version
"/usr/pgsql-${NEW_VER}/bin/psql" --version
"/usr/pgsql-${NEW_VER}/bin/pg_upgrade" --version
"/usr/pgsql-${NEW_VER}/bin/pg_isready" --version

echo "Checking PostgreSQL ${NEW_VER} shell data directory..."
if [ ! -f "/var/lib/pgsql/${NEW_VER}/data/PG_VERSION" ]; then
    echo "No PostgreSQL ${NEW_VER} shell cluster found. Initializing empty cluster..."
    sudo "/usr/pgsql-${NEW_VER}/bin/postgresql-${NEW_VER}-setup" initdb
else
    echo "PostgreSQL ${NEW_VER} shell cluster already initialized"
fi

echo 'Validating PostgreSQL data-directory version...'
if [ "$(cat "/var/lib/pgsql/${NEW_VER}/data/PG_VERSION")" != "${NEW_VER}" ]; then
    echo 'ERROR: Unexpected PG_VERSION:'
    cat "/var/lib/pgsql/${NEW_VER}/data/PG_VERSION"
    exit 1
fi

echo "Ensuring PostgreSQL ${NEW_VER} ownership is correct..."
sudo chown -R postgres:postgres "/var/lib/pgsql/${NEW_VER}"

echo "Removing stale PostgreSQL ${NEW_VER} pid file if service is not running..."
if ! sudo systemctl is-active --quiet "postgresql-${NEW_VER}"; then
    sudo rm -f "/var/lib/pgsql/${NEW_VER}/data/postmaster.pid"
fi

echo "Configuring PostgreSQL ${NEW_VER} shell cluster to use port 5433..."
if grep -Eq '^[[:space:]]*#?[[:space:]]*port[[:space:]]*=' "/var/lib/pgsql/${NEW_VER}/data/postgresql.conf"; then
    sudo sed -Ei \
        's/^[[:space:]]*#?[[:space:]]*port[[:space:]]*=.*/port = 5433/' \
        "/var/lib/pgsql/${NEW_VER}/data/postgresql.conf"
else
    echo 'port = 5433' | sudo tee -a "/var/lib/pgsql/${NEW_VER}/data/postgresql.conf" >/dev/null
fi

sudo grep -E '^[[:space:]]*port[[:space:]]*=' "/var/lib/pgsql/${NEW_VER}/data/postgresql.conf"

echo 'Validating PostgreSQL configuration port...'
sudo -u postgres "/usr/pgsql-${NEW_VER}/bin/postgres" -D "/var/lib/pgsql/${NEW_VER}/data" -C port

echo "Reloading systemd and enabling PostgreSQL ${NEW_VER} service..."
sudo systemctl daemon-reload
sudo systemctl enable "postgresql-${NEW_VER}"

echo "Attempting to start PostgreSQL ${NEW_VER} shell cluster on port 5433..."
if ! sudo systemctl restart "postgresql-${NEW_VER}"; then
    echo "PostgreSQL ${NEW_VER} start failed. Running diagnostics..."
    sudo systemctl status "postgresql-${NEW_VER}" --no-pager -l || true
    sudo journalctl -u "postgresql-${NEW_VER}.service" --no-pager -n 200 || true
    sudo find "/var/lib/pgsql/${NEW_VER}/data" \
        -maxdepth 2 \
        -type f \
        \( -name '*.log' -o -path '*/log/*' \) \
        -exec tail -n 120 {} \; \
        2>/dev/null || true
    exit 1
fi

echo "Waiting for PostgreSQL ${NEW_VER} readiness on port 5433..."
READY=0
for i in $(seq 1 30); do
    if sudo -u postgres "/usr/pgsql-${NEW_VER}/bin/pg_isready" -h /var/run/postgresql -p 5433; then
        READY=1
        break
    fi
    echo "Readiness check ${i}/30 failed; retrying..."
    sleep 2
done

if [ "${READY}" -ne 1 ]; then
    echo "ERROR: PostgreSQL ${NEW_VER} did not become ready on port 5433."
    sudo systemctl status "postgresql-${NEW_VER}" --no-pager -l || true
    sudo journalctl -u "postgresql-${NEW_VER}.service" --no-pager -n 200 || true
    exit 1
fi

echo 'Validating shell cluster server version only.'
SERVER_VERSION=$(
    sudo -u postgres "/usr/pgsql-${NEW_VER}/bin/psql" \
        -X \
        -v ON_ERROR_STOP=1 \
        -h /var/run/postgresql \
        -p 5433 \
        -d postgres \
        -tA \
        -c 'SHOW server_version;'
)
echo "PostgreSQL server version: ${SERVER_VERSION}"

case "${SERVER_VERSION}" in
    "${NEW_VER}".*) ;;
    *)
        echo "ERROR: Expected PostgreSQL ${NEW_VER}, received ${SERVER_VERSION}"
        exit 1
        ;;
esac

echo '=== Final Report ==='
echo "PostgreSQL ${NEW_VER} RPM software downloaded and installed."
echo "RPM directory: ${RPM_DIR}"
echo "Empty PostgreSQL ${NEW_VER} shell cluster initialized."
echo "PostgreSQL ${NEW_VER} service enabled and running on port 5433."
echo "PostgreSQL server version: ${SERVER_VERSION}"
echo "Ready for PostgreSQL migration workflow using pg_upgrade."
