import {
  BRAND_RACE_SHOE_FLAGSHIPS,
  buildCatalogSearchTerms,
  detectExplicitProductType,
  detectProductType,
  detectSingleProductType,
  detectUseCase,
  evaluateDeterministicFastPath,
  extractBrand,
  extractSpecificEntityTokens,
  isProductCompatible,
  normalizeQueryTypos,
  sanitizeEntityTokens,
} from "./catalog.ts";
import {
  classifyAutoSearchRoute,
  detectColorConstraint,
  detectReferenceModelAlternative,
  emptyReplayedContext,
  guardLlmPlanFilters,
  isPriceFairnessQuestion,
  isPureAdviceQuestion,
  isStandaloneConversationalAdviceQuery,
  needsOnlineWebSearch,
  parseLocalConstraints,
  reconstructPriorContext,
  resolveFollowUpTransition,
  resolveProceedToCatalogModels,
} from "./followup.ts";

function assert(cond: unknown, msg: string): void {
  if (!cond) throw new Error(`Assertion failed: ${msg}`);
}

function assertEq<T>(actual: T, expected: T, msg: string): void {
  const a = JSON.stringify(actual);
  const e = JSON.stringify(expected);
  if (a !== e) throw new Error(`${msg}\n  expected: ${e}\n  actual:   ${a}`);
}

Deno.test("Regression: 'Fascia cardio' -> 'Marca Garmin con prezzo minore?' stays heart_rate_monitor, Garmin, price_asc, clean keywords", () => {
  const prior = reconstructPriorContext({
    prevContext: {
      subject_query: "Fascia cardio",
      product_type: "heart_rate_monitor",
      brand: null,
      entity_tokens: [],
    },
    contextQuery: "Fascia cardio",
    recentTurns: [{ query: "Fascia cardio" }],
    preferredSize: "43",
  });
  const local = parseLocalConstraints("Marca Garmin con prezzo minore?");
  const tr = resolveFollowUpTransition({ local, isFollowUp: true, prior });

  assertEq(tr.categorySwitched, false, "MUST NOT switch category from heart_rate_monitor to gps_watch");
  assertEq(tr.detProductType, "heart_rate_monitor", "detProductType stays heart_rate_monitor");
  assertEq(tr.currentBrand, "Garmin", "brand resolves to Garmin");
  assertEq(tr.currentEntities, [], "'marca' and 'minore' must NEVER become entity tokens");
  assertEq(local.sort_by, "price_asc", "'prezzo minore' sets sort_by = price_asc");
  assertEq(tr.pureQuestion, false, "MUST NOT be treated as pure Q&A advice");
  assertEq(tr.effectiveSubjectQuery, "Fascia cardio", "subjectQuery remains Fascia cardio");

  // Search terms must contain Garmin HRM terms and ZERO cross-brand 'polar h10' terms!
  const terms = buildCatalogSearchTerms({
    rawQuery: tr.effectiveSubjectQuery,
    keywords: [],
    brand: tr.currentBrand,
    productType: tr.detProductType,
    entityTokens: tr.currentEntities,
  });
  assert(terms.length >= 2, `Expected multiple Garmin HRM search terms, got: ${JSON.stringify(terms)}`);
  assert(
    terms.some((t) => /garmin.*fascia cardio|garmin.*hrm/i.test(t)),
    `Expected Garmin HRM search term, got: ${JSON.stringify(terms)}`,
  );
  assert(
    terms.every((t) => !/\bpolar\b/i.test(t)),
    `Cross-brand pollution ('polar') leaked into Garmin terms: ${JSON.stringify(terms)}`,
  );
});

Deno.test("Systemic: Bare multi-category brands NEVER trigger false category switches on follow-ups, while explicit switches DO", () => {
  const cases: Array<{ turn1: string; turn2: string; expectedPt: string; expectedBrand: string }> = [
    { turn1: "Fascia cardio", turn2: "Marca Garmin con prezzo minore?", expectedPt: "heart_rate_monitor", expectedBrand: "Garmin" },
    { turn1: "Fascia cardio", turn2: "E Coros?", expectedPt: "heart_rate_monitor", expectedBrand: "Coros" },
    { turn1: "Fascia cardio", turn2: "Solo Polar", expectedPt: "heart_rate_monitor", expectedBrand: "Polar" },
    { turn1: "Ciclocomputer", turn2: "Solo Garmin sotto 300 euro", expectedPt: "bike_computer", expectedBrand: "Garmin" },
    { turn1: "Ciclocomputer", turn2: "Modelli Bryton", expectedPt: "bike_computer", expectedBrand: "Bryton" },
    { turn1: "Scarpe da padel", turn2: "Marca Bullpadel", expectedPt: "padel_shoes", expectedBrand: "Bullpadel" },
    { turn1: "Giacca antivento", turn2: "Oakley", expectedPt: "jacket", expectedBrand: "Oakley" },
    { turn1: "Borraccia running", turn2: "Enervit", expectedPt: "hydration", expectedBrand: "Enervit" },
    { turn1: "Orologio GPS", turn2: "Suunto", expectedPt: "gps_watch", expectedBrand: "Suunto" },
  ];

  for (const c of cases) {
    const prior = reconstructPriorContext({
      prevContext: null,
      contextQuery: c.turn1,
      recentTurns: [{ query: c.turn1 }],
      preferredSize: null,
    });
    const local = parseLocalConstraints(c.turn2);
    const tr = resolveFollowUpTransition({ local, isFollowUp: true, prior });
    assertEq(tr.categorySwitched, false, `${c.turn1} -> ${c.turn2} must NOT switch category`);
    assertEq(tr.detProductType, c.expectedPt, `${c.turn1} -> ${c.turn2} productType`);
    assertEq(tr.currentBrand, c.expectedBrand, `${c.turn1} -> ${c.turn2} brand`);
    assertEq(tr.currentEntities, [], `${c.turn1} -> ${c.turn2} should have 0 stray entity tokens`);
  }

  // Standalone fresh bare-brand queries STILL resolve their primary default category!
  assertEq(detectSingleProductType("Garmin"), "gps_watch", "Standalone 'Garmin' defaults to gps_watch");
  assertEq(detectSingleProductType("Oakley"), "eyewear", "Standalone 'Oakley' defaults to eyewear");
  assertEq(detectSingleProductType("Bullpadel"), "padel_racket", "Standalone 'Bullpadel' defaults to padel_racket");
  assertEq(detectSingleProductType("Bryton"), "bike_computer", "Standalone 'Bryton' defaults to bike_computer");
  assertEq(detectSingleProductType("Enervit"), "nutrition", "Standalone 'Enervit' defaults to nutrition");
  assertEq(detectSingleProductType("CamelBak"), "hydration", "Standalone 'CamelBak' defaults to hydration");

  // Explicit category switches STILL work!
  const hrmPrior = reconstructPriorContext({
    prevContext: null,
    contextQuery: "Fascia cardio",
    recentTurns: [{ query: "Fascia cardio" }],
    preferredSize: null,
  });
  const watchSwitch1 = resolveFollowUpTransition({
    local: parseLocalConstraints("E invece un orologio Garmin?"),
    isFollowUp: true,
    prior: hrmPrior,
  });
  assertEq(watchSwitch1.categorySwitched, true, "'orologio Garmin' switches to gps_watch");
  assertEq(watchSwitch1.detProductType, "gps_watch", "detProductType switches to gps_watch");

  const watchSwitch2 = resolveFollowUpTransition({
    local: parseLocalConstraints("Garmin Forerunner 265"),
    isFollowUp: true,
    prior: hrmPrior,
  });
  assertEq(watchSwitch2.categorySwitched, true, "'Garmin Forerunner 265' switches to gps_watch");
  assertEq(watchSwitch2.detProductType, "gps_watch", "detProductType switches to gps_watch");

  // detectProductType(query, contextQuery) also preserves prior HRM over bare brand!
  assertEq(
    detectProductType("Marca Garmin con prezzo minore?", "Fascia cardio"),
    "heart_rate_monitor",
    "detectProductType preserves context heart_rate_monitor over bare Garmin",
  );
});

