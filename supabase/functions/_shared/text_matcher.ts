// ============================================================================
// General Space-, Compound-, Punctuation- & Typo-Invariant Text Matcher
// Single source of truth shared across query tokenization, SQL term expansion,
// and candidate verification/scoring. Zero hardcoded model dictionaries.
// ============================================================================

const UNIT_SUFFIX_RE = /^(?:mm|cm|km|kg|gr|ml|lt|gb|tb|hz|mah|spf|uv|fps|bpm|w|l|g)$/i;

const GENERIC_TIER_MODIFIERS = new Set([
  "pro", "max", "lite", "light", "se", "og", "plus", "ultra",
  "mid", "low", "high", "wide", "v2", "v3", "v4", "v5",
]);

const COMPOUND_MERGE_STOPWORDS = new Set([
  // Italian/English generic nouns, prepositions, gender & apparel words that should NEVER be glued into a model name
  "da", "di", "del", "della", "dei", "degli", "delle", "per", "con", "senza", "su", "in", "al", "alla", "ai", "alle",
  "il", "lo", "la", "le", "gli", "un", "una", "uno", "ed", "o", "ma", "non", "solo",
  "uomo", "uomini", "donna", "donne", "unisex", "junior", "kids", "bambino", "bambina", "men", "mens", "women", "womens", "wmns", "male", "female",
  "scarpa", "scarpe", "shoe", "shoes", "sneaker", "sneakers", "scarpini", "scarponi", "stivali", "ciabatte", "sandali",
  "running", "corsa", "trail", "strada", "road", "gara", "maratona", "palestra", "gym", "calcio", "calcetto", "basket", "tennis", "padel", "pallavolo", "nuoto", "ciclismo", "bici", "sci", "trekking", "hiking", "outdoor",
  "maglia", "maglietta", "tshirt", "canotta", "felpa", "giacca", "jacket", "pantaloni", "pantaloncini", "shorts", "leggings", "tights", "calzamaglia", "calze", "calzini", "socks", "cappellino", "cappello", "berretto", "guanti", "zaino", "borsa", "borraccia",
  "orologio", "smartwatch", "sportwatch", "gps", "fascia", "cardio", "ciclocomputer", "occhiali", "occhialini", "racchetta", "rullo", "rulli", "cuffie", "auricolari",
  "manica", "maniche", "lunga", "lunghe", "corta", "corte", "termica", "termico", "impermeabile", "impermeabili", "waterproof", "antivento", "traspirante", "traspiranti",
  "nero", "nera", "neri", "nere", "bianco", "bianca", "bianchi", "bianche", "blu", "rosso", "rossa", "verde", "giallo", "gialla", "grigio", "grigia", "rosa", "viola", "arancione", "black", "white", "blue", "red", "green", "yellow", "grey", "gray", "pink", "orange",
  "offerta", "offerte", "sconto", "sconti", "prezzo", "migliori", "migliore", "economiche", "economico", "taglia", "numero", "misura", "gratis", "gratuita", "spedizione",
]);

/**
 * Unicode-safe accent/diacritic folding & lowercasing.
 */
export function foldSearchText(s: string): string {
  return (s ?? "")
    .normalize("NFD")
    .replace(/[\u0300-\u036f]/g, "")
    .replace(/ß/g, "ss")
    .replace(/[øØ]/g, "o")
    .replace(/[łŁ]/g, "l")
    .replace(/[æÆ]/g, "ae")
    .replace(/[œŒ]/g, "oe")
    .toLowerCase();
}

/**
 * Splits glued alpha-digit tokens when clearly a word + model number (e.g. "pegasus41" -> ["pegasus", "41"],
 * "superblast3" -> ["superblast", "3"], "gt2000" -> ["gt", "2000"], "1080v14" -> ["1080", "v14"]),
 * while keeping compact model codes intact ("xt6", "at10", "h10", "v15", "x1", "f50", "tx5", "2in1", "47mm").
 */
