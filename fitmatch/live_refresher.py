"""
FitMatch Live Offer Refresher
=============================
Provides real-time, single-offer verification and refresh used in two places:
1. On-Demand Product Detail Live Refresh (`POST /api/products/live-refresh`):
   When a user opens a product whose offers are older than `max_age_hours` (default 12h),
   refreshes only those few offers concurrently within a strict latency budget (~6.5s).
2. Nightly Stale-Offer Rotation (`refresh_stale_offers_for_store`):
   Called by the GitHub Actions Matrix pipeline to systematically re-verify the oldest
   existing DB offers for each store (updating live price, RRP, sizes, stock/404, and
   `price_history`) so 100% of the catalog stays fresh without DB bloat.
"""

from __future__ import annotations

import json
import logging
import os
import re
import threading
import time
import urllib.parse
from concurrent.futures import ThreadPoolExecutor, as_completed
from datetime import datetime, timezone
from typing import Any, Dict, List, Optional, Tuple

from bs4 import BeautifulSoup
from curl_cffi import requests as cffi_requests

from fitmatch.models import (
    STORE_SHIPPING_RULES,
    calculate_shipping_cost,
    clean_image_url,
    compact_offer_gallery,
    extract_variant_title,
    normalize_sizes,
)
from fitmatch.scrapers.base import BaseScraper
from fitmatch.scrapers.registry import ScraperRegistry
from fitmatch.supabase_client import SupabaseClient

logger = logging.getLogger("fitmatch.live_refresher")


def _is_homepage_redirect(final_url: str) -> bool:
    """Detect redirects to a merchant's root/locale homepage (discontinued PDP)."""
    final_clean = (final_url or "").split("?")[0].rstrip("/")
    parsed = urllib.parse.urlparse(final_clean)
    return parsed.path.strip("/").lower() in {"", "it", "it-it", "it/it", "eu_it"}


def _is_category_redirect(orig_url: str, final_url: str) -> bool:
    """Detect discontinued PDPs that 301-redirect to a category/collection listing (e.g. Alltricks `/P-...` -> `/C-...`)."""
    orig_path = urllib.parse.urlparse((orig_url or "").split("?")[0]).path
    final_path = urllib.parse.urlparse((final_url or "").split("?")[0]).path
    if "/P-" in orig_path and "/C-" in final_path and "/P-" not in final_path:
        return True
    if "/products/" in orig_path.lower() and "/collections/" in final_path.lower() and "/products/" not in final_path.lower():
        return True
    return False

# Stores whose HTML PDPs are routinely WAF-blocked on datacenter IPs, or whose
# search APIs return complete, real-time price/size/stock payloads much faster than HTML.
SEARCH_FIRST_STORES = {"nencini", "decathlon", "adidas", "sportler", "deporvillage"}

# Stores that support fast JSON/API PDP endpoints (.js, DC API, GraphQL) without needing
# a separate HTML dead-link pre-check.
API_PDP_STORES = {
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
    "tradeinn",
    "puma",
}

_SHOPIFY_STORES = {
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
}

_SOFT_404_MARKERS = (
    "pagina non trovata",
    "page not found",
    "prodotto non trovato",
    "prodotto non disponibile",
    "articolo non disponibile",
    "product not found",
    "404",
)


def parse_iso_datetime(raw: Any) -> Optional[datetime]:
    """Parse an ISO-8601 timestamp string into a UTC-aware datetime."""
    if not raw or not isinstance(raw, str):
        return None
    s = raw.strip()
    if not s:
        return None
    if s.endswith("Z"):
        s = s[:-1] + "+00:00"
    try:
        dt = datetime.fromisoformat(s)
        if dt.tzinfo is None:
            dt = dt.replace(tzinfo=timezone.utc)
        return dt.astimezone(timezone.utc)
    except ValueError:
        # Handle Postgres space-separated timestamps or odd fractional second lengths
        try:
            s_norm = re.sub(r"\.(\d{6})\d+", r".\1", s.replace(" ", "T"))
            dt = datetime.fromisoformat(s_norm)
            if dt.tzinfo is None:
                dt = dt.replace(tzinfo=timezone.utc)
            return dt.astimezone(timezone.utc)
        except ValueError:
            return None


def offer_age_hours(last_checked_at: Any, now: Optional[datetime] = None) -> float:
    """Return offer age in hours; returns inf if timestamp is missing/unparseable."""
    dt = parse_iso_datetime(last_checked_at)
    if dt is None:
        return float("inf")
    ref = now or datetime.now(timezone.utc)
    return max(0.0, (ref - dt).total_seconds() / 3600.0)


def _normalize_url_parts(url: str) -> Tuple[str, str, str]:
    """Return (host_no_www, clean_path, last_segment) for fuzzy URL matching."""
    parsed = urllib.parse.urlparse((url or "").strip())
    host = (parsed.netloc or "").lower()
    if host.startswith("www."):
        host = host[4:]
    path = urllib.parse.unquote(parsed.path or "").strip("/").lower()
    parts = [p for p in path.split("/") if p]
    last_seg = parts[-1] if parts else ""
    last_seg_clean = re.sub(r"\.(html?|php|aspx)$", "", last_seg)
    return host, path, last_seg_clean


def urls_match(url_a: str, url_b: str) -> bool:
    """Determine if two merchant URLs refer to the same product page."""
    if not url_a or not url_b:
        return False
    host_a, path_a, seg_a = _normalize_url_parts(url_a)
    host_b, path_b, seg_b = _normalize_url_parts(url_b)
    if host_a and host_b and host_a != host_b:
        return False
    if path_a and path_a == path_b:
        return True
    if seg_a and seg_b and len(seg_a) >= 6 and seg_a == seg_b:
        return True
    # Match trailing numeric product IDs (e.g. Decathlon /p/.../8842123, Tradeinn /138838888/p, Nencini IDs)
    ids_a = re.findall(r"(?<![a-z0-9])(\d{6,12})(?![a-z0-9])", path_a)
    ids_b = re.findall(r"(?<![a-z0-9])(\d{6,12})(?![a-z0-9])", path_b)
    if ids_a and ids_b and ids_a[-1] == ids_b[-1]:
        return True
    # Match Adidas/Nike style codes like JI1234 or DV3853-001
    code_a = re.search(r"\b([a-z]{2}\d{4}(?:-[a-z0-9]{2,4})?)\b", path_a)
    code_b = re.search(r"\b([a-z]{2}\d{4}(?:-[a-z0-9]{2,4})?)\b", path_b)
    if code_a and code_b and code_a.group(1) == code_b.group(1):
        return True
    return False


def _build_search_query(raw_title: str) -> str:
    """Create a clean, focused merchant search query from an offer's raw_title."""
    cleaned = re.sub(r"\[[^\]]*\]", " ", raw_title or "")
    cleaned = re.sub(r"[^\w\s\.\-\/]", " ", cleaned)
    tokens = [t for t in cleaned.split() if len(t) >= 2]
    return " ".join(tokens[:7]).strip()


