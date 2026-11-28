-- Phase 7 guard rails, checked against the fully migrated schema (so this runs last). If a future migration adds a table,
-- view or function and forgets to lock it down, this fails and names it.

DO $$
DECLARE
  r record; t text; n integer; col text;
BEGIN
  -- 1. Row level security is on for every table in public.
  FOR r IN SELECT c.relname FROM pg_class c JOIN pg_namespace ns ON ns.oid = c.relnamespace
            WHERE ns.nspname = 'public' AND c.relkind = 'r' AND NOT c.relrowsecurity LOOP
    RAISE EXCEPTION 'table % has row level security off', r.relname;
  END LOOP;

  -- 2. The browser-facing roles can reach nothing: no table, view, sequence or function privileges in public.
  FOR r IN SELECT table_name, grantee, privilege_type FROM information_schema.role_table_grants
            WHERE table_schema = 'public' AND grantee IN ('anon', 'authenticated', 'PUBLIC') LOOP
    RAISE EXCEPTION '% has % on %', r.grantee, r.privilege_type, r.table_name;
  END LOOP;
  FOR r IN SELECT p.proname, a.grantee FROM pg_proc p JOIN pg_namespace ns ON ns.oid = p.pronamespace
             CROSS JOIN LATERAL (SELECT 'anon' AS grantee UNION ALL SELECT 'authenticated') a
            WHERE ns.nspname = 'public' AND p.prokind = 'f' AND p.proname NOT IN ('like_escape')
              AND NOT EXISTS (SELECT 1 FROM pg_depend d WHERE d.objid = p.oid AND d.deptype = 'e')
              AND has_function_privilege(a.grantee, p.oid, 'EXECUTE') LOOP
    RAISE EXCEPTION '% can execute %', r.grantee, r.proname;
  END LOOP;
  FOR r IN SELECT c.relname, a.grantee FROM pg_class c JOIN pg_namespace ns ON ns.oid = c.relnamespace
             CROSS JOIN LATERAL (SELECT 'anon' AS grantee UNION ALL SELECT 'authenticated') a
            WHERE ns.nspname = 'public' AND c.relkind = 'S' AND has_sequence_privilege(a.grantee, c.oid, 'USAGE') LOOP
    RAISE EXCEPTION '% can use sequence %', r.grantee, r.relname;
  END LOOP;

  -- 3. Views read with the caller's rights, so they can never widen access beyond the tables under them.
  FOR r IN SELECT c.relname FROM pg_class c JOIN pg_namespace ns ON ns.oid = c.relnamespace
            WHERE ns.nspname = 'public' AND c.relkind = 'v'
              AND NOT COALESCE((SELECT 'security_invoker=true' = ANY (c.reloptions)), false) LOOP
    RAISE EXCEPTION 'view % is not security_invoker', r.relname;
  END LOOP;

  -- 4. No function runs with its owner's rights, which would sidestep the above.
  SELECT count(*) INTO n FROM pg_proc p JOIN pg_namespace ns ON ns.oid = p.pronamespace WHERE ns.nspname = 'public' AND p.prosecdef;
  ASSERT n = 0, n || ' functions are SECURITY DEFINER';

  -- 5. The money, settings, audit and coin records cannot be edited or deleted, even by the API's own role.
  FOREACH t IN ARRAY ARRAY['admin_audit_log', 'platform_settings', 'payment_events', 'wallet_ledger', 'withdrawal_items', 'loyalty_ledger'] LOOP
    EXECUTE format('SELECT count(*) FROM %I', t) INTO n;
    ASSERT n > 0, t || ' has no rows to try against';
    SELECT column_name INTO col FROM information_schema.columns WHERE table_schema = 'public' AND table_name = t ORDER BY ordinal_position LIMIT 1;
    BEGIN
      EXECUTE format('UPDATE %1$I SET %2$I = %2$I WHERE ctid = (SELECT ctid FROM %1$I LIMIT 1)', t, col);
      RAISE EXCEPTION '% accepted an update', t;
    EXCEPTION WHEN raise_exception THEN
      IF SQLERRM NOT LIKE '%append-only%' THEN RAISE; END IF;
    END;
    BEGIN
      EXECUTE format('DELETE FROM %I WHERE ctid = (SELECT ctid FROM %I LIMIT 1)', t, t);
      RAISE EXCEPTION '% accepted a delete', t;
    EXCEPTION WHEN raise_exception THEN
      IF SQLERRM NOT LIKE '%append-only%' THEN RAISE; END IF;
    END;
  END LOOP;

  -- 6. Money columns are whole kobo: no table stores an amount in a float or numeric type.
  FOR r IN SELECT table_name, column_name, data_type FROM information_schema.columns
            WHERE table_schema = 'public' AND column_name LIKE '%\_kobo' AND data_type NOT IN ('bigint')
              AND table_name IN (SELECT table_name FROM information_schema.tables WHERE table_type = 'BASE TABLE') LOOP
    RAISE EXCEPTION '%.% is % not bigint', r.table_name, r.column_name, r.data_type;
  END LOOP;

  RAISE NOTICE 'all hardening expectations held';
END $$;
