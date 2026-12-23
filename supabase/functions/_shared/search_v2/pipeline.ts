import {
  callOpenRouterWebJSON,
  createServiceClient,
  loadChatHistoryContext,
  saveChatTurn,
  type MatchedProductOut,
} from "../catalog.ts";
import { parseIntentV2, type HistoryTurnSummary } from "./intent_parser.ts";
import { judgeAndMerchandiseV2 } from "./judge.ts";
import { retrieveCandidatesV2 } from "./retriever.ts";
import type {
  CandidateProduct,
  SearchV2Hooks,
  SearchV2Intent,
  SearchV2RequestParams,
  SearchV2Response,
} from "./types.ts";

const CACHE_PREFIX = "v31_search_v2:";
const CACHE_TTL_RESULTS_MS = 30 * 60 * 1000;
const CACHE_TTL_EMPTY_MS = 5 * 60 * 1000;

async function buildCacheKey(params: SearchV2RequestParams): Promise<string> {
  const normQ = params.q.toLowerCase().replace(/\s+/g, " ").trim().replace(/[^a-z0-9]+/g, "_").slice(0, 48);
  const parts = {
    q: params.q.toLowerCase().replace(/\s+/g, " ").trim(),
    mode: params.mode ?? "",
    max_price: params.maxPriceParam ?? "",
    size: params.sizeParam ?? "",
    category: params.categoryParam ?? "",
    store: params.storeParam ?? "",
    pref_gender: params.preferredGender ?? "",
    pref_size: params.preferredSize ?? "",
  };
  const digestBuf = await crypto.subtle.digest("SHA-256", new TextEncoder().encode(JSON.stringify(parts)));
  const hashHex = Array.from(new Uint8Array(digestBuf))
    .slice(0, 12)
    .map((b) => b.toString(16).padStart(2, "0"))
    .join("");
  return `${CACHE_PREFIX}${normQ}:${hashHex}`;
}

function buildChips(intent: SearchV2Intent): Array<{ id: string; label: string; param_key: string; value: string }> {
  const chips: Array<{ id: string; label: string; param_key: string; value: string }> = [];
  if (intent.brand) chips.push({ id: "brand", label: intent.brand, param_key: "brand", value: intent.brand });
  if (intent.gender) chips.push({ id: "gender", label: intent.gender, param_key: "gender", value: intent.gender });
  if (intent.max_price != null) chips.push({ id: "max_price", label: `≤ €${Math.round(intent.max_price)}`, param_key: "max_price", value: String(intent.max_price) });
  if (intent.size) chips.push({ id: "size", label: `Taglia ${intent.size}`, param_key: "size", value: intent.size });
  if (intent.color) chips.push({ id: "color", label: intent.color, param_key: "color", value: intent.color });
  if (intent.store) chips.push({ id: "store", label: intent.store, param_key: "store", value: intent.store });
  if (intent.free_shipping) chips.push({ id: "free_shipping", label: "Sped. gratis", param_key: "free_shipping", value: "true" });
  if (intent.on_sale) chips.push({ id: "on_sale", label: "In sconto", param_key: "on_sale", value: "true" });
  return chips;
}

function stripCandidateFields(c: CandidateProduct): MatchedProductOut {
  return {
    id: c.id,
    canonical_name: c.canonical_name,
    brand: c.brand,
    image_url: c.image_url,
    gallery_images: c.gallery_images,
    gender: c.gender,
    offers: c.offers,
    best_price: c.best_price,
    highest_price: c.highest_price,
    cross_store_savings: c.cross_store_savings,
    distinct_store_count: c.distinct_store_count,
    best_offer_size_count: c.best_offer_size_count,
    broad_stock_best_price: c.broad_stock_best_price,
  };
}

