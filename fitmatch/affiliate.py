"""
FitMatch Affiliate Marketing & Outbound Redirect Engine.
Supports dual-network programmatic monetization with deterministic priority:
1. Awin Direct (`awin1.com/cread.php`) for joined Awin advertisers (100% direct commission,
   per-click `clickref` CUID attribution, auto-discovery of Merchant IDs from Awin Datafeed API
   or explicit `AWIN_MERCHANT_IDS` mapping).
2. Sovrn //Commerce (`redirect.viglink.com`) automatic fallback for all other partner stores.
3. Clean direct merchant URL fallback when no affiliate credentials apply.
"""

import csv
import hashlib
import io
import json
import logging
import os
import re
import threading
import time
import urllib.parse
import uuid
from typing import Any, Dict, Optional

from dotenv import load_dotenv

load_dotenv()

logger = logging.getLogger("fitmatch.affiliate")

# Canonical FitMatch store_id aliases & domain stems for Awin advertiser resolution.
STORE_DOMAIN_TO_ID: Dict[str, str] = {
    "cisalfasport.it": "cisalfa",
    "nike.com": "nike",
    "adidas.it": "adidas",
    "bstn.com": "bstn",
    "footpatrol.it": "footpatrol",
    "footpatrol.com": "footpatrol",
    "solebox.com": "solebox",
    "sportler.com": "sportler",
    "decathlon.it": "decathlon",
    "puma.com": "puma",
    "deporvillage.it": "deporvillage",
    "alltricks.it": "alltricks",
    "maxisport.com": "maxisport",
    "misterrunning.com": "misterrunning",
    "nencinisport.it": "nencini",
    "top4running.it": "top4running",
    "runningwarehouse.eu": "runningwarehouse",
    "tradeinn.com": "tradeinn",
    "df-sportspecialist.it": "df_sportspecialist",
    "sportit.com": "sportit",
    "tennis-point.it": "tennis_point",
    "basketballstore.net": "basketballstore",
    "nonsolosport.it": "nonsolosport",
    "nonsolosport.com": "nonsolosport",
    "intersport.it": "intersport",
    "bshopzone.it": "bshopzone",
    "bshopzone.com": "bshopzone",
    "all4cycling.com": "all4cycling",
    "evolutionbikes.it": "evolutionbikes",
    "i-run.it": "irun",
    "mistertennis.com": "mistertennis",
    "oliunid.it": "oliunid",
    "athletic.it": "athletic",
    "animasportiva.com": "animasportiva",
    "pennenteoutdoor.it": "pennenteoutdoor",
    "space23.it": "space23",
    "pro-mstore.com": "promstore",
    "padelproshop.com": "padelproshop",
}

STORE_ID_ALIASES: Dict[str, str] = {
    "df_sport": "df_sportspecialist",
    "tennispoint": "tennis_point",
    "cisalfa sport": "cisalfa",
    "nencini sport": "nencini",
    "mister tennis": "mistertennis",
    "anima sportiva": "animasportiva",
    "pennente outdoor": "pennenteoutdoor",
    "pro-m store": "promstore",
    "pro-mstore": "promstore",
    "padel pro shop": "padelproshop",
    "athletic milano": "athletic",
}

