-- Disposable PostgreSQL only, run after bootstrap + payment + group proposals.
\set ON_ERROR_STOP on
BEGIN;
INSERT INTO auth.users(id) VALUES
 ('a1000000-0000-4000-8000-000000000001'),
 ('b2000000-0000-4000-8000-000000000002'),
 ('c3000000-0000-4000-8000-000000000003');
DO $$ BEGIN
 IF has_table_privilege('authenticated','pipo_group_private.plans','SELECT')
 OR has_table_privilege('authenticated','pipo_group_private.contributions','INSERT')
 OR has_table_privilege('authenticated','pipo_group_private.members','UPDATE')
 OR has_function_privilege('anon','public.pipo_group_read_v1(uuid)','EXECUTE')
 THEN RAISE EXCEPTION 'Untrusted ACL'; END IF;
END $$;
SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claim.sub','a1000000-0000-4000-8000-000000000001',true);
DO $$
DECLARE g uuid := '10000000-0000-4000-8000-000000000001'; b uuid := 'b2000000-0000-4000-8000-000000000002'; c uuid := 'c3000000-0000-4000-8000-000000000003';
BEGIN
 IF public.pipo_group_create_v1(g,'Trip','IDR',1000) <> g OR public.pipo_group_create_v1(g,'Trip','IDR',1000) <> g THEN RAISE EXCEPTION 'Create replay'; END IF;
 BEGIN PERFORM public.pipo_group_create_v1('10000000-0000-4000-8000-000000000002','Other','IDR',1000);
 RAISE EXCEPTION 'Second free creator slot accepted'; EXCEPTION WHEN check_violation THEN NULL; END;
 IF public.pipo_group_invite_v1(g,b) <> 'pending' THEN RAISE EXCEPTION 'Invite failed'; END IF;
 IF public.pipo_group_invite_v1(g,c) <> 'pending' OR public.pipo_group_revoke_v1(g,c) <> 'revoked' THEN RAISE EXCEPTION 'Revoke failed'; END IF;
 PERFORM public.pipo_group_record_v1(g,'20000000-0000-4000-8000-000000000001',100);
END $$;
SELECT set_config('request.jwt.claim.sub','b2000000-0000-4000-8000-000000000002',true);
DO $$
DECLARE g uuid := '10000000-0000-4000-8000-000000000001'; e uuid := '20000000-0000-4000-8000-000000000002'; snapshot jsonb;
BEGIN
 IF jsonb_array_length(public.pipo_group_pending_v1()) <> 1 THEN RAISE EXCEPTION 'Missing addressed invite'; END IF;
 BEGIN PERFORM public.pipo_group_read_v1(g); RAISE EXCEPTION 'Pending read'; EXCEPTION WHEN insufficient_privilege THEN NULL; END;
 BEGIN PERFORM public.pipo_group_record_v1(g,e,150); RAISE EXCEPTION 'Pending write'; EXCEPTION WHEN insufficient_privilege THEN NULL; END;
 IF public.pipo_group_respond_v1(g,true) <> 'accepted' OR public.pipo_group_respond_v1(g,true) <> 'accepted' THEN RAISE EXCEPTION 'Accept replay'; END IF;
 IF jsonb_array_length(public.pipo_group_pending_v1()) <> 0 THEN RAISE EXCEPTION 'Stale invitation'; END IF;
 PERFORM public.pipo_group_record_v1(g,e,150);
 PERFORM public.pipo_group_record_v1(g,e,150);
 BEGIN PERFORM public.pipo_group_record_v1(g,e,151); RAISE EXCEPTION 'Changed replay'; EXCEPTION WHEN unique_violation THEN NULL; END;
 BEGIN PERFORM public.pipo_group_record_v1(g,'20000000-0000-4000-8000-000000000001',100); RAISE EXCEPTION 'Foreign replay'; EXCEPTION WHEN unique_violation THEN NULL; END;
 BEGIN PERFORM public.pipo_group_invite_v1(g,'c3000000-0000-4000-8000-000000000003'); RAISE EXCEPTION 'Member invited'; EXCEPTION WHEN insufficient_privilege THEN NULL; END;
 snapshot := public.pipo_group_read_v1(g);
 IF (snapshot->>'recorded_minor')::bigint <> 250 OR jsonb_array_length(snapshot->'contributions') <> 2 THEN RAISE EXCEPTION 'Incorrect aggregate'; END IF;
 -- Joining another group does not consume creator capacity.
 PERFORM public.pipo_group_create_v1('10000000-0000-4000-8000-000000000003','Own trip','IDR',1000);
END $$;
SELECT set_config('request.jwt.claim.sub','c3000000-0000-4000-8000-000000000003',true);
DO $$
DECLARE g uuid := '10000000-0000-4000-8000-000000000001';
BEGIN
 IF jsonb_array_length(public.pipo_group_pending_v1()) <> 0 THEN RAISE EXCEPTION 'Revoked invite visible'; END IF;
 BEGIN PERFORM public.pipo_group_respond_v1(g,true); RAISE EXCEPTION 'Revoked accepted'; EXCEPTION WHEN insufficient_privilege THEN NULL; END;
 BEGIN PERFORM public.pipo_group_read_v1(g); RAISE EXCEPTION 'Nonmember read'; EXCEPTION WHEN insufficient_privilege THEN NULL; END;
 BEGIN PERFORM public.pipo_group_record_v1(g,'20000000-0000-4000-8000-000000000003',1); RAISE EXCEPTION 'Nonmember write'; EXCEPTION WHEN insufficient_privilege THEN NULL; END;
END $$;
SELECT set_config('request.jwt.claim.sub','a1000000-0000-4000-8000-000000000001',true);
DO $$ BEGIN
 IF (public.pipo_group_read_v1('10000000-0000-4000-8000-000000000001')->>'recorded_minor')::bigint <> 250 THEN RAISE EXCEPTION 'Creator aggregate'; END IF;
END $$;
RESET ROLE;
ROLLBACK;
\echo 'PASS: group create/capacity, addressed membership, contribution replay and access boundaries (SQL-only)'
