#!/usr/bin/env bash
# upgrade17.sh — PostgreSQL pg_upgrade 数据迁移（本地执行版）
# 替代原 upgrade17.py：剥离 AWS SSM 外壳；新旧版本号不再硬编码，
# 改为读取 bed.sh 生成的决策 JSON（/tmp/next_postgres_version.json）
set -euo pipefail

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
CUR_VERSION=$(jq -r '.current_version // empty' "$DECISION_FILE")
if [ -z "$NEXT_VERSION" ]; then
    echo 'ERROR: 决策结果为"无更高主版本"，没有可升级的目标版本，流程终止'
    exit 1
fi
if [[ ! "$NEXT_VERSION" =~ ^[0-9]+\.[0-9]+$ ]] || [[ ! "$CUR_VERSION" =~ ^[0-9]+\.[0-9]+$ ]]; then
    echo "ERROR: 决策文件中的版本号格式非法: current=${CUR_VERSION}, next=${NEXT_VERSION}"
    exit 1
fi
OLD_VER="${CUR_VERSION%%.*}"     # 旧主版本号，如 16
NEW_VER="${NEXT_VERSION%%.*}"    # 新主版本号，如 17
NEW_VER_NUM=$((NEW_VER * 10000)) # server_version_num 阈值，如 170000

OLD_BIN="/usr/pgsql-${OLD_VER}/bin"
NEW_BIN="/usr/pgsql-${NEW_VER}/bin"
NEW_DATA="/var/lib/pgsql/${NEW_VER}/data"

echo "=== PostgreSQL ${OLD_VER} to ${NEW_VER} pg_upgrade automation ==="
echo "Decision file: ${DECISION_FILE} (current=${CUR_VERSION}, target=${NEXT_VERSION})"

echo "Checking whether PostgreSQL ${NEW_VER} upgrade is already complete..."
if [ -x "${NEW_BIN}/psql" ] && sudo systemctl is-active --quiet "postgresql-${NEW_VER}"; then
    CURRENT_VER=$(sudo -u postgres "${NEW_BIN}/psql" -p 5432 -t -A -c 'SHOW server_version_num;' 2>/dev/null || true)
    if [ -n "$CURRENT_VER" ] && [ "$CURRENT_VER" -ge "$NEW_VER_NUM" ]; then
        echo "PostgreSQL ${NEW_VER} is already running on port 5432. Upgrade already completed. Skipping pg_upgrade."
        exit 0
    fi
fi

echo "Detecting PostgreSQL ${OLD_VER} data directory..."
OLD_DATA=''
if sudo systemctl is-active --quiet "postgresql-${OLD_VER}"; then
    OLD_DATA=$(sudo -u postgres "${OLD_BIN}/psql" -p 5432 -t -A -c 'SHOW data_directory;' || true)
fi
if [ -z "$OLD_DATA" ] && [ -f /var/lib/pgsql/data/PG_VERSION ]; then OLD_DATA=/var/lib/pgsql/data; fi
if [ -z "$OLD_DATA" ] && [ -f "/var/lib/pgsql/${OLD_VER}/data/PG_VERSION" ]; then OLD_DATA="/var/lib/pgsql/${OLD_VER}/data"; fi
echo "OLD_DATA=$OLD_DATA"

if [ -z "$OLD_DATA" ]; then echo 'ERROR: Could not detect OLD_DATA'; exit 1; fi
if [ ! -f "$OLD_DATA/PG_VERSION" ]; then echo "ERROR: PG_VERSION not found in $OLD_DATA"; exit 1; fi
if [ "$(cat "$OLD_DATA/PG_VERSION")" != "$OLD_VER" ]; then echo "ERROR: OLD_DATA is not PostgreSQL ${OLD_VER}: $(cat "$OLD_DATA/PG_VERSION")"; exit 1; fi

echo 'Verifying PostgreSQL binaries...'
test -x "${OLD_BIN}/postgres"
test -x "${NEW_BIN}/postgres"
test -x "${NEW_BIN}/pg_upgrade"
"${OLD_BIN}/postgres" --version
"${NEW_BIN}/postgres" --version
"${NEW_BIN}/pg_upgrade" --version

echo 'Stopping PostgreSQL services through systemd...'
sudo systemctl stop "postgresql-${NEW_VER}" || true
sudo systemctl stop "postgresql-${OLD_VER}" || true
sleep 2

echo "Stopping PostgreSQL ${NEW_VER} with pg_ctl only if PID file exists..."
if [ -f "${NEW_DATA}/postmaster.pid" ]; then
    sudo -u postgres "${NEW_BIN}/pg_ctl" -D "${NEW_DATA}" -m fast -w stop || true
else
    echo "PostgreSQL ${NEW_VER} pg_ctl stop skipped: no postmaster.pid found"
fi

echo "Stopping PostgreSQL ${OLD_VER} with pg_ctl only if PID file exists..."
if [ -f "$OLD_DATA/postmaster.pid" ]; then
    sudo -u postgres "${OLD_BIN}/pg_ctl" -D "$OLD_DATA" -m fast -w stop || true
else
    echo "PostgreSQL ${OLD_VER} pg_ctl stop skipped: no postmaster.pid found"
fi

sudo rm -f "$OLD_DATA/postmaster.pid"
sudo rm -f "${NEW_DATA}/postmaster.pid"