def _is_price_sane(new_price: Optional[float], old_price: Optional[float]) -> bool:
    """Guard against parsing glitches (0 EUR, currency bugs, or wrong accessory prices)."""
    if new_price is None or new_price < 2.0 or new_price > 15000.0:
        return False
    if old_price and old_price >= 2.0:
        ratio = new_price / old_price
        if ratio < 0.15 or ratio > 5.0:
            return False
    return True


def _compute_discount_pct(price: Optional[float], original_price: Optional[float]) -> Optional[float]:
    if not price or not original_price or original_price <= price:
        return None
    return round((1.0 - (price / original_price)) * 100.0, 1)


def _parse_json_list(val: Any) -> List[str]:
    if isinstance(val, list):
        return [str(x) for x in val if x]
    if isinstance(val, str) and val.strip():
        try:
            parsed = json.loads(val)
            if isinstance(parsed, list):
                return [str(x) for x in parsed if x]
        except Exception:
            return []
    return []


def _parse_solebox_pdp(html: str, title: str, url: str) -> Dict[str, Any]:
    """Extract live sizes, price, RRP, stock, and gallery from Solebox Angular SSR HTML."""
    soup = BeautifulSoup(html, "html.parser")
    ld_ps = BaseScraper.extract_jsonld_price_and_stock(soup)
    price = ld_ps.get("price")
    orig_price: Optional[float] = None
    for sel in (
        "[class*='old-price']",
        "[class*='strike']",
        "[class*='regular-price']",
        "del",
        "s",
    ):
        el = soup.select_one(sel)
        if not el:
            continue
        cand_orig = BaseScraper.parse_price(el.get_text(" ", strip=True))
        if cand_orig and price and cand_orig > price:
            orig_price = cand_orig
            break

    gallery = BaseScraper.extract_jsonld_images(soup, base_url="https://www.solebox.com", limit=8)

    in_stock_raw: List[str] = []
    total_size_buttons = 0
    size_box = soup.find("sni-lib-product-sizes")
    btn_candidates = size_box.find_all("button") if size_box else soup.select("button.size")
    for btn in btn_candidates:
        classes = [str(c).lower() for c in (btn.get("class") or [])]
        if "size-system-name" in classes or "size" not in classes:
            continue
        total_size_buttons += 1
        if "sold-out" in classes or btn.has_attr("disabled") or str(btn.get("aria-disabled") or "").lower() == "true":
            continue
        name_el = btn.select_one(".size-name")
        tok = (name_el.get_text(" ", strip=True) if name_el else btn.get_text(" ", strip=True)).strip()
        if tok:
            in_stock_raw.append(tok)

    sizes = normalize_sizes(in_stock_raw) if in_stock_raw else []
    if total_size_buttons >= 1:
        in_stock: Optional[bool] = len(in_stock_raw) > 0
    else:
        in_stock = ld_ps.get("in_stock")

    return {
        "verified": True,
        "source": "pdp_solebox",
        "price": price,
        "original_price": orig_price,
        "sizes": sizes,
        "gallery_images": gallery,
        "in_stock": in_stock,
    }


def _parse_bstn_pdp(html: str, title: str, url: str) -> Dict[str, Any]:
    """Extract live sizes, price, RRP, stock, and gallery from BSTN Next.js __NEXT_DATA__."""
    soup = BeautifulSoup(html, "html.parser")
    ld_ps = BaseScraper.extract_jsonld_price_and_stock(soup)
    gallery = BaseScraper.extract_jsonld_images(soup, base_url="https://www.bstn.com", limit=8)

    price = ld_ps.get("price")
    orig_price: Optional[float] = None
    in_stock: Optional[bool] = ld_ps.get("in_stock")
    in_stock_raw: List[str] = []
    total_options = 0

    nd_tag = soup.find("script", id="__NEXT_DATA__")
    if nd_tag and nd_tag.string:
        try:
            nd = json.loads(nd_tag.string)
            pd = (
                nd.get("props", {})
                .get("pageProps", {})
                .get("productDetails", {})
                .get("productDetails", {})
            )
            if isinstance(pd, dict) and pd:
                pr = pd.get("price_range") or {}
                tier = pr.get("maximum_price") or pr.get("minimum_price") or {}
                fp = (tier.get("final_price") or {}).get("value")
                rp = (tier.get("regular_price") or {}).get("value")
                if fp is not None:
                    price = round(float(fp), 2)
                if rp is not None and price is not None and float(rp) > price:
                    orig_price = round(float(rp), 2)

                opts = [o for o in (pd.get("configurable_options") or []) if isinstance(o, dict)]
                def _opt_lbl(o: Dict[str, Any]) -> str:
                    return str(o.get("label") or "").strip().lower()
                def _is_secondary_sys(lbl: str) -> bool:
                    return bool(re.search(r"\b(?:uk|us|cm|jp|mondo)\b", lbl, re.I))
                chosen_opt = (
                    next((o for o in opts if re.search(r"\beu\b", _opt_lbl(o), re.I)), None)
                    or next(
                        (
                            o for o in opts
                            if ("taglia" in _opt_lbl(o) or "size" in _opt_lbl(o) or "misur" in _opt_lbl(o))
                            and not _is_secondary_sys(_opt_lbl(o))
                        ),
                        None,
                    )
                    or next((o for o in opts if _opt_lbl(o) and not _is_secondary_sys(_opt_lbl(o))), None)
                    or (opts[0] if opts else None)
                )
                if chosen_opt is not None:
                    c_lbl = _opt_lbl(chosen_opt)
                    prefix = "UK " if re.search(r"\buk\b", c_lbl) else ("US " if re.search(r"\bus\b", c_lbl) else "")
                    for val in (chosen_opt.get("values") or []):
                        if not isinstance(val, dict):
                            continue
                        label = str(val.get("label") or "").strip()
                        if not label:
                            continue
                        total_options += 1
                        stock_obj = val.get("stock") or {}
                        qty = stock_obj.get("qty_in_stock")
                        is_avail = (float(qty) > 0) if qty is not None else bool(val.get("in_stock", False))
                        if is_avail:
                            cleaned_lbl = label if "/" in label else label.replace(",", ".")
                            in_stock_raw.append(f"{prefix}{cleaned_lbl}")

                if total_options >= 1:
                    in_stock = len(in_stock_raw) > 0
                elif pd.get("qty_in_stock") is not None and in_stock is None:
                    in_stock = float(pd["qty_in_stock"]) > 0

                gal_raw = [
                    str(g.get("url") or g.get("full") or g)
                    for g in (pd.get("gallery_images") or [])
                    if isinstance(g, (dict, str))
                ]
                if gal_raw:
                    cleaned_gal = [clean_image_url(u) for u in gal_raw]
                    merged_gal = [u for u in cleaned_gal if u]
                    if merged_gal:
                        gallery = merged_gal[:8]
        except Exception as exc:
            logger.debug(f"[LiveRefresher] BSTN __NEXT_DATA__ parse warning: {exc}")

    sizes = normalize_sizes(in_stock_raw) if in_stock_raw else []
    return {
        "verified": True,
        "source": "pdp_bstn",
        "price": price,
        "original_price": orig_price,
        "sizes": sizes,
        "gallery_images": gallery,
        "in_stock": in_stock,
    }


