-- Patch idempotent : Permettre à l'administrateur de suspendre ou réactiver l'investissement d'un utilisateur
-- À exécuter dans Supabase Dashboard > SQL Editor

ALTER TABLE public.investments
  DROP CONSTRAINT IF EXISTS investments_status_check;

ALTER TABLE public.investments
  ADD CONSTRAINT investments_status_check
  CHECK (status IN ('active', 'suspended', 'completed', 'expired', 'cancelled'));

CREATE OR REPLACE FUNCTION public.admin_set_investment_status(
  p_investment_id text,
  p_status text
)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_inv public.investments%ROWTYPE;
  v_now_ms bigint;
  v_elapsed integer;
  v_target_status text;
BEGIN
  IF NOT public.is_admin() THEN
    RAISE EXCEPTION 'Accès administrateur requis.';
  END IF;

  IF p_status NOT IN ('active', 'suspended') THEN
    RAISE EXCEPTION 'Statut invalide (autorisé : active ou suspended).';
  END IF;

  SELECT * INTO v_inv
  FROM public.investments
  WHERE id = p_investment_id
  FOR UPDATE;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'Contrat d''investissement introuvable.';
  END IF;

  IF v_inv.status IN ('expired', 'completed', 'cancelled') THEN
    RAISE EXCEPTION 'Ce contrat est déjà terminé (%) et ne peut plus être modifié.', v_inv.status;
  END IF;

  v_target_status := p_status;
  IF p_status = 'active' THEN
    v_now_ms := floor(extract(epoch FROM now()) * 1000)::bigint;
    v_elapsed := LEAST(
      v_inv.duration_days,
      GREATEST(0, floor((v_now_ms - v_inv.purchased_at_ms)::numeric / 86400000)::integer)
    );
    IF v_elapsed >= v_inv.duration_days THEN
      v_target_status := 'expired';
    END IF;
  END IF;

  PERFORM set_config('app.allow_financial_write', '1', true);

  UPDATE public.investments
  SET status = v_target_status,
      updated_at = now()
  WHERE id = v_inv.id;
END;
$$;

GRANT EXECUTE ON FUNCTION public.admin_set_investment_status(text, text) TO authenticated;