export function splitGluedAlphaDigitForEntities(tok: string): string[] {
  const clean = foldSearchText(tok).replace(/[^a-z0-9]/g, "");
  if (!clean) return [];

  // Preserve measurement/unit tokens like "47mm", "30l", "250g", "10k", "21k", "42k"
  if (/^\d+(?:mm|cm|km|kg|gr|ml|lt|gb|hz|mah|k|w|l|g)$/i.test(clean)) {
    return [clean];
  }
  // Preserve "2in1", "3in1"
  if (/^\d+in\d+$/i.test(clean)) {
    return [clean];
  }
  // Split "<3+ digits><v + digits>" (e.g. "1080v14" -> ["1080", "v14"], "880v15" -> ["880", "v15"])
  const numV = clean.match(/^(\d{3,})(v\d{1,2})$/);
  if (numV) {
    return [numV[1], numV[2]];
  }
  // Split "<3+ letters><digits>" (e.g. "pegasus41" -> ["pegasus", "41"], "superblast3" -> ["superblast", "3"], "forerunner265" -> ["forerunner", "265"])
  const alpha3Num = clean.match(/^([a-z]{3,})(\d+)$/);
  if (alpha3Num) {
    return [alpha3Num[1], alpha3Num[2]];
  }
  // Split "<2 letters><3+ digits>" (e.g. "gt2000" -> ["gt", "2000"], "fr265" -> ["fr", "265"])
  const alpha2Num3 = clean.match(/^([a-z]{2})(\d{3,})$/);
  if (alpha2Num3) {
    return [alpha2Num3[1], alpha2Num3[2]];
  }
  // Split "<3+ digits><3+ letters>" (e.g. "1080fresh" -> ["1080", "fresh"])
  const num3Alpha3 = clean.match(/^(\d{3,})([a-z]{3,})$/);
  if (num3Alpha3 && !UNIT_SUFFIX_RE.test(num3Alpha3[2])) {
    return [num3Alpha3[1], num3Alpha3[2]];
  }
  return [clean];
}

/**
 * Splits ANY alpha-digit boundary (including short codes like "xt6" -> ["xt", "6"], "at10" -> ["at", "10"],
 * "v14" -> ["v", "14"]) for bidirectional haystack indexing & secondary matching.
 */
export function splitAnyAlphaDigitBoundary(tok: string): string[] {
  const clean = foldSearchText(tok).replace(/[^a-z0-9]/g, "");
  if (!clean) return [];
  if (!/[a-z]/.test(clean) || !/\d/.test(clean)) return [clean];
  const parts = clean.match(/[a-z]+|\d+/g) ?? [clean];
  if (parts.length === 2 && /^\d+$/.test(parts[0]) && UNIT_SUFFIX_RE.test(parts[1])) {
    return [clean];
  }
  return parts;
}

/**
 * Optimal String Alignment (Damerau-Levenshtein) distance with early exit when distance > maxDist.
 * Counts substitution, insertion, deletion, and adjacent character transposition each as cost 1.
 */
export function damerauLevenshtein(a: string, b: string, maxDist = 2): number {
  if (a === b) return 0;
  const la = a.length;
  const lb = b.length;
  if (Math.abs(la - lb) > maxDist) return maxDist + 1;
  if (la === 0) return lb;
  if (lb === 0) return la;

  let prevPrev = new Int32Array(lb + 1);
  let prev = new Int32Array(lb + 1);
  let curr = new Int32Array(lb + 1);

  for (let j = 0; j <= lb; j++) prev[j] = j;

  for (let i = 1; i <= la; i++) {
    curr[0] = i;
    let rowMin = i;
    const ai = a.charCodeAt(i - 1);
    for (let j = 1; j <= lb; j++) {
      const bj = b.charCodeAt(j - 1);
      const cost = ai === bj ? 0 : 1;
      let val = Math.min(
        prev[j] + 1,      // deletion
        curr[j - 1] + 1,  // insertion
        prev[j - 1] + cost, // substitution
      );
      if (
        i > 1 &&
        j > 1 &&
        ai === b.charCodeAt(j - 2) &&
        a.charCodeAt(i - 2) === bj
      ) {
        const transp = prevPrev[j - 2] + 1;
        if (transp < val) val = transp;
      }
      curr[j] = val;
      if (val < rowMin) rowMin = val;
    }
    if (rowMin > maxDist) return maxDist + 1;
    const tmp = prevPrev;
    prevPrev = prev;
    prev = curr;
    curr = tmp;
  }

  return prev[lb];
}