Deno.test("All 11 iOS chip-removal reset queries produce ZERO entity tokens and preserve subject", () => {
  const resetQueries = [
    "Rimuovi limite di prezzo",
    "Tutte le taglie",
    "Tutti i generi",
    "Tutti i colori",
    "Tutti i negozi",
    "Tutti i brand",
    "Rimuovi filtro spedizione",
    "Rimuovi filtro sconti",
    "Rimuovi esclusioni",
    "Ordine consigliato",
    "Rimuovi tutti i filtri",
    "Includi spedizione a pagamento",
  ];

  const prior = reconstructPriorContext({
    prevContext: {
      subject_query: "Nike long sleeve bucate",
      product_type: "long_sleeve_top",
      brand: "Nike",
      entity_tokens: [],
    },
    contextQuery: "Nike long sleeve bucate",
    recentTurns: [{ query: "Nike long sleeve bucate" }],
    preferredSize: "M",
  });

  for (const rq of resetQueries) {
    assertEq(extractSpecificEntityTokens(rq, null), [], `extractSpecificEntityTokens('${rq}') must be []`);
    const local = parseLocalConstraints(rq);
    const tr = resolveFollowUpTransition({ local, isFollowUp: true, prior });
    assertEq(tr.currentEntities, [], `transition.currentEntities for '${rq}' must be []`);
    assertEq(tr.detProductType, "long_sleeve_top", `productType preserved on '${rq}'`);
    assertEq(tr.isPureResetTurn, true, `'${rq}' detected as pure reset turn`);
    if (rq === "Tutti i brand") {
      assert(!/\bnike\b/i.test(tr.effectiveSubjectQuery), `Brand reset strips old brand from subject: '${tr.effectiveSubjectQuery}'`);
    }
  }
});

