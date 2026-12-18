# PostgreSQL 18 Asynchronous I/O (AIO) Complete Guide

## Table of Contents

1. [Overview](#overview)
2. [Architecture](#architecture)
3. [Configuration Parameters](#configuration-parameters)
4. [How It Works](#how-it-works)
5. [Demo Setup](#demo-setup)
6. [Monitoring](#monitoring)
7. [Performance Tuning](#performance-tuning)
8. [Troubleshooting](#troubleshooting)
9. [Best Practices](#best-practices)

---

## Overview

PostgreSQL 18 introduces a fundamentally new approach to how the server reads data from disk. The **Asynchronous I/O (AIO)** subsystem allows backend and maintenance processes to queue multiple read requests simultaneously rather than waiting for each one to complete before issuing the next.

### Key Benefits

- **Parallel I/O operations** — Multiple reads happen concurrently
- **Reduced wallclock time** — I/O overlaps with CPU work
- **Better CPU utilization** — Backend processes don't wait idle
- **Faster sequential scans** — Especially on large tables
- **Improved VACUUM performance** — Heap scan phase benefits from parallel reads
- **No application changes needed** — Works transparently

### Before vs After AIO

| Aspect | Before (PG 17 and earlier) | After (PG 18+) |
|--------|---------------------------|----------------|
| I/O method | Sequential, one at a time | Parallel, queued requests |
| CPU during I/O | Idle, waiting | Continues working |
| Sequential scans | Slow on large tables | Significantly faster |
| VACUUM | Single-threaded I/O | Parallel I/O via workers |
| Bitmap heap scans | Sequential page fetches | Batch prefetch |

---

## Architecture

```
┌─────────────────────┐
│  Backend Processes  │  ← Client connections + workers
│  (Seq Scan, etc.)   │
└──────────┬──────────┘
           │ queue read requests
           ▼
┌─────────────────────┐
│  I/O Request Queue  │  ← Multiple reads queued simultaneously
│  io_max_combine=16  │
└──────────┬──────────┘
           │ dispatch
           ▼
┌─────────────────────┐
│    I/O Workers      │  ← io_workers = 3
│  Worker 1, 2, 3     │     Execute reads in parallel
└──────────┬──────────┘
           │ async read
           ▼
┌─────────────────────┐
│   Disk Storage      │  ← SSD / NVMe
│   Page 1, 2, 3...   │
└──────────┬──────────┘
           │ page data
           ▼
┌─────────────────────┐
│  Shared Buffers     │  ← shared_buffers = 4GB
│  Cached data pages  │
└──────────┬──────────┘
           │ pages loaded into cache
           ▼
┌─────────────────────┐
│  Backend Processes  │  ← Results returned
│  CPU work continues │     While I/O happens in parallel
└─────────────────────┘
```

### Component Details

#### 1. Backend Processes
- Client connections and background workers
- Issue read requests when they need data pages
- Continue CPU work while I/O is pending
- Examples: sequential scans, bitmap heap scans, index builds

#### 2. I/O Request Queue
- Central queue for pending I/O operations
- `io_max_combine_limit` controls maximum batch size
- Requests are dispatched to available workers

#### 3. I/O Workers
- Background processes controlled by `io_workers`
- Execute I/O operations asynchronously
- Return results to shared buffers when complete
- Default: 3 workers (configurable)

#### 4. Disk Storage
- Physical storage (SSD, NVMe, HDD)
- Pages are read in parallel by multiple workers
- Modern SSDs benefit greatly from parallel I/O

#### 5. Shared Buffers
- PostgreSQL's buffer cache (`shared_buffers`)
- Stores recently accessed data pages
- LRU eviction policy
- I/O workers load pages here from disk

---

## Configuration Parameters

### Core AIO Parameters

| Parameter | Default | Description | Requires Restart |
|-----------|---------|-------------|------------------|
| `io_method` | `worker` | I/O execution method | Yes |
| `io_workers` | `3` | Number of I/O worker processes | Yes |
| `effective_io_concurrency` | `16` | Simultaneous reads for queries | No (reload) |
| `maintenance_io_concurrency` | `16` | Simultaneous reads for VACUUM/ANALYZE | No (reload) |
| `io_combine_limit` | `16` | Max data size per I/O operation | No (reload) |
| `io_max_combine_limit` | `16` | Server-wide clamp on io_combine_limit | Yes |

### I/O Methods

```sql
-- Check current method
SHOW io_method;

-- Available methods:
-- worker    — Uses background worker processes (recommended, PG 18+)
-- read      — Synchronous reads (legacy)
-- write     — Synchronous writes (legacy)
```

### Setting Parameters

```sql
-- View current settings
SELECT name, setting, short_desc
FROM pg_settings
WHERE name IN ('io_method', 'io_workers', 'effective_io_concurrency',
               'maintenance_io_concurrency', 'io_combine_limit')
ORDER BY name;

-- Change at runtime (no restart needed for most)
ALTER SYSTEM SET effective_io_concurrency = 32;
SELECT pg_reload_conf();

-- Change requiring restart
ALTER SYSTEM SET io_workers = 4;
-- Then restart: brew services restart postgresql@18
```

### Recommended Settings by Workload

| Workload Type | effective_io_concurrency | maintenance_io_concurrency | io_workers |
|---------------|-------------------------|---------------------------|------------|
| OLTP (small tables) | 4-8 | 4-8 | 1-2 |
| Mixed (moderate) | 16 | 16 | 3 |
| Analytics (large scans) | 32-64 | 32-64 | 4-6 |
| Data warehouse | 64-128 | 64-128 | 6-8 |
| NVMe SSD | 32-64 | 32-64 | 4 |
| HDD | 2-4 | 2-4 | 1-2 |

---

## How It Works

### Query Execution Flow

1. **Backend needs a page** — Sequential scan reaches a new page
2. **Request queued** — Instead of waiting, backend adds request to I/O queue
3. **Worker picks up** — An available I/O worker grabs the request
4. **Parallel execution** — Multiple workers read different pages simultaneously
5. **CPU continues** — Backend processes other work while I/O happens
6. **Results returned** — Completed pages are loaded into shared buffers
7. **Backend resumes** — Next page request may already be cached

### VACUUM Flow

1. **Heap scan begins** — VACUUM scans table pages to find dead tuples
2. **Parallel reads** — Uses `maintenance_io_concurrency` for multiple pages
3. **Workers fetch pages** — I/O workers read pages in parallel
4. **Processing continues** — VACUUM processes pages as they arrive
5. **Faster completion** — Significant speedup over sequential reads

### Monitoring I/O in Real-Time

```sql
-- View active I/O operations
SELECT * FROM pg_aios;

-- Columns:
-- pid           — Backend process ID
-- io_id         — I/O operation identifier
-- state         — queued, in_progress, completed
-- operation     — read, write, etc.
-- off           — File offset
-- length        — Operation size
-- target        — Target relation
-- f_sync        — Sync flag
-- f_localmem    — Local memory flag
-- f_buffered    — Buffered I/O flag
```

---

## Demo Setup

### Complete Demo Script

See `/Users/jordan/pg18-aio-demo.sql` and `/Users/jordan/pg18-aio-demo.sh` for full demos.

### Quick Demo

```sql
-- 1. Check AIO configuration
SELECT name, setting
FROM pg_settings
WHERE name IN ('io_method', 'io_workers', 'effective_io_concurrency')
ORDER BY name;

-- 2. Create test table (500K rows, ~500MB)
CREATE TABLE aio_test_data (
    id SERIAL PRIMARY KEY,
    payload TEXT,
    value NUMERIC(10,2),
    category VARCHAR(50)
);

INSERT INTO aio_test_data (payload, value, category)
SELECT
    repeat('x', 1000),
    random() * 10000,
    'category_' || (g % 10)
FROM generate_series(1, 500000) AS g;

-- 3. Clear cache (restart PostgreSQL)
-- brew services restart postgresql@18

-- 4. Run heavy query and monitor
-- Terminal 1:
EXPLAIN (ANALYZE, BUFFERS)
SELECT COUNT(*) FROM aio_test_data WHERE value > 5000;

-- Terminal 2 (monitor in real-time):
SELECT * FROM pg_aios;

-- 5. Check I/O statistics
SELECT
    backend_type,
    context,
    reads,
    pg_size_pretty(read_bytes) as read_size
FROM pg_stat_io
WHERE reads > 0
ORDER BY reads DESC;

-- 6. Cleanup
DROP TABLE aio_test_data;
```

### Expected Results

1. **pg_aios** shows multiple I/O operations queued
2. **I/O workers** execute reads in parallel
3. **Higher concurrency** = faster scans (up to a point)
4. **VACUUM** uses `maintenance_io_concurrency`
5. **pg_stat_io** shows increased read activity

---

## Monitoring

### Real-Time Monitoring

```sql
-- Active I/O operations
SELECT * FROM pg_aios;

-- Count active operations
SELECT COUNT(*) as active_io_ops FROM pg_aios;

-- By state
SELECT state, COUNT(*)
FROM pg_aios
GROUP BY state;

-- By operation type
SELECT operation, COUNT(*)
FROM pg_aios
GROUP BY operation;
```

### Historical Statistics

```sql
-- I/O statistics by backend type
SELECT
    backend_type,
    object,
    context,
    reads,
    pg_size_pretty(read_bytes) as read_size,
    writes,
    pg_size_pretty(write_bytes) as write_size
FROM pg_stat_io
WHERE reads > 0 OR writes > 0
ORDER BY reads DESC;

-- Bulk read statistics (sequential scans)
SELECT * FROM pg_stat_io
WHERE context = 'bulkread';

-- Vacuum I/O statistics
SELECT * FROM pg_stat_io
WHERE context = 'vacuum';
```

### System-Level Monitoring

```bash
# macOS - Monitor I/O per process
iotop -P

# Or use fs_usage (requires sudo)
sudo fs_usage -w -f filesys postgres

# Linux - Monitor I/O
iotop -p $(pgrep -f postgres)

# Check I/O workers
ps aux | grep "postgres.*io worker"
```

### PostgreSQL Activity Monitoring

```sql
-- View all processes including I/O workers
SELECT pid, backend_type, state, query
FROM pg_stat_activity
WHERE backend_type NOT IN ('client backend', 'checkpointer', 'walwriter',
                           'background writer', 'autovacuum launcher',
                           'logical replication launcher')
   OR backend_type LIKE '%worker%'
ORDER BY backend_type;

-- Count I/O workers
SELECT COUNT(*) as io_worker_count
FROM pg_stat_activity
WHERE backend_type = 'io worker';
```

---

## Performance Tuning

### Tuning effective_io_concurrency

```sql
-- Test different values
ALTER SYSTEM SET effective_io_concurrency = 32;
SELECT pg_reload_conf();

-- Run benchmark query
EXPLAIN (ANALYZE, BUFFERS)
SELECT COUNT(*) FROM large_table WHERE condition;

-- Compare with original setting
ALTER SYSTEM SET effective_io_concurrency = 16;
SELECT pg_reload_conf();
```

### Tuning io_workers

```sql
-- Increase workers (requires restart)
ALTER SYSTEM SET io_workers = 4;
-- brew services restart postgresql@18

-- Verify
SELECT setting FROM pg_settings WHERE name = 'io_workers';
```

### When to Tune

**Increase concurrency if:**
- Sequential scans are slow on large tables
- You have fast storage (SSD/NVMe)
- CPU utilization is low during scans
- I/O wait time is high

**Decrease concurrency if:**
- System is I/O bound
- Other processes are starved of I/O
- You're on slow storage (HDD)
- Memory is constrained

### Storage-Specific Tuning

```sql
-- For NVMe SSD (high parallelism)
ALTER SYSTEM SET effective_io_concurrency = 64;
ALTER SYSTEM SET maintenance_io_concurrency = 64;
ALTER SYSTEM SET io_workers = 6;

-- For SATA SSD (moderate parallelism)
ALTER SYSTEM SET effective_io_concurrency = 32;
ALTER SYSTEM SET maintenance_io_concurrency = 32;
ALTER SYSTEM SET io_workers = 4;

-- For HDD (low parallelism)
ALTER SYSTEM SET effective_io_concurrency = 4;
ALTER SYSTEM SET maintenance_io_concurrency = 4;
ALTER SYSTEM SET io_workers = 1;
```

---

## Troubleshooting

### Issue: pg_aios Always Empty

**Cause:** I/O operations complete too quickly to catch.

**Solution:**
```sql
-- Use a larger table or run from another session
-- Or use pg_stat_io for historical data
SELECT * FROM pg_stat_io WHERE reads > 0;
```

### Issue: No I/O Workers Running

**Cause:** `io_method` not set to `worker`.

**Solution:**
```sql
-- Check current method
SHOW io_method;

-- If not 'worker', change it
ALTER SYSTEM SET io_method = 'worker';
-- Restart required
brew services restart postgresql@18
```

### Issue: Performance Degraded After Enabling AIO

**Cause:** Concurrency set too high for storage.

**Solution:**
```sql
-- Reduce concurrency
ALTER SYSTEM SET effective_io_concurrency = 8;
ALTER SYSTEM SET maintenance_io_concurrency = 8;
SELECT pg_reload_conf();

-- Monitor and adjust
```

### Issue: High I/O Wait

**Cause:** Too many concurrent I/O operations.

**Solution:**
```sql
-- Reduce io_workers
ALTER SYSTEM SET io_workers = 2;
-- Restart required

-- Or reduce concurrency
ALTER SYSTEM SET effective_io_concurrency = 8;
SELECT pg_reload_conf();
```

### Diagnosing I/O Bottlenecks

```sql
-- Check I/O statistics
SELECT
    context,
    reads,
    pg_size_pretty(read_bytes) as read_size,
    round(read_time::numeric, 2) as read_time_ms
FROM pg_stat_io
ORDER BY read_time DESC;

-- Check for long-running queries
SELECT pid, state, query_start, query
FROM pg_stat_activity
WHERE state = 'active'
  AND now() - query_start > interval '1 minute';
```

---

## Best Practices

### 1. Start with Defaults

```sql
-- PostgreSQL 18 defaults are well-tuned
io_method = worker
io_workers = 3
effective_io_concurrency = 16
maintenance_io_concurrency = 16
```

### 2. Monitor Before Tuning

```sql
-- Always check current I/O patterns first
SELECT * FROM pg_stat_io ORDER BY reads DESC;
```

### 3. Test Gradually

```sql
-- Change one parameter at a time
-- Test with realistic workloads
-- Monitor impact before/after
```

### 4. Match Storage Capabilities

- **NVMe SSD:** High concurrency (32-64)
- **SATA SSD:** Moderate concurrency (16-32)
- **HDD:** Low concurrency (2-8)

### 5. Consider Workload Type

- **OLTP:** Lower concurrency, more workers
- **Analytics:** Higher concurrency, fewer workers
- **Mixed:** Balance based on primary workload

### 6. Monitor Over Time

```sql
-- Set up regular monitoring
-- Track I/O statistics weekly
-- Adjust based on trends
```

### 7. Document Changes

```sql
-- Always document configuration changes
-- Note the reason and expected impact
-- Track performance before/after
```

---

## Quick Reference

### Essential Commands

```sql
-- Check AIO configuration
SELECT name, setting FROM pg_settings
WHERE name LIKE 'io_%' OR name LIKE '%io_concurrency%';

-- Monitor active I/O
SELECT * FROM pg_aios;

-- Check I/O statistics
SELECT * FROM pg_stat_io WHERE reads > 0;

-- View I/O workers
SELECT * FROM pg_stat_activity WHERE backend_type = 'io worker';

-- Change settings
ALTER SYSTEM SET effective_io_concurrency = 32;
SELECT pg_reload_conf();
```

### Performance Checklist

- [ ] `io_method = worker` (required for AIO)
- [ ] `io_workers` matches CPU cores (3-6 typical)
- [ ] `effective_io_concurrency` matches storage speed
- [ ] `maintenance_io_concurrency` set for VACUUM
- [ ] Monitoring in place (`pg_stat_io`, `pg_aios`)
- [ ] Benchmarked with realistic workload
- [ ] Documentation updated

---

## References

- **PostgreSQL 18 Release Notes:** https://www.postgresql.org/docs/18/release-notes.html
- **AIO Documentation:** https://www.postgresql.org/docs/18/runtime-config-resource.html
- **pg_stat_io View:** https://www.postgresql.org/docs/18/monitoring-stats.html#MONITORING-PG-STAT-IO-VIEW
- **pg_aios View:** https://www.postgresql.org/docs/18/monitoring-stats.html#MONITORING-PG-AIOS-VIEW

---

**Document Version:** 1.0
**Last Updated:** 2026-12-18
**PostgreSQL Version:** 18.7
**Tested On:** macOS Apple Silicon + SSD Storage%
