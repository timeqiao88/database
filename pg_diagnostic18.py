import json
import psycopg2

conn = psycopg2.connect(
    host="localhost",
    database="postgres",
)

cur = conn.cursor()


def run_query(sql: str, params=None):
    cur.execute(sql, params or ())
    cols = [desc[0] for desc in cur.description]
    rows = cur.fetchall()
    return [dict(zip(cols, row)) for row in rows]


def get_top_slow_queries(limit: int = 5):
    sql = """
    SELECT queryid, calls, total_exec_time, mean_exec_time, rows, query
    FROM pg_stat_statements
    ORDER BY total_exec_time DESC
    LIMIT %s
    """
    return run_query(sql, (limit,))

def get_blocked_and_blocking():
    sql = """
    SELECT
        a.pid AS blocked_pid,
        pg_blocking_pids(a.pid) AS blocking_pids,
        a.usename,
        a.query
    FROM pg_stat_activity a
    WHERE array_length(pg_blocking_pids(a.pid), 1) > 0
    """
    return run_query(sql)

def get_io_stats(limit: int = 5):
    sql = """
    SELECT backend_type, object, context, reads, read_time, writes, write_time, fsyncs, fsync_time
    FROM pg_stat_io
    WHERE COALESCE(reads, 0) >= 1000
       OR COALESCE(writes, 0) >= 1000
       OR COALESCE(read_time, 0) >= 100
       OR COALESCE(write_time, 0) >= 100
       OR COALESCE(fsyncs, 0) >= 100
       OR COALESCE(fsync_time, 0) >= 10
    ORDER BY COALESCE(read_time, 0) DESC,
             COALESCE(write_time, 0) DESC
    LIMIT %s
    """
    return run_query(sql, (limit,))


def get_temp_spills(limit: int = 5):
    sql = """
    SELECT datname, temp_files, temp_bytes, pg_size_pretty(temp_bytes) AS temp_written
    FROM pg_stat_database
    WHERE temp_bytes >= 1000000000
    ORDER BY temp_bytes DESC
    LIMIT %s
    """
    return run_query(sql, (limit,))


def get_cache_hit_ratio():
    sql = """
    SELECT
        SUM(heap_blks_read) AS heap_read,
        SUM(heap_blks_hit) AS heap_hit,
        ROUND(
            100 * SUM(heap_blks_hit)::numeric /
            NULLIF(SUM(heap_blks_hit) + SUM(heap_blks_read), 0),
            2
        ) AS cache_hit_pct
    FROM pg_statio_user_tables
    """
    return run_query(sql)


def get_largest_tables(limit: int = 5):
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


if __name__ == "__main__":
    try:
        print("Top slow queries:")
        print(json.dumps(get_top_slow_queries(5), indent=2, default=str))

        print("\nI/O stats:")
        print(json.dumps(get_io_stats(5), indent=2, default=str))

        print("\nTemporary File stats:")
        print(json.dumps(get_temp_spills(5), indent=2, default=str))

        print("\nCache hit ratio:")
        print(json.dumps(get_cache_hit_ratio(), indent=2, default=str))

        print("\nTop Table stats:")
        print(json.dumps(get_largest_tables(5), indent=2, default=str))

        print("\nBlocking Sessions:")
        print(json.dumps(get_blocked_and_blocking(), indent=2, default=str))
    finally:
        cur.close()
        conn.close()

