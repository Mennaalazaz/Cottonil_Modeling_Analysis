/* =====================================================================
   STAR SCHEMA FOR POWER BI  
   ---------------------------------------------------------------------
   INPUT : the 23 raw CSV tables loaded unchanged into schema [dbo]
           (dbo.sales_orders, dbo.customers, ...).
   OUTPUT: schema [bi] with
              bi.dim_*   -> 15 dimensions
              bi.fact_*  -> 12 fact tables
           (bi.v_* , bi.ref_* and bi.fn_* are helpers:  NOT loaded in Power BI)
   ===================================================================== */

USE Cottonil;

IF NOT EXISTS (SELECT 1 FROM sys.schemas WHERE name = 'bi') EXEC('CREATE SCHEMA bi');
GO

/* ---------------------------------------------------------------------
   0. REFERENCE TABLES  (small tables you can edit)
   --------------------------------------------------------------------- */

-- 0.1 Order statuses that are NOT real sales. Run 02_qa_checks.sql section 1
--     to see your real status values, then edit this list.
IF OBJECT_ID('bi.ref_invalid_status') IS NULL
    CREATE TABLE bi.ref_invalid_status (status NVARCHAR(100) NOT NULL PRIMARY KEY);
GO
INSERT INTO bi.ref_invalid_status (status)
SELECT v.status
FROM (VALUES (N'Cancelled'), (N'Canceled'), (N'Failed')) v(status)
WHERE NOT EXISTS (SELECT 1 FROM bi.ref_invalid_status r WHERE r.status = v.status);
GO

-- 0.2 Arabic -> English governorate map (27 governorates) for the Power BI map
IF OBJECT_ID('bi.ref_governorate_map') IS NULL
    CREATE TABLE bi.ref_governorate_map (
        governorate_en NVARCHAR(100) NOT NULL PRIMARY KEY,
        governorate_ar NVARCHAR(100) NOT NULL,
        region         NVARCHAR(100) NOT NULL
    );
GO
IF NOT EXISTS (SELECT 1 FROM bi.ref_governorate_map)
INSERT INTO bi.ref_governorate_map (governorate_en, governorate_ar, region) VALUES
 (N'Cairo',           N'القاهرة',       N'Greater Cairo'),
 (N'Giza',            N'الجيزة',        N'Greater Cairo'),
 (N'Qalyubia',        N'القليوبية',     N'Greater Cairo'),
 (N'Alexandria',      N'الإسكندرية',    N'Alexandria'),
 (N'Sharqia',         N'الشرقية',       N'Delta'),
 (N'Dakahlia',        N'الدقهلية',      N'Delta'),
 (N'Beheira',         N'البحيرة',       N'Delta'),
 (N'Monufia',         N'المنوفية',      N'Delta'),
 (N'Gharbia',         N'الغربية',       N'Delta'),
 (N'Kafr El Sheikh',  N'كفر الشيخ',     N'Delta'),
 (N'Damietta',        N'دمياط',         N'Delta'),
 (N'Port Said',       N'بورسعيد',       N'Canal & Sinai'),
 (N'Ismailia',        N'الإسماعيلية',   N'Canal & Sinai'),
 (N'Suez',            N'السويس',        N'Canal & Sinai'),
 (N'North Sinai',     N'شمال سيناء',    N'Canal & Sinai'),
 (N'South Sinai',     N'جنوب سيناء',    N'Canal & Sinai'),
 (N'Faiyum',          N'الفيوم',        N'Upper Egypt'),
 (N'Beni Suef',       N'بني سويف',      N'Upper Egypt'),
 (N'Minya',           N'المنيا',        N'Upper Egypt'),
 (N'Asyut',           N'أسيوط',         N'Upper Egypt'),
 (N'Sohag',           N'سوهاج',         N'Upper Egypt'),
 (N'Qena',            N'قنا',           N'Upper Egypt'),
 (N'Luxor',           N'الأقصر',        N'Upper Egypt'),
 (N'Aswan',           N'أسوان',         N'Upper Egypt'),
 (N'Red Sea',         N'البحر الأحمر',  N'Red Sea & Western Desert'),
 (N'New Valley',      N'الوادي الجديد', N'Red Sea & Western Desert'),
 (N'Matrouh',         N'مطروح',         N'Red Sea & Western Desert');
GO

-- 0.3 Arabic spelling normaliser (hamza / taa marbuta / alef maqsura variants)
CREATE OR ALTER FUNCTION bi.fn_norm_ar (@s NVARCHAR(400))
RETURNS NVARCHAR(400)
AS
BEGIN
    RETURN LTRIM(RTRIM(
        REPLACE(REPLACE(REPLACE(REPLACE(REPLACE(@s, N'أ', N'ا'), N'إ', N'ا'), N'آ', N'ا'), N'ة', N'ه'), N'ى', N'ي')
    ));
