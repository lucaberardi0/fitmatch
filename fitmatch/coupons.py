"""
FitMatch Partner Coupon Engine, Rule Parser, and Awin / Sovrn Sync Connectors.

Normalizes promotions and voucher codes from Awin Publisher API (`POST /publisher/{id}/promotions`)
and Sovrn Commerce (`GET https://viglink.io/coupons/product`) into structured eligibility rules,
allowing both backend and iOS to determine accurately which coupons apply to a given product/offer.
"""

from __future__ import annotations

import hashlib
import logging
import os
import re
import urllib.parse
from datetime import datetime, timezone
from typing import Any, Dict, Iterable, List, Optional, Tuple

from dotenv import load_dotenv

from fitmatch.affiliate import (
    affiliate_manager,
    normalize_store_id,
    resolve_store_id_from_awin_name,
    resolve_store_id_from_url,
)

load_dotenv()

logger = logging.getLogger("fitmatch.coupons")

# Known sports, sneaker, outdoor, and streetwear brands for deterministic extraction
KNOWN_BRANDS: Tuple[Tuple[str, str], ...] = (
    (r"\badidas\s*originals\b|\badidas\b", "adidas"),
    (r"\bnike\b", "nike"),
    (r"\bair\s*jordan\b|\bjordan\b", "jordan"),
    (r"\bnew\s*balance\b", "new balance"),
    (r"\basics\b", "asics"),
    (r"\bpuma\b", "puma"),
    (r"\bvans\b", "vans"),
    (r"\btimberland\b", "timberland"),
    (r"\bsalomon\b", "salomon"),
    (r"\bhoka(?:\s*one\s*one)?\b", "hoka"),
    (r"\bbrooks\b", "brooks"),
    (r"\bsaucony\b", "saucony"),
    (r"\bmizuno\b", "mizuno"),
    (r"\bon\s*running\b|\bon\s*cloud\b", "on running"),
    (r"\bconverse\b", "converse"),
    (r"\breebok\b", "reebok"),
    (r"\bunder\s*armour\b", "under armour"),
    (r"\bthe\s*north\s*face\b|\bnorth\s*face\b", "the north face"),
    (r"\bpatagonia\b", "patagonia"),
    (r"\bcolumbia\b", "columbia"),
    (r"\bcarhartt(?:\s*wip)?\b", "carhartt"),
    (r"\blacoste\b", "lacoste"),
    (r"\bpolo\s*ralph\s*lauren\b|\bralph\s*lauren\b", "ralph lauren"),
    (r"\bcalvin\s*klein\b", "calvin klein"),
    (r"\btommy\s*hilfiger\b", "tommy hilfiger"),
    (r"\bdr\.?\s*martens\b", "dr. martens"),
    (r"\bbirkenstock\b", "birkenstock"),
    (r"\bcrocs\b", "crocs"),
    (r"\boakley\b", "oakley"),
    (r"\bgarmin\b", "garmin"),
    (r"\bpolar\b", "polar"),
    (r"\bsuunto\b", "suunto"),
    (r"\bwilson\b", "wilson"),
    (r"\bbabolat\b", "babolat"),
    (r"\bhead\b", "head"),
    (r"\byonex\b", "yonex"),
    (r"\bspecialized\b", "specialized"),
    (r"\bcannondale\b", "cannondale"),
    (r"\bscott\b", "scott"),
    (r"\bcastelli\b", "castelli"),
    (r"\bgore(?:\s*wear)?\b", "gore"),
    (r"\bleatt\b", "leatt"),
    (r"\bea7\b|\bemporio\s*armani\b", "ea7"),
    (r"\bchampion\b", "champion"),
    (r"\bfila\b", "fila"),
    (r"\bdiadora\b", "diadora"),
    (r"\bkappa\b", "kappa"),
    (r"\barena\b", "arena"),
    (r"\bspeedo\b", "speedo"),
    (r"\bellesse\b", "ellesse"),
    (r"\bk[\-\s]*way\b", "k-way"),
    (r"\bnapapijri\b", "napapijri"),
    (r"\barc'?teryx\b", "arcteryx"),
    (r"\bmammut\b", "mammut"),
    (r"\bsalewa\b", "salewa"),
    (r"\bla\s*sportiva\b", "la sportiva"),
    (r"\bscarpa\b", "scarpa"),
    (r"\bmerrell\b", "merrell"),
    (r"\bkeen\b", "keen"),
    (r"\bnew\s*era\b", "new era"),
    (r"\bstussy\b", "stussy"),
    (r"\bpalace\b", "palace"),
    (r"\bstone\s*island\b", "stone island"),
    (r"\bc\.?p\.?\s*company\b", "cp company"),
    (r"\bdickies\b", "dickies"),
    (r"\blevi'?s\b", "levis"),
    (r"\bkarhu\b", "karhu"),
    (r"\bautry\b", "autry"),
    (r"\bveja\b", "veja"),
    (r"\baxel\s*arigato\b", "axel arigato"),
    (r"\bsporty\s*&\s*rich\b", "sporty & rich"),
    (r"\bu\.?g\.?g\.?\b|\bugg\b", "ugg"),
    (r"\bclarks\b", "clarks"),
    (r"\bfila\b", "fila"),
)

