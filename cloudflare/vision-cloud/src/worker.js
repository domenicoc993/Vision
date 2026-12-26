// Vision Cloud Worker — Auto-Update (DMG on R2) + Browser /download Page + Smart Project Sync (D1 + R2)
// Domenico Ciavattone - 2026

const MAX_PROJECT_BYTES = 25 * 1024 * 1024; // 25 MB compressed (~250 MB JSON)
const KEEP_PROJECT_SNAPSHOTS = 5;
const KEEP_UPDATE_RELEASES = 5;
const DOWNLOAD_TICKET_TTL_SEC = 300; // 5 minutes
const SAFE_FILENAME_RE = /^[A-Za-z0-9._-]+$/;
const SAFE_PROJECT_ID_RE = /^[A-Fa-f0-9-]{36}$/;

function jsonResponse(body, status = 200, extraHeaders = {}) {
  return new Response(JSON.stringify(body), {
    status,
    headers: {
      "Content-Type": "application/json; charset=utf-8",
      ...extraHeaders,
    },
  });
}

function contentTypeForUpdate(filename) {
  return filename.toLowerCase().endsWith(".dmg")
    ? "application/x-apple-diskimage"
    : "application/zip";
}

function bytesToHex(bytes) {
  return Array.from(new Uint8Array(bytes))
    .map((b) => b.toString(16).padStart(2, "0"))
    .join("");
}

function hexToBytes(hex) {
  if (typeof hex !== "string" || hex.length % 2 !== 0 || !/^[0-9a-fA-F]+$/.test(hex)) {
    return null;
  }
  const out = new Uint8Array(hex.length / 2);
  for (let i = 0; i < out.length; i++) {
    out[i] = parseInt(hex.slice(i * 2, i * 2 + 2), 16);
  }
  return out;
}

async function signDownloadTicket(filename, exp, secret) {
  const enc = new TextEncoder();
  const key = await crypto.subtle.importKey(
    "raw",
    enc.encode(secret),
    { name: "HMAC", hash: "SHA-256" },
    false,
    ["sign"]
  );
  const sig = await crypto.subtle.sign("HMAC", key, enc.encode(`${filename}:${exp}`));
  return bytesToHex(sig);
}

async function verifyDownloadTicket(filename, expStr, sigHex, secret) {
  if (!secret || !expStr || !sigHex) return false;
  if (!/^\d+$/.test(expStr)) return false;
  const exp = Number(expStr);
  const nowSec = Math.floor(Date.now() / 1000);
  if (!Number.isFinite(exp) || exp < nowSec) return false;
  const provided = hexToBytes(sigHex);
  if (!provided) return false;
  const expectedHex = await signDownloadTicket(filename, exp, secret);
  const expected = hexToBytes(expectedHex);
  if (!expected || provided.byteLength !== expected.byteLength) return false;
  return crypto.subtle.timingSafeEqual(provided, expected);
}

async function verifyBearerToken(request, expectedToken) {
  if (!expectedToken || typeof expectedToken !== "string") {
    return false;
  }
  const authHeader = request.headers.get("Authorization") || "";
  const match = /^Bearer\s+(.+)$/i.exec(authHeader);
  if (!match) return false;
  const provided = match[1].trim();
  if (!provided) return false;
  const encoder = new TextEncoder();
  const [providedHash, expectedHash] = await Promise.all([
    crypto.subtle.digest("SHA-256", encoder.encode(provided)),
    crypto.subtle.digest("SHA-256", encoder.encode(expectedToken)),
  ]);
  return crypto.subtle.timingSafeEqual(providedHash, expectedHash);
}

function decodeBase64Meta(headerValue) {
  if (!headerValue) return null;
  const binStr = atob(headerValue);
  const bytes = new Uint8Array(binStr.length);
  for (let i = 0; i < binStr.length; i++) {
    bytes[i] = binStr.charCodeAt(i);
  }
  const jsonStr = new TextDecoder("utf-8").decode(bytes);
  return JSON.parse(jsonStr);
}

