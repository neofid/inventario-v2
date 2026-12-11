Write-Host "=== Limpiando copias viejas del programa ===" -ForegroundColor Cyan
# Cada publicacion renombra main.dart.js a main.<codigo>.js y flutter nunca borra las anteriores: se habian juntado 429 copias (3,6 GB)
# que el compilador, el antivirus y Vercel recorrian en cada publicacion. Se borran antes de compilar (la carpeta se regenera sola).
Get-ChildItem "$PWD\build\web" -Filter "main.*.js" -ErrorAction SilentlyContinue | Remove-Item -Force -ErrorAction SilentlyContinue

Write-Host "=== Compilando Flutter Web ===" -ForegroundColor Cyan
# El compilador de Flutter a veces queda esperando una conexion de red que ya se cerro (se queda minutos sin avanzar).
# Se evita: sin telemetria, sin revisar paquetes por la red (--no-pub) y sin la prueba de wasm (--no-wasm-dry-run).
# Ademas hay un vigilante: si pasan 6 minutos sin terminar, se cierra todo el proceso y se reintenta una vez.
$env:FLUTTER_SUPPRESS_ANALYTICS = "true"
$env:PUB_ENVIRONMENT = "flutter_cli:build"
$buildArgs = "build web --release --pwa-strategy=none --no-web-resources-cdn --no-pub --no-wasm-dry-run"
$mainOut = "$PWD\build\web\index.html"  # flutter siempre lo reescribe al terminar de compilar
$built = $false
for ($try = 1; $try -le 2 -and -not $built; $try++) {
    $start = Get-Date
    $proc = Start-Process -FilePath "cmd.exe" -ArgumentList "/c flutter $buildArgs" -NoNewWindow -PassThru
    $null = $proc.Handle  # asi PowerShell conserva el codigo de salida
    if ($proc.WaitForExit(360000)) {
        $proc.WaitForExit()  # sin limite: asi PowerShell llena el codigo de salida (con WaitForExit(ms) queda vacio)
        # solo vale el codigo de salida 0: index.html se reescribe aunque la compilacion falle, asi que no prueba nada
        $built = ($proc.ExitCode -eq 0) -and (Test-Path "$PWD\build\web\main.dart.js")
        Write-Host "Codigo de salida del compilador: $($proc.ExitCode) -> $(if ($built) { 'bien' } else { 'error' })"
        if (-not $built) { Write-Host "El compilador termino con error (intento $try)" -ForegroundColor Red; break }
    } else {
        Write-Host "El compilador se trabo (intento $try): se cierra y se reintenta" -ForegroundColor Yellow
        & taskkill /PID $proc.Id /T /F | Out-Null
        # si alcanzo a terminar de escribir el resultado, se puede seguir con lo ya compilado
        if ((Test-Path "$PWD\build\web\main.dart.js") -and ((Get-Item "$PWD\build\web\main.dart.js").LastWriteTime -gt $start)) { $built = $true; Write-Host "El resultado ya estaba completo: se continua" -ForegroundColor Green }
    }
}
if (-not $built) { Write-Host "Error en build: NO se publica nada, la version anterior sigue activa" -ForegroundColor Red; exit 1 }

Write-Host "=== Copiando funciones serverless ===" -ForegroundColor Cyan
if (Test-Path "$PWD\web\api") {
    Copy-Item -Path "$PWD\web\api" -Destination "$PWD\build\web\api" -Recurse -Force
}

if (Test-Path "$PWD\web\catalogo") {
    New-Item -ItemType Directory -Force "$PWD\build\web\catalogo" | Out-Null
    Copy-Item -Path "$PWD\web\catalogo\*" -Destination "$PWD\build\web\catalogo" -Force
}

