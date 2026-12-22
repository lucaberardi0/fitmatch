import {
  brandMatchesFamily,
  buildCanonicalMergeKey,
  buildCatalogSearchTerms,
  buildSizeVariantsForSql,
  cleanDisplayProductName,
  computeBestCouponForOffer,
  computeOfferStats,
  detectExplicitProductType,
  detectSingleProductType,
  detectSubBrand,
  detectUseCase,
  didResponseUseWebSearch,
  evaluateDeterministicFastPath,
  extractAllBrands,
  extractBareFootwearSize,
  extractBrand,
  extractExcludedBrands,
  extractExcludedStores,
  extractSpecificEntityTokens,
  extractStoreFilter,
  extractWebSourcesFromMessage,
  formatDisplayProductName,
  getAllowedCategoriesForProductType,
  getBlockedCategoriesForProductType,
  inferGenderFromOffers,
  isBroadeningFollowUp,
  isFringeShoeResidueOffer,
  isProductCompatible,
  isValidImageUrl,
  type MatchedProductOut,
  matchesResolvedModel,
  mergeResolvedModelResults,
  modelFamilyKey,
  needsDescriptiveModelResolution,
  normalizeProductTypeGroup,
  normalizeSize,
  offerMatchesGender,
  parseResolvedModelsPayload,
  type ResolvedModelCandidate,
  resolveStoreById,
  sanitizeOfferSizesForCategory,
  sortByGenerationProximity,
  sortOffersForUsableBestPrice,
  stripStoreMentions,
  tokenMatchesText,
  type OfferOut,
} from "./catalog.ts";

function assert(cond: unknown, msg: string): void {
  if (!cond) throw new Error(`Assertion failed: ${msg}`);
}

function assertEq<T>(actual: T, expected: T, msg: string): void {
  const a = JSON.stringify(actual);
  const e = JSON.stringify(expected);
  if (a !== e) throw new Error(`${msg}\n  expected: ${e}\n  actual:   ${a}`);
}

Deno.test("detectExplicitProductType vs detectSingleProductType prevents false category switches on activity follow-ups", () => {
  assertEq(detectExplicitProductType("Long sleeve acg"), "long_sleeve_top", "long sleeve acg explicit");
  assertEq(detectExplicitProductType("Da corsa"), null, "'Da corsa' must NOT be an explicit product noun");
  assertEq(detectSingleProductType("Da corsa"), "shoes", "'Da corsa' infers shoes only when no prior type exists");
  assertEq(detectExplicitProductType("Per trail"), null, "'Per trail' must NOT switch away from apparel");
  assertEq(detectSingleProductType("Per trail"), "trail_shoes", "'Per trail' infers trail_shoes when fresh or refining footwear");
  assertEq(detectExplicitProductType("E invece una fascia cardio per correre?"), "heart_rate_monitor", "explicit HRM switches category");
  assertEq(detectExplicitProductType("Adidas adizero dropset shoes"), "shoes", "English 'shoes' detected explicitly");
  assertEq(detectExplicitProductType("Scarpe da trail running impermeabili"), "trail_shoes", "trail shoes detected explicitly");
  assertEq(
    normalizeProductTypeGroup("long_sleeve_top") !== normalizeProductTypeGroup("shoes"),
    true,
    "top and footwear are different groups",
  );
  assertEq(
    normalizeProductTypeGroup("trail_shoes") === normalizeProductTypeGroup("shoes"),
    true,
    "trail_shoes and shoes share footwear group",
  );
});

Deno.test("extractSpecificEntityTokens strips all price, range, store, discount and reset tokens", () => {
  assertEq(extractSpecificEntityTokens("Nike Pegasus sotto 120€", "Nike"), ["pegasus"], "strips 'sotto 120€'");
  assertEq(extractSpecificEntityTokens("Scarpe running sotto ai 150 euro", null), [], "generic price query has 0 entity tokens");
  assertEq(extractSpecificEntityTokens("Scarpe running sotto €150", null), [], "strips €150");
  assertEq(extractSpecificEntityTokens("Scarpe running < 150", null), [], "strips < 150");
  assertEq(extractSpecificEntityTokens("Scarpe running tra 100 e 150 euro", null), [], "strips range");
  assertEq(extractSpecificEntityTokens("Scarpe Nike su Cisalfa con spedizione gratuita in sconto", "Nike"), [], "strips store/shipping/sale");
  assertEq(extractSpecificEntityTokens("Rimuovi limite di prezzo", null), [], "strips reset commands");
  assertEq(extractSpecificEntityTokens("Nike long sleeve acg", "Nike"), ["acg"], "keeps ACG sub-brand token");
  assertEq(extractSpecificEntityTokens("Adidas Adizero Dropset Pro", "Adidas"), ["adizero", "dropset"], "keeps model line tokens");
});

Deno.test("extractStoreFilter recognizes partner stores", () => {
  assertEq(extractStoreFilter("Scarpe Nike su Cisalfa")?.id, "cisalfa", "cisalfa");
  assertEq(extractStoreFilter("Solo su Decathlon")?.id, "decathlon", "decathlon");
  assertEq(extractStoreFilter("Offerte Mister Running")?.id, "misterrunning", "misterrunning");
  assertEq(extractStoreFilter("Top4Running scarpe")?.id, "top4running", "top4running");
  assertEq(extractStoreFilter("Scarpe running sotto 150 euro"), null, "no store");
});

Deno.test("detectSubBrand identifies ACG and parent Nike", () => {
  assertEq(detectSubBrand("Long sleeve acg"), ["Nike", "acg"], "acg -> Nike");
  assertEq(detectSubBrand("Terrex Agravic"), ["Adidas", "terrex"], "terrex -> Adidas");
});

Deno.test("buildCatalogSearchTerms prioritizes specific apparel+entity terms and strips >> chains", () => {
  const terms = buildCatalogSearchTerms({
    rawQuery: "Nike long sleeve acg",
    keywords: ["Nike ACG", "Nike ACG manica lunga"],
    brand: "Nike",
    productType: "long_sleeve_top",
    entityTokens: ["acg"],
  });
  assert(terms.length >= 2, "produces multiple search terms");
  assert(
    /manic|long\s*sleeve|\bls\b|zip/i.test(terms[0]),
    `First term must be specific long-sleeve query, got: ${JSON.stringify(terms)}`,
  );
  assert(
    terms.every((t) => !t.includes(">>")),
    "never contains >> separator",
  );
});

Deno.test("buildSizeVariantsForSql generates shoe EU/US/UK and apparel variants", () => {
  const eu44 = buildSizeVariantsForSql("44", "Uomo") ?? [];
  assert(eu44.includes("44"), "includes 44");
  assert(eu44.includes("EU 44"), "includes EU 44");
  assert(eu44.includes("10"), "includes US 10 for men EU 44");
  const eu425 = buildSizeVariantsForSql("42.5", "Uomo") ?? [];
  assert(eu425.includes("42.5") && eu425.includes("42,5"), "includes 42.5 and 42,5");
  const sizeM = buildSizeVariantsForSql("M", null) ?? [];
  assert(sizeM.includes("M"), "includes apparel M");
});

Deno.test("isProductCompatible accepts true ACG long sleeves resiliently and rejects watches/caps/shoes", () => {
  const radicalAirflow = {
    canonical_name: "Nike Acg Radical Airflow Nxt Maglia Trail Manica Lunga",
    brand: "Nike",
    category: "trail_running", // even if misclassified!
    gender: "Uomo",
    best_price: 149.99,
    offers: [{ title: "Nike ACG Radical AirFlow NXT Maglia trail manica lunga uomo", url: "https://example.com/nike-acg-longsleeve" }],
  };
  assertEq(
    isProductCompatible(radicalAirflow, "long_sleeve_top", "nike long sleeve acg"),
    true,
    "true long sleeve accepted even with stale trail_running category",
  );

  const wolfGrid = {
    canonical_name: "Nike Polar Acg Wolf Tree",
    brand: "Nike",
    category: "top",
    gender: "Uomo",
    best_price: 95,
    offers: [{ title: "Nike Polar ACG Wolf Tree", url: "https://example.com/nike-polar-acg-wolf-tree" }],
  };
  assertEq(
    isProductCompatible(wolfGrid, "long_sleeve_top", "nike long sleeve acg"),
    true,
    "Nike Polar ACG Wolf Tree fleece accepted for long_sleeve_top",
  );

  const polarWatch = {
    canonical_name: "Polar Vantage V3",
    brand: "Polar",
    category: "gps_watch",
    gender: "Unisex",
    best_price: 499,
    offers: [{ title: "Polar Vantage V3 Orologio GPS", url: "https://example.com/polar-vantage-v3" }],
  };
  assertEq(
    isProductCompatible(polarWatch, "long_sleeve_top", "maglia manica lunga"),
    false,
    "Polar GPS watch rejected for long_sleeve_top",
  );

  const acgCap = {
    canonical_name: "Nike Acg Cappellino Trail",
    brand: "Nike",
    category: "accessories",
    gender: "Unisex",
    best_price: 35,
    offers: [{ title: "Nike ACG Cappellino", url: "https://example.com/nike-acg-cap" }],
  };
  assertEq(
    isProductCompatible(acgCap, "long_sleeve_top", "nike long sleeve acg"),
    false,
    "ACG cap rejected for long_sleeve_top",
  );
});

Deno.test("Negations: excluded brands & stores never trigger positive brand/store filters", () => {
  assertEq(extractExcludedBrands("Scarpe running non Nike"), ["Nike"], "non Nike -> excluded");
  assertEq(extractBrand("Scarpe running non Nike", null), null, "non Nike must NOT set positive brand");
  assertEq(extractAllBrands("Scarpe running non Nike"), [], "non Nike must NOT be in allBrands");
  assertEq(extractExcludedBrands("Scarpe running tranne Nike e Adidas"), ["Nike", "Adidas"], "multi-brand exclusion");
  assertEq(extractBrand("Scarpe Brooks non Nike", null), "Brooks", "positive brand kept when another brand excluded");

  assertEq(extractExcludedStores("Scarpe running escluso Decathlon").map((s) => s.id), ["decathlon"], "excluded store");
  assertEq(extractStoreFilter("Scarpe running escluso Decathlon"), null, "excluded store must NOT set positive store");
  assertEq(extractStoreFilter("Scarpe running su Cisalfa tranne Decathlon")?.id, "cisalfa", "positive store kept alongside excluded store");

  assertEq(extractSpecificEntityTokens("Scarpe running non Nike più economiche", null), [], "negation & sort words never become entity tokens");
  assertEq(extractSpecificEntityTokens("Scarpe running senza piastra in carbonio", null), [], "carbon plate negation never becomes entity tokens");
});

Deno.test("Shoes gating blocks gear/pack/bike racks and modelFamilyKey groups sub-variants cleanly", () => {
  const blockedShoes = getBlockedCategoriesForProductType("shoes") ?? [];
  assert(blockedShoes.includes("gear") && blockedShoes.includes("pack"), "shoes blocks gear and pack");
  assert((getBlockedCategoriesForProductType("headwear") ?? []).includes("shoes"), "headwear blocks shoes");
  assert((getBlockedCategoriesForProductType("basketball_shoes") ?? []).includes("gear"), "basketball_shoes blocks gear");

  const bikeRack = {
    canonical_name: "Mottez Portabici Mottez 5 Biciclette Alto Basso Barre Antifurto",
    brand: null,
    category: "gear",
    gender: "Unisex",
    best_price: 239.99,
    offers: [{ title: "Mottez Portabici 5 Biciclette", url: "https://example.com/portabici" }],
  };
  assertEq(isProductCompatible(bikeRack, "shoes", "scarpe running più economiche"), false, "bike rack rejected for shoes");

  const mysteryNonShoe = {
    canonical_name: "Bassoli Lampone Costanza",
    brand: null,
    category: "other",
    gender: "Unisex",
    best_price: 43.99,
    offers: [{ title: "Bassoli Lampone Costanza", url: "https://example.com/lampone" }],
  };
  assertEq(isProductCompatible(mysteryNonShoe, "shoes", "scarpe running più economiche"), false, "non-shoe item without shoe cue/sizes rejected");

  const dummy = (name: string) => ({
    id: name,
    canonical_name: name,
    brand: "Brooks",
    image_url: null,
    gallery_images: null,
    gender: "Uomo",
    offers: [],
    best_price: 100,
    highest_price: 100,
    cross_store_savings: null,
  });
  assertEq(modelFamilyKey(dummy("Brooks Ghost Max 3 (Uomo)")), "brooks ghost", "Ghost Max -> brooks ghost");
  assertEq(modelFamilyKey(dummy("Brooks Ghost Amp (Uomo)")), "brooks ghost", "Ghost Amp -> brooks ghost");
  assertEq(modelFamilyKey(dummy("Brooks Ghost 18 Large")), "brooks ghost", "Ghost 18 Large -> brooks ghost");
});

Deno.test("normalizeSize & buildSizeVariantsForSql handle 2XL/XXL aliases and Adidas decimal third-sizes", () => {
  assertEq(normalizeSize("2XL"), "XXL", "2XL normalizes to XXL");
  assertEq(normalizeSize("3xl"), "XXXL", "3xl normalizes to XXXL");
  assertEq(normalizeSize("42.7"), "42.5", "42.7 normalizes to 42.5");
  assertEq(normalizeSize("43,33"), "43.5", "43,33 normalizes to 43.5");
  assertEq(normalizeSize("44.0"), "44", "44.0 normalizes to 44");

  const xxl = buildSizeVariantsForSql("XXL", null) ?? [];
  assert(xxl.includes("XXL") && xxl.includes("2XL") && xxl.includes("2xl"), "XXL includes 2XL variants");
  const twoXl = buildSizeVariantsForSql("2XL", null) ?? [];
  assert(twoXl.includes("XXL") && twoXl.includes("2XL"), "2XL includes XXL variants");

  const eu425 = buildSizeVariantsForSql("42.5", "Uomo") ?? [];
  assert(eu425.includes("42.7") && eu425.includes("42.67") && eu425.includes("42.3"), "42.5 includes Adidas decimal thirds");
});