Deno.test("Real production log regressions: Italian stopwords, plurals, typos, sort phrases, brand switch, digit follow-up", () => {
  // 1. Plural 'Fasce cardio' & typo 'Fascia cardo'
  assertEq(detectExplicitProductType("Fasce cardio"), "heart_rate_monitor", "Italian plural 'Fasce cardio'");
  assertEq(detectExplicitProductType("Fascia cardo Garmin sotto i 50 euro"), "heart_rate_monitor", "Typo 'Fascia cardo'");
  assertEq(extractSpecificEntityTokens("Fascia cardo Garmin sotto i 50 euro", "Garmin"), [], "No stray 'cardo' entity");

  // 2. Bare 'maglia' maps to generic 'top' (does NOT reject long sleeves!)
  assertEq(detectExplicitProductType("Nike ACG Radical Airflow NXT maglia"), "top", "Bare 'maglia' -> top");
  assertEq(detectExplicitProductType("Maglietta running Nike"), "short_sleeve_top", "'Maglietta' -> short_sleeve_top");

  // 3. Production log stopword leaks
  assertEq(extractSpecificEntityTokens("Under armour long sleeve uomo nella mia taglia", "Under Armour"), [], "strips 'nella', 'mia'");
  assertEq(extractSpecificEntityTokens("Cosa mi consigli di orologi per nuotare", null), [], "strips 'mi'");
  assertEq(extractSpecificEntityTokens("Ci sono modelli rosa?", null), [], "strips 'ci'");
  assertEq(extractSpecificEntityTokens("Mentre cappellini ?", null), [], "strips 'mentre', 'cappellini'");
  assertEq(extractSpecificEntityTokens("Con sconti elevati", null), [], "strips 'elevati'");
  assertEq(extractSpecificEntityTokens("Quelle con prezzo più basso", null), [], "strips 'quelle'");
  assertEq(extractSpecificEntityTokens("Mentre scarpe da padel? Ci sono modelli specifici?", null), [], "strips 'mentre', 'ci', 'specifici'");
  assertEq(extractSpecificEntityTokens("Shorts under armour uomo possibilmente sotto i 25 euro", "Under Armour"), [], "strips 'possibilmente'");
  assertEq(extractSpecificEntityTokens("Mostrane altri", null), [], "strips 'mostrane'");
  assertEq(extractSpecificEntityTokens("Mente nike?", "Nike"), [], "typo 'Mente nike?' normalizes to 'mentre nike?' -> []");
  assertEq(extractSpecificEntityTokens("Saucony endorphin per tempo run", "Saucony"), ["endorphin"], "'tempo run' stripped while keeping 'endorphin'");
  assertEq(extractSpecificEntityTokens("Nike tempo shorts", "Nike"), ["tempo"], "standalone model name 'Nike Tempo' still kept!");
  assertEq(extractSpecificEntityTokens("Giacca anti vento", null), [], "'anti vento' -> antivento -> []");
  assertEq(extractSpecificEntityTokens("K way running", null), [], "'K way' -> k-way -> []");
  assertEq(extractSpecificEntityTokens("Scalda collo trail", null), [], "'Scalda collo' -> scaldacollo -> []");
  assertEq(extractSpecificEntityTokens("Scarpe hyrox sui 90 euro", null), [], "strips 'sui 90 euro'");

  // 4. Natural-language sort & approximate budget parsing
  assertEq(parseLocalConstraints("Marca Garmin con prezzo minore?").sort_by, "price_asc", "prezzo minore -> price_asc");
  assertEq(parseLocalConstraints("Quelle che costano meno").sort_by, "price_asc", "costano meno -> price_asc");
  assertEq(parseLocalConstraints("Qual è la più economica?").sort_by, "price_asc", "più economica -> price_asc");
  assertEq(isPureAdviceQuestion("Qual è la più economica?", true), false, "'Qual è la più economica?' is catalog sort, NOT pure Q&A");
  assertEq(parseLocalConstraints("Con sconti elevati").sort_by, "discount_desc", "sconti elevati -> discount_desc");
  assertEq(parseLocalConstraints("Con sconti elevati").on_sale, true, "sconti elevati -> on_sale");
  assertEq(parseLocalConstraints("Scarpe hyrox sui 90 euro").max_price, 105, "approximate budget 'sui 90 euro' -> 105 cap");

  // 5. Brand switch preserves prior product/activity subject!
  const pumaPrior = reconstructPriorContext({
    prevContext: null,
    contextQuery: "Long sleeve da corsa Puma",
    recentTurns: [{ query: "Long sleeve da corsa Puma" }],
    preferredSize: null,
  });
  const nikeSwitch = resolveFollowUpTransition({
    local: parseLocalConstraints("Mente nike?"),
    isFollowUp: true,
    prior: pumaPrior,
  });
  assertEq(nikeSwitch.brandSwitched, true, "Puma -> Nike is brandSwitched");
  assertEq(nikeSwitch.detProductType, "long_sleeve_top", "Stays long_sleeve_top");
  assertEq(nikeSwitch.effectiveSubjectQuery, "Long sleeve da corsa Nike", "Replaces old brand inside subjectQuery");

  // 6. Digit-only follow-up preserves model family ("Garmin Forerunner" -> "165")
  const frPrior = reconstructPriorContext({
    prevContext: null,
    contextQuery: "Garmin Forerunner",
    recentTurns: [{ query: "Garmin Forerunner" }],
    preferredSize: null,
  });
  const fr165 = resolveFollowUpTransition({
    local: parseLocalConstraints("165"),
    isFollowUp: true,
    prior: frPrior,
  });
  assertEq(fr165.currentEntities, ["forerunner", "165"], "Merges non-digit model family + digit version");
  assertEq(fr165.effectiveSubjectQuery, "Garmin forerunner 165", "Builds clean merged subject");

  // 7. Auto-heal poisoned legacy DB context_state!
  const healed = reconstructPriorContext({
    prevContext: {
      subject_query: "Marca Garmin con prezzo minore?",
      product_type: "gps_watch",
      brand: "Garmin",
      entity_tokens: ["marca", "minore"],
    },
    contextQuery: "Fascia cardio >> Marca Garmin con prezzo minore?",
    recentTurns: [{ query: "Fascia cardio" }, { query: "Marca Garmin con prezzo minore?" }],
    preferredSize: null,
  });
  assertEq(healed.productType, "heart_rate_monitor", "Replay auto-heals poisoned DB product_type");
  assertEq(healed.entityTokens, [], "Replay + sanitizeEntityTokens scrubs poisoned ['marca', 'minore']");
  assertEq(sanitizeEntityTokens(["marca", "minore", "brand", "hrm", "200"], "Garmin"), ["hrm", "200"], "sanitizeEntityTokens keeps real model tokens");
});

Deno.test("LLM Stage-1 hallucination guards block invented gender/price/size/color filters", () => {
  const hallucinatedPlan = {
    gender: "Uomo",
    max_price: 120,
    min_price: 50,
    size: "43",
    color: "Nero",
    brand: "Nike",
    product_type: "long_sleeve_top",
  };
  const guarded = guardLlmPlanFilters("Tutti i brand", hallucinatedPlan);
  assertEq(guarded.llmGender, null, "Hallucinated gender blocked when query has no gender cue");
  assertEq(guarded.llmMaxPrice, null, "Hallucinated max_price blocked when query has no digits");
  assertEq(guarded.llmMinPrice, null, "Hallucinated min_price blocked when query has no digits");
  assertEq(guarded.llmSize, null, "Hallucinated size blocked when query has no size cue");
  assertEq(guarded.llmColor, null, "Hallucinated color blocked when query has no color cue");

  // Legitimate indirect cues are still allowed through!
  const legit = guardLlmPlanFilters("Regalo per mia moglie sotto 120€ nero", hallucinatedPlan);
  assertEq(legit.llmGender, "Uomo", "Gender cue present allows LLM gender");
  assertEq(legit.llmMaxPrice, 120, "Digits present allow LLM max_price");
  assertEq(legit.llmColor?.key, "black", "Color cue present allows LLM color");
});

