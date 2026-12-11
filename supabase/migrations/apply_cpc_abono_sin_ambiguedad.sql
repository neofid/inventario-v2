-- apply_cpc_abono tenia dos versiones (3 parametros, y 4 con p_method con valor por
-- defecto). Eso vuelve ambigua cualquier llamada con exactamente 3 argumentos posicionales
-- -- Postgres no puede decidir cual de las dos usar y lanza "function apply_cpc_abono(bigint,
-- numeric, text) is not unique". Asi fallaba, en silencio (el error se atrapaba y solo se
-- mostraba una notificacion que nadie vio), la emision automatica de la nota de credito de
-- una devolucion (_emit_nc_core la llama con 3 argumentos) desde que se agrego la version de
-- 4 parametros el 2026-12-02. Se elimina la version vieja de 3 parametros: su comportamiento
-- es identico al de la nueva con p_method en NULL, asi que todas las llamadas con 3
-- argumentos (notas de credito, cobranza en transito, etc.) quedan resueltas sin cambiar nada.
DROP FUNCTION IF EXISTS public.apply_cpc_abono(bigint, numeric, text);
