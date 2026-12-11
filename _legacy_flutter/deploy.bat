@echo off
echo Building Flutter web...
call flutter build web --release
if errorlevel 1 exit /b 1

echo Copying to public...
for /d %%i in (public\*) do rd /s /q "%%i"
del /q public\* 2>nul
xcopy /s /e /y build\web\* public\

echo Deploying to Vercel...
vercel deploy public --prod --project inventario-eight-lac

echo Done!
