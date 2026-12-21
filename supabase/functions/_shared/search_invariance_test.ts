import {
  buildCatalogSearchTerms,
  cleanDisplayProductName,
  detectSingleProductType,
  extractBrand,
  extractSpecificEntityTokens,
  generateCompoundTermVariants,
  matchEntityTokensAgainstText,
  scoreAndGateProducts,
  type OfferOut,
} from "./catalog.ts";
import { damerauLevenshtein, isFuzzyAlphaMatch } from "./text_matcher.ts";

function assert(cond: boolean, msg: string) {
  if (!cond) throw new Error(`ASSERTION FAILED: ${msg}`);
}

function assertEq<T>(actual: T, expected: T, msg: string) {
  const a = JSON.stringify(actual);
  const e = JSON.stringify(expected);
  if (a !== e) {
    throw new Error(`ASSERTION FAILED: ${msg}\n  expected: ${e}\n  actual:   ${a}`);
  }
}

interface MockCatalogSpec {
  id: string;
  canonical_name: string;
  brand: string;
  category: string;
  gender?: string;
  price?: number;
  extraOfferTitles?: string[];
}

const REAL_CATALOG_CORPUS: MockCatalogSpec[] = [
  // Road & Race Running Shoes (compound, spaced, numbered, v-prefixed, hyphenated)
  { id: "asics superblast 3 [shoes] [Adult]", canonical_name: "Asics Superblast 3", brand: "Asics", category: "shoes", price: 154.9 },
  { id: "asics superblast 2 [shoes] [Adult]", canonical_name: "Asics Superblast 2", brand: "Asics", category: "shoes", price: 179.9 },
  { id: "asics novablast 6 [shoes] [Adult]", canonical_name: "Asics Novablast 6", brand: "Asics", category: "shoes", price: 129.9 },
  { id: "asics novablast 5 [shoes] [Adult]", canonical_name: "Asics Novablast 5", brand: "Asics", category: "shoes", price: 99.0 },
  { id: "asics kayano 33 [shoes] [Adult]", canonical_name: "Asics Gel Kayano 33", brand: "Asics", category: "shoes", price: 159.0 },
  { id: "asics nimbus 28 [shoes] [Adult]", canonical_name: "Asics Nimbus 28", brand: "Asics", category: "shoes", price: 149.0 },
  { id: "asics cumulus 28 [shoes] [Adult]", canonical_name: "Asics Cumulus 28", brand: "Asics", category: "shoes", price: 119.0 },
  { id: "asics gt 2000 15 [shoes] [Adult]", canonical_name: "Asics Gt 2000 15", brand: "Asics", category: "shoes", price: 125.0 },
  { id: "asics metaspeed sky paris [shoes] [Adult]", canonical_name: "Asics Metaspeed Sky Paris", brand: "Asics", category: "shoes", price: 249.0 },
  { id: "asics magic speed 5 [shoes] [Adult]", canonical_name: "Asics Magic Speed 5", brand: "Asics", category: "shoes", price: 145.0 },
  { id: "nike zoom fly 6 [shoes] [Adult]", canonical_name: "Nike Zoom Fly 6", brand: "Nike", category: "shoes", price: 139.0 },
  { id: "nike pegasus 41 [shoes] [Adult]", canonical_name: "Nike Pegasus 41", brand: "Nike", category: "shoes", price: 94.9 },
  { id: "nike pegasus 42 [shoes] [Adult]", canonical_name: "Nike Pegasus 42", brand: "Nike", category: "shoes", price: 129.9 },
  { id: "nike vaporfly 4 [shoes] [Adult]", canonical_name: "Nike Vaporfly 4", brand: "Nike", category: "shoes", price: 219.0 },
  { id: "nike alphafly 3 [shoes] [Adult]", canonical_name: "Nike Alphafly 3", brand: "Nike", category: "shoes", price: 269.0 },
  { id: "nike vomero 18 [shoes] [Adult]", canonical_name: "Nike Vomero 18", brand: "Nike", category: "shoes", price: 134.9 },
  { id: "nike air max 90 [shoes] [Adult]", canonical_name: "Nike Air Max 90", brand: "Nike", category: "shoes", price: 119.0 },
  { id: "adidas adizero adios pro 4 [shoes] [Adult]", canonical_name: "Adidas Adizero Adios Pro 4", brand: "Adidas", category: "shoes", price: 199.0 },
  { id: "adidas adizero boston 13 [shoes] [Adult]", canonical_name: "Adidas Adizero Boston 13", brand: "Adidas", category: "shoes", price: 124.9 },
  { id: "adidas ultraboost 5 [shoes] [Adult]", canonical_name: "Adidas Ultraboost 5", brand: "Adidas", category: "shoes", price: 139.0 },
  { id: "adidas daily 4 [shoes] [Adult]", canonical_name: "Adidas Daily 4", brand: "Adidas", category: "shoes", price: 54.9 },
  { id: "adidas questar 4 [shoes] [Adult]", canonical_name: "Adidas Questar 4", brand: "Adidas", category: "shoes", price: 64.9 },
  { id: "on cloudmonster 3 [shoes] [Adult]", canonical_name: "Cloudmonster 3", brand: "On", category: "shoes", price: 179.0 },
  { id: "on cloudsurfer 2 [shoes] [Adult]", canonical_name: "Cloudsurfer 2", brand: "On", category: "shoes", price: 159.0 },
  { id: "on cloudboom strike [shoes] [Adult]", canonical_name: "Cloudboom Strike", brand: "On", category: "shoes", price: 279.0 },
  { id: "on cloudswift 4 [shoes] [Adult]", canonical_name: "Cloudswift 4", brand: "On", category: "shoes", price: 165.0 },
  { id: "on cloudrift [shoes] [Adult]", canonical_name: "Cloudrift", brand: "On", category: "shoes", price: 145.0 },
  { id: "on cloudtilt [shoes] [Adult]", canonical_name: "Cloudtilt", brand: "On", category: "shoes", price: 169.0 },
  { id: "hoka clifton 11 [shoes] [Adult]", canonical_name: "Hoka Clifton 11", brand: "Hoka", category: "shoes", price: 139.0 },
  { id: "hoka bondi 9 [shoes] [Adult]", canonical_name: "Hoka Bondi 9", brand: "Hoka", category: "shoes", price: 159.0 },
  { id: "hoka speedgoat 7 [shoes] [Adult]", canonical_name: "Hoka Speedgoat 7", brand: "Hoka", category: "trail_running", price: 149.0 },
  { id: "hoka cielo x1 [shoes] [Adult]", canonical_name: "Hoka Cielo X1", brand: "Hoka", category: "shoes", price: 249.0 },
  { id: "saucony endorphin speed 5 [shoes] [Adult]", canonical_name: "Saucony Endorphin Speed 5", brand: "Saucony", category: "shoes", price: 169.0 },
  { id: "saucony endorphin pro 5 [shoes] [Adult]", canonical_name: "Saucony Endorphin Pro 5", brand: "Saucony", category: "shoes", price: 219.0 },
  { id: "saucony triumph 24 [shoes] [Adult]", canonical_name: "Saucony Triumph 24", brand: "Saucony", category: "shoes", price: 149.0 },
  { id: "brooks glycerin 22 [shoes] [Adult]", canonical_name: "Brooks Glycerin 22", brand: "Brooks", category: "shoes", price: 155.0 },
  { id: "brooks hyperion max 2 [shoes] [Adult]", canonical_name: "Brooks Hyperion Max 2", brand: "Brooks", category: "shoes", price: 169.0 },
  { id: "new balance 1080 v15 [shoes] [Adult]", canonical_name: "New Balance 1080 V15", brand: "New Balance", category: "shoes", price: 159.0 },
  { id: "new balance rebel v5 [shoes] [Adult]", canonical_name: "New Balance Rebel V5", brand: "New Balance", category: "shoes", price: 135.0 },
  { id: "new balance supercomp elite v4 [shoes] [Adult]", canonical_name: "New Balance Supercomp Elite V4", brand: "New Balance", category: "shoes", price: 239.0 },
  { id: "mizuno wave rider 28 [shoes] [Adult]", canonical_name: "Mizuno Wave Rider 28", brand: "Mizuno", category: "shoes", price: 129.0 },
  { id: "mizuno wave rebellion pro 3 [shoes] [Adult]", canonical_name: "Mizuno Wave Rebellion Pro 3", brand: "Mizuno", category: "shoes", price: 219.0 },
  { id: "puma deviate nitro 4 [shoes] [Adult]", canonical_name: "Puma Deviate Nitro 4", brand: "Puma", category: "shoes", price: 149.0 },
  // Trail & Outdoor
  { id: "salomon speedcross 6 [trail_running] [Adult]", canonical_name: "Salomon Speedcross 6", brand: "Salomon", category: "trail_running", price: 109.0 },
  { id: "salomon xt 6 [shoes] [Adult]", canonical_name: "Salomon Xt 6", brand: "Salomon", category: "shoes", price: 165.0 },
  { id: "salomon s lab ultra 3 [trail_running] [Adult]", canonical_name: "Salomon S Lab Ultra 3", brand: "Salomon", category: "trail_running", price: 189.0 },
  { id: "la sportiva ultra raptor 2 [trail_running] [Adult]", canonical_name: "La Sportiva Ultra Raptor 2", brand: "La Sportiva", category: "trail_running", price: 139.0 },
  // Sports Tech (GPS watches, bike computers, HRM, headphones)
  { id: "garmin forerunner 265 [gps_watch]", canonical_name: "Garmin Forerunner 265", brand: "Garmin", category: "gps_watch", price: 379.0 },
  { id: "garmin forerunner 165 [gps_watch]", canonical_name: "Garmin Forerunner 165", brand: "Garmin", category: "gps_watch", price: 229.0 },
  { id: "garmin fenix 8 [gps_watch]", canonical_name: "Garmin Fenix 8", brand: "Garmin", category: "gps_watch", price: 899.0 },
  { id: "garmin edge 840 [cycling]", canonical_name: "Garmin Edge 840", brand: "Garmin", category: "cycling", price: 389.0 },
  { id: "coros pace 4 [gps_watch]", canonical_name: "Coros Pace 4", brand: "Coros", category: "gps_watch", price: 249.0 },
  { id: "polar h10 [sensor]", canonical_name: "Polar Fascia Cardio H10", brand: "Polar", category: "sensor", price: 79.0 },
  { id: "shokz openrun pro 2 [gear]", canonical_name: "Shokz Openrun Pro 2", brand: "Shokz", category: "gear", price: 179.0 },
  // Padel, Tennis, Football, Eyewear, Hydration
  { id: "nox at10 [racket]", canonical_name: "Nox At10 Genius", brand: "Nox", category: "racket", price: 219.0 },
  { id: "babolat pure drive [racket]", canonical_name: "Babolat Pure Drive", brand: "Babolat", category: "racket", price: 189.0 },
  { id: "adidas top sala [football_boots] [Adult]", canonical_name: "Adidas Top Sala Competition", brand: "Adidas", category: "football_boots", price: 69.0 },
  { id: "oakley jawbreaker [eyewear]", canonical_name: "Oakley Jawbreaker", brand: "Oakley", category: "eyewear", price: 149.0 },
  { id: "salomon active skin 12 [hydration]", canonical_name: "Salomon Active Skin 12", brand: "Salomon", category: "hydration", price: 99.0 },
];