class LiveOfferRefresher:
    """Refresh live price, stock, sizes, and gallery for specific FitMatch offers."""

    _instance: Optional["LiveOfferRefresher"] = None
    _instance_lock = threading.Lock()

    def __init__(
        self,
        supabase: Optional[SupabaseClient] = None,
        scrapers_by_store: Optional[Dict[str, BaseScraper]] = None,
        cooldown_seconds: int = 900,
        request_timeout: int = 6,
    ):
        self.sb = supabase or SupabaseClient()
        self.cooldown_seconds = cooldown_seconds
        self.request_timeout = request_timeout
        self._scrapers_by_store: Optional[Dict[str, BaseScraper]] = scrapers_by_store
        self._scraper_init_lock = threading.Lock()
        self._cooldown_lock = threading.Lock()
        self._product_cooldowns: Dict[str, float] = {}

    @classmethod
    def get_instance(cls, supabase: Optional[SupabaseClient] = None) -> "LiveOfferRefresher":
        with cls._instance_lock:
            if cls._instance is None:
                cls._instance = cls(supabase=supabase)
            return cls._instance

    def _get_scraper(self, store_id: str) -> Optional[BaseScraper]:
        sid = (store_id or "").lower().strip()
        if not sid:
            return None
        if self._scrapers_by_store is None:
            with self._scraper_init_lock:
                if self._scrapers_by_store is None:
                    reg = ScraperRegistry()
                    mapping: Dict[str, BaseScraper] = {}
                    for sc in reg.scrapers:
                        sc.timeout = min(getattr(sc, "timeout", 12), self.request_timeout)
                        mapping[sc.store_id.lower()] = sc
                    self._scrapers_by_store = mapping
        return self._scrapers_by_store.get(sid)

    def _is_on_cooldown(self, product_id: str) -> bool:
        now = time.monotonic()
        with self._cooldown_lock:
            ts = self._product_cooldowns.get(product_id)
            return ts is not None and (now - ts) < self.cooldown_seconds

    def _mark_cooldown(self, product_id: str) -> None:
        now = time.monotonic()
        with self._cooldown_lock:
            self._product_cooldowns[product_id] = now
            # Bound memory footprint on Render Free (512 MB RAM)
            if len(self._product_cooldowns) > 2000:
                cutoff = now - self.cooldown_seconds
                self._product_cooldowns = {
                    k: v for k, v in self._product_cooldowns.items() if v > cutoff
                }

    def _probe_http_status(self, url: str, store_id: str) -> Dict[str, Any]:
        """Lightweight GET probe to detect genuine 404/410/homepage-redirect/soft-404."""
        headers = {
            "User-Agent": (
                "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) "
                "AppleWebKit/537.36 (KHTML, like Gecko) Chrome/124.0.0.0 Safari/537.36"
            ),
            "Accept-Language": "it-IT,it;q=0.9,en-US;q=0.8,en;q=0.7",
        }
        target_url = url
        is_shopify_js = store_id in _SHOPIFY_STORES and "/products/" in url
        if is_shopify_js:
            target_url = f"{url.split('?')[0]}.js?country=IT"

        try:
            resp = cffi_requests.get(
                target_url,
                headers=headers,
                impersonate="chrome",
                timeout=self.request_timeout,
                allow_redirects=True,
            )
        except Exception as e:
            return {"state": "error", "error": str(e)}

        if resp.status_code in (404, 410):
            return {"state": "dead", "reason": f"http_{resp.status_code}", "status": resp.status_code}
        if not is_shopify_js and _is_homepage_redirect(str(resp.url)):
            return {"state": "dead", "reason": "redirected_to_homepage", "status": resp.status_code}
        if not is_shopify_js and _is_category_redirect(url, str(resp.url)):
            return {"state": "dead", "reason": "redirected_to_category", "status": resp.status_code}
        if resp.status_code in (403, 429) or resp.status_code >= 500:
            return {"state": "blocked", "status": resp.status_code}
        if resp.status_code == 200 and not is_shopify_js and resp.text:
            try:
                soup = BeautifulSoup(resp.text[:15000], "html.parser")
                bits = []
                if soup.title:
                    bits.append(soup.title.get_text(" ", strip=True).lower())
                h1 = soup.find("h1")
                if h1:
                    bits.append(h1.get_text(" ", strip=True).lower())
                heading = " ".join(bits)
                if any(m in heading for m in _SOFT_404_MARKERS):
                    return {"state": "dead", "reason": "soft_404_heading", "status": 200}
            except Exception:
                pass
        return {"state": "ok", "status": resp.status_code}

    def _refresh_via_search_api(self, scraper: BaseScraper, offer_row: Dict[str, Any]) -> Dict[str, Any]:
        """Match an existing offer against live search API results by URL/slug/ID."""
        raw_title = (offer_row.get("raw_title") or "").strip()
        offer_url = (offer_row.get("product_url") or "").strip()
        query = _build_search_query(raw_title)
        if not query:
            return {"verified": False, "reason": "empty_query", "api_ok": False}

        queries_to_try = [query]
        short_tokens = query.split()[:4]
        if len(short_tokens) >= 2:
            short_q = " ".join(short_tokens)
            if short_q != query:
                queries_to_try.append(short_q)

        any_results = 0
        for q in queries_to_try:
            try:
                candidates = scraper.search(q, limit=8) or []
            except Exception as e:
                return {"verified": False, "reason": f"search_error:{e}", "api_ok": False}
            any_results += len(candidates)
            for cand in candidates:
                if urls_match(offer_url, getattr(cand, "url", "") or ""):
                    return {
                        "verified": True,
                        "source": "search_api",
                        "price": getattr(cand, "price", None),
                        "original_price": getattr(cand, "original_price", None),
                        "sizes": list(getattr(cand, "available_sizes", None) or []),
                        "gallery_images": list(getattr(cand, "gallery_images", None) or []),
                        "in_stock": getattr(cand, "in_stock", True),
                    }
        return {
            "verified": False,
            "reason": "search_no_url_match",
            "search_count": any_results,
            "api_ok": any_results > 0,
        }

    def _refresh_via_pdp(self, scraper: BaseScraper, offer_row: Dict[str, Any]) -> Dict[str, Any]:
        """Fetch live details directly from merchant PDP (or JSON product endpoint)."""
        offer_url = (offer_row.get("product_url") or "").strip()
        raw_title = (offer_row.get("raw_title") or "").strip()
        store_id = (offer_row.get("store_id") or "").lower().strip()

        details: Dict[str, Any] = {}
        try:
            details = scraper.fetch_pdp_details(offer_url, title=raw_title) or {}
        except Exception as e:
            logger.debug(f"[LiveRefresher] fetch_pdp_details error ({store_id}): {e}")
            details = {}

        has_signal = (
            details.get("price") is not None
            or details.get("in_stock") is not None
            or bool(details.get("sizes"))
            or bool(details.get("gallery_images"))
        )
        if has_signal:
            return {
                "verified": True,
                "source": "pdp",
                "price": details.get("price"),
                "original_price": details.get("original_price"),
                "sizes": list(details.get("sizes") or []),
                "gallery_images": list(details.get("gallery_images") or []),
                "in_stock": details.get("in_stock"),
            }

        # No structured signal returned — probe HTTP status to distinguish genuine 404/OOS from 403/timeout.
        probe = self._probe_http_status(offer_url, store_id)
        if probe["state"] == "dead":
            return {
                "verified": True,
                "source": "http_probe",
                "in_stock": False,
                "sizes": [],
                "dead_reason": probe.get("reason"),
            }
        if probe["state"] == "ok":
            return {
                "verified": True,
                "source": "http_probe_live",
                "in_stock": None,
            }
        return {"verified": False, "reason": probe.get("state", "error"), "status": probe.get("status")}

    def _refresh_generic_store_offer(self, store_id: str, offer_row: Dict[str, Any]) -> Dict[str, Any]:
        """Live PDP refresh for Awin-feed-only stores (`footpatrol` Shopify `.js?country=IT`, `bstn` JSON-LD HTML)."""
        offer_url = (offer_row.get("product_url") or "").strip()
        raw_title = (offer_row.get("raw_title") or "").strip()
        headers = {
            "User-Agent": (
                "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) "
                "AppleWebKit/537.36 (KHTML, like Gecko) Chrome/124.0.0.0 Safari/537.36"
            ),
            "Accept-Language": "it-IT,it;q=0.9,en-US;q=0.8,en;q=0.7",
        }
        if store_id == "footpatrol" and "/products/" in offer_url:
            base_u = offer_url.split("?")[0].rstrip("/")
            try:
                resp = cffi_requests.get(
                    f"{base_u}.js?country=IT",
                    headers=headers,
                    impersonate="chrome",
                    timeout=self.request_timeout,
                )
            except Exception as e:
                return {"verified": False, "reason": f"error:{e}"}
            if resp.status_code in (404, 410):
                return {"verified": True, "source": "shopify_js", "in_stock": False, "sizes": [], "dead_reason": f"http_{resp.status_code}"}
            if resp.status_code != 200:
                return {"verified": False, "reason": f"http_{resp.status_code}"}
            try:
                pj = resp.json()
                variants = [v for v in (pj.get("variants") or []) if isinstance(v, dict)]
                avail = [v for v in variants if v.get("available") is True]
                in_stock = len(avail) > 0 if variants else None
                winning = min(avail, key=lambda v: float(v.get("price") or 99999999)) if avail else (variants[0] if variants else None)
                price = round(float(winning["price"]) / 100.0, 2) if winning and winning.get("price") else None
                comp = round(float(winning["compare_at_price"]) / 100.0, 2) if winning and winning.get("compare_at_price") else None
                orig = comp if (comp and price and comp > price) else None
                raw_sizes = []
                for v in avail:
                    tok = str(v.get("title") or v.get("option1") or "").strip()
                    if re.match(r"^\d{1,2}(?:[.,]5)?$", tok):
                        try:
                            if 3.5 <= float(tok.replace(",", ".")) <= 14.5:
                                tok = f"UK {tok.replace(',', '.')}"
                        except ValueError:
                            pass
                    if tok:
                        raw_sizes.append(tok)
                sizes = normalize_sizes(raw_sizes)
                gallery = [
                    clean_image_url(f"https:{im}" if isinstance(im, str) and im.startswith("//") else im)
                    for im in (pj.get("images") or [])
                    if isinstance(im, str)
                ]
                return {
                    "verified": True,
                    "source": "shopify_js",
                    "price": price,
                    "original_price": orig,
                    "sizes": sizes,
                    "gallery_images": [g for g in gallery if g][:3],
                    "in_stock": in_stock,
                }
            except Exception as e:
                return {"verified": False, "reason": f"parse_error:{e}"}

        if store_id in {"bstn", "solebox"}:
            try:
                resp = cffi_requests.get(
                    offer_url,
                    headers=headers,
                    impersonate="chrome",
                    timeout=self.request_timeout,
                    allow_redirects=True,
                )
            except Exception as e:
                return {"verified": False, "reason": f"error:{e}"}
            if resp.status_code in (404, 410) or _is_homepage_redirect(str(resp.url)):
                return {"verified": True, "source": "http_probe", "in_stock": False, "sizes": [], "dead_reason": f"http_{resp.status_code}"}
            if resp.status_code != 200:
                return {"verified": False, "reason": f"http_{resp.status_code}"}
            if store_id == "solebox":
                return _parse_solebox_pdp(resp.text, raw_title, str(resp.url))
            return _parse_bstn_pdp(resp.text, raw_title, str(resp.url))
        return {"verified": False, "reason": "no_scraper"}

    def refresh_single_offer(
        self,
        offer_row: Dict[str, Any],
        persist: bool = True,
        rotate_unmatched_search: bool = False,
    ) -> Dict[str, Any]:
        """Verify and refresh a single `store_offers` row against its live merchant source."""
        oid = str(offer_row.get("id") or "")
        sid = str(offer_row.get("store_id") or "").lower().strip()
        url = (offer_row.get("product_url") or "").strip()

        if not oid or not sid or not url.startswith("http"):
            return {"offer_id": oid, "status": "skipped_invalid", "updated": False}

        scraper = self._get_scraper(sid)
        if not scraper:
            if sid in {"footpatrol", "bstn", "solebox"}:
                live = self._refresh_generic_store_offer(sid, offer_row)
            else:
                return {"offer_id": oid, "status": "skipped_no_scraper", "updated": False}
        elif sid in SEARCH_FIRST_STORES:
            live = self._refresh_via_search_api(scraper, offer_row)
            if not live.get("verified") and sid == "deporvillage":
                live = self._refresh_via_pdp(scraper, offer_row)
            elif not live.get("verified") and live.get("api_ok"):
                # Search API itself succeeded, so IP is healthy — probe PDP once for genuine 404/homepage redirect
                probe = self._probe_http_status(url, sid)
                if probe["state"] == "dead":
                    live = {
                        "verified": True,
                        "source": "http_probe",
                        "in_stock": False,
                        "sizes": [],
                        "dead_reason": probe.get("reason"),
                    }
                elif rotate_unmatched_search:
                    # Rotate unmatched offer to back of stale queue without touching price/stock
                    now_iso = datetime.now(timezone.utc).isoformat()
                    if persist:
                        q_id = urllib.parse.quote(oid, safe="")
                        self.sb._request(
                            f"store_offers?id=eq.{q_id}",
                            method="PATCH",
                            data={"last_checked_at": now_iso},
                        )
                    return {
                        "offer_id": oid,
                        "store_id": sid,
                        "status": "rotated_unmatched",
                        "reason": live.get("reason") or "search_no_url_match",
                        "updated": False,
                        "patch": {"last_checked_at": now_iso},
                    }
        else:
            live = self._refresh_via_pdp(scraper, offer_row)
            # If PDP didn't return a live price on stores with fast search APIs, try search fallback
            if (
                (not live.get("verified") or live.get("price") is None)
                and live.get("in_stock") is not False
                and sid in {"misterrunning", "mistertennis", "oliunid", "top4running", "alltricks"}
            ):
                fallback = self._refresh_via_search_api(scraper, offer_row)
                if fallback.get("verified"):
                    if not live.get("verified"):
                        live = fallback
                    else:
                        if fallback.get("price") is not None:
                            live["price"] = fallback["price"]
                        if fallback.get("original_price") is not None and live.get("original_price") is None:
                            live["original_price"] = fallback["original_price"]
                        if fallback.get("sizes") and not live.get("sizes"):
                            live["sizes"] = fallback["sizes"]

        if not live.get("verified"):
            return {
                "offer_id": oid,
                "store_id": sid,
                "status": "error",
                "reason": live.get("reason") or "unverified",
                "updated": False,
            }

        now_iso = datetime.now(timezone.utc).isoformat()
        old_price = float(offer_row["current_price"]) if offer_row.get("current_price") is not None else None
        old_orig = float(offer_row["original_price"]) if offer_row.get("original_price") is not None else None
        old_in_stock = offer_row.get("in_stock", True)
        old_sizes = _parse_json_list(offer_row.get("available_sizes"))
        old_gallery = _parse_json_list(offer_row.get("gallery_images"))

        patch: Dict[str, Any] = {"last_checked_at": now_iso}
        price_changed = False
        marked_oos = False

        # 1. Stock status
        live_in_stock = live.get("in_stock")
        if live_in_stock is False:
            patch["in_stock"] = False
            patch["available_sizes"] = []
            marked_oos = bool(old_in_stock is not False)
        elif live_in_stock is True and old_in_stock is False:
            patch["in_stock"] = True

        # 2. Live price & original_price
        live_price = live.get("price")
        live_orig = live.get("original_price")
        resolved_price = old_price
        if live_price is not None and _is_price_sane(float(live_price), old_price):
            new_p = round(float(live_price), 2)
            resolved_price = new_p
            if old_price is None or abs(new_p - old_price) > 0.01:
                patch["current_price"] = new_p
                price_changed = True

            # Preserve existing original_price if still valid and live source didn't expose RRP
            resolved_orig: Optional[float] = None
            if live_orig is not None and float(live_orig) > new_p:
                resolved_orig = round(float(live_orig), 2)
            elif live_orig is None and old_orig is not None and old_orig > new_p:
                # Only keep old RRP when live source might simply not expose compare_at_price
                if sid not in _SHOPIFY_STORES and sid != "tradeinn":
                    resolved_orig = round(old_orig, 2)

            new_disc = _compute_discount_pct(new_p, resolved_orig)
            if resolved_orig != old_orig:
                patch["original_price"] = resolved_orig
            if new_disc != offer_row.get("discount_pct"):
                patch["discount_pct"] = new_disc
        elif live_orig is not None and resolved_price and float(live_orig) > resolved_price:
            rounded_orig = round(float(live_orig), 2)
            if old_orig is None or abs(rounded_orig - old_orig) > 0.01:
                patch["original_price"] = rounded_orig
                patch["discount_pct"] = _compute_discount_pct(resolved_price, rounded_orig)

        # 3. Sizes (only overwrite when non-empty and in_stock != False)
        live_sizes = live.get("sizes") or []
        if live_in_stock is not False and live_sizes:
            if sorted(live_sizes) != sorted(old_sizes):
                patch["available_sizes"] = live_sizes

        # 4. Gallery (only upgrade when richer; cap to 3 URLs & avoid single duplicate of image_url)
        live_gallery = compact_offer_gallery(live.get("gallery_images") or [], offer_row.get("image_url"))
        if live_gallery and (len(live_gallery) > len(old_gallery) or len(old_gallery) > 3):
            patch["gallery_images"] = live_gallery

        persisted = True
        if persist:
            q_id = urllib.parse.quote(oid, safe="")
            res = self.sb._request(f"store_offers?id=eq.{q_id}", method="PATCH", data=patch)
            persisted = res.get("status") in (200, 204)
            if persisted and price_changed and resolved_price is not None:
                try:
                    self.sb.record_price_history(oid, resolved_price)
                except Exception as e:
                    logger.debug(f"[LiveRefresher] price_history write failed for {oid}: {e}")

        merged = dict(offer_row)
        merged.update(patch)
        return {
            "offer_id": oid,
            "store_id": sid,
            "status": "ok" if persisted else "db_error",
            "source": live.get("source"),
            "updated": persisted,
            "price_changed": price_changed,
            "old_price": old_price,
            "new_price": resolved_price,
            "marked_oos": marked_oos,
            "merged_row": merged,
            "patch": patch,
        }

    @staticmethod
    def _format_offer_for_api(row: Dict[str, Any]) -> Dict[str, Any]:
        """Format a `store_offers` row into the exact JSON schema decoded by iOS `Offer`."""
        sid = (row.get("store_id") or "").lower().strip()
        rule = STORE_SHIPPING_RULES.get(
            sid, {"standard": 4.90, "free_threshold": 50.0, "courier": "Corriere Espresso"}
        )
        price = float(row.get("current_price") or 0.0)
        cost = calculate_shipping_cost(price, rule)
        is_free = cost == 0.0
        img_url = clean_image_url(row.get("image_url"))
        raw_gallery = _parse_json_list(row.get("gallery_images"))
        gallery: List[str] = []
        if img_url:
            gallery.append(img_url)
        for u in raw_gallery:
            cu = clean_image_url(u)
            if cu and cu not in gallery:
                gallery.append(cu)
        sizes = normalize_sizes(_parse_json_list(row.get("available_sizes")))
        raw_title = (row.get("raw_title") or "").strip()
        orig_p = float(row["original_price"]) if row.get("original_price") is not None else None
        disc_p = float(row["discount_pct"]) if row.get("discount_pct") is not None else _compute_discount_pct(price, orig_p)

        return {
            "store_id": row.get("store_id") or "",
            "store_name": row.get("store_name") or sid,
            "product_id": row.get("product_id"),
            "title": raw_title,
            "raw_title": raw_title,
            "variant_name": extract_variant_title(raw_title),
            "price": round(price, 2),
            "current_price": round(price, 2),
            "original_price": round(orig_p, 2) if orig_p is not None else None,
            "discount_pct": round(disc_p, 1) if disc_p is not None else None,
            "url": row.get("product_url") or "",
            "product_url": row.get("product_url") or "",
            "image_url": img_url,
            "gallery_images": gallery[:8] if gallery else None,
            "available_sizes": sizes,
            "in_stock": row.get("in_stock", True),
            "shipping_cost": cost,
            "total_price": round(price + cost, 2),
            "is_free_shipping": is_free,
            "shipping_label": "Spedizione Gratuita" if is_free else f"+{cost:.2f} € sped.",
            "free_shipping_threshold": rule["free_threshold"],
            "courier": rule["courier"],
            "last_checked_at": row.get("last_checked_at"),
        }

    def refresh_product_offers(
        self,
        product_id: str,
        preferred_offer_url: Optional[str] = None,
        max_age_hours: float = 12.0,
        max_offers: int = 8,
        timeout_seconds: float = 6.5,
        force: bool = False,
    ) -> Dict[str, Any]:
        """On-demand live refresh for all stale offers belonging to `product_id`."""
        started = time.monotonic()
        clean_pid = (product_id or "").strip()
        if not clean_pid:
            return {
                "product_id": "",
                "refreshed_count": 0,
                "checked_count": 0,
                "price_changes": 0,
                "marked_oos": 0,
                "skipped_reason": "empty_product_id",
                "elapsed_ms": 0,
                "offers": [],
            }

        q_pid = urllib.parse.quote(clean_pid, safe="")
        res = self.sb._request(
            f"store_offers?product_id=eq.{q_pid}"
            f"&select=id,product_id,store_id,store_name,raw_title,current_price,original_price,"
            f"discount_pct,product_url,image_url,gallery_images,available_sizes,in_stock,last_checked_at"
            f"&limit=60"
        )
        rows: List[Dict[str, Any]] = [
            r for r in (res.get("data") or []) if isinstance(r, dict) and r.get("in_stock") is not False
        ]
        if not rows:
            return {
                "product_id": clean_pid,
                "refreshed_count": 0,
                "checked_count": 0,
                "price_changes": 0,
                "marked_oos": 0,
                "skipped_reason": "not_found",
                "elapsed_ms": int((time.monotonic() - started) * 1000),
                "offers": [],
            }

        now = datetime.now(timezone.utc)
        pref_clean = (preferred_offer_url or "").strip()

        def _priority_key(r: Dict[str, Any]) -> Tuple[int, float]:
            is_pref = 0 if (pref_clean and urls_match(pref_clean, r.get("product_url") or "")) else 1
            return (is_pref, float(r.get("current_price") or 99999.0))

        rows_sorted = sorted(rows, key=_priority_key)
        stale_targets = [
            r for r in rows_sorted
            if force or offer_age_hours(r.get("last_checked_at"), now=now) >= max_age_hours
        ][: max(1, min(max_offers, 12))]

        if not stale_targets:
            return self._build_product_response(
                product_id=clean_pid,
                rows=rows_sorted,
                refreshed_count=0,
                checked_count=0,
                price_changes=0,
                marked_oos=0,
                skipped_reason="fresh",
                started=started,
            )

        if not force and self._is_on_cooldown(clean_pid):
            return self._build_product_response(
                product_id=clean_pid,
                rows=rows_sorted,
                refreshed_count=0,
                checked_count=0,
                price_changes=0,
                marked_oos=0,
                skipped_reason="cooldown",
                started=started,
            )

        # Mark cooldown upfront to coalesce concurrent opens of the same product
        self._mark_cooldown(clean_pid)

        merged_by_id: Dict[str, Dict[str, Any]] = {str(r["id"]): dict(r) for r in rows_sorted}
        refreshed_count = 0
        checked_count = 0
        price_changes = 0
        marked_oos = 0

        executor = ThreadPoolExecutor(max_workers=min(len(stale_targets), 6))
        futures = {
            executor.submit(self.refresh_single_offer, row, True): row
            for row in stale_targets
        }
        try:
            for fut in as_completed(futures, timeout=timeout_seconds):
                checked_count += 1
                try:
                    outcome = fut.result()
                    if outcome.get("updated") and outcome.get("merged_row"):
                        oid = str(outcome["offer_id"])
                        merged_by_id[oid] = outcome["merged_row"]
                        refreshed_count += 1
                        if outcome.get("price_changed"):
                            price_changes += 1
                        if outcome.get("marked_oos"):
                            marked_oos += 1
                except Exception as e:
                    logger.debug(f"[LiveRefresher] offer future error: {e}")
        except TimeoutError:
            logger.info(
                f"[LiveRefresher] Product '{clean_pid}' hit {timeout_seconds}s budget "
                f"({refreshed_count}/{len(stale_targets)} refreshed)."
            )
            for fut in futures:
                if not fut.done():
                    fut.cancel()
        finally:
            executor.shutdown(wait=False, cancel_futures=True)

        final_rows = list(merged_by_id.values())
        return self._build_product_response(
            product_id=clean_pid,
            rows=final_rows,
            refreshed_count=refreshed_count,
            checked_count=checked_count,
            price_changes=price_changes,
            marked_oos=marked_oos,
            skipped_reason=None,
            started=started,
        )

    def _build_product_response(
        self,
        product_id: str,
        rows: List[Dict[str, Any]],
        refreshed_count: int,
        checked_count: int,
        price_changes: int,
        marked_oos: int,
        skipped_reason: Optional[str],
        started: float,
    ) -> Dict[str, Any]:
        formatted = [self._format_offer_for_api(r) for r in rows]
        # In-stock offers sorted by price first, then out-of-stock offers
        formatted.sort(key=lambda o: (0 if o.get("in_stock", True) else 1, float(o.get("price") or 99999.0)))
        active_prices = [float(o["price"]) for o in formatted if o.get("in_stock", True) and (o.get("price") or 0) > 0]
        best_price = min(active_prices) if active_prices else None
        highest_price = max(active_prices) if active_prices else None
        savings = round(highest_price - best_price, 2) if (best_price and highest_price and len(active_prices) > 1) else 0.0

        return {
            "product_id": product_id,
            "refreshed_count": refreshed_count,
            "checked_count": checked_count,
            "price_changes": price_changes,
            "marked_oos": marked_oos,
            "skipped_reason": skipped_reason,
            "elapsed_ms": int((time.monotonic() - started) * 1000),
            "best_price": best_price,
            "highest_price": highest_price,
            "cross_store_savings": savings,
            "offers": formatted,
        }

    def refresh_stale_offers_for_store(
        self,
        store_id: str,
        limit: int = 250,
        min_age_hours: float = 24.0,
        max_workers: int = 6,
        circuit_breaker_threshold: int = 12,
    ) -> Dict[str, Any]:
        """
        Rotate through the oldest active DB offers for `store_id`, refreshing their live
        price, stock/OOS, sizes, and `last_checked_at` so the entire store catalog stays fresh.
        """
        started = time.monotonic()
        sid = (store_id or "").lower().strip()
        if not sid or limit <= 0:
            return {
                "store_id": sid,
                "candidates": 0,
                "checked": 0,
                "updated": 0,
                "price_changes": 0,
                "marked_oos": 0,
                "errors": 0,
                "circuit_broken": False,
                "elapsed_s": 0.0,
            }

        q_sid = urllib.parse.quote(sid, safe="")
        pipeline_secret = (os.environ.get("PIPELINE_ADMIN_SECRET") or "").strip()
        res: Any = None
        if len(pipeline_secret) >= 16:
            res = self.sb._request(
                "rpc/pipeline_get_stale_offers",
                method="POST",
                data={
                    "p_secret": pipeline_secret,
                    "p_store_id": sid,
                    "p_limit": int(limit),
                    "p_offset": 0,
                },
                timeout=25,
            )
            if not isinstance(res, dict) or res.get("status", 500) >= 400 or not isinstance(res.get("data"), list):
                logger.warning(
                    f"[LiveRefresher] pipeline_get_stale_offers RPC fallback for '{sid}': "
                    f"status={res.get('status') if isinstance(res, dict) else 'invalid'} "
                    f"err={res.get('error') if isinstance(res, dict) else res}"
                )
                res = None

        if res is None:
            res = self.sb._request(
                f"store_offers?store_id=eq.{q_sid}&in_stock=is.true"
                f"&select=id,product_id,store_id,store_name,raw_title,current_price,original_price,"
                f"discount_pct,product_url,image_url,gallery_images,available_sizes,in_stock,last_checked_at"
                f"&order=last_checked_at.asc.nullsfirst,id.asc&limit={limit}"
            )

        if not isinstance(res, dict) or res.get("status", 200) >= 400 or res.get("error"):
            err_msg = (
                res.get("error") or f"http_{res.get('status')}"
                if isinstance(res, dict)
                else "invalid_response"
            )
            logger.error(f"[LiveRefresher] Failed to query stale offers for '{sid}': {err_msg}")
            return {
                "store_id": sid,
                "candidates": 0,
                "checked": 0,
                "updated": 0,
                "price_changes": 0,
                "marked_oos": 0,
                "errors": 1,
                "circuit_broken": False,
                "query_error": str(err_msg),
                "elapsed_s": round(time.monotonic() - started, 2),
            }

        raw_data = res.get("data")
        rows = [r for r in raw_data if isinstance(r, dict)] if isinstance(raw_data, list) else []
        now = datetime.now(timezone.utc)
        candidates = [
            r for r in rows
            if offer_age_hours(r.get("last_checked_at"), now=now) >= min_age_hours
        ]

        if not candidates:
            return {
                "store_id": sid,
                "candidates": 0,
                "checked": 0,
                "updated": 0,
                "price_changes": 0,
                "marked_oos": 0,
                "errors": 0,
                "circuit_broken": False,
                "elapsed_s": round(time.monotonic() - started, 2),
            }

        checked = 0
        updated = 0
        price_changes = 0
        marked_oos = 0
        errors = 0
        consecutive_errors = 0
        circuit_broken = False

        # Process in small chunks so a WAF-blocked store trips the circuit breaker immediately;
        # cap Shopify concurrency to <=2 workers so storefront `.js` endpoints never burst-trigger HTTP 429.
        effective_workers = min(max_workers, 2) if sid in _SHOPIFY_STORES else max_workers
        chunk_size = max(1, min(effective_workers * 2, circuit_breaker_threshold))
        pending_patches: List[Dict[str, Any]] = []
        pending_price_changes: Dict[str, float] = {}

        def _flush_pending_patches() -> None:
            if not pending_patches:
                return
            from fitmatch.supabase_client import SupabaseClient

            batch_res = (
                self.sb.patch_offers_batch(pending_patches, chunk_size=150)
                if isinstance(self.sb, SupabaseClient)
                else SupabaseClient.patch_offers_batch(self.sb, pending_patches, chunk_size=150)
            )
            if pending_price_changes and not batch_res.get("used_rpc") and batch_res.get("updated", 0) > 0:
                try:
                    self.sb.record_price_history_batch(pending_price_changes)
                except Exception as exc:
                    logger.debug(f"[LiveRefresher] Batched price_history note for '{sid}': {exc}")
            pending_patches.clear()
            pending_price_changes.clear()

        for start_idx in range(0, len(candidates), chunk_size):
            batch = candidates[start_idx : start_idx + chunk_size]
            with ThreadPoolExecutor(max_workers=min(effective_workers, len(batch))) as ex:
                outcomes = list(ex.map(lambda r: self.refresh_single_offer(r, True, False), batch))

            for out in outcomes:
                checked += 1
                patch_dict = out.get("patch")
                oid_ = str(out.get("offer_id") or "").strip()
                if isinstance(patch_dict, dict) and oid_:
                    pending_patches.append({"id": oid_, **patch_dict})
                if out.get("updated"):
                    updated += 1
                    consecutive_errors = 0
                    if out.get("price_changed"):
                        price_changes += 1
                        if out.get("new_price") is not None and oid_:
                            pending_price_changes[oid_] = float(out["new_price"])
                    if out.get("marked_oos"):
                        marked_oos += 1
                elif out.get("status") == "rotated_unmatched":
                    consecutive_errors = 0
                elif out.get("status") in ("error", "db_error"):
                    errors += 1
                    consecutive_errors += 1

            if len(pending_patches) >= 100:
                _flush_pending_patches()

            if consecutive_errors >= circuit_breaker_threshold and updated == 0:
                circuit_broken = True
                logger.warning(
                    f"[LiveRefresher] Circuit breaker tripped for store '{sid}' "
                    f"after {consecutive_errors} consecutive errors."
                )
                break

        _flush_pending_patches()

        return {
            "store_id": sid,
            "candidates": len(candidates),
            "checked": checked,
            "updated": updated,
            "price_changes": price_changes,
            "marked_oos": marked_oos,
            "errors": errors,
            "circuit_broken": circuit_broken,
            "elapsed_s": round(time.monotonic() - started, 2),
        }

    @staticmethod
    def _extract_shopify_handle(url: str) -> str:
        path = urllib.parse.urlparse((url or "").split("?")[0]).path.strip("/").lower()
        if "/products/" in f"/{path}":
            return path.split("products/", 1)[-1].split("/")[0]
        return ""

    def refresh_shopify_store_bulk(
        self,
        store_id: str,
        max_pages: int = 50,
        max_workers: int = 6,
    ) -> Dict[str, Any]:
        """
        Refresh all matching active DB offers for a Shopify store in-place using paginated
        `/products.json` dumps (eliminating per-PDP rate-limit 429s and keeping full catalogs fresh).
        """
        started = time.monotonic()
        sid = (store_id or "").lower().strip()
        if sid not in _SHOPIFY_STORES:
            return {
                "store_id": sid,
                "catalog_fetched": 0,
                "existing_scanned": 0,
                "matched": 0,
                "updated": 0,
                "price_changes": 0,
                "marked_oos": 0,
                "elapsed_s": 0.0,
            }

        scraper = self._get_scraper(sid)
        fetch_fn = getattr(scraper, "fetch_bulk_catalog_products", None) if scraper else None
        if not callable(fetch_fn):
            return {
                "store_id": sid,
                "catalog_fetched": 0,
                "existing_scanned": 0,
                "matched": 0,
                "updated": 0,
                "price_changes": 0,
                "marked_oos": 0,
                "elapsed_s": round(time.monotonic() - started, 2),
            }

        catalog = fetch_fn(max_pages=max_pages) or []
        if not catalog:
            return {
                "store_id": sid,
                "catalog_fetched": 0,
                "existing_scanned": 0,
                "matched": 0,
                "updated": 0,
                "price_changes": 0,
                "marked_oos": 0,
                "elapsed_s": round(time.monotonic() - started, 2),
            }

        by_oid: Dict[str, Dict[str, Any]] = {}
        by_handle: Dict[str, Dict[str, Any]] = {}
        for item in catalog:
            pid = str(item.get("product_id") or "").strip()
            handle = str(item.get("handle") or "").strip().lower()
            if pid:
                by_oid[f"{sid}:{pid}".lower()] = item
            if handle:
                by_handle[handle] = item

        # Paginate all existing active offers for this Shopify store via keyset pagination
        existing_rows: List[Dict[str, Any]] = []
        last_id: Optional[str] = None
        q_sid = urllib.parse.quote(sid, safe="")
        page_size = 500
        while True:
            cursor_filter = f"&id=gt.{urllib.parse.quote(last_id, safe='')}" if last_id else ""
            res = self.sb._request(
                f"store_offers?store_id=eq.{q_sid}&in_stock=is.true{cursor_filter}"
                f"&select=id,product_id,product_url,current_price,original_price,discount_pct,available_sizes,gallery_images,in_stock"
                f"&order=id.asc&limit={page_size}"
            )
            if not isinstance(res, dict) or res.get("status", 200) >= 400 or not isinstance(res.get("data"), list):
                break
            page_rows = [r for r in res["data"] if isinstance(r, dict)]
            if not page_rows:
                break
            existing_rows.extend(page_rows)
            if len(page_rows) < page_size:
                break
            next_id = str(page_rows[-1].get("id") or "")
            if not next_id or next_id == last_id:
                break
            last_id = next_id

        now_iso = datetime.now(timezone.utc).isoformat()
        patches: List[Tuple[str, Dict[str, Any], bool, bool, Optional[float]]] = []

        for row in existing_rows:
            oid = str(row.get("id") or "")
            if not oid:
                continue
            item = by_oid.get(oid.lower())
            if item is None and row.get("product_url"):
                h = self._extract_shopify_handle(str(row["product_url"]))
                if h:
                    item = by_handle.get(h)
            if item is None:
                continue

            patch: Dict[str, Any] = {"last_checked_at": now_iso}
            price_changed = False
            marked_oos = False
            resolved_price: Optional[float] = None

            if item.get("in_stock") is False:
                patch["in_stock"] = False
                patch["available_sizes"] = []
                marked_oos = row.get("in_stock") is not False
            else:
                old_price = float(row["current_price"]) if row.get("current_price") is not None else None
                old_orig = float(row["original_price"]) if row.get("original_price") is not None else None
                old_sizes = _parse_json_list(row.get("available_sizes"))
                old_gallery = _parse_json_list(row.get("gallery_images"))

                live_price = item.get("price")
                live_orig = item.get("original_price")
                resolved_price = old_price
                if live_price is not None and _is_price_sane(float(live_price), old_price):
                    new_p = round(float(live_price), 2)
                    resolved_price = new_p
                    if old_price is None or abs(new_p - old_price) > 0.01:
                        patch["current_price"] = new_p
                        price_changed = True

                    resolved_orig = (
                        round(float(live_orig), 2)
                        if (live_orig is not None and float(live_orig) > new_p)
                        else None
                    )
                    new_disc = _compute_discount_pct(new_p, resolved_orig)
                    if resolved_orig != old_orig:
                        patch["original_price"] = resolved_orig
                    if new_disc != row.get("discount_pct"):
                        patch["discount_pct"] = new_disc

                live_sizes = item.get("sizes") or []
                if live_sizes and sorted(live_sizes) != sorted(old_sizes):
                    patch["available_sizes"] = live_sizes

                live_gallery = compact_offer_gallery(item.get("gallery_images") or [], row.get("image_url"))
                if live_gallery and (len(live_gallery) > len(old_gallery) or len(old_gallery) > 3):
                    patch["gallery_images"] = live_gallery

            patches.append((oid, patch, price_changed, marked_oos, resolved_price))

        updated = 0
        marked_oos_total = 0
        changed_prices: Dict[str, float] = {}

        if patches:
            from fitmatch.supabase_client import SupabaseClient

            batch_payload = [{"id": oid_, **p_} for oid_, p_, _, _, _ in patches]
            batch_res = (
                self.sb.patch_offers_batch(batch_payload, chunk_size=150)
                if isinstance(self.sb, SupabaseClient)
                else SupabaseClient.patch_offers_batch(self.sb, batch_payload, chunk_size=150)
            )
            updated = int(batch_res.get("updated") or 0)
            if updated > 0:
                marked_oos_total = sum(1 for _, _, _, oos_, _ in patches if oos_)
                changed_prices = {
                    oid_: pr_
                    for oid_, _, pc_, _, pr_ in patches
                    if pc_ and pr_ is not None
                }
            if changed_prices and not batch_res.get("used_rpc"):
                try:
                    self.sb.record_price_history_batch(changed_prices)
                except Exception as exc:
                    logger.debug(f"[LiveRefresher] Shopify bulk price_history note for '{sid}': {exc}")

        return {
            "store_id": sid,
            "catalog_fetched": len(catalog),
            "existing_scanned": len(existing_rows),
            "matched": len(patches),
            "updated": updated,
            "price_changes": len(changed_prices),
            "marked_oos": marked_oos_total,
            "elapsed_s": round(time.monotonic() - started, 2),
        }
