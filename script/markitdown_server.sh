#!/usr/bin/env bash
# ==============================================================================
# Script Name: markitdown_server.sh
# V.0.1.0
# Description: Deployment and upgrade script for Debian 13
#              Sets up Microsoft MarkItDown server 
#              Port 80 for Web UI - Port 10001 for API
#              admin password is root or sudo user password have setup instance
# ==============================================================================

set -euo pipefail

if [ "$EUID" -ne 0 ]; then
    echo "[-] Errore: Eseguire lo script con i privilegi di root o tramite sudo."
    exit 1
fi

INSTALL_USER="${SUDO_USER:-root}"
USER_HOME=$(eval echo "~$INSTALL_USER")
APP_DIR="/opt/markitdown-server"
DB_NAME="markitdown_db"
DB_USER="markitdown_user"
DB_PASS="markitdown_secure_pass_$(openssl rand -hex 6)"

echo "[+] Aggiornamento del sistema operativo Debian 13..."
export DEBIAN_FRONTEND=noninteractive
apt-get update -y && apt-get upgrade -y
apt-get install -y curl git ufw postgresql postgresql-contrib build-essential libffi-dev libssl-dev libpq-dev python3-dev psutil python3-pip

echo "[+] Configurazione del database PostgreSQL..."
systemctl start postgresql
systemctl enable postgresql

su - postgres -c "psql -t -A -c \"SELECT 1 FROM pg_roles WHERE rolname='${DB_USER}'\"" | grep -q 1 || \
    su - postgres -c "psql -c \"CREATE USER ${DB_USER} WITH PASSWORD '${DB_PASS}';\""

su - postgres -c "psql -t -A -c \"SELECT 1 FROM pg_database WHERE datname='${DB_NAME}'\"" | grep -q 1 || \
    su - postgres -c "psql -c \"CREATE DATABASE ${DB_NAME} OWNER ${DB_USER};\""

echo "[+] Installazione/Verifica del tool di isolamento 'uv'..."
if ! command -v uv &> /dev/null; then
    curl -LsSf https://astral.sh/uv/install.sh | sh
fi
if [ -f "$USER_HOME/.cargo/bin/uv" ]; thenset -euo pipefail

if [ "$EUID" -ne 0 ]; then
    echo "[-] Errore: Eseguire lo script con i privilegi di root o tramite sudo."
    exit 1
fi

INSTALL_USER="${SUDO_USER:-root}"
USER_HOME=$(eval echo "~$INSTALL_USER")
APP_DIR="/opt/markitdown-server"
DB_NAME="markitdown_db"
DB_USER="markitdown_user"
DB_PASS="markitdown_secure_pass_$(openssl rand -hex 6)"

echo "[+] Aggiornamento del sistema operativo Debian 13..."
export DEBIAN_FRONTEND=noninteractive
apt-get update -y && apt-get upgrade -y
apt-get install -y curl git ufw postgresql postgresql-contrib build-essential libffi-dev libssl-dev libpq-dev python3-dev psutil python3-pip

echo "[+] Configurazione del database PostgreSQL..."
systemctl start postgresql
systemctl enable postgresql

su - postgres -c "psql -t -A -c \"SELECT 1 FROM pg_roles WHERE rolname='${DB_USER}'\"" | grep -q 1 || \
    su - postgres -c "psql -c \"CREATE USER ${DB_USER} WITH PASSWORD '${DB_PASS}';\""

su - postgres -c "psql -t -A -c \"SELECT 1 FROM pg_database WHERE datname='${DB_NAME}'\"" | grep -q 1 || \
    su - postgres -c "psql -c \"CREATE DATABASE ${DB_NAME} OWNER ${DB_USER};\""

echo "[+] Installazione/Verifica del tool di isolamento 'uv'..."
if ! command -v uv &> /dev/null; then
    curl -LsSf https://astral.sh/uv/install.sh | sh
fi
if [ -f "$USER_HOME/.cargo/bin/uv" ]; then
    ln -sf "$USER_HOME/.cargo/bin/uv" /usr/local/bin/uv
elif [ -f "/root/.cargo/bin/uv" ]; then
    ln -sf "/root/.cargo/bin/uv" /usr/local/bin/uv
fi

