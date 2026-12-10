@echo off
REM Konusma Yazici sunucusunu baslatir (port 8000).
cd /d %~dp0
call .venv\Scripts\activate.bat

REM --- Ayarlar ---
set WHISPER_MODEL=large-v3-turbo
set LANGUAGE=tr
REM Sunucuyu internete aciyorsaniz bir anahtar belirleyin ve uygulamaya da girin:
REM set API_KEY=gizli-bir-anahtar

REM Ilk calistirmada Windows guvenlik duvarinda 8000 portunu acar (yonetici gerekir):
netsh advfirewall firewall show rule name="KonusmaYazici" >nul 2>&1 || netsh advfirewall firewall add rule name="KonusmaYazici" dir=in action=allow protocol=TCP localport=8000

uvicorn app:app --host 0.0.0.0 --port 8000
pause
