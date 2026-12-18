## Overview

This document records the complete process of installing and using MySQL Foreign Data Wrapper (mysql_fdw) for PostgreSQL 18 on macOS (Apple Silicon).

**Environment Information:**
- macOS 27.3 (Apple Silicon / arm64)
- PostgreSQL 18.7 (Homebrew)
- MySQL 8.4.13 (Homebrew)
- mysql_fdw 1.2 (EnterpriseDB)

---

## 1. Prerequisites

### 1.1 Install Dependencies

```bash
# Verify PostgreSQL 18 is installed
brew list postgresql@18

# Verify MySQL client library is installed
brew list mysql@8.4

# Verify development tools are installed
xcode-select --install
```

### 1.2 Verify Key Paths

```bash
# PostgreSQL pg_config
pg_config --pgxs
# Expected output: /opt/homebrew/lib/postgresql@18/pgxs/src/makefiles/pgxs.mk

# MySQL client library
ls /opt/homebrew/lib/libmysqlclient.dylib
# Expected output: /opt/homebrew/lib/libmysqlclient.dylib

# PostgreSQL server header files
ls /opt/homebrew/include/postgresql@18/server/
```

---

## 2. Build and Install mysql_fdw from Source

### 2.1 Clone Source Code

```bash
cd /tmp
git clone https://github.com/EnterpriseDB/mysql_fdw.git
cd mysql_fdw
```

**Note:** EnterpriseDB's mysql_fdw supports PostgreSQL 14-19, including PG 18.

### 2.2 Modify Makefile (Required for macOS)

Due to macOS System Integrity Protection (SIP) stripping the `DYLD_LIBRARY_PATH` environment variable, the PostgreSQL process cannot locate `libmysqlclient.dylib` via environment variables.

**Solution:** Embed the absolute path to the library in the binary at compile time.

```bash
# Edit Makefile, find this line:
PG_CPPFLAGS += -D _MYSQL_LIBNAME=\"lib$(MYSQL_LIB)$(DLSUFFIX)\"

# Change to:
PG_CPPFLAGS += -D _MYSQL_LIBNAME=\"/opt/homebrew/lib/libmysqlclient.dylib\"
```

**Why is this necessary?**

The `dlopen()` library search path order on macOS:
1. `DYLD_LIBRARY_PATH` (stripped by SIP, ineffective)
2. `LD_LIBRARY_PATH` (also stripped by SIP)
3. Default paths: `/usr/lib`, `/System/Library/Frameworks`, etc.

Since PostgreSQL is launched by launchd, SIP clears environment variables, so the absolute path must be hardcoded at compile time.

### 2.3 Compile

```bash
cd /tmp/mysql_fdw
make PG_CONFIG=/opt/homebrew/opt/postgresql@18/bin/pg_config \
     MYSQL_CONFIG=/opt/homebrew/bin/mysql_config \
     USE_PGXS=1
```

**Key Parameter Descriptions:**
- `PG_CONFIG`: Specifies the path to PostgreSQL 18's pg_config
- `MYSQL_CONFIG`: Specifies the path to MySQL 8.4's mysql_config
- `USE_PGXS=1`: Uses PostgreSQL Extension Build System (no full PostgreSQL source tree required)

### 2.4 Install

```bash
make install PG_CONFIG=/opt/homebrew/opt/postgresql@18/bin/pg_config \
             MYSQL_CONFIG=/opt/homebrew/bin/mysql_config \
             USE_PGXS=1
```

**Installation Locations:**
- Dynamic library: `/opt/homebrew/lib/postgresql@18/mysql_fdw.dylib`
- Control file: `/opt/homebrew/share/postgresql@18/extension/mysql_fdw.control`
- SQL scripts: `/opt/homebrew/share/postgresql@18/extension/mysql_fdw--*.sql`

---

## 3. Enable Extension in PostgreSQL

### 3.1 Create Extension

```sql
-- Connect to target database
\c cookbook_db

-- Create mysql_fdw extension
CREATE EXTENSION mysql_fdw;
```

### 3.2 Verify Installation

```sql
-- Check if extension is installed
SELECT extname, extversion FROM pg_extension WHERE extname = 'mysql_fdw';

-- Check if FDW is registered
SELECT fdwname FROM pg_foreign_data_wrapper;
```

**Expected Output:**
```
  extname  | extversion
-----------+------------
 mysql_fdw | 1.2

  fdwname
-----------
 mysql_fdw
```

---

## 4. Configure MySQL Connection

### 4.1 Create MySQL User (Optional)

If the MySQL user doesn't exist or a dedicated user is needed:

```sql
-- Execute in MySQL
CREATE USER 'pgloader'@'localhost' IDENTIFIED BY 'pgloader_demo';
GRANT SELECT ON demo_shop.* TO 'pgloader'@'localhost';
FLUSH PRIVILEGES;
```

