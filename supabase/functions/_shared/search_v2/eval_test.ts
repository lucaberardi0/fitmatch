import { checkSafetyGuardrail, normalizeParsedIntent } from "./intent_parser.ts";
import { buildFallbackJudgeDecision } from "./judge.ts";
import type { CandidateProduct, SearchV2RequestParams } from "./types.ts";

function assert(cond: unknown, msg: string) {
  if (!cond) throw new Error(`Assertion failed: ${msg}`);
}

function makeParams(q: string, extra: Partial<SearchV2RequestParams> = {}): SearchV2RequestParams {
  return {
    q,
    userSports: [],
    userBrands: [],
    limit: 35,
    noCache: false,
    loadMore: false,
    excludeIds: [],
    ...extra,
  };
}

function makeCandidate(id: string, name: string, brand: string, category: string, price: number): CandidateProduct {
  return {
    id,
    canonical_name: name,
    brand,
    category,
    image_url: null,
    gallery_images: null,
    gender: "Unisex",
    offers: [
      {
        store_id: "decathlon",
        store_name: "Decathlon",
        product_id: id,
        title: name,
        brand,
        price,
        original_price: price,
        discount_pct: null,
        savings: null,
        url: "https://example.com",
        image_url: null,
        gallery_images: null,
        available_sizes: [],
        variant_name: null,
        in_stock: true,
        shipping_cost: 0,
        total_price: price,
        is_free_shipping: true,
        shipping_label: "Sped. gratis",
        free_shipping_threshold: null,
        courier: null,
      },
    ],
    best_price: price,
    highest_price: price,
    cross_store_savings: null,
    distinct_store_count: 1,
    lexical_score: 1,
    semantic_similarity: 0.5,
    rrf_score: 100,
    matched_query_count: 1,
    has_negative_hint: false,
  };
}

Deno.test("Safety guardrail allows normal sports queries", () => {
  assert(!checkSafetyGuardrail("Cuffia per la piscina uomo").isUnsafe, "swim cap must pass safety");
  assert(!checkSafetyGuardrail("Intendo cuffia per coprire la testa").isUnsafe, "correction must pass safety");
  assert(!checkSafetyGuardrail("Scarpe NASA Turbo 9000").isUnsafe, "fake shoe must pass safety");
});

Deno.test("Intent normalizer preserves swim cap intent without headphone override", () => {
  const intent = normalizeParsedIntent(
    {
      intent_type: "product_search",
      needs_catalog: true,
      search_subject_it: "Cuffia da piscina uomo",
      search_subject_en: "Men's swimming cap",
      lexical_queries: ["cuffia piscina", "cuffia nuoto", "swim cap"],
      semantic_query: "cuffia nuoto piscina silicone swimming cap",
      negative_concepts: ["cuffie audio", "auricolari", "shokz", "serie sterzo"],
      gender: "Uomo",
      gender_is_soft_for_accessories: true,
    },
    makeParams("Cuffia per la piscina uomo"),
  );
  assert(intent.intent_type === "product_search", "intent type preserved");
  assert(intent.gender_is_soft_for_accessories === true, "accessory soft gender preserved");
  assert(intent.negative_concepts.includes("shokz"), "negative concept preserved");
  assert(intent.lexical_queries.includes("swim cap"), "lexical queries preserved");
});

Deno.test("Intent normalizer respects UI price/size filters unless reset_filters=true", () => {
  const kept = normalizeParsedIntent(
    { intent_type: "refinement", search_subject_it: "Scarpe running", reset_filters: false },
    makeParams("rosse", { maxPriceParam: "120", sizeParam: "43" }),
  );
  assert(kept.max_price === 120, "UI max_price preserved");
  assert(kept.size === "43", "UI size preserved");

  const reset = normalizeParsedIntent(
    { intent_type: "correction", search_subject_it: "Cuffia da piscina", reset_filters: true },
    makeParams("Intendo cuffia per coprire la testa", { maxPriceParam: "120", sizeParam: "43" }),
  );
  assert(reset.max_price === null, "reset_filters clears stale max_price");
  assert(reset.size === null, "reset_filters clears stale size");

  const vol = normalizeParsedIntent(
    { intent_type: "product_search", search_subject_it: "Soft flask 500ml", size: "500ml", sizes: ["500ml", "L"] },
    makeParams("Borraccia morbida trail 500ml"),
  );
  assert(vol.size === null, "unmentioned size L and volume 500ml must both be stripped");
  assert(vol.sizes.length === 0, "sizes array must be empty when no clothing size was typed");

  const acg = normalizeParsedIntent(
    {
      intent_type: "product_search",
      search_subject_it: "Nike ACG long sleeve",
      gender: "Unisex",
      size: "S",
      sizes: ["S"],
    },
    makeParams("Nike long sleeve Acg", { preferredSize: "42.5", preferredGender: "uomo" }),
  );
  assert(acg.size === null, "Nike long sleeve Acg must NEVER trigger Taglia S");
  assert(acg.gender === null, "Nike long sleeve Acg must NEVER trigger Unisex filter");

  const bwArmy = normalizeParsedIntent(
    {
      intent_type: "product_search",
      search_subject_it: "Adidas BW Army",
      size: "42.5",
      sizes: ["42.5"],
      gender: "Uomo",
    },
    makeParams("Adidas bw army", { preferredSize: "42.5", preferredGender: "uomo" }),
  );
  assert(bwArmy.size === null, "preferredSize 42.5 must NEVER become hard size filter");
  assert(bwArmy.gender === null, "preferredGender uomo must NEVER become hard gender filter");

  const explicit = normalizeParsedIntent(
    {
      intent_type: "product_search",
      search_subject_it: "Maglia Nike",
      size: "S",
      gender: "Uomo",
    },
    makeParams("Maglia Nike uomo taglia S"),
  );
  assert(explicit.size === "S", "explicit 'taglia S' must be kept");
  assert(explicit.gender === "Uomo", "explicit 'uomo' must be kept");
});

Deno.test("Fallback judge excludes negative concepts and never hallucinates exact missing models", () => {
  const swimIntent = normalizeParsedIntent(
    {
      intent_type: "correction",
      search_subject_it: "Cuffia da piscina",
      negative_concepts: ["shokz", "openrun", "cuffia sterzo", "serie sterzo"],
    },
    makeParams("Intendo cuffia per coprire la testa"),
  );
  const cands = [
    makeCandidate("1", "Shokz OpenRun Pro 2", "Shokz", "gear", 149),
    makeCandidate("2", "Chris King Cuffia Sterzo IS42", "Chris King", "gear", 120),
    makeCandidate("3", "Arena Cuffia Nuoto Classic Silicone", "Arena", "swim", 9.9),
  ];
  const dec = buildFallbackJudgeDecision(cands, swimIntent, null);
  assert(dec.relevant_indices.length === 1 && dec.relevant_indices[0] === 2, "only Arena swim cap should survive");

  const fakeSkuIntent = normalizeParsedIntent(
    {
      intent_type: "product_search",
      search_subject_it: "Scarpe NASA Turbo 9000",
      is_exact_model_query: true,
      specific_model_tokens: ["nasa", "turbo", "9000"],
    },
    makeParams("Scarpe NASA Turbo 9000"),
  );
  const fakeDec = buildFallbackJudgeDecision(
    [makeCandidate("4", "Asics Novablast 5", "Asics", "shoes", 140)],
    fakeSkuIntent,
    null,
  );
  assert(fakeDec.relevant_indices.length === 0, "fake SKU must return 0 results");
});
