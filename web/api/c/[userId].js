// Función servidor de Vercel: sirve la app real (Flutter web) directamente
// en /c/:userId, pero con las metaetiquetas Open Graph propias de cada
// empresa (nombre, logo) para que la vista previa al compartir el enlace
// por WhatsApp/Facebook/etc. muestre esos datos.
//
// A diferencia de un redirect, esta URL NO cambia en la barra de
// direcciones: si el cliente la guarda en marcadores o la comparte desde
// ahí, sigue siendo el mismo enlace con vista previa correcta.
//
// Cada empresa se consulta por separado a Supabase usando el userId de la URL.

const SUPABASE_URL = 'https://buivmfbeycazvxwbiwuy.supabase.co';
const SUPABASE_ANON_KEY =
  'eyJhbGciOiJIUzI1NiIsInR5cCI6IkpXVCJ9.eyJpc3MiOiJzdXBhYmFzZSIsInJlZiI6ImJ1aXZtZmJleWNhenZ4d2Jpd3V5Iiwicm9sZSI6ImFub24iLCJpYXQiOjE3OTIyNTAzODgsImV4cCI6MjEwNzgyNjM4OH0.-PNCXYHsvQ4onvdh0JjxSwvUklIsWKo-MK0O7edrKIE';
const APP_URL = 'https://app.diservenca.com';
const DEFAULT_IMAGE = `${APP_URL}/icons/Icon-512.png`;

function escapeHtml(value) {
  return String(value)
    .replace(/&/g, '&amp;')
    .replace(/</g, '&lt;')
    .replace(/>/g, '&gt;')
    .replace(/"/g, '&quot;');
}

module.exports = async (req, res) => {
  const userId = req.query.userId;

  if (!userId || typeof userId !== 'string') {
    res.status(400).send('Falta el identificador de la empresa.');
    return;
  }

  let companyName = 'Catálogo de productos';
  let imageUrl = DEFAULT_IMAGE;

  try {
    const resp = await fetch(
      `${SUPABASE_URL}/rest/v1/user_settings?user_id=eq.${encodeURIComponent(userId)}&select=company_name,company_logo_url`,
      {
        headers: {
          apikey: SUPABASE_ANON_KEY,
          Authorization: `Bearer ${SUPABASE_ANON_KEY}`,
        },
      }
    );
    if (resp.ok) {
      const rows = await resp.json();
      const row = Array.isArray(rows) ? rows[0] : null;
      if (row) {
        if (row.company_name && row.company_name.trim()) {
          companyName = row.company_name.trim();
        }
        if (row.company_logo_url && row.company_logo_url.trim()) {
          imageUrl = row.company_logo_url.trim();
        }
      }
    }
  } catch (err) {
    // Si falla la consulta, se sirve con los valores por defecto en vez de
    // romper el enlace.
  }

  const pageUrl = `${APP_URL}/c/${encodeURIComponent(userId)}`;
  const title = escapeHtml(companyName);
  const description = `Ver el catálogo de productos de ${companyName}`;
  const image = escapeHtml(imageUrl);
  const url = escapeHtml(pageUrl);

  // Cascarón real de la app (igual al index.html de Flutter web), con las
  // metaetiquetas reemplazadas por las de esta empresa. base href="/" hace
  // que las rutas relativas (flutter_bootstrap.js, manifest.json, íconos)
  // sigan resolviendo bien aunque la URL visible sea "/c/<id>".
  const html = `<!DOCTYPE html>
<html>
<head>
  <base href="/">
  <meta charset="UTF-8">
  <meta content="IE=Edge" http-equiv="X-UA-Compatible">
  <meta name="description" content="${escapeHtml(description)}">

  <meta name="mobile-web-app-capable" content="yes">
  <meta name="apple-mobile-web-app-status-bar-style" content="black">
  <meta name="apple-mobile-web-app-title" content="${title}">
  <link rel="apple-touch-icon" href="icons/Icon-192.png">

  <meta property="og:title" content="${title}">
  <meta property="og:description" content="${escapeHtml(description)}">
  <meta property="og:image" content="${image}">
  <meta property="og:type" content="website">
  <meta property="og:url" content="${url}">
  <meta name="twitter:card" content="summary">
  <meta name="twitter:title" content="${title}">
  <meta name="twitter:image" content="${image}">

  <link rel="icon" type="image/png" href="favicon.png"/>

  <title>${title}</title>
  <link rel="manifest" href="manifest.json">
</head>
<body>
  <script src="flutter_bootstrap.js" async></script>
</body>
</html>`;

  res.setHeader('Content-Type', 'text/html; charset=utf-8');
  res.setHeader('Cache-Control', 'public, s-maxage=120, stale-while-revalidate=300');
  res.status(200).send(html);
};