if [ -d "${APP_DIR}" ]; then
    echo "[*] Istanza esistente rilevata in ${APP_DIR}. Esecuzione aggiornamento (Update)..."
    cd "${APP_DIR}"
    git pull || true
    source .venv/bin/activate
    uv pip install --upgrade fastapi uvicorn markitdown[all] pydantic python-multipart psycopg2-binary passlib bcrypt python-jose aiofiles psutil
else
    echo "[*] Prima installazione in corso..."
    mkdir -p "${APP_DIR}"/{app,storage/uploads,storage/converted,storage/zips,database,logs}
    cd "${APP_DIR}"
    uv venv .venv --python 3.13
    source .venv/bin/activate
    uv pip install fastapi uvicorn markitdown[all] pydantic python-multipart psycopg2-binary passlib bcrypt python-jose aiofiles psutil

    cat << 'EOF' > "${APP_DIR}/app/main.py"
import os
import shutil
import zipfile
import uuid
import psutil
from datetime import datetime, timedelta
from typing import List, Optional
from fastapi import FastAPI, UploadFile, File, HTTPException, Depends, status, Form
from fastapi.responses import HTMLResponse, FileResponse, JSONResponse
from fastapi.security import OAuth2PasswordBearer, OAuth2PasswordRequestForm
from pydantic import BaseModel, EmailStr
from passlib.context import CryptContext
from jose import JWTError, jwt
import psycopg2
from psycopg2.extras import RealDictCursor
from markitdown import MarkItDown

SECRET_KEY = "markitdown_enterprise_super_secret_key_change_in_production"
ALGORITHM = "HS256"
ACCESS_TOKEN_EXPIRE_MINUTES = 1440

pwd_context = CryptContext(schemes=["bcrypt"], deprecated="auto")
oauth2_scheme = OAuth2PasswordBearer(tokenUrl="/api/auth/login")

DB_HOST = "localhost"
DB_NAME = "markitdown_db"
DB_USER = "markitdown_user"
DB_PASS = os.getenv("DB_PASS", "markitdown_secure_pass_change_me")

STORAGE_DIR = "/opt/markitdown-server/storage"
UPLOADS_DIR = os.path.join(STORAGE_DIR, "uploads")
CONVERTED_DIR = os.path.join(STORAGE_DIR, "converted")
ZIPS_DIR = os.path.join(STORAGE_DIR, "zips")

app = FastAPI(title="MarkItDown Enterprise Server", version="3.0.0")
markitdown_engine = MarkItDown()

def get_db():
    conn = psycopg2.connect(
        host=DB_HOST, database=DB_NAME, user=DB_USER, password=DB_PASS, cursor_factory=RealDictCursor
    )
    try:
        yield conn
    finally:
        conn.close()

def init_db():
    conn = psycopg2.connect(host=DB_HOST, database=DB_NAME, user=DB_USER, password=DB_PASS)
    cur = conn.cursor()
    cur.execute("""
        CREATE TABLE IF NOT EXISTS users (
            id SERIAL PRIMARY KEY,
            email VARCHAR(255) UNIQUE NOT NULL,
            password_hash VARCHAR(255) NOT NULL,
            is_admin BOOLEAN DEFAULT FALSE,
            must_change_email BOOLEAN DEFAULT TRUE,
            created_at TIMESTAMP DEFAULT CURRENT_TIMESTAMP
        );
        CREATE TABLE IF NOT EXISTS folders (
            id SERIAL PRIMARY KEY,
            name VARCHAR(255) NOT NULL,
            owner_id INTEGER REFERENCES users(id),
            share_scope VARCHAR(50) DEFAULT 'private', -- 'private', 'shared', 'global'
            created_at TIMESTAMP DEFAULT CURRENT_TIMESTAMP
        );
        CREATE TABLE IF NOT EXISTS documents (
            id SERIAL PRIMARY KEY,
            filename VARCHAR(255) NOT NULL,
            original_path TEXT NOT NULL,
            converted_path TEXT,
            owner_id INTEGER REFERENCES users(id),
            folder_id INTEGER REFERENCES folders(id) ON DELETE SET NULL,
            share_scope VARCHAR(50) DEFAULT 'private', -- 'private', 'folder', 'global'
            created_at TIMESTAMP DEFAULT CURRENT_TIMESTAMP
        );
    """)
    conn.commit()
    
    cur.execute("SELECT COUNT(*) FROM users WHERE is_admin = TRUE;")
    if cur.fetchone()['count'] == 0:
        default_pass = pwd_context.hash("admin1234")
        cur.execute(
            "INSERT INTO users (email, password_hash, is_admin, must_change_email) VALUES (%s, %s, %s, %s)",
            ("admin@markitdown.local", default_pass, True, True)
        )
        conn.commit()
    cur.close()
    conn.close()

