// Shared live merchant parsers, SSRF allowlist, and size normalization for live-offer-verify.

export interface LiveParseResult {
  verified: boolean;
  authoritative_sizes: boolean;
  in_stock: boolean | null;
  price: number | null;
  original_price: number | null;
  sizes: string[];
  source: string;
  dead_reason?: string;
  reason?: string;
}

export const ALLOWED_MERCHANT_DOMAINS = new Set<string>([
  "cisalfasport.it",
  "nike.com",
  "adidas.it",
  "bstn.com",
  "footpatrol.it",
  "footpatrol.com",
  "solebox.com",
  "sportler.com",
  "decathlon.it",
  "puma.com",
  "deporvillage.it",
  "alltricks.it",
  "maxisport.com",
  "misterrunning.com",
  "nencinisport.it",
  "top4running.it",
  "runningwarehouse.eu",
  "tradeinn.com",
  "df-sportspecialist.it",
  "sportit.com",
  "tennis-point.it",
  "basketballstore.net",
  "nonsolosport.it",
  "nonsolosport.com",
  "intersport.it",
  "bshopzone.it",
  "bshopzone.com",
  "all4cycling.com",
  "evolutionbikes.it",
  "i-run.it",
  "mistertennis.com",
  "oliunid.it",
  "athletic.it",
  "animasportiva.com",
  "pennenteoutdoor.it",
  "space23.it",
  "pro-mstore.com",
  "padelproshop.com",
]);

export const SHOPIFY_STORES = new Set<string>([
  "df_sportspecialist",
  "sportit",
  "tennis_point",
  "basketballstore",
  "nonsolosport",
  "intersport",
  "bshopzone",
  "all4cycling",
  "evolutionbikes",
  "athletic",
  "animasportiva",
  "pennenteoutdoor",
  "space23",
  "promstore",
  "padelproshop",
  "footpatrol",
]);

const CLOTHING_ORDER: Record<string, number> = {
  "XXXS": 1,
  "XXS": 2,
  "2XS": 2,
  "XS": 3,
  "XS/S": 4,
  "S": 5,
  "S/M": 6,
  "M": 7,
  "M/L": 8,
  "L": 9,
  "L/XL": 10,
  "XL": 11,
  "XXL": 12,
  "2XL": 12,
  "XXXL": 13,
  "3XL": 13,
  "4XL": 14,
  "5XL": 15,
  "UNICA": 99,
};

const UK_TO_EU: Record<string, string> = {
  "3": "35.5",
  "3.5": "36",
  "4": "36.5",
  "4.5": "37.5",
  "5": "38",
  "5.5": "38.5",
  "6": "39.5",
  "6.5": "40",
  "7": "40.5",
  "7.5": "41.5",
  "8": "42",
  "8.5": "42.5",
  "9": "43",
  "9.5": "44",
  "10": "44.5",
  "10.5": "45",
  "11": "45.5",
  "11.5": "46",
  "12": "47",
  "12.5": "47.5",
  "13": "48.5",
  "13.5": "49",
  "14": "49.5",
  "14.5": "50",
};

const US_TO_EU_MEN: Record<string, string> = {
  "6": "38.5",
  "6.5": "39",
  "7": "40",
  "7.5": "40.5",
  "8": "41",
  "8.5": "42",
  "9": "42.5",
  "9.5": "43",
  "10": "44",
  "10.5": "44.5",
  "11": "45",
  "11.5": "45.5",
  "12": "46",
  "12.5": "47",
  "13": "47.5",
  "14": "48.5",
  "15": "49.5",
};

const US_TO_EU_WOMEN: Record<string, string> = {
  "5": "35.5",
  "5.5": "36",
  "6": "36.5",
  "6.5": "37.5",
  "7": "38",
  "7.5": "38.5",
  "8": "39",
  "8.5": "40",
  "9": "40.5",
  "9.5": "41",
  "10": "42",
  "10.5": "42.5",
  "11": "43",
  "11.5": "44",
  "12": "44.5",
};

const RE_INVALID_SIZE =
  /\b(?:seleziona|scegli|taglia|size|disponibile|esaurit[oa]|sold\s*out|out\s*of\s*stock|default\s*title|n\/a|null|undefined|colore|color)\b/i;

export function isAllowedMerchantUrl(rawUrl: string): boolean {
  try {
    const parsed = new URL((rawUrl ?? "").trim());
    if (parsed.protocol !== "https:") return false;
    if (parsed.username || parsed.password) return false;
    let host = parsed.hostname.toLowerCase();
    if (!host) return false;
    if (host.startsWith("www.")) host = host.slice(4);
    // Reject raw IPv4 / IPv6
    if (/^\d{1,3}(?:\.\d{1,3}){3}$/.test(host) || host.includes(":")) return false;
    for (const allowed of ALLOWED_MERCHANT_DOMAINS) {
      if (host === allowed || host.endsWith("." + allowed)) return true;
    }
    return false;
  } catch {
    return false;
  }
}

export function isHomepageRedirect(finalUrl: string): boolean {
  try {
    const parsed = new URL((finalUrl ?? "").split("?")[0].replace(/\/+$/, ""));
    const seg = parsed.pathname.replace(/^\/+|\/+$/g, "").toLowerCase();
    return seg === "" || seg === "it" || seg === "it-it" || seg === "it/it" || seg === "eu_it";
  } catch {
    return false;
  }
}

export function isCategoryRedirect(origUrl: string, finalUrl: string): boolean {
  try {
    const origPath = new URL(origUrl.split("?")[0]).pathname;
    const finalPath = new URL(finalUrl.split("?")[0]).pathname;
    if (origPath.includes("/P-") && finalPath.includes("/C-") && !finalPath.includes("/P-")) return true;
    if (
      origPath.toLowerCase().includes("/products/") &&
      finalPath.toLowerCase().includes("/collections/") &&
      !finalPath.toLowerCase().includes("/products/")
    ) {
      return true;
    }
    return false;
  } catch {
    return false;
  }
}

export function hasSoft404Heading(html: string): boolean {
  const headSlice = html.slice(0, 20000);
  const titleM = headSlice.match(/<title[^>]*>([\s\S]*?)<\/title>/i);
  const h1M = headSlice.match(/<h1[^>]*>([\s\S]*?)<\/h1>/i);
  const stripTags = (s: string) => s.replace(/<[^>]+>/g, " ").replace(/\s+/g, " ").trim().toLowerCase();
  const combined = `${titleM ? stripTags(titleM[1]) : ""} ${h1M ? stripTags(h1M[1]) : ""}`.trim();
  if (!combined) return false;
  return (
    combined.includes("pagina non trovata") ||
    combined.includes("page not found") ||
    combined.includes("prodotto non trovato") ||
    combined.includes("prodotto non disponibile") ||
    combined.includes("articolo non disponibile") ||
    combined.includes("product not found") ||
    /\b404\b/.test(combined)
  );
}

