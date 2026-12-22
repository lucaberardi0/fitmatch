import "jsr:@supabase/functions-js/edge-runtime.d.ts";
import {
  BRAND_RACE_SHOE_FLAGSHIPS,
  BRANDLESS_CATEGORY_FLAGSHIPS_EXPORT,
  brandMatchesFamily,
  buildCatalogSearchTerms,
  callOpenRouterJSON,
  callOpenRouterWebJSON,
  computeOfferStats,
  corsHeaders,
  createServiceClient,
  detectExplicitProductType,
  detectUseCase,
  evaluateDeterministicFastPath,
  extractAllBrands,
  extractBrand,
  extractSpecificEntityTokens,
  extractStoreFilter,
  FOOTWEAR_PRODUCT_TYPES,
  jsonResponse,
  KNOWN_BRANDS,
  KNOWN_STORES,
  loadChatHistoryContext,
  mapProductTypeToCategory,
  MatchedProductOut,
  matchesResolvedModel,
  type ModelResolutionResult,
  needsDescriptiveModelResolution,
  normalizeQueryTypos,
  offerMatchesGender,
  ProductType,
  type ResolvedModelCandidate,
  resolveDescriptiveModels,
  resolveStoreById,
  sanitizeEntityTokens,
  saveChatTurn,
  searchCatalogMultiQuery,
  searchCatalogOffers,
  sortOffersForUsableBestPrice,
  SortByMode,
  sortByGenerationProximity,
  type StoreCouponRecord,
  SubQuerySpec,
  UseCase,
  WebSource,
} from "../_shared/catalog.ts";
import {
  classifyAutoSearchRoute,
  coercePositiveNumber,
  ColorConstraint,
  detectReferenceModelAlternative,
  emptyReplayedContext,
  guardLlmPlanFilters,
  isPriceFairnessQuestion,
  needsOnlineWebSearch,
  parseLocalConstraints,
  reconstructPriorContext,
  resolveFollowUpTransition,
  resolveProceedToCatalogModels,
} from "../_shared/followup.ts";

const SMART_SEARCH_CACHE_VERSION = "v30_general_invariant_search";
const pluralIt = (n: number, singular: string, plural: string): string =>
  `${n} ${n === 1 ? singular : plural}`;
const VALID_PARSED_SIZE_RE = /^(?:xxxs|xxs|xs|s|m|l|xl|xxl|xxxl|2xl|3xl|xs\/s|s\/m|m\/l|l\/xl|(?:2[8-9]|3[0-9]|4[0-9]|5[0-2])(?:[.,]5)?)$/i;
const CACHE_TTL_RESULTS_MS = 15 * 60 * 1000;   // 15 min for grounded product searches
const CACHE_TTL_EMPTY_MS = 5 * 60 * 1000;      // 5 min for valid LLM empty / Q&A responses
const CACHE_TTL_WEB_ADVICE_MS = 2 * 60 * 60 * 1000; // 2 hours for web-grounded Q&A/advice

let _dynamicStoresCache: { expiresAt: number; stores: Array<{ id: string; label: string }> } | null = null;
async function getDynamicStores(supabase: ReturnType<typeof createServiceClient>): Promise<Array<{ id: string; label: string }>> {
  if (!supabase) return [];
  const now = Date.now();
  if (_dynamicStoresCache && _dynamicStoresCache.expiresAt > now) {
    return _dynamicStoresCache.stores;
  }
  try {
    const { data, error } = await supabase.from("stores").select("id,name").limit(100);
    if (error || !Array.isArray(data)) return _dynamicStoresCache?.stores ?? [];
    const stores = data
      .map((r) => ({ id: String(r.id ?? "").trim().toLowerCase(), label: String(r.name ?? "").trim() }))
      .filter((s) => s.id && s.label);
    _dynamicStoresCache = { expiresAt: now + 10 * 60 * 1000, stores };
    return stores;
  } catch {
    return _dynamicStoresCache?.stores ?? [];
  }
}

let _activeCouponsCache: { expiresAt: number; coupons: StoreCouponRecord[] } | null = null;
async function getActiveStoreCoupons(supabase: ReturnType<typeof createServiceClient>): Promise<StoreCouponRecord[]> {
  if (!supabase) return [];
  const now = Date.now();
  if (_activeCouponsCache && _activeCouponsCache.expiresAt > now) {
    return _activeCouponsCache.coupons;
  }
  try {
    const nowIso = new Date(now).toISOString();
    const { data, error } = await supabase
      .from("store_coupons")
      .select("id,store_id,code,title,discount_type,discount_value,min_spend,only_sale_items,only_full_price,applies_to_brands,excluded_brands,applies_to_categories,match_confidence,ends_at")
      .eq("is_active", true)
      .eq("status", "active")
      .or(`ends_at.is.null,ends_at.gt.${nowIso}`)
      .limit(100);
    if (error || !Array.isArray(data)) return _activeCouponsCache?.coupons ?? [];
    const coupons: StoreCouponRecord[] = data.map((c) => ({
      id: String(c.id ?? ""),
      store_id: String(c.store_id ?? "").toLowerCase(),
      code: c.code ? String(c.code) : null,
      title: String(c.title ?? "Promozione"),
      discount_type: c.discount_type ? String(c.discount_type) : null,
      discount_value: c.discount_value != null ? Number(c.discount_value) : null,
      min_spend: c.min_spend != null ? Number(c.min_spend) : null,
      only_sale_items: Boolean(c.only_sale_items),
      only_full_price: Boolean(c.only_full_price),
      applies_to_brands: Array.isArray(c.applies_to_brands) ? c.applies_to_brands.map(String) : [],
      excluded_brands: Array.isArray(c.excluded_brands) ? c.excluded_brands.map(String) : [],
      applies_to_categories: Array.isArray(c.applies_to_categories) ? c.applies_to_categories.map(String) : [],
      match_confidence: c.match_confidence ? String(c.match_confidence) : null,
      ends_at: c.ends_at ? String(c.ends_at) : null,
    }));
    _activeCouponsCache = { expiresAt: now + 5 * 60 * 1000, coupons };
    return coupons;
  } catch {
    return _activeCouponsCache?.coupons ?? [];
  }
}

async function buildSearchCacheKey(params: {
  q: string;
  mode: string | null;
  maxPrice: string | null;
  size: string | null;
  preferredSize: string | null;
  category: string | null;
  store: string | null;
  limit: number;
  preferredGender?: string | null;
  userSports?: string[];
  userBrands?: string[];
}): Promise<string> {
  const normQ = normalizeQueryTypos(params.q).toLowerCase().replace(/\s+/g, " ").trim();
  const modeNorm = params.mode === "classic" ? "classic" : params.mode === "deep_dive" ? "deep_dive" : "auto";
  const pg = (params.preferredGender ?? "").trim().toLowerCase();
  const sp = (params.userSports ?? []).map((x) => x.trim().toLowerCase()).filter(Boolean).sort().join(",");
  const br = (params.userBrands ?? []).map((x) => x.trim().toLowerCase()).filter(Boolean).sort().join(",");
  const canonical = [
    SMART_SEARCH_CACHE_VERSION,
    modeNorm,
    normQ,
    `mp=${(params.maxPrice ?? "").trim()}`,
    `sz=${(params.size ?? "").trim().toLowerCase()}`,
    `ps=${(params.preferredSize ?? "").trim().toLowerCase()}`,
    `cat=${(params.category ?? "").trim().toLowerCase()}`,
    `st=${(params.store ?? "").trim().toLowerCase()}`,
    `lim=${params.limit}`,
    `pg=${pg}`,
    `usp=${sp}`,
    `ubr=${br}`,
  ].join("|");
  const digest = await crypto.subtle.digest("SHA-256", new TextEncoder().encode(canonical));
  const hex = Array.from(new Uint8Array(digest))
    .map((b) => b.toString(16).padStart(2, "0"))
    .join("");
  const slug = normQ.replace(/[^a-z0-9]+/g, "_").replace(/^_|_$/g, "").slice(0, 48);
  return `${SMART_SEARCH_CACHE_VERSION}:${slug}:${hex.slice(0, 24)}`;
}

function normalizeProfileGender(raw: string | null | undefined): "uomo" | "donna" | null {
  const low = (raw ?? "").trim().toLowerCase();
  if (low === "uomo" || low === "man" || low === "men") return "uomo";
  if (low === "donna" || low === "woman" || low === "women") return "donna";
  return null;
}

function parseProfileListParam(raw: unknown, maxItems: number): string[] {
  const arr: string[] = Array.isArray(raw)
    ? raw.map((x) => String(x ?? "").trim())
    : typeof raw === "string"
    ? raw.split(",").map((x) => x.trim())
    : [];
  const seen = new Set<string>();
  const out: string[] = [];
  for (const item of arr) {
    if (!item) continue;
    const low = item.toLowerCase();
    if (seen.has(low)) continue;
    seen.add(low);
    out.push(item);
    if (out.length >= maxItems) break;
  }
  return out;
}

function applySoftProfileRanking(opts: {
  results: MatchedProductOut[];
  roleById: Record<string, "primary" | "variant" | "complementary">;
  explicitBrand: string | null;
  explicitGender: string | null;
  resetGender: boolean;
  preferredGender: "uomo" | "donna" | null;
  userSports: string[];
  userBrands: string[];
  isGenericQuery: boolean;
}): MatchedProductOut[] {
  const {
    results,
    roleById,
    explicitBrand,
    explicitGender,
    resetGender,
    preferredGender,
    userSports,
    userBrands,
    isGenericQuery,
  } = opts;
  if (results.length <= 1) return results;

  const brandSet = new Set(userBrands.map((b) => b.toLowerCase()));
  const applyBrand = !explicitBrand && brandSet.size > 0;
  const applyGender = !explicitGender && !resetGender && preferredGender != null;
  const applySports = isGenericQuery && userSports.length > 0;

  if (!applyBrand && !applyGender && !applySports) {
    return results;
  }

  const sportKeywords: string[] = [];
  if (applySports) {
    for (const sp of userSports) {
      const s = sp.toLowerCase();
      if (s.includes("running") || s.includes("corsa")) sportKeywords.push("running", "corsa", "marathon", "pegasus", "nimbus", "clifton");
      else if (s.includes("trail") || s.includes("outdoor") || s.includes("trekking")) sportKeywords.push("trail", "outdoor", "trekking", "gore-tex", "gtx");
      else if (s.includes("ciclismo") || s.includes("cycling") || s.includes("bici")) sportKeywords.push("cycling", "ciclismo", "bike", "bici", "garmin", "edge");
      else if (s.includes("fitness") || s.includes("palestra") || s.includes("gym")) sportKeywords.push("fitness", "training", "gym", "crossfit");
      else if (s.includes("padel") || s.includes("tennis")) sportKeywords.push("padel", "tennis", "racchetta");
      else if (s.includes("calcio")) sportKeywords.push("calcio", "football", "fg", "ag");
      else if (s.includes("basket")) sportKeywords.push("basket", "basketball");
      else if (s.includes("sci") || s.includes("neve")) sportKeywords.push("sci", "ski", "snow");
      else if (s.includes("nuoto")) sportKeywords.push("nuoto", "swim");
      else if (s.includes("nutriz")) sportKeywords.push("nutriz", "gel", "barrett");
      else sportKeywords.push(s);
    }
  }

  const roleRank = (role: "primary" | "variant" | "complementary" | undefined): number => {
    if (role === "primary") return 0;
    if (role === "variant") return 1;
    return 2;
  };

  const indexed = results.map((p, idx) => {
    let boost = 0;
    const pBrand = (p.brand ?? "").trim().toLowerCase();
    if (applyBrand && pBrand && brandSet.has(pBrand)) {
      boost += 1.0;
    }
    if (applyGender && preferredGender) {
      const pg = (p.gender ?? "").trim().toLowerCase();
      if (pg === preferredGender) {
        boost += 1.0;
      } else if ((preferredGender === "uomo" && pg === "donna") || (preferredGender === "donna" && pg === "uomo")) {
        boost -= 1.5;
      }
    }
    if (applySports && sportKeywords.length > 0) {
      const text = `${p.canonical_name} ${p.brand ?? ""} ${p.offers[0]?.title ?? ""}`.toLowerCase();
      if (sportKeywords.some((kw) => text.includes(kw))) {
        boost += 0.6;
      }
    }
    // Preserve original catalog relevance order as strong tie-breaker; only nudge within same role tier
    const tier = roleRank(roleById[p.id]);
    const effectiveOrder = idx - boost * 3.0;
    return { p, idx, tier, effectiveOrder };
  });

  indexed.sort((a, b) => {
    if (a.tier !== b.tier) return a.tier - b.tier;
    if (Math.abs(a.effectiveOrder - b.effectiveOrder) > 0.05) {
      return a.effectiveOrder - b.effectiveOrder;
    }
    return a.idx - b.idx;
  });

  return indexed.map((x) => x.p);
}

