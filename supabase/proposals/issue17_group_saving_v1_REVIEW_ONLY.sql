-- REVIEW ONLY: disposable local PostgreSQL. DO NOT apply to production.
-- Depends on issue28_pay_schema_v2_REVIEW_ONLY.sql; no invite delivery,
-- client wiring, group lifecycle rollout or production account deletion policy.
BEGIN;
CREATE SCHEMA pipo_group_private;
REVOKE ALL ON SCHEMA pipo_group_private FROM PUBLIC, anon, authenticated;
CREATE TABLE pipo_group_private.plans (
  id uuid PRIMARY KEY,
  creator_id uuid NOT NULL REFERENCES auth.users(id) ON DELETE RESTRICT,
  title text NOT NULL CHECK (length(btrim(title)) BETWEEN 1 AND 120),
  currency_code text NOT NULL CHECK (currency_code = 'IDR'),
  target_minor bigint NOT NULL CHECK (target_minor BETWEEN 1 AND 9999999999999),
  status text NOT NULL DEFAULT 'active' CHECK (status IN ('active','paused','completed','archived')),
  created_at timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX group_plans_creator_status ON pipo_group_private.plans(creator_id,status);
CREATE TABLE pipo_group_private.members (
  plan_id uuid NOT NULL REFERENCES pipo_group_private.plans(id) ON DELETE RESTRICT,
  user_id uuid NOT NULL REFERENCES auth.users(id) ON DELETE RESTRICT,
  role text NOT NULL CHECK (role IN ('creator','member')),
  state text NOT NULL CHECK (state IN ('pending','accepted','declined','revoked')),
  PRIMARY KEY(plan_id,user_id),
  CHECK (role <> 'creator' OR state = 'accepted')
);
CREATE INDEX group_members_user_state ON pipo_group_private.members(user_id,state);
CREATE TABLE pipo_group_private.contributions (
  id uuid PRIMARY KEY,
  plan_id uuid NOT NULL,
  user_id uuid NOT NULL,
  amount_minor bigint NOT NULL CHECK (amount_minor BETWEEN 1 AND 9999999999999),
  created_at timestamptz NOT NULL DEFAULT now(),
  FOREIGN KEY(plan_id,user_id) REFERENCES pipo_group_private.members(plan_id,user_id) ON DELETE RESTRICT
);
CREATE INDEX group_contributions_plan ON pipo_group_private.contributions(plan_id);
ALTER TABLE pipo_group_private.plans ENABLE ROW LEVEL SECURITY;
ALTER TABLE pipo_group_private.members ENABLE ROW LEVEL SECURITY;
ALTER TABLE pipo_group_private.contributions ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON ALL TABLES IN SCHEMA pipo_group_private FROM PUBLIC, anon, authenticated;

-- Owner-only private definer functions, fixed search path and auth.uid check.
-- Public invoker wrappers expose only the explicitly granted operations.
CREATE FUNCTION pipo_group_private.actor() RETURNS uuid
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE v_actor uuid := auth.uid();
BEGIN
  IF v_actor IS NULL OR NOT EXISTS (SELECT 1 FROM auth.users u WHERE u.id=v_actor) THEN
    RAISE EXCEPTION 'Group authentication required' USING ERRCODE='42501';
  END IF;
  RETURN v_actor;
END;
$$;
CREATE FUNCTION pipo_group_private.create_plan(p_id uuid,p_title text,p_currency text,p_target bigint)
RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE v_actor uuid := pipo_group_private.actor(); v_existing pipo_group_private.plans%ROWTYPE; v_slots bigint; v_count bigint;
BEGIN
  IF p_id IS NULL OR p_title IS NULL OR length(btrim(p_title)) NOT BETWEEN 1 AND 120
      OR p_currency IS DISTINCT FROM 'IDR' OR p_target IS NULL OR p_target NOT BETWEEN 1 AND 9999999999999 THEN
    RAISE EXCEPTION 'Invalid group plan' USING ERRCODE='22023';
  END IF;
  -- Serialize creation for the same authenticated owner. Capacity remains
  -- creator-only; acceptance of an invitation consumes no slot.
  PERFORM 1 FROM auth.users u WHERE u.id=v_actor FOR UPDATE;
  SELECT * INTO v_existing FROM pipo_group_private.plans g WHERE g.id=p_id;
  IF FOUND THEN
    IF v_existing.creator_id=v_actor AND v_existing.title=btrim(p_title)
      AND v_existing.currency_code=p_currency AND v_existing.target_minor=p_target THEN RETURN p_id; END IF;
    RAISE EXCEPTION 'Group creation conflict' USING ERRCODE='23505';
  END IF;
  SELECT 1::bigint + coalesce(e.permanent_group_slots,0)::bigint INTO v_slots
    FROM (SELECT v_actor AS owner_id) a LEFT JOIN public.pipo_entitlements_v2 e ON e.user_id=a.owner_id;
  SELECT count(*) INTO v_count FROM pipo_group_private.plans g
    WHERE g.creator_id=v_actor AND g.status IN ('active','paused');
  IF v_count >= v_slots THEN RAISE EXCEPTION 'Group capacity reached' USING ERRCODE='23514'; END IF;
  INSERT INTO pipo_group_private.plans(id,creator_id,title,currency_code,target_minor)
    VALUES(p_id,v_actor,btrim(p_title),p_currency,p_target);
  INSERT INTO pipo_group_private.members(plan_id,user_id,role,state)
    VALUES(p_id,v_actor,'creator','accepted');
  RETURN p_id;
END;
$$;
CREATE FUNCTION pipo_group_private.invite(p_plan uuid,p_recipient uuid) RETURNS text
LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE v_actor uuid := pipo_group_private.actor(); v_state text;
BEGIN
  PERFORM 1 FROM pipo_group_private.plans g WHERE g.id=p_plan AND g.creator_id=v_actor AND g.status='active' FOR UPDATE;
  IF NOT FOUND OR p_recipient IS NULL OR p_recipient=v_actor OR NOT EXISTS(SELECT 1 FROM auth.users u WHERE u.id=p_recipient) THEN
    RAISE EXCEPTION 'Invitation unavailable' USING ERRCODE='42501';
  END IF;
  INSERT INTO pipo_group_private.members(plan_id,user_id,role,state) VALUES(p_plan,p_recipient,'member','pending')
    ON CONFLICT(plan_id,user_id) DO NOTHING;
  SELECT m.state INTO v_state FROM pipo_group_private.members m WHERE m.plan_id=p_plan AND m.user_id=p_recipient;
  RETURN v_state;
END;
$$;
CREATE FUNCTION pipo_group_private.respond_invite(p_plan uuid,p_accept boolean) RETURNS text
LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE v_actor uuid := pipo_group_private.actor(); v_state text; v_next text;
BEGIN
  IF p_accept IS NULL THEN RAISE EXCEPTION 'Invalid response' USING ERRCODE='22023'; END IF;
  v_next := CASE WHEN p_accept THEN 'accepted' ELSE 'declined' END;
  PERFORM 1 FROM pipo_group_private.plans g WHERE g.id=p_plan AND g.status='active' FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Invitation unavailable' USING ERRCODE='42501'; END IF;
  SELECT m.state INTO v_state FROM pipo_group_private.members m WHERE m.plan_id=p_plan AND m.user_id=v_actor AND m.role='member';
  IF v_state=v_next THEN RETURN v_state; END IF;
  IF v_state IS DISTINCT FROM 'pending' THEN RAISE EXCEPTION 'Invitation unavailable' USING ERRCODE='42501'; END IF;
  UPDATE pipo_group_private.members SET state=v_next WHERE plan_id=p_plan AND user_id=v_actor;
  RETURN v_next;
END;
$$;
CREATE FUNCTION pipo_group_private.revoke_invite(p_plan uuid,p_recipient uuid) RETURNS text
LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE v_actor uuid := pipo_group_private.actor(); v_state text;
BEGIN
  PERFORM 1 FROM pipo_group_private.plans g WHERE g.id=p_plan AND g.creator_id=v_actor AND g.status='active' FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Invitation unavailable' USING ERRCODE='42501'; END IF;
  SELECT m.state INTO v_state FROM pipo_group_private.members m WHERE m.plan_id=p_plan AND m.user_id=p_recipient AND m.role='member';
  IF v_state='revoked' THEN RETURN v_state; END IF;
  IF v_state IS DISTINCT FROM 'pending' THEN RAISE EXCEPTION 'Invitation unavailable' USING ERRCODE='42501'; END IF;
  UPDATE pipo_group_private.members SET state='revoked' WHERE plan_id=p_plan AND user_id=p_recipient;
  RETURN 'revoked';
END;
$$;
CREATE FUNCTION pipo_group_private.record_contribution(p_plan uuid,p_id uuid,p_amount bigint) RETURNS uuid
LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE v_actor uuid := pipo_group_private.actor(); v_previous pipo_group_private.contributions%ROWTYPE;
BEGIN
  IF p_id IS NULL OR p_amount IS NULL OR p_amount NOT BETWEEN 1 AND 9999999999999 THEN
    RAISE EXCEPTION 'Invalid contribution' USING ERRCODE='22023';
  END IF;
  PERFORM 1 FROM pipo_group_private.plans g WHERE g.id=p_plan AND g.status='active' FOR UPDATE;
  IF NOT FOUND OR NOT EXISTS(SELECT 1 FROM pipo_group_private.members m WHERE m.plan_id=p_plan AND m.user_id=v_actor AND m.state='accepted') THEN
    RAISE EXCEPTION 'Contribution unavailable' USING ERRCODE='42501';
  END IF;
  INSERT INTO pipo_group_private.contributions(id,plan_id,user_id,amount_minor) VALUES(p_id,p_plan,v_actor,p_amount)
    ON CONFLICT(id) DO NOTHING;
  SELECT * INTO v_previous FROM pipo_group_private.contributions c WHERE c.id=p_id;
  IF v_previous.plan_id IS DISTINCT FROM p_plan OR v_previous.user_id IS DISTINCT FROM v_actor OR v_previous.amount_minor IS DISTINCT FROM p_amount THEN
    RAISE EXCEPTION 'Contribution conflict' USING ERRCODE='23505';
  END IF;
  RETURN p_id;
END;
$$;
CREATE FUNCTION pipo_group_private.read_plan(p_plan uuid) RETURNS jsonb
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE v_actor uuid := pipo_group_private.actor(); v_result jsonb;
BEGIN
  IF NOT EXISTS(SELECT 1 FROM pipo_group_private.members m WHERE m.plan_id=p_plan AND m.user_id=v_actor AND m.state='accepted') THEN
    RAISE EXCEPTION 'Group unavailable' USING ERRCODE='42501';
  END IF;
  SELECT jsonb_build_object('id',g.id,'title',g.title,'creator_id',g.creator_id,
    'currency_code',g.currency_code,'target_minor',g.target_minor,'status',g.status,
    'members',coalesce((SELECT jsonb_agg(jsonb_build_object('user_id',m.user_id,'role',m.role,'state',m.state) ORDER BY m.user_id)
      FROM pipo_group_private.members m WHERE m.plan_id=g.id AND (m.state='accepted' OR g.creator_id=v_actor)),'[]'::jsonb),
    'recorded_minor',coalesce((SELECT sum(c.amount_minor) FROM pipo_group_private.contributions c WHERE c.plan_id=g.id),0),
    'contributions',coalesce((SELECT jsonb_agg(jsonb_build_object('id',c.id,'member_id',c.user_id,
      'amount_minor',c.amount_minor,'created_at',c.created_at) ORDER BY c.created_at,c.id)
      FROM pipo_group_private.contributions c WHERE c.plan_id=g.id),'[]'::jsonb))
    INTO v_result FROM pipo_group_private.plans g WHERE g.id=p_plan;
  RETURN v_result;
END;
$$;
CREATE FUNCTION pipo_group_private.pending_invites() RETURNS jsonb
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE v_actor uuid := pipo_group_private.actor(); v_result jsonb;
BEGIN
  SELECT coalesce(jsonb_agg(jsonb_build_object('plan_id',g.id,'title',g.title,'creator_id',g.creator_id)
    ORDER BY g.created_at,g.id),'[]'::jsonb) INTO v_result
    FROM pipo_group_private.members m JOIN pipo_group_private.plans g ON g.id=m.plan_id
    WHERE m.user_id=v_actor AND m.state='pending' AND g.status='active';
  RETURN v_result;
END;
$$;
REVOKE ALL ON ALL FUNCTIONS IN SCHEMA pipo_group_private FROM PUBLIC, anon, authenticated;
GRANT USAGE ON SCHEMA pipo_group_private TO authenticated;
GRANT EXECUTE ON FUNCTION pipo_group_private.create_plan(uuid,text,text,bigint) TO authenticated;
CREATE FUNCTION public.pipo_group_create_v1(p_id uuid,p_title text,p_currency text,p_target bigint) RETURNS uuid
LANGUAGE sql SECURITY INVOKER SET search_path = '' AS $$ SELECT pipo_group_private.create_plan(p_id,p_title,p_currency,p_target) $$;
REVOKE ALL ON FUNCTION public.pipo_group_create_v1(uuid,text,text,bigint) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.pipo_group_create_v1(uuid,text,text,bigint) TO authenticated;

GRANT EXECUTE ON FUNCTION pipo_group_private.invite(uuid,uuid) TO authenticated;
CREATE FUNCTION public.pipo_group_invite_v1(p_plan uuid,p_recipient uuid) RETURNS text
LANGUAGE sql SECURITY INVOKER SET search_path = '' AS $$ SELECT pipo_group_private.invite(p_plan,p_recipient) $$;
REVOKE ALL ON FUNCTION public.pipo_group_invite_v1(uuid,uuid) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.pipo_group_invite_v1(uuid,uuid) TO authenticated;

GRANT EXECUTE ON FUNCTION pipo_group_private.respond_invite(uuid,boolean) TO authenticated;
CREATE FUNCTION public.pipo_group_respond_v1(p_plan uuid,p_accept boolean) RETURNS text
LANGUAGE sql SECURITY INVOKER SET search_path = '' AS $$ SELECT pipo_group_private.respond_invite(p_plan,p_accept) $$;
REVOKE ALL ON FUNCTION public.pipo_group_respond_v1(uuid,boolean) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.pipo_group_respond_v1(uuid,boolean) TO authenticated;

GRANT EXECUTE ON FUNCTION pipo_group_private.revoke_invite(uuid,uuid) TO authenticated;
CREATE FUNCTION public.pipo_group_revoke_v1(p_plan uuid,p_recipient uuid) RETURNS text
LANGUAGE sql SECURITY INVOKER SET search_path = '' AS $$ SELECT pipo_group_private.revoke_invite(p_plan,p_recipient) $$;
REVOKE ALL ON FUNCTION public.pipo_group_revoke_v1(uuid,uuid) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.pipo_group_revoke_v1(uuid,uuid) TO authenticated;

GRANT EXECUTE ON FUNCTION pipo_group_private.record_contribution(uuid,uuid,bigint) TO authenticated;
CREATE FUNCTION public.pipo_group_record_v1(p_plan uuid,p_id uuid,p_amount bigint) RETURNS uuid
LANGUAGE sql SECURITY INVOKER SET search_path = '' AS $$ SELECT pipo_group_private.record_contribution(p_plan,p_id,p_amount) $$;
REVOKE ALL ON FUNCTION public.pipo_group_record_v1(uuid,uuid,bigint) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.pipo_group_record_v1(uuid,uuid,bigint) TO authenticated;

GRANT EXECUTE ON FUNCTION pipo_group_private.read_plan(uuid) TO authenticated;
CREATE FUNCTION public.pipo_group_read_v1(p_plan uuid) RETURNS jsonb
LANGUAGE sql SECURITY INVOKER SET search_path = '' AS $$ SELECT pipo_group_private.read_plan(p_plan) $$;
REVOKE ALL ON FUNCTION public.pipo_group_read_v1(uuid) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.pipo_group_read_v1(uuid) TO authenticated;

GRANT EXECUTE ON FUNCTION pipo_group_private.pending_invites() TO authenticated;
CREATE FUNCTION public.pipo_group_pending_v1() RETURNS jsonb
LANGUAGE sql SECURITY INVOKER SET search_path = '' AS $$ SELECT pipo_group_private.pending_invites() $$;
REVOKE ALL ON FUNCTION public.pipo_group_pending_v1() FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.pipo_group_pending_v1() TO authenticated;
COMMIT;
