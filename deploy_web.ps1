# Script de deploy web - ejecutar desde la carpeta del proyecto
# Uso: .\deploy_web.ps1

$env:ANDROID_HOME = "C:\Android"

Write-Host "Construyendo app web..." -ForegroundColor Cyan
flutter build web --release

Write-Host "Copiando a public/..." -ForegroundColor Cyan
if (Test-Path "public") { Remove-Item -Recurse -Force "public" }
Copy-Item -Recurse "build\web" "public"

Write-Host "Subiendo a GitHub..." -ForegroundColor Cyan
git add public/
git commit -m "Deploy web update $(Get-Date -Format 'yyyy-MM-dd HH:mm')"
git push origin main

Write-Host "Deploy completado. Vercel actualizara en ~1 minuto." -ForegroundColor Green
