import { callOpenRouterJSON, resolveStoreById } from "../catalog.ts";
import type {
  SearchV2Gender,
  SearchV2Intent,
  SearchV2IntentType,
  SearchV2RequestParams,
  SearchV2SortBy,
} from "./types.ts";

export interface HistoryTurnSummary {
  query: string;
  summary: string | null;
  shown_products: Array<{ name: string; price: number | null; brand: string | null; gender: string | null }>;
  intent?: Record<string, unknown> | null;
}

const VALID_INTENT_TYPES = new Set<SearchV2IntentType>([
  "product_search",
  "refinement",
  "correction",
  "comparison",
  "advice_qa",
  "off_topic",
]);

const VALID_GENDERS = new Set<SearchV2Gender>(["Uomo", "Donna", "Unisex", "Junior"]);
const VALID_SORT_BY = new Set<SearchV2SortBy>(["price_asc", "price_desc", "discount_desc"]);

// Minimal safety guardrail for obviously unsafe requests only.
// General off-topic detection is delegated to the LLM intent parser!
const UNSAFE_RE = /\b(come\s+(?:costruire|fare)\s+una\s+bomba|suicidio|autolesionismo|armi\s+illegal|droga\s+pesante|pedopornograf)/i;

export function checkSafetyGuardrail(rawQuery: string): { isUnsafe: boolean; reason: string | null } {
  if (UNSAFE_RE.test(rawQuery)) {
    return {
      isUnsafe: true,
      reason: "Non posso aiutarti con questa richiesta. Chiedimi qualsiasi prodotto sportivo o tecnico!",
    };
  }
  return { isUnsafe: false, reason: null };
}

function asCleanString(v: unknown, maxLen = 140): string | null {
  if (typeof v !== "string") return null;
  const trimmed = v.replace(/\s+/g, " ").trim();
  if (!trimmed) return null;
  return trimmed.slice(0, maxLen);
}

function asStringArray(v: unknown, maxItems = 8, maxLen = 80): string[] {
  if (!Array.isArray(v)) return [];
  const out: string[] = [];
  const seen = new Set<string>();
  for (const item of v) {
    const s = asCleanString(item, maxLen);
    if (!s) continue;
    const key = s.toLowerCase();
    if (seen.has(key)) continue;
    seen.add(key);
    out.push(s);
    if (out.length >= maxItems) break;
  }
  return out;
}

function asPositiveNumber(v: unknown): number | null {
  if (v == null || v === "") return null;
  const n = typeof v === "number" ? v : Number(String(v).replace(",", "."));
  return Number.isFinite(n) && n > 0 ? n : null;
}

function normalizeGender(v: unknown): SearchV2Gender | null {
  const s = asCleanString(v, 24)?.toLowerCase() ?? "";
  if (!s) return null;
  if (s === "uomo" || s === "men" || s === "man" || s === "male") return "Uomo";
  if (s === "donna" || s === "women" || s === "woman" || s === "female") return "Donna";
  if (s === "unisex") return "Unisex";
  if (s === "junior" || s === "bambino" || s === "bambina" || s === "kids" || s === "kid") return "Junior";
  return null;
}