function makeMockInternal(spec: MockCatalogSpec) {
  const offer: OfferOut = {
    store_id: "misterrunning",
    store_name: "Mister Running",
    product_id: spec.id,
    title: `${spec.canonical_name} Uomo`,
    brand: spec.brand,
    price: spec.price ?? 120,
    original_price: null,
    discount_pct: null,
    savings: null,
    url: `https://example.com/${spec.id.replace(/\s+/g, "-")}`,
    image_url: "https://cdn.example.com/img.jpg",
    gallery_images: null,
    available_sizes: ["41", "42", "42.5", "43", "44"],
    variant_name: null,
    in_stock: true,
    shipping_cost: 0,
    total_price: spec.price ?? 120,
    is_free_shipping: true,
    shipping_label: "Gratis",
    free_shipping_threshold: null,
    courier: null,
  };
  return {
    id: spec.id,
    canonical_name: spec.canonical_name,
    brand: spec.brand,
    category: spec.category,
    gender: spec.gender ?? "Uomo",
    image_url: offer.image_url,
    gallery_images: null,
    offers: [offer],
    best_price: offer.price,
    highest_price: offer.price,
    cross_store_savings: 0,
    distinct_store_count: 2,
    best_offer_size_count: 5,
    broad_stock_best_price: offer.price,
    available_sizes: offer.available_sizes,
    lexical_score: 80,
    semantic_similarity: 0,
    rrf_score: 0,
    relevance_score: 0,
    matched_entity_count: 0,
    matched_exact_count: 0,
    matched_distinctive_alpha: true,
    matched_digit_exact: false,
    freshest_checked_at_ms: Date.now(),
  };
}