async function pruneOldSnapshots(env, prefix, keepCount, suffixFilter = null) {
  try {
    const listed = await env.BUCKET.list({ prefix, limit: 100 });
    let objects = (listed.objects || []).slice();
    if (suffixFilter) {
      objects = objects.filter((o) => o.key.toLowerCase().endsWith(suffixFilter.toLowerCase()));
    }
    if (objects.length <= keepCount) return;

    objects.sort((a, b) => {
      const ta = a.uploaded ? new Date(a.uploaded).getTime() : 0;
      const tb = b.uploaded ? new Date(b.uploaded).getTime() : 0;
      if (tb !== ta) return tb - ta;
      return b.key.localeCompare(a.key);
    });

    const toDelete = objects.slice(keepCount).map((o) => o.key);
    if (toDelete.length > 0) {
      await env.BUCKET.delete(toDelete);
      console.log(JSON.stringify({ event: "pruned_snapshots", prefix, deleted: toDelete.length }));
    }
  } catch (err) {
    console.error(JSON.stringify({ event: "prune_error", prefix, error: String(err) }));
  }
}

const DOWNLOAD_PAGE_HTML = `<!doctype html>
<html lang="it">
<head>
  <meta charset="utf-8" />
  <meta name="viewport" content="width=device-width,initial-scale=1" />
  <title>Vision — Download Installer macOS</title>
  <style>
    :root { color-scheme: dark; }
    * { box-sizing: border-box; }
    body {
      margin: 0; min-height: 100vh; display: flex; align-items: center; justify-content: center;
      background: radial-gradient(circle at top, #18202c 0%, #0d1015 65%);
      color: #e8edf4; font-family: -apple-system, BlinkMacSystemFont, "SF Pro Display", sans-serif;
      padding: 24px;
    }
    .card {
      width: 100%; max-width: 520px; background: rgba(24, 28, 36, 0.92);
      border: 1px solid rgba(255, 255, 255, 0.10); border-radius: 16px;
      padding: 28px; box-shadow: 0 24px 60px rgba(0, 0, 0, 0.55);
    }
    .accent { height: 3px; width: 48px; border-radius: 2px; background: #38bdf8; margin-bottom: 14px; }
    h1 { margin: 0 0 6px; font-size: 24px; font-weight: 700; letter-spacing: -0.02em; }
    .sub { margin: 0 0 22px; color: #94a3b8; font-size: 13.5px; }
    label { display: block; font-size: 12px; color: #cbd5e1; margin-bottom: 6px; font-weight: 500; }
    input[type=password] {
      width: 100%; padding: 10px 12px; border-radius: 9px;
      border: 1px solid rgba(255,255,255,0.14); background: #0f131a;
      color: #f8fafc; font-family: ui-monospace, SFMono-Regular, Menlo, monospace; font-size: 12.5px;
      outline: none;
    }
    input[type=password]:focus { border-color: #38bdf8; }
    .row { display: flex; align-items: center; justify-content: space-between; margin: 10px 0 16px; font-size: 12px; color: #94a3b8; }
    .btn {
      width: 100%; padding: 11px 16px; border: 0; border-radius: 10px;
      background: #0ea5e9; color: #04121d; font-weight: 700; font-size: 14px;
      cursor: pointer; transition: opacity 0.15s, transform 0.1s;
    }
    .btn:hover { opacity: 0.92; }
    .btn:active { transform: scale(0.99); }
    .btn:disabled { opacity: 0.5; cursor: default; }
    .btn-secondary {
      background: rgba(255,255,255,0.08); color: #e2e8f0; font-weight: 600; font-size: 13px; margin-top: 8px;
    }
    .status { margin-top: 12px; font-size: 12.5px; min-height: 18px; color: #f87171; }
    .release {
      display: none; margin-top: 18px; padding-top: 18px;
      border-top: 1px solid rgba(255,255,255,0.10);
    }
    .meta {
      background: #0f131a; border: 1px solid rgba(255,255,255,0.08); border-radius: 10px;
      padding: 14px; font-size: 12.5px; line-height: 1.55; margin-bottom: 14px;
    }
    .meta strong { color: #f8fafc; }
    .mono { font-family: ui-monospace, SFMono-Regular, Menlo, monospace; font-size: 11px; color: #94a3b8; word-break: break-all; }
    .steps { margin: 16px 0 0; padding-left: 18px; color: #94a3b8; font-size: 12px; line-height: 1.6; }
    .steps code { background: rgba(255,255,255,0.07); padding: 2px 5px; border-radius: 4px; color: #e2e8f0; font-size: 11px; }
  </style>
</head>
<body>
  <main class="card">
    <div class="accent"></div>
    <h1>Vision per macOS</h1>
    <p class="sub">Scarica l'ultima release privata (installer <code>.dmg</code>) dal tuo Cloudflare R2.</p>

    <label for="token">Token API</label>
    <input id="token" type="password" placeholder="Incolla il token API..." autocomplete="off" />
    <div class="row">
      <label style="display:flex;align-items:center;gap:6px;margin:0;cursor:pointer;">
        <input id="remember" type="checkbox" checked /> Ricorda su questo browser
      </label>
      <a href="#" id="clear" style="color:#94a3b8;text-decoration:none;display:none;">Dimentica</a>
    </div>
    <button id="checkBtn" class="btn">Accedi e mostra ultima release</button>
    <div id="status" class="status"></div>

    <section id="releaseBox" class="release">
      <div class="meta" id="metaBox"></div>
      <button id="dlBtn" class="btn">Scarica Vision.dmg</button>
      <ol class="steps">
        <li>Apri il <code>.dmg</code> e trascina <strong>Vision.app</strong> dentro <strong>Applicazioni</strong>.</li>
        <li>Solo la prima volta (se macOS blocca l'app): <code>xattr -cr /Applications/Vision.app</code></li>
        <li>Apri Vision, premi <code>⌘,</code> e incolla lo stesso Token API. Da quel momento update e progetti sono automatici.</li>
      </ol>
    </section>
  </main>
  <script>
    const tokenEl = document.getElementById("token");
    const rememberEl = document.getElementById("remember");
    const clearEl = document.getElementById("clear");
    const checkBtn = document.getElementById("checkBtn");
    const statusEl = document.getElementById("status");
    const releaseBox = document.getElementById("releaseBox");
    const metaBox = document.getElementById("metaBox");
    const dlBtn = document.getElementById("dlBtn");
    let currentManifest = null;

    const saved = localStorage.getItem("vision_api_token") || "";
    if (saved) {
      tokenEl.value = saved;
      clearEl.style.display = "inline";
      loadLatest();
    }

    clearEl.addEventListener("click", (e) => {
      e.preventDefault();
      localStorage.removeItem("vision_api_token");
      tokenEl.value = "";
      clearEl.style.display = "none";
      releaseBox.style.display = "none";
      statusEl.textContent = "";
    });

    checkBtn.addEventListener("click", loadLatest);
    tokenEl.addEventListener("keydown", (e) => { if (e.key === "Enter") loadLatest(); });

    async function loadLatest() {
      const token = tokenEl.value.trim();
      if (!token) { statusEl.textContent = "Inserisci il Token API."; return; }
      statusEl.style.color = "#38bdf8";
      statusEl.textContent = "Verifica release...";
      checkBtn.disabled = true;
      try {
        const res = await fetch("/updates/latest.json", {
          headers: { "Authorization": "Bearer " + token }
        });
        if (res.status === 401) throw new Error("Token API non valido.");
        if (res.status === 404) throw new Error("Nessuna release pubblicata su R2.");
        if (!res.ok) throw new Error("Errore HTTP " + res.status);
        const m = await res.json();
        currentManifest = m;
        if (rememberEl.checked) {
          localStorage.setItem("vision_api_token", token);
          clearEl.style.display = "inline";
        }
        const mb = (Number(m.sizeBytes || 0) / (1024 * 1024)).toFixed(1);
        const dateStr = m.publishedAt ? new Date(m.publishedAt).toLocaleString("it-IT") : "—";
        const notes = m.notes ? m.notes.replace(/</g, "&lt;") : "Nessuna nota di rilascio.";
        metaBox.innerHTML =
          "<div><strong>Vision " + m.version + "</strong> (build " + m.build + ")</div>" +
          "<div>File: <strong>" + m.filename + "</strong> &bull; " + mb + " MB</div>" +
          "<div>Pubblicata: " + dateStr + "</div>" +
          "<div style='margin-top:8px;color:#cbd5e1;'>" + notes + "</div>" +
          "<div class='mono' style='margin-top:8px;'>SHA-256: " + m.sha256 + "</div>";
        dlBtn.textContent = "Scarica " + m.filename + " (" + mb + " MB)";
        releaseBox.style.display = "block";
        statusEl.textContent = "";
      } catch (err) {
        releaseBox.style.display = "none";
        statusEl.style.color = "#f87171";
        statusEl.textContent = err.message || String(err);
      } finally {
        checkBtn.disabled = false;
      }
    }

    dlBtn.addEventListener("click", async () => {
      const token = tokenEl.value.trim();
      if (!token || !currentManifest) return;
      dlBtn.disabled = true;
      statusEl.style.color = "#38bdf8";
      statusEl.textContent = "Generazione link di download protetto...";
      try {
        const res = await fetch("/updates/download-ticket", {
          method: "POST",
          headers: {
            "Authorization": "Bearer " + token,
            "Content-Type": "application/json"
          },
          body: JSON.stringify({ filename: currentManifest.filename })
        });
        if (!res.ok) throw new Error("Impossibile creare il link (HTTP " + res.status + ").");
        const data = await res.json();
        statusEl.style.color = "#4ade80";
        statusEl.textContent = "Download avviato!";
        window.location.href = data.url;
      } catch (err) {
        statusEl.style.color = "#f87171";
        statusEl.textContent = err.message || String(err);
      } finally {
        dlBtn.disabled = false;
      }
    });
  </script>
</body>
</html>`;

