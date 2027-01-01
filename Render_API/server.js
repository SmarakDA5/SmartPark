import fs from "node:fs";
import path from "node:path";
import { fileURLToPath } from "node:url";
import express from "express";
import { neon } from "@neondatabase/serverless";

// Load Render_API/.env locally without overriding Render environment variables
const __dirname = path.dirname(fileURLToPath(import.meta.url));
const envPath = path.join(__dirname, ".env");
if (fs.existsSync(envPath)) {
  const lines = fs.readFileSync(envPath, "utf8").split(/\r?\n/);
  for (const rawLine of lines) {
    const line = rawLine.trim();
    if (!line || line.startsWith("#")) continue;
    const eqIdx = line.indexOf("=");
    if (eqIdx <= 0) continue;
    const key = line.slice(0, eqIdx).trim();
    let val = line.slice(eqIdx + 1).trim();
    if (
      val.length >= 2 &&
      ((val.startsWith('"') && val.endsWith('"')) ||
        (val.startsWith("'") && val.endsWith("'")))
    ) {
      val = val.slice(1, -1);
    }
    if (process.env[key] === undefined) {
      process.env[key] = val;
    }
  }
}

const rawDbUrl = (process.env.DATABASE_URL || "")
  .trim()
  .replace(/^['"]|['"]$/g, "")
  .replace(/^psql\s+/i, "")
  .trim()
  .replace(/^['"]|['"]$/g, "")
  .trim();
if (!rawDbUrl) {
  console.error("Fatal: DATABASE_URL environment variable is not set.");
  process.exit(1);
}

const sql = neon(rawDbUrl);

function formatDbError(err) {
  const code = err?.code || err?.cause?.code || null;
  const rawMsg =
    (typeof err?.message === "string" && err.message) ||
    (typeof err?.cause?.message === "string" && err.cause.message) ||
    "Unknown database error";
  const detail = rawMsg
    .replace(/postgres(?:ql)?:\/\/[^\s'"]+/gi, "[redacted-db-url]")
    .replace(/(password|secret|token)\s*[:=]\s*\S+/gi, "$1=[redacted]")
    .slice(0, 220);
  return { code, detail };
}
const RAW_ORS_KEY = (process.env.ORS_API_KEY || "").trim();
const ORS_API_KEY =
  RAW_ORS_KEY && !RAW_ORS_KEY.startsWith("YOUR_") ? RAW_ORS_KEY : "";

const ORS_MATRIX_URL =
  "https://api.heigit.org/openrouteservice/v2/matrix/driving-car";
const ORS_TIMEOUT_MS = 2500;
const ORS_COOLDOWN_MS = 5 * 60 * 1000;
let orsCooldownUntil = 0;

const MIN_RADIUS_M = 100;
const MAX_RADIUS_M = 25000;
const MAX_CANDIDATES = 25;

const app = express();
app.disable("x-powered-by");

app.use((req, res, next) => {
  res.setHeader("Access-Control-Allow-Origin", "*");
  res.setHeader("Access-Control-Allow-Methods", "GET,OPTIONS");
  res.setHeader("Access-Control-Allow-Headers", "Content-Type");
  if (req.method === "OPTIONS") return res.sendStatus(204);
  next();
});

function parseStrictNumber(raw) {
  if (typeof raw !== "string") return NaN;
  const trimmed = raw.trim();
  if (trimmed === "") return NaN;
  return Number(trimmed);
}

app.get("/health", (_req, res) => {
  res.set("Cache-Control", "no-store");
  res.json({ ok: true });
});

async function fetchOrsRouteMatrix(userLat, userLng, candidates) {
  if (!ORS_API_KEY) return null;
  if (Date.now() < orsCooldownUntil) return null;

  // ORS strictly expects [longitude, latitude] order
  const locations = [
    [userLng, userLat],
    ...candidates.map((lot) => [Number(lot.longitude), Number(lot.latitude)]),
  ];
  const destinations = candidates.map((_, idx) => idx + 1);

  const payload = {
    locations,
    sources: [0],
    destinations,
    metrics: ["distance", "duration"],
    units: "m",
  };

  const resp = await fetch(ORS_MATRIX_URL, {
    method: "POST",
    headers: {
      Accept: "application/json",
      "Content-Type": "application/json",
      Authorization: ORS_API_KEY,
    },
    body: JSON.stringify(payload),
    signal: AbortSignal.timeout(ORS_TIMEOUT_MS),
  });

  if (!resp.ok) {
    if (resp.status === 429 || resp.status === 403) {
      orsCooldownUntil = Date.now() + ORS_COOLDOWN_MS;
    }
    const errText = await resp.text().catch(() => "");
    throw new Error(`ORS HTTP ${resp.status}: ${errText}`);
  }

  const data = await resp.json();
  const distRow =
    Array.isArray(data?.distances) && Array.isArray(data.distances[0])
      ? data.distances[0]
      : null;
  const durRow =
    Array.isArray(data?.durations) && Array.isArray(data.durations[0])
      ? data.durations[0]
      : null;

  if (!distRow || distRow.length !== candidates.length) {
    throw new Error("Unexpected ORS matrix response shape");
  }

  return { distRow, durRow };
}

app.get("/api/parking/nearby", async (req, res) => {
  const lat = parseStrictNumber(req.query.lat);
  const lng = parseStrictNumber(req.query.lng);
  const rawRadius =
    req.query.radius === undefined
      ? 3000
      : parseStrictNumber(req.query.radius);

  if (!Number.isFinite(lat) || lat < -90 || lat > 90) {
    return res.status(400).json({ error: "Invalid lat (-90..90 required)" });
  }
  if (!Number.isFinite(lng) || lng < -180 || lng > 180) {
    return res.status(400).json({ error: "Invalid lng (-180..180 required)" });
  }
  if (!Number.isFinite(rawRadius) || rawRadius <= 0) {
    return res
      .status(400)
      .json({ error: "Invalid radius (positive meters required)" });
  }

  const radiusM = Math.min(
    MAX_RADIUS_M,
    Math.max(MIN_RADIUS_M, Math.round(rawRadius))
  );

  try {
    const rows = await sql`
      SELECT public.find_nearby_available_lots(
        ${lat}::double precision,
        ${lng}::double precision,
        ${radiusM}::double precision,
        ${MAX_CANDIDATES}::int
      ) AS data
    `;
    const candidates = Array.isArray(rows[0]?.data) ? rows[0].data : [];

    if (candidates.length === 0) {
      res.set("Cache-Control", "no-store");
      return res.json({
        origin: { lat, lng },
        radius_m: radiusM,
        distance_source: "none",
        count: 0,
        lots: [],
      });
    }

    let matrix = null;
    try {
      matrix = await fetchOrsRouteMatrix(lat, lng, candidates);
    } catch (orsErr) {
      console.error("[ORS fallback]", orsErr.message);
    }

    let results = [];
    let distanceSource = "straight_line";

    if (matrix) {
      const { distRow, durRow } = matrix;
      let orsResolvedAny = false;

      for (let i = 0; i < candidates.length; i++) {
        const lot = candidates[i];
        const rawDist = distRow[i];
        const hasRoadDist =
          typeof rawDist === "number" && Number.isFinite(rawDist);

        if (hasRoadDist) {
          orsResolvedAny = true;
          const roadDistanceM = Math.round(rawDist);
          if (roadDistanceM > radiusM) continue;

          const rawDur = durRow ? durRow[i] : null;
          const etaSeconds =
            typeof rawDur === "number" && Number.isFinite(rawDur)
              ? Math.round(rawDur)
              : null;

          results.push({
            ...lot,
            road_distance_m: roadDistanceM,
            eta_seconds: etaSeconds,
          });
        } else if ((lot.straight_line_m ?? Infinity) <= radiusM) {
          results.push({
            ...lot,
            road_distance_m: null,
            eta_seconds: null,
          });
        }
      }

      distanceSource = orsResolvedAny ? "openrouteservice" : "straight_line";

      results.sort((a, b) => {
        const da = a.road_distance_m ?? a.straight_line_m ?? 1e9;
        const db = b.road_distance_m ?? b.straight_line_m ?? 1e9;
        if (da !== db) return da - db;
        return (a.eta_seconds ?? 1e9) - (b.eta_seconds ?? 1e9);
      });
    } else {
      results = candidates.map((lot) => ({
        ...lot,
        road_distance_m: null,
        eta_seconds: null,
      }));
    }

    res.set("Cache-Control", "no-store");
    return res.json({
      origin: { lat, lng },
      radius_m: radiusM,
      distance_source: distanceSource,
      count: results.length,
      lots: results,
    });
  } catch (err) {
    console.error("[/api/parking/nearby]", err);
    const dbErr = formatDbError(err);
    return res.status(500).json({
      error: "Failed to query parking lots",
      code: dbErr.code,
      detail: dbErr.detail,
    });
  }
});

app.get("/api/lots/:deviceId", async (req, res) => {
  const deviceId = req.params.deviceId?.trim();
  if (!deviceId) return res.status(400).json({ error: "Missing deviceId" });

  try {
    const rows = await sql`SELECT public.get_lot_snapshot(${deviceId}::text) AS data`;
    const snapshot = rows[0]?.data;
    if (!snapshot) return res.status(404).json({ error: "Device not found" });

    res.set("Cache-Control", "no-store");
    return res.json(snapshot);
  } catch (err) {
    console.error("[/api/lots/:deviceId]", err);
    const dbErr = formatDbError(err);
    return res.status(500).json({
      error: "Failed to fetch lot snapshot",
      code: dbErr.code,
      detail: dbErr.detail,
    });
  }
});

const port = Number(process.env.PORT) || 3000;
app.listen(port, "0.0.0.0", () => {
  console.log(`SmartPark Render API listening on port ${port}`);
});
