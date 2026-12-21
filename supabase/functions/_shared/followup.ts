import {
  canonicalizeBrandName,
  detectExplicitProductType,
  detectSingleProductType,
  detectSubBrand,
  detectUseCase,
  escapeRegExp,
  extractAllBrands,
  extractBareFootwearSize,
  extractBrand,
  extractExcludedBrands,
  extractExcludedStores,
  extractSpecificEntityTokens,
  extractStoreFilter,
  isBroadeningFollowUp,
  KNOWN_BRANDS,
  KNOWN_STORES,
  normalizeProductTypeGroup,
  normalizeQueryTypos,
  normalizeSize,
  ProductType,
  resolveStoreById,
  sanitizeEntityTokens,
  SortByMode,
  UseCase,
} from "./catalog.ts";

export const VALID_PRODUCT_TYPES = new Set<ProductType>([
  "leggings_tights", "shorts", "pants", "long_sleeve_top", "short_sleeve_top",
  "singlet_top", "top", "jacket", "socks", "headwear", "heart_rate_monitor",
  "bike_computer", "gps_watch", "eyewear", "hydration", "swim", "padel_racket", "padel_shoes",
  "tennis_racket", "football_boots", "basketball_shoes", "tennis_shoes",
  "volleyball_shoes", "trail_shoes", "shoes", "winter_sports", "nutrition",
  "smart_trainer", "headphones", "recovery", "sports_bra", "bags", "slides",
]);

export interface ColorConstraint {
  key: string;
  label: string;
  matchRegex: RegExp;
  sqlTokens: string[];
}

export const COLOR_MAP: Array<{ key: string; label: string; regex: RegExp; matchRegex: RegExp; sqlTokens: string[] }> = [
  { key: "black", label: "Nero", regex: /\b(ner[oaie]|black|obsidian|anthracite)\b/i, matchRegex: /\b(ner[oaie]|black|blk|obsidian|anthracite|charcoal|dark)\b/i, sqlTokens: ["nero", "nera", "neri", "nere", "black", "blk", "obsidian", "anthracite", "charcoal"] },
  { key: "white", label: "Bianco", regex: /\b(bianc[oa]|bianch[ei]|white|summit\s*white)\b/i, matchRegex: /\b(bianc[oa]|bianch[ei]|white|wht|ivory|cream|chalk|sail)\b/i, sqlTokens: ["bianco", "bianca", "bianchi", "bianche", "white", "wht", "ivory", "cream", "chalk", "sail"] },
  { key: "blue", label: "Blu", regex: /\b(blu|azzurr[oaie]|navy|blue)\b/i, matchRegex: /\b(blu|azzurr[oaie]|navy|blue|cobalt|indigo|royal|teal|cyan)\b/i, sqlTokens: ["blu", "azzurro", "azzurra", "azzurri", "azzurre", "navy", "blue", "cobalt", "indigo", "royal", "teal", "cyan"] },
  { key: "red", label: "Rosso", regex: /\b(ross[oaie]|red|crimson|bordeaux)\b/i, matchRegex: /\b(ross[oaie]|red|crimson|scarlet|burgundy|bordeaux|coral)\b/i, sqlTokens: ["rosso", "rossa", "rossi", "rosse", "red", "crimson", "scarlet", "burgundy", "bordeaux", "coral"] },
  { key: "green", label: "Verde", regex: /\b(verd[ei]|green|oliva|olive|kaki|khaki)\b/i, matchRegex: /\b(verd[ei]|green|olive|oliva|kaki|khaki|sage|forest|lime|mint|emerald)\b/i, sqlTokens: ["verde", "verdi", "green", "olive", "oliva", "kaki", "khaki", "sage", "forest", "lime", "mint", "emerald"] },
  { key: "grey", label: "Grigio", regex: /\b(grigi[oaie]|grey|gray|argento|silver)\b/i, matchRegex: /\b(grigi[oaie]|grey|gray|silver|slate|smoke|ash|iron)\b/i, sqlTokens: ["grigio", "grigia", "grigi", "grigie", "grey", "gray", "silver", "slate", "smoke", "ash", "iron"] },
  { key: "pink", label: "Rosa", regex: /\b(rosa|pink|fucsia|magenta)\b/i, matchRegex: /\b(rosa|pink|fucsia|magenta|rose|berry)\b/i, sqlTokens: ["rosa", "pink", "fucsia", "magenta", "rose", "berry"] },
  { key: "orange", label: "Arancione", regex: /\b(arancion[ei]|orange)\b/i, matchRegex: /\b(arancion[ei]|orange|amber|tangerine)\b/i, sqlTokens: ["arancione", "arancioni", "orange", "amber", "tangerine"] },
  { key: "yellow", label: "Giallo", regex: /\b(giall[oaie]|yellow|volt|fluo)\b/i, matchRegex: /\b(giall[oaie]|yellow|volt|gold|lemon|neon)\b/i, sqlTokens: ["giallo", "gialla", "gialli", "gialle", "yellow", "volt", "gold", "lemon", "neon"] },
  { key: "brown", label: "Marrone", regex: /\b(marron[ei]|brown|beige|sabbia|tan)\b/i, matchRegex: /\b(marron[ei]|brown|beige|sand|tan|earth|khaki|orewood)\b/i, sqlTokens: ["marrone", "marroni", "brown", "beige", "sand", "tan", "earth", "orewood"] },
  { key: "purple", label: "Viola", regex: /\b(viola|purple|lilla|violet)\b/i, matchRegex: /\b(viola|purple|violet|lilac|plum|iris)\b/i, sqlTokens: ["viola", "purple", "violet", "lilac", "plum", "iris"] },
];

export function detectColorConstraint(q: string): ColorConstraint | null {
  let low = q.toLowerCase();
  // Strip brands & sport surface idioms containing color words (e.g. "Black Diamond", "terra rossa")
  low = low.replace(/\b(?:black\s+diamond|black\s+crown|blue\s+grass|terra\s+rossa|rossa\s+terra|erba\s+verde)\b/gi, " ");
  // Strip negated color mentions (e.g. "non nere", "senza bianco", "tranne rosso")
  low = low.replace(/\b(?:non|senza|tranne|esclus[oaie]?|no|not)\s+(?:il\s+|la\s+|di\s+colore\s+)?(?:ner[oaie]|black|bianc[oa]|bianch[ei]|white|blu|azzurr[oaie]|navy|blue|ross[oaie]|red|verd[ei]|green|grigi[oaie]|grey|gray|rosa|pink|arancion[ei]|orange|giall[oaie]|yellow|marron[ei]|brown|beige|viola|purple)\b/gi, " ");
  for (const c of COLOR_MAP) {
    if (c.regex.test(low)) return { key: c.key, label: c.label, matchRegex: c.matchRegex, sqlTokens: c.sqlTokens };
  }
  return null;
}

export function getColorByKey(key: string | null | undefined): ColorConstraint | null {
  if (!key) return null;
  const k = key.trim().toLowerCase();
  const found = COLOR_MAP.find((c) => c.key === k || c.label.toLowerCase() === k || c.sqlTokens.includes(k));
  return found ? { key: found.key, label: found.label, matchRegex: found.matchRegex, sqlTokens: found.sqlTokens } : null;
}

export function coercePositiveNumber(val: unknown): number | null {
  if (typeof val === "number" && Number.isFinite(val) && val > 0) return val;
  if (typeof val === "string") {
    const cleaned = val.replace(/[€$\s]/g, "").replace(",", ".").trim();
    if (!cleaned) return null;
    const n = Number(cleaned);
    if (Number.isFinite(n) && n > 0) return n;
  }
  return null;
}

export interface ParsedLocalConstraints {
  normalizedQuery: string;
  max_price: number | null;
  min_price: number | null;
  size: string | null;
  sizes: string[];
  asksMySize: boolean;
  gender: string | null;
  color: ColorConstraint | null;
  store: { id: string; label: string } | null;
  excluded_brands: string[];
  excluded_stores: Array<{ id: string; label: string }>;
  excluded_features: string[];
  sort_by: SortByMode | null;
  free_shipping: boolean;
  on_sale: boolean;
  min_discount: number | null;
  features: string[];
  resetPrice: boolean;
  resetSize: boolean;
  resetGender: boolean;
  resetColor: boolean;
  resetStore: boolean;
  resetBrand: boolean;
  resetFreeShipping: boolean;
  resetOnSale: boolean;
  resetExclusions: boolean;
  resetSort: boolean;
  resetAllFilters: boolean;
}

export function isAnyFilterReset(local: ParsedLocalConstraints): boolean {
  return Boolean(
    local.resetAllFilters ||
    local.resetPrice ||
    local.resetSize ||
    local.resetGender ||
    local.resetColor ||
    local.resetStore ||
    local.resetBrand ||
    local.resetFreeShipping ||
    local.resetOnSale ||
    local.resetExclusions ||
    local.resetSort,
  );
}

export function extractExcludedFeaturesFromText(low: string): string[] {
  const ex: string[] = [];
  if (/\b(?:senza|no|non)\s+(?:la\s+|una\s+|con\s+)?(?:piastra(?:\s+(?:in|di)\s+carbonio)?|carbonio|carbon(?:\s*plate)?)\b/.test(low)) {
    ex.push("no_carbon");
  }
  if (/\b(?:non|senza)\s+(?:essere\s+)?(?:impermeabil[ei]|gtx|gore[\s-]*tex|waterproof)\b/.test(low)) {
    ex.push("no_waterproof");
  }
  if (/\b(?:senza|no|non)\s+(?:il\s+)?(?:cappuccio|hood|hoodie)\b/.test(low)) {
    ex.push("no_hood");
  }
  return ex;
}

export function extractFeaturesFromText(low: string, excludedFeats: string[]): string[] {
  const ex = new Set(excludedFeats);
  const feats: string[] = [];
  if (!ex.has("no_waterproof") && /\b(impermeabil[ei]|gtx|gore[\s-]*tex|waterproof|antipioggia|pioggia)\b/.test(low)) feats.push("waterproof");
  if (/\b(half[\s-]*zip|mezza[\s-]*zip|1\/[24]\s*zip|quarter[\s-]*zip)\b/.test(low)) feats.push("half_zip");
  if (!/\b(?:non|senza)\s+termic[aoei]\b/.test(low) && /\b(termic[aohe]+|invern[aoei]+|warm|merino|freddo|coldgear|therma[\s-]*fit|fleece|pile)\b/.test(low)) feats.push("thermal");
  if (/\b(ammortizzat[aoei]*|max\s*cushion|morbide?|ginocch|schiena)\b/.test(low)) feats.push("cushioned");
  if (!ex.has("no_carbon") && /\b(carbonio|carbon|piastra)\b/.test(low)) feats.push("carbon");
  if (!/\b(?:senza|no)\s+tasc[ah]e?\b/.test(low) && /\b(tasc[ah]e?|pocket|speedpocket|2[\s-]*in[\s-]*1|2in1)\b/.test(low)) feats.push("pockets");
  if (/\b(trail|sterrato|montagna|sentier[oi])\b/.test(low)) feats.push("trail");
  if (/\b(running|corsa|correre|maratona|mezza\s*maratona)\b/.test(low)) feats.push("running");
  if (/\b(hyrox|crossfit|funzional[ei])\b/.test(low)) feats.push("hyrox");
  if (/\b(compression[ei]?)\b/.test(low)) feats.push("compression");
  return feats;
}

