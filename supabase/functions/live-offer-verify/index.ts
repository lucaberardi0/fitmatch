import "jsr:@supabase/functions-js/edge-runtime.d.ts";
import { createClient } from "jsr:@supabase/supabase-js@2";
import {
  computeDiscountPct,
  extractNikeSelectedProduct,
  hasSoft404Heading,
  isAllowedMerchantUrl,
  isCategoryRedirect,
  isHomepageRedirect,
  isPriceSane,
  normalizeSizes,
  parseBstnHtml,
  parseCisalfaHtml,
  parseGenericJsonLdHtml,
  parseMaxiSportHtml,
  parseMisterRunningHtml,
  parseNikeWithGtins,
  parseOliunidHtml,
  parseShopifyProductJson,
  parseSoleboxHtml,
  parseTop4RunningHtml,
  parseTradeinnDcJson,
  SHOPIFY_STORES,
  type LiveParseResult,
} from "./live_parsers.ts";

const corsHeaders = {
  "Access-Control-Allow-Origin": "*",
  "Access-Control-Allow-Headers": "authorization, x-client-info, apikey, content-type",
  "Access-Control-Allow-Methods": "POST, OPTIONS",
};

const FETCH_HEADERS: Record<string, string> = {
  "User-Agent":
    "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/124.0.0.0 Safari/537.36",
  "Accept-Language": "it-IT,it;q=0.9,en-US;q=0.8,en;q=0.7",
  Accept: "text/html,application/xhtml+xml,application/json;q=0.9,*/*;q=0.8",
};

const STORE_SHIPPING_RULES: Record<string, { standard: number; free_threshold: number | null; courier: string }> = {
  cisalfa: { standard: 9.9, free_threshold: 99.0, courier: "BRT / GLS" },
  maxisport: { standard: 7.9, free_threshold: 99.0, courier: "GLS / DHL" },
  misterrunning: { standard: 4.9, free_threshold: 49.0, courier: "DHL / UPS" },
  nencini: { standard: 5.9, free_threshold: 100.0, courier: "BRT / UPS / DHL" },
  top4running: { standard: 4.9, free_threshold: 75.0, courier: "DPD / BRT" },
  runningwarehouse: { standard: 10.0, free_threshold: 59.0, courier: "UPS / FedEx / DHL" },
  deporvillage: { standard: 4.99, free_threshold: 80.0, courier: "GLS / DPD" },
  alltricks: { standard: 4.99, free_threshold: 69.0, courier: "Bartolini (BRT)" },
  decathlon: { standard: 4.99, free_threshold: 60.0, courier: "Corriere Espresso" },
  sportler: { standard: 4.95, free_threshold: 100.0, courier: "SDA / Corriere Espresso" },
  nike: { standard: 5.0, free_threshold: 99.0, courier: "UPS / DPD" },
  adidas: { standard: 4.99, free_threshold: 50.0, courier: "Poste / BRT" },
  puma: { standard: 4.95, free_threshold: 50.0, courier: "DHL" },
  tradeinn: { standard: 4.99, free_threshold: null, courier: "DHL / UPS / GLS / Poste" },
  df_sportspecialist: { standard: 8.0, free_threshold: 100.0, courier: "Corriere Espresso" },
  df_sport: { standard: 8.0, free_threshold: 100.0, courier: "Corriere Espresso" },
  sportit: { standard: 5.99, free_threshold: 59.9, courier: "GLS / DHL / InPost" },
  tennis_point: { standard: 5.99, free_threshold: 59.0, courier: "DHL / UPS" },
  basketballstore: { standard: 6.9, free_threshold: 50.0, courier: "BRT / UPS / Poste" },
  nonsolosport: { standard: 5.0, free_threshold: 89.99, courier: "BRT" },
  intersport: { standard: 5.9, free_threshold: 59.0, courier: "GLS / BRT" },
  bshopzone: { standard: 10.0, free_threshold: 100.0, courier: "BRT / SDA / GLS" },
  all4cycling: { standard: 6.5, free_threshold: 79.0, courier: "GLS / BRT / InPost" },
  evolutionbikes: { standard: 6.9, free_threshold: 99.0, courier: "GLS / BRT" },
  irun: { standard: 6.0, free_threshold: 75.0, courier: "BRT / Poste Italiane" },
  bstn: { standard: 8.99, free_threshold: 150.0, courier: "DHL / UPS" },
  footpatrol: { standard: 7.0, free_threshold: 120.0, courier: "DPD / DHL" },
  solebox: { standard: 9.99, free_threshold: 150.0, courier: "DHL / UPS" },
  mistertennis: { standard: 5.9, free_threshold: 49.0, courier: "GLS / Poste Italiane / DHL" },
  oliunid: { standard: 2.4, free_threshold: 39.0, courier: "GLS / UPS / InPost" },
  athletic: { standard: 5.8, free_threshold: 60.0, courier: "Corriere Espresso" },
  animasportiva: { standard: 7.9, free_threshold: 80.0, courier: "Corriere Espresso" },
  pennenteoutdoor: { standard: 5.0, free_threshold: 100.0, courier: "Corriere Espresso" },
  space23: { standard: 5.8, free_threshold: 60.0, courier: "BRT" },
  promstore: { standard: 4.9, free_threshold: 49.0, courier: "BRT / DHL" },
  padelproshop: { standard: 3.99, free_threshold: 100.0, courier: "UPS Standard" },
};