function runPipelineOnCorpus(query: string) {
  const brand = extractBrand(query, null);
  const productType = detectSingleProductType(query);
  const entityTokens = extractSpecificEntityTokens(query, brand);
  const searchTerms = buildCatalogSearchTerms({
    rawQuery: query,
    keywords: [query],
    brand,
    productType,
    entityTokens,
    isComparison: false,
  });
  const candidates = REAL_CATALOG_CORPUS.map(makeMockInternal);
  const ranked = scoreAndGateProducts(candidates, {
    rawQuery: query,
    searchTerms,
    brand,
    productType,
    entityTokens,
    isComparison: false,
    gender: "Uomo",
  });
  return { brand, productType, entityTokens, searchTerms, ranked };
}

Deno.test("Property 1: Split compound words find the exact product #1 across ALL brands & categories", () => {
  const splitCases: Array<[string, string]> = [
    ["ASICS super blast 3 uomo", "asics superblast 3 [shoes] [Adult]"],
    ["asics nova blast 6 uomo", "asics novablast 6 [shoes] [Adult]"],
    ["asics meta speed sky paris", "asics metaspeed sky paris [shoes] [Adult]"],
    ["on cloud monster 3 uomo", "on cloudmonster 3 [shoes] [Adult]"],
    ["on cloud surfer 2", "on cloudsurfer 2 [shoes] [Adult]"],
    ["on cloud boom strike", "on cloudboom strike [shoes] [Adult]"],
    ["adidas ultra boost 5 uomo", "adidas ultraboost 5 [shoes] [Adult]"],
    ["adidas adi zero boston 13", "adidas adizero boston 13 [shoes] [Adult]"],
    ["hoka speed goat 7", "hoka speedgoat 7 [shoes] [Adult]"],
    ["salomon speed cross 6", "salomon speedcross 6 [trail_running] [Adult]"],
    ["garmin fore runner 265", "garmin forerunner 265 [gps_watch]"],
    ["nike vapor fly 4", "nike vaporfly 4 [shoes] [Adult]"],
    ["nike alpha fly 3", "nike alphafly 3 [shoes] [Adult]"],
    ["new balance super comp elite v4", "new balance supercomp elite v4 [shoes] [Adult]"],
    ["shokz open run pro 2", "shokz openrun pro 2 [gear]"],
    ["oakley jaw breaker", "oakley jawbreaker [eyewear]"],
  ];

  for (const [query, expectedId] of splitCases) {
    const res = runPipelineOnCorpus(query);
    assert(
      res.ranked.length > 0 && res.ranked[0].id === expectedId,
      `Split compound '${query}' expected #1=${expectedId}, got top=${res.ranked[0]?.id ?? "EMPTY"} (entities=${JSON.stringify(res.entityTokens)}, terms=${JSON.stringify(res.searchTerms)})`,
    );
  }
});

