import { callOpenRouterJSON } from "../catalog.ts";
import type { CandidateProduct, JudgeComparativeNote, JudgeDecision, JudgeSection, SearchV2Intent } from "./types.ts";

function formatCandidatesForPrompt(candidates: CandidateProduct[]): string {
  return candidates.map((c, idx) => {
    const priceStr = c.best_price != null ? `€${c.best_price.toFixed(2)}` : "n/a";
    const storeCnt = c.distinct_store_count ?? c.offers.length;
    const disc = c.offers[0]?.discount_pct;
    const discStr = disc && disc >= 5 ? ` -${disc}%` : "";
    return `[${idx}] ${c.canonical_name} | brand:${c.brand ?? "-"} | cat:${c.category ?? "-"} | gen:${c.gender ?? "Unisex"} | ${priceStr} (${storeCnt} neg)${discStr}`;
  }).join("\n");
}

function buildJudgeSystemPrompt(intent: SearchV2Intent): string {
  const isComp = intent.intent_type === "comparison";
  return [
    "Sei il Judge & Reranker di pertinenza di FitMatch.",
    "Ricevi l'intento dell'utente e una lista numerata di candidati REALI trovati nel database.",
    "Elimina OGNI prodotto non pertinente e ordina SOLO quelli che soddisfano davvero la richiesta.",
    "",
    "REGOLE INDEROGABILI:",
    "1. PERTINENZA FUNZIONALE SEVERA (ZERO FALSIPOSITIVI):",
    "   - Confronta la funzione REALE di ogni prodotto con 'search_subject_it' / 'search_subject_en' e 'negative_concepts'.",
    "   - Scarta categoricamente qualsiasi prodotto con funzione diversa: cuffia piscina ≠ costume da bagno/boxer/occhialini/auricolari/serie sterzo; cuffie audio ≠ scarpe/cuffie nuoto; scarpe running ≠ scarpe chiodate da salto o sneakers lifestyle/handball; occhialini nuoto ≠ occhiali sole/ciclismo; fascia testa ≠ fascia cardio.",
    "   - In caso di dubbio sulla pertinenza funzionale, SCARTA il candidato anche se restano 0 risultati!",
    intent.is_exact_model_query
      ? "2. QUERY MODELLO ESATTO: tieni SOLO il modello esatto richiesto (token obbligatori: " +
        JSON.stringify(intent.specific_model_tokens) +
        "). Se non esiste tra i candidati, restituisci relevant_indices: []! NON ripiegare mai su altri modelli."
      : "2. QUERY GENERICA: restituisci al massimo 16 indici realmente pertinenti, ordinati dal migliore al peggiore (match funzionale, multi-negozio, rapporto qualità/prezzo).",
    isComp
      ? "3. CONFRONTO: seleziona i prodotti corrispondenti ai modelli confrontati (" +
        JSON.stringify(intent.comparison_models) +
        ") e compila comparative_notes con ideal_for e strengths brevi."
      : "3. BADGES: assegna massimo 3 badge brevi ai migliori indici selezionati.",
    "4. ONESTÀ ASSOLUTA (ITALIANO):",
    "   - 'header_it': titolo breve 3-6 parole.",
    "   - 'summary_it': max 2 frasi concise in italiano basate ESCLUSIVAMENTE sui prodotti in relevant_indices (prezzi/negozi reali). Se vuoto [], spiega onestamente che non è disponibile ora nei negozi partner.",
    "",
    "Restituisci SOLO JSON valido:",
    "{",
    '  "relevant_indices": [0, 3],',
    '  "badges_by_index": {"0": "Miglior prezzo"},',
    '  "header_it": "Titolo breve",',
    '  "summary_it": "Sintesi onesta in 2 frasi.",',
    isComp
      ? '  "comparative_notes": [{"index": 0, "model_name": "...", "ideal_for": "...", "strengths": "..."}],'
      : '  "comparative_notes": [],',
    '  "follow_up_suggestions": ["suggerimento 1", "suggerimento 2", "suggerimento 3"]',
    "}",
  ].join("\n");
}

function buildEmptyFollowUps(intent: SearchV2Intent): string[] {
  const out: string[] = [];
  if (intent.max_price != null || intent.min_price != null) {
    out.push("Rimuovi filtro prezzo");
  }
  if (intent.size != null) {
    out.push("Cerca tutte le taglie");
  }
  if (intent.brand) {
    out.push(`${intent.brand} disponibili`);
  }
  if (out.length < 3) out.push(intent.search_subject_it.slice(0, 48));
  if (out.length < 3) out.push("Prodotti simili in offerta");
  return Array.from(new Set(out)).slice(0, 3);
}