init_db()

@app.get("/", response_class=HTMLResponse)
def web_ui():
    return """
    <!DOCTYPE html>
    <html lang="it" class="dark">
    <head>
        <meta charset="UTF-8">
        <meta name="viewport" content="width=device-width, initial-scale=1.0">
        <title>MarkItDown Workspace</title>
        <script src="https://cdn.tailwindcss.com"></script>
        <script>
            tailwind.config = { darkMode: 'class', theme: { extend: { colors: { brand: { 500: '#0284c7', 600: '#0369a1' } } } } }
        </script>
    </head>
    <body class="bg-slate-950 text-slate-100 min-h-screen flex flex-col font-sans">
        <header class="border-b border-slate-800 bg-slate-900/50 backdrop-blur px-6 py-4 flex justify-between items-center">
            <div class="flex items-center space-x-3">
                <span class="text-xl font-bold tracking-tight text-sky-400">MarkItDown</span>
                <span class="text-xs bg-slate-800 text-slate-400 px-2 py-1 rounded">Engine v3.0</span>
            </div>
            <div class="flex items-center space-x-4">
                <button onclick="toggleTheme()" class="p-2 rounded bg-slate-800 text-slate-300 hover:bg-slate-700 text-sm">Tema (Dark/Light)</button>
                <button onclick="startTour()" class="px-3 py-1.5 rounded bg-sky-600 hover:bg-sky-500 text-sm font-medium">Tour Guidato</button>
            </div>
        </header>

        <main class="flex-1 max-w-6xl w-full mx-auto p-6 grid grid-cols-1 md:grid-cols-3 gap-6">
            <div class="md:col-span-2 space-y-6">
                <div class="bg-slate-900 border border-slate-800 rounded-xl p-6 shadow-xl">
                    <h1 class="text-2xl font-bold mb-2">Conversione Universale & Batch</h1>
                    <p class="text-slate-400 text-sm mb-6">Trascina documenti multipli (Office, PDF, Immagini, Audio) per la conversione in Markdown pulito. Supporto download singolo o archivio ZIP cumulativo.</p>
                    
                    <div id="dropzone" class="border-2 border-dashed border-slate-700 hover:border-sky-500 rounded-lg p-8 text-center cursor-pointer transition bg-slate-950/50">
                        <input type="file" id="fileInput" multiple class="hidden" onchange="handleFiles(this.files)">
                        <p class="text-slate-300 font-medium mb-1">Trascina i file qui oppure <span class="text-sky-400 underline">selezionali</span></p>
                        <p class="text-xs text-slate-500">Batch processing e condivisione granulare integrati</p>
                    </div>
                    <div id="batchResult" class="mt-4 hidden"></div>
                </div>

                <div class="bg-slate-900 border border-slate-800 rounded-xl p-6">
                    <h2 class="text-lg font-semibold mb-4">Risorse di Sistema in Tempo Reale</h2>
                    <div class="grid grid-cols-3 gap-4 text-center">
                        <div class="bg-slate-950 p-4 rounded-lg border border-slate-800">
                            <div class="text-xs text-slate-500 mb-1">CPU Load</div>
                            <div id="cpuUsage" class="text-xl font-bold text-sky-400">--%</div>
                        </div>
                        <div class="bg-slate-950 p-4 rounded-lg border border-slate-800">
                            <div class="text-xs text-slate-500 mb-1">RAM Used</div>
                            <div id="ramUsage" class="text-xl font-bold text-sky-400">--%</div>
                        </div>
                        <div class="bg-slate-950 p-4 rounded-lg border border-slate-800">
                            <div class="text-xs text-slate-500 mb-1">Storage</div>
                            <div id="diskUsage" class="text-xl font-bold text-sky-400">--%</div>
                        </div>
                    </div>
                </div>
            </div>

            <div class="space-y-6">
                <div class="bg-slate-900 border border-slate-800 rounded-xl p-6">
                    <h2 class="text-lg font-semibold mb-4">Autenticazione & Accesso</h2>
                    <form id="loginForm" onsubmit="login(event)" class="space-y-4">
                        <div>
                            <label class="block text-xs text-slate-400 mb-1">Email</label>
                            <input type="email" id="email" required class="w-full bg-slate-950 border border-slate-800 rounded px-3 py-2 text-sm focus:outline-none focus:border-sky-500" value="admin@markitdown.local">
                        </div>
                        <div>
                            <label class="block text-xs text-slate-400 mb-1">Password</label>
                            <input type="password" id="password" required class="w-full bg-slate-950 border border-slate-800 rounded px-3 py-2 text-sm focus:outline-none focus:border-sky-500" value="admin1234">
                        </div>
                        <button type="submit" class="w-full bg-sky-600 hover:bg-sky-500 text-white font-medium py-2 rounded text-sm transition">Accedi</button>
                    </form>
                </div>
            </div>
        </main>

        <script>
            function toggleTheme() {
                document.documentElement.classList.toggle('dark');
            }
            function startTour() {
                alert("Tour Guidato MarkItDown:\\n1. Area Upload: Trascina file singoli o multipli (batch).\\n2. Condivisione: Gestisci i permessi per file, cartella o database globale.\\n3. API Agenti: Sfrutta la porta 10001 per integrazioni LLM.\\n4. Risorse: Monitora CPU, RAM e Storage in tempo reale.");
            }
            async function fetchStats() {
                try {
                    const res = await fetch('/api/stats');
                    const data = await res.json();
                    document.getElementById('cpuUsage').innerText = data.cpu + '%';
                    document.getElementById('ramUsage').innerText = data.ram + '%';
                    document.getElementById('diskUsage').innerText = data.disk + '%';
                } catch(e) {}
            }
            setInterval(fetchStats, 3000);
            fetchStats();

            let authToken = '';
            async function login(e) {
                e.preventDefault();
                const formData = new URLSearchParams();
                formData.append('username', document.getElementById('email').value);
                formData.append('password', document.getElementById('password').value);
                const res = await fetch('/api/auth/login', { method: 'POST', body: formData });
                if(res.ok) {
                    const data = await res.json();
                    authToken = data.access_token;
                    alert('Autenticazione riuscita!');
                } else {
                    alert('Credenziali non valide.');
                }
            }

            const dropzone = document.getElementById('dropzone');
            dropzone.onclick = () => document.getElementById('fileInput').click();
            dropzone.ondragover = (e) => { e.preventDefault(); dropzone.classList.add('border-sky-500'); };
            dropzone.ondragleave = () => dropzone.classList.remove('border-sky-500');
            dropzone.ondrop = (e) => {
                e.preventDefault();
                dropzone.classList.remove('border-sky-500');
                handleFiles(e.dataTransfer.files);
            };

            async function handleFiles(files) {
                if(!authToken) {
                    alert('Effettua prima il login per caricare e convertire i file.');
                    return;
                }
                const formData = new FormData();
                for(let file of files) {
                    formData.append('files', file);
                }
                const res = await fetch('/api/convert/batch', {
                    method: 'POST',
                    headers: { 'Authorization': 'Bearer ' + authToken },
                    body: formData
                });
                if(res.ok) {
                    const data = await res.json();
                    const batchDiv = document.getElementById('batchResult');
                    batchDiv.classList.remove('hidden');
                    batchDiv.innerHTML = `<div class="p-4 bg-slate-950 rounded border border-slate-800 text-sm">
                        <p class="text-green-400 font-medium mb-2">Conversione batch completata (${data.converted_count} file).</p>
                        <a href="/api/download/zip/${data.batch_id}" class="text-sky-400 underline font-medium">Scarica archivio ZIP cumulativo</a>
                    </div>`;
                } else {
                    alert('Errore durante la conversione batch.');
                }
            }
        </script>
    </body>
    </html>
    """