Deno.test("Property 2: Merged multi-word model names find the exact product #1 (bidirectional compound invariance)", () => {
  const mergedCases: Array<[string, string]> = [
    ["nike zoomfly 6 uomo", "nike zoom fly 6 [shoes] [Adult]"],
    ["asics gelkayano 33", "asics kayano 33 [shoes] [Adult]"],
    ["asics magicspeed 5", "asics magic speed 5 [shoes] [Adult]"],
    ["asics gt2000 15", "asics gt 2000 15 [shoes] [Adult]"],
    ["mizuno waverider 28", "mizuno wave rider 28 [shoes] [Adult]"],
    ["nike airmax 90", "nike air max 90 [shoes] [Adult]"],
    ["adidas adiospro 4", "adidas adizero adios pro 4 [shoes] [Adult]"],
    ["saucony endorphinspeed 5", "saucony endorphin speed 5 [shoes] [Adult]"],
    ["la sportiva ultraraptor 2", "la sportiva ultra raptor 2 [trail_running] [Adult]"],
    ["salomon xt6", "salomon xt 6 [shoes] [Adult]"],
    ["salomon activeskin 12", "salomon active skin 12 [hydration]"],
    ["babolat puredrive", "babolat pure drive [racket]"],
    ["adidas topsala", "adidas top sala [football_boots] [Adult]"],
    ["nox at 10", "nox at10 [racket]"],
  ];

  for (const [query, expectedId] of mergedCases) {
    const res = runPipelineOnCorpus(query);
    assert(
      res.ranked.length > 0 && res.ranked[0].id === expectedId,
      `Merged compound '${query}' expected #1=${expectedId}, got top=${res.ranked[0]?.id ?? "EMPTY"} (entities=${JSON.stringify(res.entityTokens)})`,
    );
  }
});