export function buildFallbackJudgeDecision(
  candidates: CandidateProduct[],
  intent: SearchV2Intent,
  relaxationNote: string | null,
): JudgeDecision {
  const negs = intent.negative_concepts.map((s) => s.toLowerCase()).filter((s) => s.length >= 3);
  const exactToks = intent.specific_model_tokens.map((s) => s.toLowerCase()).filter((s) => s.length >= 2);
  const kept: number[] = [];

  for (let i = 0; i < candidates.length; i++) {
    const c = candidates[i];
    const probe = `${c.canonical_name} ${c.brand ?? ""}`.toLowerCase();
    if (negs.some((n) => probe.includes(n))) continue;
    if (intent.is_exact_model_query && exactToks.length > 0) {
      if (!exactToks.every((tok) => probe.includes(tok))) continue;
    }
    kept.push(i);
    if (kept.length >= 24) break;
  }

  if (kept.length === 0) {
    return {
      relevant_indices: [],
      badges_by_index: {},
      header_it: "Nessun risultato pertinente",
      summary_it: `Al momento non ho trovato **${intent.search_subject_it}** disponibile nei negozi partner con questi filtri. Prova a rendere la ricerca leggermente più ampia o a rimuovere un vincolo.`,
      sections: [],
      comparative_notes: [],
      follow_up_suggestions: buildEmptyFollowUps(intent),
      judge_source: "fallback",
    };
  }

  const top = candidates[kept[0]];
  const baseSummary = `Ho trovato **${kept.length} modell${kept.length === 1 ? "o" : "i"}** pertinenti per **${intent.search_subject_it}**, a partire da **€${(top.best_price ?? 0).toFixed(2)}** (${top.canonical_name}).`;
  return {
    relevant_indices: kept,
    badges_by_index: { [String(kept[0])]: "Top risultato" },
    header_it: intent.search_subject_it.slice(0, 48),
    summary_it: relaxationNote ? `${baseSummary} ${relaxationNote}` : baseSummary,
    sections: [],
    comparative_notes: [],
    follow_up_suggestions: [
      `${intent.search_subject_it} in sconto`,
      `${intent.search_subject_it} più economici`,
      "Mostra solo spedizione gratuita",
    ],
    judge_source: "fallback",
  };
}

