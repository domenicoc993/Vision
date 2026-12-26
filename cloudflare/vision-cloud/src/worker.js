// Vision Cloud Worker — Auto-Update (R2) + Smart Project Sync (D1 + R2)
// Domenico Ciavattone - 2026

const MAX_PROJECT_BYTES = 25 * 1024 * 1024; // 25 MB compressed (~250 MB JSON)
const KEEP_PROJECT_SNAPSHOTS = 5;
const KEEP_UPDATE_ZIPS = 5;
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

async function verifyBearerToken(request, expectedToken) {
  if (!expectedToken || typeof expectedToken !== "string") {
    return false;
  }
  const authHeader = request.headers.get("Authorization") || "";
  const match = /^Bearer\s+(.+)$/i.exec(authHeader);
  if (!match) {
    return false;
  }
  const provided = match[1].trim();
  if (!provided) {
    return false;
  }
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

function contentTypeForUpdate(filename) {
  return filename.toLowerCase().endsWith(".dmg")
    ? "application/x-apple-diskimage"
    : "application/zip";
}

async function pruneOldSnapshots(env, prefix, keepCount, suffixFilter = null) {
  try {
    const listed = await env.BUCKET.list({ prefix, limit: 100 });
    let objects = (listed.objects || []).slice();
    if (suffixFilter) {
      objects = objects.filter((o) => o.key.toLowerCase().endsWith(suffixFilter.toLowerCase()));
    }
    if (objects.length <= keepCount) return;

    // Sort newest first by uploaded timestamp, fallback to key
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

async function handleRequest(request, env, ctx) {
  const url = new URL(request.url);
  const path = url.pathname;
  const method = request.method.toUpperCase();

  // All endpoints require constant-time Bearer token auth
  const authed = await verifyBearerToken(request, env.VISION_API_TOKEN);
  if (!authed) {
    return jsonResponse({ error: "unauthorized" }, 401);
  }

  // Health check
  if (method === "GET" && path === "/health") {
    return jsonResponse({ ok: true, service: "vision-cloud", version: 1 });
  }

  // --- Auto-Update Endpoints ---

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
    ctx.waitUntil(pruneOldSnapshots(env, "updates/Vision-", KEEP_UPDATE_ZIPS, ".zip"));
    console.log(JSON.stringify({ event: "release_published", version: cleanManifest.version, build: cleanManifest.build }));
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