export async function runSearchV2(
  params: SearchV2RequestParams,
  hooks: SearchV2Hooks = {},
): Promise<SearchV2Response> {
  const { emitStep, emitPartial } = hooks;
  const startedAt = Date.now();
  const elapsed = () => Date.now() - startedAt;

  const supabase = createServiceClient();
  if (!supabase) {
    throw new Error("Configurazione Supabase mancante.");
  }

  const mayCheckCache = !params.contextQuery?.trim() &&
    !params.clientContextState &&
    !params.userImageUrl?.trim() &&
    !params.loadMore &&
    params.excludeIds.length === 0 &&
    !params.noCache;

  let cacheKey: string | null = null;
  const historyPromise = loadChatHistoryContext(supabase, params.sessionId);

  if (mayCheckCache) {
    try {
      cacheKey = await buildCacheKey(params);
      const { data: cacheRow } = await supabase
        .from("smart_search_cache")
        .select("payload,expires_at")
        .eq("cache_key", cacheKey)
        .maybeSingle();
      if (cacheRow?.payload && cacheRow.expires_at && Date.parse(cacheRow.expires_at) > Date.now()) {
        emitStep?.({ id: "cache", status: "done", title: "Risultati trovati", detail: "Dalla cache verificata", elapsed_ms: elapsed() });
        const cachedPayload = cacheRow.payload as SearchV2Response;
        return {
          ...cachedPayload,
          session_id: params.sessionId ?? null,
          turn_id: null,
          user_image_url: params.userImageUrl ?? null,
          cache_hit: true,
        };
      }
    } catch {
      // Non-blocking cache lookup
    }
  }

  const history = await historyPromise;
  const priorContext = params.clientContextState ?? history.contextState ?? null;
  const recentTurns: HistoryTurnSummary[] = history.recentTurns.map((t) => ({
    query: t.query,
    summary: t.summary,
    shown_products: t.shown_products,
    intent: t.intent,
  }));

  // 1. LLM Intent Parsing (contextual, zero regex overrides!)
  emitStep?.({ id: "intent", status: "running", title: "Comprendo la tua richiesta", detail: params.q, elapsed_ms: elapsed() });
  const intent = await parseIntentV2(params, recentTurns, priorContext);
  emitStep?.({
    id: "intent",
    status: "done",
    title: "Richiesta compresa",
    detail: intent.search_subject_it,
    elapsed_ms: elapsed(),
  });

  // Handle off-topic cleanly
  if (intent.intent_type === "off_topic") {
    const reason = intent.off_topic_reason ?? "Sono specializzato in prodotti sportivi, scarpe, abbigliamento e attrezzatura tecnica!";
    return {
      search_mode: "deep_dive",
      is_deep_dive: false,
      is_conversational_advice: true,
      conversational_header: "Solo articoli sportivi",
      conversational_summary: reason,
      searched_queries: [],
      curated_sections: [],
      comparative_cards: [],
      featured_cards: [],
      spotlight: null,
      follow_up_suggestions: ["Nike Pegasus 41", "Cuffia piscina silicone", "Garmin Forerunner 165"],
      web_sources: [],
      used_web_search: false,
      recommended_models: [],
      intent: {
        raw_query: params.q,
        search_mode: "deep_dive",
        is_deep_dive: false,
        target_keywords: [],
        brand: null,
        category: null,
        gender: null,
        max_price: null,
        min_price: null,
        size: null,
        features: [],
        explanation: reason,
        source: "supabase_edge_v4_judge",
        is_off_topic: true,
        is_unsafe: false,
        is_conversational_advice: true,
      },
      chips: [],
      total_found: 0,
      has_more: false,
      context_state: {},
      results: [],
      is_off_topic: true,
      is_unsafe: false,
      session_id: params.sessionId ?? null,
      turn_id: null,
      user_image_url: params.userImageUrl ?? null,
    };
  }

  // Handle pure Q&A without catalog lookup
  if (intent.intent_type === "advice_qa" && !intent.needs_catalog) {
    emitStep?.({ id: "advice", status: "running", title: "Preparo una risposta esperta", elapsed_ms: elapsed() });
    const primaryModel = (Deno.env.get("OPENROUTER_MODEL") ?? "").trim() || "openai/gpt-4.1-mini";
    const qaRes = await callOpenRouterWebJSON({
      systemPrompt:
        "Sei l'esperto tecnico di FitMatch. Rispondi in italiano chiaro, conciso e pratico. " +
        "Restituisci SOLO JSON: {\"header\":\"Titolo breve\",\"answer\":\"Risposta chiara\",\"recommended_models\":[\"...\"],\"follow_up_suggestions\":[\"...\"]}",
      userPrompt: params.q,
      models: ["openai/gpt-4.1-mini", "google/gemini-2.5-flash-lite", primaryModel],
      temperature: 0.25,
      maxTokens: 700,
      title: "FitMatch Search V2 Advice",
      timeoutMs: 10_000,
      enableWebSearch: false,
    });
    emitStep?.({ id: "advice", status: "done", title: "Risposta pronta", elapsed_ms: elapsed() });

    const header = String(qaRes?.json?.header ?? "Consiglio FitMatch").trim();
    const answer = String(qaRes?.json?.answer ?? "Posso aiutarti a confrontare prodotti e prezzi sportivi nei 35 negozi partner.").trim();
    const recModels = Array.isArray(qaRes?.json?.recommended_models)
      ? qaRes!.json!.recommended_models.map((x) => String(x ?? "").trim()).filter(Boolean).slice(0, 4)
      : [];
    const followUps = Array.isArray(qaRes?.json?.follow_up_suggestions)
      ? qaRes!.json!.follow_up_suggestions.map((x) => String(x ?? "").trim()).filter(Boolean).slice(0, 4)
      : recModels;

    return {
      search_mode: "deep_dive",
      is_deep_dive: true,
      is_conversational_advice: true,
      conversational_header: header,
      conversational_summary: answer,
      searched_queries: [],
      curated_sections: [],
      comparative_cards: [],
      featured_cards: [],
      spotlight: null,
      follow_up_suggestions: followUps,
      web_sources: qaRes?.sources ?? [],
      used_web_search: Boolean(qaRes?.usedWebSearch),
      recommended_models: recModels,
      intent: {
        raw_query: params.q,
        search_mode: "deep_dive",
        is_deep_dive: true,
        target_keywords: [],
        brand: intent.brand,
        category: null,
        gender: intent.gender,
        max_price: intent.max_price,
        min_price: intent.min_price,
        size: intent.size,
        features: [],
        explanation: answer,
        source: "supabase_edge_v4_judge",
        is_off_topic: false,
        is_unsafe: false,
        is_conversational_advice: true,
      },
      chips: [],
      total_found: 0,
      has_more: false,
      context_state: {
        subject_query: intent.search_subject_it,
        last_query: params.q,
        recommended_models: recModels,
        last_response_kind: "advice_qa",
      },
      results: [],
      is_off_topic: false,
      is_unsafe: false,
      session_id: params.sessionId ?? null,
      turn_id: null,
      user_image_url: params.userImageUrl ?? null,
    };
  }

  // 2. Broad Hybrid Retrieval (FTS + pgvector RRF, ZERO category blocklists!)
  emitStep?.({
    id: "retrieve",
    status: "running",
    title: "Cerco nei 35 negozi partner",
    detail: intent.lexical_queries.slice(0, 2).join(" • "),
    elapsed_ms: elapsed(),
  });
  const retrieval = await retrieveCandidatesV2(supabase, intent, params.excludeIds, params.preferredSize);
  emitStep?.({
    id: "retrieve",
    status: "done",
    title: "Catalogo analizzato",
    detail: `${retrieval.candidates.length} candidati trovati`,
    elapsed_ms: elapsed(),
  });

  // 3. LLM Candidate Judge / Reranker & Relevance Gate (Zero Hallucinations!)
  emitStep?.({
    id: "judge",
    status: "running",
    title: "Verifico pertinenza e confronto prezzi",
    elapsed_ms: elapsed(),
  });
  const decision = await judgeAndMerchandiseV2(
    intent,
    retrieval.candidates,
    params.q,
    retrieval.relaxationNote,
  );
  emitStep?.({
    id: "judge",
    status: "done",
    title: "Selezione verificata",
    detail: decision.relevant_indices.length > 0
      ? `${decision.relevant_indices.length} opzioni pertinenti`
      : "Nessuna corrispondenza esatta",
    elapsed_ms: elapsed(),
  });

  // 4. Assemble strictly verified output products
  const finalProducts: MatchedProductOut[] = decision.relevant_indices.map((i) =>
    stripCandidateFields(retrieval.candidates[i])
  );

  const productByCandIdx = new Map<number, MatchedProductOut>();
  decision.relevant_indices.forEach((candIdx, pos) => {
    productByCandIdx.set(candIdx, finalProducts[pos]);
  });

  const featuredCards = decision.relevant_indices.slice(0, 4).map((candIdx, pos) => {
    const p = finalProducts[pos];
    const storeCnt = p.distinct_store_count ?? p.offers.length;
    const disc = p.offers[0]?.discount_pct;
    const highlights: string[] = [];
    if (storeCnt >= 2) highlights.push(`${storeCnt} negozi`);
    if (disc && disc >= 5) highlights.push(`-${disc}%`);
    if (p.offers[0]?.is_free_shipping) highlights.push("Sped. gratis");
    return {
      product: p,
      badge_text: decision.badges_by_index[String(candIdx)] ?? (pos === 0 ? "Top scelta" : null),
      highlights,
    };
  });

  const curatedSections = decision.sections.length > 0
    ? decision.sections
        .map((sec, idx) => {
          const prods = sec.indices
            .map((candIdx) => productByCandIdx.get(candIdx))
            .filter((p): p is MatchedProductOut => Boolean(p));
          if (prods.length === 0) return null;
          return {
            id: `sec_${idx}`,
            title: sec.title,
            subtitle: sec.subtitle,
            products: prods,
          };
        })
        .filter((s): s is NonNullable<typeof s> => s !== null)
    : (finalProducts.length > 0
      ? [{
          id: "sec_relevant",
          title: "Le opzioni più pertinenti",
          subtitle: "Confrontate in tempo reale nei negozi partner",
          products: finalProducts,
        }]
      : []);

  const comparativeCards = intent.intent_type === "comparison"
    ? decision.comparative_notes
        .map((n) => {
          const p = productByCandIdx.get(n.index);
          if (!p) return null;
          return {
            product: p,
            model_name: n.model_name,
            ideal_for: n.ideal_for,
            strengths: n.strengths,
            section_title: "Confronto",
          };
        })
        .filter((x): x is NonNullable<typeof x> => x !== null)
    : [];

  const isDeepDive = params.mode !== "classic";
  const chips = buildChips(intent);

  const contextStateObj: Record<string, unknown> = {
    subject_query: intent.search_subject_it,
    last_query: params.q,
    last_keywords: intent.lexical_queries,
    entity_tokens: intent.specific_model_tokens,
    product_type: null,
    use_case: null,
    semantic_query: intent.semantic_query,
    last_sub_queries: intent.lexical_queries.slice(0, 3).map((q) => ({ label: q, terms: [q], role: "primary" })),
    brand: intent.brand,
    excluded_brands: intent.excluded_brands,
    sub_brand: null,
    category: null,
    gender: intent.gender,
    max_price: intent.max_price,
    min_price: intent.min_price,
    size: intent.size,
    sizes: intent.sizes,
    color: intent.color,
    store: intent.store,
    excluded_stores: intent.excluded_stores,
    excluded_features: intent.negative_concepts,
    sort_by: intent.sort_by,
    free_shipping: intent.free_shipping,
    on_sale: intent.on_sale,
    min_discount: intent.min_discount,
    features: [],
    recommended_models: finalProducts.slice(0, 4).map((p) => p.canonical_name),
    last_response_kind: isDeepDive ? "agent_shopping" : "classic",
  };

  // Emit partial products ONLY AFTER Judge verification so iOS never flashes wrong items!
  if (finalProducts.length > 0) {
    emitPartial?.({
      results: finalProducts.slice(0, 12),
      featured_cards: featuredCards,
      total_found: finalProducts.length,
    });
  }

  const intentObj = {
    raw_query: params.q,
    search_mode: isDeepDive ? "deep_dive" : "classic",
    is_deep_dive: isDeepDive,
    target_keywords: intent.lexical_queries,
    brand: intent.brand,
    category: null,
    gender: intent.gender,
    store: intent.store,
    max_price: intent.max_price,
    min_price: intent.min_price,
    size: intent.size,
    features: [],
    explanation: decision.summary_it,
    source: (decision.judge_source === "llm" || retrieval.candidates.length === 0)
      ? "supabase_edge_v4_judge"
      : "supabase_edge_v4_fallback",
    is_off_topic: false,
    is_unsafe: false,
    is_conversational_advice: false,
  };

  const responsePayload: SearchV2Response = {
    search_mode: isDeepDive ? "deep_dive" : "classic",
    is_deep_dive: isDeepDive,
    is_conversational_advice: false,
    conversational_header: decision.header_it,
    conversational_summary: decision.summary_it,
    searched_queries: retrieval.searchedQueries,
    curated_sections: curatedSections,
    comparative_cards: comparativeCards,
    featured_cards: featuredCards,
    spotlight: featuredCards[0] ?? null,
    follow_up_suggestions: decision.follow_up_suggestions,
    web_sources: [],
    used_web_search: false,
    recommended_models: finalProducts.slice(0, 4).map((p) => p.canonical_name),
    intent: intentObj,
    chips,
    total_found: finalProducts.length,
    has_more: false,
    context_state: contextStateObj,
    results: finalProducts,
    is_off_topic: false,
    is_unsafe: false,
    session_id: params.sessionId ?? null,
    turn_id: null,
    user_image_url: params.userImageUrl ?? null,
    cache_hit: false,
  };

  let savedIds: { session_id: string; turn_id: string } | null = null;
  if (params.sessionId || params.deviceId || params.userId) {
    savedIds = await saveChatTurn(supabase, {
      sessionId: params.sessionId,
      deviceId: params.deviceId,
      userId: params.userId,
      chatType: "smart_search",
      query: params.q,
      isFollowUp: Boolean(params.contextQuery?.trim() || recentTurns.length > 0 || intent.intent_type === "correction" || intent.intent_type === "refinement"),
      payload: {
        conversational_header: decision.header_it,
        conversational_summary: decision.summary_it,
        is_conversational_advice: false,
        intent: intentObj,
        chips,
        results: finalProducts,
        curated_sections: curatedSections,
        comparative_cards: comparativeCards,
        featured_cards: featuredCards,
        searched_queries: retrieval.searchedQueries,
        spotlight: featuredCards[0] ?? null,
        follow_up_suggestions: decision.follow_up_suggestions,
        web_sources: [],
        used_web_search: false,
        is_off_topic: false,
        is_unsafe: false,
      },
      contextState: contextStateObj,
      userImageUrl: params.userImageUrl,
    });
  }

  // Save verified response into smart_search_cache
  if (mayCheckCache && cacheKey && intent.parser_source === "llm" && decision.judge_source === "llm" && !retrieval.hadRpcError) {
    try {
      const ttlMs = finalProducts.length > 0 ? CACHE_TTL_RESULTS_MS : CACHE_TTL_EMPTY_MS;
      const now = Date.now();
      await supabase.from("smart_search_cache").upsert({
        cache_key: cacheKey,
        payload: responsePayload,
        context_state: contextStateObj,
        created_at: new Date(now).toISOString(),
        expires_at: new Date(now + ttlMs).toISOString(),
        hit_count: 0,
      }, { onConflict: "cache_key" });
    } catch {
      // Non-blocking
    }
  }

  return {
    ...responsePayload,
    session_id: savedIds?.session_id ?? params.sessionId ?? null,
    turn_id: savedIds?.turn_id ?? null,
  };
}
