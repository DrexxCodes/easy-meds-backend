-- The ledgers made in 20261204000001 were never granted to service_role, so the API got "permission denied for table stock_movements".
-- Like the wallet tables, they are granted explicitly. Reads and inserts only: the ledgers are append-only.
GRANT SELECT, INSERT ON stock_movements, product_price_history TO service_role;