Deno.test("buildCanonicalMergeKey collapses fragmented store duplicates without conflating distinct models", () => {
  assertEq(
    buildCanonicalMergeKey("Zoom Fly 6", "Nike"),
    buildCanonicalMergeKey("Nike Zoom Fly 6 (Uomo)", "Nike"),
    "Zoom Fly 6 merges with Nike Zoom Fly 6 (Uomo)",
  );
  assertEq(
    buildCanonicalMergeKey("Zoom Fly 6 Competizione Uomini", "Nike"),
    buildCanonicalMergeKey("Nike Zoom Fly 6 (Uomo)", "Nike"),
    "Zoom Fly 6 Competizione Uomini merges with Nike Zoom Fly 6 (Uomo)",
  );
  assertEq(
    buildCanonicalMergeKey("Nike Zoom Fly 6 Se Gara Su Strada", "Nike"),
    buildCanonicalMergeKey("Nike Zoom Fly 6 Se", "Nike"),
    "Zoom Fly 6 Se Gara Su Strada merges with Zoom Fly 6 Se",
  );
  assert(
    buildCanonicalMergeKey("Nike Zoom Fly 6", "Nike") !== buildCanonicalMergeKey("Nike Zoom Fly 6 Se", "Nike"),
    "SE edition remains distinct from base Zoom Fly 6",
  );
  assertEq(
    buildCanonicalMergeKey("Nike Pegasus 41 Gtx", "Nike"),
    buildCanonicalMergeKey("Nike Zm Pegasus 41 Gore Tex", "Nike"),
    "Zm + Gore Tex merges with Pegasus 41 Gtx",
  );
  assertEq(
    buildCanonicalMergeKey("Under Armour Cappellino Visiera Blitzing", "Under Armour"),
    buildCanonicalMergeKey("Under Armour Cappello Ua Blitzing", "Under Armour"),
    "UA Blitzing cap variants merge cleanly",
  );
  assertEq(
    buildCanonicalMergeKey("Under Armour Berretto Blitzing", "Under Armour"),
    buildCanonicalMergeKey("Under Armour Cappellino Blitzing", "Under Armour"),
    "Berretto Blitzing merges with Cappellino Blitzing",
  );
  assertEq(
    buildCanonicalMergeKey("Asics Cappellino Asics 5 Pannelli", "Asics"),
    buildCanonicalMergeKey("Asics Cappellino 5 Pannelli", "Asics"),
    "Repeated brand token in title is deduplicated",
  );
});

Deno.test("evaluateDeterministicFastPath skips Stage-1 on exact brand+model, pure filter follow-ups, and Classic Mode", () => {
  // 1. Exact Brand + Model -> skips Stage 1, keeps Stage 2 in Deep Dive
  const exactDeep = evaluateDeterministicFastPath({
    normalizedQuery: "Nike Pegasus 41",
    mode: null,
    isFollowUp: false,
    categorySwitched: false,
    pureQuestion: false,
    broadeningFollowUp: false,
    currentBrand: "Nike",
    allQueryBrandsCount: 1,
    currentEntities: ["pegasus", "41"],
    currentExplicitPType: null,
    detProductType: "shoes",
    hasExplicitFilterMutation: false,
    hasPriorSubject: false,
  });
  assertEq(exactDeep.skipStage1, true, "Nike Pegasus 41 skips Stage 1");
  assertEq(exactDeep.skipStage2, false, "Nike Pegasus 41 keeps Stage 2 in Deep Dive");

  // 2. Advisory query -> NEVER skips Stage 1
  const advisory = evaluateDeterministicFastPath({
    normalizedQuery: "Nike Pegasus 41 per maratona?",
    mode: null,
    isFollowUp: false,
    categorySwitched: false,
    pureQuestion: false,
    broadeningFollowUp: false,
    currentBrand: "Nike",
    allQueryBrandsCount: 1,
    currentEntities: ["pegasus", "41"],
    currentExplicitPType: null,
    detProductType: "shoes",
    hasExplicitFilterMutation: false,
    hasPriorSubject: false,
  });
  assertEq(advisory.skipStage1, false, "Advisory/question query must use Stage 1 LLM");

  // 3. Pure filter follow-up -> skips Stage 1
  const filterFollowUp = evaluateDeterministicFastPath({
    normalizedQuery: "Sotto 120€ solo nere",
    mode: null,
    isFollowUp: true,
    categorySwitched: false,
    pureQuestion: false,
    broadeningFollowUp: false,
    currentBrand: null,
    allQueryBrandsCount: 0,
    currentEntities: [],
    currentExplicitPType: null,
    detProductType: "shoes",
    hasExplicitFilterMutation: true,
    hasPriorSubject: true,
  });
  assertEq(filterFollowUp.skipStage1, true, "Pure filter follow-up skips Stage 1");

  // 4. Filter follow-up WITH advisory intent -> stays on Stage 1 LLM
  const filterWithAdvice = evaluateDeterministicFastPath({
    normalizedQuery: "Sotto 120€ per maratona",
    mode: null,
    isFollowUp: true,
    categorySwitched: false,
    pureQuestion: false,
    broadeningFollowUp: false,
    currentBrand: null,
    allQueryBrandsCount: 0,
    currentEntities: [],
    currentExplicitPType: null,
    detProductType: "shoes",
    hasExplicitFilterMutation: true,
    hasPriorSubject: true,
  });
  assertEq(filterWithAdvice.skipStage1, false, "Filter follow-up with advisory cue stays on Stage 1");

  // 5. Classic Mode category + price -> skips BOTH Stage 1 & Stage 2
  const classicStructured = evaluateDeterministicFastPath({
    normalizedQuery: "Scarpe Nike sotto 120€",
    mode: "classic",
    isFollowUp: false,
    categorySwitched: false,
    pureQuestion: false,
    broadeningFollowUp: false,
    currentBrand: "Nike",
    allQueryBrandsCount: 1,
    currentEntities: [],
    currentExplicitPType: "shoes",
    detProductType: "shoes",
    hasExplicitFilterMutation: true,
    hasPriorSubject: false,
  });
  assertEq(classicStructured.skipStage1, true, "Classic structured skips Stage 1");
  assertEq(classicStructured.skipStage2, true, "Classic structured skips Stage 2");

  // 6. Comparison -> NEVER skips Stage 1 or Stage 2
  const comparison = evaluateDeterministicFastPath({
    normalizedQuery: "Asics Nimbus 26 vs Hoka Bondi 8",
    mode: "classic",
    isFollowUp: false,
    categorySwitched: false,
    pureQuestion: false,
    broadeningFollowUp: false,
    currentBrand: "Asics",
    allQueryBrandsCount: 2,
    currentEntities: ["nimbus", "26", "bondi", "8"],
    currentExplicitPType: null,
    detProductType: "shoes",
    hasExplicitFilterMutation: false,
    hasPriorSubject: false,
  });
  assertEq(comparison.skipStage1, false, "Comparison keeps Stage 1");
  assertEq(comparison.skipStage2, false, "Comparison keeps Stage 2");
});

Deno.test("getAllowedCategoriesForProductType aligns with real production DB buckets", () => {
  const shoesCats = getAllowedCategoriesForProductType("shoes") ?? [];
  assert(shoesCats.includes("shoes") && shoesCats.includes("running_shoes"), "shoes scans both shoes and running_shoes");
  const trailCats = getAllowedCategoriesForProductType("trail_shoes") ?? [];
  assert(trailCats.includes("trail_running") && trailCats.includes("shoes"), "trail_shoes includes trail_running + shoes");
  const padelRacketCats = getAllowedCategoriesForProductType("padel_racket") ?? [];
  assert(padelRacketCats.includes("racket") && padelRacketCats.includes("padel"), "padel_racket scans racket + padel");
  const padelShoesCats = getAllowedCategoriesForProductType("padel_shoes") ?? [];
  assert(padelShoesCats.includes("shoes") && !padelShoesCats.includes("racket"), "padel_shoes scans shoes/tennis/padel without racket");
  const headwearCats = getAllowedCategoriesForProductType("headwear") ?? [];
  assert(headwearCats.includes("gear") && headwearCats.includes("apparel"), "headwear scans gear + apparel");
  const hrmCats = getAllowedCategoriesForProductType("heart_rate_monitor") ?? [];
  assert(hrmCats.includes("sensor") && hrmCats.includes("gear") && hrmCats.includes("strap"), "HRM scans sensor + gear + strap");
  const hrmBlocked = getBlockedCategoriesForProductType("heart_rate_monitor") ?? [];
  assert(!hrmBlocked.includes("gear"), "HRM must NOT block gear (Polar H9/H10 live in gear)");
  const trainerCats = getAllowedCategoriesForProductType("smart_trainer") ?? [];
  assert(trainerCats.includes("trainer") && trainerCats.includes("cycling"), "smart_trainer scans trainer + cycling");
});

Deno.test("padel_shoes detection/gating and bike_computer mount rejection", () => {
  assertEq(detectExplicitProductType("Scarpe da padel uomo"), "padel_shoes", "Scarpe da padel -> padel_shoes");
  assertEq(detectExplicitProductType("Babolat Jet Premura 3"), "padel_shoes", "Babolat Jet Premura -> padel_shoes");
  assertEq(detectExplicitProductType("Racchetta padel Bullpadel Vertex 05"), "padel_racket", "Padel racket stays padel_racket");

  const padelShoe = {
    canonical_name: "Babolat Scarpe Padel Premura 3",
    brand: "Babolat",
    category: "shoes",
    gender: "Uomo",
    best_price: 129.0,
    offers: [{ title: "Babolat Jet Premura 3 Scarpe Padel", url: "https://example.com/premura" }],
  };
  const padelRacket = {
    canonical_name: "Bullpadel Racchetta Vertex 05",
    brand: "Bullpadel",
    category: "racket",
    gender: "Unisex",
    best_price: 249.0,
    offers: [{ title: "Bullpadel Racchetta Padel Vertex 05", url: "https://example.com/vertex" }],
  };
  const runningShoe = {
    canonical_name: "Brooks Ghost 17 Uomo",
    brand: "Brooks",
    category: "running_shoes",
    gender: "Uomo",
    best_price: 119.0,
    offers: [{ title: "Brooks Ghost 17 Scarpe Running", url: "https://example.com/ghost17" }],
  };
  assertEq(isProductCompatible(padelShoe, "padel_shoes", "scarpe da padel"), true, "Padel shoe accepted");
  assertEq(isProductCompatible(padelRacket, "padel_shoes", "scarpe da padel"), false, "Padel racket rejected for padel_shoes");
  assertEq(isProductCompatible(runningShoe, "padel_shoes", "scarpe da padel"), false, "Running shoe rejected for padel_shoes");

  const bikeMount = {
    canonical_name: "Garmin Closethegap HideMyBell Raceday Mounting Edge 1050",
    brand: "Garmin",
    category: "cycling",
    gender: "Unisex",
    best_price: 69.99,
    offers: [{ title: "CloseTheGap Mounting Edge 1050 Cockpit Out-Front", url: "https://example.com/mount" }],
  };
  const bikeComputer = {
    canonical_name: "Garmin Edge 540 Ciclocomputer GPS",
    brand: "Garmin",
    category: "cycling",
    gender: "Unisex",
    best_price: 279.0,
    offers: [{ title: "Garmin Edge 540 Ciclocomputer GPS", url: "https://example.com/edge540" }],
  };
  assertEq(isProductCompatible(bikeMount, "bike_computer", "ciclocomputer garmin"), false, "CloseTheGap Mounting rejected for bike_computer");
  assertEq(
    isProductCompatible(
      { canonical_name: "Garmin Pro Sostegno Manubrio Vibe Aero Edge 1000 1030", brand: "Garmin", category: "cycling", gender: "Unisex", best_price: 70.95, offers: [] },
      "bike_computer",
      "ciclocomputer garmin",
    ),
    false,
    "Handlebar sostegno mount rejected for bike_computer",
  );
  assertEq(
    isProductCompatible(
      { canonical_name: "Garmin Edge Cassette 10 Vitesses Csm6010", brand: "Garmin", category: "cycling", gender: "Unisex", best_price: 40.0, offers: [] },
      "bike_computer",
      "ciclocomputer garmin",
    ),
    false,
    "Drivetrain cassette rejected for bike_computer",
  );
  assertEq(isProductCompatible(bikeComputer, "bike_computer", "ciclocomputer garmin"), true, "Real Garmin Edge 540 accepted");
  assertEq(
    isProductCompatible(
      { canonical_name: "Adidas Marvel Spider Man Runfalcon", brand: "Adidas", category: "shoes", gender: "Unisex", best_price: 35.0, offers: [] },
      "shoes",
      "scarpe running più economiche",
    ),
    false,
    "Kids Marvel Spider-Man shoe rejected for adult running shoes",
  );
  assertEq(
    isProductCompatible(
      { canonical_name: "Joma Aguila Fg", brand: "Joma", category: "shoes", gender: "Uomo", best_price: 35.2, offers: [] },
      "shoes",
      "scarpe running più economiche",
    ),
    false,
    "FG football boot rejected for running shoes",
  );
});