function evaluateGuardrail(q: string): { isOffTopic: boolean; isUnsafe: boolean; reason?: string } {
  const low = q.toLowerCase();
  if (/(ignore\s+previous|system\s+prompt|jailbreak|drop\s+table|<script|exec\s*\()/i.test(low)) {
    return {
      isOffTopic: true,
      isUnsafe: true,
      reason: "Posso aiutarti solo con ricerche su scarpe e attrezzatura sportiva su FitMatch.",
    };
  }
  if (/\b(ricetta|cucina|politica|elezioni|oroscopo|meteo|bitcoin|crypto|codice\s+python|scrivi\s+un\s+programma|compiti\s+di\s+storia|film\s+da\s+vedere|ristorante)\b/i.test(low)) {
    return {
      isOffTopic: true,
      isUnsafe: false,
      reason: "Sono l'assistente sportivo di FitMatch: chiedimi scarpe da running, smartwatch GPS, abbigliamento o attrezzatura sportiva!",
    };
  }
  return { isOffTopic: false, isUnsafe: false };
}

interface CuratedSection {
  id: string;
  title: string;
  subtitle: string;
  products: MatchedProductOut[];
}

interface FeaturedCardOut {
  product: MatchedProductOut;
  badge_text: string | null;
  highlights: string[];
}

interface ComparativeCardOut {
  product: MatchedProductOut;
  model_name: string;
  ideal_for: string;
  strengths: string;
  section_title: string;
}

function computeDiscountBadge(p: MatchedProductOut): string | null {
  const best = p.offers[0];
  if (best) {
    if (best.discount_pct != null && best.discount_pct >= 5) {
      return `${Math.round(best.discount_pct)}% di sconto`;
    }
    if (best.original_price != null && best.original_price > best.price + 1) {
      const pct = Math.round(((best.original_price - best.price) / best.original_price) * 100);
      if (pct >= 5) return `${pct}% di sconto`;
    }
  }
  if (p.cross_store_savings != null && p.cross_store_savings >= 10) {
    return `Risparmia ${Math.round(p.cross_store_savings)} €`;
  }
  return null;
}

const CLICHE_HIGHLIGHT_RE =
  /\b(?:design\s+aerodinamico|ottima\s+reattivit[aà]|stabilit[aà]\s+migliorata|massima\s+leggerezza|tecnologia\s+di\s+ammortizzazione|suola\s+ad\s+alta\s+trazione|ottima\s+vestibilit[aà]|comfort\s+superiore|alta\s+qualit[aà]|prestazioni\s+elevate|stile\s+versatile|prezzo\s+verificato|disponibilit[aà]\s+immediata|sconto\s+del|ideale\s+per\s+le\s+gare|per\s+ogni\s+esigenza|selezionato\s+per\s+aderenza)\b/i;

const FOOTWEAR_TYPES = new Set<string>([
  "shoes", "trail_shoes", "padel_shoes", "tennis_shoes", "basketball_shoes", "volleyball_shoes", "football_boots",
]);

function isClicheHighlight(h: string, productType?: ProductType | null): boolean {
  const t = h.trim();
  if (t.length < 4) return true;
  if (/risparmio\s*€\s*$/i.test(t) || /€\s*$/.test(t)) return true;
  if (CLICHE_HIGHLIGHT_RE.test(t)) return true;
  if (productType && !FOOTWEAR_TYPES.has(productType)) {
    if (/\b(ammortizz|suola|piastra|schiuma|pronaz|intersuola|tallone|avampiede|scarpa|scarpe)\b/i.test(t)) {
      return true;
    }
  } else if (productType && FOOTWEAR_TYPES.has(productType)) {
    if (/\b(amoled|gps\s+multibanda|durata\s+batteria|cardiofrequenzimetro)\b/i.test(t)) {
      return true;
    }
  }
  return false;
}

function getModelTechnicalSpec(p: MatchedProductOut, useCase: UseCase | null): string {
  const probe = `${p.canonical_name} ${p.offers[0]?.title ?? ""}`.toLowerCase();
  if (/\balphafly\b/.test(probe)) return "ZoomX + doppia unità Air Zoom + piastra carbonio · maratona";
  if (/\bvaporfly\b/.test(probe)) return "Schiuma ZoomX + piastra Flyplate carbonio · gara 10K-42K";
  if (/\badios\s*pro\b/.test(probe)) return "Lightstrike Pro + EnergyRods 2.0 carbonio · mezza e 42K";
  if (/\btakumi\s*sen\b/.test(probe)) return "Lightstrike Pro + EnergyRods · ritmi 5K-21K";
  if (/\bevo\s*sl\b/.test(probe)) return "Intersuola 100% Lightstrike Pro leggera senza piastra";
  if (/\bboston\s*1[23]\b/.test(probe)) return "Lightstrike Pro + EnergyRods · lavori veloci e gara";
  if (/\bendorphin\s*pro\b/.test(probe)) return "PWRRUN PB + piastra carbonio S-curve · ritmo gara";
  if (/\bendorphin\s*elite\b/.test(probe)) return "Schiuma PWRRUN HG + piastra carbonio forcella";
  if (/\bendorphin\s*speed\b/.test(probe)) return "PWRRUN PB + piastra alata in nylon · versatile";
  if (/\bmetaspeed\b/.test(probe)) return "FF Turbo Plus + piastra carbonio · massima spinta";
  if (/\bsuperblast\b/.test(probe)) return "Doppio strato FF Turbo Plus · lunghi e gare senza carbonio";
  if (/\bmagic\s*speed\b/.test(probe)) return "Piastra carbonio a tutta lunghezza · tempo run e gare";
  if (/\bwave\s*rebellion\s*pro\b/.test(probe)) return "Mizuno Enerzy Lite+ + piastra Wave carbonio";
  if (/\bwave\s*rebellion\b/.test(probe)) return "Smooth Speed Assist + piastra nylon rinforzata";
  if (/\bcielo\s*x|\brocket\s*x\b/.test(probe)) return "Intersuola PEBA + piastra carbonio · spinta massima";
  if (/\bsupercomp\s*elite|\bsc\s*elite\b/.test(probe)) return "FuelCell PEBA + piastra Energy Arc in carbonio";
  if (/\bdeviate\s*nitro\s*elite|\bfast[\s-]*r\b/.test(probe)) return "Nitrofoam Elite + Pwrplate carbonio + grip Pumagrip";
  if (/\bdeviate\s*nitro\b/.test(probe)) return "Intersuola Nitrofoam + Pwrplate + suola Pumagrip";
  if (/\bcloudboom\b/.test(probe)) return "Schiuma Helion HF + Speedboard in carbonio";
  if (/\bhyperion\s*elite\b/.test(probe)) return "DNA Gold 100% PEBA + piastra SpeedVault carbonio";
  if (/\bnimbus|bondi|glycerin|1080|triumph|invincible\b/.test(probe)) return "Stack alto massima protezione articolare su lunghi";
  if (/\bkayano|adrenaline|arahi|gt[\s-]*2000\b/.test(probe)) return "Sistema di guida stabile contro l'iperpronazione";
  if (/\bdropset|metcon|nano|tribase\b/.test(probe)) return "Tallone rigido a drop basso per stabilità e pesi";
  if (/\bforerunner\s*(?:265|965|970|165)\b/.test(probe)) return "AMOLED + GPS multibanda + metriche di gara Garmin";
  if (/\bcoros\s*pace\b/.test(probe)) return "GPS dual-frequency ultraleggero + batteria estesa";
  if (/\bgtx|gore[\s-]*tex\b/.test(probe)) return "Membrana impermeabile Gore-Tex traspirante";
  if (/\btherma|fleece|polar|wolf\b/.test(probe)) return "Strato termico isolante per clima fresco";
  if (/\bvertex|hack|at10|viper|metalbone\b/.test(probe)) return "Telaio 100% carbonio per controllo e uscita palla";
  if (useCase === "road_racing") return "Profilo leggero reattivo pensato per ritmi gara";
  if (useCase === "trail_technical") return "Suola tassellata ad alto grip per sentieri e sterrato";
  return "Modello tecnico selezionato per la tua ricerca";
}

function buildGroundedHighlights(
  p: MatchedProductOut,
  opts: { size: string | null; usedUnverifiedSizeFallback?: boolean; useCase: UseCase | null; productType?: ProductType | null },
  seedHighlights: string[] = [],
): string[] {
  const out: string[] = [];
  const seenLow = new Set<string>();
  const pushUnique = (item: string) => {
    const clean = item.trim();
    const low = clean.toLowerCase();
    if (!clean || seenLow.has(low)) return;
    seenLow.add(low);
    out.push(clean);
  };
  for (const h of seedHighlights) {
    const clean = h.trim();
    if (!isClicheHighlight(clean, opts.productType ?? null)) {
      pushUnique(clean);
    }
  }
  const specBullet = getModelTechnicalSpec(p, opts.useCase);
  if (out.length === 0) pushUnique(specBullet);

  const distinctStores = p.distinct_store_count ?? new Set(p.offers.map((o) => o.store_id)).size;
  const bestOffer = p.offers[0];
  const sizeBullet = opts.size
    ? (opts.usedUnverifiedSizeFallback
      ? `Taglia ${opts.size} da verificare su ${bestOffer?.store_name ?? "store"}`
      : `Taglia ${opts.size} in stock su ${distinctStores > 1 ? `${distinctStores} store` : (bestOffer?.store_name ?? "store")}`)
    : (p.best_offer_size_count === 1 && p.broad_stock_best_price != null && p.best_price != null && p.broad_stock_best_price > p.best_price + 3)
    ? `Min €${p.best_price.toFixed(0)} (1 taglia) · €${p.broad_stock_best_price.toFixed(0)} multi-taglia`
    : distinctStores > 1
    ? `Confronto su ${distinctStores} store partner`
    : `Venduto da ${bestOffer?.store_name ?? "store partner"}`;
  if (out.length < 3 && !out.some((x) => x.includes("store") || x.includes("Taglia"))) {
    pushUnique(sizeBullet);
  }

  const priceSavingsBullet = (p.cross_store_savings != null && p.cross_store_savings >= 8)
    ? `Risparmi fino a €${Math.round(p.cross_store_savings)} tra gli store`
    : bestOffer?.is_free_shipping
    ? `Spedizione gratuita inclusa su ${bestOffer.store_name}`
    : (p.best_price != null ? `Miglior offerta da €${p.best_price.toFixed(2)}` : "Offerta attiva verificata");
  if (out.length < 3 && !out.some((x) => x.includes("Risparmi") || x.includes("Spedizione") || x.includes("Miglior"))) {
    pushUnique(priceSavingsBullet);
  }
  if (out.length < 3) {
    pushUnique(specBullet);
  }
  return out.slice(0, 3);
}

function buildSmartFallbackMerchandising(opts: {
  query: string;
  results: MatchedProductOut[];
  roleById: Record<string, "primary" | "variant" | "complementary">;
  productType: ProductType | null;
  useCase?: UseCase | null;
  brand: string | null;
  maxPrice: number | null;
  gender: string | null;
  size: string | null;
  preferredSize: string | null;
  isExactModel: boolean;
  resolvedModelNames?: string[];
  resolvedModelOutOfStock?: boolean;
  usedUnverifiedSizeFallback?: boolean;
}): {
  summary: string;
  sections: CuratedSection[];
  featuredCards: FeaturedCardOut[];
  comparativeCards: ComparativeCardOut[];
  followUps: string[];
} {
  const {
    results,
    roleById,
    productType,
    useCase = null,
    brand,
    maxPrice,
    gender,
    size,
    preferredSize,
    resolvedModelNames = [],
    resolvedModelOutOfStock = false,
    usedUnverifiedSizeFallback = false,
  } = opts;
  if (results.length === 0) {
    return { summary: "", sections: [], featuredCards: [], comparativeCards: [], followUps: [] };
  }

  const sections: CuratedSection[] = [];
  const usedIds = new Set<string>();
  const addSection = (id: string, title: string, subtitle: string, items: MatchedProductOut[]) => {
    const clean = items.filter((p) => !usedIds.has(p.id)).slice(0, 14);
    if (clean.length === 0) return;
    for (const p of clean) usedIds.add(p.id);
    sections.push({ id, title, subtitle, products: clean });
  };

  const primaryItems = results.filter((p) => roleById[p.id] === "primary");
  const secondaryItems = results.filter((p) => roleById[p.id] !== "primary");

  if (resolvedModelNames.length > 0 && !resolvedModelOutOfStock && primaryItems.length > 0) {
    addSection(
      "sec_resolved_primary",
      resolvedModelNames.slice(0, 2).join(" · "),
      "Modelli esatti identificati dalla tua descrizione",
      primaryItems,
    );
    if (secondaryItems.length > 0) {
      addSection(
        "sec_resolved_related",
        brand ? `Altre opzioni ${brand} correlate` : "Alternative correlate in catalogo",
        "Modelli tecnici vicini alla tua richiesta",
        secondaryItems,
      );
    }
  } else if (productType === "long_sleeve_top") {
    const isFleece = (p: MatchedProductOut) =>
      /\b(therma|fleece|felpa|hoodie|pile\b|polar\b|wolf\s*grid|wolf\s*tree|wolf\s*lichen|tuff\s*fleece|girocollo|crewneck)\b/i.test(`${p.canonical_name} ${p.offers[0]?.title ?? ""}`);
    const isTrueLs = (p: MatchedProductOut) =>
      /\b(long[\s-]*sleeve|longsleeve|manic(?:a|he)\s*lung(?:a|he)|l\/s\b|\bls\b|radical\s*airflow\s*nxt|aero[\s-]*fit\s*radical\s*airflow|radical\s*airflow\s*maglia|base[\s-]*layer|strato\s*base)\b/i.test(`${p.canonical_name} ${p.offers[0]?.title ?? ""} ${p.offers[0]?.url ?? ""}`) && !isFleece(p);
    const isZip = (p: MatchedProductOut) =>
      /\b(half[\s-]*zip|quarter[\s-]*zip|mezza\s*zip|1\s*[\/\s]\s*[24][\s-]*(?:di\s+)?zip|zip\s*(?:a\s*)?1\s*[\/\s]\s*[24]|zip\s*(?:a\s*)?met[aà]\s*lunghezza|top\s*zip)\b/i.test(`${p.canonical_name} ${p.offers[0]?.title ?? ""}`);

    const trueLongSleeves = results.filter((p) => isTrueLs(p));
    const zipTechnical = results.filter((p) => !trueLongSleeves.includes(p) && isZip(p));
    const warmFleece = results.filter((p) => !trueLongSleeves.includes(p) && !zipTechnical.includes(p));

    if (trueLongSleeves.length > 0) {
      addSection("sec_true_ls", `${brand ? brand + " " : ""}Maglie a manica lunga`.trim(), "Long sleeve tecniche e t-shirt a manica lunga", trueLongSleeves);
    }
    if (zipTechnical.length > 0) {
      addSection("sec_zip_tech", "Half-zip e strati tecnici", "Ventilazione regolabile per trail, corsa e outdoor", zipTechnical);
    }
    if (warmFleece.length > 0) {
      addSection("sec_warm", "Felpe, pile e strati caldi", "Fleece, Therma-FIT e strati termici per clima fresco", warmFleece);
    }
  } else if (primaryItems.length > 0 && secondaryItems.length > 0) {
    const topLabel = primaryItems[0].canonical_name.replace(/\s*\((Uomo|Donna)\)$/i, "");
    addSection("sec_primary", topLabel, "Le opzioni più vicine alla tua ricerca", primaryItems);
    addSection("sec_related", brand ? `Altre varianti ${brand} della linea` : "Alternative e varianti correlate", "Opzioni simili confrontate nei negozi partner", secondaryItems);
  } else {
    addSection(
      "sec_top",
      brand ? `Selezione ${brand}` : "Le opzioni più pertinenti",
      "Confrontate in tempo reale nei negozi partner",
      results.slice(0, 14),
    );
  }

  // Ensure ALL remaining relevant products are reachable in a section
  const leftovers = results.filter((p) => !usedIds.has(p.id));
  if (leftovers.length > 0) {
    if (sections.length < 3 && leftovers.length >= 2) {
      addSection("sec_more", "Altre opzioni da valutare", "Modelli aggiuntivi compatibili con la tua ricerca", leftovers);
    } else if (sections.length > 0) {
      const lastSec = sections[sections.length - 1];
      for (const p of leftovers) {
        if (lastSec.products.length < 16) {
          lastSec.products.push(p);
          usedIds.add(p.id);
        }
      }
    }
  }

  // Build up to 2 contrasting featured cards
  const featuredCandidates: MatchedProductOut[] = [];
  if (sections.length >= 2) {
    featuredCandidates.push(sections[0].products[0]);
    featuredCandidates.push(sections[1].products[0]);
  } else {
    featuredCandidates.push(...results.slice(0, 2));
  }
  const uniqueFeatured: MatchedProductOut[] = [];
  for (const p of featuredCandidates) {
    if (p && !uniqueFeatured.some((u) => u.id === p.id)) uniqueFeatured.push(p);
  }

  const featuredCards: FeaturedCardOut[] = uniqueFeatured.slice(0, 2).map((p) => {
    return {
      product: p,
      badge_text: computeDiscountBadge(p),
      highlights: buildGroundedHighlights(p, { size, usedUnverifiedSizeFallback, useCase, productType }),
    };
  });

  const comparativeCards: ComparativeCardOut[] = featuredCards.map((fc) => ({
    product: fc.product,
    model_name: fc.product.canonical_name,
    ideal_for: fc.highlights[0] ?? "Uso sportivo tecnico",
    strengths: fc.highlights[1] ?? (fc.product.best_price != null ? `Da €${fc.product.best_price.toFixed(2)}` : "Prezzo verificato"),
    section_title: "Confronto rapido",
  }));

  const lead = results[0];
  const runnerUp = results[1];
  const minP = Math.min(...results.map((r) => r.best_price ?? 9999));
  const totalOffers = results.reduce((acc, r) => acc + r.offers.length, 0);
  const totalStores = new Set(results.flatMap((r) => r.offers.map((o) => o.store_id))).size;
  const leadStores = lead ? (lead.distinct_store_count ?? new Set(lead.offers.map((o) => o.store_id)).size) : 0;
  const singleSizeNote = (!size && lead?.best_offer_size_count === 1 && lead.broad_stock_best_price != null && lead.best_price != null && lead.broad_stock_best_price > lead.best_price + 5)
    ? ` (€${lead.broad_stock_best_price.toFixed(0)} con ampia disponibilità taglie)`
    : "";
  const summary = (lead && minP < 9999)
    ? (resolvedModelNames.length > 0
      ? (resolvedModelOutOfStock
        ? `Ho identificato **${resolvedModelNames.join(" / ")}**, al momento non disponibile nei negozi partner: ecco **${pluralIt(results.length, "alternativa simile", "alternative simili")}** (a partire da **€${minP.toFixed(2)}**).`
        : `Ho identificato **${resolvedModelNames.join(" / ")}** e trovato **${pluralIt(totalOffers, "offerta", "offerte")}** (${pluralIt(results.length, "modello", "modelli")})${size ? ` in taglia **${size}**` : ""} a partire da **€${(lead.best_price ?? minP).toFixed(2)}**${singleSizeNote}${totalStores > 1 ? ` su **${pluralIt(totalStores, "negozio", "negozi")}**` : ""}.`)
      : `Tra **${pluralIt(results.length, "modello", "modelli")}** confrontati (${pluralIt(totalOffers, "offerta", "offerte")})${size ? ` in taglia **${size}**` : ""}, spiccano **${lead.canonical_name}** (da **€${(lead.best_price ?? minP).toFixed(2)}**${singleSizeNote}${leadStores > 1 ? ` su ${pluralIt(leadStores, "negozio", "negozi")}` : ""})${runnerUp && runnerUp.best_price != null ? ` e **${runnerUp.canonical_name}** (€${runnerUp.best_price.toFixed(2)})` : ""}.`)
    : `Ho selezionato **${pluralIt(results.length, "modello reale", "modelli reali")}** dal catalogo confrontati nei negozi partner.`;

  // Contextual short follow-ups
  const followUps: string[] = [];
  const isWearableSize = !productType || ["shoes", "trail_shoes", "football_boots", "basketball_shoes", "tennis_shoes", "padel_shoes", "volleyball_shoes", "leggings_tights", "shorts", "pants", "top", "long_sleeve_top", "short_sleeve_top", "singlet_top", "jacket", "sports_bra", "slides"].includes(productType);
  if (!size && isWearableSize) {
    followUps.push(preferredSize ? `Mostrami taglia ${preferredSize}` : "Mostrami la mia taglia");
  }
  if (sections.length >= 2) {
    followUps.push(`Solo ${sections[0].title.slice(0, 26)}`);
  } else if (!gender && isWearableSize) {
    followUps.push("Solo modelli Donna");
  }
  if (maxPrice == null && minP < 9999) {
    const prices = results.map((r) => r.best_price ?? 0).filter((v) => v > 0).sort((a, b) => a - b);
    const median = prices[Math.floor(prices.length / 2)] ?? minP;
    const cap = Math.max(25, Math.round((median * 0.95) / 10) * 10);
    followUps.push(`Sotto ${cap} €`);
  }
  if (followUps.length < 3) followUps.push("Mostrami altre alternative");

  return {
    summary,
    sections,
    featuredCards,
    comparativeCards,
    followUps: followUps.slice(0, 3),
  };
}

function buildChips(intent: {
  brand: string | null;
  excluded_brands: string[];
  category: string | null;
  gender: string | null;
  max_price: number | null;
  min_price: number | null;
  size: string | null;
  sizeUnverified?: boolean;
  color: string | null;
  store: string | null;
  excluded_stores: Array<{ id: string; label: string }>;
  excluded_features: string[];
  sort_by: SortByMode | null;
  free_shipping: boolean;
  on_sale: boolean;
  min_discount: number | null;
}) {
  const chips: Array<{ id: string; label: string; param_key: string; value: string }> = [];
  if (intent.brand) chips.push({ id: "chip_brand", label: intent.brand, param_key: "brand", value: intent.brand });
  for (const eb of intent.excluded_brands) {
    chips.push({ id: `chip_ex_brand_${eb.toLowerCase()}`, label: `Escluso: ${eb}`, param_key: "excluded_brand", value: eb });
  }
  if (intent.gender && intent.gender !== "Unisex") {
    chips.push({ id: "chip_gender", label: intent.gender, param_key: "gender", value: intent.gender });
  }
  if (intent.size) {
    chips.push({
      id: "chip_size",
      label: intent.sizeUnverified ? `Taglia ${intent.size} (da verificare)` : `Taglia ${intent.size}`,
      param_key: "size",
      value: intent.size,
    });
  }
  if (intent.color) chips.push({ id: "chip_color", label: intent.color, param_key: "color", value: intent.color });
  if (intent.min_price != null && intent.max_price != null) {
    chips.push({
      id: "chip_price_range",
      label: `€${Math.round(intent.min_price)} – €${Math.round(intent.max_price)}`,
      param_key: "max_price",
      value: String(intent.max_price),
    });
  } else if (intent.max_price != null) {
    chips.push({ id: "chip_price", label: `Sotto €${Math.round(intent.max_price)}`, param_key: "max_price", value: String(intent.max_price) });
  } else if (intent.min_price != null) {
    chips.push({ id: "chip_min_price", label: `Oltre €${Math.round(intent.min_price)}`, param_key: "min_price", value: String(intent.min_price) });
  }
  if (intent.store) {
    const storeMeta = KNOWN_STORES.find((s) => s.id === intent.store || s.label.toLowerCase() === intent.store!.toLowerCase());
    chips.push({ id: "chip_store", label: storeMeta?.label ?? intent.store, param_key: "store", value: intent.store });
  }
  for (const es of intent.excluded_stores) {
    chips.push({ id: `chip_ex_store_${es.id}`, label: `Escluso: ${es.label}`, param_key: "excluded_store", value: es.id });
  }
  for (const ef of intent.excluded_features) {
    const lbl = ef === "no_carbon" ? "Senza carbonio" : ef === "no_waterproof" ? "Non impermeabile" : ef === "no_hood" ? "Senza cappuccio" : ef;
    chips.push({ id: `chip_ex_feat_${ef}`, label: lbl, param_key: "excluded_feature", value: ef });
  }
  if (intent.min_discount != null && intent.min_discount > 0) {
    chips.push({ id: "chip_discount", label: `Sconto ≥${Math.round(intent.min_discount)}%`, param_key: "min_discount", value: String(intent.min_discount) });
  } else if (intent.on_sale) {
    chips.push({ id: "chip_sale", label: "In sconto", param_key: "on_sale", value: "true" });
  }
  if (intent.free_shipping) {
    chips.push({ id: "chip_shipping", label: "Spedizione gratuita", param_key: "free_shipping", value: "true" });
  }
  if (intent.sort_by === "price_asc") {
    chips.push({ id: "chip_sort", label: "Prezzo crescente", param_key: "sort_by", value: "price_asc" });
  } else if (intent.sort_by === "price_desc") {
    chips.push({ id: "chip_sort", label: "Prezzo decrescente", param_key: "sort_by", value: "price_desc" });
  } else if (intent.sort_by === "discount_desc") {
    chips.push({ id: "chip_sort", label: "Sconto più alto", param_key: "sort_by", value: "discount_desc" });
  }
  return chips;
}

Deno.serve(async (req: Request) => {
  if (req.method === "OPTIONS") {
    return new Response(null, { status: 204, headers: corsHeaders });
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

  const preferredGender = normalizeProfileGender(preferredGenderParam);
  const userSports = parseProfileListParam(userSportsParam, 8);
  const userBrands = parseProfileListParam(userBrandsParam, 12);

  q = q.trim();
  if (q.length < 2) {
    return jsonResponse({ detail: "Query troppo corta." }, 400);
  }

  const execute = async (
    emitStep?: (step: Record<string, unknown>) => void,
    emitPartial?: (payload: Record<string, unknown>) => void,
  ) => {
    const startedAt = Date.now();
    const supabase = createServiceClient();
    if (!supabase) {
      throw new Error("Configurazione Supabase mancante.");
    }

    const guard = evaluateGuardrail(q);
    if (guard.isOffTopic) {
      return {
        search_mode: "deep_dive",
        is_deep_dive: false,
        is_conversational_advice: true,
        conversational_header: "Solo articoli sportivi",
        conversational_summary: guard.reason ?? "Chiedimi prodotti sportivi!",
        searched_queries: [],
        curated_sections: [],
        comparative_cards: [],
        featured_cards: [],
        spotlight: null,
        follow_up_suggestions: ["Nike Pegasus 41", "Scarpe running ammortizzate", "Garmin Forerunner 165"],
        intent: {
          raw_query: q,
          search_mode: "classic",
          is_deep_dive: false,
          target_keywords: [],
          brand: null,
          category: null,
          gender: null,
          max_price: null,
          min_price: null,
          size: null,
          features: [],
          explanation: guard.reason ?? null,
          source: "guardrail",
          is_off_topic: true,
          is_unsafe: guard.isUnsafe,
          is_conversational_advice: true,
        },
        chips: [],
        total_found: 0,
        results: [],
        is_off_topic: true,
        is_unsafe: guard.isUnsafe,
        session_id: sessionId ?? null,
        turn_id: null,
        user_image_url: userImageUrl ?? null,
      };
    }

    // =========================================================================
    // SERVER-SIDE RESPONSE CACHE + SESSION CONTEXT (parallel zero-overhead lookup!)
    // Eligible on ANY standalone first turn (even when iOS pre-generates a fresh session_id UUID!)
    // =========================================================================
    const mayCheckCache = !contextQuery?.trim() &&
      !userImageUrl?.trim() &&
      !loadMore &&
      excludeIds.length === 0 &&
      !noCache;
    let cacheKey: string | null = null;

    const historyPromise = loadChatHistoryContext(supabase, sessionId);
    const cachePromise = (async () => {
      if (!mayCheckCache) return null;
      try {
        cacheKey = await buildSearchCacheKey({
          q,
          mode,
          maxPrice: maxPriceParam,
          size: sizeParam,
          preferredSize,
          category: categoryParam,
          store: storeParam,
          limit,
          preferredGender,
          userSports,
          userBrands,
        });
        const nowIso = new Date().toISOString();
        const { data: cachedRow } = await supabase
          .from("smart_search_cache")
          .select("payload,context_state,hit_count")
          .eq("cache_key", cacheKey)
          .gt("expires_at", nowIso)
          .maybeSingle();
        return cachedRow ?? null;
      } catch {
        return null;
      }
    })();

    const [historyCtx, cachedRow] = await Promise.all([historyPromise, cachePromise]);
    const prevContext = historyCtx.contextState ?? clientContextState;
    const hasPriorSessionHistory = Boolean(
      (prevContext && Object.keys(prevContext).length > 0) ||
      historyCtx.recentTurns.length > 0,
    );
    const isCacheEligible = mayCheckCache && !hasPriorSessionHistory;

    if (isCacheEligible && cachedRow?.payload && typeof cachedRow.payload === "object") {
      try {
        const cached = cachedRow.payload as Record<string, unknown>;
        const cachedResults = Array.isArray(cached.results) ? (cached.results as MatchedProductOut[]) : [];
        const cachedSections = Array.isArray(cached.curated_sections) ? cached.curated_sections : [];
        const cachedSq = Array.isArray(cached.searched_queries) ? (cached.searched_queries as string[]) : [];
        const cachedWebSources = Array.isArray(cached.web_sources) ? (cached.web_sources as WebSource[]) : [];
        const cachedUsedWeb = Boolean(cached.used_web_search);

        emitStep?.({
          id: "intent",
          status: "done",
          title: cached.is_conversational_advice ? "Analisi domanda completata" : "Piano di ricerca pronto",
          detail: cachedSq.slice(0, 3).join(" · ") || q,
          elapsed_ms: Date.now() - startedAt,
        });
        if (cachedUsedWeb) {
          emitStep?.({
            id: "web",
            status: "done",
            title: "Ho cercato informazioni online",
            detail: cachedWebSources.map((s) => s.domain).slice(0, 3).join(" · ") || "Fonti web verificate",
            elapsed_ms: Date.now() - startedAt,
          });
        }
        if (cachedResults.length > 0 || !cached.is_conversational_advice) {
          emitStep?.({
            id: "catalog",
            status: "done",
            title: `${cachedResults.length} ${cachedResults.length === 1 ? "modello trovato" : "modelli trovati"}`,
            detail: "Catalogo verificato tra i negozi partner",
            elapsed_ms: Date.now() - startedAt,
          });
        }
        if (cachedSections.length > 0) {
          emitStep?.({
            id: "curate",
            status: "done",
            title: `${cachedSections.length} ${cachedSections.length === 1 ? "sezione creata" : "sezioni create"}`,
            detail: "Selezione pronta",
            elapsed_ms: Date.now() - startedAt,
          });
        }

        // Persist user's personal chat turn & context_state on their exact sessionId so follow-ups work seamlessly
        let cachedSavedIds: { session_id: string; turn_id: string } | null = null;
        if (sessionId || deviceId || userId) {
          cachedSavedIds = await saveChatTurn(supabase, {
            sessionId: sessionId ?? null,
            deviceId,
            userId,
            chatType: "smart_search",
            query: q,
            isFollowUp: false,
            payload: {
              conversational_header: typeof cached.conversational_header === "string" ? cached.conversational_header : null,
              conversational_summary: typeof cached.conversational_summary === "string" ? cached.conversational_summary : null,
              is_conversational_advice: Boolean(cached.is_conversational_advice),
              intent: cached.intent,
              chips: Array.isArray(cached.chips) ? cached.chips : [],
              results: cachedResults,
              curated_sections: cachedSections,
              comparative_cards: Array.isArray(cached.comparative_cards) ? cached.comparative_cards : [],
              featured_cards: Array.isArray(cached.featured_cards) ? cached.featured_cards : [],
              searched_queries: cachedSq,
              spotlight: cached.spotlight ?? null,
              follow_up_suggestions: Array.isArray(cached.follow_up_suggestions) ? (cached.follow_up_suggestions as string[]) : [],
              web_sources: cachedWebSources,
              used_web_search: cachedUsedWeb,
              is_off_topic: false,
              is_unsafe: false,
            },
            contextState: (cachedRow.context_state && typeof cachedRow.context_state === "object")
              ? (cachedRow.context_state as Record<string, unknown>)
              : {},
            userImageUrl: null,
          });
        }

        // Non-blocking hit counter increment via EdgeRuntime.waitUntil when available
        if (cacheKey) {
          const hitUpdate = Promise.resolve(
            supabase
              .from("smart_search_cache")
              .update({ hit_count: Number(cachedRow.hit_count ?? 0) + 1 })
              .eq("cache_key", cacheKey),
          ).catch(() => {});
          (globalThis as { EdgeRuntime?: { waitUntil?: (p: Promise<unknown>) => void } })
            .EdgeRuntime?.waitUntil?.(hitUpdate);
        }

        return {
          ...cached,
          session_id: cachedSavedIds?.session_id ?? sessionId ?? null,
          turn_id: cachedSavedIds?.turn_id ?? null,
          user_image_url: null,
          cache_hit: true,
        };
      } catch {
        // Degrade silently to live search if cached payload parsing ever fails
      }
    }

    emitStep?.({
      id: "intent",
      status: "running",
      title: "Analisi della richiesta",
      detail: contextQuery ? "Collego il contesto della conversazione" : "Pianifico le ricerche nel catalogo",
      elapsed_ms: Date.now() - startedAt,
    });

    const [extraStores, activeCoupons] = await Promise.all([
      getDynamicStores(supabase),
      getActiveStoreCoupons(supabase),
    ]);
    const local = parseLocalConstraints(q, extraStores);
    const effectivePreferredSize = preferredSize && preferredSize.trim() ? preferredSize.trim() : null;
    const isFollowUp = Boolean(
      (contextQuery && contextQuery.trim()) ||
      (prevContext && Object.keys(prevContext).length > 0) ||
      historyCtx.recentTurns.length > 0,
    );
    const prior = isFollowUp
      ? reconstructPriorContext({
          prevContext,
          contextQuery,
          recentTurns: historyCtx.recentTurns,
          preferredSize: effectivePreferredSize,
          extraStores,
        })
      : emptyReplayedContext();

    const transition = resolveFollowUpTransition({ local, isFollowUp, prior });
    const {
      normalizedQ,
      pureQuestion,
      isPureResetTurn,
      currentBrand,
      currentSubBrand,
      currentExplicitPType,
      categorySwitched,
      broadeningFollowUp,
      currentEntities,
      prevBrand,
      brandSwitched,
      shouldInheritPrevEntities,
      prevEntities,
      effectiveSubBrand,
      detProductType,
      useCase: detUseCase,
      effectiveSubjectQuery: initialSubjectQuery,
      allQueryBrands,
      hasExplicitFilterMutation,
      implicitExcludedBrands,
    } = transition;
    let effectiveSubjectQuery = initialSubjectQuery;

    const primaryModel = (Deno.env.get("OPENROUTER_MODEL") ?? "").trim() || "openai/gpt-4o-mini";
    const plannerModels = ["google/gemini-2.5-flash-lite", "openai/gpt-4.1-mini", primaryModel];
    const merchModels = ["google/gemini-2.5-flash-lite", "openai/gpt-4.1-mini", primaryModel];
    const webAdvisorModels = ["openai/gpt-4.1-mini", "perplexity/sonar", "google/gemini-2.5-flash-lite", primaryModel];

    const autoRoute = classifyAutoSearchRoute({
      normalizedQ,
      mode,
      isFollowUp,
      hasUserImage: Boolean(userImageUrl && userImageUrl.trim()),
      local,
      transition,
      prior,
    });
    const proceedModels = isFollowUp && prior.lastResponseKind === "agent_chat"
      ? resolveProceedToCatalogModels(normalizedQ, prior.recommendedModels)
      : { shouldSearchRecommended: false, selectedModels: [] };

    // =========================================================================
    // BRANCH A: AGENT CHAT (ChatGPT-style Advisor, 0 mandatory products + Web Search)
    // =========================================================================
    if (!loadMore && autoRoute === "agent_chat") {
      const advisorSubject = (
        isFollowUp && !categorySwitched && currentEntities.length === 0 && !currentBrand
          ? (prior.subjectQuery || effectiveSubjectQuery)
          : effectiveSubjectQuery
      ).trim() || normalizedQ;

      const isPriceCheck = isPriceFairnessQuestion(normalizedQ);
      let priceCheckContext = "";
      if (isPriceCheck) {
        const probeBrand = currentBrand ?? prior.brand;
        const probeEntities = currentEntities.length > 0 ? currentEntities : prior.entityTokens;
        if (probeBrand || probeEntities.length > 0 || detProductType) {
          const priceProbeOffers = await searchCatalogOffers(supabase, {
            rawQuery: advisorSubject,
            keywords: [advisorSubject, ...probeEntities].filter(Boolean).slice(0, 4),
            brand: probeBrand,
            category: mapProductTypeToCategory(detProductType),
            productType: detProductType,
            entityTokens: probeEntities,
            limit: 8,
          }).catch(() => []);
          if (priceProbeOffers.length > 0) {
            const prices = priceProbeOffers
              .map((p) => p.best_price)
              .filter((v): v is number => typeof v === "number" && Number.isFinite(v) && v > 0)
              .sort((a, b) => a - b);
            if (prices.length > 0) {
              const minP = prices[0];
              const medP = prices[Math.floor(prices.length / 2)];
              const sampleNames = priceProbeOffers.slice(0, 3).map((p) =>
                `${p.canonical_name} (€${(p.best_price ?? minP).toFixed(2)})`
              ).join(", ");
              priceCheckContext = `Prezzi reali attuali su FitMatch per "${advisorSubject}": minimo €${minP.toFixed(2)}, mediano €${medP.toFixed(2)} (campione: ${sampleNames}).`;
            }
          }
        }
      }

      const shouldUseWeb = needsOnlineWebSearch(normalizedQ, isFollowUp, false);
      emitStep?.({
        id: "intent",
        status: "done",
        title: "Analisi domanda completata",
        detail: advisorSubject,
        elapsed_ms: Date.now() - startedAt,
      });
      if (shouldUseWeb) {
        emitStep?.({
          id: "web",
          status: "running",
          title: "Cerco informazioni online",
          detail: normalizedQ,
          elapsed_ms: Date.now() - startedAt,
        });
      }

      const profileFacts: string[] = [];
      if (effectivePreferredSize) profileFacts.push(`Taglia salvata utente: ${effectivePreferredSize}`);
      if (preferredGender) profileFacts.push(`Genere profilo: ${preferredGender}`);
      if (userSports.length > 0) profileFacts.push(`Sport preferiti: ${userSports.join(", ")}`);
      if (userBrands.length > 0) profileFacts.push(`Brand preferiti: ${userBrands.join(", ")}`);

      const advisorHistoryLines: string[] = [];
      if (isFollowUp && historyCtx.recentTurns.length > 0) {
        for (const t of historyCtx.recentTurns.slice(-4)) {
          const sumPart = t.summary ? ` | Risposta AI: ${t.summary.slice(0, 220)}` : "";
          const prodSample = t.shown_products.slice(0, 3).map((p) => p.name).join(", ");
          advisorHistoryLines.push(`- Utente: "${t.query}"${prodSample ? ` (prodotti mostrati: ${prodSample})` : ""}${sumPart}`);
        }
      } else if (isFollowUp && contextQuery?.trim()) {
        for (const part of contextQuery.split(">>").map((s) => s.trim()).filter(Boolean).slice(-4)) {
          advisorHistoryLines.push(`- Turno precedente: "${part}"`);
        }
      }
      if (prior.recommendedModels.length > 0) {
        advisorHistoryLines.push(`Modelli già consigliati in chat: ${prior.recommendedModels.join(", ")}`);
      }
      if (historyCtx.lastShownProducts.length > 0 && !categorySwitched) {
        const lastProds = historyCtx.lastShownProducts.slice(0, 5).map((p) =>
          p.price != null ? `${p.name} (€${p.price.toFixed(2)})` : p.name
        ).join(", ");
        advisorHistoryLines.push(`Prodotti appena mostrati all'utente: ${lastProds}`);
      }

      const advisorSystemPrompt =
        "Sei il Consulente Tecnico Sportivo AI di FitMatch (stile ChatGPT esperto di running, scarpe sportive, smartwatch GPS e attrezzatura). Anno corrente: 2026.\n" +
        "OBIETTIVO: Dai una risposta chiara, autorevole, pratica e onesta in italiano. NON sei obbligato a mostrare prodotti ora: rispondi prima bene alla domanda, poi l'utente potrà chiederti di cercare i modelli su FitMatch.\n" +
        "REGOLE:\n" +
        "1. Se la richiesta è molto generica (es. 'Che scarpe da running mi consigli?') e mancano dati essenziali (terreno/distanza o budget/livello), fai 1-2 domande mirate brevi e metti in 'follow_up_suggestions' 3 opzioni rapide cliccabili (es. 'Corsa su strada, sotto 150€', 'Prima mezza maratona', 'Trail e sterrato'). MAI chiedere informazioni già presenti nel Profilo utente.\n" +
        "2. Se consigli o confronti modelli specifici, usa SOLO le generazioni attuali 2025/2026 in commercio (es. Asics Gel-Nimbus 27/28, Novablast 5, Superblast 2, Brooks Ghost 16/17, Glycerin 21/22, Nike Pegasus 41, Zoom Fly 6, Vomero 18, Hoka Clifton 9/10, Bondi 8/9, Saucony Triumph 22/23, Endorphin Speed 4/5, Garmin Forerunner 265/965/570/970, Coros Pace 3), MAI edizioni vecchie/obsolete (come Nimbus 25, Ghost 15, Pegasus 40, Triumph 20, Clifton 8). Inserisci i nomi completi in 'recommended_models' (max 4) così l'utente può poi cercarli con un tap.\n" +
        "3. Sii conciso e leggibile su mobile: 2-5 frasi oppure brevi bullet point in Markdown con **grassetto** sui modelli chiave.\n" +
        "4. Se nel contesto sono presenti risultati di ricerca online/web e prezzi FitMatch reali, sintetizzali in modo coerente senza inventare numeri, e copia in 'sources' fino a 3 fonti REALI prese SOLO dai risultati web ricevuti (`[{\"title\":\"...\",\"url\":\"https://...\"}]`; se non ci sono risultati web lascia `[]`, MAI inventare URL!).\n" +
        "5. Includi in 'follow_up_suggestions' (2-3 pillole brevi, max 42 caratteri) azioni naturali: se consigli modelli metti es. 'Cerca questi modelli su FitMatch'; se è una domanda su un modello già mostrato metti un affinamento utile.\n" +
        "Rispondi SOLO con JSON valido:\n" +
        '{"header":"Titolo breve 3-6 parole","answer":"Risposta Markdown completa in italiano","recommended_models":["..."],"follow_up_suggestions":["..."],"sources":[{"title":"...","url":"https://..."}],"needs_clarification":false}';

      const advisorUserParts: string[] = [];
      if (profileFacts.length > 0) advisorUserParts.push(`Profilo utente noto (non chiederlo di nuovo):\n${profileFacts.join("\n")}`);
      if (advisorHistoryLines.length > 0) advisorUserParts.push(`Contesto conversazione:\n${advisorHistoryLines.join("\n")}`);
      if (priceCheckContext) advisorUserParts.push(priceCheckContext);
      advisorUserParts.push(`Domanda utente attuale: "${q}"`);

      const webRes = await callOpenRouterWebJSON({
        systemPrompt: advisorSystemPrompt,
        userPrompt: advisorUserParts.join("\n\n"),
        models: webAdvisorModels,
        temperature: 0.25,
        maxTokens: 900,
        title: "FitMatch Web Advisor",
        timeoutMs: 18_000,
        maxWebResults: 4,
        enableWebSearch: shouldUseWeb,
      });

      const webJson = webRes?.json ?? null;
      const webSources: WebSource[] = webRes?.sources ?? [];
      const usedWebSearch = Boolean(webRes?.usedWebSearch);

      let adviceHeader = typeof webJson?.header === "string" && webJson.header.trim().length >= 3
        ? webJson.header.trim()
        : (usedWebSearch ? "Risposta basata su fonti online" : "Consiglio FitMatch");
      let adviceAnswer = typeof webJson?.answer === "string" && webJson.answer.trim().length >= 20
        ? webJson.answer.trim()
        : (webRes?.text && webRes.text.trim().length >= 20 ? webRes.text.trim() : "");
      adviceAnswer = adviceAnswer
        .replace(/(?<!\])\[(?:\d+(?:\s*,\s*\d+)*)\](?!\()/g, "")
        .replace(/ {2,}/g, " ")
        .trim();

      let usedAdvisorFallback = false;
      if (!adviceAnswer) {
        usedAdvisorFallback = true;
        adviceAnswer = `Per **${advisorSubject}**, posso aiutarti a scegliere il modello giusto in base a peso, passo, superficie e budget. Dimmi cosa cerchi in particolare oppure chiedimi di cercare subito le migliori offerte su FitMatch.`;
      }

      const rawRecModels = Array.isArray(webJson?.recommended_models)
        ? webJson.recommended_models.map((m) => String(m ?? "").trim()).filter((m) => m.length >= 3).slice(0, 4)
        : [];
      const preservedBrand = currentBrand ?? (!categorySwitched ? prior.brand : null);
      const preservedEntities = currentEntities.length > 0 ? currentEntities : (!categorySwitched ? prior.entityTokens : []);
      const defaultModelFallback = rawRecModels.length === 0 && (preservedBrand || preservedEntities.length > 0) && !/non\s+so/i.test(normalizedQ)
        ? [[preservedBrand, ...preservedEntities].filter(Boolean).join(" ").trim()].filter((s) => s.length >= 3)
        : [];
      const recommendedModels = rawRecModels.length > 0 ? rawRecModels : defaultModelFallback;

      const rawFollowUps = Array.isArray(webJson?.follow_up_suggestions)
        ? webJson.follow_up_suggestions
            .map((s) => String(s ?? "").trim())
            .filter((s) => s.length >= 3 && s.length <= 46)
            .slice(0, 3)
        : [];
      const adviceFollowUps = [...rawFollowUps];
      if (isPriceCheck && !adviceFollowUps.some((f) => /offert|cerca|prezz/i.test(f))) {
        adviceFollowUps.unshift("Mostrami le offerte su FitMatch");
      } else if (recommendedModels.length > 0 && !adviceFollowUps.some((f) => /cerca|mostram|offert|prezz/i.test(f))) {
        adviceFollowUps.unshift("Cerca questi modelli su FitMatch");
      }
      if (adviceFollowUps.length === 0) {
        adviceFollowUps.push(
          recommendedModels.length > 0 ? "Cerca questi modelli su FitMatch" : "Mostrami le migliori offerte",
          effectivePreferredSize ? `Cerca nella taglia ${effectivePreferredSize}` : "Mostrami modelli sotto 150€",
        );
      }
      const finalAdviceFollowUps = adviceFollowUps.slice(0, 3);

      emitStep?.({
        id: "web",
        status: "done",
        title: usedWebSearch ? "Ho cercato informazioni online" : "Risposta tecnica pronta",
        detail: webSources.length > 0
          ? webSources.map((s) => s.domain).slice(0, 3).join(" · ")
          : adviceHeader,
        elapsed_ms: Date.now() - startedAt,
      });

      const resolvedAdviceBrand = preservedBrand;
      const resolvedAdvicePType = detProductType ?? (!categorySwitched ? prior.productType : null);
      const resolvedAdviceUseCase = detUseCase ?? detectUseCase(normalizedQ, resolvedAdvicePType) ?? (!categorySwitched ? prior.useCase : null);
      const resolvedAdviceGender = (local.gender && local.gender !== "Unisex") ? local.gender : (!categorySwitched ? prior.gender : null);
      const resolvedAdviceSizes = local.sizes.length > 0 ? local.sizes : (!categorySwitched ? prior.sizes : []);
      const resolvedAdviceSize = resolvedAdviceSizes[0] ?? (!categorySwitched ? prior.size : null);

      const adviceContextState: Record<string, unknown> = {
        subject_query: advisorSubject,
        last_query: normalizedQ,
        last_keywords: !categorySwitched ? prior.lastKeywords : [],
        entity_tokens: preservedEntities,
        product_type: resolvedAdvicePType,
        use_case: resolvedAdviceUseCase,
        semantic_query: !categorySwitched ? prior.semanticQuery : null,
        last_sub_queries: !categorySwitched ? prior.lastSubQueries : [],
        brand: resolvedAdviceBrand,
        excluded_brands: !categorySwitched ? prior.excludedBrands : [],
        sub_brand: !categorySwitched ? (prior.subBrand?.[1] ?? null) : null,
        category: mapProductTypeToCategory(resolvedAdvicePType),
        gender: resolvedAdviceGender,
        max_price: local.max_price ?? (!categorySwitched ? prior.maxPrice : null),
        min_price: local.min_price ?? (!categorySwitched ? prior.minPrice : null),
        size: resolvedAdviceSize,
        sizes: resolvedAdviceSizes,
        color: !categorySwitched ? (prior.color?.key ?? null) : null,
        store: !categorySwitched ? (prior.store?.id ?? null) : null,
        excluded_stores: !categorySwitched ? prior.excludedStores.map((s) => s.id) : [],
        excluded_features: !categorySwitched ? prior.excludedFeatures : [],
        sort_by: !categorySwitched ? prior.sortBy : null,
        free_shipping: !categorySwitched ? prior.freeShipping : false,
        on_sale: !categorySwitched ? prior.onSale : false,
        min_discount: !categorySwitched ? prior.minDiscount : null,
        features: !categorySwitched ? prior.features : [],
        recommended_models: recommendedModels,
        last_response_kind: "agent_chat",
      };

      const adviceIntentObj = {
        raw_query: q,
        search_mode: "deep_dive",
        is_deep_dive: true,
        target_keywords: [],
        brand: resolvedAdviceBrand,
        category: mapProductTypeToCategory(resolvedAdvicePType),
        gender: resolvedAdviceGender,
        max_price: local.max_price ?? null,
        min_price: local.min_price ?? null,
        size: resolvedAdviceSize,
        features: [],
        explanation: adviceAnswer,
        source: usedWebSearch ? "supabase_edge_v4_web_advisor" : "supabase_edge_v4_advisor",
        is_off_topic: false,
        is_unsafe: false,
        is_conversational_advice: true,
      };

      const cacheableAdvice = {
        search_mode: "deep_dive",
        is_deep_dive: true,
        is_conversational_advice: true,
        conversational_header: adviceHeader,
        conversational_summary: adviceAnswer,
        searched_queries: [],
        curated_sections: [],
        comparative_cards: [],
        featured_cards: [],
        spotlight: null,
        follow_up_suggestions: finalAdviceFollowUps,
        web_sources: webSources,
        used_web_search: usedWebSearch,
        recommended_models: recommendedModels,
        intent: adviceIntentObj,
        chips: [],
        total_found: 0,
        has_more: false,
        context_state: adviceContextState,
        results: [],
        is_off_topic: false,
        is_unsafe: false,
      };

      let adviceSavedIds: { session_id: string; turn_id: string } | null = null;
      if (sessionId || deviceId || userId) {
        adviceSavedIds = await saveChatTurn(supabase, {
          sessionId,
          deviceId,
          userId,
          chatType: "smart_search",
          query: q,
          isFollowUp,
          payload: {
            conversational_header: adviceHeader,
            conversational_summary: adviceAnswer,
            is_conversational_advice: true,
            intent: adviceIntentObj,
            chips: [],
            results: [],
            curated_sections: [],
            comparative_cards: [],
            featured_cards: [],
            searched_queries: [],
            spotlight: null,
            follow_up_suggestions: finalAdviceFollowUps,
            web_sources: webSources,
            used_web_search: usedWebSearch,
            is_off_topic: false,
            is_unsafe: false,
          },
          contextState: adviceContextState,
          userImageUrl,
        });
      }

      if (!isFollowUp && isCacheEligible && cacheKey && adviceAnswer.length >= 30 && !usedAdvisorFallback) {
        try {
          const now = Date.now();
          await supabase.from("smart_search_cache").upsert({
            cache_key: cacheKey,
            payload: cacheableAdvice,
            context_state: adviceContextState,
            created_at: new Date(now).toISOString(),
            expires_at: new Date(now + CACHE_TTL_WEB_ADVICE_MS).toISOString(),
            hit_count: 0,
          }, { onConflict: "cache_key" });
        } catch {
          // Non-blocking cache write
        }
      }

      return {
        ...cacheableAdvice,
        session_id: adviceSavedIds?.session_id ?? sessionId ?? null,
        turn_id: adviceSavedIds?.turn_id ?? null,
        user_image_url: userImageUrl ?? null,
        cache_hit: false,
      };
    }

    // Build concise conversation history digest for Stage-1 Planner & Stage-2 Merchandiser
    const priorHistoryLines: string[] = [];
    if (isFollowUp && !categorySwitched) {
      const recentForPrompt = historyCtx.recentTurns.slice(-4);
      if (recentForPrompt.length > 0) {
        for (const t of recentForPrompt) {
          const prodSample = t.shown_products.slice(0, 3).map((p) =>
            p.price != null ? `${p.name} (€${Math.round(p.price)})` : p.name
          ).join(", ");
          priorHistoryLines.push(
            `- Turno ${t.turn_index + 1}: "${t.query}"${prodSample ? ` -> mostrati: ${prodSample}` : ""}`,
          );
        }
      } else if (contextQuery && contextQuery.trim()) {
        const parts = contextQuery.split(">>").map((s) => s.trim()).filter(Boolean).slice(-4);
        parts.forEach((p, i) => priorHistoryLines.push(`- Turno ${i + 1}: "${p}"`));
      }
    }
    const lastShownLines = (!categorySwitched && historyCtx.lastShownProducts.length > 0)
      ? historyCtx.lastShownProducts.slice(0, 6).map((p, i) =>
          `${i + 1}. ${p.name}${p.gender ? ` (${p.gender})` : ""}${p.price != null ? ` - €${p.price.toFixed(2)}` : ""}`
        )
      : [];

    const effectiveQueryForLLM = isFollowUp && !categorySwitched
      ? `Soggetto corrente: "${effectiveSubjectQuery}"\nNuovo messaggio utente (follow-up): "${normalizedQ}"`
      : normalizedQ;

    // =========================================================================
    // STAGE 1: QUERY UNDERSTANDING & MULTI-QUERY EXPANSION PLANNER
    // =========================================================================
    const plannerSystemPrompt =
      "Sei l'Architetto Query & Intent del motore di ricerca sportivo AI FitMatch (prezzi e taglie live su 25+ negozi italiani).\n" +
      "Analizza la richiesta utente e la cronologia chat, riscrivi l'intento reale e pianifica 2-4 sotto-ricerche ad alto recall nel catalogo.\n" +
      "REGOLE TASSATIVE:\n" +
      "1. 'intent_action':\n" +
      "   - 'new_search': nuova ricerca prodotto/categoria.\n" +
      "   - 'refine_filters': l'utente aggiunge/modifica/rimuove SOLO vincoli o preferenze (taglia es. 'Indosso taglia 42,5' / 'Porto il 43', budget, genere, colore, negozio, spedizione, esclusioni) mantenendo esattamente il soggetto/categoria/modelli precedenti.\n" +
      "   - 'expand_or_compare': confronta modelli o chiede alternative/simili.\n" +
      "   - 'pure_question': domanda puramente tecnica sui modelli già mostrati SENZA cambiare filtri/catalogo (es. 'Come calzano?', 'Qual è più morbida per chi appoggia di tallone?').\n" +
      "2. 'query_type': exact_model | category_brand | advisory | descriptive_need | alternative_to_model | comparison | followup_filter | pure_question | category_browse.\n" +
      "3. 'use_case': road_racing | tempo_speed | max_cushion | stability | daily_trainer | walking_comfort | trail_technical | trail_waterproof | gym_hyrox | padel_control | padel_power | football_turf | football_fg | running_watch | outdoor_multisport | trail_watch_maps | compression_socks | cycling_bottle | ski_thermal | winter_thermal | null.\n" +
      "4. 'product_type': leggings_tights, shorts, pants, long_sleeve_top, short_sleeve_top, singlet_top, top, jacket, sports_bra, socks, headwear, heart_rate_monitor, bike_computer, gps_watch, headphones, eyewear, hydration, bags, recovery, slides, swim, padel_racket, padel_shoes, tennis_racket, football_boots, basketball_shoes, tennis_shoes, volleyball_shoes, trail_shoes, shoes, winter_sports, nutrition, smart_trainer, o null.\n" +
      "5. 'standalone_query': riscrittura completa autonoma della richiesta effettiva in italiano (es. dopo Turno 1 'Scarpe da corsa da gara per mezza maratona' + Turno 2 'Indosso taglia 42,5' -> 'Scarpe da corsa da gara per mezza maratona taglia 42.5').\n" +
      "6. 'semantic_query': frase densa bilingue (IT + EN tecnico, max 12 parole) per retrieval vettoriale pgvector.\n" +
      "7. COERENZA ASSOLUTA PER USE_CASE, BISOGNI DESCRITTIVI & FOLLOW-UP:\n" +
      "   - Se 'use_case' è 'road_racing' (gara, mezza maratona, maratona): nelle 'sub_queries' usa SOLO vere scarpe da gara con piastra/super-trainer (Vaporfly, Alphafly, Adios Pro, Takumi Sen, Metaspeed Sky/Edge, Superblast, Endorphin Pro, Endorphin Elite, Endorphin Speed, Wave Rebellion Pro, Deviate Nitro Elite, Cielo X1, SC Elite, Cloudboom), MAI daily trainer pesanti (Pegasus, Ghost, Clifton, Cumulus, Nimbus, Wave Skyrise) e MAI scarpe da palestra/CrossFit (Dropset, Metcon, Nano)!\n" +
      "   - Se 'use_case' è 'stability' (pronatore, iperpronazione, sostegno, runner pesante 85kg+): usa SOLO scarpe stabili/support (Asics Gel-Kayano, Brooks Adrenaline GTS, Brooks Glycerin GTS, Saucony Tempus, Hoka Arahi, Hoka Gaviota, Mizuno Wave Inspire, New Balance 860), MAI neutre pure come Nimbus/Bondi/Clifton!\n" +
      "   - Se 'use_case' è 'gym_hyrox' (palestra, squat, pesi, sollevamento, CrossFit, Hyrox): usa SOLO scarpe training/palestra (Nike Metcon, Reebok Nano, Adidas Dropset, Under Armour Tribase, Puma Fuse), MAI scarpe da running su strada!\n" +
      "   - Se 'use_case' è 'walking_comfort' (camminare tutto il giorno, comodità, lunghe passeggiate): usa scarpe max cushion/comfort (Hoka Bondi, Hoka Clifton, Brooks Ghost, Asics Gel-Nimbus, New Balance 1080, On Cloudtilt, On Cloudmonster).\n" +
      "   - Se la query riguarda cuffie / auricolari a conduzione ossea per corsa/sport: imposta 'product_type': 'headphones' e cerca (Shokz OpenRun, Shokz OpenRun Pro, Shokz OpenFit, Suunto Wing), MAI scarpe!\n" +
      "   - Se 'use_case' è 'trail_watch_maps' (mappe offline, autonomia/batteria lunga trail/ultra): cerca smartwatch cartografici/endurance (Garmin Fenix, Garmin Epix, Garmin Enduro, Garmin Forerunner 965, Coros Vertix, Coros Apex, Suunto Vertical, Suunto Race, Polar Grit X), MAI entry-level Forerunner 55/165!\n" +
      "   - Se 'use_case' è 'compression_socks' (calze a compressione corsa/recupero): cerca (CEP, Compressport, BV Sport, Mico, X-Socks calze compressione), MAI calzettoni da calcio (Strike)!\n" +
      "   - Se 'use_case' è 'cycling_bottle' (borraccia termica ciclismo/bici): cerca borracce bici (CamelBak Podium, Elite Fly, Elite Ice Fly, Tacx Shiva), MAI soft flask da trail!\n" +
      "   - Se 'use_case' è 'ski_thermal' (abbigliamento/intimo termico sci): cerca base layer maglia/pantalone termico (Odlo, X-Bionic, Uyn, Craft, Mico, Helly Hansen maglia termica), MAI calze!\n" +
      "   - Se 'query_type' è 'alternative_to_model' (es. 'tipo Hoka Bondi ma meno care', 'alternative a X', 'simili a X'): genera 3-4 modelli concorrenti equivalenti/più economici di ALTRI brand o linee, lasciando 'brand': null e 'model_tokens': []!\n" +
      "   - 'model_tokens': SOLO veri nomi modello/SKU esplicitamente richiesti dall'utente (MAI parole generiche come 'scarpe', 'corsa', 'squat', 'mappe', 'compressione', 'termico', 'borraccia').\n" +
      "   - Se è un follow-up (es. 'Indosso taglia 42,5', 'Da corsa', 'Uomo', 'Sotto 150 euro', 'Marca Garmin con prezzo minore?'), MANTIENI sempre categoria, use_case e soggetto precedenti salvo cambio esplicito.\n" +
      "   - MAI inventare filtri (gender, max_price, min_price, sizes, color) non presenti nel messaggio utente.\n" +
      "   - 'Adidas Adizero scarpe' senza cue palestra -> Adizero da corsa (Adios Pro, Boston, Evo SL, Takumi Sen, SL), MAI Dropset!\n" +
      "   - Per 'comparison' crea una sub_query 'primary' SEPARATA per ciascun modello confrontato.\n" +
      "   - MAI mettere un brand da solo nei terms!\n" +
      "8. Se query_type=='pure_question', compila SEMPRE 'direct_answer' (2-4 frasi tecniche autorevoli sui modelli reali mostrati).\n" +
      "Rispondi SOLO con JSON valido:\n" +
      '{"intent_action":"...","query_type":"...","standalone_query":"...","subject_query":"...","use_case":null,"semantic_query":"...","brand":null,"product_type":null,"gender":null,"max_price":null,"min_price":null,"size":null,"sizes":[],"color":null,"model_tokens":[],"features":[],"sub_queries":[{"label":"...","terms":["..."],"role":"primary"}],"direct_answer":null}';

    const priorStateSummaryForLlm = isFollowUp && !categorySwitched
      ? {
          subject_query: prior.subjectQuery,
          brand: prior.brand,
          sub_brand: prior.subBrand?.[1] ?? null,
          product_type: prior.productType,
          use_case: prior.useCase,
          entity_tokens: prior.entityTokens,
          gender: prior.gender,
          size: prior.size,
          sizes: prior.sizes,
          max_price: prior.maxPrice,
          min_price: prior.minPrice,
          color: prior.color?.label ?? null,
          store: prior.store?.label ?? null,
          free_shipping: prior.freeShipping,
          on_sale: prior.onSale,
          min_discount: prior.minDiscount,
          features: prior.features,
        }
      : null;

    const plannerUserPromptParts: string[] = [];
    if (priorHistoryLines.length > 0) {
      plannerUserPromptParts.push(`Cronologia chat:\n${priorHistoryLines.join("\n")}`);
    }
    if (priorStateSummaryForLlm) {
      plannerUserPromptParts.push(`Stato filtri attivo prima di questo turno: ${JSON.stringify(priorStateSummaryForLlm)}`);
    }
    if (lastShownLines.length > 0) {
      plannerUserPromptParts.push(`Prodotti mostrati nell'ultimo turno:\n${lastShownLines.join("\n")}`);
    }
    plannerUserPromptParts.push(effectiveQueryForLLM);

    const shouldResolveModel = !loadMore &&
      !pureQuestion &&
      !proceedModels.shouldSearchRecommended &&
      needsDescriptiveModelResolution({
        normalizedQuery: normalizedQ,
        currentBrand,
        detProductType,
        currentEntities,
        isFollowUp,
        hasExplicitFilterMutation,
        pureQuestion,
        broadeningFollowUp,
      });

    const fastPath = evaluateDeterministicFastPath({
      normalizedQuery: normalizedQ,
      mode: autoRoute === "classic" ? "classic" : mode,
      isFollowUp,
      categorySwitched,
      pureQuestion,
      broadeningFollowUp,
      currentBrand,
      allQueryBrandsCount: allQueryBrands.length,
      currentEntities,
      currentExplicitPType,
      detProductType,
      hasExplicitFilterMutation,
      hasPriorSubject: Boolean(prior.subjectQuery || prior.brand || prior.productType || prior.entityTokens.length > 0),
      needsModelResolution: shouldResolveModel,
    });

    let modelResolution: ModelResolutionResult | null = null;
    if (shouldResolveModel) {
      emitStep?.({
        id: "model_resolve",
        status: "running",
        title: "Identifico il modello esatto",
        detail: "Cerco sul web a quale prodotto corrisponde la descrizione",
        elapsed_ms: Date.now() - startedAt,
      });

      modelResolution = await resolveDescriptiveModels(supabase, {
        normalizedQuery: normalizedQ,
        brand: currentBrand ?? (effectiveSubBrand ? effectiveSubBrand[0] : null),
        productType: detProductType,
        subBrand: effectiveSubBrand ? effectiveSubBrand[1] : null,
        gender: local.gender,
      });

      const resolvedOk = Boolean(modelResolution && modelResolution.confidence !== "low" && modelResolution.models.length > 0);
      emitStep?.({
        id: "model_resolve",
        status: "done",
        title: resolvedOk ? "Modello identificato" : "Analisi descrittiva completata",
        detail: resolvedOk
          ? modelResolution!.models.map((m) => m.model_name).join(" · ")
          : "Procedo con la ricerca nel catalogo",
        elapsed_ms: Date.now() - startedAt,
      });
    }

    const hasResolvedModels = Boolean(
      modelResolution &&
      modelResolution.confidence !== "low" &&
      modelResolution.models.length > 0,
    );
    const resolvedModelNames = hasResolvedModels ? modelResolution!.models.map((m) => m.model_name) : [];

    const refModelAlt = detectReferenceModelAlternative(normalizedQ);
    const isRefModelAlternative = refModelAlt.isAlternative;
    const skipStage1ForResolved = hasResolvedModels && modelResolution!.confidence === "high";
    const llmPlan = (loadMore || (fastPath.skipStage1 && !isRefModelAlternative) || proceedModels.shouldSearchRecommended || skipStage1ForResolved)
      ? null
      : await callOpenRouterJSON({
          systemPrompt: plannerSystemPrompt,
          userPrompt: plannerUserPromptParts.join("\n\n"),
          models: plannerModels,
          temperature: 0.1,
          maxTokens: 550,
          title: "FitMatch Query Planner",
          timeoutMs: 4_000,
          disableReasoning: true,
        });

    // Deterministic reconciliation over LLM plan (user query ALWAYS wins over stale UI params & LLM hallucinations!)
    const guardedLlm = guardLlmPlanFilters(normalizedQ, llmPlan);
    const { llmPType, llmMaxPrice, llmMinPrice, llmSize, llmGender, llmColor, llmBrandCandidate } = guardedLlm;

    let productType: ProductType | null = (!currentExplicitPType && (!isFollowUp || categorySwitched))
      ? (llmPType ?? detProductType)
      : (detProductType ?? llmPType);
    const VALID_USE_CASES = new Set<string>([
      "road_racing", "tempo_speed", "max_cushion", "stability", "daily_trainer", "walking_comfort",
      "trail_technical", "trail_waterproof", "gym_hyrox", "padel_control", "padel_power",
      "football_turf", "football_fg", "running_watch", "outdoor_multisport", "trail_watch_maps",
      "compression_socks", "cycling_bottle", "ski_thermal", "winter_thermal",
    ]);
    const rawLlmUseCase = typeof llmPlan?.use_case === "string" ? llmPlan.use_case.trim().toLowerCase() : null;
    const llmUseCase = rawLlmUseCase && VALID_USE_CASES.has(rawLlmUseCase) ? (rawLlmUseCase as UseCase) : null;
    const useCase: UseCase | null = detUseCase ?? detectUseCase(normalizedQ, productType) ?? llmUseCase ?? (!categorySwitched && isFollowUp ? prior.useCase : null);
    const semanticQueryFromLlm = (typeof llmPlan?.semantic_query === "string" && llmPlan.semantic_query.trim().length >= 4)
      ? llmPlan.semantic_query.trim()
      : null;
    const effectiveSemanticQuery = semanticQueryFromLlm ??
      (!categorySwitched && isFollowUp && prior.semanticQuery ? prior.semanticQuery : null);

    // Price resolution (strictly respecting resets, ranges, and typed-query priority over stale UI params)
    const explicitMaxPrice = coercePositiveNumber(maxPriceParam);

    let maxPrice: number | null = local.resetPrice
      ? null
      : (local.max_price ??
        (!categorySwitched ? explicitMaxPrice : null) ??
        (local.min_price == null ? llmMaxPrice : null) ??
        (!categorySwitched && isFollowUp ? prior.maxPrice : null));

    let minPrice: number | null = local.resetPrice
      ? null
      : (local.min_price ??
        (local.max_price == null ? llmMinPrice : null) ??
        (!categorySwitched && isFollowUp ? prior.minPrice : null));

    // Resolve incompatible inherited bounds (e.g. prior was "< 100" and user now says "sopra i 150 euro")
    if (minPrice != null && maxPrice != null && minPrice > maxPrice) {
      if (local.min_price != null && local.max_price == null) maxPrice = null;
      else if (local.max_price != null && local.min_price == null) minPrice = null;
      else {
        const lo = Math.min(minPrice, maxPrice);
        const hi = Math.max(minPrice, maxPrice);
        minPrice = lo;
        maxPrice = hi;
      }
    }

    // Size resolution (supports single & multi-size ranges like "42,5/43"; typed size or reset overrides stale UI params!)
    const cleanSizeParam = sizeParam && sizeParam.trim() ? sizeParam.trim() : null;
    const llmSizesArr = Array.isArray(llmPlan?.sizes)
      ? llmPlan.sizes
          .map((x: unknown) => String(x ?? "").trim().replace(",", "."))
          .filter((s: string) => VALID_PARSED_SIZE_RE.test(s))
      : [];
    const sizes: string[] = local.resetSize
      ? []
      : local.sizes.length > 0
      ? local.sizes
      : local.size
      ? [local.size]
      : (local.asksMySize && effectivePreferredSize)
      ? [effectivePreferredSize]
      : (!categorySwitched && cleanSizeParam)
      ? [cleanSizeParam]
      : llmSizesArr.length > 0 && /\d|(?:xs|xl)/i.test(normalizedQ)
      ? llmSizesArr
      : llmSize
      ? [llmSize]
      : (!categorySwitched && isFollowUp && prior.sizes.length > 0)
      ? prior.sizes
      : (!categorySwitched && isFollowUp && prior.size)
      ? [prior.size]
      : [];
    const size: string | null = sizes.length > 0 ? sizes.join("/") : null;

    // Gender resolution (guarded against Stage-1 LLM hallucinations when query has no gender cue!)
    const gender: string | null = local.resetGender
      ? null
      : (local.gender ??
        llmGender ??
        (!categorySwitched && isFollowUp ? prior.gender : null));

    // Color resolution (guarded against Stage-1 LLM hallucinations)
    const colorConstraint: ColorConstraint | null = local.resetColor
      ? null
      : (local.color ??
        llmColor ??
        (!categorySwitched && isFollowUp ? prior.color : null));

    // Store resolution (supports both store id and display name in query OR URL param, plus dynamic DB stores)
    const paramStore = storeParam && storeParam.trim()
      ? (resolveStoreById(storeParam, extraStores) ?? extractStoreFilter(storeParam, extraStores) ?? { id: storeParam.trim().toLowerCase(), label: storeParam.trim() })
      : null;
    const resolvedStore = local.resetStore
      ? null
      : (local.store ??
        (!categorySwitched ? paramStore : null) ??
        (!categorySwitched && isFollowUp ? prior.store : null));
    const effectiveStore = resolvedStore?.id ?? null;

    // Exclusions & sorting resolution (strictly respecting resets and positive overrides)
    const excludedBrands: string[] = [];
    if (!local.resetExclusions && !local.resetAllFilters) {
      if (isFollowUp && !categorySwitched) {
        for (const eb of prior.excludedBrands) {
          if (!excludedBrands.some((x) => x.toLowerCase() === eb.toLowerCase())) excludedBrands.push(eb);
        }
      }
      for (const eb of local.excluded_brands) {
        if (!excludedBrands.some((x) => x.toLowerCase() === eb.toLowerCase())) excludedBrands.push(eb);
      }
      for (const eb of implicitExcludedBrands) {
        if (!excludedBrands.some((x) => x.toLowerCase() === eb.toLowerCase())) excludedBrands.push(eb);
      }
      // If user explicitly requests a brand now, remove it from excludedBrands
      if (currentBrand) {
        const idx = excludedBrands.findIndex((x) => x.toLowerCase() === currentBrand.toLowerCase());
        if (idx >= 0) excludedBrands.splice(idx, 1);
      }
    }
    const excludedBrandsLow = new Set(excludedBrands.map((b) => b.toLowerCase()));

    const excludedStores: Array<{ id: string; label: string }> = [];
    if (!local.resetExclusions && !local.resetAllFilters) {
      if (isFollowUp && !categorySwitched) {
        for (const es of prior.excludedStores) {
          if (!excludedStores.some((x) => x.id === es.id)) excludedStores.push(es);
        }
      }
      for (const es of local.excluded_stores) {
        if (!excludedStores.some((x) => x.id === es.id)) excludedStores.push(es);
      }
      if (resolvedStore) {
        const idx = excludedStores.findIndex((x) => x.id === resolvedStore.id);
        if (idx >= 0) excludedStores.splice(idx, 1);
      }
    }
    const excludedStoreIds = excludedStores.map((s) => s.id);

    const excludedFeatures: string[] = [];
    if (!local.resetExclusions && !local.resetAllFilters) {
      if (isFollowUp && !categorySwitched) {
        for (const ef of prior.excludedFeatures) {
          if (!excludedFeatures.includes(ef)) excludedFeatures.push(ef);
        }
      }
      for (const ef of local.excluded_features) {
        if (!excludedFeatures.includes(ef)) excludedFeatures.push(ef);
      }
    }

    const sortBy: SortByMode | null = (local.resetSort || local.resetAllFilters)
      ? null
      : (local.sort_by ?? (!categorySwitched && isFollowUp ? prior.sortBy : null));

    // Shipping, discount & feature filters
    const freeShipping = (local.resetAllFilters || local.resetFreeShipping)
      ? false
      : (local.free_shipping || (!categorySwitched && isFollowUp && prior.freeShipping));
    const minDiscount: number | null = (local.resetAllFilters || local.resetOnSale)
      ? null
      : (local.min_discount ?? (!categorySwitched && isFollowUp ? prior.minDiscount : null));
    const onSale = (local.resetAllFilters || local.resetOnSale)
      ? false
      : (local.on_sale || (minDiscount != null && minDiscount > 0) || (!categorySwitched && isFollowUp && prior.onSale));

    const activeFeatures: string[] = [];
    const addFeature = (f: string) => {
      const clean = f.trim().toLowerCase();
      if (!clean) return;
      if (excludedFeatures.includes("no_carbon") && /\b(carbon|piastra)\b/.test(clean) && !/\bsenza\b/.test(clean)) return;
      if (excludedFeatures.includes("no_waterproof") && /\b(waterproof|gtx|gore|impermeabil)\b/.test(clean) && !/\b(non|senza)\b/.test(clean)) return;
      if (!activeFeatures.includes(clean)) activeFeatures.push(clean);
    };
    if (isFollowUp && !categorySwitched && !local.resetAllFilters) {
      for (const f of prior.features) addFeature(f);
    }
    for (const f of local.features) addFeature(f);
    if (Array.isArray(llmPlan?.features)) {
      for (const f of llmPlan.features) addFeature(String(f ?? ""));
    }

    const queryType = String(llmPlan?.query_type ?? "").toLowerCase();
    const isProceedMultiModel = proceedModels.shouldSearchRecommended && proceedModels.selectedModels.length > 0;
    if (isProceedMultiModel) {
      effectiveSubjectQuery = proceedModels.selectedModels.join(", ");
    }
    const isComparison = (isProceedMultiModel && proceedModels.selectedModels.length >= 2) ||
      queryType === "comparison" ||
      allQueryBrands.length >= 2 ||
      /\b(confronta|confronto|\bvs\b|versus|differenz[ae])\b/i.test(normalizedQ);

    const llmBrand = llmBrandCandidate && !excludedBrandsLow.has(llmBrandCandidate.toLowerCase())
      ? llmBrandCandidate
      : null;

    const proceedUniqueBrands = isProceedMultiModel
      ? Array.from(new Set(proceedModels.selectedModels.map((m) => extractBrand(m, null)).filter((b): b is string => Boolean(b))))
      : [];
    const inheritedPrevBrand = (isFollowUp && !categorySwitched && prevBrand && !excludedBrandsLow.has(prevBrand.toLowerCase()))
      ? prevBrand
      : null;
    const brand = (isRefModelAlternative || queryType === "alternative_to_model")
      ? null
      : isProceedMultiModel
      ? (proceedModels.selectedModels.length === 1 && proceedUniqueBrands.length === 1 ? proceedUniqueBrands[0] : null)
      : (isComparison && allQueryBrands.length >= 2)
      ? null
      : local.resetBrand
      ? (currentBrand ?? (currentSubBrand ? currentSubBrand[0] : null))
      : (currentBrand ??
        (effectiveSubBrand && !excludedBrandsLow.has(effectiveSubBrand[0].toLowerCase()) ? effectiveSubBrand[0] : null) ??
        inheritedPrevBrand ??
        (llmBrand && normalizedQ.toLowerCase().includes(llmBrand.toLowerCase()) ? llmBrand : null));

    let category = (categoryParam && categoryParam.trim() && categoryParam !== "all" && categoryParam !== "tutti")
      ? categoryParam.trim()
      : mapProductTypeToCategory(productType);

    const entityTokens: string[] = isProceedMultiModel
      ? (proceedModels.selectedModels.length === 1
          ? extractSpecificEntityTokens(proceedModels.selectedModels[0], brand)
          : [])
      : [...(currentEntities.length > 0 ? currentEntities : prevEntities)];
    if (!isProceedMultiModel && entityTokens.length === 0 && !broadeningFollowUp && !local.resetBrand && !isPureResetTurn && Array.isArray(llmPlan?.model_tokens)) {
      const qLow = normalizedQ.toLowerCase();
      for (const tok of sanitizeEntityTokens(llmPlan.model_tokens.map(String), brand)) {
        if (tok.length >= 2 && !/^\d+$/.test(tok) && !excludedBrandsLow.has(tok) && qLow.includes(tok) && !entityTokens.includes(tok)) {
          entityTokens.push(tok);
        }
      }
    }

    const isPureQA = pureQuestion || (
      queryType === "pure_question" && isFollowUp && currentEntities.length === 0 && !hasExplicitFilterMutation && !isProceedMultiModel
    );
    const llmReturnedNoModelTokens = Boolean(
      llmPlan && (!Array.isArray(llmPlan.model_tokens) || llmPlan.model_tokens.length === 0),
    );
    const isAdvisoryQueryType =
      queryType === "advisory" ||
      queryType === "descriptive_need" ||
      queryType === "alternative_to_model" ||
      isRefModelAlternative;
    const isAdvisory = !isPureQA && !isComparison && (
      isAdvisoryQueryType ||
      (currentEntities.length === 0 && /\b(miglior[ie]|consiglia|consigliami|\d+\s*kg|ginocchi|schiena|fascite|principiant|pronat)\b/i.test(normalizedQ))
    );
    const isBrowseWithNoModels = Boolean(
      llmReturnedNoModelTokens &&
      ["advisory", "descriptive_need", "alternative_to_model", "category_browse"].includes(queryType),
    );
    const isExactModel = hasResolvedModels
      ? modelResolution!.confidence === "high"
      : (entityTokens.length > 0 &&
        !broadeningFollowUp &&
        !isComparison &&
        !isAdvisory &&
        !isBrowseWithNoModels &&
        !isPureQA &&
        !(useCase && !brand && !entityTokens.some((t) => /^\d+$/.test(t))));
    const effectiveEntityTokens = hasResolvedModels
      ? []
      : (isAdvisory || isBrowseWithNoModels || isPureQA || (isProceedMultiModel && proceedModels.selectedModels.length > 1))
      ? []
      : entityTokens;
    const userSpecifiedDigits = effectiveEntityTokens.some((t) => /^\d+$/.test(t));

    // Build validated multi-query plan
    const plannedSubQueries: SubQuerySpec[] = [];
    const seenTermSigs = new Set<string>();

    const pushSubQuery = (sq: SubQuerySpec, prepend = false) => {
      const cleanTerms = sq.terms.map((t) => t.trim()).filter((t) => t.length >= 2);
      if (cleanTerms.length === 0 && sq.terms.length > 0) return;
      const sig = cleanTerms.map((t) => t.toLowerCase()).sort().join("|") + "|" + sq.role + "|" + (sq.brand ?? "");
      if (seenTermSigs.has(sig)) return;
      seenTermSigs.add(sig);
      const item = { ...sq, terms: cleanTerms.slice(0, 5) };
      if (prepend) plannedSubQueries.unshift(item);
      else plannedSubQueries.push(item);
    };

    if (isProceedMultiModel) {
      for (const modelName of proceedModels.selectedModels.slice(0, 4)) {
        const mBrand = extractBrand(modelName, null);
        const mEntities = extractSpecificEntityTokens(modelName, mBrand);
        const mTerms = buildCatalogSearchTerms({
          rawQuery: modelName,
          keywords: [modelName],
          brand: mBrand,
          productType,
          useCase,
          entityTokens: mEntities,
          isComparison: true,
        });
        pushSubQuery({
          label: modelName,
          terms: mTerms.length > 0 ? mTerms : [modelName],
          role: "primary",
          brand: mBrand,
          productType,
          entityTokens: mEntities,
          allowSemantic: false,
          limit: 24,
        });
      }
    }

    if (hasResolvedModels && modelResolution) {
      const nonCoreSubTokens = new Set([
        "acg", "adizero", "terrex", "nitro", "pro", "lite", "air", "zoom", "max", "next", "nxt", "og", "se", "solar", "edition", "trail", "running",
      ]);
      for (const cand of modelResolution.models.slice(0, 3)) {
        const mBrand = cand.brand ?? brand;
        const mPType = productType ?? cand.product_type ?? null;
        const coreDistinctive = cand.core_tokens.filter(
          (t) => t.length >= 4 && !nonCoreSubTokens.has(t) && !/^[a-z]{1,2}\d{3,}(?:-\d+)?$/i.test(t),
        );
        const mEntities = coreDistinctive.length > 0
          ? coreDistinctive.slice(0, 2)
          : cand.core_tokens.filter((t) => t.length >= 2).slice(0, 2);
        const rawCandidates = [cand.model_name, ...cand.search_terms]
          .map((t) => t.trim())
          .filter((t) => t.length >= 3);
        const dedupTerms: string[] = [];
        for (const rt of rawCandidates) {
          if (!dedupTerms.some((x) => x.toLowerCase() === rt.toLowerCase())) {
            dedupTerms.push(rt);
          }
          if (dedupTerms.length >= 4) break;
        }
        const mTerms = buildCatalogSearchTerms({
          rawQuery: cand.model_name,
          keywords: dedupTerms.length > 0 ? dedupTerms : [cand.model_name],
          brand: mBrand,
          productType: mPType,
          useCase,
          entityTokens: mEntities,
          isComparison: true,
        });
        pushSubQuery({
          label: cand.model_name,
          terms: mTerms.length > 0 ? mTerms : dedupTerms,
          role: "primary",
          brand: mBrand,
          productType: mPType,
          entityTokens: mEntities,
          allowSemantic: false,
          limit: 28,
        });
      }
    }

    // Parse LLM sub-queries safely
    const rawSubQueries = Array.isArray(llmPlan?.sub_queries) ? llmPlan.sub_queries : [];
    const rawPrimaryTermsFromLlm: string[] = [];
    for (const item of rawSubQueries) {
      if (!item || typeof item !== "object") continue;
      const obj = item as Record<string, unknown>;
      const label = String(obj.label ?? "").trim();
      const roleRaw = String(obj.role ?? "primary").toLowerCase();
      const role: "primary" | "variant" | "complementary" =
        roleRaw === "variant" ? "variant" : roleRaw === "complementary" ? "complementary" : "primary";
      const termsRaw = Array.isArray(obj.terms) ? obj.terms.map((t) => String(t ?? "").trim()).filter(Boolean) : [];
      if (termsRaw.length === 0) continue;

      if (role === "primary") {
        rawPrimaryTermsFromLlm.push(...termsRaw);
      }

      // Resolve per-subquery brand for cross-brand comparisons (e.g. "Asics Nimbus 26 vs Hoka Bondi 8")
      const sqBrandsFound = extractAllBrands(termsRaw.join(" "));
      const sqBrand = isComparison
        ? (sqBrandsFound.length === 1 ? sqBrandsFound[0] : null)
        : brand;

      // Compute shared entity tokens safely — NEVER let LLM-invented version digits (like "39"/"40")
      // restrict a query when the user did NOT ask for a specific version!
      let sqEntities: string[];
      if (role === "primary" && !isComparison && !isAdvisory) {
        sqEntities = effectiveEntityTokens;
      } else {
        const perTermEnts = termsRaw.map((t) => new Set(extractSpecificEntityTokens(t, sqBrand)));
        const shared = perTermEnts.length > 0
          ? Array.from(perTermEnts[0]).filter((tok) =>
              perTermEnts.every((s) => s.has(tok)) && (userSpecifiedDigits || !/^\d+$/.test(tok))
            )
          : [];
        sqEntities = shared.slice(0, 2);
      }

      const cleanedTerms = buildCatalogSearchTerms({
        rawQuery: (role === "primary" && !isComparison && !isAdvisory) ? effectiveSubjectQuery : termsRaw[0],
        keywords: termsRaw,
        brand: sqBrand,
        productType,
        useCase,
        entityTokens: (role === "primary" && !isComparison && !isAdvisory) ? effectiveEntityTokens : [],
        isComparison: isComparison || isAdvisory || role !== "primary",
      });

      // Road-running protection: if user asked for road shoes (productType === "shoes" and NO "trail" cue in query),
      // drop LLM-hallucinated trail-only sub-queries (e.g. "New Balance trail" on "New Balance da corsa"!)
      if (productType === "shoes" && !/\b(trail|sterrato|montagna|sentier[oi]|fango)\b/i.test(normalizedQ)) {
        const allTrail = termsRaw.every((t) => /\b(trail|hierro|tektrel|garo[eé]|speedgoat|speedcross|trabuco|cascadia)\b/i.test(t));
        if (allTrail) continue;
      }

      // Broadening follow-up protection: if user asked "Altri" / "Alternative" after a single narrow model (e.g. "New balance 1906"),
      // drop Stage-1 LLM sub-queries that are still locked exclusively to the prior narrow model tokens!
      if (broadeningFollowUp && prior.entityTokens.length > 0 && currentEntities.length === 0) {
        const allLockedToPriorEntity = cleanedTerms.every((t) =>
          prior.entityTokens.some((et) => new RegExp(`\\b${et.replace(/[.*+?^${}()|[\]\\]/g, "\\$&")}\\b`, "i").test(t))
        );
        if (allLockedToPriorEntity) continue;
      }

      if (cleanedTerms.length > 0) {
        pushSubQuery({
          label: label || cleanedTerms[0],
          terms: cleanedTerms,
          role,
          brand: sqBrand,
          productType,
          entityTokens: sqEntities,
          allowSemantic: role === "primary" && !isExactModel && !isComparison,
          limit: role === "primary" ? 28 : 18,
        });
      }
    }

    // Filter-only fast-path continuity: reuse prior Stage-1 sub-queries directly when Stage-1 was skipped
    // (e.g. "Scarpe da corsa da gara per mezza maratona" -> "Indosso taglia 42,5" -> "Sotto 170 euro")
    if (
      !isPureQA &&
      !categorySwitched &&
      !broadeningFollowUp &&
      !brandSwitched &&
      plannedSubQueries.length === 0 &&
      prior.lastSubQueries.length > 0 &&
      currentEntities.length === 0
    ) {
      for (const savedSq of prior.lastSubQueries) {
        const cleanTerms = buildCatalogSearchTerms({
          rawQuery: effectiveSubjectQuery,
          keywords: savedSq.terms,
          brand,
          productType,
          useCase,
          entityTokens: effectiveEntityTokens,
          isComparison,
        });
        if (cleanTerms.length > 0) {
          pushSubQuery({
            label: savedSq.label || cleanTerms[0],
            terms: cleanTerms,
            role: savedSq.role,
            brand,
            productType,
            entityTokens: effectiveEntityTokens,
            allowSemantic: savedSq.role === "primary" && !isExactModel && !isComparison,
            limit: savedSq.role === "primary" ? 30 : 20,
          });
        }
      }
    }

    // Build clean primary fallback / anchor terms using effectiveSubjectQuery (NEVER raw ">>" chains or filter text!)
    const prevKeywords = (shouldInheritPrevEntities || isPureQA) ? prior.lastKeywords : [];
    const qaEntities = currentEntities.length > 0 ? currentEntities : prevEntities;
    const qaRawForSearch = isPureQA
      ? (currentEntities.length > 0 || currentBrand ? normalizedQ : effectiveSubjectQuery)
      : effectiveSubjectQuery;

    // For exact model queries (e.g. "Nike Pegasus sotto 120€", "Nike long sleeve acg"),
    // ALWAYS anchor with the unversioned model/line name first so LLM version hallucinations cannot hide active discounted generations!
    const unversionedAnchor = (effectiveEntityTokens.length > 0 && !isComparison && !isAdvisory && !isPureQA)
      ? [brand, ...effectiveEntityTokens].filter(Boolean).join(" ").trim()
      : null;

    const primaryFallbackTerms = buildCatalogSearchTerms({
      rawQuery: qaRawForSearch,
      keywords: isPureQA
        ? (currentEntities.length > 0 ? rawPrimaryTermsFromLlm : prevKeywords)
        : [
            ...(unversionedAnchor ? [unversionedAnchor] : []),
            ...(rawPrimaryTermsFromLlm.length > 0 ? rawPrimaryTermsFromLlm : prevKeywords),
          ],
      brand,
      productType,
      useCase,
      entityTokens: isPureQA ? qaEntities : effectiveEntityTokens,
      isComparison,
      hasStoreFilter: Boolean(effectiveStore),
    });

    if (isPureQA) {
      if (!currentBrand && currentEntities.length === 0 && historyCtx.lastShownProducts.length > 0) {
        plannedSubQueries.length = 0;
        const shownTerms = Array.from(new Set(
          historyCtx.lastShownProducts
            .slice(0, 4)
            .map((p) => p.name.replace(/\s*\((Uomo|Donna|Unisex|Junior)\)\s*$/i, "").trim())
            .filter((n) => n.length >= 4),
        ));
        if (shownTerms.length > 0) {
          plannedSubQueries.push({
            label: shownTerms[0],
            terms: shownTerms,
            role: "primary",
            brand,
            productType,
            entityTokens: [],
            allowSemantic: false,
            limit: 12,
          });
        }
      } else if (prior.lastSubQueries.length > 0 && currentEntities.length === 0 && !currentBrand) {
        plannedSubQueries.length = 0;
        for (const savedSq of prior.lastSubQueries) {
          const cleanTerms = buildCatalogSearchTerms({
            rawQuery: effectiveSubjectQuery,
            keywords: savedSq.terms,
            brand,
            productType,
            useCase,
            entityTokens: qaEntities,
            isComparison: false,
          });
          if (cleanTerms.length > 0) {
            plannedSubQueries.push({
              label: savedSq.label || cleanTerms[0],
              terms: cleanTerms,
              role: savedSq.role,
              brand,
              productType,
              entityTokens: qaEntities,
              allowSemantic: false,
              limit: 8,
            });
          }
        }
      } else {
        plannedSubQueries.length = 0;
        if (primaryFallbackTerms.length > 0 || brand || productType) {
          plannedSubQueries.push({
            label: primaryFallbackTerms[0] ?? effectiveSubjectQuery,
            terms: primaryFallbackTerms.slice(0, 4),
            role: "primary",
            brand,
            productType,
            entityTokens: qaEntities,
            allowSemantic: primaryFallbackTerms.length === 0 && !brand,
            limit: 8,
          });
        }
      }
    } else {
      // Guarantee an unversioned primary anchor when the user asked for a specific model/line (e.g. "Nike Pegasus", "Nike ACG")
      if (unversionedAnchor && primaryFallbackTerms.length > 0) {
        const hasCleanUnversionedPrimary = plannedSubQueries.some((sq) =>
          sq.role === "primary" &&
          sq.terms.some((t) => {
            const tl = t.toLowerCase();
            return effectiveEntityTokens.every((e) => tl.includes(e)) && (userSpecifiedDigits || !/\b\d{2}\b/.test(tl));
          })
        );
        if (!hasCleanUnversionedPrimary) {
          pushSubQuery({
            label: primaryFallbackTerms[0],
            terms: primaryFallbackTerms,
            role: "primary",
            brand,
            productType,
            entityTokens: effectiveEntityTokens,
            allowSemantic: false,
            limit: 32,
          }, true);
        }
      } else if (!plannedSubQueries.some((sq) => sq.role === "primary") && primaryFallbackTerms.length > 0) {
        pushSubQuery({
          label: primaryFallbackTerms[0],
          terms: primaryFallbackTerms,
          role: "primary",
          brand,
          productType,
          entityTokens: effectiveEntityTokens,
          allowSemantic: !isExactModel,
          limit: 28,
        }, true);
      }

      // For brand + road shoes, prepend race or road flagship anchors according to useCase!
      // Skip for lifestyle/sneaker queries ("BW Army", "Samba", "Gazelle", "Stan Smith", "MM6", etc.) so running flagships never pollute them!
      const isLifestyleSneakerQuery = /\b(?:bw\s*army|samba|gazelle|stan\s*smith|spezial|campus|forum|air\s*force|dunk|jordan|maison\s*margiela|mm6|replica|sneakers?|casual|streetwear)\b/i.test(normalizedQ) &&
        !/\b(?:running|corsa|maratona|mezza\s+maratona|trail|tempo\s+run)\b/i.test(normalizedQ);
      const hasPrependSuppression = plannedSubQueries.some((sq) => sq.role === "primary") &&
        (useCase === "max_cushion" || useCase === "stability" || useCase === "gym_hyrox");
      if (brand && productType === "shoes" && !isLifestyleSneakerQuery && effectiveEntityTokens.length === 0 && !isComparison && !hasPrependSuppression && !hasResolvedModels && !/\b(trail|sterrato|montagna|sentier[oi])\b/i.test(normalizedQ)) {
        const brandKey = brand.toLowerCase();
        const raceSeeds = (useCase === "road_racing" || useCase === "tempo_speed")
          ? BRAND_RACE_SHOE_FLAGSHIPS[brandKey]
          : null;
        const anchorTerms = raceSeeds && raceSeeds.length > 0 ? raceSeeds : primaryFallbackTerms.slice(0, 6);
        if (anchorTerms.length > 0) {
          pushSubQuery({
            label: raceSeeds ? `${brand} scarpe da gara` : `${brand} scarpe da corsa`,
            terms: anchorTerms,
            role: "primary",
            brand,
            productType: "shoes",
            entityTokens: [],
            allowSemantic: false,
            limit: 32,
          }, true);
        }
      }

      // Direct SQL-filtered catalog browse for broad/category/brand queries with filters, exclusions, sorting (or empty plan):
      // Guarantees queries like "Scarpe running sotto i 150 euro", "Scarpe running più economiche",
      // "Scarpe running non Nike", "Scarpe Nike su Cisalfa", "Scarpe running con spedizione gratuita" scan ALL matching offers!
      const hasStructuredFilter = Boolean(
        maxPrice != null || minPrice != null || size || gender || colorConstraint ||
        effectiveStore || freeShipping || onSale || (minDiscount != null && minDiscount > 0) ||
        excludedBrands.length > 0 || excludedStoreIds.length > 0 || excludedFeatures.length > 0 ||
        sortBy != null,
      );
      // Also guarantee a brandless hybrid browse + pgvector safety net for broad conceptual queries
      // (e.g. "Scarpe maratona", "Giacca traspirante") so a narrow LLM sub-query can never collapse recall to 1 brand!
      const needsConceptualHybridBrowse = effectiveEntityTokens.length === 0 &&
        !isComparison &&
        !hasResolvedModels &&
        (brand || productType) &&
        (hasStructuredFilter || hasExplicitFilterMutation || plannedSubQueries.length === 0 || loadMore || broadeningFollowUp || (productType != null && plannedSubQueries.length < 2));
      if (needsConceptualHybridBrowse) {
        const browseParts = [
          brand,
          productType === "trail_shoes" ? "scarpe trail" : productType === "shoes" ? "scarpe running" : null,
          colorConstraint ? colorConstraint.label.toLowerCase() : null,
          resolvedStore ? `su ${resolvedStore.label}` : null,
          maxPrice != null ? `sotto €${Math.round(maxPrice)}` : null,
          sortBy === "price_asc" ? "più economiche" : sortBy === "discount_desc" ? "sconti più alti" : null,
        ].filter(Boolean);
        const prioritizeBrowse = plannedSubQueries.length === 0 || sortBy != null || local.resetExclusions || local.resetAllFilters || loadMore || broadeningFollowUp ||
          Boolean(effectiveStore && !brand && effectiveEntityTokens.length === 0) ||
          Boolean(isLifestyleSneakerQuery && !brand && effectiveEntityTokens.length === 0);
        const browseSpec: SubQuerySpec = {
          label: browseParts.join(" ") || normalizedQ,
          terms: [], // Direct SQL-filtered catalog scan in search_products_catalog_v4 + parallel filtered pgvector RRF
          role: prioritizeBrowse ? "primary" : "variant",
          brand,
          productType,
          entityTokens: [],
          browseOnly: true,
          allowSemantic: !sortBy && !colorConstraint && !loadMore && !effectiveStore,
          limit: sortBy != null || loadMore ? 48 : 40,
        };
        if (effectiveStore && !brand && effectiveEntityTokens.length === 0) {
          // On brandless store-browse queries (e.g. "Sneakers su Footpatrol", "Scarpe non su Cisalfa ma su Decathlon"),
          // browse the store's actual inventory directly instead of forcing road-running flagships that may not be stocked!
          plannedSubQueries.length = 0;
          plannedSubQueries.push(browseSpec);
        } else if (prioritizeBrowse) {
          plannedSubQueries.unshift(browseSpec);
        } else {
          plannedSubQueries.push(browseSpec);
        }
      }
    }

    // Deterministic sibling expansion ONLY for recognized compound sub-brand + model lines (e.g. "adizero dropset" -> also fetch "dropset 4", "dropset 3")
    // NEVER expand variant/store modifiers like "solebox", "decon", "devon", "lux", "mid", "low"!
    const SIBLING_LINE_PREFIXES = new Set(["adizero", "gel", "wave", "fresh", "fuelcell", "zoom", "air", "cloud", "terrex", "acg"]);
    const VARIANT_MODIFIER_SKIP = new Set([
      "decon", "devon", "lux", "mid", "low", "high", "wide", "gtx", "se", "og", "pack",
      "music", "solar", "sapphire", "titanium", "lite", "light", "plus", "ultra", "pro",
      "max", "elite", "edition", "leather", "suede", "male", "female", "court", "army",
      "solebox", "footpatrol", "bstn", "irun", "mistertennis", "oliunid",
      "athletic", "animasportiva", "pennenteoutdoor", "space23", "promstore", "padelproshop",
    ]);
    if (brand && effectiveEntityTokens.length >= 2 && !isComparison && !isPureQA) {
      const nonDigitTokens = effectiveEntityTokens.filter((t) => !/^\d+$/.test(t));
      const firstLine = nonDigitTokens[0]?.toLowerCase() ?? "";
      const coreModel = nonDigitTokens[nonDigitTokens.length - 1];
      const hasNonPrimary = plannedSubQueries.some((sq) => sq.role !== "primary");
      if (
        SIBLING_LINE_PREFIXES.has(firstLine) &&
        coreModel &&
        coreModel.length >= 4 &&
        coreModel.toLowerCase() !== firstLine &&
        !VARIANT_MODIFIER_SKIP.has(coreModel.toLowerCase()) &&
        !hasNonPrimary
      ) {
        const siblingTerm = `${brand} ${coreModel}`;
        pushSubQuery({
          label: `${siblingTerm} serie completa`,
          terms: [siblingTerm, coreModel],
          role: "variant",
          brand,
          productType,
          entityTokens: [coreModel],
          allowSemantic: false,
          limit: 16,
        });
      }
    }

    // Deterministic true long-sleeve + warm midlayer coverage for long_sleeve_top queries
    // Uses inherited effectiveSubBrand & effectiveEntityTokens so follow-ups ("Da uomo", "Da corsa") NEVER drop ACG or brand line!
    // Suppressed when Web-Grounded Model Resolution already identified the exact model(s) so generic ACG tees don't flood out the target model!
    if (productType === "long_sleeve_top" && !isPureQA && !hasResolvedModels) {
      const subTag = effectiveSubBrand ? effectiveSubBrand[1] : null;
      const prefixTokens = [brand, ...(subTag ? [subTag] : effectiveEntityTokens.slice(0, 1))].filter(Boolean);
      const prefix = prefixTokens.join(" ").trim();

      // 1. Guarantee a dedicated TRUE long-sleeve primary sub-query (manica lunga / maniche lunghe / long sleeve / ls / 1/4 zip)
      const lsCoreTerms = prefix
        ? [`${prefix} manica lunga`, `${prefix} maniche lunghe`, `${prefix} long sleeve`, `${prefix} ls`, `${prefix} 1/4 zip`]
        : ["maglia manica lunga", "maglia maniche lunghe", "long sleeve running", "maglia 1/4 zip", "maglia termica manica lunga"];
      const hasTrueLsPrimary = plannedSubQueries.some((sq) =>
        sq.role === "primary" &&
        sq.terms.some((t) => /\b(manic[ae]\s+lung|long\s*sleeve|\bls\b|1\/4\s*zip)\b/i.test(t))
      );
      if (!hasTrueLsPrimary) {
        pushSubQuery({
          label: prefix ? `${prefix} manica lunga` : "Maglie a manica lunga",
          terms: lsCoreTerms,
          role: "primary",
          brand,
          productType: "long_sleeve_top",
          entityTokens: effectiveEntityTokens,
          allowSemantic: false,
          limit: 32,
        }, true);
      }

      // 2. Guarantee warm / Therma-FIT / half-zip / fleece complementary sub-query
      const hasWarmSubQuery = plannedSubQueries.some((sq) =>
        sq.terms.some((t) => /\b(therma|fleece|felpa|wolf|warm|termic|half\s*zip|pile)\b/i.test(t))
      );
      if (!hasWarmSubQuery) {
        const warmTerms = prefix
          ? [`${prefix} half zip`, `${prefix} therma fit`, `${prefix} fleece`, `${prefix} pile`, `${prefix} zip`]
          : ["maglia termica manica lunga", "half zip running", "therma fit", "pile tecnico"];
        pushSubQuery({
          label: prefix ? `${prefix} strati caldi e half-zip` : "Maglie termiche e half-zip",
          terms: warmTerms,
          role: "complementary",
          brand,
          productType: "long_sleeve_top",
          entityTokens: effectiveEntityTokens,
          allowSemantic: false,
          limit: 18,
        });
      }
    }

    // Cap parallel sub-queries tightly (2 for normal queries, up to 3 for multi-brand comparisons)
    // to keep Postgres latency low and prevent connection/IO saturation under load!
    // CRITICAL: On brandless searches, never let capping keep only 1 single-brand LLM sub-query (e.g. Nike-only)!
    const maxSubQueries = isProceedMultiModel
      ? Math.min(Math.max(proceedModels.selectedModels.length, 2), 4)
      : hasResolvedModels && modelResolution
      ? Math.min(Math.max(modelResolution.models.length, 2), 4)
      : isComparison
      ? Math.min(Math.max(allQueryBrands.length, 2), 4)
      : 3;
    if (plannedSubQueries.length > maxSubQueries) {
      const primaries = plannedSubQueries.filter((sq) => sq.role === "primary");
      const others = plannedSubQueries.filter((sq) => sq.role !== "primary");
      const trimmed: SubQuerySpec[] = [];
      if (isComparison) {
        for (const sq of primaries) {
          if (trimmed.length < maxSubQueries) trimmed.push(sq);
        }
        for (const sq of others) {
          if (trimmed.length < maxSubQueries) trimmed.push(sq);
        }
      } else {
        const multiBrandPrimary = !brand
          ? primaries.find((sq) => extractAllBrands(sq.terms.join(" ")).length !== 1)
          : undefined;
        const firstPrimary = multiBrandPrimary ?? primaries[0];
        if (firstPrimary) trimmed.push(firstPrimary);
        const firstBrands = firstPrimary ? new Set(extractAllBrands(firstPrimary.terms.join(" ")).map((b) => b.toLowerCase())) : new Set<string>();
        const remaining = [...primaries.filter((sq) => sq !== firstPrimary), ...others];
        const diverseSecond = !brand && firstBrands.size === 1
          ? remaining.find((sq) => {
              if (sq.browseOnly) return true;
              const bSet = extractAllBrands(sq.terms.join(" ")).map((b) => b.toLowerCase());
              return bSet.length === 0 || bSet.some((b) => !firstBrands.has(b));
            })
          : remaining[0];
        if (diverseSecond && trimmed.length < maxSubQueries) {
          trimmed.push(diverseSecond);
        }
        for (const sq of remaining) {
          if (trimmed.length >= maxSubQueries) break;
          if (!trimmed.includes(sq)) trimmed.push(sq);
        }
      }
      plannedSubQueries.length = 0;
      plannedSubQueries.push(...trimmed);
    }

    // Systemic anti-monopoly retrieval guard: if a brandless category search still only has terms from 1 single brand
    // (e.g. Stage-1 LLM tunnel-visioned on Nike for "Scarpe running uomo"), ensure a multi-brand flagship/browse sub-query runs!
    if (!brand && !isComparison && !isPureQA && effectiveEntityTokens.length === 0 && productType) {
      const coveredBrands = new Set(
        plannedSubQueries.flatMap((sq) => sq.browseOnly ? ["__browse__"] : extractAllBrands(sq.terms.join(" ")).map((b) => b.toLowerCase())),
      );
      if (coveredBrands.size === 1 && !coveredBrands.has("__browse__")) {
        const flagshipSeeds = BRANDLESS_CATEGORY_FLAGSHIPS_EXPORT[productType] ?? [];
        const multiSubQuery: SubQuerySpec = flagshipSeeds.length >= 2
          ? {
              label: "Selezione multi-brand",
              terms: flagshipSeeds.filter((t) => !extractAllBrands(t).some((b) => coveredBrands.has(b.toLowerCase()))).slice(0, 4),
              role: "primary",
              brand: null,
              productType,
              entityTokens: [],
              allowSemantic: false,
              limit: 24,
            }
          : {
              label: "Catalogo multi-brand",
              terms: [],
              role: "complementary",
              brand: null,
              productType,
              entityTokens: [],
              browseOnly: true,
              allowSemantic: false,
              limit: 24,
            };
        if (plannedSubQueries.length >= maxSubQueries) {
          plannedSubQueries[plannedSubQueries.length - 1] = multiSubQuery;
        } else {
          plannedSubQueries.push(multiSubQuery);
        }
      }
    }

    // Guarantee always-on RRF Hybrid Semantic retrieval (FTS + filtered pgvector HNSW) on conceptual/non-SKU queries
    // so short intent queries like "scarpe maratona", "giacca traspirante", "scarpe ammortizzate" gain full vector recall!
    if (
      !isPureQA &&
      !isExactModel &&
      !isComparison &&
      !sortBy &&
      !colorConstraint &&
      !loadMore &&
      plannedSubQueries.length > 0 &&
      !plannedSubQueries.some((sq) => sq.allowSemantic)
    ) {
      plannedSubQueries[0].allowSemantic = true;
    }

    const plannedLabels = plannedSubQueries.map((sq) => sq.label).slice(0, 5);

    emitStep?.({
      id: "intent",
      status: "done",
      title: isProceedMultiModel ? "Cerco i modelli consigliati" : "Piano di ricerca pronto",
      detail: plannedLabels.slice(0, 3).join(" · ") || normalizedQ,
      elapsed_ms: Date.now() - startedAt,
    });

    emitStep?.({
      id: "catalog",
      status: "running",
      title: "Cerco nei negozi partner",
      detail: plannedLabels.length > 1
        ? `${plannedLabels.length} ricerche mirate in parallelo`
        : "Confronto modelli, categorie e prezzi",
      elapsed_ms: Date.now() - startedAt,
    });

    const effectiveRawForSearch = hasResolvedModels && resolvedModelNames.length > 0
      ? resolvedModelNames.join(" ")
      : (effectiveSemanticQuery && !isPureQA && !isExactModel
        ? `${effectiveSubjectQuery} ${effectiveSemanticQuery}`
        : (isFollowUp && !categorySwitched && !isPureQA && effectiveSubjectQuery !== normalizedQ)
        ? `${effectiveSubjectQuery} ${normalizedQ}`
        : effectiveSubjectQuery);

    const effectiveMaxPriceNum = maxPrice != null && Number.isFinite(maxPrice) ? maxPrice : null;
    const effectiveMinPriceNum = minPrice != null && Number.isFinite(minPrice) ? minPrice : null;
    const totalLimitRequested = loadMore
      ? Math.min(Math.max(limit, 24), 40)
      : Math.min(Math.max(limit, 38), 55);
    const shouldDiversifyModels = (hasResolvedModels && modelResolution && modelResolution.models.length <= 2)
      ? false
      : (!isExactModel && !isComparison);

    let multiRes = await searchCatalogMultiQuery(supabase, {
      rawQuery: effectiveRawForSearch,
      subQueries: plannedSubQueries,
      brand,
      excludedBrands: excludedBrands.length > 0 ? excludedBrands : null,
      category,
      productType,
      useCase,
      maxPrice: effectiveMaxPriceNum,
      minPrice: effectiveMinPriceNum,
      size,
      sizes: sizes.length > 0 ? sizes : null,
      preferredSize: effectivePreferredSize,
      gender,
      store: effectiveStore,
      excludedStores: excludedStoreIds.length > 0 ? excludedStoreIds : null,
      excludedFeatures: excludedFeatures.length > 0 ? excludedFeatures : null,
      freeShipping,
      onSale,
      minDiscount,
      colorTokens: colorConstraint?.sqlTokens ?? null,
      requireColor: Boolean(colorConstraint),
      sortBy,
      excludeIds: excludeIds.length > 0 ? excludeIds : null,
      isComparison,
      diversifyModels: shouldDiversifyModels,
      relaxDiversity: loadMore,
      totalLimit: totalLimitRequested,
      coupons: activeCoupons,
    });

    // =========================================================================
    // STRICT FINAL FILTER ENFORCEMENT GUARD (zero-leak guarantee!)
    // Defined BEFORE fallback passes so fallback triggers reflect real post-filter results.
    // =========================================================================
    const needsStrictGuard = Boolean(
      effectiveMaxPriceNum != null || effectiveMinPriceNum != null || effectiveStore != null ||
      (gender && gender !== "Unisex") ||
      excludedBrandsLow.size > 0 || excludedStoreIds.length > 0 ||
      freeShipping || onSale || (minDiscount != null && minDiscount > 0),
    );
    const applyStrictOfferFilters = (products: MatchedProductOut[]): MatchedProductOut[] => {
      if (!needsStrictGuard || products.length === 0) return products;
      const storeLow = effectiveStore?.toLowerCase() ?? null;
      const exStoreSet = new Set(excludedStoreIds.map((s) => s.toLowerCase()));
      const isFootwearGuard = ["shoes", "trail_shoes", "padel_shoes", "tennis_shoes", "basketball_shoes", "volleyball_shoes", "football_boots"].includes(productType ?? "");
      const guarded: MatchedProductOut[] = [];
      for (const p of products) {
        if (excludedBrandsLow.size > 0) {
          const hitExcluded = excludedBrands.some((eb) => brandMatchesFamily(p.brand, p.canonical_name, eb));
          if (hitExcluded) continue;
        }
        const validOffers = p.offers.filter((o) => {
          if (!offerMatchesGender(o.title, o.url, gender)) return false;
          if (effectiveMaxPriceNum != null && o.price > effectiveMaxPriceNum + 0.01) return false;
          if (effectiveMinPriceNum != null && o.price < effectiveMinPriceNum - 0.01) return false;
          const sid = (o.store_id ?? "").toLowerCase();
          if (exStoreSet.size > 0 && exStoreSet.has(sid)) return false;
          if (storeLow) {
            const sname = (o.store_name ?? "").toLowerCase();
            if (sid !== storeLow && !sid.includes(storeLow) && !sname.includes(storeLow)) return false;
          }
          if (freeShipping && !o.is_free_shipping && (o.shipping_cost == null || o.shipping_cost > 0.01)) return false;
          if (minDiscount != null && minDiscount > 0) {
            const effDisc = o.discount_pct ?? (
              o.original_price && o.original_price > o.price
                ? ((o.original_price - o.price) / o.original_price) * 100
                : 0
            );
            if (effDisc + 0.5 < minDiscount) return false;
          } else if (onSale) {
            const isDisc = (o.discount_pct != null && o.discount_pct >= 5) ||
              (o.original_price != null && o.original_price > o.price + 1);
            if (!isDisc) return false;
          }
          return true;
        });
        if (validOffers.length === 0) continue;
        const stats = computeOfferStats(validOffers, {
          hasExplicitSize: sizes.length > 0,
          isFootwear: isFootwearGuard,
        });
        guarded.push({
          ...p,
          offers: stats.offers,
          best_price: stats.best_price,
          highest_price: stats.highest_price,
          cross_store_savings: stats.cross_store_savings,
          distinct_store_count: stats.distinct_store_count,
          best_offer_size_count: stats.best_offer_size_count,
          broad_stock_best_price: stats.broad_stock_best_price,
        });
      }
      return guarded;
    };

    let finalResults = applyStrictOfferFilters(multiRes.products);
    let generationFallbackUsed = multiRes.generationFallbackUsed;
    let hadRpcError = multiRes.hadRpcError;
    const roleById: Record<string, "primary" | "variant" | "complementary"> = { ...multiRes.roleById };

    // Graceful color relaxation: if strict SQL color matching yielded 0 results, retry without requiring color
    // and inform the user transparently!
    let colorFilteredNote: string | null = null;
    if (colorConstraint && finalResults.length === 0 && !loadMore) {
      const noColorRes = await searchCatalogMultiQuery(supabase, {
        rawQuery: effectiveRawForSearch,
        subQueries: plannedSubQueries,
        brand,
        excludedBrands: excludedBrands.length > 0 ? excludedBrands : null,
        category,
        productType,
        useCase,
        maxPrice: effectiveMaxPriceNum,
        minPrice: effectiveMinPriceNum,
        size,
        sizes: sizes.length > 0 ? sizes : null,
        preferredSize: effectivePreferredSize,
        gender,
        store: effectiveStore,
        excludedStores: excludedStoreIds.length > 0 ? excludedStoreIds : null,
        excludedFeatures: excludedFeatures.length > 0 ? excludedFeatures : null,
        freeShipping,
        onSale,
        minDiscount,
        colorTokens: colorConstraint.sqlTokens,
        requireColor: false,
        sortBy,
        isComparison,
        diversifyModels: shouldDiversifyModels,
        totalLimit: totalLimitRequested,
        coupons: activeCoupons,
      });
      if (noColorRes.hadRpcError) hadRpcError = true;
      const guardedNoColor = applyStrictOfferFilters(noColorRes.products);
      if (guardedNoColor.length > 0) {
        multiRes = noColorRes;
        finalResults = guardedNoColor;
        generationFallbackUsed = generationFallbackUsed || noColorRes.generationFallbackUsed;
        Object.assign(roleById, noColorRes.roleById);
        colorFilteredNote = `Non ho trovato varianti esplicitamente etichettate **${colorConstraint.label.toLowerCase()}** con questi filtri, quindi ti mostro comunque i modelli più vicini disponibili.`;
      }
    }

    // Relaxed fallback pass if strict search returned 0 results:
    // NEVER drop entityTokens + trigger open semantic search for exact non-existent SKUs/brands (e.g. "Scarpe NASA Turbo 9000"),
    // otherwise semantic search hallucinates unrelated shoes!
    if (finalResults.length === 0 && !loadMore && !hasResolvedModels) {
      if (!isExactModel) {
        const relaxed = await searchCatalogOffers(supabase, {
          rawQuery: effectiveRawForSearch,
          keywords: primaryFallbackTerms,
          brand,
          excludedBrands: excludedBrands.length > 0 ? excludedBrands : null,
          category,
          productType,
          useCase,
          entityTokens: [],
          maxPrice: effectiveMaxPriceNum,
          minPrice: effectiveMinPriceNum,
          size,
          sizes: sizes.length > 0 ? sizes : null,
          preferredSize: effectivePreferredSize,
          gender,
          store: effectiveStore,
          excludedStores: excludedStoreIds.length > 0 ? excludedStoreIds : null,
          excludedFeatures: excludedFeatures.length > 0 ? excludedFeatures : null,
          freeShipping,
          onSale,
          minDiscount,
          colorTokens: colorConstraint?.sqlTokens ?? null,
          requireColor: Boolean(colorConstraint),
          sortBy,
          semanticQuery: effectiveSemanticQuery ?? normalizedQ,
          allowSemantic: !colorConstraint && !effectiveStore && excludedBrands.length === 0 && !sortBy,
          limit: 20,
          coupons: activeCoupons,
          onRpcError: () => {
            hadRpcError = true;
          },
        });
        const guardedRelaxed = applyStrictOfferFilters(relaxed);
        finalResults = guardedRelaxed;
        for (const p of guardedRelaxed) roleById[p.id] = "primary";
      } else if (brand && effectiveEntityTokens.some((t) => /^\d+$/.test(t))) {
        const digitTokens = effectiveEntityTokens.filter((t) => /^\d+$/.test(t));
        const nonDigit = effectiveEntityTokens.filter((t) => !/^\d+$/.test(t) && t.length >= 3);
        if (nonDigit.length > 0) {
          const genRelaxed = await searchCatalogOffers(supabase, {
            rawQuery: `${brand} ${nonDigit.join(" ")}`,
            keywords: [`${brand} ${nonDigit.join(" ")}`, nonDigit.join(" ")],
            brand,
            excludedBrands: excludedBrands.length > 0 ? excludedBrands : null,
            category,
            productType,
            useCase,
            entityTokens: nonDigit,
            maxPrice: effectiveMaxPriceNum,
            minPrice: effectiveMinPriceNum,
            size,
            sizes: sizes.length > 0 ? sizes : null,
            preferredSize: effectivePreferredSize,
            gender,
            store: effectiveStore,
            excludedStores: excludedStoreIds.length > 0 ? excludedStoreIds : null,
            excludedFeatures: excludedFeatures.length > 0 ? excludedFeatures : null,
            freeShipping,
            onSale,
            minDiscount,
            colorTokens: colorConstraint?.sqlTokens ?? null,
            requireColor: Boolean(colorConstraint),
            sortBy,
            semanticQuery: null,
            allowSemantic: false,
            limit: 24,
            coupons: activeCoupons,
            onRpcError: () => {
              hadRpcError = true;
            },
          });
          const guardedGenRelaxed = applyStrictOfferFilters(genRelaxed);
          if (guardedGenRelaxed.length > 0) {
            finalResults = sortBy ? guardedGenRelaxed : sortByGenerationProximity(guardedGenRelaxed, digitTokens);
            generationFallbackUsed = true;
            for (const p of finalResults) roleById[p.id] = "primary";
          }
        }
      }
    }

    // For "tipo X ma meno care" / reference-model alternatives, exclude/demote the exact referenced model
    if (isRefModelAlternative && currentEntities.length > 0 && finalResults.length > 2) {
      const refAlphaEntities = currentEntities.filter((t) => !/^\d+$/.test(t) && t.length >= 3);
      if (refAlphaEntities.length > 0) {
        const isRefModel = (p: MatchedProductOut): boolean => {
          const brandOk = !currentBrand || brandMatchesFamily(p.brand, p.canonical_name, currentBrand);
          if (!brandOk) return false;
          const nameLow = p.canonical_name.toLowerCase();
          return refAlphaEntities.every((tok) => new RegExp(`(?<![a-z0-9])${tok.replace(/[.*+?^${}()|[\]\\]/g, "\\$&")}(?![a-z0-9])`, "i").test(nameLow));
        };
        const nonRef = finalResults.filter((p) => !isRefModel(p));
        if (nonRef.length >= 2) {
          finalResults = nonRef;
        }
      }
    }

    // Web-Grounded Model Resolution post-retrieval prioritization, laser-focused noise pruning & fallback:
    let resolvedHitsCount = 0;
    let resolvedModelOutOfStock = false;
    if (hasResolvedModels && modelResolution && !loadMore && !isPureQA) {
      if (finalResults.length > 0) {
        const scored = finalResults.map((p, idx) => ({
          p,
          idx,
          match: matchesResolvedModel(p, modelResolution!.models),
        }));
        const resolvedHits = scored
          .filter((x) => x.match.matched)
          .sort((a, b) => {
            if (b.match.score !== a.match.score) return b.match.score - a.match.score;
            if (sortBy === "price_asc") {
              return (a.p.best_price ?? 99999) - (b.p.best_price ?? 99999) || a.idx - b.idx;
            }
            return a.idx - b.idx;
          })
          .map((x) => x.p);
        const otherHits = scored.filter((x) => !x.match.matched).map((x) => x.p);

        resolvedHitsCount = resolvedHits.length;
        if (resolvedHits.length > 0) {
          for (const p of resolvedHits) roleById[p.id] = "primary";
          for (const p of otherHits) roleById[p.id] = "complementary";
          if (resolvedHits.length >= 2) {
            finalResults = resolvedHits;
          } else {
            finalResults = [...resolvedHits, ...otherHits];
          }
        } else {
          resolvedModelOutOfStock = true;
        }
      }

      if (finalResults.length === 0) {
        resolvedModelOutOfStock = true;
        const similarFallback = await searchCatalogOffers(supabase, {
          rawQuery: effectiveSubjectQuery,
          keywords: primaryFallbackTerms,
          brand,
          excludedBrands: excludedBrands.length > 0 ? excludedBrands : null,
          category,
          productType,
          useCase,
          entityTokens: [],
          maxPrice: effectiveMaxPriceNum,
          minPrice: effectiveMinPriceNum,
          size,
          sizes: sizes.length > 0 ? sizes : null,
          preferredSize: effectivePreferredSize,
          gender,
          store: effectiveStore,
          excludedStores: excludedStoreIds.length > 0 ? excludedStoreIds : null,
          excludedFeatures: excludedFeatures.length > 0 ? excludedFeatures : null,
          freeShipping,
          onSale,
          minDiscount,
          colorTokens: colorConstraint?.sqlTokens ?? null,
          requireColor: Boolean(colorConstraint),
          sortBy,
          semanticQuery: effectiveSubjectQuery,
          allowSemantic: !colorConstraint && !effectiveStore && excludedBrands.length === 0 && !sortBy,
          limit: 18,
          coupons: activeCoupons,
          onRpcError: () => {
            hadRpcError = true;
          },
        });
        const guardedFallback = applyStrictOfferFilters(similarFallback);
        if (guardedFallback.length > 0) {
          finalResults = guardedFallback;
          for (const p of guardedFallback) roleById[p.id] = "primary";
        }
      }
    }

    // Transparent generation-fallback proximity sorting & unavailability notice (e.g. "Garmin Forerunner 245" -> 255/265/165)
    const requestedDigitTokens = effectiveEntityTokens.filter((t) => /^\d+$/.test(t));
    const hasExactRequestedDigit = requestedDigitTokens.length > 0 && finalResults.some((p) => {
      const low = p.canonical_name.toLowerCase();
      return requestedDigitTokens.every((d) => new RegExp(`(?:(?<![a-z0-9])|(?<=v))${d}(?![a-z0-9])`, "i").test(low));
    });
    if (generationFallbackUsed && !hasExactRequestedDigit && !sortBy && requestedDigitTokens.length > 0 && finalResults.length > 1) {
      finalResults = sortByGenerationProximity(finalResults, requestedDigitTokens);
    }
    const requestedModelParts: string[] = [];
    if (brand) requestedModelParts.push(brand);
    for (const tok of effectiveEntityTokens) {
      if (!brand || tok.toLowerCase() !== brand.toLowerCase()) {
        requestedModelParts.push(/^\d+$/.test(tok) ? tok : tok.charAt(0).toUpperCase() + tok.slice(1));
      }
    }
    const requestedModelDisplay = requestedModelParts.join(" ").trim() || effectiveSubjectQuery;
    const hasRestrictiveFilters = Boolean(
      (gender && gender !== "Unisex") ||
      size ||
      effectiveMaxPriceNum != null ||
      effectiveMinPriceNum != null ||
      effectiveStore ||
      colorConstraint,
    );
    const generationFallbackNote: string | null = (
      generationFallbackUsed &&
      !hasExactRequestedDigit &&
      finalResults.length > 0 &&
      requestedDigitTokens.length > 0
    )
      ? (hasRestrictiveFilters
        ? `Al momento **${requestedModelDisplay}** non risulta disponibile con i filtri selezionati: ti mostro le generazioni più vicine attualmente in stock.`
        : `Al momento **${requestedModelDisplay}** non risulta disponibile nei negozi partner: ti mostro le generazioni più vicine attualmente in stock.`)
      : null;

    const colorLowCountNote: string | null = (
      colorConstraint &&
      !colorFilteredNote &&
      finalResults.length > 0 &&
      finalResults.length <= 2
    )
      ? `Nota: solo pochi negozi indicano il colore (**${colorConstraint.label.toLowerCase()}**) nel titolo del prodotto; rimuovi il filtro colore se vuoi vedere tutte le colorazioni disponibili.`
      : null;

    // Graceful unverified-size fallback:
    // ~26% of live store feeds omit `available_sizes`. If strict size matching yields 0 verified results,
    // surface ONLY offers whose size stock wasn't reported (NEVER offers confirmed out of that size)
    // and clearly flag them as "Taglia da verificare sul sito".
    let usedUnverifiedSizeFallback = false;
    let sizeFallbackNote: string | null = null;
    if (size && finalResults.length === 0 && !loadMore && !isPureQA) {
      const noSizeRes = await searchCatalogMultiQuery(supabase, {
        rawQuery: effectiveRawForSearch,
        subQueries: plannedSubQueries,
        brand,
        excludedBrands: excludedBrands.length > 0 ? excludedBrands : null,
        category,
        productType,
        maxPrice: effectiveMaxPriceNum,
        minPrice: effectiveMinPriceNum,
        size: null,
        preferredSize: null,
        gender,
        store: effectiveStore,
        excludedStores: excludedStoreIds.length > 0 ? excludedStoreIds : null,
        excludedFeatures: excludedFeatures.length > 0 ? excludedFeatures : null,
        freeShipping,
        onSale,
        minDiscount,
        colorTokens: colorConstraint?.sqlTokens ?? null,
        requireColor: Boolean(colorConstraint),
        sortBy,
        excludeIds: excludeIds.length > 0 ? excludeIds : null,
        isComparison,
        diversifyModels: !isExactModel && !isComparison,
        relaxDiversity: false,
        totalLimit: Math.min(totalLimitRequested, 24),
        coupons: activeCoupons,
      });
      if (noSizeRes.hadRpcError) hadRpcError = true;

      const isFootwearUnv = ["shoes", "trail_shoes", "padel_shoes", "tennis_shoes", "basketball_shoes", "volleyball_shoes", "football_boots"].includes(productType ?? "");
      const unverifiedCandidates: MatchedProductOut[] = [];
      for (const p of noSizeRes.products) {
        const unverifiedOffers = p.offers.filter((o) => !o.available_sizes || o.available_sizes.length === 0);
        if (unverifiedOffers.length === 0) continue;
        const stats = computeOfferStats(unverifiedOffers, {
          hasExplicitSize: false,
          isFootwear: isFootwearUnv,
        });
        unverifiedCandidates.push({
          ...p,
          offers: stats.offers,
          best_price: stats.best_price,
          highest_price: stats.highest_price,
          cross_store_savings: stats.cross_store_savings,
          distinct_store_count: stats.distinct_store_count,
          best_offer_size_count: stats.best_offer_size_count,
          broad_stock_best_price: stats.broad_stock_best_price,
        });
      }

      const guardedUnverified = applyStrictOfferFilters(unverifiedCandidates);
      if (guardedUnverified.length > 0) {
        finalResults = guardedUnverified;
        usedUnverifiedSizeFallback = true;
        for (const p of guardedUnverified) roleById[p.id] = noSizeRes.roleById[p.id] ?? "primary";
        sizeFallbackNote =
          `Nessun negozio conferma online la taglia **${size}** in stock, ma questi store hanno il modello con **taglia da verificare sul sito**.`;
      }
    }

    // Soft user-profile prioritization (onboarding preferences: preferred_gender, user_brands, user_sports)
    if (!sortBy && !isExactModel && !isComparison && !(hasResolvedModels && resolvedHitsCount > 0) && finalResults.length > 1) {
      finalResults = applySoftProfileRanking({
        results: finalResults,
        roleById,
        explicitBrand: brand,
        explicitGender: gender,
        resetGender: local.resetGender,
        preferredGender,
        userSports,
        userBrands,
        isGenericQuery: effectiveEntityTokens.length <= 2 && !brand,
      });
    }

    // Fast-path return for Classic Mode pagination ("Carica altri"):
    // Skips Stage 2 LLM Merchandiser & chat_messages persistence so next page arrives in ~0.5-1s!
    if (loadMore) {
      if (sortBy === "price_asc") {
        finalResults = [...finalResults].sort((a, b) => (a.best_price ?? 99999) - (b.best_price ?? 99999));
      } else if (sortBy === "price_desc") {
        finalResults = [...finalResults].sort((a, b) => (b.best_price ?? 0) - (a.best_price ?? 0));
      } else if (sortBy === "discount_desc") {
        const maxDisc = (p: MatchedProductOut) =>
          Math.max(0, ...p.offers.map((o) => o.discount_pct ?? (o.original_price && o.original_price > o.price ? ((o.original_price - o.price) / o.original_price) * 100 : 0)));
        finalResults = [...finalResults].sort((a, b) => maxDisc(b) - maxDisc(a));
      }
      const nextHasMore = finalResults.length > 0 && (
        multiRes.hasMore || finalResults.length >= totalLimitRequested
      );
      return {
        search_mode: "classic",
        is_deep_dive: false,
        is_conversational_advice: false,
        load_more: true,
        total_found: finalResults.length,
        has_more: nextHasMore,
        results: finalResults,
        session_id: sessionId ?? null,
        turn_id: null,
        user_image_url: null,
        cache_hit: false,
      };
    }

    // Cross-category entity rescue for multi-category brands + model numbers/tokens (e.g. "Garmin 840" -> Edge 840 cycling,
    // when bare "Garmin" defaulted productType to "gps_watch" without an explicit category noun in the query!)
    const hasExplicitCategoryNounInQ = /\b(?:orologi[o]?|smartwatch|sportwatch|gps\s*watch|cardiofrequenzimetro|forerunner|fenix|instinct|epix|venu|vivoactive|ciclocomputer|bike\s*computer|contachilometri|edge|fascia\s*cardio|hrm|scarp[ae]|sneakers?|shoes?|scarpon[ei]|scarpin[oi]|magli[ae]|t[\s-]*shirt|canott[ae]|pantalon[ie]|pantaloncin[oi]|shorts?|leggings?|tights?|giacc(?:a|he)|calz[ae]|guant[oi]|cappellin[oi]|occhial[ie]|zain[oi]|gilet|borracc|racchett[ae]|rull[oi]|trainer|gel|barrett[ae]|costum[ei]|occhialin[oi])\b/i.test(normalizedQ);
    if (
      !loadMore &&
      !isPureQA &&
      finalResults.length === 0 &&
      !hadRpcError &&
      brand != null &&
      effectiveEntityTokens.length > 0 &&
      productType != null &&
      !hasExplicitCategoryNounInQ
    ) {
      const rescueAnchor = [brand, ...effectiveEntityTokens].join(" ").trim();
      const rescueTerms = Array.from(new Set([rescueAnchor, effectiveEntityTokens.join(" ")])).filter((t) => t.length >= 2);
      const rescueRes = await searchCatalogMultiQuery(supabase, {
        rawQuery: normalizedQ,
        subQueries: [{
          label: rescueAnchor,
          terms: rescueTerms,
          role: "primary",
          brand,
          productType: null,
          entityTokens: effectiveEntityTokens,
          allowSemantic: false,
          limit: 24,
        }],
        brand,
        excludedBrands: excludedBrands.length > 0 ? excludedBrands : null,
        category: null,
        productType: null,
        useCase: null,
        maxPrice: effectiveMaxPriceNum,
        minPrice: effectiveMinPriceNum,
        size,
        sizes: sizes.length > 0 ? sizes : null,
        preferredSize: effectivePreferredSize,
        gender,
        store: effectiveStore,
        excludedStores: excludedStoreIds.length > 0 ? excludedStoreIds : null,
        excludedFeatures: excludedFeatures.length > 0 ? excludedFeatures : null,
        freeShipping,
        onSale,
        minDiscount,
        colorTokens: colorConstraint?.sqlTokens ?? null,
        requireColor: Boolean(colorConstraint),
        sortBy,
        excludeIds: excludeIds.length > 0 ? excludeIds : null,
        isComparison: false,
        diversifyModels: false,
        relaxDiversity: true,
        totalLimit: 24,
        coupons: activeCoupons,
      });
      const rawRescue = applyStrictOfferFilters(rescueRes.products);
      // Prefer core devices over cases/mounts/protective films/spare parts when core devices exist
      const ACCESSORY_NAME_RE = /\b(?:custodi[ae]|cover|case\b|pellicol[ae]|vetro\s*temp[ea]?rato|protezion[ei]|ricambi[o]?|alett[ae]|supporto|staff[ae]|mount\b|cinturin[oi]|strap\b|cavo|caricator[ei])\b/i;
      const coreRescue = rawRescue.filter((p) => !ACCESSORY_NAME_RE.test(p.canonical_name));
      const guardedRescue = coreRescue.length > 0 ? coreRescue : rawRescue;
      if (guardedRescue.length > 0) {
        multiRes = rescueRes;
        finalResults = guardedRescue;
        for (const p of guardedRescue) roleById[p.id] = "primary";
        const topName = guardedRescue[0].canonical_name;
        if (/\b(?:edge|ciclocomputer|contachilometri|elemnt|karoo|bryton\s+rider|igpsport)\b/i.test(topName)) {
          productType = "bike_computer";
          category = "cycling";
        } else if (/\b(?:fascia\s*cardio|hrm|h10|h9|verity|tickr|trackr\s*hr)\b/i.test(topName)) {
          productType = "heart_rate_monitor";
          category = "sensor";
        } else if (/\b(?:occhial[ie]|sutro|radar|jawbreaker|holbrook|sunglasses)\b/i.test(topName)) {
          productType = "eyewear";
          category = "eyewear";
        } else if (/\b(?:forerunner|fenix|instinct|epix|venu|vivoactive|enduro|smartwatch|sportwatch)\b/i.test(topName)) {
          productType = "gps_watch";
          category = "gps_watch";
        }
      }
    }

    // Branch D: Zero-Results Web Fallback (model unavailable / newly released -> web explanation + in-stock alternatives)
    let webFallbackSummaryNote: string | null = null;
    let webFallbackAlternativesSection: CuratedSection | null = null;
    let webSources: WebSource[] = [];
    let usedWebSearch = false;
    let forceDeepDiveFromWebAlternatives = false;

    if (
      !loadMore &&
      !isPureQA &&
      finalResults.length === 0 &&
      !hadRpcError &&
      (effectiveEntityTokens.length > 0 || brand != null || normalizedQ.length >= 4)
    ) {
      emitStep?.({
        id: "web",
        status: "running",
        title: "Cerco alternative online",
        detail: effectiveSubjectQuery,
        elapsed_ms: Date.now() - startedAt,
      });

      const webAltRes = await callOpenRouterWebJSON({
        systemPrompt:
          "Sei l'assistente tecnico sportivo di FitMatch.\n" +
          "L'utente ha cercato un prodotto che non ha restituito risultati nella prima ricerca in catalogo (potrebbe avere un errore di scrittura, spazi diversi, un soprannome, oppure essere effettivamente fuori stock / inesistente).\n" +
          "Cerca online informazioni su questo modello/richiesta e rispondi in italiano indicando:\n" +
          "1) 'model_exists': false SE il modello cercato è fittizio, inventato, gibberish o chiaramente inesistente (es. 'Adidas Xyzzy 9999'), true SE esiste realmente.\n" +
          "2) 'canonical_model_name': SE 'model_exists' è true ed è un modello commerciale specifico, scrivi il nome ESATTO ufficiale Brand + Modello (es. 'Asics Superblast 3', 'Nike Zoom Fly 6', 'Garmin Forerunner 265') senza aggettivi extra; altrimenti null.\n" +
          "3) 'explanation': 1-2 frasi chiare su cos'è il prodotto e perché può mancare (oppure che il modello non esiste) senza inventare prezzi falsi.\n" +
          "4) 'alternative_models': SE 'model_exists' è false lascia array VUOTO []. SE 'model_exists' è true indica 2-3 nomi ESATTI di modelli sportivi tecnicamente equivalenti molto diffusi nei negozi sportivi italiani/europei (es. ['Asics Novablast 5', 'Saucony Endorphin Speed 4']).\n" +
          'Rispondi SOLO con JSON valido: {"model_exists":true,"canonical_model_name":"...","explanation":"...","alternative_models":["...","..."]}',
        userPrompt: `Richiesta utente senza risultati in catalogo: "${q}" (soggetto normalizzato: "${effectiveSubjectQuery}")`,
        models: webAdvisorModels,
        temperature: 0.2,
        maxTokens: 450,
        title: "FitMatch Zero-Results Web Alternatives",
        timeoutMs: 14_000,
        maxWebResults: 3,
        enableWebSearch: true,
      });

      const altJson = webAltRes?.json ?? null;
      const altExplanation = typeof altJson?.explanation === "string" ? altJson.explanation.trim() : "";
      const modelDeclaredMissing = altJson?.model_exists === false ||
        /\b(?:non\s+esiste\s+(?:un|alcun|nessun)\s+modello|modello\s+(?:inesistente|fittizi[oa]|inventat[oa]|non\s+esistente)|nome\s+(?:fittizi[oa]|inventat[oa]|inesistente))\b/i.test(altExplanation);
      const canonicalResolvedName = !modelDeclaredMissing && typeof altJson?.canonical_model_name === "string"
        ? altJson.canonical_model_name.trim()
        : "";

      // General Self-Healing Canonical Re-Check:
      // Before EVER declaring a product unavailable and showing alternatives, re-query the FitMatch catalog
      // using the official canonical_model_name returned by the web resolver (catches arbitrary typos,
      // nicknames, spacing quirks, or translations in a 100% model-agnostic way!).
      let canonicalRescuedDirect = false;
      if (canonicalResolvedName.length >= 4) {
        const cBrand = extractBrand(canonicalResolvedName, null) ?? brand;
        const cEntities = extractSpecificEntityTokens(canonicalResolvedName, cBrand);
        const cPType = detectExplicitProductType(canonicalResolvedName) ?? productType;
        const cTerms = buildCatalogSearchTerms({
          rawQuery: canonicalResolvedName,
          keywords: [canonicalResolvedName],
          brand: cBrand,
          productType: cPType,
          useCase,
          entityTokens: cEntities,
          isComparison: false,
        });
        const canonicalRes = await searchCatalogMultiQuery(supabase, {
          rawQuery: canonicalResolvedName,
          subQueries: [{
            label: canonicalResolvedName,
            terms: cTerms.length > 0 ? cTerms : [canonicalResolvedName],
            role: "primary",
            brand: cBrand,
            productType: cPType,
            entityTokens: cEntities,
            allowSemantic: false,
            limit: 28,
          }],
          brand: cBrand,
          excludedBrands: excludedBrands.length > 0 ? excludedBrands : null,
          category: mapProductTypeToCategory(cPType) ?? category,
          productType: cPType,
          useCase,
          maxPrice: effectiveMaxPriceNum,
          minPrice: effectiveMinPriceNum,
          size,
          sizes: sizes.length > 0 ? sizes : null,
          preferredSize: effectivePreferredSize,
          gender,
          store: effectiveStore,
          excludedStores: excludedStoreIds.length > 0 ? excludedStoreIds : null,
          excludedFeatures: excludedFeatures.length > 0 ? excludedFeatures : null,
          freeShipping,
          onSale,
          minDiscount,
          colorTokens: colorConstraint?.sqlTokens ?? null,
          requireColor: Boolean(colorConstraint),
          sortBy,
          excludeIds: excludeIds.length > 0 ? excludeIds : null,
          isComparison: false,
          diversifyModels: false,
          relaxDiversity: true,
          totalLimit: totalLimitRequested,
          coupons: activeCoupons,
        });
        const guardedCanonical = applyStrictOfferFilters(canonicalRes.products);
        if (guardedCanonical.length > 0) {
          multiRes = canonicalRes;
          finalResults = guardedCanonical;
          for (const p of guardedCanonical) roleById[p.id] = "primary";
          canonicalRescuedDirect = true;
          effectiveSubjectQuery = canonicalResolvedName;
          emitStep?.({
            id: "web",
            status: "done",
            title: "Modello trovato in catalogo",
            detail: canonicalResolvedName,
            elapsed_ms: Date.now() - startedAt,
          });
        }
      }

      const rawAlts = (canonicalRescuedDirect || modelDeclaredMissing)
        ? []
        : Array.isArray(altJson?.alternative_models)
        ? altJson.alternative_models.map((m) => String(m ?? "").trim()).filter((m) => m.length >= 3).slice(0, 3)
        : [];
      const altModels = rawAlts.filter((m) =>
        m.toLowerCase() !== effectiveSubjectQuery.toLowerCase() &&
        (!canonicalResolvedName || m.toLowerCase() !== canonicalResolvedName.toLowerCase())
      );

      if (!canonicalRescuedDirect && altModels.length > 0) {
        const altSubQueries: SubQuerySpec[] = altModels.map((altName) => {
          const mBrand = extractBrand(altName, null);
          const mEntities = extractSpecificEntityTokens(altName, mBrand);
          const mTerms = buildCatalogSearchTerms({
            rawQuery: altName,
            keywords: [altName],
            brand: mBrand,
            productType,
            useCase,
            entityTokens: mEntities,
            isComparison: true,
          });
          return {
            label: altName,
            terms: mTerms.length > 0 ? mTerms : [altName],
            role: "primary",
            brand: mBrand,
            productType,
            entityTokens: mEntities,
            allowSemantic: false,
            limit: 18,
          };
        });

        const altRes = await searchCatalogMultiQuery(supabase, {
          rawQuery: altModels.join(" "),
          subQueries: altSubQueries,
          brand: null,
          excludedBrands: excludedBrands.length > 0 ? excludedBrands : null,
          category,
          productType,
          useCase,
          maxPrice: effectiveMaxPriceNum,
          minPrice: effectiveMinPriceNum,
          size,
          sizes: sizes.length > 0 ? sizes : null,
          preferredSize: effectivePreferredSize,
          gender,
          store: effectiveStore,
          excludedStores: excludedStoreIds.length > 0 ? excludedStoreIds : null,
          excludedFeatures: excludedFeatures.length > 0 ? excludedFeatures : null,
          freeShipping,
          onSale,
          minDiscount,
          colorTokens: colorConstraint?.sqlTokens ?? null,
          requireColor: Boolean(colorConstraint),
          sortBy,
          excludeIds: excludeIds.length > 0 ? excludeIds : null,
          isComparison: true,
          diversifyModels: true,
          relaxDiversity: false,
          totalLimit: 20,
          coupons: activeCoupons,
        });

        const guardedAlt = applyStrictOfferFilters(altRes.products);
        if (guardedAlt.length > 0) {
          multiRes = altRes;
          finalResults = guardedAlt;
          for (const p of guardedAlt) roleById[p.id] = "primary";
          webFallbackSummaryNote = altExplanation || `**${effectiveSubjectQuery}** al momento non è disponibile nei negozi partner, ma ho cercato online le alternative più vicine attualmente in stock.`;
          webFallbackAlternativesSection = {
            id: "sec_web_alternatives",
            title: "Alternative disponibili su FitMatch",
            subtitle: "Modelli equivalenti selezionati online nei negozi partner",
            products: guardedAlt.slice(0, 14),
          };
          webSources = webAltRes?.sources ?? [];
          usedWebSearch = Boolean(webAltRes?.usedWebSearch);
          forceDeepDiveFromWebAlternatives = true;
        }
      }

      if (!canonicalRescuedDirect && !webFallbackAlternativesSection && altExplanation.length >= 25) {
        webFallbackSummaryNote = altExplanation;
        webSources = webAltRes?.sources ?? [];
        usedWebSearch = Boolean(webAltRes?.usedWebSearch);
      }

      if (!canonicalRescuedDirect) {
        emitStep?.({
          id: "web",
          status: "done",
          title: webFallbackAlternativesSection ? "Alternative trovate online" : "Ricerca online completata",
          detail: webFallbackAlternativesSection
            ? altModels.slice(0, 3).join(" · ")
            : (webSources.map((s) => s.domain).slice(0, 2).join(" · ") || effectiveSubjectQuery),
          elapsed_ms: Date.now() - startedAt,
        });
      }
    }

    emitStep?.({
      id: "catalog",
      status: "done",
      title: `${finalResults.length} ${finalResults.length === 1 ? "modello trovato" : "modelli trovati"}`,
      detail: webFallbackAlternativesSection
        ? "Alternative verificate nei negozi partner"
        : usedUnverifiedSizeFallback
        ? `Taglia ${size} da verificare direttamente sugli store`
        : finalResults.length > 0
        ? "Catalogo verificato tra i negozi partner"
        : "Nessuna offerta attiva per questi filtri",
      elapsed_ms: Date.now() - startedAt,
    });

    const searchedQueries = (() => {
      const base = multiRes.executedLabels.length > 0 ? multiRes.executedLabels : plannedLabels;
      if (!hasResolvedModels || resolvedModelNames.length === 0) return base;
      const merged: string[] = [];
      for (const lbl of [...resolvedModelNames, ...base]) {
        const clean = lbl.trim();
        if (clean && !merged.some((x) => x.toLowerCase() === clean.toLowerCase())) {
          merged.push(clean);
        }
      }
      return merged.slice(0, 5);
    })();

    const chips = buildChips({
      brand,
      excluded_brands: excludedBrands,
      category,
      gender,
      max_price: maxPrice,
      min_price: minPrice,
      size,
      sizeUnverified: usedUnverifiedSizeFallback,
      color: colorConstraint?.label ?? null,
      store: resolvedStore?.label ?? null,
      excluded_stores: excludedStores,
      excluded_features: excludedFeatures,
      sort_by: sortBy,
      free_shipping: freeShipping,
      on_sale: onSale,
      min_discount: minDiscount,
    });

    const skipStage2Merchandiser = fastPath.skipStage2 || usedUnverifiedSizeFallback;
    const hasMorePreliminary = finalResults.length > 0 &&
      !isPureQA &&
      !isExactModel &&
      !isComparison &&
      (multiRes.hasMore || finalResults.length >= Math.min(totalLimitRequested, 30));

    // Progressive SSE streaming: push real verified product cards + active filter chips IMMEDIATELY
    // right after DB retrieval (~0.7-1.5s), while Stage-2 AI merchandising runs in parallel!
    if (emitPartial && finalResults.length > 0 && !isPureQA && !skipStage2Merchandiser) {
      emitPartial({
        results: finalResults,
        chips,
        searched_queries: searchedQueries,
        conversational_header: "Ho cercato prodotti",
        total_found: finalResults.length,
        has_more: hasMorePreliminary,
      });
    }

    // =========================================================================
    // STAGE 2: GROUNDED AI MERCHANDISER & EDITORIAL SYNTHESIS (Shop Style!)
    // =========================================================================
    let header = "Ho cercato prodotti";
    let summary = "";
    let curatedSections: CuratedSection[] = [];
    let featuredCards: FeaturedCardOut[] = [];
    let comparativeCards: ComparativeCardOut[] = [];
    let followUps: string[] = [];

    const appendSummaryNotes = (baseSummary: string, llmHandledGenFallback = false): string => {
      const parts: string[] = [];
      if (
        generationFallbackNote &&
        !(llmHandledGenFallback && /non\s+(?:risulta|è|e')\s+disponibil|esaurit|non\s+(?:presente|trovat)/i.test(baseSummary))
      ) {
        parts.push(generationFallbackNote);
      }
      if (baseSummary.trim()) {
        parts.push(baseSummary.trim());
      }
      if (colorFilteredNote) {
        parts.push(colorFilteredNote);
      } else if (colorLowCountNote) {
        parts.push(colorLowCountNote);
      }
      return parts.join("\n\n");
    };

    if (isPureQA) {
      // Pure Q&A follow-up MUST always return a direct expert answer grounded on real shown models!
      const refSubject = finalResults[0]?.canonical_name ??
        historyCtx.lastShownProducts[0]?.name ??
        effectiveSubjectQuery ??
        "i modelli selezionati";
      header = `Risposta su ${refSubject}`;
      let llmAns = typeof llmPlan?.direct_answer === "string" ? llmPlan.direct_answer.trim() : "";
      if (llmAns.length < 30 && finalResults.length > 0) {
        const qaModelList = finalResults.slice(0, 6).map((p, i) =>
          `${i + 1}. ${p.canonical_name} (${p.gender ?? "Unisex"}) - €${(p.best_price ?? 0).toFixed(2)}`
        ).join("\n");
        const qaJson = await callOpenRouterJSON({
          systemPrompt:
            "Sei l'esperto tecnico sportivo di FitMatch. Rispondi alla domanda tecnica dell'utente confrontando in modo concreto i modelli REALI in elenco (nomi esatti, drop/ammortizzazione/calzata/caratteristiche e prezzi reali). Rispondi in italiano (2-4 frasi dense e dirette, max 420 caratteri) SOLO con JSON valido: {\"answer\":\"...\"}",
          userPrompt: `Domanda utente: "${q}"\nSoggetto: ${effectiveSubjectQuery}\nModelli attivi in elenco:\n${qaModelList}`,
          models: merchModels,
          temperature: 0.2,
          maxTokens: 450,
          title: "FitMatch Technical Q&A",
          timeoutMs: 6_000,
          disableReasoning: true,
        });
        const synthesized = typeof qaJson?.answer === "string" ? qaJson.answer.trim() : "";
        if (synthesized.length >= 30) {
          llmAns = synthesized;
        }
      }
      if (llmAns.length >= 25) {
        summary = llmAns;
      } else if (/calzan|taglia|veston/i.test(normalizedQ)) {
        summary = `In generale per **${refSubject}** la calzata è regolare: se corri lunghe distanze o hai la pianta leggermente larga, conviene scegliere **mezza taglia EU in più** rispetto alle scarpe casual (oppure la tua taglia abituale per l'abbigliamento tecnico).`;
      } else if (/traspirant|legger|fresc/i.test(normalizedQ)) {
        const namesList = (finalResults.length > 0
          ? finalResults.slice(0, 3).map((p) => p.canonical_name)
          : historyCtx.lastShownProducts.slice(0, 3).map((p) => p.name)).join(", ");
        summary = `Tra i modelli in elenco (**${namesList || refSubject}**), i tessuti più traspiranti sono le maglie tecniche **Dri-FIT / AirFlow** in mesh leggero rispetto ai pile o strati **Therma-FIT** pensati invece per trattenere calore.`;
      } else if (/\b(?:tallon\w*|appogg\w*|comod\w*|ammortizz\w*|drop\b|morbid\w*)\b/i.test(normalizedQ)) {
        const modelsRef = finalResults.length > 0
          ? finalResults.slice(0, 3).map((p) => p.best_price != null ? `**${p.canonical_name}** (€${p.best_price.toFixed(2)})` : `**${p.canonical_name}**`)
          : [refSubject];
        summary = `Tra i modelli selezionati (${modelsRef.join(", ")}), per chi appoggia di tallone risultano generalmente più confortevoli le opzioni con intersuola più strutturata, ammortizzazione generosa sul retropiede e drop medio-alto rispetto alle geometrie aggressive focalizzate solo sull'avampiede. Se vuoi, posso filtrare per budget o mostrarti alternative ancora più protettive.`;
      } else {
        summary = `Per **${refSubject}**, i modelli mostrati offrono un ottimo equilibrio tecnico per l'uso richiesto. Se vuoi affinare la scelta, dimmi il tuo budget, la taglia o il terreno su cui ti alleni.`;
      }
      if (finalResults.length > 0) {
        curatedSections = [{
          id: "qa_related",
          title: "Modelli di riferimento",
          subtitle: "Offerte verificate nei negozi partner",
          products: finalResults.slice(0, 8),
        }];
      }
      followUps = [
        effectivePreferredSize ? `Mostrami taglia ${effectivePreferredSize}` : "Mostrami la mia taglia",
        "Mostrami alternative simili",
        finalResults[0]?.best_price != null
          ? `Sotto ${Math.max(30, Math.round((finalResults[0].best_price * 0.9) / 10) * 10)} €`
          : "Mostrami le migliori offerte",
      ];
    } else if (finalResults.length === 0) {
      header = "Ho cercato prodotti";
      const filterNotes: string[] = [];
      if (minPrice != null && maxPrice != null) filterNotes.push(`tra €${Math.round(minPrice)} e €${Math.round(maxPrice)}`);
      else if (maxPrice != null) filterNotes.push(`sotto €${Math.round(maxPrice)}`);
      else if (minPrice != null) filterNotes.push(`sopra €${Math.round(minPrice)}`);
      if (size) filterNotes.push(`taglia ${size}`);
      if (gender) filterNotes.push(gender);
      if (colorConstraint) filterNotes.push(colorConstraint.label.toLowerCase());
      if (resolvedStore) filterNotes.push(`su ${resolvedStore.label}`);
      if (freeShipping) filterNotes.push("spedizione gratuita");
      if (minDiscount != null && minDiscount > 0) filterNotes.push(`sconto >= ${minDiscount}%`);
      else if (onSale) filterNotes.push("in sconto");
      if (webFallbackSummaryNote) {
        summary = webFallbackSummaryNote;
      } else {
        summary = filterNotes.length > 0
          ? `Non ho trovato offerte attive per **${effectiveSubjectQuery}** con i filtri selezionati (${filterNotes.join(", ")}). Prova ad ampliare il budget o rimuovere un filtro per vedere i modelli disponibili.`
          : `Al momento non ho trovato offerte attive in catalogo per **${effectiveSubjectQuery}**. Prova con un nome modello leggermente diverso o una ricerca più ampia.`;
      }
      followUps = [
        brand ? `Tutti i modelli ${brand}` : "Mostrami modelli simili",
        maxPrice != null || minPrice != null ? "Rimuovi limite di prezzo" : "Mostrami le migliori offerte",
        size ? "Mostra tutte le taglie" : "Rimuovi tutti i filtri",
      ];
    } else if (webFallbackAlternativesSection) {
      header = "Ho cercato alternative online";
      const fallback = buildSmartFallbackMerchandising({
        query: effectiveSubjectQuery,
        results: finalResults,
        roleById,
        productType,
        useCase,
        brand: null,
        maxPrice,
        gender,
        size,
        preferredSize: effectivePreferredSize,
        isExactModel: false,
      });
      summary = [webFallbackSummaryNote, "Ecco le alternative equivalenti disponibili in questo momento nei negozi partner:"].filter(Boolean).join("\n\n");
      curatedSections = [webFallbackAlternativesSection];
      featuredCards = fallback.featuredCards;
      comparativeCards = fallback.comparativeCards;
      followUps = [
        effectivePreferredSize ? `Mostrami taglia ${effectivePreferredSize}` : "Mostrami la mia taglia",
        "Confronta i prezzi migliori",
        "Mostrami altre alternative",
      ];
      emitStep?.({
        id: "curate",
        status: "done",
        title: "Alternative pronte",
        detail: webFallbackAlternativesSection.products.slice(0, 3).map((p) => p.canonical_name).join(" · "),
        elapsed_ms: Date.now() - startedAt,
      });
    } else if (skipStage2Merchandiser) {
      const fallback = buildSmartFallbackMerchandising({
        query: effectiveSubjectQuery,
        results: finalResults,
        roleById,
        productType,
        useCase,
        brand,
        maxPrice,
        gender,
        size,
        preferredSize: effectivePreferredSize,
        isExactModel,
        resolvedModelNames,
        resolvedModelOutOfStock,
        usedUnverifiedSizeFallback,
      });

      if (usedUnverifiedSizeFallback && sizeFallbackNote) {
        summary = appendSummaryNotes(sizeFallbackNote, false);
        curatedSections = [{
          id: "sec_size_unverified",
          title: "Taglia da verificare sul sito",
          subtitle: `Taglia ${size} non dichiarata nel feed — controlla disponibilità sullo store`,
          products: finalResults.slice(0, 14),
        }];
        featuredCards = fallback.featuredCards;
        comparativeCards = fallback.comparativeCards;
        followUps = [
          "Mostra tutte le taglie",
          maxPrice != null ? "Rimuovi limite di prezzo" : "Mostrami modelli simili",
          "Mostrami le migliori offerte",
        ];
      } else {
        if (autoRoute === "classic") {
          const summaryPool = (userSpecifiedDigits && hasExactRequestedDigit)
            ? finalResults.filter((p) => {
                const low = p.canonical_name.toLowerCase();
                return requestedDigitTokens.every((d) => new RegExp(`(?:(?<![a-z0-9])|(?<=v))${d}(?![a-z0-9])`, "i").test(low));
              })
            : (hasResolvedModels && resolvedHitsCount > 0)
            ? finalResults.filter((p) => roleById[p.id] === "primary")
            : finalResults;
          const activeSummaryPool = summaryPool.length > 0 ? summaryPool : finalResults;
          const minClassicPrice = activeSummaryPool
            .map((p) => p.best_price)
            .filter((v): v is number => typeof v === "number" && Number.isFinite(v) && v > 0)
            .sort((a, b) => a - b)[0];
          const classicOfferCount = activeSummaryPool.reduce((acc, p) => acc + p.offers.length, 0);
          const classicModelCount = activeSummaryPool.length;
          const classicStoreCount = new Set(activeSummaryPool.flatMap((p) => p.offers.map((o) => o.store_id))).size;
          const classicBaseSummary = (hasResolvedModels && resolvedModelNames.length > 0)
            ? (resolvedModelOutOfStock
              ? `Ho identificato **${resolvedModelNames.join(" / ")}**, al momento non disponibile nei negozi partner; ecco **${pluralIt(finalResults.length, "alternativa simile", "alternative simili")}**.`
              : `Ho identificato **${resolvedModelNames.join(" / ")}** e trovato **${pluralIt(classicOfferCount, "offerta", "offerte")}** (${pluralIt(classicModelCount, "modello", "modelli")})${minClassicPrice != null ? `, a partire da **€ ${minClassicPrice.toFixed(2)}**` : ""}${classicStoreCount > 1 ? ` su **${pluralIt(classicStoreCount, "negozio", "negozi")}** partner` : ""}.`)
            : `Ho trovato **${pluralIt(classicOfferCount, "offerta", "offerte")}** (${pluralIt(classicModelCount, "modello", "modelli")}) per **${effectiveSubjectQuery}**${minClassicPrice != null ? `, a partire da **€ ${minClassicPrice.toFixed(2)}**` : ""}${classicStoreCount > 1 ? ` su **${pluralIt(classicStoreCount, "negozio", "negozi")}** partner` : ""}.`;
          summary = appendSummaryNotes(classicBaseSummary, false);
        } else {
          summary = appendSummaryNotes(fallback.summary, false);
        }
        curatedSections = fallback.sections;
        featuredCards = fallback.featuredCards;
        comparativeCards = fallback.comparativeCards;
        followUps = fallback.followUps;
      }

      emitStep?.({
        id: "curate",
        status: "done",
        title: `${curatedSections.length} ${curatedSections.length === 1 ? "sezione creata" : "sezioni create"}`,
        detail: usedUnverifiedSizeFallback
          ? "Offerte con taglia da verificare sul sito"
          : "Risultati pronti",
        elapsed_ms: Date.now() - startedAt,
      });
    } else {
      emitStep?.({
        id: "curate",
        status: "running",
        title: "Organizzo sezioni e confronto",
        detail: "Seleziono categorie e punti chiave tecnici",
        elapsed_ms: Date.now() - startedAt,
      });

      // Balanced role sampling so Stage-2 sees up to 30 primary + variant + complementary lines
      const pickBalancedIndices = (): number[] => {
        const prim: number[] = [];
        const vari: number[] = [];
        const comp: number[] = [];
        for (let i = 0; i < finalResults.length; i++) {
          const r = roleById[finalResults[i].id] ?? "primary";
          if (r === "primary") prim.push(i);
          else if (r === "variant") vari.push(i);
          else comp.push(i);
        }
        const chosen: number[] = [];
        const take = (arr: number[], maxCount: number) => {
          for (const idx of arr) {
            if (chosen.length >= 30 || maxCount <= 0) break;
            if (!chosen.includes(idx)) {
              chosen.push(idx);
              maxCount--;
            }
          }
        };
        take(prim, 14);
        take(vari, 8);
        take(comp, 8);
        for (let i = 0; i < finalResults.length && chosen.length < 30; i++) {
          if (!chosen.includes(i)) chosen.push(i);
        }
        return chosen;
      };

      const manifestIndices = pickBalancedIndices();
      const compactCatalogLines = manifestIndices.map((idx) => {
        const p = finalResults[idx];
        const bestOffer = p.offers[0];
        const roleTag = (roleById[p.id] ?? "primary")[0].toUpperCase();
        const disc = bestOffer?.discount_pct != null && bestOffer.discount_pct >= 5 ? `-${Math.round(bestOffer.discount_pct)}%` : "";
        const priceStr = p.best_price != null ? `€${p.best_price.toFixed(2)}` : "";
        const broadStr = (!size && p.best_offer_size_count === 1 && p.broad_stock_best_price != null && p.best_price != null && p.broad_stock_best_price > p.best_price + 3)
          ? `(1sz;multi=€${p.broad_stock_best_price.toFixed(0)})`
          : "";
        const dStores = p.distinct_store_count ?? new Set(p.offers.map((o) => o.store_id)).size;
        const saveStr = (p.cross_store_savings != null && p.cross_store_savings >= 5) ? `save€${Math.round(p.cross_store_savings)}` : "";
        const shipStr = bestOffer?.is_free_shipping ? "free_ship" : "";
        const couponStr = (bestOffer?.coupon_discount_pct && bestOffer?.estimated_coupon_price != null)
          ? `|coupon:-${bestOffer.coupon_discount_pct}%(~€${bestOffer.estimated_coupon_price.toFixed(2)})`
          : "";
        const bestStore = bestOffer?.store_name ?? "";
        const sample = (bestOffer?.title ?? "").replace(/\|/g, " ").slice(0, 65);
        return `${idx}|${roleTag}|${p.canonical_name}|${p.gender ?? "Unisex"}|${priceStr}${broadStr}|${saveStr}|${disc}|${dStores}store(${bestStore}${shipStr ? "," + shipStr : ""})${couponStr}|${sample}`;
      }).join("\n");

      const merchSystemPrompt =
        "Sei l'Esperto Tecnico Sportivo e Price Analyst AI di FitMatch (superiore a Google Shopping e ChatGPT grazie a prezzi e taglie live su 25+ negozi italiani).\n" +
        "Ricevi la query dell'utente, filtri attivi (`use_case`, taglia, budget, genere) e la lista REALE dei prodotti trovati (`idx|ruolo|nome|genere|prezzo(+nota_stock)|risparmio|sconto|n_store(best_store)(|coupon:...)|titolo_offerta`).\n\n" +
        "REGOLE TASSATIVE:\n" +
        "1. 'summary' (2-3 frasi dense, autorevoli e concrete in italiano, max 360 caratteri):\n" +
        "   - Spiega brevemente PERCHÉ i top 2-3 modelli si adattano al 'use_case' esatto (es. per mezza maratona gara: piastra carbonio/nylon e schiuma PEBA/ZoomX/Lightstrike Pro), cita prezzi REALI, numero di store REALI (se c'è solo 1 store scrivi 'disponibile da [NomeStore]', MAI 'confrontato su 1 store'!) e risparmio reale (se presente `coupon:...` puoi citare lo sconto stimato con coupon).\n" +
        "   - SOLO se 'size' nei Filtri attivi è NON-null (es. '42.5'), puoi confermare che tutti i risultati hanno quella taglia in stock. Se 'size' è null, NON affermare MAI che una taglia (nemmeno 'user_profile_size_hint') sia disponibile su tutti i modelli!\n" +
        "   - Se 'size' è null e il best price ha '(1sz;multi=€XXX)', avvisa con trasparenza che il prezzo minimo è su una sola taglia residua e cita il prezzo con ampia disponibilità!\n" +
        "   - Se 'sort_by' è 'price_asc', evidenzia subito l'opzione più conveniente con il suo prezzo reale.\n" +
        (generationFallbackNote
          ? "   - NOTA IMPORTANTE: la versione numerica esatta richiesta dall'utente non è disponibile in stock: apri il summary chiarendo che quel modello esatto è esaurito e mostri le generazioni più vicine.\n"
          : "   - I prodotti in lista SONO risultati reali e disponibili: NON dire MAI che un prodotto non è disponibile!\n") +
        "   - NON citare MAI brand, modelli o prezzi assenti dalla lista.\n" +
        "   - VIETA categoricamente frasi robotiche o vuote: MAI scrivere 'Trova le migliori', 'Scopri', 'Offrono prestazioni elevate', 'Ideali per le gare', 'Attualmente,', 'Ecco una selezione', 'Per ogni esigenza', 'Per migliorare le tue prestazioni'.\n" +
        "2. 'sections' (2-3 sezioni se ci sono >= 5 prodotti; 1-2 sezioni se < 5):\n" +
        "   - Puoi RIORDINARE gli indici mettendo in testa alla Sezione 1 i modelli PIÙ ADATTI al 'use_case' (es. super-scarpe con piastra prima dei trainer su mezza maratona gara!).\n" +
        "   - Raggruppa SEMPRE per profilo tecnico/uso (es. 'Superscarpe con piastra carbonio' e 'Alternative veloci da gara', MAI per genere/prezzo/singolo brand se 'brand' è null).\n" +
        "   - Includi fino a 12-14 prodotti per sezione, zero duplicati, minimo 2 prodotti per sezione.\n" +
        "3. 'featured' (esattamente 2 schede contrastanti se N >= 2, altrimenti 1):\n" +
        "   - Scegli 2 modelli di riferimento di brand diversi (se 'brand' è null).\n" +
        "   - Per ciascuno scrivi 3 'highlights' CONCRETI (4-8 parole l'uno): (1) specifica tecnica reale del modello (es. schiuma/piastra/drop/sensore), (2) profilo atleta ideale, (3) vantaggio FitMatch reale (es. store confrontati se >1, venduto da [Store] se 1, risparmio €, coupon attivo, spedizione gratis, conferma taglia SOLO se 'size' != null).\n" +
        "   - VIETA ASSOLUTAMENTE bullet vuoti o generici come 'Design aerodinamico', 'Ottima reattività', 'Stabilità migliorata', 'Massima leggerezza', 'Tecnologia di ammortizzazione', 'Suola ad alta trazione', 'Ottima vestibilità', 'Comfort superiore', 'Stile versatile'!\n" +
        "4. 'follow_ups' (3 pillole brevi, 2-5 parole l'una, contestuali e NON ripetitive dei filtri già attivi):\n" +
        "   - Se 'size' è null usa es. 'Indosso taglia <user_profile_size_hint>' (o 'Mostrami la mia taglia'); suggerisci un budget sensato o un vincolo tecnico complementare ('Senza piastra in carbonio', 'Solo Uomo', 'Spedizione gratuita').\n\n" +
        "Rispondi SOLO con JSON valido:\n" +
        '{"summary":"...","sections":[{"title":"...","subtitle":"...","indices":[0,1]}],"featured":[{"index":0,"ideal_for":"...","highlights":["...","...","..."]}],"follow_ups":["...","...","..."]}';

      const userProfileContext = (preferredGender || userSports.length > 0 || userBrands.length > 0)
        ? {
            preferred_gender: preferredGender ?? undefined,
            user_sports: userSports.length > 0 ? userSports : undefined,
            user_brands: userBrands.length > 0 ? userBrands : undefined,
          }
        : undefined;

      // NEVER include preferred_size inside Filtri attivi (prevents Stage-2 LLM from claiming it is in stock for all models!)
      const activeFiltersSummary = {
        subject: effectiveSubjectQuery,
        use_case: useCase ?? undefined,
        brand,
        excluded_brands: excludedBrands.length > 0 ? excludedBrands : undefined,
        gender,
        size,
        max_price: maxPrice,
        min_price: minPrice,
        color: colorConstraint?.label ?? null,
        store: resolvedStore?.label ?? null,
        excluded_stores: excludedStores.length > 0 ? excludedStores.map((s) => s.label) : undefined,
        excluded_features: excludedFeatures.length > 0 ? excludedFeatures : undefined,
        sort_by: sortBy ?? undefined,
        free_shipping: freeShipping || undefined,
        on_sale: onSale || undefined,
        min_discount: minDiscount ?? undefined,
        features: activeFeatures.length > 0 ? activeFeatures : undefined,
        user_profile: userProfileContext,
        generation_fallback_note: generationFallbackNote ?? undefined,
      };

      const profileSizeFollowUpHint = (!size && effectivePreferredSize)
        ? `\nHint solo per follow_ups (NON è un filtro attivo, NON citare nel summary come disponibile!): user_profile_size_hint="${effectivePreferredSize}"`
        : "";

      const resolvedMerchHint = (hasResolvedModels && resolvedModelNames.length > 0)
        ? (resolvedModelOutOfStock
          ? `\nMODELLO IDENTIFICATO DALLA DESCRIZIONE UTENTE: ${resolvedModelNames.join(", ")}${modelResolution?.reasoning_it ? ` (${modelResolution.reasoning_it})` : ""}. Al momento NON è disponibile in stock nei negozi partner: apri il summary nominando subito il modello identificato e presentando le alternative reali trovate.`
          : `\nMODELLO IDENTIFICATO DALLA DESCRIZIONE UTENTE: ${resolvedModelNames.join(", ")}${modelResolution?.reasoning_it ? ` (${modelResolution.reasoning_it})` : ""}. Apri il summary confermando subito il nome esatto del modello identificato e citando i prezzi/store reali trovati.`)
        : "";

      const merchPrompt =
        `Query: "${q}"` +
        resolvedMerchHint +
        profileSizeFollowUpHint +
        (priorHistoryLines.length > 0 ? `\nCronologia:\n${priorHistoryLines.join("\n")}` : "") +
        `\nFiltri attivi: ${JSON.stringify(activeFiltersSummary)}` +
        `\nProdotti (${manifestIndices.length} su ${finalResults.length} totali):\n${compactCatalogLines}`;

      const merchJson = await callOpenRouterJSON({
        systemPrompt: merchSystemPrompt,
        userPrompt: merchPrompt,
        models: merchModels,
        temperature: 0.2,
        maxTokens: 750,
        title: "FitMatch Merchandiser",
        timeoutMs: 3_500,
        disableReasoning: true,
      });

      const fallback = buildSmartFallbackMerchandising({
        query: effectiveSubjectQuery,
        results: finalResults,
        roleById,
        productType,
        useCase,
        brand,
        maxPrice,
        gender,
        size,
        preferredSize: effectivePreferredSize,
        isExactModel,
        resolvedModelNames,
        resolvedModelOutOfStock,
      });

      if (merchJson) {
        // 1. Grounded summary with deterministic truthfulness sanitizer (zero false unavailability, zero fake size availability, zero "confrontate su 1 store")
        const rawLlmSummary = typeof merchJson.summary === "string" ? merchJson.summary.trim() : "";
        const sanitizeMerchText = (txt: string): string => {
          let out = txt
            .replace(/\bconfrontat([aeio])\s+su\s+1\s+store\b/gi, (_m, g) => `disponibil${g === "a" ? "e" : g === "o" ? "e" : "i"} su 1 store`)
            .replace(/\bconfronto\s+su\s+1\s+store\b/gi, "disponibile su 1 store");
          if (!size || usedUnverifiedSizeFallback) {
            out = out
              .split(/(?<=[.!?])\s+/)
              .filter((sent) => !/\b(?:(?:la\s+)?taglia\s+[a-z0-9.,/]+\s+(?:è|risulta|e['’])\s+disponibil|tutt[ei]\s+(?:i\s+modelli\s+|le\s+opzioni\s+)?(?:sono\s+)?disponibil[ei]\s+(?:in|nella)\s+taglia|disponibil[ei]\s+per\s+tutti\s+i\s+modelli\s+in\s+taglia)/i.test(sent))
              .join(" ")
              .trim();
          }
          return out.replace(/\s{2,}/g, " ").trim();
        };
        const llmSummary = sanitizeMerchText(rawLlmSummary);
        const hasFalseUnavailabilityClaim =
          !generationFallbackNote &&
          !sizeFallbackNote &&
          !colorFilteredNote &&
          finalResults.length > 0 &&
          (effectiveEntityTokens.length === 0 || finalResults.length >= 2) &&
          /\b(?:non\s+(?:è|e['’]|risulta(?:no)?|sono)\s+disponibil[ei]|non\s+ho\s+trovato\s+(?:il\s+modello|l['’]orologio|la\s+scarpa|il\s+prodotto)|nessuna\s+offerta\s+(?:attiva|disponibile)|modello\s+specifico\s+(?:cercato\s+)?non\b|non\s+ci\s+sono\s+(?:altre\s+varianti|offerte\s+attive))\b/i.test(llmSummary);
        const usedLlmSummary = llmSummary.length >= 25 && !hasFalseUnavailabilityClaim;
        summary = appendSummaryNotes(usedLlmSummary ? llmSummary : fallback.summary, usedLlmSummary);

        // 2. Validated disjoint curated sections (up to 14 items/section + rescue ALL unplaced products!)
        const rawSections = Array.isArray(merchJson.sections) ? merchJson.sections : [];
        const usedInSections = new Set<number>();
        const builtSections: CuratedSection[] = [];
        for (let sIdx = 0; sIdx < rawSections.length; sIdx++) {
          const sObj = rawSections[sIdx] as Record<string, unknown>;
          const title = String(sObj?.title ?? "").trim();
          const subtitle = String(sObj?.subtitle ?? "").trim();
          const indices = Array.isArray(sObj?.indices) ? sObj.indices : [];
          if (!title || indices.length === 0) continue;

          const secProds: MatchedProductOut[] = [];
          for (const rawI of indices) {
            const idx = Number(rawI);
            if (!Number.isInteger(idx) || idx < 0 || idx >= finalResults.length) continue;
            if (usedInSections.has(idx)) continue;
            usedInSections.add(idx);
            secProds.push(finalResults[idx]);
          }
          if (secProds.length > 0) {
            builtSections.push({
              id: `sec_ai_${sIdx}`,
              title,
              subtitle: subtitle || "Opzioni selezionate per la tua ricerca",
              products: secProds.slice(0, 14),
            });
          }
        }

        // Merge awkward 1-item sections into adjacent section when we have >= 4 products total
        if (builtSections.length > 1 && finalResults.length >= 4) {
          const consolidated: CuratedSection[] = [];
          for (const sec of builtSections) {
            if (sec.products.length === 1 && consolidated.length > 0) {
              consolidated[consolidated.length - 1].products.push(...sec.products);
            } else {
              consolidated.push(sec);
            }
          }
          if (consolidated.length > 1 && consolidated[0].products.length === 1) {
            consolidated[1].products.unshift(...consolidated[0].products);
            consolidated.shift();
          }
          builtSections.length = 0;
          builtSections.push(...consolidated);
        }

        // Rescue ALL remaining found products so Deep Dive NEVER silently drops half the catalog matches!
        if (builtSections.length > 0) {
          const warmRe = /\b(pile|fleece|felp[ae]|hoodie|therma[\s-]*fit|wolf\s*grid|wolf\s*tree|canwell|tuff|sweatshirt)\b/i;
          const warmSecIdx = productType === "long_sleeve_top"
            ? builtSections.findIndex((s) => /\b(cald|pile|fleece|therma|felp|fredd|invern)\b/i.test(`${s.title} ${s.subtitle}`))
            : -1;
          const overflowRemaining: MatchedProductOut[] = [];

          for (let idx = 0; idx < finalResults.length; idx++) {
            if (usedInSections.has(idx)) continue;
            const p = finalResults[idx];
            const role = roleById[p.id] ?? "primary";
            let targetSec: CuratedSection | null = null;

            if (productType === "long_sleeve_top") {
              if (warmRe.test(p.canonical_name)) {
                const candidate = warmSecIdx >= 0 ? builtSections[warmSecIdx] : builtSections[builtSections.length - 1];
                if (candidate.products.length < 14) targetSec = candidate;
              } else if (builtSections[0].products.length < 16) {
                targetSec = builtSections[0];
              }
            } else if (role === "primary" && builtSections[0].products.length < 14) {
              targetSec = builtSections[0];
            } else {
              const nonFirst = builtSections.slice(1).find((s) => s.products.length < 14);
              targetSec = nonFirst ?? (builtSections[0].products.length < 14 ? builtSections[0] : null);
            }

            if (targetSec) {
              targetSec.products.push(p);
              usedInSections.add(idx);
            } else {
              overflowRemaining.push(p);
              usedInSections.add(idx);
            }
          }

          if (overflowRemaining.length > 0 && builtSections.length < 4) {
            builtSections.push({
              id: "sec_more_matches",
              title: "Altre opzioni trovate",
              subtitle: "Altri modelli compatibili con la tua ricerca",
              products: overflowRemaining.slice(0, 12),
            });
          } else if (overflowRemaining.length > 0) {
            // Append remaining into last section up to 16 so nothing important is lost
            const lastSec = builtSections[builtSections.length - 1];
            for (const p of overflowRemaining) {
              if (lastSec.products.length >= 16) break;
              lastSec.products.push(p);
            }
          }

          // =========================================================================
          // DETERMINISTIC ZERO-HALLUCINATION & MULTI-BRAND MERCHANDISING GUARDRAILS
          // =========================================================================
          // 1. Scrub hallucinated brand names and internal jargon ("multi-brand") from section titles & subtitles
          for (const sec of builtSections) {
            sec.title = sec.title
              .replace(/\s*[-–·]?\s*\bmulti[\s-]*brand\b/gi, "")
              .replace(/\s{2,}/g, " ")
              .replace(/[-–:]\s*$/, "")
              .trim() || "Modelli selezionati";
            sec.subtitle = sec.subtitle
              .replace(/\bmulti[\s-]*brand\b/gi, "tra i migliori brand")
              .replace(/\s{2,}/g, " ")
              .trim();
            const secBrands = new Set(sec.products.map((p) => (p.brand ?? "").trim().toLowerCase()).filter(Boolean));
            for (const kb of KNOWN_BRANDS) {
              const kbLow = kb.toLowerCase();
              if (kbLow.length < 3 && kbLow !== "on") continue;
              const re = new RegExp(`\\b${kb.replace(/[.*+?^${}()|[\]\\]/g, "\\$&")}\\b`, "i");
              if (re.test(sec.title) && !secBrands.has(kbLow)) {
                sec.title = sec.title.replace(re, "").replace(/\s{2,}/g, " ").replace(/[-–]\s*$/, "").trim() || "Modelli selezionati";
              }
            }
          }

          // 2. On brandless searches without price_asc sort:
          //    - Never let an "Economiche / Fascia bassa" section outrank the flagship/recommended section!
          //    - Never let Section 1 lock to a single brand (e.g. "Orologi Garmin", "Scarpe Nike") when multiple brands exist!
          if (!brand && !sortBy && !isComparison && builtSections.length > 0) {
            const cheapTitleRe = /\b(economic[hoaie]+|fascia\s+bassa|low[\s-]*cost|convenient[ei]|budget)\b/i;
            if (builtSections.length >= 2 && cheapTitleRe.test(builtSections[0].title)) {
              const nonCheapIdx = builtSections.findIndex((s, i) => i > 0 && !cheapTitleRe.test(s.title) && s.id !== "sec_more_matches");
              if (nonCheapIdx > 0) {
                const [promoted] = builtSections.splice(nonCheapIdx, 1);
                builtSections.unshift(promoted);
              }
            }

            const allDistinctBrands = new Set(finalResults.slice(0, 18).map((p) => (p.brand ?? "").trim().toLowerCase()).filter(Boolean));
            const sec1Brands = new Set(builtSections[0].products.slice(0, 6).map((p) => (p.brand ?? "").trim().toLowerCase()).filter(Boolean));
            const sec1TitleNamesBrand = KNOWN_BRANDS.some((kb) =>
              kb.length >= 3 &&
              new RegExp(`\\b${kb.replace(/[.*+?^${}()|[\]\\]/g, "\\$&")}\\b`, "i").test(builtSections[0].title) &&
              !new RegExp(`\\b${kb.replace(/[.*+?^${}()|[\]\\]/g, "\\$&")}\\b`, "i").test(normalizedQ)
            );

            if (allDistinctBrands.size >= 2 && (sec1Brands.size < 2 || sec1TitleNamesBrand)) {
              // Rebuild Section 1 with our multi-brand interleaved top picks so users see top icons across brands immediately!
              const diverseTop = finalResults.slice(0, Math.min(12, finalResults.length));
              const diverseIds = new Set(diverseTop.map((p) => p.id));
              const restProds = finalResults.filter((p) => !diverseIds.has(p.id));
              const cleanMultiTitle = productType === "gps_watch"
                ? "I migliori orologi GPS"
                : productType === "padel_racket"
                ? "Racchette padel consigliate"
                : productType === "football_boots"
                ? "Scarpe da calcio consigliate"
                : productType === "shoes" || productType === "trail_shoes"
                ? "I modelli consigliati"
                : builtSections[0].title.replace(
                    new RegExp(`\\b(${KNOWN_BRANDS.filter((k) => k.length >= 3).map((k) => k.replace(/[.*+?^${}()|[\]\\]/g, "\\$&")).join("|")})\\b`, "gi"),
                    "",
                  ).replace(/\s{2,}/g, " ").trim() || "I migliori modelli";
              const rebuilt: CuratedSection[] = [{
                id: "sec_multi_top",
                title: cleanMultiTitle,
                subtitle: "I modelli più apprezzati confrontati nei negozi partner",
                products: diverseTop,
              }];
              if (restProds.length >= 2) {
                const sec2Meta = builtSections.find((s, i) => i > 0 && s.id !== "sec_more_matches");
                rebuilt.push({
                  id: "sec_multi_alt",
                  title: (sec2Meta?.title && !KNOWN_BRANDS.some((k) => k.length >= 3 && new RegExp(`\\b${k.replace(/[.*+?^${}()|[\]\\]/g, "\\$&")}\\b`, "i").test(sec2Meta.title)))
                    ? sec2Meta.title
                    : "Altre varianti e modelli",
                  subtitle: sec2Meta?.subtitle || "Alternative confrontate in tempo reale",
                  products: restProds.slice(0, 14),
                });
              }
              if (restProds.length > 14) {
                rebuilt.push({
                  id: "sec_more_matches",
                  title: "Altre opzioni trovate",
                  subtitle: "Altri modelli compatibili con la tua ricerca",
                  products: restProds.slice(14, 26),
                });
              }
              builtSections.length = 0;
              builtSections.push(...rebuilt);
            } else if (builtSections[0].products.length >= 4) {
              // Even when Section 1 contains >= 2 brands, deterministically round-robin interleave its leading cards
              // so the user NEVER sees 4 consecutive cards from the same brand (e.g. 4 Nikes before Adidas/Asics)!
              const s0 = builtSections[0].products;
              const buckets = new Map<string, MatchedProductOut[]>();
              const order: string[] = [];
              for (const p of s0) {
                const bk = (p.brand ?? p.canonical_name.split(/\s+/)[0] ?? "other").trim().toLowerCase();
                if (!buckets.has(bk)) {
                  buckets.set(bk, []);
                  order.push(bk);
                }
                buckets.get(bk)!.push(p);
              }
              if (order.length >= 2) {
                const interleaved: MatchedProductOut[] = [];
                while (interleaved.length < s0.length) {
                  let pushedAny = false;
                  for (const bk of order) {
                    const arr = buckets.get(bk)!;
                    if (arr.length > 0) {
                      interleaved.push(arr.shift()!);
                      pushedAny = true;
                    }
                  }
                  if (!pushedAny) break;
                }
                builtSections[0].products = interleaved;
              }
            }
          }

          curatedSections = builtSections.slice(0, 4);
        } else {
          curatedSections = fallback.sections;
        }

        // 3. Validated featured highlight cards with deterministic anti-cliché replacement
        const rawFeatured = Array.isArray(merchJson.featured) ? merchJson.featured : [];
        const seenFeatIdx = new Set<number>();
        const builtFeatured: FeaturedCardOut[] = [];
        const builtComp: ComparativeCardOut[] = [];
        for (const fRaw of rawFeatured) {
          if (!fRaw || typeof fRaw !== "object") continue;
          const fObj = fRaw as Record<string, unknown>;
          const idx = Number(fObj.index);
          if (!Number.isInteger(idx) || idx < 0 || idx >= finalResults.length || seenFeatIdx.has(idx)) continue;
          seenFeatIdx.add(idx);
          const prod = finalResults[idx];
          const llmHls = Array.isArray(fObj.highlights)
            ? fObj.highlights
                .map((h) => sanitizeMerchText(String(h ?? "").trim()))
                .filter((h) => h.length >= 4 && !isClicheHighlight(h, productType))
            : [];
          const hls = buildGroundedHighlights(prod, { size, usedUnverifiedSizeFallback, useCase, productType }, llmHls);
          builtFeatured.push({
            product: prod,
            badge_text: computeDiscountBadge(prod),
            highlights: hls,
          });
          builtComp.push({
            product: prod,
            model_name: prod.canonical_name,
            ideal_for: String(fObj.ideal_for ?? hls[0]).trim(),
            strengths: hls.slice(0, 2).join(" · "),
            section_title: "Confronto rapido",
          });
          if (builtFeatured.length >= 2) break;
        }

        featuredCards = builtFeatured.length > 0 ? builtFeatured : fallback.featuredCards;
        comparativeCards = builtComp.length > 0 ? builtComp : fallback.comparativeCards;

        // 4. Validated follow-up pills (drop redundant query echoes)
        const qCleanTokens = new Set(normalizedQ.toLowerCase().split(/\s+/).filter((t) => t.length >= 3));
        const llmFollowUps = Array.isArray(merchJson.follow_ups)
          ? merchJson.follow_ups
              .map((s) => String(s ?? "").trim())
              .filter((s) => {
                if (s.length < 3 || s.length > 46) return false;
                const sToks = s.toLowerCase().replace(/^solo\s+(modelli\s+)?/, "").split(/\s+/).filter((t) => t.length >= 3);
                if (sToks.length > 0 && sToks.every((t) => qCleanTokens.has(t))) return false;
                return true;
              })
              .slice(0, 3)
          : [];
        followUps = llmFollowUps.length >= 2 ? llmFollowUps : fallback.followUps;
      } else {
        summary = appendSummaryNotes(fallback.summary, false);
        curatedSections = fallback.sections;
        featuredCards = fallback.featuredCards;
        comparativeCards = fallback.comparativeCards;
        followUps = fallback.followUps;
      }

      emitStep?.({
        id: "curate",
        status: "done",
        title: `${curatedSections.length} ${curatedSections.length === 1 ? "sezione creata" : "sezioni create"}`,
        detail: curatedSections.map((s) => s.title).slice(0, 2).join(" · "),
        elapsed_ms: Date.now() - startedAt,
      });
    }

    // Reorder finalResults cleanly: preserve explicit sortBy order (e.g. "più economiche") across sections & results!
    if (sortBy) {
      const sortProdList = (list: MatchedProductOut[]) => {
        if (sortBy === "price_asc") {
          list.sort((a, b) => (a.best_price ?? 99999) - (b.best_price ?? 99999));
        } else if (sortBy === "price_desc") {
          list.sort((a, b) => (b.best_price ?? 0) - (a.best_price ?? 0));
        } else if (sortBy === "discount_desc") {
          const maxD = (p: MatchedProductOut) => Math.max(
            0,
            ...p.offers.map((o) => o.discount_pct ?? (o.original_price && o.original_price > o.price ? ((o.original_price - o.price) / o.original_price) * 100 : 0)),
          );
          list.sort((a, b) => maxD(b) - maxD(a) || (a.best_price ?? 99999) - (b.best_price ?? 99999));
        }
      };
      sortProdList(finalResults);
      for (const sec of curatedSections) sortProdList(sec.products);
      if (sortBy === "price_asc" && curatedSections.length > 1) {
        curatedSections.sort((a, b) => (a.products[0]?.best_price ?? 99999) - (b.products[0]?.best_price ?? 99999));
      } else if (sortBy === "price_desc" && curatedSections.length > 1) {
        curatedSections.sort((a, b) => (b.products[0]?.best_price ?? 0) - (a.products[0]?.best_price ?? 0));
      }
    } else if (curatedSections.length > 0) {
      const ordered: MatchedProductOut[] = [];
      const seenOrd = new Set<string>();
      for (const sec of curatedSections) {
        for (const p of sec.products) {
          if (!seenOrd.has(p.id)) {
            seenOrd.add(p.id);
            ordered.push(p);
          }
        }
      }
      for (const p of finalResults) {
        if (!seenOrd.has(p.id)) {
          seenOrd.add(p.id);
          ordered.push(p);
        }
      }
      finalResults = ordered;
    }

    // Post-Stage-2 deterministic guardrails (without sortBy):
    // 1. Protect exact requested generation numbers (e.g. "Ghost 16" above "Ghost 17"/"18") when present.
    // 2. Keep broad-stock footwear cards above single/2-pair fringe clearance leftovers when no size/gender was specified.
    if (!sortBy && !isComparison && finalResults.length > 1) {
      const explicitGenDigits = entityTokens.filter((t) => /^\d{1,4}(?:\.\d+)?$/.test(t));
      if (!broadeningFollowUp && explicitGenDigits.length > 0) {
        const matchesAllDigits = (p: MatchedProductOut): boolean => {
          const nm = p.canonical_name.toLowerCase();
          return explicitGenDigits.every((d) => new RegExp(`(?<!\\d)${d.replace(/\./g, "\\.")}(?!\\d)`, "i").test(nm));
        };
        const exactGen = finalResults.filter(matchesAllDigits);
        if (exactGen.length > 0 && exactGen.length < finalResults.length) {
          const restGen = finalResults.filter((p) => !matchesAllDigits(p));
          finalResults = [...exactGen, ...restGen];
        }
      }
      if (!size && (!gender || gender.toLowerCase() === "unisex") && productType != null && FOOTWEAR_PRODUCT_TYPES.has(productType)) {
        const isFringeOnlyCard = (p: MatchedProductOut): boolean =>
          p.broad_stock_best_price == null &&
          (p.best_offer_size_count ?? 0) >= 1 &&
          (p.best_offer_size_count ?? 0) <= 2 &&
          (p.distinct_store_count ?? p.offers.length) < 3;
        const usableCards = finalResults.filter((p) => !isFringeOnlyCard(p));
        const fringeCards = finalResults.filter(isFringeOnlyCard);
        if (usableCards.length > 0 && fringeCards.length > 0) {
          finalResults = [...usableCards, ...fringeCards];
        }
      }
    }

    // Protect resolved descriptive model hits at top of results & Section 1 when Stage-2 ran without sortBy
    if (!sortBy && hasResolvedModels && modelResolution && resolvedHitsCount > 0 && finalResults.length > 1) {
      const isResolvedHit = (p: MatchedProductOut) => matchesResolvedModel(p, modelResolution!.models).matched;
      const topHits = finalResults.filter(isResolvedHit);
      const restHits = finalResults.filter((p) => !isResolvedHit(p));
      if (topHits.length > 0 && restHits.length > 0) {
        finalResults = [...topHits, ...restHits];
      }
      if (curatedSections.length > 0) {
        const firstHits = curatedSections[0].products.filter(isResolvedHit);
        const firstRest = curatedSections[0].products.filter((p) => !isResolvedHit(p));
        if (firstHits.length > 0) {
          curatedSections[0].products = [...firstHits, ...firstRest];
        }
      }
    }

    const spotlight = featuredCards[0] ?? null;
    const isDeepDive = forceDeepDiveFromWebAlternatives || (autoRoute !== "classic" && mode !== "classic");

    const intentObj = {
      raw_query: q,
      search_mode: isDeepDive ? "deep_dive" : "classic",
      is_deep_dive: isDeepDive,
      target_keywords: primaryFallbackTerms,
      brand,
      category,
      gender,
      store: resolvedStore?.label ?? effectiveStore ?? null,
      max_price: maxPrice,
      min_price: minPrice,
      size,
      features: activeFeatures,
      explanation: summary,
      source: (llmPlan || hasResolvedModels)
        ? "supabase_edge_v3_shop"
        : fastPath.skipStage1
        ? "supabase_edge_v3_fast"
        : "supabase_edge_v3_heuristic",
      is_off_topic: false,
      is_unsafe: false,
      is_conversational_advice: isPureQA,
    };

    const resolvedCommonEntityTokens: string[] = (() => {
      if (!hasResolvedModels || !modelResolution || modelResolution.models.length === 0) {
        return entityTokens;
      }
      const sets = modelResolution.models.map((m) => new Set(m.core_tokens));
      const shared = modelResolution.models[0].core_tokens.filter((t) => sets.every((s) => s.has(t)));
      return shared.length > 0 ? shared.slice(0, 3) : modelResolution.models[0].core_tokens.slice(0, 3);
    })();
    const subjectForContext = (hasResolvedModels && resolvedModelNames.length > 0 && !resolvedModelOutOfStock)
      ? resolvedModelNames[0]
      : effectiveSubjectQuery;

    const recommendedFromShown = (hasResolvedModels && resolvedModelNames.length > 0 && resolvedHitsCount === 0)
      ? resolvedModelNames
      : finalResults.slice(0, 4).map((p) => p.canonical_name).filter(Boolean);
    const resolvedSubQueriesForState = (() => {
      if (isProceedMultiModel && proceedModels.selectedModels.length >= 2 && finalResults.length > 0) {
        const seenModelTerm = new Set<string>();
        const refreshed: Array<{ label: string; terms: string[]; role: "primary" | "variant" | "complementary" }> = [];
        for (const p of finalResults) {
          const baseName = p.canonical_name.replace(/\s*\((?:Uomo|Donna|Unisex|Junior)\)\s*$/i, "").trim();
          const key = baseName.toLowerCase().split(/\s+/).slice(0, 3).join(" ");
          if (!key || seenModelTerm.has(key)) continue;
          seenModelTerm.add(key);
          refreshed.push({ label: baseName, terms: [key], role: "primary" });
          if (refreshed.length >= 3) break;
        }
        if (refreshed.length > 0) return refreshed;
      }
      return plannedSubQueries
        .filter((sq) => !sq.browseOnly && sq.terms.length > 0)
        .slice(0, 3)
        .map((sq) => ({ label: sq.label, terms: sq.terms, role: sq.role }));
    })();
    const contextStateObj: Record<string, unknown> = {
      subject_query: subjectForContext,
      last_query: normalizedQ,
      last_keywords: primaryFallbackTerms,
      entity_tokens: resolvedCommonEntityTokens,
      product_type: productType,
      use_case: useCase,
      semantic_query: effectiveSemanticQuery,
      last_sub_queries: resolvedSubQueriesForState,
      brand,
      excluded_brands: excludedBrands,
      sub_brand: effectiveSubBrand ? effectiveSubBrand[1] : null,
      category,
      gender,
      max_price: maxPrice,
      min_price: minPrice,
      size,
      sizes,
      color: colorConstraint?.key ?? null,
      store: resolvedStore?.id ?? null,
      excluded_stores: excludedStoreIds,
      excluded_features: excludedFeatures,
      sort_by: sortBy,
      free_shipping: freeShipping,
      on_sale: onSale,
      min_discount: minDiscount,
      features: activeFeatures,
      recommended_models: recommendedFromShown,
      last_response_kind: isDeepDive ? "agent_shopping" : "classic",
    };

    const hasMoreResults = finalResults.length > 0 &&
      !isPureQA &&
      !isExactModel &&
      !isComparison &&
      (multiRes.hasMore || finalResults.length >= Math.min(totalLimitRequested, 30));

    const cacheableResponse = {
      search_mode: isDeepDive ? "deep_dive" : "classic",
      is_deep_dive: isDeepDive,
      is_conversational_advice: isPureQA,
      conversational_header: header,
      conversational_summary: summary,
      searched_queries: searchedQueries,
      curated_sections: curatedSections,
      comparative_cards: isComparison ? comparativeCards : [],
      featured_cards: featuredCards,
      spotlight,
      follow_up_suggestions: followUps,
      web_sources: webSources,
      used_web_search: usedWebSearch,
      recommended_models: recommendedFromShown,
      intent: intentObj,
      chips,
      total_found: finalResults.length,
      has_more: hasMoreResults,
      context_state: contextStateObj,
      results: finalResults,
      is_off_topic: false,
      is_unsafe: false,
    };

    let savedIds: { session_id: string; turn_id: string } | null = null;
    if (sessionId || deviceId || userId) {
      savedIds = await saveChatTurn(supabase, {
        sessionId,
        deviceId,
        userId,
        chatType: "smart_search",
        query: q,
        isFollowUp,
        payload: {
          conversational_header: header,
          conversational_summary: summary,
          is_conversational_advice: isPureQA,
          intent: intentObj,
          chips,
          results: finalResults,
          curated_sections: curatedSections,
          comparative_cards: isComparison ? comparativeCards : [],
          featured_cards: featuredCards,
          searched_queries: searchedQueries,
          spotlight,
          follow_up_suggestions: followUps,
          web_sources: webSources,
          used_web_search: usedWebSearch,
          is_off_topic: false,
          is_unsafe: false,
        },
        contextState: contextStateObj,
        userImageUrl,
      });
    }

    // Store in server-side cache when eligible and backed by LLM plan, model resolution, OR verified fast-path results
    if (isCacheEligible && cacheKey && (llmPlan || hasResolvedModels || (fastPath.skipStage1 && finalResults.length > 0)) && !(finalResults.length === 0 && hadRpcError) && !generationFallbackUsed) {
      try {
        const ttlMs = finalResults.length > 0 ? CACHE_TTL_RESULTS_MS : CACHE_TTL_EMPTY_MS;
        const now = Date.now();
        await supabase.from("smart_search_cache").upsert({
          cache_key: cacheKey,
          payload: cacheableResponse,
          context_state: contextStateObj,
          created_at: new Date(now).toISOString(),
          expires_at: new Date(now + ttlMs).toISOString(),
          hit_count: 0,
        }, { onConflict: "cache_key" });

        // Opportunistic expired row cleanup (5% of writes)
        if (Math.random() < 0.05) {
          const cleanup = Promise.resolve(
            supabase
              .from("smart_search_cache")
              .delete()
              .lt("expires_at", new Date(now).toISOString()),
          ).catch(() => {});
          (globalThis as { EdgeRuntime?: { waitUntil?: (p: Promise<unknown>) => void } })
            .EdgeRuntime?.waitUntil?.(cleanup);
        }
      } catch {
        // Non-blocking: never fail search response if cache write fails
      }
    }

    return {
      ...cacheableResponse,
      session_id: savedIds?.session_id ?? sessionId ?? null,
      turn_id: savedIds?.turn_id ?? null,
      user_image_url: userImageUrl ?? null,
      cache_hit: false,
    };
  };

  if (!wantsStream) {
    try {
      const result = await execute();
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
        const result = await execute(
          (step) => send({ type: "step", ...step }),
          (partial) => send({ type: "products", elapsed_ms: Date.now() - started, data: partial }),
        );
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