### 4.2 Create Foreign Server

```sql
CREATE SERVER mysql_demo_server
    FOREIGN DATA WRAPPER mysql_fdw
    OPTIONS (
        host 'localhost',
        port '3306'
    );
```

**Note:** `database` is not a server-level option; it is specified in the foreign table.

### 4.3 Create User Mapping

```sql
CREATE USER MAPPING FOR jordan
    SERVER mysql_demo_server
    OPTIONS (
        username 'pgloader',
        password 'pgloader_demo'
    );
```

**Description:** Maps PostgreSQL user `jordan` to MySQL user `pgloader`.

---

## 5. Create Foreign Tables

### 5.1 Basic Syntax

```sql
CREATE FOREIGN TABLE table_name (
    column1 datatype,
    column2 datatype,
    ...
) SERVER server_name
OPTIONS (
    dbname 'database_name',
    table_name 'mysql_table_name'
);
```

### 5.2 Example: customers Table

```sql
CREATE FOREIGN TABLE mysql_customers (
    id integer,
    name text,
    email text,
    phone text,
    city text,
    created_at timestamp,
    updated_at timestamp
) SERVER mysql_demo_server
OPTIONS (
    dbname 'demo_shop',
    table_name 'customers'
);
```

### 5.3 Example: orders Table

```sql
CREATE FOREIGN TABLE mysql_orders (
    id integer,
    customer_id integer,
    order_date date,
    total_amount numeric(12,2),
    status text,
    notes text,
    created_at timestamp
) SERVER mysql_demo_server
OPTIONS (
    dbname 'demo_shop',
    table_name 'orders'
);
```

### 5.4 Example: products Table

```sql
CREATE FOREIGN TABLE mysql_products (
    id integer,
    name text,
    description text,
    price numeric(10,2),
    stock integer,
    category text,
    is_active boolean,
    created_at timestamp
) SERVER mysql_demo_server
OPTIONS (
    dbname 'demo_shop',
    table_name 'products'
);
```

---

## 6. Query Testing

### 6.1 Basic Query

```sql
SELECT * FROM mysql_customers ORDER BY id;
```

**Expected Output:**
```
 id |     name      |        email         |    phone     |   city
----+---------------+----------------------+--------------+----------
  1 | 张三          | zhangsan@example.com | 13800138001  | 北京
  2 | 李四          | lisi@example.com     | 13900139002  | 上海
  3 | 王五          | wangwu@example.com   | 13700137003  | 广州
  4 | Alice Johnson | alice@example.com    | +1-555-0101  | New York
  5 | Bob Smith     | bob@example.com      | +1-555-0102  | London
```

### 6.2 Cross-Table Join Query

```sql
SELECT
    m.name as customer_name,
    o.order_date,
    o.total_amount,
    o.status
FROM mysql_orders o
JOIN mysql_customers m ON m.id = o.customer_id
ORDER BY o.order_date;
```

### 6.3 Aggregation Query

```sql
SELECT
    category,
    COUNT(*) as product_count,
    AVG(price) as avg_price,
    SUM(stock) as total_stock
FROM mysql_products
GROUP BY category
ORDER BY avg_price DESC;
```

### 6.4 Join with Local Tables

```sql
-- Join query: MySQL orders + PostgreSQL local customer data
SELECT
    m.name as mysql_customer,
    o.total_amount,
    o.status,
    c.name as pg_local_customer
FROM mysql_orders o
JOIN mysql_customers m ON m.id = o.customer_id
LEFT JOIN demo_shop.customers c ON c.id = o.customer_id
WHERE o.status = 'delivered';
```

---

## 7. Troubleshooting

### 7.1 Error: `dlopen(libmysqlclient.dylib) failed`

**Cause:** macOS SIP strips `DYLD_LIBRARY_PATH`, preventing PostgreSQL from finding the MySQL client library.

**Solution:** Recompile mysql_fdw with the absolute path embedded in the Makefile:

```makefile
PG_CPPFLAGS += -D _MYSQL_LIBNAME=\"/opt/homebrew/lib/libmysqlclient.dylib\"
```

Then recompile and install:
```bash
make clean
make PG_CONFIG=/opt/homebrew/opt/postgresql@18/bin/pg_config \
     MYSQL_CONFIG=/opt/homebrew/bin/mysql_config USE_PGXS=1
make install PG_CONFIG=/opt/homebrew/opt/postgresql@18/bin/pg_config \
             MYSQL_CONFIG=/opt/homebrew/bin/mysql_config USE_PGXS=1
```

### 7.2 Error: `invalid option "database"`

**Cause:** `database` is not a server-level option.

**Solution:** Use `dbname` in the foreign table's OPTIONS:

```sql
-- Wrong
CREATE SERVER ... OPTIONS (database 'demo_shop');

-- Correct
CREATE FOREIGN TABLE ... OPTIONS (dbname 'demo_shop', table_name 'customers');
```

