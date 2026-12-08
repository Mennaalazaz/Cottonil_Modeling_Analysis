/* =====================================================================
   QA CHECKS for the star schema  (run after 01_create_star_schema.sql)
   Every section should return ZERO rows / zero difference unless noted.
   ===================================================================== */

-- 1. REAL ORDER STATUSES  (informational: decide what goes in bi.ref_invalid_status)
SELECT status, COUNT(*) AS orders,
       CASE WHEN EXISTS (SELECT 1 FROM bi.ref_invalid_status r WHERE r.status = o.status)
            THEN 'EXCLUDED' ELSE 'kept' END AS treatment
FROM dbo.sales_orders o
GROUP BY status
ORDER BY orders DESC;

-- 2. ROW COUNTS  (raw vs model)
SELECT 'sales_order_items vs fact_sales' AS check_name,
       (SELECT COUNT(*) FROM dbo.sales_order_items) AS raw_rows,
       (SELECT COUNT(*) FROM bi.fact_sales)         AS model_rows,
       'model <= raw; difference = lines of cancelled orders' AS expected;

-- 3. RECONCILIATION  (model totals vs raw totals for valid orders)
SELECT 'net sales' AS metric,
       (SELECT SUM(net_line_EGP) FROM bi.fact_sales) AS model_value,
       (SELECT SUM(i.net_line_EGP) FROM dbo.sales_order_items i
         JOIN bi.v_valid_orders o ON o.sales_order_id = i.sales_order_id) AS raw_value
UNION ALL
SELECT 'margin (model vs source margin_EGP)',
       (SELECT SUM(margin_EGP) FROM bi.fact_sales),
       (SELECT SUM(i.margin_EGP) FROM dbo.sales_order_items i
         JOIN bi.v_valid_orders o ON o.sales_order_id = i.sales_order_id)
UNION ALL
SELECT 'order net (items vs header)',
       (SELECT SUM(net_line_EGP) FROM bi.fact_sales),
       (SELECT SUM(net_before_tax_EGP) FROM bi.fact_orders)
UNION ALL
SELECT 'refunds',
       (SELECT SUM(refund_amount_EGP) FROM bi.fact_returns),
       (SELECT SUM(r.refund_amount_EGP) FROM dbo.sales_returns r
         JOIN bi.v_valid_orders o ON o.sales_order_id = r.sales_order_id)
UNION ALL
SELECT 'transport cost (allocated vs header)',
       (SELECT SUM(transport_cost_alloc_EGP) FROM bi.fact_transfers),
       (SELECT SUM(t.transport_cost_EGP) FROM dbo.inventory_transfers t
         WHERE EXISTS (SELECT 1 FROM dbo.inventory_transfer_items l WHERE l.transfer_id = t.transfer_id));

-- 4. DUPLICATE KEYS IN DIMENSIONS  (any row returned = relationship will fail)
SELECT 'dim_branch' AS dim, branch_key AS dup_key, COUNT(*) AS n FROM bi.dim_branch GROUP BY branch_key HAVING COUNT(*) > 1
UNION ALL SELECT 'dim_customer', customer_key, COUNT(*) FROM bi.dim_customer GROUP BY customer_key HAVING COUNT(*) > 1
UNION ALL SELECT 'dim_product', sku_key, COUNT(*) FROM bi.dim_product GROUP BY sku_key HAVING COUNT(*) > 1
UNION ALL SELECT 'dim_category', category_key, COUNT(*) FROM bi.dim_category GROUP BY category_key HAVING COUNT(*) > 1
UNION ALL SELECT 'dim_channel', channel_key, COUNT(*) FROM bi.dim_channel GROUP BY channel_key HAVING COUNT(*) > 1
UNION ALL SELECT 'dim_payment_method', payment_method_key, COUNT(*) FROM bi.dim_payment_method GROUP BY payment_method_key HAVING COUNT(*) > 1
UNION ALL SELECT 'dim_carrier', carrier_key, COUNT(*) FROM bi.dim_carrier GROUP BY carrier_key HAVING COUNT(*) > 1
UNION ALL SELECT 'dim_marketing_channel', marketing_channel_key, COUNT(*) FROM bi.dim_marketing_channel GROUP BY marketing_channel_key HAVING COUNT(*) > 1
UNION ALL SELECT 'dim_location', location_key, COUNT(*) FROM bi.dim_location GROUP BY location_key HAVING COUNT(*) > 1
UNION ALL SELECT 'dim_supplier', supplier_key, COUNT(*) FROM bi.dim_supplier GROUP BY supplier_key HAVING COUNT(*) > 1
UNION ALL SELECT 'dim_import_partner', import_partner_key, COUNT(*) FROM bi.dim_import_partner GROUP BY import_partner_key HAVING COUNT(*) > 1
UNION ALL SELECT 'dim_employee', employee_key, COUNT(*) FROM bi.dim_employee GROUP BY employee_key HAVING COUNT(*) > 1
UNION ALL SELECT 'dim_governorate', governorate_key, COUNT(*) FROM bi.dim_governorate GROUP BY governorate_key HAVING COUNT(*) > 1
UNION ALL SELECT 'dim_date', CAST(date_key AS NVARCHAR(20)), COUNT(*) FROM bi.dim_date GROUP BY date_key HAVING COUNT(*) > 1;