Write-Host "=== Versionando main.dart.js (cache permanente en el navegador) ===" -ForegroundColor Cyan
# El programa pesa ~2 MB: con el nombre fijo el navegador debe preguntar al servidor en cada recarga. Con el nombre segun su
# contenido se guarda para siempre y solo se vuelve a bajar cuando cambia (index.html y flutter_bootstrap.js siguen sin cache).
$mainJs = "$PWD\build\web\main.dart.js"
$hash = (Get-FileHash $mainJs -Algorithm SHA256).Hash.Substring(0, 10).ToLower()
$mainNew = "main.$hash.js"
Rename-Item $mainJs $mainNew
foreach ($f in @("flutter_bootstrap.js", "index.html")) {
    $path = "$PWD\build\web\$f"
    $txt = [System.IO.File]::ReadAllText($path)
    [System.IO.File]::WriteAllText($path, $txt.Replace("main.dart.js", $mainNew), [System.Text.UTF8Encoding]::new($false))
}
Write-Host "main.dart.js -> $mainNew"
# el navegador empieza a bajar el programa desde que lee index.html, sin esperar a flutter_bootstrap.js (un viaje menos en la primera carga)
$idxPath = "$PWD\build\web\index.html"
$idx = [System.IO.File]::ReadAllText($idxPath)
if ($idx -notmatch 'rel="preload" href="main\.') {
    $idx = $idx.Replace("</head>", "  <link rel=`"preload`" href=`"$mainNew`" as=`"script`">`n</head>")
    [System.IO.File]::WriteAllText($idxPath, $idx, [System.Text.UTF8Encoding]::new($false))
}

Write-Host "=== Aplicando headers de cache ===" -ForegroundColor Cyan
$vercelJson = '{"rewrites":[{"source":"/c/:userId","destination":"/api/c/:userId"},{"source":"/seguimiento/:token","destination":"/seguimiento.html"},{"source":"/verificar/:token","destination":"/verificar.html"},{"source":"/baja/:token","destination":"/baja.html"},{"source":"/invite/:token","destination":"/invite.html"}],"headers":[{"source":"/index.html","headers":[{"key":"Cache-Control","value":"no-store"}]},{"source":"/flutter_bootstrap.js","headers":[{"key":"Cache-Control","value":"no-store"}]},{"source":"/flutter_service_worker.js","headers":[{"key":"Cache-Control","value":"no-store"}]},{"source":"/main.:hash.js","headers":[{"key":"Cache-Control","value":"public, max-age=31536000, immutable"}]},{"source":"/canvaskit/(.*)","headers":[{"key":"Cache-Control","value":"public, max-age=3600, must-revalidate"}]},{"source":"/assets/(.*)","headers":[{"key":"Cache-Control","value":"public, max-age=86400, stale-while-revalidate=604800"}]},{"source":"/icons/(.*)","headers":[{"key":"Cache-Control","value":"public, max-age=86400, stale-while-revalidate=604800"}]}]}'
[System.IO.File]::WriteAllText("$PWD\build\web\vercel.json", $vercelJson, [System.Text.UTF8Encoding]::new($false))

Write-Host "=== Desplegando a Vercel ===" -ForegroundColor Cyan
$tokenFile = "$env:APPDATA\inventario-deploy\token.txt"
if (-not (Test-Path $tokenFile)) {
    Write-Host "ERROR: Token no encontrado en $tokenFile" -ForegroundColor Red; exit 1
}
$env:VERCEL_TOKEN = (Get-Content $tokenFile -Raw).Trim()
$env:VERCEL_ORG_ID = "team_hJvfpY2JrSjXwMEvnPFnrrXx"
$env:VERCEL_PROJECT_ID = "prj_T732HspDNe7HI6MRz0k1Pomf52mK"

vercel deploy build/web --prod --yes 2>&1 | Write-Host

$env:VERCEL_TOKEN = $null
$env:VERCEL_ORG_ID = $null
$env:VERCEL_PROJECT_ID = $null

Write-Host "Listo: https://diservenca-app.vercel.app" -ForegroundColor Green
