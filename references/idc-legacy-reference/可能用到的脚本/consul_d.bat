@echo off
chcp 65001 > nul
setlocal enabledelayedexpansion
echo.
echo ==============================
echo     Consul 服务注销工具
echo ==============================
echo.

:SELECT_ENV
set /p ENV_CHOICE=q退出:

REM 根据用户选择设置 HOST
if "%ENV_CHOICE%"=="fws" (
    set HOST=fws-consul-ui.fws.svc.cloudcs.bt:8500
) else if "%ENV_CHOICE%"=="fat" (
    set HOST=fat-consul-ui.fat.svc.cloudcs.bt:8500
) else if "%ENV_CHOICE%"=="uat" (
    set HOST=consul-headless.uat.svc.cloudcs.bt:8500
) else if "%ENV_CHOICE%"=="prod" (
    set HOST=consul1.prod.server.bt:8500
) else if "%ENV_CHOICE%"=="cz" (
    set HOST=consul.ng.cz.com
) else if "%ENV_CHOICE%"=="q" (
    pause
    exit /b
) else (
    echo 无效的选项，请输入 fws fat uat prod
    echo.
    goto SELECT_ENV
)

::echo Host 地址: %HOST%

:: 提示用户输入 Service ID
set /p SERVICE_ID=Service ID:

:: 检查是否输入了 Service ID
if "%SERVICE_ID%"=="" (
    echo Service ID 不能为空，请重新运行脚本。
    pause
    exit /b
)

set /a retry_count=20
:retry
echo 正在注销服务(%retry_count%)...
set /a retry_count-=1

:: 执行 cURL 命令，并检查其返回值

for /f "tokens=*" %%i in ('curl --request PUT http://%HOST%/v1/agent/service/deregister/%SERVICE_ID% 2^>^&1') do set "output=%%i"
echo %output% | findstr /b "Unknown service ID" >nul
if %errorlevel%==0 (
    echo 服务注销失败，%output%
	if %retry_count%==0 (
		echo 达最大重试次数。
        goto newstart
    ) else (
		timeout /t 1 >nul
		goto retry
	)
) else (
    echo 服务注销成功！
	goto newstart
)


:newstart
echo.
echo ========================================================================
echo.
goto SELECT_ENV