-- 5. DUPLICATE GRAIN IN FACTS  (any row returned = double counting risk)
SELECT 'fact_sales'     AS fact, sales_line_id AS dup_key, COUNT(*) AS n FROM bi.fact_sales GROUP BY sales_line_id HAVING COUNT(*) > 1
UNION ALL SELECT 'fact_orders',    sales_order_id, COUNT(*) FROM bi.fact_orders    GROUP BY sales_order_id HAVING COUNT(*) > 1
UNION ALL SELECT 'fact_returns',   return_id,      COUNT(*) FROM bi.fact_returns   GROUP BY return_id      HAVING COUNT(*) > 1
UNION ALL SELECT 'fact_payments',  payment_id,     COUNT(*) FROM bi.fact_payments  GROUP BY payment_id     HAVING COUNT(*) > 1
UNION ALL SELECT 'fact_delivery',  shipment_id,    COUNT(*) FROM bi.fact_delivery  GROUP BY shipment_id    HAVING COUNT(*) > 1
UNION ALL SELECT 'fact_purchases', po_line_id,     COUNT(*) FROM bi.fact_purchases GROUP BY po_line_id     HAVING COUNT(*) > 1
UNION ALL SELECT 'fact_payroll',   payroll_id,     COUNT(*) FROM bi.fact_payroll   GROUP BY payroll_id     HAVING COUNT(*) > 1
UNION ALL SELECT 'fact_expenses',  expense_id,     COUNT(*) FROM bi.fact_expenses  GROUP BY expense_id     HAVING COUNT(*) > 1;

