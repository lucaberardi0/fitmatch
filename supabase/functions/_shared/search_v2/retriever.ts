import type { SupabaseClient } from "jsr:@supabase/supabase-js@2";
import {
  buildSizeVariantsForSql,
  cleanDisplayProductName,
  computeBestCouponForOffer,
  computeOfferStats,
  formatDisplayProductName,
  getQueryEmbedding,
  inferGenderFromOffers,
  isValidImageUrl,
  normalizeSize,
  offerMatchesGender,
  type OfferOut,
  type StoreCouponRecord,
} from "../catalog.ts";
import type { CandidateProduct, SearchV2Intent } from "./types.ts";

interface RawOfferRow {
  id?: string;
  product_id?: string | null;
  store_id?: string;
  store_name?: string;
  raw_title?: string;
  current_price?: number;
  original_price?: number | null;
  discount_pct?: number | null;
  product_url?: string;
  image_url?: string | null;
  gallery_images?: unknown;
  available_sizes?: unknown;
  variant_name?: string | null;
  in_stock?: boolean | null;
  shipping_cost?: number | null;
  free_shipping_threshold?: number | null;
  courier?: string | null;
}

interface RawProductRow {
  id: string;
  canonical_name: string;
  brand?: string | null;
  category?: string | null;
  gender?: string | null;
  image_url?: string | null;
  gallery_images?: unknown;
  lexical_score?: number | null;
  similarity?: number | null;
  offers?: RawOfferRow[] | null;
}

export interface RetrievalResult {
  candidates: CandidateProduct[];
  searchedQueries: string[];
  relaxationNote: string | null;
  hadRpcError: boolean;
}

const FTS_STOPWORDS = new Set([
  "per", "con", "senza", "una", "uno", "gli", "dei", "del", "della", "delle", "degli",
  "the", "and", "for", "with", "from", "uomo", "donna", "men", "women", "unisex", "junior",
  "taglia", "numero", "misura", "size", "colore", "euro", "sotto", "sopra",
]);

function normalizeColorTokens(color: string | null): string[] | null {
  if (!color) return null;
  const c = color.trim().toLowerCase();
  const map: Record<string, string[]> = {
    nero: ["nero", "black", "noir"],
    bianco: ["bianco", "white", "blanc"],
    blu: ["blu", "blue", "navy"],
    rosso: ["rosso", "red", "rouge"],
    verde: ["verde", "green", "vert"],
    giallo: ["giallo", "yellow", "jaune"],
    arancione: ["arancione", "orange"],
    grigio: ["grigio", "grey", "gray"],
    rosa: ["rosa", "pink"],
    viola: ["viola", "purple", "violet"],
    marrone: ["marrone", "brown"],
    azzurro: ["azzurro", "celeste", "cyan", "sky"],
  };
  return map[c] ?? [c];
}

function buildFtsQuery(intent: SearchV2Intent, rawQuery?: string): string | null {
  if (intent.is_exact_model_query && intent.specific_model_tokens.length > 0) {
    const clean = intent.specific_model_tokens
      .map((t) => t.toLowerCase().replace(/[^a-z0-9]/g, ""))
      .filter((t) => t.length >= 2 || /^\d+$/.test(t))
      .slice(0, 5);
    return clean.length > 0 ? clean.join(" ") : null;
  }

  const tokenSet = new Set<string>();
  const sources = rawQuery ? [rawQuery] : intent.lexical_queries.slice(0, 4);
  for (const s of sources) {
    const toks = s
      .toLowerCase()
      .normalize("NFD")
      .replace(/[\u0300-\u036f]/g, "")
      .replace(/[^a-z0-9\s]+/g, " ")
      .split(/\s+/)
      .filter((t) => t.length >= 3 && !FTS_STOPWORDS.has(t));
    for (const t of toks) {
      tokenSet.add(t);
      if (tokenSet.size >= 8) break;
    }
    if (tokenSet.size >= 8) break;
  }
  const arr = Array.from(tokenSet);
  if (arr.length === 0) return null;
  return arr.length === 1 ? arr[0] : arr.slice(0, 6).join(" OR ");
}

function normalizeGallery(raw: unknown): string[] | null {
  if (!Array.isArray(raw)) return null;
  const out = raw
    .map((u) => (typeof u === "string" ? u.trim() : ""))
    .filter((u) => isValidImageUrl(u));
  return out.length > 0 ? Array.from(new Set(out)).slice(0, 8) : null;
}

