SELECT u.id, u.email, COUNT(*) FILTER (WHERE o.total > 100) OVER (PARTITION BY u.org_id ORDER BY u.created_at DESC NULLS LAST) AS big_orders FROM users u LEFT JOIN orders o ON o.user_id = u.id WHERE u.active IS NOT FALSE AND u.meta->>'tier' = 'pro' AND u.tags @> ARRAY['vip']::text[] GROUP BY u.id, u.email HAVING COUNT(*) >= 1 ORDER BY big_orders DESC LIMIT 20 OFFSET 0
---
WITH RECURSIVE tree AS (SELECT id, parent_id, 0 AS depth FROM nodes WHERE parent_id IS NULL UNION ALL SELECT n.id, n.parent_id, t.depth + 1 FROM nodes n INNER JOIN tree t ON n.parent_id = t.id WHERE t.depth < 10) SELECT * FROM tree WHERE id NOT IN (1, 2, 3)
---
INSERT INTO events (user_id, payload, created_at) VALUES ($1, $body${"k": "v"}$body$::jsonb, now()) ON CONFLICT (user_id) DO UPDATE SET payload = EXCLUDED.payload WHERE events.id > 0 RETURNING id, created_at
---
UPDATE accounts SET balance = balance - $1, updated_at = now() FROM pending_tx p WHERE accounts.id = p.acct_id AND balance BETWEEN 100 AND 10000 RETURNING accounts.id, balance
---
CREATE TABLE IF NOT EXISTS ledger_entries (id BIGSERIAL PRIMARY KEY, account_id BIGINT NOT NULL REFERENCES accounts (id), amount NUMERIC(18, 2) NOT NULL DEFAULT 0, meta JSONB, created_at TIMESTAMP WITH TIME ZONE NOT NULL DEFAULT now())
---
CREATE UNIQUE INDEX CONCURRENTLY IF NOT EXISTS idx_orders_user ON orders USING btree (user_id ASC, created_at DESC NULLS LAST) WHERE deleted_at IS NULL
---
SELECT o.id, c.name, COALESCE(p.amount, 0) AS paid, CASE WHEN o.total > 1000 THEN 'enterprise' WHEN o.total > 100 THEN 'growth' ELSE 'starter' END AS segment, CAST(o.total AS NUMERIC(12, 2)) FROM orders o INNER JOIN customers c ON c.id = o.customer_id LEFT OUTER JOIN payments p ON p.order_id = o.id LEFT JOIN refunds r ON r.order_id = o.id WHERE c.country = 'US' AND r.id IS NULL ORDER BY o.created_at DESC LIMIT 100
---
SELECT d.id, d.title FROM docs d WHERE EXISTS (SELECT 1 FROM permissions p WHERE p.doc_id = d.id AND p.user_id = $1) AND d.title ILIKE '%postgres%' AND d.slug NOT LIKE 'draft-%' AND d.body ~* 'index|query' AND d.deleted_at IS NULL
---
DELETE FROM sessions s USING expired_users e WHERE s.user_id = e.id AND s.id IN (SELECT session_id FROM revoked_sessions WHERE reason != 'manual') RETURNING s.id, s.user_id
---
SELECT DISTINCT ON (org_id) org_id, id, tags[1] AS primary_tag, (price * qty - discount) / 100.0 AS net_usd, -fee AS neg_fee FROM line_items WHERE org_id = $1 ORDER BY org_id, created_at DESC
---
WITH active_orgs AS MATERIALIZED (SELECT id FROM orgs WHERE plan = 'pro' EXCEPT SELECT org_id FROM suspended_orgs) SELECT u.id, u.email FROM users u INNER JOIN active_orgs a ON a.id = u.org_id ORDER BY u.id FETCH FIRST 50 ROWS ONLY
---
/* outer /* nested comment */ still comment */
-- trailing line comment
DROP TABLE IF EXISTS tmp_staging_events CASCADE