Deno.test("Property 3: Glued alpha-digit version tokens (pegasus41, superblast3, 1080v15) find exact version #1", () => {
  const gluedCases: Array<[string, string]> = [
    ["nike pegasus41 uomo", "nike pegasus 41 [shoes] [Adult]"],
    ["nike pegasus42 uomo", "nike pegasus 42 [shoes] [Adult]"],
    ["asics superblast3 uomo", "asics superblast 3 [shoes] [Adult]"],
    ["asics novablast6", "asics novablast 6 [shoes] [Adult]"],
    ["hoka clifton11", "hoka clifton 11 [shoes] [Adult]"],
    ["hoka bondi9", "hoka bondi 9 [shoes] [Adult]"],
    ["garmin fenix8", "garmin fenix 8 [gps_watch]"],
    ["garmin forerunner265", "garmin forerunner 265 [gps_watch]"],
    ["garmin edge840", "garmin edge 840 [cycling]"],
    ["new balance 1080v15", "new balance 1080 v15 [shoes] [Adult]"],
    ["new balance rebelv5", "new balance rebel v5 [shoes] [Adult]"],
    ["asics nimbus28", "asics nimbus 28 [shoes] [Adult]"],
    ["on cloudmonster3", "on cloudmonster 3 [shoes] [Adult]"],
  ];

  for (const [query, expectedId] of gluedCases) {
    const res = runPipelineOnCorpus(query);
    assert(
      res.ranked.length > 0 && res.ranked[0].id === expectedId,
      `Glued alpha-digit '${query}' expected #1=${expectedId}, got top=${res.ranked[0]?.id ?? "EMPTY"} (entities=${JSON.stringify(res.entityTokens)})`,
    );
  }
});