/**
 * Computes multiset symmetric difference (L1 distance on character counts) between two lowercase ASCII strings.
 * Distinguishes pure omissions/transpositions ("forunner" vs "forerunner": symDiff=2, "supreblst" vs "superblast": symDiff=1)
 * from distinct sibling models sharing a prefix ("cloudswift" vs "cloudrift": symDiff=3, "cloudtilt" vs "cloudrift": symDiff=4).
 */
function charMultisetSymDiff(a: string, b: string): number {
  const counts = new Int32Array(128);
  for (let i = 0; i < a.length; i++) {
    const c = a.charCodeAt(i);
    if (c < 128) counts[c]++;
  }
  for (let i = 0; i < b.length; i++) {
    const c = b.charCodeAt(i);
    if (c < 128) counts[c]--;
  }
  let diff = 0;
  for (let i = 0; i < 128; i++) {
    diff += Math.abs(counts[i]);
  }
  return diff;
}

/**
 * Precision-safe generalized fuzzy match for pure-alpha model tokens:
 *  - NEVER fuzzy-matches digits or alphanumeric version codes (prevents 165 <-> 265, v14 <-> v15)
 *  - Distance 1: allowed on words with maxLen >= 5 and minLen >= 4 (len 5 requires matching/transposed initial)
 *  - Distance 2: allowed on long words (maxLen >= 8, minLen >= 6) with matching/transposed initial AND
 *    multiset symmetric difference <= 2 (catches "forunner", "clodmonstr", "supreblst", "speegot",
 *    while rejecting sibling collisions like "cloudswift" <-> "cloudrift" or "cloudtilt" <-> "cloudrift")
 */
export function isFuzzyAlphaMatch(aRaw: string, bRaw: string): boolean {
  const a = foldSearchText(aRaw).trim();
  const b = foldSearchText(bRaw).trim();
  if (!a || !b) return false;
  if (a === b) return true;
  if (/\d/.test(a) || /\d/.test(b)) return false;

  const maxLen = Math.max(a.length, b.length);
  const minLen = Math.min(a.length, b.length);
  if (maxLen < 5 || minLen < 4) return false;

  const maxAllowed = maxLen >= 8 && minLen >= 6 ? 2 : 1;
  const dist = damerauLevenshtein(a, b, maxAllowed);
  if (dist > maxAllowed) return false;

  const initialCompatible =
    a[0] === b[0] ||
    (a.length >= 2 && b.length >= 2 && a[0] === b[1] && a[1] === b[0]);

  if (dist === 1) {
    if (maxLen === 5 && !initialCompatible) return false;
    return true;
  }

  // dist === 2 (only reachable when maxLen >= 8 && minLen >= 6)
  if (!initialCompatible) return false;
  return charMultisetSymDiff(a, b) <= 2;
}

export interface CompiledHaystack {
  wordSet: Set<string>;
  alphaWords: string[];
  bigramSet: Set<string>;
  alphaBigrams: string[];
  trigramSet: Set<string>;
}

/**
 * Strips bracket metadata from structured product IDs (e.g. "asics superblast 3 [shoes] [Adult]" -> "asics superblast 3")
 * so product IDs can safely participate in text matching without injecting category/gender noise.
 */
export function extractCleanProductIdSlug(productId: string | null | undefined): string {
  if (!productId) return "";
  if (productId.startsWith("barcode:")) return "";
  return productId.replace(/\s*\[[^\]]+\]\s*/g, " ").replace(/\s+/g, " ").trim();
}