Deno.test("buildCanonicalMergeKey collapses fragmented HRM variants across stores", () => {
  const garmin200Variants = [
    "Garmin Sensore Frequenza Cardiaca Hrm 200",
    "Garmin Tracker Hrm 200 Xs",
    "Garmin Hrm 200 Xl",
    "Garmin Fascia Hrm 200 Xl",
    "Garmin Fascia Cardio Hrm 200",
  ];
  const expected200 = buildCanonicalMergeKey(garmin200Variants[0], "Garmin");
  for (const title of garmin200Variants) {
    assertEq(buildCanonicalMergeKey(title, "Garmin"), expected200, `'${title}' collapses to Garmin HRM 200`);
  }
  assert(
    buildCanonicalMergeKey("Garmin Fascia Cardio Hrm 200", "Garmin") !==
      buildCanonicalMergeKey("Garmin Fascia Cardio Hrm 600", "Garmin"),
    "HRM 200 stays distinct from HRM 600",
  );
  assertEq(
    buildCanonicalMergeKey("Polar Sensore Frequenza Cardiaca H10 M Xxl", "Polar"),
    buildCanonicalMergeKey("Polar Fascia Cardio H10", "Polar"),
    "Polar H10 variants collapse cleanly",
  );
});

Deno.test("sortByGenerationProximity ranks closest newer generations first", () => {
  const mk = (name: string) => ({
    id: name,
    canonical_name: name,
    brand: "Garmin",
    image_url: null,
    gallery_images: null,
    gender: "Unisex",
    offers: [],
    best_price: 250,
    highest_price: 250,
    cross_store_savings: null,
  });

  const garminList = [
    mk("Garmin Forerunner 55"),
    mk("Garmin Forerunner 965"),
    mk("Garmin Forerunner 165"),
    mk("Garmin Forerunner 265"),
    mk("Garmin Forerunner 255"),
  ];
  const rankedGarmin = sortByGenerationProximity(garminList, ["245"]).map((p) => p.canonical_name);
  assertEq(rankedGarmin[0], "Garmin Forerunner 255", "255 (+10) comes first for 245");
  assertEq(rankedGarmin[1], "Garmin Forerunner 265", "265 (+20) comes second for 245");
  assert(
    rankedGarmin.indexOf("Garmin Forerunner 165") < rankedGarmin.indexOf("Garmin Forerunner 55"),
    `165 must outrank 55 for 245, got ${JSON.stringify(rankedGarmin)}`,
  );

  const brooksList = [
    mk("Brooks Ghost Max 2"),
    mk("Brooks Ghost 18"),
    mk("Brooks Ghost 17"),
  ];
  const rankedBrooks = sortByGenerationProximity(brooksList, ["14"]).map((p) => p.canonical_name);
  assertEq(rankedBrooks[0], "Brooks Ghost 17", "Ghost 17 comes first for Ghost 14");
  assertEq(rankedBrooks[1], "Brooks Ghost 18", "Ghost 18 comes second for Ghost 14");
});

Deno.test("Google-grade brand extraction: 'On' recognized cleanly without matching English prepositions", () => {
  assertEq(extractBrand("Long sleeve On uomo", null), "On", "Long sleeve On uomo -> On");
  assertEq(extractBrand("Brand On", null), "On", "Brand On -> On");
  assertEq(extractBrand("Marca On", null), "On", "Marca On -> On");
  assertEq(extractBrand("On Running Cloudmonster", null), "On", "On Running -> On");
  assertEq(extractBrand("Scarpe running on sale sotto 100 euro", null), null, "'on sale' must NOT match brand On");
  assertEq(extractBrand("Scarpe slip on comode", null), null, "'slip on' must NOT match brand On");
  assertEq(extractBrand("Maglia ciclismo Castelli", null), "Castelli", "Castelli recognized");
  assertEq(extractBrand("Giacca Patagonia uomo", null), "Patagonia", "Patagonia recognized");
  assertEq(extractBrand("Scarpe Topo Athletic trail", null), "Topo Athletic", "Topo Athletic recognized");
  assertEq(extractBrand("Giacca North Face uomo", null), "The North Face", "North Face -> The North Face");
});

Deno.test("GPS watch compatibility rejects padel rackets, running shoes, smart rings, fashion watches, helmets, cables & studs", () => {
  const mk = (canonical_name: string, brand: string | null, category: string, best_price: number, title?: string) => ({
    canonical_name,
    brand,
    category,
    gender: "Unisex",
    best_price,
    offers: [{ title: title ?? canonical_name, url: "https://example.com/item" }],
  });

  // Positive real GPS watches
  assertEq(isProductCompatible(mk("Garmin Forerunner 55", "Garmin", "gps_watch", 124.99), "gps_watch", "Orologi da corsa"), true, "Forerunner 55 accepted");
  assertEq(isProductCompatible(mk("Garmin Forerunner 265", "Garmin", "gps_watch", 299.0), "gps_watch", "Orologi da corsa"), true, "Forerunner 265 accepted");
  assertEq(isProductCompatible(mk("Coros Pace 3", "Coros", "gps_watch", 229.0), "gps_watch", "Orologi da corsa"), true, "Coros Pace 3 accepted");
  assertEq(isProductCompatible(mk("Suunto Run", "Suunto", "gps_watch", 149.0), "gps_watch", "Orologi da corsa"), true, "Suunto Run accepted");
  assertEq(isProductCompatible(mk("Polar Pacer", "Polar", "gps_watch", 169.0), "gps_watch", "Orologi da corsa"), true, "Polar Pacer accepted");
  assertEq(isProductCompatible(mk("Garmin Fēnix 8 Solar", "Garmin", "gps_watch", 899.0), "gps_watch", "Orologi da corsa"), true, "Garmin Fenix diacritic accepted");

  // Negative polluted items seen in production screenshots & audit
  assertEq(isProductCompatible(mk("Garmin Fenix Iii 12K Carbon Javi", "Garmin", "gps_watch", 174.5), "gps_watch", "Orologi da corsa"), false, "Siux Fenix 12K padel racket rejected");
  assertEq(isProductCompatible(mk("Under Armour Chaussures Charged Vantage 2 Rose Femme", "Under Armour", "gps_watch", 85.0), "gps_watch", "Orologi da corsa"), false, "UA Charged Vantage shoe rejected");
  assertEq(isProductCompatible(mk("Amazfit Anello Connesso Helio Ring", "Amazfit", "gps_watch", 159.0), "gps_watch", "Orologi da corsa"), false, "Amazfit Helio Ring rejected");
  assertEq(isProductCompatible(mk("Casio Gma S140M 7Aer G-Shock", "Casio", "gps_watch", 112.94), "gps_watch", "Orologi da corsa"), false, "Casio G-Shock fashion watch rejected");
  assertEq(isProductCompatible(mk("Smith Casco Sci Vantage Mips", "Smith", "gps_watch", 179.0), "gps_watch", "Orologi da corsa"), false, "Smith Vantage ski helmet rejected");
  assertEq(isProductCompatible(mk("Adidas Tacchetti Adizero Instinct 2 0", "Adidas", "gps_watch", 14.99), "gps_watch", "Orologi GPS da corsa più economici"), false, "Adidas football studs rejected");
  assertEq(isProductCompatible(mk("Garmin Cavo Ricarica Usb Forerunner", "Garmin", "gps_watch", 19.99), "gps_watch", "Orologi da corsa"), false, "USB charger cable rejected");
  assertEq(isProductCompatible(mk("Suunto Shrm2 Hr Belt", "Suunto", "gps_watch", 69.0), "gps_watch", "Orologi da corsa"), false, "HR belt rejected");
  assertEq(isProductCompatible(mk("Garmin Approach S44 Golf", "Garmin", "gps_watch", 289.0), "gps_watch", "Orologi da corsa"), false, "Golf watch rejected on running query");
  assertEq(isProductCompatible(mk("Garmin Forerunner 255 Second Hand", "Garmin", "gps_watch", 149.0), "gps_watch", "Orologi da corsa"), false, "Second-hand watch rejected");
});

Deno.test("Cross-sport compatibility guardrails: shoes spikes/backpacks, padel balls/shovels, eyewear ski goggles, smart trainer mats, long-t", () => {
  const mk = (canonical_name: string, brand: string | null, category: string, best_price: number) => ({
    canonical_name,
    brand,
    category,
    gender: "Uomo",
    best_price,
    offers: [{ title: canonical_name, url: "https://example.com/item" }],
  });

  // Track spikes & backpacks blocked for road running shoes
  assertEq(isProductCompatible(mk("Puma Evospeed Javelin 11", "Puma", "shoes", 149.0), "shoes", "Puma Deviate Nitro Elite"), false, "Javelin spike rejected");
  assertEq(isProductCompatible(mk("Puma Evospeed Triple Jump 10", "Puma", "shoes", 129.0), "shoes", "Puma Deviate Nitro Elite"), false, "Triple jump spike rejected");
  assertEq(isProductCompatible(mk("Asics Zaino Lightweight 10L", "Asics", "shoes", 45.0), "shoes", "Scarpe running Asics"), false, "10L backpack rejected for shoes");

  // Padel rackets reject ball boxes & garden shovel
  assertEq(isProductCompatible(mk("Bullpadel Scatola 24 Tubi Palline Premium Pro", "Bullpadel", "padel", 119.0), "padel_racket", "Racchette da padel"), false, "24-tube ball box rejected");
  assertEq(isProductCompatible(mk("Pala Terra Senza Manico", null, "padel", 42.0), "padel_racket", "Racchette da padel"), false, "Garden shovel rejected");
  assertEq(isProductCompatible(mk("Bullpadel Vertex 05", "Bullpadel", "racket", 219.0), "padel_racket", "Racchette da padel"), true, "Real Bullpadel Vertex accepted");

  // Eyewear rejects ski goggles & spare lenses
  assertEq(isProductCompatible(mk("Oakley Maschera Sci Flight Deck", "Oakley", "eyewear", 159.0), "eyewear", "Occhiali da ciclismo"), false, "Ski goggle rejected");
  assertEq(isProductCompatible(mk("Oakley Lenti Ricambio Prizm Road Sutro", "Oakley", "eyewear", 69.0), "eyewear", "Occhiali da ciclismo"), false, "Spare lens rejected");
  assertEq(isProductCompatible(mk("Oakley Sutro Prizm Road", "Oakley", "eyewear", 139.0), "eyewear", "Occhiali da ciclismo"), true, "Real Oakley Sutro accepted");

  // Smart trainer rejects mats & foam rollers
  assertEq(isProductCompatible(mk("Tacx Tappetino Rollable Trainer Mat", "Tacx", "trainer", 69.0), "smart_trainer", "Rullo smart bici"), false, "Trainer mat rejected");
  assertEq(isProductCompatible(mk("Rullo Massaggio Schiuma Foam Roller", null, "trainer", 29.0), "smart_trainer", "Rullo smart bici"), false, "Foam roller rejected");
  assertEq(isProductCompatible(mk("Tacx Flux 2 Smart", "Tacx", "trainer", 489.0), "smart_trainer", "Rullo smart bici"), true, "Real Tacx Flux 2 Smart accepted");

  // Football/calcetto rejects tennis shoes
  assertEq(isProductCompatible(mk("Nike Nikecourt Vapor Lite 2 Tennis", "Nike", "shoes", 69.0), "football_boots", "Scarpe calcetto sintetico taglia 42"), false, "NikeCourt tennis shoe rejected for calcetto");

  // On Running Long-T accepted for long_sleeve_top
  assertEq(isProductCompatible(mk("On Performance Long-T", "On", "top", 89.0), "long_sleeve_top", "Long sleeve On uomo"), true, "On Performance Long-T accepted");
  assertEq(isProductCompatible(mk("Maglia Club Long T", "On", "top", 65.0), "long_sleeve_top", "Long sleeve On uomo"), true, "On Club Long-T accepted");
});

Deno.test("buildCatalogSearchTerms expands Gore-Tex -> GTX, brand road flagships, calcetto turf, and buildCanonicalMergeKey collapses watch/trainer variants", () => {
  const gtxTerms = buildCatalogSearchTerms({
    rawQuery: "Scarpe trail running gore-tex",
    keywords: ["scarpe trail running gore-tex"],
    brand: null,
    productType: "trail_shoes",
    entityTokens: [],
  });
  assert(gtxTerms.some((t) => /\bgtx\b/i.test(t)), `Gore-Tex query must expand to GTX terms, got: ${JSON.stringify(gtxTerms)}`);

  const nbRoadTerms = buildCatalogSearchTerms({
    rawQuery: "New Balance da corsa",
    keywords: ["New Balance Fresh Foam 1080"],
    brand: "New Balance",
    productType: "shoes",
    entityTokens: [],
  });
  assert(nbRoadTerms.some((t) => /1080/i.test(t) && !/fresh\s*foam/i.test(t)), `Tech fabric stripped to match canonical_name: ${JSON.stringify(nbRoadTerms)}`);

  assertEq(extractSpecificEntityTokens("Scarpe calcetto sintetico taglia 42", null), [], "'sintetico' must NOT become a blocking entity token");

  assertEq(
    buildCanonicalMergeKey("Tacx Rullo Flux 2 Smart", "Tacx"),
    buildCanonicalMergeKey("Tacx Flux 2 Smart", "Tacx"),
    "Smart trainer 'Rullo' prefix merges cleanly",
  );
  assertEq(
    buildCanonicalMergeKey("Garmin Forerunner 55 Grigiastro", "Garmin"),
    buildCanonicalMergeKey("Garmin Forerunner 55", "Garmin"),
    "Watch colorway 'Grigiastro' merges cleanly",
  );
  assertEq(
    buildCanonicalMergeKey("Polar Pacer Notturno", "Polar"),
    buildCanonicalMergeKey("Polar Pacer", "Polar"),
    "Watch colorway 'Notturno' merges cleanly",
  );
});