### 7.3 Error: `foreign-data wrapper "mysql" does not exist`

**Cause:** The FDW name is `mysql_fdw`, not `mysql`.

**Solution:**
```sql
CREATE SERVER ... FOREIGN DATA WRAPPER mysql_fdw ...
```

### 7.4 Connection Refused

**Check MySQL service:**
```bash
brew services list | mysql
mysql -u pgloader -p -e "SELECT 1"
```

**Check firewall:**
```bash
# Verify MySQL port is open
lsof -i :3306
```

---

## 8. Performance Optimization

### 8.1 Push Queries to MySQL

mysql_fdw supports pushing some queries to MySQL for execution:

```sql
-- Enable query pushdown (enabled by default)
ALTER SERVER mysql_demo_server OPTIONS (ADD use_remote_estimate 'true');

-- View pushed queries
EXPLAIN (VERBOSE, COSTS OFF)
SELECT * FROM mysql_customers WHERE id > 3;
```

### 8.2 Batch Fetching

```sql
-- Adjust fetch_size (default 100)
ALTER SERVER mysql_demo_server OPTIONS (SET fetch_size '1000');
```

### 8.3 Materialize Large Datasets

For large tables that are frequently queried, consider materializing locally:

```sql
-- Create local table
CREATE TABLE local_customers AS
SELECT * FROM mysql_customers;

-- Create index
CREATE INDEX idx_local_customers_name ON local_customers(name);
```

---

## 9. Complete Example Script

```bash
#!/bin/bash
# mysql_fdw_setup.sh - Complete installation and configuration script

set -e

echo "=== 1. Check Dependencies ==="
pg_config --version
mysql --version

echo "=== 2. Clone Source Code ==="
cd /tmp
rm -rf mysql_fdw
git clone https://github.com/EnterpriseDB/mysql_fdw.git
cd mysql_fdw

echo "=== 3. Modify Makefile ==="
sed -i '' 's|PG_CPPFLAGS += -D _MYSQL_LIBNAME=\\"lib\$(MYSQL_LIB)\$(DLSUFFIX)\\"|PG_CPPFLAGS += -D _MYSQL_LIBNAME=\\"/opt/homebrew/lib/libmysqlclient.dylib\\"|' Makefile

echo "=== 4. Compile ==="
make PG_CONFIG=/opt/homebrew/opt/postgresql@18/bin/pg_config \
     MYSQL_CONFIG=/opt/homebrew/bin/mysql_config USE_PGXS=1

echo "=== 5. Install ==="
make install PG_CONFIG=/opt/homebrew/opt/postgresql@18/bin/pg_config \
             MYSQL_CONFIG=/opt/homebrew/bin/mysql_config USE_PGXS=1

echo "=== 6. Create Extension ==="
psql -p 5434 -U jordan -d cookbook_db -c "CREATE EXTENSION IF NOT EXISTS mysql_fdw;"

echo "=== 7. Configure Server ==="
psql -p 5434 -U jordan -d cookbook_db <<EOF
CREATE SERVER IF NOT EXISTS mysql_demo_server
    FOREIGN DATA WRAPPER mysql_fdw
    OPTIONS (host 'localhost', port '3306');

CREATE USER MAPPING IF NOT EXISTS FOR jordan
    SERVER mysql_demo_server
    OPTIONS (username 'pgloader', password 'pgloader_demo');
EOF

echo "=== 8. Create Foreign Table ==="
psql -p 5434 -U jordan -d cookbook_db <<EOF
CREATE FOREIGN TABLE IF NOT EXISTS mysql_customers (
    id integer, name text, email text, phone text, city text,
    created_at timestamp, updated_at timestamp
) SERVER mysql_demo_server
OPTIONS (dbname 'demo_shop', table_name 'customers');
EOF

echo "=== 9. Test Query ==="
psql -p 5434 -U jordan -d cookbook_db -c "SELECT * FROM mysql_customers LIMIT 3;"

echo "=== Done! ==="
```

---

## 10. References

- **mysql_fdw Official Repository:** https://github.com/EnterpriseDB/mysql_fdw
- **PostgreSQL FDW Documentation:** https://www.postgresql.org/docs/current/how-foreign-data-wrappers.html
- **MySQL FDW Documentation:** https://pgxn.org/dist/mysql_fdw/
- **PostgreSQL Wiki FDW List:** https://wiki.postgresql.org/wiki/Foreign_data_wrappers

---

## Update History

| Date | Version | Description |
|------|---------|-------------|
| 2026-12-18 | 1.0 | Initial version, supports PostgreSQL 18 + MySQL 8.4 |

---

**Document Created:** 2026-12-18
**Applicable Environment:** macOS Apple Silicon + PostgreSQL 18.7 + MySQL 8.4.13
