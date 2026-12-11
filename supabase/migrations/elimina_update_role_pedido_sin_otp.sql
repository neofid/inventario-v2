-- Quedaban dos versiones de update_role_pedido conviviendo (sobrecarga por firma distinta): la que usa la
-- app de verdad (con p_code_id, pide código OTP a Oficina para aplicar un descuento) y una más vieja sin ese
-- parámetro, que no pide código. Nadie la llama (la app siempre manda p_code_id), pero se elimina para que no
-- quede ese hueco si alguna vez algo la invoca directo.
DROP FUNCTION IF EXISTS public.update_role_pedido(integer, integer, text, text, text, numeric, jsonb, text, integer, text, text);