export function isPriceSane(newPrice: number | null, oldPrice: number | null): boolean {
  if (newPrice === null || !Number.isFinite(newPrice) || newPrice < 2.0 || newPrice > 15000.0) {
    return false;
  }
  if (oldPrice !== null && Number.isFinite(oldPrice) && oldPrice >= 2.0) {
    const ratio = newPrice / oldPrice;
    if (ratio < 0.15 || ratio > 5.0) return false;
  }
  return true;
}

export function computeDiscountPct(price: number | null, origPrice: number | null): number | null {
  if (price === null || origPrice === null || origPrice <= price || origPrice <= 0) return null;
  return Math.round((1 - price / origPrice) * 1000) / 10;
}

export function parsePriceValue(raw: unknown): number | null {
  if (typeof raw === "number") {
    return Number.isFinite(raw) && raw > 0 ? Math.round(raw * 100) / 100 : null;
  }
  if (typeof raw !== "string") return null;
  let cleaned = raw.trim().replace(/[€$£\s]/g, "");
  if (!cleaned) return null;
  if (cleaned.includes(",") && cleaned.includes(".")) {
    if (cleaned.lastIndexOf(",") > cleaned.lastIndexOf(".")) {
      cleaned = cleaned.replace(/\./g, "").replace(",", ".");
    } else {
      cleaned = cleaned.replace(/,/g, "");
    }
  } else if (cleaned.includes(",")) {
    cleaned = cleaned.replace(",", ".");
  }
  const num = Number(cleaned);
  return Number.isFinite(num) && num > 0 ? Math.round(num * 100) / 100 : null;
}

function normalizeDecimalToken(val: number): string {
  const rounded = Math.round(val * 10) / 10;
  return Number.isInteger(rounded) ? `${rounded}` : rounded.toFixed(1);
}

export function normalizeSizes(
  rawSizes: string[],
  opts?: { storeId?: string; gender?: string | null; category?: string | null },
): string[] {
  const sid = (opts?.storeId ?? "").toLowerCase().trim();
  const genderLow = (opts?.gender ?? "").toLowerCase();
  const catLow = (opts?.category ?? "").toLowerCase();
  const isWomen = genderLow.includes("donna") || genderLow.includes("women") || genderLow.includes("female");
  const usMap = isWomen ? US_TO_EU_WOMEN : US_TO_EU_MEN;
  const isFootwear = catLow.includes("shoe") || catLow.includes("scarp") || catLow.includes("footwear") ||
    catLow.includes("running") || catLow.includes("basket") || catLow.includes("calcio") ||
    catLow.includes("trail") || catLow.includes("trekking") || catLow.includes("sneaker");
  const isRacketCat = sid === "mistertennis" || catLow.includes("racket") || catLow.includes("racchett") ||
    catLow.includes("tennis") || catLow.includes("padel");

  const euSet = new Set<string>();
  const clothList: string[] = [];

  for (const rawItem of rawSizes) {
    if (!rawItem) continue;
    let s = String(rawItem).trim();
    if (!s || s.length > 40) continue;

    if (sid === "footpatrol" && /^\d{1,2}(?:[.,]5)?$/.test(s)) {
      const n = Number(s.replace(",", "."));
      if (n >= 3.5 && n <= 14.5) s = `UK ${s.replace(",", ".")}`;
    }

    if (/^(?:taglia\s+unica|one\s+size|unica|uni|tu|t\.u)$/i.test(s)) {
      clothList.push("Unica");
      continue;
    }

    const gripM = s.match(/^(?:grip\s*)?L([0-5])$/i);
    if (gripM && isRacketCat) {
      clothList.push(`L${gripM[1]}`);
      continue;
    }

    const clothLeading = s.match(/^([2345]XL|[XSLM]+)(?:\s*[-/(].*)?$/i);
    if (clothLeading) {
      const tok = clothLeading[1].toUpperCase();
      if (tok in CLOTHING_ORDER && !isFootwear) {
        clothList.push(tok);
        continue;
      }
    }

    const jrRange = s.match(/^(?:anni\s+)(\d{1,2})\s*a?\s*[-/]\s*(\d{1,2})\s*a?$/i);
    if (jrRange) {
      const a1 = Number(jrRange[1]);
      const a2 = Number(jrRange[2]);
      if (a1 >= 1 && a1 < a2 && a2 <= 18) {
        clothList.push(`${a1}-${a2}A`);
        continue;
      }
    }

    const jrSingle = s.match(/^(\d{1,2})a$/i);
    if (jrSingle) {
      const age = Number(jrSingle[1]);
      if (age >= 2 && age <= 18) {
        clothList.push(`${age}A`);
        continue;
      }
    }

    if (RE_INVALID_SIZE.test(s)) continue;

    // Parenthesized fractions e.g. '40(2/3) EU' -> '40.5 EU'
    s = s.replace(/(\d+)\s*\(\s*(?:1\/2|1\/3|2\/3)\s*\)/g, "$1.5");

    const euLead = s.match(/^(?:EU\s*)?(\d{2}(?:[.,]\d+)?)\s*EU(?:\s*[-/|].*)?$/i);
    if (euLead) s = euLead[1];

    if (/\b(?:UK|US|CM|JP)\b/i.test(s)) {
      const ukEuM = s.match(/-\s*(\d+(?:[.,]\d+)?)\s*(?:EU)?$/i);
      if (ukEuM) s = ukEuM[1];
    }

    const rangeM = s.match(/^(?:EU\s*)?(\d{2})\s*[-/]\s*(\d{2})$/i);
    if (rangeM) {
      clothList.push(`${rangeM[1]}-${rangeM[2]}`);
      continue;
    }

    const parenStrip = s.match(/^(\d+(?:[.,]\d+)?)\s*\((?![^)]*\d\/\d)[^)]*\)/);
    if (parenStrip) s = parenStrip[1];

    s = s.replace(/½/g, ".5").replace(/⅓/g, ".5").replace(/⅔/g, ".5");
    s = s.replace(/\s+\.5\b/g, ".5");
    s = s.replace(/\b(?:UNISEX|MEN|WOMEN|MAN|WOMAN|UOMO|DONNA)\b/gi, "");
    s = s.replace(/\s+/g, " ").trim();
    s = s.replace(/\bEU\b/gi, "").trim();
    s = s.replace(/(\d+)[.\s]+(?:1\/2|1\/3|2\/3)/g, "$1.5");

    const ukM = s.match(/(?:\bUK\s*(\d+(?:[.,]\d+)?)\b)|(?:(\d+(?:[.,]\d+)?)\s*UK\b)/i);
    if (ukM) {
      const v = (ukM[1] || ukM[2]).replace(",", ".");
      const mapped = UK_TO_EU[v] ?? UK_TO_EU[String(Number(v))];
      if (mapped) euSet.add(mapped);
      continue;
    }

    const usM = s.match(/(?:\bUS\s*(\d+(?:[.,]\d+)?)\b)|(?:(\d+(?:[.,]\d+)?)\s*US\b)/i);
    if (usM) {
      const v = (usM[1] || usM[2]).replace(",", ".");
      const mapped = usMap[v] ?? usMap[String(Number(v))];
      if (mapped) euSet.add(mapped);
      continue;
    }

    const numM = s.match(/^(\d{1,2}(?:[.,]\d+)?)$/);
    if (numM) {
      let val = Number(numM[1].replace(",", "."));
      if (Number.isFinite(val) && val >= 18 && val <= 54) {
        const frac = val - Math.floor(val);
        if (Math.abs(frac - 0.3) < 0.08 || Math.abs(frac - 0.7) < 0.08) {
          val = Math.floor(val) + 0.5;
        } else if (Math.abs(frac - 0.5) < 0.08) {
          val = Math.floor(val) + 0.5;
        } else if (frac < 0.1) {
          val = Math.floor(val);
        }
        euSet.add(normalizeDecimalToken(val));
      } else if (Number.isFinite(val) && val >= 4 && val <= 16 && (isFootwear || sid === "athletic" || sid === "space23")) {
        const key = Number.isInteger(val) ? `${val}` : `${val}`;
        const mapped = usMap[key] ?? usMap[String(Number(val))];
        if (mapped) euSet.add(mapped);
      }
    }
  }

  const sortedEu = Array.from(euSet).sort((a, b) => Number(a) - Number(b));
  const uniqueCloth = Array.from(new Set(clothList)).sort((a, b) => {
    const oa = CLOTHING_ORDER[a] ?? 50;
    const ob = CLOTHING_ORDER[b] ?? 50;
    return oa !== ob ? oa - ob : a.localeCompare(b);
  });
  return [...sortedEu, ...uniqueCloth];
}

