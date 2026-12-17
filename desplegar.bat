@echo off
rem ============================================================================
rem  TFGBoost - despliegue con Docker
rem
rem  Uso:  desplegar.bat            (pregunta si arrancar todo o solo la app)
rem        desplegar.bat completo   (aplicacion + Ollama con modelos locales)
rem        desplegar.bat app        (solo la aplicacion: reglas, OpenRouter, Claude)
rem        desplegar.bat config     (solo prepara .env, sin arrancar nada)
rem
rem  La clave de OpenRouter se pide si no esta en .env. Tambien se puede pasar
rem  en la variable de entorno OPENROUTER_API_KEY antes de ejecutar el script.
rem ============================================================================
setlocal EnableExtensions EnableDelayedExpansion
chcp 65001 >nul
cd /d "%~dp0"

echo.
echo  ==== TFGBoost: despliegue con Docker ====
echo.

rem ---------------------------------------------------------------- 1. Docker
where docker >nul 2>&1
if errorlevel 1 (
    echo [ERROR] No se encuentra Docker. Instala Docker Desktop: https://www.docker.com/products/docker-desktop/
    goto :fail
)
call :docker_ready
if not errorlevel 1 goto :docker_ok
if not exist "%ProgramFiles%\Docker\Docker\Docker Desktop.exe" (
    echo [ERROR] El motor de Docker no responde. Arranca Docker y vuelve a ejecutar este script.
    goto :fail
)
echo Docker no esta en marcha: arrancando Docker Desktop ^(puede tardar un par de minutos^)...
start "" "%ProgramFiles%\Docker\Docker\Docker Desktop.exe"
set /a tries=0
:wait_docker
call :pause_seconds 5
set /a tries+=1
call :docker_ready
if not errorlevel 1 goto :docker_ok
if !tries! GEQ 60 (
    echo [ERROR] Docker no arranco en 5 minutos.
    goto :fail
)
goto :wait_docker
:docker_ok
echo [OK] Docker en marcha.

rem ---------------------------------------------------------------- 2. .env
if not exist ".env" (
    if not exist ".env.example" (
        echo [ERROR] No existe .env ni .env.example en %CD%.
        goto :fail
    )
    copy /y ".env.example" ".env" >nul
    echo [OK] Creado .env a partir de .env.example.
) else (
    echo [OK] Se usa el .env existente.
)

rem Variables de Docker (solo se anaden si faltan; no se cambian las existentes).
call :env_default TFGBOOST_PORT 8000
call :env_default OLLAMA_PULL_MODELS qwen3:8b
call :env_default OLLAMA_VERSION 0.18.0
call :env_default OLLAMA_PORT 11435

rem ---------------------------------------------------------------- 3. OpenRouter
call :env_set TFGBOOST_OPENROUTER_ENABLED true
call :env_get OPENROUTER_API_KEY
if defined ENV_VALUE (
    echo [OK] Clave de OpenRouter ya presente en .env ^(se conserva^).
) else (
    if defined OPENROUTER_API_KEY (
        set "OR_KEY=%OPENROUTER_API_KEY%"
    ) else (
        echo.
        echo Introduce tu clave de OpenRouter ^(sk-or-...^). No se mostrara al escribirla.
        echo Deja vacio y pulsa Intro para configurarla mas tarde en .env.
        for /f "usebackq delims=" %%K in (`powershell -NoProfile -Command "$s = Read-Host 'Clave' -AsSecureString; [Runtime.InteropServices.Marshal]::PtrToStringAuto([Runtime.InteropServices.Marshal]::SecureStringToBSTR($s))"`) do set "OR_KEY=%%K"
    )
    if defined OR_KEY (
        call :env_set OPENROUTER_API_KEY "!OR_KEY!"
        set "OR_KEY="
        echo [OK] Clave de OpenRouter guardada en .env.
    ) else (
        echo [AVISO] Sin clave de OpenRouter: sus modelos apareceran como "no disponible" hasta que la anadas a .env.
    )
)

rem ---------------------------------------------------------------- 4. Modo
set "MODE=%~1"
if /i "%MODE%"=="config" (
    echo.
    echo [OK] .env preparado. No se ha arrancado nada ^(modo config^).
    endlocal
    exit /b 0
)
if /i "%MODE%"=="completo" goto :mode_ok
if /i "%MODE%"=="app" goto :mode_ok
echo.
echo  C = Completo: aplicacion + modelos locales ^(Ollama; la primera vez descarga unos 5 GB y necesita ~8 GB de memoria en Docker^)
echo  A = Solo la aplicacion ^(reglas, OpenRouter y Claude^)
choice /c CA /n /m "Elige [C/A]: "
if errorlevel 2 (set "MODE=app") else (set "MODE=completo")
:mode_ok