Deno.test("formatDisplayProductName normalizes card casing cleanly while preserving acronyms & connectors", () => {
  assertEq(formatDisplayProductName("Garmin forerunner 265"), "Garmin Forerunner 265", "Capitalizes Forerunner");
  assertEq(formatDisplayProductName("Polar pacer"), "Polar Pacer", "Capitalizes Pacer");
  assertEq(formatDisplayProductName("New Balance rebel v5 (uomo)"), "New Balance Rebel v5 (Uomo)", "Preserves v5 and capitalizes (Uomo)");
  assertEq(formatDisplayProductName("Adidas adizero evo sl"), "Adidas Adizero Evo SL", "Uppercases SL, capitalizes Evo");
  assertEq(formatDisplayProductName("Salomon speedcross 6 gtx"), "Salomon Speedcross 6 GTX", "Uppercases GTX");
  assertEq(formatDisplayProductName("On performance long-t"), "On Performance Long-T", "Formats Long-T");
  assertEq(formatDisplayProductName("Maglia in lana merino da corsa"), "Maglia in Lana Merino da Corsa", "Keeps connectors lowercase");
  assertEq(formatDisplayProductName("Garmin Fenix 8 Pro"), "Garmin Fenix 8 Pro", "Keeps Pro capitalized naturally");

  assertEq(isBroadeningFollowUp("Altri"), true, "Standalone 'Altri' triggers broadening");
  assertEq(isBroadeningFollowUp("Altre?"), true, "Standalone 'Altre?' triggers broadening");
  assertEq(isBroadeningFollowUp("Mostrane altri"), true, "'Mostrane altri' triggers broadening");
  assertEq(isBroadeningFollowUp("Sotto 150 euro"), false, "Price filter is NOT broadening");
});

Deno.test("SOTA v5: offerMatchesGender, cleanDisplayProductName, colorway/version dedup, gym/trail gating & use-case routing", () => {
  // 1. offerMatchesGender on mixed-gender super-shoes
  assertEq(
    offerMatchesGender("Adidas Adizero Adios Pro 4 Uomo Lucido / Bianco", "https://store.it/adidas-adios-pro-4-uomo", "Uomo"),
    true,
    "Men's offer accepted for Uomo",
  );
  assertEq(
    offerMatchesGender("Adidas Adizero Adios Pro 4 Donna Rosa", "https://store.it/donna/adidas-adios-pro-4", "Uomo"),
    false,
    "Women's offer rejected for Uomo",
  );
  assertEq(
    offerMatchesGender("Nike Vaporfly 4 Unisex", "https://store.it/nike-vaporfly-4", "Uomo"),
    true,
    "Unisex offer accepted for Uomo",
  );

  // 2. cleanDisplayProductName strips colorway noise
  assertEq(
    cleanDisplayProductName("Nike Vaporfly 4 Eliud Kipchoge Pink", [
      { title: "Nike Vaporfly 4 Eliud Kipchoge Pink" },
      { title: "Nike Vaporfly 4 White Blue" },
    ]),
    "Nike Vaporfly 4",
    "Strips Eliud Kipchoge Pink colorway suffix",
  );
  assertEq(
    cleanDisplayProductName("Saucony Endorphin Speed 5 Crocus", [{ title: "Saucony Endorphin Speed 5 Crocus" }]),
    "Saucony Endorphin Speed 5",
    "Strips Crocus colorway suffix",
  );
  assertEq(
    cleanDisplayProductName("Nike Alphafly 3 Hakone Red Blue", [{ title: "Nike Alphafly 3 Hakone Red Blue" }]),
    "Nike Alphafly 3",
    "Strips Hakone Red Blue colorway suffix",
  );

  // 3. buildCanonicalMergeKey unifies Alphafly/Vaporfly colorway & Next% variants
  assertEq(
    buildCanonicalMergeKey("Nike Alphafly Next 3 Glam", "Nike"),
    buildCanonicalMergeKey("Nike Alphafly 3 Hakone Red Blue", "Nike"),
    "Alphafly Next 3 Glam merges with Alphafly 3 Hakone Red Blue",
  );
  assertEq(
    buildCanonicalMergeKey("Nike ZoomX Vaporfly Next 4", "Nike"),
    buildCanonicalMergeKey("Nike Vaporfly 4 Eliud Kipchoge Pink", "Nike"),
    "ZoomX Vaporfly Next 4 merges with Vaporfly 4 Eliud Kipchoge Pink",
  );

  // 4. Gym shoes rejected on running queries & trail shoes rejected on explicit road marathon queries
  const dropset3 = {
    canonical_name: "Adidas Dropset 3",
    brand: "Adidas",
    category: "shoes",
    gender: "Uomo",
    best_price: 95,
    offers: [{ title: "Adidas Dropset 3 Scarpe Palestra Uomo", url: "https://example.com/dropset3" }],
  };
  const adiosPro4 = {
    canonical_name: "Adidas Adizero Adios Pro 4",
    brand: "Adidas",
    category: "running_shoes",
    gender: "Unisex",
    best_price: 210,
    offers: [{ title: "Adidas Adizero Adios Pro 4", url: "https://example.com/adios-pro-4" }],
  };
  const trailShoe = {
    canonical_name: "Hoka Speedgoat 6",
    brand: "Hoka",
    category: "trail_running",
    gender: "Donna",
    best_price: 129,
    offers: [{ title: "Hoka Speedgoat 6 Donna Trail Running", url: "https://example.com/speedgoat6" }],
  };
  assertEq(isProductCompatible(dropset3, "shoes", "Adidas adizero scarpe uomo"), false, "Dropset gym shoe rejected on running query");
  assertEq(isProductCompatible(adiosPro4, "shoes", "Adidas adizero scarpe uomo"), true, "Adizero Adios Pro 4 accepted");
  assertEq(isProductCompatible(trailShoe, "shoes", "Scarpe da corsa da gara per mezza maratona"), false, "Trail shoe rejected on explicit road marathon query");

  // 5. detectUseCase & racing flagship query expansion
  assertEq(detectUseCase("Mizuno scarpe da corsa per mezza maratona", "shoes"), "road_racing", "Mizuno mezza maratona -> road_racing");
  assertEq(detectUseCase("Peso 85 kg e ho dolore alle ginocchia, cerco scarpe da corsa molto ammortizzate", "shoes"), "max_cushion", "Dolore ginocchia ammortizzate -> max_cushion");
  assertEq(detectUseCase("Scarpe trail impermeabili Gore-Tex per fango", "trail_shoes"), "trail_waterproof", "Trail gore-tex fango -> trail_waterproof");
  assertEq(detectUseCase("Nike Pegasus 41", "shoes"), null, "Exact daily trainer query has no racing override");

  const mizunoRaceTerms = buildCatalogSearchTerms({
    rawQuery: "Mizuno scarpe da corsa per mezza maratona",
    keywords: [],
    brand: "Mizuno",
    productType: "shoes",
    useCase: "road_racing",
    entityTokens: [],
  });
  assert(
    mizunoRaceTerms.some((t) => /wave rebellion pro|wave rebellion flash/i.test(t)),
    `Expected Mizuno racing flagships in terms, got: ${JSON.stringify(mizunoRaceTerms)}`,
  );

  // 6. Descriptive trail GTX & padel control queries produce ZERO entityTokens and proper terms
  assertEq(extractSpecificEntityTokens("Scarpe trail impermeabili Gore-Tex per fango", null), [], "'fango' must NOT become an entity token");
  assertEq(
    extractSpecificEntityTokens("Racchetta da padel per livello intermedio orientata al controllo sotto 150 euro", null),
    [],
    "'orientata'/'livello'/'intermedio'/'controllo' must NOT become entity tokens",
  );
  const gtxFangoTerms = buildCatalogSearchTerms({
    rawQuery: "Scarpe trail impermeabili Gore-Tex per fango",
    keywords: [],
    brand: null,
    productType: "trail_shoes",
    useCase: "trail_waterproof",
    entityTokens: [],
  });
  assert(
    gtxFangoTerms.some((t) => /\bgtx\b|\bwaterproof\b/i.test(t)),
    `Expected gtx/waterproof terms for trail_waterproof, got: ${JSON.stringify(gtxFangoTerms)}`,
  );

  // 7. Reject caps, casual VL Court & brandless 1-word "Star" on running queries
  const snapbackInShoes = {
    canonical_name: "Mitchell And Ness Hip Hop History Current Pro Crown Boston Celtics",
    brand: "Mitchell And Ness",
    category: "shoes",
    gender: "Unisex",
    best_price: 35,
    offers: [{ title: "Mitchell And Ness Snapback Boston Celtics", url: "https://example.com/cap" }],
  };
  const vlCourt = {
    canonical_name: "Adidas Vl Court 3 0",
    brand: "Adidas",
    category: "shoes",
    gender: "Uomo",
    best_price: 35,
    offers: [{ title: "Adidas VL Court 3.0 Scarpe", url: "https://example.com/vlcourt" }],
  };
  const starJunk = {
    canonical_name: "Star",
    brand: null,
    category: "shoes",
    gender: "Donna",
    best_price: 41.94,
    offers: [{ title: "Star", url: "https://example.com/star" }],
  };
  assertEq(isProductCompatible(snapbackInShoes, "shoes", "Scarpe running non Nike"), false, "Snapback cap rejected for running shoes");
  assertEq(isProductCompatible(vlCourt, "shoes", "Scarpe running non Nike"), false, "Adidas VL Court casual shoe rejected for running query");
  assertEq(isProductCompatible(starJunk, "shoes", "Scarpe da corsa da gara per mezza maratona"), false, "1-word brandless 'Star' rejected");
  const bullpadelShoe = {
    canonical_name: "Bullpadel Padel Perf Comfort 26v Alejandra Salazar",
    brand: "Bullpadel",
    category: "shoes",
    gender: "Donna",
    best_price: 66.5,
    offers: [{ title: "Bullpadel Comfort 26v Padel", url: "https://example.com/padel-shoe" }],
  };
  assertEq(
    isProductCompatible(bullpadelShoe, "shoes", "Peso 85 kg e ho spesso dolore alle ginocchia, cerco scarpe da corsa molto ammortizzate"),
    false,
    "Padel court shoe rejected for running max-cushion query",
  );

  // 8. Extended colorway cleanup & On brand prefix normalization
  assertEq(
    cleanDisplayProductName("Asics Nimbus 28 Sunny Sizzle Sky Sun Peach", [{ title: "Asics Gel Nimbus 28 Sunny Sizzle" }]),
    "Asics Nimbus 28",
    "Strips Sunny Sizzle colorway",
  );
  assertEq(
    cleanDisplayProductName("Hoka Clifton 11 Glm Polvere", [{ title: "Hoka Clifton 11 Women" }]),
    "Hoka Clifton 11",
    "Strips Glm Polvere colorway",
  );
  assertEq(
    cleanDisplayProductName("Garmin Forerunner 570 42mm Bone Raspberry Mango", [{ title: "Garmin Forerunner 570 42mm" }]),
    "Garmin Forerunner 570 42mm",
    "Strips Bone Raspberry Mango colorway",
  );
  assertEq(
    cleanDisplayProductName("Garmin Montre Connectee Forerunner 265 AMOLED", [{ title: "Garmin Forerunner 265" }]),
    "Garmin Forerunner 265 AMOLED",
    "Strips French Montre Connectee prefix",
  );
  assertEq(
    cleanDisplayProductName("Cloudmonster 3 Limelight Seedling", [{ title: "On Cloudmonster 3" }], "On"),
    "On Cloudmonster 3",
    "Prepends On brand and strips Limelight Seedling",
  );

  // 9. Regressions from live benchmark v34: max cushion, bare Hoka brand -> shoes
  assertEq(
    extractSpecificEntityTokens("Peso 85 kg e ho spesso dolore alle ginocchia, cerco scarpe da corsa molto ammortizzate", null),
    [],
    "'spesso' must NOT become an entity token",
  );
  const mcTerms = buildCatalogSearchTerms({
    rawQuery: "Peso 85 kg e ho spesso dolore alle ginocchia, cerco scarpe da corsa molto ammortizzate",
    keywords: [],
    brand: null,
    productType: "shoes",
    useCase: "max_cushion",
    entityTokens: [],
  });
  assert(
    mcTerms.some((t) => /nimbus|bondi|glycerin|vomero/i.test(t)),
    `Expected max_cushion flagships in terms, got: ${JSON.stringify(mcTerms)}`,
  );
  assertEq(
    detectSingleProductType("Vorrei acquistare le Hoka da donna taglia 40"),
    "shoes",
    "Bare running-shoe brand Hoka + size defaults to shoes",
  );
  const raceBrandlessTerms = buildCatalogSearchTerms({
    rawQuery: "Scarpe da corsa da gara per mezza maratona",
    keywords: [],
    brand: null,
    productType: "shoes",
    useCase: "road_racing",
    entityTokens: [],
  });
  assert(
    raceBrandlessTerms.some((t) => /vaporfly|adios pro|endorphin pro|metaspeed/i.test(t)),
    `Expected brandless racing flagships in terms, got: ${JSON.stringify(raceBrandlessTerms)}`,
  );
});

