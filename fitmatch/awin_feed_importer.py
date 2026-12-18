"""
FitMatch Awin Product Feed Importer
===================================
Auto-discovers and streams official Awin CSV/CSV.GZ product feeds for all joined
Italian advertisers (`cisalfa`, `nike`, `adidas`, `bstn`, `footpatrol`, and any
future approved FitMatch partner such as `sportler`, `decathlon`, `puma`, etc.).

Key engineering properties:
1. Zero HTML scraping & zero WAF blocks — pulls official Awin product datafeeds.
2. Streaming gzip/CSV parser — constant low RAM footprint even on 50k+ row feeds.
3. Smart variant/size aggregation — collapses per-size feed rows into 1 canonical
   `store_offers` row with normalized `available_sizes`, protecting Supabase 500 MB quota.
4. Stores clean `merchant_deep_link` in `store_offers.product_url` so LiveOfferRefresher
   and deduplication work seamlessly while `/api/outbound/redirect` wraps clicks dynamically
   into Awin `cread.php` deeplinks with `clickref` CUID attribution.
"""

from __future__ import annotations

import csv
import gzip
import io
import logging
import os
import re
import sys
import time
import urllib.parse
from collections import defaultdict
from concurrent.futures import ThreadPoolExecutor
from dataclasses import dataclass, field
from datetime import datetime, timezone
from typing import Any, Dict, Iterable, List, Optional, Tuple

from curl_cffi import requests as cffi_requests

from fitmatch.affiliate import normalize_store_id, resolve_store_id_from_awin_name
from fitmatch.crawler import CategoryCrawler
from fitmatch.db import Database
from fitmatch.matcher.normalizer import ProductNormalizer
from fitmatch.models import (
    Offer,
    STORE_SHIPPING_RULES,
    clean_image_url,
    compact_offer_gallery,
    is_female_context,
    normalize_sizes,
)

logger = logging.getLogger("fitmatch.awin_feed")

# Ensure csv parser handles long merchant descriptions without throwing _csv.Error
try:
    csv.field_size_limit(min(sys.maxsize, 10_000_000))
except OverflowError:
    csv.field_size_limit(1_000_000)

AWIN_DARWIN_FEED_LIST_TMPL = "https://ui.awin.com/productdata-darwin-download/publisher/{publisher_id}/{api_key}/1/feedList"
AWIN_FEED_LIST_BASE = "https://productdata.awin.com/datafeed/list/apikey"

# Canonical store display info for Awin-sourced stores (especially new stores like BSTN / Footpatrol)
AWIN_STORE_DISPLAY: Dict[str, Dict[str, Any]] = {
    "cisalfa": {
        "name": "Cisalfa Sport",
        "base_url": "https://www.cisalfasport.it",
        "rating": 2.6,
        "review_count": 1900,
        "formatted_review_count": "1,9K",
        "card_theme": "colored",
        "accent_color": "#003B71",
    },
    "nike": {
        "name": "Nike",
        "base_url": "https://www.nike.com/it",
        "rating": 1.5,
        "review_count": 13200,
        "formatted_review_count": "13,2K",
        "card_theme": "olive",
        "accent_color": "#627D56",
    },
    "adidas": {
        "name": "Adidas",
        "base_url": "https://www.adidas.it",
        "rating": 1.5,
        "review_count": 603,
        "formatted_review_count": "603",
        "card_theme": "colored",
        "accent_color": "#111111",
    },
    "bstn": {
        "name": "BSTN",
        "base_url": "https://www.bstn.com/eu_it",
        "rating": 4.4,
        "review_count": 19500,
        "formatted_review_count": "19,5K",
        "card_theme": "grid",
        "accent_color": "#1A1A1A",
    },
    "footpatrol": {
        "name": "Footpatrol",
        "base_url": "https://www.footpatrol.it",
        "rating": 4.1,
        "review_count": 8400,
        "formatted_review_count": "8,4K",
        "card_theme": "colored",
        "accent_color": "#1C1C1E",
    },
    "sportler": {
        "name": "Sportler",
        "base_url": "https://www.sportler.com",
        "rating": 3.6,
        "review_count": 4100,
        "formatted_review_count": "4,1K",
        "card_theme": "colored",
        "accent_color": "#D40029",
    },
    "decathlon": {
        "name": "Decathlon",
        "base_url": "https://www.decathlon.it",
        "rating": 1.5,
        "review_count": 2700,
        "formatted_review_count": "2,7K",
        "card_theme": "colored",
        "accent_color": "#0082C3",
    },
    "puma": {
        "name": "Puma",
        "base_url": "https://eu.puma.com/it/it",
        "rating": 1.5,
        "review_count": 3200,
        "formatted_review_count": "3,2K",
        "card_theme": "colored",
        "accent_color": "#111111",
    },
    "deporvillage": {
        "name": "Deporvillage",
        "base_url": "https://www.deporvillage.it",
        "rating": 4.5,
        "review_count": 486000,
        "formatted_review_count": "486K",
        "card_theme": "colored",
        "accent_color": "#D63B0E",
    },
    "alltricks": {
        "name": "Alltricks",
        "base_url": "https://www.alltricks.it",
        "rating": 4.2,
        "review_count": 1323,
        "formatted_review_count": "1,3K",
        "card_theme": "colored",
        "accent_color": "#007AB8",
    },
    "solebox": {
        "name": "Solebox",
        "base_url": "https://www.solebox.com/it_IT",
        "rating": 4.3,
        "review_count": 12400,
        "formatted_review_count": "12,4K",
        "card_theme": "grid",
        "accent_color": "#111111",
    },
}

_SIZE_QUERY_PARAMS = {"size", "taglia", "variant", "sku", "dwvar", "selectedsize"}


@dataclass
class AwinFeedDescriptor:
    advertiser_id: str
    advertiser_name: str
    store_id: str
    feed_id: str
    feed_url: str
    feed_name: str = ""
    product_count: int = 0
    language: str = ""
    primary_region: str = ""
    last_imported: str = ""


@dataclass
class _GroupedFeedProduct:
    group_key: str
    product_id: str
    title: str
    brand: Optional[str]
    price: float
    original_price: Optional[float]
    url: str
    image_url: Optional[str]
    gallery_images: List[str] = field(default_factory=list)
    raw_sizes: List[str] = field(default_factory=list)
    category_hint: str = ""
    gender_hint: str = ""
    colour: str = ""
    mpn: str = ""
    ean: str = ""