END;
GO

/* ---------------------------------------------------------------------
   1. HELPER VIEWS  (bi.v_*  - not loaded into Power BI)
   --------------------------------------------------------------------- */

-- 1.1 Real sales orders only
CREATE OR ALTER VIEW bi.v_valid_orders AS
SELECT
    o.sales_order_id,
    TRY_CAST(o.order_date AS date)      AS order_date,
    o.branch_id,
    o.customer_id,
    LTRIM(RTRIM(o.sales_channel))       AS sales_channel,
    LTRIM(RTRIM(o.payment_method))      AS payment_method,
    o.items_count,
    o.gross_EGP,
    o.discount_EGP,
    o.net_before_tax_EGP,
    o.tax_EGP,
    o.paid_total_EGP,
    o.status
FROM dbo.sales_orders o
WHERE NOT EXISTS (SELECT 1 FROM bi.ref_invalid_status r WHERE r.status = o.status);
GO

SELECT * FROM bi.v_valid_orders;

-- 1.2 Customer lifetime facts used by dim_customer
CREATE OR ALTER VIEW bi.v_customer_agg AS
SELECT
    customer_id,
    MIN(order_date)            AS first_order_date,
    MAX(order_date)            AS last_order_date,
    COUNT(*)                   AS lifetime_orders,
    SUM(net_before_tax_EGP)    AS lifetime_net_sales_EGP
FROM bi.v_valid_orders
WHERE customer_id IS NOT NULL
GROUP BY customer_id;
GO

SELECT * FROM bi.v_customer_agg

-- 1.3 Every governorate spelling found in the data
CREATE OR ALTER VIEW bi.v_gov_raw AS
SELECT DISTINCT LTRIM(RTRIM(x.g)) AS raw_ar
FROM (
    SELECT CAST(governorate_ar AS NVARCHAR(200))        AS g FROM dbo.branches
    UNION ALL SELECT CAST(governorate_ar AS NVARCHAR(200)) FROM dbo.customers
    UNION ALL SELECT CAST(governorate_ar AS NVARCHAR(200)) FROM dbo.warehouses
    UNION ALL SELECT CAST(governorate_ar AS NVARCHAR(200)) FROM dbo.factories
    UNION ALL SELECT CAST(governorate_ar AS NVARCHAR(200)) FROM dbo.marketing_campaigns
    UNION ALL SELECT CAST(ship_to_governorate AS NVARCHAR(200)) FROM dbo.delivery_shipments
) x
WHERE x.g IS NOT NULL AND LTRIM(RTRIM(x.g)) <> N'';
GO

SELECT * FROM bi.v_gov_raw

-- 1.4 Raw spelling -> one canonical governorate key
CREATE OR ALTER VIEW bi.v_gov_lookup AS
SELECT
    r.raw_ar,
    COALESCE(m.governorate_en, r.raw_ar)  AS governorate_key,
    COALESCE(m.governorate_ar, r.raw_ar)  AS governorate_ar,
    COALESCE(m.governorate_en, r.raw_ar)  AS governorate_en,
    COALESCE(m.region, N'Unmapped')       AS region,
    CASE WHEN m.governorate_en IS NULL THEN 1 ELSE 0 END AS is_unmapped
FROM bi.v_gov_raw r
LEFT JOIN bi.ref_governorate_map m
       ON bi.fn_norm_ar(m.governorate_ar) = bi.fn_norm_ar(r.raw_ar);
GO

SELECT * FROM bi.v_gov_lookup

/* ---------------------------------------------------------------------
   2. DIMENSIONS
   --------------------------------------------------------------------- */