interface DbOfferRow {
  id: string;
  product_id: string | null;
  store_id: string;
  store_name: string;
  raw_title: string;
  current_price: number;
  original_price: number | null;
  discount_pct: number | null;
  product_url: string;
  image_url: string | null;
  gallery_images: unknown;
  available_sizes: unknown;
  in_stock: boolean | null;
  shipping_cost?: number | null;
  free_shipping_threshold?: number | null;
  courier?: string | null;
  last_checked_at: string | null;
}

function jsonResponse(body: unknown, status = 200): Response {
  return new Response(JSON.stringify(body), {
    status,
    headers: { ...corsHeaders, "Content-Type": "application/json" },
  });
}

function normalizeUrlForMatch(raw: string): string {
  try {
    const u = new URL(raw.trim());
    let host = u.hostname.toLowerCase();
    if (host.startsWith("www.")) host = host.slice(4);
    const path = u.pathname.replace(/\/+$/, "").toLowerCase();
    return `${host}${path}`;
  } catch {
    return raw.trim().toLowerCase();
  }
}

function parseJsonStringArray(val: unknown): string[] {
  if (Array.isArray(val)) {
    return val.map((x) => String(x ?? "").trim()).filter(Boolean);
  }
  if (typeof val === "string" && val.trim()) {
    try {
      const parsed = JSON.parse(val);
      if (Array.isArray(parsed)) {
        return parsed.map((x) => String(x ?? "").trim()).filter(Boolean);
      }
    } catch {
      return [];
    }
  }
  return [];
}