def _ci_get(row: Dict[str, Any], *keys: str) -> str:
    """Case-insensitive lookup across candidate Awin CSV column headers."""
    for k in keys:
        v = row.get(k)
        if v is not None and str(v).strip() != "":
            return str(v).strip()
    lower_map = {str(k).lower().strip(): v for k, v in row.items() if k}
    for k in keys:
        v = lower_map.get(k.lower())
        if v is not None and str(v).strip() != "":
            return str(v).strip()
    return ""


def _parse_float(raw: str) -> Optional[float]:
    if not raw:
        return None
    cleaned = re.sub(r"[^\d,\.]", "", raw)
    if not cleaned:
        return None
    if "." in cleaned and "," in cleaned:
        cleaned = cleaned.replace(".", "").replace(",", ".")
    elif "," in cleaned:
        cleaned = cleaned.replace(",", ".")
    try:
        val = round(float(cleaned), 2)
        return val if val > 0 else None
    except ValueError:
        return None


def _is_row_in_stock(row: Dict[str, Any]) -> bool:
    in_stock_raw = _ci_get(row, "in_stock", "availability").lower()
    if in_stock_raw in {"0", "false", "no", "n", "out of stock", "out_of_stock", "esaurito", "unavailable"}:
        return False
    stock_status = _ci_get(row, "stock_status").lower()
    if any(w in stock_status for w in ("out of stock", "esaurito", "non disponibil", "sold out")):
        return False
    qty_raw = _ci_get(row, "stock_quantity")
    if qty_raw:
        try:
            if int(float(qty_raw)) <= 0:
                return False
        except ValueError:
            pass
    return True


def _strip_size_query_params(url: str) -> str:
    """Strip per-size query params while preserving canonical colorway/product URL."""
    parsed = urllib.parse.urlparse((url or "").strip())
    if not parsed.query:
        return (url or "").strip().split("#")[0]
    qs = urllib.parse.parse_qsl(parsed.query, keep_blank_values=False)
    filtered = [(k, v) for k, v in qs if k.lower() not in _SIZE_QUERY_PARAMS and not k.lower().startswith("utm_")]
    clean_query = urllib.parse.urlencode(filtered)
    return urllib.parse.urlunparse(parsed._replace(query=clean_query, fragment=""))


def _extract_merchant_url(row: Dict[str, Any]) -> str:
    """Extract clean destination merchant URL (supports both Awin and Google Product Feed columns)."""
    merchant_url = _ci_get(row, "merchant_deep_link", "link")
    if merchant_url.startswith("http"):
        return _strip_size_query_params(merchant_url)
    aw_url = _ci_get(row, "aw_deep_link")
    if aw_url.startswith("http"):
        parsed = urllib.parse.urlparse(aw_url)
        qs = urllib.parse.parse_qs(parsed.query)
        ued = qs.get("ued", [None])[0]
        if ued and ued.startswith("http"):
            return _strip_size_query_params(urllib.parse.unquote(ued))
        return aw_url
    return ""


_TRAILING_TITLE_SIZE_RE = re.compile(
    r"""(?ix)
    (?:[\s,\-–—|•]+)
    (?:size|taglia|gr\.?|größe)\s*[:\-]?\s*
    (?P<sz>
        (?:\d{1,2}(?:(?:\s*(?:1/3|2/3|1/2)|[.,/]\d+)|[⅓⅔½])?(?:\s*/\s*\d{1,2})?)
        | (?:(?:[234]?X{1,3}[SML]|[SML])(?:\s*/\s*(?:X{1,2}[SML]|[SML]))?)
        | (?:one\s*size|no\s*size|unica|os)
    )
    (?:\s+(?:black|white|grey|gray|blue|red|green|yellow|beige|brown|pink|purple|orange|nero|bianco|grigio|blu|rosso|verde|giallo|male|female|men|women|unisex|uomo|donna))?
    \s*$
    """
)
_INLINE_PAREN_EU_SIZE_RE = re.compile(
    r"(?i)\s*\(\s*(?:(?:size|taglia|tg\.?|eu|us|uk)\s*[:\-]?\s*)?(?P<sz>(?:3[5-9]|4[0-9])(?:\s*[12]/3|[.,]5)?)\s*\)\s*"
)
_INLINE_EU_LABEL_SIZE_RE = re.compile(
    r"(?i)[\s,\-–—|•]+(?:eu|size|taglia|tg\.?)\s*[:\-]?\s*(?P<sz>(?:3[5-9]|4[0-9])(?:\s*(?:1/3|2/3|1/2)|[.,]\d+)?)(?=\s|$|[,|\-–—])"
)


def _strip_trailing_size_from_title(title: str) -> Tuple[str, str]:
    """Strip variant size tokens (e.g. 'Size 41 1/3', 'Size 41 1/3 Black', 'EU 36 2/3', 'Taglia M') and return (clean_title, extracted_size)."""
    raw = (title or "").strip()
    if not raw:
        return "", ""
    m = _TRAILING_TITLE_SIZE_RE.search(raw)
    if m:
        extracted = (m.group("sz") or "").strip()
        cleaned = (raw[: m.start()] + raw[m.end():]).strip(" \t\r\n,-–—|•")
        return (cleaned or raw), extracted
    m2 = _INLINE_PAREN_EU_SIZE_RE.search(raw)
    if m2:
        extracted = (m2.group("sz") or "").strip()
        cleaned = re.sub(r"\s{2,}", " ", raw[: m2.start()] + " " + raw[m2.end():]).strip(" \t\r\n,-–—|•")
        return (cleaned or raw), extracted
    m3 = _INLINE_EU_LABEL_SIZE_RE.search(raw)
    if m3:
        extracted = (m3.group("sz") or "").strip()
        cleaned = re.sub(r"\s{2,}", " ", raw[: m3.start()] + " " + raw[m3.end():]).strip(" \t\r\n,-–—|•")
        return (cleaned or raw), extracted
    return raw, ""


