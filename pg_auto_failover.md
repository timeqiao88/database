# pg_auto_failover Complete Guide for PostgreSQL 18 on macOS

## Overview
pg_auto_failover provides automated failover and high availability for PostgreSQL using synchronous replication. This guide covers installation, setup, testing, and troubleshooting based on a complete demo on PostgreSQL 18.7 (macOS, Apple Silicon).

## Table of Contents
1. [Installation](#installation)
2. [Architecture](#architecture)
3. [Setup](#setup)
4. [Testing Failover](#testing-failover)
5. [Data Recovery with pg_rewind](#data-recovery-with-pg_rewind)
6. [Monitoring Database Structure](#monitoring-database-structure)
7. [Troubleshooting](#troubleshooting)
8. [Production Recommendations](#production-recommendations)

---

## Installation

### Prerequisites
- PostgreSQL 18 installed via Homebrew
- Homebrew package manager
- Xcode Command Line Tools (for compiling)

### Build from Source

```bash
# Clone the repository
cd /tmp
git clone https://github.com/citusdata/pg_auto_failover.git
cd pg_auto_failover

# Set compiler flags to handle macOS strict warnings
export CFLAGS="-I/opt/homebrew/include/postgresql@18 -Wno-error"
export LDFLAGS="-L/opt/homebrew/lib/postgresql@18"

# Clean and build
make clean
make -j4

# Install
sudo make install
```

### Verify Installation

```bash
which pg_autoctl
# Output: /opt/homebrew/opt/postgresql@18/bin/pg_autoctl

pg_autoctl --version
# Output: pg_autoctl version 2.2.94.gf3f84ec
```

---

## Architecture

pg_auto_failover consists of three components:

```
┌─────────────────────────────────────────────────────────┐
│                    Monitor Service                       │
│  (Independent daemon monitoring all nodes)              │
│  Database: pg_auto_failover                             │
│  Schema: pgautofailover                                 │
└─────────────────────────────────────────────────────────┘
           │                    │                    │
           ▼                    ▼                    ▼
┌──────────────────┐  ┌──────────────────┐  ┌──────────────────┐
│   Primary Node   │  │   Standby Node   │  │   Standby Node   │
│  (pg_autoctl     │  │  (pg_autoctl     │  │  (pg_autoctl     │
│   manages)       │  │   manages)       │  │   manages)       │
└──────────────────┘  └──────────────────┘  └──────────────────┘
```

### Components

1. **Monitor Service**: Central coordinator that monitors node health and orchestrates failovers
2. **Primary Node**: Accepts write operations
3. **Standby Node(s)**: Synchronous replicas that can be promoted on failover

---

## Setup

### Step 1: Create Monitor

```bash
# Create monitor data directory
mkdir -p /tmp/pgaf_demo/monitor

# Create and start monitor
pg_autoctl create monitor \
  --pgdata /tmp/pgaf_demo/monitor \
  --pgport 5444 \
  --auth trust \
  --hostname localhost \
  --no-ssl \
  --run
```

**Note**: For production, use `--ssl-self-signed` instead of `--no-ssl`.

The `--run` flag starts the monitor service immediately and keeps it running.

### Step 2: Create Primary Node

```bash
# Create primary data directory
mkdir -p /tmp/pgaf_demo/primary

# Join the formation as primary
pg_autoctl create postgres \
  --pgdata /tmp/pgaf_demo/primary \
  --pgport 5436 \
  --hostname localhost \
  --auth trust \
  --monitor "host=localhost port=5444 dbname=pg_auto_failover" \
  --no-ssl \
  --run
```

### Step 3: Create Standby Node

```bash
# Create standby data directory
mkdir -p /tmp/pgaf_demo/standby

# Join the formation as standby
pg_autoctl create postgres \
  --pgdata /tmp/pgaf_demo/standby \
  --pgport 5437 \
  --hostname localhost \
  --auth trust \
  --monitor "host=localhost port=5444 dbname=pg_auto_failover" \
  --no-ssl \
  --run
```

### Step 4: Verify Formation

```bash
# Check formation status
pg_autoctl show state --monitor "host=localhost port=5444 dbname=pg_auto_failover"

# Expected output:
#   Name   | Node |      Host:Port       |       TLI: LSN       | Connection |      Reported State      |      Assigned State
# ---------+------+----------------------+-----------------------+------------+--------------------------+------------------------
#   node_1 |    1 | localhost:5436 |   1: 0/3002030 |   read-write |        wait_primary |        wait_primary
#   node_2 |    2 | localhost:5437 |   1: 0/3001FE0 |    read-only |          catchingup |           secondary
```

### Step 5: Test Replication

```bash
# Create test table on primary
psql -p 5436 -d postgres -c "CREATE TABLE test_replication (id SERIAL PRIMARY KEY, data TEXT, created_at TIMESTAMPTZ DEFAULT now());"

# Insert data
psql -p 5436 -d postgres -c "INSERT INTO test_replication (data) VALUES ('test from primary'), ('another test');"

# Verify data replicated to standby
psql -p 5437 -d postgres -c "SELECT * FROM test_replication;"
```

---

## Testing Failover

### Simulate Primary Failure

```bash
# Stop the primary node
export PGDATA=/tmp/pgaf_demo/primary
pg_autoctl stop postgres

# Wait for monitor to detect failure (usually 30-60 seconds)
sleep 30

# Check formation status
pg_autoctl show state --monitor "host=localhost port=5444 dbname=pg_auto_failover"
```

### Manual Promotion (if automatic failover doesn't trigger)

```bash
# Promote standby manually
psql -p 5437 -d postgres -c "SELECT pg_promote(wait => true, wait_seconds => 5);"

# Verify promotion
psql -p 5437 -d postgres -c "SELECT pg_is_in_recovery();"
# Should return: f (false)
```

### Verify Data Integrity

```bash
# Check data on new primary
psql -p 5437 -d postgres -c "SELECT * FROM test_replication ORDER BY id;"

# Write new data to verify it's working
psql -p 5437 -d postgres -c "INSERT INTO test_replication (data) VALUES ('written after failover');"

# Verify the write succeeded
psql -p 5437 -d postgres -c "SELECT * FROM test_replication ORDER BY id;"
```

---

## Data Recovery with pg_rewind

After a failover, the old primary needs to be synchronized with the new primary before it can rejoin as a standby. This is where `pg_rewind` comes in.

### Scenario: Split-Brain Situation

After a manual promotion, you might end up with:
- Old primary on timeline 1 (has N records)
- New primary on timeline 2 (has N+1 records, including post-failover writes)

### Solution: Use pg_rewind to Sync

```bash
# Step 1: Stop both nodes cleanly
export PGDATA=/tmp/pgaf_demo/primary
pg_autoctl stop postgres

# Kill any remaining postgres processes
pkill -f "postgres.*5436"
pkill -f "postgres.*5437"
sleep 3

# Step 2: Verify both ports are free
lsof -i :5436 2>/dev/null | grep LISTEN || echo "Port 5436: FREE"
lsof -i :5437 2>/dev/null | grep LISTEN || echo "Port 5437: FREE"

# Step 3: Run pg_rewind to sync old primary with new primary
pg_rewind \
  --target-pgdata=/tmp/pgaf_demo/primary \
  --source-pgdata=/tmp/pgaf_demo/standby \
  --progress

# Expected output:
# pg_rewind: servers diverged at WAL location 0/30D2C80 on timeline 1
# pg_rewind: rewinding from last common checkpoint at 0/30D2C08 on timeline 1
# pg_rewind: reading source file list
# pg_rewind: reading target file list
# pg_rewind: reading WAL in target
# pg_rewind: need to copy 51 MB (total source directory size is 71 MB)
# pg_rewind: copying data blocks
# pg_rewind: creating backup label and updating control file
# pg_rewind: syncing target data directory
# pg_rewind: Done!
```

### Verify Recovery

```bash
# Start postgres temporarily to verify data
/opt/homebrew/opt/postgresql@18/bin/pg_ctl -D /tmp/pgaf_demo/primary -l /tmp/pgaf_demo/primary/test.log -o "-p 5436" start
sleep 3

# Check data
psql -p 5436 -d postgres -c "SELECT * FROM test_replication ORDER BY id;"
# Should show all records including post-failover writes

# Stop postgres
/opt/homebrew/opt/postgresql@18/bin/pg_ctl -D /tmp/pgaf_demo/primary stop -m fast
```

### Restart Formation

```bash
# Restart primary
pg_autoctl create postgres \
  --pgdata /tmp/pgaf_demo/primary \
  --pgport 5436 \
  --hostname localhost \
  --auth trust \
  --monitor "host=localhost port=5444 dbname=pg_auto_failover" \
  --no-ssl \
  --run &

sleep 10

# Restart standby
pg_autoctl create postgres \
  --pgdata /tmp/pgaf_demo/standby \
  --pgport 5437 \
  --hostname localhost \
  --auth trust \
  --monitor "host=localhost port=5444 dbname=pg_auto_failover" \
  --no-ssl \
  --run &

sleep 10

# Verify formation
pg_autoctl show state --monitor "host=localhost port=5444 dbname=pg_auto_failover"
```

---

## Monitoring Database Structure

pg_auto_failover creates a dedicated database for its configuration and monitoring.

### Database Location

When you create a monitor, it creates:
- **Database**: `pg_auto_failover`
- **Schema**: `pgautofailover`
- **Tables**: Multiple tables to track nodes, events, and formation state

### Tables Created

```sql
-- Connect to monitor database
psql -p 5444 -d pg_auto_failover

-- List tables
\dt pgautofailover.*
```

#### 1. `pgautofailover.node`
Stores node status and metadata:
```sql
SELECT
    nodename,
    nodehost,
    nodeport,
    goalstate,
    reportedstate,
    health,
    reportedlsn,
    reportedtli
FROM pgautofailover.node;
```

Columns:
- `nodename`: Node identifier (node_1, node_2, etc.)
- `nodehost`: Hostname
- `nodeport`: Port number
- `goalstate`: Target state (primary, secondary, wait_primary, etc.)
- `reportedstate`: Current reported state
- `health`: Health status (0 = unhealthy, 1 = healthy)
- `reportedlsn`: Last reported WAL position
- `reportedtli`: Timeline ID

#### 2. `pgautofailover.event`
Event log for failovers, state changes, and errors:
```sql
SELECT
    eventtime,
    nodename,
    description
FROM pgautofailover.event
ORDER BY eventtime DESC
LIMIT 10;
```

#### 3. `pgautofailover.formation`
Formation definitions:
```sql
SELECT * FROM pgautofailover.formation;
```

#### 4. `pgautofailover.accepted_timeline`
Timeline history for failover tracking

#### 5. `pgautofailover.node_timeline_history`
Detailed timeline tracking for each node

### Useful Monitoring Queries

```bash
# Check node status
psql -p 5444 -d pg_auto_failover -c "
SELECT
    nodename,
    nodehost,
    nodeport,
    goalstate,
    reportedstate,
    health,
    reportedlsn
FROM pgautofailover.node;
"

# Check recent events
psql -p 5444 -d pg_auto_failover -c "
SELECT
    eventtime,
    nodename,
    description
FROM pgautofailover.event
ORDER BY eventtime DESC
LIMIT 10;
"

# Check formation
psql -p 5444 -d pg_auto_failover -c "SELECT * FROM pgautofailover.formation;"

# Check replication status on primary
psql -p 5436 -d postgres -c "
SELECT
    application_name,
    state,
    sync_state,
    sent_lsn,
    write_lsn,
    flush_lsn,
    replay_lsn
FROM pg_stat_replication;
"
```

---

## Troubleshooting

### Common Issues

#### 1. Monitor Won't Start

```bash
# Check logs
tail -f /tmp/pgaf_demo/monitor/log/*.log

# Check port availability
lsof -i :5444

# Verify PostgreSQL binaries
which postgres
which pg_ctl
```

#### 2. Node Won't Join Formation

```bash
# Check monitor connectivity
psql -p 5444 -d pg_auto_failover -c "SELECT * FROM pgautofailover.node;"

# Check node logs
tail -f /tmp/pgaf_demo/primary/log/*.log

# Verify formation name
pg_autoctl show formation --pgdata /path/to/node
```

#### 3. Automatic Failover Doesn't Trigger

This is expected behavior when the standby is in "catchingup" state and the primary is down. The standby can't catch up to the latest LSN, so it can't be promoted automatically.

**Solution**: Manual promotion using `pg_promote()`:
```sql
SELECT pg_promote(wait => true, wait_seconds => 5);
```

#### 4. Split-Brain After Manual Promotion

After manually promoting a standby, you may have:
- Old primary on timeline 1
- New primary on timeline 2

**Solution**: Use `pg_rewind` to sync the old primary with the new primary (see [Data Recovery](#data-recovery-with-pg_rewind) section).

#### 5. pg_rewind Fails with "source data directory must be shut down cleanly"

```bash
# Ensure both nodes are stopped cleanly
pkill -f "postgres.*5436"
pkill -f "postgres.*5437"
sleep 3

# Verify ports are free
lsof -i :5436 2>/dev/null | grep LISTEN || echo "Port 5436: FREE"
lsof -i :5437 2>/dev/null | grep LISTEN || echo "Port 5437: FREE"

# Now run pg_rewind
pg_rewind \
  --target-pgdata=/tmp/pgaf_demo/primary \
  --source-pgdata=/tmp/pgaf_demo/standby \
  --progress
```

---

## Production Recommendations

### 1. Use SSL/TLS

For production, always use SSL:
```bash
pg_autoctl create monitor \
  --ssl-self-signed \
  ...
```

### 2. Use Proper Authentication

Use scram-sha-256 instead of trust:
```bash
pg_autoctl create postgres \
  --auth scram-sha-256 \
  ...
```

### 3. Ensure Synchronous Replication

```sql
-- Verify synchronous replication is enabled
SHOW synchronous_commit;  -- Should be 'remote_apply' or 'on'
SHOW synchronous_standby_names;  -- Should list standby nodes
```

### 4. Monitor Replication Lag

```sql
-- Check replication status regularly
SELECT
    application_name,
    state,
    sync_state,
    sent_lsn,
    write_lsn,
    flush_lsn,
    replay_lsn,
    replay_lag
FROM pg_stat_replication;
```

### 5. Configure Health Check Intervals

```sql
-- Check health check settings
SELECT * FROM pgautofailover.health_check_settings();
```

### 6. Test Failover Regularly

- Schedule regular failover tests in staging
- Verify automatic failover works as expected
- Monitor for state inconsistencies

### 7. High Availability for Monitor

The monitor service is a single point of failure. Consider:
- Running monitor on a separate host
- Using systemd/supervisor to keep monitor running
- Configuring alerting for monitor failures

### 8. Backup Strategy

pg_auto_failover is NOT a backup solution:
- Still need regular base backups
- Still need WAL archiving
- pg_auto_failover only provides high availability

---

## Commands Reference

### Service Management

```bash
# Start monitor
pg_autoctl create monitor --pgdata /path/to/monitor --run

# Start primary
pg_autoctl create postgres --pgdata /path/to/primary --run

# Start standby
pg_autoctl create postgres --pgdata /path/to/standby --run

# Stop node
export PGDATA=/path/to/node
pg_autoctl stop postgres

# Check status
pg_autoctl status --pgdata /path/to/node
```

### Monitoring

```bash
# Show formation state
pg_autoctl show state --monitor "host=localhost port=5444 dbname=pg_auto_failover"

# Show formation details
pg_autoctl show formation --pgdata /path/to/node

# Watch live events
pg_autoctl watch --pgdata /path/to/node
```

### Maintenance

```bash
# Restart node
pg_autoctl restart postgres --pgdata /path/to/node

# Enable/disable features
pg_autoctl enable postgres --pgdata /path/to/node
pg_autoctl disable postgres --pgdata /path/to/node

# Perform manual failover
pg_autoctl perform failover \
  --pgdata /path/to/standby \
  --monitor "host=localhost port=5444 dbname=pg_auto_failover"
```

---

## File Locations

```
/tmp/pgaf_demo/
├── monitor/
│   ├── pgautoctl.node          # Monitor configuration
│   ├── postgresql.conf         # PostgreSQL config
│   └── log/                    # Monitor logs
├── primary/
│   ├── pgautoctl.node          # Primary configuration
│   ├── postgresql.conf         # PostgreSQL config
│   └── log/                    # Primary logs
└── standby/
    ├── pgautoctl.node          # Standby configuration
    ├── postgresql.conf         # PostgreSQL config
    └── log/                    # Standby logs
```

---

## Key Takeaways

1. **pg_auto_failover provides automated failover** with zero data loss when configured correctly
2. **The monitor database is critical** — it coordinates all failover decisions
3. **pg_rewind is essential** for recovering old primaries after failover
4. **Manual promotion may be needed** if automatic failover doesn't trigger
5. **Regular testing is crucial** — don't assume failover will work until you've tested it
6. **Production requires SSL, proper auth, and monitoring**

---

## References

- Official Docs: https://pg-auto-failover.readthedocs.io/
- GitHub: https://github.com/citusdata/pg_auto_failover
- PostgreSQL HA: https://www.postgresql.org/docs/current/high-availability.html
- pg_rewind: https://www.postgresql.org/docs/current/pg_rewind.html

---

## Demo Environment Details

This guide was tested with:
- **PostgreSQL**: 18.7 (Homebrew)
- **macOS**: Apple Silicon (aarch64)
- **pg_auto_failover**: 2.2.94.gf3f84ec
- **Monitor Port**: 5444
- **Primary Port**: 5436
- **Standby Port**: 5437

All commands and outputs in this guide were verified on this environment.%