/**
 * Builds segment-isolated word, bigram, and short-trigram indexes from product text segments
 * (canonical_name, clean id slug, brand, offer titles). Keeping segments separate prevents
 * cross-field false bigrams between the end of one title and the start of the next.
 */
export function compileHaystack(segments: string | string[]): CompiledHaystack {
  const segList = Array.isArray(segments) ? segments : [segments];
  const wordSet = new Set<string>();
  const alphaWordSet = new Set<string>();
  const bigramSet = new Set<string>();
  const alphaBigramSet = new Set<string>();
  const trigramSet = new Set<string>();

  for (const seg of segList) {
    if (!seg) continue;
    const folded = foldSearchText(seg);
    const rawWords = folded.split(/[^a-z0-9]+/).filter(Boolean);
    if (rawWords.length === 0) continue;

    for (let i = 0; i < rawWords.length; i++) {
      const w = rawWords[i];
      wordSet.add(w);
      if (w.length >= 4 && !/\d/.test(w)) {
        alphaWordSet.add(w);
      }

      // Add alpha-digit split pieces into wordSet (e.g. "gt2000" -> "gt", "2000"; "xt6" -> "xt", "6")
      const splitParts = splitAnyAlphaDigitBoundary(w);
      if (splitParts.length > 1) {
        for (const sp of splitParts) {
          wordSet.add(sp);
          if (sp.length >= 4 && !/\d/.test(sp)) {
            alphaWordSet.add(sp);
          }
        }
      }

      // Adjacent bigram within the SAME segment (e.g. "zoom" + "fly" -> "zoomfly", "xt" + "6" -> "xt6")
      if (i + 1 < rawWords.length) {
        const w2 = rawWords[i + 1];
        const bi = w + w2;
        bigramSet.add(bi);
        if (bi.length >= 6 && !/\d/.test(bi)) {
          alphaBigramSet.add(bi);
        }
      }

      // Adjacent trigram of short tokens within the SAME segment (e.g. "air" + "max" + "90" -> "airmax90", "2" + "in" + "1" -> "2in1")
      if (i + 2 < rawWords.length) {
        const w2 = rawWords[i + 1];
        const w3 = rawWords[i + 2];
        if (w.length <= 5 && w2.length <= 5 && w3.length <= 5) {
          trigramSet.add(w + w2 + w3);
        }
      }
    }
  }

  return {
    wordSet,
    alphaWords: Array.from(alphaWordSet),
    bigramSet,
    alphaBigrams: Array.from(alphaBigramSet),
    trigramSet,
  };
}

export type TokenMatchKind = "exact" | "fuzzy" | "none";

/**
 * Matches a single query token against a compiled or raw haystack:
 *  - Exact word match, adjacent bigram match ("zoomfly" -> "zoom fly", "xt6" -> "xt 6"), or trigram match ("airmax90")
 *  - Exact split alpha-digit match ("pegasus41" -> "pegasus" + "41")
 *  - Generalized Damerau-Levenshtein fuzzy match against single words, alpha bigrams, or split alpha+exact digit
 */
