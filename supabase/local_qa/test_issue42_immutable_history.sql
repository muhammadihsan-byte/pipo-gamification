-- REVIEW-ONLY security QA, ephemeral PostgreSQL runner. NO customer rows.
-- Run AFTER the existing Issue 42 proposal. Every write is rolled back.
\set ON_ERROR_STOP on
BEGIN;
INSERT INTO auth.users(id) VALUES ('33333333-3333-4333-8333-333333333333'),
                                 ('44444444-4444-4444-8444-444444444444');
SET ROLE authenticated;
SELECT set_config('request.jwt.claim.sub','33333333-3333-4333-8333-333333333333',false);
DO $qa$
DECLARE blocked boolean; n integer;
BEGIN
    INSERT INTO public.saving_goals
       (id,title,category,target_amount,target_date,currency_code)
    VALUES ('c1111111-1111-4111-8111-111111111111','QA immutable USD',
       'gadget',100.00,now()+interval '30 days','USD');
    INSERT INTO public.saving_transactions
       (id,goal_id,amount,xp_earned,date)
    VALUES ('c2222222-2222-4222-8222-222222222222',
       'c1111111-1111-4111-8111-111111111111',0.01,5,'2026-11-22T01:00:00Z');
    -- Identical server UPSERT must not be blocked (stable transaction UUID).
    INSERT INTO public.saving_transactions
       (id,goal_id,amount,xp_earned,date)
    VALUES ('c2222222-2222-4222-8222-222222222222',
       'c1111111-1111-4111-8111-111111111111',0.01,5,'2026-11-22T01:00:00Z')
    ON CONFLICT(id) DO UPDATE SET
       amount=excluded.amount,xp_earned=excluded.xp_earned,date=excluded.date;

    blocked := false;
    BEGIN UPDATE public.saving_transactions SET amount=8
       WHERE id='c2222222-2222-4222-8222-222222222222';
    EXCEPTION WHEN check_violation THEN blocked:=true; END;
    IF NOT blocked THEN RAISE EXCEPTION 'FAIL: amount mutation allowed'; END IF;
    blocked := false;
    BEGIN UPDATE public.saving_transactions SET xp_earned=900
       WHERE id='c2222222-2222-4222-8222-222222222222';
    EXCEPTION WHEN check_violation THEN blocked:=true; END;
    IF NOT blocked THEN RAISE EXCEPTION 'FAIL: XP mutation allowed'; END IF;
    blocked := false;
    BEGIN
      INSERT INTO public.saving_transactions(id,goal_id,amount,xp_earned,date)
      VALUES ('c2222222-2222-4222-8222-222222222222',
         'c1111111-1111-4111-8111-111111111111',9.99,5,'2026-11-22T01:00:00Z')
      ON CONFLICT(id) DO UPDATE SET amount=excluded.amount;
    EXCEPTION WHEN check_violation THEN blocked:=true; END;
    IF NOT blocked THEN RAISE EXCEPTION 'FAIL: conflicting UUID replay allowed'; END IF;
    blocked := false;
    BEGIN DELETE FROM public.saving_transactions
       WHERE id='c2222222-2222-4222-8222-222222222222';
    EXCEPTION WHEN insufficient_privilege THEN blocked:=true; END;
    IF NOT blocked THEN RAISE EXCEPTION 'FAIL: DELETE granted to client'; END IF;
    SELECT count(*) INTO n FROM public.saving_transactions
      WHERE id='c2222222-2222-4222-8222-222222222222'
        AND amount=0.01 AND xp_earned=5;
    IF n<>1 THEN RAISE EXCEPTION 'FAIL: saved amount or XP changed'; END IF;
    IF public.get_saving_ledger_snapshot('c1111111-1111-4111-8111-111111111111')->>'currency_code' IS DISTINCT FROM 'USD'
       OR (public.get_saving_ledger_snapshot('c1111111-1111-4111-8111-111111111111')->'contributions'->0->>'amount')::numeric IS DISTINCT FROM 0.01::numeric
    THEN RAISE EXCEPTION 'Exact currency snapshot projection mismatch'; END IF;
END $qa$;
RESET ROLE;
SET ROLE authenticated;
SELECT set_config('request.jwt.claim.sub','44444444-4444-4444-8444-444444444444',false);
DO $bob$
DECLARE n integer;
BEGIN
    SELECT count(*) INTO n FROM public.saving_transactions;
    IF n<>0 THEN RAISE EXCEPTION 'FAIL: foreign account can read history'; END IF;
END $bob$;
RESET ROLE;

-- A real server correction receipt must remain verifiable after readback.
SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claim.sub','33333333-3333-4333-8333-333333333333',true);
DO $correction$
DECLARE
  g uuid := 'd1111111-1111-4111-8111-111111111111';
  o uuid := 'd2222222-2222-4222-8222-222222222222';
  c uuid := 'd3333333-3333-4333-8333-333333333333';
  receipt public.saving_adjustments;
  replay public.saving_adjustments;
  snapshot jsonb;
  row_data jsonb;
BEGIN
  INSERT INTO public.saving_goals(id,title,category,target_amount,target_date,currency_code)
  VALUES(g,'Synthetic correction QA','trip',1000,now()+interval '30 days','IDR');
  INSERT INTO public.saving_transactions(id,goal_id,amount,xp_earned,date)
  VALUES('d4444444-4444-4444-8444-444444444444',g,100,7,now());
  PERFORM public.record_money_out(o,g,40,'first entry','keep_date');
  SELECT * INTO receipt FROM public.correct_money_out(c,o,30,'corrected note');
  SELECT * INTO replay FROM public.correct_money_out(c,o,30,'corrected note');
  IF receipt IS DISTINCT FROM replay THEN RAISE EXCEPTION 'Correction replay differs'; END IF;
  snapshot := public.get_saving_ledger_snapshot(g);
  SELECT value INTO row_data FROM jsonb_array_elements(snapshot->'adjustments') AS e(value)
    WHERE value->>'id'=c::text;
  IF row_data IS NULL OR (row_data->>'amount')::numeric IS DISTINCT FROM 10::numeric
     OR (row_data->>'corrected_amount')::numeric IS DISTINCT FROM receipt.corrected_amount
     OR row_data->>'note' IS DISTINCT FROM receipt.note
     OR row_data->>'corrects_event_id' IS DISTINCT FROM o::text
     OR row_data->>'user_id' IS DISTINCT FROM receipt.user_id::text
     OR row_data->>'created_at' IS DISTINCT FROM to_jsonb(receipt)->>'created_at'
     OR jsonb_array_length(snapshot->'adjustments') <> 2
     OR jsonb_array_length(snapshot->'contributions') <> 1
     OR (snapshot->'contributions'->0->>'xp_earned')::integer <> 7
  THEN RAISE EXCEPTION 'Correction receipt projection mismatch'; END IF;
END $correction$;
SELECT set_config('request.jwt.claim.sub','44444444-4444-4444-8444-444444444444',true);
DO $foreign$
BEGIN
  IF public.get_saving_ledger_snapshot('d1111111-1111-4111-8111-111111111111') IS NOT NULL
  THEN RAISE EXCEPTION 'Foreign correction history exposed'; END IF;
END $foreign$;
RESET ROLE;

ROLLBACK;
\echo 'PASS: Issue 42 immutable-history proposal, same-ID replay, owner/XP tampering rejected, owner isolation'