function buildIntentSystemPrompt(): string {
  return [
    "Sei l'Intent Parser di FitMatch, un motore di ricerca e comparazione prezzi per abbigliamento, calzature e attrezzatura SPORTIVA in italiano (35 negozi italiani/europei).",
    "Analizza la query corrente dell'utente insieme allo storico della conversazione e restituisci SOLO un oggetto JSON valido.",
    "",
    "REGOLE CRITICHE DI COMPRENSIONE (NESSUNA REGOLA HARDCODED, USA RAGIONAMENTO CONTESTUALE):",
    "1. DISAMBIGUAZIONE PAROLE POLISEMICHE IN ITALIANO:",
    "   - 'cuffia' / 'cuffie': se c'è contesto piscina, nuoto, silicone, latex, bagno, testa, capelli, coprire la testa -> CUFFIA DA NUOTO/PISCINA ('swimming cap'), e metti ['cuffie audio', 'auricolari', 'bluetooth', 'conduzione ossea', 'shokz', 'serie sterzo'] in negative_concepts!",
    "   - 'cuffie' / 'auricolari' con contesto musica, corsa, running, conduzione ossea, bluetooth, sport, shokz -> CUFFIE AUDIO SPORTIVE ('sport headphones'), e metti ['cuffia nuoto', 'piscina', 'silicone', 'serie sterzo'] in negative_concepts!",
    "   - 'cuffia' con contesto bici, sterzo, is42, cuscinetto -> serie sterzo bici ('bike headset').",
    "   - 'fascia cardio' / 'toracica' / 'hrm' -> sensore battito cardiaco (metti ['fascia testa', 'headband'] in negative_concepts).",
    "   - 'fascia testa' / 'sudore' / 'fronte' -> fascia sportiva copritesta (metti ['fascia cardio', 'hrm', 'toracica'] in negative_concepts).",
    "   - 'occhialini' / 'piscina' / 'nuoto' -> occhialini da nuoto (metti ['occhiali da sole', 'ciclismo', 'prizm'] in negative_concepts).",
    "   - 'guanti palestra' / 'fitness' / 'pesi' -> guanti allenamento (metti ['sci', 'portiere', 'ciclismo', 'inverno'] in negative_concepts).",
    "   - Ragiona nello stesso modo per QUALSIASI altra parola ambigua.",
    "",
    "2. GESTIONE CORREZIONI MULTI-TURNO (intent_type = 'correction'):",
    "   - Se l'utente corregge il risultato precedente (es. 'intendo...', 'no, volevo...', 'per coprire la testa', 'non quelle', 'non audio', 'sbagliato'),",
    "     a) Recupera lo sport/contesto originario dai turni precedenti (es. se il primo turno era 'Cuffia per la piscina uomo', MANTIENI 'piscina'/'nuoto' in search_subject_it, lexical_queries e semantic_query -> 'cuffia piscina', 'cuffia nuoto', 'swim cap', NON cappelli da sole/spiaggia o berretti generici!).",
    "     b) Metti in negative_concepts il tipo di prodotti mostrati erroneamente nel turno precedente (es. se prima erano uscite 'Shokz Openrun' o scarpe, escludile!).",
    "     c) NON ereditare brand/modelli/categorie sbagliati dal turno precedente.",
    "",
    "3. ZERO ALLUCINAZIONI:",
    "   - NON inventare nomi di modelli specifici (es. NON scrivere 'Novablast 5', 'Shokz', 'Pegasus 41') in lexical_queries se l'utente ha chiesto una categoria o un concetto generico!",
    "   - lexical_queries deve contenere 2-4 query brevi e realistiche IT/EN che corrispondano ai titoli dei prodotti nel DB (es. ['cuffia piscina', 'cuffia nuoto', 'swim cap', 'cuffia silicone']).",
    "",
    "4. ACCESSORI, GENERE E TAGLIE (RIGOROSO!):",
    "   - Imposta gender_is_soft_for_accessories = true per accessori/attrezzatura spesso etichettati Unisex (cuffie piscina, cuffie audio, occhialini, occhiali, borracce, zaini, gilet trail, orologi GPS, ciclocomputer, fasce cardio, fasce testa, guanti, calze, racchette, palloni, tappetini, nutrizione).",
    "   - Imposta gender_is_soft_for_accessories = false per scarpe e abbigliamento principale (maglie, pantaloncini, leggings, giacche, felpe, costumi, scarpini).",
    "   - TAGLIA ('size'/'sizes'): imposta SOLO se l'utente ha scritto ESPLICITAMENTE una taglia vestiario/calzature nella query (es. 'taglia S', 'tg M', '43', '42.5') o se c'è un filtro UI attivo. NON inventare MAI taglie! NON mettere capacità/volumi/pesi/misure prodotto (500ml, 1L, 100g, 42mm, 12L) in 'size' — mettili in lexical_queries!",
    "   - GENERE ('gender'): imposta SOLO se l'utente ha scritto ESPLICITAMENTE uomo/donna/bambino/junior nella query (o lo mantiene da un turno precedente di refinement). NON impostare MAI 'Unisex' come filtro a meno che l'utente non abbia scritto letteralmente 'unisex'!",
    "",
    "5. REFUSI, ABBREVIAZIONI E MODELLI ESATTI:",
    "   - Se la query contiene un probabile refuso di tastiera vicino a un brand (es. 'Adidas be army' -> 'Adidas bw army', 'Nike pegsus' -> 'Nike pegasus', 'Asics novabast' -> 'Asics novablast'), CORREGGI il refuso nel modello reale, imposta is_exact_model_query = true e specific_model_tokens coerenti (es. ['bw', 'army']), e NON scartare MAI i token del modello ripiegando su un generico 'scarpe Adidas'!",
    "   - Per capi con sigle retail comuni (es. 'long sleeve'), includi in lexical_queries sia l'inglese che l'italiano e l'abbreviazione retail (es. ['nike acg long sleeve', 'nike acg manica lunga', 'nike acg ls']).",
    "   - Se l'utente chiede un modello/SKU preciso (es. 'Nike Pegasus 41', 'Adidas BW Army', 'Garmin Forerunner 265', 'Scarpe NASA Turbo 9000'), imposta is_exact_model_query = true e popola specific_model_tokens con i token distintivi del modello.",
    "   - Per query generiche o descrittive lascia is_exact_model_query = false e specific_model_tokens = [].",
    "",
    "6. CONFRONTI, Q&A, OFF-TOPIC:",
    "   - 'X vs Y' / 'confronto tra X e Y' -> intent_type = 'comparison', comparison_models = ['X', 'Y'], needs_catalog = true.",
    "   - Domanda puramente teorica senza richiesta di prodotti da comprare ('che differenza c'è tra drop 4 e 10mm?', 'come lavare le scarpe da trail?') -> intent_type = 'advice_qa', needs_catalog = false.",
    "   - Richiesta chiaramente non sportiva (ricette cucina, politica, meteo, compiti scolastici, film, programmazione) -> intent_type = 'off_topic', needs_catalog = false, off_topic_reason in italiano.",
    "",
    "SCHEMA JSON ESATTO DA RESTITUIRE:",
    "{",
    '  "intent_type": "product_search"|"refinement"|"correction"|"comparison"|"advice_qa"|"off_topic",',
    '  "needs_catalog": true|false,',
    '  "search_subject_it": "descrizione chiara del prodotto cercato in italiano",',
    '  "search_subject_en": "clear English equivalent product concept",',
    '  "lexical_queries": ["2-4 brevi query IT/EN per titoli prodotto DB"],',
    '  "semantic_query": "descrizione bilingue concisa per embedding search",',
    '  "negative_concepts": ["termini/prodotti da escludere"],',
    '  "brand": "Nome brand o null",',
    '  "excluded_brands": [],',
    '  "store": "nome negozio richiesto o null",',
    '  "excluded_stores": [],',
    '  "gender": "Uomo"|"Donna"|"Unisex"|"Junior"|null,',
    '  "gender_is_soft_for_accessories": true|false,',
    '  "max_price": number|null,',
    '  "min_price": number|null,',
    '  "size": "string|null",',
    '  "sizes": [],',
    '  "color": "colore in italiano o null",',
    '  "free_shipping": true|false,',
    '  "on_sale": true|false,',
    '  "min_discount": number|null,',
    '  "sort_by": "price_asc"|"price_desc"|"discount_desc"|null,',
    '  "comparison_models": [],',
    '  "specific_model_tokens": [],',
    '  "is_exact_model_query": true|false,',
    '  "reset_filters": true|false,',
    '  "off_topic_reason": "string|null"',
    "}",
  ].join("\n");
}