Deno.test("heart_rate_monitor compatibility accepts real Garmin/Polar/Coros HRMs and rejects straps, cables, speed sensors, smart bikes & watches", () => {
  const realHrm200 = {
    canonical_name: "Garmin Sensore Frequenza Cardiaca Hrm 200",
    brand: "Garmin",
    category: "sensor",
    gender: "Unisex",
    best_price: 63.99,
    offers: [{ title: "Garmin Sensore Frequenza Cardiaca HRM 200", url: "https://example.com/hrm-200" }],
  };
  const corosStrapCatHrm = {
    canonical_name: "Coros Sensore Cardiaco Bluetooth Hrm",
    brand: "Coros",
    category: "strap",
    gender: "Unisex",
    best_price: 89.0,
    offers: [{ title: "Coros Sensore Cardiaco Bluetooth HRM", url: "https://example.com/coros-hrm" }],
  };
  const ricambioStrap = {
    canonical_name: "Garmin Ricambio Hrm",
    brand: "Garmin",
    category: "strap",
    gender: "Unisex",
    best_price: 27.49,
    offers: [{ title: "Garmin Ricambio HRM fascia elastica", url: "https://example.com/ricambio-hrm" }],
  };
  const speedSensor = {
    canonical_name: "Garmin Bike Speed Sensor 2 And Cadense",
    brand: "Garmin",
    category: "sensor",
    gender: "Unisex",
    best_price: 69.95,
    offers: [{ title: "Garmin Bike Speed Sensor 2 and Cadense", url: "https://example.com/speed-sensor" }],
  };
  const smartBike = {
    canonical_name: "Zycle Smart Zbike 2 0 2026 Fascia Cardio Zycle Zcore",
    brand: "Zycle",
    category: "gps_watch",
    gender: "Unisex",
    best_price: 1396.0,
    offers: [{ title: "Zycle Smart Zbike 2.0 2026 + Fascia Cardio", url: "https://example.com/zbike" }],
  };
  const watch = {
    canonical_name: "Garmin Venu Sq2",
    brand: "Garmin",
    category: "gps_watch",
    gender: "Unisex",
    best_price: 179.99,
    offers: [{ title: "Garmin Venu Sq2 Smartwatch GPS", url: "https://example.com/venu-sq2" }],
  };

  assertEq(isProductCompatible(realHrm200, "heart_rate_monitor", "Fascia cardio Garmin"), true, "Garmin HRM 200 accepted");
  assertEq(isProductCompatible(corosStrapCatHrm, "heart_rate_monitor", "Fascia cardio Coros"), true, "Coros HRM accepted even in strap category");
  assertEq(isProductCompatible(ricambioStrap, "heart_rate_monitor", "Fascia cardio Garmin"), false, "Replacement strap rejected");
  assertEq(isProductCompatible(speedSensor, "heart_rate_monitor", "Fascia cardio Garmin"), false, "Cycling speed/cadence sensor rejected");
  assertEq(isProductCompatible(smartBike, "heart_rate_monitor", "Fascia cardio"), false, "Smart bike bundle rejected");
  assertEq(isProductCompatible(watch, "heart_rate_monitor", "Fascia cardio Garmin"), false, "Garmin Venu Sq2 watch rejected");
  assertEq(normalizeQueryTypos("Fascia cardo Garmin"), "fascia cardio Garmin", "Typo normalized cleanly");
  assertEq(normalizeQueryTypos("Asics ninbus 27"), "Asics nimbus 27", "Typo ninbus -> nimbus");
  assertEq(normalizeQueryTypos("Nike pegsus 41"), "Nike pegasus 41", "Typo pegsus -> pegasus");
  assertEq(normalizeQueryTypos("Garmin foreruner 165"), "garmin forerunner 165", "Typo foreruner -> forerunner");
  assertEq(normalizeQueryTypos("Garmin Fēnix 8"), "Garmin fenix 8", "Diacritic Fēnix -> fenix");
});

Deno.test("Regression: 'Maglia manica lunga uomo' -> 'Brand On' preserves long_sleeve_top and resolves brand='On' with 0 stray entities", () => {
  const prior = reconstructPriorContext({
    prevContext: {
      subject_query: "Maglia manica lunga uomo",
      product_type: "long_sleeve_top",
      brand: null,
      entity_tokens: [],
    },
    contextQuery: "Maglia manica lunga uomo",
    recentTurns: [{ query: "Maglia manica lunga uomo" }],
    preferredSize: null,
  });
  const local = parseLocalConstraints("Brand On");
  const tr = resolveFollowUpTransition({ local, isFollowUp: true, prior });

  assertEq(tr.categorySwitched, false, "'Brand On' must NOT switch away from long_sleeve_top");
  assertEq(tr.detProductType, "long_sleeve_top", "Stays long_sleeve_top");
  assertEq(tr.currentBrand, "On", "Resolves brand to On");
  assertEq(tr.currentEntities, [], "Zero stray entity tokens for 'Brand On'");
});

Deno.test("Regression: 'New balance 1906' -> 'Altri' broadens away from '1906' while keeping brand 'New Balance'", () => {
  const prior = reconstructPriorContext({
    prevContext: {
      subject_query: "New balance 1906",
      product_type: "shoes",
      brand: "New Balance",
      entity_tokens: ["1906"],
    },
    contextQuery: "New balance 1906",
    recentTurns: [{ query: "New balance 1906" }],
    preferredSize: null,
  });
  const local = parseLocalConstraints("Altri");
  const tr = resolveFollowUpTransition({ local, isFollowUp: true, prior });

  assertEq(tr.broadeningFollowUp, true, "'Altri' sets broadeningFollowUp = true");
  assertEq(tr.currentBrand, null, "'Altri' itself does not introduce a new brand");
  assertEq(tr.prevBrand, "New Balance", "Keeps prior brand New Balance");
  assertEq(tr.currentEntities, [], "Drops narrow '1906' entity token");
  assertEq(tr.prevEntities, [], "Does NOT re-inherit '1906'");
  assert(!/\b1906\b/.test(tr.effectiveSubjectQuery), `Subject must drop '1906', got: '${tr.effectiveSubjectQuery}'`);
});