function normalizeOfferSizes(raw: unknown): string[] {
  if (!Array.isArray(raw)) return [];
  const out: string[] = [];
  const seen = new Set<string>();
  for (const item of raw) {
    const norm = normalizeSize(String(item ?? ""));
    if (!norm || seen.has(norm)) continue;
    seen.add(norm);
    out.push(norm);
  }
  return out;
}

function productMatchesSoftGender(
  prodGender: string | null | undefined,
  canonicalName: string,
  targetGender: string | null,
  isAccessory: boolean,
): boolean {
  if (!targetGender) return true;
  const gReq = targetGender.toLowerCase();
  const pg = (prodGender ?? "unisex").toLowerCase();
  const nameLow = canonicalName.toLowerCase();

  if (gReq === "junior") {
    return pg.includes("junior") || pg.includes("kid") || pg.includes("bambin") || /\b(jr|junior|kids|gs|ps|td|bambin[oa])\b/.test(nameLow);
  }

  // Exclude Junior products when adult gender is explicitly requested
  const isJunior = pg.includes("junior") || pg.includes("kid") || pg.includes("bambin") ||
    /\b(jr\.?|junior|kids|bambin[oaie]|ragazz[oa])\b/.test(nameLow);
  if (isJunior) return false;

  const hasDual = pg.includes("uomo") && pg.includes("donna");
  if (hasDual) return true;

  if (isAccessory) {
    // Allow Unisex + target gender, exclude explicit opposite gender
    if (gReq === "uomo") {
      if (pg === "donna" || pg === "women" || pg === "woman") return false;
      if (/\b(donna|donne|women|woman|wmns|lady|damen|femme)\b/.test(nameLow) && !/\b(uomo|men|unisex)\b/.test(nameLow)) {
        return false;
      }
      return true;
    }
    if (gReq === "donna") {
      if (pg === "uomo" || pg === "men" || pg === "man") return false;
      if (/\b(uomo|uomini|mens?|herren|homme)\b/.test(nameLow) && !/\b(donna|women|unisex)\b/.test(nameLow)) {
        return false;
      }
      return true;
    }
    return true;
  }

  // Footwear / apparel strict gender check (allow Unisex only if explicitly Unisex in DB)
  if (pg === "unisex") return true;
  if (gReq === "uomo") return pg.includes("uomo") || pg.includes("men") || pg.includes("male");
  if (gReq === "donna") return pg.includes("donna") || pg.includes("wom") || pg.includes("female");
  return true;
}

