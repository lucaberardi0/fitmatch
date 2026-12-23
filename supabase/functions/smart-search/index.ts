import { corsHeaders, jsonResponse } from "../_shared/catalog.ts";
import { runSearchV2 } from "../_shared/search_v2/pipeline.ts";
import type { SearchV2RequestParams } from "../_shared/search_v2/types.ts";

function parseProfileListParam(raw: unknown, maxItems: number): string[] {
  if (Array.isArray(raw)) {
    return raw.map((x) => String(x ?? "").trim()).filter(Boolean).slice(0, maxItems);
  }
  if (typeof raw === "string" && raw.trim()) {
    return raw.split(",").map((x) => x.trim()).filter(Boolean).slice(0, maxItems);
  }
  return [];
}

function normalizeProfileGender(raw: unknown): string | null {
  const s = String(raw ?? "").trim().toLowerCase();
  if (s === "uomo" || s === "men" || s === "male") return "uomo";
  if (s === "donna" || s === "women" || s === "female") return "donna";
  return null;
}

Deno.serve(async (req: Request) => {
  if (req.method === "OPTIONS") {
    return new Response("ok", { headers: corsHeaders });
  }

  const url = new URL(req.url);
  let q = url.searchParams.get("q") ?? "";
  let mode = url.searchParams.get("mode");
  let maxPriceParam = url.searchParams.get("max_price");
  let sizeParam = url.searchParams.get("size");
  let categoryParam = url.searchParams.get("category");
  let storeParam = url.searchParams.get("store");
  let contextQuery = url.searchParams.get("context_query");
  let sessionId = url.searchParams.get("session_id");
  let deviceId = url.searchParams.get("device_id");
  let userId = url.searchParams.get("user_id");
  let preferredSize = url.searchParams.get("preferred_size");
  let preferredGenderParam = url.searchParams.get("preferred_gender");
  let userSportsParam: unknown = url.searchParams.get("user_sports");
  let userBrandsParam: unknown = url.searchParams.get("user_brands");
  let userImageUrl = url.searchParams.get("user_image_url");
  let limit = Number(url.searchParams.get("limit") ?? "35") || 35;
  let noCache = url.searchParams.get("no_cache") === "1";
  let loadMore = url.searchParams.get("load_more") === "1";
  let excludeIds: string[] = [];
  let clientContextState: Record<string, unknown> | null = null;

  const wantsStream = url.searchParams.get("stream") === "1" ||
    (req.headers.get("accept") ?? "").toLowerCase().includes("text/event-stream");

  if (req.method === "POST") {
    const body = await req.json().catch(() => ({}));
    q = String(body?.q ?? q);
    mode = body?.mode ?? mode;
    maxPriceParam = body?.max_price != null ? String(body.max_price) : maxPriceParam;
    sizeParam = body?.size ?? sizeParam;
    categoryParam = body?.category ?? categoryParam;
    storeParam = body?.store ?? storeParam;
    contextQuery = body?.context_query ?? contextQuery;
    sessionId = body?.session_id ?? sessionId;
    deviceId = body?.device_id ?? deviceId;
    userId = body?.user_id ?? userId;
    preferredSize = body?.preferred_size ?? preferredSize;
    preferredGenderParam = body?.preferred_gender ?? preferredGenderParam;
    userSportsParam = body?.user_sports ?? userSportsParam;
    userBrandsParam = body?.user_brands ?? userBrandsParam;
    userImageUrl = body?.user_image_url ?? userImageUrl;
    if (body?.limit != null) limit = Number(body.limit) || limit;
    if (body?.no_cache === true || body?.no_cache === "1") noCache = true;
    if (body?.load_more === true || body?.load_more === "1") loadMore = true;
    if (Array.isArray(body?.exclude_ids)) {
      excludeIds = body.exclude_ids.map((x: unknown) => String(x ?? "").trim()).filter(Boolean).slice(0, 300);
    }
    if (body?.context_state && typeof body.context_state === "object" && !Array.isArray(body.context_state)) {
      clientContextState = body.context_state as Record<string, unknown>;
    }
  }

  q = q.trim();
  if (q.length < 2) {
    return jsonResponse({ detail: "Query troppo corta." }, 400);
  }

  const params: SearchV2RequestParams = {
    q,
    mode,
    maxPriceParam,
    sizeParam,
    categoryParam,
    storeParam,
    contextQuery,
    sessionId,
    deviceId,
    userId,
    preferredSize,
    preferredGender: normalizeProfileGender(preferredGenderParam),
    userSports: parseProfileListParam(userSportsParam, 8),
    userBrands: parseProfileListParam(userBrandsParam, 12),
    userImageUrl,
    limit,
    noCache,
    loadMore,
    excludeIds,
    clientContextState,
  };

  if (!wantsStream) {
    try {
      const result = await runSearchV2(params);
      return jsonResponse(result);
    } catch (err) {
      return jsonResponse({ detail: err instanceof Error ? err.message : "Errore interno" }, 500);
    }
  }

  const encoder = new TextEncoder();
  const stream = new ReadableStream({
    async start(controller) {
      const send = (obj: unknown) => {
        controller.enqueue(encoder.encode(`data: ${JSON.stringify(obj)}\n\n`));
      };
      const started = Date.now();
      try {
        const result = await runSearchV2(params, {
          emitStep: (step) => send({ type: "step", ...step }),
          emitPartial: (partial) => send({ type: "products", elapsed_ms: Date.now() - started, data: partial }),
        });
        send({ type: "result", elapsed_ms: Date.now() - started, data: result });
      } catch (err) {
        send({ type: "error", message: err instanceof Error ? err.message : "Errore interno" });
      } finally {
        controller.close();
      }
    },
  });

  return new Response(stream, {
    headers: {
      ...corsHeaders,
      "Content-Type": "text/event-stream",
      "Cache-Control": "no-cache",
      "Connection": "keep-alive",
    },
  });
});