-- 6. ORPHAN KEYS  (fact rows with no matching dimension row = blank rows in visuals)
SELECT 'fact_sales.branch_key'   AS orphan_check, COUNT(*) AS bad_rows FROM bi.fact_sales f WHERE f.branch_key   IS NOT NULL AND NOT EXISTS (SELECT 1 FROM bi.dim_branch d   WHERE d.branch_key   = f.branch_key)
UNION ALL SELECT 'fact_sales.customer_key',  COUNT(*) FROM bi.fact_sales f WHERE f.customer_key IS NOT NULL AND NOT EXISTS (SELECT 1 FROM bi.dim_customer d WHERE d.customer_key = f.customer_key)
UNION ALL SELECT 'fact_sales.customer_key IS NULL (guest orders)', COUNT(*) FROM bi.fact_sales WHERE customer_key IS NULL
UNION ALL SELECT 'fact_sales.sku_key',       COUNT(*) FROM bi.fact_sales f WHERE NOT EXISTS (SELECT 1 FROM bi.dim_product d WHERE d.sku_key = f.sku_key)
UNION ALL SELECT 'fact_sales.category_key',  COUNT(*) FROM bi.fact_sales f WHERE f.category_key IS NULL
UNION ALL SELECT 'fact_sales.channel_key',   COUNT(*) FROM bi.fact_sales f WHERE f.channel_key IS NOT NULL AND NOT EXISTS (SELECT 1 FROM bi.dim_channel d WHERE d.channel_key = f.channel_key)
UNION ALL SELECT 'fact_sales.payment_method_key', COUNT(*) FROM bi.fact_sales f WHERE f.payment_method_key IS NOT NULL AND NOT EXISTS (SELECT 1 FROM bi.dim_payment_method d WHERE d.payment_method_key = f.payment_method_key)
UNION ALL SELECT 'fact_sales.governorate_key', COUNT(*) FROM bi.fact_sales f WHERE f.governorate_key IS NULL
UNION ALL SELECT 'fact_returns.sku_key',     COUNT(*) FROM bi.fact_returns f WHERE NOT EXISTS (SELECT 1 FROM bi.dim_product d WHERE d.sku_key = f.sku_key)
UNION ALL SELECT 'fact_delivery.carrier_key', COUNT(*) FROM bi.fact_delivery f WHERE f.carrier_key IS NOT NULL AND NOT EXISTS (SELECT 1 FROM bi.dim_carrier d WHERE d.carrier_key = f.carrier_key)
UNION ALL SELECT 'fact_delivery.governorate_key', COUNT(*) FROM bi.fact_delivery f WHERE f.governorate_key IS NULL
UNION ALL SELECT 'fact_marketing.channel',   COUNT(*) FROM bi.fact_marketing f WHERE f.marketing_channel_key IS NOT NULL AND NOT EXISTS (SELECT 1 FROM bi.dim_marketing_channel d WHERE d.marketing_channel_key = f.marketing_channel_key)
UNION ALL SELECT 'fact_inventory.location',  COUNT(*) FROM bi.fact_inventory f WHERE NOT EXISTS (SELECT 1 FROM bi.dim_location d WHERE d.location_key = f.location_key)
UNION ALL SELECT 'fact_inventory.category (stock category names differ from catalog)', COUNT(*) FROM bi.fact_inventory f WHERE NOT EXISTS (SELECT 1 FROM bi.dim_category d WHERE d.category_key = f.category_key)
UNION ALL SELECT 'fact_transfers.source_location', COUNT(*) FROM bi.fact_transfers f WHERE NOT EXISTS (SELECT 1 FROM bi.dim_location d WHERE d.location_key = f.source_location_key)
UNION ALL SELECT 'fact_transfers.branch_key', COUNT(*) FROM bi.fact_transfers f WHERE NOT EXISTS (SELECT 1 FROM bi.dim_branch d WHERE d.branch_key = f.branch_key)
UNION ALL SELECT 'fact_purchases.supplier',  COUNT(*) FROM bi.fact_purchases f WHERE NOT EXISTS (SELECT 1 FROM bi.dim_supplier d WHERE d.supplier_key = f.supplier_key)
UNION ALL SELECT 'fact_purchases.receiving_location', COUNT(*) FROM bi.fact_purchases f WHERE NOT EXISTS (SELECT 1 FROM bi.dim_location d WHERE d.location_key = f.receiving_location_key)
UNION ALL SELECT 'fact_imports.partner',     COUNT(*) FROM bi.fact_imports f WHERE NOT EXISTS (SELECT 1 FROM bi.dim_import_partner d WHERE d.import_partner_key = f.import_partner_key)
UNION ALL SELECT 'fact_imports.destination_location', COUNT(*) FROM bi.fact_imports f WHERE NOT EXISTS (SELECT 1 FROM bi.dim_location d WHERE d.location_key = f.destination_location_key)
UNION ALL SELECT 'fact_payroll.employee',    COUNT(*) FROM bi.fact_payroll f WHERE NOT EXISTS (SELECT 1 FROM bi.dim_employee d WHERE d.employee_key = f.employee_key)
UNION ALL SELECT 'fact_expenses.payment_method', COUNT(*) FROM bi.fact_expenses f WHERE f.payment_method_key IS NOT NULL AND NOT EXISTS (SELECT 1 FROM bi.dim_payment_method d WHERE d.payment_method_key = f.payment_method_key);

-- 7. DATE KEYS OUTSIDE dim_date  (NULL or out-of-range dates)
SELECT 'fact_sales.order_date_key' AS date_check, COUNT(*) AS bad_rows FROM bi.fact_sales f WHERE NOT EXISTS (SELECT 1 FROM bi.dim_date d WHERE d.date_key = f.order_date_key)
UNION ALL SELECT 'fact_returns.return_date_key',   COUNT(*) FROM bi.fact_returns f   WHERE f.return_date_key   IS NOT NULL AND NOT EXISTS (SELECT 1 FROM bi.dim_date d WHERE d.date_key = f.return_date_key)
UNION ALL SELECT 'fact_delivery.ship_date_key',    COUNT(*) FROM bi.fact_delivery f  WHERE f.ship_date_key     IS NOT NULL AND NOT EXISTS (SELECT 1 FROM bi.dim_date d WHERE d.date_key = f.ship_date_key)
UNION ALL SELECT 'fact_marketing.start_date_key',  COUNT(*) FROM bi.fact_marketing f WHERE f.start_date_key    IS NOT NULL AND NOT EXISTS (SELECT 1 FROM bi.dim_date d WHERE d.date_key = f.start_date_key)
UNION ALL SELECT 'fact_inventory.snapshot_date_key', COUNT(*) FROM bi.fact_inventory f WHERE NOT EXISTS (SELECT 1 FROM bi.dim_date d WHERE d.date_key = f.snapshot_date_key)
UNION ALL SELECT 'fact_transfers.transfer_date_key', COUNT(*) FROM bi.fact_transfers f WHERE NOT EXISTS (SELECT 1 FROM bi.dim_date d WHERE d.date_key = f.transfer_date_key)
UNION ALL SELECT 'fact_purchases.po_date_key',     COUNT(*) FROM bi.fact_purchases f WHERE NOT EXISTS (SELECT 1 FROM bi.dim_date d WHERE d.date_key = f.po_date_key)
UNION ALL SELECT 'fact_imports.shipment_date_key', COUNT(*) FROM bi.fact_imports f   WHERE NOT EXISTS (SELECT 1 FROM bi.dim_date d WHERE d.date_key = f.shipment_date_key)
UNION ALL SELECT 'fact_payroll.pay_month_key',     COUNT(*) FROM bi.fact_payroll f   WHERE NOT EXISTS (SELECT 1 FROM bi.dim_date d WHERE d.date_key = f.pay_month_key)
UNION ALL SELECT 'fact_expenses.expense_date_key', COUNT(*) FROM bi.fact_expenses f  WHERE NOT EXISTS (SELECT 1 FROM bi.dim_date d WHERE d.date_key = f.expense_date_key);