Deno.test("Benchmark v2 regressions: 30L packs, size sanitization, usable best_price, demo rackets, golf watches, and canonical merge", () => {
  // 1. 30L pack routing & avalanche airbag rejection
  assertEq(detectExplicitProductType("Zaino trekking 30 litri"), "hydration", "Zaino trekking 30 litri -> hydration");
  const hydCats = getAllowedCategoriesForProductType("hydration");
  assert(
    Array.isArray(hydCats) && hydCats.includes("pack") && hydCats.includes("gear"),
    `Expected pack & gear in hydration cats, got: ${JSON.stringify(hydCats)}`,
  );
  const packTerms = buildCatalogSearchTerms({
    rawQuery: "Zaino trekking 30 litri",
    keywords: [],
    brand: null,
    productType: "hydration",
    useCase: null,
    entityTokens: ["30"],
  });
  assert(
    packTerms.some((t) => /zaino 30l|deuter zaino|zaino trekking/i.test(t)),
    `Expected 30L/pack search terms, got: ${JSON.stringify(packTerms)}`,
  );
  assertEq(
    isProductCompatible(
      { canonical_name: "Ortovox Avabag Litric 30", brand: "Ortovox", category: "pack", best_price: 1150, offers: [] },
      "hydration",
      "Zaino trekking 30 litri",
    ),
    false,
    "Avalanche airbag pack rejected for standard 30L trekking query",
  );
  assertEq(
    isProductCompatible(
      { canonical_name: "Deuter Guide Lite 30 Zaino", brand: "Deuter", category: "pack", best_price: 95, offers: [] },
      "hydration",
      "Zaino trekking 30 litri",
    ),
    true,
    "Standard Deuter 30L pack accepted",
  );

  // 2. Category-aware size sanitization
  assertEq(sanitizeOfferSizesForCategory(["XS", "S", "M", "L"], "shoes"), [], "Drops apparel sizes from shoes");
  assertEq(sanitizeOfferSizesForCategory(["35-39", "40-43"], "eyewear"), [], "Drops shoe ranges from eyewear");
  assertEq(sanitizeOfferSizesForCategory(["40", "42.5", "XL"], "trail_shoes"), ["40", "42.5"], "Keeps shoe EU sizes, drops XL");
  assertEq(sanitizeOfferSizesForCategory(["S", "M", "L"], "hoodie"), ["S", "M", "L"], "Preserves apparel sizes on apparel");

  // 3. Usable best_price sorting pushes 1-size fringe residue below broad-stock offers
  const mkOffer = (store_id: string, price: number, available_sizes: string[]): OfferOut => ({
    store_id,
    store_name: store_id,
    product_id: null,
    title: "Test Shoe",
    brand: "Test",
    price,
    original_price: null,
    discount_pct: null,
    savings: null,
    url: "https://example.com",
    image_url: null,
    gallery_images: null,
    available_sizes,
    variant_name: null,
    in_stock: true,
    shipping_cost: 0,
    total_price: price,
    is_free_shipping: true,
    shipping_label: "Spedizione gratuita",
    free_shipping_threshold: null,
    courier: null,
  });
  const sortedNoSize = sortOffersForUsableBestPrice(
    [mkOffer("fringe", 79, ["35.5"]), mkOffer("broad", 119, ["40", "41", "42", "43", "44"])],
    { hasExplicitSize: false, isFootwear: true },
  );
  assertEq(sortedNoSize[0].store_id, "broad", "Broad-stock offer ranks above 1-size fringe when no size specified");
  const sortedWithSize = sortOffersForUsableBestPrice(
    [mkOffer("fringe", 79, ["35.5"]), mkOffer("broad", 119, ["35.5", "40", "42"])],
    { hasExplicitSize: true, isFootwear: true },
  );
  assertEq(sortedWithSize[0].store_id, "fringe", "When explicit size matches, pure total_price wins");

  // 4. Demo padel rackets & golf watches under running_watch rejected
  assertEq(
    isProductCompatible(
      { canonical_name: "Racchetta TEST Babolat Technical Viper", brand: "Babolat", category: "padel_racket", best_price: 220, offers: [] },
      "padel_racket",
      "Racchetta padel Babolat Technical Viper",
    ),
    false,
    "Demo/TEST padel racket rejected",
  );
  assertEq(
    isProductCompatible(
      { canonical_name: "Garmin Approach S12 Smartwatch Golf", brand: "Garmin", category: "gps_watch", best_price: 159, offers: [] },
      "gps_watch",
      "Alternative più economiche sotto 250 euro",
      "running_watch",
    ),
    false,
    "Golf watch rejected when useCase is running_watch",
  );
  assertEq(
    isProductCompatible(
      { canonical_name: "Coros Pace 3 GPS Sport Watch", brand: "Coros", category: "gps_watch", best_price: 219, offers: [] },
      "gps_watch",
      "Alternative più economiche sotto 250 euro",
      "running_watch",
    ),
    true,
    "Running watch Coros Pace 3 accepted under running_watch",
  );

  // 5. Canonical merge key unifies real store fragments
  assertEq(
    buildCanonicalMergeKey("Hoka One Clifton 9", "Hoka"),
    buildCanonicalMergeKey("Hoka Clifton 9", "Hoka"),
    "Hoka One collapses to Hoka",
  );
  assertEq(
    buildCanonicalMergeKey("Asics Novablast 5Black", "Asics"),
    buildCanonicalMergeKey("Asics Novablast 5 Black", "Asics"),
    "Digit-stuck color token splits cleanly",
  );
  assertEq(
    buildCanonicalMergeKey("Garmin Forerunner 265 Music", "Garmin"),
    buildCanonicalMergeKey("Garmin Forerunner 265", "Garmin"),
    "Forerunner 265 Music merges with Forerunner 265",
  );
  assertEq(
    buildCanonicalMergeKey("Oakley Sutro Ref Oo9406 1037", "Oakley"),
    buildCanonicalMergeKey("Oakley Sutro", "Oakley"),
    "Oakley OOxxxx SKU code strips cleanly",
  );

  // 6. La Sportiva trekking boots route & search expansion
  assertEq(detectExplicitProductType("Scarponi trekking La Sportiva"), "trail_shoes", "Scarponi trekking -> trail_shoes");
  const laSpoTerms = buildCatalogSearchTerms({
    rawQuery: "Scarponi trekking La Sportiva",
    keywords: [],
    brand: "La Sportiva",
    productType: "trail_shoes",
    useCase: null,
    entityTokens: [],
  });
  assert(
    laSpoTerms.some((t) => /la sportiva gtx|ultra raptor|bushido|tx5/i.test(t)),
    `Expected La Sportiva GTX/model expansion terms, got: ${JSON.stringify(laSpoTerms)}`,
  );
});

Deno.test("Benchmark v3 gap-closing regressions: H10 vs H9 URL, running_watch toy/band blocks, single-size fringe", () => {
  // 1. Polar H10 rejects Polar H9 even when H9 appears only in URL slug
  assertEq(
    isProductCompatible(
      {
        canonical_name: "Polar Sensore Frequenza Cardiaca",
        brand: "Polar",
        category: "sensor",
        best_price: 64.9,
        offers: [{ title: "POLAR Sensore di frequenza cardiaca", url: "https://www.decathlon.it/p/mp/sensore-h9-nero/123" }],
      },
      "heart_rate_monitor",
      "Polar H10",
    ),
    false,
    "Polar H9 URL rejected on explicit Polar H10 search",
  );
  assertEq(
    isProductCompatible(
      {
        canonical_name: "Polar H10",
        brand: "Polar",
        category: "sensor",
        best_price: 78,
        offers: [{ title: "Polar H10", url: "https://www.alltricks.it/polar-h10" }],
      },
      "heart_rate_monitor",
      "Polar H10",
    ),
    true,
    "Polar H10 accepted",
  );

  // 2. running_watch blocks toy/basic trackers (Fitpaddy, Forever SW, Amazfit Bip, Polar Unite)
  for (const badWatch of [
    "Amazfit Bip",
    "Fitpaddy Fitwatch Ranger",
    "Forever Sw 900 Focus",
    "Polar Unite",
  ]) {
    assertEq(
      isProductCompatible(
        { canonical_name: badWatch, brand: badWatch.split(" ")[0], category: "gps_watch", best_price: 75, offers: [] },
        "gps_watch",
        "Alternative più economiche sotto 250 euro",
        "running_watch",
      ),
      false,
      `${badWatch} rejected under running_watch`,
    );
  }
  assertEq(
    isProductCompatible(
      { canonical_name: "Suunto Run", brand: "Suunto", category: "gps_watch", best_price: 149, offers: [] },
      "gps_watch",
      "Alternative più economiche sotto 250 euro",
      "running_watch",
    ),
    true,
    "Suunto Run accepted under running_watch",
  );

  // 3. Single-size leftover footwear (e.g. only ["36.5"]) flagged as fringe residue
  assertEq(isFringeShoeResidueOffer(["36.5"], true), true, "Single leftover shoe size 36.5 flagged as fringe");
  assertEq(isFringeShoeResidueOffer(["42", "43", "44"], true), false, "Broad multi-size shoe offer not fringe");
});

Deno.test("OpenRouter web citation extraction (annotations + markdown fallback + dedup)", () => {
  const fromAnnotations = extractWebSourcesFromMessage({
    content: "La calzata è regolare.",
    annotations: [
      {
        type: "url_citation",
        url_citation: {
          title: "Nike Zoom Fly 6 Review",
          url: "https://www.runrepeat.com/nike-zoom-fly-6",
        },
      },
      {
        type: "url_citation",
        url_citation: {
          title: "Duplicate",
          url: "https://www.runrepeat.com/nike-zoom-fly-6",
        },
      },
      {
        type: "url_citation",
        url_citation: {
          title: "Solereview",
          url: "https://solereview.com/nike-zoom-fly-6-review/",
        },
      },
      {
        type: "url_citation",
        url_citation: {
          title: "Unsafe JS",
          url: "javascript:alert(1)",
        },
      },
    ],
  });
  assertEq(fromAnnotations.length, 2, "Deduplicates URLs and ignores non-http(s) URLs");
  assertEq(fromAnnotations[0].domain, "runrepeat.com", "Strips www. from domain");
  assertEq(fromAnnotations[1].domain, "solereview.com", "Extracts domain for clean link");

  const fromMarkdown = extractWebSourcesFromMessage({
    content: "Secondo [Believe in the Run](https://believeintherun.com/shoe-reviews/nike-zoom-fly-6-review/) calza giusta.",
  });
  assertEq(fromMarkdown.length, 1, "Extracts fallback markdown link when annotations absent");
  assertEq(fromMarkdown[0].domain, "believeintherun.com", "Parses fallback domain cleanly");

  const fromCitationsAndJson = extractWebSourcesFromMessage(
    { content: "{}" },
    {
      citations: ["https://www.doctorsportal.com/zoom-fly-6", "https://example.com/ignored"],
      search_results: [{ title: "Believe in the Run", url: "https://believeintherun.com/novablast-5" }],
    },
    { sources: [{ title: "RunRepeat Fit", url: "https://runrepeat.com/asics-novablast-5" }] },
  );
  assertEq(fromCitationsAndJson.length, 3, "Extracts top-level citations, search_results, and parsed JSON sources while filtering placeholder domains");
  assertEq(fromCitationsAndJson[0].domain, "doctorsportal.com", "Parses top-level citations URL");
  assertEq(fromCitationsAndJson[1].domain, "believeintherun.com", "Parses search_results URL");
  assertEq(fromCitationsAndJson[2].domain, "runrepeat.com", "Parses parsed JSON sources URL");

  // Truthiness of usedWebSearch flag
  assertEq(
    didResponseUseWebSearch({ content: "Plain answer" }, { choices: [] }, []),
    false,
    "usedWebSearch is false when OpenRouter executed no web search and returned no sources/annotations/citations",
  );
  assertEq(
    didResponseUseWebSearch({ content: "Answer", annotations: [{ type: "url_citation" }] }, {}, []),
    true,
    "usedWebSearch is true when url_citation annotations exist",
  );
  assertEq(
    didResponseUseWebSearch({ content: "Answer" }, {}, fromMarkdown),
    true,
    "usedWebSearch is true when extracted WebSource list is non-empty",
  );
});

Deno.test("Eval Round-1 Regressions: bare footwear size, gender male/female, hiking boot guard, heavy half-marathon useCase", () => {
  // 1. Bare EU shoe size in "scarpe trail Salomon 43" vs model digits "Nike Pegasus 41"
  assertEq(extractBareFootwearSize("scarpe trail Salomon 43"), "43", "Extracts bare EU size 43 on trail shoes");
  assertEq(extractBareFootwearSize("Nike Pegasus 41"), null, "Does NOT treat '41' in 'Nike Pegasus 41' as shoe size");
  assertEq(extractBareFootwearSize("scarpe Nike Pegasus 41"), null, "Does NOT treat '41' after 'Pegasus' as shoe size");
  assertEq(extractSpecificEntityTokens("scarpe trail Salomon 43", "Salomon"), [], "Strips bare size 43 from entity tokens");
  assertEq(
    extractSpecificEntityTokens("Corsa su strada, 3 volte a settimana, budget 140 euro", null),
    [],
    "Frequency '3 volte a settimana' yields 0 stray entity tokens",
  );

  // 2. "Male"/"Female" gender word detection in offerMatchesGender
  assertEq(
    offerMatchesGender("Nike ACG Pegasus Sneaker Male Size 41", "https://store.example/p", "Donna"),
    false,
    "'Male' product blocked when Donna requested",
  );
  assertEq(
    offerMatchesGender("Brooks Ghost 17 Normale Corsa", "https://store.example/ghost", "Donna"),
    true,
    "'Normale' does NOT falsely trigger 'male'",
  );

  // 3. Heavy runner first half-marathon useCase -> max_cushion (not road_racing carbon super-shoes)
  assertEq(
    detectUseCase("Peso 84 kg e preparo la prima mezza maratona, che scarpe mi consigli?", "shoes"),
    "max_cushion",
    "84 kg first half-marathon resolves max_cushion instead of road_racing",
  );
  assertEq(
    detectUseCase("Scarpe da corsa da gara per mezza maratona", "shoes"),
    "road_racing",
    "Explicit racing half-marathon still resolves road_racing",
  );

  // 4. Hiking boot (Salewa Mtn Trainer) rejected for road running query
  assertEq(
    isProductCompatible(
      {
        canonical_name: "Salewa Mtn Trainer 2 Mid GTX",
        brand: "Salewa",
        category: "outdoor",
        gender: "Uomo",
        best_price: 165,
        offers: [{ title: "Salewa Mtn Trainer 2 Mid GTX Scarponi Trekking", url: "https://example.com/salewa" }],
      },
      "shoes",
      "scarpe corsa per i lenti e gare 10 km",
    ),
    false,
    "Salewa Mtn Trainer Mid GTX hiking boot rejected for road running query",
  );

  // 5. Tennis Ubersonic & Cycling Sidi Strada rejected for running queries + Adizero SL2 merge
  assertEq(
    isProductCompatible(
      {
        canonical_name: "Adidas Adizero Ubersonic 5 Tutte Superfici",
        brand: "Adidas",
        category: "shoes",
        gender: "Uomo",
        best_price: 79.95,
        offers: [{ title: "Adidas Adizero Ubersonic 5 Scarpe da Tennis", url: "https://tennis-point.it/ubersonic" }],
      },
      "shoes",
      "scarpe da corsa adidas adizero",
    ),
    false,
    "Tennis Ubersonic rejected for running query",
  );
  assertEq(
    isProductCompatible(
      {
        canonical_name: "Sidi Strada Fast 3",
        brand: "Sidi",
        category: "shoes",
        gender: "Uomo",
        best_price: 149.99,
        offers: [{ title: "Sidi Strada Fast 3 Scarpe Bici Corsa", url: "https://alltricks.it/sidi" }],
      },
      "shoes",
      "migliori scarpe da gara sotto 180 euro",
    ),
    false,
    "Sidi cycling shoe rejected for running race shoes query",
  );
  assertEq(
    buildCanonicalMergeKey("Adidas Adizero Sl2", "Adidas"),
    buildCanonicalMergeKey("Adidas Adizero SL 2 Neutrali", "Adidas"),
    "Adizero Sl2 and SL 2 Neutrali merge into single card",
  );
});