-- 2.1 dim_date : one row per day, covers every date column in the data
--     Power BI: Mark as date table on [date_key]
CREATE OR ALTER VIEW bi.dim_date AS
WITH bounds AS (
    SELECT DATEFROMPARTS(YEAR(MIN(d)), 1, 1)  AS d_start,
           DATEFROMPARTS(YEAR(MAX(d)), 12, 31) AS d_end
    FROM (
                  SELECT TRY_CAST(order_date    AS date) AS d FROM dbo.sales_orders
        UNION ALL SELECT TRY_CAST(return_date   AS date)      FROM dbo.sales_returns
        UNION ALL SELECT TRY_CAST(payment_date  AS date)      FROM dbo.sales_payments
        UNION ALL SELECT TRY_CAST(ship_date     AS date)      FROM dbo.delivery_shipments
        UNION ALL SELECT TRY_CAST(delivery_date AS date)      FROM dbo.delivery_shipments
        UNION ALL SELECT TRY_CAST(start_date    AS date)      FROM dbo.marketing_campaigns
        UNION ALL SELECT TRY_CAST(end_date      AS date)      FROM dbo.marketing_campaigns
        UNION ALL SELECT TRY_CAST(expense_date  AS date)      FROM dbo.operating_expenses
        UNION ALL SELECT TRY_CAST(po_date       AS date)      FROM dbo.purchase_orders
        UNION ALL SELECT TRY_CAST(delivery_date AS date)      FROM dbo.purchase_order_items
        UNION ALL SELECT TRY_CAST(shipment_date AS date)      FROM dbo.import_shipments
        UNION ALL SELECT TRY_CAST(transfer_date AS date)      FROM dbo.inventory_transfers
    ) x
    WHERE d BETWEEN '2000-01-01' AND '2040-12-31'
),
nums AS (
    SELECT TOP (DATEDIFF(DAY, (SELECT d_start FROM bounds), (SELECT d_end FROM bounds)) + 1)
           ROW_NUMBER() OVER (ORDER BY (SELECT NULL)) - 1 AS n
    FROM sys.all_objects a CROSS JOIN sys.all_objects b
)
SELECT
    d.date_key,
    x.yr                                        AS [year],
    (x.mo - 1) / 3 + 1                          AS quarter_no,
    N'Q' + CAST((x.mo - 1) / 3 + 1 AS NVARCHAR(1)) AS quarter_label,
    x.mo                                        AS month_no,
    CHOOSE(x.mo, N'Jan', N'Feb', N'Mar', N'Apr', N'May', N'Jun',
                 N'Jul', N'Aug', N'Sep', N'Oct', N'Nov', N'Dec') AS month_name,
    CONVERT(CHAR(7), d.date_key, 126)           AS year_month,          -- 2025-03
    x.yr * 100 + x.mo                           AS year_month_no,       -- sort key
    DATEFROMPARTS(x.yr, x.mo, 1)                AS month_start,
    EOMONTH(d.date_key)                         AS month_end,
    DAY(d.date_key)                             AS day_of_month,
    x.wd                                        AS weekday_no,          -- 1 = Monday
    CHOOSE(x.wd, N'Mon', N'Tue', N'Wed', N'Thu', N'Fri', N'Sat', N'Sun') AS weekday_name,
    CASE WHEN x.wd IN (5, 6) THEN 1 ELSE 0 END  AS is_weekend_egypt     -- Fri + Sat
FROM (SELECT DATEADD(DAY, n, (SELECT d_start FROM bounds)) AS date_key FROM nums) d
CROSS APPLY (SELECT YEAR(d.date_key) AS yr,
                    MONTH(d.date_key) AS mo,
                    DATEDIFF(DAY, '19000101', d.date_key) % 7 + 1 AS wd) x;
GO

SELECT * FROM bi.dim_date

-- 2.2 dim_governorate : conformed map dimension
CREATE OR ALTER VIEW bi.dim_governorate AS
SELECT
    governorate_key,
    MIN(governorate_ar)  AS governorate_ar,
    MIN(governorate_en)  AS governorate_en,
    MIN(region)          AS region,
    MAX(is_unmapped)     AS is_unmapped
FROM bi.v_gov_lookup
GROUP BY governorate_key;
GO

SELECT * FROM bi.dim_governorate

-- 2.3 dim_branch
CREATE OR ALTER VIEW bi.dim_branch AS
SELECT
    b.branch_id                                   AS branch_key,
    b.branch_name_ar,
    g.governorate_ar,
    g.governorate_en,
    b.city_ar,
    b.retail_location_type,
    TRY_CAST(b.opening_date AS date)              AS opening_date,
    DATEDIFF(MONTH, TRY_CAST(b.opening_date AS date), a.asof) AS months_open,
    CASE WHEN DATEDIFF(MONTH, TRY_CAST(b.opening_date AS date), a.asof) < 12 THEN N'New (<1 yr)'
         WHEN DATEDIFF(MONTH, TRY_CAST(b.opening_date AS date), a.asof) < 36 THEN N'Growing (1-3 yrs)'
         ELSE N'Mature (3+ yrs)' END              AS branch_age_group,
    CASE WHEN DATEDIFF(MONTH, TRY_CAST(b.opening_date AS date), a.asof) < 12 THEN 1
         WHEN DATEDIFF(MONTH, TRY_CAST(b.opening_date AS date), a.asof) < 36 THEN 2
         ELSE 3 END                               AS branch_age_order,
    g.governorate_key                             -- used by facts, hidden in Power BI
FROM dbo.branches b
CROSS JOIN (SELECT MAX(order_date) AS asof FROM bi.v_valid_orders) a
LEFT JOIN bi.v_gov_lookup g ON g.raw_ar = LTRIM(RTRIM(b.governorate_ar));
GO

SELECT * FROM bi.dim_branch