rem ---------------------------------------------------------------- 5. Arranque
echo.
if /i "%MODE%"=="app" (
    echo Construyendo y arrancando la aplicacion...
    docker compose up -d --build tfgboost
) else (
    echo Construyendo y arrancando aplicacion + Ollama...
    docker compose up -d --build
)
if errorlevel 1 (
    echo [ERROR] docker compose ha fallado. Revisa los mensajes anteriores.
    echo         Si el puerto esta ocupado ^(p. ej. por un uvicorn local^), cambia TFGBOOST_PORT en .env.
    goto :fail
)

rem ---------------------------------------------------------------- 6. Espera y navegador
call :env_get TFGBOOST_PORT
set "PORT=!ENV_VALUE!"
if not defined PORT set "PORT=8000"
for /f "delims=" %%C in ('docker compose ps -q tfgboost') do set "CID=%%C"
echo Esperando a que la aplicacion este lista...
set /a tries=0
:wait_app
set "HEALTH="
for /f "delims=" %%H in ('docker inspect --format "{{.State.Health.Status}}" !CID! 2^>nul') do set "HEALTH=%%H"
if "!HEALTH!"=="healthy" goto :app_ok
set /a tries+=1
if !tries! GEQ 40 (
    echo [AVISO] La aplicacion aun no responde. Mira los registros: docker compose logs tfgboost
    goto :summary
)
call :pause_seconds 3
goto :wait_app
:app_ok
echo [OK] Aplicacion lista en http://localhost:!PORT!
start "" "http://localhost:!PORT!"

:summary
echo.
docker compose ps
echo.
if /i "%MODE%"=="completo" (
    echo Los modelos locales se descargan en segundo plano la primera vez. Progreso:
    echo     docker compose logs -f ollama-models
)
echo Registros:  docker compose logs -f tfgboost
echo Parar:      docker compose down     ^(los datos y modelos se conservan^)
echo.
endlocal
exit /b 0

:fail
echo.
echo El despliegue no se ha completado.
endlocal
pause
exit /b 1

rem ============================================================================
rem  Subrutinas
rem ============================================================================

:docker_ready
rem Devuelve 0 si el motor de Docker responde con una version.
set "DV="
for /f "delims=" %%V in ('docker info --format "{{.ServerVersion}}" 2^>nul') do set "DV=%%V"
if not defined DV exit /b 1
if "%DV%"=="<no value>" exit /b 1
exit /b 0

:env_get
rem ENV_VALUE = valor de la variable %1 en .env (vacio si no existe o no tiene valor).
set "ENV_VALUE="
for /f "usebackq tokens=1,* delims==" %%A in (`findstr /b /c:"%~1=" ".env"`) do set "ENV_VALUE=%%B"
exit /b 0

:env_set
rem Fija %1=%2 en .env: sustituye la linea si existe (activa o comentada) o la anade.
rem Se escribe en UTF-8 sin BOM para que Docker y python-dotenv lean bien la primera variable.
set "EV_NAME=%~1"
set "EV_VALUE=%~2"
powershell -NoProfile -Command ^
  "$p = Join-Path (Get-Location) '.env'; $n = $env:EV_NAME; $v = $env:EV_VALUE;" ^
  "$lines = @(Get-Content -LiteralPath $p -Encoding UTF8);" ^
  "$rx = '^\s*#?\s*' + [regex]::Escape($n) + '=';" ^
  "$i = -1; for ($k = 0; $k -lt $lines.Count; $k++) { if ($lines[$k] -match $rx) { $i = $k; break } };" ^
  "if ($i -ge 0) { $lines[$i] = $n + '=' + $v } else { $lines += ($n + '=' + $v) };" ^
  "[IO.File]::WriteAllLines($p, [string[]]$lines, (New-Object Text.UTF8Encoding $false))"
if errorlevel 1 (
    echo [ERROR] No se pudo escribir %~1 en .env.
    exit /b 1
)
exit /b 0

:env_default
rem Anade %1=%2 solo si %1 no existe todavia en .env.
findstr /b /c:"%~1=" ".env" >nul 2>&1
if errorlevel 1 call :env_set %1 %2
exit /b 0

:pause_seconds
rem Espera %1 segundos (ping funciona tambien sin consola interactiva, a diferencia de timeout).
set /a PS_N=%~1+1
ping -n %PS_N% 127.0.0.1 >nul
exit /b 0