Deno.test("Web-Grounded Model Resolution: descriptive detector, payload parser, product matcher, fast-path guard & long_sleeve_top", () => {
  // 1. needsDescriptiveModelResolution: positive descriptive/colloquial queries
  for (
    const [q, brand, ptype, ents] of [
      ["Nike long sleeve ACG bucata", "Nike", "long_sleeve_top", ["acg"]],
      ["nike long sleeve bucata", "Nike", "long_sleeve_top", []],
      ["garmin con la torcia", "Garmin", "gps_watch", []],
      ["scarpe nike con le bolle davanti", "Nike", "shoes", []],
      ["occhiali oakley a mascherina grande", "Oakley", "eyewear", []],
      ["quella maglia nike traforata", "Nike", "top", []],
    ] as const
  ) {
    assertEq(
      needsDescriptiveModelResolution({
        normalizedQuery: q,
        currentBrand: brand,
        detProductType: ptype,
        currentEntities: [...ents],
        isFollowUp: false,
        hasExplicitFilterMutation: false,
        pureQuestion: false,
        broadeningFollowUp: false,
      }),
      true,
      `Expected descriptive model resolution for "${q}"`,
    );
  }

  // Negative exact-SKU / standard filter / pure filter follow-ups
  assertEq(
    needsDescriptiveModelResolution({
      normalizedQuery: "Nike Pegasus 41",
      currentBrand: "Nike",
      detProductType: null,
      currentEntities: ["pegasus", "41"],
      isFollowUp: false,
      hasExplicitFilterMutation: false,
      pureQuestion: false,
      broadeningFollowUp: false,
    }),
    false,
    "Exact SKU 'Nike Pegasus 41' skips model resolution",
  );
  assertEq(
    needsDescriptiveModelResolution({
      normalizedQuery: "Asics Nimbus 27",
      currentBrand: "Asics",
      detProductType: null,
      currentEntities: ["nimbus", "27"],
      isFollowUp: false,
      hasExplicitFilterMutation: false,
      pureQuestion: false,
      broadeningFollowUp: false,
    }),
    false,
    "Exact SKU 'Asics Nimbus 27' skips model resolution",
  );
  assertEq(
    needsDescriptiveModelResolution({
      normalizedQuery: "Scarpe running uomo sotto 150 euro",
      currentBrand: null,
      detProductType: "shoes",
      currentEntities: [],
      isFollowUp: false,
      hasExplicitFilterMutation: true,
      pureQuestion: false,
      broadeningFollowUp: false,
    }),
    false,
    "Standard budget filter query skips model resolution",
  );
  assertEq(
    needsDescriptiveModelResolution({
      normalizedQuery: "Scarpe running Brooks senza Gore-Tex sotto 110 euro",
      currentBrand: "Brooks",
      detProductType: "shoes",
      currentEntities: [],
      isFollowUp: false,
      hasExplicitFilterMutation: true,
      pureQuestion: false,
      broadeningFollowUp: false,
    }),
    false,
    "Standard structured query 'senza Gore-Tex' skips model resolution",
  );
  assertEq(
    needsDescriptiveModelResolution({
      normalizedQuery: "Sotto 120€",
      currentBrand: null,
      detProductType: null,
      currentEntities: [],
      isFollowUp: true,
      hasExplicitFilterMutation: true,
      pureQuestion: false,
      broadeningFollowUp: false,
    }),
    false,
    "Pure filter follow-up skips model resolution",
  );

  // 2. parseResolvedModelsPayload: sanitizes tokens, strips generic apparel words, caps to 3 models
  const parsedHigh = parseResolvedModelsPayload(
    {
      confidence: "high",
      reasoning_it: "Maglia traforata Nike ACG Radical AirFlow NXT / Radical AirFlow.",
      models: [
        {
          brand: "Nike",
          model_name: "Nike ACG Radical AirFlow NXT",
          search_terms: ["Nike ACG Radical AirFlow NXT", "Radical AirFlow NXT"],
          core_tokens: ["nike", "maglia", "long", "sleeve", "acg", "radical", "airflow", "nxt"],
        },
        {
          brand: "Nike",
          model_name: "Nike Radical AirFlow",
          search_terms: ["Nike Radical AirFlow", "Aero-fit Radical Airflow"],
          core_tokens: ["radical", "airflow"],
        },
        {
          brand: "Nike",
          model_name: "Model 3",
          search_terms: ["Model 3"],
          core_tokens: ["model", "three"],
        },
        {
          brand: "Nike",
          model_name: "Model 4 Extra",
          search_terms: ["Model 4 Extra"],
          core_tokens: ["extra"],
        },
      ],
    },
    "Nike",
    "long_sleeve_top",
  );
  assertEq(parsedHigh.confidence, "high", "confidence high preserved");
  assertEq(parsedHigh.models.length, 3, "caps resolved models at 3");
  assertEq(
    parsedHigh.models[0].core_tokens,
    ["radical", "airflow", "nxt"],
    "strips generic/sub-brand words and brand from core_tokens while keeping distinctive model tokens",
  );

  const parsedLow = parseResolvedModelsPayload(
    { confidence: "low", models: [] },
    null,
    "shoes",
  );
  assertEq(parsedLow.confidence, "low", "empty low confidence preserved");
  assertEq(parsedLow.models.length, 0, "0 models when low confidence");

  // 2b. Marketing suffix cleanup & generic filler model rejection + visual descriptor stopwords
  assertEq(
    extractSpecificEntityTokens("scarpe nike con le bolle davanti", "Nike"),
    [],
    "Visual cue words 'bolle davanti' produce zero fake SKU entities",
  );
  const parsedCleaned = parseResolvedModelsPayload(
    {
      confidence: "high",
      models: [
        {
          brand: "Nike",
          model_name: "Nike ACG Radical AirFlow NXT Men's Dri-FIT Long-Sleeve Trail Running Top",
          search_terms: ["Nike ACG Radical AirFlow NXT"],
          core_tokens: ["acg", "radical", "airflow", "nxt"],
        },
        {
          brand: "Nike",
          model_name: "Nike Sportswear Long-Sleeve T-Shirt",
          search_terms: ["Nike Sportswear"],
          core_tokens: ["sportswear", "t-shirt"],
        },
      ],
    },
    "Nike",
    "long_sleeve_top",
  );
  assertEq(parsedCleaned.models.length, 1, "Rejects generic Nike Sportswear filler candidate");
  assertEq(
    parsedCleaned.models[0].model_name,
    "Nike ACG Radical AirFlow NXT",
    "Strips verbose e-commerce suffix from resolved model_name",
  );

  // 2c. Brand prefix normalization & dual-web consensus merge
  const sonarParsed = parseResolvedModelsPayload(
    {
      confidence: "high",
      reasoning_it: "Maglia traforata Nike ACG Radical AirFlow NXT.",
      models: [{
        brand: "Nike",
        model_name: "ACG Radical AirFlow NXT",
        search_terms: ["ACG Radical AirFlow NXT"],
        core_tokens: ["acg", "radical", "airflow", "nxt"],
      }],
    },
    "Nike",
    "long_sleeve_top",
  );
  assertEq(sonarParsed.models[0].model_name, "Nike ACG Radical AirFlow NXT", "Prepends missing parent brand prefix");

  const gptParsed = parseResolvedModelsPayload(
    {
      confidence: "medium",
      reasoning_it: "Nike Radical AirFlow / ACG Radical AirFlow NXT.",
      models: [
        {
          brand: "Nike",
          model_name: "Nike ACG Tech Knit Fleece",
          search_terms: ["Nike ACG Tech Knit"],
          core_tokens: ["knit"],
        },
        {
          brand: "Nike",
          model_name: "Nike ACG Radical AirFlow NXT",
          search_terms: ["Nike Radical AirFlow"],
          core_tokens: ["acg", "radical", "airflow", "nxt"],
        },
      ],
    },
    "Nike",
    "long_sleeve_top",
  );
  const merged = mergeResolvedModelResults([
    { ...sonarParsed, usedWebSearch: true },
    { ...gptParsed, usedWebSearch: true },
  ]);
  assertEq(merged.confidence, "high", "Consensus produces high confidence");
  assertEq(merged.models.length, 1, "Strict consensus drops unconfirmed single-vote filler");
  assertEq(
    merged.models[0].model_name,
    "Nike ACG Radical AirFlow NXT",
    "Consensus candidate sorted strictly first above single-resolver guesses",
  );

  // 2d. Rejects hyphenated generic Dri-FIT ADV Running Top & strips SKU codes
  const driFitRejected = parseResolvedModelsPayload(
    {
      confidence: "high",
      models: [
        {
          brand: "Nike",
          model_name: "Nike Dri-FIT ADV Running Top",
          search_terms: ["Nike Dri-FIT ADV Running Top"],
          core_tokens: ["dri-fit", "adv"],
        },
        {
          brand: "Nike",
          model_name: "Nike ACG Radical AirFlow NXT",
          search_terms: ["Nike ACG Radical AirFlow NXT"],
          core_tokens: ["radical", "airflow", "nxt", "iq5848"],
        },
      ],
    },
    "Nike",
    "long_sleeve_top",
  );
  assertEq(driFitRejected.models.length, 1, "Rejects generic Dri-FIT ADV Running Top");
  assertEq(
    driFitRejected.models[0].core_tokens,
    ["radical", "airflow", "nxt"],
    "Strips SKU code iq5848 from core_tokens",
  );

  // 3. matchesResolvedModel: matches exact NXT + sibling Aero-fit Radical Airflow, rejects Wildsee/Tuff Fleece
  const makeProd = (id: string, canonicalName: string, brand: string, offerTitle: string, offerUrl: string): MatchedProductOut => ({
    id,
    canonical_name: canonicalName,
    brand,
    image_url: null,
    gallery_images: null,
    gender: "Uomo",
    best_price: 134.9,
    highest_price: 150,
    cross_store_savings: 15.1,
    offers: [{
      store_id: "misterrunning",
      store_name: "Mister Running",
      product_id: id,
      title: offerTitle,
      brand,
      price: 134.9,
      original_price: 150,
      discount_pct: 10,
      savings: 15.1,
      url: offerUrl,
      image_url: null,
      gallery_images: null,
      available_sizes: ["M", "L"],
      variant_name: null,
      in_stock: true,
      shipping_cost: 0,
      total_price: 134.9,
      is_free_shipping: true,
      shipping_label: "Spedizione gratuita",
      free_shipping_threshold: null,
      courier: null,
    }],
  });

  const airflowCandidates: ResolvedModelCandidate[] = [
    {
      brand: "Nike",
      model_name: "Nike ACG Radical AirFlow NXT",
      search_terms: ["Nike ACG Radical AirFlow NXT"],
      core_tokens: ["acg", "radical", "airflow", "nxt"],
    },
    {
      brand: "Nike",
      model_name: "Nike Radical AirFlow",
      search_terms: ["Nike Radical AirFlow"],
      core_tokens: ["radical", "airflow"],
    },
  ];
  assert(
    matchesResolvedModel(
      makeProd("p1", "Nike ACG Radical AirFlow NXT", "Nike", "Nike Acg Radical Airflow Nxt Maglia", "https://example.com/p1"),
      airflowCandidates,
    ).matched,
    "Matches Nike ACG Radical AirFlow NXT",
  );
  assert(
    matchesResolvedModel(
      makeProd("p2", "Nike Aero-fit Radical Airflow Maglia", "Nike", "Nike Aero-fit Radical Airflow Maglia Cool Grey", "https://example.com/p2"),
      airflowCandidates,
    ).matched,
    "Matches sibling Nike Aero-fit Radical Airflow Maglia",
  );
  assertEq(
    matchesResolvedModel(
      makeProd("p3", "Nike ACG Wildsee Maglia", "Nike", "Nike ACG Wildsee Long Sleeve", "https://example.com/p3"),
      airflowCandidates,
    ).matched,
    false,
    "Does NOT match Nike ACG Wildsee",
  );
  assertEq(
    matchesResolvedModel(
      makeProd("p4", "Nike ACG Tuff Fleece", "Nike", "Nike ACG Tuff Fleece Pullover", "https://example.com/p4"),
      airflowCandidates,
    ).matched,
    false,
    "Does NOT match Nike ACG Tuff Fleece",
  );

  const garminCandidates: ResolvedModelCandidate[] = [
    { brand: "Garmin", model_name: "Garmin Fenix 8", search_terms: ["Garmin Fenix 8"], core_tokens: ["fenix", "8"] },
  ];
  assert(
    matchesResolvedModel(
      makeProd("g1", "Garmin Fenix 8 AMOLED 47mm", "Garmin", "Garmin Fenix 8 Sapphire AMOLED", "https://example.com/g1"),
      garminCandidates,
    ).matched,
    "Matches Garmin Fenix 8",
  );
  assertEq(
    matchesResolvedModel(
      makeProd("g2", "Garmin Forerunner 55", "Garmin", "Garmin Forerunner 55 GPS", "https://example.com/g2"),
      garminCandidates,
    ).matched,
    false,
    "Does NOT match Garmin Forerunner 55",
  );

  // 4. evaluateDeterministicFastPath never skips Stage-1 when needsModelResolution is true
  const fpClassic = evaluateDeterministicFastPath({
    normalizedQuery: "Nike long sleeve ACG bucata",
    mode: "classic",
    isFollowUp: false,
    categorySwitched: false,
    pureQuestion: false,
    broadeningFollowUp: false,
    currentBrand: "Nike",
    allQueryBrandsCount: 1,
    currentEntities: ["acg"],
    currentExplicitPType: "long_sleeve_top",
    detProductType: "long_sleeve_top",
    hasExplicitFilterMutation: false,
    hasPriorSubject: false,
    needsModelResolution: true,
  });
  assertEq(fpClassic.skipStage1, false, "Classic mode never skips model resolution when needed");
  assertEq(fpClassic.skipStage2, true, "Classic mode still skips Stage-2 merchandising");

  const fpDeep = evaluateDeterministicFastPath({
    normalizedQuery: "garmin con la torcia",
    mode: "deep_dive",
    isFollowUp: false,
    categorySwitched: false,
    pureQuestion: false,
    broadeningFollowUp: false,
    currentBrand: "Garmin",
    allQueryBrandsCount: 1,
    currentEntities: [],
    currentExplicitPType: "gps_watch",
    detProductType: "gps_watch",
    hasExplicitFilterMutation: false,
    hasPriorSubject: false,
    needsModelResolution: true,
  });
  assertEq(fpDeep.skipStage1, false, "Deep Dive mode never skips model resolution when needed");
  assertEq(fpDeep.skipStage2, false, "Deep Dive mode keeps Stage-2 merchandising");

  // 5. isProductCompatible for long_sleeve_top accepts Radical Airflow Maglia while blocking caps, tanks, short sleeves
  assertEq(
    isProductCompatible(
      {
        canonical_name: "Nike Aero-fit Radical Airflow Maglia",
        brand: "Nike",
        category: "apparel",
        gender: "Uomo",
        best_price: 132.5,
        offers: [{ title: "Nike Aero-fit Radical Airflow Maglia - Cool Grey/black", url: "https://misterrunning.com/ix6070" }],
      },
      "long_sleeve_top",
      "nike long sleeve bucata",
    ),
    true,
    "Nike Aero-fit Radical Airflow Maglia accepted as long_sleeve_top",
  );
  assertEq(
    isProductCompatible(
      {
        canonical_name: "Nike ACG Radical AirFlow Canotta",
        brand: "Nike",
        category: "apparel",
        gender: "Uomo",
        best_price: 89.9,
        offers: [{ title: "Nike ACG Radical AirFlow Canotta Running", url: "https://example.com/iw0767" }],
      },
      "long_sleeve_top",
      "nike long sleeve bucata",
    ),
    false,
    "Canotta / singlet rejected for long_sleeve_top",
  );
  assertEq(
    isProductCompatible(
      {
        canonical_name: "Nike ACG Radical AirFlow Cappello",
        brand: "Nike",
        category: "gear",
        gender: "Unisex",
        best_price: 39.9,
        offers: [{ title: "Nike ACG Radical AirFlow Cappello Trail", url: "https://example.com/ix1854" }],
      },
      "long_sleeve_top",
      "nike long sleeve bucata",
    ),
    false,
    "Cap / cappello rejected for long_sleeve_top",
  );
  assertEq(
    isProductCompatible(
      {
        canonical_name: "Nike Radical AirFlow Maglia a manica corta",
        brand: "Nike",
        category: "apparel",
        gender: "Uomo",
        best_price: 109.9,
        offers: [{ title: "Nike Radical AirFlow Maglia a manica corta Dri-FIT", url: "https://example.com/iv5366" }],
      },
      "long_sleeve_top",
      "nike long sleeve bucata",
    ),
    false,
    "Short sleeve tee rejected for long_sleeve_top",
  );
});