Deno.test("Property 4: Programmatic typo fuzzing (delete, transpose, split+typo) recovers exact model #1", () => {
  const typoCases: Array<[string, string]> = [
    // Single-char deletion / transposition / substitution
    ["asics superblst 3 uomo", "asics superblast 3 [shoes] [Adult]"],
    ["asics supreblast 3", "asics superblast 3 [shoes] [Adult]"],
    ["asics novablst 6", "asics novablast 6 [shoes] [Adult]"],
    ["nike pegsus 41", "nike pegasus 41 [shoes] [Adult]"],
    ["hoka cliftton 11", "hoka clifton 11 [shoes] [Adult]"],
    ["garmin foreruner 265", "garmin forerunner 265 [gps_watch]"],
    ["garmin forunner 265", "garmin forerunner 265 [gps_watch]"],
    ["adidas ultraboots 5", "adidas ultraboost 5 [shoes] [Adult]"],
    ["saucony endrophin pro 5", "saucony endorphin pro 5 [shoes] [Adult]"],
    ["brooks glycerne 22", "brooks glycerin 22 [shoes] [Adult]"],
    ["hoka speedgot 7", "hoka speedgoat 7 [shoes] [Adult]"],
    ["on cloudmonstr 3", "on cloudmonster 3 [shoes] [Adult]"],
    ["oakley jawbreker", "oakley jawbreaker [eyewear]"],
    // Combined split + typo & merged + typo
    ["asics super blst 3 uomo", "asics superblast 3 [shoes] [Adult]"],
    ["asics supreblst 3 uomo", "asics superblast 3 [shoes] [Adult]"],
    ["on clod monstr 3", "on cloudmonster 3 [shoes] [Adult]"],
    ["nike zoom fli 6", "nike zoom fly 6 [shoes] [Adult]"],
    ["nike zoomfli 6", "nike zoom fly 6 [shoes] [Adult]"],
  ];

  for (const [query, expectedId] of typoCases) {
    const res = runPipelineOnCorpus(query);
    assert(
      res.ranked.length > 0 && res.ranked[0].id === expectedId,
      `Typo query '${query}' expected #1=${expectedId}, got top=${res.ranked[0]?.id ?? "EMPTY"}`,
    );
  }

  // Programmatic perturbation over EVERY >= 7-char alpha model token in corpus (delete middle char & transpose middle pair)
  const autoTested: Array<{ name: string; id: string }> = [
    { name: "Asics Superblast 3", id: "asics superblast 3 [shoes] [Adult]" },
    { name: "Asics Novablast 6", id: "asics novablast 6 [shoes] [Adult]" },
    { name: "Nike Pegasus 41", id: "nike pegasus 41 [shoes] [Adult]" },
    { name: "Nike Vaporfly 4", id: "nike vaporfly 4 [shoes] [Adult]" },
    { name: "Nike Alphafly 3", id: "nike alphafly 3 [shoes] [Adult]" },
    { name: "Hoka Clifton 11", id: "hoka clifton 11 [shoes] [Adult]" },
    { name: "Hoka Speedgoat 7", id: "hoka speedgoat 7 [shoes] [Adult]" },
    { name: "Brooks Glycerin 22", id: "brooks glycerin 22 [shoes] [Adult]" },
    { name: "Saucony Triumph 24", id: "saucony triumph 24 [shoes] [Adult]" },
    { name: "Adidas Ultraboost 5", id: "adidas ultraboost 5 [shoes] [Adult]" },
    { name: "Salomon Speedcross 6", id: "salomon speedcross 6 [trail_running] [Adult]" },
    { name: "Garmin Forerunner 265", id: "garmin forerunner 265 [gps_watch]" },
    { name: "Oakley Jawbreaker", id: "oakley jawbreaker [eyewear]" },
  ];

  for (const item of autoTested) {
    const words = item.name.split(" ");
    const targetIdx = words.findIndex((w, idx) => idx > 0 && /^[a-zA-Z]{7,}$/.test(w));
    if (targetIdx < 0) continue;
    const orig = words[targetIdx];
    const mid = Math.floor(orig.length / 2);

    // 1. Delete 1 char in middle
    const delWords = [...words];
    delWords[targetIdx] = orig.slice(0, mid) + orig.slice(mid + 1);
    const delQ = delWords.join(" ");
    const delRes = runPipelineOnCorpus(delQ);
    assert(
      delRes.ranked.length > 0 && delRes.ranked[0].id === item.id,
      `Auto-delete '${delQ}' expected #1=${item.id}, got ${delRes.ranked[0]?.id ?? "EMPTY"}`,
    );

    // 2. Transpose 2 adjacent chars in middle
    if (orig[mid] !== orig[mid + 1]) {
      const trWords = [...words];
      trWords[targetIdx] = orig.slice(0, mid) + orig[mid + 1] + orig[mid] + orig.slice(mid + 2);
      const trQ = trWords.join(" ");
      const trRes = runPipelineOnCorpus(trQ);
      assert(
        trRes.ranked.length > 0 && trRes.ranked[0].id === item.id,
        `Auto-transpose '${trQ}' expected #1=${item.id}, got ${trRes.ranked[0]?.id ?? "EMPTY"}`,
      );
    }
  }
});