function formatOfferForIos(row: DbOfferRow) {
  const sid = (row.store_id || "").toLowerCase().trim();
  const rule = STORE_SHIPPING_RULES[sid] ?? { standard: 4.9, free_threshold: 50.0, courier: "Corriere Espresso" };
  const price = Math.round(Number(row.current_price || 0) * 100) / 100;
  const orig = row.original_price !== null && row.original_price !== undefined ? Math.round(Number(row.original_price) * 100) / 100 : null;
  const disc = row.discount_pct !== null && row.discount_pct !== undefined
    ? Math.round(Number(row.discount_pct) * 10) / 10
    : computeDiscountPct(price, orig);

  const freeThreshold = row.free_shipping_threshold !== null && row.free_shipping_threshold !== undefined
    ? Number(row.free_shipping_threshold)
    : rule.free_threshold;
  const courier = row.courier && row.courier.trim().length > 0 ? row.courier.trim() : rule.courier;
  const shippingCost = (() => {
    if (freeThreshold !== null && freeThreshold > 0 && price >= freeThreshold) return 0.0;
    if (row.shipping_cost !== null && row.shipping_cost !== undefined && Number.isFinite(Number(row.shipping_cost))) {
      return Math.round(Number(row.shipping_cost) * 100) / 100;
    }
    return rule.standard;
  })();
  const isFree = shippingCost <= 0.001;

  const rawSizes = parseJsonStringArray(row.available_sizes);
  const sizes = normalizeSizes(rawSizes, { storeId: sid });
  const rawGallery = parseJsonStringArray(row.gallery_images);
  const gallery: string[] = [];
  if (row.image_url && row.image_url.startsWith("http")) gallery.push(row.image_url);
  for (const g of rawGallery) {
    if (g.startsWith("http") && !gallery.includes(g)) gallery.push(g);
  }

  return {
    store_id: row.store_id,
    store_name: row.store_name || sid,
    product_id: row.product_id,
    title: row.raw_title,
    brand: null,
    price,
    original_price: orig,
    discount_pct: disc,
    savings: orig && orig > price ? Math.round((orig - price) * 100) / 100 : null,
    url: row.product_url,
    image_url: row.image_url,
    gallery_images: gallery.length > 0 ? gallery.slice(0, 8) : null,
    available_sizes: sizes,
    variant_name: null,
    in_stock: row.in_stock ?? true,
    shipping_cost: shippingCost,
    total_price: Math.round((price + shippingCost) * 100) / 100,
    is_free_shipping: isFree,
    shipping_label: isFree ? "Spedizione Gratuita" : `+${shippingCost.toFixed(2)} € sped.`,
    free_shipping_threshold: freeThreshold,
    courier,
    last_checked_at: row.last_checked_at,
  };
}

async function fetchWithTimeout(url: string, headers: Record<string, string>, timeoutMs = 4500): Promise<Response> {
  const controller = new AbortController();
  const timer = setTimeout(() => controller.abort(), timeoutMs);
  try {
    return await fetch(url, {
      headers,
      redirect: "follow",
      signal: controller.signal,
    });
  } finally {
    clearTimeout(timer);
  }
}