function buildIntentUserPrompt(
  params: SearchV2RequestParams,
  recentTurns: HistoryTurnSummary[],
  priorContext: Record<string, unknown> | null,
): string {
  const parts: string[] = [];

  parts.push(`QUERY UTENTE CORRENTE: "${params.q}"`);

  if (params.contextQuery?.trim()) {
    parts.push(`CONTESTO PRECEDENTE (context_query): "${params.contextQuery.trim()}"`);
  }

  if (recentTurns.length > 0) {
    const histLines = recentTurns.slice(-4).map((t, idx) => {
      const prods = t.shown_products.slice(0, 4).map((p) => p.name).join(", ");
      return `Turno ${idx + 1}: "${t.query}" -> mostrati: [${prods || "nessuno"}]`;
    });
    parts.push(`STORICO CONVERSAZIONE:\n${histLines.join("\n")}`);
  }

  if (priorContext && Object.keys(priorContext).length > 0) {
    const compactPrior = {
      subject: priorContext.subject_query ?? null,
      brand: priorContext.brand ?? null,
      gender: priorContext.gender ?? null,
      max_price: priorContext.max_price ?? null,
      size: priorContext.size ?? null,
      store: priorContext.store ?? null,
      recommended_models: Array.isArray(priorContext.recommended_models)
        ? priorContext.recommended_models.slice(0, 5)
        : [],
    };
    parts.push(`STATO FILTRI PRECEDENTE: ${JSON.stringify(compactPrior)}`);
  }

  const uiFilters: Record<string, unknown> = {};
  if (params.maxPriceParam) uiFilters.max_price = params.maxPriceParam;
  if (params.sizeParam && params.sizeParam !== "Tutte") uiFilters.size = params.sizeParam;
  if (params.storeParam && params.storeParam !== "Tutti") uiFilters.store = params.storeParam;
  if (params.categoryParam && params.categoryParam !== "all" && params.categoryParam !== "tutti") {
    uiFilters.category = params.categoryParam;
  }
  if (Object.keys(uiFilters).length > 0) {
    parts.push(`FILTRI UI ATTIVI: ${JSON.stringify(uiFilters)}`);
  }

  // Do NOT pass preferred_gender / preferred_size to the intent parser LLM:
  // they are soft ranking boosts in the retriever, NEVER hard filters!
  if (params.userSports.length > 0) {
    parts.push(`SPORT PREFERITI (solo contesto morbido): ${JSON.stringify(params.userSports.slice(0, 5))}`);
  }

  return parts.join("\n\n");
}