async function handleRequest(request, env, ctx) {
  const url = new URL(request.url);
  const path = url.pathname;
  const method = request.method.toUpperCase();

  // Public entry: browser download page (contains no secrets or release metadata)
  if (method === "GET" && (path === "/download" || path === "/download/")) {
    return new Response(DOWNLOAD_PAGE_HTML, {
      status: 200,
      headers: {
        "Content-Type": "text/html; charset=utf-8",
        "Cache-Control": "no-store",
      },
    });
  }

  // Short-lived HMAC-signed browser download endpoint
  if (method === "GET" && path.startsWith("/updates/dl/")) {
    const filename = path.slice("/updates/dl/".length);
    if (!SAFE_FILENAME_RE.test(filename)) {
      return jsonResponse({ error: "invalid_filename" }, 400);
    }
    const exp = url.searchParams.get("exp") || "";
    const sig = url.searchParams.get("sig") || "";
    const valid = await verifyDownloadTicket(filename, exp, sig, env.VISION_API_TOKEN);
    if (!valid) {
      return jsonResponse({ error: "invalid_or_expired_ticket" }, 401);
    }
    const obj = await env.BUCKET.get(`updates/${filename}`);
    if (!obj) {
      return jsonResponse({ error: "not_found" }, 404);
    }
    const headers = new Headers();
    headers.set("Content-Type", contentTypeForUpdate(filename));
    headers.set("Content-Length", String(obj.size));
    headers.set("Content-Disposition", `attachment; filename="${filename}"`);
    headers.set("Cache-Control", "private, no-store");
    return new Response(obj.body, { status: 200, headers });
  }

  // All remaining endpoints require constant-time Bearer token auth
  const authed = await verifyBearerToken(request, env.VISION_API_TOKEN);
  if (!authed) {
    return jsonResponse({ error: "unauthorized" }, 401);
  }

  // Health check
  if (method === "GET" && path === "/health") {
    return jsonResponse({ ok: true, service: "vision-cloud", version: 2 });
  }

  // --- Auto-Update Endpoints ---

  if (method === "POST" && path === "/updates/download-ticket") {
    let filename = "";
    try {
      const body = await request.json();
      if (body && typeof body.filename === "string") filename = body.filename.trim();
    } catch {
      // Optional body — fall back to latest.json
    }
    if (!filename) {
      const obj = await env.BUCKET.get("updates/latest.json");
      if (!obj) return jsonResponse({ error: "no_release_published" }, 404);
      const manifest = JSON.parse(await obj.text());
      filename = String(manifest.filename || "");
    }
    if (!SAFE_FILENAME_RE.test(filename)) {
      return jsonResponse({ error: "invalid_filename" }, 400);
    }
    const exp = Math.floor(Date.now() / 1000) + DOWNLOAD_TICKET_TTL_SEC;
    const sig = await signDownloadTicket(filename, exp, env.VISION_API_TOKEN);
    return jsonResponse({
      ok: true,
      filename,
      expiresInSeconds: DOWNLOAD_TICKET_TTL_SEC,
      url: `/updates/dl/${filename}?exp=${exp}&sig=${sig}`,
    });
  }

  if (method === "GET" && path === "/updates/latest.json") {
    const obj = await env.BUCKET.get("updates/latest.json");
    if (!obj) {
      return jsonResponse({ error: "no_release_published" }, 404);
    }
    return new Response(obj.body, {
      status: 200,
      headers: {
        "Content-Type": "application/json; charset=utf-8",
        "Cache-Control": "no-store",
      },
    });
  }

  if (method === "GET" && path.startsWith("/updates/download/")) {
    const filename = path.slice("/updates/download/".length);
    if (!SAFE_FILENAME_RE.test(filename)) {
      return jsonResponse({ error: "invalid_filename" }, 400);
    }
    const obj = await env.BUCKET.get(`updates/${filename}`);
    if (!obj) {
      return jsonResponse({ error: "not_found" }, 404);
    }
    const headers = new Headers();
    headers.set("Content-Type", contentTypeForUpdate(filename));
    headers.set("Content-Length", String(obj.size));
    headers.set("ETag", obj.httpEtag);
    headers.set("Cache-Control", "private, max-age=3600");
    return new Response(obj.body, { status: 200, headers });
  }

  if (method === "PUT" && path.startsWith("/updates/upload/")) {
    const filename = path.slice("/updates/upload/".length);
    if (!SAFE_FILENAME_RE.test(filename)) {
      return jsonResponse({ error: "invalid_filename" }, 400);
    }
    if (!request.body) {
      return jsonResponse({ error: "empty_body" }, 400);
    }
    const key = `updates/${filename}`;
    const putResult = await env.BUCKET.put(key, request.body, {
      httpMetadata: { contentType: contentTypeForUpdate(filename) },
    });
    console.log(JSON.stringify({ event: "update_uploaded", key, size: putResult?.size ?? 0 }));
    return jsonResponse({ ok: true, key, size: putResult?.size ?? 0 });
  }

  if (method === "PUT" && path === "/updates/latest") {
    const manifest = await request.json();
    if (
      !manifest ||
      typeof manifest.version !== "string" ||
      typeof manifest.build !== "number" ||
      !Number.isFinite(manifest.build) ||
      typeof manifest.filename !== "string" ||
      !SAFE_FILENAME_RE.test(manifest.filename) ||
      typeof manifest.sha256 !== "string"
    ) {
      return jsonResponse({ error: "invalid_manifest" }, 400);
    }
    const cleanManifest = {
      version: manifest.version,
      build: Math.trunc(manifest.build),
      filename: manifest.filename,
      sha256: manifest.sha256.toLowerCase(),
      sizeBytes: Number(manifest.sizeBytes || 0),
      publishedAt: typeof manifest.publishedAt === "string" ? manifest.publishedAt : new Date().toISOString(),
      notes: typeof manifest.notes === "string" ? manifest.notes : "",
    };
    await env.BUCKET.put("updates/latest.json", JSON.stringify(cleanManifest, null, 2), {
      httpMetadata: { contentType: "application/json" },
    });
    ctx.waitUntil(pruneOldSnapshots(env, "updates/Vision-", KEEP_UPDATE_RELEASES));
    console.log(JSON.stringify({ event: "release_published", version: cleanManifest.version, build: cleanManifest.build, filename: cleanManifest.filename }));
    return jsonResponse({ ok: true, manifest: cleanManifest });
  }

  // --- Cloud Projects Endpoints ---

  if (method === "GET" && path === "/projects") {
    const res = await env.DB.prepare(
      `SELECT id, name, created_at, updated_at, revision, content_hash, fps, width, height,
              timelines_count, media_count, selections_count, compressed_bytes, last_device
       FROM projects
       WHERE is_deleted = 0
       ORDER BY updated_at DESC`
    ).all();
    return jsonResponse({ projects: res.results || [] });
  }

  if (path.startsWith("/projects/")) {
    const projectId = path.slice("/projects/".length).trim();
    if (!SAFE_PROJECT_ID_RE.test(projectId)) {
      return jsonResponse({ error: "invalid_project_id" }, 400);
    }

    if (method === "GET") {
      const row = await env.DB.prepare(
        `SELECT id, name, created_at, updated_at, revision, content_hash, last_device, is_deleted
         FROM projects WHERE id = ? LIMIT 1`
      )
        .bind(projectId)
        .first();
      if (!row || row.is_deleted) {
        return jsonResponse({ error: "not_found" }, 404);
      }
      const obj = await env.BUCKET.get(`projects/${projectId}/latest.visionproj.gz`);
      if (!obj) {
        return jsonResponse({ error: "blob_missing" }, 404);
      }
      const headers = new Headers();
      headers.set("Content-Type", "application/x-vision-zlib");
      headers.set("Content-Length", String(obj.size));
      headers.set("X-Vision-Revision", String(row.revision));
      headers.set("X-Vision-Hash", String(row.content_hash));
      headers.set("X-Vision-Device", String(row.last_device || ""));
      headers.set("X-Vision-Updated-At", String(row.updated_at));
      headers.set("X-Vision-Name", encodeURIComponent(String(row.name || "")));
      return new Response(obj.body, { status: 200, headers });
    }

    if (method === "PUT") {
      let meta;
      try {
        meta = decodeBase64Meta(request.headers.get("X-Vision-Meta"));
      } catch {
        return jsonResponse({ error: "invalid_meta_header" }, 400);
      }
      if (!meta || typeof meta.name !== "string" || typeof meta.contentHash !== "string") {
        return jsonResponse({ error: "missing_required_meta" }, 400);
      }

      const contentLenHeader = Number(request.headers.get("Content-Length") || 0);
      if (contentLenHeader > MAX_PROJECT_BYTES) {
        return jsonResponse({ error: "payload_too_large" }, 413);
      }

      const existing = await env.DB.prepare(
        `SELECT id, name, updated_at, revision, content_hash, last_device, is_deleted
         FROM projects WHERE id = ? LIMIT 1`
      )
        .bind(projectId)
        .first();

      const forceOverwrite = Boolean(meta.forceOverwrite);
      const expectedRevision = typeof meta.expectedRevision === "number" ? meta.expectedRevision : 0;

      if (existing && existing.is_deleted === 0) {
        if (!forceOverwrite && expectedRevision !== existing.revision) {
          return jsonResponse(
            {
              error: "conflict",
              currentRevision: existing.revision,
              currentHash: existing.content_hash,
              currentUpdatedAt: existing.updated_at,
              currentDevice: existing.last_device || "",
              currentName: existing.name || "",
            },
            409
          );
        }
        if (!forceOverwrite && existing.content_hash === meta.contentHash && existing.name === meta.name) {
          return jsonResponse({
            ok: true,
            id: projectId,
            revision: existing.revision,
            unchanged: true,
          });
        }
      }

      const payload = await request.arrayBuffer();
      if (payload.byteLength === 0) {
        return jsonResponse({ error: "empty_body" }, 400);
      }
      if (payload.byteLength > MAX_PROJECT_BYTES) {
        return jsonResponse({ error: "payload_too_large" }, 413);
      }

      const newRevision = (existing ? Number(existing.revision || 0) : 0) + 1;
      const compressedBytes = payload.byteLength;
      const nowSec = Date.now() / 1000;
      const createdAt = typeof meta.createdAt === "number" ? meta.createdAt : nowSec;
      const updatedAt = typeof meta.updatedAt === "number" ? meta.updatedAt : nowSec;

      await Promise.all([
        env.BUCKET.put(`projects/${projectId}/latest.visionproj.gz`, payload, {
          httpMetadata: { contentType: "application/x-vision-zlib" },
        }),
        env.BUCKET.put(`projects/${projectId}/rev_${String(newRevision).padStart(6, "0")}.visionproj.gz`, payload, {
          httpMetadata: { contentType: "application/x-vision-zlib" },
        }),
      ]);

      await env.DB.prepare(
        `INSERT INTO projects (
          id, name, created_at, updated_at, revision, content_hash,
          fps, width, height, timelines_count, media_count, selections_count,
          compressed_bytes, last_device, is_deleted
        ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, 0)
        ON CONFLICT(id) DO UPDATE SET
          name = excluded.name,
          updated_at = excluded.updated_at,
          revision = excluded.revision,
          content_hash = excluded.content_hash,
          fps = excluded.fps,
          width = excluded.width,
          height = excluded.height,
          timelines_count = excluded.timelines_count,
          media_count = excluded.media_count,
          selections_count = excluded.selections_count,
          compressed_bytes = excluded.compressed_bytes,
          last_device = excluded.last_device,
          is_deleted = 0`
      )
        .bind(
          projectId,
          meta.name,
          createdAt,
          updatedAt,
          newRevision,
          meta.contentHash,
          Number(meta.fps || 25.0),
          Math.trunc(Number(meta.width || 1920)),
          Math.trunc(Number(meta.height || 1080)),
          Math.trunc(Number(meta.timelinesCount || 1)),
          Math.trunc(Number(meta.mediaCount || 0)),
          Math.trunc(Number(meta.selectionsCount || 0)),
          compressedBytes,
          String(meta.deviceName || "").slice(0, 80)
        )
        .run();

      ctx.waitUntil(pruneOldSnapshots(env, `projects/${projectId}/rev_`, KEEP_PROJECT_SNAPSHOTS));
      console.log(
        JSON.stringify({
          event: "project_uploaded",
          id: projectId,
          revision: newRevision,
          compressedBytes,
          device: meta.deviceName || "",
        })
      );

      return jsonResponse({
        ok: true,
        id: projectId,
        revision: newRevision,
        compressedBytes,
      });
    }

    if (method === "DELETE") {
      const nowSec = Date.now() / 1000;
      await env.DB.prepare(`UPDATE projects SET is_deleted = 1, updated_at = ? WHERE id = ?`)
        .bind(nowSec, projectId)
        .run();
      console.log(JSON.stringify({ event: "project_deleted", id: projectId }));
      return jsonResponse({ ok: true, id: projectId });
    }
  }

  return jsonResponse({ error: "not_found" }, 404);
}

export default {
  async fetch(request, env, ctx) {
    try {
      return await handleRequest(request, env, ctx);
    } catch (error) {
      const message = error instanceof Error ? error.message : String(error);
      console.error(
        JSON.stringify({
          event: "unhandled_error",
          path: new URL(request.url).pathname,
          method: request.method,
          error: message,
        })
      );
      return jsonResponse({ error: "internal_server_error" }, 500);
    }
  },
};