Deno.test("User Bug Regression: 'Scarpe da corsa da gara per mezza maratona' -> 'Indosso taglia 42,5' preserves race shoes and skips Stage-1", () => {
  const q1 = "Scarpe da corsa da gara per mezza maratona";
  const pt1 = detectSingleProductType(q1);
  const uc1 = detectUseCase(q1, pt1);
  assertEq(pt1, "shoes", "Turn 1 resolves shoes");
  assertEq(uc1, "road_racing", "Turn 1 resolves road_racing use_case");

  const prior = reconstructPriorContext({
    prevContext: {
      subject_query: q1,
      product_type: pt1,
      use_case: uc1,
      brand: null,
      entity_tokens: [],
    },
    contextQuery: q1,
    recentTurns: [{ query: q1 }],
    preferredSize: null,
  });

  const q2 = "Indosso taglia 42,5";
  const local = parseLocalConstraints(q2);
  assertEq(local.size, "42.5", "Turn 2 parses size 42.5");
  assertEq(local.sizes, ["42.5"], "Turn 2 parses sizes array ['42.5']");
  assertEq(extractSpecificEntityTokens(q2, null), [], "'Indosso taglia 42,5' produces 0 stray entities");

  const tr = resolveFollowUpTransition({ local, isFollowUp: true, prior });
  assertEq(tr.effectiveSubjectQuery, q1, "Subject query preserved across follow-up");
  assertEq(tr.detProductType, "shoes", "Product type stays shoes");
  assertEq(tr.useCase, "road_racing", "Use case stays road_racing");
  assertEq(tr.currentEntities, [], "Transition currentEntities is []");
  assertEq(tr.categorySwitched, false, "No category switch");

  const fp = evaluateDeterministicFastPath({
    normalizedQuery: normalizeQueryTypos(q2),
    mode: null,
    isFollowUp: true,
    categorySwitched: tr.categorySwitched,
    pureQuestion: tr.pureQuestion,
    broadeningFollowUp: tr.broadeningFollowUp,
    currentBrand: tr.currentBrand,
    allQueryBrandsCount: 0,
    currentEntities: tr.currentEntities,
    currentExplicitPType: tr.currentExplicitPType,
    detProductType: tr.detProductType,
    hasExplicitFilterMutation: true,
    hasPriorSubject: true,
  });
  assertEq(fp.skipStage1, true, "Pure size follow-up 'Indosso taglia 42,5' skips Stage-1 via deterministic fast-path");
});

Deno.test("Wear-verb sizes without 'taglia', multi-size ranges, anti-contamination guardrail, and brand-switch follow-ups", () => {
  // 1. 'Porto il 43' & 'Calzo 42,5'
  const porto = parseLocalConstraints("Porto il 43");
  assertEq(porto.size, "43", "'Porto il 43' -> size 43");
  assertEq(extractSpecificEntityTokens("Porto il 43", null), [], "'Porto il 43' -> 0 entities");

  const calzo = parseLocalConstraints("Calzo 42,5");
  assertEq(calzo.size, "42.5", "'Calzo 42,5' -> size 42.5");
  assertEq(extractSpecificEntityTokens("Calzo 42,5", null), [], "'Calzo 42,5' -> 0 entities");

  // 2. Multi-size range: 'Puma x hyrox scarpe da uomo taglia 42,5/43'
  const qMulti = "Puma x hyrox scarpe da uomo taglia 42,5/43";
  const multi = parseLocalConstraints(qMulti);
  assertEq(multi.sizes, ["42.5", "43"], "Multi-size range includes both 42.5 and 43");
  assertEq(extractBrand(qMulti, null), "Puma", "Multi-size query detects Puma");
  assertEq(multi.gender, "Uomo", "Multi-size query detects Uomo");

  // 3. Anti-contamination guardrail on 'Calzerei taglia 44'
  const shoePrior = reconstructPriorContext({
    prevContext: {
      subject_query: "Scarpe da corsa per maratona",
      product_type: "shoes",
      use_case: "road_racing",
      brand: null,
      entity_tokens: [],
    },
    contextQuery: "Scarpe da corsa per maratona",
    recentTurns: [{ query: "Scarpe da corsa per maratona" }],
    preferredSize: null,
  });
  const tr44 = resolveFollowUpTransition({
    local: parseLocalConstraints("Calzerei taglia 44"),
    isFollowUp: true,
    prior: shoePrior,
  });
  assertEq(tr44.effectiveSubjectQuery, "Scarpe da corsa per maratona", "Anti-contamination keeps prior subject");
  assertEq(tr44.detProductType, "shoes", "Anti-contamination keeps shoes");
  assertEq(tr44.currentEntities, [], "Stray conjugated wear verb never wipes subject");

  // 4. 'Maglia manica lunga da corsa uomo' -> 'Il brand che voglio è on running'
  const topPrior = reconstructPriorContext({
    prevContext: {
      subject_query: "Maglia manica lunga da corsa uomo",
      product_type: "long_sleeve_top",
      brand: null,
      gender: "Uomo",
      entity_tokens: [],
    },
    contextQuery: "Maglia manica lunga da corsa uomo",
    recentTurns: [{ query: "Maglia manica lunga da corsa uomo" }],
    preferredSize: null,
  });
  const onFollowUp = resolveFollowUpTransition({
    local: parseLocalConstraints("Il brand che voglio è on running"),
    isFollowUp: true,
    prior: topPrior,
  });
  assertEq(onFollowUp.categorySwitched, false, "Brand switch stays long_sleeve_top");
  assertEq(onFollowUp.detProductType, "long_sleeve_top", "detProductType stays long_sleeve_top");
  assertEq(onFollowUp.currentBrand, "On", "Resolves 'on running' to On");
  assertEq(onFollowUp.currentEntities, [], "Zero stray conversational tokens");
  assertEq(
    BRAND_RACE_SHOE_FLAGSHIPS["mizuno"]?.some((m) => /wave rebellion/i.test(m)),
    true,
    "Mizuno racing flagships include Wave Rebellion",
  );

  // 5. Pure Q&A heel-striker follow-up keeps subject & produces 0 stray entities
  const qQa = "Quale tra queste è più comoda per chi appoggia di tallone?";
  assertEq(extractSpecificEntityTokens(qQa, null), [], "'appoggia' and 'tallone' produce 0 entity tokens");
  assertEq(isPureAdviceQuestion(qQa, true), true, "Heel-striker question is pure Q&A");
});

