import json
import psycopg2

conn = psycopg2.connect(
    host="localhost",
    port=5434,
    database="demo",
)

cur = conn.cursor()


def run_query(sql: str, params=None):
    cur.execute(sql, params or ())
    cols = [desc[0] for desc in cur.description]
    rows = cur.fetchall()
    return [dict(zip(cols, row)) for row in rows]


def get_top_slow_queries(limit: int = 5):
    sql = """
    SELECT
        queryid,
        calls,
        total_exec_time,
        mean_exec_time,
        rows,
        query
    FROM pg_stat_statements
    ORDER BY total_exec_time DESC
    LIMIT %s
    """
    return run_query(sql, (limit,))


def get_io_stats():
    sql = """
    SELECT
        backend_type,
        object,
        context,
        reads,
        read_time,
        writes,
        write_time,
        fsyncs,
        fsync_time
    FROM pg_stat_io
    WHERE COALESCE(reads, 0) > 0
       OR COALESCE(writes, 0) > 0
       OR COALESCE(read_time, 0) > 0
       OR COALESCE(write_time, 0) > 0
    ORDER BY
        COALESCE(read_time, 0) DESC,
        COALESCE(write_time, 0) DESC
    """
    return run_query(sql)


def get_temp_spills():
    sql = """
    SELECT
        datname,
        temp_files,
        temp_bytes,
        pg_size_pretty(temp_bytes) AS temp_written
    FROM pg_stat_database
    WHERE temp_bytes >= 1000000000 
    ORDER BY temp_bytes DESC
    """
    return run_query(sql)


def get_cache_hit_ratio():
    sql = """
    SELECT
        sum(heap_blks_read) AS heap_read,
        sum(heap_blks_hit) AS heap_hit,
        round(
            100 * sum(heap_blks_hit)::numeric /
            NULLIF(sum(heap_blks_hit) + sum(heap_blks_read), 0),
            2
        ) AS cache_hit_pct
    FROM pg_statio_user_tables
    """
    return run_query(sql)


def get_largest_tables(limit: int = 10):
    sql = """
    SELECT
        relname,
        pg_total_relation_size(relid) AS total_size_bytes,
        pg_size_pretty(pg_total_relation_size(relid)) AS total_size,
        pg_size_pretty(pg_relation_size(relid)) AS table_size,
        pg_size_pretty(pg_indexes_size(relid)) AS index_size
    FROM pg_catalog.pg_statio_user_tables
    ORDER BY pg_total_relation_size(relid) DESC
    LIMIT %s
    """
    return run_query(sql, (limit,))


def explain_query(query: str):
    lowered = query.strip().lower()

    if not lowered.startswith("select"):
        raise ValueError("Only SELECT statements may be explained.")

    sql = f"""
    EXPLAIN (ANALYZE, BUFFERS, WAL, SETTINGS, FORMAT JSON)
    {query}
    """

    cur.execute(sql)
    return cur.fetchone()[0]


def recommend_tuning():
    slow_queries = get_top_slow_queries(5)
    io_stats = get_io_stats()
    temp_spills = get_temp_spills()
    cache_hit = get_cache_hit_ratio()
    largest_tables = get_largest_tables(5)

    recommendations = []

    # Memory / temp spill checks
    total_temp_bytes = sum(row.get("temp_bytes") or 0 for row in temp_spills)

    if total_temp_bytes > 0:
        recommendations.append({
            "area": "Memory",
            "issue": "Temporary files are being written to disk.",
            "evidence": temp_spills,
            "recommendation": "Queries may be spilling sorts or hash operations to disk. Consider increasing work_mem carefully for reporting sessions first.",
            "safe_command": "SET work_mem = '64MB';"
        })

    # Cache hit checks
    cache_pct = None
    if cache_hit and cache_hit[0].get("cache_hit_pct") is not None:
        cache_pct = float(cache_hit[0]["cache_hit_pct"])

    if cache_pct is not None and cache_pct < 95:
        recommendations.append({
            "area": "Memory / Cache",
            "issue": f"Cache hit ratio is low: {cache_pct}%.",
            "evidence": cache_hit,
            "recommendation": "Database is reading too much from disk. Review indexes, query patterns, and available RAM. Tune effective_cache_size to reflect OS cache.",
            "safe_command": "SHOW effective_cache_size;"
        })

    # I/O read checks
    high_read_rows = [
        row for row in io_stats
        if (row.get("read_time") or 0) > 1000
    ]

    if high_read_rows:
        recommendations.append({
            "area": "I/O",
            "issue": "High read time detected.",
            "evidence": high_read_rows[:5],
            "recommendation": "Disk reads are expensive. Check slow queries for sequential scans and add targeted indexes.",
            "safe_command": "EXPLAIN (ANALYZE, BUFFERS) SELECT ...;"
        })

    # Disk write / fsync checks
    high_write_rows = [
        row for row in io_stats
        if (row.get("write_time") or 0) > 1000 or (row.get("fsync_time") or 0) > 1000
    ]

    if high_write_rows:
        recommendations.append({
            "area": "Disk / WAL",
            "issue": "High write or fsync time detected.",
            "evidence": high_write_rows[:5],
            "recommendation": "Storage may be write-latency bound. Check checkpoint pressure, WAL volume, and disk performance.",
            "safe_command": "CHECKPOINT;"
        })

    # Slow query checks
    slow_high_mean = [
        row for row in slow_queries
        if (row.get("mean_exec_time") or 0) > 500
    ]

    if slow_high_mean:
        recommendations.append({
            "area": "Slow Queries",
            "issue": "Queries with high average execution time detected.",
            "evidence": slow_high_mean,
            "recommendation": "Run EXPLAIN on these SELECT queries and look for sequential scans, missing indexes, bad joins, or external sorts.",
            "safe_command": "EXPLAIN (ANALYZE, BUFFERS, WAL, SETTINGS) SELECT ...;"
        })

    # Large table checks
    large_tables = [
        row for row in largest_tables
        if (row.get("total_size_bytes") or 0) > 1024 * 1024 * 1024
    ]

    if large_tables:
        recommendations.append({
            "area": "Disk",
            "issue": "Large tables or indexes detected.",
            "evidence": large_tables,
            "recommendation": "Review whether large tables need indexes, partitioning, archiving, or VACUUM ANALYZE.",
            "safe_command": "VACUUM ANALYZE;"
        })

    if not recommendations:
        recommendations.append({
            "area": "Overall",
            "issue": "No obvious tuning issue detected from collected metrics.",
            "recommendation": "Continue monitoring slow queries, temp spills, cache hit ratio, and I/O latency.",
            "safe_command": None
        })

    return recommendations


if __name__ == "__main__":
    try:
        print("=== PostgreSQL 18 Tuning Report (demo database, port 5434) ===\n")

        print("Top slow queries:")
        print(json.dumps(get_top_slow_queries(5), indent=2, default=str))

        print("\nI/O stats:")
        print(json.dumps(get_io_stats(), indent=2, default=str))

        print("\nTuning recommendations:")
        print(json.dumps(recommend_tuning(), indent=2, default=str))

    finally:
        cur.close()
        conn.close()