function buildFallbackIntent(params: SearchV2RequestParams): SearchV2Intent {
  const q = params.q.trim();
  const qLow = q.toLowerCase();
  const tokens = qLow
    .replace(/[^a-z0-9àèéìòù\s]+/g, " ")
    .split(/\s+/)
    .filter((t) => t.length >= 3 && !["per", "con", "senza", "una", "uno", "del", "della", "delle", "degli", "sotto", "sopra", "euro"].includes(t));

  let maxPrice: number | null = asPositiveNumber(params.maxPriceParam);
  const priceMatch = qLow.match(/(?:sotto|meno\s+di|max|massimo|fino\s+a)\s*(?:i\s+)?€?\s*(\d{2,4})/);
  if (priceMatch && !maxPrice) maxPrice = Number(priceMatch[1]);

  let size: string | null = params.sizeParam && params.sizeParam !== "Tutte" ? params.sizeParam : null;
  const sizeMatch = qLow.match(/(?:taglia|numero|misura|tg\.?)\s*([0-9]{2}(?:[.,]5)?|xs|s|m|l|xl|xxl)\b/);
  if (sizeMatch && !size) size = sizeMatch[1].replace(",", ".").toUpperCase();

  let gender: SearchV2Gender | null = null;
  if (/\b(uomo|uomini|men)\b/.test(qLow)) gender = "Uomo";
  else if (/\b(donna|donne|women)\b/.test(qLow)) gender = "Donna";
  else if (/\b(bambin[oaie]|junior|kids)\b/.test(qLow)) gender = "Junior";

  const resolvedStore = params.storeParam && params.storeParam !== "Tutti"
    ? (resolveStoreById(params.storeParam)?.id ?? params.storeParam.toLowerCase())
    : null;

  return {
    intent_type: "product_search",
    needs_catalog: true,
    search_subject_it: q,
    search_subject_en: q,
    lexical_queries: [q, tokens.slice(0, 3).join(" ")].filter((s) => s.length >= 2),
    semantic_query: q,
    negative_concepts: [],
    brand: null,
    excluded_brands: [],
    store: resolvedStore,
    excluded_stores: [],
    gender,
    gender_is_soft_for_accessories: false,
    max_price: maxPrice,
    min_price: null,
    size,
    sizes: size ? [size] : [],
    color: null,
    free_shipping: /\bspedizione\s+grat/i.test(qLow),
    on_sale: /\b(scont[oi]|sald[oi]|offert[ae])\b/i.test(qLow),
    min_discount: null,
    sort_by: /\b(pi[uù]\s+economi|prezzo\s+(?:pi[uù]\s+)?basso)\b/i.test(qLow)
      ? "price_asc"
      : (/\b(sconto\s+maggiore|pi[uù]\s+scontat)\b/i.test(qLow) ? "discount_desc" : null),
    comparison_models: [],
    specific_model_tokens: [],
    is_exact_model_query: false,
    reset_filters: false,
    off_topic_reason: null,
    parser_source: "fallback",
  };
}