-- 2.4 dim_customer  
CREATE OR ALTER VIEW bi.dim_customer AS
WITH base AS (
    SELECT c.customer_id, c.customer_segment, c.governorate_ar,
           TRY_CAST(c.joined_date AS date) AS joined_date,
           c.age_band,
           a.first_order_date, a.last_order_date, a.lifetime_orders, a.lifetime_net_sales_EGP
    FROM dbo.customers c
    LEFT JOIN bi.v_customer_agg a ON a.customer_id = c.customer_id
),
rfm AS (
    SELECT customer_id,
           NTILE(5) OVER (ORDER BY last_order_date)          AS r_score,
           CASE WHEN lifetime_orders <= 10 THEN 1
                WHEN lifetime_orders <= 15 THEN 2
                WHEN lifetime_orders <= 20 THEN 3
                WHEN lifetime_orders <= 25 THEN 4 ELSE 5 END   AS f_score,      
           NTILE(5) OVER (ORDER BY lifetime_net_sales_EGP)   AS m_score
    FROM base
    WHERE lifetime_orders IS NOT NULL
)
SELECT
    b.customer_id                                     AS customer_key,
    b.customer_segment,
    b.governorate_ar                                  AS customer_governorate_ar,
    b.joined_date,
    b.age_band,
    TRY_CAST(LEFT(b.age_band, 2) AS INT)              AS age_band_order,
    b.first_order_date,
    DATEFROMPARTS(YEAR(b.first_order_date), MONTH(b.first_order_date), 1) AS cohort_month,
    b.last_order_date,
    b.lifetime_orders,
    b.lifetime_net_sales_EGP,
    r.r_score, r.f_score, r.m_score,
    -- DERIVED spend band (not a company loyalty programme): top-to-bottom 20% of customers by lifetime spend
    CASE r.m_score WHEN 5 THEN N'1 Top 20% spenders' WHEN 4 THEN N'2 Next 20%'
                   WHEN 3 THEN N'3 Middle 20%'       WHEN 2 THEN N'4 Lower 20%'
                   WHEN 1 THEN N'5 Bottom 20%'       ELSE N'6 No Purchase' END AS spend_band,
    CASE WHEN r.customer_id IS NULL                  THEN N'8 No Purchase'
         WHEN r.r_score >= 4 AND r.f_score >= 4      THEN N'1 Champions'
         WHEN r.r_score >= 3 AND r.f_score >= 3      THEN N'2 Loyal'
         WHEN r.r_score >= 4 AND r.f_score <= 2      THEN N'3 New / Promising'
         WHEN r.r_score = 3  AND r.f_score <= 2      THEN N'4 Needs Attention'
         WHEN r.r_score <= 2 AND r.f_score >= 4      THEN N'5 At Risk (was loyal)'
         WHEN r.r_score <= 2 AND r.f_score >= 2      THEN N'6 Hibernating'
         ELSE                                             N'7 Lost' END AS rfm_segment
FROM base b
LEFT JOIN rfm r ON r.customer_id = b.customer_id;
GO

SELECT * FROM bi.dim_customer

-- 2.5 dim_product : one row per SKU (product + size + colour)
CREATE OR ALTER VIEW bi.dim_product AS
SELECT
    s.sku_id                                         AS sku_key,
    s.product_id,
    p.product_name_ar,
    LTRIM(RTRIM(p.category_en))                      AS category_en,
    p.audience,
    s.size,
    CASE UPPER(LTRIM(RTRIM(s.size)))
         WHEN N'XS' THEN 1 WHEN N'S' THEN 2 WHEN N'M' THEN 3 WHEN N'L' THEN 4
         WHEN N'XL' THEN 5 WHEN N'XXL' THEN 6 WHEN N'3XL' THEN 7
         ELSE 50 + ISNULL(TRY_CAST(s.size AS INT), 49) END AS size_order,       -- numeric (kids) sizes sort after letters
    s.color_ar,
    p.listed_price_EGP,
    s.price_multiplier,
    p.listed_price_EGP * s.price_multiplier          AS sku_list_price_EGP
FROM dbo.sku_variants s
LEFT JOIN dbo.products_catalog p ON p.product_id = s.product_id;
GO

SELECT * FROM bi.dim_product

-- 2.6 dim_category : conformed category (sales, returns, stock, purchases, transfers)
CREATE OR ALTER VIEW bi.dim_category AS
SELECT DISTINCT category_en AS category_key, category_en
FROM bi.dim_product
WHERE category_en IS NOT NULL;
GO

SELECT * FROM bi.dim_category

-- 2.7 dim_channel : sales channel
CREATE OR ALTER VIEW bi.dim_channel AS
SELECT DISTINCT sales_channel AS channel_key, sales_channel AS channel_name
FROM bi.v_valid_orders
WHERE sales_channel IS NOT NULL;
GO

SELECT * FROM bi.dim_channel