# Monobrand stores whose own name in promo titles should not restrict product brand matching
MONOBRAND_STORES = frozenset({"adidas", "nike", "puma"})

IT_ALLOWED_REGION_CODES = frozenset({"IT", "ITA", "ITALY", "ITALIA", "ALL", "GLOBAL", "EU", "EUROPE"})


def _parse_iso_dt(raw: Any) -> Optional[datetime]:
    if not raw or not isinstance(raw, str):
        return None
    s = raw.strip()
    if not s:
        return None
    try:
        if s.endswith("Z"):
            s = s[:-1] + "+00:00"
        dt = datetime.fromisoformat(s)
        if dt.tzinfo is None:
            dt = dt.replace(tzinfo=timezone.utc)
        return dt.astimezone(timezone.utc)
    except Exception:
        return None


def _normalize_brand_token(raw: Optional[str]) -> str:
    if not raw:
        return ""
    low = raw.strip().lower()
    for pat, canon in KNOWN_BRANDS:
        if re.search(pat, low, re.I):
            return canon
    return re.sub(r"\s+", " ", low)


def _extract_brands_from_text(text: str) -> List[str]:
    found: List[str] = []
    if not text:
        return found
    for pat, canon in KNOWN_BRANDS:
        if re.search(pat, text, re.I) and canon not in found:
            found.append(canon)
    return found


def _extract_categories(text: str, raw_categories: Optional[Iterable[Any]] = None) -> List[str]:
    cats: List[str] = []
    chunks = [text or ""]
    if raw_categories:
        for item in raw_categories:
            if isinstance(item, dict):
                chunks.append(str(item.get("name") or item.get("categoryName") or ""))
            else:
                chunks.append(str(item or ""))
    joined = " ".join(chunks).lower()

    if re.search(r"\b(?:shoes?|sneakers?|footwear|scarpe|calzature|running shoes|boots)\b", joined):
        cats.append("shoes")
    if re.search(r"\b(?:apparel|clothing|abbigliamento|jackets?|hoodies?|t-?shirts?|pants|shorts|giacche|maglie|felpe|denim|jeans)\b", joined):
        cats.append("apparel")
    if re.search(r"\b(?:gear|equipment|accessories|attrezzatura|accessori|caschi|helmets|zaini|bags|bikes?|bici|racquets?|racchette)\b", joined):
        cats.append("gear")
    return cats