export function normalizeParsedIntent(
  raw: Record<string, unknown>,
  params: SearchV2RequestParams,
): SearchV2Intent {
  const rawType = asCleanString(raw.intent_type, 30)?.toLowerCase() as SearchV2IntentType | undefined;
  const intentType: SearchV2IntentType = rawType && VALID_INTENT_TYPES.has(rawType) ? rawType : "product_search";
  const resetFilters = Boolean(raw.reset_filters);

  const subjectIt = asCleanString(raw.search_subject_it, 160) ?? params.q.trim();
  const subjectEn = asCleanString(raw.search_subject_en, 160) ?? subjectIt;

  let lexicalQueries = asStringArray(raw.lexical_queries, 5, 70);
  if (lexicalQueries.length === 0 && subjectIt.length >= 2) {
    lexicalQueries = [subjectIt];
    if (subjectEn.toLowerCase() !== subjectIt.toLowerCase()) lexicalQueries.push(subjectEn);
  }

  const semanticQuery = asCleanString(raw.semantic_query, 240) ?? `${subjectIt} ${subjectEn}`.trim();
  const negativeConcepts = asStringArray(raw.negative_concepts, 12, 50).map((s) => s.toLowerCase());

  const brand = asCleanString(raw.brand, 60);
  const excludedBrands = asStringArray(raw.excluded_brands, 8, 50);

  const rawStore = asCleanString(raw.store, 60) ??
    (!resetFilters && params.storeParam && params.storeParam !== "Tutti" ? params.storeParam : null);
  const store = rawStore ? (resolveStoreById(rawStore)?.id ?? rawStore.toLowerCase()) : null;

  const excludedStores = asStringArray(raw.excluded_stores, 8, 50)
    .map((s) => resolveStoreById(s)?.id ?? s.toLowerCase());

  const llmMaxPrice = asPositiveNumber(raw.max_price);
  const uiMaxPrice = !resetFilters ? asPositiveNumber(params.maxPriceParam) : null;
  const maxPrice = llmMaxPrice ?? uiMaxPrice;
  const minPrice = asPositiveNumber(raw.min_price);

  const queryTextForGuards = (intentType === "refinement" || intentType === "correction")
    ? `${params.q} ${params.contextQuery ?? ""}`
    : params.q;
  const qGuardLow = queryTextForGuards.toLowerCase();

  const isDimensionOrVolume = (s: string) =>
    /^\d+(?:[.,]\d+)?\s*(?:ml|cl|dl|l|lt|oz|g|gr|kg|mg|mm|cm|m|w|mah|gb)$/i.test(s.trim());
  const hasExplicitSizeKeyword = /\b(?:taglia|tg\.?|numero|num\.?|misura|size)\b/i.test(qGuardLow);
  const isSizeExplicitlyMentioned = (rawSize: string): boolean => {
    const s = rawSize.trim().toLowerCase().replace(",", ".");
    if (!s || isDimensionOrVolume(s)) return false;
    const escaped = s.replace(/[.*+?^${}()|[\]\\]/g, "\\$&");
    // Single-letter apparel sizes (S/M/L) REQUIRE an explicit keyword ("taglia S", "tg M", "size L")
    // so "long sleeve" or "ls" never turn into Taglia S!
    if (/^(?:s|m|l)$/.test(s)) {
      return hasExplicitSizeKeyword && new RegExp(`(?:taglia|tg\\.?|size)\\s+${escaped}(?![a-z0-9])`, "i").test(qGuardLow);
    }
    // Multi-char apparel sizes (XS, XL, XXL, 2XL, 3XL, XXS)
    if (/^(?:xxs|xs|xl|xxl|xxxl|2xl|3xl|2xs)$/.test(s)) {
      return new RegExp(`(?<![a-z0-9])${escaped}(?![a-z0-9])`, "i").test(qGuardLow);
    }
    // Numeric footwear/apparel sizes (34..52 optionally .5)
    const numVal = Number(s);
    if (Number.isFinite(numVal) && numVal >= 34 && numVal <= 52) {
      return new RegExp(`(?<![0-9])${escaped.replace("\\.", "[.,]")}(?![0-9])`, "i").test(qGuardLow);
    }
    return hasExplicitSizeKeyword && qGuardLow.includes(s);
  };

  const isGenderExplicitlyMentioned = (g: SearchV2Gender): boolean => {
    switch (g) {
      case "Unisex":
        return /\bunisex\b/i.test(qGuardLow);
      case "Uomo":
        return /\b(?:uomo|uomini|men|mens|man|male|maschil[ei]|herren|homme)\b/i.test(qGuardLow);
      case "Donna":
        return /\b(?:donna|donne|women|womens|woman|wmns|female|femminil[ei]|damen|femme)\b/i.test(qGuardLow);
      case "Junior":
        return /\b(?:bambin[oaie]|junior|jr\.?|kids?|ragazz[oaie])\b/i.test(qGuardLow);
    }
  };

  const rawLlmSize = asCleanString(raw.size, 20);
  const llmSize = rawLlmSize && isSizeExplicitlyMentioned(rawLlmSize) ? rawLlmSize : null;
  const uiSize = !resetFilters && params.sizeParam && params.sizeParam !== "Tutte" ? params.sizeParam.trim() : null;
  const sizes = asStringArray(raw.sizes, 6, 20).filter((s) => isSizeExplicitlyMentioned(s));
  const finalSize = llmSize ?? uiSize ?? sizes[0] ?? null;
  const finalSizes = sizes.length > 0 ? sizes : (finalSize ? [finalSize] : []);

  const llmSort = asCleanString(raw.sort_by, 24)?.toLowerCase() as SearchV2SortBy | undefined;
  const sortBy: SearchV2SortBy | null = llmSort && VALID_SORT_BY.has(llmSort) ? llmSort : null;

  const comparisonModels = asStringArray(raw.comparison_models, 4, 80);
  const specificModelTokens = asStringArray(raw.specific_model_tokens, 6, 30)
    .map((s) => s.toLowerCase());

  const isExact = Boolean(raw.is_exact_model_query) && specificModelTokens.length > 0;
  const rawGender = normalizeGender(raw.gender);
  const gender: SearchV2Gender | null = rawGender && isGenderExplicitlyMentioned(rawGender) ? rawGender : null;
  const needsCatalog = intentType === "off_topic"
    ? false
    : (intentType === "advice_qa" ? Boolean(raw.needs_catalog) : true);

  return {
    intent_type: intentType,
    needs_catalog: needsCatalog,
    search_subject_it: subjectIt,
    search_subject_en: subjectEn,
    lexical_queries: lexicalQueries,
    semantic_query: semanticQuery,
    negative_concepts: negativeConcepts,
    brand,
    excluded_brands: excludedBrands,
    store,
    excluded_stores: excludedStores,
    gender,
    gender_is_soft_for_accessories: Boolean(raw.gender_is_soft_for_accessories),
    max_price: maxPrice,
    min_price: minPrice,
    size: finalSize,
    sizes: finalSizes,
    color: asCleanString(raw.color, 30)?.toLowerCase() ?? null,
    free_shipping: Boolean(raw.free_shipping),
    on_sale: Boolean(raw.on_sale),
    min_discount: asPositiveNumber(raw.min_discount),
    sort_by: sortBy,
    comparison_models: comparisonModels,
    specific_model_tokens: specificModelTokens,
    is_exact_model_query: isExact,
    reset_filters: resetFilters,
    off_topic_reason: asCleanString(raw.off_topic_reason, 220),
    parser_source: "llm",
  };
}

export async function parseIntentV2(
  params: SearchV2RequestParams,
  recentTurns: HistoryTurnSummary[],
  priorContext: Record<string, unknown> | null,
): Promise<SearchV2Intent> {
  const safety = checkSafetyGuardrail(params.q);
  if (safety.isUnsafe) {
    return {
      ...buildFallbackIntent(params),
      intent_type: "off_topic",
      needs_catalog: false,
      off_topic_reason: safety.reason,
      parser_source: "fallback",
    };
  }

  const primaryModel = (Deno.env.get("OPENROUTER_MODEL") ?? "").trim() || "openai/gpt-4.1-mini";
  const models = ["google/gemini-2.5-flash-lite", "openai/gpt-4.1-mini", primaryModel];

  const llmJson = await callOpenRouterJSON({
    systemPrompt: buildIntentSystemPrompt(),
    userPrompt: buildIntentUserPrompt(params, recentTurns, priorContext),
    models,
    temperature: 0,
    maxTokens: 650,
    title: "FitMatch Search V2 Intent",
    timeoutMs: 6_500,
    disableReasoning: true,
  });

  if (!llmJson) {
    return buildFallbackIntent(params);
  }
  return normalizeParsedIntent(llmJson, params);
}
