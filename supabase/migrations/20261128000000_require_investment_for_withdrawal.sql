-- Patch idempotent : Bloquer les retraits si l'utilisateur n'a acheté aucun produit
-- À exécuter dans Supabase Dashboard > SQL Editor

CREATE OR REPLACE FUNCTION public.request_withdrawal(
  p_amount bigint,
  p_method text,
  p_account text
)
RETURNS text
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_me public.profiles%ROWTYPE;
  v_min_wd bigint;
  v_tx_id text;
  v_ref text;
BEGIN
  SELECT * INTO v_me FROM public.profiles WHERE auth_uid = auth.uid() FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Profil introuvable.';
  END IF;

  IF COALESCE(v_me.total_invested, 0) <= 0
     AND NOT EXISTS (
       SELECT 1 FROM public.investments WHERE user_id = v_me.uid
     ) THEN
    RAISE EXCEPTION 'Retrait bloqué : vous devez d''abord acheter au moins un produit pour pouvoir lancer un retrait.';
  END IF;

  SELECT COALESCE(min_withdrawal, 1000) INTO v_min_wd FROM public.settings WHERE id = 'global';
  IF p_amount < v_min_wd THEN
    RAISE EXCEPTION 'Le retrait minimum est de % F CFA.', v_min_wd;
  END IF;
  IF v_me.balance < p_amount THEN
    RAISE EXCEPTION 'Solde insuffisant pour ce retrait.';
  END IF;

  PERFORM set_config('app.allow_financial_write', '1', true);

  UPDATE public.profiles
  SET balance = balance - p_amount, updated_at = now()
  WHERE uid = v_me.uid;

  v_tx_id := 'tx_wd_' || floor(extract(epoch FROM now()) * 1000)::bigint::text || '_' || left(v_me.uid, 6);
  v_ref := 'WDR-' || right(floor(extract(epoch FROM now()) * 1000)::bigint::text, 6);

  INSERT INTO public.transactions (
    id, user_id, user_name, type, amount, method, phone_or_account, reference, status
  ) VALUES (
    v_tx_id, v_me.uid, v_me.display_name, 'withdrawal', p_amount,
    left(trim(p_method), 60), left(trim(p_account), 80), v_ref, 'pending'
  );

  RETURN v_tx_id;
END;
$$;

GRANT EXECUTE ON FUNCTION public.request_withdrawal(bigint, text, text) TO authenticated;