async function verifyLiveOffer(row: DbOfferRow): Promise<LiveParseResult> {
  const sid = (row.store_id || "").toLowerCase().trim();
  const url = (row.product_url || "").trim();

  if (!isAllowedMerchantUrl(url)) {
    return {
      verified: false,
      authoritative_sizes: false,
      in_stock: null,
      price: null,
      original_price: null,
      sizes: [],
      source: "ssrf_guard",
      reason: "disallowed_domain",
    };
  }

  // 1. Shopify stores via .js?country=IT
  if (SHOPIFY_STORES.has(sid) && url.includes("/products/")) {
    const jsUrl = `${url.split("?")[0].replace(/\/+$/, "")}.js?country=IT`;
    try {
      const resp = await fetchWithTimeout(jsUrl, { ...FETCH_HEADERS, Accept: "application/json" }, 4500);
      if (resp.status === 404 || resp.status === 410) {
        return {
          verified: true,
          authoritative_sizes: true,
          in_stock: false,
          price: null,
          original_price: null,
          sizes: [],
          source: "edge_shopify_js",
          dead_reason: `http_${resp.status}`,
        };
      }
      if (resp.status === 200) {
        if (resp.url && !isAllowedMerchantUrl(resp.url)) {
          return {
            verified: false,
            authoritative_sizes: false,
            in_stock: null,
            price: null,
            original_price: null,
            sizes: [],
            source: "edge_shopify_js",
            reason: "disallowed_redirect",
          };
        }
        const pj = await resp.json();
        if (pj && typeof pj === "object") {
          return parseShopifyProductJson(pj as Record<string, unknown>, sid, url);
        }
      }
      return {
        verified: false,
        authoritative_sizes: false,
        in_stock: null,
        price: null,
        original_price: null,
        sizes: [],
        source: "edge_shopify_js",
        reason: `http_${resp.status}`,
      };
    } catch (e) {
      return {
        verified: false,
        authoritative_sizes: false,
        in_stock: null,
        price: null,
        original_price: null,
        sizes: [],
        source: "edge_shopify_js",
        reason: String(e),
      };
    }
  }

  // 2. Tradeinn fast DC API (with HTML fallback)
  if (sid === "tradeinn") {
    const idMatch = url.match(/\/(\d{6,12})\/p(?:$|[/?#])/);
    if (idMatch) {
      try {
        const dcResp = await fetchWithTimeout(
          `https://dc.tradeinn.com/${idMatch[1]}`,
          {
            ...FETCH_HEADERS,
            Referer: "https://www.tradeinn.com/",
            Origin: "https://www.tradeinn.com",
            Accept: "application/json",
          },
          4500,
        );
        if (dcResp.status === 200) {
          const payload = await dcResp.json();
          if (payload && typeof payload === "object") {
            const parsed = parseTradeinnDcJson(payload as Record<string, unknown>, url);
            if (parsed.verified) return parsed;
          }
        }
      } catch {
        // fall through to HTML check
      }
    }
  }

  // 3. HTML PDP fetch for Solebox, BSTN, Cisalfa, MaxiSport, Top4Running, MisterRunning, Nike, etc.
  try {
    const resp = await fetchWithTimeout(url, FETCH_HEADERS, 4800);
    if (resp.url && !isAllowedMerchantUrl(resp.url)) {
      return {
        verified: false,
        authoritative_sizes: false,
        in_stock: null,
        price: null,
        original_price: null,
        sizes: [],
        source: "edge_html",
        reason: "disallowed_redirect",
      };
    }
    if (resp.status === 404 || resp.status === 410) {
      return {
        verified: true,
        authoritative_sizes: true,
        in_stock: false,
        price: null,
        original_price: null,
        sizes: [],
        source: "edge_http_probe",
        dead_reason: `http_${resp.status}`,
      };
    }
    if (resp.status === 200 && resp.url) {
      if (isHomepageRedirect(resp.url)) {
        return {
          verified: true,
          authoritative_sizes: true,
          in_stock: false,
          price: null,
          original_price: null,
          sizes: [],
          source: "edge_http_probe",
          dead_reason: "redirected_to_homepage",
        };
      }
      if (isCategoryRedirect(url, resp.url)) {
        return {
          verified: true,
          authoritative_sizes: true,
          in_stock: false,
          price: null,
          original_price: null,
          sizes: [],
          source: "edge_http_probe",
          dead_reason: "redirected_to_category",
        };
      }
    }
    if (resp.status !== 200) {
      return {
        verified: false,
        authoritative_sizes: false,
        in_stock: null,
        price: null,
        original_price: null,
        sizes: [],
        source: "edge_html",
        reason: `http_${resp.status}`,
      };
    }

    const html = await resp.text();
    if (hasSoft404Heading(html)) {
      return {
        verified: true,
        authoritative_sizes: true,
        in_stock: false,
        price: null,
        original_price: null,
        sizes: [],
        source: "edge_http_probe",
        dead_reason: "soft_404_heading",
      };
    }

    if (sid === "solebox") return parseSoleboxHtml(html, resp.url || url);
    if (sid === "bstn") return parseBstnHtml(html, resp.url || url);
    if (sid === "cisalfa") return parseCisalfaHtml(html, resp.url || url);
    if (sid === "maxisport") return parseMaxiSportHtml(html, resp.url || url);
    if (sid === "top4running") return parseTop4RunningHtml(html, resp.url || url);
    if (sid === "misterrunning") return parseMisterRunningHtml(html, resp.url || url);
    if (sid === "mistertennis") return parseMisterRunningHtml(html, resp.url || url, "mistertennis");
    if (sid === "oliunid") return parseOliunidHtml(html, resp.url || url);

    if (sid === "nike") {
      const meta = extractNikeSelectedProduct(html, resp.url || url);
      let inStockGtins: Set<string> | null = null;
      if (meta.style_color && meta.sizes_meta.length > 0) {
        try {
          const gtinUrl =
            `https://api.nike.com/deliver/available_gtins/v3?filter=styleColor(${encodeURIComponent(meta.style_color)})&filter=merchGroup(EU)`;
          const gResp = await fetchWithTimeout(gtinUrl, { ...FETCH_HEADERS, Accept: "application/json" }, 3000);
          if (gResp.status === 200) {
            const gJson = (await gResp.json()) as { objects?: Array<{ gtin?: string; available?: boolean; level?: string }> };
            if (Array.isArray(gJson?.objects)) {
              inStockGtins = new Set(
                gJson.objects
                  .filter((o) => o?.gtin && o?.available === true && o?.level !== "OOS")
                  .map((o) => String(o.gtin)),
              );
            }
          }
        } catch {
          // keep price-only verification when GTIN endpoint times out
        }
      }
      return parseNikeWithGtins(html, resp.url || url, inStockGtins);
    }

    return parseGenericJsonLdHtml(html, resp.url || url);
  } catch (e) {
    return {
      verified: false,
      authoritative_sizes: false,
      in_stock: null,
      price: null,
      original_price: null,
      sizes: [],
      source: "edge_html",
      reason: String(e),
    };
  }
}

const AWIN_PARTNER_STORES = new Set<string>([
  "adidas",
  "bstn",
  "cisalfa",
  "footpatrol",
  "nike",
  "solebox",
]);

async function loadStoreAndLiveCoupons(
  admin: ReturnType<typeof createClient>,
  targetOffer: DbOfferRow,
): Promise<Array<Record<string, unknown>>> {
  const sid = (targetOffer.store_id || "").toLowerCase().trim();
  const couponCols =
    "id,source,external_id,store_id,store_name,awin_merchant_id,offer_type,code,title,description,terms,discount_type,discount_value,min_spend,only_sale_items,only_full_price,applies_to_brands,excluded_brands,applies_to_categories,match_confidence,is_verified,regions,landing_url,affiliate_url,starts_at,ends_at,status,is_active,last_synced_at";

  let dbCoupons: Array<Record<string, unknown>> = [];
  try {
    const { data } = await admin
      .from("store_coupons")
      .select(couponCols)
      .eq("store_id", sid)
      .eq("is_active", true)
      .eq("status", "active")
      .order("ends_at", { ascending: true })
      .limit(20);
    if (Array.isArray(data)) {
      dbCoupons = data as Array<Record<string, unknown>>;
    }
  } catch {
    dbCoupons = [];
  }

  // Optional on-demand Sovrn Product Promo Codes API for non-Awin stores (when SOVRN_SECRET_KEY is configured)
  const sovrnSecret = (Deno.env.get("SOVRN_SECRET_KEY") ?? "").trim();
  const sovrnApiKey = (Deno.env.get("SOVRN_API_KEY") ?? "").trim();
  if (sovrnSecret && sovrnApiKey && !AWIN_PARTNER_STORES.has(sid) && isAllowedMerchantUrl(targetOffer.product_url)) {
    try {
      const qs = new URLSearchParams({
        api_key: sovrnApiKey,
        product_url: targetOffer.product_url,
        include_unverified: "false",
      });
      const resp = await fetchWithTimeout(
        `https://viglink.io/coupons/product?${qs.toString()}`,
        {
          Authorization: `secret ${sovrnSecret}`,
          Accept: "application/json",
        },
        2500,
      );
      if (resp.status === 200) {
        const sj = (await resp.json()) as Record<string, unknown>;
        const rawList = Array.isArray(sj?.coupons)
          ? (sj.coupons as Array<Record<string, unknown>>)
          : Array.isArray(sj?.promo_codes)
            ? (sj.promo_codes as Array<Record<string, unknown>>)
            : [];
        const upserts: Array<Record<string, unknown>> = [];
        for (const item of rawList.slice(0, 6)) {
          const verified = Boolean(item?.verified ?? item?.is_verified ?? item?.status === "verified");
          if (!verified) continue;
          const code = String(item?.code ?? item?.promo_code ?? "").trim() || null;
          const title = String(item?.title ?? item?.description ?? "").trim() || (code ? `Codice ${code}` : "");
          if (!title) continue;
          const desc = String(item?.description ?? "").trim() || null;
          const terms = String(item?.terms ?? item?.restrictions ?? "").trim() || null;
          const pctM = `${title} ${desc ?? ""}`.match(/(\d{1,2})\s*%/);
          const dType = pctM ? "percent" : "unknown";
          const dVal = pctM ? Number(pctM[1]) : null;
          const keyId = `sovrn:${sid}:${(code || title).toLowerCase().replace(/[^a-z0-9]/g, "").slice(0, 24)}`;
          upserts.push({
            id: keyId,
            source: "sovrn",
            external_id: String(item?.id ?? keyId),
            store_id: sid,
            store_name: targetOffer.store_name || sid,
            offer_type: code ? "voucher" : "promotion",
            code,
            title,
            description: desc,
            terms,
            discount_type: dType,
            discount_value: dVal,
            match_confidence: "conditional",
            is_verified: true,
            regions: ["IT", "ALL"],
            landing_url: targetOffer.product_url,
            affiliate_url: String(item?.url ?? item?.affiliate_url ?? "").trim() || null,
            status: "active",
            is_active: true,
            last_synced_at: new Date().toISOString(),
          });
        }
        if (upserts.length > 0) {
          await admin.from("store_coupons").upsert(upserts, { onConflict: "id" });
          const seen = new Set(dbCoupons.map((c) => String(c.id ?? "")));
          for (const u of upserts) {
            if (!seen.has(String(u.id))) dbCoupons.push(u);
          }
        }
      }
    } catch {
      // non-fatal
    }
  }

  return dbCoupons;
}

Deno.serve(async (req: Request) => {
  if (req.method === "OPTIONS") {
    return new Response(null, { status: 204, headers: corsHeaders });
  }
  if (req.method !== "POST") {
    return jsonResponse({ detail: "Method not allowed" }, 405);
  }

  try {
    const body = await req.json().catch(() => ({}));
    const offerId = String(body?.offer_id ?? "").trim();
    const productId = String(body?.product_id ?? "").trim();
    const storeId = String(body?.store_id ?? "").trim().toLowerCase();
    const offerUrl = String(body?.offer_url ?? "").trim();
    const force = Boolean(body?.force);
    const maxAgeMinutes = Math.max(1, Math.min(Number(body?.max_age_minutes ?? 15) || 15, 720));

    if (!offerId && !productId && !offerUrl) {
      return jsonResponse({ detail: "Parametri mancanti: offer_id, product_id o offer_url richiesto." }, 400);
    }

    const supabaseUrl = Deno.env.get("SUPABASE_URL") ?? "";
    const serviceRoleKey = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY") ?? "";
    if (!supabaseUrl || !serviceRoleKey) {
      return jsonResponse({ detail: "Configurazione Supabase mancante." }, 500);
    }

    const admin = createClient(supabaseUrl, serviceRoleKey, {
      auth: { persistSession: false, autoRefreshToken: false },
    });

    const selectCols =
      "id,product_id,store_id,store_name,raw_title,current_price,original_price,discount_pct,product_url,image_url,gallery_images,available_sizes,in_stock,shipping_cost,free_shipping_threshold,courier,last_checked_at";

    let targetOffer: DbOfferRow | null = null;

    if (offerId) {
      const { data } = await admin.from("store_offers").select(selectCols).eq("id", offerId).limit(1);
      if (data && data.length > 0) targetOffer = data[0] as DbOfferRow;
    }

    if (!targetOffer && offerUrl) {
      let q = admin.from("store_offers").select(selectCols).eq("product_url", offerUrl);
      if (storeId) q = q.eq("store_id", storeId);
      const { data } = await q.limit(1);
      if (data && data.length > 0) {
        targetOffer = data[0] as DbOfferRow;
      } else {
        // Fallback by path without query parameters
        const basePath = offerUrl.split("?")[0].replace(/\/+$/, "");
        const lastSlug = basePath.split("/").filter(Boolean).pop() ?? "";
        if (lastSlug.length >= 4) {
          let q2 = admin.from("store_offers").select(selectCols).ilike("product_url", `%${lastSlug}%`);
          if (storeId) q2 = q2.eq("store_id", storeId);
          const { data: cands } = await q2.limit(10);
          if (cands && cands.length > 0) {
            const normTarget = normalizeUrlForMatch(offerUrl);
            const extractTrailingId = (u: string): string | null => {
              const path = u.split("?")[0];
              const matches = [...path.matchAll(/(?<![a-z0-9])(\d{6,12})(?![a-z0-9])/gi)];
              return matches.length > 0 ? matches[matches.length - 1][1] : null;
            };
            const targetNumId = extractTrailingId(offerUrl);
            targetOffer =
              (cands as DbOfferRow[]).find((c) => normalizeUrlForMatch(c.product_url) === normTarget) ??
              (targetNumId
                ? (cands as DbOfferRow[]).find(
                    (c) => (!storeId || c.store_id.toLowerCase() === storeId) && extractTrailingId(c.product_url) === targetNumId,
                  )
                : undefined) ??
              null;
          }
        }
      }
    }

    if (!targetOffer && productId) {
      let q = admin
        .from("store_offers")
        .select(selectCols)
        .eq("product_id", productId)
        .neq("in_stock", false)
        .order("current_price", { ascending: true });
      if (storeId) q = q.eq("store_id", storeId);
      const { data } = await q.limit(1);
      if (data && data.length > 0) targetOffer = data[0] as DbOfferRow;
    }

    if (!targetOffer) {
      return jsonResponse({
        verified: false,
        refreshed: false,
        status: "not_found",
        checked_at: null,
        offer: null,
        sibling_offers: [],
      });
    }

    const resolvedPid = targetOffer.product_id || productId;
    let siblingRows: DbOfferRow[] = [];
    if (resolvedPid) {
      const { data: sibs } = await admin
        .from("store_offers")
        .select(selectCols)
        .eq("product_id", resolvedPid)
        .neq("in_stock", false)
        .gt("current_price", 0)
        .order("current_price", { ascending: true })
        .limit(80);
      if (sibs) siblingRows = sibs as DbOfferRow[];
    }
    if (!siblingRows.some((s) => s.id === targetOffer!.id)) {
      siblingRows = [targetOffer, ...siblingRows];
    }

    const checkedMs = targetOffer.last_checked_at ? Date.parse(targetOffer.last_checked_at) : NaN;
    const ageMinutes = Number.isFinite(checkedMs) ? Math.max(0, (Date.now() - checkedMs) / 60000) : Infinity;

    const sortByTotalPrice = (offers: Array<ReturnType<typeof formatOfferForIos>>) =>
      offers.sort((a, b) => a.total_price - b.total_price);

    if ((!force && ageMinutes < maxAgeMinutes) || (force && ageMinutes < 1.0)) {
      const coupons = await loadStoreAndLiveCoupons(admin, targetOffer);
      return jsonResponse({
        verified: true,
        refreshed: false,
        status: "fresh",
        checked_at: targetOffer.last_checked_at,
        offer: formatOfferForIos(targetOffer),
        sibling_offers: sortByTotalPrice(siblingRows.map(formatOfferForIos)),
        coupons,
      });
    }

    // Live check against merchant PDP/API in parallel with active store/Sovrn coupon loading
    const [live, coupons] = await Promise.all([
      verifyLiveOffer(targetOffer),
      loadStoreAndLiveCoupons(admin, targetOffer),
    ]);
    if (!live.verified) {
      return jsonResponse({
        verified: false,
        refreshed: false,
        status: "unverified",
        reason: live.reason ?? "unverified",
        checked_at: targetOffer.last_checked_at,
        offer: formatOfferForIos(targetOffer),
        sibling_offers: sortByTotalPrice(siblingRows.map(formatOfferForIos)),
        coupons,
      });
    }

    const nowIso = new Date().toISOString();
    const patch: Record<string, unknown> = { last_checked_at: nowIso };
    const oldPrice = targetOffer.current_price !== null ? Number(targetOffer.current_price) : null;
    const oldOrig = targetOffer.original_price !== null ? Number(targetOffer.original_price) : null;
    let priceChanged = false;
    let newResolvedPrice = oldPrice;

    if (live.in_stock === false) {
      patch.in_stock = false;
      patch.available_sizes = [];
    } else {
      if (targetOffer.in_stock === false && live.in_stock === true) {
        patch.in_stock = true;
      }
      if (live.authoritative_sizes && live.sizes.length > 0) {
        patch.available_sizes = live.sizes;
      }
    }

    if (isPriceSane(live.price, oldPrice) && live.price !== null) {
      const roundedP = Math.round(live.price * 100) / 100;
      newResolvedPrice = roundedP;
      if (oldPrice === null || Math.abs(roundedP - oldPrice) > 0.01) {
        patch.current_price = roundedP;
        priceChanged = true;
      }
      let resolvedOrig: number | null = null;
      if (live.original_price !== null && live.original_price > roundedP) {
        resolvedOrig = Math.round(live.original_price * 100) / 100;
      } else if (
        live.original_price === null &&
        oldOrig !== null &&
        oldOrig > roundedP &&
        !SHOPIFY_STORES.has(targetOffer.store_id.toLowerCase()) &&
        targetOffer.store_id.toLowerCase() !== "tradeinn"
      ) {
        resolvedOrig = Math.round(oldOrig * 100) / 100;
      }
      patch.original_price = resolvedOrig;
      patch.discount_pct = computeDiscountPct(roundedP, resolvedOrig);
    } else if (live.original_price !== null && oldPrice !== null && live.original_price > oldPrice) {
      const roundedOrig = Math.round(live.original_price * 100) / 100;
      patch.original_price = roundedOrig;
      patch.discount_pct = computeDiscountPct(oldPrice, roundedOrig);
    }

    const { error: updErr } = await admin.from("store_offers").update(patch).eq("id", targetOffer.id);
    if (updErr) {
      console.error("[live-offer-verify] DB update error:", updErr.message);
    } else if (priceChanged && newResolvedPrice !== null) {
      const cutoff24h = new Date(Date.now() - 24 * 3600 * 1000).toISOString();
      const { data: recentPh } = await admin
        .from("price_history")
        .select("id,price")
        .eq("offer_id", targetOffer.id)
        .gte("recorded_at", cutoff24h)
        .limit(5);
      const alreadySame = (recentPh ?? []).some(
        (ph: { price?: number }) => Math.abs(Number(ph.price ?? 0) - newResolvedPrice!) <= 0.01,
      );
      if (!alreadySame) {
        await admin.from("price_history").insert({ offer_id: targetOffer.id, price: newResolvedPrice });
      }
    }

    const updatedOffer: DbOfferRow = {
      ...targetOffer,
      ...patch,
      available_sizes: patch.available_sizes ?? targetOffer.available_sizes,
      in_stock: (patch.in_stock as boolean | undefined) ?? targetOffer.in_stock,
      current_price: Number(patch.current_price ?? targetOffer.current_price),
      original_price:
        patch.original_price !== undefined ? (patch.original_price as number | null) : targetOffer.original_price,
      discount_pct:
        patch.discount_pct !== undefined ? (patch.discount_pct as number | null) : targetOffer.discount_pct,
      last_checked_at: nowIso,
    };

    const updatedSiblings = siblingRows.map((s) => (s.id === updatedOffer.id ? updatedOffer : s));

    return jsonResponse({
      verified: true,
      refreshed: true,
      status: updatedOffer.in_stock === false ? "sold_out" : "verified",
      source: live.source,
      checked_at: nowIso,
      offer: formatOfferForIos(updatedOffer),
      sibling_offers: sortByTotalPrice(updatedSiblings.map(formatOfferForIos)),
      coupons,
    });
  } catch (err) {
    console.error("[live-offer-verify] Error:", err);
    return jsonResponse({ detail: "Errore interno nella verifica live." }, 500);
  }
});