echo "Starting PostgreSQL ${OLD_VER} briefly for clean crash recovery if needed..."
sudo -u postgres "${OLD_BIN}/pg_ctl" -D "$OLD_DATA" -w start || true
sleep 5

echo "Stopping PostgreSQL ${OLD_VER} cleanly after recovery..."
if [ -f "$OLD_DATA/postmaster.pid" ]; then
    sudo -u postgres "${OLD_BIN}/pg_ctl" -D "$OLD_DATA" -m fast -w stop
else
    echo "PostgreSQL ${OLD_VER} was not started; no PID file found"
fi
sleep 3
sudo rm -f "$OLD_DATA/postmaster.pid"

echo "Reinitializing clean PostgreSQL ${NEW_VER} target data directory..."
if [ -d "${NEW_DATA}" ]; then sudo mv "${NEW_DATA}" "${NEW_DATA}_before_upgrade_$(date +%Y%m%d%H%M%S)"; fi
sudo "/usr/pgsql-${NEW_VER}/bin/postgresql-${NEW_VER}-setup" initdb
sudo chown -R postgres:postgres "/var/lib/pgsql/${NEW_VER}"

echo "Configuring PostgreSQL ${NEW_VER} temporary port 5433..."
sudo sed -i "s/^#*port = .*/port = 5433/" "${NEW_DATA}/postgresql.conf"
sudo grep '^port' "${NEW_DATA}/postgresql.conf"

echo 'Verifying old and new clusters are stopped...'
if ps -ef | grep '[p]ostgres' | grep -- "-D $OLD_DATA"; then echo "ERROR: PostgreSQL ${OLD_VER} is still running"; exit 1; fi
if ps -ef | grep '[p]ostgres' | grep -- "-D ${NEW_DATA}"; then echo "ERROR: PostgreSQL ${NEW_VER} is still running"; exit 1; fi

echo 'Ensuring ownership is correct...'
sudo chown -R postgres:postgres "$OLD_DATA"
sudo chown -R postgres:postgres "/var/lib/pgsql/${NEW_VER}"

echo 'Running pg_upgrade check...'
set +e
cd /var/lib/pgsql && sudo -u postgres "${NEW_BIN}/pg_upgrade" \
    --check \
    -b "${OLD_BIN}" \
    -B "${NEW_BIN}" \
    -d "$OLD_DATA" \
    -D "${NEW_DATA}"
CHECK_RC=$?
set -e
if [ $CHECK_RC -ne 0 ]; then
    echo 'pg_upgrade check failed. Printing logs...'
    sudo find "${NEW_DATA}/pg_upgrade_output.d" -type f -name '*.log' -print -exec tail -n 120 {} \; || true
    exit $CHECK_RC
fi

echo 'Running pg_upgrade actual upgrade...'
set +e
cd /var/lib/pgsql && sudo -u postgres "${NEW_BIN}/pg_upgrade" \
    -b "${OLD_BIN}" \
    -B "${NEW_BIN}" \
    -d "$OLD_DATA" \
    -D "${NEW_DATA}"
UPGRADE_RC=$?
set -e
if [ $UPGRADE_RC -ne 0 ]; then
    echo 'pg_upgrade failed. Printing diagnostic logs...'
    sudo find "${NEW_DATA}/pg_upgrade_output.d" -type f -name '*.log' -print -exec tail -n 120 {} \; || true
    exit $UPGRADE_RC
fi

echo "Switching PostgreSQL ${NEW_VER} from port 5433 to port 5432 after upgrade..."
sudo sed -i "s/^#*port = .*/port = 5432/" "${NEW_DATA}/postgresql.conf"
sudo grep '^port' "${NEW_DATA}/postgresql.conf"

echo "Disabling PostgreSQL ${OLD_VER} service..."
sudo systemctl disable "postgresql-${OLD_VER}" || true

echo "Enabling PostgreSQL ${NEW_VER} service..."
sudo systemctl daemon-reload
sudo systemctl enable "postgresql-${NEW_VER}"

echo "Starting PostgreSQL ${NEW_VER} on port 5432..."
sudo systemctl start "postgresql-${NEW_VER}"

echo "Waiting for PostgreSQL ${NEW_VER} readiness on port 5432..."
READY=0
for i in {1..30}; do
    if sudo -u postgres "${NEW_BIN}/pg_isready" -p 5432; then READY=1; break; fi
    sleep 2
done
if [ "$READY" != '1' ]; then echo "ERROR: PostgreSQL ${NEW_VER} did not become ready on port 5432"; exit 1; fi

echo "Verifying PostgreSQL ${NEW_VER} is listening on 5432..."
sudo ss -ltnp | grep ':5432' || true

echo "Switching client symlinks to PostgreSQL ${NEW_VER}..."
for bin in psql pg_dump pg_dumpall pg_restore createdb createuser dropdb dropuser vacuumdb reindexdb clusterdb pg_basebackup; do
    if [ -x "${NEW_BIN}/$bin" ]; then sudo ln -sf "${NEW_BIN}/$bin" "/usr/bin/$bin"; fi
done

echo 'Final version check:'
sudo -u postgres "${NEW_BIN}/psql" -p 5432 -t -A -c 'SHOW server_version;'

echo "PostgreSQL ${OLD_VER} to ${NEW_VER} upgrade completed successfully."
echo "Recommended: sudo -u postgres /usr/pgsql-${NEW_VER}/bin/vacuumdb --all --analyze-in-stages"