-- 2.8 dim_payment_method : conformed (sales, payments, expenses)
CREATE OR ALTER VIEW bi.dim_payment_method AS
SELECT DISTINCT pm AS payment_method_key, pm AS payment_method
FROM (
              SELECT LTRIM(RTRIM(payment_method)) AS pm FROM dbo.sales_orders
    UNION ALL SELECT LTRIM(RTRIM(payment_method))       FROM dbo.sales_payments
    UNION ALL SELECT LTRIM(RTRIM(payment_method))       FROM dbo.operating_expenses
) x
WHERE pm IS NOT NULL AND pm <> N'';
GO

SELECT * FROM bi.dim_payment_method

-- 2.9 dim_carrier
CREATE OR ALTER VIEW bi.dim_carrier AS
SELECT DISTINCT LTRIM(RTRIM(carrier)) AS carrier_key, LTRIM(RTRIM(carrier)) AS carrier_name
FROM dbo.delivery_shipments
WHERE carrier IS NOT NULL;
GO

SELECT * FROM bi.dim_carrier


-- 2.10 dim_marketing_channel (Facebook, Google, ...  - different from sales channel)
CREATE OR ALTER VIEW bi.dim_marketing_channel AS
SELECT DISTINCT LTRIM(RTRIM(channel)) AS marketing_channel_key, LTRIM(RTRIM(channel)) AS marketing_channel
FROM dbo.marketing_campaigns
WHERE channel IS NOT NULL;
GO

SELECT * FROM bi.dim_marketing_channel

-- 2.11 dim_location : warehouses + branches that hold stock / receive goods
CREATE OR ALTER VIEW bi.dim_location AS
WITH base AS (
    SELECT CAST(warehouse_id AS NVARCHAR(100))    AS location_key,
           N'Warehouse'                           AS location_type,
           CAST(warehouse_label AS NVARCHAR(200)) AS location_name,
           CAST(warehouse_kind AS NVARCHAR(100))  AS location_kind,
           CAST(governorate_ar AS NVARCHAR(200))  AS governorate_ar,
           CAST(capacity_units AS DECIMAL(18,2))  AS capacity_units
    FROM dbo.warehouses
    UNION ALL
    SELECT CAST(branch_id AS NVARCHAR(100)), N'Branch',
           CAST(branch_name_ar AS NVARCHAR(200)),
           CAST(retail_location_type AS NVARCHAR(100)),
           CAST(governorate_ar AS NVARCHAR(200)),
           CAST(NULL AS DECIMAL(18,2))
    FROM dbo.branches
),
extra AS (   -- stock locations that exist in monthly_stock but in neither master table
    SELECT DISTINCT CAST(s.stock_location_id AS NVARCHAR(100)) AS location_key,
           CAST(s.stock_location_type AS NVARCHAR(100))        AS location_type,
           CAST(s.stock_location_id AS NVARCHAR(200))          AS location_name,
           CAST(NULL AS NVARCHAR(100))                         AS location_kind,
           CAST(NULL AS NVARCHAR(200))                         AS governorate_ar,
           CAST(NULL AS DECIMAL(18,2))                         AS capacity_units
    FROM dbo.monthly_stock s
    WHERE NOT EXISTS (SELECT 1 FROM base b WHERE b.location_key = CAST(s.stock_location_id AS NVARCHAR(100)))
)
SELECT * FROM base
UNION ALL
SELECT * FROM extra;
GO

SELECT * FROM bi.dim_location

-- 2.12 dim_supplier
CREATE OR ALTER VIEW bi.dim_supplier AS
SELECT supplier_id AS supplier_key, supplier_name_ar, material_type, city_country,
       payment_terms_days AS default_payment_terms_days
FROM dbo.suppliers;
GO

SELECT * FROM bi.dim_supplier

-- 2.13 dim_import_partner
CREATE OR ALTER VIEW bi.dim_import_partner AS
SELECT import_partner_id AS import_partner_key, partner_name, country, goods_category, shipping_terms
FROM dbo.import_partners;
GO

SELECT * FROM bi.dim_import_partner

-- 2.14 dim_employee (no names / no salary per person in the dimension except base salary)
CREATE OR ALTER VIEW bi.dim_employee AS
SELECT
    e.employee_id                                   AS employee_key,
    e.position_en,
    TRY_CAST(e.hire_date AS date)                   AS hire_date,
    DATEDIFF(YEAR, TRY_CAST(e.hire_date AS date), a.asof) AS tenure_years,
    CASE WHEN DATEDIFF(YEAR, TRY_CAST(e.hire_date AS date), a.asof) < 1 THEN N'<1 yr'
         WHEN DATEDIFF(YEAR, TRY_CAST(e.hire_date AS date), a.asof) < 3 THEN N'1-3 yrs'
         WHEN DATEDIFF(YEAR, TRY_CAST(e.hire_date AS date), a.asof) < 5 THEN N'3-5 yrs'
         ELSE N'5+ yrs' END                         AS tenure_band,
    e.salary_base_EGP_2026
