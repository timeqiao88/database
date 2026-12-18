# pgloader Demo: MySQL 8.4 → PostgreSQL 18 Migration

## Overview
This demo shows how to migrate data from MySQL 8.4 to PostgreSQL 18 using pgloader.

## Source Database (MySQL 8.4)
- **Database:** demo_shop
- **Tables:** customers, products, orders, order_items
- **Total rows:** 28

## Target Database (PostgreSQL 18)
- **Database:** cookbook_db (port 5434)
- **Schema:** demo_shop
- **Tables:** customers, products, orders, order_items

## Migration Command File
**File:** `/Users/jordan/mysql-to-pg-demo.cmd`

```sql
LOAD DATABASE
    FROM mysql://pgloader:pgloader_demo@localhost:3306/demo_shop
    INTO postgresql://jordan@127.0.0.1:5434/cookbook_db

WITH include no drop, truncate, workers = 4, batch rows = 1000, concurrency = 1
;
```

## Migration Results
```
             table name     errors       rows      bytes      total time
-----------------------  ---------  ---------  ---------  --------------
        fetch meta data          0          7                     0.051s
         Create Schemas          0          0                     0.001s
       Create SQL Types          0          0                     0.022s
          Create tables          0          4                     0.026s
-----------------------  ---------  ---------  ---------  --------------
  demo_shop.order_items          0         11     0.2 kB          0.014s
       demo_shop.orders          0          6     0.3 kB          0.014s
    demo_shop.customers          0          5     0.4 kB          0.010s
     demo_shop.products          0          6     0.5 kB          0.003s
-----------------------  ---------  ---------  ---------  --------------
      Total import time          ✓         28     1.5 kB          0.379s
```

## Post-Migration Steps
After migration, add primary keys and foreign keys manually:

```sql
-- Add primary keys
ALTER TABLE demo_shop.customers ADD PRIMARY KEY (id);
ALTER TABLE demo_shop.products ADD PRIMARY KEY (id);
ALTER TABLE demo_shop.orders ADD PRIMARY KEY (id);
ALTER TABLE demo_shop.order_items ADD PRIMARY KEY (id);

-- Add foreign keys
ALTER TABLE demo_shop.orders ADD CONSTRAINT orders_customer_id_fkey
    FOREIGN KEY (customer_id) REFERENCES demo_shop.customers(id);
ALTER TABLE demo_shop.order_items ADD CONSTRAINT order_items_order_id_fkey
    FOREIGN KEY (order_id) REFERENCES demo_shop.orders(id);
ALTER TABLE demo_shop.order_items ADD CONSTRAINT order_items_product_id_fkey
    FOREIGN KEY (product_id) REFERENCES demo_shop.products(id);
```

## Key pgloader Options Used
- `include no drop` - Don't drop existing tables
- `truncate` - Truncate target tables before loading
- `workers = 4` - Use 4 parallel workers
- `batch rows = 1000` - Load 1000 rows per batch
- `concurrency = 1` - Single connection to source

## Verification Query
```sql
SELECT
    c.name as customer,
    o.order_date,
    o.total_amount,
    o.status,
    COUNT(oi.id) as item_count
FROM demo_shop.customers c
JOIN demo_shop.orders o ON o.customer_id = c.id
LEFT JOIN demo_shop.order_items oi ON oi.order_id = o.id
GROUP BY c.name, o.order_date, o.total_amount, o.status
ORDER BY o.order_date;
```

## Notes
1. pgloader automatically handles type conversion (DATETIME → TIMESTAMP, etc.)
2. Foreign keys need to be added manually after migration
3. The `data only` option requires tables to exist in target schema first
4. pgloader preserves MySQL schema structure in PostgreSQL

## Files Created
- `/Users/jordan/mysql-to-pg-demo.cmd` - pgloader command file
- MySQL user: `pgloader` with password `pgloader_demo`
- PostgreSQL schema: `demo_shop` in `cookbook_db` database%