-- 8. GOVERNORATE SPELLINGS NOT MAPPED TO ENGLISH  (add them to bi.ref_governorate_map)
SELECT raw_ar, governorate_key FROM bi.v_gov_lookup WHERE is_unmapped = 1;

-- 9. BUSINESS-LOGIC SANITY  (informational counts)
SELECT 'returns before the order date'        AS issue, COUNT(*) AS n FROM bi.fact_returns  WHERE days_to_return < 0
UNION ALL SELECT 'delivery before ship date',           COUNT(*) FROM bi.fact_delivery WHERE delivery_days < 0
UNION ALL SELECT 'orders before branch opening',        COUNT(*) FROM bi.fact_orders   WHERE months_since_branch_open < 0
UNION ALL SELECT 'first order before join date',        COUNT(*) FROM bi.dim_customer  WHERE first_order_date < joined_date
UNION ALL SELECT 'delivery before PO date',             COUNT(*) FROM bi.fact_purchases WHERE lead_time_days < 0
UNION ALL SELECT 'return qty > sold qty',               COUNT(*) FROM bi.fact_returns r JOIN dbo.sales_order_items i ON i.sales_line_id = r.sales_line_id WHERE r.return_quantity > i.quantity
UNION ALL SELECT 'refund > line net sales',             COUNT(*) FROM bi.fact_returns r JOIN dbo.sales_order_items i ON i.sales_line_id = r.sales_line_id WHERE r.refund_amount_EGP > i.net_line_EGP
UNION ALL SELECT 'item header mismatch (date/branch)',  COUNT(*) FROM dbo.sales_order_items i JOIN bi.v_valid_orders o ON o.sales_order_id = i.sales_order_id WHERE TRY_CAST(i.order_date AS date) <> o.order_date OR i.branch_id <> o.branch_id
UNION ALL SELECT 'branch ids shared with warehouse ids', COUNT(*) FROM dbo.branches b JOIN dbo.warehouses w ON CAST(w.warehouse_id AS NVARCHAR(100)) = CAST(b.branch_id AS NVARCHAR(100));

-- 10. TEXT KEYS WITH HIDDEN SPACES  (Power BI matches text exactly)
SELECT 'branches.branch_id' AS col, COUNT(*) AS n FROM dbo.branches WHERE branch_id <> LTRIM(RTRIM(branch_id))
UNION ALL SELECT 'customers.customer_id',     COUNT(*) FROM dbo.customers      WHERE customer_id <> LTRIM(RTRIM(customer_id))
UNION ALL SELECT 'sku_variants.sku_id',       COUNT(*) FROM dbo.sku_variants   WHERE sku_id <> LTRIM(RTRIM(sku_id))
UNION ALL SELECT 'sales_orders.customer_id',  COUNT(*) FROM dbo.sales_orders   WHERE customer_id <> LTRIM(RTRIM(customer_id))
UNION ALL SELECT 'sales_order_items.sku_id',  COUNT(*) FROM dbo.sales_order_items WHERE sku_id <> LTRIM(RTRIM(sku_id));

-- 11. SOURCE COLUMN TYPES  (dates should be date/datetime, amounts numeric; text here = fix at load time)
SELECT TABLE_NAME, COLUMN_NAME, DATA_TYPE
FROM INFORMATION_SCHEMA.COLUMNS
WHERE TABLE_SCHEMA = 'dbo'
  AND (COLUMN_NAME LIKE '%date%' OR COLUMN_NAME LIKE '%month%' OR COLUMN_NAME LIKE '%EGP%' OR COLUMN_NAME LIKE '%USD%')
  AND DATA_TYPE IN ('varchar', 'nvarchar', 'char', 'nchar')
ORDER BY TABLE_NAME, COLUMN_NAME;