export function parseLocalConstraints(
  q: string,
  extraStores?: Array<{ id: string; label: string }>,
): ParsedLocalConstraints {
  const norm = normalizeQueryTypos(q);
  const low = norm.toLowerCase();

  // Non-currency unit guard so "sotto i 250g", "sopra 85 kg", "drop sotto 8 mm", "almeno 30%" are NEVER parsed as prices!
  const NON_PRICE_UNIT_RE = /^\s*(?:kg|chili|chilo|g\b|gr\b|grammi|km|chilometr\w*|l\b|lt\b|litr[oi]\b|ml\b|m\b|metri|mm|cm|ore|ora|minuti|min\b|sec|giorni|mesi|anni|%|°|grad[oi]\b|settiman|watt|bpm|volte|stelle|drop)/i;
  const CURRENCY_HINT_RE = /(?:€|euro|eur|prezzo|budget|spesa|spendere|cost[aio])/i;

  // 1. Price range: "tra 100 e 180 euro", "da €100 a €150", "100-150€"
  // Guard against size ranges ("da 42 a 43") and model comparisons ("differenza tra 165 e 265")!
  const rangeMatchA = low.match(/\b(?:tra|da)\s*(?:i|gli)?\s*(?:€\s*)?(\d+(?:[.,]\d+)?)\s*(?:€|euro|eur)?\s*(?:e|a|-|–)\s*(?:i|gli)?\s*(?:€\s*)?(\d+(?:[.,]\d+)?)\s*(?:€|euro|eur)?(?:\b|(?=\s|$|[?!.,]))/i);
  const rangeMatchB = low.match(/(?<![\d.,])\b(?:€\s*)?(\d+(?:[.,]\d+)?)\s*[-–]\s*(?:€\s*)?(\d+(?:[.,]\d+)?)\s*(?:€|euro|eur)(?:\b|(?=\s|$|[?!.,]))/i) ??
    low.match(/(?:€\s*)(\d+(?:[.,]\d+)?)\s*[-–]\s*(?:€\s*)?(\d+(?:[.,]\d+)?)(?:\b|(?=\s|$|[?!.,]))/i);
  const rawRangeMatch = rangeMatchA ?? rangeMatchB;
  let rangeMatch: RegExpMatchArray | null = null;
  if (rawRangeMatch && rawRangeMatch.index != null) {
    const beforeRange = low.slice(Math.max(0, rawRangeMatch.index - 25), rawRangeMatch.index);
    const afterRange = low.slice(rawRangeMatch.index + rawRangeMatch[0].length);
    const aVal = Number(rawRangeMatch[1].replace(",", "."));
    const bVal = Number(rawRangeMatch[2].replace(",", "."));
    const hasCurr = CURRENCY_HINT_RE.test(rawRangeMatch[0]) || CURRENCY_HINT_RE.test(low);
    const isComparisonContext = /\b(?:differenza|confronto|confronta|meglio|scegliere|scelgo)\s*$/i.test(beforeRange);
    const looksLikeSizeRange = !hasCurr && aVal >= 34 && aVal <= 49 && bVal >= 34 && bVal <= 49 && Math.abs(bVal - aVal) <= 2;
    if (!NON_PRICE_UNIT_RE.test(afterRange) && !isComparisonContext && !looksLikeSizeRange && (hasCurr || (aVal >= 15 && bVal >= 15))) {
      rangeMatch = rawRangeMatch;
    }
  }

  // 2. Max price: leading \b + model guard prevents "Nike Air Max 90/95/270" or "Ghost Max 2" from setting max_price!
  const MODEL_PRE_MAX_MIN_RE = /\b(?:air|ghost|hyperion|mag|garmin|sky|vapor|mach|pro)\s*$/i;
  const maxPricePatterns: RegExp[] = [
    /(?:\b(?:al\s+di\s+sotto\s*(?:di|dei|degli)?|sotto\s*(?:i|ai|gli|le|di|dei)?|a\s+meno\s+di|meno\s*di|non\s+(?:oltre|pi[uù]\s*di)|fino\s*a(?:i|gli|lle)?|entro\s*(?:i|ai|gli)?|(?:prezzo|budget)\s*(?:al\s+)?(?:massimo|max)\s*(?:di)?|budget\s*(?:di)?|al\s+massimo|massimo|max|under|below)|<=|<)\s*(?:€\s*)?(\d+(?:[.,]\d+)?)\s*(€|euro|eur)?/i,
    /\bda\s*(?:€\s*)?(\d+(?:[.,]\d+)?)\s*(€|euro|eur)?\s*in\s*gi[uù]\b/i,
  ];
  let maxPriceMatch: RegExpMatchArray | null = null;
  for (const re of maxPricePatterns) {
    const m = low.match(re);
    if (m && m.index != null) {
      const before = low.slice(Math.max(0, m.index - 20), m.index);
      const after = low.slice(m.index + m[0].length);
      const val = Number(m[1].replace(",", "."));
      const hasCurr = Boolean(m[2]) || CURRENCY_HINT_RE.test(m[0]) || CURRENCY_HINT_RE.test(low);
      if (!m[2] && /\bmax\s+\d/i.test(m[0]) && MODEL_PRE_MAX_MIN_RE.test(before)) continue;
      if (!NON_PRICE_UNIT_RE.test(after) && (hasCurr || val >= 15)) {
        maxPriceMatch = m;
        break;
      }
    }
  }

  // 3. Min price: leading \b + model guard prevents "Garmin 245/840/1040" matching "min 245" inside "garmin 245"!
  const lowWithoutNegMax = low.replace(/\bnon\s+(?:oltre|pi[uù]\s*di)\s*(?:€\s*)?\d+(?:[.,]\d+)?/gi, " ");
  const minPricePatterns: RegExp[] = [
    /(?:\b(?:al\s+di\s+sopra\s*(?:di|dei|degli)?|sopra\s*(?:i|ai|gli|le|di|dei)?|oltre\s*(?:i|ai|gli|le)?|pi[uù]\s*di|(?:prezzo\s*)?(?:minimo|min)\s*(?:di)?|almeno|over|above)|>=|>)\s*(?:€\s*)?(\d+(?:[.,]\d+)?)(?!\s*%)\s*(€|euro|eur)?/i,
    /\bda\s*(?:€\s*)?(\d+(?:[.,]\d+)?)\s*(€|euro|eur)?\s*in\s*su\b/i,
  ];
  let minPriceMatch: RegExpMatchArray | null = null;
  for (const re of minPricePatterns) {
    const m = lowWithoutNegMax.match(re);
    if (m && m.index != null) {
      const before = lowWithoutNegMax.slice(Math.max(0, m.index - 20), m.index);
      const after = lowWithoutNegMax.slice(m.index + m[0].length);
      const val = Number(m[1].replace(",", "."));
      const hasCurr = Boolean(m[2]) || CURRENCY_HINT_RE.test(m[0]) || CURRENCY_HINT_RE.test(lowWithoutNegMax);
      if (!m[2] && /\bmin\s+\d/i.test(m[0]) && MODEL_PRE_MAX_MIN_RE.test(before)) continue;
      if (!NON_PRICE_UNIT_RE.test(after) && (hasCurr || val >= 15)) {
        minPriceMatch = m;
        break;
      }
    }
  }

  // 3b. Approximate budget ("sui 90 euro", "intorno ai 100€", "circa 80 euro") -> gentle +15% cap rounded up to €5
  let approxMaxPrice: number | null = null;
  if (!rangeMatch && !maxPriceMatch && !minPriceMatch) {
    const approxMatch = low.match(/\b(?:sui|intorno\s+a(?:i|gli|lle)?|attorno\s+a(?:i|gli|lle)?|circa|verso\s+i)\s*(?:€\s*)?(\d+(?:[.,]\d+)?)\s*(?:€|euro|eur)?/i);
    if (approxMatch && approxMatch.index != null) {
      const after = low.slice(approxMatch.index + approxMatch[0].length);
      const val = Number(approxMatch[1].replace(",", "."));
      const hasCurr = CURRENCY_HINT_RE.test(approxMatch[0]) || CURRENCY_HINT_RE.test(low);
      if (!NON_PRICE_UNIT_RE.test(after) && hasCurr && Number.isFinite(val) && val >= 15) {
        approxMaxPrice = Math.ceil((val * 1.15) / 5) * 5;
      }
    }
  }

  // 3c. Bare explicit-currency budget ("Garmin 70 euro", "scarpe running 120€") when no range/operator/approx matched
  let bareMaxPrice: number | null = null;
  if (!rangeMatch && !maxPriceMatch && !minPriceMatch && approxMaxPrice == null) {
    const bareMatch = low.match(/(?<![\d.,])\b(\d{1,5}(?:[.,]\d{1,2})?)\s*(?:€|euro|eur)\b/i);
    if (bareMatch && bareMatch.index != null) {
      const before = low.slice(Math.max(0, bareMatch.index - 22), bareMatch.index);
      const after = low.slice(bareMatch.index + bareMatch[0].length);
      const val = Number(bareMatch[1].replace(",", "."));
      const isMinOrOtherCue = /\b(?:sopra|oltre|min|minimo|pi[uù]\s+di|almeno|da|risparmi\w*|scont\w*|buon\w*|coupon)\s*(?:i|ai|gli|le|di|dei)?\s*$/i.test(before) ||
        /[>=]\s*$/.test(before) ||
        /^\s*(?:di\s+scont\w*|off\b|risparmi\w*|buon\w*|coupon|spedizion\w*|in\s+su\b)/i.test(after);
      if (!isMinOrOtherCue && !NON_PRICE_UNIT_RE.test(after) && Number.isFinite(val) && val >= 5 && val <= 10000) {
        bareMaxPrice = val;
      }
    }
  }

  // 4. Size (explicit prefix, wear-verb size, US/UK shoe sizes, multi-size letters/ranges, decimal/bare shoe size)
  // Guard against Italian elision ("porto l'orologio", "indosso l'impermeabile") and volume/weight/dimension units!
  const NON_SIZE_UNIT_RE = /^\s*(?:l\b|lt\b|litr[oi]\b|ml\b|cl\b|mm\b|cm\b|km\b|kg\b|gr?\b|grammi\b|w\b|watt\b|%|euro|eur|€|ore|ora|min|sec|giorni)/i;
  const US_TO_EU_MEN: Record<string, string> = {
    "6.5": "39", "7": "40", "7.5": "40.5", "8": "41", "8.5": "42", "9": "42.5",
    "9.5": "43", "10": "44", "10.5": "44.5", "11": "45", "11.5": "45.5", "12": "46", "12.5": "47", "13": "47.5",
  };
  const US_TO_EU_WOMEN: Record<string, string> = {
    "5.5": "36", "6": "36.5", "6.5": "37.5", "7": "38", "7.5": "38.5", "8": "39",
    "8.5": "40", "9": "40.5", "9.5": "41", "10": "42", "10.5": "42.5",
  };
  const UK_TO_EU: Record<string, string> = {
    "4": "36.5", "4.5": "37.5", "5": "38", "5.5": "38.5", "6": "39", "6.5": "40", "7": "40.5",
    "7.5": "41", "8": "42", "8.5": "42.5", "9": "43", "9.5": "44", "10": "44.5", "10.5": "45", "11": "45.5", "11.5": "46", "12": "47",
  };
  const usUkSizeMatch = low.match(/\b(us|uk)\s*(\d{1,2}(?:[.,]5)?)\b/i);
  const explicitSizeSpanRaw = low.match(/\b(?:tagli[ae]|numero|num\.?|n\.?|misur[ae]|size|tg\.?|eu)\s*(\d{2}(?:[.,]\d|\s+[12]\/[23])?(?:\s*(?:\/|-|\bo\b|\be\b)\s*\d{2}(?:[.,]\d|\s+[12]\/[23])?)*|(?:xxxs|xxs|xs|s|m|l|xl|xxl|xxxl|2xl|3xl)(?:\s*(?:\/|-|\bo\b|\be\b)\s*(?:xxxs|xxs|xs|s|m|l|xl|xxl|xxxl|2xl|3xl))*)(?!['’])/i);
  const explicitSizeSpanMatch = (explicitSizeSpanRaw && explicitSizeSpanRaw.index != null && !NON_SIZE_UNIT_RE.test(low.slice(explicitSizeSpanRaw.index + explicitSizeSpanRaw[0].length)))
    ? explicitSizeSpanRaw
    : null;
  const wearVerbSizeRaw = low.match(/\b(?:indosso|porto|calzo|vesto)\s+(?:il|la|un|una)?\s*(\d{2}(?:[.,]\d|\s+[12]\/[23])?(?:\s*(?:\/|-|\bo\b|\be\b)\s*\d{2}(?:[.,]\d|\s+[12]\/[23])?)*|(?:xxxs|xxs|xs|s|m|l|xl|xxl|xxxl|2xl|3xl)(?:\s*(?:\/|-|\bo\b|\be\b)\s*(?:xxxs|xxs|xs|s|m|l|xl|xxl|xxxl|2xl|3xl))*)(?!['’])(?=\s|$|[,.?!;])/i);
  const wearVerbSizeMatch = (wearVerbSizeRaw && wearVerbSizeRaw.index != null && !NON_SIZE_UNIT_RE.test(low.slice(wearVerbSizeRaw.index + wearVerbSizeRaw[0].length)))
    ? wearVerbSizeRaw
    : null;
  const slashShoeSizeMatch = low.match(/(?<![\d.,])\b(3[5-9]|4[0-9])(?:[.,](5))?\s*\/\s*(3[5-9]|4[0-9])(?:[.,](5))?\b(?![\d.,])/);
  const decimalShoeSizeMatch = low.match(/(?<![\d.,])\b(3[5-9]|4[0-9])[.,](5)\b(?![\d.,])/);
  const bareFootwearSize = extractBareFootwearSize(norm);
  const asksMySize = /\b(la\s+mia\s+taglia|nella\s+mia\s+taglia|mia\s+taglia)\b/i.test(low);

  // 5. Gender
  let gender: string | null = null;
  if (/\b(unisex|tutti\s+i\s+generi|uomo\s+e\s+donna|uomo\s+o\s+donna|sia\s+uomo\s+che\s+donna|qualsiasi\s+genere)\b/i.test(low)) gender = "Unisex";
  else if (/\b(donna|donne|femmin[aei]|ragazza|wmns?|women|woman)\b/i.test(low)) gender = "Donna";
  else if (/\b(uomo|uomini|maschil[ei]|ragazzo|mens?|men|man)\b/i.test(low)) gender = "Uomo";

  // 6. Color, Store, Exclusions, Sorting, Shipping, Discounts
  const color = detectColorConstraint(norm);
  const store = extractStoreFilter(norm, extraStores);
  const excludedBrands = extractExcludedBrands(norm);
  const excludedStores = extractExcludedStores(norm, extraStores);
  const excludedFeatures = extractExcludedFeaturesFromText(low);

  let sortBy: SortByMode | null = null;
  if (/\b(pi[uù]\s+(?:economic[hoaie]+|convenient[ei]|accessibil[ei]|a\s+buon\s+mercato)|prezz[oi]\s+(?:pi[uù]\s+)?(?:bass[oi]|minor[ei]|inferior[ei]|ridott[oi]|contenut[oi]|accessibil[ei])|dal\s+meno\s+caro|meno\s+(?:costos[aeio]|car[aeio])|(?:che\s+)?costa(?:no)?\s+(?:di\s+)?meno|spendere\s+(?:di\s+)?meno|fascia\s+bassa|entry[\s-]*level|ordina(?:t[aeio])?\s+per\s+prezzo(?:\s+crescente)?|cheapest|lowest\s+price)\b/i.test(low)) {
    sortBy = "price_asc";
  } else if (/\b(pi[uù]\s+(?:costos[aeio]|car[aeio])|prezz[oi]\s+(?:pi[uù]\s+)?(?:alt[oi]|maggior[ei]|superior[ei])|(?:che\s+)?costa(?:no)?\s+di\s+pi[uù]|prezzo\s+decrescente|dal\s+pi[uù]\s+caro)\b/i.test(low)) {
    sortBy = "price_desc";
  } else if (/\b(scont[oi]\s+(?:pi[uù]\s+)?(?:alt[oi]|elevat[oi]|fort[ei]|grand[ei]|important[ei]|interessant[ei])|(?:maggior[ie]?|fort[ei]|grand[ei]|miglior[ie])\s+scont[oi]|pi[uù]\s+scontat[aeio]|ordina(?:t[aeio])?\s+per\s+sconto|biggest\s+discount)\b/i.test(low)) {
    sortBy = "discount_desc";
  }

  const freeShipping = /\b(spedizione\s+(?:gratuita|gratis)|senza\s+spese\s+di\s+spedizione|free\s+shipping)\b/i.test(low);
  const discPctMatch = low.match(/(?:scont[aoi]\w*\s*(?:almeno|minimo|di|del|dal)?\s*|almeno\s+(?:il\s+)?|-)(\d{1,2})\s*%/i) ??
    low.match(/(\d{1,2})\s*%\s*(?:di\s+sconto|off)/i);
  const minDiscount = discPctMatch ? Number(discPctMatch[1]) : null;
  const onSale = Boolean(
    (minDiscount != null && minDiscount > 0) ||
    sortBy === "discount_desc" ||
    /\b(in\s+(?:sconto|offerta|saldo|promo|promozione)|scontat[aeio]|saldi|con\s+scont[oi]|miglior[ie]\s+scont[oi]|solo\s+scont[oi]|solo\s+offert[ae])\b/i.test(low),
  );

  // 7. Explicit filter resets (also triggered when tapping ✕ on filter chips in iOS!)
  const resetAllFilters = /\b(rimuovi\s+tutti\s+i\s+filtri|azzera\s+(?:tutti\s+i\s+)?filtri|senza\s+filtri)\b/i.test(low);
  const resetPrice = resetAllFilters || /\b(rimuovi\s+(?:il\s+)?(?:limit[ei]|filtro)\s+(?:di\s+)?(?:prezzo|budget)|rimuovi\s+(?:il\s+)?(?:budget|prezzo)|senza\s+limit[ei]\s+di\s+(?:prezzo|budget)|senza\s+budget|qualsiasi\s+(?:prezzo|budget)|tutti\s+i\s+prezzi|togli\s+(?:il\s+)?(?:limit[ei]|filtro)\s+(?:di\s+)?(?:prezzo|budget))\b/i.test(low);
  const resetSize = resetAllFilters || /\b(tutte\s+le\s+taglie|qualsiasi\s+taglia|rimuovi\s+(?:il\s+)?filtro\s+taglia|togli\s+(?:la\s+)?taglia|senza\s+filtro\s+taglia)\b/i.test(low);
  const resetGender = resetAllFilters || gender === "Unisex" || /\b(rimuovi\s+(?:il\s+)?filtro\s+genere|togli\s+(?:il\s+)?genere)\b/i.test(low);
  const resetColor = resetAllFilters || /\b(tutti\s+i\s+colori|qualsiasi\s+colore|di\s+ogni\s+colore)\b/i.test(low);
  const resetStore = resetAllFilters || /\b(tutti\s+gli\s+store|tutti\s+i\s+negozi|qualsiasi\s+(?:negozio|store)|rimuovi\s+(?:il\s+)?filtro\s+(?:negozio|store)|togli\s+(?:il\s+)?(?:negozio|store)|ovunque)\b/i.test(low);
  const resetBrand = resetAllFilters || /\b(tutti\s+i\s+brand|tutte\s+le\s+marche|altri\s+brand|altre\s+marche)\b/i.test(low);
  const resetFreeShipping = resetAllFilters || /\b(rimuovi\s+(?:il\s+)?filtro\s+spedizione|includi\s+spedizione\s+a\s+pagamento|qualsiasi\s+spedizione)\b/i.test(low);
  const resetOnSale = resetAllFilters || /\b(rimuovi\s+(?:il\s+)?filtro\s+scont[oi]|anche\s+non\s+scontat[aeio]|tutti\s+i\s+prodotti\s+anche\s+non\s+scontati)\b/i.test(low);
  const resetExclusions = resetAllFilters || /\b(rimuovi\s+(?:le\s+)?esclusion[ei]|includi\s+tutti\s+i\s+brand|senza\s+esclusioni)\b/i.test(low);
  const resetSort = resetAllFilters || /\b(ordine\s+consigliato|rimuovi\s+ordinamento|ordina\s+per\s+rilevanza)\b/i.test(low);

  let maxPrice: number | null = null;
  let minPrice: number | null = null;
  if (!resetPrice) {
    if (rangeMatch) {
      const a = Number(rangeMatch[1].replace(",", "."));
      const b = Number(rangeMatch[2].replace(",", "."));
      if (Number.isFinite(a) && Number.isFinite(b) && a > 0 && b > 0) {
        minPrice = Math.min(a, b);
        maxPrice = Math.max(a, b);
      }
    } else {
      if (maxPriceMatch) maxPrice = Number(maxPriceMatch[1].replace(",", "."));
      else if (approxMaxPrice != null) maxPrice = approxMaxPrice;
      else if (bareMaxPrice != null) maxPrice = bareMaxPrice;
      if (minPriceMatch) minPrice = Number(minPriceMatch[1].replace(",", "."));
    }
  }

  let size: string | null = null;
  const sizes: string[] = [];
  const pushParsedSize = (rawTok: string) => {
    const clean = normalizeSize(rawTok.replace(/\s+[12]\/[23]$/, ".5"));
    if (!clean) return;
    if (/^\d+(?:\.\d+)?$/.test(clean)) {
      const n = Number(clean);
      if (!Number.isFinite(n) || n < 28 || n > 52) return;
    }
    if (!sizes.includes(clean)) sizes.push(clean);
  };
  if (!resetSize) {
    const spanStr = explicitSizeSpanMatch?.[1] ?? wearVerbSizeMatch?.[1] ?? null;
    if (spanStr) {
      for (const part of spanStr.split(/\s*(?:\/|-|\bo\b|\be\b)\s*/i)) {
        if (part.trim()) pushParsedSize(part);
      }
    } else if (usUkSizeMatch) {
      const unit = usUkSizeMatch[1].toLowerCase();
      const rawNum = usUkSizeMatch[2].replace(",", ".").replace(/\.0$/, "");
      const mapped = unit === "uk"
        ? UK_TO_EU[rawNum]
        : (gender === "Donna" ? US_TO_EU_WOMEN[rawNum] : US_TO_EU_MEN[rawNum]);
      if (mapped) pushParsedSize(mapped);
    } else if (slashShoeSizeMatch) {
      pushParsedSize(`${slashShoeSizeMatch[1]}${slashShoeSizeMatch[2] ? `.${slashShoeSizeMatch[2]}` : ""}`);
      pushParsedSize(`${slashShoeSizeMatch[3]}${slashShoeSizeMatch[4] ? `.${slashShoeSizeMatch[4]}` : ""}`);
    } else if (decimalShoeSizeMatch) {
      pushParsedSize(`${decimalShoeSizeMatch[1]}.${decimalShoeSizeMatch[2]}`);
    } else if (bareFootwearSize) {
      pushParsedSize(bareFootwearSize);
    }
    size = sizes[0] ?? null;
  }

  return {
    normalizedQuery: norm,
    max_price: maxPrice != null && Number.isFinite(maxPrice) && maxPrice > 0 ? maxPrice : null,
    min_price: minPrice != null && Number.isFinite(minPrice) && minPrice > 0 ? minPrice : null,
    size,
    sizes,
    asksMySize,
    gender,
    color: resetColor ? null : color,
    store: resetStore ? null : store,
    excluded_brands: resetExclusions ? [] : excludedBrands,
    excluded_stores: resetExclusions ? [] : excludedStores,
    excluded_features: resetExclusions ? [] : excludedFeatures,
    sort_by: resetSort ? null : sortBy,
    free_shipping: resetFreeShipping ? false : freeShipping,
    on_sale: resetOnSale ? false : onSale,
    min_discount: resetOnSale ? null : (minDiscount != null && Number.isFinite(minDiscount) ? minDiscount : null),
    features: extractFeaturesFromText(low, excludedFeatures),
    resetPrice,
    resetSize,
    resetGender,
    resetColor,
    resetStore,
    resetBrand,
    resetFreeShipping,
    resetOnSale,
    resetExclusions,
    resetSort,
    resetAllFilters,
  };
}

export function isPureAdviceQuestion(
  q: string,
  isFollowUp: boolean,
  parsedLocal?: ParsedLocalConstraints,
): boolean {
  const low = q.trim().toLowerCase();
  const parsed = parsedLocal ?? parseLocalConstraints(q);

  // Any explicit shopping/sorting/filtering/reset mutation MUST execute a catalog search, NEVER a pure Q&A card!
  if (
    parsed.sort_by != null ||
    parsed.max_price != null ||
    parsed.min_price != null ||
    parsed.size != null ||
    parsed.sizes.length > 0 ||
    parsed.asksMySize ||
    parsed.gender != null ||
    parsed.color != null ||
    parsed.store != null ||
    parsed.free_shipping ||
    parsed.on_sale ||
    parsed.excluded_brands.length > 0 ||
    parsed.excluded_stores.length > 0 ||
    parsed.excluded_features.length > 0 ||
    isAnyFilterReset(parsed)
  ) {
    return false;
  }

  // Explicit shopping / filtering triggers are NEVER pure Q&A advice cards
  if (/\b(mostram|mostran|cerca|trovam|fammi\s+vedere|solo\s+|filtra|alternative|altri\s+modelli|mia\s+taglia|taglia\s+(?:\d{2}|xxs|xs|s|m|l|xl|xxl|2xl|3xl)\b|marca\s+|brand\s+|sotto\s*(?:i|ai|gli)?\s*€?\s*\d|meno\s+di\s*€?\s*\d|fino\s+a\s*€?\s*\d|su\s+(?:cisalfa|decathlon|alltricks|deporvillage|mister\s*running|top4running|maxisport))\b/i.test(low)) {
    return false;
  }
  if (isFollowUp) {
    return /^(?:come\s+(?:calza(?:no|re)?|vest(?:e|ono|ire)?|vanno|funzion(?:a|ano)?)|quanto\s+(?:dura(?:no)?|pesa(?:no)?|costa(?:no)?)|qual\s+[eè]\s+(?:il\s+(?:drop|peso)|la\s+pi[uù]\s+\w+|il\s+pi[uù]\s+\w+|la\s+miglior|il\s+miglior|la\s+differenza)|quale\s+(?:mi\s+consigli|conviene|tiene\s+pi[uù]|sceglieresti|[eè]\s+meglio)|vanno\s+bene\s+per|va\s+bene\s+per|sono\s+(?:comode?|buone?|adatte?|impermeabili?|neutre?|traspiranti?|calde?)|hanno\s+(?:le\s+tasche|la\s+piastra|il\s+liner|il\s+boxer)|che\s+differenza\s+c['’][eè]|differenza\s+tra)/i.test(low) ||
      (low.endsWith("?") && /\b(calza(?:no|re)?|vest(?:e|ono|ire)?|drop|peso|dura(?:no)?|tasche|pronat|supinat|mezza\s+maratona|maratona|palestra|pioggia|comfort|comodi|comode|differenza|traspirant|pi[uù]\s+legger|pi[uù]\s+cald|tra\s+quest[aeio])\b/i.test(low));
  }
  return /^(?:come\s+(?:calza(?:no|re)?|vest(?:e|ono|ire)?)|quanto\s+(?:dura(?:no)?|pesa(?:no)?)|qual\s+[eè]\s+il\s+(?:drop|peso)|vanno\s+bene\s+per)\b/i.test(low);
}

export interface SavedSubQuery {
  label: string;
  terms: string[];
  role: "primary" | "variant" | "complementary";
}

export interface ReplayedContext {
  subjectQuery: string | null;
  productType: ProductType | null;
  useCase: UseCase | null;
  semanticQuery: string | null;
  brand: string | null;
  excludedBrands: string[];
  subBrand: [string, string] | null;
  entityTokens: string[];
  maxPrice: number | null;
  minPrice: number | null;
  size: string | null;
  sizes: string[];
  gender: string | null;
  color: ColorConstraint | null;
  store: { id: string; label: string } | null;
  excludedStores: Array<{ id: string; label: string }>;
  excludedFeatures: string[];
  sortBy: SortByMode | null;
  freeShipping: boolean;
  onSale: boolean;
  minDiscount: number | null;
  features: string[];
  lastKeywords: string[];
  lastSubQueries: SavedSubQuery[];
  recommendedModels: string[];
  lastResponseKind: "classic" | "agent_chat" | "agent_shopping" | null;
}

export function emptyReplayedContext(): ReplayedContext {
  return {
    subjectQuery: null,
    productType: null,
    useCase: null,
    semanticQuery: null,
    brand: null,
    excludedBrands: [],
    subBrand: null,
    entityTokens: [],
    maxPrice: null,
    minPrice: null,
    size: null,
    sizes: [],
    gender: null,
    color: null,
    store: null,
    excludedStores: [],
    excludedFeatures: [],
    sortBy: null,
    freeShipping: false,
    onSale: false,
    minDiscount: null,
    features: [],
    lastKeywords: [],
    lastSubQueries: [],
    recommendedModels: [],
    lastResponseKind: null,
  };
}

function replaceOrStripBrandInSubject(subject: string, oldBrand: string | null, newBrand: string | null): string {
  if (!oldBrand) return subject;
  const re = new RegExp(`\\b${escapeRegExp(oldBrand)}\\b`, "gi");
  if (!re.test(subject)) return subject;
  const replaced = subject.replace(re, newBrand ?? " ").replace(/\s+/g, " ").trim();
  return replaced.length >= 2 ? replaced : subject;
}

/**
 * Deterministically reconstructs complete multi-turn conversation state from BOTH
 * persisted DB `context_state` + `chat_messages` AND the `context_query` chain ("t0 >> t1 >> t2").
 * This guarantees follow-ups NEVER lose brand, model, subject, or filters even if session_id
 * wasn't persisted yet or after a client cache hit / session restore, and auto-heals legacy poisoned DB state!
 */
export function reconstructPriorContext(opts: {
  prevContext: Record<string, unknown> | null;
  contextQuery: string | null;
  recentTurns: Array<{ query: string }>;
  preferredSize: string | null;
  extraStores?: Array<{ id: string; label: string }>;
}): ReplayedContext {
  const res = emptyReplayedContext();

  // Build ordered list of prior user utterances (prefer DB recentTurns if longer/richer, else contextQuery split on ">>")
  const ctxParts = (opts.contextQuery ?? "")
    .split(">>")
    .map((s) => s.trim())
    .filter(Boolean);
  const dbTurns = opts.recentTurns.map((t) => t.query.trim()).filter(Boolean);
  const orderedTurns = dbTurns.length >= ctxParts.length ? dbTurns : ctxParts;

  for (const turnText of orderedTurns) {
    const parsed = parseLocalConstraints(turnText, opts.extraStores);
    const norm = parsed.normalizedQuery;
    const explicitPt = detectExplicitProductType(norm);
    const singlePt = detectSingleProductType(norm);
    const sameGroupRefine = Boolean(
      !explicitPt && singlePt && res.productType &&
      normalizeProductTypeGroup(singlePt) === normalizeProductTypeGroup(res.productType),
    );
    const inferredPt = explicitPt ?? (sameGroupRefine || !res.productType ? singlePt : null);

    const switched = Boolean(
      explicitPt && res.productType &&
      normalizeProductTypeGroup(explicitPt) !== normalizeProductTypeGroup(res.productType),
    );
    if (switched) {
      res.brand = null;
      res.excludedBrands = [];
      res.subBrand = null;
      res.entityTokens = [];
      res.useCase = null;
      res.semanticQuery = null;
      res.lastSubQueries = [];
      res.recommendedModels = [];
      res.maxPrice = null;
      res.minPrice = null;
      res.size = null;
      res.sizes = [];
      res.gender = null;
      res.color = null;
      res.store = null;
      res.excludedStores = [];
      res.excludedFeatures = [];
      res.sortBy = null;
      res.freeShipping = false;
      res.onSale = false;
      res.minDiscount = null;
      res.features = [];
      res.subjectQuery = norm;
    }

    if (explicitPt) res.productType = explicitPt;
    else if (inferredPt && (sameGroupRefine || !res.productType)) res.productType = inferredPt;

    const turnUseCase = detectUseCase(norm, res.productType);
    if (turnUseCase) res.useCase = turnUseCase;

    const tBrand = extractBrand(norm, null);
    const tSub = detectSubBrand(norm);
    const isPureReset = isAnyFilterReset(parsed) && !explicitPt && !tBrand && !tSub;
    const rawTEnts = isPureReset ? [] : extractSpecificEntityTokens(norm, tBrand);
    const tBroaden = isBroadeningFollowUp(norm);

    const prevTurnBrand = res.brand;
    const isDigitOnlyRefinement = !switched &&
      rawTEnts.length > 0 &&
      rawTEnts.every((t) => /^\d+$/.test(t)) &&
      res.entityTokens.some((t) => !/^\d+$/.test(t)) &&
      !(tBrand && prevTurnBrand && tBrand.toLowerCase() !== prevTurnBrand.toLowerCase());
    const tEnts = isDigitOnlyRefinement
      ? [...res.entityTokens.filter((t) => !/^\d+$/.test(t)), ...rawTEnts]
      : rawTEnts;

    const isExplicitOtherBrandAlt = !tBrand && !tSub &&
      /\b(?:altr[io]\s+(?:brand|march[ei])|altr[ae]\s+marche|di\s+un\s+altro\s+(?:brand|marchio)|altri\s+brand)\b/i.test(norm);
    const brandBeforeAlt = res.brand;

    if (parsed.resetBrand || tBroaden) {
      if (parsed.resetBrand) {
        if (!tBrand && res.brand && res.subjectQuery) {
          res.subjectQuery = replaceOrStripBrandInSubject(res.subjectQuery, res.brand, null);
        }
        res.brand = null;
      }
      if (tBroaden) {
        res.entityTokens = [];
        res.subBrand = null;
      }
    }
    if (isExplicitOtherBrandAlt && brandBeforeAlt && !parsed.resetExclusions && !parsed.resetAllFilters) {
      if (!res.excludedBrands.some((eb) => eb.toLowerCase() === brandBeforeAlt.toLowerCase())) {
        res.excludedBrands.push(brandBeforeAlt);
      }
      if (res.subjectQuery) {
        res.subjectQuery = replaceOrStripBrandInSubject(res.subjectQuery, brandBeforeAlt, null);
      }
      res.brand = null;
    }
    if (tBrand) {
      if (res.brand && res.brand.toLowerCase() !== tBrand.toLowerCase()) {
        if (res.subjectQuery && !explicitPt && tEnts.length === 0) {
          res.subjectQuery = replaceOrStripBrandInSubject(res.subjectQuery, res.brand, tBrand);
        }
        res.entityTokens = [];
        res.subBrand = null;
      }
      res.brand = tBrand;
    }
    if (tSub) {
      res.subBrand = tSub;
      if (!res.brand) res.brand = tSub[0];
    }
    if (tEnts.length > 0 && !tBroaden) {
      res.entityTokens = tEnts;
    }

    // Update subjectQuery ONLY when the turn carries actual product/category/model intent (never pure filter/reset/brand-only turns!)
    const hasSubjectContent = Boolean(
      explicitPt ||
      (!res.productType && inferredPt) ||
      tEnts.length > 0 ||
      (tBrand && !res.subjectQuery),
    );
    if (!isPureReset && !tBroaden && hasSubjectContent && !isPureAdviceQuestion(norm, Boolean(res.subjectQuery), parsed)) {
      if (isDigitOnlyRefinement) {
        res.subjectQuery = [res.brand, ...tEnts].filter(Boolean).join(" ");
      } else {
        res.subjectQuery = norm;
      }
    } else if (!res.subjectQuery) {
      res.subjectQuery = norm;
    }

    if (parsed.resetPrice) {
      res.maxPrice = null;
      res.minPrice = null;
    } else {
      if (parsed.max_price != null) res.maxPrice = parsed.max_price;
      if (parsed.min_price != null) res.minPrice = parsed.min_price;
    }
    if (parsed.resetSize) {
      res.size = null;
      res.sizes = [];
    } else if (parsed.sizes.length > 0) {
      res.sizes = parsed.sizes;
      res.size = parsed.sizes[0];
    } else if (parsed.size) {
      res.size = parsed.size;
      res.sizes = [parsed.size];
    } else if (parsed.asksMySize && opts.preferredSize) {
      res.size = opts.preferredSize;
      res.sizes = [opts.preferredSize];
    }

    if (parsed.resetGender) res.gender = null;
    else if (parsed.gender && parsed.gender !== "Unisex") res.gender = parsed.gender;

    if (parsed.resetColor) res.color = null;
    else if (parsed.color) res.color = parsed.color;

    if (parsed.resetStore) res.store = null;
    else if (parsed.store) res.store = parsed.store;

    if (parsed.resetFreeShipping) res.freeShipping = false;
    else if (parsed.free_shipping) res.freeShipping = true;

    if (parsed.resetOnSale) {
      res.onSale = false;
      res.minDiscount = null;
    } else {
      if (parsed.on_sale) res.onSale = true;
      if (parsed.min_discount != null) res.minDiscount = parsed.min_discount;
    }

    if (parsed.resetExclusions) {
      res.excludedBrands = [];
      res.excludedStores = [];
      res.excludedFeatures = [];
    } else {
      for (const eb of parsed.excluded_brands) {
        if (!res.excludedBrands.includes(eb)) res.excludedBrands.push(eb);
        if (res.brand && res.brand.toLowerCase() === eb.toLowerCase()) res.brand = null;
      }
      for (const es of parsed.excluded_stores) {
        if (!res.excludedStores.some((x) => x.id === es.id)) res.excludedStores.push(es);
        if (res.store && res.store.id === es.id) res.store = null;
      }
      for (const ef of parsed.excluded_features) {
        if (!res.excludedFeatures.includes(ef)) res.excludedFeatures.push(ef);
      }
    }

    if (parsed.resetSort) res.sortBy = null;
    else if (parsed.sort_by) res.sortBy = parsed.sort_by;

    if (parsed.resetAllFilters) {
      res.freeShipping = false;
      res.onSale = false;
      res.minDiscount = null;
      res.excludedBrands = [];
      res.excludedStores = [];
      res.excludedFeatures = [];
      res.sortBy = null;
    }
    for (const f of parsed.features) {
      if (!res.features.includes(f)) res.features.push(f);
    }
  }

  // Overlay structured DB context_state where available & up-to-date (without letting stale/poisoned DB state
  // override clean deterministic turn replay!)
  const pc = opts.prevContext;
  const dbContextIsCurrent = dbTurns.length >= ctxParts.length;
  if (pc && dbContextIsCurrent) {
    const lastTurnParsed = orderedTurns.length > 0 ? parseLocalConstraints(orderedTurns[orderedTurns.length - 1]) : null;
    if (!res.subjectQuery && typeof pc.subject_query === "string" && pc.subject_query.trim()) {
      res.subjectQuery = pc.subject_query.trim();
    }
    if (!res.productType && typeof pc.product_type === "string" && VALID_PRODUCT_TYPES.has(pc.product_type as ProductType)) {
      res.productType = pc.product_type as ProductType;
    }
    if (!res.useCase && typeof pc.use_case === "string" && pc.use_case.trim()) {
      res.useCase = pc.use_case.trim() as UseCase;
    }
    if (!res.semanticQuery && typeof pc.semantic_query === "string" && pc.semantic_query.trim()) {
      res.semanticQuery = pc.semantic_query.trim();
    }
    if (typeof pc.brand === "string" && pc.brand.trim() && !res.brand) {
      // Only adopt DB brand if the last replayed turn did NOT explicitly reset the brand
      if (!lastTurnParsed?.resetBrand) {
        res.brand = pc.brand.trim();
      }
    }
    if (!lastTurnParsed?.resetExclusions && Array.isArray(pc.excluded_brands) && res.excludedBrands.length === 0) {
      res.excludedBrands = pc.excluded_brands.map(String).filter(Boolean);
    }
    if (Array.isArray(pc.entity_tokens) && pc.entity_tokens.length > 0 && res.entityTokens.length === 0) {
      // Scrub legacy poisoned entity tokens (e.g. ["marca", "minore"], ["brand"]) automatically!
      const cleanedDbTokens = sanitizeEntityTokens(pc.entity_tokens.map(String), res.brand);
      if (cleanedDbTokens.length > 0) {
        res.entityTokens = cleanedDbTokens;
      }
    }
    if (!res.subBrand && typeof pc.sub_brand === "string" && pc.sub_brand.trim()) {
      const sb = detectSubBrand(pc.sub_brand);
      if (sb) res.subBrand = sb;
    }
    if (res.maxPrice == null && !lastTurnParsed?.resetPrice) res.maxPrice = coercePositiveNumber(pc.max_price);
    if (res.minPrice == null && !lastTurnParsed?.resetPrice) res.minPrice = coercePositiveNumber(pc.min_price);
    if (!lastTurnParsed?.resetSize && Array.isArray(pc.sizes) && pc.sizes.length > 0 && res.sizes.length === 0) {
      res.sizes = pc.sizes.map(String).filter(Boolean);
      if (!res.size && res.sizes.length > 0) res.size = res.sizes[0];
    }
    if (!lastTurnParsed?.resetSize && !res.size && typeof pc.size === "string" && pc.size.trim()) {
      res.size = pc.size.trim();
      if (res.sizes.length === 0) res.sizes = [res.size];
    }
    if (!lastTurnParsed?.resetGender && !res.gender && typeof pc.gender === "string" && ["Uomo", "Donna"].includes(pc.gender)) res.gender = pc.gender;
    if (!lastTurnParsed?.resetColor && !res.color && typeof pc.color === "string") res.color = getColorByKey(pc.color);
    if (!lastTurnParsed?.resetStore && !res.store && typeof pc.store === "string" && pc.store.trim()) {
      const st = resolveStoreById(pc.store) ?? { id: pc.store.trim().toLowerCase(), label: pc.store.trim() };
      res.store = st;
    }
    if (!lastTurnParsed?.resetExclusions && Array.isArray(pc.excluded_stores) && res.excludedStores.length === 0) {
      for (const sid of pc.excluded_stores.map(String).filter(Boolean)) {
        const meta = resolveStoreById(sid);
        res.excludedStores.push({ id: sid.toLowerCase(), label: meta?.label ?? sid });
      }
    }
    if (!lastTurnParsed?.resetExclusions && Array.isArray(pc.excluded_features) && res.excludedFeatures.length === 0) {
      res.excludedFeatures = pc.excluded_features.map(String).filter(Boolean);
    }
    if (!lastTurnParsed?.resetSort && !res.sortBy && typeof pc.sort_by === "string" && ["price_asc", "price_desc", "discount_desc"].includes(pc.sort_by)) {
      res.sortBy = pc.sort_by as SortByMode;
    }
    if (!lastTurnParsed?.resetFreeShipping && pc.free_shipping === true) res.freeShipping = true;
    if (!lastTurnParsed?.resetOnSale && pc.on_sale === true) res.onSale = true;
    if (!lastTurnParsed?.resetOnSale && res.minDiscount == null) res.minDiscount = coercePositiveNumber(pc.min_discount);
    if (Array.isArray(pc.features)) {
      const exFeats = new Set(res.excludedFeatures);
      for (const f of pc.features.map(String).filter(Boolean)) {
        if (f === "waterproof" && exFeats.has("no_waterproof")) continue;
        if (f === "carbon" && exFeats.has("no_carbon")) continue;
        if (!res.features.includes(f)) res.features.push(f);
      }
    }
    if (Array.isArray(pc.last_keywords)) {
      res.lastKeywords = pc.last_keywords.map(String).filter(Boolean);
    }
    if (Array.isArray(pc.last_sub_queries)) {
      res.lastSubQueries = (pc.last_sub_queries as Array<Record<string, unknown>>)
        .filter((sq) => sq && typeof sq === "object" && Array.isArray(sq.terms) && (sq.terms as unknown[]).length > 0)
        .map((sq) => ({
          label: String(sq.label ?? "").trim(),
          terms: (sq.terms as unknown[]).map((t) => String(t ?? "").trim()).filter(Boolean),
          role: (sq.role === "variant" || sq.role === "complementary" ? sq.role : "primary") as "primary" | "variant" | "complementary",
        }))
        .slice(0, 4);
    }
  }

  if (pc) {
    if (Array.isArray(pc.recommended_models)) {
      res.recommendedModels = pc.recommended_models
        .map((m) => String(m ?? "").trim())
        .filter((m) => m.length >= 2)
        .slice(0, 6);
    }
    if (pc.last_response_kind === "classic" || pc.last_response_kind === "agent_chat" || pc.last_response_kind === "agent_shopping") {
      res.lastResponseKind = pc.last_response_kind;
    }
  }

  return res;
}

export interface FollowUpTransitionResult {
  normalizedQ: string;
  pureQuestion: boolean;
  isPureResetTurn: boolean;
  currentBrand: string | null;
  currentSubBrand: [string, string] | null;
  currentExplicitPType: ProductType | null;
  currentSinglePType: ProductType | null;
  prevPTypeRaw: ProductType | null;
  categorySwitched: boolean;
  sameGroupPTypeRefinement: boolean;
  broadeningFollowUp: boolean;
  currentEntities: string[];
  prevBrand: string | null;
  brandSwitched: boolean;
  shouldInheritPrevEntities: boolean;
  prevEntities: string[];
  effectiveSubBrand: [string, string] | null;
  detProductType: ProductType | null;
  useCase: UseCase | null;
  effectiveSubjectQuery: string;
  allQueryBrands: string[];
  hasExplicitFilterMutation: boolean;
  implicitExcludedBrands: string[];
}

export function resolveFollowUpTransition(opts: {
  local: ParsedLocalConstraints;
  isFollowUp: boolean;
  prior: ReplayedContext;
}): FollowUpTransitionResult {
  const { local, isFollowUp, prior } = opts;
  const normalizedQ = local.normalizedQuery;
  const pureQuestion = isPureAdviceQuestion(normalizedQ, isFollowUp, local);

  const currentBrand = extractBrand(normalizedQ, null);
  const currentSubBrand = detectSubBrand(normalizedQ);
  const currentExplicitPType = detectExplicitProductType(normalizedQ);
  const currentSinglePType = detectSingleProductType(normalizedQ);
  const prevPTypeRaw = prior.productType;

  // ONLY switch category when the current turn mentions an EXPLICIT product noun/model
  // from a different group (e.g. "fascia cardio" after "scarpe trail", or "orologio Garmin" after "fascia cardio").
  // Activity-only refinements ("Da corsa", "Per trail") AND bare multi-category brand follow-ups ("Marca Garmin")
  // NEVER wipe the active product category!
  const categorySwitched = Boolean(
    currentExplicitPType && prevPTypeRaw &&
    normalizeProductTypeGroup(currentExplicitPType) !== normalizeProductTypeGroup(prevPTypeRaw),
  );
  const sameGroupPTypeRefinement = Boolean(
    !currentExplicitPType && currentSinglePType && prevPTypeRaw &&
    normalizeProductTypeGroup(currentSinglePType) === normalizeProductTypeGroup(prevPTypeRaw),
  );
  const hasExplicitFilterMutation = Boolean(
    local.max_price != null || local.min_price != null || local.size || local.sizes.length > 0 || local.asksMySize ||
    local.gender || local.color || local.store || local.free_shipping || local.on_sale ||
    local.excluded_brands.length > 0 || local.excluded_stores.length > 0 || local.excluded_features.length > 0 ||
    local.sort_by != null || isAnyFilterReset(local),
  );
  const broadeningFollowUp = isFollowUp && (isBroadeningFollowUp(normalizedQ) || local.resetBrand);
  // Explicit "alternative" / "simili" follow-up without re-stating the brand should allow cross-brand alternatives
  // (e.g. "Garmin Forerunner 265" -> "Alternative più economiche sotto 250 euro" surfaces Garmin FR165/FR55 AND Coros Pace 3 / Polar Pacer Pro),
  // whereas "Altri" / "Altri modelli" keeps the active brand (e.g. "New Balance 1906" -> "Altri" keeps New Balance).
  const isCrossBrandAlternative = Boolean(
    isFollowUp &&
    !currentBrand &&
    !currentSubBrand &&
    /\b(alternativ[aeio]|simil[ei]|concorrent[ei]|altri\s+brand|altre\s+marche|di\s+altri\s+(?:brand|march[ei])|di\s+un\s+altro\s+(?:brand|marchio))\b/i.test(normalizedQ),
  );
  const wantsExplicitOtherBrands = Boolean(
    isFollowUp &&
    !currentBrand &&
    !currentSubBrand &&
    /\b(?:altr[io]\s+(?:brand|march[ei])|altr[ae]\s+marche|di\s+un\s+altro\s+(?:brand|marchio))\b/i.test(normalizedQ),
  );
  const implicitExcludedBrands: string[] = (
    wantsExplicitOtherBrands &&
    prior.brand &&
    !local.resetExclusions &&
    !local.resetAllFilters
  )
    ? [prior.brand]
    : [];
  const isPureResetTurn = isFollowUp && isAnyFilterReset(local) && !currentExplicitPType && !currentBrand && !currentSubBrand;

  const prevBrand = (!categorySwitched && !local.resetBrand && !isCrossBrandAlternative) ? prior.brand : null;
  const brandSwitched = Boolean(currentBrand && prevBrand && currentBrand.toLowerCase() !== prevBrand.toLowerCase());

  let rawCurrentEntities = isPureResetTurn ? [] : extractSpecificEntityTokens(normalizedQ, currentBrand);
  // Anti-contamination guardrail: during a filter-mutation follow-up (e.g. "Indosso taglia 42,5", "Calzerei 43", "Spendo max 150€")
  // with NO new brand and NO new product type, a stray Italian verb/filler token MUST NOT wipe prior search context!
  // Only wipe tokens that look like Italian verbs/fillers (e.g. calzerei, vorrei, spendo) — preserve real model switches ("Genesis sotto 140€")!
  const LIKELY_VERB_OR_FILLER_RE = /^(?:indoss\w*|calz\w*|port\w*|vest\w*|spend\w*|pag\w*|vogl\w*|vorre\w*|cerco\w*|trov\w*|mostr\w*|guard\w*|prefer\w*|cerch\w*|prend\w*|compr\w*|veder\w*|vedo|serv\w*|basat\w*|entro|circa|tipo|roba|cos[ae]|solo|tutt[eio]|ancor\w*)$/i;
  if (
    isFollowUp &&
    !categorySwitched &&
    !brandSwitched &&
    !broadeningFollowUp &&
    hasExplicitFilterMutation &&
    !currentBrand &&
    !currentSubBrand &&
    !currentExplicitPType &&
    rawCurrentEntities.length === 1 &&
    !/^\d+$/.test(rawCurrentEntities[0]) &&
    LIKELY_VERB_OR_FILLER_RE.test(rawCurrentEntities[0]) &&
    Boolean(prior.subjectQuery || prior.productType || prior.brand)
  ) {
    rawCurrentEntities = [];
  }
  // Digit-only model version follow-up (e.g. "Garmin Forerunner" -> "165" or "Garmin HRM" -> "200")
  const isDigitOnlyRefinement = isFollowUp &&
    !categorySwitched &&
    !brandSwitched &&
    !broadeningFollowUp &&
    rawCurrentEntities.length > 0 &&
    rawCurrentEntities.every((t) => /^\d+$/.test(t)) &&
    prior.entityTokens.some((t) => !/^\d+$/.test(t));
  const currentEntities = isDigitOnlyRefinement
    ? [...prior.entityTokens.filter((t) => !/^\d+$/.test(t)), ...rawCurrentEntities]
    : rawCurrentEntities;

  const shouldInheritPrevEntities = isFollowUp &&
    currentEntities.length === 0 &&
    !categorySwitched &&
    !brandSwitched &&
    !broadeningFollowUp &&
    !local.resetBrand;

  const prevEntities = shouldInheritPrevEntities ? prior.entityTokens : [];
  const effectiveSubBrand = currentSubBrand ??
    (shouldInheritPrevEntities
      ? (prior.subBrand ?? (prior.subjectQuery ? detectSubBrand(prior.subjectQuery) : null))
      : null);

  const detProductType: ProductType | null = currentExplicitPType ??
    (sameGroupPTypeRefinement ? currentSinglePType : null) ??
    (!categorySwitched ? prevPTypeRaw : null) ??
    currentSinglePType;

  const currentUseCase = detectUseCase(normalizedQ, detProductType);
  const useCase: UseCase | null = currentUseCase ?? (!categorySwitched ? prior.useCase : null);

  // Preserve clean subject query across pure filter/reset/brand-switch/activity/Q&A follow-ups!
  let effectiveSubjectQuery: string;
  if (!isFollowUp || categorySwitched) {
    effectiveSubjectQuery = normalizedQ;
  } else if (isPureResetTurn) {
    const baseSub = prior.subjectQuery ?? normalizedQ;
    effectiveSubjectQuery = (local.resetBrand && prior.brand)
      ? replaceOrStripBrandInSubject(baseSub, prior.brand, null)
      : baseSub;
  } else if (brandSwitched && !currentExplicitPType && currentEntities.length === 0) {
    let baseSw = prior.subjectQuery
      ? replaceOrStripBrandInSubject(prior.subjectQuery, prevBrand, currentBrand)
      : normalizedQ;
    // Also strip prior brand-specific model/entity tokens so "Forerunner 265" -> "Suunto" becomes "orologio gps Suunto"
    if (prior.entityTokens.length > 0) {
      let strippedEnt = baseSw;
      for (const et of prior.entityTokens) {
        strippedEnt = strippedEnt.replace(new RegExp(`\\b${escapeRegExp(et)}\\b`, "gi"), " ");
      }
      strippedEnt = strippedEnt.replace(/\s+/g, " ").trim();
      const onlyBrand = !strippedEnt || strippedEnt.toLowerCase() === (currentBrand ?? "").toLowerCase();
      if (onlyBrand && detProductType) {
        const ptLabels: Partial<Record<ProductType, string>> = {
          gps_watch: "orologio gps",
          shoes: "scarpe running",
          trail_shoes: "scarpe trail",
          heart_rate_monitor: "fascia cardio",
          bike_computer: "ciclocomputer",
          eyewear: "occhiali sportivi",
          padel_racket: "racchetta padel",
          tennis_racket: "racchetta tennis",
          long_sleeve_top: "maglia manica lunga",
          jacket: "giacca",
        };
        baseSw = `${ptLabels[detProductType] ?? ""} ${currentBrand ?? ""}`.trim();
      } else if (!onlyBrand) {
        baseSw = strippedEnt;
      }
    }
    effectiveSubjectQuery = baseSw;
  } else if (isDigitOnlyRefinement) {
    effectiveSubjectQuery = [currentBrand ?? prevBrand, ...currentEntities].filter(Boolean).join(" ");
  } else if (broadeningFollowUp && prior.entityTokens.length > 0 && currentEntities.length === 0) {
    // Strip prior narrow model tokens (e.g. "New balance 1906" -> "Altri" => "New Balance") so broadening fetches other models!
    let broadened = prior.subjectQuery ?? "";
    for (const et of prior.entityTokens) {
      broadened = broadened.replace(new RegExp(`\\b${escapeRegExp(et)}\\b`, "gi"), " ");
    }
    if (isCrossBrandAlternative && prior.brand) {
      broadened = replaceOrStripBrandInSubject(broadened, prior.brand, null);
      if (broadened.trim().toLowerCase() === prior.brand.toLowerCase()) broadened = "";
    }
    broadened = broadened.replace(/\s+/g, " ").trim();
    if (isCrossBrandAlternative) {
      const catLabel = detProductType === "gps_watch"
        ? (useCase === "running_watch" ? "orologio gps running" : "orologio gps sport")
        : detProductType === "shoes"
        ? (useCase === "gym_hyrox" ? "scarpe palestra crossfit" : "scarpe running")
        : detProductType === "trail_shoes"
        ? "scarpe trail running"
        : detProductType === "eyewear"
        ? "occhiali sportivi"
        : detProductType === "padel_racket"
        ? "racchetta padel"
        : detProductType === "tennis_racket"
        ? "racchetta tennis"
        : detProductType === "heart_rate_monitor"
        ? "fascia cardio"
        : detProductType === "bike_computer"
        ? "ciclocomputer gps"
        : detProductType === "jacket"
        ? "giacca sportiva"
        : detProductType === "long_sleeve_top"
        ? "maglia manica lunga"
        : (broadened || normalizedQ);
      effectiveSubjectQuery = catLabel;
    } else {
      effectiveSubjectQuery = broadened || (currentBrand ?? prevBrand ?? normalizedQ);
    }
  } else if (!pureQuestion && (currentExplicitPType || currentEntities.length > 0)) {
    effectiveSubjectQuery = (!currentBrand && prevBrand && !brandSwitched && currentEntities.length > 0)
      ? `${prevBrand} ${normalizedQ}`
      : normalizedQ;
  } else {
    effectiveSubjectQuery = prior.subjectQuery ?? normalizedQ;
  }

  const allQueryBrands = extractAllBrands(normalizedQ);

  return {
    normalizedQ,
    pureQuestion,
    isPureResetTurn,
    currentBrand,
    currentSubBrand,
    currentExplicitPType,
    currentSinglePType,
    prevPTypeRaw,
    categorySwitched,
    sameGroupPTypeRefinement,
    broadeningFollowUp,
    currentEntities,
    prevBrand,
    brandSwitched,
    shouldInheritPrevEntities,
    prevEntities,
    effectiveSubBrand,
    detProductType,
    useCase,
    effectiveSubjectQuery,
    allQueryBrands,
    hasExplicitFilterMutation,
    implicitExcludedBrands,
  };
}

export interface GuardedLlmFilters {
  llmPType: ProductType | null;
  llmMaxPrice: number | null;
  llmMinPrice: number | null;
  llmSize: string | null;
  llmGender: string | null;
  llmColor: ColorConstraint | null;
  llmBrandCandidate: string | null;
}

/**
 * Guards Stage-1 LLM filter outputs so the model can NEVER hallucinate filters (e.g. inventing
 * `gender: "Uomo"` on `"Tutti i brand"`) when the user's current utterance has zero matching signal!
 */
export function guardLlmPlanFilters(
  normalizedQ: string,
  llmPlan: Record<string, unknown> | null,
): GuardedLlmFilters {
  if (!llmPlan) {
    return {
      llmPType: null,
      llmMaxPrice: null,
      llmMinPrice: null,
      llmSize: null,
      llmGender: null,
      llmColor: null,
      llmBrandCandidate: null,
    };
  }

  const llmPTypeRaw = typeof llmPlan.product_type === "string"
    ? llmPlan.product_type.trim().toLowerCase()
    : null;
  const llmPType = llmPTypeRaw && VALID_PRODUCT_TYPES.has(llmPTypeRaw as ProductType)
    ? (llmPTypeRaw as ProductType)
    : null;

  const hasPriceCue = /(?:€|euro|eur|\bsotto\b|\bsopra\b|\boltre\b|\bentro\b|\bfino\s+a|\bbudget\b|\bprezz[oi]\b|\bmax\b|\bmin\b|\bmassimo\b|\bminimo\b|\bsui\b|\bcirca\b|\bmeno\s+di\b|\bpi[uù]\s+di\b|\bunder\b|\bover\b|<=?|>=?|\btra\s+\d+\s+e\s+\d+|\bda\s+\d+\s+a\s+\d+)/i.test(normalizedQ) && /\d/.test(normalizedQ);
  const llmMaxPrice = hasPriceCue ? coercePositiveNumber(llmPlan.max_price) : null;
  const llmMinPrice = hasPriceCue ? coercePositiveNumber(llmPlan.min_price) : null;

  const hasSizeCue = /\b(?:tagli[ae]|numero|misur[ae]|size|tg\.?|us|uk)\s*(?:[23]?x?[sml]{1,2}|\d{1,2}(?:[.,]5)?)\b|\b(?:xxxs|xxs|xs|xl|xxl|xxxl|2xl|3xl)\b/i.test(normalizedQ) ||
    extractBareFootwearSize(normalizedQ) != null;
  const VALID_PARSED_SIZE_RE = /^(?:xxxs|xxs|xs|s|m|l|xl|xxl|xxxl|2xl|3xl|xs\/s|s\/m|m\/l|l\/xl|(?:2[8-9]|3[0-9]|4[0-9]|5[0-2])(?:[.,]5)?)$/i;
  const rawLlmSize = llmPlan.size && String(llmPlan.size).trim().toLowerCase() !== "null"
    ? String(llmPlan.size).trim()
    : null;
  const llmSize = hasSizeCue && rawLlmSize && VALID_PARSED_SIZE_RE.test(rawLlmSize)
    ? normalizeSize(rawLlmSize)
    : null;

  const hasGenderCue = /\b(uomo|uomini|maschil[ei]|ragazzo|mens?|men|man|lui|marito|fidanzato|pap[aà]|donna|donne|femmin[aei]|ragazza|wmns?|women|woman|lei|moglie|fidanzata|mamma)\b/i.test(normalizedQ);
  const llmGender = hasGenderCue && llmPlan.gender && ["Uomo", "Donna"].includes(String(llmPlan.gender))
    ? String(llmPlan.gender)
    : null;

  const hasColorCue = detectColorConstraint(normalizedQ) != null ||
    /\b(color[ei]|scur[oaie]|chiar[oaie]|fluo|pastello|total\s*black|tinta)\b/i.test(normalizedQ);
  const llmColor = hasColorCue && typeof llmPlan.color === "string" && llmPlan.color.trim() && llmPlan.color.trim().toLowerCase() !== "null"
    ? (getColorByKey(llmPlan.color) ?? detectColorConstraint(llmPlan.color))
    : null;

  const llmBrandRaw = llmPlan.brand && String(llmPlan.brand).trim().toLowerCase() !== "null"
    ? String(llmPlan.brand).trim()
    : null;
  const llmBrandCanon = llmBrandRaw ? canonicalizeBrandName(llmBrandRaw) : null;
  const queryBrandsLow = new Set(extractAllBrands(normalizedQ).map((b) => b.toLowerCase()));
  const llmBrandCandidate = llmBrandCanon &&
      KNOWN_BRANDS.some((kb) => kb.toLowerCase() === llmBrandCanon.toLowerCase()) &&
      queryBrandsLow.has(llmBrandCanon.toLowerCase())
    ? KNOWN_BRANDS.find((kb) => kb.toLowerCase() === llmBrandCanon.toLowerCase())!
    : null;

  return {
    llmPType,
    llmMaxPrice,
    llmMinPrice,
    llmSize,
    llmGender,
    llmColor,
    llmBrandCandidate,
  };
}

export type AutoRouteKind = "classic" | "agent_chat" | "agent_shopping";

export function isPriceFairnessQuestion(q: string): boolean {
  const low = q.trim().toLowerCase();
  return /(?:^|[\s,;.!?])(?:(?:[eè]|e['’])\s+(?:un\s+)?(?:buon\s+prezzo|affare|prezzo\s+(?:giusto|onesto|buono|conveniente)|troppo\s+car[ao]|car[ao])|vale\s+la\s+pena(?:\s+(?:a|prender\w*|comprar\w*))?|costa(?:no)?\s+troppo|conviene\s+(?:a|prender\w*|comprar\w*))(?=$|[\s,;.!?])/i.test(low);
}

export function isStandaloneConversationalAdviceQuery(
  q: string,
  local: ParsedLocalConstraints,
): boolean {
  const low = q.trim().toLowerCase();
  if (!low) return false;

  // Explicit purchase / catalog display commands or filter mutations ALWAYS want products
  if (/\b(mostram[ei]|mostran|cerca(?:mi|li|le)?|trovam[ei]|fammi\s+vedere|dove\s+(?:le\s+|li\s+|lo\s+|la\s+)?compr|offerte\b|filtra|ordina|rimuovi|togli|azzera|includi|solo\s+(?:su|da|in|uomo|donna|ner|bianc|blu|ross|verd)|alternative\b|altri\s+modelli)\b/i.test(low)) {
    return false;
  }

  if (
    local.sort_by != null ||
    local.max_price != null ||
    local.min_price != null ||
    local.size != null ||
    local.sizes.length > 0 ||
    local.asksMySize ||
    local.gender != null ||
    local.color != null ||
    local.store != null ||
    local.free_shipping ||
    local.on_sale ||
    local.min_discount != null ||
    local.excluded_brands.length > 0 ||
    local.excluded_stores.length > 0 ||
    local.excluded_features.length > 0 ||
    isAnyFilterReset(local)
  ) {
    return false;
  }

  // Price-fairness checks (only when NO explicit catalog filters are present)
  if (isPriceFairnessQuestion(low)) {
    return true;
  }

  // Fit, durability, technical specs, conceptual comparisons ("Meglio X o Y") & pros/cons questions
  if (
    /\bmeglio\s+[^?!.,]{2,60}\s+o\s+[^?!.,]{2,60}/i.test(low) ||
    /(?:^|[\s,;.!?])(?:come\s+(?:calza(?:no|re)?|vest(?:e|ono|ire)?|vanno|sono|funzion(?:a|ano)?)|quant[oi]\s+(?:km\s+)?dura(?:no)?|quanto\s+pesa(?:no)?|qual\s+[eè]\s+(?:il\s+)?(?:drop|peso)|che\s+differenza\s+c['’][eè]|differenza\s+tra|rispetto\s+a(?:ll[ae]|i)?|va(?:nno)?\s+bene\s+per|(?:[eè]|e['’])\s+adatt[ao]\s+per|sono\s+adatt[ei]\s+per|hanno\s+(?:la\s+piastra|il\s+carbonio|le\s+tasche)|recension[ei]|parer[ei]|opinion[ei]|pro\s+e\s+contro)(?=$|[\s,;.!?])/i.test(low)
  ) {
    return true;
  }

  // Shoe rotation builder & conceptual running / gear questions without explicit catalog lookup
  if (
    /\b(?:costruiscimi\s+una\s+rotazione|rotazione(?:\s+a\s+\d+)?\s+(?:di\s+)?scarp[ae])\b/i.test(low) ||
    (/\b(?:drop\s+\d+|piastra\s+in\s+carbonio|pronazion[ei]|supinazion[ei]|rotazione\s+scarp[ae])\b/i.test(low) && low.includes("?")) ||
    /\b(?:differenza\s+tra\s+drop)\b/i.test(low)
  ) {
    return true;
  }

  // Open consultation / onboarding advice questions (no explicit "cerca/trovami/mostrami")
  if (
    /\b(?:che\s+\w+(?:\s+\w+){0,4}\s+mi\s+consigl|qual[ei]\s+\w+(?:\s+\w+){0,4}\s+mi\s+consigl|cosa\s+(?:mi\s+consigl|prendere)|mi\s+consigl[ia]|consigliami|voglio\s+iniziare\s+a|vorrei\s+iniziare\s+a|(?:mi\s+)?aiut(?:i|ami)\s+a\s+scegliere|non\s+so\s+(?:cosa|quale)\s+scegliere|che\s+scarpe\s+prendere|quali\s+scarpe\s+prendere)\b/i.test(low)
  ) {
    return true;
  }

  if (
    /\b(?:consigli[ao]|consigliami|che\s+scarp[ae]|qual[ei]\s+scarp[ae]|qual[ei]\s+orologi|qual[ei]\s+racchett)\b/i.test(low) &&
    (low.includes("?") || /\b(?:\d+\s*kg|principiant|prima\s+mezza|mezza\s+maratona|maratona|tallon|ginocchi|schiena|fascite|pianta\s+larg|piede\s+piatt|passo|ritmo)\b/i.test(low))
  ) {
    return true;
  }

  return false;
}

export function needsOnlineWebSearch(
  q: string,
  _isFollowUp: boolean,
  isClarificationOnly: boolean,
): boolean {
  if (isClarificationOnly) return false;
  const low = q.trim().toLowerCase();
  if (!low || /^(?:ciao|salve|buongiorno|buonasera|grazie|perfetto|ok|okay|va\s+bene)[!.?\s]*$/i.test(low)) {
    return false;
  }
  return /\b(?:calz[aio]\w*|vest[eio]\w*|pianta|strett[aeo]|larg[aho]\w*|mez+a\s+taglia|taglia\s+esatta|dura(?:no|ta)?|km|chilometr\w*|drop|peso|pesa(?:no)?|schiuma|foam|piastra|carbon\w*|stack|altezza|mm|batteria|autonomia|gps|multibanda|vs|versus|rispetto\s+a|differenz[ae]|meglio|peggio|recension[ei]|parer[ei]|opinion[ei]|pro\s+e\s+contro|come\s+vanno|come\s+sono|novit[aà]|uscita|nuov[oa]\s+modello|maratona|mezza\s+maratona|mezza|trail|triathlon|pronat\w*|supinat\w*|fascite|tallon|ginocchi|\d+\s*kg|rotazion[ei]|listino|prezzo\s+(?:giusto|pieno|ufficiale)|buon\s+prezzo|affare|vale\s+la\s+pena)\b/i.test(low);
}

export function resolveProceedToCatalogModels(
  q: string,
  recommendedModels: string[],
): { shouldSearchRecommended: boolean; selectedModels: string[] } {
  const cleanModels = recommendedModels.map((m) => m.trim()).filter((m) => m.length >= 2).slice(0, 6);
  if (cleanModels.length === 0) {
    return { shouldSearchRecommended: false, selectedModels: [] };
  }

  const low = q.trim().toLowerCase();
  if (!low) {
    return { shouldSearchRecommended: false, selectedModels: [] };
  }

  // User explicitly declined or closed the topic
  if (/\b(?:no|non\s+ora|grazie\s+mille|basta\s+cos[iì]|nient['’]altro)\b/i.test(low) &&
      !/\b(?:cerca|mostra|prezz|offert|trova)\b/i.test(low)) {
    return { shouldSearchRecommended: false, selectedModels: [] };
  }

  // If user pivots to a brand NOT present in recommendedModels, do not reuse old recommendations (word-boundary safe!)
  const joinedModelsLow = cleanModels.join(" ").toLowerCase();
  const queryBrands = extractAllBrands(low);
  if (queryBrands.length > 0 && !queryBrands.some((b) => new RegExp(`\\b${escapeRegExp(b.toLowerCase())}\\b`, "i").test(joinedModelsLow))) {
    return { shouldSearchRecommended: false, selectedModels: [] };
  }

  // If user switched to a different explicit product category that does not match recommendedModels
  const explicitPt = detectExplicitProductType(low);
  if (explicitPt) {
    const modelsPt = detectExplicitProductType(joinedModelsLow);
    if (modelsPt && normalizeProductTypeGroup(explicitPt) !== normalizeProductTypeGroup(modelsPt)) {
      return { shouldSearchRecommended: false, selectedModels: [] };
    }
  }

  // Don't treat conversational follow-up questions ("ok ma va bene per piedi piatti?") as proceed-to-catalog triggers!
  if (low.includes("?") && /\b(?:va\s+bene|adatt[aeio]|calza|veste|differenz|meglio|peso|dura|consigl)\b/i.test(low) &&
      !/\b(?:cerca|trova|mostra|prezz|offert|negoz)\b/i.test(low)) {
    return { shouldSearchRecommended: false, selectedModels: [] };
  }

  const proceedIntent = /\b(?:s[iì]|ok|okay|va\s+bene|procedi|vai|cerca(?:li|le|meli|mele)?|trov(?:ali|ale|ameli|amele)?|mostra(?:mi|meli|mele|ne)?|fammi\s+vedere|vediamol[eio]|quanto\s+costa(?:no)?|che\s+prezz[oi]|prezzi|offerte|negozi|su\s+fitmatch|quest[eio]\s+modelli|quei\s+modelli|tutt[eio]\s+(?:e\s+)?\d*|il\s+primo|la\s+prima|il\s+secondo|la\s+seconda|il\s+terzo|la\s+terza|il\s+quarto|la\s+quarta|nella\s+mia\s+taglia)\b/i.test(low);
  if (!proceedIntent) {
    return { shouldSearchRecommended: false, selectedModels: [] };
  }

  // Check ordinal selection first
  const ordinalRules: Array<[RegExp, number]> = [
    [/\b(?:il\s+primo|la\s+prima|n\.?\s*1|numero\s*1)\b/i, 0],
    [/\b(?:il\s+secondo|la\s+seconda|n\.?\s*2|numero\s*2)\b/i, 1],
    [/\b(?:il\s+terzo|la\s+terza|n\.?\s*3|numero\s*3)\b/i, 2],
    [/\b(?:il\s+quarto|la\s+quarta|n\.?\s*4|numero\s*4)\b/i, 3],
  ];
  for (const [re, idx] of ordinalRules) {
    if (re.test(low) && idx < cleanModels.length) {
      return { shouldSearchRecommended: true, selectedModels: [cleanModels[idx]] };
    }
  }

  // Check if user named specific recommended model(s)
  const namedSubset = cleanModels.filter((modelName) => {
    const ent = extractSpecificEntityTokens(modelName, extractBrand(modelName, null));
    if (ent.length > 0) {
      return ent.every((tok) => new RegExp(`\\b${escapeRegExp(tok)}\\b`, "i").test(low));
    }
    return low.includes(modelName.toLowerCase());
  });
  if (namedSubset.length > 0 && namedSubset.length < cleanModels.length) {
    return { shouldSearchRecommended: true, selectedModels: namedSubset };
  }

  return { shouldSearchRecommended: true, selectedModels: cleanModels.slice(0, 4) };
}

export interface ReferenceModelAlternative {
  isAlternative: boolean;
  referenceText: string | null;
  referenceBrand: string | null;
  wantsCheaper: boolean;
}

export function detectReferenceModelAlternative(q: string): ReferenceModelAlternative {
  const low = (q ?? "").trim().toLowerCase();
  if (!low) return { isAlternative: false, referenceText: null, referenceBrand: null, wantsCheaper: false };
  const m = low.match(
    /\b(?:tipo|simil[ei]\s+a(?:ll[ae]|i|gli)?|alternativ[ae]\s+a(?:ll[ae]|i|gli)?|al\s+posto\s+d(?:i|ell[ae]|egli)|come\s+(?:le|il|la|i|gli)?)\s+([^,;.?!]+?)(?=\s+(?:ma|per[oò]|invece|che|sotto|pi[uù]\s+economic|meno\s+car)|$)/i,
  );
  if (!m) return { isAlternative: false, referenceText: null, referenceBrand: null, wantsCheaper: false };
  const refText = m[1].trim();
  const refBrand = extractBrand(refText, null);
  const wantsCheaper = /\b(meno\s+car\w*|pi[uù]\s+economic\w*|cost[ai]\w*\s+(?:di\s+)?meno|prezz[oi]\s+(?:pi[uù]\s+)?bass|budget|sotto)\b/i.test(low);
  const hasExplicitAltCue = /\b(tipo|simil[ei]\s+a|alternativ[ae]\s+a|al\s+posto\s+d)\b/i.test(m[0]) || wantsCheaper;
  if (!hasExplicitAltCue || refText.length < 3) {
    return { isAlternative: false, referenceText: null, referenceBrand: null, wantsCheaper: false };
  }
  // Avoid false positive on "come calza" / "come sono"
  if (/^(?:calz|vest|vanno|sono|funzion|corsa|running|trail)\b/i.test(refText)) {
    return { isAlternative: false, referenceText: null, referenceBrand: null, wantsCheaper: false };
  }
  return { isAlternative: true, referenceText: refText, referenceBrand: refBrand, wantsCheaper };
}

export function classifyAutoSearchRoute(opts: {
  normalizedQ: string;
  mode: string | null;
  isFollowUp: boolean;
  hasUserImage: boolean;
  local: ParsedLocalConstraints;
  transition: FollowUpTransitionResult;
  prior: ReplayedContext;
}): AutoRouteKind {
  if (opts.mode === "classic") return "classic";
  if (opts.hasUserImage) return "agent_shopping";

  const standaloneAdvice = isStandaloneConversationalAdviceQuery(opts.normalizedQ, opts.local);

  if (opts.isFollowUp) {
    const proceed = resolveProceedToCatalogModels(opts.normalizedQ, opts.prior.recommendedModels);
    if (proceed.shouldSearchRecommended && opts.prior.lastResponseKind === "agent_chat") {
      return "agent_shopping";
    }
    if (opts.transition.pureQuestion || standaloneAdvice) {
      return "agent_chat";
    }
    return "agent_shopping";
  }

  // First turn
  if (opts.mode === "deep_dive") {
    return standaloneAdvice ? "agent_chat" : "agent_shopping";
  }

  if (standaloneAdvice) {
    return "agent_chat";
  }

  const low = opts.normalizedQ.trim().toLowerCase();
  const refAlt = detectReferenceModelAlternative(opts.normalizedQ);
  const words = low.split(/\s+/).filter((w) => w.length >= 2);
  const hasExplicitShoppingAdvisoryOrComparison =
    refAlt.isAlternative ||
    opts.transition.allQueryBrands.length >= 2 ||
    /\b(?:confronta|confronto|\bvs\b|versus|differenz[ae]|miglior[ie]|consigli[ao]|consigliami|trovami|rotazione|tipo\b|simil[ei]\b|alternativ[ae]\b|meno\s+car\w*|pi[uù]\s+economic\w*|per\s+(?:camminar\w*|stare\s+in\s+piedi|fare|gara|maratona|mezza|trail|palestra|squat|hyrox|triathlon|inverno|pioggia|principiant\w*|appoggio|ginocchi\w*|schiena|pronat\w*|supinat\w*|pesant\w*)|con\s+(?:mappe|tasch\w*|batteria|piastra|caviglia|conduzione)|mappe\s+offline|batteria\s+lunga|caviglia\s+alta|conduzione\s+ossea|tutto\s+il\s+giorno|erba\s+sintetica|fotocromatic\w*|antiappannamento)\b/i.test(low) ||
    (words.length >= 5 && !(opts.transition.currentBrand != null && opts.transition.currentEntities.length >= 1 && words.length <= 6));

  if (hasExplicitShoppingAdvisoryOrComparison) {
    return "agent_shopping";
  }

  return "classic";
}