Deno.test("Property 5: Order permutations, hyphens & diacritics are invariant", () => {
  const cases: Array<[string, string]> = [
    ["uomo 3 super blast asics", "asics superblast 3 [shoes] [Adult]"],
    ["265 fore runner garmin", "garmin forerunner 265 [gps_watch]"],
    ["garmin fēnix 8", "garmin fenix 8 [gps_watch]"],
    ["asics gel-kayano 33", "asics kayano 33 [shoes] [Adult]"],
    ["asics gt-2000 15", "asics gt 2000 15 [shoes] [Adult]"],
    ["salomon s/lab ultra 3", "salomon s lab ultra 3 [trail_running] [Adult]"],
    ["salomon s-lab ultra 3", "salomon s lab ultra 3 [trail_running] [Adult]"],
  ];

  for (const [query, expectedId] of cases) {
    const res = runPipelineOnCorpus(query);
    assert(
      res.ranked.length > 0 && res.ranked[0].id === expectedId,
      `Permutation/diacritic '${query}' expected #1=${expectedId}, got top=${res.ranked[0]?.id ?? "EMPTY"}`,
    );
  }
});

Deno.test("Property 6: Strict precision — fake SKUs return [] and sibling models NEVER cross-contaminate", () => {
  const fakeQueries = [
    "Adidas Xyzzy 9999",
    "Nike Quantum 500",
    "Asics Teleporter 7",
    "Hoka Moonwalker 4",
    "Garmin Warpdrive 900",
    "Saucony Nebulax 3",
    "Brooks Starlight 12",
    "Salomon Hoverboot 8",
    "On Cloudunicorn 5",
    "Puma Rocketship 2",
  ];

  for (const fq of fakeQueries) {
    const res = runPipelineOnCorpus(fq);
    assertEq(res.ranked.length, 0, `Fake SKU '${fq}' MUST return 0 products (no hallucination!), got ${res.ranked.map((r) => r.canonical_name).join(", ")}`);
  }

  // Sibling model precision guards (especially shared-prefix families like On Cloud*)
  assertEq(isFuzzyAlphaMatch("cloudswift", "cloudrift"), false, "cloudswift must NOT fuzzy-match cloudrift");
  assertEq(isFuzzyAlphaMatch("cloudtilt", "cloudrift"), false, "cloudtilt must NOT fuzzy-match cloudrift");
  assertEq(isFuzzyAlphaMatch("novablast", "superblast"), false, "novablast must NOT fuzzy-match superblast");
  assertEq(isFuzzyAlphaMatch("165", "265"), false, "numeric 165 must NEVER fuzzy-match 265");
  assertEq(damerauLevenshtein("superblast", "superblst", 2), 1, "1-deletion distance is 1");
  assertEq(damerauLevenshtein("superblast", "supreblast", 2), 1, "1-transposition distance is 1");

  // Wrong generation / wrong sibling never beats exact model
  const cloudriftRes = runPipelineOnCorpus("On Cloudrift");
  assertEq(cloudriftRes.ranked.length, 1, "On Cloudrift returns ONLY Cloudrift, not Cloudswift/Cloudtilt");
  assertEq(cloudriftRes.ranked[0].id, "on cloudrift [shoes] [Adult]", "Exact Cloudrift match");

  const adiosProRes = runPipelineOnCorpus("Adidas Adios Pro 4");
  assert(
    adiosProRes.ranked.every((r) => r.id === "adidas adizero adios pro 4 [shoes] [Adult]"),
    "Adidas Adios Pro 4 NEVER leaks Adidas Daily 4 or Questar 4",
  );

  // Isolated generic prefix "super" alone must NOT falsely match "Superblast"
  const superOnlyMatch = matchEntityTokensAgainstText(["super", "3"], "Asics Superblast 3");
  assertEq(superOnlyMatch.matchedDistinctiveAlpha, false, "'super' alone does not match 'superblast'");
});

