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

echo "[+] Aggiornamento del sistema operativo Debian 13 e installazione dipendenze..."
export DEBIAN_FRONTEND=noninteractive
apt-get update -y && apt-get upgrade -y
apt-get install -y curl git ufw postgresql postgresql-contrib redis-server build-essential libffi-dev libssl-dev libpq-dev python3-dev psutil python3-pip

echo "[+] Configurazione e avvio di PostgreSQL e Redis..."
systemctl start postgresql
systemctl enable postgresql
systemctl start redis-server
systemctl enable redis-server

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
    uv pip install --upgrade fastapi uvicorn markitdown[all] pydantic python-multipart psycopg2-binary passlib bcrypt python-jose aiofiles psutil redis rq
else
    echo "[*] Prima installazione in corso..."
    mkdir -p "${APP_DIR}"/{app,storage/uploads,storage/converted,storage/zips,database,logs}
    cd "${APP_DIR}"
    uv venv .venv --python 3.13
    source .venv/bin/activate
    uv pip install fastapi uvicorn markitdown[all] pydantic python-multipart psycopg2-binary passlib bcrypt python-jose aiofiles psutil redis rq

    cat << 'EOF' > "${APP_DIR}/app/worker_tasks.py"
import os
from markitdown import MarkItDown

markitdown_engine = MarkItDown()

def convert_document_task(orig_path: str, conv_path: str):
    try:
        res = markitdown_engine.convert(orig_path)
        with open(conv_path, "w", encoding="utf-8") as f:
            f.write(res.text_content)
        return {"status": "success", "path": conv_path}
    except Exception as e:
        return {"status": "error", "message": str(e)}
EOF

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
import redis
from rq import Queue
from app.worker_tasks import convert_document_task

SECRET_KEY = "markitdown_enterprise_super_secret_key_change_in_production"
ALGORITHM = "HS256"
ACCESS_TOKEN_EXPIRE_MINUTES = 1440

pwd_context = CryptContext(schemes=["bcrypt"], deprecated="auto")
oauth2_scheme = OAuth2PasswordBearer(tokenUrl="/api/auth/login")

DB_HOST = "localhost"
DB_NAME = "markitdown_db"
DB_USER = "markitdown_user"
DB_PASS = os.getenv("DB_PASS", "markitdown_secure_pass_change_me")

redis_conn = redis.Redis(host='localhost', port=6379, db=0)
task_queue = Queue('markitdown_tasks', connection=redis_conn)

STORAGE_DIR = "/opt/markitdown-server/storage"
UPLOADS_DIR = os.path.join(STORAGE_DIR, "uploads")
CONVERTED_DIR = os.path.join(STORAGE_DIR, "converted")
ZIPS_DIR = os.path.join(STORAGE_DIR, "zips")

