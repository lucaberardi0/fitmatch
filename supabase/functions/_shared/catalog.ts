import { createClient, SupabaseClient } from "jsr:@supabase/supabase-js@2";
import {
  compileHaystack,
  extractCleanProductIdSlug,
  foldSearchText,
  generateCompoundTermVariants,
  matchEntityTokensAgainstText,
  matchSingleToken,
  splitGluedAlphaDigitForEntities,
} from "./text_matcher.ts";

export {
  compileHaystack,
  extractCleanProductIdSlug,
  foldSearchText,
  generateCompoundTermVariants,
  matchEntityTokensAgainstText,
  matchSingleToken,
  splitGluedAlphaDigitForEntities,
} from "./text_matcher.ts";

export const corsHeaders = {
  "Access-Control-Allow-Origin": "*",
  "Access-Control-Allow-Headers": "authorization, x-client-info, apikey, content-type",
  "Access-Control-Allow-Methods": "GET, POST, OPTIONS",
};

export const OPENROUTER_URL = "https://openrouter.ai/api/v1/chat/completions";

export function jsonResponse(body: unknown, status = 200): Response {
  return new Response(JSON.stringify(body), {
    status,
    headers: { ...corsHeaders, "Content-Type": "application/json" },
  });
}

export function createServiceClient(): SupabaseClient | null {
  const url = Deno.env.get("SUPABASE_URL") ?? "";
  const key = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY") ?? "";
  if (!url || !key) return null;
  return createClient(url, key);
}

export function extractJsonObject(raw: string): Record<string, unknown> | null {
  const match = raw.match(/(\{[\s\S]*\})/);
  let clean = (match ? match[1] : raw).trim();
  if (clean.startsWith("```json")) clean = clean.slice(7);
  else if (clean.startsWith("```")) clean = clean.slice(3);
  if (clean.endsWith("```")) clean = clean.slice(0, -3);
  try {
    const obj = JSON.parse(clean.trim());
    return obj && typeof obj === "object" && !Array.isArray(obj)
      ? (obj as Record<string, unknown>)
      : null;
  } catch {
    return null;
  }
}

export interface WebSource {
  title: string;
  url: string;
  domain: string;
}

export function extractWebSourcesFromMessage(
  message: Record<string, unknown> | null | undefined,
  rawData?: Record<string, unknown> | null,
  parsedJson?: Record<string, unknown> | null,
): WebSource[] {
  const out: WebSource[] = [];
  const seen = new Set<string>();
  const IGNORED_SOURCE_DOMAINS = new Set(["example.com", "localhost", "127.0.0.1", "fitmatch.it", "schema.org"]);

  const pushUrl = (rawUrl: unknown, rawTitle: unknown) => {
    const rawStr = typeof rawUrl === "string" ? rawUrl.trim() : "";
    if (!rawStr) return;
    let parsed: URL;
    try {
      parsed = new URL(rawStr);
    } catch {
      return;
    }
    if (parsed.protocol !== "http:" && parsed.protocol !== "https:") return;
    const domain = parsed.hostname.replace(/^www\./i, "").toLowerCase();
    if (!domain || !domain.includes(".") || IGNORED_SOURCE_DOMAINS.has(domain)) return;
    const normUrl = parsed.toString();
    if (seen.has(normUrl)) return;
    seen.add(normUrl);
    const title = typeof rawTitle === "string" && rawTitle.trim().length > 0
      ? rawTitle.trim().slice(0, 120)
      : domain;
    out.push({ title, url: normUrl, domain });
  };

  if (message) {
    const annotations = Array.isArray(message.annotations) ? message.annotations : [];
    for (const rawAnn of annotations) {
      if (!rawAnn || typeof rawAnn !== "object") continue;
      const ann = rawAnn as Record<string, unknown>;
      const uc = (ann.url_citation && typeof ann.url_citation === "object")
        ? (ann.url_citation as Record<string, unknown>)
        : null;
      if (ann.type === "url_citation" || ann.type === "web_citation" || uc != null || typeof ann.url === "string") {
        pushUrl(uc?.url ?? ann.url, uc?.title ?? ann.title);
      }
      if (out.length >= 5) break;
    }
  }

  // OpenRouter / Perplexity / Sonar top-level citations or search_results arrays
  if (out.length < 5 && rawData) {
    const citLists = [rawData.citations, rawData.search_results];
    for (const list of citLists) {
      if (!Array.isArray(list)) continue;
      for (const cit of list) {
        if (typeof cit === "string") {
          pushUrl(cit, null);
        } else if (cit && typeof cit === "object") {
          const cObj = cit as Record<string, unknown>;
          pushUrl(cObj.url ?? cObj.uri ?? cObj.link, cObj.title ?? cObj.name);
        }
        if (out.length >= 5) break;
      }
      if (out.length >= 5) break;
    }
  }

  // Vertex / Gemini grounding chunks if forwarded in OpenRouter metadata
  if (out.length < 5 && rawData) {
    const firstChoice = Array.isArray(rawData.choices) ? (rawData.choices[0] as Record<string, unknown> | undefined) : undefined;
    const firstCand = Array.isArray(rawData.candidates) ? (rawData.candidates[0] as Record<string, unknown> | undefined) : undefined;
    const gm = (firstChoice?.grounding_metadata ?? firstCand?.groundingMetadata) as Record<string, unknown> | undefined;
    const chunks = gm ? (Array.isArray(gm.grounding_chunks) ? gm.grounding_chunks : Array.isArray(gm.groundingChunks) ? gm.groundingChunks : []) : [];
    for (const ch of chunks) {
      if (!ch || typeof ch !== "object") continue;
      const web = (ch as Record<string, unknown>).web as Record<string, unknown> | undefined;
      if (web) pushUrl(web.uri ?? web.url, web.title);
      if (out.length >= 5) break;
    }
  }

  // Grounded sources explicitly reported inside JSON payload
  if (out.length < 5 && parsedJson && Array.isArray(parsedJson.sources)) {
    for (const s of parsedJson.sources) {
      if (typeof s === "string") {
        pushUrl(s, null);
      } else if (s && typeof s === "object") {
        const sObj = s as Record<string, unknown>;
        pushUrl(sObj.url ?? sObj.uri, sObj.title ?? sObj.name);
      }
      if (out.length >= 5) break;
    }
  }

  // Fallback: inline markdown links in message.content or parsed answer
  const mdTexts = [
    typeof message?.content === "string" ? message.content : "",
    typeof parsedJson?.answer === "string" ? parsedJson.answer : "",
  ];
  for (const txt of mdTexts) {
    if (!txt || out.length >= 5) break;
    const mdLinkRe = /\[([^\]]{1,120})\]\((https?:\/\/[^\s)]+)\)/g;
    let match: RegExpExecArray | null;
    while ((match = mdLinkRe.exec(txt)) !== null) {
      pushUrl(match[2], match[1]);
      if (out.length >= 5) break;
    }
  }

  return out;
}

export function didResponseUseWebSearch(
  message: Record<string, unknown> | null | undefined,
  rawData: Record<string, unknown> | null | undefined,
  sources: WebSource[],
): boolean {
  if (sources.length > 0) return true;
  if (message && Array.isArray(message.annotations) && message.annotations.length > 0) return true;
  if (rawData && Array.isArray(rawData.citations) && rawData.citations.length > 0) return true;
  if (rawData && Array.isArray(rawData.search_results) && rawData.search_results.length > 0) return true;
  return false;
}

export async function callOpenRouterJSON(opts: {
  systemPrompt: string;
  userPrompt: string;
  models: string[];
  temperature?: number;
  maxTokens?: number;
  title?: string;
  timeoutMs?: number;
  disableReasoning?: boolean;
}): Promise<Record<string, unknown> | null> {
  const apiKey = (Deno.env.get("OPENROUTER_API_KEY") ?? "").trim();
  if (!apiKey) return null;

  for (const model of opts.models) {
    if (!model) continue;
    const payload: Record<string, unknown> = {
      model,
      messages: [
        { role: "system", content: opts.systemPrompt },
        { role: "user", content: opts.userPrompt },
      ],
      temperature: opts.temperature ?? 0.1,
      max_tokens: opts.maxTokens ?? 800,
    };
    if (model.startsWith("openai/") || model.startsWith("google/gemini")) {
      payload.response_format = { type: "json_object" };
    }
    if (opts.disableReasoning && model.startsWith("google/gemini-2.5")) {
      payload.reasoning = { effort: "none" };
    }
    try {
      const resp = await fetch(OPENROUTER_URL, {
        method: "POST",
        headers: {
          "Authorization": `Bearer ${apiKey}`,
          "Content-Type": "application/json",
          "HTTP-Referer": "https://fitmatch.it",
          "X-Title": opts.title ?? "FitMatch AI",
        },
        body: JSON.stringify(payload),
        signal: AbortSignal.timeout(opts.timeoutMs ?? 15_000),
      });
      if (!resp.ok) continue;
      const data = await resp.json();
      const content = String(data?.choices?.[0]?.message?.content ?? "").trim();
      if (!content) continue;
      const parsed = extractJsonObject(content);
      if (parsed) return parsed;
    } catch {
      continue;
    }
  }
  return null;
}

export interface OpenRouterWebResult {
  json: Record<string, unknown> | null;
  text: string;
  sources: WebSource[];
  usedWebSearch: boolean;
}

export async function callOpenRouterWebJSON(opts: {
  systemPrompt: string;
  userPrompt: string;
  models: string[];
  temperature?: number;
  maxTokens?: number;
  title?: string;
  timeoutMs?: number;
  maxWebResults?: number;
  enableWebSearch?: boolean;
}): Promise<OpenRouterWebResult | null> {
  const apiKey = (Deno.env.get("OPENROUTER_API_KEY") ?? "").trim();
  if (!apiKey) return null;

  const useWeb = opts.enableWebSearch !== false;
  if (useWeb) {
    for (const model of opts.models) {
      if (!model) continue;
      const isPerplexity = model.startsWith("perplexity/");
      const payload: Record<string, unknown> = {
        model,
        messages: [
          { role: "system", content: opts.systemPrompt },
          { role: "user", content: opts.userPrompt },
        ],
        temperature: opts.temperature ?? 0.2,
        max_tokens: opts.maxTokens ?? 950,
      };
      if (!isPerplexity) {
        payload.tools = [{
          type: "openrouter:web_search",
          parameters: { max_results: opts.maxWebResults ?? 4 },
        }];
      }
      try {
        let resp = await fetch(OPENROUTER_URL, {
          method: "POST",
          headers: {
            "Authorization": `Bearer ${apiKey}`,
            "Content-Type": "application/json",
            "HTTP-Referer": "https://fitmatch.it",
            "X-Title": opts.title ?? "FitMatch AI",
          },
          body: JSON.stringify(payload),
          signal: AbortSignal.timeout(opts.timeoutMs ?? 18_000),
        });
        if (!resp.ok && !isPerplexity) {
          const errText = await resp.text().catch(() => "");
          if (resp.status === 402 || (resp.status === 400 && /spend\s+limit|insufficient|quota/i.test(errText))) {
            break;
          }
          // Retry with legacy web plugin if server tool not accepted by provider
          delete payload.tools;
          payload.plugins = [{ id: "web", max_results: opts.maxWebResults ?? 4 }];
          resp = await fetch(OPENROUTER_URL, {
            method: "POST",
            headers: {
              "Authorization": `Bearer ${apiKey}`,
              "Content-Type": "application/json",
              "HTTP-Referer": "https://fitmatch.it",
              "X-Title": opts.title ?? "FitMatch AI",
            },
            body: JSON.stringify(payload),
            signal: AbortSignal.timeout(opts.timeoutMs ?? 18_000),
          });
        }
        if (!resp.ok) {
          if (resp.status === 402) break;
          continue;
        }
        const data = await resp.json();
        const message = (data?.choices?.[0]?.message && typeof data.choices[0].message === "object")
          ? (data.choices[0].message as Record<string, unknown>)
          : null;
        const content = String(message?.content ?? "").trim();
        if (!content) continue;
        const parsed = extractJsonObject(content);
        const sources = extractWebSourcesFromMessage(message, data as Record<string, unknown>, parsed);
        return {
          json: parsed,
          text: content,
          sources,
          usedWebSearch: didResponseUseWebSearch(message, data as Record<string, unknown>, sources),
        };
      } catch {
        continue;
      }
    }
  }

  // Fallback without web plugin (or direct when enableWebSearch === false)
  const fallbackJson = await callOpenRouterJSON({
    systemPrompt: opts.systemPrompt,
    userPrompt: opts.userPrompt,
    models: opts.models,
    temperature: opts.temperature ?? 0.2,
    maxTokens: opts.maxTokens ?? 900,
    title: opts.title ?? "FitMatch AI",
    timeoutMs: Math.min(opts.timeoutMs ?? 15_000, 14_000),
    disableReasoning: true,
  });
  if (fallbackJson) {
    return {
      json: fallbackJson,
      text: "",
      sources: [],
      usedWebSearch: false,
    };
  }
  return null;
}

const _embeddingCache = new Map<string, number[]>();

export async function getQueryEmbedding(text: string): Promise<number[] | null> {
  const apiKey = (Deno.env.get("OPENROUTER_API_KEY") ?? "").trim();
  const cleaned = text.trim();
  if (!apiKey || !cleaned) return null;
  const cacheKey = cleaned.toLowerCase();
  const hit = _embeddingCache.get(cacheKey);
  if (hit) return hit;
  try {
    const resp = await fetch("https://openrouter.ai/api/v1/embeddings", {
      method: "POST",
      headers: {
        "Authorization": `Bearer ${apiKey}`,
        "Content-Type": "application/json",
      },
      body: JSON.stringify({ model: "text-embedding-3-small", input: cleaned, dimensions: 512 }),
      signal: AbortSignal.timeout(6_000),
    });
    if (!resp.ok) return null;
    const data = await resp.json();
    const emb = data?.data?.[0]?.embedding;
    if (Array.isArray(emb)) {
      const targetDim = 512;
      let normalizedEmb: number[] = emb;
      if (emb.length > targetDim) {
        const sliced = emb.slice(0, targetDim);
        let normSq = 0;
        for (let i = 0; i < sliced.length; i++) normSq += sliced[i] * sliced[i];
        const norm = Math.sqrt(normSq);
        normalizedEmb = norm > 0 ? sliced.map((v) => v / norm) : sliced;
      }
      if (_embeddingCache.size >= 64) {
        const firstKey = _embeddingCache.keys().next().value;
        if (firstKey) _embeddingCache.delete(firstKey);
      }
      _embeddingCache.set(cacheKey, normalizedEmb);
      return normalizedEmb;
    }
    return null;
  } catch {
    return null;
  }
}

// ============================================================================
// Domain Constants, Typo Normalization, Brand & Product-Type Intelligence
// ============================================================================

export type ProductType =
  | "leggings_tights"
  | "shorts"
  | "pants"
  | "long_sleeve_top"
  | "short_sleeve_top"
  | "singlet_top"
  | "top"
  | "jacket"
  | "socks"
  | "headwear"
  | "heart_rate_monitor"
  | "bike_computer"
  | "gps_watch"
  | "eyewear"
  | "hydration"
  | "swim"
  | "padel_racket"
  | "padel_shoes"
  | "tennis_racket"
  | "football_boots"
  | "basketball_shoes"
  | "tennis_shoes"
  | "volleyball_shoes"
  | "trail_shoes"
  | "shoes"
  | "winter_sports"
  | "nutrition"
  | "smart_trainer"
  | "headphones"
  | "recovery"
  | "sports_bra"
  | "bags"
  | "slides";

export const KNOWN_BRANDS: string[] = [
  "The North Face", "New Balance", "Under Armour", "La Sportiva", "Rudy Project",
  "Black Diamond", "Helly Hansen", "Topo Athletic", "Brooks England", "Polar Skate Co.",
  "Maison Margiela", "Carhartt WIP", "A Bathing Ape", "AMI Paris", "Human Made",
  "Jack & Jones", "Calvin Klein", "Moon Boot", "Rock Experience", "BV Sport",
  "Leone 1947", "Mitchell & Ness", "New Era", "Pro Touch", "Van Rysel",
  "Drop Shot", "Black Crown", "DC Shoes", "Instinct Trail", "Way of Wade",
  "Nike", "Adidas", "Asics", "Hoka", "Brooks", "Saucony", "Mizuno", "Salomon",
  "Altra", "Puma", "Garmin", "Polar", "Suunto", "Coros", "Oakley", "Enervit",
  "Therabody", "Theragun", "CamelBak", "Scott", "Karhu", "Diadora",
  "Joma", "Babolat", "Head", "Wilson", "Odlo", "Kiprun", "Craft", "Gorewear",
  "Compressport", "UYN", "CEP", "Bullpadel", "Nox", "Siux", "Arena", "Speedo",
  "Wahoo", "Bryton", "iGPSPORT", "Amazfit", "Reebok", "Yonex", "Maurten",
  "Bliz", "Smith", "Atomic", "Rossignol", "Nordica", "Tecnica", "Kalenji",
  "Jordan", "Patagonia", "Columbia", "Montura", "Salewa", "Dynafit", "Mammut",
  "Millet", "Karpos", "CMP", "McKinley", "Castelli", "Santini", "Gobik",
  "Sportful", "Assos", "Endura", "Alé", "Shimano", "SRAM", "Campagnolo",
  "Northwave", "Sidi", "Fizik", "POC", "Kask", "Abus", "Giro", "Fox",
  "Merrell", "Burton", "X-Bionic", "Ortovox", "Freddy", "Reusch", "Mico",
  "Regatta", "Deuter", "Osprey", "Colmar", "NNormal", "Dunlop", "Enebe",
  "Starvie", "Kuikma", "Tecnifibre", "Ellesse", "Kappa", "Fila", "Champion",
  "Vans", "Converse", "Umbro", "Errea", "Macron", "Lotto", "Buff", "TYR",
  "Aquarapid", "Zoggs", "Cressi", "226ERS", "NamedSport", "Powerbar", "SIS",
  "Tacx", "Elite", "Favero", "Dalbello", "Lange", "Fischer", "Völkl", "K2",
  "Uvex", "361", "Aku", "Otso", "Xiaomi", "Samsung", "Huawei", "Shokz",
  "Hyperice", "Compex", "Arc'teryx", "K-Way", "K-Swiss", "Inov-8", "Norda",
  "Veja", "Rab", "Petzl", "Leki", "Scarpa", "Alpinestars", "Dainese", "Dotout",
  "RH+", "Continental", "Vittoria", "Michelin", "Schwalbe", "Specialized",
  "Trek", "Orbea", "Bianchi", "Cannondale", "Giant", "Cube", "Merida", "Canyon",
  "Quechua", "Forclaz", "Triban", "Rockrider", "Kipsta", "Artengo", "Nabaiji",
  "Domyos", "Decathlon", "Skechers", "Lululemon", "Gymshark", "Rapha", "Satisfy",
  "Ciele", "Smartwool", "Icebreaker", "Falke", "OOFOS", "Lowa", "Meindl",
  "Dolomite", "Garmont", "Julbo", "Peak", "Energetics", "Carnielli", "Crocs",
  "Lacoste", "On", "Kailas", "Montane", "Hurley", "Magene", "Sigma", "Nathan",
];

// Alias map to canonical DB brand spelling (so "Topo" -> "Topo Athletic", "adidas Originals" -> "Adidas", etc.)
export const BRAND_CANONICAL_ALIASES: Record<string, string> = {
  "topo": "Topo Athletic",
  "topo athletic": "Topo Athletic",
  "north face": "The North Face",
  "the north face": "The North Face",
  "adidas originals": "Adidas",
  "adidas consortium": "Adidas",
  "adidas performance": "Adidas",
  "adidas sportswear": "Adidas",
  "adidas terrex": "Adidas",
  "asics sportstyle": "Asics",
  "asics tiger": "Asics",
  "nike running footwear": "Nike",
  "nike sportswear": "Nike",
  "nike sb": "Nike",
  "nike acg": "Nike",
  "mm6 maison margiela": "Maison Margiela",
  "maison margiela mm6": "Maison Margiela",
  "on running": "On",
  "on-running": "On",
  "theragun": "Therabody",
  "xbionic": "X-Bionic",
  "x bionic": "X-Bionic",
  "gore wear": "Gorewear",
  "arcteryx": "Arc'teryx",
  "arc teryx": "Arc'teryx",
  "kway": "K-Way",
  "kswiss": "K-Swiss",
  "k swiss": "K-Swiss",
  "named sport": "NamedSport",
  "air jordan": "Jordan",
  "volkl": "Völkl",
  "ale": "Alé",
  "inov8": "Inov-8",
  "hoka one one": "Hoka",
  "hoka one": "Hoka",
  "fox racing": "Fox",
  "fox head": "Fox",
  "rh": "RH+",
  "uyn": "UYN",
  "cep": "CEP",
  "cmp": "CMP",
  "poc": "POC",
  "sram": "SRAM",
  "tyr": "TYR",
  "sis": "SIS",
};

// Brand-family equivalence for TS post-gating & resolved-model matching
const BRAND_FAMILY_MAP: Record<string, string[]> = {
  "adidas": ["adidas", "adidas originals", "adidas consortium", "adidas performance", "adidas sportswear", "adidas terrex"],
  "asics": ["asics", "asics sportstyle", "asics tiger"],
  "nike": ["nike", "nike running footwear", "nike sportswear", "nike sb", "nike acg"],
  "on": ["on", "on running"],
  "jordan": ["jordan", "air jordan"],
  "maison margiela": ["maison margiela", "mm6 maison margiela", "maison margiela mm6"],
  "therabody": ["therabody", "theragun"],
  "topo athletic": ["topo athletic", "topo"],
  "alé": ["alé", "ale"],
  "ale": ["alé", "ale"],
  "völkl": ["völkl", "volkl"],
  "volkl": ["völkl", "volkl"],
};

export function foldAccents(s: string): string {
  return (s ?? "").normalize("NFD").replace(/[\u0300-\u036f]/g, "");
}

export function brandWordRegex(term: string, flags = "i"): RegExp {
  const esc = escapeRegExp(term);
  return new RegExp(`(?<![a-z0-9àèéìòù])${esc}(?![a-z0-9àèéìòù])`, flags);
}

export function brandMatchesFamily(
  prodBrand: string | null | undefined,
  prodName: string,
  targetBrand: string | null | undefined,
): boolean {
  if (!targetBrand || !targetBrand.trim()) return true;
  const targetLow = targetBrand.trim().toLowerCase();
  const targetFold = foldAccents(targetLow);
  const pbrandLow = (prodBrand ?? "").trim().toLowerCase();
  const pbrandFold = foldAccents(pbrandLow);
  const pnameLow = (prodName ?? "").toLowerCase();
  const pnameFold = foldAccents(pnameLow);
  const fam = BRAND_FAMILY_MAP[targetLow] ?? BRAND_FAMILY_MAP[targetFold] ?? [targetLow];
  const famSet = new Set(fam.map((f) => foldAccents(f.toLowerCase())));

  if (pbrandLow) {
    if (famSet.has(pbrandFold) || pbrandFold === targetFold) return true;
    if (targetFold === "jordan" && pbrandFold === "nike" && /\bjordan\b/i.test(pnameFold)) return true;
    if (targetFold.length >= 3) {
      const re = brandWordRegex(targetFold, "i");
      if (re.test(pbrandFold)) return true;
      const vAlt = targetFold.replace(/-/g, " ");
      const vHyp = targetFold.replace(/\s+/g, "-");
      if (vAlt !== targetFold && brandWordRegex(vAlt, "i").test(pbrandFold)) return true;
      if (vHyp !== targetFold && brandWordRegex(vHyp, "i").test(pbrandFold)) return true;
    }
    return false;
  }

  // p.brand is NULL: check canonical_name safely
  if (targetFold.length <= 2) {
    return new RegExp(`^${escapeRegExp(targetFold)}(?![a-z0-9])`, "i").test(pnameFold);
  }
  return brandWordRegex(targetFold, "i").test(pnameFold);
}

export const SUB_BRAND_TO_PARENT: Record<string, [string, string]> = {
  "acg": ["Nike", "acg"],
  "nikecourt": ["Nike", "nikecourt"],
  "nikelab": ["Nike", "nikelab"],
  "dri-fit": ["Nike", "dri-fit"],
  "drifit": ["Nike", "dri-fit"],
  "therma-fit": ["Nike", "therma-fit"],
  "aeroswift": ["Nike", "aeroswift"],
  "metcon": ["Nike", "metcon"],
  "pegasus": ["Nike", "pegasus"],
  "vomero": ["Nike", "vomero"],
  "vaporfly": ["Nike", "vaporfly"],
  "alphafly": ["Nike", "alphafly"],
  "solar chase": ["Nike", "solar chase"],
  "wolf grid": ["Nike", "wolf grid"],
  "wolf tree": ["Nike", "wolf tree"],
  "chinati": ["Nike", "chinati"],
  "terrex": ["Adidas", "terrex"],
  "adizero": ["Adidas", "adizero"],
  "dropset": ["Adidas", "dropset"],
  "stan smith": ["Adidas", "stan smith"],
  "bw army": ["Adidas", "bw army"],
  "gazelle": ["Adidas", "gazelle"],
  "samba": ["Adidas", "samba"],
  "ultraboost": ["Adidas", "ultraboost"],
  "s/lab": ["Salomon", "lab"],
  "s-lab": ["Salomon", "lab"],
  "slab": ["Salomon", "lab"],
  "bonatti": ["Salomon", "bonatti"],
  "speedcross": ["Salomon", "speedcross"],
  "fujitrail": ["Asics", "fujitrail"],
  "superblast": ["Asics", "superblast"],
  "novablast": ["Asics", "novablast"],
  "kayano": ["Asics", "kayano"],
  "metaspeed": ["Asics", "metaspeed"],
  "clifton": ["Hoka", "clifton"],
  "bondi": ["Hoka", "bondi"],
  "speedgoat": ["Hoka", "speedgoat"],
  "endorphin": ["Saucony", "endorphin"],
  "cloudmonster": ["On", "cloudmonster"],
  "cloudsurfer": ["On", "cloudsurfer"],
  "cloudboom": ["On", "cloudboom"],
  "deviate nitro": ["Puma", "deviate nitro"],
  "mm6": ["Maison Margiela", "mm6"],
  "zeroweight": ["Odlo", "zeroweight"],
  "active warm": ["Odlo", "active warm"],
  "warmalite": ["Mizuno", "warmalite"],
  "heatgear": ["Under Armour", "heatgear"],
  "coldgear": ["Under Armour", "coldgear"],
  "forerunner": ["Garmin", "forerunner"],
  "fenix": ["Garmin", "fenix"],
  "epix": ["Garmin", "epix"],
};

const CASUAL_NON_SPORT_BRANDS = new Set([
  "only", "vero moda", "jack & jones", "woolrich", "armani", "ea7",
  "calvin klein", "tommy hilfiger", "guess", "desigual", "levi's",
  "levis", "ralph lauren", "hugo boss", "lacoste", "napapijri",
  "colmar", "timberland", "vans", "converse", "dr martens",
]);

const TYPO_SUBSTITUTIONS: Array<[RegExp, string]> = [
  [/\b(?:leggins|legins|legings|leggin)\b/gi, "leggings"],
  [/\b(?:calzamaglie)\b/gi, "calzamaglia"],
  [/\b(?:pantalonicini|pantalonicni|pantaloncino)\b/gi, "pantaloncini"],
  [/\b(?:under\s*armor|underarmour|underarmor)\b/gi, "under armour"],
  [/\b(?:newbalance|new\s+balnce)\b/gi, "new balance"],
  [/\b(?:lasportiva)\b/gi, "la sportiva"],
  [/\b(?:thenorthface)\b/gi, "the north face"],
  [/\b(?:adiddas|addidas|adidias)\b/gi, "adidas"],
  [/\b(?:asiks|asiscs|ascis)\b/gi, "asics"],
  [/\b(?:sauconi|sacony|saucing|sauconny)\b/gi, "saucony"],
  [/\b(?:salomom|salamon|salom)\b/gi, "salomon"],
  [/\b(?:hokaa|hoka\s+one(?:\s+one)?)\b/gi, "hoka"],
  [/\b(?:garmen|gamrin|garmn|garmmin|garim|gramin)\b/gi, "garmin"],
  [/\b(?:forunner|foreruner|fore\s*runner|forerun|forerunne)\b/gi, "forerunner"],
  [/\b(?:fennix|fenx|fēnix)\b/gi, "fenix"],
  [/\b(?:v[ií]voactive)\b/gi, "vivoactive"],
  [/\b(?:suunt|sunto)\b/gi, "suunto"],
  [/\b(?:coross)\b/gi, "coros"],
  [/\b(?:bullpadle|bulpadel)\b/gi, "bullpadel"],
  [/\b(?:babola)\b/gi, "babolat"],
  [/\b(?:patgonia)\b/gi, "patagonia"],
  [/\b(?:mizun)\b/gi, "mizuno"],
  [/\bfasc(?:ia|e|ie)\s+cardo\b/gi, "fascia cardio"],
  [/\banti\s+vento\b/gi, "antivento"],
  [/\banti\s+pioggia\b/gi, "antipioggia"],
  [/\bscalda\s+collo\b/gi, "scaldacollo"],
  [/\bk\s+way\b/gi, "k-way"],
  [/^mente(?=\s+)/gi, "mentre"],
  [/\b(?:alpha\s*fl[yie]+|alphafly+)\b/gi, "alphafly"],
  [/\b(?:vapor\s*fl[yie]+|vaporfly+)\b/gi, "vaporfly"],
  [/\b(?:ultra\s*fl[yie]+|ultrafly+)\b/gi, "ultrafly"],
  [/\b(?:streak\s*fl[yie]+|streakfly+)\b/gi, "streakfly"],
  [/\b(?:zom\s*fli|zoomfly|zomfly|zoom\s*fli)\b/gi, "zoom fly"],
  [/\b(?:pegas|pegsus|pegassus|pegasuss)\b/gi, "pegasus"],
  [/\b(?:ninbus|nimubs|nimbs)\b/gi, "nimbus"],
  [/\b(?:novabast|novablst|novbalast)\b/gi, "novablast"],
  [/\b(?:superbast|superblst)\b/gi, "superblast"],
  [/\b(?:cliftn|cliftoon)\b/gi, "clifton"],
  [/\b(?:glycerine|glicerin)\b/gi, "glycerin"],
  [/\b(?:cayano|kiano)\b/gi, "kayano"],
  [/\b(?:cumuls|cumullus)\b/gi, "cumulus"],
  [/\b(?:endorfin|endorphine)\b/gi, "endorphin"],
  [/\b(?:devate)\b/gi, "deviate"],
  [/\b(?:invincibl|invincibile|invinciblle)\b/gi, "invincible"],
  [/\b(?:vomerro)\b/gi, "vomero"],
  [/\b(?:speedgot|speed\s*got|speegoat)\b/gi, "speedgoat"],
  [/\b(?:speedcros|speed\s*cross)\b/gi, "speedcross"],
  [/\b(?:okley|oakly)\b/gi, "oakley"],
  [/\b(?:calceto)\b/gi, "calcetto"],
  [/\b(?:rachetta)\b/gi, "racchetta"],
  [/\b(?:rachette)\b/gi, "racchette"],
  [/\b(?:occhali)\b/gi, "occhiali"],
  [/\b(?:ochialini)\b/gi, "occhialini"],
  [/\b(?:giaca)\b/gi, "giacca"],
  [/\b(?:ciclocomputr)\b/gi, "ciclocomputer"],
  [/\b(?:tshirt)\b/gi, "t-shirt"],
];

export function normalizeQueryTypos(text: string): string {
  let res = (text ?? "").trim();
  for (const [pat, repl] of TYPO_SUBSTITUTIONS) {
    res = res.replace(pat, repl);
  }
  res = res.replace(
    /\b(?:garmin\s+forerunner|garmin|forerunner)\s*(165|265|965|55|255|955|570|970|70|170)\b(?!\s*(?:€|euro|eur|%|mm|g\b|gr\b|km|kg))/gi,
    (m: string, num: string, offset: number, full: string) => {
      const before = full.slice(Math.max(0, offset - 20), offset).toLowerCase();
      if (/\b(?:sotto|entro|fino|budget|prezzo|max|min|sui|circa|meno\s+di|pi[uù]\s+di|sopra|oltre)\s*(?:i|ai|di)?\s*$/i.test(before)) {
        return m;
      }
      return `garmin forerunner ${num}`;
    },
  );
  return res.replace(/\s+/g, " ").trim();
}

export function detectSubBrand(text: string): [string, string] | null {
  const low = normalizeQueryTypos(text).toLowerCase();
  if (!low) return null;
  const keys = Object.keys(SUB_BRAND_TO_PARENT).sort((a, b) => b.length - a.length);
  for (const k of keys) {
    if (k === "s/lab" || k === "s-lab") {
      if (/\bs[/\-]lab\b/i.test(low)) return SUB_BRAND_TO_PARENT[k];
    } else if (new RegExp(`\\b${escapeRegExp(k)}\\b`, "i").test(low)) {
      return SUB_BRAND_TO_PARENT[k];
    }
  }
  return null;
}

const NEGATION_LEAD_RE = "(?:\\b(?:non|tranne|esclus[oiae]?|eccetto|senza|no|not|except|excluding|without)(?:\\s+(?:le|il|la|lo|i|gli|di|da|su|marche|brand|negozi|store))*)";

function matchesOnBrand(text: string): boolean {
  const t = text.trim().toLowerCase();
  if (!t) return false;
  if (t === "on" || t === "on running" || t === "on-running") return true;
  // Block English prepositions ("on sale", "on road", "on track", "slip on", "pull on", etc.)
  const cleaned = t
    .replace(/\b(?:slip|pull|step|try|based|hands|run|running|ride)\s+on\b/gi, " ")
    .replace(/\bon\s+(?:sale|road|track|ice|snow|turf|clay|grass|court|demand|line|top|time|the|a|an|my|your)\b/gi, " ");
  if (!/\bon\b/.test(cleaned)) return false;
  // Match explicit On Running brand contexts including Italian "scarpe da corsa On", "On da uomo", "On Weather Jacket", "non On"
  return /\bon\s+(?:running|cloud\w*|roger|weather|performance|pace|core|club|active|lumos|uomo|donna|unisex|scarp[ae]|shoes?|magli[ae]|magliett[ae]|t[\s-]*shirt|giacc[ae]|jacket|pantalon|shorts?|tights?|leggings?|calz[ae]|canott[ae]|long[\s-]*sleeve|short[\s-]*sleeve|manic[ae]|trail|corsa|per|da|taglia|sotto|sopra|in\s+sconto)\b/i.test(cleaned) ||
    /\b(?:brand|marca|marchio|solo|di|non|tranne|esclus[oiae]?|corsa|running|trail|maratona|scarp[ae]|shoes?|magli[ae]|magliett[ae]|t[\s-]*shirt|long[\s-]*sleeve|short[\s-]*sleeve|manic[ae]\s+lung[ae]|manic[ae]\s+cort[ae]|giacc[ae]|jacket|pantaloncin[oi]|pantalon[ie]|shorts?|leggings?|tights?|calz[ae]|canott[ae]|felp[ae]|zain[oi]|cappellin[oi]|abbigliamento)\s+on\b/i.test(cleaned);
}

function matchesScarpaBrand(text: string): boolean {
  return /\b(?:marca\s+scarpa|brand\s+scarpa|marchio\s+scarpa|scarpa\s+(?:ribelle|spin|golden\s*gate|rush|mojito|mescalito|zodiac|maestrale|rapid|drago|instinct|boostic|vapor|marmolada|alien))\b/i.test(text);
}

function matchesEliteBrand(text: string): boolean {
  return /\b(?:brand\s+elite|marca\s+elite|elite\s+(?:suito|direto|justo|tuo|qubo|arion|avanti|fly|custom\s*race|rull[oi]|trainer|borracc|portaborracc)|rull[oi]\s+elite)\b/i.test(text);
}

export function canonicalizeBrandName(raw: string): string {
  const low = raw.trim().toLowerCase();
  if (BRAND_CANONICAL_ALIASES[low]) return BRAND_CANONICAL_ALIASES[low];
  const found = KNOWN_BRANDS.find((b) => b.toLowerCase() === low);
  return found ?? raw.trim();
}

function matchesBrandInText(bLow: string, text: string): boolean {
  if (bLow === "on") return matchesOnBrand(text);
  if (bLow === "scarpa") return matchesScarpaBrand(text);
  if (bLow === "elite") return matchesEliteBrand(text);
  if (bLow === "head") {
    const cleaned = text.replace(/\b(?:fox\s+head|head\s*band|head\s*lamp|head\s+to\s+toe)\b/gi, " ");
    return brandWordRegex("head", "i").test(cleaned);
  }
  if (bLow === "smith") {
    const cleaned = text.replace(/\bstan\s+smith\b/gi, " ");
    return brandWordRegex("smith", "i").test(cleaned);
  }
  if (bLow === "scott") {
    const cleaned = text.replace(/\btravis\s+scott\b/gi, " ");
    return brandWordRegex("scott", "i").test(cleaned);
  }
  if (bLow === "brooks") {
    const cleaned = text.replace(/\bbrooks\s+england\b/gi, " ");
    return brandWordRegex("brooks", "i").test(cleaned);
  }
  if (bLow === "361") {
    return /\b361\s*(?:°|degrees)\b/i.test(text) || /\b(?:brand|marca)\s+361\b/i.test(text);
  }
  if (bLow === "peak") {
    if (/\b(?:lone\s+peak|9\s+peak|5\s+peak|peak\s+pro|peak\s+performance)\b/i.test(text) && !/\b(?:marca|brand)\s+peak\b/i.test(text)) {
      return false;
    }
    return /\b(?:marca|brand)\s+peak\b|\bpeak\s+(?:taichi|flash|lou\s*williams|aw|monster|basket)\b/i.test(text);
  }
  if (bLow === "arena") {
    return /\b(?:marca|brand)\s+arena\b|\barena\s+(?:nuoto|swim|cobra|tracks|air|costume|occhialin|cuffia|piscina|fast|powerskin|team|python|swipe)\b|\b(?:occhialin[oi]|costum[ei]|cuffi[ae]|nuoto|piscina)\b.*\barena\b/i.test(text);
  }
  if (bLow === "instinct trail") {
    return /\binstinct\s+trail\b/i.test(text) && !/\bgarmin\b/i.test(text);
  }
  if (bLow === "cube" || bLow === "giant" || bLow === "craft" || bLow === "buff") {
    if (bLow === "giant" && !/\b(?:bici|bike|mtb|ciclismo|strada|gravel|tcr|defy|propel|anthem|trance|reign)\b/i.test(text)) {
      return /\b(?:marca|brand)\s+giant\b/i.test(text);
    }
    if (bLow === "cube" && !/\b(?:bici|bike|mtb|ciclismo|strada|gravel|agree|litening|attain|stereo|reaction|aim)\b/i.test(text)) {
      return /\b(?:marca|brand)\s+cube\b/i.test(text);
    }
  }
  if (bLow === "polar") {
    if (/\b(?:polar\s+skate|fleece|pile|polar[\s/-]+(?:blue|white|grey|gray|green|black|red|pink))\b/i.test(text) && !/\b(?:orologi|smartwatch|watch|cardio|h10|h9|vantage|pacer|grit|ignite|unite)\b/i.test(text)) {
      return false;
    }
  }
  return brandWordRegex(bLow, "i").test(text);
}

const FEATURE_NEGATION_HEAD_RE = /^(?:gore[\s-]*tex|gtx|impermeabil[ei]|waterproof|piastra(?:\s+in\s+carbonio)?|carbonio|carbon|cappuccio|hood|hoodie|lacci|laces|fascia|tasch[ea]|termic[aoei]|fodera|liner|membrana|ammortizz|drop|zip|manich[ea]|collo|spalline|sconto|spedizione|limiti?)\b/i;
const CONTRASTIVE_SPLIT_RE = /\b(?:ma|per[oò]|invece|piuttosto|bens[iì]|preferisco|solo\s+su|solo\s+da)\b/i;

export function extractExcludedBrands(text: string): string[] {
  const norm = normalizeQueryTypos(text).toLowerCase();
  if (!norm) return [];
  const excluded: string[] = [];
  // Match negated spans like "non nike", "tranne nike e adidas", "escluso brooks o asics"
  // Stop at contrastive cues ("non nike ma adidas") and skip feature negations ("senza gore-tex Salomon")!
  const negSpanRe = /\b(?:non|tranne|esclus[oiae]?|eccetto|senza|no|not|except|excluding|without)\s+([^,.?!;]+)/gi;
  let m: RegExpExecArray | null;
  while ((m = negSpanRe.exec(norm)) !== null) {
    const rawClause = m[1].split(CONTRASTIVE_SPLIT_RE)[0].trim();
    if (!rawClause) continue;
    // Strip optional prepositions ("su", "da", "di", "marca", "brand") to inspect direct target
    const leadStripped = rawClause.replace(/^(?:(?:le|il|la|lo|i|gli|di|da|su|marche|brand|marchio|marchi)\s+)+/i, "");
    if (FEATURE_NEGATION_HEAD_RE.test(leadStripped)) continue;
    const span = leadStripped.split(/\s+/).slice(0, 6).join(" ");
    for (const b of KNOWN_BRANDS) {
      const bLow = b.toLowerCase();
      // For "senza/non", only match when the brand is at the start of the negated clause or chained via e/o/,
      const directLeadMatch = matchesBrandInText(bLow, span) && (
        brandWordRegex(bLow, "i").test(leadStripped.split(/\s+/).slice(0, 3).join(" ")) ||
        /\b(?:e|ed|o|od|n[eé]|,)\s+/i.test(span)
      );
      if (directLeadMatch) {
        const canon = canonicalizeBrandName(b);
        if (!excluded.includes(canon)) excluded.push(canon);
      }
    }
  }
  return excluded;
}

function stripNegatedBrandMentions(norm: string, excludedBrands: string[]): string {
  if (excludedBrands.length === 0) return norm;
  let out = norm;
  for (const b of excludedBrands) {
    const bEsc = escapeRegExp(b.toLowerCase());
    out = out.replace(new RegExp(`${NEGATION_LEAD_RE}(?:\\s+(?:e|ed|o|od|n[eé]|,))?\\s+${bEsc}(?![a-z0-9àèéìòù])`, "gi"), " ");
    out = out.replace(brandWordRegex(b.toLowerCase(), "gi"), (match, offset) => {
      const before = out.slice(Math.max(0, offset - 35), offset);
      // Do NOT strip if a contrastive conjunction separates the negation from this mention ("non nike ma adidas")
      const afterNeg = before.match(/\b(?:non|tranne|esclus[oiae]?|eccetto|senza|n[eé])\b([^]*)$/i);
      if (afterNeg && !CONTRASTIVE_SPLIT_RE.test(afterNeg[1])) return " ";
      return match;
    });
  }
  return out;
}

export function stripStorePrepositionPhrases(
  text: string,
  extraStores?: Array<{ id: string; label: string }>,
): string {
  let out = text;
  const allStores = buildAllStoreEntries(extraStores);
  for (const bs of STORE_CONTEXT_BRAND_STORES) {
    out = out.replace(new RegExp(bs.cueRegex.source, "gi"), " ");
  }
  for (const st of allStores) {
    out = out.replace(
      new RegExp(`\\b(?:sul\\s+sito(?:\\s+di)?|sullo\\s+store(?:\\s+di)?|nel\\s+negozio(?:\\s+di)?|negozio|store|shop|solo\\s+su|su|da|in|negli|nel)\\s+${st.regex.source}`, "gi"),
      " ",
    );
  }
  return out.replace(/\s+/g, " ").trim();
}

export function extractAllBrands(text: string): string[] {
  const rawNorm = normalizeQueryTypos(text).toLowerCase();
  const excluded = extractExcludedBrands(rawNorm);
  const norm = stripStorePrepositionPhrases(stripNegatedBrandMentions(rawNorm, excluded));
  const excludedLow = new Set(excluded.map((b) => b.toLowerCase()));
  const found: string[] = [];
  const push = (b: string) => {
    const canon = canonicalizeBrandName(b);
    if (!excludedLow.has(canon.toLowerCase()) && !found.includes(canon)) found.push(canon);
  };
  for (const [alias, canon] of Object.entries(BRAND_CANONICAL_ALIASES)) {
    if (alias.length >= 2 && !excludedLow.has(canon.toLowerCase()) && brandWordRegex(alias, "i").test(norm)) {
      push(canon);
    }
  }
  for (const b of KNOWN_BRANDS) {
    const bLow = b.toLowerCase();
    if (excludedLow.has(bLow)) continue;
    if (matchesBrandInText(bLow, norm)) {
      push(b);
    }
  }
  const sub = detectSubBrand(norm);
  if (sub) push(sub[0]);
  return found;
}

export function extractBrand(text: string, fallback?: string | null): string | null {
  const rawNorm = normalizeQueryTypos(text).toLowerCase();
  const excluded = extractExcludedBrands(rawNorm);
  const norm = stripStorePrepositionPhrases(stripNegatedBrandMentions(rawNorm, excluded));
  const excludedLow = new Set(excluded.map((b) => b.toLowerCase()));
  for (const [alias, canon] of Object.entries(BRAND_CANONICAL_ALIASES)) {
    if (alias.length >= 2 && !excludedLow.has(canon.toLowerCase()) && brandWordRegex(alias, "i").test(norm)) {
      return canon;
    }
  }
  for (const b of KNOWN_BRANDS) {
    const bLow = b.toLowerCase();
    if (excludedLow.has(bLow)) continue;
    if (matchesBrandInText(bLow, norm)) return canonicalizeBrandName(b);
  }
  const sub = detectSubBrand(norm);
  if (sub && !excludedLow.has(sub[0].toLowerCase())) return canonicalizeBrandName(sub[0]);
  return fallback ?? null;
}

export function escapeRegExp(s: string): string {
  return s.replace(/[.*+?^${}()|[\]\\]/g, "\\$&");
}

export const GENERIC_ENTITY_STOPWORDS = new Set([
  // Italian/English articles, articulated prepositions, pronouns, demonstratives & connectors
  "il", "lo", "la", "i", "gli", "le", "li", "un", "una", "uno",
  "di", "del", "dello", "della", "dei", "degli", "delle", "dell",
  "a", "al", "allo", "alla", "ai", "agli", "alle", "all",
  "da", "dal", "dallo", "dalla", "dai", "dagli", "dalle", "dall",
  "in", "nel", "nello", "nella", "nei", "negli", "nelle", "nell",
  "con", "col", "coi", "su", "sul", "sullo", "sulla", "sui", "sugli", "sulle", "sull",
  "per", "tra", "fra", "verso", "presso", "e", "o", "ed", "od", "ma", "pero", "però", "bensi", "bensì", "anzi",
  "mi", "ti", "ci", "vi", "si", "me", "te", "se", "io", "tu", "lui", "lei", "noi", "voi", "loro",
  "mio", "mia", "miei", "mie", "tuo", "tua", "tuoi", "tue", "suo", "sua", "suoi", "sue", "nostro", "nostra",
  "questo", "questa", "questi", "queste", "quello", "quella", "quelli", "quelle", "quel", "quell",
  "qualcosa", "qualcuno", "alcuni", "alcune", "qualche", "ogni", "nessuno", "nessuna", "entrambi", "entrambe", "qualsiasi", "nulla", "niente", "tutto",
  "stesso", "stessa", "stessi", "stesse", "qual", "cos",
  "the", "of", "to", "from", "for", "with", "without", "and", "or", "on", "at", "by", "all", "any", "more", "other", "others", "same", "new",
  // Conversational search verbs, wear/fit verbs, questions & adverbs
  "indosso", "indossa", "indossi", "indossare", "porto", "porta", "porti", "portare", "calzo", "calza", "calzano", "calzare", "calzi",
  "uso", "usa", "usi", "usare", "corro", "corri", "corre", "faccio", "fai", "fa", "fare", "ho", "hai", "ha", "abbia", "abbiano",
  "preferisco", "preferisci", "preferirei", "piace", "piacciono", "preparo", "prepari", "preparare", "prepararmi", "preparazione",
  "alleno", "alleni", "allenarmi", "allenare", "vado", "vai", "va", "andare", "cerchi", "trovi", "penso", "provo", "provare",
  "vesto", "vesti", "veste", "vestono", "vestire", "misuro", "pesa", "pesano", "pesare", "peso",
  "cerca", "cercami", "trova", "trovami", "cerco", "cercando", "vorrei", "voglio", "cercherei", "avrei", "bisogno",
  "mostra", "mostrami", "mostrane", "mostramene", "mostrameli", "mostramele", "mostrarmi",
  "fammi", "fammene", "fammeli", "fammele", "dammi", "dammene", "dimmi", "vedi", "vedere", "guarda", "guardare", "filtra",
  "scegliere", "scelgo", "sceglieresti", "prendere", "comprare", "acquistare",
  "consiglia", "consigliami", "consiglio", "consigli", "consigliato", "consigliata", "consigliati", "consigliate",
  "migliori", "migliore", "miglior", "meglio", "peggio", "piuttosto",
  "best", "good", "buona", "buone", "buono", "buoni", "ottimo", "ottima", "ottimi", "ottime", "valide", "valido", "validi", "valida",
  "quale", "quali", "come", "cosa", "che", "chi", "dove", "quando", "perche", "perché", "quanto", "quanti", "quante",
  "sono", "sei", "siamo", "stai", "stanno", "vanno", "bene", "posso", "puoi", "potresti", "sapresti", "devo", "dovrei",
  "solo", "soltanto", "unicamente", "esclusivamente", "anche", "altri", "altre", "altro", "altra",
  "mentre", "invece", "quindi", "allora", "sempre", "ancora", "magari", "possibilmente", "preferibilmente", "eventualmente",
  "comunque", "oppure", "altrimenti", "proprio", "davvero", "molto", "poco", "tanto", "abbastanza", "troppo", "quasi",
  "specifico", "specifica", "specifici", "specifiche", "particolare", "particolari", "apposito", "apposita", "appositi", "apposite",
  "dedicato", "dedicata", "dedicati", "dedicate",
  "nuove", "nuova", "nuovo", "nuovi", "versione", "versioni", "prima", "primo", "primi", "prime", "seconda", "secondo", "solito", "solita", "abituale", "abituali",
  "alternativa", "alternative", "opzioni", "opzione", "esempi", "esempio", "modelli", "modello",
  "prodotto", "prodotti", "articolo", "articoli", "capo", "capi", "variante", "varianti", "paio", "paia", "pezzo", "pezzi",
  "dura", "durano", "durare", "durata",
  "tiene", "tengono", "protegge", "proteggono", "funziona", "funzionano",
  "conviene", "convengono", "serve", "servono", "esiste", "esistono", "hanno",
  // Brand / category / filter / reset / price / discount / sort filler words
  "brand", "brands", "marca", "marche", "marchio", "marchi", "genere", "generi", "colore", "colori", "colorazione", "colorazioni", "tinta",
  "categoria", "categorie", "tipo", "tipi", "linea", "linee", "serie", "gamma",
  "offerta", "offerte", "prezzo", "prezzi", "costo", "costi", "costa", "costano", "costare", "spesa", "spendere", "risparmiare", "risparmio",
  "sconto", "sconti", "scontato", "scontata", "scontati", "scontate", "saldo", "saldi", "promo", "promozione", "affare", "affari", "occasione", "occasioni",
  "ribasso", "ribassi", "ribassato", "ribassata", "ribassati", "ribassate",
  "minore", "minori", "maggiore", "maggiori", "inferiore", "inferiori", "superiore", "superiori",
  "elevato", "elevata", "elevati", "elevate", "forte", "forti", "grande", "grandi", "importante", "importanti", "interessante", "interessanti",
  "accessibile", "accessibili", "conveniente", "convenienti", "ridotto", "ridotta", "ridotti", "ridotte", "contenuto", "contenuta", "contenuti", "contenute",
  "economiche", "economici", "economico", "economica", "costose", "costosi", "costoso", "costosa", "care", "cari", "caro", "cara",
  "cheap", "cheapest", "lowest", "highest", "price", "prices", "discount", "discounts", "sale", "sales", "deal", "deals", "entry", "base",
  "sotto", "sopra", "meno", "piu", "più", "fino", "max", "min", "massimo", "minimo", "entro", "oltre", "almeno", "circa", "intorno", "attorno",
  "budget", "euro", "eur", "taglia", "taglie", "numero", "numeri", "misura", "misure", "size", "sizes", "eu", "us", "uk",
  "uomo", "uomini", "maschile", "maschili", "donna", "donne", "femminile", "femminili", "unisex", "men", "mens", "man", "women", "womens", "woman", "wmns",
  "ragazzo", "ragazza", "bambino", "bambini", "adulto", "adulti", "junior", "kids", "kid", "xs", "sm", "md", "lg", "xl", "xxl",
  "negozi", "negozio", "online", "confronta", "confronto", "differenza", "differenze", "vs", "versus",
  "rimuovi", "togli", "elimina", "azzera", "reset", "senza", "limite", "limiti", "filtro", "filtri",
  "tutti", "tutte", "tutto", "qualsiasi", "spedizione", "consegna", "gratuita", "gratis", "free", "shipping", "spese", "includi", "includendo", "pagamento",
  "esclusione", "esclusioni", "escludi", "escludendo", "evita", "evitando",
  "ordine", "ordinamento", "ordina", "ordinate", "ordinati", "ordinato", "ordinata", "crescente", "decrescente", "rilevanza",
  "cisalfa", "decathlon", "alltricks", "deporvillage", "misterrunning", "top4running",
  "maxisport", "sportspecialist", "tradeinn", "nencini", "intersport", "nonsolosport",
  "runningwarehouse", "sportler", "sportit", "bshopzone", "basketballstore",
  "mistertennis", "oliunid", "athletic", "animasportiva", "pennenteoutdoor",
  "pennente", "space23", "promstore", "padelproshop",
  "store", "sito", "siti", "under", "below", "over", "above",
  // Sport & activity context words
  "running", "run", "runs", "corsa", "correre", "trail", "allenamento", "allenamenti", "palestra", "fitness", "workout", "training", "gym",
  "sport", "sportivo", "sportiva", "sportivi", "sportive", "gara", "gare", "maratona", "mezza", "10k", "5k", "21k", "42k",
  "strada", "asfalto", "sterrato", "montagna", "sentieri", "sentiero", "bosco", "pista", "campo", "indoor", "outdoor", "road",
  "principiante", "principianti", "iniziare", "intermedio", "avanzato", "livello", "runner", "runners", "amatoriale", "amatoriali", "professionale", "professionali",
  "ammortizzata", "ammortizzate", "ammortizzato", "ammortizzati", "ammortizzamento", "morbida", "morbide", "morbido", "morbidi", "comoda", "comode", "comodo", "comodi",
  "reattiva", "reattive", "reattivo", "reattivi", "veloce", "veloci", "leggera", "leggere", "leggero", "leggeri", "stabile", "stabili",
  "traspirante", "traspiranti", "impermeabile", "impermeabili", "antipioggia", "pioggia", "waterproof",
  "termica", "termiche", "termico", "termici", "invernale", "invernali", "estivo", "estiva", "estivi", "estive", "freddo", "caldo", "stagione", "autunno", "primavera", "estate", "inverno",
  "bucato", "bucata", "bucati", "bucate", "traforato", "traforata", "traforati", "traforate", "forato", "forata", "forati", "forate", "mesh",
  "bolla", "bolle", "buco", "buchi", "davanti", "dietro", "torcia", "mascherina", "rotella", "filo", "pod", "pods",
  "bacchetta", "bacchette", "virale", "tiktok", "instagram", "rete", "retina", "lente", "lenti", "lacci", "cassa", "vetro", "pannello", "cuciture",
  "elastico", "elastica", "elastici", "elastiche", "aderente", "aderenti",
  "gtx", "gore", "tex", "carbonio", "piastra", "pronazione", "pronatori", "neutro", "neutra", "supporto",
  "ginocchia", "schiena", "fascite", "peso", "chili", "kg", "km", "tasche", "tasca", "zip", "half",
  "hyrox", "crossfit", "pesi", "sollevamento", "funzionale", "funzionali", "triathlon", "ciclismo", "bici", "bicicletta",
  "calcio", "calcetto", "futsal", "tennis", "padel", "basket", "pallacanestro", "pallavolo", "volley",
  "nuoto", "nuotare", "piscina", "sci", "snowboard", "trekking", "hiking", "camminata",
  // Generic product-category nouns (singular & plural)
  "scarpa", "scarpe", "shoe", "shoes", "sneaker", "sneakers", "calzature", "calzatura", "scarpini", "scarpino", "scarponi", "scarpone",
  "leggings", "legging", "leggins", "tights", "tight", "calzamaglia", "calzamaglie", "fuseaux", "pantacollant", "collant",
  "pantaloncini", "pantaloncino", "shorts", "short", "ciclisti", "bermuda", "sprinter",
  "pantaloni", "pantalone", "pants", "joggers", "jogger",
  "maglia", "maglie", "maglietta", "magliette", "t-shirt", "shirt", "shirts", "tee", "top", "tops",
  "manica", "maniche", "lunga", "lunghe", "corta", "corte", "long", "sleeve", "sleeves", "longsleeve",
  "canotta", "canotte", "canottiera", "canottiere", "singlet", "tank", "smanicato", "smanicata", "smanicati", "smanicate", "sleeveless",
  "felpa", "felpe", "hoodie", "giacca", "giacche", "jacket", "jackets", "antivento", "windbreaker", "kway", "guscio",
  "calze", "calza", "calzini", "calzino", "calzettoni", "calzettone", "socks", "sock",
  "cappellino", "cappellini", "cappello", "cappelli", "berretto", "berretti", "visiera", "visiere", "scaldacollo", "scaldacolli", "guanto", "guanti", "casco", "caschi",
  "abbigliamento", "completo", "kit",
  "orologio", "orologi", "smartwatch", "sportwatch", "watch", "gps", "ciclocomputer", "computer", "cinturino", "cinturini",
  "fascia", "fasce", "cardio", "cardiofrequenzimetro", "cardiofrequenzimetri", "sensore", "sensori", "toracica", "toraciche", "toracico", "toracici", "frequenza", "cardiaca", "battito", "battiti",
  "occhiale", "occhiali", "occhialino", "occhialini", "goggles", "maschera", "maschere", "costume", "costumi", "cuffia", "cuffie", "pinna", "pinne", "slip", "boxer",
  "zaino", "zaini", "gilet", "borraccia", "borracce", "flask", "idratazione",
  "racchetta", "racchette", "pala", "rullo", "rulli", "gel", "barretta", "barrette", "integratore", "integratori",
  // Descriptive / biomechanical / condition adjectives (never specific model names!)
  "delicata", "delicate", "delicato", "delicati", "sensibile", "sensibili", "pesante", "pesanti",
  "quotidiana", "quotidiane", "quotidiano", "quotidiani", "protettiva", "protettive", "protettivo", "protettivi",
  "ideale", "ideali", "perfetta", "perfette", "perfetto", "perfetti", "adatta", "adatte", "adatto", "adatti",
  "dolore", "dolori", "articolazione", "articolazioni", "tendinite", "tallonite", "plantare", "pianta", "larga", "largo", "larghi", "larghe",
  "stretta", "stretto", "stretti", "strette", "piatto", "piatti", "appoggio", "esigenze",
  "normale", "normali", "regolare", "regolari", "ritmo", "ritmi", "passo", "chilometri", "chilometro", "settimana", "settimanale", "volte", "volta",
  "piede", "piedi", "tallone", "tacco", "avampiede", "mesopiede", "arco", "collo", "supinatore", "supinatori", "supinazione",
  "appoggia", "appoggiare", "appoggiano", "appoggio", "poggia", "atterra", "atterrare", "atterraggio", "falcata", "rullata", "spinge", "spinta",
  "pronatore", "pronatori", "iperpronatore", "iperpronazione", "sovrappeso", "ripetute", "ripetuta", "lenti", "lento",
  "lunghi", "lungo", "medi", "medio", "media", "progressivo", "progressivi", "recupero", "rigenerante", "rigeneranti", "tapis", "roulant",
  "intera", "tuttofare", "versatile", "versatili", "performante", "performanti", "competitiva", "competitivi", "competitivo",
  "amatore", "amatori", "agonista", "agonisti", "record", "personale", "pb",
  "controllo", "potenza", "bilanciata", "bilanciato", "rotonda", "diamante", "lacrima", "ibrida", "ibrido", "ibride", "maneggevole",
  "leggerezza", "ammortizzazione", "reattivita", "stabilita", "aderenza", "grip", "drop", "schiuma", "suola", "tomaia",
  "punta", "mescola", "battistrada", "drenaggio", "ventilazione", "comfort",
  // Colors
  "nero", "nera", "neri", "nere", "bianco", "bianca", "bianchi", "bianche", "blu", "azzurro", "azzurra", "azzurri", "azzurre",
  "rosso", "rossa", "rossi", "rosse", "verde", "verdi", "grigio", "grigia", "grigi", "grigie",
  "giallo", "gialla", "gialli", "gialle", "arancione", "arancioni", "rosa", "viola", "marrone", "marroni", "beige",
  "black", "white", "blue", "red", "green", "grey", "gray", "yellow", "orange", "pink", "purple", "brown",
  "lungo", "lunghi", "corto", "corti", "alto", "alta", "alti", "alte", "basso", "bassa", "bassi", "basse",
  "compressione", "compression", "tecnica", "tecnico", "tecnici", "tecniche", "pro",
  "non", "tranne", "escluso", "esclusa", "esclusi", "escluse", "eccetto", "ne", "né",
  "carbon", "cappuccio",
  // Surface, terrain, nutrition & smart-device modifiers (never specific SKU/model tokens!)
  "sintetico", "sintetica", "sintetici", "sintetiche", "erba", "naturale", "artificiale", "terreno", "terreni", "campi",
  "terra", "battuta", "cemento", "argilla", "parquet", "palazzetto", "compatto", "bagnato", "asciutto",
  "fango", "ghiaia", "roccia", "pietra", "sabbia", "neve", "ghiaccio",
  "orientata", "orientato", "orientati", "orientate", "studiata", "studiato", "progettata", "progettato",
  "pensata", "pensato", "dedicata", "dedicato", "specifica", "specifico", "specifiche", "specifici",
  "esperto", "esperta", "esperti", "esperte", "precisione", "maneggevolezza", "versatilita", "versatilità",
  "gore-tex", "goretex",
  "energetico", "energetici", "energetica", "energetiche", "isotonico", "isotonici", "isotonica",
  "spesso", "sempre", "molto", "parecchio", "tanto", "abbastanza", "davvero", "veramente",
  "soffro", "accuso", "avverto", "fastidio", "fastidi",
  "smart", "interattivo", "interattivi", "magnetico", "pieghevole", "packable", "regalo", "idea", "rapporto", "qualita",
  // Descriptive feature / anatomy / usage modifiers (never SKU/model names!)
  "caviglia", "telefono", "smartphone", "cellulare", "tasca", "tasche", "offline", "mappe", "mappa",
  "batteria", "autonomia", "durata", "lunga", "squat", "fare", "palestra", "gym", "camminare", "giorno",
  "tutto", "tutta", "conduzione", "ossea", "ciabatte", "reggiseno", "sostegno", "borraccia", "termica",
  "litri", "litro", "meno", "care", "caro", "cari", "cara", "tipo", "simili", "simile",
  "alternativa", "alternative", "posto", "crossfit", "allenamento", "lavoro", "sportivo", "sportiva",
  "corsa", "rossa", "terra", "post", "recupero", "ciclismo",
]);

export function sanitizeEntityTokens(tokens: string[], brand?: string | null): string[] {
  const brandToks = new Set<string>();
  const subKeys = new Set(Object.keys(SUB_BRAND_TO_PARENT));
  if (brand) {
    for (const bt of brand.toLowerCase().match(/[a-z0-9]+/g) ?? []) {
      if (bt !== "the" && !subKeys.has(bt)) brandToks.add(bt);
    }
  }
  const out: string[] = [];
  for (const raw of tokens) {
    const tok = normalizeQueryTypos(String(raw ?? ""))
      .toLowerCase()
      .normalize("NFD")
      .replace(/[\u0300-\u036f]/g, "")
      .trim();
    if (!tok) continue;
    if (tok.length < 2 && !/^\d+$/.test(tok)) continue;
    if (GENERIC_ENTITY_STOPWORDS.has(tok) || brandToks.has(tok)) continue;
    if (!out.includes(tok)) out.push(tok);
  }
  return out;
}

export interface KnownStoreEntry {
  id: string;
  label: string;
  regex: RegExp;
}

export const KNOWN_STORES: KnownStoreEntry[] = [
  { id: "cisalfa", label: "Cisalfa Sport", regex: /\b(?:cisalfa(?:\s+sport)?)\b/i },
  { id: "decathlon", label: "Decathlon", regex: /\b(?:decathlon)\b/i },
  { id: "alltricks", label: "Alltricks", regex: /\b(?:alltricks)\b/i },
  { id: "misterrunning", label: "Mister Running", regex: /\b(?:mister[\s_-]*running|misterrunning)\b/i },
  { id: "deporvillage", label: "Deporvillage", regex: /\b(?:deporvillage)\b/i },
  { id: "top4running", label: "Top4Running", regex: /\b(?:top[\s_-]*4[\s_-]*running|top4running)\b/i },
  { id: "maxisport", label: "Maxi Sport", regex: /\b(?:maxi[\s_-]*sport|maxisport)\b/i },
  { id: "df_sportspecialist", label: "DF Sport Specialist", regex: /\b(?:df[\s_-]*sport(?:[\s_-]*specialist)?|sport[\s_-]*specialist)\b/i },
  { id: "tradeinn", label: "Tradeinn", regex: /\b(?:tradeinn|runnerinn|trekkinn|bikeinn|smashinn|goalinn|snowinn|swiminn|traininn|dressinn|waveinn|xtremeinn)\b/i },
  { id: "nencini", label: "Nencini Sport", regex: /\b(?:nencini(?:[\s_-]+sport)?)\b/i },
  { id: "intersport", label: "Intersport", regex: /\b(?:intersport(?:[\s_-]+italia)?)\b/i },
  { id: "nonsolosport", label: "NonSoloSport", regex: /\b(?:non[\s_-]*solo[\s_-]*sport|nonsolosport)\b/i },
  { id: "runningwarehouse", label: "Running Warehouse", regex: /\b(?:running[\s_-]*warehouse(?:\s+europe)?|runningwarehouse)\b/i },
  { id: "sportler", label: "Sportler", regex: /\b(?:sportler)\b/i },
  { id: "sportit", label: "SportIT", regex: /\b(?:sportit|sport[\s_-]+it(?=\s|$|[,.?!;]))\b/i },
  { id: "tennis_point", label: "Tennis-Point", regex: /\b(?:tennis[\s_-]*point)\b/i },
  { id: "bshopzone", label: "Bshopzone", regex: /\b(?:bshopzone)\b/i },
  { id: "basketballstore", label: "Basketball Store", regex: /\b(?:basketball[\s_-]*store|basketballstore)\b/i },
  { id: "solebox", label: "Solebox", regex: /\b(?:solebox)\b/i },
  { id: "footpatrol", label: "Footpatrol", regex: /\b(?:footpatrol|foot[\s_-]*patrol)\b/i },
  { id: "bstn", label: "BSTN", regex: /\b(?:bstn)\b/i },
  { id: "all4cycling", label: "All4cycling", regex: /\b(?:all[\s_-]*4[\s_-]*cycling|all4cycling)\b/i },
  { id: "evolutionbikes", label: "Evolution Bikes", regex: /\b(?:evolution[\s_-]*bikes?|evolutionbikes)\b/i },
  { id: "irun", label: "i-Run", regex: /\b(?:i[\s_-]+run|irun)\b/i },
  { id: "mistertennis", label: "Mister Tennis", regex: /\b(?:mister[\s_-]*tennis|mistertennis)\b/i },
  { id: "oliunid", label: "Oliunìd", regex: /\b(?:oliun[iì]d)\b/i },
  { id: "athletic", label: "Athletic Milano", regex: /\b(?:athletic(?:\s+milano)?)\b/i },
  { id: "animasportiva", label: "Anima Sportiva", regex: /\b(?:anima[\s_-]*sportiva|animasportiva)\b/i },
  { id: "pennenteoutdoor", label: "Pennente Outdoor", regex: /\b(?:pennente(?:[\s_-]*outdoor)?|pennenteoutdoor)\b/i },
  { id: "space23", label: "Space23", regex: /\b(?:space[\s_-]*23|space23)\b/i },
  { id: "promstore", label: "Pro-M Store", regex: /\b(?:pro[\s_-]*m(?:[\s_-]*store)?|promstore)\b/i },
  { id: "padelproshop", label: "PadelPROShop", regex: /\b(?:padel[\s_-]*pro[\s_-]*shop|padelproshop)\b/i },
];

// Official brand storefronts (only matched with explicit store cues like "su nike.com", "sullo store adidas")
const STORE_CONTEXT_BRAND_STORES: Array<{ id: string; label: string; cueRegex: RegExp; domainRegex: RegExp }> = [
  {
    id: "nike",
    label: "Nike",
    cueRegex: /\b(?:sullo\s+store|sul\s+sito(?:\s+ufficiale)?|nel\s+negozio|negozio|store|shop)\s+(?:di\s+|ufficiale\s+)?nike(?:\.(?:com|it))?\b|\bnike\.(?:com|it)\b/i,
    domainRegex: /\bnike\.(?:com|it)\b/i,
  },
  {
    id: "adidas",
    label: "Adidas",
    cueRegex: /\b(?:sullo\s+store|sul\s+sito(?:\s+ufficiale)?|nel\s+negozio|negozio|store|shop)\s+(?:di\s+|ufficiale\s+)?adidas(?:\.(?:com|it))?\b|\badidas\.(?:com|it)\b/i,
    domainRegex: /\badidas\.(?:com|it)\b/i,
  },
  {
    id: "puma",
    label: "Puma",
    cueRegex: /\b(?:sullo\s+store|sul\s+sito(?:\s+ufficiale)?|nel\s+negozio|negozio|store|shop)\s+(?:di\s+|ufficiale\s+)?puma(?:\.(?:com|it))?\b|\bpuma\.(?:com|it)\b/i,
    domainRegex: /\bpuma\.(?:com|it)\b/i,
  },
];

function buildAllStoreEntries(extraStores?: Array<{ id: string; label: string }>): KnownStoreEntry[] {
  if (!extraStores || extraStores.length === 0) return KNOWN_STORES;
  const seen = new Set(KNOWN_STORES.map((s) => s.id.toLowerCase()));
  const out = [...KNOWN_STORES];
  for (const es of extraStores) {
    const idLow = (es.id ?? "").trim().toLowerCase();
    const lbl = (es.label ?? "").trim();
    if (!idLow || !lbl || seen.has(idLow)) continue;
    // Skip official brand stores from bare matching
    if (STORE_CONTEXT_BRAND_STORES.some((b) => b.id === idLow)) continue;
    seen.add(idLow);
    const idEsc = escapeRegExp(idLow).replace(/_/g, "[\\s_-]*");
    const lblEsc = escapeRegExp(lbl.toLowerCase()).replace(/\s+/g, "[\\s_-]+");
    out.push({ id: idLow, label: lbl, regex: new RegExp(`\\b(?:${lblEsc}|${idEsc})\\b`, "i") });
  }
  return out;
}

export function resolveStoreById(
  storeId: string | null | undefined,
  extraStores?: Array<{ id: string; label: string }>,
): { id: string; label: string } | null {
  const low = (storeId ?? "").trim().toLowerCase();
  if (!low) return null;
  const hit = KNOWN_STORES.find((s) => s.id.toLowerCase() === low);
  if (hit) return { id: hit.id, label: hit.label };
  const brandHit = STORE_CONTEXT_BRAND_STORES.find((s) => s.id === low);
  if (brandHit) return { id: brandHit.id, label: brandHit.label };
  if (extraStores) {
    const dynHit = extraStores.find((s) => s.id.toLowerCase() === low);
    if (dynHit) return { id: dynHit.id, label: dynHit.label };
  }
  return extractStoreFilter(low, extraStores);
}

export function extractExcludedStores(
  text: string,
  extraStores?: Array<{ id: string; label: string }>,
): Array<{ id: string; label: string }> {
  const low = (text ?? "").toLowerCase();
  if (!low.trim()) return [];
  const allStores = buildAllStoreEntries(extraStores);
  const excluded: Array<{ id: string; label: string }> = [];
  const negSpanRe = /\b(?:non|tranne|esclus[oiae]?|eccetto|senza|no|not|except|excluding)\s+([^,.?!;]+)/gi;
  let m: RegExpExecArray | null;
  while ((m = negSpanRe.exec(low)) !== null) {
    const rawClause = m[1].split(CONTRASTIVE_SPLIT_RE)[0].trim();
    if (!rawClause) continue;
    const leadStripped = rawClause.replace(/^(?:(?:su|da|in|nel|negli|di|il|la|lo|i|gli|le|store|negozio|negozi|sito)\s+)+/i, "");
    if (FEATURE_NEGATION_HEAD_RE.test(leadStripped)) continue;
    const span = leadStripped.split(/\s+/).slice(0, 6).join(" ");
    for (const st of allStores) {
      const leadWords = leadStripped.split(/\s+/).slice(0, 3).join(" ");
      const directMatch = st.regex.test(span) && (
        st.regex.test(leadWords) ||
        /\b(?:e|ed|o|od|n[eé]|,)\s+/i.test(span)
      );
      if (directMatch && !excluded.some((e) => e.id === st.id)) {
        excluded.push({ id: st.id, label: st.label });
      }
    }
  }
  return excluded;
}

export function extractStoreFilter(
  text: string,
  extraStores?: Array<{ id: string; label: string }>,
): { id: string; label: string } | null {
  const low = (text ?? "").toLowerCase();
  if (!low.trim()) return null;
  const allStores = buildAllStoreEntries(extraStores);
  const excludedIds = new Set(extractExcludedStores(low, extraStores).map((s) => s.id));
  // Strip negated store clauses before matching positive store mentions (handles "non su Cisalfa ma su Decathlon")
  const cleaned = low.replace(
    /\b(?:non|tranne|esclus[oiae]?|eccetto|no|not|except|excluding)\s+(?:(?:su|da|in|nel|store|negozio)\s+)?[^,.?!;]*?(?=\b(?:ma|per[oò]|invece|piuttosto|bens[iì]|preferisco|solo\s+su|solo\s+da)\b|[,.?!;]|$)/gi,
    " ",
  );
  for (const bs of STORE_CONTEXT_BRAND_STORES) {
    if (excludedIds.has(bs.id)) continue;
    if (bs.cueRegex.test(cleaned)) return { id: bs.id, label: bs.label };
  }
  for (const st of allStores) {
    if (excludedIds.has(st.id)) continue;
    if (st.regex.test(cleaned)) return { id: st.id, label: st.label };
  }
  return null;
}

export function stripStoreMentions(
  text: string,
  extraStores?: Array<{ id: string; label: string }>,
): string {
  let out = text;
  const allStores = buildAllStoreEntries(extraStores);
  for (const bs of STORE_CONTEXT_BRAND_STORES) {
    out = out.replace(new RegExp(bs.cueRegex.source, "gi"), " ");
  }
  for (const st of allStores) {
    out = out.replace(
      new RegExp(`\\b(?:(?:sul\\s+sito(?:\\s+di)?|sullo\\s+store(?:\\s+di)?|nel\\s+negozio(?:\\s+di)?|negozio|store|shop|su|da|in|negli|nel)\\s+)?${st.regex.source}`, "gi"),
      " ",
    );
  }
  return out.replace(/\s+/g, " ").trim();
}

const MODEL_LINE_BEFORE_NUMBER_RE = /\b(?:pegasus|vomero|structure|winflo|invincible|nimbus|cumulus|kayano|superblast|novablast|metaspeed|gt|gel|ghost|glycerin|adrenaline|hyperion|launch|clifton|bondi|rincon|mach|arahi|cielo|rocket|endorphin|triumph|ride|tempus|guide|kinvara|speedcross|sense|ultraboost|supernova|adizero|adios|boston|takumi|wave|rider|sky|inspire|rebellion|horizon|cloud|cloudmonster|cloudrunner|cloudsurfer|cloudboom|cloudstratus|rebel|more|1080|880|860|1906|2002|990|deviate|velocity|magmax|foreverrun|vaporfly|alphafly|zoom\s*fly|streakfly|forerunner|fenix|instinct|epix|venu|vivoactive|edge|pace|apex|vertix|vantage|pacer|grit|ignite|jordan|kobe|lebron|kd|force|dunk|air|noosa|kawana|caldera|tecton|mafate|trabuco|bushido|prodigio|mythos|response|samba|gazelle|spezial|campus|forum|bw|army|size|taglia|numero|num|misura|n|tg|eu|us|uk|v)$/i;
const BARE_SHOE_SIZE_PRE_PRICE_RE = /\b(?:sotto|sopra|meno|pi[uù]|oltre|fino|entro|budget|prezzo|massimo|minimo|max|min|almeno|tra|da|sui|attorno|intorno|circa|sconto|a)\s*(?:i|ai|gli|le|di|dei|€)?$/i;

/**
 * Extracts a bare EU shoe size (35-48) from queries mentioning footwear (e.g. "scarpe trail Salomon 43")
 * WITHOUT misinterpreting model version numbers like "Nike Pegasus 41" or weights/prices!
 */
export function extractBareFootwearSize(rawQuery: string): string | null {
  const norm = normalizeQueryTypos(rawQuery).toLowerCase();
  if (!/\b(?:scarp[ae]|scarpin[oi]|scarpon[ei]|sneakers?|shoes?|calzatur[ae])\b/i.test(norm)) {
    return null;
  }
  const re = /(?<![\d.,€])\b(3[5-9]|4[0-8])\b(?![.,]\d|\s*(?:€|euro|eur|km|kg|chili|g\b|gr\b|grammi|mm|cm|l\b|lt\b|litr|ml|w\b|watt|%|h\b|ore|ora|min|sec|giorni|volte))/gi;
  let m: RegExpExecArray | null;
  while ((m = re.exec(norm)) !== null) {
    const before = norm.slice(Math.max(0, m.index - 40), m.index).trim();
    if (BARE_SHOE_SIZE_PRE_PRICE_RE.test(before)) continue;
    const prevWordMatch = before.match(/([a-z0-9àèéìòù/.\-]+)$/i);
    const prevWord = prevWordMatch ? prevWordMatch[1] : "";
    if (prevWord && MODEL_LINE_BEFORE_NUMBER_RE.test(prevWord)) continue;
    return m[1];
  }
  return null;
}

/**
 * Extracts specific model / sub-brand / generation tokens from a query (e.g. ["forerunner", "165"] or ["zoom", "fly", "6"]).
 * Returns [] for pure category/brand queries like "leggins under armour da corsa".
 */
export function extractSpecificEntityTokens(
  query: string,
  brand?: string | null,
  extraStores?: Array<{ id: string; label: string }>,
): string[] {
  if (!query || !query.trim()) return [];
  let t = normalizeQueryTypos(query)
    .toLowerCase()
    .normalize("NFD")
    .replace(/[\u0300-\u036f]/g, "");
  t = t.replace(/\bs[/\-]lab\b/g, " lab ");
  // Remove ALL price, budget, range, approximate budget, discount & measurement/unit constraints
  // CRITICAL: leading \b + model guard prevents stripping "min 245" inside "garmin 245" or "max 90" inside "air max 90"!
  t = t.replace(/\b(?:tra|da)\s*(?:€\s*)?\d+(?:[.,]\d+)?\s*(?:€|euro|eur)\s*(?:e|a|-)\s*(?:€\s*)?\d+(?:[.,]\d+)?\s*(?:€|euro|eur)?/gi, " ");
  t = t.replace(/\b(?:tra|da)\s*(?:€\s*)?\d+(?:[.,]\d+)?\s*(?:e|a|-)\s*(?:€\s*)?\d+(?:[.,]\d+)?\s*(?:€|euro|eur)\b/gi, " ");
  t = t.replace(
    /\b(?:sotto\s*(?:i|ai|gli|le|di|dei)?|al\s+di\s+sotto\s*(?:di|dei|degli)?|sopra\s*(?:i|ai|gli|le|di|dei)?|oltre\s*(?:i|ai|gli|le)?|meno\s*di|pi[uù]\s*di|non\s+(?:oltre|pi[uù]\s*di)|fino\s*a(?:i|gli|lle)?|entro\s*(?:i|ai|gli)?|budget\s*(?:massimo|max|di|sotto)?|prezzo\s*(?:massimo|max|minimo|min|sotto|sopra)?|al\s+massimo|massimo|max|minimo|min|almeno|under|below|over|above)\s*(?:€\s*)?(\d+(?:[.,]\d+)?)\s*(€|euro|eur|%)?/gi,
    (match, _num, curr, offset, full) => {
      if (!curr && /\b(?:max|min)\s+\d/i.test(match)) {
        const before = full.slice(Math.max(0, offset - 20), offset).toLowerCase();
        if (/\b(?:air|ghost|hyperion|mag|garmin|sky|vapor|mach|pro)\s*$/i.test(before)) {
          return match;
        }
      }
      return " ";
    },
  );
  t = t.replace(/(?:<=?|>=?)\s*(?:€\s*)?\d+(?:[.,]\d+)?\s*(?:€|euro|eur|%)?/gi, " ");
  t = t.replace(/\b(?:sui|intorno\s+a(?:i|gli|lle)?|attorno\s+a(?:i|gli|lle)?|circa|verso\s+i)\s*(?:€\s*)?\d+(?:[.,]\d+)?\s*(?:€|euro|eur)?/gi, " ");
  t = t.replace(/€\s*\d+(?:[.,]\d+)?/g, " ");
  t = t.replace(/\b\d+(?:[.,]\d+)?\s*(?:€|euro|eur|%)/gi, " ");
  t = t.replace(/\b\d+(?:[.,]\d+)?\s*(?:km|kg|chili|min|h)\b/gi, " ");
  t = t.replace(/\b\d+(?:[.,]\d+)?(?:km|kg)\b/gi, " ");
  t = t.replace(/\b\d+(?:[.,]\d+)?\s*(?:volte|giorn[oi]|settiman[ae]|mes[ei]|ann[oi]|sedut[ae]|allenament[oi]|uscit[ae]|scarp[ae]|paia|modelli)\b/gi, " ");
  // Remove discount percentages like "-30%" or "sconto 20%"
  t = t.replace(/(?:sconto\s*(?:almeno|minimo|di|del)?\s*)?-?\d+(?:[.,]\d+)?\s*%/gi, " ");
  // Remove size constraints (including "porto il 43", "indosso il 42,5", ranges like "42,5/43", US/UK sizes)
  t = t.replace(/\b(?:taglia|taglie|numero|num\.?|n\.?|misura|misure|size|eu|us|uk|tg\.?)\s*(?:\d{1,2}(?:[.,]\d|\s+[12]\/[23])?(?:\s*(?:\/|-|\bo\b|\be\b)\s*\d{1,2}(?:[.,]\d)?)?|[23]?x?[sml]{1,2})\b/gi, " ");
  t = t.replace(/\b(?:porto|indosso|calzo|vesto)\s+(?:il|la|un|una)?\s*(?:\d{2}(?:[.,]\d|\s+[12]\/[23])?(?:\s*(?:\/|-|\bo\b|\be\b)\s*\d{2}(?:[.,]\d)?)?|[23]?x?[sml]{1,2}(?!'))\b/gi, " ");
  const bareFootSize = extractBareFootwearSize(query);
  if (bareFootSize) {
    // Strip ONLY the last matched occurrence so "scarpe Nike Pegasus 41 41" keeps version 41!
    const lastIdx = t.lastIndexOf(bareFootSize);
    if (lastIdx >= 0) {
      t = t.slice(0, lastIdx) + " " + t.slice(lastIdx + bareFootSize.length);
    }
  }
  t = t.replace(/(?<![\d.,])\b(?:3[5-9]|4[0-9])[.,](?:5|3|7|2|8)\b/g, " ");
  t = t.replace(/\b(?:1\s*\/\s*[24]\s*(?:di\s+)?zip|2\s*in\s*1|2in1|calcio\s*a\s*[57])\b/g, " ");
  // Remove multi-word training/category phrases that contain words also used in real model names (e.g. "tempo run" vs "Nike Tempo")
  t = t.replace(/\b(?:tempo|long|easy|recovery|daily)\s+run(?:s|ning)?\b/gi, " ");
  t = t.replace(/\b(?:entry[\s-]*level|top\s+di\s+gamma|fascia\s+(?:bassa|media|alta|superiore)|k[\s-]*way)\b/gi, " ");
  // Strip ALL store mentions globally (including newer Awin stores & dynamic DB stores)
  t = stripStoreMentions(t, extraStores);

  const brandToks = new Set<string>();
  const subKeys = new Set(Object.keys(SUB_BRAND_TO_PARENT));
  if (brand) {
    for (const bt of foldAccents(brand).toLowerCase().match(/[a-z0-9]+/g) ?? []) {
      if (bt !== "the" && !subKeys.has(bt)) brandToks.add(bt);
    }
  }
  for (const kb of KNOWN_BRANDS) {
    const kbLow = foldAccents(kb).toLowerCase();
    if (kbLow.length >= 3 && brandWordRegex(kbLow, "i").test(t)) {
      if (kbLow === "smith" && /\bstan\s+smith\b/i.test(t)) continue;
      if (kbLow === "scott" && /\btravis\s+scott\b/i.test(t)) continue;
      for (const bt of kbLow.match(/[a-z0-9]+/g) ?? []) {
        if (bt !== "the" && !subKeys.has(bt)) brandToks.add(bt);
      }
    }
  }

  // Keep model-attached modifiers ("pro", "max", "more", "run", "carbon", "trail") using general structural rules
  // (e.g. "pro 5", "max 2", "open run", "fore runner") instead of brittle hardcoded model-only regexes!
  const modelContextSet = new Set<string>();
  if (/\b(?:adios|endorphin|hrm|pacer|fenix|vapor|tempo|metcon)\s+pro\b/i.test(t) || /\bpro\s+\d{1,2}\b/i.test(t)) {
    modelContextSet.add("pro");
  }
  if (/\b(?:air|ghost|hyperion|glycerin|mag)\s+max\b/i.test(t) || /\bmax\s+\d{1,2}\b/i.test(t)) {
    modelContextSet.add("max");
  }
  if (/\b(?:fresh\s+foam|new\s+balance)\s+more\b/i.test(t) || /\bmore\s+v\d\b/i.test(t)) modelContextSet.add("more");
  if (/\bsuunto\s+run\b/i.test(t)) modelContextSet.add("run");
  if (/\bcarbon\s*x\b/i.test(t)) modelContextSet.add("carbon");
  if (/\b(?:pegasus|terrex|nimbus|hierro|gel)\s+trail\b/i.test(t)) modelContextSet.add("trail");

  const rawTokens = t.match(/\b[a-z0-9]{2,}\b|\b\d+\b/g) ?? [];
  const expandedTokens: string[] = [];
  for (const rawTok of rawTokens) {
    expandedTokens.push(...splitGluedAlphaDigitForEntities(rawTok));
  }
  // General compound-split preservation: if a stopword compound root ("run", "fit", "air", "speed", "light", "lite")
  // sits immediately adjacent to a non-stopword model token (e.g. "open run" -> "openrun", "aero fit" -> "aerofit"),
  // preserve it so compound matching can reconstruct the full model name!
  const COMPOUND_ROOT_STOPS = new Set(["run", "fit", "air", "speed", "light", "lite", "low", "mid", "high"]);
  const out: string[] = [];
  for (let i = 0; i < expandedTokens.length; i++) {
    const tok = expandedTokens[i];
    if (brandToks.has(tok)) continue;
    if (GENERIC_ENTITY_STOPWORDS.has(tok) && !modelContextSet.has(tok)) {
      const prev = i > 0 ? expandedTokens[i - 1] : null;
      const isAttachedCompoundRoot =
        COMPOUND_ROOT_STOPS.has(tok) &&
        prev != null &&
        prev.length >= 3 &&
        !/\d/.test(prev) &&
        !brandToks.has(prev) &&
        !GENERIC_ENTITY_STOPWORDS.has(prev);
      if (!isAttachedCompoundRoot) continue;
    }
    if (!out.includes(tok)) out.push(tok);
  }
  return out;
}

export function tokenMatchesText(token: string, haystack: string): "exact" | "fuzzy" | "none" {
  return matchSingleToken(token, haystack);
}

/**
 * Detects an EXPLICIT product type ONLY when the text contains a concrete garment, footwear,
 * device, equipment noun, or unmistakable model/line name — NEVER from standalone activity words
 * ("da corsa", "per trail") OR bare multi-category brand names ("garmin", "coros", "oakley",
 * "bullpadel", "enervit", "bryton", "camelbak") which refine a previous product type during
 * follow-ups instead of switching categories!
 */
export function detectExplicitProductType(rawText: string): ProductType | null {
  const t = normalizeQueryTypos(rawText).toLowerCase();
  if (!t) return null;

  // 1. Explicit apparel, audio, recovery & accessories (most specific first!)
  if (/\b(cuffi[ae]|auricolar[ei]|conduzione\s+ossea|bone\s+conduction|shokz|openrun|openswim|openfit|opendots|openmove|opencomm|suunto\s+(?:wing|sonic))\b/.test(t)) {
    return "headphones";
  }
  if (/\b(theragun|pistola\s+(?:per\s+)?massagg|elettrostimolator[ei]?|compex|foam\s*roller|normatec|reboots|jetboots|recoveryair)\b/.test(t)) {
    return "recovery";
  }
  if (/\b(reggisen[oi]|sports?\s*bra)\b/.test(t)) {
    return "sports_bra";
  }
  if (/\b(ciabatt[ae]|infradito|sandal[oi]|adilette|ora\s+recovery|reelax\s+slide|slides?\b)\b/.test(t)) {
    return "slides";
  }
  if (/\b(borson[ei]|borsa\s+(?:sport|palestra|tennis|padel|viaggio|calcio)|paletero|duffel\s*bag|gym\s*bag)\b/.test(t)) {
    return "bags";
  }
  if (/\b(long[\s-]*sleeve|longsleeve|manic(?:a|he)\s*lung(?:a|he)+|magli[ae]\s*(?:a\s*)?manic(?:a|he)\s*lung(?:a|he)+|(?:magli[ae]|abbigliamento|intimo)\s*termic(?:a|he|o)|intimo\s*termico|1\/2\s*zip|1\/4\s*zip|half[\s-]*zip|quarter[\s-]*zip|mezza\s*zip|base[\s-]*layer|strato\s*base)\b/.test(t)) {
    return "long_sleeve_top";
  }
  if (/\b(canott[ae]|canottier[ae]|singlet|tank\s*top|sleeveless|smanicat[aoe])\b/.test(t)) {
    return "singlet_top";
  }
  if (/\b(short[\s-]*sleeve|manic(?:a|he)\s*cort[ae]+|t[\s-]*shirt|magliett[ae])\b/.test(t)) {
    return "short_sleeve_top";
  }
  if (/\b(felp[ae]|hoodie|sweatshirt|pile\b|fleece\b|maglion[ei]|pullover)\b/.test(t)) {
    return "long_sleeve_top";
  }
  if (/\b(magli[ae](?!\s*(?:cinturin|orolog)))\b/.test(t)) {
    return "top";
  }
  if (/\b(giacc(?:a|he)|jacket|rain\s*jacket|antivento|windbreaker|windproof|k[\s-]*way|gilet\s*antivento|guscio|shell\s*jacket|anorak|antipioggia|piumin[oi])\b/.test(t)) {
    return "jacket";
  }
  // Leggings / Tights / Calzamaglia MUST be distinguished from Shorts & Long Pants!
  if (/\b(leggings?|leggins|tights?|tight|calzamagli[ae]|fuseaux|pantacollant|collant)\b/.test(t)) {
    return "leggings_tights";
  }
  if (!/\b(short[\s-]*sleeve|manic(?:a|he)\s*cort[ae])\b/.test(t) &&
      /\b(pantaloncin[oi]|shorts?\b(?!\s*[-]?\s*sleeve)|ciclisti|sprinter|bermuda|coscial[ei])\b/.test(t)) {
    return "shorts";
  }
  if (/\b(pantalon[ie]|pants|joggers?|track\s*pants?)\b/.test(t)) {
    return "pants";
  }
  // Guard Italian verb "calza" ("come calza", "calza stretto", "calza bene", "calza grande", "calza la")
  const tForSocks = t.replace(/\b(?:come\s+)?calz[ao]\s+(?:ben[ei]|mal[ei]|strett[oaie]|largh[ei]|larg[oa]|grand[ei]|piccol[oaie]|giust[oaie]|un\s+po|mez+a|la\b|il\b|lo\b|le\b|i\b|gli\b|di\s+pi[uù]|meno)\b/gi, " ")
    .replace(/\bcon\s+calza\s+(?:integrata|alta|elastica)\b/gi, " ");
  if (/\b(calz[ae]|calzin[oi]|calzetton[ei]|socks?)\b/.test(tForSocks) && !/\b(?:come\s+calza|quanto\s+calza)\b/.test(t)) {
    return "socks";
  }
  if (/\b(cappellin[oi]|cappell[oi]|berrett[oi]|visier[ae]|fascia\s*testa|scaldacollo|scaldacolli|guant[oi]|beanie|visor|headband|gloves|neck\s*gaiter|running\s*cap|running\s*hat)\b/.test(t)) {
    return "headwear";
  }

  // 2. Tech & Hardgoods (concrete nouns & unambiguous model lines ONLY — ZERO bare brand names!)
  if (/\b(fasc(?:ia|e|ie)\s*cardio(?:frequenzimetr[oi])?|fasc(?:ia|e|ie)\s*hrm|fasc(?:ia|e|ie)\s*toracic[ae]|sensore\s*(?:cardio|cardiaco|frequenza\s*cardiaca|hr)|heart\s*rate\s*(?:monitor|strap|sensor)|chest\s*strap|polar\s*(?:h10|h9|verity|oh1)|garmin\s*hrm|\bhrm\b(?:[\s-]*(?:pro|dual|200|600|fit|swim|belt|run|tri))?|wahoo\s*(?:trackr|tickr)|coros\s*(?:heart\s*rate|fasc(?:ia|e)\s*cardio))\b/.test(t)) {
    return "heart_rate_monitor";
  }
  if (/\b(ciclocomputer|bike\s*computer|contachilometri|contatore\s*(?:bici|gps)?|garmin\s*edge|\bedge\s*(?:130|530|540|830|840|1030|1040|1050|explore|mtb)\b|wahoo\s*elemnt|bryton\s*rider|igpsport\s*(?:bsc|igs|binavi)|coros\s*dura|hammerhead\s*karoo)\b/.test(t)) {
    return "bike_computer";
  }
  if (/\b(orologi[o]?|smartwatch|sportwatch|gps\s*watch|cardiofrequenzimetro|forerunner|fenix|instinct|epix|venu|vivoactive|garmin\s*enduro|marq|tactix|approach\s*s\d+|coros\s*(?:pace|apex|vertix)|suunto\s*(?:race|vertical|run|9\s*peak|5\s*peak|7|ocean)|polar\s*(?:vantage|pacer|grit|ignite|unite)|amazfit\s*(?:t[\s-]*rex|cheetah|balance|active|gtr|gts|bip))\b/.test(t)) {
    return "gps_watch";
  }
  if (/\bgps\b/.test(t) && !/\b(bici|ciclismo|mtb|gravel|manubrio|ciclocomputer|edge)\b/.test(t)) {
    return "gps_watch";
  }
  if (/\b(occhialin[oi]|occhial[ie]\s*(?:da\s*)?nuoto|swim(?:ming)?\s*goggles|goggles|swimsuit|cuffi[ae]\s*(?:da\s*)?nuoto|costum[ei]\s*(?:da\s*)?(?:nuoto|bagno)|pinn[ae]\s*(?:da\s*)?nuoto)\b/.test(t)) {
    return "swim";
  }
  if (/\b(occhial[ie]|sunglasses|eyewear|oakley\s*(?:sutro|radar|jawbreaker|encoder|bisphaera|sphaera|holbrook|flak|evzero|kato|corridor|hydra)|sutro|radar\s*ev|jawbreaker|rudy\s*project\s*(?:cutline|defender|kelion|astralar|tralyx|spinshield)|bliz\s*(?:matrix|fusion|hero|vision))\b/.test(t)) {
    return "eyewear";
  }
  if (/\b(gilet\s*(?:idratazione|trail|running)|(?:trail|running|hydration)\s*vest|\bvest\b|zain[oi]|backpack|hydration\s*pack|soft\s*flask|flask|borracc(?:ia|e|ie)|water\s*bottle|sacca\s*idrica|active\s*skin|adv\s*skin|camelbak\s*(?:podium|circuit|zephyr|ultra|apex|chase|octane|hydrobak))\b/.test(t)) {
    return "hydration";
  }
  if (/\b((?:racchett[ae]|racket|racquet)\s*(?:da\s*)?tennis|tennis\s*(?:racket|racquet)|pure\s*drive|pure\s*aero|yonex\s*(?:ezone|vcore|percept)|wilson\s*(?:blade|pro\s*staff|clash|ultra)|head\s*(?:speed|radical|gravity|extreme\s*mp)|tecnifibre\s*t[\s-]*fight)\b/.test(t)) {
    return "tennis_racket";
  }
  if (/\b(scarpon[ei]\s*(?:da\s*)?sci|mascher[ae]\s*(?:da\s*)?sci|casc[oh]\s*(?:da\s*)?sci|tavol[ae]\s*snowboard|snowboard|scialpinismo|sci\s*alpino|atomic\s*(?:hawx|redster|bent)|nordica\s*(?:speedmachine|promachine)|rossignol\s*(?:hero|alltrack))\b/.test(t)) {
    return "winter_sports";
  }
  if (/\b(racchett[ae]|padel\s*(?:racket|racquet)|pala\s*padel|bullpadel\s*(?:vertex|hack|neuron|xplo|flow|elite|ionic|indiga|pearl)|nox\s*(?:at10|ml10|la10|tl10))\b/.test(t) && !/\b(scarp[ae]|shoes?)\b/.test(t)) {
    return "padel_racket";
  }
  if (/\b(rull[oi]|smart\s*trainer|wahoo\s*kickr|tacx\s*(?:flux|neo))\b/.test(t)) {
    return "smart_trainer";
  }
  if (/\b(gel\s*(?:energetic[oi]|isotonic[oi]|enervit|maurten|sis|namedsport)|energy\s*gels?|electrolytes?|maltodestrin[ae]|barrett[ae]|integrator[ei]|sali\s*minerali|enervit\s*(?:sport|liquid|isotonic|carbo|gel|bar)|maurten\s*(?:gel|drink\s*mix|solid|bicarb)|namedsport\s*(?:total\s*energy|hydrafit|starbar|aminonam|isonam))\b/.test(t)) {
    return "nutrition";
  }

  // 3. Sport-specific footwear (explicit footwear nouns or iconic shoe lines)
  if (/\b(scarp[ae]\s*(?:da\s*)?calcio|scarp[ae]\s*(?:da\s*)?calcetto|football\s*boots?|soccer\s*cleats?|scarpin[oi]|mercurial|superfly|predator|tiempo|phantom|copa\s*pure|top\s*sala|top\s*flex|magnetico)\b/.test(t)) {
    return "football_boots";
  }
  if (/\b(scarp[ae]\s*(?:da\s*)?padel|padel\s*shoes?|premura|sonicsmash|jet\s*viva|padel\s*slam|bullpadel\s*(?:hack\s*vibram|vertex\s*vibram|premier\s*major))\b/.test(t) &&
      !/\b(racchett[ae]|racket|racquet|pala\b|pallin[ae]|overgrip|bors[ae]|borson[ei]|zain[oi]|paletero|magli[ae]|pantaloncin[oi]|shorts?)\b/.test(t)) {
    return "padel_shoes";
  }
  if (/\b(scarp[ae](?:\s+\w+){0,3}\s+basket|lebron|kobe|giannis|luka|caitlin|sabrina|kd\s*\d+|harden|dame)\b/.test(t) &&
      !/\b(magli[ae]|jersey|canott[ae]|pantaloncin[oi]|shorts?|calz[ae]|pallon[ei]|canestro)\b/.test(t)) {
    return "basketball_shoes";
  }
  if (/\b(scarp[ae](?:\s+\w+){0,3}\s+(?:tennis|terra\s*rossa|terra\s*battuta)|gel[\s-]*resolution|court\s*ff|dedicate|nikecourt|barricade)\b/.test(t) &&
      !/\b(racchett[ae]|racket|racquet|pallin[ae]|abbigliamento|pantaloncin[oi]|shorts?|magli[ae])\b/.test(t)) {
    return "tennis_shoes";
  }
  if (/\b(scarp[ae]\s*(?:da\s*)?(?:pallavolo|volley)|sky\s*elite|metarise|wave\s*lightning|wave\s*momentum|netburner)\b/.test(t) &&
      !/\b(ginocchier[ae]|pallon[ei]|magli[ae]|pantaloncin[oi]|manicotti)\b/.test(t)) {
    return "volleyball_shoes";
  }

  // 4. Explicit Trail, Trekking or Road Shoe nouns / iconic shoe models
  if (/\b(scarp[ae]\s*(?:da\s*)?trail|scarpon[ei]\s*(?:da\s*)?(?:trekking|montagna|escursionismo|hiking)|scarp[ae]\s*(?:da\s*)?(?:trekking|hiking|escursionismo)|trail\s*shoes?|hiking\s*(?:boots?|shoes?)|speedgoat|cascadia|trabuco|speedcross|ultra\s*raptor|ultra\s*glide|prodigio|peregrine|bushido|aequilibrium|trango|tx[245]\b|hierro|mafate|tecton|zegama|wildhorse|terrex\s*agravic|lone\s*peak)\b/.test(t) &&
      !/\b(zain[oi]|gilet|vest|backpack|pack|flask|bottle|giacc[ae]|jacket|pantalon|pants|shorts?|tights?|magli|shirt|tee|orologi|watch|poles|bastoncini|gel|belt|marsupio|hat|cap|gloves|socks)\b/.test(t)) {
    return "trail_shoes";
  }
  if (/\b(scarp[ae]|shoes?|sneakers?|calzatur[ae]|zoom\s*fly|pegasus|vomero|alphafly|vaporfly|streakfly|invincible|winflo|infinity(?:\s+run)?|structure|nimbus|kayano|cumulus|novablast|superblast|metaspeed|magic\s*speed|gt[\s-]*2000|noosa\s*tri|clifton|bondi|mach|cielo|rocket\s*x|rincon|arahi|gaviota|glycerin|ghost|hyperion|adrenaline|endorphin|triumph|ride|tempus|guide|deviate|velocity|fast[\s-]*r|magmax|foreverrun|adizero\s*(?:adios|boston|takumi|sl|evo|prime|dropset)|adios\s*pro|boston\s*1[123]|evo\s*sl|takumi\s*sen|dropset|metcon|nano|ultraboost|supernova|cloudmonster|cloudsurfer|cloudboom|cloudrunner|cloudstratus|cloud\s*[56]|wave\s*rider|wave\s*rebellion|wave\s*sky|wave\s*inspire|neo\s*vista|fresh\s*foam|fuelcell|1080|880|860|1906|990|550|sc\s*elite|rebel|xt[\s-]*6|infinite\s*(?:elite|pro)|air\s*max\s*(?:1|90|95|97|270|dn)|air\s*force\s*1|dunk\s*(?:low|high)|samba|gazelle|spezial|stan\s*smith|bw\s*army)\b/.test(t)) {
    return "shoes";
  }
  return null;
}

export function detectSingleProductType(rawText: string): ProductType | null {
  const explicit = detectExplicitProductType(rawText);
  if (explicit) return explicit;
  const t = normalizeQueryTypos(rawText).toLowerCase();
  if (!t) return null;

  // Activity-only fallback defaults (used ONLY for fresh queries with no prior product type!)
  if (/\b(nuot[ao]|nuotare|piscina)\b/.test(t)) return "swim";
  if (/\bpadel\b/.test(t) && !/\b(scarp[ae]|shoes?)\b/.test(t)) return "padel_racket";
  if (/\b(calcetto|futsal|calcio\s*a\s*[57])\b/.test(t) && !/\b(magli[ae]|kit|pantaloncin[oi]|pallon[ei]|guant[oi])\b/.test(t)) {
    return "football_boots";
  }
  if (/\b(basket|basketball|pallacanestro)\b/.test(t) && !/\b(magli[ae]|jersey|canott[ae]|pantaloncin[oi]|shorts?|calz[ae]|pallon[ei])\b/.test(t)) {
    return "basketball_shoes";
  }
  if (/\b(tennis|terra\s*battuta)\b/.test(t) && !/\b(racchett[ae]|racket|racquet|pallin[ae]|abbigliamento|pantaloncin[oi]|shorts?|magli[ae])\b/.test(t)) {
    return "tennis_shoes";
  }
  if (/\b(pallavolo|volley|volleyball)\b/.test(t) && !/\b(ginocchier[ae]|pallon[ei]|magli[ae]|pantaloncin[oi]|manicotti)\b/.test(t)) {
    return "volleyball_shoes";
  }
  if (/\b(trail|sterrato|montagna|sentier[oi])\b/.test(t) &&
      !/\b(zain[oi]|gilet|vest|backpack|pack|flask|bottle|borracc|giacc[ae]|jacket|pantalon|pants|shorts?|tights?|magli|shirt|tee|orologi|watch|smartwatch|poles|bastoncini|gel|belt|marsupio|hat|cap|gloves|socks|calz[ae]|calzin|cuffi|auricolar|lampad|frontale|reggisen|solett|plantar|lacci|borsa|abbigliamento|intimo|tuta|fascia)\b/.test(t)) {
    return "trail_shoes";
  }
  if (/\b(running|corsa|correre|maratona|mezza\s*maratona|ammortizzat[ae]|pronazione|supinazione|hyrox)\b/.test(t) &&
      !/\b(abbigliamento|completo|kit|accessori|orologi[o]?|smartwatch|watch|ciclocomputer|vest|backpack|pack|jacket|shirt|shorts|tights|gel|belt|marsupio|flask|bottle|borracc|poles|cuffi|auricolar|conduzione\s+ossea|reggisen|solett|plantar|lacci|borsa|fascia|lampad|frontale|calz[ae]|calzin|intimo|tuta|ciabatt|slide)\b/.test(t)) {
    return "shoes";
  }

  // Bare primary-brand fallback defaults (used ONLY for fresh queries with no prior product type!)
  // During follow-ups (e.g. "Fascia cardio" -> "Marca Garmin con prezzo minore?"), prior productType ALWAYS takes precedence!
  if (/\b(garmin|coros|suunto|amazfit)\b/.test(t)) return "gps_watch";
  if (/\b(bryton|igpsport)\b/.test(t)) return "bike_computer";
  if (/\b(oakley|rudy\s*project|bliz)\b/.test(t)) return "eyewear";
  if (/\bcamelbak\b/.test(t)) return "hydration";
  if (/\bbullpadel\b/.test(t)) return "padel_racket";
  if (/\b(enervit|maurten|namedsport)\b/.test(t)) return "nutrition";
  if (/\b(hoka|brooks|saucony|altra|topo\s+athletic)\b/.test(t)) return "shoes";
  if (/\btaglia\s+(?:3[5-9]|4[0-9])(?:[.,]5)?\b/.test(t)) return "shoes";

  return null;
}

export function detectProductType(query: string, contextQuery?: string | null): ProductType | null {
  const explicit = detectExplicitProductType(query);
  if (explicit) return explicit;
  const singleCurrent = detectSingleProductType(query);
  if (contextQuery && contextQuery.trim()) {
    const turns = contextQuery.split(">>").map((s) => s.trim()).filter(Boolean).reverse();
    let prevPt: ProductType | null = null;
    for (const turn of turns) {
      const pt = detectExplicitProductType(turn);
      if (pt) {
        prevPt = pt;
        break;
      }
    }
    if (!prevPt) {
      for (const turn of turns) {
        const pt = detectSingleProductType(turn);
        if (pt) {
          prevPt = pt;
          break;
        }
      }
    }
    if (prevPt) {
      if (singleCurrent && normalizeProductTypeGroup(singleCurrent) === normalizeProductTypeGroup(prevPt)) {
        return singleCurrent;
      }
      return prevPt;
    }
  }
  return singleCurrent;
}

export function normalizeProductTypeGroup(pt: ProductType | null): string | null {
  if (!pt) return null;
  if (pt === "long_sleeve_top" || pt === "short_sleeve_top" || pt === "singlet_top") return "top";
  if (pt === "trail_shoes") return "shoes";
  return pt;
}

export function isBroadeningFollowUp(query: string): boolean {
  const t = (query ?? "").trim().toLowerCase();
  if (!t) return false;
  if (/^(?:altri|altre|altro|altra|qualcos['’]?altro|ancora|di\s+pi[uù]|pi[uù]\s+opzioni|altri\s+risultati)[?!.\s]*$/i.test(t)) {
    return true;
  }
  return /\b(alternativ[aeio]|altri\s+modelli|altre\s+opzioni|altri\s+esempi|altri\s+prodotti|pi[uù]\s+esempi|mostram(?:i|ene|eli|ele)\s+altr[ioe]|mostran(?:e|i)\s+altr[ioe]|famm(?:i|ene)\s+vedere\s+altr[ioe]|modelli\s+(?:di|per|con)|confronta|confronto|\bvs\b|differenz[ae]|top\s+di\s+gamma|fascia\s+(?:alta|superiore))\b/.test(t);
}

export function mapProductTypeToCategory(pt: ProductType | null): string | null {
  switch (pt) {
    case "leggings_tights":
    case "shorts":
    case "pants":
      return "pants";
    case "long_sleeve_top":
    case "short_sleeve_top":
    case "singlet_top":
    case "top":
      return "top";
    case "jacket":
      return "jacket";
    case "socks":
      return "socks";
    case "headwear":
      return "apparel";
    case "heart_rate_monitor":
      return "sensor";
    case "bike_computer":
    case "smart_trainer":
      return "cycling";
    case "gps_watch":
      return "gps_watch";
    case "eyewear":
      return "eyewear";
    case "hydration":
      return "hydration";
    case "swim":
      return "swim";
    case "padel_racket":
      return "racket";
    case "padel_shoes":
      return "shoes";
    case "tennis_racket":
      return "racket";
    case "football_boots":
      return "football_boots";
    case "basketball_shoes":
      return "basketball";
    case "tennis_shoes":
      return "tennis";
    case "volleyball_shoes":
    case "shoes":
      return "running_shoes";
    case "trail_shoes":
      return "trail_running";
    case "winter_sports":
      return "winter_sports";
    case "nutrition":
      return "nutrition";
    case "headphones":
    case "recovery":
    case "slides":
      return "gear";
    case "sports_bra":
      return "top";
    case "bags":
      return "pack";
    default:
      return null;
  }
}

/**
 * Returns ALL real DB `products.category` buckets that can hold valid items for a given `ProductType`.
 * Crucial for browse-only, price-sorted (`price_asc`), and filtered pgvector queries so mis-bucketed
 * products (e.g. 6,758 shoes in `shoes`, 315 padel rackets in `racket`, 830 caps in `gear`, 35 smart
 * trainers in `trainer`, Polar H9/H10 in `gear`) are NEVER silently excluded!
 */
export function getAllowedCategoriesForProductType(pt: ProductType | null): string[] | null {
  if (!pt) return null;
  switch (pt) {
    case "shoes":
      return ["running_shoes", "shoes", "fitness"];
    case "trail_shoes":
      return ["trail_running", "running_shoes", "shoes", "outdoor"];
    case "padel_shoes":
      return ["shoes", "tennis", "padel"];
    case "tennis_shoes":
      return ["tennis", "shoes"];
    case "basketball_shoes":
      return ["basketball", "shoes"];
    case "volleyball_shoes":
      return ["shoes", "running_shoes"];
    case "football_boots":
      return ["football_boots", "shoes"];
    case "padel_racket":
      return ["racket", "padel"];
    case "tennis_racket":
      return ["racket", "tennis"];
    case "headwear":
      return ["gear", "apparel", "gloves"];
    case "heart_rate_monitor":
      return ["sensor", "gear", "strap"];
    case "smart_trainer":
      return ["trainer", "cycling"];
    case "hydration":
      return ["hydration", "pack", "gear", "outdoor", "winter_sports"];
    case "long_sleeve_top":
    case "short_sleeve_top":
    case "singlet_top":
    case "top":
      return ["top", "apparel"];
    case "leggings_tights":
    case "shorts":
    case "pants":
      return ["pants", "apparel"];
    case "jacket":
      return ["jacket", "apparel"];
    case "bike_computer":
      return ["cycling", "gps_watch", "gear"];
    case "gps_watch":
      return ["gps_watch", "outdoor"];
    case "eyewear":
      return ["eyewear", "cycling", "outdoor"];
    case "socks":
      return ["socks", "apparel", "gear"];
    case "swim":
      return ["swim"];
    case "winter_sports":
      return ["winter_sports", "jacket", "pants"];
    case "nutrition":
      return ["nutrition"];
    case "headphones":
    case "recovery":
      return ["gear"];
    case "slides":
      return ["gear", "shoes"];
    case "sports_bra":
      return ["top", "apparel"];
    case "bags":
      return ["pack", "hydration", "gear"];
    default:
      return null;
  }
}

export function getBlockedCategoriesForProductType(pt: ProductType | null): string[] | null {
  if (!pt) return null;
  switch (pt) {
    case "shoes":
    case "trail_shoes":
      return [
        "gps_watch", "eyewear", "hydration", "nutrition", "cycling",
        "top", "jacket", "pants", "socks", "underwear", "swim", "football_boots",
        "bag", "case", "gloves", "apparel", "strap", "mount", "sensor", "racket", "padel",
        "gear", "pack", "winter_sports", "trainer", "non_sport",
      ];
    case "leggings_tights":
    case "shorts":
    case "pants":
      return [
        "running_shoes", "trail_running", "shoes", "football_boots", "gps_watch",
        "eyewear", "hydration", "nutrition", "top", "jacket", "socks",
        "strap", "mount", "case", "sensor", "racket", "padel", "swim", "winter_sports",
        "gear", "pack", "cycling", "trainer", "non_sport",
      ];
    case "long_sleeve_top":
    case "short_sleeve_top":
    case "singlet_top":
    case "top":
      return [
        "running_shoes", "trail_running", "shoes", "football_boots", "gps_watch",
        "eyewear", "hydration", "nutrition", "padel", "cycling", "pants", "jacket",
        "socks", "underwear", "swim", "bag", "gloves", "strap", "mount", "case",
        "racket", "sensor", "winter_sports", "gear", "pack", "trainer", "non_sport",
      ];
    case "jacket":
      return [
        "running_shoes", "trail_running", "shoes", "football_boots", "gps_watch",
        "eyewear", "hydration", "nutrition", "pants", "socks", "strap", "mount", "case", "sensor", "racket",
        "gear", "pack", "swim", "padel", "trainer", "non_sport",
      ];
    case "socks":
      return [
        "running_shoes", "trail_running", "shoes", "top", "jacket", "pants",
        "gps_watch", "eyewear", "padel", "cycling", "hydration", "nutrition", "strap", "mount", "case",
        "racket", "swim", "trainer", "non_sport",
      ];
    case "headwear":
      return [
        "running_shoes", "trail_running", "shoes", "football_boots", "top", "jacket", "pants", "socks",
        "gps_watch", "eyewear", "padel", "cycling", "hydration", "nutrition", "strap", "mount", "case",
        "racket", "sensor", "swim", "trainer", "non_sport",
      ];
    case "gps_watch":
      return [
        "running_shoes", "trail_running", "shoes", "top", "jacket", "pants", "socks", "apparel",
        "eyewear", "nutrition", "padel", "case", "strap", "mount", "cycling",
        "bag", "hydration", "gloves", "underwear", "swim", "racket", "sensor",
        "gear", "pack", "football_boots", "winter_sports", "trainer", "non_sport",
      ];
    case "heart_rate_monitor":
      return [
        "running_shoes", "trail_running", "shoes", "football_boots", "top", "jacket",
        "pants", "socks", "apparel", "eyewear", "nutrition", "padel", "hydration", "swim", "racket", "case", "mount",
        "pack", "winter_sports", "non_sport",
      ];
    case "bike_computer":
      return [
        "running_shoes", "trail_running", "shoes", "top", "jacket", "pants", "socks", "apparel",
        "eyewear", "nutrition", "padel", "case", "strap", "mount", "sensor",
        "pack", "swim", "football_boots", "winter_sports", "non_sport",
      ];
    case "eyewear":
      return [
        "running_shoes", "trail_running", "shoes", "top", "jacket", "pants", "socks",
        "gps_watch", "padel", "nutrition", "hydration", "strap", "mount", "sensor",
        "gear", "pack", "football_boots", "trainer", "non_sport",
      ];
    case "hydration":
      return [
        "running_shoes", "trail_running", "shoes", "top", "jacket", "pants", "socks",
        "gps_watch", "eyewear", "padel", "nutrition", "strap", "mount", "sensor",
        "football_boots", "racket", "swim", "trainer", "non_sport",
      ];
    case "padel_racket":
      return [
        "running_shoes", "trail_running", "shoes", "top", "jacket", "pants", "socks",
        "eyewear", "gps_watch", "nutrition", "hydration", "strap", "mount", "sensor",
        "gear", "pack", "football_boots", "cycling", "swim", "winter_sports", "trainer", "non_sport",
      ];
    case "tennis_racket":
      return [
        "running_shoes", "trail_running", "shoes", "top", "jacket", "pants", "socks",
        "eyewear", "gps_watch", "nutrition", "hydration", "strap", "mount", "sensor",
        "gear", "pack", "football_boots", "cycling", "swim", "winter_sports", "trainer", "non_sport",
      ];
    case "football_boots":
      return [
        "top", "jacket", "pants", "socks", "gps_watch", "eyewear", "hydration",
        "nutrition", "padel", "cycling", "swim", "case", "strap", "mount", "sensor",
        "gear", "racket", "winter_sports", "trainer", "non_sport",
      ];
    case "basketball_shoes":
    case "tennis_shoes":
    case "padel_shoes":
    case "volleyball_shoes":
      return [
        "top", "jacket", "pants", "socks", "apparel", "gps_watch", "eyewear", "hydration",
        "nutrition", "cycling", "swim", "football_boots", "case", "strap", "mount", "sensor",
        "gear", "pack", "racket", "winter_sports", "trainer", "non_sport",
      ];
    case "swim":
      return [
        "running_shoes", "trail_running", "shoes", "top", "jacket", "pants", "socks",
        "gps_watch", "padel", "cycling", "nutrition", "hydration", "racket",
        "gear", "football_boots", "winter_sports", "trainer", "non_sport",
      ];
    case "winter_sports":
      return [
        "running_shoes", "trail_running", "shoes", "football_boots", "swim", "padel", "racket",
        "cycling", "nutrition", "sensor", "gps_watch", "non_sport",
      ];
    case "nutrition":
      return [
        "running_shoes", "trail_running", "shoes", "football_boots", "top", "jacket", "pants", "socks",
        "apparel", "gps_watch", "eyewear", "padel", "racket", "cycling", "swim", "winter_sports", "strap", "mount", "case", "non_sport",
      ];
    case "smart_trainer":
      return [
        "running_shoes", "trail_running", "shoes", "football_boots", "top", "jacket", "pants", "socks",
        "apparel", "eyewear", "padel", "racket", "swim", "nutrition", "hydration", "winter_sports", "non_sport",
      ];
    default:
      return null;
  }
}

// ============================================================================
// Image & Size Sanitization
// ============================================================================

const PLACEHOLDER_IMAGE_RE = /(?:no[-_]?image|placeholder|default[-_]?img|missing[-_]?image|\/blank\.(?:jpg|png|gif|webp)|\/1x1\.|\/spacer\.)/i;
const TRUNCATED_CDN_IMAGE_RE = /\/(?:images\/w_\d+|image\/upload\/[^/]+|cdn-cgi\/image\/[^/]+)$|\/a\/images\/[^/]+\/u_[0-9a-f-]+(?:\?|$)/i;

export function isValidImageUrl(url: string | null | undefined): boolean {
  if (!url) return false;
  const trimmed = url.trim();
  if (!trimmed.startsWith("http://") && !trimmed.startsWith("https://")) return false;
  if (PLACEHOLDER_IMAGE_RE.test(trimmed)) return false;
  if (TRUNCATED_CDN_IMAGE_RE.test(trimmed)) return false;
  return true;
}

export function normalizeSize(raw: string): string {
  let clean = raw
    .trim()
    .toUpperCase()
    .replace(",", ".")
    .replace(/^EU\s+/, "")
    .replace(/\s+EU$/, "")
    .replace(".1/2", ".5")
    .replace(" 1/2", ".5")
    .replace(" 2/3", ".5")
    .replace(" 1/3", ".5")
    .replace(".2/3", ".5")
    .replace(".1/3", ".5")
    .replace(/\.0$/, "");

  // Apparel size aliases (e.g. 2XL <-> XXL, 3XL <-> XXXL)
  if (clean === "2XL") return "XXL";
  if (clean === "3XL") return "XXXL";
  if (clean === "4XL") return "XXXXL";
  if (clean === "2XS") return "XXS";

  // Decimal third-sizes from Adidas/store catalogs (e.g. 42.7 -> 42.5, 43.3 -> 43.5)
  if (/^\d{2}\.(?:7|67|66|3|33)$/.test(clean)) {
    const base = Math.floor(Number(clean));
    if (Number.isFinite(base)) {
      return `${base}.5`;
    }
  }
  return clean;
}

const EU_TO_US_MEN: Record<string, string> = {
  "39": "6.5", "40": "7", "40.5": "7.5", "41": "8", "42": "8.5", "42.5": "9",
  "43": "9.5", "44": "10", "44.5": "10.5", "45": "11", "45.5": "11.5", "46": "12", "47": "12.5", "47.5": "13",
};
const EU_TO_US_WOMEN: Record<string, string> = {
  "36": "5.5", "36.5": "6", "37.5": "6.5", "38": "7", "38.5": "7.5", "39": "8",
  "40": "8.5", "40.5": "9", "41": "9.5", "42": "10", "42.5": "10.5",
};

function buildSizeCandidates(required: string, isFemale: boolean): Set<string> {
  const norm = normalizeSize(required);
  const cands = new Set<string>([norm]);
  const map = isFemale ? EU_TO_US_WOMEN : EU_TO_US_MEN;
  if (map[norm]) cands.add(map[norm]);
  for (const [eu, us] of Object.entries(map)) {
    if (us === norm) cands.add(eu);
  }
  return cands;
}

/**
 * Generates raw jsonb string variants (dot/comma/fraction/decimal-thirds/2XL/EU/US/case) for fast GIN-indexed
 * `o.available_sizes ?| size_candidates` matching inside Postgres!
 */
export function buildSizeVariantsForSql(
  required: string | string[] | null | undefined,
  gender?: string | null,
): string[] | null {
  const reqList = Array.isArray(required)
    ? required.map((s) => String(s ?? "").trim()).filter(Boolean)
    : (required && required.trim() ? [required.trim()] : []);
  if (reqList.length === 0) return null;
  const gLow = (gender ?? "").toLowerCase();
  const cands = new Set<string>();
  for (const req of reqList) {
    // When gender is unspecified/unisex, accept both Men & Women US mappings; JS sizeMatches refines per-product!
    if (gLow.includes("donna")) {
      for (const s of buildSizeCandidates(req, true)) cands.add(s);
    } else if (gLow.includes("uomo")) {
      for (const s of buildSizeCandidates(req, false)) cands.add(s);
    } else {
      for (const s of buildSizeCandidates(req, false)) cands.add(s);
      for (const s of buildSizeCandidates(req, true)) cands.add(s);
    }
  }

  const expanded = new Set<string>();
  const addVariant = (v: string) => {
    expanded.add(v);
    expanded.add(v.toLowerCase());
  };

  for (const s of cands) {
    addVariant(s);
    expanded.add(`EU ${s}`);
    expanded.add(`${s} EU`);
    if (s === "XXL") addVariant("2XL");
    else if (s === "XXXL") addVariant("3XL");
    else if (s === "XXXXL") addVariant("4XL");
    else if (s === "XXS") addVariant("2XS");

    if (s.endsWith(".5")) {
      const base = s.slice(0, -2);
      expanded.add(`${base},5`);
      expanded.add(`${base} 1/2`);
      expanded.add(`${base}.1/2`);
      expanded.add(`${base} 2/3`);
      expanded.add(`${base} 1/3`);
      expanded.add(`${base}.2/3`);
      expanded.add(`${base}.1/3`);
      expanded.add(`EU ${base},5`);
      // Adidas / store decimal third-sizes (e.g. 42.7, 42.66, 43.3, 43.33)
      expanded.add(`${base}.7`);
      expanded.add(`${base},7`);
      expanded.add(`${base}.67`);
      expanded.add(`${base}.66`);
      expanded.add(`${base}.3`);
      expanded.add(`${base},3`);
      expanded.add(`${base}.33`);
      expanded.add(`EU ${base}.7`);
      expanded.add(`EU ${base}.3`);
    } else if (/^\d+$/.test(s)) {
      expanded.add(`${s}.0`);
      expanded.add(`${s},0`);
    }
  }
  return Array.from(expanded);
}

function sizeMatches(
  available: string[] | null | undefined,
  required?: string | string[] | null,
  isFemale = false,
): boolean {
  const reqList = Array.isArray(required)
    ? required.map((s) => String(s ?? "").trim()).filter(Boolean)
    : (required && required.trim() ? [required.trim()] : []);
  if (reqList.length === 0) return true;
  if (!available || available.length === 0) return false;
  const cands = new Set<string>();
  for (const req of reqList) {
    for (const c of buildSizeCandidates(req, isFemale)) cands.add(c);
  }
  return available.some((s) => cands.has(normalizeSize(String(s))));
}

// ============================================================================
// Output Types
// ============================================================================

export interface StoreCouponRecord {
  id: string;
  store_id: string;
  code: string | null;
  title: string;
  discount_type: string | null;
  discount_value: number | null;
  min_spend: number | null;
  only_sale_items: boolean;
  only_full_price: boolean;
  applies_to_brands: string[];
  excluded_brands: string[];
  applies_to_categories: string[];
  match_confidence: string | null;
  ends_at: string | null;
}

export function computeBestCouponForOffer(
  offer: { store_id: string; price: number; original_price: number | null; discount_pct: number | null; is_free_shipping: boolean; shipping_cost: number | null },
  product: { brand: string | null; category: string | null; canonical_name: string },
  coupons: StoreCouponRecord[] | null | undefined,
): { code: string | null; title: string; discount_pct: number | null; estimated_price: number | null } | null {
  if (!coupons || coupons.length === 0) return null;
  const sid = offer.store_id.toLowerCase();
  const isSale = (offer.discount_pct != null && offer.discount_pct >= 5) ||
    (offer.original_price != null && offer.original_price > offer.price + 1);
  const pBrandLow = (product.brand ?? "").toLowerCase();
  const pCatLow = (product.category ?? "").toLowerCase();
  const pNameLow = (product.canonical_name ?? "").toLowerCase();
  const nowMs = Date.now();

  let bestSaving = 0;
  let bestOut: { code: string | null; title: string; discount_pct: number | null; estimated_price: number | null } | null = null;

  for (const c of coupons) {
    if ((c.store_id ?? "").toLowerCase() !== sid) continue;
    if (c.ends_at) {
      const endMs = Date.parse(c.ends_at);
      if (Number.isFinite(endMs) && endMs < nowMs) continue;
    }
    if (c.min_spend != null && c.min_spend > 0 && offer.price < c.min_spend) continue;
    if (c.only_sale_items && !isSale) continue;
    if (c.only_full_price && isSale) continue;
    if (Array.isArray(c.excluded_brands) && c.excluded_brands.length > 0 && pBrandLow) {
      if (c.excluded_brands.some((eb) => brandMatchesFamily(product.brand, product.canonical_name, eb))) continue;
    }
    if (Array.isArray(c.applies_to_brands) && c.applies_to_brands.length > 0) {
      if (!c.applies_to_brands.some((ab) => brandMatchesFamily(product.brand, product.canonical_name, ab))) continue;
    }
    if (Array.isArray(c.applies_to_categories) && c.applies_to_categories.length > 0 && pCatLow) {
      if (!c.applies_to_categories.some((ac) => pCatLow === ac.toLowerCase())) continue;
    }
    // Skip model-specific exact promos unless the coupon title overlaps the product name
    if (c.match_confidence === "exact") {
      const titleToks = (c.title ?? "").toLowerCase().split(/[^a-z0-9]+/).filter((t) => t.length >= 4 && !/^(?:sale|deal|euro|promo|code|nike|adidas|jordan)$/.test(t));
      if (titleToks.length >= 2 && !titleToks.slice(0, 2).every((t) => pNameLow.includes(t))) continue;
    }

    let saving = 0;
    let pct: number | null = null;
    let estPrice: number | null = null;
    if (c.discount_type === "percent" && c.discount_value != null && c.discount_value > 0 && c.discount_value <= 70) {
      saving = Math.round(offer.price * (c.discount_value / 100) * 100) / 100;
      pct = Math.round(c.discount_value);
      estPrice = Math.round((offer.price - saving) * 100) / 100;
    } else if (c.discount_type === "fixed" && c.discount_value != null && c.discount_value > 0 && c.discount_value < offer.price) {
      saving = Math.round(c.discount_value * 100) / 100;
      estPrice = Math.round((offer.price - saving) * 100) / 100;
      pct = Math.round((saving / offer.price) * 100);
    } else if (c.discount_type === "free_shipping" && !offer.is_free_shipping && (offer.shipping_cost ?? 0) > 0) {
      saving = offer.shipping_cost ?? 0;
      estPrice = offer.price;
    } else {
      continue;
    }

    if (saving > bestSaving) {
      bestSaving = saving;
      bestOut = { code: c.code ?? null, title: c.title, discount_pct: pct, estimated_price: estPrice };
    }
  }
  return bestOut;
}

export interface OfferOut {
  store_id: string;
  store_name: string;
  product_id: string | null;
  title: string;
  brand: string | null;
  price: number;
  original_price: number | null;
  discount_pct: number | null;
  savings: number | null;
  url: string;
  image_url: string | null;
  gallery_images: string[] | null;
  available_sizes: string[];
  variant_name: string | null;
  in_stock: boolean;
  shipping_cost: number | null;
  total_price: number;
  is_free_shipping: boolean;
  shipping_label: string;
  free_shipping_threshold: number | null;
  courier: string | null;
  coupon_code?: string | null;
  coupon_title?: string | null;
  coupon_discount_pct?: number | null;
  estimated_coupon_price?: number | null;
}

export interface MatchedProductOut {
  id: string;
  canonical_name: string;
  brand: string | null;
  image_url: string | null;
  gallery_images: string[] | null;
  gender: string | null;
  offers: OfferOut[];
  best_price: number | null;
  highest_price: number | null;
  cross_store_savings: number | null;
  distinct_store_count?: number;
  best_offer_size_count?: number | null;
  broad_stock_best_price?: number | null;
}

interface InternalProduct extends MatchedProductOut {
  category: string | null;
  available_sizes: string[];
  lexical_score: number;
  semantic_similarity: number;
  rrf_score: number;
  relevance_score: number;
  matched_entity_count: number;
  matched_exact_count?: number;
  matched_distinctive_alpha?: boolean;
  matched_digit_exact: boolean;
  freshest_checked_at_ms: number;
}

interface RawOfferRow {
  id: string;
  product_id: string | null;
  store_id: string;
  store_name: string;
  raw_title: string;
  current_price: number;
  original_price: number | null;
  discount_pct: number | null;
  product_url: string;
  image_url: string | null;
  gallery_images: string[] | null;
  available_sizes: string[] | null;
  shipping_cost: number | null;
  free_shipping_threshold: number | null;
  courier: string | null;
  last_checked_at?: string | null;
  products?: {
    id?: string;
    canonical_name?: string;
    brand?: string | null;
    category?: string | null;
    gender?: string | null;
    image_url?: string | null;
    gallery_images?: string[] | null;
  } | null;
}

interface RpcProductRow {
  id: string;
  canonical_name: string;
  brand: string | null;
  category: string | null;
  gender: string | null;
  image_url: string | null;
  gallery_images: string[] | null;
  lexical_score: number;
  offers: Array<{
    id: string;
    product_id: string | null;
    store_id: string;
    store_name: string;
    raw_title: string;
    current_price: number;
    original_price: number | null;
    discount_pct: number | null;
    product_url: string;
    image_url: string | null;
    gallery_images: string[] | null;
    available_sizes: string[] | null;
    shipping_cost: number | null;
    free_shipping_threshold: number | null;
    courier: string | null;
    last_checked_at?: string | null;
  }>;
}

// ============================================================================
// Hard Product-Type & Quality Compatibility Gating
// ============================================================================

const GLOBAL_JUNK_RE = /\b(furygan|dainese|alpinestars|d3o\s*ghost|protezion[ei]\s+gomit|vetus|scambiatore\s+calore|garlando|calciobalilla|biliardino|barbie|bambol[ae]|panzerglass|vetro\s*temp[ea]?rato|pellicol[ae]|idrogel|hydrogel|screen\s*protector|protezion[ei]\s*(?:lo\s*)?schermo|sportenzia|second\s*hand|ricondizionat[ao]|trixie|pettorina\s+cani|cuccia|guinzagli[oi]|victorinox|invertika|birkenstock|chris\s*king|nothreadset|griplock|schwalbe)\b/i;

const KIDS_MARKER_RE = /(?:^|\s|\(|–|-)(?:junior|jr|bambin[oi]|kids?|youth|ragazz[oi](?:\/a)?)(?:\s|$|\)|\/)/i;

const BIKE_HARDWARE_RE = /\b(serie\s+sterzo|sistema\s+sterzo|headset|attacco\s+manubrio|supporto\s+manubrio|movimento\s+centrale|pignoni|guarnitura|pastiglie|disco\s+freno|forcella|tubeless|pedali?|copertone|pneumatic[oi]|cuffi[ae]\s+integrat[ae]|is42)\b/i;

export const FOOTWEAR_PRODUCT_TYPES = new Set<ProductType>([
  "shoes", "trail_shoes", "padel_shoes", "tennis_shoes",
  "basketball_shoes", "volleyball_shoes", "football_boots",
]);

const APPAREL_SIZE_ONLY_RE = /^(?:xxxs|xxs|xs|s|m|l|xl|xxl|xxxl|2xl|3xl|xs\/s|s\/m|m\/l|l\/xl|unica|one\s*size|os)$/i;
const SHOE_RANGE_SIZE_RE = /^(?:3[4-9]|4[0-9])-(?:3[5-9]|4[0-9])$/;

export function sanitizeOfferSizesForCategory(
  rawSizes: unknown,
  categoryOrPt: string | null | undefined,
): string[] {
  const arr = Array.isArray(rawSizes) ? rawSizes.map((s) => String(s ?? "").trim()).filter(Boolean) : [];
  if (arr.length === 0) return [];
  const lowCat = (categoryOrPt ?? "").toLowerCase().trim();
  const isFootwear = FOOTWEAR_PRODUCT_TYPES.has(lowCat as ProductType) ||
    ["shoes", "running_shoes", "trail_running", "football_boots", "basketball", "tennis"].includes(lowCat);
  const isNonWearable = ["eyewear", "gps_watch", "bike_computer", "heart_rate_monitor", "racket", "padel_racket", "tennis_racket", "hydration", "pack", "smart_trainer", "trainer", "nutrition"].includes(lowCat);

  if (isFootwear) {
    // Reject pure apparel letter tags ("S", "M", "L", "XS") scraped into shoe offers
    return arr.filter((s) => !APPAREL_SIZE_ONLY_RE.test(s));
  }
  if (isNonWearable) {
    // Reject shoe size ranges ("35-39", "40-43", "44-47") scraped into sunglasses/electronics/rackets
    return arr.filter((s) => !SHOE_RANGE_SIZE_RE.test(s) && !/^(?:3[5-9]|4[0-9])(?:[.,]5)?$/.test(s));
  }
  return arr;
}

export function isFringeShoeResidueOffer(
  availableSizes: string[],
  isFootwear: boolean,
): boolean {
  if (!isFootwear || availableSizes.length === 0) return false;
  if (availableSizes.length >= 3) return false;
  // Single residual size (e.g. only ["36.5"] or ["46.5"] or ["48.5"]) or 2 extreme sizes
  if (availableSizes.length === 1) {
    const n = Number(normalizeSize(availableSizes[0]));
    return Number.isFinite(n) && n >= 30 && n <= 52;
  }
  const nums = availableSizes
    .map((s) => Number(normalizeSize(s)))
    .filter((n) => Number.isFinite(n) && n >= 30 && n <= 52);
  if (nums.length === 0) return false;
  return nums.every((n) => n < 37 || n >= 46);
}

export function sortOffersForUsableBestPrice(
  offers: OfferOut[],
  opts: { hasExplicitSize: boolean; isFootwear: boolean },
): OfferOut[] {
  const totalOf = (o: OfferOut) => o.total_price ?? Math.round((o.price + (o.shipping_cost ?? 0)) * 100) / 100;
  if (opts.hasExplicitSize || !opts.isFootwear) {
    return [...offers].sort((a, b) => totalOf(a) - totalOf(b));
  }
  const usable = offers.filter((o) => !isFringeShoeResidueOffer(o.available_sizes ?? [], true));
  const fringe = offers.filter((o) => isFringeShoeResidueOffer(o.available_sizes ?? [], true));
  usable.sort((a, b) => totalOf(a) - totalOf(b));
  fringe.sort((a, b) => totalOf(a) - totalOf(b));
  return usable.length > 0 ? [...usable, ...fringe] : fringe;
}

function isApparelOnlySizes(sizes: string[]): boolean {
  if (!sizes || sizes.length === 0) return false;
  const hasShoeNum = sizes.some((s) => /\b(3[4-9]|4[0-9]|5[0-2])\b/.test(String(s)));
  if (hasShoeNum) return false;
  return sizes.every((s) =>
    /^(?:[23]?x?[sml]|unica|one\s*size|os|xs\/s|s\/m|m\/l|l\/xl)$/i.test(String(s).trim())
  );
}

export function isProductCompatible(
  prod: {
    canonical_name: string;
    brand: string | null;
    category?: string | null;
    gender?: string | null;
    best_price: number | null;
    available_sizes?: string[];
    offers: Array<{ title: string; url: string }>;
  },
  productType: ProductType | null,
  rawQuery = "",
  useCase: UseCase | null = null,
  requestedBrand: string | null = null,
): boolean {
  const cat = (prod.category ?? "").toLowerCase().trim();
  const brand = (prod.brand ?? "").toLowerCase().trim();
  const cname = (prod.canonical_name ?? "").toLowerCase();
  const pGender = (prod.gender ?? "").toLowerCase().trim();
  const offerTitleText = prod.offers.slice(0, 1).map((o) => o.title ?? "").join(" ").toLowerCase();
  // Use canonical name + primary offer only so a single noisy secondary offer cannot poison an entire multi-store cluster!
  const titleText = `${cname} ${brand} ${offerTitleText}`;
  const fullText = titleText;
  const qLow = normalizeQueryTypos(rawQuery).toLowerCase();
  const bestPrice = prod.best_price ?? 0;
  const userExplicitlyAskedBrand = Boolean(requestedBrand && requestedBrand.trim().toLowerCase() === brand);

  // 1. Global junk & non-sport filter (allow if user explicitly searched that brand;
  // do NOT nuke an entire brand-new cluster just because 1 single offer is refurbished/junk!)
  if (cat === "non_sport") return false;
  if (!userExplicitlyAskedBrand) {
    if (GLOBAL_JUNK_RE.test(`${cname} ${brand}`)) return false;
    if (prod.offers.length > 0 && prod.offers.every((o) => GLOBAL_JUNK_RE.test((o.title ?? "").toLowerCase()))) {
      return false;
    }
  }

  // 2. Kids / Junior / Nike Youth ("Nike Y ...") filter unless explicitly requested
  if (!/\b(junior|jr|bambin[oi]|kids?|youth|ragazz[oi])\b/.test(qLow)) {
    if (pGender === "junior" || KIDS_MARKER_RE.test(cname)) return false;
    if (prod.offers.length > 0 && prod.offers.every((o) => KIDS_MARKER_RE.test((o.title ?? "").toLowerCase()))) {
      return false;
    }
  }

  // 3. Bike hardware filter unless cycling hardware query
  if (!/\b(bici|ciclismo|sterzo|headset|bike|freno|pedali|tubeless)\b/.test(qLow)) {
    if (BIKE_HARDWARE_RE.test(fullText)) return false;
  }

  if (!productType) return true;

  const blocked = getBlockedCategoriesForProductType(productType);
  // Category-resilience: for apparel tops/pants/jackets, if canonical_name or offer title/URL
  // unambiguously signals the target garment (e.g. "Maglia Manica Lunga" misclassified as trail_running),
  // let the switch below perform authoritative text-level gating instead of blind DB-category rejection.
  const hasExplicitLongSleeveSignal = /\b(long[\s-]*sleeve|longsleeve|manic(?:a|he)\s*lung(?:a|he)|radical\s*airflow\s*nxt|aero[\s-]*fit\s*radical\s*airflow|radical\s*airflow\s*maglia|l\/s\b|\bls\b)\b/.test(fullText);
  if (blocked && cat && blocked.includes(cat)) {
    const allowCategoryOverride = productType === "long_sleeve_top" &&
      hasExplicitLongSleeveSignal &&
      ["trail_running", "running_shoes", "shoes", "outdoor", "gear"].includes(cat);
    if (!allowCategoryOverride) return false;
  }

  switch (productType) {
    case "shoes":
    case "trail_shoes": {
      if (isApparelOnlySizes(prod.available_sizes ?? [])) return false;
      // Block apparel/tech/accessories/mats/insoles/bike racks & tires/headsets/non-shoe gear/slides/kids suffixes/football stud codes/backpacks
      // Guard colorway "Polar Blue"/"Polar White" and mid-cut footwear from false rejection!
      const titleForShoeBlock = titleText
        .replace(/\bpolar[\s/-]+(?:blue|white|grey|gray|green|black|red|pink|mist|night|ice|teal|navy|silver|beige)\b/gi, " ")
        .replace(/\bmid[\s-]*cut\b/gi, " ");
      if (/\b(attacch[oi]|attacco\s+m\d+|gw\s+l\d+|\bsci\b|t[\s-]*rex|smartwatch|orologi[o]?|garmin|amazfit|polar|suunto|coros|igpsport|bsc\d+|ciclocomputer|bike\s*computer|portabici|biciclett[ae]|antifurto|tappetino|yogamat|yoga\s*mat|solett[ae]|insole|plantar[ei]|lacci\b|stringhe\b|deodorant|impermeabilizzant|asciugascarpe|telo\s*microfibra|asciugaman[oi]|towel|borracc(?:ia|e)|bottigli[ae]|soft\s*flask|zain[oi]|backpack|\d{1,2}l\b|calz[ae]|calzin[oi]|socks?|socquette|light\s*crew|t[\s-]*shirt|magli[ae]|magliett[ae]|long\s*sleeve|manic(?:a|he)|canott[ae]|singlet|snglt|tank\b|crop\b|cropped|tee\b|jsy\b|jersey\b|top\s*ss\b|crew\s*top\b|trk\s*jkt\b|pant\s*kp\b|dry\s*park\d*|park\s*20\b|woven\b|felp[ae]|hoodie|hooded|polare|fleece|giacc(?:a|he)|jacket|jkt\b|piumin[oi]|tuta\b|completo\b|pantaloncin[oi]|shorts?|leggings?|tights?|calzamagli[ae]|fuseaux|pantalon[ie]|pants\b|coscial[ei]|gonn[ae]|skirt|2in1|2\s*in\s*1|cappellin[oi]|cappell[oi]|\bcap\b|snapback|pro\s+crown|mitchell\s*(?:&|and)\s*ness|boston\s*celtics|chicago\s*bulls|los\s*angeles\s*lakers|new\s*era|berr+ett[oi]|beanie|besanie|visier[ae]|headband|scaldacollo|scaldamuscoli|balaclava|neck\s*gaiter|gaiter\b|bandana|manicott[oi]|marsupi[oi]|run\s*belt|armband|porta\s*smartphone|borson[ei]|bors[ae]|sacca\b|tote\b|duffel|guant[oi]|gloves|occhial[ie]|adattatore\s*ottico|gel\s*energetico|barrett[ae]|isonam|rull[oi]|casc(?:o|hi)|helmet|racchett[ae]|pala\s*padel|reggisen[oi]|\bbra\b|slip\b(?!\s*[\-]?ins)|boxer\b|bikini|maillot|crankbrothers|cuffi[ae]|scarpin[oi]|calcio|calcetto|futsal|mercurial|predator|\bfg\b|\bag\b|\bsg\b|\btf\b|copertone|pneumatic|24x1|rig\s*24|pallon[ei]|playground\s*8p|panno\s*pulizia|cintura\s*porta|\bps\b|\btd\b|\bgs\b|infant|toddler|neonat[io]|marvel|spider[\s-]*man|disney|minnie|paw\s*patrol)\b/.test(titleForShoeBlock)) {
        return false;
      }
      if (!/\bpadel\b/.test(qLow) && /\b(padel|bullpadel|siux|starvie)\b/.test(fullText)) {
        return false;
      }
      if (!brand && cname.trim().split(/\s+/).length < 2) {
        return false;
      }
      if (!/\b(ciabatt[ae]|slide|slides|recovery|recupero|sandal[oi]|infradito)\b/.test(qLow)) {
        if (/\b(ciabatt[ae]|adilette|slides?|infradito|klapki|sandal[oi])\b/.test(fullText)) return false;
      }
      if (/\b(running|corsa|corridore|maraton[ae]|mezza\s*maratona)\b/.test(qLow) && !/\b(lifestyle|casual|sneaker|skate|tennis|padel)\b/.test(qLow)) {
        if (/\b(vl\s*court|grand\s*court|breaknet|stan\s*smith|superstar|gazelle|samba|campus|court\s*vision|club\s*c\b|hoops\s*\d|advantage\b|arena\s*tr1|ubersonic|cybersonic|barricade|defiant|solecourt|avacourt|gel[\s-]*resolution|court\s*ff|solution\s*speed|premura|jet\s*mach|jet\s*tera|jet\s*viva|tutte\s*(?:le\s*)?superfici|all\s*court|terra\s*battuta|clay\b)\b/.test(fullText)) {
          return false;
        }
      }
      // Cycling shoes (Sidi, Fizik, Northwave, DMT, SPD/Look cleat shoes) must NOT pollute running queries!
      if (
        productType === "shoes" &&
        !/\b(bici|ciclismo|cycling|mtb|gravel|spd|strada\s+cicl|sidi|fizik|northwave)\b/.test(qLow)
      ) {
        if (
          ["sidi", "fizik", "northwave", "dmt"].includes(brand) ||
          /\b(?:spd[\s-]*sl|\bspd\b|look\s*keo|ciclismo|cycling\s*shoes?|strada\s*fast\s*\d)\b/.test(fullText)
        ) {
          return false;
        }
      }
      if (!/\b(shox|air\s*force|force\s*1|dunk|cortez|blazer|lifestyle|casual|street|air\s*max\s*(?:90|95|97|plus|tn))\b/.test(qLow)) {
        if (/\b(shox|air\s*force|force\s*1|dunk\b|cortez|blazer\s*mid|blazer\s*low|air\s*max\s*(?:90|95|97|plus|tn)|street\s*jam|kappa\s*(?:kombat|kontroll))\b/.test(fullText)) return false;
      }
      if (!/\b(pista|chiodat|spike|atletica|campestre|cross\s*country|\bxcs\b|dragonfly|maxfly|avanti|ambition|evospeed|salto|giavellotto|javelin|jump|rugby|pallamano|handball|golf|boxe|boxing|wrestling|baseball|cricket|sollevamento\s*pesi|weightlifting)\b/.test(qLow)) {
        if (/\b(chiodat[ae]|atletica\s+leggera|tacchett[aei]|track\s*(?:and\s*)?field|\bxcs\b|evospeed|long\s*jump|high\s*jump|triple\s*jump|javelin|pole\s*vault|discus|shot\s*put|hurdle|adizero\s*(?:avanti|ambition|finesse|zg)|prime\s*sp|distancestar|sprintstar|throwstar|jumpstar|dragonfly|maxfly|zoom\s*rival|metaspeed\s*(?:md|sp|ld)|rugby|pallamano|handball|golf\b|boxing\b|wrestling\b|baseball\b|cricket\b|weightlifting\b|sollevamento\s*pesi)\b/.test(fullText)) {
          return false;
        }
      }
      // Gym / weightlifting / CrossFit shoes (Dropset, Metcon, Nano, TriBase, Romaleos) must NOT pollute running queries!
      if (
        productType === "shoes" &&
        !/\b(palestra|gym|crossfit|hyrox|pesi|forza|funzional|sollevamento|squat|stacco|dropset|metcon|nano|tribase|romaleos|savaleos)\b/.test(qLow)
      ) {
        if (/\b(dropset|metcon|nano\s*(?:x\d*|gym|flex)|tribase|romaleos|savaleos|tyr\s*cxt)\b/.test(fullText)) {
          return false;
        }
      }
      // Vice versa: pure road running shoes must NOT pollute explicit gym/squat/CrossFit queries!
      if (
        productType === "shoes" &&
        (useCase === "gym_hyrox" || /\b(squat|sollevamento\s+pesi|crossfit|stacco|pesistica)\b/.test(qLow))
      ) {
        const isGymModel = /\b(dropset|metcon|nano|tribase|romaleos|savaleos|tyr\s*cxt|fuse|free\s*metcon|reign|cloud\s*x|rapidmove|amplimove|gym|training|crossfit|hyrox|squat|lift|fitness)\b/.test(fullText);
        const isPureRoadRun = /\b(novablast|nimbus|bondi|clifton|ghost|glycerin|pegasus|vomero|vaporfly|alphafly|adios\s*pro|metaspeed|cumulus|supernova|triumph|1080|kayano|adrenaline)\b/.test(cname);
        if (isPureRoadRun && !isGymModel) {
          return false;
        }
      }
      // For road/marathon/half-marathon running queries without trail/hiking cues, reject dedicated trail-only lines & hiking boots
      if (
        productType === "shoes" &&
        !/\b(trail|sterrato|montagna|sentier[oi]|fango|trek|hiking|escursion|mtn\s*trainer|scarpon[ei])\b/.test(qLow) &&
        /\b(corsa|running|maraton[ae]|mezza\s*maratona|gara|strada|asfalto|lenti)\b/.test(qLow)
      ) {
        if (cat === "trail_running" || cat === "outdoor" || /\b(speedcross|speedgoat|mafate|trabuco|hierro|cascadia|bushido|ultra\s*raptor|peregrine|zegama|wildhorse|prodigio|terrex\s*agravic|mtn\s*trainer|scarpon[ei]|mid\s+gtx|hiking|trekking)\b/.test(fullText)) {
          return false;
        }
      }
      // Require positive footwear category OR positive shoe/model signal OR EU shoe sizes (prevents random gear/food/racks leaking via semantic search!)
      const isShoeCategory = ["running_shoes", "shoes", "trail_running", "outdoor", "fitness"].includes(cat);
      if (!isShoeCategory) {
        const hasPositiveShoeCue = /\b(scarp[ae]|shoes?|sneakers?|running|trail|pegasus|vomero|vaporfly|alphafly|invincible|structure|nimbus|kayano|cumulus|novablast|superblast|metaspeed|clifton|bondi|speedgoat|mach|rincon|mafate|ghost|glycerin|cascadia|hyperion|adrenaline|endorphin|triumph|ride|peregrine|adizero|dropset|ultraboost|supernova|terrex|cloudmonster|cloudsurfer|cloudboom|cloudrunner|wave\s*(?:rider|sky|rebellion|inspire)|fresh\s*foam|fuelcell|1080|deviate\s*nitro|velocity\s*nitro|speedcross|ultra\s*raptor|bushido|lone\s*peak)\b/.test(fullText);
        const hasEuShoeSizes = (prod.available_sizes ?? []).some((s) => {
          const n = Number(normalizeSize(s));
          return Number.isFinite(n) && n >= 35 && n <= 49;
        });
        if (!hasPositiveShoeCue && !hasEuShoeSizes) return false;
      }
      // Block casual/kids court sneakers on running/alternative queries
      if (
        productType === "shoes" &&
        (useCase === "max_cushion" || useCase === "stability" || useCase === "daily_trainer" || useCase === "road_racing" || useCase === "tempo_speed" || /\b(corsa|running|maraton|bondi|clifton|nimbus|pegasus|ghost)\b/.test(qLow)) &&
        !/\b(casual|lifestyle|streetwear|sneaker|bambin|junior|kids)\b/.test(qLow)
      ) {
        if (/\b(tensaur|grand\s*court|breaknet|stan\s*smith|hoops|vl\s*court|advantage\s*\d*|court\s*vision|court\s*borough|velociti\s*low|gazelle|samba|campus|superstar|forum\s*low|dedicate|terra\s*battuta|tutte\s*superfici|all[\s-]*court|clay\b|sportstyle|tennis\b|padel\b)\b/.test(cname)) {
          return false;
        }
        if (bestPrice > 0 && bestPrice < 35) return false;
      }
      if (bestPrice > 0 && bestPrice < 22) return false;
      return true;
    }

    case "leggings_tights": {
      if (/\b(scarp[ae]|shoe|shoes|sneakers?|calz[ae]|calzin[oi]|socks?|magli[ae]|t[\s-]*shirt|shirt\b|tee\b|top\b|jsy\b|jersey|short[\s-]*sleeve|manic(?:a|he)|canott[ae]|singlet|giacc(?:a|he)|jacket|felp[ae]|hoodie|orologi[o]?|zain[oi]|cappellin[oi]|reggisen[oi]|\bbra\b)\b/.test(fullText)) {
        return false;
      }
      // Require positive leggings/tights/calzamaglia/fuseaux signal — NEVER accept shoes, socks, or loose shorts!
      return /\b(leggings?|leggins|tights?|tight|calzamagli[ae]|fuseaux|pantacollant|collant)\b/.test(fullText);
    }

    case "shorts": {
      if (/\b(scarp[ae]|shoe|shoes|sneakers?|calz[ae]|calzin[oi]|socks?|magli[ae]|t[\s-]*shirt|shirt\b|tee\b|top\b|short[\s-]*sleeve|manic(?:a|he)|canott[ae]|singlet|giacc(?:a|he)|jacket|orologi[o]?|zain[oi]|cappellin[oi])\b/.test(fullText)) {
        return false;
      }
      return /\b(pantaloncin[oi]|shorts?\b(?!\s*[-]?\s*sleeve)|ciclisti|sprinter|bermuda|coscial[ei]|2in1|2\s*in\s*1|5in|7in|3in|4in|9in)\b/.test(fullText);
    }

    case "pants": {
      if (/\b(scarp[ae]|shoe|shoes|sneakers?|calz[ae]|calzin[oi]|socks?|magli[ae]|t[\s-]*shirt|shirt\b|tee\b|top\b|short[\s-]*sleeve|manic(?:a|he)|canott[ae]|singlet|giacc(?:a|he)|jacket|orologi[o]?|zain[oi]|cappellin[oi])\b/.test(fullText)) {
        return false;
      }
      return /\b(pantalon[ie]|pants?|joggers?|leggings?|tights?|calzamagli[ae]|fuseaux|pantaloncin[oi]|shorts?\b(?!\s*[-]?\s*sleeve)|track\s*pant)\b/.test(fullText);
    }

    case "long_sleeve_top": {
      if (!userExplicitlyAskedBrand && CASUAL_NON_SPORT_BRANDS.has(brand)) return false;
      if (/\b(scarp[ae]|shoe|sneaker|cappellin[oi]|cappell[oi]|\bcap\b|berr+ett[oi]|scaldacollo|scaldamuscoli|balaclava|neckwear|neckwarmer|calz[ae]|calzin[oi]|socks?|pantaloncin[oi]|shorts?|leggings?|tights?|calzamagli[ae]|pantalon[ie]|zain[oi]|bors[ae]|sacca\b|tote\b|orologi[o]?|occhial[ie]|piumin[oi]|giacc(?:a|he)|jacket|jkt\b|canott[ae]|singlet|sleeveless|smanicat[ao]|senza\s*maniche|gilet\b|vest\b|manic(?:a|he)\s*cort[ae]|short[\s-]*sleeve|reggiseno|\bbra\b|cooling\s*sleeve)\b/.test(fullText)) {
        return false;
      }
      if (!/\b(calcio|inter|squadra|replica|stadium|partita)\b/.test(qLow)) {
        if (/\b(calcio\s*replica|stadium\s*se|pre[\s-]*partita|maglia\s*(?:da\s*)?calcio)\b/.test(fullText)) {
          return false;
        }
      }
      // Note: "polar" matches fleece ONLY when brand is not Polar (watch brand)
      const isPolarFleece = /\bpolar\b/.test(fullText) && brand !== "polar" && !/\b(vantage|pacer|grit|ignite|h10|h9|verity|watch|orologi)\b/.test(fullText);
      return isPolarFleece || /\b(long[\s-]*sleeve|longsleeve|long[\s-]*t\b|climate\s+shirt|manic(?:a|he)\s*lung(?:a|he)|l\/s\b|\bls\b|half[\s-]*zip|quarter[\s-]*zip|mezza\s*zip|zip\s*(?:a\s*)?1\s*[\/\s]\s*[24]|1\s*[\/\s]\s*[24][\s-]*(?:di\s+)?zip|zip\s*(?:a\s*)?met[aà]\s*lunghezza|termic[aohe]|therma[\s-]*fit|active\s*warm|warmalite|warm\b|midlayer|mid[\s-]*layer|fleece|felp[ae]|pile\b|girocollo|crewneck|crew\s*neck|pullover|mock\b|first\s*layer|base\s*layer|strato\s*base|wolf\s*grid|wolf\s*tree|wolf\s*lichen|chinati|tuff\s*fleece|radical\s*airflow\s*nxt|aero[\s-]*fit\s*radical\s*airflow|radical\s*airflow\s*maglia)\b/.test(fullText);
    }

    case "short_sleeve_top": {
      if (!userExplicitlyAskedBrand && CASUAL_NON_SPORT_BRANDS.has(brand)) return false;
      if (/\b(scarp[ae]|shoe|sneaker|cappellin[oi]|\bcap\b|calz[ae]|calzin[oi]|pantaloncin[oi]|shorts?|leggings?|tights?|pantalon[ie]|zain[oi]|orologi[o]?|giacc(?:a|he)|jacket|canott[ae]|singlet|reggiseno|\bbra\b|long[\s-]*sleeve|manic(?:a|he)\s*lung(?:a|he))\b/.test(fullText)) {
        return false;
      }
      return /\b(t[\s-]*shirt|tshirt|magli[ae]|magliett[ae]|short[\s-]*sleeve|manic(?:a|he)\s*cort[ae]|top\s*ss|jsy\s*ss|tee\b|top\b)\b/.test(fullText);
    }

    case "singlet_top":
      return /\b(canott[ae]|canottier[ae]|singlet|tank\s*top|sleeveless|smanicat[ao])\b/.test(fullText);

    case "top": {
      if (!userExplicitlyAskedBrand && CASUAL_NON_SPORT_BRANDS.has(brand)) return false;
      if (/\b(scarp[ae]|shoe|sneaker|cappellin[oi]|\bcap\b|calz[ae]|calzin[oi]|socks?|pantaloncin[oi]|shorts?|leggings?|tights?|calzamagli[ae]|pantalon[ie]|zain[oi]|orologi[o]?|occhial[ie]|giacc(?:a|he)|jacket)\b/.test(fullText)) {
        return false;
      }
      return cat === "top" || cat === "apparel" || /\b(t[\s-]*shirt|tshirt|magli[ae]|magliett[ae]|canott[ae]|singlet|long[\s-]*sleeve|short[\s-]*sleeve|manic(?:a|he)|felp[ae]|hoodie|zip|top|tee\b)\b/.test(fullText);
    }

    case "jacket": {
      if (/\b(scarp[ae]|shoe|sneaker|pantaloncin[oi]|shorts?|leggings?|calz[ae]|calzin[oi]|orologi[o]?|smartwatch)\b/.test(fullText)) return false;
      return /\b(giacc(?:a|he)|jacket|jkt\b|antivento|windbreaker|k[\s-]*way|gilet|vest|shell|guscio|impermeabil[ei]|rain)\b/.test(fullText);
    }

    case "socks": {
      if (/\b(scarp[ae]|shoe|sneaker|magli[ae]|t[\s-]*shirt|pantaloncin[oi]|giacc(?:a|he)|orologi[o]?)\b/.test(fullText) && !/\b(calz[ae]|calzin[oi]|calzetton[ei]|socks?)\b/.test(cname)) return false;
      return /\b(calz[ae]|calzin[oi]|calzetton[ei]|socks?|quarter\s*sock|crew\s*sock|ankle\s*sock|no\s*show)\b/.test(fullText);
    }

    case "headwear": {
      if (/\b(scarp[ae]|shoe|sneaker|magli[ae]|pantalon[ie]|giacc(?:a|he)|orologi[o]?|calz[ae])\b/.test(fullText)) return false;
      return /\b(cappellin[oi]|cappell[oi]|berrett[oi]|beanie|visier[ae]|visor|fascia\s*testa|headband|scaldacollo|neckwarmer|\bcap\b|guant[oi]|gloves)\b/.test(fullText);
    }

    case "heart_rate_monitor": {
      if (bestPrice <= 0) return false;
      if (!/\b(ricambi[oi]|replacement|cinghi[ae]|cavo|caricabatteri)\b/.test(qLow)) {
        if (/\b(ricambi[oi]|replacement|cinghi[ae]|cavo\b|ricarica|caricabatteri|usb)\b/.test(fullText)) {
          return false;
        }
        if (bestPrice < 18) return false;
      }
      // Allow HRMs that mention watch/bike-computer compatibility (e.g. "Garmin HRM-Pro compatibile Forerunner/Fenix")
      const isExplicitHrm = /\b(fasc(?:ia|e|ie)\s*cardio|fasc(?:ia|e|ie)\s*hrm|\bhrm\b|h10|h9|verity|oh1|trackr\s*hr|tickr|heart\s*rate|heartrate|cardiofrequenzimetro)\b/.test(cname);
      const hrmCheckText = isExplicitHrm
        ? fullText.replace(/\b(?:compatibil[ei]|per|abbinabil[ei]|works\s+with)\s+(?:con\s+)?(?:garmin\s+|polar\s+|suunto\s+|coros\s+)?(?:forerunner|fenix|instinct|epix|venu|vivoactive|enduro|edge|vantage|pacer|grit|ignite|watch|orologi[oi]?)(?:\s*[/,e]\s*(?:forerunner|fenix|instinct|epix|venu|vivoactive|enduro|edge|vantage|pacer|grit|ignite|\d+))*/gi, " ")
        : fullText;
      if (/\b(forerunner|fenix|instinct|epix|venu|vivoactive|enduro|marq|tactix|approach|vantage|pacer|grit|ignite|suunto\s*(?:race|vertical|run)|coros\s*(?:pace|apex|vertix)|amazfit|smartwatch|orologi[o]?|ciclocomputer|garmin\s*edge|\bedge\s*\d+|bsc\d+|elemnt|bryton\s*rider|speed\s*sensor|cadence|cadense|cadenza|power\s*meter|misuratore\s*(?:di\s*)?potenza|zbike|smart\s*bike|rull[oi]|fanale|luce\b|radar\b|calz[ae]|scarp[ae]|magli[ae]|pantalon[ie]|pellicol[ae]|cover|custodi[ae]|supporto|staff[ae])\b/.test(hrmCheckText)) {
        return false;
      }
      const allUrlsText = prod.offers.map((o) => o.url).join(" ").toLowerCase();
      if (/\bh10\b/.test(qLow) && (/\b(?:h9|h7|verity|oh1)\b/.test(fullText) || /\b(?:h9|h7|connettivita-h9)\b/.test(allUrlsText))) {
        return false;
      }
      return /\b(fasc(?:ia|e|ie)\s*cardio|fasc(?:ia|e|ie)\s*hrm|\bhrm\b|h10|h9|verity|oh1|trackr\s*hr|tickr|heart\s*rate|heartrate|frequenza\s*cardiaca|sensore\s*cardiaco|cardiofrequenzimetro)\b/.test(fullText);
    }

    case "gps_watch": {
      const isExplicitWatch = /\b(forerunner|f[eē]nix\s*(?:[56789e]\b|solar|sapphire|pro|amoled)|instinct\s*(?:[23e]\b|solar|crossover|tactical)|epix|venu\s*\d|v[ií]voactive|enduro|marq|tactix|coros\s+(?:pace|apex|vertix)|polar\s+(?:vantage|pacer|grit|ignite)|suunto\s+(?:race|vertical|run|ocean)|amazfit\s+(?:t[\s-]*rex|cheetah|balance))\b/.test(cname);
      const watchCheckText = isExplicitWatch
        ? fullText.replace(/\b(?:con|includ[ea]|bundle|\+|e)\s+(?:vetro\s+\w+\s+e\s+)?(?:cinturin[oi]|strap|fascia\s*cardio|hrm(?:\s*\w+)?|silicone)(?:\s+in\s+\w+)?\b/gi, " ")
        : fullText;
      if (/\b(ciclocomputer|bike\s*computer|contachilometri|contatore|igpsport|bsc\d+|igs\d+|garmin\s*edge|\bedge\s*(?:130|530|540|830|840|1030|1040|1050|explore|mtb)\b|bryton|wahoo\s*elemnt|varia\s+radar|etrex|gpsmap|map\s+h1|cinturin[oi]|cinghia|strap|bracelet|bracciale|quickfit|pellicol[ae]|cover|custodi[ae]|cav[oi]|caricatore|caricabatteri[ae]|ricarica|usb|adattatore|accessorio\s+orologio|staff[ae]|supporto|support\b|mount|protezion[ei]|idrogel|hydrogel|vetro\s*temp[ea]rato|screen\s*protector|sportenzia|\b(?:18|20|22|24|26)\s*mm\b.*\b(?:tessuto|silicone|serie|nylon|pelle|cinturin|cinghia)\b|gilet|zaino|backpack|borracc|felp[ae]|pile\b|polo\b|t[\s-]*shirt|magli[ae]|giacc(?:a|he)|pantalon[ie]|scarp[ae]|chaussures?|shoes?|sneakers?|ciabatt[ae]|slides?|tacchett[aei]|fascia\s*cardio|hr\s*belt|shrm|coros\s+beat|\bhrm\b|\bh10\b|\bh9\b|\breel\b|fishing|mulinello|pesca|anello|helio\s*ring|smart\s*ring|oura|ultrahuman|casio|g[\s-]*shock|gma[\s-]|baby[\s-]*g|edifice|nixon|komono|swatch|fossil|sector|citizen|seiko|12k|3k|18k|racchett[ae]|padel|siux|telaio|mips|casc[oh]|helmet|smith\s+vantage|rollerblade|ruote|coperta\s+(?:di\s+)?sicurezza|big3|racer\s+pacer|ignite\s+(?:pro|select)|charged\s+vantage|jordan\s+\d+|second\s*hand|ricondizionat)\b/.test(watchCheckText)) {
        return false;
      }
      // Block cheap non-GPS fitness bands / toy watches on GPS / running watch queries
      if ((/\b(corsa|running|gps|maratona|triathlon|trail|forerunner|coros\s+pace|polar\s+pacer)\b/.test(qLow) || useCase === "running_watch") && !/\b(band|braccialetto|xiaomi|redmi|haylou|motorola|fitpaddy|forever|bip|unite)\b/.test(qLow)) {
        if (/\b(smart\s*band|mi\s*band|moto\s*fit|haylou|hifuture|fitpaddy|fitwatch|forever\s*sw|canyon|lotus|liu\s*jo|amazfit\s+bip|polar\s+unite)\b/.test(fullText)) return false;
      }
      // Block golf-only / dive-only / aviation watches when user asked for running watches or non-golf GPS watches
      if ((/\b(corsa|running|maratona|forerunner|coros\s+pace|polar\s+pacer)\b/.test(qLow) || useCase === "running_watch") && !/\b(golf|subacque|dive|immersion|aviazione|nautic)\b/.test(qLow)) {
        if (/\b(approach\s*[sgz]?\d*|golf|ct10|descent\s*(?:mk|g)\d*|subacquea|quatix|d2\s*(?:air|mach)|marq\s*golfer)\b/.test(fullText)) return false;
      }
      if (bestPrice > 0 && bestPrice < 65) return false;
      return /\b(garmin|forerunner|f[eē]nix\s*(?:[56789e]\b|solar|sapphire|pro|amoled)|instinct\s*(?:[23e]\b|solar|crossover|tactical|40|45|50)|epix|venu|v[ií]voactive|enduro|marq|tactix|polar\s+(?:vantage|pacer|grit|ignite|unite|sportwatch|street\s+x)|suunto\s+(?:race|vertical|run|9|5|7|ocean|2)|coros\s+(?:pace|apex|vertix|nomad|activity\s+tracker)|amazfit\s+(?:t[\s-]*rex|trex|cheetah|balance|active|gtr|gts|bip|falcon|stratos)|apple\s+watch|galaxy\s+watch|smartwatch|sportwatch)\b/.test(fullText);
    }

    case "bike_computer": {
      const isExplicitBikeComp = /\b(garmin\s*edge|\bedge\s*(?:130|530|540|830|840|1030|1040|1050|explore|mtb)\b|wahoo\s*elemnt|elemnt\s*(?:roam|bolt)|hammerhead\s*karoo|bryton\s*rider|igpsport|bsc\d+)\b/.test(cname);
      const bcCheckText = isExplicitBikeComp
        ? fullText.replace(/\b(?:con|bundle|kit|\+)\s+(?:supporto|staffa|mount|fascia\s*cardio|sensori?)\b/gi, " ")
        : fullText;
      if (/\b(supporto|support\b|sostegno|staff[ae]|manubrio|mount(?:ing|s)?|closethegap|cockpit|out[\s-]*front|k[\s-]*edge|cassette|vitesses?|pacco\s*pignoni|adattatore|adapter|custodi[ae]|cover|pellicol[ae]|cinturin[oi]|fascia\s*cardio|forerunner|fenix|instinct|venu|scarp[ae]|magli[ae]|casco)\b/.test(bcCheckText)) return false;
      if (bestPrice > 0 && bestPrice < 38) return false;
      return /\b(garmin\s*edge|\bedge\s*(?:130|530|540|830|840|1030|1040|1050|explore|mtb)\b|ciclocomputer|bike\s*computer|contachilometri|wahoo\s*elemnt|bryton|igpsport|bsc\d+|hammerhead|karoo)\b/.test(fullText);
    }

    case "eyewear": {
      const isExplicitEyewear = /\b(occhial[ie]|sutro|radar|jawbreaker|holbrook|encoder|bisphaera|sphaera|sunglasses)\b/.test(cname) && !/^oakley\s+lenti\b/.test(cname);
      const ewCheckText = isExplicitEyewear
        ? fullText.replace(/\b(?:con|includ[ea])\s+(?:custodi[ae]|astuccio)(?:\s+rigid[oa])?\b/gi, " ")
        : fullText;
      if (/\b(lenti\s*occhiali|lent[ei]\s*(?:di\s*)?ricambio|replacement\s*lens|lente\s+visor|mascher[ae]\s*(?:da\s*)?(?:sci|snow|four|revent|redster|floz|spark|accuri)|custodi[ae]|astuccio|scarp[ae]|magli[ae]|cappellin[oi]|casco|helmet)\b/.test(ewCheckText)) return false;
      if (cname.startsWith("oakley lenti ") || cname.startsWith("rudy project lenti ") || /\bmaschera\b/.test(cname)) return false;
      return cat === "eyewear" || /\b(occhial[ie]|oakley|sutro|radar|jawbreaker|holbrook|encoder|bisphaera|sphaera|bliz|rudy\s*project|smith|sunglasses|100%|julbo|bolle|boll[eé]|uvex|salice|poc|koo|goodr|alba\s*optics)\b/.test(fullText);
    }

    case "hydration": {
      if (/\b(scarp[ae]|shoe|sneaker|magli[ae]|t[\s-]*shirt|pantaloncin[oi]|giacc(?:a|he)|calz[ae]|orologi[o]?|cappellin[oi])\b/.test(fullText)) return false;
      if (!/\b(valanga|airbag|scialpinismo|freeride|skialp|avabag)\b/.test(qLow)) {
        if (/\b(avabag|airbag|litric|jetforce|alpride|abs\s*airbag)\b/.test(fullText)) return false;
      }
      if (/\b(trail|running|corsa|idratazion|gilet|vest|maraton|ultra)\b/.test(qLow)) {
        if (/\b(commute|computer|laptop|notebook|ufficio|scuola|lavoro|trolley|valigia|viaggio|\bpc\b)\b/.test(fullText)) return false;
      }
      if (/\b(zain[oi]|backpack)\b/.test(qLow) && !/\b(borracc|flask|bottigli|gilet|vest)\b/.test(qLow)) {
        return /\b(zain[oi]|backpack|pack)\b/.test(fullText) && !/\b(borracc(?:ia|e)|soft\s*flask)\b/.test(cname);
      }
      return /\b(gilet|vest|active\s*skin|adv\s*skin|sense\s*pro|zain[oi]|backpack|pack|borracc(?:ia|e)|bottle|flask|camelbak|idratazione|hydration|quiver)\b/.test(fullText);
    }

    case "padel_racket": {
      const isExplicitRacket = /\b(racchett[ae]|pala\b|vertex|hack|at10|ml10|viper|veron|metalbone|adipower)\b/.test(cname) && bestPrice >= 38;
      const prCheckText = isExplicitRacket
        ? fullText.replace(/\b(?:con\s+(?:borsa|custodia|protezione|fodero)|grip\s+hesacore|sistema\s+hesacore)\b/gi, " ")
        : fullText;
      if (/\b(scarp[ae]|shoe|magli[ae]|t[\s-]*shirt|pantaloncin[oi]|shorts?|calz[ae]|pallin[ae]|ball\b|balls\b|tub[oi]\b|box\s+\d+|overgrip|\bgrip\b|nastro|tape|protezion[ei]|wallet|portachiavi|bors[ae]|borson[ei]|zain[oi]|paletero|occhial[ie]|cappellin[oi]|telo\b|asciugaman|pala\s+terra|senza\s+manico)\b/.test(prCheckText)) return false;
      if (!/\btest\b/.test(qLow) && /\b(?:racchett[ae]\s+test|test\s+padel|pala\s+test|demo\s+racket)\b/.test(fullText)) return false;
      if (bestPrice > 0 && bestPrice < 38) return false;
      return /\b(bullpadel|nox|babolat|head|siux|starvie|kuikma|enebe|drop\s*shot|black\s*crown|dunlop|joma|metalbone|adipower|racchett[ae]|pala\b|vertex|hack|at10|ml10|viper|veron)\b/.test(fullText);
    }

    case "tennis_racket": {
      if (/\b(scarp[ae]|shoe|magli[ae]|pantaloncin[oi]|calz[ae]|overgrip|cord[ae]|pallin[ae]|ball\b|tub[oi]\b|bors[ae]|borson|zain[oi]|fascia|polsin)\b/.test(fullText)) return false;
      if (bestPrice > 0 && bestPrice < 40) return false;
      return /\b(racchett[ae]|telaio|pure\s*drive|pure\s*aero|ezone|vcore|percept|blade|pro\s*staff|clash|speed|radical|gravity|t[\s-]*fight|babolat|yonex|wilson|head|tecnifibre)\b/.test(fullText);
    }

    case "football_boots": {
      if (/\b(magli[ae]|jersey|jsy\b|t[\s-]*shirt|pantaloncin[oi]|shorts?|calz[ae]|calzetton[ei]|socks?|parastinch[oi]?|shin\s*guard|shinguard|flylite|superlock|guant[oi]|pallon[ei]|borson[ei]|zain[oi]|nikecourt|tennis|padel|basket|pegasus|clifton|nimbus|bondi|novablast|ghost|glycerin|speedgoat)\b/.test(fullText)) return false;
      return /\b(scarpin[oi]|calcio|calcetto|futsal|mercurial|superfly|vapor\s*(?:1[567]|club|academy|pro|elite)|tiempo|phantom|predator|copa|future|magnetico|f50|top\s*sala|top\s*flex|morelia|monarcida|furon|tekela|ultra\s*(?:5|match|play|pro|ultimate)|king\s+(?:ultimate|pro|match|top)|\bfg\b|\bag\b|\btf\b|\bmg\b|\bsg\b|\bic\b|\btt\b)\b/.test(fullText);
    }

    case "basketball_shoes": {
      if (/\b(nimbus|bondi|clifton|novablast|cumulus|kayano|ghost|glycerin|speedgoat|magli[ae]|canott[ae]|pantaloncin[oi]|calz[ae]|pallon[ei]|padel|premura|juan\s*lebron|sonicsmash|pala\b|racchett)\b/.test(fullText)) return false;
      return cat === "basketball" || /\b(basket|pallacanestro|lebron|kobe|giannis|luka|caitlin|sabrina|kd\s*\d+|book\s*\d+|ja\s*\d+|gt\s*cut|ae\s*\d+|mb\.?0?\d+|two\s*wxy|way\s+of\s+wade|harden|dame|jordan|curry|kyrie)\b/.test(fullText);
    }

    case "padel_shoes": {
      if (isApparelOnlySizes(prod.available_sizes ?? [])) return false;
      if (bestPrice > 0 && bestPrice < 25) return false;
      if (/\b(nimbus|bondi|clifton|novablast|cumulus|kayano|ghost|glycerin|pegasus|vomero|vaporfly|alphafly|speedgoat|magli[ae]|pantaloncin[oi]|shorts?|calz[ae]|racchett[ae]|pala\b|pallin[ae]|overgrip|\bgrip\b|bors[ae]|borson[ei]|zain[oi]|paletero|marsupi[oi]|cube\b|telo\b)\b/.test(fullText)) return false;
      return /\b(padel|premura|sonicsmash|jet\s*viva|jet\s*mach|crazyquick|solution\s*speed|gel[\s-]*resolution|motion\s*pro|bela\s*pro|at10\s*lux|premier\s*major|hack\s*vibram|vertex\s*vibram|challenger\s*\d+|slam\b|clay|omni|herringbone)\b/.test(fullText);
    }

    case "tennis_shoes": {
      if (/\b(nimbus|bondi|clifton|novablast|cumulus|kayano|ghost|glycerin|pegasus|speedgoat|magli[ae]|pantaloncin[oi]|calz[ae]|racchett[ae]|pallin[ae])\b/.test(fullText)) return false;
      return /\b(tennis|terra\s*battuta|clay|resolution|court\s*ff|dedicate|nikecourt|barricade|vapor|challenger|rush\s*pro|jet\s*mach)\b/.test(fullText);
    }

    case "volleyball_shoes": {
      if (/\b(nimbus|bondi|clifton|novablast|cumulus|kayano|ghost|glycerin|pegasus|speedgoat|magli[ae]|pantaloncin[oi]|calz[ae]|pallon[ei]|ginocchier[ae])\b/.test(fullText)) return false;
      return /\b(pallavolo|volley|spike|sky\s*elite|metarise|wave\s*lightning|wave\s*momentum|netburner|upcourt|gel[\s-]*task)\b/.test(fullText);
    }

    case "swim": {
      if (/\b(scarp[ae]|oakley|sutro|radar|jawbreaker|magli[ae]|pantaloncin[oi]|calz[ae]|orologi[o]?|ciclocomputer)\b/.test(fullText)) return false;
      return /\b(occhialin[oi]|goggles|nuot[ao]|piscina|arena|speedo|biofuse|futura|cobra|swipe|tyr|nabaiji|costum[ei]|cuffi[ae])\b/.test(fullText);
    }

    case "winter_sports":
      return /\b(sci|ski|snowboard|scarpon[ei]|mascher[ae]|attacch[oi]|atomic|rossignol|nordica|tecnica|dalbello|salomon)\b/.test(fullText);

    case "nutrition":
      return /\b(gel|barrett[ae]|integrator[ei]|sali|maltodestrin|enervit|maurten|sis|namedsport|carboidrati|isotonico|proteine)\b/.test(fullText);

    case "smart_trainer": {
      if (/\b(tappetino|\bmat\b|massaggi|schiuma|foam|corpetto|cassette|ruota\s+libera|yoke\s+n\s+roll|adattatore|desk|copertone|scarp[ae]|magli[ae])\b/.test(fullText)) return false;
      if (bestPrice > 0 && bestPrice < 120) return false;
      return /\b(rull[oi]|trainer|kickr|tacx|elite|direto|suito|justo|zwift)\b/.test(fullText);
    }

    case "headphones": {
      if (/\b(scarp[ae]|shoe|sneaker|magli[ae]|pantalon|cappellin|nuoto\s+cuffia\s+silicone|cuffia\s+da\s+nuoto|custodi[ae]|cavo)\b/.test(fullText)) return false;
      return /\b(shokz|aftershokz|openrun|openswim|openfit|opendots|openmove|opencomm|suunto\s+(?:wing|sonic)|conduzione\s+ossea|bone\s+conduction|auricolar[ei]|cuffi[ae]|headphone|earphone|earbud)\b/.test(fullText);
    }

    case "recovery": {
      if (/\b(scarp[ae]|shoe|magli[ae]|pantalon)\b/.test(fullText)) return false;
      return /\b(theragun|therabody|hyperice|compex|normatec|reboots|jetboots|recoveryair|elettrostimolator|massagg|foam\s*roller|rull[oi]\s+massagg)\b/.test(fullText);
    }

    case "sports_bra": {
      if (/\b(scarp[ae]|shoe|pantalon|shorts?|leggings?)\b/.test(fullText)) return false;
      return /\b(reggisen[oi]|\bbra\b|brassier)\b/.test(fullText);
    }

    case "bags": {
      if (/\b(scarp[ae]|shoe|magli[ae]|pantalon)\b/.test(fullText)) return false;
      return /\b(borson[ei]|bors[ae]|duffel|paletero|gym\s*bag|tote|sacca)\b/.test(fullText);
    }

    case "slides": {
      return /\b(ciabatt[ae]|adilette|slides?|infradito|sandal[oi]|ora\s+recovery|reelax|flip[\s-]*flop|zoccol[oi])\b/.test(fullText);
    }

    default:
      return true;
  }
}

// ============================================================================
// Bilingual Catalog Term Expansion & Sanitization
// ============================================================================

// Brand-neutral category synonyms (safe to combine with ANY brand!)
const GENERIC_CATEGORY_SYNONYMS: Partial<Record<ProductType, string[]>> = {
  leggings_tights: ["leggings", "tights", "calzamaglia", "fuseaux", "tight"],
  shorts: ["shorts", "pantaloncini", "ciclisti"],
  pants: ["pantaloni", "pants", "tights", "leggings"],
  long_sleeve_top: ["manica lunga", "long sleeve", "long t", "maniche lunghe", "ls", "1/4 zip", "half zip", "maglia termica"],
  short_sleeve_top: ["t-shirt", "maglietta", "maglia", "manica corta", "maniche corte", "short sleeve"],
  singlet_top: ["canotta", "singlet", "tank"],
  top: ["maglia", "t-shirt", "manica lunga", "long sleeve"],
  jacket: ["giacca", "jacket", "antivento"],
  socks: ["calze", "socks", "calzini"],
  headwear: ["cappellino", "cap", "berretto", "visiera"],
  heart_rate_monitor: ["fascia cardio", "hrm", "sensore frequenza cardiaca", "heart rate"],
  bike_computer: ["ciclocomputer", "bike computer", "gps bici"],
  gps_watch: ["orologio gps", "smartwatch", "sportwatch", "orologio"],
  eyewear: ["occhiali", "sunglasses", "occhiali sportivi"],
  hydration: ["zaino idratazione", "gilet running", "soft flask", "borraccia"],
  swim: ["occhialini", "costume nuoto", "cuffia nuoto"],
  padel_racket: ["racchetta padel", "pala padel"],
  padel_shoes: ["scarpe padel", "padel"],
  tennis_racket: ["racchetta tennis"],
  football_boots: ["scarpe calcio", "scarpini", "calcetto"],
  basketball_shoes: ["scarpe basket", "basket"],
  tennis_shoes: ["scarpe tennis", "tennis"],
  volleyball_shoes: ["scarpe pallavolo", "volley", "pallavolo"],
  slides: ["ciabatte", "sandali", "adilette", "slides"],
};

// Brand-specific flagship seeds used ONLY when no brand filter is active (prevents cross-brand pollution like "Garmin polar h10"!)
const BRANDLESS_CATEGORY_FLAGSHIPS: Partial<Record<ProductType, string[]>> = {
  shoes: ["asics novablast", "brooks ghost", "hoka clifton", "nike pegasus", "saucony ride", "new balance 1080"],
  trail_shoes: ["salomon speedcross", "hoka speedgoat", "brooks cascadia", "asics trabuco", "la sportiva"],
  heart_rate_monitor: ["polar h10", "polar h9", "garmin hrm"],
  bike_computer: ["garmin edge", "igpsport", "bryton", "wahoo elemnt"],
  gps_watch: ["forerunner 265", "forerunner 165", "coros pace", "suunto race", "suunto run", "polar pacer", "polar vantage", "forerunner 55", "garmin fenix"],
  eyewear: ["oakley", "sutro", "radar", "rudy project"],
  hydration: ["active skin", "adv skin", "camelbak"],
  swim: ["arena", "speedo"],
  padel_racket: ["bullpadel vertex", "bullpadel hack", "nox at10", "babolat viper", "adidas metalbone", "head speed", "siux"],
  padel_shoes: ["babolat premura", "asics sonicsmash", "joma padel slam", "asics padel challenger"],
  tennis_racket: ["pure drive", "pure aero", "ezone", "wilson blade"],
  football_boots: ["mercurial", "predator", "phantom", "tiempo", "top sala"],
  basketball_shoes: ["lebron", "luka", "kobe", "giannis", "jordan"],
  tennis_shoes: ["resolution", "court ff", "nikecourt", "barricade"],
  volleyball_shoes: ["sky elite", "wave lightning"],
  slides: ["adilette", "ora recovery", "oofos", "reelax", "ciabatte"],
};

// Iconic road running models by brand (used when user asks e.g. "New Balance da corsa" / "Hoka da donna"
// so normalized catalog names like "New Balance 1080 V15" / "Hoka Clifton 9" ALWAYS surface ahead of trail/niche lines!)
const BRAND_ROAD_SHOE_FLAGSHIPS: Record<string, string[]> = {
  "new balance": ["new balance 1080", "new balance 880", "new balance rebel", "new balance more", "new balance 860", "new balance supercomp"],
  "hoka": ["hoka clifton", "hoka bondi", "hoka mach", "hoka arahi", "hoka rincon", "hoka skyflow"],
  "nike": ["nike pegasus", "nike vomero", "nike structure", "nike zoom fly", "nike vaporfly", "nike invincible"],
  "asics": ["asics novablast", "asics nimbus", "asics cumulus", "asics kayano", "asics superblast", "asics gt 2000"],
  "brooks": ["brooks ghost", "brooks glycerin", "brooks adrenaline", "brooks hyperion", "brooks launch"],
  "saucony": ["saucony ride", "saucony triumph", "saucony endorphin", "saucony guide", "saucony kinvara"],
  "adidas": ["adidas supernova", "adidas adizero", "adidas boston", "adidas ultraboost", "adidas adistar"],
  "mizuno": ["mizuno wave rider", "mizuno wave sky", "mizuno wave inspire", "mizuno wave rebellion"],
  "on": ["on cloudmonster", "on cloudsurfer", "on cloudrunner", "on cloudflow", "on cloudeclipse"],
  "puma": ["puma velocity nitro", "puma deviate nitro", "puma magnify nitro", "puma foreverrun"],
};

// Iconic road RACE / marathon / half-marathon models by brand
export const BRAND_RACE_SHOE_FLAGSHIPS: Record<string, string[]> = {
  "new balance": ["new balance supercomp elite", "new balance sc elite", "new balance rebel", "new balance supercomp pacer"],
  "hoka": ["hoka cielo x1", "hoka rocket x", "hoka mach x", "hoka mach"],
  "nike": ["nike vaporfly", "nike alphafly", "nike zoom fly", "nike streakfly"],
  "asics": ["asics metaspeed sky", "asics metaspeed edge", "asics magic speed", "asics superblast", "asics novablast"],
  "brooks": ["brooks hyperion elite", "brooks hyperion max", "brooks hyperion"],
  "saucony": ["saucony endorphin pro", "saucony endorphin elite", "saucony endorphin speed", "saucony sinistro"],
  "adidas": ["adidas adizero adios pro", "adidas adizero takumi sen", "adidas adizero boston", "adidas adizero evo sl"],
  "mizuno": ["mizuno wave rebellion pro", "mizuno wave rebellion flash", "mizuno wave rebellion", "mizuno hyperwarp"],
  "on": ["on cloudboom strike", "on cloudboom echo", "on cloudboom", "on cloudflow"],
  "puma": ["puma deviate nitro elite", "puma fast-r", "puma deviate nitro"],
};

export type UseCase =
  | "road_racing"
  | "tempo_speed"
  | "max_cushion"
  | "stability"
  | "daily_trainer"
  | "walking_comfort"
  | "trail_technical"
  | "trail_waterproof"
  | "gym_hyrox"
  | "padel_control"
  | "padel_power"
  | "football_turf"
  | "football_fg"
  | "running_watch"
  | "outdoor_multisport"
  | "trail_watch_maps"
  | "compression_socks"
  | "cycling_bottle"
  | "ski_thermal"
  | "winter_thermal";

export function detectUseCase(query: string, productType: ProductType | null): UseCase | null {
  const q = normalizeQueryTypos(query).toLowerCase();
  if (!q) return null;
  if (productType === "trail_shoes") {
    return /\b(gtx|gore[\s-]*tex|impermeabil|pioggia|waterproof)\b/.test(q) ? "trail_waterproof" : "trail_technical";
  }
  if (productType === "shoes") {
    if (/\b(hyrox|crossfit|palestra|gym|squat|sollevamento\s+pesi|pesi|forza|funzional|dropset|metcon|nano|tribase)\b/.test(q)) return "gym_hyrox";
    // Stability MUST beat max_cushion when BOTH pronatore and pesante/85kg appear!
    if (/\b(stabil[ei]|pronat\w*|iperpronat\w*|antipronazione|piede\s+piatt\w*|piedi\s+piatt\w*|arco\s+basso|supporto\s+arco)\b/.test(q)) {
      return "stability";
    }
    if (/\b(camminare|camminata|stare\s+in\s+piedi|tutto\s+il\s+giorno|passeggi\w*|lavoro\s+in\s+piedi)\b/.test(q)) {
      return "walking_comfort";
    }
    const hasHeavyOrBeginnerComfortCue = /\b(?:(?:8\d|9\d|1\d{2})\s*kg|prima\s+mezza(?:\s+maratona)?|principiant|tallon|ginocch|schiena|fascite|sovrappeso)\b/.test(q);
    const hasExplicitSpeedRaceCue = /\b(gara|gare|racing|competitiv|piastra\s+in\s+carbonio|super[\s-]*scarp|record|pb|vaporfly|alphafly|adios\s*pro|metaspeed|endorphin\s*(?:pro|elite))\b/.test(q);
    if (hasHeavyOrBeginnerComfortCue && !hasExplicitSpeedRaceCue) {
      return "max_cushion";
    }
    if (/\b(mezza\s+maratona|maraton[ae]|gara|gare|racing|competitiv|piastra\s+in\s+carbonio|super[\s-]*scarp|record|pb|21k|42k|vaporfly|alphafly|adios\s*pro|metaspeed|endorphin\s*(?:pro|elite))\b/.test(q)) {
      return "road_racing";
    }
    if (/\b(tempo\s*run|ripetute|veloce|veloci|reattiv[aeoi]|lavori\s+veloci|fartlek|10k|5k)\b/.test(q)) {
      return "tempo_speed";
    }
    if (/\b(ammortizzat|max\s*cushion|morbide?|lungh[ei]|ginocch|schiena|tallonite|fascite|recupero|pesant[ei]|8[05]\s*kg|9\d\s*kg|1\d{2}\s*kg)\b/.test(q)) {
      return "max_cushion";
    }
    if (/\b(corsa|running|allenamento|quotidian|daily|principiant|iniziare)\b/.test(q)) {
      return "daily_trainer";
    }
  }
  if (productType === "socks" && /\bcompression\w*\b/.test(q)) {
    return "compression_socks";
  }
  if (productType === "hydration" && /\bborracc\w*\b/.test(q) && /\b(ciclismo|bici|bike|termic\w*)\b/.test(q)) {
    return "cycling_bottle";
  }
  if ((!productType || productType === "long_sleeve_top" || productType === "top" || productType === "winter_sports") && /\b(sci|neve|snow|montagna|scialpinismo)\b/.test(q) && /\btermic\w*\b/.test(q)) {
    return "ski_thermal";
  }
  if (productType === "padel_racket") {
    if (/\b(controllo|rotond|maneggevol|difesa|principiant|precis|sweet\s*spot)\b/.test(q)) return "padel_control";
    if (/\b(potenza|diamante|attacco|smash|aggressiv)\b/.test(q)) return "padel_power";
  }
  if (productType === "football_boots") {
    if (/\b(calcetto|sintetic|futsal|tf\b|turf|indoor|calcio\s*a\s*[57])\b/.test(q)) return "football_turf";
    if (/\b(erba\s+naturale|terreno\s+compatto|fg\b|sg\b)\b/.test(q)) return "football_fg";
  }
  if (productType === "gps_watch") {
    if (/\b(mappe\s+offline|mappe\s+topograf|batteria\s+lunga|lunga\s+durata|autonomia)\b/.test(q)) return "trail_watch_maps";
    if (/\b(trail|montagna|outdoor|multisport|mappe|ultra|triathlon|fenix|vertical|apex|vertix)\b/.test(q)) return "outdoor_multisport";
    if (/\b(corsa|running|maratona|10k|allenamento|forerunner|coros\s+pace|polar\s+pacer|suunto\s+run)\b/.test(q)) return "running_watch";
  }
  if (/\b(termic|invern|freddo|fleece|pile|therma)\b/.test(q)) return "winter_thermal";
  return null;
}

export const BRANDLESS_CATEGORY_FLAGSHIPS_EXPORT = BRANDLESS_CATEGORY_FLAGSHIPS;
const TECH_FABRIC_STRIP_RE = /\b(fresh\s*foam\s*x?|fuelcell|air\s+zoom|gel[\s-]+|ua\s+charged)\b/gi;

const APPAREL_SYNONYM_TYPES = new Set<ProductType>([
  "leggings_tights", "shorts", "pants", "long_sleeve_top", "short_sleeve_top",
  "singlet_top", "top", "jacket", "socks", "headwear",
]);

const CLEAN_FILLER_RE = /\b(da\s+corsa|per\s+correre|per\s+la\s+corsa|da\s+running|per\s+running|miglior[ie]?|offerte?|prezz[oi](?:\s+(?:massimo|max|minimo|min|minore|maggiore|inferiore|superiore|pi[uù]\s+(?:basso|alto)|ridotto|contenuto|accessibile))?|sotto\s*(?:i|ai|gli|le|di)?\s*€?\s*\d+(?:[.,]\d+)?\s*(?:€|euro|eur)?|sopra\s*(?:i|ai|gli|le|di)?\s*€?\s*\d+(?:[.,]\d+)?\s*(?:€|euro|eur)?|meno\s*di\s*€?\s*\d+(?:[.,]\d+)?\s*(?:€|euro|eur)?|pi[uù]\s*di\s*€?\s*\d+(?:[.,]\d+)?\s*(?:€|euro|eur)?|fino\s*a(?:i|gli)?\s*€?\s*\d+(?:[.,]\d+)?\s*(?:€|euro|eur)?|entro\s*(?:i|ai|gli)?\s*€?\s*\d+(?:[.,]\d+)?\s*(?:€|euro|eur)?|non\s+(?:oltre|pi[uù]\s*di)\s*€?\s*\d+(?:[.,]\d+)?\s*(?:€|euro|eur)?|tra\s*€?\s*\d+(?:[.,]\d+)?\s*(?:€|euro|eur)?\s*e\s*€?\s*\d+(?:[.,]\d+)?\s*(?:€|euro|eur)?|taglia\s*\S+|tg\.?\s*\S+|misura\s*\S+|numero\s*\S+|spedizione\s+(?:gratuita|gratis)|in\s+(?:sconto|offerta|saldo)|scontat[aeio]|saldi|uomo|donna|unisex|rimuovi\s+limite\s+di\s+prezzo|senza\s+limiti\s+di\s+budget|tutti\s+i\s+(?:brand|generi|colori|negozi)|tutte\s+le\s+(?:marche|taglie)|rimuovi\s+(?:le\s+)?esclusion[ei]|ordine\s+consigliato|marca\s+|con\s+prezzo\s+minore)\b/gi;

export function buildCatalogSearchTerms(opts: {
  rawQuery?: string | null;
  keywords?: string[];
  brand?: string | null;
  productType?: ProductType | null;
  useCase?: UseCase | null;
  entityTokens?: string[];
  isComparison?: boolean;
  hasStoreFilter?: boolean;
}): string[] {
  const brand = opts.brand?.trim() || null;
  const brandLow = brand?.toLowerCase() ?? "";
  const pt = opts.productType ?? null;
  const entityTokens = opts.entityTokens ?? [];
  const isComparison = Boolean(opts.isComparison);
  const out: string[] = [];
  const seen = new Set<string>();

  const hasConflictingBrand = (text: string): boolean => {
    if (!brandLow || isComparison) return false;
    const foundBrands = extractAllBrands(text);
    return foundBrands.some((b) => {
      const bL = b.toLowerCase();
      if (bL === brandLow) return false;
      // Allow Nike + Jordan family together
      if ((brandLow === "nike" && bL === "jordan") || (brandLow === "jordan" && bL === "nike")) return false;
      return true;
    });
  };

  const add = (term: string) => {
    let clean = normalizeQueryTypos(term)
      .replace(/>>+/g, " ")
      .replace(/€\s*\d+(?:[.,]\d+)?|\b\d+(?:[.,]\d+)?\s*€|\b(?:<=?|>=?)\s*\d+(?:[.,]\d+)?/g, " ")
      .replace(CLEAN_FILLER_RE, " ");
    clean = stripStoreMentions(clean);
    clean = clean.replace(/\s+/g, " ").trim();
    // For shoe queries, strip generic "scarpe"/"scarpa"/"shoes" so canonical names like "Hoka Clifton 9" match
    if (pt === "shoes" || pt === "trail_shoes") {
      clean = clean.replace(/\b(scarp[ae]|shoes?|running|corsa)\b/gi, " ").replace(/\s+/g, " ").trim();
    }
    if (!clean || clean.length < 2) return;
    if (hasConflictingBrand(clean)) return;
    // Normalize "gore-tex" / "goretex" -> "gtx" FIRST because canonical_name uses "Gtx" across 1,200+ shoes/jackets!
    if (/\bgore[\s-]*tex\b|\bgoretex\b/i.test(clean)) {
      const gtxVariant = clean.replace(/\bgore[\s-]*tex\b|\bgoretex\b/gi, "gtx").replace(/\s+/g, " ").trim();
      const gLow = gtxVariant.toLowerCase();
      if (gtxVariant.length >= 3 && gLow !== brandLow && !seen.has(gLow)) {
        seen.add(gLow);
        out.push(gtxVariant);
      }
    }
    const low = clean.toLowerCase();
    // NEVER allow bare brand name alone when we know the productType or specific entityTokens!
    if ((pt || entityTokens.length > 0) && brandLow && low === brandLow) return;
    if ((pt || entityTokens.length > 0) && KNOWN_BRANDS.some((b) => b.toLowerCase() === low)) return;
    if (!seen.has(low)) {
      seen.add(low);
      out.push(clean);
    }
    // Also add tech-fabric-stripped variant (e.g. "New Balance Fresh Foam 1080" -> "New Balance 1080", "Asics Gel-Nimbus" -> "Asics Nimbus")
    // because normalizer.py strips TECH_FABRICS from products.canonical_name!
    if (TECH_FABRIC_STRIP_RE.test(clean)) {
      const stripped = clean.replace(TECH_FABRIC_STRIP_RE, " ").replace(/\s+/g, " ").trim();
      const sLow = stripped.toLowerCase();
      if (stripped.length >= 3 && sLow !== low && sLow !== brandLow && !KNOWN_BRANDS.some((b) => b.toLowerCase() === sLow) && !seen.has(sLow)) {
        seen.add(sLow);
        out.push(stripped);
      }
    }
    // General compound / alpha-digit expansion (e.g. "Asics super blast 3" -> "Asics superblast 3",
    // "On cloud monster 3" -> "On cloudmonster 3", "Salomon xt6" -> "Salomon xt 6", "Salomon xt 6" -> "Salomon xt6")
    if (entityTokens.length > 0) {
      for (const compVar of generateCompoundTermVariants(clean, brand)) {
        const cLow = compVar.toLowerCase();
        if (cLow !== brandLow && !KNOWN_BRANDS.some((b) => b.toLowerCase() === cLow) && !seen.has(cLow)) {
          seen.add(cLow);
          out.push(compVar);
        }
      }
    }
  };

  // 1. When ONLY an ambiguous sub-brand (e.g. "acg") AND an apparel productType exist,
  // put SPECIFIC sub-brand + apparel-synonym terms FIRST so hats/caps/bags matching bare "Nike acg" NEVER crowd them out!
  // For specific named models (e.g. ["radical", "airflow", "nxt"]), keywords & exact entity phrase go FIRST.
  const entityPhrase = entityTokens.join(" ");
  const isSubBrandOnlyEntity = entityTokens.length === 1 &&
    AMBIGUOUS_MULTI_SPORT_SUBBRANDS.has(entityTokens[0].toLowerCase());
  if (isSubBrandOnlyEntity && !isComparison && pt && APPAREL_SYNONYM_TYPES.has(pt) && GENERIC_CATEGORY_SYNONYMS[pt]) {
    for (const syn of GENERIC_CATEGORY_SYNONYMS[pt]!.slice(0, 6)) {
      add(brand ? `${brand} ${entityPhrase} ${syn}` : `${entityPhrase} ${syn}`);
    }
  }

  // 2. Clean LLM/caller keywords
  for (const kw of opts.keywords ?? []) {
    const cleaned = normalizeQueryTypos(kw)
      .replace(/>>+/g, " ")
      .replace(CLEAN_FILLER_RE, " ")
      .replace(/\s+/g, " ")
      .trim();
    if (!cleaned) continue;
    // If exact model tokens exist (non-comparison), accept keywords sharing at least one exact, compound, or fuzzy entity token
    if (entityTokens.length > 0 && !isComparison) {
      const sharesEntity = matchEntityTokensAgainstText(entityTokens, cleaned).matchedCount > 0;
      if (!sharesEntity) continue;
    }
    add(cleaned);
  }

  // 3. Exact entity / model query anchor (placed BEFORE generic synonyms for named models)
  if (entityTokens.length > 0 && !isComparison) {
    if (brand) add(`${brand} ${entityPhrase}`);
    add(entityPhrase);
    if (!isSubBrandOnlyEntity && pt && APPAREL_SYNONYM_TYPES.has(pt) && GENERIC_CATEGORY_SYNONYMS[pt]) {
      for (const syn of GENERIC_CATEGORY_SYNONYMS[pt]!.slice(0, 3)) {
        add(brand ? `${brand} ${entityPhrase} ${syn}` : `${entityPhrase} ${syn}`);
      }
    }
  }

  // 4. For category + brand (or pure category) queries without specific model tokens, expand brand-safe bilingual synonyms & flagship seeds!
  const rawLow = (opts.rawQuery ?? "").toLowerCase();
  // Backpack / trail vest queries (e.g. "Zaino trekking 30 litri", "zaino trail 12 litri"): expand clean catalog search terms without volume unit lock
  if (pt === "hydration" && /\b(zain[oi]|backpack|gilet|vest|trekking|escursion|trail|30\s*l(?:itr[oi])?|20\s*l(?:itr[oi])?|12\s*l(?:itr[oi])?|40\s*l(?:itr[oi])?)\b/i.test(rawLow)) {
    const volMatch = rawLow.match(/\b(\d{1,2})\s*(?:l|lt|litr[oi])\b/i);
    const vol = volMatch ? volMatch[1] : null;
    if (/\b(trail|running|corsa|ultra|gilet|vest|idratazion)\b/i.test(rawLow)) {
      if (vol) {
        add(brand ? `${brand} trail ${vol}` : `adv skin ${vol}`);
        add(brand ? `${brand} active skin ${vol}` : `active skin ${vol}`);
      }
      for (const ts of ["salomon active skin", "salomon adv skin", "zaino trail", "gilet idratazione", "camelbak"]) {
        add(ts);
      }
    } else {
      if (vol) {
        add(brand ? `${brand} zaino ${vol}` : `zaino ${vol}l`);
        add(brand ? `${brand} zaino ${vol} l` : `zaino ${vol}`);
      }
      for (const bs of [
        brand ? `${brand} zaino trekking` : "zaino trekking",
        brand ? `${brand} zaino` : "zaino montagna",
        brand ? `${brand} backpack` : "zaino 30 l",
        "deuter zaino",
        "osprey zaino",
      ]) {
        add(bs);
      }
    }
  }
  // Trekking / hiking footwear queries (e.g. "Scarponi trekking La Sportiva")
  if (pt === "trail_shoes" && /\b(scarpon[ei]|trekking|hiking|escursion|montagna)\b/i.test(rawLow)) {
    if (brandLow === "la sportiva") {
      for (const lsSeed of ["la sportiva gtx", "la sportiva ultra raptor", "la sportiva tx5", "la sportiva tx4", "la sportiva bushido", "la sportiva aequilibrium"]) {
        add(lsSeed);
      }
    } else if (brand) {
      for (const gs of [`${brand} gtx`, `${brand} mid gtx`, `${brand} trekking`, `${brand} scarponi`]) {
        add(gs);
      }
    }
  }
  if (entityTokens.length === 0 && (pt === "trail_shoes" || pt === "shoes") && (opts.useCase === "trail_waterproof" || /\b(gtx|gore[\s-]*tex|goretex|waterproof|impermeabil[ei])\b/i.test(rawLow))) {
    const gtxSeeds = brand
      ? [`${brand} gtx`, `${brand} waterproof`]
      : pt === "trail_shoes"
        ? ["speedcross gtx", "speedgoat gtx", "cascadia gtx", "trabuco gtx", "peregrine gtx", "trail gtx", "gtx", "gore tex", "waterproof"]
        : ["pegasus gtx", "ghost gtx", "clifton gtx", "gtx", "waterproof"];
    for (const gs of gtxSeeds) add(gs);
  }
  if (entityTokens.length === 0 && pt === "padel_racket" && opts.useCase === "padel_control" && !brand) {
    for (const ps of ["control", "ctrl", "counter", "nox at10", "ml10", "bullpadel"]) {
      add(ps);
    }
  }
  if (entityTokens.length === 0 && pt === "shoes" && !brand && (opts.useCase === "road_racing" || opts.useCase === "tempo_speed")) {
    for (const rc of [
      "vaporfly", "adios pro", "endorphin pro", "metaspeed", "deviate nitro elite",
      "alphafly", "cielo x", "wave rebellion", "endorphin speed", "superblast",
    ]) {
      add(rc);
    }
  }
  if (entityTokens.length === 0 && pt === "shoes" && !brand && opts.useCase === "max_cushion") {
    for (const mc of [
      "asics nimbus", "hoka bondi", "brooks glycerin", "saucony triumph",
      "nike vomero", "new balance 1080", "on cloudmonster", "saucony hurricane", "asics superblast",
    ]) {
      add(mc);
    }
  }
  if (entityTokens.length === 0 && pt === "shoes" && !brand && opts.useCase === "stability") {
    for (const stSeed of [
      "asics kayano", "brooks adrenaline", "hoka arahi", "saucony tempus",
      "mizuno wave inspire", "new balance 860", "asics gt 2000", "hoka gaviota",
    ]) {
      add(stSeed);
    }
  }
  if (entityTokens.length === 0 && pt === "shoes" && !brand && opts.useCase === "gym_hyrox") {
    for (const gymSeed of [
      "nike metcon", "reebok nano", "adidas dropset", "under armour tribase",
      "puma fuse", "tyr cxt",
    ]) {
      add(gymSeed);
    }
  }
  if (entityTokens.length === 0 && pt === "shoes" && !brand && opts.useCase === "walking_comfort") {
    for (const wkSeed of [
      "hoka bondi", "hoka clifton", "brooks ghost", "asics nimbus",
      "new balance 1080", "on cloud 6", "on cloudtilt",
    ]) {
      add(wkSeed);
    }
  }
  if (entityTokens.length === 0 && pt === "gps_watch" && !brand && opts.useCase === "trail_watch_maps") {
    for (const wmSeed of [
      "garmin fenix", "garmin epix", "garmin enduro", "garmin forerunner 965",
      "coros apex", "coros vertix", "suunto vertical", "suunto race", "polar grit x",
    ]) {
      add(wmSeed);
    }
  }
  if (entityTokens.length === 0 && pt === "shoes" && brandLow && !/\b(trail|sterrato|montagna|sentier)\b/.test(rawLow)) {
    const useRaceFlags = (opts.useCase === "road_racing" || opts.useCase === "tempo_speed" || /\b(maraton[ae]|mezza\s*maratona|gara|gare|racing|competitiv|ripetute)\b/i.test(rawLow));
    const seedList = useRaceFlags
      ? (BRAND_RACE_SHOE_FLAGSHIPS[brandLow] ?? BRAND_ROAD_SHOE_FLAGSHIPS[brandLow])
      : BRAND_ROAD_SHOE_FLAGSHIPS[brandLow];
    if (seedList) {
      for (const flag of seedList) add(flag);
    }
  }
  if (entityTokens.length === 0 && pt === "football_boots" && /\b(calcetto|sintetic[oaie]|futsal|tf\b|turf|indoor|calcio\s*a\s*[57])\b/.test(rawLow)) {
    const turfTerms = brand
      ? [`${brand} calcetto`, `${brand} tf`, `${brand} turf`, `${brand} sala`, `${brand} futsal`]
      : ["calcetto", "top sala", "top flex", "mercurial tf", "predator tf", "turf", "futsal"];
    for (const tt of turfTerms) add(tt);
  }
  if (entityTokens.length === 0 && pt && (GENERIC_CATEGORY_SYNONYMS[pt] || BRANDLESS_CATEGORY_FLAGSHIPS[pt]) && (APPAREL_SYNONYM_TYPES.has(pt) || out.length < 3)) {
    // For padel_racket & gps_watch without brand, lead with iconic flagship models BEFORE generic words like "racchetta padel" / "orologio"
    // so clean normalized flagships (Bullpadel Vertex, Nox AT10, Garmin Forerunner 265, Coros Pace 3) beat noisy generic titles!
    if (!brand && (pt === "padel_racket" || pt === "gps_watch")) {
      for (const flag of BRANDLESS_CATEGORY_FLAGSHIPS[pt] ?? []) {
        add(flag);
      }
      for (const syn of GENERIC_CATEGORY_SYNONYMS[pt] ?? []) {
        add(syn);
      }
    } else {
      for (const syn of GENERIC_CATEGORY_SYNONYMS[pt] ?? []) {
        add(brand ? `${brand} ${syn}` : syn);
      }
      if (!brand && !(pt === "shoes" && (opts.hasStoreFilter || /\b(?:sneakers?|lifestyle|casual|streetwear|skate)\b/i.test(rawLow)))) {
        for (const flag of BRANDLESS_CATEGORY_FLAGSHIPS[pt] ?? []) {
          add(flag);
        }
      }
    }
  }

  // 5. Fallback to cleaned raw query only if we have no brand+category query (brand+shoes works directly via brand_filter!)
  if (out.length === 0 && opts.rawQuery && !(brand && (pt === "shoes" || pt === "trail_shoes"))) {
    add(opts.rawQuery);
  }

  return out.slice(0, 10);
}

// ============================================================================
// Offer Grouping, Filtering, Relevance Scoring & Deduplication
// ============================================================================

export function computeOfferStats(
  offers: OfferOut[],
  opts: { hasExplicitSize: boolean; isFootwear: boolean },
): {
  offers: OfferOut[];
  best_price: number;
  highest_price: number;
  cross_store_savings: number | null;
  distinct_store_count: number;
  best_offer_size_count: number | null;
  broad_stock_best_price: number | null;
} {
  const sorted = sortOffersForUsableBestPrice(offers, opts);
  const bestPrice = sorted[0]?.price ?? 0;
  const highestPrice = sorted.length > 0 ? Math.max(...sorted.map((o) => o.price)) : 0;

  // Outlier-safe cross-store savings: compare per-store lowest prices, exclude extreme outliers
  const storeBest = new Map<string, number>();
  for (const o of sorted) {
    const sid = (o.store_id ?? "").trim().toLowerCase();
    if (!sid || !Number.isFinite(o.price) || o.price <= 0) continue;
    const prev = storeBest.get(sid);
    if (prev == null || o.price < prev) storeBest.set(sid, o.price);
  }
  const distinctStores = storeBest.size;
  let crossStoreSavings: number | null = null;
  if (distinctStores >= 2 && bestPrice > 0) {
    const sbSorted = Array.from(storeBest.values()).sort((a, b) => a - b);
    const medianStorePrice = sbSorted[Math.floor(sbSorted.length / 2)];
    const minStorePrice = sbSorted[0];
    const upperCap = Math.max(medianStorePrice * 1.85, minStorePrice * 2.15);
    const saneStorePrices = sbSorted.filter((p) => p <= upperCap);
    const safeMax = saneStorePrices.length >= 2 ? saneStorePrices[saneStorePrices.length - 1] : minStorePrice;
    const diff = safeMax - bestPrice;
    if (diff > 0.99 && diff <= bestPrice * 1.5) {
      crossStoreSavings = Math.round(diff * 100) / 100;
    }
  }

  const broadStockOffers = sorted.filter((o) => (o.available_sizes?.length ?? 0) >= 3);
  return {
    offers: sorted,
    best_price: bestPrice,
    highest_price: highestPrice,
    cross_store_savings: crossStoreSavings,
    distinct_store_count: Math.max(distinctStores, sorted.length > 0 ? 1 : 0),
    best_offer_size_count: sorted[0]?.available_sizes ? sorted[0].available_sizes.length : null,
    broad_stock_best_price: broadStockOffers.length > 0 ? broadStockOffers[0].price : null,
  };
}

function detectOfferGenderFlags(rawTitle: string, productUrl: string | null | undefined): { hasM: boolean; hasF: boolean; hasUnisex: boolean } {
  const titleLow = (rawTitle ?? "").toLowerCase();
  const urlLow = (productUrl ?? "").toLowerCase();
  const probe = `${titleLow} ${urlLow}`;
  const hasUnisex = /\bunisex\b/.test(probe);
  const urlHasFCode = /(?:\/|-|_)w(?:\/|-|_|\.)/.test(urlLow) && !/(?:[0-9])-w(?:\/|-|_|\.)/.test(urlLow);
  const urlHasMCode = /(?:\/|-|_)m(?:\/|-|_|\.)/.test(urlLow) && !/(?:[0-9]|s|xs)-m(?:\/|-|_|\.)/.test(urlLow) && !/(?:\/|-|_)m-(?:l|xl|xxl)(?:\/|-|_|\.)/.test(urlLow);
  const titleHasFCode = /\s+w(?:\s|$)/.test(titleLow) && !/\b(?:watt|led|luce|faro|torcia|lampad)\b/.test(titleLow);
  const titleHasMCode = /\s+m(?:\s|$)/.test(titleLow) && !/\b(?:s-m|xs-m|m-l|vasca|piscina|nuoto|lunghezza|distanza|atletica|altezza|profondit)\b/.test(titleLow);
  const hasF = /\b(?:donna|donne|wmns|woman|women|womens|female|femme|lady|ladies|damen|mujer)\b|\/(?:donna|woman|women|womens|wmns|femme|damen)\//.test(probe) || titleHasFCode || urlHasFCode;
  const hasM = /\b(?:uomo|uomini|men|mens|male|homme|herren|hombre)\b|\/(?:uomo|men|mens|homme|herren)\//.test(probe) || titleHasMCode || urlHasMCode;
  return { hasM, hasF, hasUnisex };
}

export function inferGenderFromOffers(
  offers: Array<{ title: string; url?: string | null }>,
  fallbackGender: string | null | undefined,
  reqGender?: string | null,
): string {
  const reqLow = (reqGender ?? "").trim().toLowerCase();
  if (reqLow === "uomo") return "Uomo";
  if (reqLow === "donna") return "Donna";
  let anyM = false;
  let anyF = false;
  for (const o of offers) {
    const f = detectOfferGenderFlags(o.title, o.url);
    if (f.hasM) anyM = true;
    if (f.hasF) anyF = true;
    if (anyM && anyF) return "Uomo | Donna";
  }
  const fb = (fallbackGender ?? "").trim();
  if (fb === "Uomo | Donna") return fb;
  if (anyM && !anyF) return "Uomo";
  if (anyF && !anyM) return "Donna";
  return fb || "Unisex";
}

function checkGenderMatch(
  prodGender: string | null,
  canonicalName: string,
  offerMeta: string,
  reqGender: string | null,
  validOffers?: Array<{ title: string; url?: string | null }>,
): boolean {
  if (!reqGender) return true;
  const gReq = reqGender.trim().toLowerCase();
  if (!gReq || gReq === "unisex" || gReq === "all" || gReq === "tutti") return true;

  // Authoritative offer-level check: if surviving offers explicitly contain the requested gender,
  // NEVER discard the product due to stale prodGender or canonicalName!
  if (validOffers && validOffers.length > 0) {
    const anyExplicitReq = validOffers.some((o) => {
      const f = detectOfferGenderFlags(o.title, o.url);
      return (gReq === "uomo" && f.hasM) || (gReq === "donna" && f.hasF);
    });
    if (anyExplicitReq) return true;
  }

  const pg = (prodGender ?? "unisex").toLowerCase();
  const isDual = pg.includes("uomo") && pg.includes("donna");
  if (pg !== "unisex" && pg !== "" && !isDual) {
    if (gReq === "donna" && !/(donna|women|woman|wmns|female|femme|damen)/.test(pg)) return false;
    if (gReq === "uomo" && !/(uomo|\bmen\b|male|homme|herren)/.test(pg)) return false;
  }

  const flags = detectOfferGenderFlags(`${canonicalName} ${offerMeta}`, null);
  if (gReq === "uomo" && flags.hasF && !flags.hasM && !flags.hasUnisex) return false;
  if (gReq === "donna" && flags.hasM && !flags.hasF && !flags.hasUnisex) return false;
  return true;
}

export function offerMatchesGender(
  rawTitle: string,
  productUrl: string | null | undefined,
  reqGender: string | null | undefined,
): boolean {
  if (!reqGender) return true;
  const gReq = reqGender.trim().toLowerCase();
  if (!gReq || gReq === "unisex" || gReq === "all" || gReq === "tutti") return true;
  const { hasM, hasF, hasUnisex } = detectOfferGenderFlags(rawTitle, productUrl);
  if (gReq === "uomo" && hasF && !hasM && !hasUnisex) return false;
  if (gReq === "donna" && hasM && !hasF && !hasUnisex) return false;
  return true;
}

const COLORWAY_NOISE_SUFFIX_RE =
  /\s+(?:eliud\s+kipchoge\s+pink|hakone\s+red\s+blue|hakone\s+blue\s+red|sand\s+purple\s+gold|alabaster\s+yellow\s+gold|splash\s+fire|light\s+strike\s+pro(?:\s+notte)?|lightstrikepro|ekiden|proto|crocus|daikanyama|glam|citron|grigiastro|verdastro|arancioni|marrone|neon|notte|tsukiakari|cobalt|fuchsia|lilac|slate|ivory|teal|coral|obsidian|anthracite|charcoal|medium\s+elettrico|elettrico|carbon\s+cosmic|limelight\s+seedling|sunny\s+sizzle|glm\s+polvere|glm\s+alabaster|vintage\s+yellow|bone\s+raspberry|forest\s+night|blue\s+firecracker|blue\s+grotto|lite\s+show\s+verdeazzurro|medium\s+cielo|brightstride|feather\s+gold|turbo\s+blk|autumn|intenso|polvere|alabaster)\b.*$/i;

export function cleanDisplayProductName(
  rawCanonicalName: string,
  offers: Array<{ title: string }>,
  brand?: string | null,
): string {
  let clean = (rawCanonicalName ?? "").replace(/\s+/g, " ").trim();
  if (!clean) return "";
  clean = clean.replace(/^(\S+)\s+montre\s+connect[eé]e\s+/i, "$1 ");
  clean = clean.replace(/^montre\s+connect[eé]e\s+/i, "");
  clean = clean.replace(/\b(hoka\s+one(?:\s+one)?)\b/gi, "Hoka");
  clean = clean.replace(/\b(\d+)(?!in1\b|dfwd\b)([a-z]{3,})\b/gi, "$1 $2");
  clean = clean.replace(/\bmonitor\s+frecuencia\s+cardiaca\b/gi, "");
  clean = clean.replace(/\bconnesso\s+(forerunner|fenix)\b/gi, "$1");
  clean = clean.replace(/\s+su\s+strada\b/i, "");
  clean = clean.replace(/\s+(?:cod|ref)\s+oo\d{4}\s*\d*\b/gi, "");
  clean = clean.replace(/\s+/g, " ").trim();
  // General statistical consensus pruning for multi-offer clusters:
  // If >= 3 distinct offer titles exist, trim trailing words from rawCanonicalName that appear in < 30% of
  // distinct offer titles (eliminates ANY single-SKU colorway/condition suffix such as "Fosforescente",
  // "Lemon Venom Antracite", "Galactic Stardust", "Ricondizionato" without relying on static colorway lists!).
  if (offers.length >= 3) {
    const distinctTitleTokenSets: Set<string>[] = [];
    const seenTitleSigs = new Set<string>();
    for (const o of offers) {
      const normTitle = foldSearchText(o.title ?? "").replace(/[^a-z0-9]+/g, " ").trim();
      if (!normTitle || seenTitleSigs.has(normTitle)) continue;
      seenTitleSigs.add(normTitle);
      distinctTitleTokenSets.push(new Set(normTitle.split(/\s+/).filter(Boolean)));
    }
    if (distinctTitleTokenSets.length >= 3) {
      const words = clean.split(/\s+/).filter(Boolean);
      if (words.length >= 3) {
        const totalDistinct = distinctTitleTokenSets.length;
        const tokenRatio = (w: string): number => {
          const fw = foldSearchText(w).replace(/[^a-z0-9]/g, "");
          if (!fw) return 1;
          let hits = 0;
          for (const ts of distinctTitleTokenSets) {
            if (ts.has(fw)) hits++;
          }
          return hits / totalDistinct;
        };
        const GARMENT_CORE_RE = /^(?:tshirt|shirt|shorts?|pantalon[ei]|pantaloncin[oi]|magli[ae]|magliett[ae]|giacc[ae]|jacket|felp[ae]|hoodie|scaldacollo|leggings?|tights?|calzamagli[ae]|calz[ae]|calzin[oi]|socks?|zain[oi]|backpack|borracc(?:ia|e)|racchett[ae]|occhial[ie]|occhialin[oi]|cappellin[oi]|cappell[oi]|reggisen[oi]|canott[ae]|singlet|guant[oi]|casco|ciabatt[ae]|sandal[oi]|gilet|vest|polo|fascia|cardio|hrm)$/i;
        let endIdx = words.length;
        while (endIdx > 2 && tokenRatio(words[endIdx - 1]) < 0.30 && !GARMENT_CORE_RE.test(foldSearchText(words[endIdx - 1]).replace(/[^a-z0-9]/g, ""))) {
          endIdx--;
        }
        if (endIdx < words.length && endIdx >= 2) {
          const pruned = words.slice(0, endIdx).join(" ").trim();
          if (pruned.length >= 6) {
            clean = pruned;
          }
        }
      }
    }
  }
  if (
    offers.length >= 2 ||
    /\b(grigiastro|verdastro|arancioni|marrone|crocus|daikanyama|splash\s+fire|hakone\s+red\s+blue|eliud\s+kipchoge\s+pink|sand\s+purple\s+gold|alabaster|glam|citron|elettrico|cosmic|limelight|sunny\s+sizzle|glm\s+|vintage\s+yellow|bone\s+raspberry|forest\s+night|firecracker|blue\s+grotto|verdeazzurro|medium\s+cielo|brightstride|feather\s+gold|turbo\s+blk|polvere|medium|large)\b/i.test(clean)
  ) {
    const stripped = clean
      .replace(COLORWAY_NOISE_SUFFIX_RE, "")
      .replace(/\s+(?:nero|nera|neri|nere|bianco|bianca|bianchi|bianche|blu|rosso|rossa|rossi|rosse|verde|verdi|giallo|gialla|arancione|rosa|viola|grigio|grigia|beige|autumn|medium|large|black|white|blue|red|green|grey|gray|pink|orange|yellow|purple|silver|gold)(?:\s+(?:nero|bianco|blu|rosso|verde|giallo|arancione|rosa|viola|grigio|medium|large|black|white|blue|red|green|pink|orange|yellow|purple|silver|gold))*$/i, "")
      .trim();
    if (stripped.split(/\s+/).length >= 2 && stripped.length >= 6) {
      clean = stripped;
    }
  }
  const bTrim = brand?.trim() ?? "";
  if (bTrim && /^on(?:\s+running)?$/i.test(bTrim) && /^cloud/i.test(clean) && !/^on\b/i.test(clean)) {
    clean = `On ${clean}`;
  }
  return formatDisplayProductName(clean);
}

function buildInternalProductFromOffers(
  prodMeta: {
    id: string;
    canonical_name: string;
    brand: string | null;
    category: string | null;
    gender: string | null;
    image_url: string | null;
    gallery_images: string[] | null;
  },
  rawOffers: Array<{
    store_id: string;
    store_name: string;
    product_id: string | null;
    raw_title: string;
    current_price: number;
    original_price: number | null;
    discount_pct: number | null;
    product_url: string;
    image_url: string | null;
    gallery_images: string[] | null;
    available_sizes: string[] | null;
    shipping_cost: number | null;
    free_shipping_threshold: number | null;
    courier: string | null;
    last_checked_at?: string | null;
  }>,
  opts: {
    maxPrice?: number | null;
    minPrice?: number | null;
    size?: string | null;
    sizes?: string[] | null;
    gender?: string | null;
    store?: string | null;
    excludedStores?: string[] | null;
    freeShipping?: boolean;
    onSale?: boolean;
    minDiscount?: number | null;
    coupons?: StoreCouponRecord[] | null;
  },
  lexicalScore: number,
  semanticSim: number,
): InternalProduct | null {
  const storeFilter = opts.store?.trim().toLowerCase() || null;
  const excludedStoresLow = new Set((opts.excludedStores ?? []).map((s) => s.trim().toLowerCase()).filter(Boolean));
  const reqFemale = opts.gender
    ? opts.gender.toLowerCase().includes("donna")
    : (prodMeta.gender ?? "").trim().toLowerCase() === "donna";

  const validOffers: OfferOut[] = [];
  const seenOfferKeys = new Set<string>();
  const allSizes = new Set<string>();
  const gallery: string[] = [];
  let freshestCheckedMs = 0;

  const pushGallery = (u: string | null | undefined) => {
    if (isValidImageUrl(u) && !gallery.includes(u!)) {
      gallery.push(u!);
    }
  };

  const effectiveRequiredSizes: string | string[] | null =
    (opts.sizes && opts.sizes.length > 0) ? opts.sizes : (opts.size ?? null);
  const effectiveReqCount = Array.isArray(effectiveRequiredSizes)
    ? effectiveRequiredSizes.length
    : (effectiveRequiredSizes ? 1 : 0);

  for (const r of rawOffers) {
    const price = Number(r.current_price ?? 0);
    if (!Number.isFinite(price) || price <= 0) continue;
    if (!offerMatchesGender(r.raw_title, r.product_url, opts.gender ?? null)) continue;
    if (/\b(?:ricondizionat[ao]|second\s*hand|refurbished)\b/i.test(r.raw_title ?? "")) continue;
    if (opts.maxPrice != null && price > opts.maxPrice) continue;
    if (opts.minPrice != null && price < opts.minPrice) continue;
    if (storeFilter && r.store_id.toLowerCase() !== storeFilter && !r.store_name.toLowerCase().includes(storeFilter)) {
      continue;
    }
    if (excludedStoresLow.size > 0 && excludedStoresLow.has(r.store_id.toLowerCase())) {
      continue;
    }
    if (effectiveReqCount > 0 && !sizeMatches(r.available_sizes, effectiveRequiredSizes, reqFemale)) continue;
    const hasShipRaw = r.shipping_cost != null && Number.isFinite(Number(r.shipping_cost));
    const rawShip = hasShipRaw ? Number(r.shipping_cost) : null;
    const fsThreshold = r.free_shipping_threshold != null ? Number(r.free_shipping_threshold) : null;
    const qualifiesFreeByThreshold = fsThreshold != null && fsThreshold > 0 && price >= fsThreshold;
    const ship: number | null = qualifiesFreeByThreshold ? 0 : rawShip;
    const isFree = ship === 0;
    if (opts.freeShipping && !isFree) continue;
    const orig = r.original_price != null ? Number(r.original_price) : null;
    const rawDiscNum = r.discount_pct != null ? Number(r.discount_pct) : null;
    const computedDisc = (rawDiscNum != null && rawDiscNum > 0)
      ? rawDiscNum
      : (orig && orig > price ? Math.round(((orig - price) / orig) * 1000) / 10 : 0);
    if (opts.minDiscount != null && opts.minDiscount > 0) {
      if (computedDisc < opts.minDiscount) continue;
    } else if (opts.onSale) {
      if (!(computedDisc >= 5 || (orig != null && orig > price + 1))) continue;
    }

    const dedupKey = `${r.store_id.toLowerCase()}|${r.product_url}`;
    if (seenOfferKeys.has(dedupKey)) continue;
    seenOfferKeys.add(dedupKey);

    const total = Math.round((price + (ship ?? 0)) * 100) / 100;
    const offerImg = isValidImageUrl(r.image_url)
      ? r.image_url!
      : (isValidImageUrl(prodMeta.image_url) ? prodMeta.image_url! : null);

    const offerGallery: string[] = [];
    if (offerImg) offerGallery.push(offerImg);
    for (const g of r.gallery_images ?? []) {
      if (isValidImageUrl(g) && !offerGallery.includes(g)) offerGallery.push(g);
    }
    pushGallery(offerImg);
    for (const g of offerGallery) pushGallery(g);

    const rawAvailSizes = sanitizeOfferSizesForCategory(r.available_sizes, prodMeta.category);
    const hasApparelOnlyOnFootwear = FOOTWEAR_PRODUCT_TYPES.has((prodMeta.category ?? "").toLowerCase() as ProductType) ||
      ["shoes", "running_shoes", "trail_running", "football_boots", "basketball", "tennis"].includes((prodMeta.category ?? "").toLowerCase());
    if (
      hasApparelOnlyOnFootwear &&
      Array.isArray(r.available_sizes) &&
      r.available_sizes.length > 0 &&
      rawAvailSizes.length === 0 &&
      isApparelOnlySizes(r.available_sizes.map(String))
    ) {
      continue;
    }
    const availSizes = rawAvailSizes;
    for (const s of availSizes) allSizes.add(s);
    if (r.last_checked_at) {
      const ts = Date.parse(r.last_checked_at);
      if (Number.isFinite(ts) && ts > freshestCheckedMs) freshestCheckedMs = ts;
    }

    const offerBrand = extractBrand(r.raw_title, prodMeta.brand);
    const bestCoupon = computeBestCouponForOffer(
      {
        store_id: r.store_id,
        price,
        original_price: orig,
        discount_pct: computedDisc > 0 ? computedDisc : null,
        is_free_shipping: isFree,
        shipping_cost: ship,
      },
      { brand: prodMeta.brand ?? offerBrand, category: prodMeta.category, canonical_name: prodMeta.canonical_name },
      opts.coupons,
    );

    validOffers.push({
      store_id: r.store_id,
      store_name: r.store_name,
      product_id: r.product_id ?? prodMeta.id,
      title: r.raw_title,
      brand: offerBrand,
      price,
      original_price: orig,
      discount_pct: computedDisc > 0 ? computedDisc : null,
      savings: orig && orig > price ? Math.round((orig - price) * 100) / 100 : null,
      url: r.product_url,
      image_url: offerImg,
      gallery_images: offerGallery.length > 0 ? offerGallery : null,
      available_sizes: availSizes,
      variant_name: null,
      in_stock: true,
      shipping_cost: ship,
      total_price: total,
      is_free_shipping: isFree,
      shipping_label: isFree ? "Spedizione Gratuita" : (ship != null ? `+${ship.toFixed(2)} € sped.` : "Spedizione da verificare"),
      free_shipping_threshold: fsThreshold,
      courier: r.courier ?? null,
      ...(bestCoupon ? {
        coupon_code: bestCoupon.code,
        coupon_title: bestCoupon.title,
        coupon_discount_pct: bestCoupon.discount_pct,
        estimated_coupon_price: bestCoupon.estimated_price,
      } : {}),
    });
  }

  if (validOffers.length === 0) return null;

  pushGallery(prodMeta.image_url);
  for (const g of prodMeta.gallery_images ?? []) pushGallery(g);

  const prodCatLow = (prodMeta.category ?? "").toLowerCase().trim();
  const isFootwearProd = FOOTWEAR_PRODUCT_TYPES.has(prodCatLow as ProductType) ||
    ["shoes", "running_shoes", "trail_running", "football_boots", "basketball", "tennis"].includes(prodCatLow);
  const hasExplicitSizeReq = effectiveReqCount > 0;
  const offerStats = computeOfferStats(validOffers, {
    hasExplicitSize: hasExplicitSizeReq,
    isFootwear: isFootwearProd,
  });
  validOffers.length = 0;
  validOffers.push(...offerStats.offers);

  const best = offerStats.best_price;
  const high = offerStats.highest_price;
  const distinctStores = offerStats.distinct_store_count;
  const savings = offerStats.cross_store_savings;

  // Pick the best valid image (prefer cheapest offer's valid image, then any offer's valid image, then product image)
  const bestImage = validOffers.find((o) => isValidImageUrl(o.image_url))?.image_url ??
    (isValidImageUrl(prodMeta.image_url) ? prodMeta.image_url : null) ??
    gallery[0] ??
    null;

  // Ensure every offer also gets a fallback valid image if its own was a placeholder
  if (bestImage) {
    for (const o of validOffers) {
      if (!isValidImageUrl(o.image_url)) o.image_url = bestImage;
    }
  }

  const offerMeta = validOffers.slice(0, 4).map((o) => `${o.title} ${o.url}`).join(" ");
  if (!checkGenderMatch(prodMeta.gender, prodMeta.canonical_name, offerMeta, opts.gender ?? null, validOffers)) {
    return null;
  }

  const resolvedBrand = prodMeta.brand ?? extractBrand(prodMeta.canonical_name, validOffers[0]?.brand ?? null);
  const bestOfferSizeCount = offerStats.best_offer_size_count;
  const broadStockBestPrice = offerStats.broad_stock_best_price;
  const resolvedGender = inferGenderFromOffers(validOffers, prodMeta.gender, opts.gender ?? null);

  let displayCanonical = prodMeta.canonical_name;
  if (prodCatLow === "gps_watch" && validOffers[0]?.title) {
    const winMm = validOffers[0].title.match(/\b(41|42|43|45|46|47|51)\s*mm\b/i)?.[1];
    const cnameMm = displayCanonical.match(/\b(41|42|43|45|46|47|51)\s*mm\b/i)?.[1];
    if (winMm && cnameMm && winMm !== cnameMm) {
      displayCanonical = displayCanonical.replace(/\b(?:41|42|43|45|46|47|51)\s*mm\b/i, `${winMm}mm`);
    }
  }

  return {
    id: prodMeta.id,
    canonical_name: displayCanonical,
    brand: resolvedBrand,
    category: prodMeta.category,
    image_url: bestImage,
    gallery_images: gallery.length > 0 ? gallery : null,
    gender: resolvedGender,
    offers: validOffers,
    best_price: best,
    highest_price: high,
    cross_store_savings: savings,
    distinct_store_count: distinctStores,
    best_offer_size_count: bestOfferSizeCount,
    broad_stock_best_price: broadStockBestPrice,
    available_sizes: Array.from(allSizes),
    lexical_score: lexicalScore,
    semantic_similarity: semanticSim,
    rrf_score: 0,
    relevance_score: 0,
    matched_entity_count: 0,
    matched_digit_exact: false,
    freshest_checked_at_ms: freshestCheckedMs,
  };
}

export function groupOffersToMatchedProducts(
  rows: RawOfferRow[],
  opts?: {
    maxPrice?: number | null;
    minPrice?: number | null;
    size?: string | null;
    gender?: string | null;
    store?: string | null;
    limit?: number;
  },
): MatchedProductOut[] {
  const byProd = new Map<string, { meta: NonNullable<RawOfferRow["products"]> & { id: string; canonical_name: string }; offers: RawOfferRow[] }>();
  for (const r of rows) {
    const p = r.products;
    if (p?.category === "non_sport") continue;
    const key = r.product_id || (p?.canonical_name ?? r.raw_title).toLowerCase();
    let entry = byProd.get(key);
    if (!entry) {
      entry = {
        meta: {
          id: key,
          canonical_name: p?.canonical_name || r.raw_title,
          brand: p?.brand ?? null,
          category: p?.category ?? null,
          gender: p?.gender ?? null,
          image_url: p?.image_url ?? null,
          gallery_images: p?.gallery_images ?? null,
        },
        offers: [],
      };
      byProd.set(key, entry);
    }
    entry.offers.push(r);
  }

  const out: MatchedProductOut[] = [];
  for (const { meta, offers } of byProd.values()) {
    const built = buildInternalProductFromOffers(
      {
        id: meta.id,
        canonical_name: meta.canonical_name,
        brand: meta.brand ?? null,
        category: meta.category ?? null,
        gender: meta.gender ?? null,
        image_url: meta.image_url ?? null,
        gallery_images: meta.gallery_images ?? null,
      },
      offers,
      opts ?? {},
      0,
      0,
    );
    if (built) out.push(stripInternalFields(built));
  }
  out.sort((a, b) => {
    if (b.offers.length !== a.offers.length) return b.offers.length - a.offers.length;
    return (a.best_price ?? 9999) - (b.best_price ?? 9999);
  });
  return out.slice(0, opts?.limit ?? 35);
}

const DISPLAY_UPPER_TOKENS = new Set([
  "gtx", "gps", "hrm", "mips", "acg", "sl", "se", "sp", "tf", "fg", "ag", "sg", "mg",
  "xt", "xr", "xcs", "mtb", "uv", "usb", "nfc", "amoled", "boa", "ii", "iii", "iv", "vi",
  "xs", "xl", "xxl", "xxxl", "2xl", "3xl", "2in1", "3d", "rf", "kd", "ua", "nb", "at10", "ml10",
  "12k", "18k", "3k", "2l", "3l", "ls", "ss", "ic", "tr", "wp",
]);
const DISPLAY_LOWER_CONNECTORS = new Set([
  "da", "di", "per", "in", "su", "con", "a", "e", "ed", "al", "ai", "del", "della", "dei", "degli", "delle",
  "by", "of", "the", "and", "for", "with", "de", "la", "le", "il", "lo", "gli", "un", "una",
]);
const DISPLAY_EXACT_CASING: Record<string, string> = {
  "igpsport": "iGPSPORT",
  "etrex": "eTrex",
  "dri-fit": "Dri-FIT",
  "therma-fit": "Therma-FIT",
  "storm-fit": "Storm-FIT",
  "aeroswift": "AeroSwift",
  "gore-tex": "GORE-TEX",
  "g-shock": "G-Shock",
  "t-shirt": "T-Shirt",
  "t-rex": "T-Rex",
  "long-t": "Long-T",
  "performance-t": "Performance-T",
  "court-t": "Court-T",
  "zero-t": "Zero-T",
  "half-zip": "Half-Zip",
  "camelbak": "CamelBak",
  "powerbar": "PowerBar",
  "namedsport": "NamedSport",
  "sis": "SiS",
  "on": "On",
};

/**
 * Formats catalog canonical names cleanly for UI cards (e.g. "Garmin forerunner 265" -> "Garmin Forerunner 265",
 * "Polar pacer" -> "Polar Pacer", "New Balance rebel v5" -> "New Balance Rebel v5") while preserving acronyms & intentional casing.
 */
export function formatDisplayProductName(raw: string): string {
  const cleaned = (raw ?? "").replace(/\s+/g, " ").trim();
  if (!cleaned) return "";

  const formatWord = (word: string, isFirst: boolean): string => {
    // Handle parenthesized gender suffixes like "(uomo)" -> "(Uomo)"
    const parenMatch = word.match(/^(\()(.+)(\))$/);
    if (parenMatch) {
      return `(${formatWord(parenMatch[2], true)})`;
    }
    const low = word.toLowerCase();
    if (DISPLAY_EXACT_CASING[low]) return DISPLAY_EXACT_CASING[low];
    // Preserve intentional mixed camelCase / internal uppercase like "iGPSPORT", "Dri-FIT", "AirFlow", "QuickFit"
    if (/[a-z][A-Z]/.test(word)) return word;
    if (word.includes("-")) {
      return word.split("-").map((part, idx) => formatWord(part, isFirst && idx === 0)).join("-");
    }
    if (DISPLAY_UPPER_TOKENS.has(low)) return low.toUpperCase();
    // Version tags like "v5", "v15", "v14" -> keep clean lowercase "v5" / "v15"
    if (/^v\d{1,2}$/.test(low)) return low;
    if (!isFirst && DISPLAY_LOWER_CONNECTORS.has(low)) return low;
    // Standard capitalize (handles all-lowercase "forerunner" / "pacer" / "rebel" and ALL-CAPS "FORERUNNER")
    return low.charAt(0).toUpperCase() + low.slice(1);
  };

  return cleaned
    .split(" ")
    .map((w, idx) => formatWord(w, idx === 0))
    .join(" ");
}

function stripInternalFields(p: InternalProduct): MatchedProductOut {
  const cleanName = cleanDisplayProductName(p.canonical_name, p.offers, p.brand);
  return {
    id: p.id,
    canonical_name: cleanName,
    brand: p.brand,
    image_url: p.image_url,
    gallery_images: p.gallery_images,
    gender: p.gender,
    offers: p.offers,
    best_price: p.best_price,
    highest_price: p.highest_price,
    cross_store_savings: p.cross_store_savings,
    distinct_store_count: p.distinct_store_count,
    best_offer_size_count: p.best_offer_size_count,
    broad_stock_best_price: p.broad_stock_best_price,
  };
}

export type SortByMode = "price_asc" | "price_desc" | "discount_desc";

const CARBON_PLATE_SHOE_RE = /\b(vaporfly|alphafly|adios\s*pro|prime\s*x\d*|takumi\s*sen|metaspeed|magic\s*speed|endorphin\s*(?:pro|elite)|supercomp\s*elite|sc\s*elite|cielo\s*x\d*|rocket\s*x\d*|carbon\s*x\d*|skyward\s*x\d*|tecton\s*x\d*|deviate\s*nitro\s*elite|fast[\s-]*r|cloudboom|wave\s*rebellion\s*pro|hyperion\s*elite|carbon|piastra)\b/i;

export function scoreAndGateProducts(
  candidates: InternalProduct[],
  opts: {
    rawQuery: string;
    searchTerms: string[];
    brand: string | null;
    excludedBrands?: string[] | null;
    excludedFeatures?: string[] | null;
    productType: ProductType | null;
    useCase?: UseCase | null;
    entityTokens: string[];
    isComparison?: boolean;
    gender: string | null;
    preferredSize?: string | null;
    hasExplicitSize?: boolean;
    sortBy?: SortByMode | null;
  },
): InternalProduct[] {
  const qLow = normalizeQueryTypos(opts.rawQuery).toLowerCase();
  const brandLow = opts.brand?.trim().toLowerCase() ?? null;
  const excludedBrandsLow = (opts.excludedBrands ?? []).map((b) => b.trim().toLowerCase()).filter(Boolean);
  const excludedFeats = new Set((opts.excludedFeatures ?? []).map((f) => f.trim().toLowerCase()));
  const entityTokens = opts.entityTokens;
  const isComparison = Boolean(opts.isComparison);

  // Extract model digits from entity tokens (e.g. "165" in Forerunner 165, "6" in Zoom Fly 6)
  const queryModelDigits = new Set<string>(
    entityTokens.filter((t) => /^\d+$/.test(t)),
  );
  const wantsTrail = /\b(trail|sterrato|montagna|sentier[oi]|fango|bosco)\b/.test(qLow);
  const wantsWaterproof = !excludedFeats.has("no_waterproof") && /\b(gtx|gore[\s-]*tex|impermeabil[ei]|pioggia|waterproof|shield)\b/.test(qLow);
  const wantsHalfZip = /\b(half[\s-]*zip|mezza[\s-]*zip|1\/2[\s-]*zip|quarter[\s-]*zip)\b/.test(qLow);
  const wantsThermal = /\b(termic[aohe]+|invern[aoei]+|warm|merino|freddo|cold\s*gear|coldgear)\b/.test(qLow);
  const wantsPockets = /\b(tasc[ah]e?|telefono|smartphone|2[\s-]*in[\s-]*1|pockets?|speedpocket)\b/.test(qLow);
  const wantsCushion = /\b(ammortizzat[aoei]*|max\s*cushion|morbide?|ginocch|schiena)\b/.test(qLow);
  const reqGenderLow = opts.gender && !["unisex", "all", "tutti"].includes(opts.gender.toLowerCase())
    ? opts.gender.toLowerCase()
    : null;
  const prefSizeNorm = opts.preferredSize ? normalizeSize(opts.preferredSize) : null;

  const gated: InternalProduct[] = [];

  for (const prod of candidates) {
    // 1. Hard product-type & quality compatibility gate
    if (!isProductCompatible(prod, opts.productType, opts.rawQuery, opts.useCase ?? null, opts.brand)) continue;

    const pname = prod.canonical_name.toLowerCase();
    const pbrand = (prod.brand ?? "").toLowerCase();
    const offTitles = prod.offers.slice(0, 4).map((o) => o.title.toLowerCase()).join(" ");
    const combined = `${pname} ${pbrand} ${offTitles}`;

    // 2. Strict brand-family & excluded-brand gates (handles adidas Originals, On Running, Nike Jordan, Alé/Ale, etc.)
    if (brandLow && !brandMatchesFamily(prod.brand, prod.canonical_name, opts.brand)) {
      continue;
    }
    if (excludedBrandsLow.length > 0) {
      const isExcludedBrand = excludedBrandsLow.some((eb) =>
        brandMatchesFamily(prod.brand, prod.canonical_name, eb)
      );
      if (isExcludedBrand) continue;
    }
    // 2b. Excluded features gate (e.g. "senza piastra in carbonio", "non impermeabili", "senza cappuccio")
    if (excludedFeats.has("no_carbon") && CARBON_PLATE_SHOE_RE.test(combined)) continue;
    if (excludedFeats.has("no_waterproof") && /\b(gtx|gore[\s-]*tex|waterproof|impermeabil)\b/i.test(combined)) continue;
    if (excludedFeats.has("no_hood") && /\b(hoodie|hooded|cappuccio)\b/i.test(combined)) continue;

    // 3. Space-, compound-, alpha-digit- & typo-invariant entity matching
    // Uses canonical_name + clean product id slug + brand + offer titles as isolated segments
    const idSlug = extractCleanProductIdSlug(prod.id);
    const haystack = compileHaystack([
      prod.canonical_name,
      idSlug,
      prod.brand ?? "",
      ...prod.offers.slice(0, 6).map((o) => o.title),
    ]);
    const entMatch = matchEntityTokensAgainstText(entityTokens, haystack);
    const matchedEntities = entMatch.matchedCount;
    const matchedExact = entMatch.exactCount;
    prod.matched_entity_count = matchedEntities;
    prod.matched_exact_count = matchedExact;
    prod.matched_distinctive_alpha = entMatch.matchedDistinctiveAlpha;

    const pnameForDigits = `${pname} ${idSlug.toLowerCase()} ${offTitles}`.replace(/\b(?:size|taglia|tg\.?|eu|us|uk)\s*\d+(?:[.,]\d+)?\b/gi, " ");
    const pDigits = new Set<string>(
      Array.from(pnameForDigits.matchAll(/(?:(?<![a-z0-9])|(?<=[%v])|(?<=[a-z]{4}))(\d+)(?![a-z0-9])/gi)).map((m) => m[1]),
    );
    const digitMatches = queryModelDigits.size > 0
      ? (isComparison
        ? Array.from(queryModelDigits).some((d) => pDigits.has(d))
        : Array.from(queryModelDigits).every((d) => pDigits.has(d)))
      : false;
    prod.matched_digit_exact = digitMatches;

    // 4. Principled Relevance Scoring
    let score = prod.lexical_score * 0.6;

    if (entityTokens.length > 0) {
      if (matchedEntities > 0) {
        score += matchedExact * 185 + (matchedEntities - matchedExact) * 145;
        if (matchedEntities === entityTokens.length) {
          score += matchedExact === entityTokens.length ? 260 : 200;
        }
      } else {
        score -= 300;
      }
    }

    if (queryModelDigits.size > 0) {
      if (digitMatches) {
        score += 260;
      } else if (pDigits.size > 0) {
        // Strong penalty for wrong generation/model number (e.g. Forerunner 570 or 55 when user asked 165!)
        score -= 240;
      } else {
        score -= 100;
      }
    }

    // Capped search-term phrase overlap (MAX single term + modest bonus for additional distinct terms so 10 terms never swamp RRF!)
    // Compact (space/hyphen-stripped) comparison ensures "asics super blast 3" gets full phrase credit on "Asics Superblast 3"!
    const compactPname = foldSearchText(pname).replace(/[^a-z0-9]+/g, "");
    const compactCombined = foldSearchText(`${pname} ${idSlug} ${pbrand}`).replace(/[^a-z0-9]+/g, "");
    let bestTermBonus = 0;
    let extraMatchedTerms = 0;
    for (let i = 0; i < opts.searchTerms.length; i++) {
      const term = opts.searchTerms[i].toLowerCase().trim();
      if (!term) continue;
      const compactTerm = foldSearchText(term).replace(/[^a-z0-9]+/g, "");
      const mult = entityTokens.length > 0
        ? (i === 0 ? 1.15 : (i < 4 ? 1.08 : 1.0))
        : 1.0;
      let tBonus = 0;
      if (pname === term || (compactTerm.length >= 6 && compactPname === compactTerm)) tBonus = 160 * mult;
      else if (pname.includes(term) || (compactTerm.length >= 6 && compactPname.includes(compactTerm))) tBonus = 95 * mult;
      else if (combined.includes(term) || (compactTerm.length >= 6 && compactCombined.includes(compactTerm))) tBonus = 55 * mult;
      if (tBonus > 0) {
        if (tBonus > bestTermBonus) bestTermBonus = tBonus;
        else extraMatchedTerms += 1;
      }
    }
    score += bestTermBonus + Math.min(extraMatchedTerms * 15, 45);

    // Product-type & feature boosts
    if (opts.productType === "long_sleeve_top") {
      const wantsHeavyFleece = /\b(felp[ae]|hoodie|pile|fleece|polar|maglion[ei]|calda|calde|caldo|termic[aohe]|invern)\b/.test(qLow);
      const isTrueLongSleeve = /\b(long[\s-]*sleeve|longsleeve|manic(?:a|he)\s*lung(?:a|he)|l\/s\b|\bls\b|base[\s-]*layer|strato\s*base|first\s*layer|radical\s*airflow\s*nxt)\b/.test(combined);
      const isZipTop = /\b(half[\s-]*zip|quarter[\s-]*zip|mezza\s*zip|1\s*[\/\s]\s*[24][\s-]*(?:di\s+)?zip|zip\s*(?:a\s*)?1\s*[\/\s]\s*[24]|zip\s*(?:a\s*)?met[aà]\s*lunghezza|top\s*zip)\b/.test(combined);
      const isFleeceOrHoodie = /\b(felp[ae]|hoodie|tuff\s*fleece|pile\b|polar\b|fleece|wolf\s*lichen|girocollo|crewneck)\b/.test(combined);
      if (!wantsHeavyFleece) {
        // User asked for "long sleeve" / "manica lunga": prioritize true long-sleeve tops FIRST,
        // then technical zip/base layers, then fleece/hoodies as secondary warm alternatives!
        if (isTrueLongSleeve && !isFleeceOrHoodie) score += 145;
        else if (isTrueLongSleeve) score += 110;
        else if (isZipTop && !isFleeceOrHoodie) score += 80;
        else if (isZipTop) score += 55;
        else if (isFleeceOrHoodie) score -= 20;
      } else {
        if (isFleeceOrHoodie) score += 80;
        if (isZipTop) score += 45;
      }
      if (/\b(running|corsa)\b/.test(qLow) && /\b(run|running|corsa|trail|dri[\s-]*fit|adv|aeroready|airflow|miler|pacer|strider)\b/.test(combined)) {
        score += 45;
      }
    } else if (opts.productType === "leggings_tights") {
      if (/\b(leggings?|tights?|calzamagli[ae]|fuseaux)\b/.test(pname)) score += 90;
      if (/\b(corsa|run|running|velociti|launch|fly\s*fast|qualifier|speedpocket|coldgear|heatgear)\b/.test(combined)) score += 40;
    } else if (opts.productType === "shorts") {
      if (/\b(running|corsa)\b/.test(qLow) && !/\b(calcio|football|soccer|basket|tennis)\b/.test(qLow)) {
        if (/\b(stride|challenger|swift|tempo|aeroswift|adizero|run|running|corsa|launch)\b/.test(combined)) score += 65;
        if (/\b(calcio|football|soccer|academy|strike|park\s*20|basket|tennis)\b/.test(combined)) score -= 90;
      }
    } else if (opts.productType === "gps_watch") {
      if ((prod.category ?? "").toLowerCase() === "gps_watch") score += 70;
      if (/\b(forerunner\s*(?:165|255|265|955|965|970|570)|coros\s*(?:pace\s*[34]?|apex\s*2|vertix)|polar\s*(?:pacer\s*pro|vantage\s*(?:m3|v3)|grit\s*x2)|suunto\s*(?:run|race|vertical)|garmin\s*(?:fenix\s*[789]|epix|instinct\s*[23e]|venu\s*[34]|enduro))\b/.test(pname)) {
        score += 115;
      } else if (/\b(forerunner|coros\s*(?:pace|apex)|polar\s*(?:pacer|vantage|ignite|grit)|suunto\s*(?:run|race|vertical)|garmin\s*(?:fenix|epix|instinct|vivoactive|venu)|amazfit\s*(?:cheetah|t[\s-]*rex|trex|balance|active))\b/.test(pname)) {
        score += 70;
      }
      if (opts.useCase === "trail_watch_maps") {
        if (/\b(fenix\s*[789]|epix|enduro|forerunner\s*(?:955|965|970)|suunto\s*(?:vertical|race)|coros\s*(?:apex|vertix)|polar\s*grit\s*x)\b/.test(pname)) {
          score += 170;
        } else if (/\b(forerunner\s*(?:55|165)|amazfit\s+bip|polar\s+unite)\b/.test(pname)) {
          score -= 130;
        }
      }
      if (!/\b(entry[\s-]*level|economic|principiant|base|forerunner\s*55)\b/.test(qLow) && /\bforerunner\s*55\b/.test(pname)) {
        score -= 25;
      }
      if (/\b(corsa|running|gps|maratona|triathlon)\b/.test(qLow) && /\b(redmi|xiaomi\s+(?:4|s1|watch\s*[245])|motorola|haylou|hifuture|smart\s*band|mi\s*band)\b/.test(pname)) {
        score -= 130;
      }
    } else if (opts.productType === "padel_racket") {
      if (/\b(bullpadel|nox|babolat|adidas|head|siux|starvie)\b/.test(pbrand) || /\b(vertex|hack|at10|ml10|viper|veron|metalbone|adipower|electra|diablo|coello|extreme|speed)\b/.test(pname)) {
        score += 75;
      }
      if (opts.useCase === "padel_control" && /\b(control|ctrl|counter|tempo|ml10|at10|speed\s*motion|gravity|radikal|pearl|indiga|elite|light)\b/.test(combined)) {
        score += 85;
      } else if (opts.useCase === "padel_power" && /\b(vertex|hack|viper|technical|metalbone|coello|air\s*viper|triton|fenix)\b/.test(combined)) {
        score += 85;
      }
    } else if (opts.productType === "football_boots") {
      if (/\b(calcetto|sintetic[oaie]|futsal|tf\b|turf|indoor|calcio\s*a\s*[57])\b/.test(qLow)) {
        if (/\b(tf\b|turf|calcetto|futsal|indoor|ic\b|in\b|tt\b|top\s*sala|top\s*flex|sala|streetgato)\b/.test(combined)) {
          score += 110;
        } else if (/\b(fg\b|sg\b|firm\s+ground|soft\s+ground)\b/.test(combined)) {
          score -= 105;
        }
      }
    } else if (opts.productType === "shoes" || opts.productType === "trail_shoes") {
      const pcat = (prod.category ?? "").toLowerCase();
      if (pcat === "running_shoes" || pcat === "shoes" || pcat === "trail_running") score += 45;
      if (wantsTrail || opts.productType === "trail_shoes") {
        if (pcat === "trail_running" || /\b(trail|speedcross|trabuco|speedgoat|cascadia|ultra\s*raptor|peregrine|hierro|mafate|tecton|tektrel|garo[eé]|bushido|wildhorse|zegama|prodigio)\b/.test(pname)) {
          score += 95;
        }
      } else {
        if (pcat === "trail_running" || pcat === "outdoor" || /\b(trail|speedcross|trabuco|speedgoat|cascadia|hierro|mafate|tecton|tektrel|garo[eé]|bushido|ultra\s*raptor|wildhorse|zegama|peregrine|prodigio|terrex|hiker|trek|mtn\s*trainer|scarpon[ei]|hiking|mid\s+gtx)\b/.test(pname)) {
          score -= 220;
        } else if (/\b(1080|880|860|rebel|more\s*v|supercomp|clifton|bondi|mach|arahi|rincon|skyflow|pegasus|vomero|structure|vaporfly|alphafly|zoom\s*fly|invincible|novablast|nimbus|cumulus|kayano|superblast|gt\s*2000|ghost|glycerin|adrenaline|hyperion|ride|triumph|endorphin|kinvara|supernova|adizero|boston|ultraboost|wave\s*rider|wave\s*sky|wave\s*inspire|wave\s*rebellion|cloudmonster|cloudsurfer|cloudrunner|cloudboom|velocity\s*nitro|deviate\s*nitro|evo\s*sl|takumi)\b/.test(pname)) {
          score += 65;
        }
      }
      if (opts.useCase === "gym_hyrox") {
        if (/\b(dropset|metcon|nano|tribase|romaleos|savaleos|fuse|cxt|free\s*metcon|reign|cloud\s*x|rapidmove|amplimove|deviate\s*nitro.*hyrox|velocity\s*nitro.*hyrox|hyrox)\b/.test(combined)) score += 220;
        else if (/\b(novablast|nimbus|bondi|clifton|ghost|glycerin|pegasus|vomero|vaporfly|alphafly|cumulus|supernova|triumph|1080)\b/.test(pname)) score -= 260;
      } else if (/\b(dropset|metcon|nano|tribase|romaleos|savaleos)\b/.test(combined)) {
        score -= 300;
      }
      if (opts.useCase === "walking_comfort") {
        if (/\b(bondi|nimbus|glycerin|1080|more\s*v|clifton|ghost|cumulus|vomero|invincible|triumph|cloud\s*[56]|cloudtilt|cloudrunner|ultra\s*boost|ultraboost|go\s*walk|skechers)\b/.test(pname)) {
          score += 155;
        } else if (/\b(alphafly|vaporfly|adios\s*pro|metaspeed|takumi\s*sen|chiodat|spike|calcio)\b/.test(pname)) {
          score -= 150;
        }
      }
      if (opts.useCase === "road_racing" || /\b(maraton[ae]|marathon|gara|racing|competitiv[ae]|record|pb)\b/.test(qLow)) {
        if (/\b(vaporfly|alphafly|adios\s*pro|metaspeed|endorphin\s*(?:pro|elite)|deviate\s*nitro\s*elite|fast[\s-]*r|cielo\s*x|rocket\s*x|sc\s*elite|supercomp\s*elite|cloudboom|hyperion\s*elite|wave\s*rebellion\s*pro)\b/.test(pname)) {
          score += 260;
        } else if (/\b(endorphin\s*speed|zoom\s*fly|magic\s*speed|superblast|boston\s*1[23]|takumi\s*sen|evo\s*sl|mach\s*x|deviate\s*nitro|hyperion\s*max|wave\s*rebellion|neo\s*vista|neo\s*zen|rebel\s*v)\b/.test(pname)) {
          score += 145;
        } else if (/\b(pegasus\s*(?:4\d|plus)?|ghost|cumulus|clifton|bondi|nimbus|glycerin|wave\s*skyrise|wave\s*rider|wave\s*inspire|wave\s*sky|kayano|adrenaline|arahi|endorphin\s*azura|adistar|supernova|ride\s*1\d)\b/.test(pname)) {
          score -= 135;
        }
      } else if (opts.useCase === "tempo_speed") {
        if (/\b(endorphin\s*speed|zoom\s*fly|magic\s*speed|boston|evo\s*sl|takumi\s*sen|rebel\s*v|mach\s*\d|deviate\s*nitro|hyperion|novablast|superblast|kinvara)\b/.test(pname)) {
          score += 130;
        }
      } else if (opts.useCase === "stability") {
        if (/\b(kayano|gt[\s-]*2000|adrenaline|arahi|gaviota|structure|guide|tempus|wave\s*inspire|860|vongo|foreverrun|horizon|glycerin\s*gts)\b/.test(pname)) {
          score += 260;
        } else if (/\b(nimbus|bondi|glycerin(?!\s*gts)|1080|novablast|clifton|ghost|cumulus|pegasus|vomero|triumph|ride|vaporfly|alphafly|adios\s*pro)\b/.test(pname) && !/\b(gts|support|guide|stability)\b/.test(pname)) {
          score -= 140;
        }
      } else if (wantsCushion || opts.useCase === "max_cushion") {
        if (/\b(nimbus|bondi|invincible|glycerin|vomero|1080|triumph|cloudmonster|superblast|magmax|more\s*v|sky\s*flow|hurricane)\b/.test(pname)) {
          score += 145;
        } else if (/\b(adios\s*pro|vaporfly|alphafly|metaspeed|takumi\s*sen|wave\s*rebellion\s*pro|cielo\s*x|hyperion\s*elite)\b/.test(pname)) {
          score -= 140;
        }
      }
    } else if (opts.productType === "eyewear") {
      if (/\b(ciclismo|cycling|bici|bike|mtb|corsa|running|trail|sport|triathlon)\b/.test(qLow)) {
        if (/\b(sutro|radar|jawbreaker|encoder|kato|sphaera|bisphaera|flak|plazma|wind\s*jacket|evzero|flight\s*jacket|aeroshade|cutline|defender|kelion|tralyx|spinshield|matrix|fusion|speedcraft|hypercraft|prizm\s*(?:road|trail))\b/.test(combined)) {
          score += 95;
        } else if (/\b(frogskins|holbrook|lateralis|sylas|thurso|gascan|fuel\s*cell|sliver|latch|wayfarer|gibston|batwolf|ojector|actuator)\b/.test(combined)) {
          score -= 110;
        }
      }
    }

    if (opts.useCase === "compression_socks") {
      if (/\b(compress\w*|compressport|cep\b|bv\s*sport|uyn\b|oxysox|booster|calz[ae]\s+a\s+compressione)\b/.test(combined)) score += 160;
      else if (/\b(strike|academy|calcio|football|soccer)\b/.test(combined)) score -= 90;
    }
    if (opts.useCase === "cycling_bottle") {
      if (/\b(podium|borraccia|bidon|bottle|termic\w*|thermal|insulated|chill|ice|fly\s*tex)\b/.test(combined) && !/\bsoft\s*flask\b/.test(combined)) score += 150;
      else if (/\bsoft\s*flask\b/.test(combined)) score -= 120;
    }
    if (opts.useCase === "ski_thermal") {
      if (/\b(calz[ae]|calzin[oi]|socks?)\b/.test(pname)) score -= 140;
      else if (/\b(intimo|base\s*layer|termic\w*|merino|active\s*warm|odlo|x[\s-]?bionic|uyn|ortovox|maglia)\b/.test(combined)) score += 130;
    }
    if (wantsWaterproof) {
      if (/\b(gtx|gore[\s-]*tex|waterproof|impermeabil|shield|storm|rain)\b/.test(combined)) score += 90;
    } else if (opts.productType === "shoes" && /\b(gtx|gore[\s-]*tex)\b/.test(pname)) {
      score -= 25;
    }
    if (wantsHalfZip) {
      score += /\b(half[\s-]*zip|mezza[\s-]*zip|1\/2[\s-]*zip|quarter[\s-]*zip)\b/.test(combined) ? 140 : -50;
    }
    if (wantsThermal && /\b(termic|warm|merino|coldgear|winter|invern|fleece)\b/.test(combined)) {
      score += 90;
    }
    if (wantsPockets && /\b(tasc|pocket|speedpocket|2[\s-]*in[\s-]*1|2in1|cargo)\b/.test(combined)) {
      score += 90;
    }

    // Exact gender preference boost
    if (reqGenderLow) {
      const pgLow = (prod.gender ?? "unisex").toLowerCase();
      const isDual = pgLow.includes("uomo") && pgLow.includes("donna");
      if (pgLow.includes(reqGenderLow) && !isDual) score += 70;
      else if (pgLow === "unisex") score -= 15;
    }

    // Hybrid Reciprocal Rank Fusion (RRF) + semantic similarity bonus (moderate so it never overrides exact SKU match!)
    if (prod.rrf_score > 0) {
      score += prod.rrf_score;
    }
    if (prod.semantic_similarity > 0.36) {
      score += prod.semantic_similarity * 58;
    }

    // Preferred size soft boost
    if (prefSizeNorm && prod.available_sizes.some((s) => normalizeSize(s) === prefSizeNorm)) {
      score += 18;
    }

    // Valid image bonus
    if (isValidImageUrl(prod.image_url)) {
      score += 20;
    }

    // Penalize ultra-generic bucket product titles (e.g. "Acg", "Nike Acg", "Nike Acg Trail")
    // when richer model-named products exist
    const cleanNameTokens = pname
      .replace(/[^a-z0-9àèéìòù\s]+/g, " ")
      .trim()
      .split(/\s+/)
      .filter((t) => t.length >= 2);
    const nonGenericTokens = cleanNameTokens.filter((t) =>
      t !== brandLow &&
      !["acg", "trail", "running", "corsa", "nike", "adidas", "asics", "hoka", "salomon", "garmin"].includes(t)
    );
    if (nonGenericTokens.length === 0) {
      score -= 85;
    }

    // Exact-model variant alignment: when user searches a base model (e.g. "Garmin Fenix 8" or "Salomon Speedcross 6" or "Babolat Technical Viper")
    // without specialized tier suffixes, gently prefer base standard variants over expensive Pro/LTE/GTX/Soft editions
    if (entityTokens.length > 0 && !isComparison) {
      const tierChecks: Array<{ tokRe: RegExp; penalty: number }> = [
        { tokRe: /\b(?:pro|lte|solar|titanium|titanio|microled)\b/i, penalty: 45 },
        { tokRe: /\b(?:gtx|gore[\s-]*tex|waterproof|atr|wide|2e|4e)\b/i, penalty: 38 },
        { tokRe: /\b(?:soft|team|lite|light)\b/i, penalty: 22 },
      ];
      for (const tc of tierChecks) {
        if (!tc.tokRe.test(qLow) && tc.tokRe.test(pname)) {
          score -= tc.penalty;
        }
      }
    }

    // Sneaker franchise Roman/Arabic generation recency when user asks generically without version digits
    if (
      (opts.productType === "basketball_shoes" || opts.productType === "shoes") &&
      queryModelDigits.size === 0 &&
      !/\b(?:xvi|xvii|xviii|xix|xx|xxi|xxii|xxiii|xxiv)\b/i.test(qLow) &&
      /\b(lebron|jordan|kobe|kd)\b/i.test(pname)
    ) {
      const romanMap: Record<string, number> = {
        xxiv: 24, xxiii: 23, xxii: 22, xxi: 21, xx: 20,
        xix: 19, xviii: 18, xvii: 17, xvi: 16, xv: 15, xiv: 14,
      };
      const romM = pname.match(/\b(xxiv|xxiii|xxii|xxi|xx|xix|xviii|xvii|xvi|xv|xiv)\b/i);
      const digM = pname.match(/\b(?:lebron|jordan|kobe|kd)\s+(\d{1,2})\b/i);
      const sneakerGen = romM ? romanMap[romM[1].toLowerCase()] : digM ? Number(digM[1]) : null;
      if (sneakerGen != null) {
        if (sneakerGen >= 21) score += 55;
        else if (sneakerGen <= 18) score -= 45;
      }
    }

    // Best-price value weighting on padel rackets so affordable verified editions aren't buried under RRP listings
    if (!opts.sortBy && opts.productType === "padel_racket" && (prod.best_price ?? 0) >= 38) {
      score += Math.max(0, Math.min(45, (250 - (prod.best_price ?? 250)) * 0.45));
    }

    // Multi-store consensus, stock depth, freshness & savings tie-breakers (count DISTINCT partner stores!)
    const distinctStores = new Set(prod.offers.map((o) => o.store_id)).size;
    if (distinctStores >= 4) score += 38;
    else if (distinctStores >= 2) score += 22;
    else if (prod.offers.length >= 2) score += 6;
    const isFootwearScore = opts.productType != null && FOOTWEAR_PRODUCT_TYPES.has(opts.productType);
    if (!opts.hasExplicitSize && !opts.sortBy && isFootwearScore && prod.broad_stock_best_price == null && (prod.best_offer_size_count ?? 0) >= 1 && (prod.best_offer_size_count ?? 0) <= 2) {
      // Heavily demote footwear cards whose ONLY stock is 1-2 fringe sizes (e.g. only 36.5 or only 48.5)
      score -= 95;
    } else if (!opts.hasExplicitSize && !opts.sortBy && prod.best_offer_size_count === 1 && prod.broad_stock_best_price == null && distinctStores < 3) {
      score -= 20;
    } else if (!opts.hasExplicitSize && (prod.best_offer_size_count ?? 0) >= 5) {
      score += 32;
    } else if (!opts.hasExplicitSize && prod.broad_stock_best_price != null) {
      score += 18;
    }
    // Coupon savings tie-breaker (modest boost when an active verified store coupon lowers effective cost)
    const bestOfferCoupon = prod.offers[0]?.coupon_discount_pct ?? 0;
    if (bestOfferCoupon > 0) {
      score += Math.min(bestOfferCoupon * 0.5, 15);
    }
    score += Math.min((prod.cross_store_savings ?? 0) * 0.12, 16);
    if (prod.freshest_checked_at_ms > 0) {
      const ageDays = (Date.now() - prod.freshest_checked_at_ms) / 86_400_000;
      if (ageDays <= 3) score += 12;
      else if (ageDays <= 7) score += 6;
      else if (ageDays > 21) score -= 12;
    }

    prod.relevance_score = score;
    gated.push(prod);
  }

  if (gated.length === 0) return [];

  // 5. HARD ENTITY & MODEL-NUMBER CUTOFF (zero-pollution guarantee, compound- & fuzzy-aware!)
  // Require at least one distinctive alpha token (or compound-merged span like "super"+"blast" -> "superblast")
  // to match when distinctive alpha tokens are present (prevents "Adidas Adios Pro 4" matching "Adidas Daily 4").
  const matchesDistinctiveAlpha = (p: InternalProduct): boolean => p.matched_distinctive_alpha !== false;

  let finalList = gated;
  if (entityTokens.length > 0) {
    if (isComparison) {
      // On comparisons, keep products matching ANY entity token (do NOT drop unnumbered "Brooks Ghost" because of "Hoka Clifton 9"!)
      const compMatches = finalList.filter((p) => p.matched_entity_count > 0);
      if (compMatches.length > 0) finalList = compMatches;
    } else {
      const exactAll = finalList.filter((p) =>
        p.matched_entity_count === entityTokens.length &&
        (queryModelDigits.size === 0 || p.matched_digit_exact)
      );
      if (exactAll.length > 0) {
        const strictExactAll = exactAll.filter((p) => (p.matched_exact_count ?? 0) === entityTokens.length);
        finalList = strictExactAll.length > 0 ? strictExactAll : exactAll;
      } else {
        const anyEntity = finalList.filter((p) => p.matched_entity_count > 0 && matchesDistinctiveAlpha(p));
        if (anyEntity.length > 0) {
          const maxMatched = Math.max(...anyEntity.map((p) => p.matched_entity_count));
          if (maxMatched >= 2) {
            finalList = anyEntity.filter((p) => p.matched_entity_count >= maxMatched);
          } else {
            finalList = anyEntity;
          }
        } else {
          return [];
        }
      }
    }
  }

  // 6. Relative relevance score cutoff (drop weak noise tail while NEVER dropping items that matched all required entity tokens!)
  const topScore = Math.max(...finalList.map((p) => p.relevance_score));
  if (topScore >= 120) {
    const minKeep = Math.max(20, topScore * (entityTokens.length > 0 ? 0.25 : 0.18));
    const trimmed = finalList.filter((p) =>
      p.relevance_score >= minKeep ||
      (entityTokens.length > 0 && p.matched_entity_count === entityTokens.length && p.relevance_score > 0)
    );
    if (trimmed.length > 0) finalList = trimmed;
  }

  // 7. Sort by explicit sortBy when requested, else by relevance -> offer count -> best price
  const maxDiscountOf = (p: InternalProduct): number => {
    let bestD = 0;
    for (const o of p.offers) {
      const d = o.discount_pct ?? (o.original_price && o.original_price > o.price ? ((o.original_price - o.price) / o.original_price) * 100 : 0);
      if (d > bestD) bestD = d;
    }
    return bestD;
  };
  if (opts.sortBy === "price_asc") {
    finalList.sort((a, b) => (a.best_price ?? 99999) - (b.best_price ?? 99999) || b.relevance_score - a.relevance_score);
  } else if (opts.sortBy === "price_desc") {
    finalList.sort((a, b) => (b.best_price ?? 0) - (a.best_price ?? 0) || b.relevance_score - a.relevance_score);
  } else if (opts.sortBy === "discount_desc") {
    finalList.sort((a, b) => maxDiscountOf(b) - maxDiscountOf(a) || (a.best_price ?? 99999) - (b.best_price ?? 99999));
  } else {
    finalList.sort((a, b) => {
      if (Math.abs(b.relevance_score - a.relevance_score) > 12.0) {
        return b.relevance_score - a.relevance_score;
      }
      const aTot = a.offers[0]?.total_price ?? a.best_price ?? 9999;
      const bTot = b.offers[0]?.total_price ?? b.best_price ?? 9999;
      if (entityTokens.length > 0 && Math.abs(aTot - bTot) > 1.0) {
        return aTot - bTot;
      }
      if (b.offers.length !== a.offers.length) return b.offers.length - a.offers.length;
      return aTot - bTot;
    });
  }

  // 8. Deduplicate / merge identical canonical models (including unclustered brand/title/synonym variants)
  const isNoisyName = (name: string): boolean =>
    /\b(sneakers?|sollevamento\s+pesi|adulto|gara\s+su\s+strada|competizione|sportiv[oa]|tracker\s+hrm|tg\.?\s*(?:xs|s|m|l|xl|xxl))\b/i.test(name) ||
    /\b(?:hrm\s*\d+|h9|h10)\s+(?:hr\s+)?(?:xs|xl|xxl)\b/i.test(name) ||
    /\b(\w+)\s+(?:\S+\s+){0,2}\1\b/i.test(name);

  const deduped: InternalProduct[] = [];
  for (const prod of finalList) {
    const cnameKey = buildCanonicalMergeKey(prod.canonical_name, prod.brand);
    const pGender = (prod.gender ?? "Unisex").trim();

    let merged = false;
    for (const ex of deduped) {
      const exBase = buildCanonicalMergeKey(ex.canonical_name, ex.brand);
      if (exBase !== cnameKey) continue;
      const exGender = (ex.gender ?? "Unisex").trim();
      const sameGender = exGender.toLowerCase() === pGender.toLowerCase() ||
        exGender.toLowerCase() === "unisex" ||
        pGender.toLowerCase() === "unisex";

      if (sameGender) {
        // Prefer the cleaner canonical name (with brand prefix and without noisy scraper descriptors)
        const exHasBrand = Boolean(ex.brand && ex.canonical_name.toLowerCase().startsWith(ex.brand.toLowerCase()));
        const prodHasBrand = Boolean(prod.brand && prod.canonical_name.toLowerCase().startsWith(prod.brand.toLowerCase()));
        if (
          (isNoisyName(ex.canonical_name) && !isNoisyName(prod.canonical_name)) ||
          (!exHasBrand && prodHasBrand && !isNoisyName(prod.canonical_name))
        ) {
          ex.canonical_name = prod.canonical_name;
        }
        if (exGender.toLowerCase() === "unisex" && pGender.toLowerCase() !== "unisex") {
          ex.gender = pGender;
        }
        // Merge unique offers into the primary card
        const exKeys = new Set(ex.offers.map((o) => `${o.store_id}|${o.url}`));
        for (const o of prod.offers) {
          const k = `${o.store_id}|${o.url}`;
          if (!exKeys.has(k)) {
            ex.offers.push(o);
            exKeys.add(k);
          }
        }
  // Collapse duplicate clusters in deduped AND re-apply outlier-safe offer stats
        const isFootwearMerge = Boolean(opts.productType && FOOTWEAR_PRODUCT_TYPES.has(opts.productType));
        const mergedStats = computeOfferStats(ex.offers, {
          hasExplicitSize: Boolean(opts.hasExplicitSize),
          isFootwear: isFootwearMerge,
        });
        ex.offers.length = 0;
        ex.offers.push(...mergedStats.offers);
        ex.best_price = mergedStats.best_price;
        ex.highest_price = mergedStats.highest_price;
        ex.distinct_store_count = mergedStats.distinct_store_count;
        ex.best_offer_size_count = mergedStats.best_offer_size_count;
        ex.broad_stock_best_price = mergedStats.broad_stock_best_price;
        ex.cross_store_savings = mergedStats.cross_store_savings;
        if (!isValidImageUrl(ex.image_url) && isValidImageUrl(prod.image_url)) {
          ex.image_url = prod.image_url;
        }
        // Merge gallery images
        if (prod.gallery_images && prod.gallery_images.length > 0) {
          const g = ex.gallery_images ? [...ex.gallery_images] : [];
          for (const img of prod.gallery_images) {
            if (isValidImageUrl(img) && !g.includes(img)) g.push(img);
          }
          ex.gallery_images = g.length > 0 ? g.slice(0, 6) : null;
        }
        merged = true;
        break;
      } else {
        // Different explicit gender variants (Uomo vs Donna): disambiguate titles cleanly
        if ((exGender === "Uomo" || exGender === "Donna") && !ex.canonical_name.endsWith(`(${exGender})`)) {
          ex.canonical_name = `${ex.canonical_name} (${exGender})`;
        }
        if ((pGender === "Uomo" || pGender === "Donna") && !prod.canonical_name.endsWith(`(${pGender})`)) {
          prod.canonical_name = `${prod.canonical_name} (${pGender})`;
        }
      }
    }
    if (!merged) deduped.push(prod);
  }

  return deduped;
}

/**
 * Produces a clean, normalized merge key for runtime cross-store deduplication so fragmented DB clusters
 * (e.g. "Zoom Fly 6" + "Nike Zoom Fly 6 (Uomo)" + "Zoom Fly 6 Competizione", or
 * "Nike Pegasus 41 Gtx" + "Nike Zm Pegasus 41 Gore Tex", or
 * "Under Armour Cappellino Visiera Blitzing" + "Under Armour Cappello Ua Blitzing")
 * merge cleanly into a single comparative multi-store card without conflating distinct models/versions.
 */
export function buildCanonicalMergeKey(canonicalName: string, brand?: string | null): string {
  const bLow = (brand ?? "").trim().toLowerCase();
  let s = (canonicalName ?? "")
    .trim()
    .toLowerCase()
    .replace(/ē/g, "e")
    .replace(/í/g, "i")
    .replace(/\s*\((uomo|donna|unisex|junior)\)\s*$/i, "")
    .replace(/\b(\d+)([a-z]{3,})\b/gi, "$1 $2")
    .replace(/\bhoka\s+one(?:\s+one)?\b/g, "hoka")
    .replace(/\bgore[\s-]*tex\b/g, "gtx")
    .replace(/\b(?:air\s+)?(?:zoomx?|zm)\s+(pegasus|vomero|structure|winflo|alphafly|vaporfly)\b/g, "$1")
    .replace(/\bzm\b/g, "zoom")
    .replace(/\balphafly\s+next\s*%?\s*(\d+)\b/g, "alphafly $1")
    .replace(/\b(?:zoomx?\s+)?vaporfly(?:\s+next\s*%?)?\s*(\d+)\b/g, "vaporfly $1")
    .replace(/\badizero\s+sl\s*(\d+)\b/g, "adizero sl $1")
    .replace(/\b(?:eliud\s+kipchoge\s+pink|hakone\s+red\s+blue|hakone\s+blue\s+red|sand\s+purple\s+gold|alabaster\s+yellow\s+gold|splash\s+fire|light\s+strike\s+pro(?:\s+notte)?|lightstrikepro|ekiden|crocus|daikanyama|glam|citron|grigiastro|verdastro|arancioni|marrone|neon|notte|tsukiakari|cobalt|fuchsia|lilac|slate|ivory|teal|coral|obsidian|anthracite|charcoal|medium\s+elettrico|elettrico|carbon\s+cosmic|limelight\s+seedling|sunny\s+sizzle|glm|polvere|brightstride|turbo\s+blk|midnight\s+orange\s+glow|sunny\s+sizzle|carrier)\b/g, " ")
    .replace(/\b2\s+in\s+1\b|\b2\s+1\b/g, "2in1")
    .replace(/\b(cappellino|cappello|berretto)\b/g, "cap")
    .replace(/\b(montre\s+connect[eé]e|activity\s+tracker|monitor\s+frecuencia\s+cardiaca|monitor\s+frequenza\s+cardiaca|connesso|smart\s*trainer|home\s*trainer|smartwatch|sportwatch|orologio|rullo|rulli|musica)\b/g, (m) => m.toLowerCase() === "musica" ? "music" : " ")
    .replace(/\b(sneakers?|scarpe|scarpa|neutrali|neutre|neutro|sollevamento\s+pesi|trainer|adulto|uomini|uomo|donne|donna|unisex|mens?|womens?|wmns|gara\s+su\s+strada|competizione|da\s+corsa|sportiv[oa]|visiera|grigiastro|notturno|sporco|plata|kaki|blk|occhial[ie]|sunglasses|sole|basket|racchett[ae]|padel|pala)\b/g, " ");

  // Collapse Forerunner 265 Music -> Forerunner 265 (all 265s have Music) and strip noisy watch case sizes like "aqua 46 mm"
  s = s.replace(/\bforerunner\s+265\s+music\b/g, "forerunner 265");
  if (/\b(forerunner|coros\s+pace)\b/i.test(s)) {
    s = s.replace(/\b(?:aqua|black|white|slate|pink|stone|emerald)\b/g, " ")
      .replace(/\b(?:4[1236])\s*mm\b/g, " ");
  }

  // Collapse Oakley eyewear SKU codes & colorway suffixes while preserving lens/frame variants (sweep, polarized)
  if (bLow === "oakley" || /\b(sutro|radar\s+ev|jawbreaker|encoder|bisphaera|sphaera)\b/i.test(s)) {
    s = s
      .replace(/\b(?:ref|cod|p\s*n)?\s*oo\d{4}[\s-]*\d*\b/gi, " ")
      .replace(/\b(?:prizm|matte|opaco|polished|ink|jade|sapphire|navy|road|24k|carbonio|white|black|nero|bianco|steel|high\s+resolution)\b/gi, " ");
  }

  // Collapse watch band-size/color suffixes on GPS watches (preserve smaller watch case models like "265s"/"7s")
  if (/\b(forerunner|fenix|instinct|vantage|pacer|ignite|suunto\s+run|suunto\s+race|coros\s+pace)\b/i.test(s)) {
    s = s.replace(/\b(all|s[\s/-]*l|m[\s/-]*l|xs|xl|xxl)\b/g, " ");
  }

  if (bLow === "under armour") {
    s = s.replace(/\bua\b/g, " ");
  }

  // Collapse fragmented heart-rate monitor variants (e.g. "Garmin Sensore Frequenza Cardiaca Hrm 200",
  // "Garmin Tracker Hrm 200 Xs", "Garmin Fascia Hrm 200 Xl", "Garmin Fascia Cardio Hrm 200" -> "garmin hrm 200")
  if (/\b(hrm|h10|h9|verity|oh1|tickr|trackr\s*hr)\b/i.test(s)) {
    s = s
      .replace(/\b(?:sensore|misuratore|monitor)\s+(?:di\s+)?(?:frequenza\s+cardiaca|cardiaco)\b/g, " ")
      .replace(/\b(?:fasc(?:ia|e)\s*cardio|cintura\s*cardio|fasc(?:ia|e)|tracker|bluetooth|ant\+?|optical|armband)\b/g, " ")
      .replace(/\b(?:tg\.?\s*)?(?:m[\s/-]+x?xl|xs[\s/-]+s|s[\s/-]+m|xs|xxl|xl|m|s|l)\b/g, " ");
    if (/\b(h9|h10|hrm)\b/i.test(s)) {
      s = s.replace(/\bhr\b/g, " ");
    }
  }

  if (bLow) {
    s = s.replace(new RegExp(`\\b${escapeRegExp(bLow)}\\b`, "gi"), " ");
  }

  const rawTokens = s
    .replace(/[^a-z0-9àèéìòù]+/g, " ")
    .trim()
    .split(/\s+/)
    .filter(Boolean);

  // Deduplicate repeated tokens while preserving order (e.g. "asics cap asics 5 pannelli")
  const dedupedTokens: string[] = [];
  const seenToks = new Set<string>();
  for (const t of rawTokens) {
    if (!seenToks.has(t)) {
      seenToks.add(t);
      dedupedTokens.push(t);
    }
  }

  const core = dedupedTokens.join(" ").trim();
  if (bLow && core && !core.startsWith(`${bLow} `) && core !== bLow) {
    return `${bLow} ${core}`;
  }
  return core || (canonicalName ?? "").trim().toLowerCase();
}

// ============================================================================
// Main Hybrid Catalog Search Engine
// ============================================================================

const OFFER_SELECT =
  "id,product_id,store_id,store_name,raw_title,current_price,original_price,discount_pct,product_url,image_url,gallery_images,available_sizes,shipping_cost,free_shipping_threshold,courier,products(id,canonical_name,brand,category,gender,image_url,gallery_images)";

export interface SearchCatalogOptions {
  rawQuery?: string | null;
  keywords?: string[];
  brand?: string | null;
  excludedBrands?: string[] | null;
  category?: string | null;
  productType?: ProductType | null;
  useCase?: UseCase | null;
  ftsQuery?: string | null;
  entityTokens?: string[];
  isComparison?: boolean;
  maxPrice?: number | null;
  minPrice?: number | null;
  size?: string | null;
  sizes?: string[] | null;
  preferredSize?: string | null;
  gender?: string | null;
  store?: string | null;
  excludedStores?: string[] | null;
  excludedFeatures?: string[] | null;
  freeShipping?: boolean;
  onSale?: boolean;
  minDiscount?: number | null;
  colorTokens?: string[] | null;
  requireColor?: boolean;
  sortBy?: SortByMode | null;
  browseOnly?: boolean;
  excludeIds?: string[] | null;
  semanticQuery?: string | null;
  allowSemantic?: boolean;
  allowZeroResultSemanticRescue?: boolean;
  limit?: number;
  coupons?: StoreCouponRecord[] | null;
  onRpcError?: (error: { code?: string; message?: string }) => void;
}

interface SemanticRpcRow extends Omit<RpcProductRow, "lexical_score"> {
  similarity: number;
}

export async function searchCatalogOffers(
  supabase: SupabaseClient,
  opts: SearchCatalogOptions,
): Promise<MatchedProductOut[]> {
  const limit = Math.min(Math.max(opts.limit ?? 35, 1), 80);
  const rawQuery = normalizeQueryTypos(opts.rawQuery ?? (opts.keywords ?? []).join(" "));
  const brand = opts.brand !== undefined ? (opts.brand?.trim() || null) : extractBrand(rawQuery, null);
  const excludedBrands = opts.excludedBrands && opts.excludedBrands.length > 0 ? opts.excludedBrands : null;
  const excludedStores = opts.excludedStores && opts.excludedStores.length > 0
    ? opts.excludedStores.map((s) => s.trim().toLowerCase()).filter(Boolean)
    : null;
  const excludeIds = opts.excludeIds && opts.excludeIds.length > 0
    ? Array.from(new Set(opts.excludeIds.map((id) => id.trim()).filter(Boolean))).slice(0, 300)
    : null;
  const excludeIdSet = excludeIds ? new Set(excludeIds) : null;
  const productType = opts.productType !== undefined ? opts.productType : detectSingleProductType(rawQuery);
  const entityTokens = opts.browseOnly ? [] : (opts.entityTokens ?? extractSpecificEntityTokens(rawQuery, brand));
  const isComparison = Boolean(opts.isComparison);

  const useCase = opts.useCase ?? detectUseCase(rawQuery, productType);
  const searchTerms = opts.browseOnly
    ? []
    : buildCatalogSearchTerms({
        rawQuery,
        keywords: opts.keywords,
        brand,
        productType,
        useCase,
        entityTokens,
        isComparison,
        hasStoreFilter: Boolean(opts.store),
      });

  const blockedCategories = getBlockedCategoriesForProductType(productType);
  const sizeInput = (opts.sizes && opts.sizes.length > 0) ? opts.sizes : (opts.size ?? null);
  const sizeVariantsSql = buildSizeVariantsForSql(sizeInput, opts.gender);
  const candidateMap = new Map<string, InternalProduct>();

  const offerBuildOpts = {
    maxPrice: opts.maxPrice,
    minPrice: opts.minPrice,
    size: opts.size,
    sizes: opts.sizes ?? null,
    gender: opts.gender,
    store: opts.store,
    excludedStores,
    freeShipping: opts.freeShipping,
    onSale: opts.onSale,
    minDiscount: opts.minDiscount,
    coupons: opts.coupons ?? null,
  };

  const ingestRpcRows = (rows: RpcProductRow[] | null | undefined) => {
    if (!Array.isArray(rows)) return;
    for (const row of rows) {
      if (excludeIdSet?.has(row.id)) continue;
      const built = buildInternalProductFromOffers(
        {
          id: row.id,
          canonical_name: row.canonical_name,
          brand: row.brand,
          category: row.category,
          gender: row.gender,
          image_url: row.image_url,
          gallery_images: row.gallery_images,
        },
        row.offers ?? [],
        offerBuildOpts,
        Number(row.lexical_score ?? 0),
        0,
      );
      if (!built) continue;
      const existing = candidateMap.get(built.id);
      if (!existing) {
        candidateMap.set(built.id, built);
      } else {
        existing.lexical_score = Math.max(existing.lexical_score, built.lexical_score);
      }
    }
  };

  const ingestSemanticRows = (rows: SemanticRpcRow[] | null | undefined) => {
    if (!Array.isArray(rows)) return;
    for (const row of rows) {
      if (excludeIdSet?.has(row.id)) continue;
      const sim = Number(row.similarity ?? 0);
      const existing = candidateMap.get(row.id);
      if (existing) {
        existing.semantic_similarity = Math.max(existing.semantic_similarity, sim);
        continue;
      }
      const built = buildInternalProductFromOffers(
        {
          id: row.id,
          canonical_name: row.canonical_name,
          brand: row.brand,
          category: row.category,
          gender: row.gender,
          image_url: row.image_url,
          gallery_images: row.gallery_images,
        },
        row.offers ?? [],
        offerBuildOpts,
        0,
        sim,
      );
      if (built) candidateMap.set(built.id, built);
    }
  };

  // 1. Primary Product-Level Hybrid Lexical RPC v4 + Parallel Filtered pgvector v2 (RRF)
  const categoryAllowedForProductType = getAllowedCategoriesForProductType(productType);
  // Push allowed_categories into SQL whenever productType is known and we don't need cross-bucket entity rescue!
  // Enables Postgres idx_products_category B-tree index scans (5x-15x faster!) and eliminates cross-category noise early!
  const lexicalAllowedCategories = (categoryAllowedForProductType && (searchTerms.length === 0 || (entityTokens.length === 0 && productType !== "long_sleeve_top")))
    ? categoryAllowedForProductType
    : (searchTerms.length === 0 ? categoryAllowedForProductType : null);

  // When browsing cheapest-first (price_asc), apply realistic category floor prices in SQL so
  // €5 laces / €15 slides / €20 kids shoes don't exhaust the SQL LIMIT before reaching real adult products!
  let effectiveSqlMinPrice = opts.minPrice ?? null;
  if (opts.sortBy === "price_asc") {
    const shoeTypes: ProductType[] = ["shoes", "trail_shoes", "padel_shoes", "basketball_shoes", "tennis_shoes", "volleyball_shoes", "football_boots"];
    if (productType && shoeTypes.includes(productType)) {
      effectiveSqlMinPrice = Math.max(effectiveSqlMinPrice ?? 0, 24);
    } else if (productType === "gps_watch") {
      effectiveSqlMinPrice = Math.max(effectiveSqlMinPrice ?? 0, 65);
    } else if (productType === "bike_computer") {
      effectiveSqlMinPrice = Math.max(effectiveSqlMinPrice ?? 0, 38);
    } else if (productType === "heart_rate_monitor") {
      effectiveSqlMinPrice = Math.max(effectiveSqlMinPrice ?? 0, 18);
    } else if (productType === "padel_racket" || productType === "tennis_racket") {
      effectiveSqlMinPrice = Math.max(effectiveSqlMinPrice ?? 0, 38);
    } else if (productType === "smart_trainer") {
      effectiveSqlMinPrice = Math.max(effectiveSqlMinPrice ?? 0, 150);
    }
  }

  const rpcBaseParams = {
    blocked_categories: blockedCategories,
    gender_filter: opts.gender ?? null,
    max_price_filter: opts.maxPrice ?? null,
    min_price_filter: effectiveSqlMinPrice,
    store_filter: opts.store ?? null,
    size_candidates: sizeVariantsSql,
    free_shipping_only: Boolean(opts.freeShipping),
    on_sale_only: Boolean(opts.onSale),
    min_discount_filter: opts.minDiscount ?? null,
    color_tokens: opts.colorTokens && opts.colorTokens.length > 0 ? opts.colorTokens : null,
    require_color: Boolean(opts.requireColor && opts.colorTokens && opts.colorTokens.length > 0),
    excluded_brands: excludedBrands,
    excluded_stores: excludedStores,
    sort_mode: opts.sortBy ?? null,
    exclude_product_ids: excludeIds,
  };

  // Run filtered pgvector semantic search IN PARALLEL with lexical RPC for conceptual / non-SKU queries
  // (also enabled for conceptual sortBy queries — final sortBy guarantees strict price/discount ordering!)
  const hasDigitEntity = entityTokens.some((t) => /^\d+$/.test(t));
  const semanticQueryStr = opts.semanticQuery?.trim() ? normalizeQueryTypos(opts.semanticQuery) : "";
  const isParallelHybrid = opts.allowSemantic !== false &&
    semanticQueryStr.length >= 3 &&
    !isComparison &&
    entityTokens.length === 0;

  const runFilteredSemantic = async (queryText: string, threshold: number, count: number): Promise<SemanticRpcRow[]> => {
    const emb = await getQueryEmbedding(queryText);
    if (!emb) return [];
    const semParams = {
      query_embedding: emb,
      match_threshold: threshold,
      match_count: count,
      brand_filter: brand,
      excluded_brands: excludedBrands,
      allowed_categories: categoryAllowedForProductType,
      blocked_categories: blockedCategories,
      gender_filter: opts.gender ?? null,
      max_price_filter: opts.maxPrice ?? null,
      min_price_filter: effectiveSqlMinPrice,
      store_filter: opts.store ?? null,
      excluded_stores: excludedStores,
      size_candidates: sizeVariantsSql,
      free_shipping_only: Boolean(opts.freeShipping),
      on_sale_only: Boolean(opts.onSale),
      min_discount_filter: opts.minDiscount ?? null,
      exclude_product_ids: excludeIds,
    };
    const { data: semRows, error: semError } = await supabase.rpc("match_products_semantic_v3", semParams);
    if (semError) {
      const { data: fbRows, error: fbErr } = await supabase.rpc("match_products_semantic_v2", semParams);
      if (!fbErr) return Array.isArray(fbRows) ? (fbRows as SemanticRpcRow[]) : [];
      console.error("[catalog] RPC error: match_products_semantic_v3", semError.code, semError.message);
      opts.onRpcError?.(semError);
      return [];
    }
    return Array.isArray(semRows) ? (semRows as SemanticRpcRow[]) : [];
  };

  const FTS_GENERIC_STOP = new Set([
    "pro", "max", "air", "run", "zoom", "wave", "gel", "lite", "speed",
    "shoes", "scarpe", "running", "corsa", "uomo", "donna", "unisex",
  ]);
  // Strip ONLY the current query's own brand tokens (NEVER flatten all 200 KNOWN_BRANDS,
  // which previously stripped real model words like "instinct", "peak", "head", "cube", "fox"!)
  const brandTokSet = new Set(
    brand ? foldAccents(brand).toLowerCase().split(/[^a-z0-9]+/).filter((t) => t.length >= 2) : [],
  );
  const buildFtsOrQuery = (): string | null => {
    const src = (opts.ftsQuery ?? "").trim();
    if (src) return src;
    if (opts.browseOnly) return null;
    // When specific entity tokens are present, use AND semantics (space-joined) and keep 2-char/digit model tokens!
    if (entityTokens.length > 0) {
      const entToks = entityTokens
        .map((tok) => foldAccents(tok).toLowerCase().replace(/[^a-z0-9]/g, ""))
        .filter((tok) => (tok.length >= 2 || /^\d+$/.test(tok)) && !GENERIC_ENTITY_STOPWORDS.has(tok) && !brandTokSet.has(tok))
        .slice(0, 5);
      return entToks.length > 0 ? entToks.join(" ") : null;
    }
    const isSelective = (tok: string) =>
      tok.length >= 3 &&
      !GENERIC_ENTITY_STOPWORDS.has(tok) &&
      !FTS_GENERIC_STOP.has(tok) &&
      !brandTokSet.has(tok) &&
      !/^\d+$/.test(tok);
    const rawToks = normalizeQueryTypos(rawQuery)
      .toLowerCase()
      .replace(/[^a-z0-9àèéìòù\s]+/g, " ")
      .split(/\s+/)
      .filter(isSelective);
    const seedToks = new Set<string>(rawToks.slice(0, 4));
    for (const term of searchTerms.slice(0, 3)) {
      for (const tok of term.toLowerCase().split(/\s+/)) {
        if (isSelective(tok)) seedToks.add(tok);
      }
    }
    const arr = Array.from(seedToks).slice(0, 5);
    return arr.length >= 2 ? arr.join(" OR ") : (arr[0] ?? null);
  };
  const ftsQueryStr = buildFtsOrQuery();

  const runLexicalSearch = async (
    terms: string[],
    brandFilter: string | null,
    allowedCats: string[] | null,
    resLimit: number,
  ): Promise<RpcProductRow[] | null> => {
    const effectiveFts = (terms.length > 0 && (!hasDigitEntity || entityTokens.length > 0)) ? ftsQueryStr : null;
    const { data, error } = await supabase.rpc("search_products_catalog_v5", {
      ...rpcBaseParams,
      search_terms: terms.length > 0 ? terms : null,
      brand_filter: brandFilter,
      allowed_categories: allowedCats,
      result_limit: resLimit,
      fts_query: effectiveFts,
    });
    if (error) {
      if (error.code === "57014" && terms.length > 2) {
        const { data: retryData, error: retryError } = await supabase.rpc("search_products_catalog_v5", {
          ...rpcBaseParams,
          search_terms: terms.slice(0, 2),
          brand_filter: brandFilter,
          allowed_categories: allowedCats,
          result_limit: resLimit,
          fts_query: hasDigitEntity ? null : effectiveFts,
        });
        if (!retryError) {
          return (retryData as RpcProductRow[] | null) ?? null;
        }
      }
      const { data: v4Data, error: v4Err } = await supabase.rpc("search_products_catalog_v4", {
        ...rpcBaseParams,
        search_terms: terms.length > 0 ? terms : null,
        brand_filter: brandFilter,
        allowed_categories: allowedCats,
        result_limit: resLimit,
      });
      if (!v4Err) return (v4Data as RpcProductRow[] | null) ?? null;
      console.error("[catalog] RPC error: search_products_catalog_v5", error.code, error.message);
      opts.onRpcError?.(error);
      return null;
    }
    return (data as RpcProductRow[] | null) ?? null;
  };

  const rpcResultLimit = opts.sortBy === "price_asc"
    ? Math.min(Math.max(limit * 3, 80), 140)
    : Math.min(Math.max(limit * 2, 44), 90);

  const sqlSearchTerms = searchTerms.slice(0, 6);
  const lexicalPromise = (sqlSearchTerms.length > 0 || brand || lexicalAllowedCategories)
    ? runLexicalSearch(sqlSearchTerms, brand, lexicalAllowedCategories, rpcResultLimit)
    : Promise.resolve<RpcProductRow[] | null>(null);

  const parallelSemanticPromise = isParallelHybrid
    ? runFilteredSemantic(semanticQueryStr, 0.36, 45)
    : Promise.resolve<SemanticRpcRow[]>([]);

  const [primaryLexRows, parallelSemRows] = await Promise.all([lexicalPromise, parallelSemanticPromise]);
  ingestRpcRows(primaryLexRows);
  ingestSemanticRows(parallelSemRows);

  // 2. If brand + exact entity tokens returned 0 (e.g. brand spelled differently in DB), retry without brand_filter
  // Still enforce strict brand-family matching in scoreAndGateProducts so we NEVER leak wrong brands!
  if (candidateMap.size === 0 && entityTokens.length > 0 && brand) {
    const rpcRows = await runLexicalSearch(searchTerms.slice(0, 6), null, null, 80);
    ingestRpcRows(rpcRows);
  }

  // 3. Fallback Semantic pgvector Search when parallel hybrid didn't run:
  //    - Non-digit entity queries with < 6 lexical hits & no strong entity match
  //    - Zero-candidate rescue EVEN on exact/digit model queries when both lexical & pg_trgm returned 0;
  //      scoreAndGateProducts still enforces distinctive alpha + exact digit verification so fake SKUs NEVER hallucinate!
  const effectiveSemRescueQuery = semanticQueryStr || (entityTokens.length > 0 ? rawQuery.trim() : "");
  const canRunNonDigitRescue = !isParallelHybrid && opts.allowSemantic !== false && effectiveSemRescueQuery.length >= 3 && !opts.sortBy && !hasDigitEntity;
  const canRunZeroCandidateRescue = !isParallelHybrid &&
    (opts.allowSemantic !== false || Boolean(opts.allowZeroResultSemanticRescue)) &&
    !opts.browseOnly &&
    !opts.sortBy &&
    candidateMap.size === 0 &&
    entityTokens.length > 0 &&
    effectiveSemRescueQuery.length >= 4;
  if (canRunZeroCandidateRescue || canRunNonDigitRescue) {
    const lexicalValues = Array.from(candidateMap.values());
    const hasStrongEntityLexical = entityTokens.length > 0 && lexicalValues.some((p) =>
      matchEntityTokensAgainstText(entityTokens, [
        p.canonical_name,
        extractCleanProductIdSlug(p.id),
        p.brand ?? "",
      ]).matchedCount === entityTokens.length
    );
    if (canRunZeroCandidateRescue || (!hasStrongEntityLexical && candidateMap.size < 6)) {
      const semThreshold = entityTokens.length > 0 ? (canRunZeroCandidateRescue ? 0.50 : 0.48) : 0.38;
      const fallbackSemRows = await runFilteredSemantic(effectiveSemRescueQuery, semThreshold, canRunZeroCandidateRescue ? 25 : 35);
      ingestSemanticRows(fallbackSemRows);
    }
  }

  // 3b. Reciprocal Rank Fusion (RRF) across lexical & semantic candidate lists (k = 40)
  // Items surfaced by BOTH FTS/trigram and pgvector embeddings receive a decisive combined rank boost!
  const allCandidates = Array.from(candidateMap.values());
  const lexRanked = allCandidates
    .filter((p) => p.lexical_score > 0)
    .sort((a, b) => b.lexical_score - a.lexical_score);
  const semRanked = allCandidates
    .filter((p) => p.semantic_similarity > 0)
    .sort((a, b) => b.semantic_similarity - a.semantic_similarity);

  if (semRanked.length > 0) {
    const lexRankById = new Map<string, number>();
    lexRanked.forEach((p, idx) => lexRankById.set(p.id, idx + 1));
    const semRankById = new Map<string, number>();
    semRanked.forEach((p, idx) => semRankById.set(p.id, idx + 1));

    for (const p of allCandidates) {
      const lr = lexRankById.get(p.id) ?? 0;
      const sr = semRankById.get(p.id) ?? 0;
      const lexPart = lr > 0 ? 1 / (40 + lr) : 0;
      const semPart = sr > 0 ? 0.88 / (40 + sr) : 0;
      p.rrf_score = (lexPart + semPart) * 2400;
    }
  }

  // 4. Score, hard-gate, deduplicate, and rank!
  const ranked = scoreAndGateProducts(allCandidates, {
    rawQuery,
    searchTerms,
    brand,
    excludedBrands,
    excludedFeatures: opts.excludedFeatures ?? null,
    productType,
    useCase,
    entityTokens,
    isComparison,
    gender: opts.gender ?? null,
    preferredSize: opts.preferredSize ?? null,
    hasExplicitSize: Boolean(opts.size || (opts.sizes && opts.sizes.length > 0)),
    sortBy: opts.sortBy ?? null,
  });

  return ranked.slice(0, limit).map(stripInternalFields);
}

// ============================================================================
// Multi-Query Parallel Fan-Out Search (Shop-Style Sub-Queries)
// ============================================================================

export interface SubQuerySpec {
  label: string;
  terms: string[];
  role: "primary" | "variant" | "complementary";
  brand?: string | null;
  productType?: ProductType | null;
  entityTokens?: string[];
  browseOnly?: boolean;
  allowSemantic?: boolean;
  limit?: number;
}

export interface MultiQuerySearchResult {
  products: MatchedProductOut[];
  primaryIds: Set<string>;
  roleById: Record<string, "primary" | "variant" | "complementary">;
  executedLabels: string[];
  hasMore: boolean;
  generationFallbackUsed: boolean;
  hadRpcError: boolean;
}

/**
 * Ranks generation-fallback products (e.g. user asked for "Garmin Forerunner 245" or "Brooks Ghost 14"
 * which is out of stock) by numeric generation proximity, preferring the closest newer successor first
 * (e.g. Forerunner 255/265 before 165 before 55; Ghost 16/17 before Ghost Max).
 */
export function sortByGenerationProximity(
  products: MatchedProductOut[],
  requestedDigits: string[],
): MatchedProductOut[] {
  const targetNums = requestedDigits
    .map((d) => Number(String(d).replace(/^v/i, "")))
    .filter((n) => Number.isFinite(n) && n > 0);
  if (targetNums.length === 0 || products.length <= 1) return products;
  const target = targetNums[targetNums.length - 1];

  const distOf = (p: MatchedProductOut): number => {
    const cleanedName = p.canonical_name.replace(/\b\d{2}\s*mm\b/gi, " ");
    const vMatches = Array.from(cleanedName.matchAll(/\bv(\d{1,2})\b/gi)).map((m) => Number(m[1]));
    const bareMatches = (cleanedName.match(/\b\d+\b/g) ?? []).map(Number);
    const pool = vMatches.length > 0 && target <= 25 ? vMatches : bareMatches;
    const nums = pool.filter((n) => Number.isFinite(n) && n > 0 && !(n >= 2020 && n <= 2030));
    if (nums.length === 0) return 9_999;
    let best = 9_999;
    for (const n of nums) {
      // Closer newer generations win cleanly over older/entry-level models
      const d = n >= target ? (n - target) : (target - n) * 2.5;
      if (d < best) best = d;
    }
    return best;
  };

  return [...products].sort((a, b) => distOf(a) - distOf(b));
}

export function modelFamilyKey(p: MatchedProductOut): string {
  let clean = p.canonical_name
    .toLowerCase()
    .replace(/\s*\((uomo|donna|unisex)\)$/i, "");
  // Strip brand name prefix so 2-word brands ("New Balance", "La Sportiva", "Under Armour", "The North Face")
  // diversify by ACTUAL model family instead of collapsing all models to the brand name!
  if (p.brand && p.brand.trim().length > 0) {
    const bLow = p.brand.trim().toLowerCase();
    clean = clean.replace(new RegExp(`^${escapeRegExp(bLow)}\\b`, "i"), " ");
  }
  clean = clean
    .replace(/\b(scarpe?|sneakers?|su\s+strada|impermeabil[ei]|gore\s*tex|gtx|trail|running|corsa|uomo|donna|se|pro|plus|premium|adv|ess|nn|wp|tr|max|amp|wide|large|narrow|lite|gel|fresh|foam|wave|air|zoom|gts)\b/g, " ")
    .replace(/\bv?\d+\b/g, " ")
    .replace(/[^a-zàèéìòù\s]+/g, " ")
    .replace(/\s+/g, " ")
    .trim();
  const toks = clean.split(" ").filter((t) => t.length >= 2);
  const bPrefix = (p.brand ?? "").trim().toLowerCase();
  const fam = toks.slice(0, 2).join(" ");
  if (fam) return bPrefix ? `${bPrefix} ${fam}` : fam;
  return p.canonical_name.toLowerCase();
}

export async function searchCatalogMultiQuery(
  supabase: SupabaseClient,
  opts: {
    rawQuery: string;
    subQueries: SubQuerySpec[];
    brand?: string | null;
    excludedBrands?: string[] | null;
    category?: string | null;
    productType?: ProductType | null;
    useCase?: UseCase | null;
    ftsQuery?: string | null;
    maxPrice?: number | null;
    minPrice?: number | null;
    size?: string | null;
    sizes?: string[] | null;
    preferredSize?: string | null;
    gender?: string | null;
    store?: string | null;
    excludedStores?: string[] | null;
    excludedFeatures?: string[] | null;
    freeShipping?: boolean;
    onSale?: boolean;
    minDiscount?: number | null;
    colorTokens?: string[] | null;
    requireColor?: boolean;
    sortBy?: SortByMode | null;
    excludeIds?: string[] | null;
    isComparison?: boolean;
    diversifyModels?: boolean;
    relaxDiversity?: boolean;
    totalLimit?: number;
    coupons?: StoreCouponRecord[] | null;
  },
): Promise<MultiQuerySearchResult> {
  const specs = opts.subQueries.slice(0, 6);
  const totalLimit = Math.min(Math.max(opts.totalLimit ?? 42, 1), 65);
  const excludeIds = opts.excludeIds && opts.excludeIds.length > 0 ? opts.excludeIds : null;
  const excludeIdSet = excludeIds ? new Set(excludeIds) : null;

  // Ensure at most ONE sub-query fires the pgvector embedding call per multi-query fan-out,
  // and ONLY on a sub-query matching the user's brand scope (never restricting a brandless query's vector search to 1 LLM-picked brand!)
  let semanticAssigned = false;
  let hadRpcError = false;
  const onRpcError = () => {
    hadRpcError = true;
  };
  const perQueryResults = await Promise.all(
    specs.map(async (sq) => {
      const sqBrand = sq.brand !== undefined ? sq.brand : (opts.brand ?? null);
      const sqPType = sq.productType !== undefined ? sq.productType : (opts.productType ?? null);
      const sqEntities = sq.entityTokens ?? [];
      const brandMatchesUserScope = (sqBrand ?? "").toLowerCase() === (opts.brand ?? "").toLowerCase();
      const shouldUseSemantic = Boolean(sq.allowSemantic) && brandMatchesUserScope && !semanticAssigned;
      if (shouldUseSemantic) semanticAssigned = true;

      let items = await searchCatalogOffers(supabase, {
        rawQuery: sq.role === "primary" ? opts.rawQuery : (sq.terms[0] ?? opts.rawQuery),
        keywords: sq.terms,
        brand: sqBrand,
        excludedBrands: opts.excludedBrands ?? null,
        category: opts.category ?? null,
        productType: sqPType,
        useCase: opts.useCase ?? null,
        ftsQuery: opts.ftsQuery ?? null,
        entityTokens: sqEntities,
        isComparison: opts.isComparison,
        maxPrice: opts.maxPrice ?? null,
        minPrice: opts.minPrice ?? null,
        size: opts.size ?? null,
        sizes: opts.sizes ?? null,
        preferredSize: opts.preferredSize ?? null,
        gender: opts.gender ?? null,
        store: opts.store ?? null,
        excludedStores: opts.excludedStores ?? null,
        excludedFeatures: opts.excludedFeatures ?? null,
        freeShipping: opts.freeShipping,
        onSale: opts.onSale,
        minDiscount: opts.minDiscount ?? null,
        colorTokens: opts.colorTokens ?? null,
        requireColor: opts.requireColor,
        sortBy: opts.sortBy ?? null,
        browseOnly: sq.browseOnly ?? false,
        excludeIds,
        semanticQuery: shouldUseSemantic ? (opts.rawQuery || sq.terms.slice(0, 2).join(" ")) : null,
        allowSemantic: shouldUseSemantic,
        allowZeroResultSemanticRescue: sq.role === "primary" && !opts.sortBy && !opts.isComparison && !sq.browseOnly,
        limit: sq.limit ?? (sq.role === "primary" ? 28 : 18),
        coupons: opts.coupons ?? null,
        onRpcError,
      });

      // Graceful generation fallback: if an exact version is sold out (e.g. "Asics Nimbus 26", "New Balance 1080 v13", "Asics GT 2000 11"),
      // strip ONLY the generation version token (preferring v-prefixed v13 over series number 1080!)
      let usedGenFallback = false;
      const canTryGenFallback = items.length === 0 && sqEntities.length >= 2 && (
        Boolean(sqBrand) || sqEntities.some((t) => !/^\d+$/.test(t) && !/^v\d+$/i.test(t) && t.length >= 5)
      );
      if (canTryGenFallback) {
        const vTokens = sqEntities.filter((t) => /^v\d{1,2}$/i.test(t));
        const pureDigits = sqEntities.filter((t) => /^\d+$/.test(t));
        const versionTokens = vTokens.length > 0
          ? vTokens
          : (pureDigits.length > 1 ? [pureDigits[pureDigits.length - 1]] : pureDigits);
        const versionSet = new Set(versionTokens.map((t) => t.toLowerCase()));
        const keptEntities = sqEntities.filter((t) => !versionSet.has(t.toLowerCase()) && t.length >= 2);
        const hasNonDigitKept = keptEntities.some((t) => !/^\d+$/.test(t));
        if (versionTokens.length > 0 && keptEntities.length > 0 && hasNonDigitKept) {
          const stripRe = new RegExp(`\\b(?:${versionTokens.map(escapeRegExp).join("|")})\\b`, "gi");
          const anchor = [sqBrand, ...keptEntities].filter(Boolean).join(" ").trim();
          const relaxedTerms = Array.from(new Set(
            sq.terms
              .map((t) => t.replace(stripRe, " ").replace(/\s+/g, " ").trim())
              .filter((t) => t.length >= 3)
              .concat([anchor]),
          ));
          items = await searchCatalogOffers(supabase, {
            rawQuery: anchor,
            keywords: relaxedTerms,
            brand: sqBrand,
            excludedBrands: opts.excludedBrands ?? null,
            category: opts.category ?? null,
            productType: sqPType,
            useCase: opts.useCase ?? null,
            entityTokens: keptEntities,
            isComparison: opts.isComparison,
            maxPrice: opts.maxPrice ?? null,
            minPrice: opts.minPrice ?? null,
            size: opts.size ?? null,
            sizes: opts.sizes ?? null,
            preferredSize: opts.preferredSize ?? null,
            gender: opts.gender ?? null,
            store: opts.store ?? null,
            excludedStores: opts.excludedStores ?? null,
            excludedFeatures: opts.excludedFeatures ?? null,
            freeShipping: opts.freeShipping,
            onSale: opts.onSale,
            minDiscount: opts.minDiscount ?? null,
            colorTokens: opts.colorTokens ?? null,
            requireColor: opts.requireColor,
            sortBy: opts.sortBy ?? null,
            excludeIds,
            semanticQuery: null,
            allowSemantic: false,
            limit: sq.limit ?? 14,
            coupons: opts.coupons ?? null,
            onRpcError,
          });
          if (items.length > 0) {
            usedGenFallback = true;
            if (!opts.sortBy) {
              items = sortByGenerationProximity(items, versionTokens);
            }
          }
        }
      }

      return { spec: sq, items, usedGenFallback };
    }),
  );

  // Merge in strict priority order: primary -> variant -> complementary
  // For broad/category queries (diversifyModels=true), round-robin across sub-queries & cap single model-family/brand flooding
  // so 6 Brooks Ghost variants never crowd out Asics, Hoka, Saucony, New Balance, Adidas!
  const roleOrder: Array<"primary" | "variant" | "complementary"> = ["primary", "variant", "complementary"];
  const merged: MatchedProductOut[] = [];
  const overflow: Array<{ prod: MatchedProductOut; role: "primary" | "variant" | "complementary" }> = [];
  const seenIds = new Set<string>(excludeIdSet ?? []);
  const byMergeKey = new Map<string, MatchedProductOut>();
  const familyCounts = new Map<string, number>();
  const brandCounts = new Map<string, number>();
  const primaryIds = new Set<string>();
  const roleById: Record<string, "primary" | "variant" | "complementary"> = {};
  const executedLabels: string[] = [];

  for (const r of perQueryResults) {
    if (r.spec.label && !executedLabels.includes(r.spec.label)) {
      executedLabels.push(r.spec.label);
    }
  }

  const maxPerFamily = opts.diversifyModels ? (opts.relaxDiversity ? 4 : 2) : 999;
  const maxPerBrand = (opts.diversifyModels && !opts.brand && !opts.sortBy) ? (opts.relaxDiversity ? 6 : 3) : 999;

  const isFootwearMulti = Boolean(opts.productType && FOOTWEAR_PRODUCT_TYPES.has(opts.productType));
  const hasExplicitSizeMulti = Boolean(opts.size || (opts.sizes && opts.sizes.length > 0));

  const mergeOffersInto = (target: MatchedProductOut, source: MatchedProductOut) => {
    const existingKeys = new Set(target.offers.map((o) => `${o.store_id}|${o.url}`));
    let added = false;
    for (const o of source.offers) {
      const k = `${o.store_id}|${o.url}`;
      if (!existingKeys.has(k)) {
        target.offers.push(o);
        existingKeys.add(k);
        added = true;
      }
    }
    if (!added) return;
    const mergedStats = computeOfferStats(target.offers, {
      hasExplicitSize: hasExplicitSizeMulti,
      isFootwear: isFootwearMulti,
    });
    target.offers.length = 0;
    target.offers.push(...mergedStats.offers);
    target.best_price = mergedStats.best_price;
    target.highest_price = mergedStats.highest_price;
    target.distinct_store_count = mergedStats.distinct_store_count;
    target.best_offer_size_count = mergedStats.best_offer_size_count;
    target.broad_stock_best_price = mergedStats.broad_stock_best_price;
    target.cross_store_savings = mergedStats.cross_store_savings;
    if (!isValidImageUrl(target.image_url) && isValidImageUrl(source.image_url)) {
      target.image_url = source.image_url;
    }
    if (source.gallery_images && source.gallery_images.length > 0) {
      const g = target.gallery_images ? [...target.gallery_images] : [];
      for (const img of source.gallery_images) {
        if (isValidImageUrl(img) && !g.includes(img)) g.push(img);
      }
      target.gallery_images = g.length > 0 ? g.slice(0, 6) : null;
    }
  };

  const tryPush = (prod: MatchedProductOut, role: "primary" | "variant" | "complementary") => {
    if (seenIds.has(prod.id)) return;
    seenIds.add(prod.id);

    const mergeBase = buildCanonicalMergeKey(prod.canonical_name, prod.brand);
    const gLow = (prod.gender ?? "Unisex").trim().toLowerCase();
    const isDualG = gLow.includes("uomo") && gLow.includes("donna");
    const normG = isDualG ? "dual" : gLow;
    const exactKey = `${mergeBase}|${normG}`;
    const unisexKey = `${mergeBase}|unisex`;

    // Merge duplicate clusters safely — NEVER let a Unisex card bridge Uomo and Donna into the same card!
    const existingExact = byMergeKey.get(exactKey);
    if (existingExact) {
      mergeOffersInto(existingExact, prod);
      return;
    }
    if (!isDualG && (normG === "uomo" || normG === "donna")) {
      const oppositeKey = `${mergeBase}|${normG === "uomo" ? "donna" : "uomo"}`;
      const unisexMatch = !byMergeKey.has(oppositeKey) ? byMergeKey.get(unisexKey) : undefined;
      if (unisexMatch) {
        mergeOffersInto(unisexMatch, prod);
        unisexMatch.gender = inferGenderFromOffers(unisexMatch.offers, prod.gender, opts.gender ?? null);
        byMergeKey.delete(unisexKey);
        byMergeKey.set(exactKey, unisexMatch);
        return;
      }
    }
    if (normG === "unisex") {
      // Only fold a Unisex duplicate into an existing single-gender card if no opposite-gender card exists
      const hasUomo = byMergeKey.has(`${mergeBase}|uomo`);
      const hasDonna = byMergeKey.has(`${mergeBase}|donna`);
      if (hasUomo !== hasDonna) {
        const target = byMergeKey.get(hasUomo ? `${mergeBase}|uomo` : `${mergeBase}|donna`);
        if (target) {
          mergeOffersInto(target, prod);
          return;
        }
      }
    }

    byMergeKey.set(exactKey, prod);

    const fam = modelFamilyKey(prod);
    const bKey = (prod.brand ?? "unknown").toLowerCase();
    const curFam = familyCounts.get(fam) ?? 0;
    const curBrand = brandCounts.get(bKey) ?? 0;
    if (curFam >= maxPerFamily || curBrand >= maxPerBrand) {
      overflow.push({ prod, role });
      return;
    }
    familyCounts.set(fam, curFam + 1);
    brandCounts.set(bKey, curBrand + 1);
    if (role === "primary") primaryIds.add(prod.id);
    roleById[prod.id] = role;
    merged.push(prod);
  };

  for (const role of roleOrder) {
    const roleGroups = perQueryResults.filter((r) => r.spec.role === role);
    if (opts.diversifyModels && roleGroups.length > 1) {
      const maxLen = Math.max(...roleGroups.map((g) => g.items.length), 0);
      for (let i = 0; i < maxLen && merged.length < totalLimit; i++) {
        for (const g of roleGroups) {
          if (i < g.items.length && merged.length < totalLimit) {
            tryPush(g.items[i], role);
          }
        }
      }
    } else {
      for (const { items } of roleGroups) {
        for (const prod of items) {
          if (merged.length >= totalLimit) break;
          tryPush(prod, role);
        }
        if (merged.length >= totalLimit) break;
      }
    }
    if (merged.length >= totalLimit) break;
  }

  let unusedOverflow = 0;
  for (const { prod, role } of overflow) {
    if (merged.length >= totalLimit) {
      unusedOverflow++;
      continue;
    }
    if (role === "primary") primaryIds.add(prod.id);
    roleById[prod.id] = role;
    merged.push(prod);
  }

  // Determine whether more catalog items are likely available for pagination ("Carica altri")
  const anySubQueryHitLimit = perQueryResults.some((r) => {
    const effLim = r.spec.limit ?? (r.spec.role === "primary" ? 28 : 18);
    return r.items.length >= (effLim - 2);
  });
  const hasMore = unusedOverflow > 0 || merged.length >= totalLimit || anySubQueryHitLimit;

  // Apply explicit global sorting across merged sub-queries when requested (e.g. "le più economiche", "sconti più alti"),
  // OR apply gentle brand-interleaving on brandless category searches so Top-6 showcases diverse top brands (never 6 of 1 brand in a row!)
  if (opts.sortBy === "price_asc") {
    merged.sort((a, b) => (a.best_price ?? 99999) - (b.best_price ?? 99999));
  } else if (opts.sortBy === "price_desc") {
    merged.sort((a, b) => (b.best_price ?? 0) - (a.best_price ?? 0));
  } else if (opts.sortBy === "discount_desc") {
    const maxDisc = (p: MatchedProductOut) => Math.max(
      0,
      ...p.offers.map((o) => o.discount_pct ?? (o.original_price && o.original_price > o.price ? ((o.original_price - o.price) / o.original_price) * 100 : 0)),
    );
    merged.sort((a, b) => maxDisc(b) - maxDisc(a) || (a.best_price ?? 99999) - (b.best_price ?? 99999));
  } else if (opts.diversifyModels && !opts.brand && merged.length >= 6) {
    // Round-robin interleave the top 14 candidates by brand (max 1 per brand in the first pass, then 2nd, etc.)
    // so brandless searches like "Orologi da corsa", "Scarpe running", "Racchette da padel" surface top icons from multiple brands!
    const topPool = merged.slice(0, 18);
    const tail = merged.slice(18);
    const byBrandQueues = new Map<string, MatchedProductOut[]>();
    const brandOrder: string[] = [];
    for (const p of topPool) {
      const bk = (p.brand ?? "_other").toLowerCase();
      if (!byBrandQueues.has(bk)) {
        byBrandQueues.set(bk, []);
        brandOrder.push(bk);
      }
      byBrandQueues.get(bk)!.push(p);
    }
    if (brandOrder.length >= 2) {
      const interleaved: MatchedProductOut[] = [];
      let placed = true;
      while (placed) {
        placed = false;
        for (const bk of brandOrder) {
          const q = byBrandQueues.get(bk)!;
          if (q.length > 0) {
            interleaved.push(q.shift()!);
            placed = true;
          }
        }
      }
      merged.length = 0;
      merged.push(...interleaved, ...tail);
    }
  }

  const generationFallbackUsed = perQueryResults.some((r) => r.spec.role === "primary" && r.usedGenFallback) &&
    !perQueryResults.some((r) => r.spec.role === "primary" && !r.usedGenFallback && r.items.length > 0);

  return {
    products: merged,
    primaryIds,
    roleById,
    executedLabels,
    hasMore,
    generationFallbackUsed,
    hadRpcError,
  };
}

// ============================================================================
// Chat History Loader & Persistence
// ============================================================================

export interface LoadedChatTurn {
  turn_index: number;
  query: string;
  is_follow_up: boolean;
  summary: string | null;
  intent: Record<string, unknown> | null;
  shown_products: Array<{ name: string; price: number | null; brand: string | null; gender: string | null }>;
}

export interface LoadedChatHistory {
  contextState: Record<string, unknown> | null;
  recentTurns: LoadedChatTurn[];
  lastShownProducts: Array<{ name: string; price: number | null; brand: string | null; gender: string | null }>;
}

export async function loadChatHistoryContext(
  supabase: SupabaseClient,
  sessionId: string | null | undefined,
): Promise<LoadedChatHistory> {
  if (!sessionId || !UUID_RE.test(sessionId.trim())) {
    return { contextState: null, recentTurns: [], lastShownProducts: [] };
  }
  const sid = sessionId.trim().toLowerCase();
  try {
    const [sessRes, msgsRes] = await Promise.all([
      supabase
        .from("chat_sessions")
        .select("context_state")
        .eq("id", sid)
        .maybeSingle(),
      supabase
        .from("chat_messages")
        .select("turn_index,query,is_follow_up,conversational_summary,intent_json,results_snapshot_json")
        .eq("session_id", sid)
        .order("turn_index", { ascending: false })
        .limit(5),
    ]);

    const contextState = (sessRes.data?.context_state && typeof sessRes.data.context_state === "object")
      ? (sessRes.data.context_state as Record<string, unknown>)
      : null;

    const rawMsgs = Array.isArray(msgsRes.data) ? [...msgsRes.data].reverse() : [];
    const recentTurns: LoadedChatTurn[] = [];
    let lastShownProducts: Array<{ name: string; price: number | null; brand: string | null; gender: string | null }> = [];

    for (const m of rawMsgs) {
      const snap = m.results_snapshot_json as { results?: Array<Record<string, unknown>> } | null;
      const prods = Array.isArray(snap?.results)
        ? snap!.results.slice(0, 10).map((r) => ({
            name: String(r.canonical_name ?? "").trim(),
            price: r.best_price != null ? Number(r.best_price) : null,
            brand: r.brand ? String(r.brand) : null,
            gender: r.gender ? String(r.gender) : null,
          })).filter((p) => p.name.length > 0)
        : [];
      if (prods.length > 0) {
        lastShownProducts = prods;
      }
      recentTurns.push({
        turn_index: Number(m.turn_index ?? 0),
        query: String(m.query ?? "").trim(),
        is_follow_up: Boolean(m.is_follow_up),
        summary: typeof m.conversational_summary === "string" ? m.conversational_summary.slice(0, 400) : null,
        intent: (m.intent_json && typeof m.intent_json === "object")
          ? (m.intent_json as Record<string, unknown>)
          : null,
        shown_products: prods.slice(0, 6),
      });
    }

    return { contextState, recentTurns, lastShownProducts };
  } catch {
    return { contextState: null, recentTurns: [], lastShownProducts: [] };
  }
}

const UUID_RE = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;

function compactOfferForSnapshot(offer: unknown): unknown {
  if (!offer || typeof offer !== "object") return offer;
  const { gallery_images: _dropGallery, ...rest } = offer as Record<string, unknown>;
  return rest;
}

function compactProductForSnapshot(product: any, maxOffers: number): any {
  if (!product || typeof product !== "object") return product;
  const offers = Array.isArray(product.offers)
    ? product.offers.slice(0, Math.max(1, maxOffers)).map(compactOfferForSnapshot)
    : [];
  return {
    id: product.id,
    canonical_name: product.canonical_name,
    brand: product.brand ?? null,
    image_url: product.image_url ?? null,
    gender: product.gender ?? null,
    best_price: product.best_price ?? null,
    highest_price: product.highest_price ?? null,
    cross_store_savings: product.cross_store_savings ?? null,
    distinct_store_count: product.distinct_store_count ?? null,
    best_offer_size_count: product.best_offer_size_count ?? null,
    broad_stock_best_price: product.broad_stock_best_price ?? null,
    offers,
  };
}

function compactSnapshotForStorage(payload: {
  results?: MatchedProductOut[];
  curated_sections?: unknown[];
  comparative_cards?: unknown[];
  featured_cards?: unknown[];
  searched_queries?: string[];
  spotlight?: unknown;
  web_sources?: WebSource[];
  used_web_search?: boolean;
}) {
  const results = (payload.results ?? []).slice(0, 14).map((p) => compactProductForSnapshot(p, 3));
  const curatedSections = (payload.curated_sections ?? []).slice(0, 4).map((sec: any) => {
    if (!sec || typeof sec !== "object") return sec;
    return {
      id: sec.id,
      title: sec.title,
      subtitle: sec.subtitle ?? null,
      products: Array.isArray(sec.products)
        ? sec.products.slice(0, 8).map((p: any) => compactProductForSnapshot(p, 2))
        : [],
    };
  });
  const comparativeCards = (payload.comparative_cards ?? []).slice(0, 3).map((card: any) => {
    if (!card || typeof card !== "object") return card;
    return {
      ...card,
      ...(card.product ? { product: compactProductForSnapshot(card.product, 2) } : {}),
    };
  });
  const featuredCards = (payload.featured_cards ?? []).slice(0, 2).map((card: any) => {
    if (!card || typeof card !== "object") return card;
    return {
      ...card,
      ...(card.product ? { product: compactProductForSnapshot(card.product, 2) } : {}),
    };
  });
  const rawSpotlight = payload.spotlight as any;
  const spotlight = rawSpotlight && typeof rawSpotlight === "object" && rawSpotlight.product
    ? { ...rawSpotlight, product: compactProductForSnapshot(rawSpotlight.product, 2) }
    : (payload.spotlight ?? null);

  return {
    results,
    curated_sections: curatedSections,
    comparative_cards: comparativeCards,
    featured_cards: featuredCards,
    searched_queries: (payload.searched_queries ?? []).slice(0, 6),
    spotlight,
    web_sources: (payload.web_sources ?? []).slice(0, 5),
    used_web_search: Boolean(payload.used_web_search),
  };
}

export async function saveChatTurn(
  supabase: SupabaseClient,
  opts: {
    sessionId?: string | null;
    deviceId?: string | null;
    userId?: string | null;
    chatType: string;
    query: string;
    isFollowUp: boolean;
    payload: {
      conversational_header?: string | null;
      conversational_summary?: string | null;
      is_conversational_advice?: boolean;
      intent?: unknown;
      chips?: unknown[];
      results?: MatchedProductOut[];
      curated_sections?: unknown[];
      comparative_cards?: unknown[];
      featured_cards?: unknown[];
      searched_queries?: string[];
      spotlight?: unknown;
      follow_up_suggestions?: string[];
      web_sources?: WebSource[];
      used_web_search?: boolean;
      is_off_topic?: boolean;
      is_unsafe?: boolean;
    };
    contextState?: Record<string, unknown>;
    userImageUrl?: string | null;
  },
): Promise<{ session_id: string; turn_id: string } | null> {
  try {
    const sid = opts.sessionId && UUID_RE.test(opts.sessionId.trim())
      ? opts.sessionId.trim().toLowerCase()
      : crypto.randomUUID().toLowerCase();
    const did = (opts.deviceId ?? "").trim() || "default_device";
    const uid = opts.userId && UUID_RE.test(opts.userId.trim()) ? opts.userId.trim().toLowerCase() : null;
    const nowIso = new Date().toISOString();

    const { data: existing } = await supabase
      .from("chat_sessions")
      .select("id,title,turn_count,preview_image_url,user_id")
      .eq("id", sid)
      .maybeSingle();

    const turnIdx = existing?.turn_count ?? 0;
    const results = opts.payload.results ?? [];
    const previewUrl = results[0]?.image_url ?? opts.userImageUrl ?? existing?.preview_image_url ?? null;

    const resolvedTitle = existing?.title ?? opts.query.slice(0, 100);
    const buildSessionSubtitle = (): string | null => {
      const trimmedQ = opts.query.trim();
      if (opts.isFollowUp && trimmedQ && trimmedQ.toLowerCase() !== resolvedTitle.toLowerCase()) {
        return trimmedQ.slice(0, 100);
      }
      if (results.length > 0) {
        const prices = results
          .map((r: any) => Number(r?.best_price))
          .filter((p: number) => Number.isFinite(p) && p > 0);
        const countLabel = results.length === 1 ? "1 prodotto" : `${results.length} prodotti`;
        if (prices.length > 0) {
          const minPrice = Math.min(...prices).toFixed(2).replace(".", ",");
          return `${countLabel} · da ${minPrice} €`;
        }
        return countLabel;
      }
      const rawHeader = (opts.payload.conversational_header ?? "").trim();
      const genericHeaders = new Set(["ho cercato prodotti", "ho cercato", "ricerca prodotti", "ricerca"]);
      if (rawHeader && !genericHeaders.has(rawHeader.toLowerCase()) && rawHeader.toLowerCase() !== resolvedTitle.toLowerCase()) {
        return rawHeader;
      }
      return null;
    };

    await supabase.from("chat_sessions").upsert({
      id: sid,
      device_id: did,
      user_id: uid ?? existing?.user_id ?? null,
      chat_type: opts.chatType,
      title: resolvedTitle,
      subtitle: buildSessionSubtitle(),
      preview_image_url: previewUrl,
      turn_count: turnIdx + 1,
      context_state: opts.contextState ?? {},
      updated_at: nowIso,
    }, { onConflict: "id" });

    const turnId = crypto.randomUUID().toLowerCase();
    await supabase.from("chat_messages").insert({
      id: turnId,
      session_id: sid,
      turn_index: turnIdx,
      query: opts.query,
      is_follow_up: opts.isFollowUp,
      is_conversational_advice: opts.payload.is_conversational_advice ?? false,
      conversational_header: opts.payload.conversational_header ?? null,
      conversational_summary: opts.payload.conversational_summary ?? null,
      intent_json: opts.payload.intent ?? null,
      chips_json: opts.payload.chips ?? [],
      results_snapshot_json: compactSnapshotForStorage(opts.payload),
      follow_up_suggestions_json: opts.payload.follow_up_suggestions ?? [],
      is_off_topic: opts.payload.is_off_topic ?? false,
      is_unsafe: opts.payload.is_unsafe ?? false,
      user_image_url: opts.userImageUrl ?? null,
      created_at: nowIso,
    });

    return { session_id: sid, turn_id: turnId };
  } catch {
    return null;
  }
}

export interface FastPathInput {
  normalizedQuery: string;
  mode: string | null;
  isFollowUp: boolean;
  categorySwitched: boolean;
  pureQuestion: boolean;
  broadeningFollowUp: boolean;
  currentBrand: string | null;
  allQueryBrandsCount: number;
  currentEntities: string[];
  currentExplicitPType: ProductType | null;
  detProductType: ProductType | null;
  hasExplicitFilterMutation: boolean;
  hasPriorSubject: boolean;
  needsModelResolution?: boolean;
}

export interface FastPathDecision {
  skipStage1: boolean;
  skipStage2: boolean;
  reason: string | null;
}

export interface ResolvedModelCandidate {
  brand: string | null;
  model_name: string;
  search_terms: string[];
  core_tokens: string[];
  product_type?: ProductType | null;
}

export interface ModelResolutionResult {
  models: ResolvedModelCandidate[];
  confidence: "high" | "medium" | "low";
  reasoning_it: string;
  usedWebSearch: boolean;
  fromCache: boolean;
}

export const DESCRIPTIVE_MODEL_CLUE_RE =
  /\b(?:bucat[aoie]|traforat[aoie]|forat[aoie]|con\s+i\s+buchi|a\s+buchi|a\s+rete|retina|crochet|open[\s-]*knit|traforatura|intagliat[aoie]|con\s+le\s+bolle|bolle\s+davanti|con\s+i\s+pod|capsule\s+d['’]?aria|con\s+le\s+bacchette|bacchette\s+in\s+carbonio|suola\s+(?:altissima|enorme|bucata|forata|con\s+i\s+buchi|a\s+dondolo|curva)|col\s+filo|con\s+la\s+rotella|\bboa\b|stringhe\s+automatiche|con\s+(?:la\s+)?torcia|torcia\s+led|flashlight|pannello\s+solare|con\s+ecg|cassa\s+in\s+titanio|a\s+mascherina|mascherina\s+grande|lente\s+unica|quell[aoei]\s+(?:con|che|del|della|visto|vista|nuov[ao]|bucat[ao]|stran[ao]|famos[ao])|il\s+modello\s+(?:con|che|nuovo|virale)|la\s+maglia\s+(?:con|che|bucat)|la\s+scarpa\s+(?:con|che)|virale|diventat[ao]\s+virale|su\s+tiktok|su\s+instagram|da\s+record|del\s+record|appena\s+uscit[aoie]|nuovissim[aoie]|simile\s+(?:a|al|all[ae]|agli|ai)|alternativ[ae]\s+(?:a|al|all[ae]|agli|ai))\b/i;

const NON_DISTINCTIVE_SUBBRAND_OR_LINE_TOKENS = new Set([
  "acg", "dri", "fit", "pro", "lite", "air", "max", "zoom", "trail", "run",
  "tech", "aero", "terrex", "adizero", "nitro", "gel", "fresh", "fuel", "wave", "cloud",
]);

const MODEL_RESOLUTION_GENERIC_WORD_RE =
  /^(?:maglia|maglie|maglietta|magliette|long|sleeve|sleeves|longsleeve|manica|maniche|lunga|lunghe|corta|corte|scarpa|scarpe|shoe|shoes|sneaker|sneakers|orologio|orologi|smartwatch|watch|occhiale|occhiali|giacca|giacche|jacket|pantaloni|pantalone|pantaloncini|shorts|top|shirt|tee|dri|fit|uomo|donna|unisex|junior|running|corsa|trail|tecnica|tecnico|tecnici|tecniche|da|di|con|per|in|a|su)$/i;

/**
 * General detector (no hardcoded product lookup) that returns true when a user query describes
 * a specific model visually, structurally, or by hardware features rather than naming an exact SKU.
 */
export function needsDescriptiveModelResolution(opts: {
  normalizedQuery: string;
  currentBrand: string | null;
  detProductType: ProductType | null;
  currentEntities: string[];
  isFollowUp: boolean;
  hasExplicitFilterMutation: boolean;
  pureQuestion: boolean;
  broadeningFollowUp: boolean;
}): boolean {
  const q = (opts.normalizedQuery ?? "").trim();
  if (opts.pureQuestion || opts.broadeningFollowUp || q.length < 5) return false;

  const hasDescriptiveCue = DESCRIPTIVE_MODEL_CLUE_RE.test(q);
  if (opts.isFollowUp && opts.hasExplicitFilterMutation && !hasDescriptiveCue) {
    return false;
  }

  const meaningfulEntities = opts.currentEntities.filter(
    (e) => !AMBIGUOUS_MULTI_SPORT_SUBBRANDS.has(e.toLowerCase()) && !NON_DISTINCTIVE_SUBBRAND_OR_LINE_TOKENS.has(e.toLowerCase()),
  );
  const qNoPrices = q.replace(/(?:sotto|sopra|entro|fino\s+a|budget|max|min|sui|circa)\s*(?:i|ai|di)?\s*(?:€\s*)?\d+(?:[.,]\d+)?\s*(?:€|euro|eur)?/gi, " ")
    .replace(/€\s*\d+(?:[.,]\d+)?|\b\d+(?:[.,]\d+)?\s*(?:€|euro|eur)\b/gi, " ");
  const hasModelNumber = /\b\d{1,3}(?:\.\d)?\b/.test(qNoPrices);
  const hasRecognizedModelLine = meaningfulEntities.some((e) => MODEL_LINE_BEFORE_NUMBER_RE.test(e));

  if (hasDescriptiveCue) {
    const hasExactModelWithCue = hasModelNumber && hasRecognizedModelLine;
    return !hasExactModelWithCue;
  }

  const hasExactModelAlready = opts.currentEntities.length >= 2 ||
    (meaningfulEntities.length === 1 && hasModelNumber);

  // Conservative phrase check: colloquial "con <feature noun>" / "a <form noun>" on a brand or category
  // when no exact model was already parsed (excluding normal filter phrases like "con spedizione gratuita", "con piastra").
  if (!hasExactModelAlready && (opts.currentBrand != null || opts.detProductType != null)) {
    const cleaned = q.toLowerCase()
      .replace(FAST_PATH_FILTER_NOISE_RE, " ")
      .replace(/\s+/g, " ")
      .trim();
    const hasCustomDescriptivePrep =
      /\b(?:con\s+(?:l['’]?|il|la|lo|i|gli|le)\s+[a-zàèéìòù]{4,}|a\s+(?:mascherina|nido\s+d['’]?ape|costine|fisarmonica|punta\s+curva))\b/i.test(q) &&
      !/\b(?:con\s+(?:(?:l['’]?|il|la|lo|i|gli|le)\s+)?(?:spedizione|consegna|sconto|piastra|drop|supporto|ammortizz|gor?e[\s-]*tex|tasch[ea]|liner|pianta\s+larga|zip|cappuccio|lacci|borracc|flask|mappe|musica|lenti|montatura)|senza\s+(?:gore[\s-]*tex|piastra|carbonio|cappuccio|lacci|limiti?))\b/i.test(q) &&
      cleaned.split(/\s+/).filter((w) => w.length >= 4 && !GENERIC_ENTITY_STOPWORDS.has(w)).length >= 1;
    if (hasCustomDescriptivePrep) return true;
  }

  return false;
}

/**
 * Builds a filter-agnostic 7-day cache key for model resolution so price/size/gender/store
 * refinements reuse the same resolved model entry in `smart_search_cache`.
 */
export function buildModelResolutionCacheKey(
  normalizedQ: string,
  brand: string | null,
  productType: ProductType | null,
): string {
  let cleaned = normalizeQueryTypos(normalizedQ)
    .toLowerCase()
    .replace(/€|\$|<=|>=|<|>/g, " ")
    .replace(/\b(?:sotto|sopra|oltre|fino\s+a|entro|meno\s+di|pi[uù]\s+di|tra)\s+\d+(?:[.,]\d+)?\s*(?:euro|eur)?\b/gi, " ")
    .replace(/\b(?:taglia|numero|misura|size)\s*[a-z0-9.,/]+\b/gi, " ")
    .replace(/\b(?:uomo|uomini|donna|donne|unisex|junior|uomo\/donna|pi[uù]\s+economic[hei]|in\s+sconto|spedizione\s+gratuita)\b/gi, " ");
  for (const st of KNOWN_STORES) {
    cleaned = cleaned.replace(new RegExp(`\\b(?:su|da|in)?\\s*${st.regex.source}\\b`, "gi"), " ");
  }
  cleaned = cleaned.replace(/\s+/g, " ").trim();
  const bKey = brand ? brand.trim().toLowerCase() : "*";
  const pKey = productType ?? "*";
  return `model_res_v4:${bKey}|${pKey}|${cleaned}`;
}

const GENERIC_NON_MODEL_TOKENS = new Set([
  "sportswear", "essential", "essentials", "club", "dri", "fit", "dri-fit", "aero-fit", "therma-fit", "adv", "standard",
  "classic", "regular", "slim", "cropped", "button", "button-up", "long-sleeve", "short-sleeve", "trail", "running", "top",
  "shirt", "tee", "mens", "womens", "men", "women", "unisex", "acg", "terrex", "tech", "fleece", "knit", "waffle", "mesh", "open", "hole", "holes",
  "adizero", "nike", "adidas", "garmin", "oakley", "asics", "hoka", "brooks", "salomon",
]);

const MODEL_STYLE_CODE_RE = /^(?!(?:gt|fr|rc|m|u)\d{3,})[a-z]{1,2}\d{3,}(?:-\d+)?$/i;

function isGenericNonModelToken(tok: string): boolean {
  const low = tok.toLowerCase().trim();
  if (!low) return true;
  if (GENERIC_NON_MODEL_TOKENS.has(low) || MODEL_RESOLUTION_GENERIC_WORD_RE.test(low)) return true;
  const parts = low.split(/[\s/+-]+/).filter(Boolean);
  if (parts.length > 1) {
    return parts.every((p) => GENERIC_NON_MODEL_TOKENS.has(p) || MODEL_RESOLUTION_GENERIC_WORD_RE.test(p));
  }
  return false;
}

function cleanResolvedModelName(rawName: string): string {
  const normalized = rawName.replace(/\s+/g, " ").trim();
  const stripped = normalized
    .replace(/\s+(?:(?:men['’]?s|women['’]?s|unisex|uomo|donna)\s+)?(?:(?:dri[\s-]*fit(?:\s+adv)?|aero[\s-]*fit)\s+)?(?:(?:slim|cropped|button[\s-]*up)\s+)?(?:long[\s-]*sleeve|short[\s-]*sleeve|maglia|top|t[\s-]*shirt|shirt|shoes)\b.*$/i, "")
    .trim();
  if (stripped.length >= 8 && stripped.split(/\s+/).length >= 2) {
    return stripped;
  }
  return normalized;
}

export function parseResolvedModelsPayload(
  raw: Record<string, unknown> | null,
  fallbackBrand: string | null,
  fallbackPType: ProductType | null,
): Omit<ModelResolutionResult, "usedWebSearch" | "fromCache"> {
  if (!raw || typeof raw !== "object") {
    return { models: [], confidence: "low", reasoning_it: "" };
  }

  const confRaw = String(raw.confidence ?? "").trim().toLowerCase();
  let confidence: "high" | "medium" | "low" =
    confRaw === "high" ? "high" : confRaw === "medium" ? "medium" : "low";
  const reasoning_it = typeof raw.reasoning_it === "string"
    ? raw.reasoning_it.trim().slice(0, 240)
    : "";

  const rawModels = Array.isArray(raw.models) ? raw.models : [];
  const models: ResolvedModelCandidate[] = [];
  const seenNames = new Set<string>();

  for (const item of rawModels) {
    if (!item || typeof item !== "object") continue;
    const obj = item as Record<string, unknown>;
    const rawModelName = String(obj.model_name ?? "").replace(/\s+/g, " ").trim();
    const cleanedName = cleanResolvedModelName(rawModelName);
    if (cleanedName.length < 3) continue;

    const rawBrandStr = typeof obj.brand === "string" ? obj.brand.trim() : "";
    const resolvedBrand = extractBrand(rawBrandStr || cleanedName, null) ?? fallbackBrand;

    // Normalize brand prefix on model_name so "ACG Radical AirFlow NXT" becomes "Nike ACG Radical AirFlow NXT"
    const modelName = (resolvedBrand && !cleanedName.toLowerCase().startsWith(resolvedBrand.toLowerCase()))
      ? `${resolvedBrand} ${cleanedName}`
      : cleanedName;

    const nameKey = modelName.toLowerCase();
    if (seenNames.has(nameKey)) continue;
    seenNames.add(nameKey);

    const rawCoreTokens = Array.isArray(obj.core_tokens)
      ? obj.core_tokens.map((t) => String(t ?? "").trim()).filter(Boolean)
      : [];
    const splitRawCore: string[] = [];
    for (const tok of rawCoreTokens) {
      for (const part of tok.split(/[\s/+]+/)) {
        const p = part.trim();
        if (p && !MODEL_RESOLUTION_GENERIC_WORD_RE.test(p)) splitRawCore.push(p);
      }
    }
    let coreTokens = sanitizeEntityTokens(splitRawCore, resolvedBrand).filter(
      (t) => !MODEL_RESOLUTION_GENERIC_WORD_RE.test(t) && !MODEL_STYLE_CODE_RE.test(t),
    );
    if (coreTokens.length === 0) {
      coreTokens = extractSpecificEntityTokens(modelName, resolvedBrand).filter(
        (t) => !MODEL_RESOLUTION_GENERIC_WORD_RE.test(t) && !MODEL_STYLE_CODE_RE.test(t),
      );
    }
    if (coreTokens.length === 0) {
      const brandLower = (resolvedBrand ?? "").toLowerCase();
      coreTokens = modelName
        .toLowerCase()
        .normalize("NFD")
        .replace(/[\u0300-\u036f]/g, "")
        .split(/[^a-z0-9]+/)
        .filter((t) => t.length >= 2 && t !== brandLower && !MODEL_RESOLUTION_GENERIC_WORD_RE.test(t) && !MODEL_STYLE_CODE_RE.test(t));
    }
    coreTokens = Array.from(new Set(coreTokens)).slice(0, 5);
    const distinctiveTokens = coreTokens.filter((t) => !isGenericNonModelToken(t));
    if (coreTokens.length === 0 || distinctiveTokens.length === 0) continue;

    // Strip pure generic tokens when distinctive tokens exist so core_tokens stay crisp
    coreTokens = distinctiveTokens.filter((t) => !["nxt", "og", "se"].includes(t)).length >= 1
      ? distinctiveTokens
      : coreTokens;

    const baseDistinctive = distinctiveTokens.filter((t) => !["nxt", "og", "se", "v2", "pro"].includes(t));
    const shortSiblingTerm = (baseDistinctive.length >= 1 ? baseDistinctive : distinctiveTokens)
      .slice(0, 2);
    const shortSiblingStr = [resolvedBrand, ...shortSiblingTerm].filter(Boolean).join(" ");
    const rawTerms = Array.isArray(obj.search_terms)
      ? obj.search_terms.map((t) => String(t ?? "").replace(/\s+/g, " ").trim()).filter((t) => t.length >= 3)
      : [];
    const searchTerms: string[] = [];
    for (const candidateTerm of [modelName, shortSiblingStr, ...rawTerms]) {
      if (!candidateTerm) continue;
      if (!searchTerms.some((t) => t.toLowerCase() === candidateTerm.toLowerCase())) {
        searchTerms.push(candidateTerm);
      }
      if (searchTerms.length >= 4) break;
    }

    models.push({
      brand: resolvedBrand,
      model_name: modelName,
      search_terms: searchTerms,
      core_tokens: coreTokens,
      product_type: fallbackPType,
    });
    if (models.length >= 3) break;
  }

  if (models.length === 0) {
    confidence = "low";
  }

  return { models, confidence, reasoning_it };
}

/**
 * Merges candidate sets from parallel web-grounded resolvers (e.g. perplexity/sonar + gpt-4.1-mini),
 * prioritizing consensus hits (found by >= 2 web resolvers) and verified web-search responses.
 */
export function mergeResolvedModelResults(
  results: Array<Omit<ModelResolutionResult, "fromCache"> | null>,
): Omit<ModelResolutionResult, "fromCache"> {
  const valid = results.filter(
    (r): r is Omit<ModelResolutionResult, "fromCache"> =>
      Boolean(r && r.confidence !== "low" && r.models.length > 0),
  );
  if (valid.length === 0) {
    return { models: [], confidence: "low", reasoning_it: "", usedWebSearch: false };
  }

  const webOnly = valid.filter((r) => r.usedWebSearch);
  const pool = webOnly.length > 0 ? webOnly : valid;

  const getSigTokens = (m: ResolvedModelCandidate): string[] =>
    m.core_tokens.filter((t) => !isGenericNonModelToken(t));

  const sameFamily = (a: ResolvedModelCandidate, b: ResolvedModelCandidate): boolean => {
    const ba = (a.brand ?? "").toLowerCase();
    const bb = (b.brand ?? "").toLowerCase();
    if (ba && bb && ba !== bb) return false;
    const sa = new Set(getSigTokens(a));
    const sb = getSigTokens(b);
    let sharedCount = 0;
    let hasLongShared = false;
    for (const tok of sb) {
      if (sa.has(tok)) {
        sharedCount++;
        if (tok.length >= 6) hasLongShared = true;
      }
    }
    return sharedCount >= 2 || hasLongShared || a.model_name.toLowerCase() === b.model_name.toLowerCase();
  };

  interface MergedBucket {
    candidate: ResolvedModelCandidate;
    votes: number;
    webVotes: number;
    highVotes: number;
    order: number;
  }
  const buckets: MergedBucket[] = [];
  let seq = 0;

  for (const res of pool) {
    for (const cand of res.models) {
      const existing = buckets.find((b) => sameFamily(b.candidate, cand));
      if (existing) {
        existing.votes++;
        if (res.usedWebSearch) existing.webVotes++;
        if (res.confidence === "high") existing.highVotes++;
        // Merge search_terms & core_tokens cleanly
        for (const st of cand.search_terms) {
          if (existing.candidate.search_terms.length >= 4) break;
          if (!existing.candidate.search_terms.some((x) => x.toLowerCase() === st.toLowerCase())) {
            existing.candidate.search_terms.push(st);
          }
        }
        // Prefer more concise clean model_name if same vote family and brand-prefixed
        if (cand.model_name.length > existing.candidate.model_name.length && cand.core_tokens.length > existing.candidate.core_tokens.length && cand.model_name.length <= 36) {
          existing.candidate.model_name = cand.model_name;
        }
      } else {
        buckets.push({
          candidate: {
            ...cand,
            search_terms: [...cand.search_terms],
            core_tokens: [...cand.core_tokens],
          },
          votes: 1,
          webVotes: res.usedWebSearch ? 1 : 0,
          highVotes: res.confidence === "high" ? 1 : 0,
          order: seq++,
        });
      }
    }
  }

  buckets.sort((a, b) => {
    if (b.votes !== a.votes) return b.votes - a.votes;
    if (b.webVotes !== a.webVotes) return b.webVotes - a.webVotes;
    if (b.highVotes !== a.highVotes) return b.highVotes - a.highVotes;
    return a.order - b.order;
  });

  const hasConsensus = buckets.some((b) => b.votes >= 2);
  const mergedModels = hasConsensus
    ? buckets.filter((b) => b.votes >= 2).slice(0, 3).map((b) => b.candidate)
    : buckets.slice(0, 3).map((b) => b.candidate);

  const anyHigh = pool.some((r) => r.confidence === "high");
  const reasoning = pool.find((r) => r.reasoning_it.length >= 10)?.reasoning_it ?? "";

  return {
    models: mergedModels,
    confidence: (hasConsensus || anyHigh) ? "high" : "medium",
    reasoning_it: reasoning,
    usedWebSearch: pool.some((r) => r.usedWebSearch),
  };
}

/**
 * Checks if a catalog product matches any resolved descriptive model candidate
 * and returns a ranking score (higher = closer match).
 */
export function matchesResolvedModel(
  product: MatchedProductOut,
  models: ResolvedModelCandidate[],
): { matched: boolean; score: number; modelName: string | null } {
  if (!models || models.length === 0) {
    return { matched: false, score: 0, modelName: null };
  }

  const canonLow = foldSearchText(product.canonical_name ?? "");
  const idSlugLow = foldSearchText(extractCleanProductIdSlug(product.id));
  const offersLow = (product.offers ?? [])
    .map((o) => foldSearchText(`${o.title ?? ""} ${o.url ?? ""}`))
    .join(" ");
  const fullLow = `${canonLow} ${idSlugLow} ${offersLow}`;
  const fullHaystack = compileHaystack([
    product.canonical_name ?? "",
    idSlugLow,
    product.brand ?? "",
    ...(product.offers ?? []).slice(0, 6).map((o) => `${o.title ?? ""} ${o.url ?? ""}`),
  ]);
  const canonHaystack = compileHaystack([product.canonical_name ?? "", idSlugLow]);
  const prodBrandLow = (product.brand ?? "").trim().toLowerCase();

  let bestScore = 0;
  let bestName: string | null = null;

  for (let candIdx = 0; candIdx < models.length; candIdx++) {
    const cand = models[candIdx];
    const candBrandLow = (cand.brand ?? "").trim().toLowerCase();
    if (candBrandLow && prodBrandLow && !brandMatchesFamily(product.brand, product.canonical_name, cand.brand)) {
      continue;
    }

    const filteredDistinctive = cand.core_tokens.filter(
      (t) => !AMBIGUOUS_MULTI_SPORT_SUBBRANDS.has(t) && t !== "acg",
    );
    const distinctive = filteredDistinctive.length > 0 ? filteredDistinctive : cand.core_tokens;
    if (distinctive.length === 0) continue;

    const fullEnt = matchEntityTokensAgainstText(distinctive, fullHaystack);
    const canonEnt = matchEntityTokensAgainstText(distinctive, canonHaystack);
    const matchedCount = fullEnt.matchedCount;
    const canonMatchedCount = canonEnt.matchedCount;

    const modelNameNoBrand = candBrandLow
      ? foldSearchText(cand.model_name).replace(brandWordRegex(candBrandLow, "gi"), "").replace(/\s+/g, " ").trim()
      : foldSearchText(cand.model_name);
    const compactModel = modelNameNoBrand.replace(/[^a-z0-9]+/g, "");
    const compactFull = fullLow.replace(/[^a-z0-9]+/g, "");
    const compactCanon = canonLow.replace(/[^a-z0-9]+/g, "");

    let candScore = 0;
    if (
      (modelNameNoBrand.length >= 4 && fullLow.includes(modelNameNoBrand)) ||
      (compactModel.length >= 6 && compactFull.includes(compactModel))
    ) {
      const inCanon = canonLow.includes(modelNameNoBrand) || (compactModel.length >= 6 && compactCanon.includes(compactModel));
      candScore = 120 + (inCanon ? 15 : 0);
    } else if (matchedCount === distinctive.length) {
      candScore = 100 + distinctive.length * 10 + (canonMatchedCount === distinctive.length ? 10 : 0);
    } else if (distinctive.length >= 2) {
      let longMatched = 0;
      for (let i = 0; i < distinctive.length; i++) {
        if (distinctive[i].length >= 5 && fullEnt.perTokenStatus[i] !== "none") longMatched++;
      }
      if (longMatched >= 2) {
        candScore = 80 + matchedCount * 8 + canonMatchedCount * 2;
      }
    }

    if (candScore > 0) {
      candScore += candIdx === 0 ? 25 : candIdx === 1 ? 10 : 0;
    }

    if (candScore > bestScore) {
      bestScore = candScore;
      bestName = cand.model_name;
    }
  }

  return { matched: bestScore > 0, score: bestScore, modelName: bestName };
}

/**
 * Resolves descriptive/visual/colloquial user queries to concrete commercial product models
 * using 7-day DB cache + web-grounded LLM search (`callOpenRouterWebJSON`).
 */
export async function resolveDescriptiveModels(
  supabase: SupabaseClient,
  opts: {
    normalizedQuery: string;
    brand: string | null;
    productType: ProductType | null;
    subBrand?: string | null;
    gender?: string | null;
  },
): Promise<ModelResolutionResult | null> {
  const cacheKey = buildModelResolutionCacheKey(opts.normalizedQuery, opts.brand, opts.productType);

  // 1. Check 7-day model resolution cache in smart_search_cache
  try {
    const { data: cachedRow } = await supabase
      .from("smart_search_cache")
      .select("payload, expires_at")
      .eq("cache_key", cacheKey)
      .maybeSingle();

    if (cachedRow?.expires_at && new Date(cachedRow.expires_at).getTime() > Date.now() && cachedRow.payload) {
      const payload = cachedRow.payload as Record<string, unknown>;
      const parsed = parseResolvedModelsPayload(payload, opts.brand, opts.productType);
      if (parsed.confidence !== "low" && parsed.models.length > 0) {
        return {
          ...parsed,
          usedWebSearch: Boolean(payload.usedWebSearch),
          fromCache: true,
        };
      }
    }
  } catch {
    // Non-blocking cache lookup
  }

  // 2. Web-grounded LLM identification (search BOTH original Italian phrase for viral/Shopping hits AND English technical terms!)
  const systemPrompt =
    "Sei lo specialista di identificazione prodotti sportivi tecnici di FitMatch (running, trail, outdoor, ciclismo, palestra, smartwatch GPS, occhiali sportivi e abbigliamento performance 2024–2026).\n" +
    "L'utente descrive in italiano un modello specifico usando dettagli visivi, strutturali, hardware o colloquiali.\n" +
    "Esegui ricerche web incrociando SEMPRE DUE strategie:\n" +
    "  A) Cerca la frase italiana esatta (es. per intercettare modelli virali su Google Shopping Italia / TikTok / blog running italiani).\n" +
    "  B) Traduci gli indizi visivi nei termini tecnici inglesi ufficiali dei cataloghi 2024–2026 (es. maglie a rete larghe/forate/con buchi -> viral open-knit / open-hole / perforated crochet / airflow long sleeve; bolle/pod visibili davanti -> visible Air Zoom pods forefoot / Big Bubble Air Max; orologi con torcia -> built-in LED flashlight GPS watch; occhiali a mascherina grande -> oversized single-lens shield sunglasses; chiusura rotella -> BOA dial).\n\n" +
    "REGOLE TASSATIVE:\n" +
    "1. Identifica SOLO i 1–3 modelli signature/distintivi reali degli ultimi anni in cui quella caratteristica visiva o hardware è il segno di riconoscimento del prodotto. MAI restituire etichette generiche o tessuti generici come 'Nike Dri-FIT ADV Running Top', 'Nike Sportswear', 'Nike Essential', 'Nike Miler' o 'Nike Pro'.\n" +
    "2. Includi la eventuale linea gemella che condivide la stessa identica costruzione (es. sia la versione linea trail sia la versione running principale), ma MAI riempire la lista con modelli casuali diversi.\n" +
    "3. 'model_name' deve essere PULITO e BREVE: '<Brand> <Sub-line?> <Nome Modello>' (2–5 parole), SENZA testo promozionale e-commerce.\n" +
    "4. Per ogni modello fornisci:\n" +
    "   - 'brand': brand (es. 'Nike', 'Garmin', 'Oakley', 'Adidas').\n" +
    "   - 'model_name': nome commerciale breve.\n" +
    "   - 'search_terms': 2-3 query brevi ottimizzate per titoli e-commerce.\n" +
    "   - 'core_tokens': 2-3 parole chiave distintive in minuscolo del modello (nome serie/modello). VIETA codici SKU/stile (niente 'iq5848', 'if1004') e VIETA parole generiche ('dri-fit', 'aero-fit', 'adv', 'running', 'trail', 'top', 'shirt', 'long', 'sleeve', 'bucata').\n" +
    "5. Se la richiesta è davvero generica (es. 'scarpe comode per correre') restituisci 'confidence':'low' e 'models':[].\n" +
    "Rispondi SOLO con JSON valido:\n" +
    '{"confidence":"high|medium|low","reasoning_it":"Frase breve in italiano (max 140 caratteri) con i modelli identificati.","models":[{"brand":"...","model_name":"...","search_terms":["..."],"core_tokens":["..."]}]}';

  const contextHints = [
    opts.brand ? `Brand rilevato: ${opts.brand}` : null,
    opts.subBrand ? `Sotto-linea: ${opts.subBrand}` : null,
    opts.productType ? `Categoria: ${opts.productType}` : null,
    opts.gender ? `Genere: ${opts.gender}` : null,
  ].filter(Boolean).join(" | ");

  const userPrompt = contextHints
    ? `Richiesta utente: "${opts.normalizedQuery}"\nContesto rilevato: ${contextHints}`
    : `Richiesta utente: "${opts.normalizedQuery}"`;

  // Parallel dual-web LLM identification (Perplexity Sonar Pro + GPT-4.1-mini web search)
  const [sonarRes, gptRes] = await Promise.all([
    callOpenRouterWebJSON({
      systemPrompt,
      userPrompt,
      models: ["perplexity/sonar-pro"],
      temperature: 0.1,
      maxTokens: 650,
      title: "FitMatch Model Resolver (SonarPro)",
      timeoutMs: 10_500,
      maxWebResults: 6,
      enableWebSearch: true,
    }).catch(() => null),
    callOpenRouterWebJSON({
      systemPrompt,
      userPrompt,
      models: ["openai/gpt-4.1-mini"],
      temperature: 0.1,
      maxTokens: 650,
      title: "FitMatch Model Resolver (Web)",
      timeoutMs: 11_000,
      maxWebResults: 6,
      enableWebSearch: true,
    }).catch(() => null),
  ]);

  const parsedSonar = sonarRes?.json
    ? { ...parseResolvedModelsPayload(sonarRes.json, opts.brand, opts.productType), usedWebSearch: sonarRes.usedWebSearch }
    : null;
  const parsedGpt = gptRes?.json
    ? { ...parseResolvedModelsPayload(gptRes.json, opts.brand, opts.productType), usedWebSearch: gptRes.usedWebSearch }
    : null;

  let merged = mergeResolvedModelResults([parsedSonar, parsedGpt]);

  if (merged.confidence === "low" || merged.models.length === 0) {
    const geminiRes = await callOpenRouterWebJSON({
      systemPrompt,
      userPrompt,
      models: ["perplexity/sonar", "google/gemini-2.5-flash-lite"],
      temperature: 0.1,
      maxTokens: 650,
      title: "FitMatch Model Resolver (Fallback)",
      timeoutMs: 7_500,
      maxWebResults: 5,
      enableWebSearch: true,
    }).catch(() => null);
    if (geminiRes?.json) {
      const parsedGem = parseResolvedModelsPayload(geminiRes.json, opts.brand, opts.productType);
      if (parsedGem.confidence !== "low" && parsedGem.models.length > 0) {
        merged = { ...parsedGem, usedWebSearch: geminiRes.usedWebSearch };
      }
    }
  }

  if (merged.confidence === "low" || merged.models.length === 0) {
    return null;
  }

  if (merged.usedWebSearch) {
    try {
      const now = Date.now();
      const ttlMs = 7 * 24 * 60 * 60 * 1000;
      await supabase.from("smart_search_cache").upsert({
        cache_key: cacheKey,
        payload: {
          confidence: merged.confidence,
          reasoning_it: merged.reasoning_it,
          models: merged.models,
          usedWebSearch: merged.usedWebSearch,
        },
        context_state: {},
        created_at: new Date(now).toISOString(),
        expires_at: new Date(now + ttlMs).toISOString(),
        hit_count: 0,
      }, { onConflict: "cache_key" });
    } catch {
      // Non-blocking cache write
    }
  }

  return {
    ...merged,
    fromCache: false,
  };
}

const FAST_PATH_ADVISORY_OR_CONCEPT_RE =
  /\b(miglior[ie]|consigli[ao]|consigliami|iniziare|principiant[ei]?|ginocchi[ao]|schiena|fascite|pronat\w*|supinat\w*|piatt[ae]|larg[ae]|strett[ae]|alternativ[ae]|simil[ie]|tipo\b|invece\s+di|maraton[ae]|mezza\s+maratona|gara|ritm[oi]|veloc[ei]|lent[oi]|pesant[ei]|legger[ae]|ammortizzat[aeoi]|comod[aeoi]|reattiv[aeoi]|stabil[ei]|traspirant[ei]|caldo|freddo|pioggia|neve|fango|sterrato|asfalto|pista|palestra|crossfit|hyrox|squat|allenamento|potenza|controllo|camminar\w*|camminata|stare\s+in\s+piedi|tutto\s+il\s+giorno|calcetto|erba\s+sintetica|terra\s+battuta|confronta|confronto|versus|differenz[ae]|\bvs\b|quanto|come|qual[ei]|perch[eé]|peso|\d+\s*kg|mappe|offline|batteria|lunga|autonomia|caviglia|alta|tasch[ae]|telefono|smartphone|conduzione|ossea|termic\w*|antipioggia|antiappannamento|fotocromatic\w*|compression\w*)\b|\?/i;

const FAST_PATH_FILTER_NOISE_RE =
  /\b(indosso|indossa|indossare|porto|porta|portare|calzo|calzare|uso|usare|ho|preferisco|al\s+di\s+sotto|sotto|sopra|oltre|fino|entro|meno|massimo|minimo|prezzo|prezzi|budget|euro|eur|tra|ed?|da|di|dei|degli|delle|del|dello|della|ai|agli|alle|al|all|il|lo|la|i|gli|le|un|una|uno|con|senza|per|su|sul|sulla|sui|in|nel|nella|nei|nelle|solo|soltanto|esclusivamente|mostra|mostrami|mostrane|fammi|vedere|cerca|cercami|trova|voglio|vorrei|dammi|filtra|ordina|ordine|ordinamento|consigliato|consigliati|rilevanza|rimuovi|togli|azzera|elimina|includi|pagamento|senza\s+limiti?|tutt[eio]|qualsiasi|limite|limiti|filtro|filtri|taglia|taglie|numero|misura|mia|mio|uomo|uomini|maschile|donna|donne|femminile|unisex|genere|generi|spedizione|consegna|gratuita|gratis|free|shipping|sconto|sconti|scontat[aeoi]|offerta|offerte|promo|promozione|saldi|economich[ei]|economic[oi]|car[aeoi]|costos[aeoi]|costa|costano|spendere|accessibil[ei]|convenient[ei]|ridott[oaie]|contenut[oaie]|minore|minori|maggiore|maggiori|inferiore|inferiori|superiore|superiori|elevat[oaie]|fort[ei]|grand[ei]|crescente|decrescente|basso|bassi|alto|alti|pi[uù]|non|tranne|esclus[aeoi]|esclusion[ei]|escludi|evita|piastra|carbonio|carbon|cappuccio|modelli?|prodotti?|articoli?|varianti?|color[ei]|ner[oaie]|black|bianc[oa]|bianch[ei]|white|blu|azzurr[oaie]|navy|blue|ross[oaie]|red|verd[ei]|green|grigi[oaie]|grey|gray|rosa|pink|arancion[ei]|orange|giall[oaie]|yellow|marron[ei]|brown|beige|viola|purple|brand|brands|marca|marche|negozio|negozi|store|quell[oaie]|quest[oaie]|che)\b/gi;

const AMBIGUOUS_MULTI_SPORT_SUBBRANDS = new Set(["adizero", "terrex", "acg", "nitro", "pro", "lite", "speed"]);

/**
 * Decides whether a search request can safely bypass Stage-1 Planner LLM and/or Stage-2 Merchandiser LLM
 * without any quality loss:
 *  - Pure filter/sort/reset follow-ups (e.g. "Sotto 120€", "Indosso taglia 42,5", "Porto il 43", "Solo nere", "Più economiche")
 *  - High-confidence exact Brand+Model queries without advisory/use-case/ambiguous sub-brand intent (e.g. "Nike Pegasus 41")
 *  - Classic Mode grid searches where editorial merchandising is not shown (skips Stage-2 always; skips Stage-1 on non-advisory queries)
 */
export function evaluateDeterministicFastPath(input: FastPathInput): FastPathDecision {
  const q = input.normalizedQuery.trim();
  const isClassic = input.mode === "classic";
  const isComparison = input.allQueryBrandsCount >= 2 ||
    /\b(confronta|confronto|\bvs\b|versus|differenz[ae])\b/i.test(q);

  if (input.pureQuestion || isComparison) {
    return { skipStage1: false, skipStage2: false, reason: null };
  }

  const hasAdvisoryCue = FAST_PATH_ADVISORY_OR_CONCEPT_RE.test(q);
  const skipStage2 = isClassic;

  if (input.needsModelResolution) {
    return {
      skipStage1: false,
      skipStage2,
      reason: skipStage2 ? "model_resolution_classic" : "model_resolution",
    };
  }

  // Case 1: Pure filter / sort / reset follow-up over an established conversation subject
  if (
    input.isFollowUp &&
    input.hasPriorSubject &&
    !input.categorySwitched &&
    !input.broadeningFollowUp &&
    input.currentEntities.length === 0 &&
    !input.currentExplicitPType &&
    input.hasExplicitFilterMutation &&
    !hasAdvisoryCue
  ) {
    // Strip known filter/store/brand/size/price tokens and check that no unhandled semantic intent remains
    let residual = stripStoreMentions(q.toLowerCase());
    for (const kb of KNOWN_BRANDS) {
      const kbLow = kb.toLowerCase();
      if (kbLow === "on" || kbLow === "scarpa" || kbLow === "elite" || kbLow === "361") continue;
      residual = residual.replace(brandWordRegex(kbLow, "gi"), " ");
    }
    residual = residual
      .replace(/€|\$|%|<=|>=|<|>|\b\d+(?:[.,]\d+)?\b/g, " ")
      .replace(/\b(?:xxxs|xxs|xs|s|m|l|xl|xxl|xxxl|2xl|3xl)\b/gi, " ")
      .replace(FAST_PATH_FILTER_NOISE_RE, " ")
      .replace(/[^a-zàèéìòù0-9]+/gi, " ")
      .trim();

    if (residual.length === 0) {
      return { skipStage1: true, skipStage2, reason: "followup_filter" };
    }
  }

  // Case 2: High-confidence exact Brand + Model lookup (e.g. "Nike Pegasus 41", "Garmin Forerunner 265")
  // NEVER skip Stage-1 when entities are just an ambiguous multi-sport sub-brand (e.g. "Adidas Adizero scarpe") or contain use-case cues!
  const isOnlyAmbiguousSubBrand = input.currentEntities.length === 1 &&
    AMBIGUOUS_MULTI_SPORT_SUBBRANDS.has(input.currentEntities[0].toLowerCase());
  const hasUseCaseCue = /\b(corsa|running|palestra|gym|trail|gara|controllo|potenza|mezza|maratona)\b/i.test(q);
  if (
    !input.isFollowUp &&
    !hasAdvisoryCue &&
    !isOnlyAmbiguousSubBrand &&
    !hasUseCaseCue &&
    input.currentBrand != null &&
    input.currentEntities.length >= 1 &&
    input.detProductType !== "long_sleeve_top"
  ) {
    const coreTokens = q
      .toLowerCase()
      .replace(/€|\$|%|<=|>=|<|>/g, " ")
      .replace(FAST_PATH_FILTER_NOISE_RE, " ")
      .split(/[^a-z0-9]+/)
      .filter((t) => t.length >= 1);
    if (coreTokens.length >= 2 && coreTokens.length <= 6) {
      return { skipStage1: true, skipStage2, reason: "exact_brand_model" };
    }
  }

  const computeResidual = (text: string): string => {
    let residual = stripStoreMentions(text.toLowerCase());
    for (const kb of KNOWN_BRANDS) {
      const kbLow = kb.toLowerCase();
      if (kbLow === "on" || kbLow === "scarpa" || kbLow === "elite" || kbLow === "361") continue;
      residual = residual.replace(brandWordRegex(kbLow, "gi"), " ");
    }
    return residual
      .replace(/\b(?:scarp[ae]|shoes?|sneakers?|running|corsa|trail|padel|tennis|basket|calcio|calcetto|nuoto|ciclismo|bici|sci|magli[ae]|magliett[ae]|t[\s-]*shirt|felp[ae]|giacc[ae]|jacket|pantalon[ie]|pantaloncin[oi]|shorts?|leggings?|tights?|calzamagli[ae]|calz[ae]|calzin[oi]|cappellin[oi]|cappell[oi]|berrett[oi]|guant[oi]|orologi[o]?|smartwatch|sportwatch|gps|fasc(?:ia|e)\s*cardio|hrm|ciclocomputer|occhial[ie]|occhialin[oi]|zain[oi]|borracc(?:ia|e)|racchett[ae]|rull[oi]|smart\s*trainer|gel|barrett[ae]|cuffi[ae]|ciabatt[ae]|gore[\s-]*tex|gtx|impermeabil[ei]|waterproof|tuta|manic(?:a|he)|lung[ae]|cort[ae]|on)\b/gi, " ")
      .replace(/€|\$|%|<=|>=|<|>|\b\d+(?:[.,]\d+)?\b/g, " ")
      .replace(/\b(?:xxxs|xxs|xs|s|m|l|xl|xxl|xxxl|2xl|3xl)\b/gi, " ")
      .replace(FAST_PATH_FILTER_NOISE_RE, " ")
      .replace(/[^a-zàèéìòù0-9]+/gi, " ")
      .trim();
  };

  // Case 2b: Clean structured Brand + ProductType query with deterministic filters ONLY (residual-free!)
  if (
    !input.isFollowUp &&
    !hasAdvisoryCue &&
    input.currentBrand != null &&
    input.detProductType != null &&
    input.detProductType !== "long_sleeve_top" &&
    computeResidual(q).length === 0
  ) {
    return { skipStage1: true, skipStage2, reason: "brand_category_structured" };
  }

  // Case 3: Classic Mode structured browse / brand / category / exact-model query ONLY when residual-free & non-descriptive
  const meaningfulWordCount = q.split(/\s+/).filter((w) => w.length >= 2).length;
  if (
    isClassic &&
    !hasAdvisoryCue &&
    meaningfulWordCount <= 5 &&
    ((input.currentBrand != null && input.currentEntities.length >= 1) ||
      (input.currentBrand != null && input.detProductType != null && computeResidual(q).length === 0) ||
      (input.detProductType != null && computeResidual(q).length === 0) ||
      (input.isFollowUp && input.hasPriorSubject && computeResidual(q).length === 0))
  ) {
    return { skipStage1: true, skipStage2: true, reason: "classic_structured" };
  }

  return { skipStage1: false, skipStage2, reason: skipStage2 ? "classic_skip_merch" : null };
}