export async function judgeAndMerchandiseV2(
  intent: SearchV2Intent,
  candidates: CandidateProduct[],
  userQuery: string,
  relaxationNote: string | null,
): Promise<JudgeDecision> {
  if (candidates.length === 0) {
    return {
      relevant_indices: [],
      badges_by_index: {},
      header_it: "Nessuna corrispondenza",
      summary_it: `Non ho trovato **${intent.search_subject_it}** disponibile al momento nei 35 negozi partner${intent.max_price ? ` sotto €${Math.round(intent.max_price)}` : ""}. Prova a rimuovere un filtro o cercare un modello simile.`,
      sections: [],
      comparative_notes: [],
      follow_up_suggestions: buildEmptyFollowUps(intent),
      judge_source: "fallback",
    };
  }

  const models = ["google/gemini-2.5-flash-lite", "openai/gpt-4.1-mini"];

  const userPrompt = [
    `QUERY ORIGINALE: "${userQuery}"`,
    `INTENTO: ${intent.intent_type}`,
    `OGGETTO CERCATO (IT): ${intent.search_subject_it}`,
    `OGGETTO CERCATO (EN): ${intent.search_subject_en}`,
    intent.negative_concepts.length > 0 ? `ESCLUDI CONCETTI: ${JSON.stringify(intent.negative_concepts)}` : null,
    intent.brand ? `BRAND: ${intent.brand}` : null,
    intent.gender ? `GENERE RICHIESTO: ${intent.gender}${intent.gender_is_soft_for_accessories ? " (Unisex ammesso per accessori)" : ""}` : null,
    intent.max_price != null ? `PREZZO MAX: €${intent.max_price}` : null,
    intent.sort_by ? `ORDINAMENTO RICHIESTO: ${intent.sort_by}` : null,
    relaxationNote ? `NOTA RILASSAMENTO: ${relaxationNote}` : null,
    "",
    `CANDIDATI REALI (${candidates.length}):`,
    formatCandidatesForPrompt(candidates),
  ].filter((x) => x !== null).join("\n");

  const llmJson = await callOpenRouterJSON({
    systemPrompt: buildJudgeSystemPrompt(intent),
    userPrompt,
    models,
    temperature: 0.1,
    maxTokens: 1200,
    title: "FitMatch Search V2 Judge",
    timeoutMs: 8_000,
    disableReasoning: true,
  });

  if (!llmJson) {
    return buildFallbackJudgeDecision(candidates, intent, relaxationNote);
  }

  // Deterministic validation of returned indices
  const maxIdx = candidates.length;
  const rawIndices = Array.isArray(llmJson.relevant_indices) ? llmJson.relevant_indices : [];
  const validIndices: number[] = [];
  const seen = new Set<number>();
  for (const raw of rawIndices) {
    const n = typeof raw === "number" ? Math.trunc(raw) : Number.parseInt(String(raw), 10);
    if (!Number.isInteger(n) || n < 0 || n >= maxIdx || seen.has(n)) continue;
    seen.add(n);
    validIndices.push(n);
    if (validIndices.length >= 16) break;
  }

  // Respect explicit user sort_by strictly over kept indices
  if (intent.sort_by === "price_asc") {
    validIndices.sort((a, b) => (candidates[a].best_price ?? 999999) - (candidates[b].best_price ?? 999999));
  } else if (intent.sort_by === "price_desc") {
    validIndices.sort((a, b) => (candidates[b].best_price ?? 0) - (candidates[a].best_price ?? 0));
  } else if (intent.sort_by === "discount_desc") {
    validIndices.sort((a, b) => (candidates[b].offers[0]?.discount_pct ?? 0) - (candidates[a].offers[0]?.discount_pct ?? 0));
  }

  const badges: Record<string, string> = {};
  if (llmJson.badges_by_index && typeof llmJson.badges_by_index === "object") {
    for (const [k, v] of Object.entries(llmJson.badges_by_index as Record<string, unknown>)) {
      const idx = Number.parseInt(k, 10);
      if (seen.has(idx) && typeof v === "string" && v.trim()) {
        badges[String(idx)] = v.trim().slice(0, 28);
      }
    }
  }

  const sections: JudgeSection[] = [];
  if (Array.isArray(llmJson.sections)) {
    for (const s of llmJson.sections) {
      if (!s || typeof s !== "object") continue;
      const obj = s as Record<string, unknown>;
      const title = typeof obj.title === "string" ? obj.title.trim() : "";
      const subtitle = typeof obj.subtitle === "string" ? obj.subtitle.trim() : "";
      const idxs = Array.isArray(obj.indices)
        ? obj.indices
            .map((x) => (typeof x === "number" ? Math.trunc(x) : Number.parseInt(String(x), 10)))
            .filter((n) => Number.isInteger(n) && seen.has(n))
        : [];
      if (title && idxs.length > 0) {
        sections.push({ title, subtitle, indices: Array.from(new Set(idxs)) });
      }
      if (sections.length >= 3) break;
    }
  }

  const compNotes: JudgeComparativeNote[] = [];
  if (Array.isArray(llmJson.comparative_notes)) {
    for (const c of llmJson.comparative_notes) {
      if (!c || typeof c !== "object") continue;
      const obj = c as Record<string, unknown>;
      const idx = typeof obj.index === "number" ? Math.trunc(obj.index) : Number.parseInt(String(obj.index ?? ""), 10);
      if (!Number.isInteger(idx) || !seen.has(idx)) continue;
      compNotes.push({
        index: idx,
        model_name: typeof obj.model_name === "string" && obj.model_name.trim()
          ? obj.model_name.trim()
          : candidates[idx].canonical_name,
        ideal_for: typeof obj.ideal_for === "string" ? obj.ideal_for.trim() : "",
        strengths: typeof obj.strengths === "string" ? obj.strengths.trim() : "",
      });
      if (compNotes.length >= 4) break;
    }
  }

  const followUps = Array.isArray(llmJson.follow_up_suggestions)
    ? llmJson.follow_up_suggestions
        .map((x) => String(x ?? "").trim())
        .filter((s) => s.length >= 3 && s.length <= 60)
        .slice(0, 4)
    : [];

  const header = typeof llmJson.header_it === "string" && llmJson.header_it.trim().length >= 3
    ? llmJson.header_it.trim().slice(0, 64)
    : (validIndices.length > 0 ? intent.search_subject_it.slice(0, 56) : "Nessun risultato pertinente");

  let summary = typeof llmJson.summary_it === "string" && llmJson.summary_it.trim().length >= 10
    ? llmJson.summary_it.trim()
    : (validIndices.length > 0
      ? `Ho selezionato **${validIndices.length}** opzioni pertinenti per **${intent.search_subject_it}**.`
      : `Al momento non ho trovato **${intent.search_subject_it}** disponibile nei negozi partner.`);

  if (relaxationNote && validIndices.length > 0 && !summary.toLowerCase().includes("unisex") && !summary.toLowerCase().includes("variant")) {
    summary = `${summary} ${relaxationNote}`;
  }

  return {
    relevant_indices: validIndices,
    badges_by_index: badges,
    header_it: header,
    summary_it: summary,
    sections,
    comparative_notes: compNotes,
    follow_up_suggestions: followUps,
    judge_source: "llm",
  };
}