FROM dbo.employees e
CROSS JOIN (SELECT MAX(order_date) AS asof FROM bi.v_valid_orders) a;
GO

SELECT * FROM bi.dim_employee

-- 2.15 dim_factory 
CREATE OR ALTER VIEW bi.dim_factory AS
SELECT factory_id AS factory_key, factory_name_ar, governorate_ar, production_focus
FROM dbo.factories;
GO

select * from bi.dim_factory

/* ---------------------------------------------------------------------
   3. FACT TABLES
   --------------------------------------------------------------------- */

-- 3.1 fact_sales : GRAIN = one sales order line (valid orders only)
CREATE OR ALTER VIEW bi.fact_sales AS
SELECT
    i.sales_line_id,
    i.sales_order_id,                              -- degenerate key: DISTINCTCOUNT = orders
    o.order_date                                   AS order_date_key,
    o.branch_id                                    AS branch_key,
    o.customer_id                                  AS customer_key,
    i.sku_id                                       AS sku_key,
    p.category_en                                  AS category_key,
    o.sales_channel                                AS channel_key,
    o.payment_method                               AS payment_method_key,
    b.governorate_key                              AS governorate_key,     -- where it was sold
    i.quantity,
    i.gross_line_EGP,
    i.discount_line_EGP,
    i.net_line_EGP,
    i.quantity * i.unit_cost_EGP                   AS cogs_EGP,
    i.net_line_EGP - i.quantity * i.unit_cost_EGP  AS margin_EGP,
    DATEDIFF(MONTH, b.opening_date, o.order_date)          AS months_since_branch_open,
    DATEDIFF(MONTH, c.first_order_date, o.order_date)      AS months_since_first_order,
    CASE WHEN c.first_order_date IS NULL         THEN N'Unknown'
         WHEN o.order_date = c.first_order_date  THEN N'New'
         ELSE N'Returning' END                     AS customer_type
FROM dbo.sales_order_items i
JOIN bi.v_valid_orders o   ON o.sales_order_id = i.sales_order_id
LEFT JOIN bi.dim_branch b   ON b.branch_key = o.branch_id
LEFT JOIN bi.dim_customer c ON c.customer_key = o.customer_id
LEFT JOIN bi.dim_product p  ON p.sku_key = i.sku_id;
GO

SELECT * FROM bi.fact_sales

-- 3.2 fact_orders : GRAIN = one valid sales order (order-level money lives ONLY here)
CREATE OR ALTER VIEW bi.fact_orders AS
SELECT
    o.sales_order_id,
    o.order_date                                   AS order_date_key,
    o.branch_id                                    AS branch_key,
    o.customer_id                                  AS customer_key,
    o.sales_channel                                AS channel_key,
    o.payment_method                               AS payment_method_key,
    b.governorate_key                              AS governorate_key,
    o.items_count,
    o.gross_EGP,
    o.discount_EGP,
    o.net_before_tax_EGP,
    o.tax_EGP,
    o.paid_total_EGP,
    o.status                                       AS order_status,
    DATEDIFF(MONTH, b.opening_date, o.order_date)      AS months_since_branch_open,
    DATEDIFF(MONTH, c.first_order_date, o.order_date)  AS months_since_first_order,
    CASE WHEN c.first_order_date IS NULL         THEN N'Unknown'
         WHEN o.order_date = c.first_order_date  THEN N'New'
         ELSE N'Returning' END                     AS customer_type
FROM bi.v_valid_orders o
LEFT JOIN bi.dim_branch b   ON b.branch_key = o.branch_id
LEFT JOIN bi.dim_customer c ON c.customer_key = o.customer_id;
GO

SELECT * FROM bi.fact_orders

-- 3.3 fact_returns : GRAIN = one return line.
--     order_date_key = ACTIVE (return is attributed to the month of the sale -> clean return rate)
--     return_date_key = INACTIVE (cash-out timing via USERELATIONSHIP)
CREATE OR ALTER VIEW bi.fact_returns AS
SELECT
    r.return_id,
    r.sales_order_id,
    r.sales_line_id,
    o.order_date                                   AS order_date_key,
    TRY_CAST(r.return_date AS date)                AS return_date_key,
    o.branch_id                                    AS branch_key,
    o.customer_id                                  AS customer_key,
    r.sku_id                                       AS sku_key,
    p.category_en                                  AS category_key,
    o.sales_channel                                AS channel_key,
    r.return_quantity,
    r.refund_amount_EGP,
    r.return_quantity * i.unit_cost_EGP            AS return_cogs_EGP,
    DATEDIFF(DAY, o.order_date, TRY_CAST(r.return_date AS date)) AS days_to_return,
    r.reason                                       AS return_reason,
    r.refund_method