# Patterns matching Awin Advertiser Names (e.g. "Cisalfa Sport IT", "Nike IT", "adidas IT", "BSTN IT")
AWIN_ADVERTISER_PATTERNS: list[tuple[str, str]] = [
    (r"\bcisalfa\b", "cisalfa"),
    (r"\bnike\b", "nike"),
    (r"\badidas\b", "adidas"),
    (r"\bbstn\b", "bstn"),
    (r"\bfootpatrol\b", "footpatrol"),
    (r"\bsolebox\b", "solebox"),
    (r"\bsportler\b", "sportler"),
    (r"\bdecathlon\b", "decathlon"),
    (r"\bpuma\b", "puma"),
    (r"\bdeporvillage\b", "deporvillage"),
    (r"\balltricks\b", "alltricks"),
    (r"\bmaxi\s*sport\b", "maxisport"),
    (r"\bmister\s*running\b", "misterrunning"),
    (r"\bnencini\b", "nencini"),
    (r"\btop4running\b", "top4running"),
    (r"\brunning\s*warehouse\b", "runningwarehouse"),
    (r"\b(tradeinn|runnerinn|bikeinn|trekkinn|smashinn|goalinn|snowinn|swiminn)\b", "tradeinn"),
    (r"\bdf\s*sport\b", "df_sportspecialist"),
    (r"\bsportit\b", "sportit"),
    (r"\btennis[\s\-]*point\b", "tennis_point"),
    (r"\bbasketball\s*store\b", "basketballstore"),
    (r"\bnon\s*solo\s*sport\b", "nonsolosport"),
    (r"\bintersport\b", "intersport"),
    (r"\bbshopzone\b", "bshopzone"),
    (r"\ball4cycling\b", "all4cycling"),
    (r"\bevolution\s*bikes\b", "evolutionbikes"),
    (r"\bi[\-\s]*run\b", "irun"),
    (r"\bmister\s*tennis\b", "mistertennis"),
    (r"\boliun[iì]d\b", "oliunid"),
    (r"\bathletic(?:\s+milano)?\b", "athletic"),
    (r"\banima\s*sportiva\b", "animasportiva"),
    (r"\bpennente(?:\s+outdoor)?\b", "pennenteoutdoor"),
    (r"\bspace\s*23\b", "space23"),
    (r"\bpro[\-\s]*m(?:\s*store)?\b", "promstore"),
    (r"\bpadel\s*pro\s*shop\b", "padelproshop"),
]


def _is_awin_tracking_url(target_url: str) -> bool:
    """Return True when target_url is already an Awin cread.php tracking URL."""
    if not target_url:
        return False
    parsed = urllib.parse.urlparse(target_url.strip())
    return "awin1.com" in (parsed.netloc or "").lower() and "cread.php" in (parsed.path or "").lower()


def normalize_store_id(store_id: Optional[str]) -> Optional[str]:
    if not store_id:
        return None
    low = store_id.strip().lower()
    if not low:
        return None
    return STORE_ID_ALIASES.get(low, low)


def resolve_store_id_from_awin_name(advertiser_name: str, language: str = "", primary_region: str = "") -> Optional[str]:
    """Map an Awin Advertiser Name (e.g. 'Cisalfa Sport IT', 'adidas IT') to a FitMatch store_id."""
    name = (advertiser_name or "").strip()
    if not name:
        return None
    low = name.lower()

    # Reject non-Italian regional programs when another country suffix is explicit
    # (e.g. "Nike UK", "adidas DE", "BSTN US") unless primary_region/language is Italian.
    region_low = (primary_region or "").strip().lower()
    lang_low = (language or "").strip().lower()
    if "solebox" in low and (region_low in {"it", "italy", "italia", "de", "en", "eu", ""} or lang_low in {"en", "de", "it", ""}):
        return "solebox"

    non_it_suffix = re.search(r"\b(uk|us|usa|de|fr|es|nl|be|at|ch|pl|se|dk|no|fi|pt|ie|au|ca|br|mx)\s*$", low)
    if non_it_suffix and region_low not in ("it", "italy", "italia") and not lang_low.startswith("it"):
        return None

    for pattern, sid in AWIN_ADVERTISER_PATTERNS:
        if re.search(pattern, low):
            return sid
    return None


def resolve_store_id_from_url(target_url: str) -> Optional[str]:
    """Infer FitMatch store_id from destination hostname."""
    if not target_url:
        return None
    host = (urllib.parse.urlparse(target_url.strip()).netloc or "").lower()
    if host.startswith("www."):
        host = host[4:]
    for domain, sid in STORE_DOMAIN_TO_ID.items():
        if host == domain or host.endswith("." + domain):
            return sid
    return None


