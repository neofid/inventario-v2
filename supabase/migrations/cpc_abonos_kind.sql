-- Los abonos de cuentas por cobrar distinguen un cobro real de una devolución (nota de crédito):
-- la devolución baja el saldo de la factura, pero no cuenta como dinero cobrado por el vendedor.
alter table cpc_abonos add column if not exists kind text not null default 'pago';
alter table cpc_abonos drop constraint if exists cpc_abonos_kind_check;
alter table cpc_abonos add constraint cpc_abonos_kind_check check (kind in ('pago','devolucion'));