def parse_coupon_rules(
    title: str,
    description: str = "",
    terms: str = "",
    offer_type: str = "voucher",
    code: Optional[str] = None,
    categories: Optional[Iterable[Any]] = None,
    store_id: Optional[str] = None,
) -> Dict[str, Any]:
    """
    Deterministically extract structured coupon eligibility & discount rules from
    Awin / Sovrn promotional metadata (`title`, `description`, `terms`).
    """
    title_clean = (title or "").strip()
    desc_clean = (description or "").strip()
    terms_clean = (terms or "").strip()
    primary_text = f"{title_clean} {desc_clean}".strip()
    full_text = f"{primary_text} {terms_clean}".strip()
    sid = normalize_store_id(store_id) or ""

    # 1. Min spend detection (must come before fixed discount extraction so €100 threshold isn't mistaken for €100 off)
    min_spend: Optional[float] = None
    min_spend_patterns = (
        r"(?:mov|minimum\s+order\s+value|min(?:imum)?\.?\s*(?:spend|order|purchase)|spend(?:\s+at\s+least|\s+over)?|orders?\s*(?:over|above|of)|spesa\s+minima(?:\s+di)?|ordine\s+minimo(?:\s+di)?|ordini\s*(?:superiori\s*a|da|sopra\s*i?)|minimo\s+d['’]?acquisto)\s*[:\-]?\s*(?:[€£]\s*)?(\d{1,4}(?:[.,]\d{1,2})?)\s*(?:€|eur|£)?",
        r"(?:€|eur)\s*(\d{1,4}(?:[.,]\d{1,2})?)\s*\+",
        r"(\d{1,4}(?:[.,]\d{1,2})?)\s*(?:€|eur)\s*(?:or\s+more|o\s+pi[uù]|\+)",
    )
    for pat in min_spend_patterns:
        m = re.search(pat, full_text, re.I)
        if m:
            try:
                val = float(m.group(1).replace(",", "."))
                if 5.0 <= val <= 5000.0:
                    min_spend = round(val, 2)
                    break
            except Exception:
                pass

    # 2. Discount type & value
    discount_type = "unknown"
    discount_value: Optional[float] = None

    pct_match = re.search(r"(?<!\d)(\d{1,2}(?:[.,]\d{1,2})?)\s*%", primary_text) or re.search(
        r"(?<!\d)(\d{1,2}(?:[.,]\d{1,2})?)\s*%", full_text
    )
    if pct_match:
        try:
            pct = float(pct_match.group(1).replace(",", "."))
            if 1.0 <= pct <= 90.0:
                discount_type = "percent"
                discount_value = round(pct, 2)
        except Exception:
            pass

    if discount_type == "unknown":
        # Strip out min-spend clauses before scanning fixed EUR discount amounts
        text_no_min = full_text
        for pat in min_spend_patterns:
            text_no_min = re.sub(pat, " ", text_no_min, flags=re.I)
        fixed_match = re.search(
            r"(?:sconto|save|extra|risparmia|off|-\s*)?\s*(?:€\s*(\d{1,4}(?:[.,]\d{1,2})?)|(\d{1,4}(?:[.,]\d{1,2})?)\s*(?:€|eur))\s*(?:off|di\s+sconto|sconto)?",
            text_no_min,
            re.I,
        )
        if fixed_match:
            raw_num = fixed_match.group(1) or fixed_match.group(2)
            try:
                amt = float(raw_num.replace(",", "."))
                if 1.0 <= amt <= 1000.0 and (min_spend is None or abs(amt - min_spend) > 0.01):
                    discount_type = "fixed"
                    discount_value = round(amt, 2)
            except Exception:
                pass

    if discount_type == "unknown" and re.search(
        r"\b(?:free\s*(?:shipping|delivery)|spedizione\s*gratuit[ao]|consegna\s*gratuit[ao])\b",
        full_text,
        re.I,
    ):
        discount_type = "free_shipping"

    # 3. Sale / Full-price restrictions
    text_without_sale_exclusions = re.sub(
        r"\b(?:exclud(?:ing|es)?|esclus[ie]|not\s+valid\s+on|non\s+valido\s+su|except|tranne)\s+(?:sale|discounted|outlet|saldi|gi[aà]\s+scontat[ie]|promo)[^\.,;]*",
        " ",
        full_text,
        flags=re.I,
    )
    only_full_price = bool(
        re.search(
            r"\b(?:full[\s\-]*price(?:\s+only)?|prezzo\s+pieno|non\s+scontat[ie]|exclud(?:ing|es?)\s+(?:sale|discounted|outlet)|esclus[ie]\s+(?:i\s+)?(?:saldi|scontat[ie]|outlet)|not\s+valid\s+on\s+sale|non\s+cumulabile\s+con\s+(?:altre\s+promozioni|saldi))\b",
            full_text,
            re.I,
        )
    )
    only_sale_items = bool(
        not only_full_price
        and re.search(
            r"\b(?:extra\s+\d{1,2}\s*%\s*off\s+sale|sale\s+items|on\s+sale\s+items|su(?:i|gli)?\s+(?:articoli\s+in\s+)?sald[io]|prodotti\s+(?:in\s+saldo|gi[aà]\s+scontat[ie])|articles?\s+in\s+saldo|clearance|outlet\s+items|markdown)\b",
            text_without_sale_exclusions,
            re.I,
        )
    )

    # 4. Excluded vs Included brands
    excluded_brands: List[str] = []
    for excl_m in re.finditer(
        r"(?:exclud(?:ing|es?|ed)?|esclus[ieo]?|not\s+valid\s+(?:on|for)|non\s+valido\s+(?:su|per)|except|tranne)\s*[:\-]?\s*([^\.;\n]{3,140})",
        full_text,
        re.I,
    ):
        for b in _extract_brands_from_text(excl_m.group(1)):
            if b not in excluded_brands:
                excluded_brands.append(b)

    # Only extract included brands from title/description (never noisy store boilerplate in terms)
    applies_to_brands: List[str] = []
    for b in _extract_brands_from_text(primary_text):
        if b in excluded_brands:
            continue
        if sid in MONOBRAND_STORES and b == sid:
            continue
        if b not in applies_to_brands:
            applies_to_brands.append(b)

    # 5. Categories
    applies_to_categories = _extract_categories(primary_text, raw_categories=categories)

    # 6. Match confidence
    has_vague_qualifier = bool(
        re.search(
            r"\b(?:selected|selezionat[ie]|fino\s+al|up\s+to|some\s+(?:articles?|items?|styles?|products?)\s+excluded|alcuni\s+(?:articoli|prodotti)\s*(?:esclusi)?|exclusions?\s+apply|esclusioni\s+applicabili|t&c\s*apply|terms\s+apply|in\s+app\s+only|solo\s+(?:da\s+)?app|first\s+(?:app\s+)?(?:order|purchase)|primo\s+ordine|new\s+customers?)\b",
            full_text,
            re.I,
        )
    )
    has_specific_rule = bool(applies_to_brands or excluded_brands or only_sale_items or only_full_price or applies_to_categories)
    if has_vague_qualifier or min_spend is not None or offer_type == "promotion" and not (applies_to_brands or only_sale_items):
        match_confidence = "conditional"
    elif has_specific_rule:
        match_confidence = "exact"
    else:
        match_confidence = "store_wide"

    return {
        "discount_type": discount_type,
        "discount_value": discount_value,
        "min_spend": min_spend,
        "only_sale_items": only_sale_items,
        "only_full_price": only_full_price,
        "applies_to_brands": applies_to_brands,
        "excluded_brands": excluded_brands,
        "applies_to_categories": applies_to_categories,
        "match_confidence": match_confidence,
        "has_code": bool(code and str(code).strip()),
    }