Deno.test("Regression: non-size units (30 litri, 47mm, 250g) and cross-brand running-watch alternatives", () => {
  // 1. Liters/mm/grams never parsed as size
  const packLocal = parseLocalConstraints("Zaino trekking 30 litri");
  assertEq(packLocal.size, null, "'30 litri' must NOT parse as size");
  assertEq(parseLocalConstraints("Garmin Fenix 8 47mm").size, null, "'47mm' must NOT parse as size");
  assertEq(parseLocalConstraints("Giacca ultraleggera 250g").size, null, "'250g' must NOT parse as size");

  const guarded = guardLlmPlanFilters("Zaino trekking 30 litri", { size: "30", keywords: ["zaino", "30l"] });
  assertEq(guarded.llmSize, null, "LLM guard strips hallucinated size='30' for '30 litri'");

  // 2. Q30: Garmin Forerunner 265 -> Alternative più economiche sotto 250 euro clears Garmin brand lock
  const garminPrior = reconstructPriorContext({
    prevContext: {
      subject_query: "Garmin Forerunner 265",
      product_type: "gps_watch",
      brand: "Garmin",
      entity_tokens: ["forerunner", "265"],
    },
    contextQuery: "Garmin Forerunner 265",
    recentTurns: [{ query: "Garmin Forerunner 265" }],
    preferredSize: null,
  });
  const altLocal = parseLocalConstraints("Alternative più economiche sotto 250 euro");
  const altRes = resolveFollowUpTransition({
    local: altLocal,
    isFollowUp: true,
    prior: garminPrior,
  });
  assertEq(altRes.currentBrand, null, "Cross-brand alternative clears sticky Garmin brand");
  assertEq(altRes.prevBrand, null, "Cross-brand alternative clears prevBrand lock too");
  assertEq(altRes.detProductType, "gps_watch", "Keeps gps_watch category");
  assertEq(altLocal.max_price, 250, "Keeps budget constraint 250");
  assertEq(altRes.useCase, "running_watch", "Preserves running_watch useCase on cross-brand alternative");
  assert(
    altRes.currentEntities.length === 0,
    `Cross-brand alternative drops 'forerunner 265' lock, got: ${JSON.stringify(altRes.currentEntities)}`,
  );
});

Deno.test("3-way auto router: classic vs agent_chat vs agent_shopping and recommended_models handoff", () => {
  const emptyPrior = emptyReplayedContext();
  const routeFirst = (q: string, mode: string | null = null) => {
    const local = parseLocalConstraints(q);
    const transition = resolveFollowUpTransition({ local, isFollowUp: false, prior: emptyPrior });
    return classifyAutoSearchRoute({
      normalizedQ: transition.normalizedQ,
      mode,
      isFollowUp: false,
      hasUserImage: false,
      local,
      transition,
      prior: emptyPrior,
    });
  };

  assertEq(routeFirst("Nike Zoom Fly 6"), "classic", "Direct model routes to classic grid");
  assertEq(routeFirst("Garmin Forerunner 265"), "classic", "Direct smartwatch routes to classic grid");
  assertEq(routeFirst("scarpe trail Salomon 43"), "classic", "Filtered brand+category routes to classic grid");
  assertEq(routeFirst("calzini running"), "classic", "Simple category routes to classic grid");

  assertEq(
    routeFirst("Come calzano le Nike Zoom Fly 6 rispetto alle Pegasus 41?"),
    "agent_chat",
    "Sizing comparison question routes to agent_chat",
  );
  assertEq(
    routeFirst("Peso 82 kg e preparo la prima mezza maratona, che scarpe mi consigli?"),
    "agent_chat",
    "Open consultation advice routes to agent_chat",
  );
  assertEq(
    routeFirst("135€ è un buon prezzo per le Zoom Fly 6?"),
    "agent_chat",
    "Price fairness question routes to agent_chat",
  );

  assertEq(
    routeFirst("Trovami le migliori scarpe da gara sotto 180 euro"),
    "agent_shopping",
    "Explicit shopping recommendation + price routes to agent_shopping",
  );
  assertEq(
    routeFirst("Confronta Zoom Fly 6 vs Boston 13"),
    "agent_shopping",
    "Explicit comparison command routes to agent_shopping",
  );

  assertEq(isPriceFairnessQuestion("135€ è un buon prezzo per le Zoom Fly 6?"), true, "Price fairness detected");
  assertEq(isPriceFairnessQuestion("Scarpe running prezzo più basso"), false, "Sort query is NOT price fairness");
  assertEq(isStandaloneConversationalAdviceQuery("Nike Zoom Fly 6", parseLocalConstraints("Nike Zoom Fly 6")), false, "Model query not standalone advice");
  assertEq(needsOnlineWebSearch("Come calzano le Nike Zoom Fly 6?", false, false), true, "Fit question needs web search");
  assertEq(needsOnlineWebSearch("Che scarpe mi consigli?", false, true), false, "Clarification-only skips web search");

  const recs = ["Asics Superblast 2", "Saucony Triumph 22", "Brooks Glycerin 21"];
  assertEq(
    resolveProceedToCatalogModels("Sì, cerca questi modelli su FitMatch", recs),
    { shouldSearchRecommended: true, selectedModels: recs },
    "Proceed confirmation selects all recommended models",
  );
  assertEq(
    resolveProceedToCatalogModels("Mostrami il secondo", recs),
    { shouldSearchRecommended: true, selectedModels: ["Saucony Triumph 22"] },
    "Ordinal selection picks only the second recommended model",
  );
  assertEq(
    resolveProceedToCatalogModels("Cerca invece Nike", recs),
    { shouldSearchRecommended: false, selectedModels: [] },
    "Explicit unrelated brand pivot cancels recommended_models reuse",
  );

  const advicePrior = reconstructPriorContext({
    prevContext: {
      subject_query: "scarpe prima mezza maratona 82 kg",
      product_type: "shoes",
      recommended_models: recs,
      last_response_kind: "agent_chat",
    },
    contextQuery: "Peso 82 kg e preparo la prima mezza maratona, che scarpe mi consigli?",
    recentTurns: [],
    preferredSize: null,
  });
  assertEq(advicePrior.recommendedModels, recs, "Hydrates recommended_models from prevContext even when client-side only");
  const followLocal = parseLocalConstraints("Sì, cerca questi modelli su FitMatch");
  const followTrans = resolveFollowUpTransition({ local: followLocal, isFollowUp: true, prior: advicePrior });
  assertEq(
    classifyAutoSearchRoute({
      normalizedQ: followTrans.normalizedQ,
      mode: null,
      isFollowUp: true,
      hasUserImage: false,
      local: followLocal,
      transition: followTrans,
      prior: advicePrior,
    }),
    "agent_shopping",
    "Proceeding from agent_chat switches route cleanly to agent_shopping",
  );

  // Eval Round-1 Regressions:
  // A. "Meglio X o Y per triathlon?" and rotation builder route to agent_chat
  assertEq(
    routeFirst("Meglio Garmin Forerunner 265 o Coros Pace 3 per triathlon?"),
    "agent_chat",
    "'Meglio X o Y per triathlon?' routes to agent_chat (not agent_shopping)",
  );
  assertEq(
    routeFirst("Costruiscimi una rotazione a 2 scarpe: una per i lenti e una per le gare sui 10 km"),
    "agent_chat",
    "2-shoe rotation planner routes to agent_chat",
  );

  // B. "scarpe trail Salomon 43" parses bare size 43 & routes to classic
  const salomon43 = parseLocalConstraints("scarpe trail Salomon 43");
  assertEq(salomon43.size, "43", "'scarpe trail Salomon 43' parses bare shoe size 43");
  assertEq(routeFirst("scarpe trail Salomon 43"), "classic", "'scarpe trail Salomon 43' routes to classic");
  assertEq(parseLocalConstraints("Nike Pegasus 41").size, null, "'Nike Pegasus 41' keeps model number 41");

  // C. "Alternative simili di altri brand" excludes prior brand Nike
  const nikePrior = reconstructPriorContext({
    prevContext: {
      subject_query: "Nike Pegasus 41",
      product_type: "shoes",
      brand: "Nike",
      gender: "Donna",
      entity_tokens: ["pegasus", "41"],
    },
    contextQuery: "Nike Pegasus 41 >> Solo da donna sotto 110 euro >> Rimuovi limite di prezzo",
    recentTurns: [
      { query: "Nike Pegasus 41" },
      { query: "Solo da donna sotto 110 euro" },
      { query: "Rimuovi limite di prezzo" },
    ],
    preferredSize: null,
  });
  const otherBrandLocal = parseLocalConstraints("Alternative simili di altri brand");
  const otherBrandTrans = resolveFollowUpTransition({ local: otherBrandLocal, isFollowUp: true, prior: nikePrior });
  assertEq(otherBrandTrans.prevBrand, null, "Explicit other-brand alternative drops Nike brand lock");
  assertEq(otherBrandTrans.implicitExcludedBrands, ["Nike"], "Explicit other-brand alternative excludes Nike");
  assertEq(otherBrandTrans.detProductType, "shoes", "Maintains shoes productType");
});