FROM dbo.sales_returns r
JOIN bi.v_valid_orders o        ON o.sales_order_id = r.sales_order_id
LEFT JOIN dbo.sales_order_items i ON i.sales_line_id = r.sales_line_id
LEFT JOIN bi.dim_product p       ON p.sku_key = r.sku_id;
GO

SELECT * FROM bi.fact_returns

-- 3.4 fact_payments : GRAIN = one payment record
CREATE OR ALTER VIEW bi.fact_payments AS
SELECT
    pay.payment_id,
    pay.sales_order_id,
    TRY_CAST(pay.payment_date AS date)             AS payment_date_key,
    o.branch_id                                    AS branch_key,
    LTRIM(RTRIM(pay.payment_method))               AS payment_method_key,
    pay.amount_EGP,
    pay.status                                     AS payment_status
FROM dbo.sales_payments pay
JOIN bi.v_valid_orders o ON o.sales_order_id = pay.sales_order_id;
GO

SELECT * FROM bi.fact_payments

-- 3.5 fact_delivery : GRAIN = one shipment.
--     ship_date_key = ACTIVE ; delivery_date_key = INACTIVE.
--     governorate_key = SHIP-TO governorate.
CREATE OR ALTER VIEW bi.fact_delivery AS
SELECT
    d.shipment_id,
    d.sales_order_id,
    TRY_CAST(d.ship_date AS date)                  AS ship_date_key,
    TRY_CAST(d.delivery_date AS date)              AS delivery_date_key,
    o.branch_id                                    AS branch_key,
    g.governorate_key                              AS governorate_key,
    LTRIM(RTRIM(d.carrier))                        AS carrier_key,
    d.shipping_fee_EGP,
    DATEDIFF(DAY, TRY_CAST(d.ship_date AS date), TRY_CAST(d.delivery_date AS date)) AS delivery_days,
    DATEDIFF(DAY, o.order_date, TRY_CAST(d.delivery_date AS date))                  AS order_to_delivery_days,
    CASE WHEN d.delivery_date IS NOT NULL THEN 1 ELSE 0 END AS is_delivered,
    d.fulfillment_status
FROM dbo.delivery_shipments d
JOIN bi.v_valid_orders o ON o.sales_order_id = d.sales_order_id
LEFT JOIN bi.v_gov_lookup g ON g.raw_ar = LTRIM(RTRIM(d.ship_to_governorate));
GO

SELECT * FROM bi.fact_delivery

-- 3.6 fact_marketing : GRAIN = one campaign.
--     start_date_key = ACTIVE ; end_date_key = INACTIVE.
CREATE OR ALTER VIEW bi.fact_marketing AS
SELECT
    m.campaign_id,
    TRY_CAST(m.start_date AS date)                 AS start_date_key,
    TRY_CAST(m.end_date AS date)                   AS end_date_key,
    LTRIM(RTRIM(m.channel))                        AS marketing_channel_key,
    g.governorate_key                              AS governorate_key,
    m.target_audience,
    m.budget_EGP,
    m.spend_EGP,
    m.impressions,
    m.clicks,
    m.orders_attributed,
    DATEDIFF(DAY, TRY_CAST(m.start_date AS date), TRY_CAST(m.end_date AS date)) + 1 AS duration_days
FROM dbo.marketing_campaigns m
LEFT JOIN bi.v_gov_lookup g ON g.raw_ar = LTRIM(RTRIM(m.governorate_ar));
GO

SELECT * FROM bi.fact_marketing

-- 3.7 fact_inventory : GRAIN = month-end x location x category (snapshot).
--     SEMI-ADDITIVE: never SUM across months. Use the last month in the period
--     (LASTDATE / CALCULATE(..., LASTDATE(dim_date[date_key]))) or AVERAGE.
CREATE OR ALTER VIEW bi.fact_inventory AS
SELECT
    EOMONTH(COALESCE(TRY_CAST(CONCAT(s.year_month, '-01') AS date),
                     TRY_CAST(s.year_month AS date)))   AS snapshot_date_key,
    CAST(s.stock_location_id AS NVARCHAR(100))          AS location_key,
    LTRIM(RTRIM(s.product_category))                    AS category_key,
    s.closing_units,
    s.closing_stock_value_EGP,
    s.stockout_risk_score
FROM dbo.monthly_stock s;
GO

SELECT * FROM bi.fact_inventory