Deno.test("Property 7: General compound term generation & consensus display-name cleanup", () => {
  const superVariants = generateCompoundTermVariants("Asics super blast 3", "Asics");
  assert(superVariants.includes("Asics superblast 3"), `Expected 'Asics superblast 3' in ${JSON.stringify(superVariants)}`);

  const xtVariants = generateCompoundTermVariants("Salomon xt 6", "Salomon");
  assert(xtVariants.includes("Salomon xt6"), `Expected 'Salomon xt6' in ${JSON.stringify(xtVariants)}`);

  const pegVariants = generateCompoundTermVariants("Nike pegasus41", "Nike");
  assert(pegVariants.includes("Nike pegasus 41"), `Expected 'Nike pegasus 41' in ${JSON.stringify(pegVariants)}`);

  // Statistical consensus strips ANY unseen colorway without static regexes
  assertEq(
    cleanDisplayProductName(
      "Asics Superblast 3 Fosforescente",
      [
        { title: "Asics Superblast 3 - Black" },
        { title: "Asics Superblast 3 - Illuminate Yellow" },
        { title: "Asics Superblast 3 - White Blue" },
        { title: "Asics Superblast 3 Fosforescente" },
      ],
      "Asics",
    ),
    "Asics Superblast 3",
    "Consensus strips unseen colorway 'Fosforescente'",
  );

  assertEq(
    cleanDisplayProductName(
      "Nike Zoom Fly 6 Lemon Venom Antracite",
      [
        { title: "Nike Zoom Fly 6 Black White" },
        { title: "Nike Zoom Fly 6 Crimson" },
        { title: "Nike Zoom Fly 6 Volt" },
        { title: "Nike Zoom Fly 6 Lemon Venom Antracite" },
      ],
      "Nike",
    ),
    "Nike Zoom Fly 6",
    "Consensus strips unseen multi-word colorway 'Lemon Venom Antracite'",
  );

  // Garment core nouns are NEVER over-trimmed when stores mix IT/EN nouns
  assertEq(
    cleanDisplayProductName(
      "Nike Pro Shorts",
      [
        { title: "Nike Pro Pantaloncini Uomo" },
        { title: "Nike Pro Pantaloncino Nero" },
        { title: "Nike Pro Pantaloncini Dri-Fit" },
      ],
      "Nike",
    ),
    "Nike Pro Shorts",
    "Garment core noun 'Shorts' is preserved even when Italian offers say 'Pantaloncini'",
  );
});