def parse_awin_merchant_ids(raw: Optional[str]) -> Dict[str, str]:
    """Parse AWIN_MERCHANT_IDS from either JSON object or comma-separated `store:mid` string."""
    if not raw or not isinstance(raw, str):
        return {}
    cleaned = raw.strip()
    if not cleaned:
        return {}

    result: Dict[str, str] = {}
    if cleaned.startswith("{"):
        try:
            parsed = json.loads(cleaned)
            if isinstance(parsed, dict):
                for k, v in parsed.items():
                    sid = normalize_store_id(str(k))
                    mid = str(v).strip()
                    if sid and mid.isdigit():
                        result[sid] = mid
                return result
        except Exception:
            pass

    for part in re.split(r"[,;\n]+", cleaned):
        item = part.strip()
        if not item:
            continue
        sep = ":" if ":" in item else ("=" if "=" in item else None)
        if not sep:
            continue
        k, v = item.split(sep, 1)
        sid = normalize_store_id(k)
        mid = v.strip()
        if sid and mid.isdigit():
            result[sid] = mid
    return result


class AffiliateManager:
    """Manages outbound link monetization (Awin Direct + Sovrn fallback) and click attribution."""

    AWIN_CREAD_BASE = "https://www.awin1.com/cread.php"
    AWIN_DARWIN_FEED_LIST_TMPL = "https://ui.awin.com/productdata-darwin-download/publisher/{publisher_id}/{api_key}/1/feedList"
    AWIN_FEED_LIST_BASE = "https://productdata.awin.com/datafeed/list/apikey"

    def __init__(
        self,
        sovrn_api_key: Optional[str] = None,
        awin_publisher_id: Optional[str] = None,
        awin_merchant_ids: Optional[Dict[str, str]] = None,
        awin_datafeed_api_key: Optional[str] = None,
    ):
        self._sovrn_api_key = (
            sovrn_api_key.strip() if sovrn_api_key is not None else os.getenv("SOVRN_API_KEY", "").strip()
        )
        self.sovrn_base_url = "https://redirect.viglink.com"

        self._awin_publisher_id = (
            str(awin_publisher_id).strip()
            if awin_publisher_id is not None
            else os.getenv("AWIN_PUBLISHER_ID", "").strip()
        )
        self._awin_datafeed_api_key = (
            awin_datafeed_api_key.strip()
            if awin_datafeed_api_key is not None
            else os.getenv("AWIN_DATAFEED_API_KEY", "").strip()
        )
        if awin_merchant_ids is not None:
            self._static_awin_mids: Dict[str, str] = {
                normalize_store_id(k) or k.lower(): str(v).strip()
                for k, v in awin_merchant_ids.items()
                if str(v).strip().isdigit()
            }
        else:
            self._static_awin_mids = parse_awin_merchant_ids(os.getenv("AWIN_MERCHANT_IDS", ""))

        self._discovered_awin_mids: Dict[str, str] = {}
        self._discovery_ts: float = 0.0
        self._discovery_ttl: float = 6 * 3600.0
        self._discovery_lock = threading.Lock()

    @property
    def sovrn_api_key(self) -> str:
        if self._sovrn_api_key is not None:
            return self._sovrn_api_key
        return os.getenv("SOVRN_API_KEY", "").strip()

    @sovrn_api_key.setter
    def sovrn_api_key(self, value: str):
        self._sovrn_api_key = value.strip() if value is not None else ""

    @property
    def awin_publisher_id(self) -> str:
        return self._awin_publisher_id

    @awin_publisher_id.setter
    def awin_publisher_id(self, value: str):
        self._awin_publisher_id = str(value).strip() if value is not None else ""

    @property
    def awin_active(self) -> bool:
        return bool(self._awin_publisher_id and (self._static_awin_mids or self._discovered_awin_mids or self._awin_datafeed_api_key))

    @property
    def awin_merchant_ids(self) -> Dict[str, str]:
        merged = dict(self._discovered_awin_mids)
        merged.update(self._static_awin_mids)
        return merged

    def reload_key(self):
        """Reload affiliate keys & Awin mapping from environment at runtime."""
        self._sovrn_api_key = os.getenv("SOVRN_API_KEY", "").strip()
        self._awin_publisher_id = os.getenv("AWIN_PUBLISHER_ID", "").strip()
        self._awin_datafeed_api_key = os.getenv("AWIN_DATAFEED_API_KEY", "").strip()
        self._static_awin_mids = parse_awin_merchant_ids(os.getenv("AWIN_MERCHANT_IDS", ""))
        self._discovery_ts = 0.0

    def _discover_awin_merchant_ids_if_needed(self) -> None:
        """Lazily fetch joined Awin Advertiser IDs from Awin's master datafeed list CSV."""
        if not self._awin_publisher_id or not self._awin_datafeed_api_key:
            return
        now = time.monotonic()
        if self._discovery_ts > 0 and (now - self._discovery_ts) < self._discovery_ttl:
            return
        with self._discovery_lock:
            now = time.monotonic()
            if self._discovery_ts > 0 and (now - self._discovery_ts) < self._discovery_ttl:
                return
            self._discovery_ts = now
            try:
                from curl_cffi import requests as cffi_requests

                candidate_urls = [
                    self.AWIN_DARWIN_FEED_LIST_TMPL.format(
                        publisher_id=urllib.parse.quote(self._awin_publisher_id, safe=""),
                        api_key=urllib.parse.quote(self._awin_datafeed_api_key, safe=""),
                    ),
                    f"{self.AWIN_FEED_LIST_BASE}/{urllib.parse.quote(self._awin_datafeed_api_key, safe='')}",
                ]
                csv_text = ""
                for list_url in candidate_urls:
                    resp = cffi_requests.get(list_url, timeout=10)
                    if resp.status_code == 200 and resp.text and "Advertiser ID" in resp.text[:500]:
                        csv_text = resp.text
                        break
                if not csv_text:
                    logger.warning("[Awin] Feed list discovery failed across candidate endpoints.")
                    return

                reader = csv.DictReader(io.StringIO(csv_text))
                discovered: Dict[str, str] = {}
                for row in reader:
                    status = str(row.get("Membership Status") or row.get("membership_status") or "").strip().lower()
                    if status and status not in ("joined", "active"):
                        continue
                    mid = str(row.get("Advertiser ID") or row.get("advertiser_id") or "").strip()
                    name = str(row.get("Advertiser Name") or row.get("advertiser_name") or "").strip()
                    lang = str(row.get("Language") or row.get("language") or "").strip()
                    region = str(row.get("Primary Region") or row.get("primary_region") or "").strip()
                    if not mid.isdigit():
                        continue
                    sid = resolve_store_id_from_awin_name(name, language=lang, primary_region=region)
                    if sid and sid not in discovered:
                        discovered[sid] = mid
                if discovered:
                    self._discovered_awin_mids = discovered
                    logger.info(f"[Awin] Auto-discovered {len(discovered)} joined merchant IDs: {sorted(discovered.keys())}")
            except Exception as exc:
                logger.debug(f"[Awin] Auto-discovery skipped due to transient error: {exc}")

    def get_awin_merchant_id(self, store_id: Optional[str] = None, target_url: str = "") -> Optional[str]:
        """Resolve Awin Merchant ID (`awinmid`) for a store or destination URL."""
        if not self._awin_publisher_id:
            return None

        candidates: list[str] = []
        for cand in (normalize_store_id(store_id), resolve_store_id_from_url(target_url)):
            if cand and cand not in candidates:
                candidates.append(cand)
        if not candidates:
            return None

        for cand in candidates:
            if cand in self._static_awin_mids:
                return self._static_awin_mids[cand]

        self._discover_awin_merchant_ids_if_needed()
        for cand in candidates:
            mid = self._discovered_awin_mids.get(cand)
            if mid:
                return mid
        return None

    def generate_cuid(
        self,
        store_id: Optional[str] = None,
        offer_id: Optional[str] = None,
        device_id: Optional[str] = None,
    ) -> str:
        """
        Generate a compact CUID / clickref for affiliate reporting.
        Max 32 alphanumeric/underscore characters.
        Format: fm_<clean_store>_<12char_hash>
        """
        store_part = (store_id or "gen").lower()
        store_part = re.sub(r"[^a-z0-9]", "", store_part)[:10]

        seed = f"{store_id}:{offer_id}:{device_id}:{uuid.uuid4().hex}"
        unique_hash = hashlib.sha256(seed.encode("utf-8")).hexdigest()[:12]

        cuid = f"fm_{store_part}_{unique_hash}"
        return cuid[:32]

    def build_awin_url(self, target_url: str, merchant_id: str, cuid: str) -> str:
        """Build an official Awin cread.php deeplink with `clickref` attribution."""
        clean_url = target_url.strip()
        parsed = urllib.parse.urlparse(clean_url)
        # Avoid double-wrapping if destination is already an Awin tracking URL
        if "awin1.com" in (parsed.netloc or "").lower() and "cread.php" in (parsed.path or "").lower():
            qs = urllib.parse.parse_qs(parsed.query, keep_blank_values=True)
            qs["clickref"] = [cuid]
            new_query = urllib.parse.urlencode(qs, doseq=True)
            return urllib.parse.urlunparse(parsed._replace(query=new_query))

        params = {
            "awinmid": str(merchant_id).strip(),
            "awinaffid": self._awin_publisher_id,
            "clickref": cuid,
            "ued": clean_url,
        }
        return f"{self.AWIN_CREAD_BASE}?{urllib.parse.urlencode(params)}"

    def build_monetized_url(
        self,
        target_url: str,
        store_id: Optional[str] = None,
        offer_id: Optional[str] = None,
        device_id: Optional[str] = None,
        cuid: Optional[str] = None,
    ) -> str:
        """
        Monetize a merchant URL using Awin Direct first (when joined/configured),
        falling back to Sovrn //Commerce, and finally to the clean direct merchant URL.
        """
        if not target_url:
            return ""

        clean_url = target_url.strip()
        tracking_cuid = cuid or self.generate_cuid(store_id=store_id, offer_id=offer_id, device_id=device_id)

        # 1a. Already-wrapped Awin cread.php URLs must never fall through to Sovrn
        if _is_awin_tracking_url(clean_url):
            return self.build_awin_url(clean_url, merchant_id="", cuid=tracking_cuid)

        # 1b. Priority: Awin Direct (higher commission & direct advertiser attribution)
        awin_mid = self.get_awin_merchant_id(store_id=store_id, target_url=clean_url)
        if awin_mid and self._awin_publisher_id:
            return self.build_awin_url(clean_url, merchant_id=awin_mid, cuid=tracking_cuid)

        # 2. Fallback: Sovrn //Commerce universal link wrapper
        key = self.sovrn_api_key
        if key:
            params = {
                "key": key,
                "u": clean_url,
                "cuid": tracking_cuid,
            }
            return f"{self.sovrn_base_url}?{urllib.parse.urlencode(params)}"

        # 3. Clean direct merchant URL fallback
        return clean_url

    def get_active_network(self, store_id: Optional[str] = None, target_url: str = "") -> str:
        """Return which monetization network will handle this store ('awin', 'sovrn', or 'direct')."""
        if _is_awin_tracking_url(target_url) or self.get_awin_merchant_id(store_id=store_id, target_url=target_url):
            return "awin"
        if self.sovrn_api_key:
            return "sovrn"
        return "direct"


# Global singleton instance
affiliate_manager = AffiliateManager()
