# Install pgaudit for PostgreSQL 18 on macOS (Homebrew)

## Overview
pgaudit provides detailed auditing capabilities for PostgreSQL, logging DDL, DML, and SELECT operations.

## Prerequisites
- PostgreSQL 18 installed via Homebrew
- Homebrew package manager

## Installation Steps

### 1. Check if pgaudit is Available

```bash
# Check if pgaudit library exists
ls /opt/homebrew/lib/postgresql@18/pgaudit.dylib

# Or search via psql
psql -p 5434 -d cookbook_db -c "SELECT * FROM pg_available_extensions WHERE name LIKE '%audit%';"
```

Expected output:
```
 name   | default_version | installed_version |         comment
--------+-----------------+-------------------+--------------------------
 pgaudit | 18.1            |                   | provides auditing functionality
```

### 2. Enable pgaudit in shared_preload_libraries

Edit PostgreSQL configuration file:
```bash
nano /opt/homebrew/var/postgresql@18/postgresql.conf
```

Find or add the line:
```conf
shared_preload_libraries = 'pgaudit'
```

Or if pg_cron is already enabled:
```conf
shared_preload_libraries = 'pgaudit,pg_cron'
```

### 3. Restart PostgreSQL

```bash
brew services restart postgresql@18
```

### 4. Create pgaudit Extension

Connect to your database and run:
```bash
psql -p 5434 -d cookbook_db
```

```sql
CREATE EXTENSION pgaudit;
```

### 5. Configure Audit Settings

#### Option A: Session-level (temporary)
```sql
-- Log all operations
SET pgaudit.log = 'read,write,ddl';

-- Log only writes and DDL
SET pgaudit.log = 'write,ddl';


-- Disable auditing for this session
SET pgaudit.log = 'none';
```

#### Option B: Database-level (persistent)
```sql
ALTER DATABASE cookbook_db SET pgaudit.log = 'read,write,ddl';
```

#### Option C: Global (postgresql.conf)
```conf
pgaudit.log = 'read,write,ddl'
```

Then restart PostgreSQL.

### 6. Verify Installation

```sql
-- Check if pgaudit is loaded
SHOW pgaudit.log;

-- Check extension status
SELECT * FROM pg_extension WHERE extname = 'pgaudit';
```

### 7. Test Auditing

```sql
-- Create test table
CREATE TABLE audit_test (id SERIAL PRIMARY KEY, data TEXT);

-- Perform operations
INSERT INTO audit_test (data) VALUES ('test1'), ('test2');
UPDATE audit_test SET data = 'updated' WHERE id = 1;
DELETE FROM audit_test WHERE id = 2;
SELECT * FROM audit_test;
```

### 8. Check Audit Logs

```bash
# Find current log file
psql -p 5434 -d cookbook_db -c "SELECT pg_current_logfile();"

# View audit entries
tail -50 /opt/homebrew/var/postgresql@18/log/postgresql-*.log | grep AUDIT
```

## Audit Log Format

```
AUDIT: SESSION,<session_line>,<substatement>,<class>,<statement>,<object_type>,<object_name>,"<statement_text>"
```

### Components:
- **SESSION** — audit class
- **session_line** — statement position within session
- **substatement** — substatement number (for nested statements)
- **class** — audit class (READ, WRITE, DDL, etc.)
- **statement** — statement type (SELECT, INSERT, UPDATE, DELETE, CREATE, etc.)
- **object_type** — TABLE, VIEW, SEQUENCE, INDEX, etc.
- **object_name** — schema.object or just object if no schema
- **statement_text** — actual SQL statement

### Example Log Entries:
```
AUDIT: SESSION,1,1,READ,SELECT,,,"SELECT version()"
AUDIT: SESSION,1,1,DDL,CREATE TABLE,TABLE,public.audit_test,"CREATE TABLE audit_test..."
AUDIT: SESSION,2,1,WRITE,INSERT,TABLE,public.audit_test,"INSERT INTO audit_test..."
AUDIT: SESSION,3,1,WRITE,UPDATE,TABLE,public.audit_test,"UPDATE audit_test..."
```

## Audit Classes

| Class | Description |
|-------|-------------|
| `read` | SELECT statements |
| `write` | INSERT, UPDATE, DELETE, TRUNCATE |
| `function` | Function calls |
| `ddl` | CREATE, ALTER, DROP, etc. |
| `misc` | Other statements (SET, SAVEPOINT, etc.) |
| `role` | Role-related commands (GRANT, REVOKE) |
| `all` | All classes |

## Configuration Options

### pgaudit.log
Comma-separated list of audit classes to log.
```conf
pgaudit.log = 'read,write,ddl'
```

### pgaudit.log_catalog
Log catalog table accesses (pg_catalog).
```conf
pgaudit.log_catalog = off  # Don't log system catalog queries
```

### pgaudit.log_parameter
Log parameter values in statements.
```conf
pgaudit.log_parameter = on  # Log actual values (may contain sensitive data)
```

### pgaudit.log_statement
Log the full statement text.
```conf
pgaudit.log_statement = on  # Include SQL text in logs
```

### pgaudit.log_roles
Log role names instead of user names.
```conf
pgaudit.log_roles = on
```

## Troubleshooting

### pgaudit not loading
```bash
# Check if library exists
ls /opt/homebrew/lib/postgresql@18/pgaudit.dylib

# Check shared_preload_libraries
psql -p 5434 -d cookbook_db -c "SHOW shared_preload_libraries;"

# Check PostgreSQL logs for errors
tail -f /opt/homebrew/var/postgresql@18/log/postgresql-*.log
```

### Extension not found
```sql
-- List available extensions
SELECT * FROM pg_available_extensions WHERE name LIKE '%audit%';

-- Check if extension exists in database
SELECT * FROM pg_extension;
```

### No audit logs appearing
```sql
-- Check current audit settings
SHOW pgaudit.log;

-- Verify logging is enabled
SET pgaudit.log = 'read,write,ddl';

-- Check log location
SHOW log_directory;
SHOW logging_collector;
```

## Security Considerations

1. **Sensitive Data**: When `pgaudit.log_parameter = on`, actual values are logged. Be cautious with:
   - Passwords
   - Credit card numbers
   - Personal information

2. **Log Rotation**: Audit logs can grow quickly. Configure log rotation:
   ```conf
   log_rotation_age = 1d
   log_rotation_size = 100MB
   ```

3. **Log Access**: Restrict access to log files:
   ```bash
   chmod 600 /opt/homebrew/var/postgresql@18/log/*.log
   ```

4. **Performance Impact**: Auditing all statements adds overhead. For production:
   - Use specific audit classes (not 'all')
   - Consider logging to separate table for high-volume systems
   - Monitor performance impact

## Uninstalling pgaudit

```sql
-- Remove extension
DROP EXTENSION pgaudit;
```

Then remove from `shared_preload_libraries` in postgresql.conf and restart.

## References

- pgaudit GitHub: https://github.com/pgaudit/pgaudit
- PostgreSQL Auditing: https://www.postgresql.org/docs/current/dynamic-logging.html
- Homebrew PostgreSQL: https://docs.brew.sh/Formula/postgresql@18

## File Locations

- **pgaudit library**: `/opt/homebrew/lib/postgresql@18/pgaudit.dylib`
- **PostgreSQL config**: `/opt/homebrew/var/postgresql@18/postgresql.conf`
- **Log directory**: `/opt/homebrew/var/postgresql@18/log/`
- **Data directory**: `/opt/homebrew/var/postgresql@18/`%