Deno.test("Systemic overhaul: price/size/typo/elision/color safety in parseLocalConstraints", () => {
  // Garmin budget euro MUST NOT be rewritten to Forerunner model number
  assertEq(normalizeQueryTypos("Garmin 70 euro"), "Garmin 70 euro", "Garmin 70 euro stays budget, not Forerunner 70");
  assertEq(normalizeQueryTypos("Garmin 55€"), "Garmin 55€", "Garmin 55€ stays budget, not Forerunner 55");

  // Model numbers must NOT leak into min_price / max_price
  const g245 = parseLocalConstraints("Garmin 245");
  assertEq(g245.min_price, null, "Garmin 245 min_price null");
  assertEq(g245.max_price, null, "Garmin 245 max_price null");
  const g840 = parseLocalConstraints("Garmin 840");
  assertEq(g840.min_price, null, "Garmin 840 min_price null");
  const am90 = parseLocalConstraints("Nike Air Max 90");
  assertEq(am90.max_price, null, "Air Max 90 max_price null");
  assertEq(am90.min_price, null, "Air Max 90 min_price null");
  const am270 = parseLocalConstraints("Nike Air Max 270");
  assertEq(am270.max_price, null, "Air Max 270 max_price null");

  // Size range MUST NOT become price range
  const sizeRange = parseLocalConstraints("Scarpe da 42 a 43");
  assertEq(sizeRange.min_price, null, "'da 42 a 43' is not min_price");
  assertEq(sizeRange.max_price, null, "'da 42 a 43' is not max_price");

  // Italian elision "l'orologio" MUST NOT parse as size L
  const elision = parseLocalConstraints("Porto l'orologio Garmin per correre");
  assertEq(elision.size, null, "'porto l'orologio' must NOT parse size L");

  // US/UK shoe size conversion & multi-size letter lists
  const us9 = parseLocalConstraints("Scarpe Nike US 9");
  assertEq(us9.size, "42.5", "US 9 converts to EU 42.5");
  const mOrL = parseLocalConstraints("Maglia running taglia M o L");
  assert(mOrL.size === "M" || (Array.isArray(mOrL.size) ? mOrL.size.includes("M") : false), "parses M o L");

  // Model number after Air Jordan MUST NOT parse as bare shoe size
  const aj39 = parseLocalConstraints("Scarpe Air Jordan 39");
  assertEq(aj39.size, null, "Air Jordan 39 is a model number, not size 39");

  // Discount phrases & gender
  assertEq(parseLocalConstraints("Scarpe con almeno 30% di sconto").min_discount, 30, "30% di sconto");
  assertEq(parseLocalConstraints("Scarpe 30% off").min_discount, 30, "30% off");
  assertEq(parseLocalConstraints("Scarpe uomo o donna").gender, "Unisex", "uomo o donna -> Unisex");

  // Color detection strips brand names & negated colors
  assertEq(detectColorConstraint("Giacca Black Diamond"), null, "Black Diamond is NOT color black");
  assertEq(detectColorConstraint("Scarpe running nere")?.key, "black", "nere -> black");
  assertEq(detectColorConstraint("Scarpe non nere")?.key ?? null, null, "non nere does NOT filter black");
});