def _region_matches_italy(regions: Any) -> bool:
    if not regions:
        return True
    if not isinstance(regions, list):
        return True
    cleaned = [str(r or "").strip().upper() for r in regions if str(r or "").strip()]
    if not cleaned:
        return True
    return any(r in IT_ALLOWED_REGION_CODES for r in cleaned)


def evaluate_coupon_for_offer(
    coupon: Dict[str, Any],
    *,
    store_id: str,
    price: float,
    original_price: Optional[float] = None,
    discount_pct: Optional[float] = None,
    brand: Optional[str] = None,
    category: Optional[str] = None,
    title: Optional[str] = None,
    now: Optional[datetime] = None,
) -> Optional[Dict[str, Any]]:
    """
    Evaluate whether a normalized coupon applies to a specific store offer.
    Returns an enriched eligibility dict or `None` if incompatible.
    """
    if not coupon or not coupon.get("is_active", True):
        return None
    c_sid = normalize_store_id(coupon.get("store_id"))
    t_sid = normalize_store_id(store_id)
    if not c_sid or not t_sid or c_sid != t_sid:
        return None

    status = str(coupon.get("status") or "active").lower()
    if status != "active":
        return None

    ref_now = now or datetime.now(timezone.utc)
    starts_at = _parse_iso_dt(coupon.get("starts_at"))
    ends_at = _parse_iso_dt(coupon.get("ends_at"))
    if starts_at and ref_now < starts_at:
        return None
    if ends_at and ref_now > ends_at:
        return None

    if not _region_matches_italy(coupon.get("regions")):
        return None

    # Product sale state
    is_on_sale = bool(
        (discount_pct is not None and float(discount_pct) > 0.5)
        or (original_price is not None and float(original_price) > float(price) + 0.01)
    )
    if coupon.get("only_sale_items") and not is_on_sale:
        return None
    if coupon.get("only_full_price") and is_on_sale:
        return None

    # Brand compatibility
    inferred_brands = set()
    norm_brand = _normalize_brand_token(brand)
    if norm_brand:
        inferred_brands.add(norm_brand)
    for b in _extract_brands_from_text(title or ""):
        inferred_brands.add(b)

    excluded = {_normalize_brand_token(b) for b in (coupon.get("excluded_brands") or []) if b}
    if excluded and inferred_brands and (inferred_brands & excluded):
        return None

    required_brands = {_normalize_brand_token(b) for b in (coupon.get("applies_to_brands") or []) if b}
    if required_brands:
        if not inferred_brands or not (inferred_brands & required_brands):
            return None

    # Category compatibility
    req_cats = {str(c).lower().strip() for c in (coupon.get("applies_to_categories") or []) if c}
    if req_cats and category:
        norm_cat = category.lower().strip()
        if norm_cat in ("shoes", "apparel", "gear") and norm_cat not in req_cats:
            return None

    # Min spend & estimated post-coupon price
    min_spend = float(coupon["min_spend"]) if coupon.get("min_spend") is not None else None
    meets_min_spend = min_spend is None or float(price) >= min_spend

    d_type = str(coupon.get("discount_type") or "unknown")
    d_val = float(coupon["discount_value"]) if coupon.get("discount_value") is not None else None
    estimated_final_price: Optional[float] = None
    estimated_savings: Optional[float] = None

    if meets_min_spend and float(price) > 0 and d_val and d_val > 0:
        if d_type == "percent" and d_val < 95:
            final_p = round(float(price) * (1.0 - d_val / 100.0), 2)
            if final_p > 0:
                estimated_final_price = final_p
                estimated_savings = round(float(price) - final_p, 2)
        elif d_type == "fixed" and d_val < float(price):
            final_p = round(max(0.01, float(price) - d_val), 2)
            estimated_final_price = final_p
            estimated_savings = round(float(price) - final_p, 2)

    confidence = str(coupon.get("match_confidence") or "conditional")
    if not meets_min_spend and min_spend is not None:
        reason = f"Valido su ordini da {min_spend:g} €+"
    elif confidence == "conditional":
        reason = "Verifica esclusioni nei termini"
    elif coupon.get("only_sale_items"):
        reason = "Extra sconto su articoli in saldo"
    elif required_brands:
        reason = f"Valido su {', '.join(sorted(b.title() for b in required_brands))}"
    else:
        reason = "Applicabile a questo articolo"

    return {
        **coupon,
        "meets_min_spend": meets_min_spend,
        "estimated_final_price": estimated_final_price,
        "estimated_savings": estimated_savings,
        "eligibility_reason": reason,
        "is_conditional": confidence == "conditional",
    }