export function matchSingleToken(
  token: string,
  haystack: string | string[] | CompiledHaystack,
): TokenMatchKind {
  const clean = foldSearchText(token).replace(/[^a-z0-9]/g, "");
  if (!clean) return "none";

  const hay = isCompiledHaystack(haystack) ? haystack : compileHaystack(haystack);

  if (hay.wordSet.has(clean) || hay.bigramSet.has(clean) || hay.trigramSet.has(clean)) {
    return "exact";
  }

  // Bidirectional alpha-digit split (e.g. query "pegasus41" against haystack "pegasus ... 41" or "at10" against "at 10")
  const splitParts = splitAnyAlphaDigitBoundary(clean);
  if (splitParts.length >= 2) {
    if (splitParts.every((p) => hay.wordSet.has(p))) {
      return "exact";
    }
    // Fuzzy alpha part + exact numeric part (e.g. "pegassus41" -> fuzzy("pegasus") + exact("41"))
    if (
      splitParts.length === 2 &&
      !/\d/.test(splitParts[0]) &&
      /^\d+$/.test(splitParts[1]) &&
      splitParts[0].length >= 5 &&
      hay.wordSet.has(splitParts[1])
    ) {
      for (const hw of hay.alphaWords) {
        if (isFuzzyAlphaMatch(splitParts[0], hw)) return "fuzzy";
      }
    }
    return "none";
  }

  // Fuzzy pure-alpha match against both single words AND adjacent bigrams ("zoomfli" -> "zoomfly")
  if (!/\d/.test(clean) && clean.length >= 5) {
    for (const hw of hay.alphaWords) {
      if (isFuzzyAlphaMatch(clean, hw)) return "fuzzy";
    }
    if (clean.length >= 6) {
      for (const hb of hay.alphaBigrams) {
        if (isFuzzyAlphaMatch(clean, hb)) return "fuzzy";
      }
    }
  }

  return "none";
}

function isCompiledHaystack(x: unknown): x is CompiledHaystack {
  return Boolean(x && typeof x === "object" && "wordSet" in x && "bigramSet" in x);
}

export interface EntityMatchResult {
  matchedCount: number;
  exactCount: number;
  fuzzyCount: number;
  compoundMatchedCount: number;
  matchedDistinctiveAlpha: boolean;
  perTokenStatus: TokenMatchKind[];
}

/**
 * Matches an ordered list of query entity tokens against product text segments with full
 * space-, compound-, hyphen-, alpha-digit-, and typo-invariance:
 *  - Split compounds: ["super", "blast", "3"] -> matches "Asics Superblast 3" (3/3 exact!)
 *  - Split compound + typo: ["super", "blst", "3"] -> matches "Asics Superblast 3" (2 fuzzy + 1 exact!)
 *  - Merged compounds: ["zoomfly", "6"] -> matches "Nike Zoom Fly 6" (2/2 exact!)
 *  - Glued alpha-digit: ["pegasus41"] or ["xt6"] -> matches "Nike Pegasus 41" / "Salomon XT 6"
 *  - Split short code: ["xt", "6"] -> matches "Salomon XT6"
 *  - Precision preserved: ["adios", "pro", "4"] does NOT match "Adidas Daily 4" (matchedDistinctiveAlpha = false)
 */
