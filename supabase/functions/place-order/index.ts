import { serve } from 'https://deno.land/std@0.168.0/http/server.ts'
import { createClient } from 'https://esm.sh/@supabase/supabase-js@2'

const corsHeaders = {
  'Access-Control-Allow-Origin': '*',
  'Access-Control-Allow-Headers': 'authorization, x-client-info, apikey, content-type',
}

serve(async (req) => {
  if (req.method === 'OPTIONS') {
    return new Response('ok', { headers: corsHeaders })
  }

  try {
    const { userId, clientName, clientRif, clientPhone, clientEmail, clientId, total, notes, items } = await req.json()

    const supabase = createClient(
      Deno.env.get('SUPABASE_URL')!,
      Deno.env.get('SUPABASE_SERVICE_ROLE_KEY')!,
    )

    // Insertar pedido con service role (bypasea RLS)
    const { data: row, error: pedidoErr } = await supabase
      .from('pedidos')
      .insert({
        user_id: userId,
        client_name: clientName,
        client_rif: clientRif,
        client_phone: clientPhone,
        client_email: clientEmail,
        client_id: clientId,
        status: 'pending',
        total,
        notes,
      })
      .select()
      .single()

    if (pedidoErr) throw new Error(pedidoErr.message)

    const pedidoId = row.id

    // Insertar items
    for (const item of items ?? []) {
      const { error: itemErr } = await supabase.from('pedido_items').insert({
        pedido_id: pedidoId,
        product_id: item.productId,
        product_name: item.productName,
        product_sku: item.productSku,
        quantity: item.quantity,
        unit_price: item.unitPrice,
      })
      if (itemErr) throw new Error(itemErr.message)
    }

    // Llamar push notification en background (no bloqueante)
    supabase.functions.invoke('push-notification', {
      body: { userId, pedidoId, clientName, total: String(total) },
    }).catch(() => {})

    return new Response(JSON.stringify({ id: pedidoId, ...row }), {
      headers: { ...corsHeaders, 'Content-Type': 'application/json' },
    })
  } catch (e) {
    return new Response(JSON.stringify({ error: String(e) }), {
      status: 500,
      headers: { ...corsHeaders, 'Content-Type': 'application/json' },
    })
  }
})