export function extractJsonLdPriceAndStock(html: string): {
  price: number | null;
  in_stock: boolean | null;
} {
  let price: number | null = null;
  let inStock: boolean | null = null;
  const scriptRegex = /<script[^>]*type=["']application\/ld\+json["'][^>]*>([\s\S]*?)<\/script>/gi;

  const hasType = (rec: Record<string, unknown>, target: string): boolean => {
    const t = rec["@type"];
    if (typeof t === "string") return t.toLowerCase() === target;
    if (Array.isArray(t)) return t.some((x) => typeof x === "string" && x.toLowerCase() === target);
    return false;
  };

  const isIgnoredContainer = (rec: Record<string, unknown>): boolean =>
    hasType(rec, "itemlist") || hasType(rec, "breadcrumblist");

  const collectFromOffers = (rawOffers: unknown): {
    inStockPrices: number[];
    outOfStockPrices: number[];
    foundInStock: boolean;
    foundOutOfStock: boolean;
  } => {
    const inStockPrices: number[] = [];
    const outOfStockPrices: number[] = [];
    let foundInStock = false;
    let foundOutOfStock = false;
    const offers = Array.isArray(rawOffers) ? rawOffers : [rawOffers];
    for (const off of offers) {
      if (!off || typeof off !== "object") continue;
      const oRec = off as Record<string, unknown>;
      const candPrice = parsePriceValue(oRec.price ?? oRec.lowPrice);
      const avail = String(oRec.availability ?? "").toLowerCase();
      const isOos = avail.includes("outofstock") || avail.includes("discontinued") || avail.includes("soldout");
      const isIn = avail.includes("instock");
      if (isIn) foundInStock = true;
      else if (isOos) foundOutOfStock = true;
      if (candPrice !== null) {
        if (isOos) outOfStockPrices.push(candPrice);
        else inStockPrices.push(candPrice);
      }
    }
    return { inStockPrices, outOfStockPrices, foundInStock, foundOutOfStock };
  };

  let m: RegExpExecArray | null;
  while ((m = scriptRegex.exec(html)) !== null) {
    try {
      const parsed = JSON.parse(m[1].trim());
      const queue: unknown[] = Array.isArray(parsed) ? [...parsed] : [parsed];
      let foundPrimaryProduct = false;

      while (queue.length > 0) {
        const node = queue.shift();
        if (!node || typeof node !== "object") continue;
        const rec = node as Record<string, unknown>;
        if (isIgnoredContainer(rec)) continue;

        if (Array.isArray(rec["@graph"])) {
          queue.push(...(rec["@graph"] as unknown[]));
        }

        if (rec.offers) {
          const isProductNode = hasType(rec, "product") || hasType(rec, "productgroup");
          if (!isProductNode && rec["@type"] !== undefined) {
            continue;
          }
          const collected = collectFromOffers(rec.offers);
          const bestPrice = collected.inStockPrices.length > 0
            ? Math.min(...collected.inStockPrices)
            : (collected.outOfStockPrices.length > 0 ? Math.min(...collected.outOfStockPrices) : null);
          const nodeStock: boolean | null = collected.foundInStock
            ? true
            : (collected.foundOutOfStock ? false : null);

          if (bestPrice !== null || nodeStock !== null) {
            price = bestPrice;
            inStock = nodeStock;
            foundPrimaryProduct = true;
            break;
          }
        }
      }

      if (foundPrimaryProduct) break;
    } catch {
      // ignore malformed JSON-LD blocks
    }
  }
  return { price, in_stock: inStock };
}

function decodeHtmlEntities(s: string): string {
  return s
    .replace(/&amp;/g, "&")
    .replace(/&quot;/g, '"')
    .replace(/&#39;/g, "'")
    .replace(/&lt;/g, "<")
    .replace(/&gt;/g, ">")
    .replace(/&#8531;/g, "⅓")
    .replace(/&#8532;/g, "⅔")
    .replace(/&frac12;/g, "½");
}

function stripTags(s: string): string {
  return decodeHtmlEntities(s.replace(/<[^>]+>/g, " ").replace(/\s+/g, " ").trim());
}

export function parseSoleboxHtml(html: string, _url: string): LiveParseResult {
  const ld = extractJsonLdPriceAndStock(html);
  let origPrice: number | null = null;
  if (ld.price !== null) {
    const oldMatch = html.match(
      /<(?:del|s)\b[^>]*>([\s\S]*?)<\/(?:del|s)>|class=["'][^"']*(?:old-price|strike|regular-price)[^"']*["'][^>]*>([\s\S]*?)</i,
    );
    if (oldMatch) {
      const cand = parsePriceValue(stripTags(oldMatch[1] || oldMatch[2] || ""));
      if (cand !== null && cand > ld.price) origPrice = cand;
    }
  }

  const boxM = html.match(/<sni-lib-product-sizes\b[^>]*>([\s\S]*?)<\/sni-lib-product-sizes>/i);
  const scope = boxM ? boxM[1] : html;
  const btnRegex = /<button\b([^>]*)>([\s\S]*?)<\/button>/gi;
  let btnM: RegExpExecArray | null;
  let totalButtons = 0;
  const inStockRaw: string[] = [];

  while ((btnM = btnRegex.exec(scope)) !== null) {
    const attrs = btnM[1] || "";
    const inner = btnM[2] || "";
    const classM = attrs.match(/\bclass=["']([^"']*)["']/i);
    const classes = (classM ? classM[1] : "").toLowerCase().split(/\s+/);
    if (classes.includes("size-system-name") || !classes.includes("size")) continue;
    totalButtons += 1;
    if (
      classes.includes("sold-out") ||
      /\bdisabled\b/i.test(attrs) ||
      /\baria-disabled=["']true["']/i.test(attrs)
    ) {
      continue;
    }
    const nameM = inner.match(/class=["'][^"']*size-name[^"']*["'][^>]*>([\s\S]*?)<\/span>/i);
    const tok = stripTags(nameM ? nameM[1] : inner);
    if (tok) inStockRaw.push(tok);
  }

  const sizes = normalizeSizes(inStockRaw, { storeId: "solebox" });
  const inStock = totalButtons >= 1 ? inStockRaw.length > 0 : ld.in_stock;

  return {
    verified: true,
    authoritative_sizes: totalButtons >= 1,
    in_stock: inStock,
    price: ld.price,
    original_price: origPrice,
    sizes,
    source: "edge_solebox",
  };
}

export function parseBstnHtml(html: string, _url: string): LiveParseResult {
  const ld = extractJsonLdPriceAndStock(html);
  let price = ld.price;
  let origPrice: number | null = null;
  let inStock = ld.in_stock;
  let totalOptions = 0;
  const inStockRaw: string[] = [];

  const ndM = html.match(/<script[^>]*id=["']__NEXT_DATA__["'][^>]*>([\s\S]*?)<\/script>/i);
  if (ndM) {
    try {
      const nd = JSON.parse(ndM[1]);
      const pd = nd?.props?.pageProps?.productDetails?.productDetails;
      if (pd && typeof pd === "object") {
        const tier = pd?.price_range?.maximum_price ?? pd?.price_range?.minimum_price;
        const fp = parsePriceValue(tier?.final_price?.value);
        const rp = parsePriceValue(tier?.regular_price?.value);
        if (fp !== null) price = fp;
        if (rp !== null && price !== null && rp > price) origPrice = rp;

        const opts = Array.isArray(pd?.configurable_options)
          ? (pd.configurable_options as Array<Record<string, unknown>>)
          : [];
        const optLabel = (o: Record<string, unknown>) => String(o?.label ?? "").trim().toLowerCase();
        const isSecondarySystem = (lbl: string) =>
          /\b(?:uk|us|cm|jp|mondo)\b/i.test(lbl);
        let chosenOpt: Record<string, unknown> | undefined =
          opts.find((o) => /\beu\b/i.test(optLabel(o))) ??
          opts.find((o) => {
            const lbl = optLabel(o);
            return (lbl.includes("taglia") || lbl.includes("size") || lbl.includes("misur")) && !isSecondarySystem(lbl);
          }) ??
          opts.find((o) => {
            const lbl = optLabel(o);
            return lbl !== "" && !isSecondarySystem(lbl);
          }) ??
          opts[0];

        let prefix = "";
        if (chosenOpt) {
          const lbl = optLabel(chosenOpt);
          if (/\buk\b/i.test(lbl)) prefix = "UK ";
          else if (/\bus\b/i.test(lbl)) prefix = "US ";
          for (const val of Array.isArray(chosenOpt?.values) ? (chosenOpt.values as Array<Record<string, unknown>>) : []) {
            const rawLabel = String(val?.label ?? "").trim();
            if (!rawLabel) continue;
            totalOptions += 1;
            const stockObj = (val?.stock && typeof val.stock === "object" ? val.stock : {}) as Record<string, unknown>;
            const qty = stockObj.qty_in_stock;
            const avail = qty !== undefined && qty !== null ? Number(qty) > 0 : Boolean(val?.in_stock);
            if (avail) {
              const cleaned = rawLabel.includes("/") ? rawLabel : rawLabel.replace(",", ".");
              inStockRaw.push(`${prefix}${cleaned}`);
            }
          }
        }
        if (totalOptions >= 1) {
          inStock = inStockRaw.length > 0;
        } else if (pd?.qty_in_stock !== undefined && pd?.qty_in_stock !== null && inStock === null) {
          inStock = Number(pd.qty_in_stock) > 0;
        }
      }
    } catch {
      // fall back to JSON-LD
    }
  }

  return {
    verified: true,
    authoritative_sizes: totalOptions >= 1,
    in_stock: inStock,
    price,
    original_price: origPrice,
    sizes: normalizeSizes(inStockRaw, { storeId: "bstn" }),
    source: "edge_bstn",
  };
}

export function parseShopifyProductJson(
  pj: Record<string, unknown>,
  storeId: string,
  url: string,
): LiveParseResult {
  const variants = Array.isArray(pj.variants)
    ? (pj.variants.filter((v) => v && typeof v === "object") as Record<string, unknown>[])
    : [];
  const avail = variants.filter((v) => v.available === true);
  let targetVariant: Record<string, unknown> | undefined;
  try {
    const vid = new URL(url).searchParams.get("variant");
    if (vid) targetVariant = variants.find((v) => String(v.id ?? "") === vid);
  } catch {
    // ignore
  }

  const inStock = (() => {
    if (targetVariant) {
      if (targetVariant.available === true) return true;
      // If the targeted variant is unavailable, check if any other variant in the same color group (if option exists) is available
      const hasAnyAvail = avail.length > 0;
      const opt1 = String(targetVariant.option1 ?? "").trim().toLowerCase();
      const rawOpts = Array.isArray(pj.options) ? pj.options : [];
      const firstOptName = (typeof rawOpts[0] === "string"
        ? rawOpts[0]
        : String((rawOpts[0] as Record<string, unknown>)?.name ?? "")).trim().toLowerCase();
      if (opt1 && /color|colore|colour|variante/i.test(firstOptName)) {
        return avail.some((v) => String(v.option1 ?? "").trim().toLowerCase() === opt1);
      }
      return variants.length > 0 ? hasAnyAvail : null;
    }
    return variants.length > 0 ? avail.length > 0 : null;
  })();

  const pickPool = targetVariant ? [targetVariant] : (avail.length > 0 ? avail : variants);
  let price: number | null = null;
  let origPrice: number | null = null;
  if (pickPool.length > 0) {
    let best = pickPool[0];
    let bestP = Number(best.price ?? 0);
    for (const v of pickPool) {
      const vp = Number(v.price ?? 0);
      if (vp > 0 && (bestP <= 0 || vp < bestP)) {
        best = v;
        bestP = vp;
      }
    }
    if (bestP > 0) {
      price = Math.round((bestP / 100) * 100) / 100;
      const comp = Number(best.compare_at_price ?? 0);
      if (comp > bestP) origPrice = Math.round((comp / 100) * 100) / 100;
    }
  }

  const rawOptions = Array.isArray(pj.options) ? pj.options : [];
  let sizeIdx = 0;
  let foundSizeOpt = false;
  let genderIdx = -1;
  let genderFromOpts: string | null = null;
  for (let i = 0; i < rawOptions.length; i++) {
    const opt = rawOptions[i];
    const optName = (typeof opt === "string" ? opt : String((opt as Record<string, unknown>)?.name ?? ""))
      .trim()
      .toLowerCase();
    if (!foundSizeOpt && /tagli|size|misur|talla|grip|impugnatura|manico|numer/i.test(optName)) {
      sizeIdx = i;
      foundSizeOpt = true;
    }
    if (genderIdx === -1 && /gender|genere|sesso/i.test(optName)) {
      genderIdx = i;
      const optVals = typeof opt === "object" && opt && Array.isArray((opt as Record<string, unknown>).values)
        ? ((opt as Record<string, unknown>).values as unknown[]).map((x) => String(x ?? "").trim().toLowerCase())
        : [];
      const hasW = optVals.some((x) => /^(?:women|woman|donna|female|femme|wmns|w|f)$/.test(x));
      const hasM = optVals.some((x) => /^(?:men|man|uomo|male|homme|m)$/.test(x));
      if (hasW && !hasM) genderFromOpts = "women";
      else if (hasM && !hasW) genderFromOpts = "men";
    }
  }
  if (!foundSizeOpt && rawOptions.length === 1) {
    const singleName = (typeof rawOptions[0] === "string"
      ? rawOptions[0]
      : String((rawOptions[0] as Record<string, unknown>)?.name ?? "")).trim().toLowerCase();
    if (/color|colore|colour|variante/i.test(singleName)) {
      sizeIdx = -1;
    }
  }
  if (!genderFromOpts && genderIdx >= 0 && variants.length > 0) {
    const vals = new Set<string>();
    for (const v of variants) {
      const vOpts = Array.isArray(v.options) ? v.options : [];
      const gVal = String(v[`option${genderIdx + 1}`] ?? vOpts[genderIdx] ?? "").trim().toLowerCase();
      if (gVal) vals.add(gVal);
    }
    const arr = Array.from(vals);
    const hasW = arr.some((x) => /^(?:women|woman|donna|female|femme|wmns|w|f)$/.test(x));
    const hasM = arr.some((x) => /^(?:men|man|uomo|male|homme|m)$/.test(x));
    if (hasW && !hasM) genderFromOpts = "women";
    else if (hasM && !hasW) genderFromOpts = "men";
  }

  const rawSizes: string[] = [];
  if (sizeIdx >= 0) {
    for (const v of avail) {
      const vOpts = Array.isArray(v.options) ? v.options : [];
      const tok = String(v[`option${sizeIdx + 1}`] ?? vOpts[sizeIdx] ?? (sizeIdx === 0 ? v.title : "") ?? "").trim();
      if (!tok || /^default\s*title$/i.test(tok)) {
        if (variants.length === 1) rawSizes.push("Unica");
        continue;
      }
      rawSizes.push(tok);
    }
  }

  const resolvedGender = genderFromOpts ??
    (/\b(?:donna|woman|women|wmns|femme)\b/i.test(`${String(pj.title ?? "")} ${url}`) ? "women" : null);
  const sizes = normalizeSizes(rawSizes, {
    storeId,
    gender: resolvedGender,
    category: String(pj.product_type ?? pj.type ?? ""),
  });
  return {
    verified: true,
    authoritative_sizes: variants.length > 0,
    in_stock: inStock,
    price,
    original_price: origPrice,
    sizes,
    source: "edge_shopify_js",
  };
}

export function parseTradeinnDcJson(payload: Record<string, unknown>, _url: string): LiveParseResult {
  const src = (payload._source && typeof payload._source === "object"
    ? payload._source
    : payload) as Record<string, unknown>;
  const productes = Array.isArray(src.productes)
    ? (src.productes.filter((p) => p && typeof p === "object") as Record<string, unknown>[])
    : [];

  const ITALY_COUNTRY_ID = 98;
  const NO_RRP_SENTINEL = 99900;
  const toNum = (v: unknown, def = 0): number => {
    const n = Number(v ?? def);
    return Number.isFinite(n) ? n : def;
  };
  const isVariantInStock = (v: Record<string, unknown>): boolean => {
    if (toNum(v.baja, 0) !== 0) return false;
    if (toNum(v.stock_disponible, 0) > 0) return true;
    if (toNum(v.exist, 0) - toNum(v.stock_reservat, 0) > 0) return true;
    if (toNum(v.exist_de, 0) > 0) return true;
    if (toNum(v.stock_volcado, 0) > 0) return true;
    if (toNum(v.stock, 0) > 0) return true;
    const sellers = Array.isArray(v.sellers) ? (v.sellers as Record<string, unknown>[]) : [];
    for (const s of sellers) {
      if (!s || typeof s !== "object") continue;
      if (toNum(s.stock, 0) > 0 || toNum(s.stock_de, 0) > 0) return true;
    }
    return false;
  };

  let hasInStock = false;
  const rawSizes: string[] = [];
  const inStockPrices: number[] = [];
  const inStockRecs: number[] = [];
  const activeRecs: number[] = [];

  for (const prod of productes) {
    const rec = parsePriceValue(prod.rec);
    const isBaja = toNum(prod.baja, 0) !== 0;
    if (rec !== null && rec > 0 && rec < NO_RRP_SENTINEL && !isBaja) activeRecs.push(rec);

    if (isVariantInStock(prod)) {
      hasInStock = true;
      const talla = String(prod.talla ?? "").trim();
      if (talla) rawSizes.push(talla);
      if (rec !== null && rec > 0 && rec < NO_RRP_SENTINEL) inStockRecs.push(rec);

      const sellers = Array.isArray(prod.sellers) ? (prod.sellers as Record<string, unknown>[]) : [];
      for (const s of sellers) {
        if (!s || typeof s !== "object") continue;
        if (toNum(s.stock, 0) <= 0 && toNum(s.stock_de, 0) <= 0) continue;
        const pList = Array.isArray(s.precios_paises) ? (s.precios_paises as Record<string, unknown>[]) : [];
        for (const pe of pList) {
          if (pe && typeof pe === "object" && toNum(pe.id_pais, -1) === ITALY_COUNTRY_ID) {
            const p = parsePriceValue(pe.precio);
            if (p !== null && p > 1.0) inStockPrices.push(p);
          }
        }
      }
      const fallbackCountryPrice = parsePriceValue(
        (prod.paises as Record<string, Record<string, unknown>> | undefined)?.["28"]?.precio ?? prod.precio,
      );
      if (fallbackCountryPrice !== null && fallbackCountryPrice > 1.0) {
        inStockPrices.push(fallbackCountryPrice);
      }
    }
  }

  const winPrice = parsePriceValue(src[`precio_win_${ITALY_COUNTRY_ID}`]);
  const price = winPrice ?? (inStockPrices.length > 0 ? Math.min(...inStockPrices) : null);
  let origPrice: number | null = null;
  if (price !== null) {
    const recPool = (inStockRecs.length > 0 ? inStockRecs : activeRecs).filter((r) => {
      if (r <= price) return false;
      const disc = ((r - price) / r) * 100;
      return disc >= 5 && disc <= 85;
    });
    if (recPool.length > 0) {
      recPool.sort((a, b) => a - b);
      origPrice = recPool[Math.floor((recPool.length - 1) / 2)];
    }
  }

  const inStock = productes.length > 0 ? hasInStock : null;
  return {
    verified: productes.length > 0,
    authoritative_sizes: productes.length > 0,
    in_stock: inStock,
    price,
    original_price: origPrice,
    sizes: normalizeSizes(rawSizes, { storeId: "tradeinn" }),
    source: "edge_tradeinn_dc",
  };
}

export function parseCisalfaHtml(html: string, _url: string): LiveParseResult {
  const allMatches = html.match(/class=["'][^"']*size-attribute[^"']*["']/gi) ?? [];
  const availSizesRaw: string[] = [];
  const availRegex = /<[^>]*class=["'][^"']*size-attribute[^"']*cc-available[^"']*["'][^>]*>/gi;
  let m: RegExpExecArray | null;
  while ((m = availRegex.exec(html)) !== null) {
    const valM = m[0].match(/data-display-value=["']([^"']+)["']/i);
    if (valM) availSizesRaw.push(valM[1].trim().replace(",", "."));
  }

  const ld = extractJsonLdPriceAndStock(html);
  let price: number | null = null;
  const salesM = html.match(/class=["'][^"']*sales[^"']*["'][\s\S]{0,200}?content=["']([0-9.,]+)["']/i);
  if (salesM) price = parsePriceValue(salesM[1]);
  if (price === null) price = ld.price;

  let origPrice: number | null = null;
  const strikeM = html.match(/class=["'][^"']*strike-through[^"']*["'][\s\S]{0,200}?content=["']([0-9.,]+)["']/i);
  if (strikeM) {
    const cand = parsePriceValue(strikeM[1]);
    if (cand !== null && price !== null && cand > price) origPrice = cand;
  }

  const inStock = allMatches.length >= 1 ? availSizesRaw.length > 0 : ld.in_stock;
  return {
    verified: true,
    authoritative_sizes: allMatches.length >= 1,
    in_stock: inStock,
    price,
    original_price: origPrice,
    sizes: normalizeSizes(availSizesRaw, { storeId: "cisalfa" }),
    source: "edge_cisalfa",
  };
}

export function parseMaxiSportHtml(html: string, _url: string): LiveParseResult {
  const ld = extractJsonLdPriceAndStock(html);
  let price = ld.price;
  const finalM = html.match(/data-price-type=["']finalPrice["'][^>]*data-price-amount=["']([0-9.,]+)["']/i) ??
    html.match(/data-price-amount=["']([0-9.,]+)["'][^>]*data-price-type=["']finalPrice["']/i);
  if (finalM) {
    const p = parsePriceValue(finalM[1]);
    if (p !== null) price = p;
  }

  let origPrice: number | null = null;
  const oldM = html.match(/data-price-type=["']oldPrice["'][^>]*data-price-amount=["']([0-9.,]+)["']/i) ??
    html.match(/data-price-amount=["']([0-9.,]+)["'][^>]*data-price-type=["']oldPrice["']/i);
  if (oldM && price !== null) {
    const op = parsePriceValue(oldM[1]);
    if (op !== null && op > price) origPrice = op;
  }

  let totalOpts = 0;
  const rawSizes: string[] = [];
  const cfgM = html.match(/"(?:jsonConfig|spConfig)"\s*:\s*(\{[\s\S]*?\})\s*,\s*"(?:jsonSwatchConfig|gallerySwitchStrategy|mediaCallback)"/);
  if (cfgM) {
    try {
      const cfg = JSON.parse(cfgM[1]) as { attributes?: Record<string, Record<string, unknown>> };
      for (const attr of Object.values(cfg.attributes ?? {})) {
        const label = String(attr.label ?? "").toLowerCase();
        const code = String(attr.code ?? "").toLowerCase();
        if (label.includes("tagli") || label.includes("size") || label.includes("misur") || code.includes("size")) {
          const opts = Array.isArray(attr.options) ? (attr.options as Record<string, unknown>[]) : [];
          for (const opt of opts) {
            totalOpts += 1;
            const prods = Array.isArray(opt.products) ? opt.products : [];
            if (prods.length > 0 && opt.label) {
              rawSizes.push(String(opt.label).trim().replace(",", "."));
            }
          }
          break;
        }
      }
    } catch {
      // ignore
    }
  }

  const inStock = totalOpts >= 1 ? rawSizes.length > 0 : ld.in_stock;
  return {
    verified: true,
    authoritative_sizes: totalOpts >= 1,
    in_stock: inStock,
    price,
    original_price: origPrice,
    sizes: normalizeSizes(rawSizes, { storeId: "maxisport" }),
    source: "edge_maxisport",
  };
}

export function parseTop4RunningHtml(html: string, _url: string): LiveParseResult {
  const ld = extractJsonLdPriceAndStock(html);
  let origPrice: number | null = null;
  if (ld.price !== null) {
    const oldM = html.match(/class=["'][^"']*(?:price-info-rec_price|price-old|line-through)[^"']*["'][^>]*>([\s\S]*?)</i);
    if (oldM) {
      const cand = parsePriceValue(stripTags(oldM[1]));
      if (cand !== null && cand > ld.price) origPrice = cand;
    }
  }

  const selM = html.match(/<select[^>]*(?:id=["']js-detail-select-size["']|name=["']detail_size["'])[^>]*>([\s\S]*?)<\/select>/i);
  if (!selM) {
    return {
      verified: true,
      authoritative_sizes: false,
      in_stock: ld.in_stock,
      price: ld.price,
      original_price: origPrice,
      sizes: [],
      source: "edge_top4running",
    };
  }

  let totalRealOpts = 0;
  const rawSizes: string[] = [];
  const optRegex = /<option\b([^>]*)>([\s\S]*?)<\/option>/gi;
  let om: RegExpExecArray | null;
  while ((om = optRegex.exec(selM[1])) !== null) {
    const attrs = om[1] || "";
    const valM = attrs.match(/\bvalue=["']([^"']*)["']/i);
    const val = (valM ? valM[1] : "").trim();
    if (!val) continue;
    totalRealOpts += 1;
    if (/\bdisabled\b/i.test(attrs)) continue;
    const primary = stripTags(om[2]).split("|")[0].trim();
    if (primary) rawSizes.push(primary);
  }

  const inStock = totalRealOpts >= 1 ? rawSizes.length > 0 : ld.in_stock;
  return {
    verified: true,
    authoritative_sizes: totalRealOpts >= 1,
    in_stock: inStock,
    price: ld.price,
    original_price: origPrice,
    sizes: normalizeSizes(rawSizes, { storeId: "top4running" }),
    source: "edge_top4running",
  };
}

export function extractJsonObjectAfterKey(html: string, keyRegex: RegExp): Record<string, unknown> | null {
  const re = new RegExp(keyRegex.source, keyRegex.flags.includes("g") ? keyRegex.flags : `${keyRegex.flags}g`);
  let m: RegExpExecArray | null;
  while ((m = re.exec(html)) !== null) {
    const start = html.indexOf("{", m.index);
    if (start === -1) continue;
    let depth = 0;
    let inStr = false;
    let escaped = false;
    for (let i = start; i < Math.min(start + 250000, html.length); i++) {
      const ch = html[i];
      if (inStr) {
        if (escaped) {
          escaped = false;
        } else if (ch === "\\") {
          escaped = true;
        } else if (ch === '"') {
          inStr = false;
        }
        continue;
      }
      if (ch === '"') {
        inStr = true;
      } else if (ch === "{") {
        depth += 1;
      } else if (ch === "}") {
        depth -= 1;
        if (depth === 0) {
          try {
            const parsed = JSON.parse(html.slice(start, i + 1));
            if (parsed && typeof parsed === "object" && !Array.isArray(parsed)) {
              const rec = parsed as Record<string, unknown>;
              if (rec.attributes && typeof rec.attributes === "object") return rec;
            }
          } catch {
            // continue scanning
          }
          break;
        }
      }
    }
  }
  return null;
}

export function parseOliunidHtml(html: string, _url: string): LiveParseResult {
  const ld = extractJsonLdPriceAndStock(html);
  let price = ld.price;
  const finalM = html.match(/data-price-type=["']finalPrice["'][^>]*data-price-amount=["']([0-9.,]+)["']/i) ??
    html.match(/data-price-amount=["']([0-9.,]+)["'][^>]*data-price-type=["']finalPrice["']/i);
  if (finalM) {
    const p = parsePriceValue(finalM[1]);
    if (p !== null) price = p;
  }

  let origPrice: number | null = null;
  const oldM = html.match(/data-price-type=["']oldPrice["'][^>]*data-price-amount=["']([0-9.,]+)["']/i) ??
    html.match(/data-price-amount=["']([0-9.,]+)["'][^>]*data-price-type=["']oldPrice["']/i);
  if (oldM && price !== null) {
    const op = parsePriceValue(oldM[1]);
    if (op !== null && op > price) origPrice = op;
  }

  let totalOpts = 0;
  const rawSizes: string[] = [];
  const cfg = extractJsonObjectAfterKey(html, /"(?:jsonConfig|spConfig)"\s*:\s*\{/g);
  if (cfg && cfg.attributes && typeof cfg.attributes === "object") {
    for (const attr of Object.values(cfg.attributes as Record<string, Record<string, unknown>>)) {
      const label = String(attr.label ?? "").toLowerCase();
      const code = String(attr.code ?? "").toLowerCase();
      if (/tagli|size|misur|numer|scarpett|scapett/i.test(`${code} ${label}`)) {
        const opts = Array.isArray(attr.options) ? (attr.options as Record<string, unknown>[]) : [];
        for (const opt of opts) {
          const optLabel = String(opt.label ?? "").trim();
          if (!optLabel) continue;
          totalOpts += 1;
          const prods = Array.isArray(opt.products) ? opt.products : [];
          if (prods.length > 0) {
            rawSizes.push(optLabel.replace(",", "."));
          }
        }
        if (totalOpts > 0) break;
      }
    }
  }

  let inStock: boolean | null = totalOpts >= 1 ? rawSizes.length > 0 : ld.in_stock;
  if (inStock === null && /class=["'][^"']*stock\s+unavailable/i.test(html)) {
    inStock = false;
  }
  return {
    verified: price !== null || inStock !== null || totalOpts >= 1,
    authoritative_sizes: totalOpts >= 1,
    in_stock: inStock,
    price,
    original_price: origPrice,
    sizes: normalizeSizes(rawSizes, { storeId: "oliunid" }),
    source: "edge_oliunid",
  };
}

export function parseMisterRunningHtml(html: string, _url: string, storeId = "misterrunning"): LiveParseResult {
  const ld = extractJsonLdPriceAndStock(html);
  let price = ld.price;
  if (price === null) {
    const itemPropM = html.match(/itemprop=["']price["'][^>]*content=["']([0-9.,]+)["']/i) ??
      html.match(/content=["']([0-9.,]+)["'][^>]*itemprop=["']price["']/i) ??
      html.match(/class=["'][^"']*(?:price\s+offer|product-price[^"']*)["'][^>]*>([\s\S]{0,120}?)<\//i);
    if (itemPropM) {
      price = parsePriceValue(stripTags(itemPropM[1]));
    }
  }
  let origPrice: number | null = null;
  if (price !== null) {
    const oldM = html.match(/class=["'][^"']*(?:first_price|price_listino|old-price)[^"']*["'][^>]*>([\s\S]{0,120}?)<\//i);
    if (oldM) {
      const cleanedOld = stripTags(oldM[1]);
      const euroM = cleanedOld.match(/(\d+(?:[.,]\d{1,2})?)/);
      const cand = parsePriceValue(euroM ? euroM[1] : cleanedOld);
      if (cand !== null && cand > price) origPrice = cand;
    }
  }

  const allOpts = html.match(/class=["'][^"']*\bopt\b[^"']*["']/gi) ?? [];
  const rawSizes: string[] = [];
  const onRegex = /<[^>]*class=["'][^"']*\bopt\b[^"']*\bopt_on\b[^"']*["'][^>]*>([\s\S]*?)<\/(?:div|li|span|a|button)>/gi;
  let m: RegExpExecArray | null;
  while ((m = onRegex.exec(html)) !== null) {
    const euM = m[0].match(/data-eu=["']([^"']+)["']/i);
    if (euM && euM[1].trim()) {
      rawSizes.push(euM[1].trim());
      continue;
    }
    const colM = m[1].match(/class=["'][^"']*col1[^"']*["'][^>]*>([\s\S]*?)(?:<\/span>|$)/i);
    if (colM && colM[1].trim()) {
      rawSizes.push(stripTags(colM[1]));
    }
  }

  const inStock = allOpts.length >= 1 ? rawSizes.length > 0 : ld.in_stock;
  return {
    verified: price !== null || allOpts.length >= 1 || ld.in_stock !== null,
    authoritative_sizes: allOpts.length >= 1,
    in_stock: inStock,
    price,
    original_price: origPrice,
    sizes: normalizeSizes(rawSizes, { storeId }),
    source: storeId === "mistertennis" ? "edge_mistertennis" : "edge_misterrunning",
  };
}

export function extractNikeSelectedProduct(html: string, url: string): {
  price: number | null;
  original_price: number | null;
  style_color: string | null;
  gender: string | null;
  category: string | null;
  sizes_meta: Array<{ label: string; gtins: string[]; active: boolean }>;
  ld_in_stock: boolean | null;
} {
  const ld = extractJsonLdPriceAndStock(html);
  const ndM = html.match(/<script[^>]*id=["']__NEXT_DATA__["'][^>]*>([\s\S]*?)<\/script>/i);
  if (!ndM) {
    return {
      price: ld.price,
      original_price: null,
      style_color: null,
      gender: null,
      category: null,
      sizes_meta: [],
      ld_in_stock: ld.in_stock,
    };
  }
  try {
    const nd = JSON.parse(ndM[1]);
    const sp = nd?.props?.pageProps?.selectedProduct ?? {};
    const prices = sp?.prices ?? {};
    const livePrice = parsePriceValue(prices.currentPrice) ?? ld.price;
    const initPrice = parsePriceValue(prices.initialPrice);
    const origPrice = initPrice !== null && livePrice !== null && initPrice > livePrice ? initPrice : null;

    let styleColor = sp?.styleColor ? String(sp.styleColor).trim() : null;
    if (!styleColor) {
      const mSc = url.match(/\/([A-Z0-9]{5,10}-[A-Z0-9]{2,5})(?:[/?#]|$)/);
      if (mSc) styleColor = mSc[1];
    }

    const genders = Array.isArray(sp?.genders)
      ? sp.genders.map((g: unknown) => String(g).toUpperCase())
      : (sp?.gender ? [String(sp.gender).toUpperCase()] : []);
    const gender = genders.includes("WOMEN") && !genders.includes("MEN") ? "women" : null;

    const ptype = String(sp?.productType ?? "").toLowerCase();
    const category = ptype === "apparel" ? "apparel" : (ptype === "equipment" ? "gear" : (ptype === "footwear" ? "shoes" : null));

    const sizesMeta: Array<{ label: string; gtins: string[]; active: boolean }> = [];
    for (const s of Array.isArray(sp?.sizes) ? sp.sizes : []) {
      if (!s || typeof s !== "object") continue;
      const gtins: string[] = [];
      for (const g of Array.isArray(s.gtins) ? s.gtins : []) {
        if (g && g.gtin) gtins.push(String(g.gtin));
      }
      if (s.gtin) gtins.push(String(s.gtin));
      const label = String(s.localizedLabel ?? s.label ?? "").trim();
      if (label) {
        sizesMeta.push({
          label,
          gtins,
          active: String(s.status ?? "").toUpperCase() === "ACTIVE",
        });
      }
    }

    return {
      price: livePrice,
      original_price: origPrice,
      style_color: styleColor,
      gender,
      category,
      sizes_meta: sizesMeta,
      ld_in_stock: ld.in_stock,
    };
  } catch {
    return {
      price: ld.price,
      original_price: null,
      style_color: null,
      gender: null,
      category: null,
      sizes_meta: [],
      ld_in_stock: ld.in_stock,
    };
  }
}

export function parseNikeWithGtins(
  html: string,
  url: string,
  inStockGtins: Set<string> | null,
): LiveParseResult {
  const meta = extractNikeSelectedProduct(html, url);
  if (meta.sizes_meta.length > 0 && inStockGtins !== null) {
    const activeLabels = meta.sizes_meta
      .filter((s) => s.active && s.gtins.some((g) => inStockGtins.has(g)))
      .map((s) => s.label);
    const norm = normalizeSizes(activeLabels, {
      storeId: "nike",
      gender: meta.gender,
      category: meta.category,
    });
    return {
      verified: true,
      authoritative_sizes: true,
      in_stock: norm.length > 0,
      price: meta.price,
      original_price: meta.original_price,
      sizes: norm,
      source: "edge_nike",
    };
  }
  if (meta.price === null && meta.ld_in_stock === null) {
    return {
      verified: false,
      authoritative_sizes: false,
      in_stock: null,
      price: null,
      original_price: null,
      sizes: [],
      source: "edge_nike",
      reason: "no_structured_signal",
    };
  }
  return {
    verified: true,
    authoritative_sizes: false,
    in_stock: meta.ld_in_stock,
    price: meta.price,
    original_price: meta.original_price,
    sizes: [],
    source: "edge_nike_price",
  };
}

export function parseGenericJsonLdHtml(html: string, _url: string, source = "edge_jsonld"): LiveParseResult {
  const ld = extractJsonLdPriceAndStock(html);
  if (ld.price === null && ld.in_stock === null) {
    return {
      verified: false,
      authoritative_sizes: false,
      in_stock: null,
      price: null,
      original_price: null,
      sizes: [],
      source,
      reason: "no_structured_signal",
    };
  }
  return {
    verified: true,
    authoritative_sizes: false,
    in_stock: ld.in_stock,
    price: ld.price,
    original_price: null,
    sizes: [],
    source,
  };
}