export function matchEntityTokensAgainstText(
  entityTokens: string[],
  haystack: string | string[] | CompiledHaystack,
): EntityMatchResult {
  const n = entityTokens.length;
  if (n === 0) {
    return {
      matchedCount: 0,
      exactCount: 0,
      fuzzyCount: 0,
      compoundMatchedCount: 0,
      matchedDistinctiveAlpha: true,
      perTokenStatus: [],
    };
  }

  const hay = isCompiledHaystack(haystack) ? haystack : compileHaystack(haystack);
  const cleaned = entityTokens.map((t) => foldSearchText(t).replace(/[^a-z0-9]/g, ""));
  const status: TokenMatchKind[] = new Array(n).fill("none");
  const isCompoundSpan: boolean[] = new Array(n).fill(false);

  // Pass 1: Exact adjacent compound merges (2-token and 3-token) into a single haystack word
  // Handles ["super", "blast"] -> "superblast", ["ultra", "boost"] -> "ultraboost", ["xt", "6"] -> "xt6"
  for (let i = 0; i < n - 1; i++) {
    const a = cleaned[i];
    const b = cleaned[i + 1];
    if (!a || !b) continue;
    const joined2 = a + b;
    if (joined2.length >= 3 && hay.wordSet.has(joined2)) {
      status[i] = "exact";
      status[i + 1] = "exact";
      isCompoundSpan[i] = true;
      isCompoundSpan[i + 1] = true;
    }
  }
  for (let i = 0; i < n - 2; i++) {
    const a = cleaned[i];
    const b = cleaned[i + 1];
    const c = cleaned[i + 2];
    if (!a || !b || !c) continue;
    if (a.length <= 5 && b.length <= 5 && c.length <= 5) {
      const joined3 = a + b + c;
      if (joined3.length >= 5 && (hay.wordSet.has(joined3) || hay.bigramSet.has(joined3))) {
        status[i] = "exact";
        status[i + 1] = "exact";
        status[i + 2] = "exact";
        isCompoundSpan[i] = true;
        isCompoundSpan[i + 1] = true;
        isCompoundSpan[i + 2] = true;
      }
    }
  }

  // Pass 2: Single-token exact match (wordSet, bigramSet, trigramSet, or alpha-digit split)
  for (let i = 0; i < n; i++) {
    if (status[i] === "exact") continue;
    const tok = cleaned[i];
    if (!tok) continue;
    if (hay.wordSet.has(tok) || hay.bigramSet.has(tok) || hay.trigramSet.has(tok)) {
      status[i] = "exact";
      continue;
    }
    const parts = splitAnyAlphaDigitBoundary(tok);
    if (parts.length >= 2 && parts.every((p) => hay.wordSet.has(p))) {
      status[i] = "exact";
    }
  }

  // Pass 3: Fuzzy adjacent compound merges (handles BOTH split AND typo simultaneously, e.g. ["super", "blst"] -> "superblast"!)
  for (let i = 0; i < n - 1; i++) {
    if (status[i] === "exact" && status[i + 1] === "exact") continue;
    const a = cleaned[i];
    const b = cleaned[i + 1];
    if (!a || !b || /\d/.test(a) || /\d/.test(b)) continue;
    const joined2 = a + b;
    if (joined2.length < 6) continue;

    let hit = false;
    for (const hw of hay.alphaWords) {
      if (isFuzzyAlphaMatch(joined2, hw)) {
        hit = true;
        break;
      }
    }
    if (!hit) {
      for (const hb of hay.alphaBigrams) {
        if (isFuzzyAlphaMatch(joined2, hb)) {
          hit = true;
          break;
        }
      }
    }
    if (hit) {
      if (status[i] === "none") status[i] = "fuzzy";
      if (status[i + 1] === "none") status[i + 1] = "fuzzy";
      isCompoundSpan[i] = true;
      isCompoundSpan[i + 1] = true;
    }
  }

  // Pass 4: Single-token fuzzy match for remaining unmatched tokens
  for (let i = 0; i < n; i++) {
    if (status[i] !== "none") continue;
    const tok = cleaned[i];
    if (!tok) continue;
    const singleHit = matchSingleToken(tok, hay);
    if (singleHit !== "none") {
      status[i] = singleHit;
    }
  }

  let matchedCount = 0;
  let exactCount = 0;
  let fuzzyCount = 0;
  let compoundMatchedCount = 0;
  for (let i = 0; i < n; i++) {
    if (status[i] !== "none") {
      matchedCount++;
      if (status[i] === "exact") exactCount++;
      else fuzzyCount++;
      if (isCompoundSpan[i]) compoundMatchedCount++;
    }
  }

  // Distinctive alpha verification:
  // Any non-digit, non-generic-modifier token counts as distinctive; AND a compound-merged span
  // like ["ultra", "boost"] -> "ultraboost" is also distinctive even if one half ("ultra") is generic!
  const distinctiveIndices: number[] = [];
  for (let i = 0; i < n; i++) {
    const tok = cleaned[i];
    if (!tok || /^\d+$/.test(tok)) continue;
    if (!GENERIC_TIER_MODIFIERS.has(tok) || isCompoundSpan[i]) {
      distinctiveIndices.push(i);
    }
  }
  const matchedDistinctiveAlpha = distinctiveIndices.length === 0
    ? true
    : distinctiveIndices.some((idx) => status[idx] !== "none");

  return {
    matchedCount,
    exactCount,
    fuzzyCount,
    compoundMatchedCount,
    matchedDistinctiveAlpha,
    perTokenStatus: status,
  };
}