Deno.test("Systemic overhaul: reconstructPriorContext reset non-resurrection & guardLlmPlanFilters safety", () => {
  // Resets in recent turns MUST NOT resurrect stale DB prevContext fields
  const resetPrior = reconstructPriorContext({
    prevContext: {
      subject_query: "Scarpe running Nike",
      product_type: "shoes",
      brand: "Nike",
      gender: "Uomo",
      color: "black",
      store: "cisalfa",
      max_price: 120,
      size: "43",
      on_sale: true,
      free_shipping: true,
      sort_by: "price_asc",
      excluded_brands: ["Adidas"],
    },
    contextQuery: "Scarpe running Nike >> Rimuovi tutti i filtri",
    recentTurns: [
      { query: "Scarpe running Nike" },
      { query: "Rimuovi tutti i filtri" },
    ],
    preferredSize: "42.5",
  });
  assertEq(resetPrior.maxPrice, null, "reset removes maxPrice");
  assertEq(resetPrior.size, null, "reset removes size");
  assertEq(resetPrior.gender, null, "reset removes gender");
  assertEq(resetPrior.color, null, "reset removes color");
  assertEq(resetPrior.store, null, "reset removes store");
  assertEq(resetPrior.onSale, false, "reset removes onSale");
  assertEq(resetPrior.freeShipping, false, "reset removes freeShipping");
  assertEq(resetPrior.sortBy, null, "reset removes sortBy");
  assertEq(resetPrior.excludedBrands, [], "reset removes excludedBrands");

  // "Mostrami la mia taglia" preserves preferred_size and subject
  const mySizePrior = reconstructPriorContext({
    prevContext: {
      subject_query: "Nike long sleeve ACG",
      product_type: "long_sleeve_top",
      brand: "Nike",
      entity_tokens: ["acg"],
    },
    contextQuery: "Nike long sleeve ACG",
    recentTurns: [{ query: "Nike long sleeve ACG" }],
    preferredSize: "M",
  });
  const mySizeLocal = parseLocalConstraints("Mostrami la mia taglia");
  const mySizeTrans = resolveFollowUpTransition({ local: mySizeLocal, isFollowUp: true, prior: mySizePrior });
  assertEq(mySizeTrans.effectiveSubjectQuery, "Nike long sleeve ACG", "subject preserved on my-size follow-up");
  assertEq(mySizeLocal.asksMySize, true, "asksMySize detected");

  // guardLlmPlanFilters blocks hallucinated price, size without unit, and unmentioned brand
  const gPegasus = guardLlmPlanFilters(
    "Nike Pegasus 41",
    { max_price: 41, min_price: null, size: "41", gender: null, brand: "Adidas" },
  );
  assertEq(gPegasus.llmMaxPrice, null, "blocks hallucinated max_price 41 on Pegasus 41");
  assertEq(gPegasus.llmSize, null, "blocks hallucinated size 41 on Pegasus 41");
  assertEq(gPegasus.llmBrandCandidate, null, "blocks unmentioned brand Adidas on Nike Pegasus 41");

  const gWeight = guardLlmPlanFilters(
    "Scarpe taglia 43 per 80 kg",
    { max_price: null, min_price: null, size: "80", gender: null, brand: null },
  );
  assertEq(gWeight.llmSize, null, "never accepts 80 kg as shoe size");
  assertEq(parseLocalConstraints("Scarpe taglia 43 per 80 kg").size, "43", "local parser keeps valid shoe size 43");

  // resolveProceedToCatalogModels word-boundary & advice guard
  const recs = ["Nike Pegasus 41"];
  assertEq(
    resolveProceedToCatalogModels("ok ma va bene anche per mezza maratona?", recs).shouldSearchRecommended,
    false,
    "advice follow-up question does NOT auto-trigger catalog search",
  );
  assertEq(
    resolveProceedToCatalogModels("sì cercami questi modelli", recs),
    { shouldSearchRecommended: true, selectedModels: ["Nike Pegasus 41"] },
    "explicit proceed triggers catalog search",
  );
});

Deno.test("E2E benchmark regressions: bare explicit-currency budget ('Garmin 70 euro') without false triggers", () => {
  const g70 = parseLocalConstraints("Garmin 70 euro");
  assertEq(g70.max_price, 70, "'Garmin 70 euro' parses bare max_price=70");
  assertEq(g70.min_price, null, "'Garmin 70 euro' keeps min_price=null");

  const over70 = parseLocalConstraints("Scarpe sopra 70 euro");
  assertEq(over70.max_price, null, "'Scarpe sopra 70 euro' keeps max_price=null");
  assertEq(over70.min_price, 70, "'Scarpe sopra 70 euro' parses min_price=70");

  const disc30 = parseLocalConstraints("Scarpe 30 euro di sconto");
  assertEq(disc30.max_price, null, "'Scarpe 30 euro di sconto' must NOT set max_price=30");
});

Deno.test("Search perfection overhaul: reference-model alternative, non-price units, terra rossa & proceed gating", () => {
  // 1. Reference model alternative detection
  const alt = detectReferenceModelAlternative("scarpe tipo hoka bondi ma meno care");
  assertEq(alt.isAlternative, true, "detects reference-model alternative");
  assertEq(alt.referenceBrand, "Hoka", "captures reference brand Hoka");
  assertEq(alt.wantsCheaper, true, "detects cheaper intent");
  assertEq(detectReferenceModelAlternative("come calza hoka bondi").isAlternative, false, "ignores 'come calza'");

  // 2. Non-price units (litri, km, gradi) never become price filters
  assertEq(parseLocalConstraints("zaino trail 12 litri").max_price, null, "12 litri is not max_price");
  assertEq(parseLocalConstraints("orologio batteria 40 km").max_price, null, "40 km is not max_price");
  assertEq(parseLocalConstraints("giacca termica -5 gradi").max_price, null, "-5 gradi is not max_price");

  // 3. Court surface 'terra rossa' must NOT trigger red color filter
  assertEq(detectColorConstraint("scarpe tennis terra rossa"), null, "'terra rossa' stripped before color detection");
  assertEq(detectColorConstraint("scarpe running rosse")?.key, "red", "real red color still detected");

  // 4. Standalone advice query with explicit gender filter is NOT treated as pure chat advice
  assertEq(
    isStandaloneConversationalAdviceQuery("scarpe running uomo sotto 150 euro vale la pena?", parseLocalConstraints("scarpe running uomo sotto 150 euro vale la pena?")),
    false,
    "explicit gender+budget filter query stays searchable",
  );

  // 5. Turn-1 alternative query routes to agent_shopping (not classic)
  const altLocal = parseLocalConstraints("scarpe tipo hoka bondi ma meno care");
  const altTrans = resolveFollowUpTransition({ local: altLocal, isFollowUp: false, prior: emptyReplayedContext() });
  assertEq(
    classifyAutoSearchRoute({
      normalizedQ: altTrans.normalizedQ,
      mode: null,
      isFollowUp: false,
      hasUserImage: false,
      local: altLocal,
      transition: altTrans,
      prior: emptyReplayedContext(),
    }),
    "agent_shopping",
    "Alternative-to-model query routes to agent_shopping",
  );
});
