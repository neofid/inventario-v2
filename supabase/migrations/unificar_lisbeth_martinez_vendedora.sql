-- "Lisbeth Martinez Villamizar" (guardada en cash_people como "Otro") es la misma persona que la
-- vendedora id 5 "Lisbeth Martinez": los movimientos de caja chica que quedaron con su nombre como
-- texto libre pasan a referenciar directamente a la vendedora, y se quita la entrada duplicada del catálogo.
do $$
declare v_user uuid;
begin
  select user_id into v_user from sellers where id = 5;

  update petty_cash_movements
    set delivered_by = null, delivered_by_seller_id = 5
    where user_id = v_user and delivered_by_seller_id is null and delivered_by is not null
      and upper(trim(delivered_by)) in ('LISBETH MARTINEZ', 'LISBETH MARTINEZ VILLAMIZAR');

  update petty_cash_movements
    set received_by = null, received_by_seller_id = 5
    where user_id = v_user and received_by_seller_id is null and received_by is not null
      and upper(trim(received_by)) in ('LISBETH MARTINEZ', 'LISBETH MARTINEZ VILLAMIZAR');

  delete from cash_people where user_id = v_user and lower(name) = lower('Lisbeth Martinez Villamizar');
end $$;