/**
 * Generates compact/compound and alpha-digit-normalized SQL search variants for a query term
 * WITHOUT any hardcoded model list.
 * Examples:
 *  - "Asics super blast 3" -> ["Asics superblast 3"]
 *  - "On cloud monster 3"  -> ["On cloudmonster 3"]
 *  - "Nike pegasus41"      -> ["Nike pegasus 41"]
 *  - "Salomon xt6"         -> ["Salomon xt 6"]
 *  - "Salomon xt 6"        -> ["Salomon xt6"]
 */
export function generateCompoundTermVariants(
  term: string,
  brand?: string | null,
): string[] {
  const clean = (term ?? "").replace(/\s+/g, " ").trim();
  if (!clean || clean.length < 3) return [];

  const brandTokSet = new Set(
    brand ? foldSearchText(brand).split(/[^a-z0-9]+/).filter((t) => t.length >= 2) : [],
  );
  const rawTokens = clean.split(/\s+/).filter(Boolean);
  const variants: string[] = [];
  const seen = new Set<string>([clean.toLowerCase()]);

  const pushVariant = (v: string) => {
    const norm = v.replace(/\s+/g, " ").trim();
    const low = norm.toLowerCase();
    if (norm.length >= 3 && !seen.has(low)) {
      seen.add(low);
      variants.push(norm);
    }
  };

  // 1. Alpha-digit split variant ("Nike pegasus41" -> "Nike pegasus 41", "Salomon xt6" -> "Salomon xt 6")
  let hadAlphaDigitSplit = false;
  const splitTokens: string[] = [];
  for (const tok of rawTokens) {
    const parts = splitAnyAlphaDigitBoundary(tok);
    if (parts.length >= 2 && !/^v\d+$/i.test(tok) && !/^\d+in\d+$/i.test(tok)) {
      splitTokens.push(...parts);
      hadAlphaDigitSplit = true;
    } else {
      splitTokens.push(tok);
    }
  }
  if (hadAlphaDigitSplit) {
    pushVariant(splitTokens.join(" "));
  }

  // 2. Adjacent non-brand, non-stopword alpha pair merge ("Asics super blast 3" -> "Asics superblast 3")
  const foldedTokens = rawTokens.map((t) => foldSearchText(t).replace(/[^a-z0-9]/g, ""));
  const isMergeableAlpha = (f: string): boolean =>
    f.length >= 2 &&
    !/\d/.test(f) &&
    !brandTokSet.has(f) &&
    !COMPOUND_MERGE_STOPWORDS.has(f);

  for (let i = 0; i < rawTokens.length - 1; i++) {
    const fa = foldedTokens[i];
    const fb = foldedTokens[i + 1];
    if (isMergeableAlpha(fa) && isMergeableAlpha(fb) && (fa.length + fb.length) >= 5) {
      const merged = [
        ...rawTokens.slice(0, i),
        `${rawTokens[i]}${rawTokens[i + 1]}`,
        ...rawTokens.slice(i + 2),
      ].join(" ");
      pushVariant(merged);
      if (variants.length >= 3) break;
    }
  }

  // 3. Adjacent short alpha code (1-2 chars) + digits merge ("Salomon xt 6" -> "Salomon xt6", "Nox at 10" -> "Nox at10", "Asics gt 2000" -> "Asics gt2000")
  for (let i = 0; i < rawTokens.length - 1; i++) {
    const fa = foldedTokens[i];
    const fb = foldedTokens[i + 1];
    if (
      fa.length >= 1 &&
      fa.length <= 2 &&
      /^[a-z]+$/.test(fa) &&
      !brandTokSet.has(fa) &&
      !COMPOUND_MERGE_STOPWORDS.has(fa) &&
      /^\d+$/.test(fb)
    ) {
      const merged = [
        ...rawTokens.slice(0, i),
        `${rawTokens[i]}${rawTokens[i + 1]}`,
        ...rawTokens.slice(i + 2),
      ].join(" ");
      pushVariant(merged);
      if (variants.length >= 4) break;
    }
  }

  return variants.slice(0, 3);
}