def rank_coupons_for_offer(coupons: Iterable[Dict[str, Any]], **kwargs: Any) -> List[Dict[str, Any]]:
    """Filter and rank coupons for an offer, prioritizing actionable codes with highest savings."""
    matches: List[Dict[str, Any]] = []
    for c in coupons:
        evaluated = evaluate_coupon_for_offer(c, **kwargs)
        if evaluated is not None:
            matches.append(evaluated)

    def _sort_key(item: Dict[str, Any]) -> Tuple[int, int, int, float, str]:
        has_code = 1 if (item.get("code") or "").strip() else 0
        meets_min = 1 if item.get("meets_min_spend", True) else 0
        exactness = 2 if item.get("match_confidence") == "exact" else (1 if item.get("match_confidence") == "store_wide" else 0)
        savings = float(item.get("estimated_savings") or 0.0)
        ends = str(item.get("ends_at") or "9999-12-31")
        return (-has_code, -meets_min, -exactness, -savings, ends)

    matches.sort(key=_sort_key)
    return matches


class AwinCouponSyncer:
    """Fetches active & upcoming promotions/coupons from Awin Publisher API."""

    PROMOTIONS_URL_TMPL = "https://api.awin.com/publisher/{publisher_id}/promotions"

    def __init__(
        self,
        api_token: Optional[str] = None,
        publisher_id: Optional[str] = None,
    ):
        self.api_token = (
            api_token.strip()
            if api_token is not None
            else (os.getenv("AWIN_API_TOKEN") or os.getenv("AWIN_OAUTH_TOKEN") or "").strip()
        )
        self.publisher_id = (
            str(publisher_id).strip()
            if publisher_id is not None
            else (os.getenv("AWIN_PUBLISHER_ID") or "2519255").strip()
        )

    @property
    def is_configured(self) -> bool:
        return bool(self.api_token and self.publisher_id)

    def fetch_promotions_page(
        self,
        *,
        status: str = "active",
        page: int = 1,
        page_size: int = 100,
    ) -> Dict[str, Any]:
        import httpx

        url = self.PROMOTIONS_URL_TMPL.format(publisher_id=urllib.parse.quote(self.publisher_id, safe=""))
        payload = {
            "filters": {
                "membership": "joined",
                "status": status,
            },
            "pagination": {
                "page": page,
                "pageSize": page_size,
            },
        }
        headers = {
            "Authorization": f"Bearer {self.api_token}",
            "Content-Type": "application/json",
            "Accept": "application/json",
        }
        resp = httpx.post(url, headers=headers, json=payload, timeout=20.0)
        resp.raise_for_status()
        data = resp.json()
        return data if isinstance(data, dict) else {}

    def _build_store_lookup(self, db: Any) -> Tuple[Dict[str, Tuple[str, str]], Dict[str, str]]:
        """Return ({awin_merchant_id: (store_id, store_name)}, {store_id: store_name}) from Supabase stores."""
        mid_to_store: Dict[str, Tuple[str, str]] = {}
        id_to_name: Dict[str, str] = {}
        try:
            sb = getattr(db, "supabase", None)
            if sb is not None:
                res = sb._request("stores?select=id,name,awin_merchant_id", method="GET")
                if res.get("status") == 200 and isinstance(res.get("data"), list):
                    for row in res["data"]:
                        sid = normalize_store_id(row.get("id"))
                        sname = str(row.get("name") or sid or "").strip()
                        mid = str(row.get("awin_merchant_id") or "").strip()
                        if sid:
                            id_to_name[sid] = sname or sid
                        if sid and mid:
                            mid_to_store[mid] = (sid, sname or sid)
        except Exception as exc:
            logger.debug(f"[Coupons] Could not query stores table: {exc}")

        for sid, mid in affiliate_manager.awin_merchant_ids.items():
            nsid = normalize_store_id(sid)
            if nsid and mid and mid not in mid_to_store:
                mid_to_store[mid] = (nsid, id_to_name.get(nsid, nsid.title()))
        return mid_to_store, id_to_name

    def normalize_awin_promotion(
        self,
        raw: Dict[str, Any],
        *,
        default_status: str,
        mid_to_store: Dict[str, Tuple[str, str]],
        id_to_name: Dict[str, str],
    ) -> Optional[Dict[str, Any]]:
        if not isinstance(raw, dict):
            return None

        promo_id = str(raw.get("promotionId") or raw.get("id") or "").strip()
        if not promo_id:
            return None

        adv = raw.get("advertiser") or {}
        adv_id = str(adv.get("id") or raw.get("advertiserId") or "").strip()
        adv_name = str(adv.get("name") or raw.get("advertiserName") or "").strip()

        regions_raw = raw.get("regions") or {}
        def _extract_region_list(seq: Any) -> List[str]:
            codes: List[str] = []
            if not isinstance(seq, list):
                return codes
            for r in seq:
                if isinstance(r, dict):
                    val = str(r.get("countryCode") or r.get("code") or r.get("name") or "").strip().upper()
                    if val:
                        codes.append(val)
                elif r:
                    val = str(r).strip().upper()
                    if val:
                        codes.append(val)
            return codes

        if isinstance(regions_raw, dict):
            if regions_raw.get("all"):
                regions = ["ALL"]
            else:
                regions = _extract_region_list(regions_raw.get("list") or regions_raw.get("regionCodes") or [])
        elif isinstance(regions_raw, list):
            regions = _extract_region_list(regions_raw)
        else:
            regions = []

        if not _region_matches_italy(regions):
            return None

        landing_url = str(raw.get("url") or raw.get("landingPageUrl") or "").strip() or None
        tracking_url = str(raw.get("urlTracking") or raw.get("trackingUrl") or "").strip() or None

        store_id: Optional[str] = None
        store_name: str = adv_name
        if adv_id and adv_id in mid_to_store:
            store_id, store_name = mid_to_store[adv_id]
        if not store_id and adv_name:
            store_id = resolve_store_id_from_awin_name(adv_name)
        if not store_id and landing_url:
            store_id = resolve_store_id_from_url(landing_url)
        if not store_id:
            return None

        store_name = id_to_name.get(store_id) or store_name or store_id.title()
        offer_type = str(raw.get("type") or "promotion").strip().lower()
        if offer_type not in ("voucher", "promotion"):
            offer_type = "voucher" if raw.get("voucher") else "promotion"

        voucher_obj = raw.get("voucher") if isinstance(raw.get("voucher"), dict) else {}
        code = str(voucher_obj.get("code") or raw.get("code") or "").strip() or None
        if code and code.lower() in ("no code needed", "nessun codice", "none", "n/a"):
            code = None

        title = str(raw.get("title") or "").strip()
        description = str(raw.get("description") or "").strip()
        terms = str(raw.get("terms") or "").strip()
        if terms.lower() in {"k.a.", "k.a", "n/a", "na", "none", "-", "*", "**"}:
            terms = ""
        if not title:
            title = description or (f"Codice {code}" if code else "Promozione partner")

        rules = parse_coupon_rules(
            title=title,
            description=description,
            terms=terms,
            offer_type=offer_type,
            code=code,
            categories=raw.get("categories"),
            store_id=store_id,
        )

        starts_dt = _parse_iso_dt(raw.get("startDate") or raw.get("startsAt"))
        ends_dt = _parse_iso_dt(raw.get("endDate") or raw.get("endsAt"))
        now_dt = datetime.now(timezone.utc)

        if ends_dt and ends_dt < now_dt:
            resolved_status = "expired"
            is_active = False
        elif starts_dt and starts_dt > now_dt:
            resolved_status = "upcoming"
            is_active = True
        else:
            resolved_status = "upcoming" if default_status == "upcoming" else "active"
            is_active = resolved_status != "expired"

        affiliate_url = tracking_url
        if not affiliate_url and landing_url:
            affiliate_url = affiliate_manager.build_monetized_url(
                landing_url,
                store_id=store_id,
                offer_id=f"coupon_{promo_id}",
            )

        return {
            "id": f"awin:{promo_id}",
            "source": "awin",
            "external_id": promo_id,
            "store_id": store_id,
            "store_name": store_name,
            "awin_merchant_id": adv_id or affiliate_manager.get_awin_merchant_id(store_id=store_id),
            "offer_type": offer_type,
            "code": code,
            "title": title,
            "description": description or None,
            "terms": terms or None,
            "discount_type": rules["discount_type"],
            "discount_value": rules["discount_value"],
            "min_spend": rules["min_spend"],
            "only_sale_items": rules["only_sale_items"],
            "only_full_price": rules["only_full_price"],
            "applies_to_brands": rules["applies_to_brands"],
            "excluded_brands": rules["excluded_brands"],
            "applies_to_categories": rules["applies_to_categories"],
            "match_confidence": rules["match_confidence"],
            "is_verified": True,
            "regions": regions,
            "landing_url": landing_url,
            "affiliate_url": affiliate_url,
            "starts_at": starts_dt.isoformat() if starts_dt else None,
            "ends_at": ends_dt.isoformat() if ends_dt else None,
            "status": resolved_status,
            "is_active": is_active,
            "raw_payload": raw,
        }

    def sync_all(self, db: Any) -> Dict[str, Any]:
        """Fetch active and upcoming Awin promotions and upsert into `store_coupons`."""
        if not self.is_configured:
            logger.info("[Coupons] AWIN_API_TOKEN not configured — skipping Awin coupon sync.")
            return {"skipped": True, "reason": "missing_awin_api_token", "upserted": 0, "expired": 0}

        mid_to_store, id_to_name = self._build_store_lookup(db)
        normalized_by_id: Dict[str, Dict[str, Any]] = {}

        for status in ("active", "upcoming"):
            page = 1
            while True:
                payload = self.fetch_promotions_page(status=status, page=page, page_size=100)
                items = payload.get("data") or []
                for raw in items:
                    norm = self.normalize_awin_promotion(
                        raw,
                        default_status=status,
                        mid_to_store=mid_to_store,
                        id_to_name=id_to_name,
                    )
                    if norm:
                        # Active takes precedence if duplicated across queries
                        if norm["id"] not in normalized_by_id or norm["status"] == "active":
                            normalized_by_id[norm["id"]] = norm

                pagination = payload.get("pagination") or {}
                total = int(pagination.get("total") or 0)
                page_size = int(pagination.get("pageSize") or 100)
                if not items or (total and page * page_size >= total) or len(items) < page_size:
                    break
                page += 1
                if page > 25:
                    break

        rows = list(normalized_by_id.values())
        sb = getattr(db, "supabase", None)
        if sb is None:
            return {"skipped": True, "reason": "no_supabase", "fetched": len(rows)}

        rpc_res = sb.upsert_coupons("awin", rows, prune_missing=True)
        logger.info(f"[Coupons] Awin sync completed: fetched={len(rows)} rpc={rpc_res}")
        return {"skipped": False, "fetched": len(rows), **rpc_res}


