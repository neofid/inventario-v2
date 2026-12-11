-- Todo se relaciona por Caja chica: un retiro con el concepto "Préstamos socios y tipo de personal" crea la cuenta por cobrar
-- de quien recibe el dinero (con la tasa y el equivalente en USD si salió en pesos), y un ingreso con el concepto
-- "Cobro de préstamos a socios y personal" descuenta de lo que esa persona debe, del préstamo más antiguo al más nuevo.

drop function if exists cxc_interna_prestamo(text, text, date, text, numeric, text, text, text, numeric, numeric, text, integer, text, text, text);

create or replace function trg_cxc_internas_desde_caja() returns trigger
language plpgsql security definer set search_path = public as $$
declare c text := coalesce(NEW.concept, ''); v_person text; v_usd numeric; v_kind text; v_id bigint; v_left numeric; v_take numeric; r record;
begin
  if NEW.cambio_id is not null or NEW.currency not in ('USD', 'COP') then return NEW; end if;
  v_usd := case when NEW.currency = 'USD' then NEW.amount else round(NEW.amount / nullif(NEW.exchange_rate, 0), 2) end;
  if v_usd is null or v_usd <= 0 then return NEW; end if;

  if NEW.type = 'retiro' and (c = 'Préstamos socios y tipo de personal' or c like 'Préstamos socios y tipo de personal · %') then
    v_person := nullif(trim(coalesce(NEW.received_by, '')), '');
    if v_person is null and NEW.received_by_seller_id is not null then select name into v_person from sellers where id = NEW.received_by_seller_id; end if;
    v_person := coalesce(v_person, 'Sin nombre');
    v_kind := case when exists (select 1 from cxc_internas where user_id = NEW.user_id and kind = 'prestamo_socio' and lower(person) = lower(v_person)) then 'prestamo_socio' else 'prestamo_empleado' end;
    insert into cxc_internas (user_id, kind, person, doc_number, issue_date, description, amount, source_method, source_ref, source_currency, source_amount, source_rate, petty_cash_id)
    values (NEW.user_id, v_kind, v_person, NEW.receipt_number, NEW.movement_date, 'Retiro de caja chica N° ' || coalesce(NEW.receipt_number::text, NEW.id::text) || ' · ' || c, v_usd,
            'Caja chica (' || NEW.currency || ')', NEW.receipt_number::text, case when NEW.currency = 'USD' then null else NEW.currency end,
            case when NEW.currency = 'USD' then null else NEW.amount end, case when NEW.currency = 'USD' then null else NEW.exchange_rate end, NEW.id);
  elsif NEW.type = 'ingreso' and (c = 'Cobro de préstamos a socios y personal' or c like 'Cobro de préstamos a socios y personal · %') then
    v_person := nullif(trim(coalesce(NEW.delivered_by, '')), '');
    if v_person is null then return NEW; end if;
    v_left := v_usd;
    for r in select * from cxc_internas where user_id = NEW.user_id and kind in ('prestamo_socio', 'prestamo_empleado') and lower(person) = lower(v_person) and status in ('abierta', 'parcial') order by issue_date, id loop
      exit when v_left <= 0.004;
      v_take := round(least(v_left, r.amount - r.paid_amount), 2);
      insert into cxc_internas_mov (cuenta_id, kind, amount, mov_date, notes, petty_cash_id) values (r.id, 'pago', v_take, NEW.movement_date, 'Cobro por caja chica N° ' || coalesce(NEW.receipt_number::text, NEW.id::text), NEW.id);
      update cxc_internas set paid_amount = paid_amount + v_take, status = case when paid_amount + v_take >= amount - 0.005 then 'cerrada' else 'parcial' end where id = r.id;
      v_left := v_left - v_take;
    end loop;
  end if;
  return NEW;
end $$;

drop trigger if exists trg_cxc_internas_desde_caja on petty_cash_movements;
create trigger trg_cxc_internas_desde_caja after insert on petty_cash_movements for each row execute function trg_cxc_internas_desde_caja();