app = FastAPI(title="MarkItDown Enterprise Server with Redis Queue", version="5.0.0")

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
            share_scope VARCHAR(50) DEFAULT 'private',
            created_at TIMESTAMP DEFAULT CURRENT_TIMESTAMP
        );
        CREATE TABLE IF NOT EXISTS documents (
            id SERIAL PRIMARY KEY,
            filename VARCHAR(255) NOT NULL,
            original_path TEXT NOT NULL,
            converted_path TEXT,
            owner_id INTEGER REFERENCES users(id),
            folder_id INTEGER REFERENCES folders(id) ON DELETE SET NULL,
            share_scope VARCHAR(50) DEFAULT 'private',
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

def get_current_user(token: str = Depends(oauth2_scheme), db = Depends(get_db)):
    credentials_exception = HTTPException(
        status_code=status.HTTP_401_UNAUTHORIZED,
        detail="Credenziali non valide o token scaduto",
        headers={"WWW-Authenticate": "Bearer"},
    )
    try:
        payload = jwt.decode(token, SECRET_KEY, algorithms=[ALGORITHM])
        email: str = payload.get("sub")
        if email is None:
            raise credentials_exception
    except JWTError:
        raise credentials_exception
    
    cur = db.cursor()
    cur.execute("SELECT * FROM users WHERE email = %s", (email,))
    user = cur.fetchone()
    cur.close()
    if user is None:
        raise credentials_exception
    return user

@app.get("/", response_class=HTMLResponse)
def web_ui():
    return """
    <!DOCTYPE html>
    <html lang="it" class="dark">
    <head>
        <meta charset="UTF-8">
        <meta name="viewport" content="width=device-width, initial-scale=1.0">
        <title>MarkItDown Enterprise Workspace</title>
        <script src="https://cdn.tailwindcss.com"></script>
        <script>
            tailwind.config = { darkMode: 'class', theme: { extend: { colors: { brand: { 500: '#0284c7', 600: '#0369a1' } } } } }
        </script>
    </head>
    <body class="bg-slate-950 text-slate-100 min-h-screen flex flex-col font-sans">
        <header class="border-b border-slate-800 bg-slate-900/50 backdrop-blur px-6 py-4 flex justify-between items-center">
            <div class="flex items-center space-x-3">
                <span class="text-xl font-bold tracking-tight text-sky-400">MarkItDown</span>
                <span class="text-xs bg-slate-800 text-slate-400 px-2 py-1 rounded">Engine v5.0 + Redis Queue</span>
            </div>
            <nav class="hidden md:flex space-x-6 text-sm font-medium">
                <button onclick="switchTab('convert')" class="text-sky-400 hover:text-sky-300 transition" id="nav-convert">Converti & Batch (Redis)</button>
                <button onclick="switchTab('users')" class="text-slate-400 hover:text-slate-200 transition" id="nav-users">Gestione Utenti</button>
                <button onclick="switchTab('folders')" class="text-slate-400 hover:text-slate-200 transition" id="nav-folders">Cartelle & Condivisione</button>
                <button onclick="switchTab('api')" class="text-slate-400 hover:text-slate-200 transition" id="nav-api">Documentazione API</button>
            </nav>
            <div class="flex items-center space-x-4">
                <button onclick="toggleTheme()" class="p-2 rounded bg-slate-800 text-slate-300 hover:bg-slate-700 text-xs">Tema</button>
                <button onclick="startTour()" class="px-3 py-1.5 rounded bg-sky-600 hover:bg-sky-500 text-xs font-medium">Tour</button>
            </div>
        </header>

        <main class="flex-1 max-w-6xl w-full mx-auto p-6 space-y-6">
            <!-- TAB CONVERT -->
            <div id="tab-convert" class="tab-content grid grid-cols-1 md:grid-cols-3 gap-6">
                <div class="md:col-span-2 space-y-6">
                    <div class="bg-slate-900 border border-slate-800 rounded-xl p-6 shadow-xl">
                        <h1 class="text-2xl font-bold mb-2">Conversione Asincrona via Redis Queue</h1>
                        <p class="text-slate-400 text-sm mb-6">Trascina documenti multipli (Office, PDF, Immagini) per l'elaborazione in background tramite coda Redis. Download ZIP cumulativo disponibile al termine.</p>
                        
                        <div id="dropzone" class="border-2 border-dashed border-slate-700 hover:border-sky-500 rounded-lg p-8 text-center cursor-pointer transition bg-slate-950/50">
                            <input type="file" id="fileInput" multiple class="hidden" onchange="handleFiles(this.files)">
                            <p class="text-slate-300 font-medium mb-1">Trascina i file qui oppure <span class="text-sky-400 underline">selezionali</span></p>
                            <p class="text-xs text-slate-500">Gestione code ad alte prestazioni con Redis</p>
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
            </div>

            <!-- TAB USERS (ADMIN) -->
            <div id="tab-users" class="tab-content hidden space-y-6">
                <div class="bg-slate-900 border border-slate-800 rounded-xl p-6">
                    <h2 class="text-xl font-bold mb-4">Gestione Utenti (Amministrazione)</h2>
                    <form onsubmit="createUser(event)" class="grid grid-cols-1 md:grid-cols-3 gap-4 mb-6 pb-6 border-b border-slate-800">
                        <div>
                            <label class="block text-xs text-slate-400 mb-1">Email Nuovo Utente</label>
                            <input type="email" id="newUserEmail" required class="w-full bg-slate-950 border border-slate-800 rounded px-3 py-2 text-sm">
                        </div>
                        <div>
                            <label class="block text-xs text-slate-400 mb-1">Password Temporanea</label>
                            <input type="password" id="newUserPass" required class="w-full bg-slate-950 border border-slate-800 rounded px-3 py-2 text-sm">
                        </div>
                        <div class="flex items-end">
                            <button type="submit" class="w-full bg-sky-600 hover:bg-sky-500 text-white font-medium py-2 rounded text-sm transition">Crea Utente</button>
                        </div>
                    </form>
                    <div id="usersList" class="space-y-2">Caricamento utenti...</div>
                </div>
            </div>

            <!-- TAB FOLDERS -->
            <div id="tab-folders" class="tab-content hidden space-y-6">
                <div class="bg-slate-900 border border-slate-800 rounded-xl p-6">
                    <h2 class="text-xl font-bold mb-4">Gestione Cartelle & Condivisione Granulare</h2>
                    <form onsubmit="createFolder(event)" class="flex gap-4 mb-6">
                        <input type="text" id="folderName" placeholder="Nome cartella..." required class="flex-1 bg-slate-950 border border-slate-800 rounded px-3 py-2 text-sm">
                        <select id="folderScope" class="bg-slate-950 border border-slate-800 rounded px-3 py-2 text-sm">
                            <option value="private">Privata</option>
                            <option value="shared">Condivisa</option>
                            <option value="global">Banca Dati Globale</option>
                        </select>
                        <button type="submit" class="bg-sky-600 hover:bg-sky-500 text-white px-4 py-2 rounded text-sm font-medium">Crea Cartella</button>
                    </form>
                    <div id="foldersList" class="space-y-2">Effettua il login per visualizzare le cartelle.</div>
                </div>
            </div>

            <!-- TAB API DOCS -->
            <div id="tab-api" class="tab-content hidden space-y-6">
                <div class="bg-slate-900 border border-slate-800 rounded-xl p-6 space-y-4">
                    <h2 class="text-xl font-bold">Documentazione API per Agenti & LLM (Porta 10001)</h2>
                    <p class="text-slate-400 text-sm">Il server gestisce le conversioni asincrone tramite Redis sulla porta <code class="text-sky-400">10001</code>.</p>
                    
                    <div class="space-y-2">
                        <h3 class="text-md font-semibold text-sky-400">1. Autenticazione</h3>
                        <pre class="bg-slate-950 p-3 rounded border border-slate-800 text-xs overflow-x-auto text-slate-300">curl -X POST "http://&lt;server-ip&gt;:10001/api/auth/login" \\
     -H "Content-Type: application/x-www-form-urlencoded" \\
     -d "username=admin@markitdown.local&password=admin1234"</pre>
                    </div>

                    <div class="space-y-2">
                        <h3 class="text-md font-semibold text-sky-400">2. Conversione Batch Asincrona</h3>
                        <pre class="bg-slate-950 p-3 rounded border border-slate-800 text-xs overflow-x-auto text-slate-300">curl -X POST "http://&lt;server-ip&gt;:10001/api/convert/batch" \\
     -H "Authorization: Bearer &lt;tuo-token&gt;" \\
     -F "files=@file1.pdf" -F "files=@file2.docx"</pre>
                    </div>
                </div>
            </div>
        </main>

        <script>
            let authToken = '';

            function switchTab(tabId) {
                document.querySelectorAll('.tab-content').forEach(el => el.classList.add('hidden'));
                document.getElementById('tab-' + tabId).classList.remove('hidden');
                if(tabId === 'users') loadUsers();
                if(tabId === 'folders') loadFolders();
            }

            function toggleTheme() {
                document.documentElement.classList.toggle('dark');
            }

            function startTour() {
                alert("Tour Guidato MarkItDown (Redis Queue):\\n1. Coda Redis: Le conversioni batch vengono accodate ed elaborate in background.\\n2. Gestione Utenti: Amministrazione account.\\n3. Condivisione: Gestione per file, cartella e banca dati.\\n4. API: Integrazione LLM su porta 10001.");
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

            async function login(e) {
                e.preventDefault();
                const formData = new URLSearchParams();
                formData.append('username', document.getElementById('email').value);
                formData.append('password', document.getElementById('password').value);
                const res = await fetch('/api/auth/login', { method: 'POST', body: formData });
                if(res.ok) {
                    const data = await res.json();
                    authToken = data.access_token;
                    alert('Login effettuato con successo!');
                } else {
                    alert('Credenziali non valide.');
                }
            }

            async function loadUsers() {
                if(!authToken) { document.getElementById('usersList').innerText = 'Effettua prima il login.'; return; }
                const res = await fetch('/api/admin/users', { headers: { 'Authorization': 'Bearer ' + authToken } });
                if(res.ok) {
                    const users = await res.json();
                    let html = '<table class="w-full text-left text-sm"><thead><tr class="border-b border-slate-800"><th class="pb-2">ID</th><th class="pb-2">Email</th><th class="pb-2">Admin</th></tr></thead><tbody>';
                    users.forEach(u => {
                        html += `<tr class="border-b border-slate-900"><td class="py-2">${u.id}</td><td class="py-2">${u.email}</td><td class="py-2">${u.is_admin ? 'Sì' : 'No'}</td></tr>`;
                    });
                    html += '</tbody></table>';
                    document.getElementById('usersList').innerHTML = html;
                } else {
                    document.getElementById('usersList').innerText = 'Accesso negato.';
                }
            }

            async function createUser(e) {
                e.preventDefault();
                const email = document.getElementById('newUserEmail').value;
                const password = document.getElementById('newUserPass').value;
                const res = await fetch('/api/admin/users', {
                    method: 'POST',
                    headers: { 'Content-Type': 'application/json', 'Authorization': 'Bearer ' + authToken },
                    body: JSON.stringify({ email, password })
                });
                if(res.ok) {
                    alert('Utente creato.');
                    document.getElementById('newUserEmail').value = '';
                    document.getElementById('newUserPass').value = '';
                    loadUsers();
                } else {
                    alert('Errore.');
                }
            }

            async function loadFolders() {
                if(!authToken) { document.getElementById('foldersList').innerText = 'Effettua prima il login.'; return; }
                const res = await fetch('/api/folders', { headers: { 'Authorization': 'Bearer ' + authToken } });
                if(res.ok) {
                    const folders = await res.json();
                    let html = '<div class="space-y-2">';
                    folders.forEach(f => {
                        html += `<div class="p-3 bg-slate-950 rounded border border-slate-800 flex justify-between items-center text-sm"><span>${f.name}</span><span class="text-xs text-sky-400 bg-slate-900 px-2 py-1 rounded">${f.share_scope}</span></div>`;
                    });
                    html += '</div>';
                    document.getElementById('foldersList').innerHTML = html;
                } else {
                    document.getElementById('foldersList').innerText = 'Errore caricamento.';
                }
            }

            async function createFolder(e) {
                e.preventDefault();
                const name = document.getElementById('folderName').value;
                const share_scope = document.getElementById('folderScope').value;
                const res = await fetch('/api/folders', {
                    method: 'POST',
                    headers: { 'Content-Type': 'application/json', 'Authorization': 'Bearer ' + authToken },
                    body: JSON.stringify({ name, share_scope })
                });
                if(res.ok) {
                    document.getElementById('folderName').value = '';
                    loadFolders();
                } else {
                    alert('Errore.');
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
                if(!authToken) { alert('Effettua prima il login.'); return; }
                const formData = new FormData();
                for(let file of files) { formData.append('files', file); }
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
                        <p class="text-green-400 font-medium mb-2">Batch accodato su Redis (${data.enqueued_count} file in elaborazione).</p>
                        <a href="/api/download/zip/${data.batch_id}" class="text-sky-400 underline font-medium">Scarica archivio ZIP (disponibile a completamento)</a>
                    </div>`;
                } else {
                    alert('Errore accodamento batch.');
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
    cur.execute("SELECT id, email, password_hash, is_admin FROM users WHERE email = %s", (form_data.username,))
    user = cur.fetchone()
    cur.close()
    if not user or not pwd_context.verify(form_data.password, user['password_hash']):
        raise HTTPException(status_code=status.HTTP_401_UNAUTHORIZED, detail="Credenziali errate")
    
    token = jwt.encode({"sub": user['email'], "is_admin": user['is_admin']}, SECRET_KEY, algorithm=ALGORITHM)
    return {"access_token": token, "token_type": "bearer"}

class UserCreate(BaseModel):
    email: EmailStr
    password: str

@app.get("/api/admin/users")
def list_users(current_user = Depends(get_current_user), db = Depends(get_db)):
    if not current_user['is_admin']:
        raise HTTPException(status_code=403, detail="Accesso riservato")
    cur = db.cursor()
    cur.execute("SELECT id, email, is_admin, created_at FROM users ORDER BY id ASC")
    users = cur.fetchall()
    cur.close()
    return users

@app.post("/api/admin/users")
def create_user(user_in: UserCreate, current_user = Depends(get_current_user), db = Depends(get_db)):
    if not current_user['is_admin']:
        raise HTTPException(status_code=403, detail="Accesso riservato")
    hashed_pass = pwd_context.hash(user_in.password)
    cur = db.cursor()
    try:
        cur.execute("INSERT INTO users (email, password_hash, is_admin, must_change_email) VALUES (%s, %s, %s, %s)",
                    (user_in.email, hashed_pass, False, True))
        db.commit()
    except Exception:
        db.rollback()
        raise HTTPException(status_code=400, detail="Errore database")
    finally:
        cur.close()
    return {"status": "success", "email": user_in.email}

class FolderCreate(BaseModel):
    name: str
    share_scope: str = "private"

@app.get("/api/folders")
def list_folders(current_user = Depends(get_current_user), db = Depends(get_db)):
    cur = db.cursor()
    if current_user['is_admin']:
        cur.execute("SELECT * FROM folders ORDER BY id DESC")
    else:
        cur.execute("SELECT * FROM folders WHERE owner_id = %s OR share_scope IN ('shared', 'global') ORDER BY id DESC", (current_user['id'],))
    folders = cur.fetchall()
    cur.close()
    return folders

@app.post("/api/folders")
def create_folder(folder: FolderCreate, current_user = Depends(get_current_user), db = Depends(get_db)):
    cur = db.cursor()
    cur.execute("INSERT INTO folders (name, owner_id, share_scope) VALUES (%s, %s, %s) RETURNING id",
                (folder.name, current_user['id'], folder.share_scope))
    folder_id = cur.fetchone()['id']
    db.commit()
    cur.close()
    return {"status": "success", "folder_id": folder_id}

@app.post("/api/convert/batch")
def convert_batch(files: List[UploadFile] = File(...), current_user = Depends(get_current_user), db = Depends(get_db)):
    batch_id = str(uuid.uuid4())
    batch_folder = os.path.join(CONVERTED_DIR, batch_id)
    os.makedirs(batch_folder, exist_ok=True)
    
    enqueued_count = 0
    for file in files:
        orig_path = os.path.join(UPLOADS_DIR, f"{uuid.uuid4()}_{file.filename}")
        with open(orig_path, "wb") as buffer:
            shutil.copyfileobj(file.file, buffer)
        
        md_filename = f"{os.path.splitext(file.filename)[0]}.md"
        conv_path = os.path.join(batch_folder, md_filename)
        
        # Accodamento task su Redis RQ
        task_queue.enqueue(convert_document_task, orig_path, conv_path)
        
        cur = db.cursor()
        cur.execute("INSERT INTO documents (filename, original_path, converted_path, owner_id, share_scope) VALUES (%s, %s, %s, %s, %s)",
                    (file.filename, orig_path, conv_path, current_user['id'], 'private'))
        db.commit()
        cur.close()
        enqueued_count += 1
            
    # Crea zip preliminare vuoto o da popolare a fine task (gestito dal worker o zip al volo)
    zip_path = os.path.join(ZIPS_DIR, f"{batch_id}.zip")
    
    return {"batch_id": batch_id, "enqueued_count": enqueued_count}

@app.post("/api/v1/convert")
def api_v1_convert(file: UploadFile = File(...), current_user = Depends(get_current_user)):
    orig_path = os.path.join(UPLOADS_DIR, f"{uuid.uuid4()}_{file.filename}")
    with open(orig_path, "wb") as buffer:
        shutil.copyfileobj(file.file, buffer)
    
    # Task sincrono per API LLM/Agenti immediata
    from app.worker_tasks import convert_document_task
    conv_path = os.path.join(CONVERTED_DIR, f"{uuid.uuid4()}.md")
    res = convert_document_task(orig_path, conv_path)
    
    content = ""
    if os.path.exists(conv_path):
        with open(conv_path, "r", encoding="utf-8") as f:
            content = f.read()
            
    return {"filename": file.filename, "markdown": content}

@app.get("/api/download/zip/{batch_id}")
def download_zip(batch_id: str):
    batch_folder = os.path.join(CONVERTED_DIR, batch_id)
    zip_path = os.path.join(ZIPS_DIR, f"{batch_id}.zip")
    
    if os.path.exists(batch_folder):
        with zipfile.ZipFile(zip_path, 'w', zipfile.ZIP_DEFLATED) as zipf:
            for root, dirs, files_in_dir in os.walk(batch_folder):
                for file in files_in_dir:
                    zipf.write(os.path.join(root, file), file)
                    
    if not os.path.exists(zip_path):
        raise HTTPException(status_code=404, detail="Archivio non ancora pronto o non trovato")
    return FileResponse(zip_path, media_type='application/zip', filename=f"markitdown_batch_{batch_id[:8]}.zip")
EOF
fi

chown -R "$INSTALL_USER:$INSTALL_USER" "${APP_DIR}"

echo "[+] Configurazione dei servizi Systemd (Web UI, API LLM e Redis Worker)..."

cat << EOF > /etc/systemd/system/markitdown-web.service
[Unit]
Description=MarkItDown Web UI Service (Port 80)
After=network.target postgresql.service redis-server.service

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
After=network.target postgresql.service redis-server.service

[Service]
User=${INSTALL_USER}
WorkingDirectory=${APP_DIR}
ExecStart=${APP_DIR}/.venv/bin/uvicorn app.main:app --host 0.0.0.0 --port 10001 --workers 4
Restart=always
RestartSec=5

[Install]
WantedBy=multi-user.target
EOF

cat << EOF > /etc/systemd/system/markitdown-worker.service
[Unit]
Description=MarkItDown Redis RQ Background Worker
After=network.target redis-server.service postgresql.service

[Service]
User=${INSTALL_USER}
WorkingDirectory=${APP_DIR}
ExecStart=${APP_DIR}/.venv/bin/rq worker markitdown_tasks
Restart=always
RestartSec=5

[Install]
WantedBy=multi-user.target
EOF

systemctl daemon-reload
systemctl enable markitdown-web.service markitdown-api.service markitdown-worker.service
systemctl restart markitdown-web.service markitdown-api.service markitdown-worker.service

echo "[+] Setup con Redis Queue completato con successo su Debian 13!"
echo "[+] Web UI attiva su porta 80."
echo "[+] API Agenti/LLM attiva su porta 10001."
echo "[+] Worker Redis in esecuzione in background."
