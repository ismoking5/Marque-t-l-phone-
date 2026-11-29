-- Patch idempotent :
-- 1. Bloquer les retraits si l'utilisateur n'a aucun produit
-- 2. Bloquer les retraits des comptes ayant uniquement des produits offerts par l'administration s'ils n'ont aucun filleul
-- 3. Exception unique autorisée sans filleul : +2290167089612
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
  v_is_exempt boolean := false;
  v_has_purchased boolean := false;
  v_has_gifted boolean := false;
  v_has_referrals boolean := false;
BEGIN
  SELECT * INTO v_me FROM public.profiles WHERE auth_uid = auth.uid() FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Profil introuvable.';
  END IF;

  v_is_exempt := (
    regexp_replace(COALESCE(v_me.phone, ''), '\D', '', 'g') = '2290167089612'
    OR regexp_replace(COALESCE(split_part(v_me.email, '@', 1), ''), '\D', '', 'g') = '2290167089612'
    OR regexp_replace(COALESCE(v_me.uid, ''), '\D', '', 'g') = '2290167089612'
  );

  IF NOT v_is_exempt THEN
    SELECT (
      EXISTS (
        SELECT 1 FROM public.investments
        WHERE user_id = v_me.uid AND id NOT LIKE 'vipgift_%'
      )
      OR EXISTS (
        SELECT 1 FROM public.transactions
        WHERE user_id = v_me.uid AND type = 'investment'
      )
    ) INTO v_has_purchased;

    IF NOT v_has_purchased THEN
      SELECT (
        EXISTS (
          SELECT 1 FROM public.investments
          WHERE user_id = v_me.uid AND id LIKE 'vipgift_%'
        )
        OR EXISTS (
          SELECT 1 FROM public.transactions
          WHERE user_id = v_me.uid AND type = 'gift'
        )
      ) INTO v_has_gifted;

      SELECT (
        COALESCE(v_me.referral_count, 0) > 0
        OR EXISTS (
          SELECT 1 FROM public.referrals WHERE referrer_uid = v_me.uid
        )
      ) INTO v_has_referrals;

      IF v_has_gifted THEN
        IF NOT v_has_referrals THEN
          RAISE EXCEPTION 'Retrait bloqué : votre produit a été offert par l''administration. Vous devez avoir au moins un filleul (ou acheter un produit) pour pouvoir retirer.';
        END IF;
      ELSIF COALESCE(v_me.total_invested, 0) <= 0 THEN
        RAISE EXCEPTION 'Retrait bloqué : vous devez d''abord acheter au moins un produit pour pouvoir lancer un retrait.';
      ELSIF NOT v_has_referrals THEN
        RAISE EXCEPTION 'Retrait bloqué : vous devez avoir au moins un filleul ou acheter un produit pour pouvoir retirer.';
      END IF;
    END IF;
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