-- 3.8 fact_transfers : GRAIN = one transfer line.
--     Header transport cost is ALLOCATED to lines by quantity (no double counting).
CREATE OR ALTER VIEW bi.fact_transfers AS
SELECT
    l.transfer_line_id,
    l.transfer_id,
    TRY_CAST(t.transfer_date AS date)               AS transfer_date_key,
    CAST(t.source_warehouse_id AS NVARCHAR(100))    AS source_location_key,
    t.destination_branch_id                         AS branch_key,
    l.sku_id                                        AS sku_key,
    p.category_en                                   AS category_key,
    l.quantity_units,
    t.transfer_status,
    t.transport_cost_EGP
      * CAST(l.quantity_units AS DECIMAL(18,6))
      / NULLIF(SUM(CAST(l.quantity_units AS DECIMAL(18,6))) OVER (PARTITION BY l.transfer_id), 0)
                                                    AS transport_cost_alloc_EGP
FROM dbo.inventory_transfer_items l
JOIN dbo.inventory_transfers t ON t.transfer_id = l.transfer_id
LEFT JOIN bi.dim_product p     ON p.sku_key = l.sku_id;
GO

SELECT * FROM bi.fact_transfers

-- 3.9 fact_purchases : GRAIN = one purchase order line.
--     po_date_key = ACTIVE ; delivery_date_key = INACTIVE.
--     (po_subtotal_EGP is NOT carried: it would repeat on every line.)
CREATE OR ALTER VIEW bi.fact_purchases AS
SELECT
    i.po_line_id,
    i.po_id,
    TRY_CAST(po.po_date AS date)                    AS po_date_key,
    TRY_CAST(i.delivery_date AS date)               AS delivery_date_key,
    po.supplier_id                                  AS supplier_key,
    CAST(po.receiving_warehouse_id AS NVARCHAR(100)) AS receiving_location_key,
    i.sku_id                                        AS sku_key,
    p.category_en                                   AS category_key,
    i.quantity,
    i.unit_cost_EGP,
    i.line_cost_EGP,
    DATEDIFF(DAY, TRY_CAST(po.po_date AS date), TRY_CAST(i.delivery_date AS date)) AS lead_time_days,
    po.po_status,
    po.currency,
    po.payment_terms_days,
    po.po_purpose
FROM dbo.purchase_order_items i
JOIN dbo.purchase_orders po ON po.po_id = i.po_id
LEFT JOIN bi.dim_product p  ON p.sku_key = i.sku_id;
GO

SELECT * FROM bi.fact_purchases

-- 3.10 fact_imports : GRAIN = one import shipment. All money in USD.
CREATE OR ALTER VIEW bi.fact_imports AS
SELECT
    s.import_shipment_id,
    TRY_CAST(s.shipment_date AS date)               AS shipment_date_key,
    s.import_partner_id                             AS import_partner_key,
    CAST(s.destination_warehouse_id AS NVARCHAR(100)) AS destination_location_key,
    s.port_name,
    s.container_type,
    s.commodity_class,
    s.customs_value_USD,
    s.freight_USD,
    s.duty_and_tax_USD,
    s.customs_value_USD + s.freight_USD + s.duty_and_tax_USD AS landed_cost_USD
FROM dbo.import_shipments s;
GO

SELECT * FROM bi.fact_imports

-- 3.11 fact_payroll : GRAIN = employee x pay month
CREATE OR ALTER VIEW bi.fact_payroll AS
SELECT
    p.payroll_id,
    DATEFROMPARTS(YEAR(m.d), MONTH(m.d), 1)         AS pay_month_key,
    p.employee_id                                   AS employee_key,
    e.branch_id                                     AS branch_key,       -- NULL = head office
    p.base_salary_EGP,
    p.overtime_EGP,
    p.bonus_EGP,
    p.deductions_EGP,
    p.net_paid_EGP,
    p.base_salary_EGP + p.overtime_EGP + p.bonus_EGP AS gross_cost_EGP    -- cost to the company
FROM dbo.payroll p
CROSS APPLY (SELECT COALESCE(TRY_CAST(CONCAT(p.pay_month, '-01') AS date),
                             TRY_CAST(p.pay_month AS date)) AS d) m
LEFT JOIN dbo.employees e ON e.employee_id = p.employee_id;
GO

SELECT * FROM bi.fact_payroll

-- 3.12 fact_expenses : GRAIN = one expense record.
--      branch_key is filled only when the cost centre is a branch; departments stay NULL.
CREATE OR ALTER VIEW bi.fact_expenses AS
SELECT
    x.expense_id,
    TRY_CAST(x.expense_date AS date)                AS expense_date_key,
    b.branch_id                                     AS branch_key,
    LTRIM(RTRIM(x.payment_method))                  AS payment_method_key,
    x.branch_or_department_id                       AS cost_center_id,
    CASE WHEN b.branch_id IS NOT NULL THEN N'Branch' ELSE N'Department' END AS cost_center_type,
    x.expense_category,
    x.vendor_name,
    x.amount_EGP
FROM dbo.operating_expenses x
LEFT JOIN dbo.branches b ON b.branch_id = x.branch_or_department_id;
GO

SELECT * FROM bi.fact_expenses