def _resolve_canonical_offer_product_id(row: Dict[str, Any], store_id: str) -> str:
    """Resolve colorway-level merchant SKU matching existing FitMatch scrapers (zero duplicates)."""
    raw_mpid = _ci_get(row, "merchant_product_id", "id", "aw_product_id")
    mpn = _ci_get(row, "mpn")
    sid = (store_id or "").lower().strip()

    if sid == "nike" and mpn:
        return mpn
    if sid == "adidas" and raw_mpid:
        # adidas Awin variant IDs look like "KJ9949-0003" -> colorway code "KJ9949"
        return re.sub(r"-\d{3,4}$", "", raw_mpid).strip() or raw_mpid
    if sid == "cisalfa" and "|" in raw_mpid:
        # Cisalfa existing DB IDs use pipe separator: "S5975793|5A2|XS" -> colorway key "S5975793|5A2"
        parts = [p.strip() for p in raw_mpid.split("|") if p.strip()]
        if len(parts) >= 2:
            return f"{parts[0]}|{parts[1]}"
    if sid == "footpatrol":
        # Footpatrol Awin feed lacks parent_product_id; URL `/products/<handle>` uniquely identifies the product!
        raw_link = _ci_get(row, "merchant_deep_link", "link")
        m_fp = re.search(r"/products/([A-Za-z0-9_-]+)", raw_link)
        if m_fp:
            return m_fp.group(1)
    if sid == "solebox":
        parent = _ci_get(row, "parent_product_id", "item_group_id")
        if parent:
            return parent
        raw_link = _ci_get(row, "merchant_deep_link", "link")
        m_sb = re.search(r"/p/[^/?#]+-(\d{4,10})(?:$|[/?#])", raw_link)
        if m_sb:
            return m_sb.group(1)
    return _ci_get(row, "parent_product_id", "item_group_id", "merchant_product_id", "id", "aw_product_id")


def _normalize_feed_sizes(
    raw_sizes: List[str],
    store_id: str,
    gender: Optional[str],
    category: Optional[str],
) -> List[str]:
    """Normalize feed sizes with store-specific unit awareness (Footpatrol UK shoe sizing)."""
    sid = (store_id or "").lower().strip()
    prepared: List[str] = []
    for raw in raw_sizes:
        s = str(raw or "").strip()
        if not s:
            continue
        if sid == "footpatrol" and re.match(r"^\d{1,2}(?:[.,]5)?$", s):
            try:
                val = float(s.replace(",", "."))
                if 3.5 <= val <= 14.5:
                    s = f"UK {s.replace(',', '.')}"
            except ValueError:
                pass
        prepared.append(s)
    return normalize_sizes(prepared, gender=gender, category=category)


def _build_variant_group_key(
    row: Dict[str, Any],
    store_id: str,
    merchant_url: str,
    title: str,
    brand: Optional[str],
    colour: str,
) -> str:
    """Group all size rows belonging to the exact same colorway while keeping distinct colorways separate."""
    sid = (store_id or "").lower().strip()
    raw_mpid = _ci_get(row, "merchant_product_id", "id")

    # Cisalfa embeds |<COLOR>|<SIZE> in merchant_product_id and URL filename
    if sid == "cisalfa" and "|" in raw_mpid:
        parts = [p.strip().lower() for p in raw_mpid.split("|") if p.strip()]
        if len(parts) >= 2:
            return f"cisalfa:{parts[0]}|{parts[1]}"

    # For Nike, adidas, BSTN, Footpatrol (and most Awin/Google feeds), the cleaned merchant URL
    # uniquely identifies the colorway while sharing across every size row!
    if merchant_url:
        parsed = urllib.parse.urlparse(merchant_url)
        path_clean = parsed.path.rstrip("/").lower()
        if sid == "cisalfa":
            # Fallback for Cisalfa URLs carrying %7C<COLOR>%7C<SIZE>.html
            path_clean = re.sub(r"(?:%7c|\|)[^/|%]+(?=\.html$)", "", path_clean, flags=re.IGNORECASE)
        norm_url = f"{parsed.netloc.lower()}{path_clean}"
        if parsed.query:
            norm_url += f"?{parsed.query}"
        return f"url:{norm_url}"

    item_group = _ci_get(row, "item_group_id", "parent_product_id", "product_model")
    if item_group:
        return f"group:{item_group.lower()}|{colour.lower()}"
    base_title = re.sub(r"\b(?:eu|us|uk)?\s*(?:[34]\d(?:\.\d)?|xxs|xs|s|m|l|xl|xxl)\b", "", title.lower()).strip()
    return f"title:{(brand or '').lower()}|{base_title}|{colour.lower()}"


def _is_relevant_sportswear_row(
    title: str,
    category_hint: str,
    normalizer: ProductNormalizer,
    crawler: CategoryCrawler,
    url: str,
    available_sizes: Optional[List[str]] = None,
) -> Tuple[bool, str]:
    """Filter out non-sport fashion/lifestyle junk while keeping shoes, sportswear, sneakers & gear."""
    if not title or len(title.strip()) < 4:
        return False, "non_sport"
    if normalizer.is_non_sport_junk(title):
        return False, "non_sport"

    cat = crawler._detect_category(f"{title} {category_hint}".strip(), url=url, available_sizes=available_sizes)
    if cat == "non_sport":
        return False, "non_sport"
    return True, cat