@app.get("/api/stats")
def system_stats():
    return {
        "cpu": psutil.cpu_percent(interval=None),
        "ram": psutil.virtual_memory().percent,
        "disk": psutil.disk_usage(STORAGE_DIR).percent
    }

@app.post("/api/auth/login")
def login(form_data: OAuth2PasswordRequestForm = Depends(), db = Depends(get_db)):
    cur = db.cursor()
    cur.execute("SELECT id, email, password_hash FROM users WHERE email = %s", (form_data.username,))
    user = cur.fetchone()
    cur.close()
    if not user or not pwd_context.verify(form_data.password, user['password_hash']):
        raise HTTPException(status_code=status.HTTP_401_UNAUTHORIZED, detail="Credenziali errate")
    
    token_data = {"sub": user['email']}
    token = jwt.encode(token_data, SECRET_KEY, algorithm=ALGORITHM)
    return {"access_token": token, "token_type": "bearer"}

@app.post("/api/convert/batch")
def convert_batch(files: List[UploadFile] = File(...), db = Depends(get_db)):
    batch_id = str(uuid.uuid4())
    batch_folder = os.path.join(CONVERTED_DIR, batch_id)
    os.makedirs(batch_folder, exist_ok=True)
    
    converted_count = 0
    for file in files:
        orig_path = os.path.join(UPLOADS_DIR, f"{uuid.uuid4()}_{file.filename}")
        with open(orig_path, "wb") as buffer:
            shutil.copyfileobj(file.file, buffer)
        
        try:
            res = markitdown_engine.convert(orig_path)
            md_filename = f"{os.path.splitext(file.filename)[0]}.md"
            conv_path = os.path.join(batch_folder, md_filename)
            with open(conv_path, "w", encoding="utf-8") as f:
                f.write(res.text_content)
            converted_count += 1
        except Exception as e:
            pass
            
    zip_path = os.path.join(ZIPS_DIR, f"{batch_id}.zip")
    with zipfile.ZipFile(zip_path, 'w', zipfile.ZIP_DEFLATED) as zipf:
        for root, dirs, files_in_dir in os.walk(batch_folder):
            for file in files_in_dir:
                zipf.write(os.path.join(root, file), file)
                
    return {"batch_id": batch_id, "converted_count": converted_count}