Deno.test("Systemic overhaul: all 27 stores, stripStoreMentions, contrastive negation & feature negation", () => {
  // Missing live stores now recognized
  assertEq(extractStoreFilter("Adidas bw army su solebox")?.id, "solebox", "solebox");
  assertEq(extractStoreFilter("Sneakers su Footpatrol")?.id, "footpatrol", "footpatrol");
  assertEq(extractStoreFilter("Scarpe Nike su BSTN")?.id, "bstn", "bstn");
  assertEq(extractStoreFilter("Scarpe su i-Run")?.id, "irun", "i-Run");
  assertEq(extractStoreFilter("Giacca su all4cycling")?.id, "all4cycling", "all4cycling");
  assertEq(extractStoreFilter("Bici su evolutionbikes")?.id, "evolutionbikes", "evolutionbikes");
  assertEq(extractStoreFilter("Scarpe tennis su Mister Tennis")?.id, "mistertennis", "mistertennis");
  assertEq(extractStoreFilter("Scarpette su Oliunìd")?.id, "oliunid", "oliunid");
  assertEq(extractStoreFilter("Brooks su Athletic Milano")?.id, "athletic", "athletic");
  assertEq(extractStoreFilter("Costume su Anima Sportiva")?.id, "animasportiva", "animasportiva");
  assertEq(extractStoreFilter("Giacca su Pennente Outdoor")?.id, "pennenteoutdoor", "pennenteoutdoor");
  assertEq(extractStoreFilter("Jordan su Space23")?.id, "space23", "space23");
  assertEq(extractStoreFilter("Oakley su Pro-M Store")?.id, "promstore", "promstore");
  assertEq(extractStoreFilter("Pala su PadelPROShop")?.id, "padelproshop", "padelproshop");
  assertEq(extractStoreFilter("Scarpe su nike.com")?.id, "nike", "nike.com context-gated");
  assertEq(extractStoreFilter("Scarpe su adidas.it")?.id, "adidas", "adidas.it context-gated");
  assertEq(extractStoreFilter("Scarpe su puma.com")?.id, "puma", "puma.com context-gated");
  assertEq(extractStoreFilter("Scarpe adidas")?.id ?? null, null, "bare brand 'adidas' MUST NOT trigger store filter");
  assertEq(extractStoreFilter("Scarpe nike")?.id ?? null, null, "bare brand 'nike' MUST NOT trigger store filter");
  assertEq(extractStoreFilter("Racchetta su smashinn")?.id, "tradeinn", "Tradeinn sub-store smashinn");
  assertEq(extractStoreFilter("Occhiali su snowinn")?.id, "tradeinn", "Tradeinn sub-store snowinn");
  assertEq(resolveStoreById("solebox")?.label, "Solebox", "resolveStoreById solebox");
  assertEq(resolveStoreById("footpatrol")?.label, "Footpatrol", "resolveStoreById footpatrol");

  // stripStoreMentions removes store prepositions cleanly
  const stripped = stripStoreMentions("Adidas bw army su solebox");
  assert(!/solebox/i.test(stripped), `stripStoreMentions should remove solebox: ${stripped}`);
  assert(/bw army/i.test(stripped), `stripStoreMentions should preserve model tokens: ${stripped}`);

  // Contrastive negation stops at "ma" / "però" / "invece" / "solo su"
  assertEq(extractExcludedStores("non su Cisalfa ma su Decathlon").map((s) => s.id), ["cisalfa"], "excludes only Cisalfa");
  assertEq(extractStoreFilter("non su Cisalfa ma su Decathlon")?.id, "decathlon", "keeps Decathlon as target store");

  // Feature negation + store filter
  assertEq(extractExcludedBrands("scarpe senza gore-tex su Solebox"), [], "senza gore-tex is NOT excluded brand");
  assertEq(extractStoreFilter("scarpe senza gore-tex su Solebox")?.id, "solebox", "still captures Solebox");
  assertEq(extractExcludedBrands("scarpe running non Nike sotto 130 euro"), ["Nike"], "excludes Nike");
  assertEq(extractExcludedBrands("scarpe non Nike ma Adidas"), ["Nike"], "excludes Nike only before contrastive 'ma'");
});

Deno.test("Systemic overhaul: brand family matching, Unicode boundaries & collision guards", () => {
  // Brand families
  assertEq(brandMatchesFamily("adidas Originals", "adidas Originals BW Army", "Adidas"), true, "adidas Originals matches Adidas family");
  assertEq(brandMatchesFamily("ASICS SportStyle", "ASICS GEL-NYC", "Asics"), true, "ASICS SportStyle matches Asics family");
  assertEq(brandMatchesFamily("On Running", "On Cloudmonster", "On"), true, "On Running matches On family");
  assertEq(brandMatchesFamily("Nike Jordan", "Nike Air Jordan 1", "Jordan"), true, "Nike Jordan matches Jordan family");
  assertEq(brandMatchesFamily("MM6 Maison Margiela", "MM6 x Salomon", "Maison Margiela"), true, "MM6 Maison Margiela matches Maison Margiela");
  assertEq(brandMatchesFamily("Nike", "Nike Pegasus 41", "Adidas"), false, "Nike does not match Adidas");

  // Accented / punctuation brands & collision guards
  assertEq(extractBrand("Maglia Alé ciclismo"), "Alé", "Unicode Alé brand detected");
  assertEq(extractBrand("Occhiali RH+"), "RH+", "RH+ brand detected");
  assertEq(extractBrand("Adidas Stan Smith"), "Adidas", "Stan Smith must NOT collide with Smith");
  assertEq(extractAllBrands("Adidas Stan Smith").includes("Smith"), false, "Stan Smith never extracts Smith");
  assertEq(extractAllBrands("Jordan Travis Scott").includes("Scott"), false, "Travis Scott never extracts Scott");
  assertEq(extractAllBrands("Sella Brooks England").includes("Brooks"), false, "Brooks England never extracts Brooks");
  assertEq(extractAllBrands("Scarpe da corsa 361€").includes("361°"), false, "361€ never extracts 361°");
  assertEq(extractAllBrands("Fascia headband per running").includes("Head"), false, "headband never extracts Head");
  assertEq(extractAllBrands("Adidas BW Army Polar Blue").includes("Polar"), false, "Polar Blue never extracts Polar");
  assertEq(extractBrand("Scarpe da corsa On"), "On", "Scarpe da corsa On extracts On");
});

Deno.test("Systemic overhaul: fuzzy matching, entity extraction, modelFamilyKey & typo safety", () => {
  // 1-edit fuzzy matching on >=5 char non-numeric tokens
  assertEq(tokenMatchesText("devon", "Adidas Bw Army Decon"), "fuzzy", "devon -> decon fuzzy match");
  assertEq(tokenMatchesText("decon", "Adidas Bw Army Decon"), "exact", "decon -> decon exact match");
  assertEq(tokenMatchesText("pegasus", "Adidas Bw Army Decon"), "none", "pegasus -> bw army none");
  assertEq(tokenMatchesText("245", "Garmin Forerunner 255"), "none", "numeric tokens NEVER fuzzy match");

  // Entity tokens keep model numbers and strip store mentions
  assertEq(extractSpecificEntityTokens("Adidas bw army su solebox", "Adidas"), ["bw", "army"], "bw army without solebox");
  assertEq(extractSpecificEntityTokens("Garmin 245", "Garmin"), ["245"], "Garmin 245 keeps 245");
  assertEq(extractSpecificEntityTokens("Nike Air Max 90", "Nike"), ["air", "max", "90"], "Air Max 90 keeps max and 90");
  assertEq(extractSpecificEntityTokens("Brooks Ghost Max 2", "Brooks"), ["ghost", "max", "2"], "Ghost Max 2 keeps max and 2");

  // Multi-word brands diversify cleanly in modelFamilyKey
  const nb1 = {
    canonical_name: "New Balance Fresh Foam 1080 v14",
    brand: "New Balance",
  } as MatchedProductOut;
  const nb2 = {
    canonical_name: "New Balance FuelCell Rebel v4",
    brand: "New Balance",
  } as MatchedProductOut;
  assert(
    modelFamilyKey(nb1) !== modelFamilyKey(nb2),
    `Expected distinct modelFamilyKey for NB 1080 vs Rebel: ${modelFamilyKey(nb1)} vs ${modelFamilyKey(nb2)}`,
  );
  const ls1 = {
    canonical_name: "La Sportiva Bushido III",
    brand: "La Sportiva",
  } as MatchedProductOut;
  const ls2 = {
    canonical_name: "La Sportiva Prodigio Pro",
    brand: "La Sportiva",
  } as MatchedProductOut;
  assert(
    modelFamilyKey(ls1) !== modelFamilyKey(ls2),
    `Expected distinct modelFamilyKey for La Sportiva Bushido vs Prodigio: ${modelFamilyKey(ls1)} vs ${modelFamilyKey(ls2)}`,
  );
});