function hydrateCandidate(
  row: RawProductRow,
  intent: SearchV2Intent,
  coupons: StoreCouponRecord[],
  sqlGenderApplied: boolean,
): CandidateProduct | null {
  const rawOffers = Array.isArray(row.offers) ? row.offers : [];
  if (rawOffers.length === 0) return null;

  const isAccessory = intent.gender_is_soft_for_accessories;
  const reqSizesNorm = intent.sizes.map((s) => normalizeSize(s)).filter(Boolean);
  const sizeVariantsSet = new Set(
    buildSizeVariantsForSql(
      intent.sizes.length > 0 ? intent.sizes : intent.size,
      intent.gender,
    ) ?? [],
  );

  const validOffers: OfferOut[] = [];
  for (const ro of rawOffers) {
    if (ro.in_stock === false) continue;
    const price = Number(ro.current_price ?? 0);
    if (!Number.isFinite(price) || price <= 0) continue;
    if (intent.max_price != null && price > intent.max_price + 0.01) continue;
    if (intent.min_price != null && price < intent.min_price - 0.01) continue;

    const storeId = String(ro.store_id ?? "").trim().toLowerCase();
    if (intent.store && storeId !== intent.store.toLowerCase()) continue;
    if (intent.excluded_stores.length > 0 && intent.excluded_stores.includes(storeId)) continue;

    const shipCost = ro.shipping_cost != null ? Number(ro.shipping_cost) : null;
    const freeThresh = ro.free_shipping_threshold != null ? Number(ro.free_shipping_threshold) : null;
    const isFreeShip = (shipCost != null && shipCost <= 0.01) ||
      (freeThresh != null && freeThresh > 0 && price >= freeThresh);
    if (intent.free_shipping && !isFreeShip) continue;

    const origPrice = ro.original_price != null ? Number(ro.original_price) : null;
    let discPct = ro.discount_pct != null ? Number(ro.discount_pct) : null;
    if (discPct == null && origPrice != null && origPrice > price + 0.5) {
      discPct = Math.round(((origPrice - price) / origPrice) * 100);
    }
    const isOnSale = (discPct != null && discPct >= 5) || (origPrice != null && origPrice > price + 1);
    if (intent.on_sale && !isOnSale) continue;
    if (intent.min_discount != null && (discPct ?? 0) < intent.min_discount) continue;

    const availSizes = normalizeOfferSizes(ro.available_sizes);
    if (reqSizesNorm.length > 0 && sizeVariantsSet.size > 0) {
      const hasSize = availSizes.some((s) => sizeVariantsSet.has(s));
      if (!hasSize) continue;
    }

    // Soft offer-level gender check for apparel/footwear when SQL didn't already enforce it
    if (!sqlGenderApplied && intent.gender && !isAccessory) {
      if (!offerMatchesGender(ro.raw_title ?? "", ro.product_url ?? null, intent.gender)) continue;
    }

    const effectiveShip = isFreeShip ? 0 : (shipCost ?? 0);
    const totalPrice = Math.round((price + effectiveShip) * 100) / 100;
    const savings = origPrice != null && origPrice > price + 0.5
      ? Math.round((origPrice - price) * 100) / 100
      : null;
    const imgUrl = isValidImageUrl(ro.image_url) ? String(ro.image_url) : null;

    const bestCoupon = computeBestCouponForOffer(
      {
        store_id: storeId,
        price,
        original_price: origPrice,
        discount_pct: discPct,
        is_free_shipping: isFreeShip,
        shipping_cost: shipCost,
      },
      {
        brand: row.brand ?? null,
        category: row.category ?? null,
        canonical_name: row.canonical_name,
      },
      coupons,
    );

    validOffers.push({
      store_id: storeId,
      store_name: String(ro.store_name ?? storeId),
      product_id: row.id,
      title: String(ro.raw_title ?? row.canonical_name),
      brand: row.brand ?? null,
      price: Math.round(price * 100) / 100,
      original_price: origPrice != null ? Math.round(origPrice * 100) / 100 : null,
      discount_pct: discPct != null ? Math.round(discPct) : null,
      savings,
      url: String(ro.product_url ?? ""),
      image_url: imgUrl,
      gallery_images: normalizeGallery(ro.gallery_images),
      available_sizes: availSizes,
      variant_name: ro.variant_name ?? null,
      in_stock: true,
      shipping_cost: shipCost,
      total_price: totalPrice,
      is_free_shipping: isFreeShip,
      shipping_label: isFreeShip ? "Sped. gratis" : (shipCost != null && shipCost > 0 ? `+€${shipCost.toFixed(2)}` : "Sped. std"),
      free_shipping_threshold: freeThresh,
      courier: ro.courier ?? null,
      coupon_code: bestCoupon?.code ?? null,
      coupon_title: bestCoupon?.title ?? null,
      coupon_discount_pct: bestCoupon?.discount_pct ?? null,
      estimated_coupon_price: bestCoupon?.estimated_price ?? null,
    });
  }

  if (validOffers.length === 0) return null;

  // Product-level brand exclusion check
  if (intent.excluded_brands.length > 0) {
    const pText = `${row.brand ?? ""} ${row.canonical_name}`.toLowerCase();
    if (intent.excluded_brands.some((b) => pText.includes(b.toLowerCase()))) return null;
  }

  // Product-level gender check (soft for accessories -> includes Unisex, drops opposite gender & Junior)
  if (!productMatchesSoftGender(row.gender, row.canonical_name, intent.gender, isAccessory)) {
    return null;
  }

  const displayName = formatDisplayProductName(
    cleanDisplayProductName(row.canonical_name, validOffers, row.brand ?? null),
  );
  const stats = computeOfferStats(validOffers, {
    hasExplicitSize: reqSizesNorm.length > 0,
    isFootwear: !isAccessory && /\b(scarp|shoe|runner|trail|calcio|pegasus|clifton|novablast|nimbus|ghost)\b/i.test(row.canonical_name),
  });

  const bestImg = isValidImageUrl(row.image_url)
    ? String(row.image_url)
    : (stats.offers.find((o) => o.image_url)?.image_url ?? null);

  const probe = `${row.canonical_name} ${row.brand ?? ""}`.toLowerCase();
  const hasNegativeHint = intent.negative_concepts.some((neg) => {
    const n = neg.trim().toLowerCase();
    return n.length >= 3 && probe.includes(n);
  });

  return {
    id: row.id,
    canonical_name: displayName || row.canonical_name,
    brand: row.brand ?? null,
    category: row.category ?? null,
    image_url: bestImg,
    gallery_images: normalizeGallery(row.gallery_images) ?? stats.offers.find((o) => o.gallery_images)?.gallery_images ?? null,
    gender: inferGenderFromOffers(
      stats.offers.map((o) => ({ title: o.title, url: o.url })),
      row.gender ?? null,
      isAccessory ? null : intent.gender,
    ),
    offers: stats.offers,
    best_price: stats.best_price,
    highest_price: stats.highest_price,
    cross_store_savings: stats.cross_store_savings,
    distinct_store_count: stats.distinct_store_count,
    best_offer_size_count: stats.best_offer_size_count,
    broad_stock_best_price: stats.broad_stock_best_price,
    lexical_score: Number(row.lexical_score ?? 0),
    semantic_similarity: Number(row.similarity ?? 0),
    rrf_score: 0,
    matched_query_count: 0,
    has_negative_hint: hasNegativeHint,
  };
}