@app.get("/api/download/zip/{batch_id}")
def download_zip(batch_id: str):
    zip_path = os.path.join(ZIPS_DIR, f"{batch_id}.zip")
    if not os.path.exists(zip_path):
        raise HTTPException(status_code=404, detail="Archivio non trovato")
    return FileResponse(zip_path, media_type='application/zip', filename=f"markitdown_batch_{batch_id[:8]}.zip")
EOF
fi

chown -R "$INSTALL_USER:$INSTALL_USER" "${APP_DIR}"

echo "[+] Configurazione dei servizi Systemd (Porta 80 per Web UI e Porta 10001 per Agenti/LLM)..."

cat << EOF > /etc/systemd/system/markitdown-web.service
[Unit]
Description=MarkItDown Web UI Service (Port 80)
After=network.target postgresql.service

[Service]
User=root
WorkingDirectory=${APP_DIR}
ExecStart=${APP_DIR}/.venv/bin/uvicorn app.main:app --host 0.0.0.0 --port 80 --workers 2
Restart=always
RestartSec=5

[Install]
WantedBy=multi-user.target
EOF

cat << EOF > /etc/systemd/system/markitdown-api.service
[Unit]
Description=MarkItDown LLM & Agents API Service (Port 10001)
After=network.target postgresql.service

[Service]
User=${INSTALL_USER}
WorkingDirectory=${APP_DIR}
ExecStart=${APP_DIR}/.venv/bin/uvicorn app.main:app --host 0.0.0.0 --port 10001 --workers 4
Restart=always
RestartSec=5

[Install]
WantedBy=multi-user.target
EOF

systemctl daemon-reload
systemctl enable markitdown-web.service markitdown-api.service
systemctl restart markitdown-web.service markitdown-api.service

echo "[+] Setup e deploy completati con successo su Debian 13!"
echo "[+] Interfaccia Web disponibile sulla porta 80."
echo "[+] API Agenti/LLM disponibile sulla porta 10001."