class SovrnCouponClient:
    """
    On-demand client for Sovrn //Commerce Product Promo Codes API (`GET https://viglink.io/coupons/product`).
    Requires explicit `SOVRN_API_KEY` + `SOVRN_SECRET_KEY` (approved by Sovrn Support).
    """

    PRODUCT_COUPONS_URL = "https://viglink.io/coupons/product"

    def __init__(
        self,
        api_key: Optional[str] = None,
        secret_key: Optional[str] = None,
    ):
        self.api_key = (api_key if api_key is not None else os.getenv("SOVRN_API_KEY", "")).strip()
        self.secret_key = (
            secret_key
            if secret_key is not None
            else (os.getenv("SOVRN_SECRET_KEY") or os.getenv("SOVRN_API_SECRET") or "")
        ).strip()

    @property
    def is_configured(self) -> bool:
        return bool(self.api_key and self.secret_key)

    def parse_response_payload(
        self,
        payload: Any,
        *,
        store_id: str,
        store_name: str,
        product_url: str,
        include_unverified: bool = False,
    ) -> List[Dict[str, Any]]:
        if not isinstance(payload, dict):
            return []

        raw_coupons = payload.get("coupons") or payload.get("promo_codes") or payload.get("deals") or []
        if not isinstance(raw_coupons, list):
            return []

        sid = normalize_store_id(store_id) or store_id.lower()
        results: List[Dict[str, Any]] = []
        for entry in raw_coupons:
            if not isinstance(entry, dict):
                continue
            verified = bool(entry.get("verified") or entry.get("is_verified") or entry.get("status") == "verified")
            if not include_unverified and not verified:
                continue

            code = str(entry.get("code") or entry.get("promo_code") or "").strip() or None
            title = str(entry.get("title") or entry.get("description") or "").strip()
            desc = str(entry.get("description") or "").strip()
            terms = str(entry.get("terms") or entry.get("restrictions") or "").strip()
            if not title and not code:
                continue
            if not title:
                title = f"Codice {code}"

            rules = parse_coupon_rules(
                title=title,
                description=desc,
                terms=terms,
                offer_type="voucher" if code else "promotion",
                code=code,
                store_id=sid,
            )
            ends_dt = _parse_iso_dt(entry.get("expiration") or entry.get("expires_at") or entry.get("end_date"))
            aff_url = str(entry.get("url") or entry.get("affiliate_url") or entry.get("click_url") or "").strip() or None
            if not aff_url and product_url:
                aff_url = affiliate_manager.build_monetized_url(product_url, store_id=sid)

            key_seed = f"{sid}:{code or title}:{product_url}"
            short_hash = hashlib.sha256(key_seed.encode("utf-8")).hexdigest()[:16]
            results.append(
                {
                    "id": f"sovrn:{short_hash}",
                    "source": "sovrn",
                    "external_id": str(entry.get("id") or short_hash),
                    "store_id": sid,
                    "store_name": store_name or sid.title(),
                    "awin_merchant_id": None,
                    "offer_type": "voucher" if code else "promotion",
                    "code": code,
                    "title": title,
                    "description": desc or None,
                    "terms": terms or None,
                    "discount_type": rules["discount_type"],
                    "discount_value": rules["discount_value"],
                    "min_spend": rules["min_spend"],
                    "only_sale_items": rules["only_sale_items"],
                    "only_full_price": rules["only_full_price"],
                    "applies_to_brands": rules["applies_to_brands"],
                    "excluded_brands": rules["excluded_brands"],
                    "applies_to_categories": rules["applies_to_categories"],
                    "match_confidence": rules["match_confidence"],
                    "is_verified": verified,
                    "regions": ["IT", "ALL"],
                    "landing_url": product_url,
                    "affiliate_url": aff_url,
                    "starts_at": None,
                    "ends_at": ends_dt.isoformat() if ends_dt else None,
                    "status": "active",
                    "is_active": True,
                    "raw_payload": entry,
                }
            )
        return results

    def fetch_product_coupons(
        self,
        *,
        product_url: str,
        store_id: str,
        store_name: str = "",
        cuid: Optional[str] = None,
        include_unverified: bool = False,
        timeout: float = 3.5,
    ) -> List[Dict[str, Any]]:
        if not self.is_configured or not product_url:
            return []
        import httpx

        params: Dict[str, Any] = {
            "api_key": self.api_key,
            "product_url": product_url,
            "include_unverified": "true" if include_unverified else "false",
        }
        if cuid:
            params["cuid"] = cuid

        try:
            resp = httpx.get(
                self.PRODUCT_COUPONS_URL,
                headers={
                    "Authorization": f"secret {self.secret_key}",
                    "Accept": "application/json",
                },
                params=params,
                timeout=timeout,
            )
            if resp.status_code in (401, 403, 404):
                logger.debug(f"[Coupons] Sovrn returned HTTP {resp.status_code} for {product_url}")
                return []
            resp.raise_for_status()
            return self.parse_response_payload(
                resp.json(),
                store_id=store_id,
                store_name=store_name,
                product_url=product_url,
                include_unverified=include_unverified,
            )
        except Exception as exc:
            logger.debug(f"[Coupons] Sovrn product lookup skipped ({exc})")
            return []