async function fetchActiveCoupons(supabase: SupabaseClient): Promise<StoreCouponRecord[]> {
  try {
    const { data } = await supabase
      .from("store_coupons")
      .select("id,store_id,code,title,discount_type,discount_value,min_spend,only_sale_items,only_full_price,applies_to_brands,excluded_brands,applies_to_categories,match_confidence,ends_at")
      .eq("is_active", true)
      .limit(80);
    return Array.isArray(data) ? (data as StoreCouponRecord[]) : [];
  } catch {
    return [];
  }
}

export async function retrieveCandidatesV2(
  supabase: SupabaseClient,
  intent: SearchV2Intent,
  excludeIds: string[],
  preferredSize?: string | null,
): Promise<RetrievalResult> {
  const searchedQueries: string[] = [];
  let hadRpcError = false;
  let relaxationNote: string | null = null;

  const couponsPromise = fetchActiveCoupons(supabase);
  const sizeCandidates = buildSizeVariantsForSql(
    intent.sizes.length > 0 ? intent.sizes : intent.size,
    intent.gender,
  );
  const prefSizeVariants = preferredSize && !intent.size
    ? new Set(buildSizeVariantsForSql(preferredSize, intent.gender) ?? [])
    : null;
  const colorTokens = normalizeColorTokens(intent.color);

  // CRITICAL: Never pre-filter by category! Many accessories (e.g. swim caps, headphones) sit in 'gear'.
  // Never pass 'Unisex' as a strict SQL gender_filter (it would hide Uomo/Donna items).
  // For accessories, do NOT pass strict gender_filter to SQL so Unisex items are preserved.
  const sqlGenderFilter = (intent.gender_is_soft_for_accessories || intent.gender === "Unisex")
    ? null
    : intent.gender;

  const runLexical = async (
    terms: string[],
    ftsQuery: string | null,
    limit: number,
    override: { gender?: string | null; colorTokens?: string[] | null; brand?: string | null; sizeCandidates?: string[] | null } = {},
  ): Promise<RawProductRow[]> => {
    const { data, error } = await supabase.rpc("search_products_catalog_v5", {
      search_terms: terms.length > 0 ? terms : null,
      brand_filter: override.brand !== undefined ? override.brand : intent.brand,
      allowed_categories: null,
      blocked_categories: null,
      gender_filter: override.gender !== undefined ? override.gender : sqlGenderFilter,
      max_price_filter: intent.max_price,
      min_price_filter: intent.min_price,
      store_filter: intent.store,
      result_limit: limit,
      size_candidates: override.sizeCandidates !== undefined ? override.sizeCandidates : sizeCandidates,
      free_shipping_only: intent.free_shipping,
      on_sale_only: intent.on_sale,
      min_discount_filter: intent.min_discount,
      color_tokens: override.colorTokens !== undefined ? override.colorTokens : colorTokens,
      require_color: Boolean(override.colorTokens !== undefined ? override.colorTokens : colorTokens),
      excluded_brands: intent.excluded_brands.length > 0 ? intent.excluded_brands : null,
      excluded_stores: intent.excluded_stores.length > 0 ? intent.excluded_stores : null,
      sort_mode: intent.sort_by,
      exclude_product_ids: excludeIds.length > 0 ? excludeIds : null,
      fts_query: ftsQuery,
    });
    if (error) {
      console.error("[search_v2] lexical RPC error:", error.code, error.message);
      hadRpcError = true;
      return [];
    }
    return Array.isArray(data) ? (data as RawProductRow[]) : [];
  };

  const runSemantic = async (queryText: string, limit: number, overrideGender?: string | null): Promise<RawProductRow[]> => {
    const emb = await getQueryEmbedding(queryText);
    if (!emb) return [];
    const { data, error } = await supabase.rpc("match_products_semantic_v3", {
      query_embedding: emb,
      match_threshold: 0.28,
      match_count: limit,
      brand_filter: intent.brand,
      excluded_brands: intent.excluded_brands.length > 0 ? intent.excluded_brands : null,
      allowed_categories: null,
      blocked_categories: null,
      gender_filter: overrideGender !== undefined ? overrideGender : sqlGenderFilter,
      max_price_filter: intent.max_price,
      min_price_filter: intent.min_price,
      store_filter: intent.store,
      excluded_stores: intent.excluded_stores.length > 0 ? intent.excluded_stores : null,
      size_candidates: sizeCandidates,
      free_shipping_only: intent.free_shipping,
      on_sale_only: intent.on_sale,
      min_discount_filter: intent.min_discount,
      exclude_product_ids: excludeIds.length > 0 ? excludeIds : null,
    });
    if (error) {
      console.error("[search_v2] semantic RPC error:", error.code, error.message);
      hadRpcError = true;
      return [];
    }
    return Array.isArray(data) ? (data as RawProductRow[]) : [];
  };

  const rawById = new Map<string, RawProductRow>();
  const lexRankById = new Map<string, number>();
  const semRankById = new Map<string, number>();

  const mergeRows = (rows: RawProductRow[], source: "lex" | "sem") => {
    rows.forEach((r, idx) => {
      if (!r?.id) return;
      const existing = rawById.get(r.id);
      if (!existing) {
        rawById.set(r.id, { ...r });
      } else {
        if (source === "lex" && (r.lexical_score ?? 0) > (existing.lexical_score ?? 0)) {
          existing.lexical_score = r.lexical_score;
        }
        if (source === "sem" && (r.similarity ?? 0) > (existing.similarity ?? 0)) {
          existing.similarity = r.similarity;
        }
        if ((!existing.offers || existing.offers.length === 0) && Array.isArray(r.offers) && r.offers.length > 0) {
          existing.offers = r.offers;
        }
      }
      if (source === "lex") {
        const prev = lexRankById.get(r.id);
        if (prev == null || idx + 1 < prev) lexRankById.set(r.id, idx + 1);
      } else {
        const prev = semRankById.get(r.id);
        if (prev == null || idx + 1 < prev) semRankById.set(r.id, idx + 1);
      }
    });
  };

  if (intent.intent_type === "comparison" && intent.comparison_models.length >= 2) {
    const models = intent.comparison_models.slice(0, 4);
    searchedQueries.push(...models);
    const lexCalls = models.map((model) =>
      runLexical([model], model, 24, { brand: null, gender: sqlGenderFilter })
    );
    const results = await Promise.all(lexCalls);
    for (const rows of results) mergeRows(rows, "lex");
  } else {
    const terms = intent.lexical_queries.slice(0, 4);
    searchedQueries.push(...terms);
    const ftsQuery = buildFtsQuery(intent);

    const lexPromise = runLexical(terms, ftsQuery, 65);
    const semPromise = !intent.sort_by && intent.semantic_query.trim().length >= 3
      ? runSemantic(intent.semantic_query, 55)
      : Promise.resolve<RawProductRow[]>([]);

    const [lexRows, semRows] = await Promise.all([lexPromise, semPromise]);
    mergeRows(lexRows, "lex");
    mergeRows(semRows, "sem");

    // If brand filter was too strict (spelling mismatch in DB) on an exact model query, retry once without brand_filter
    if (rawById.size === 0 && intent.is_exact_model_query && intent.brand) {
      const retryLex = await runLexical(terms, ftsQuery, 50, { brand: null });
      mergeRows(retryLex, "lex");
    }

    // Transparent relaxation on explicit size for exact model queries (show other available sizes instead of 0!)
    let sizeRelaxed = false;
    if (rawById.size === 0 && intent.is_exact_model_query && sizeCandidates && sizeCandidates.length > 0 && intent.size) {
      const retryNoSize = await runLexical(terms, ftsQuery, 50, { sizeCandidates: null });
      if (retryNoSize.length > 0) {
        mergeRows(retryNoSize, "lex");
        sizeRelaxed = true;
        relaxationNote = `Non ho trovato la taglia **${intent.size}** in stock per questo modello, ti mostro le altre taglie disponibili.`;
      }
    }

    // Transparent relaxation ONLY on secondary filters (color / strict gender) — NEVER drop subject!
    if (rawById.size === 0 && colorTokens) {
      const retryNoColor = await runLexical(terms, ftsQuery, 50, { colorTokens: null });
      if (retryNoColor.length > 0) {
        mergeRows(retryNoColor, "lex");
        relaxationNote = `Non ho trovato varianti etichettate **${intent.color}**, ti mostro i modelli disponibili più vicini.`;
      }
    }
    if (rawById.size === 0 && sqlGenderFilter) {
      const [retryLexNoGen, retrySemNoGen] = await Promise.all([
        runLexical(terms, ftsQuery, 50, { gender: null }),
        !intent.sort_by ? runSemantic(intent.semantic_query, 40, null) : Promise.resolve<RawProductRow[]>([]),
      ]);
      if (retryLexNoGen.length > 0 || retrySemNoGen.length > 0) {
        mergeRows(retryLexNoGen, "lex");
        mergeRows(retrySemNoGen, "sem");
        relaxationNote = `Non ho trovato varianti etichettate **${intent.gender}**, ti mostro le opzioni **Unisex** disponibili.`;
      }
    }

    // When hydrating after size relaxation, do not drop offers missing that size!
    if (sizeRelaxed) {
      intent = { ...intent, size: null, sizes: [] };
    }
  }

  const coupons = await couponsPromise;
  const sqlGenderApplied = Boolean(sqlGenderFilter && !relaxationNote?.includes("Unisex"));

  const hydrated: CandidateProduct[] = [];
  for (const row of rawById.values()) {
    const c = hydrateCandidate(row, intent, coupons, sqlGenderApplied);
    if (!c) continue;
    const lr = lexRankById.get(c.id) ?? 0;
    const sr = semRankById.get(c.id) ?? 0;
    const lexPart = lr > 0 ? 1.0 / (40 + lr) : 0;
    const semPart = sr > 0 ? 0.9 / (40 + sr) : 0;
    let rrf = (lexPart + semPart) * 2000;
    if (c.has_negative_hint) rrf *= 0.25;
    // Soft preferred-size boost (ranking ONLY — never hides products!)
    if (prefSizeVariants && prefSizeVariants.size > 0) {
      const hasPref = c.offers.some((o) => o.available_sizes.some((s) => prefSizeVariants.has(s)));
      if (hasPref) rrf *= 1.12;
    }
    c.rrf_score = Math.round(rrf * 100) / 100;
    hydrated.push(c);
  }

  // Deduplicate exact same canonical name (keep richer offers)
  const deduped = new Map<string, CandidateProduct>();
  for (const c of hydrated) {
    const key = `${(c.brand ?? "").toLowerCase()}|${c.canonical_name.toLowerCase().replace(/\s+/g, " ").trim()}`;
    const prev = deduped.get(key);
    if (!prev || c.rrf_score > prev.rrf_score || (c.rrf_score === prev.rrf_score && c.offers.length > prev.offers.length)) {
      deduped.set(key, c);
    }
  }

  const finalList = Array.from(deduped.values());
  if (intent.sort_by === "price_asc") {
    finalList.sort((a, b) => (a.best_price ?? 999999) - (b.best_price ?? 999999));
  } else if (intent.sort_by === "price_desc") {
    finalList.sort((a, b) => (b.best_price ?? 0) - (a.best_price ?? 0));
  } else if (intent.sort_by === "discount_desc") {
    finalList.sort((a, b) => {
      const da = a.offers[0]?.discount_pct ?? 0;
      const db = b.offers[0]?.discount_pct ?? 0;
      return db - da;
    });
  } else {
    finalList.sort((a, b) => b.rrf_score - a.rrf_score);
  }

  return {
    candidates: finalList.slice(0, 30),
    searchedQueries: Array.from(new Set(searchedQueries)).slice(0, 6),
    relaxationNote,
    hadRpcError,
  };
}