class AwinFeedImporter:
    """Streams, aggregates, filters, and upserts official Awin Product Datafeeds into FitMatch."""

    def __init__(
        self,
        api_key: Optional[str] = None,
        publisher_id: Optional[str] = None,
        db: Optional[Database] = None,
        timeout: int = 30,
    ):
        self.api_key = (api_key if api_key is not None else os.getenv("AWIN_DATAFEED_API_KEY", "")).strip()
        self.publisher_id = (
            str(publisher_id).strip()
            if publisher_id is not None
            else os.getenv("AWIN_PUBLISHER_ID", "").strip()
        )
        self.db = db or Database()
        self.timeout = timeout
        self.normalizer = ProductNormalizer()
        self.crawler = CategoryCrawler(db=self.db, fast_mode=True)
        self._last_grouped_products: Dict[str, _GroupedFeedProduct] = {}

    def fetch_joined_feeds(self, target_stores: Optional[List[str]] = None) -> List[AwinFeedDescriptor]:
        """Download Awin master feed list CSV and resolve best Italian feed per joined FitMatch store."""
        if not self.api_key:
            logger.info("[AwinFeed] AWIN_DATAFEED_API_KEY not configured; skipping feed discovery.")
            return []

        candidate_urls: List[str] = []
        if self.publisher_id:
            candidate_urls.append(
                AWIN_DARWIN_FEED_LIST_TMPL.format(
                    publisher_id=urllib.parse.quote(self.publisher_id, safe=""),
                    api_key=urllib.parse.quote(self.api_key, safe=""),
                )
            )
        candidate_urls.append(f"{AWIN_FEED_LIST_BASE}/{urllib.parse.quote(self.api_key, safe='')}")

        last_status = 0
        for list_url in candidate_urls:
            resp = cffi_requests.get(list_url, timeout=self.timeout)
            last_status = resp.status_code
            if resp.status_code == 200 and resp.text and "Advertiser ID" in resp.text[:500]:
                return self.parse_feed_list_csv(resp.text, target_stores=target_stores)

        raise RuntimeError(f"Awin feed list API returned HTTP {last_status}")

    @staticmethod
    def parse_feed_list_csv(csv_text: str, target_stores: Optional[List[str]] = None) -> List[AwinFeedDescriptor]:
        """Parse Awin master datafeed CSV into deduplicated per-store `AwinFeedDescriptor` items."""
        allowed = {normalize_store_id(s) for s in (target_stores or []) if normalize_store_id(s)}
        reader = csv.DictReader(io.StringIO(csv_text))
        candidates_by_store: Dict[str, List[AwinFeedDescriptor]] = defaultdict(list)

        for row in reader:
            status = _ci_get(row, "Membership Status", "membership_status").lower()
            if status and status not in {"joined", "active"}:
                continue
            mid = _ci_get(row, "Advertiser ID", "advertiser_id")
            name = _ci_get(row, "Advertiser Name", "advertiser_name")
            feed_url = _ci_get(row, "URL", "url", "Feed URL")
            lang = _ci_get(row, "Language", "language")
            region = _ci_get(row, "Primary Region", "primary_region")
            feed_id = _ci_get(row, "Feed ID", "feed_id") or mid
            feed_name = _ci_get(row, "Feed Name", "feed_name")
            last_imp = _ci_get(row, "Last Imported", "last_imported")
            raw_count = _ci_get(row, "No of products", "no_of_products")
            try:
                p_count = int(re.sub(r"[^\d]", "", raw_count) or "0")
            except ValueError:
                p_count = 0

            if not mid or not feed_url.startswith("http") or p_count <= 0:
                continue

            sid = resolve_store_id_from_awin_name(name, language=lang, primary_region=region)
            if not sid:
                continue
            if allowed and sid not in allowed:
                continue

            candidates_by_store[sid].append(
                AwinFeedDescriptor(
                    advertiser_id=mid,
                    advertiser_name=name,
                    store_id=sid,
                    feed_id=feed_id,
                    feed_url=feed_url,
                    feed_name=feed_name,
                    product_count=p_count,
                    language=lang,
                    primary_region=region,
                    last_imported=last_imp,
                )
            )

        selected: List[AwinFeedDescriptor] = []
        for sid, feeds in sorted(candidates_by_store.items()):
            # Prefer Italian language / region, then largest product catalog (e.g. variant feed with sizes),
            # then non-CSS feeds on ties.
            feeds.sort(
                key=lambda f: (
                    2 if f.language.lower().startswith("it") else (1 if f.language.lower().startswith("en") else 0),
                    1 if f.primary_region.lower() in {"it", "italy", "italia"} else 0,
                    f.product_count,
                    0 if "css" in f.feed_name.lower() else 1,
                ),
                reverse=True,
            )
            selected.append(feeds[0])
        return selected

    def ensure_store_registered(
        self,
        store_id: str,
        advertiser_name: str = "",
        advertiser_id: Optional[str] = None,
    ) -> None:
        """Upsert store metadata in DB `stores` table so newly added Awin stores appear automatically in iOS."""
        meta = AWIN_STORE_DISPLAY.get(store_id)
        if not meta:
            clean_name = re.sub(r"\s+IT\s*$", "", advertiser_name or store_id.title(), flags=re.IGNORECASE).strip()
            meta = {
                "name": clean_name or store_id.title(),
                "base_url": f"https://www.{store_id}.com",
                "rating": 4.4,
                "review_count": 5000,
                "formatted_review_count": "5K",
                "card_theme": "grid",
                "accent_color": "#111111",
            }
        ship = STORE_SHIPPING_RULES.get(store_id, {"standard": 5.99, "free_threshold": 99.0, "courier": "Corriere Espresso"})
        payload: Dict[str, Any] = {
            "id": store_id,
            "name": meta["name"],
            "base_url": meta["base_url"],
            "rating": meta["rating"],
            "review_count": meta["review_count"],
            "formatted_review_count": meta["formatted_review_count"],
            "card_theme": meta["card_theme"],
            "accent_color": meta["accent_color"],
            "free_shipping_threshold": ship.get("free_threshold"),
            "standard_shipping_cost": ship.get("standard"),
            "courier": ship.get("courier"),
        }
        mid = str(advertiser_id or "").strip()
        if mid.isdigit():
            payload["awin_merchant_id"] = mid
        try:
            self.db.upsert_store(payload)
        except Exception as exc:
            logger.debug(f"[AwinFeed] Store metadata registration note for '{store_id}': {exc}")

    def parse_feed_rows(
        self,
        rows: Iterable[Dict[str, Any]],
        store_id: str,
        store_name: str,
        max_items: int = 1500,
    ) -> Tuple[List[Dict[str, Any]], Dict[str, int]]:
        """Stream-aggregate CSV rows by product/colorway, filter non-sport, and build balanced upsert items."""
        grouped: Dict[str, _GroupedFeedProduct] = {}
        rows_read = 0
        skipped_oos = 0
        skipped_non_eur = 0
        skipped_invalid = 0

        for row in rows:
            rows_read += 1
            currency = _ci_get(row, "currency").upper()
            raw_price_check = _ci_get(row, "search_price", "price", "sale_price").upper()
            if (currency and currency != "EUR") or any(
                c in raw_price_check for c in ("GBP", "USD", "CHF", "PLN", "SEK", "£", "$")
            ):
                skipped_non_eur += 1
                continue
            if not _is_row_in_stock(row):
                skipped_oos += 1
                continue

            raw_title = _ci_get(row, "product_name", "title")
            title, extracted_title_size = _strip_trailing_size_from_title(raw_title)
            # Support both Awin (`search_price`, `product_price_old`, `rrp_price`, `store_price`)
            # and Google Product Feed (`sale_price`, `price`) columns.
            sale_p = _parse_float(_ci_get(row, "sale_price"))
            base_google_p = _parse_float(_ci_get(row, "price"))
            search_p = _parse_float(_ci_get(row, "search_price", "display_price"))
            store_p = _parse_float(_ci_get(row, "store_price"))

            if sale_p and base_google_p and sale_p < base_google_p:
                price = sale_p
                rrp = base_google_p
            else:
                price = search_p or base_google_p or store_p
                rrp = _parse_float(_ci_get(row, "rrp_price", "product_price_old", "base_price"))
                if (not rrp or (price and rrp <= price)) and store_p and price and store_p > price:
                    rrp = store_p

            merchant_url = _extract_merchant_url(row)
            if not title or not price or price < 5.0 or price >= 50000.0 or not merchant_url:
                skipped_invalid += 1
                continue
            if self.normalizer.is_non_sport_junk(title):
                skipped_invalid += 1
                continue

            raw_brand = _ci_get(row, "brand_name", "brand", "merchant_brand")
            brand = self.normalizer.canonicalize_brand(raw_brand, title, url=merchant_url)
            full_title = (
                f"{brand} {title}"
                if brand and brand.lower() not in title.lower()
                else title
            )
            orig_price = rrp if (rrp and rrp < 50000.0 and rrp > price) else None

            colour = _ci_get(row, "colour", "color", "Fashion:colour")
            size_val = _ci_get(row, "Fashion:size", "size", "fashion_size", "dimensions")
            if size_val.lower() in {"undefined", "null", "n/a", "none", "-"}:
                size_val = ""
            if not size_val and extracted_title_size:
                size_val = extracted_title_size
            category_hint = _ci_get(
                row,
                "merchant_category",
                "google_product_category",
                "merchant_product_category_path",
                "category_name",
                "product_type",
            )
            gender_hint = _ci_get(row, "Fashion:suitable_for", "suitable_for", "gender")
            mpn = _ci_get(row, "mpn", "model_number")
            ean = _ci_get(row, "ean", "product_GTIN", "gtin")
            pid = _resolve_canonical_offer_product_id(row, store_id)

            # Collect images (Awin + Google `image_link` / `additional_image_link`)
            # Split multi-image fields on BOTH comma and pipe (BSTN uses pipe `|`), and prefer direct merchant CDN over productserve proxies.
            direct_raw_imgs: List[str] = []
            proxy_raw_imgs: List[str] = []
            raw_fields = [
                _ci_get(row, "merchant_image_url", "image_link"),
                _ci_get(row, "large_image"),
                _ci_get(row, "alternate_image"),
                _ci_get(row, "alternate_image_two"),
                _ci_get(row, "alternate_image_three"),
                _ci_get(row, "alternate_image_four"),
                _ci_get(row, "additional_image_link"),
                _ci_get(row, "aw_image_url"),
            ]
            for field_val in raw_fields:
                if not field_val:
                    continue
                # Split multi-URL fields on pipe or comma ONLY when followed by a new http(s):// URL
                # so commas inside CDN transform paths (e.g. Adidas w_1080,h_1080,f_auto) are NEVER truncated!
                for piece in re.split(r"\s*\|\s*|,\s*(?=https?://)", field_val):
                    p_clean = piece.strip()
                    if not p_clean:
                        continue
                    if "productserve.com" in p_clean.lower():
                        proxy_raw_imgs.append(p_clean)
                    else:
                        direct_raw_imgs.append(p_clean)
            ordered_raw_imgs = direct_raw_imgs if direct_raw_imgs else proxy_raw_imgs
            imgs: List[str] = []
            for raw_im in ordered_raw_imgs:
                ci = clean_image_url(raw_im)
                if ci and ci not in imgs:
                    imgs.append(ci)

            gkey = _build_variant_group_key(row, store_id, merchant_url, full_title, brand, colour)
            existing = grouped.get(gkey)
            if existing is None:
                grouped[gkey] = _GroupedFeedProduct(
                    group_key=gkey,
                    product_id=pid,
                    title=full_title,
                    brand=brand,
                    price=price,
                    original_price=orig_price,
                    url=merchant_url,
                    image_url=imgs[0] if imgs else None,
                    gallery_images=imgs[:6],
                    raw_sizes=[size_val] if size_val else [],
                    category_hint=category_hint,
                    gender_hint=gender_hint,
                    colour=colour,
                    mpn=mpn,
                    ean=ean,
                )
            else:
                if price < existing.price:
                    existing.price = price
                if orig_price and (existing.original_price is None or orig_price > existing.original_price):
                    existing.original_price = orig_price
                if size_val and size_val not in existing.raw_sizes:
                    existing.raw_sizes.append(size_val)
                for im in imgs:
                    if im not in existing.gallery_images and len(existing.gallery_images) < 6:
                        existing.gallery_images.append(im)
                if not existing.image_url and imgs:
                    existing.image_url = imgs[0]

        # Build canonical items grouped by detected category for balanced selection
        by_category: Dict[str, List[Dict[str, Any]]] = defaultdict(list)
        skipped_non_sport = 0

        for prod in grouped.values():
            gender_src = f"{prod.title} {prod.gender_hint}".strip()
            gender = self.normalizer.extract_gender(gender_src, prod.url)
            size_gender = "women" if is_female_context(gender=gender, title=gender_src) else None
            # Pre-normalize sizes without category so UK/US shoe sizes can inform footwear detection
            pre_sizes = _normalize_feed_sizes(prod.raw_sizes, store_id=store_id, gender=size_gender, category=None)
            ok, category = _is_relevant_sportswear_row(
                prod.title, prod.category_hint, self.normalizer, self.crawler, prod.url, available_sizes=pre_sizes
            )
            if not ok:
                skipped_non_sport += 1
                continue

            sizes = _normalize_feed_sizes(prod.raw_sizes, store_id=store_id, gender=size_gender, category=category)

            offer = Offer(
                store_id=store_id,
                store_name=store_name,
                product_id=prod.product_id or None,
                title=prod.title,
                brand=prod.brand,
                price=prod.price,
                original_price=prod.original_price if (prod.original_price and prod.original_price > prod.price) else None,
                url=prod.url,
                image_url=prod.image_url,
                gallery_images=compact_offer_gallery(prod.gallery_images, prod.image_url),
                available_sizes=sizes,
                in_stock=True,
            )

            cluster_key = self.normalizer.extract_cluster_key(offer)
            brand_clean = self.normalizer.canonicalize_brand(prod.brand, offer.title, url=prod.url)
            canonical_base, _ = self.normalizer.clean_title(offer.title, brand_clean)
            canonical = (
                f"{brand_clean} {canonical_base.title()}"
                if brand_clean and brand_clean.lower() not in canonical_base.lower()
                else canonical_base.title()
            )
            if brand_clean:
                canonical = re.sub(
                    r"^(" + re.escape(brand_clean) + r"\s+)+",
                    f"{brand_clean} ",
                    canonical,
                    flags=re.IGNORECASE,
                ).strip()
            by_category[category].append({
                "cluster_key": cluster_key,
                "canonical_name": canonical,
                "brand": brand_clean,
                "category": category,
                "gender": gender,
                "offer": offer,
                "_rank_score": (
                    (2 if sizes else 0)
                    + (1 if prod.image_url else 0)
                    + (1 if offer.original_price else 0)
                    + (float(offer.discount_pct or 0.0) / 100.0)
                ),
            })

        # Category-balanced selection up to max_items (round-robin across sorted category buckets)
        for cat_items in by_category.values():
            cat_items.sort(key=lambda x: x["_rank_score"], reverse=True)

        selected: List[Dict[str, Any]] = []
        cat_keys = sorted(by_category.keys())
        cursors = {k: 0 for k in cat_keys}
        while len(selected) < max_items and cat_keys:
            next_keys: List[str] = []
            for k in cat_keys:
                idx = cursors[k]
                bucket = by_category[k]
                if idx < len(bucket):
                    item = dict(bucket[idx])
                    item.pop("_rank_score", None)
                    selected.append(item)
                    cursors[k] = idx + 1
                    if idx + 1 < len(bucket):
                        next_keys.append(k)
                    if len(selected) >= max_items:
                        break
            cat_keys = next_keys

        self._last_grouped_products = grouped
        stats = {
            "rows_read": rows_read,
            "grouped_unique": len(grouped),
            "skipped_oos": skipped_oos,
            "skipped_non_eur": skipped_non_eur,
            "skipped_invalid": skipped_invalid,
            "skipped_non_sport": skipped_non_sport,
            "selected": len(selected),
        }
        return selected, stats

    @staticmethod
    def _normalize_match_url(url: str) -> str:
        parsed = urllib.parse.urlparse((url or "").strip())
        host = (parsed.netloc or "").lower()
        if host.startswith("www."):
            host = host[4:]
        path = urllib.parse.unquote(parsed.path or "").strip("/").lower()
        # Strip leading locale segment like /it/ or /it-it/ so adidas /it/slug/SKU.html matches /slug/SKU.html
        path = re.sub(r"^(?:it|it-it|en|fr|gb|de|eu_it)/", "", path)
        return f"{host}/{path}"

    def backfill_existing_offers_from_feed(
        self,
        store_id: str,
        grouped: Dict[str, _GroupedFeedProduct],
        max_workers: int = 8,
    ) -> Dict[str, int]:
        """
        Update ALL existing active DB offers for `store_id` that match any product in the full
        downloaded Awin feed — refreshing live price, RRP, normalized sizes, richer gallery,
        and `last_checked_at` in place with zero extra HTTP scraping and zero DB row bloat.
        """
        sb = getattr(self.db, "supabase", None)
        if not sb or not grouped or not getattr(sb, "_request", None):
            return {
                "existing_scanned": 0,
                "existing_matched": 0,
                "existing_updated": 0,
                "existing_sizes_filled": 0,
                "existing_price_changes": 0,
                "existing_marked_oos": 0,
            }

        sid = store_id.lower().strip()
        by_oid: Dict[str, _GroupedFeedProduct] = {}
        by_url: Dict[str, _GroupedFeedProduct] = {}
        for prod in grouped.values():
            if prod.product_id:
                by_oid[f"{sid}:{prod.product_id}".lower()] = prod
            if prod.url:
                by_url[self._normalize_match_url(prod.url)] = prod

        # Paginate all active existing offers for this store via fast keyset pagination
        existing_rows: List[Dict[str, Any]] = []
        last_id: Optional[str] = None
        page_size = 250
        q_sid = urllib.parse.quote(sid, safe="")
        while True:
            cursor_filter = f"&id=gt.{urllib.parse.quote(last_id, safe='')}" if last_id else ""
            endpoint = (
                f"store_offers?store_id=eq.{q_sid}&in_stock=is.true{cursor_filter}"
                f"&select=id,raw_title,current_price,original_price,discount_pct,product_url,available_sizes,gallery_images,last_checked_at"
                f"&order=id.asc&limit={page_size}"
            )
            res = sb._request(endpoint)
            if not isinstance(res, dict) or res.get("status") != 200:
                time.sleep(0.5)
                res = sb._request(endpoint)
            data = res.get("data") if isinstance(res, dict) else None
            if not isinstance(data, list) or not data:
                break
            page_rows = [r for r in data if isinstance(r, dict)]
            existing_rows.extend(page_rows)
            if len(data) < page_size:
                break
            next_id = str(page_rows[-1].get("id") or "")
            if not next_id or next_id == last_id:
                break
            last_id = next_id

        if not existing_rows:
            return {
                "existing_scanned": 0,
                "existing_matched": 0,
                "existing_updated": 0,
                "existing_sizes_filled": 0,
                "existing_price_changes": 0,
                "existing_marked_oos": 0,
            }

        now_dt = datetime.now(timezone.utc)
        now_iso = now_dt.isoformat()
        patches: List[Tuple[str, Dict[str, Any], bool, bool, Optional[float]]] = []
        matched_ids: set[str] = set()

        for row in existing_rows:
            oid = str(row.get("id") or "")
            if not oid:
                continue
            prod = by_oid.get(oid.lower())
            if prod is None and row.get("product_url"):
                prod = by_url.get(self._normalize_match_url(str(row["product_url"])))
            if prod is None:
                continue
            matched_ids.add(oid)

            old_sizes = row.get("available_sizes") if isinstance(row.get("available_sizes"), list) else []
            old_gallery = row.get("gallery_images") if isinstance(row.get("gallery_images"), list) else []
            old_price = float(row["current_price"]) if row.get("current_price") is not None else None
            old_orig = float(row["original_price"]) if row.get("original_price") is not None else None

            cat = self.crawler._detect_category(f"{prod.title} {prod.category_hint}".strip(), url=prod.url)
            gender_src = f"{prod.title} {prod.gender_hint}".strip()
            gender = self.normalizer.extract_gender(gender_src, prod.url)
            size_gender = "women" if is_female_context(gender=gender, title=gender_src) else None
            fresh_sizes = _normalize_feed_sizes(prod.raw_sizes, store_id=sid, gender=size_gender, category=cat)

            patch: Dict[str, Any] = {"last_checked_at": now_iso}
            price_changed = False
            sizes_filled = False

            if prod.price > 0 and (old_price is None or abs(prod.price - old_price) > 0.01):
                patch["current_price"] = round(float(prod.price), 2)
                price_changed = True
            new_orig = round(float(prod.original_price), 2) if (prod.original_price and prod.original_price > prod.price) else None
            if new_orig != old_orig:
                patch["original_price"] = new_orig
            new_disc = round((1.0 - prod.price / new_orig) * 100.0, 1) if (new_orig and new_orig > prod.price) else None
            if new_disc != row.get("discount_pct"):
                patch["discount_pct"] = new_disc

            if fresh_sizes and sorted(fresh_sizes) != sorted(str(s) for s in old_sizes):
                patch["available_sizes"] = fresh_sizes
                if not old_sizes:
                    sizes_filled = True

            cur_raw_title = str(row.get("raw_title") or "").strip()
            _, cur_title_sz = _strip_trailing_size_from_title(cur_raw_title)
            if cur_title_sz and prod.title and prod.title != cur_raw_title:
                patch["raw_title"] = prod.title

            old_gallery_corrupted = any(
                ("|" in str(u) or "productserve.com" in str(u).lower())
                for u in old_gallery
            )
            compact_gal = compact_offer_gallery(prod.gallery_images, row.get("image_url") or prod.image_url)
            if compact_gal and (old_gallery_corrupted or len(compact_gal) > len(old_gallery) or len(old_gallery) > 3):
                patch["gallery_images"] = compact_gal

            # Upgrade stale non-IT Nike URLs (/fr/ or /gb/) to official Italian URL from Awin feed
            cur_url = str(row.get("product_url") or "")
            if sid == "nike" and prod.url and any(seg in cur_url for seg in ("/fr/t/", "/gb/t/", "/de/t/")):
                patch["product_url"] = prod.url

            patches.append((oid, patch, sizes_filled, price_changed, prod.price))

        updated = 0
        sizes_filled_total = 0
        changed_prices: Dict[str, float] = {}

        if patches:
            from fitmatch.supabase_client import SupabaseClient

            batch_payload = [{"id": oid_, **p_} for oid_, p_, _, _, _ in patches]
            batch_res = (
                sb.patch_offers_batch(batch_payload, chunk_size=150)
                if isinstance(sb, SupabaseClient)
                else SupabaseClient.patch_offers_batch(sb, batch_payload, chunk_size=150)
            )
            updated = int(batch_res.get("updated") or 0)
            if updated > 0:
                sizes_filled_total = sum(1 for _, _, sf_, _, _ in patches if sf_)
                changed_prices = {
                    oid_: pr_
                    for oid_, _, _, pc_, pr_ in patches
                    if pc_ and pr_ is not None
                }
            if changed_prices and not batch_res.get("used_rpc"):
                try:
                    sb.record_price_history_batch(changed_prices)
                except Exception as exc:
                    logger.debug(f"[AwinFeed] Backfill price_history note for '{sid}': {exc}")

        # Safe disappeared-offer reconciliation: only run when feed download looks healthy
        marked_oos = 0
        if (
            sid != "footpatrol"
            and len(grouped) >= 100
            and len(matched_ids) >= max(20, int(len(existing_rows) * 0.25))
        ):
            from fitmatch.live_refresher import offer_age_hours
            from fitmatch.supabase_client import SupabaseClient

            oos_candidates: List[str] = []
            for row in existing_rows:
                oid = str(row.get("id") or "")
                if not oid or oid in matched_ids:
                    continue
                if offer_age_hours(row.get("last_checked_at"), now=now_dt) >= 48.0:
                    oos_candidates.append(oid)
                    if len(oos_candidates) >= 1500:
                        break

            if oos_candidates:
                marked_oos = (
                    sb.mark_offers_oos_batch(oos_candidates, chunk_size=200)
                    if isinstance(sb, SupabaseClient)
                    else SupabaseClient.mark_offers_oos_batch(sb, oos_candidates, chunk_size=200)
                )

        return {
            "existing_scanned": len(existing_rows),
            "existing_matched": len(patches),
            "existing_updated": updated,
            "existing_sizes_filled": sizes_filled_total,
            "existing_price_changes": len(changed_prices),
            "existing_marked_oos": marked_oos,
        }

    def _download_feed_rows(self, feed_url: str) -> Iterable[Dict[str, Any]]:
        """Download and transparently decompress an Awin CSV or CSV.GZ datafeed."""
        resp = cffi_requests.get(feed_url, timeout=max(self.timeout, 90))
        if resp.status_code != 200 or not resp.content:
            raise RuntimeError(f"Awin feed download failed with HTTP {resp.status_code}")

        raw = resp.content
        if raw[:2] == b"\x1f\x8b":
            stream = io.TextIOWrapper(gzip.GzipFile(fileobj=io.BytesIO(raw)), encoding="utf-8", errors="replace", newline="")
        else:
            stream = io.StringIO(raw.decode("utf-8", errors="replace"), newline="")

        # Detect delimiter (Awin defaults to comma, some legacy feeds use pipe '|')
        sample = stream.read(4096)
        stream.seek(0)
        first_line = sample.splitlines()[0] if sample else ""
        delimiter = "|" if first_line.count("|") > first_line.count(",") else ","
        return csv.DictReader(stream, delimiter=delimiter)

    def _filter_live_footpatrol_items(self, items: List[Dict[str, Any]]) -> List[Dict[str, Any]]:
        """Verify Footpatrol Shopify handles live via `.js?country=IT` because Footpatrol's Awin feed frequently includes deleted 404 handles."""
        if not items:
            return []

        def _check_one(it: Dict[str, Any]) -> Optional[Dict[str, Any]]:
            off: Offer = it["offer"]
            base_u = (off.url or "").split("?")[0].rstrip("/")
            if "/products/" not in base_u:
                return it
            resp = None
            for attempt in range(3):
                try:
                    resp = cffi_requests.get(
                        f"{base_u}.js?country=IT",
                        headers={"Accept-Language": "it-IT,it;q=0.9"},
                        impersonate="chrome",
                        timeout=8,
                    )
                    if resp.status_code == 429 and attempt < 2:
                        time.sleep(1.2 * (attempt + 1))
                        continue
                    break
                except Exception:
                    if attempt < 2:
                        time.sleep(0.6)
                        continue
                    return None
            if resp is None or resp.status_code != 200:
                return None
            try:
                pj = resp.json()
                if isinstance(pj, dict):
                    variants = [v for v in (pj.get("variants") or []) if isinstance(v, dict)]
                    avail = [v for v in variants if v.get("available") is True]
                    if variants and not avail:
                        return None
                    prices = [round(float(v["price"]) / 100.0, 2) for v in avail if v.get("price") and float(v["price"]) > 0]
                    if prices:
                        off.price = min(prices)
                    raw_live_sizes = [str(v.get("title") or v.get("option1") or "").strip() for v in avail]
                    live_sizes = _normalize_feed_sizes(
                        raw_live_sizes,
                        store_id="footpatrol",
                        gender="women" if is_female_context(gender=it.get("gender"), title=off.title) else None,
                        category=it.get("category"),
                    )
                    if live_sizes:
                        off.available_sizes = live_sizes
                    raw_imgs = [
                        (f"https:{im}" if isinstance(im, str) and im.startswith("//") else im)
                        for im in (pj.get("images") or [])
                        if isinstance(im, str)
                    ]
                    clean_imgs = [clean_image_url(u) for u in raw_imgs if clean_image_url(u)]
                    if clean_imgs:
                        off.image_url = clean_imgs[0]
                        off.gallery_images = compact_offer_gallery(clean_imgs, off.image_url)
                return it
            except Exception:
                return None

        live_items: List[Dict[str, Any]] = []
        with ThreadPoolExecutor(max_workers=2) as ex:
            for res in ex.map(_check_one, items):
                if res is not None:
                    live_items.append(res)
        return live_items

    def sync_feed(
        self,
        descriptor: AwinFeedDescriptor,
        max_items: int = 1500,
        session_id: Optional[str] = None,
    ) -> Dict[str, Any]:
        """Download, aggregate, filter, and upsert a single Awin advertiser feed."""
        started = time.time()
        sid = descriptor.store_id
        display = AWIN_STORE_DISPLAY.get(sid, {})
        store_name = display.get("name") or re.sub(r"\s+IT\s*$", "", descriptor.advertiser_name, flags=re.IGNORECASE).strip()

        self.ensure_store_registered(
            sid,
            advertiser_name=descriptor.advertiser_name,
            advertiser_id=descriptor.advertiser_id,
        )
        rows_iter = self._download_feed_rows(descriptor.feed_url)
        items, parse_stats = self.parse_feed_rows(rows_iter, store_id=sid, store_name=store_name, max_items=max_items)
        if sid == "footpatrol" and items:
            before_n = len(items)
            items = self._filter_live_footpatrol_items(items)
            logger.info(f"[AwinFeed] Footpatrol live Shopify check kept {len(items)}/{before_n} live HTTP-200 items.")
        backfill_stats = self.backfill_existing_offers_from_feed(sid, self._last_grouped_products)

        indexed = 0
        batch_size = 40
        for i in range(0, len(items), batch_size):
            indexed += self.db.upsert_offers_batch(items[i : i + batch_size])

        duration = round(time.time() - started, 2)
        if session_id:
            try:
                self.db.record_crawl_log(
                    store_id=sid,
                    category="awin_feed",
                    items_found=indexed + backfill_stats["existing_updated"],
                    duration_seconds=duration,
                    session_id=session_id,
                )
            except Exception as exc:
                logger.debug(f"[AwinFeed] Crawl log write note for '{sid}': {exc}")

        logger.info(
            f"[AwinFeed] Synced '{sid}' (MID {descriptor.advertiser_id}): "
            f"rows={parse_stats['rows_read']}, grouped={parse_stats['grouped_unique']}, "
            f"backfilled={backfill_stats['existing_updated']}/{backfill_stats['existing_scanned']} "
            f"(+{backfill_stats['existing_sizes_filled']} sizes filled, {backfill_stats['existing_price_changes']} price changes, "
            f"{backfill_stats.get('existing_marked_oos', 0)} marked OOS), "
            f"indexed={indexed}/{max_items} in {duration}s."
        )
        return {
            "store_id": sid,
            "advertiser_id": descriptor.advertiser_id,
            "advertiser_name": descriptor.advertiser_name,
            "indexed": indexed,
            "duration_seconds": duration,
            **parse_stats,
            **backfill_stats,
        }

    def sync_all_joined_feeds(
        self,
        target_stores: Optional[List[str]] = None,
        max_items_per_store: int = 1500,
        session_id: Optional[str] = None,
    ) -> Dict[str, Any]:
        """Auto-discover and sync all joined Awin advertiser feeds."""
        started = time.time()
        if not self.api_key:
            return {
                "status": "skipped_no_api_key",
                "feeds_discovered": 0,
                "total_indexed": 0,
                "merchant_ids": {},
                "stores": [],
                "duration_seconds": 0.0,
            }

        feeds = self.fetch_joined_feeds(target_stores=target_stores)
        store_results: List[Dict[str, Any]] = []
        merchant_ids: Dict[str, str] = {}
        total_indexed = 0

        for desc in feeds:
            merchant_ids[desc.store_id] = desc.advertiser_id
            try:
                res = self.sync_feed(desc, max_items=max_items_per_store, session_id=session_id)
                store_results.append(res)
                total_indexed += int(res.get("indexed", 0))
            except Exception as exc:
                logger.error(f"[AwinFeed] Error syncing '{desc.store_id}' (MID {desc.advertiser_id}): {exc}")
                store_results.append({
                    "store_id": desc.store_id,
                    "advertiser_id": desc.advertiser_id,
                    "advertiser_name": desc.advertiser_name,
                    "indexed": 0,
                    "error": str(exc),
                })

        return {
            "status": "ok",
            "feeds_discovered": len(feeds),
            "total_indexed": total_indexed,
            "merchant_ids": merchant_ids,
            "stores": store_results,
            "duration_seconds": round(time.time() - started, 2),
        }
