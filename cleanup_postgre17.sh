#!/usr/bin/env bash
# cleanup_postgre17.sh — 清理 PostgreSQL 新版本并恢复旧版本（本地执行版）
# 替代原 cleanup_postgre17.py：剥离 AWS SSM 外壳；版本号优先读取 bed.sh 决策 JSON，
# 文件不存在时回退默认 16/17（便于决策文件已被清理的演练环境复位）
#
# ⚠️ 警告：本脚本会 rm -rf 新版本数据目录并卸载其 RPM。
# 仅用于升级演练前的环境重置；升级成功后新库就是生产库，绝不可再运行本脚本。
set -euo pipefail

DECISION_FILE="/tmp/next_postgres_version.json"
OLD_VER="16"
NEW_VER="17"
if [ -f "$DECISION_FILE" ] && command -v jq >/dev/null 2>&1; then
    _next=$(jq -r '.next_higher_version // empty' "$DECISION_FILE")
    _cur=$(jq -r '.current_version // empty' "$DECISION_FILE")
    if [[ "$_next" =~ ^[0-9]+\.[0-9]+$ ]] && [[ "$_cur" =~ ^[0-9]+\.[0-9]+$ ]]; then
        NEW_VER="${_next%%.*}"
        OLD_VER="${_cur%%.*}"
    fi
fi

echo "=== PostgreSQL ${NEW_VER} Cleanup and PostgreSQL ${OLD_VER} Restart ==="

echo "Stopping PostgreSQL ${NEW_VER} service..."
sudo systemctl stop "postgresql-${NEW_VER}" || true
sudo systemctl disable "postgresql-${NEW_VER}" || true

echo "Stopping any remaining PostgreSQL ${NEW_VER} processes..."
sudo pkill -TERM -u postgres -f "/usr/pgsql-${NEW_VER}/bin/postgres" || true
sudo pkill -TERM -u postgres -f "postgres.*-D /var/lib/pgsql/${NEW_VER}/data" || true
sleep 2
sudo pkill -KILL -u postgres -f "/usr/pgsql-${NEW_VER}/bin/postgres" || true
sudo pkill -KILL -u postgres -f "postgres.*-D /var/lib/pgsql/${NEW_VER}/data" || true
sleep 2

echo "Removing PostgreSQL ${NEW_VER} data directory..."
sudo rm -rf "/var/lib/pgsql/${NEW_VER}"

echo "Removing PostgreSQL ${NEW_VER} systemd symlink if present..."
sudo rm -f "/etc/systemd/system/multi-user.target.wants/postgresql-${NEW_VER}.service"

echo "Removing PostgreSQL ${NEW_VER} RPM packages..."
sudo dnf remove -y "postgresql${NEW_VER}*" || true

echo 'Reloading systemd...'
sudo systemctl daemon-reload

echo "Starting PostgreSQL ${OLD_VER} on port 5432..."
sudo systemctl enable "postgresql-${OLD_VER}" || true
sudo systemctl reset-failed "postgresql-${OLD_VER}" || true
sudo systemctl start "postgresql-${OLD_VER}" || {
    echo 'systemctl start failed; trying pg_ctl recovery start'
    sudo -u postgres "/usr/pgsql-${OLD_VER}/bin/pg_ctl" -D /var/lib/pgsql/data -w start
}

echo "Verifying PostgreSQL ${OLD_VER} status..."
sudo systemctl status "postgresql-${OLD_VER}" --no-pager -l || true
sudo -u postgres "/usr/pgsql-${OLD_VER}/bin/pg_isready" -p 5432
sudo -u postgres "/usr/pgsql-${OLD_VER}/bin/psql" -p 5432 -t -A -c 'SHOW server_version;'

echo "Verifying PostgreSQL ${NEW_VER} cleanup..."
rpm -qa | grep "postgresql${NEW_VER}" || true
test ! -d "/var/lib/pgsql/${NEW_VER}" && echo "PostgreSQL ${NEW_VER} data removed"
systemctl status "postgresql-${NEW_VER}" --no-pager || true

echo '========================================'
echo "PostgreSQL ${NEW_VER} cleanup completed."
echo "PostgreSQL ${OLD_VER} is running on port 5432."
echo "The instance is ready for a fresh PostgreSQL ${NEW_VER} installation."
