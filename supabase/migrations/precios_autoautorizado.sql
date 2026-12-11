CREATE OR REPLACE FUNCTION public.precio_self_authorized() RETURNS boolean LANGUAGE sql STABLE SECURITY DEFINER SET search_path TO 'public' AS $f$
  SELECT EXISTS (SELECT 1 FROM otp_approvers a JOIN role_ctx ra ON ra.target_user_id = a.target_user_id AND ra.account_id = auth.uid() AND ra.active
                 WHERE a.criterion = 'precio' AND a.account_id = auth.uid()) $f$;
GRANT EXECUTE ON FUNCTION public.precio_self_authorized() TO authenticated;
