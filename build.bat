@echo off
rem ============================================================
rem  Tao file cai dat TA-LiveDub cho Windows.
rem  Bam dup file nay. Lan dau can mang (tai ~250 MB cong cu), mat 5-15 phut.
rem  Ket qua: Output\TA-LiveDub-Setup-3.0.2.exe
rem ============================================================
setlocal
chcp 65001 >nul
cd /d "%~dp0"

set PY_URL=https://github.com/astral-sh/python-build-standalone/releases/download/20261124/cpython-3.12.16%%2B20261124-x86_64-pc-windows-msvc-install_only.tar.gz
set INNO_URL=https://github.com/jrsoftware/issrc/releases/download/is-6_7_4/innosetup-6.7.4.exe

if not exist tools mkdir tools
if not exist build mkdir build

echo.
echo [1/5] Python rieng cho viec dong goi...
if not exist tools\python\python.exe (
  curl -L --fail --retry 3 -o tools\python.tar.gz "%PY_URL%" || goto :fail
  tar -xzf tools\python.tar.gz -C tools || goto :fail
  del tools\python.tar.gz
)

echo.
echo [2/5] Cai thu vien (lan dau mat vai phut)...
if not exist .venv-build\Scripts\python.exe (
  tools\python\python.exe -m venv .venv-build || goto :fail
)
.venv-build\Scripts\python.exe -m pip install --disable-pip-version-check -q -r requirements.txt || goto :fail

echo.
echo [3/5] Tao icon...
.venv-build\Scripts\python.exe -c "from PySide6.QtGui import QGuiApplication, QImage; app=QGuiApplication([]); img=QImage('resources/icon.png').scaled(256,256); assert img.save('build/icon.ico')" || goto :fail

echo.
echo [4/5] Dong goi app (PyInstaller)...
.venv-build\Scripts\python.exe -m PyInstaller --noconfirm --clean TA-LiveDub.spec || goto :fail
rem Giay phep cua app + moi thu vien di kem -> dist\TA-LiveDub\_internal\licenses
.venv-build\Scripts\python.exe scripts\collect_licenses.py || goto :fail

echo.
echo [5/5] Tao file cai dat (Inno Setup)...
if not exist tools\inno\ISCC.exe (
  curl -L --fail --retry 3 -o tools\innosetup.exe "%INNO_URL%" || goto :fail
  tools\innosetup.exe /VERYSILENT /SUPPRESSMSGBOXES /NORESTART /CURRENTUSER /NOICONS /DIR="%~dp0tools\inno" || goto :fail
  del tools\innosetup.exe
)
tools\inno\ISCC.exe /Q installer.iss || goto :fail

echo.
echo ============================================================
echo  XONG! File cai dat nam o:
for %%f in (Output\TA-LiveDub-Setup-*.exe) do echo    %~dp0%%f
echo  Gui file .exe nay sang may Windows khac de cai nhu phan mem binh thuong.
echo ============================================================
start "" explorer "%~dp0Output"
pause
exit /b 0

:fail
echo.
echo ************************************************************
echo  CO LOI o buoc tren. Chup man hinh cua so nay gui cho Claude.
echo ************************************************************
pause
exit /b 1
