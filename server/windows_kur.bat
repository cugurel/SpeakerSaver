@echo off
REM Konusma Yazici sunucusu - Windows kurulumu (bir kez calistirin)
REM Gereksinim: Python 3.11 (python.org) - kurarken "Add python.exe to PATH" secin.
cd /d %~dp0
py -3.11 -m venv .venv || python -m venv .venv
call .venv\Scripts\activate.bat
python -m pip install --upgrade pip
REM Ekran karti yoksa kucuk CPU surumu torch kurulur:
pip install torch torchaudio --index-url https://download.pytorch.org/whl/cpu
pip install -r requirements.txt
echo.
echo Kurulum tamam. Simdi windows_baslat.bat ile sunucuyu calistirin.
pause
