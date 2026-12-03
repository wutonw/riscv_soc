@echo off
setlocal
set "MUL_TEST_ROOT=%~dp0.."
if exist "%MUL_TEST_ROOT%\.venv\Scripts\python.exe" (
    "%MUL_TEST_ROOT%\.venv\Scripts\python.exe" "%~dp0mul_dsp_stress\run.py" %*
) else (
    python "%~dp0mul_dsp_stress\run.py" %*
)
exit /b %errorlevel%