Deno.test("Systemic overhaul: isProductCompatible URL/bundle/category guards & coupon computation", () => {
  // Polar Blue shoe NOT rejected by Polar watch brand
  assertEq(
    isProductCompatible(
      {
        canonical_name: "Saucony Ride 18",
        brand: "Saucony",
        category: "shoes",
        gender: "Uomo",
        best_price: 120,
        offers: [{ title: "Saucony Ride 18 - Polar Blue", url: "https://example.com/ride-18-polar-blue" }],
      },
      "shoes",
      "scarpe saucony",
    ),
    true,
    "Polar Blue colorway shoe is compatible",
  );
  // Watch bundled with strap accepted
  assertEq(
    isProductCompatible(
      {
        canonical_name: "Garmin Forerunner 265 con cinturino in silicone",
        brand: "Garmin",
        category: "gps_watch",
        gender: "Unisex",
        best_price: 399,
        offers: [{ title: "Garmin Forerunner 265 con cinturino in silicone", url: "https://example.com/fr265" }],
      },
      "gps_watch",
      "garmin forerunner 265",
    ),
    true,
    "Watch with strap bundle accepted as gps_watch",
  );
  // HRM listing compatible watches accepted
  assertEq(
    isProductCompatible(
      {
        canonical_name: "Garmin HRM-Pro Plus fascia cardio compatibile Forerunner",
        brand: "Garmin",
        category: "sensor",
        gender: "Unisex",
        best_price: 99,
        offers: [{ title: "Garmin HRM-Pro Plus fascia cardio compatibile Forerunner", url: "https://example.com/hrm-pro-plus" }],
      },
      "heart_rate_monitor",
      "garmin hrm pro fascia cardio",
    ),
    true,
    "HRM mentioning compatible watch accepted",
  );
  // Bike computer with mount bundle accepted
  assertEq(
    isProductCompatible(
      {
        canonical_name: "Garmin Edge 540 con supporto frontale",
        brand: "Garmin",
        category: "gear",
        gender: "Unisex",
        best_price: 329,
        offers: [{ title: "Garmin Edge 540 con supporto frontale", url: "https://example.com/edge-540" }],
      },
      "bike_computer",
      "ciclocomputer garmin edge 540",
    ),
    true,
    "Edge 540 with mount accepted as bike_computer",
  );
  // Eyewear with case accepted
  assertEq(
    isProductCompatible(
      {
        canonical_name: "Oakley Sutro con custodia rigida",
        brand: "Oakley",
        category: "cycling",
        gender: "Unisex",
        best_price: 139,
        offers: [{ title: "Oakley Sutro con custodia rigida", url: "https://example.com/sutro" }],
      },
      "eyewear",
      "occhiali oakley sutro",
    ),
    true,
    "Oakley Sutro with case accepted as eyewear",
  );
  // Gloves allowed under headwear? Wait: allowed categories include gloves
  assert(
    (getAllowedCategoriesForProductType("headwear") ?? []).includes("gloves"),
    "headwear allowed categories include gloves",
  );

  // Coupon computation respects store, sale/full-price, min_spend, expiry and computes estimated_price
  const best = computeBestCouponForOffer(
    {
      store_id: "solebox",
      price: 67.89,
      original_price: 149.99,
      discount_pct: 55,
      is_free_shipping: false,
      shipping_cost: 9.99,
    },
    { brand: "Adidas", category: "shoes", canonical_name: "Adidas BW Army Decon" },
    [
      {
        id: "c1",
        store_id: "solebox",
        code: null,
        title: "CHRISTMAS SALE - 30% OFF*!",
        discount_type: "percent",
        discount_value: 30,
        min_spend: null,
        only_sale_items: true,
        only_full_price: false,
        applies_to_brands: [],
        excluded_brands: [],
        applies_to_categories: [],
        match_confidence: "conditional",
        ends_at: "2099-01-01T00:00:00Z",
      },
      {
        id: "c2",
        store_id: "bstn",
        code: "BIG50",
        title: "50% OFF BSTN",
        discount_type: "percent",
        discount_value: 50,
        min_spend: null,
        only_sale_items: false,
        only_full_price: false,
        applies_to_brands: [],
        excluded_brands: [],
        applies_to_categories: [],
        match_confidence: "store_wide",
        ends_at: "2099-01-01T00:00:00Z",
      },
    ],
  );
  assert(best != null, "Should return matching Solebox coupon");
  assertEq(best?.discount_pct, 30, "Best Solebox coupon is 30%");
  assertEq(best?.estimated_price, 47.52, "Estimated price matches €47.52");
});

Deno.test("Invariant: allowed and blocked categories never overlap for any ProductType", () => {
  const allProductTypes = [
    "leggings_tights", "shorts", "pants", "long_sleeve_top", "short_sleeve_top",
    "singlet_top", "top", "jacket", "socks", "headwear", "heart_rate_monitor",
    "bike_computer", "gps_watch", "eyewear", "hydration", "shoes", "trail_shoes",
    "padel_racket", "tennis_racket", "football_boots", "basketball_shoes",
    "padel_shoes", "tennis_shoes", "volleyball_shoes", "swim", "winter_sports",
    "nutrition", "smart_trainer",
  ] as const;
  for (const pt of allProductTypes) {
    const allowed = new Set(getAllowedCategoriesForProductType(pt) ?? []);
    const blocked = new Set(getBlockedCategoriesForProductType(pt) ?? []);
    const overlap = [...allowed].filter((c) => blocked.has(c));
    assertEq(
      overlap,
      [],
      `ProductType '${pt}' has contradictory allowed ∩ blocked categories: ${JSON.stringify(overlap)}`,
    );
  }
});

Deno.test("E2E benchmark regressions: store preposition brand strip, 'ma' stopword, no road flagships on store/lifestyle browse", () => {
  assertEq(
    extractBrand("Scarpe non su Cisalfa ma su Decathlon"),
    null,
    "store preposition 'su Decathlon' must NOT lock brand='Decathlon'",
  );
  assertEq(
    extractBrand("Scarpe Decathlon"),
    "Decathlon",
    "bare brand/store 'Scarpe Decathlon' still extracts brand='Decathlon'",
  );
  assertEq(
    extractSpecificEntityTokens("Scarpe non su Cisalfa ma su Decathlon", null),
    [],
    "Italian conjunction 'ma' must NOT become an entity token",
  );
  const footpatrolTerms = buildCatalogSearchTerms({
    rawQuery: "Sneakers su Footpatrol",
    productType: "shoes",
    hasStoreFilter: true,
  });
  const joined = footpatrolTerms.join(" | ").toLowerCase();
  assert(!joined.includes("novablast"), `Should NOT inject road flagship novablast on store browse: ${joined}`);
  assert(!joined.includes("brooks ghost"), `Should NOT inject road flagship brooks ghost on store browse: ${joined}`);
  assert(!joined.includes("hoka clifton"), `Should NOT inject road flagship hoka clifton on store browse: ${joined}`);

  // Single refurbished offer in a cluster must NOT nuke brand-new offers
  assertEq(
    isProductCompatible(
      {
        canonical_name: "Garmin Edge 840 Solar",
        brand: "Garmin",
        category: "cycling",
        gender: "Unisex",
        best_price: 399,
        offers: [
          { title: "Garmin Edge 840 Solar Ricondizionato", url: "https://example.com/refurb" },
          { title: "Garmin Edge 840 Solar - Ciclocomputer - Nero", url: "https://example.com/new" },
        ],
      },
      "bike_computer",
      "Garmin 840",
    ),
    true,
    "1 refurbished offer must NOT reject brand-new Garmin Edge 840 Solar cluster",
  );
});

Deno.test("Image URL sanitization rejects truncated CDN transforms & placeholders while keeping valid comma-transform and -blank.webp URLs", () => {
  assertEq(isValidImageUrl("https://assets.adidas.com/images/w_1080"), false, "truncated Adidas URL rejected");
  assertEq(isValidImageUrl("https://product.alltricks.com/merch/no-image-v2.jpg"), false, "Alltricks no-image placeholder rejected");
  assertEq(isValidImageUrl("https://static.nike.com/a/images/c_limit%2Ch_2500%2Cw_2500%2Cf_png/u_9ddf04c7-2a9a-4d76-add1-d15af8f0263d?a=1"), false, "incomplete Nike template URL rejected");
  assertEq(
    isValidImageUrl("https://assets.adidas.com/images/w_1080,h_1080,f_auto,q_auto:sensitive,fl_lossy/a90c608a97f7488690fd8be05452ce1f_9366/Scarpe_R71_Verde_IH1326_01_standard.jpg"),
    true,
    "full Adidas comma-transform URL accepted",
  );
  assertEq(
    isValidImageUrl("https://www.tradeinn.com/f/14047/140474202/pentagon-felpa-hawk-blank.webp"),
    true,
    "real Tradeinn -blank.webp filename accepted",
  );
});

Deno.test("Search perfection overhaul: outlier-safe stats, M/W gender, new types/use-cases, brand collisions & ski binding block", () => {
  // 1. Outlier-safe cross-store savings (fixes €541.44 vs €158.99 -> -382 € bug)
  const makeOffer = (store_id: string, price: number, sizes: string[] = ["42", "43"], title = "Nike Alphafly 3", url = "https://example.com"): OfferOut => ({
    store_id,
    store_name: store_id,
    product_id: "p1",
    title,
    brand: "Nike",
    price,
    original_price: null,
    discount_pct: null,
    savings: null,
    url,
    image_url: null,
    gallery_images: null,
    available_sizes: sizes,
    variant_name: null,
    in_stock: true,
    shipping_cost: 0,
    total_price: price,
    is_free_shipping: true,
    shipping_label: "Gratis",
    free_shipping_threshold: null,
    courier: null,
  });
  const stats = computeOfferStats(
    [
      makeOffer("alltricks", 158.99),
      makeOffer("alltricks", 163.99),
      makeOffer("misterrunning", 199.99),
      makeOffer("cisalfa", 229.99),
      makeOffer("outlier_store", 541.44),
    ],
    { hasExplicitSize: false, isFootwear: true },
  );
  assertEq(stats.distinct_store_count, 4, "distinct store count deduplicates multiple Alltricks offers");
  assert(
    stats.cross_store_savings != null && stats.cross_store_savings > 0 && stats.cross_store_savings < 100,
    `Outlier €541.44 must be capped from cross_store_savings, got ${stats.cross_store_savings}`,
  );

  // 2. Offer-level M/W trailing gender suffixes & URL detection + inferGenderFromOffers
  assertEq(offerMatchesGender("Nike Alphafly 3 M", "https://store.it/alphafly-3", "uomo"), true, "Trailing M matches uomo");
  assertEq(offerMatchesGender("Nike Alphafly 3 W", "https://store.it/alphafly-3", "uomo"), false, "Trailing W rejected for uomo");
  assertEq(offerMatchesGender("Nike Alphafly 3", "https://store.it/donna/alphafly-3", "donna"), true, "URL /donna/ matches donna");
  assertEq(offerMatchesGender("Maglia Termica S-M", "https://store.it/maglia", "donna"), true, "Size S-M not treated as male gender");
  assertEq(offerMatchesGender("Nike Alphafly 3 100m", "https://store.it/alphafly", "donna"), true, "100m must NOT trigger male flag");
  assertEq(
    inferGenderFromOffers(
      [
        { title: "Nike Alphafly 3 Uomo", url: "https://a.it/u" },
        { title: "Nike Alphafly 3 Donna", url: "https://b.it/d" },
      ],
      null,
    ),
    "Uomo | Donna",
    "Mixed Uomo + Donna offers infer 'Uomo | Donna'",
  );

  // 3. New product types + Italian verb 'calza' guard
  assertEq(detectExplicitProductType("cuffie conduzione ossea corsa"), "headphones", "bone-conduction headphones detected");
  assertEq(detectExplicitProductType("reggiseno sportivo corsa"), "sports_bra", "sports bra detected");
  assertEq(detectExplicitProductType("ciabatte recupero post corsa"), "slides", "recovery slides detected");
  assertEq(detectExplicitProductType("borsa palestra scarpe"), "bags", "gym bag detected");
  assertEq(detectExplicitProductType("come calza nike pegasus"), "shoes", "Italian verb 'calza' must NOT trigger socks on Pegasus");
  assertEq(detectExplicitProductType("come calza"), null, "Standalone Italian verb 'calza' returns null, not socks");

  // 4. Brand collision safety (Polar color, Cube, Peak, Arena)
  assertEq(extractBrand("Nike Maglia Polar/Black"), "Nike", "'Polar/Black' colorway is NOT brand Polar");
  assertEq(brandMatchesFamily("Hoka", "Hoka Clifton 9", "On"), false, "Hoka Clifton 9 must NOT match excluded brand On");
  assertEq(brandMatchesFamily("Salomon", "Salomon Speedcross 6", "On"), false, "Salomon must NOT match excluded brand On");

  // 5. New use cases & stability beating max_cushion on pronatore + 85kg
  assertEq(detectUseCase("scarpe running pronatore pesante 85kg", "shoes"), "stability", "stability beats max_cushion for pronatore 85kg");
  assertEq(detectUseCase("scarpe comode per camminare tutto il giorno", "shoes"), "walking_comfort", "walking_comfort detected");
  assertEq(detectUseCase("orologio gps con mappe offline", "gps_watch"), "trail_watch_maps", "trail_watch_maps detected");
  assertEq(detectUseCase("calze compressione corsa", "socks"), "compression_socks", "compression_socks detected");
  assertEq(detectUseCase("borraccia termica ciclismo", "hydration"), "cycling_bottle", "cycling_bottle detected");
  assertEq(detectUseCase("abbigliamento termico sci uomo", null), "ski_thermal", "ski_thermal detected");

  // 6. Ski binding blocked on Salomon XT 6 shoes
  assertEq(
    isProductCompatible(
      { canonical_name: "Salomon Max 6 XT Attacco M10 Gw L80", brand: "Salomon", category: "shoes", best_price: 299, offers: [] },
      "shoes",
      "salomon xt 6",
    ),
    false,
    "Ski binding rejected for Salomon XT 6 shoes query",
  );

  // 7. Fast-path residual guard: descriptive queries must NOT skip Stage-1
  const fpDesc = evaluateDeterministicFastPath({
    normalizedQuery: "scarpe comode per camminare tutto il giorno",
    mode: "deep_dive",
    isFollowUp: false,
    categorySwitched: false,
    pureQuestion: false,
    broadeningFollowUp: false,
    currentBrand: null,
    allQueryBrandsCount: 0,
    currentEntities: [],
    currentExplicitPType: "shoes",
    detProductType: "shoes",
    hasExplicitFilterMutation: false,
    hasPriorSubject: false,
    needsModelResolution: false,
  });
  assertEq(fpDesc.skipStage1, false, "Descriptive walking query must NOT skip Stage-1");
});
