import logging
import re
import threading
import time
import unicodedata
import urllib.parse
from concurrent.futures import ThreadPoolExecutor
from typing import Any, Dict, List, Optional, Tuple

from fitmatch.models import Offer, clean_image_url
from fitmatch.scrapers.base import BaseScraper

logger = logging.getLogger("fitmatch.scraper.puma")


class PumaScraper(BaseScraper):
    """Scraper for Puma Italy (eu.puma.com/it/it) — Official brand flagship store."""

    store_id = "puma"
    store_name = "Puma"
    base_url = "https://eu.puma.com/it/it"
    graphql_url = "https://eu.puma.com/api/graphql"
    rating = 1.5
    review_count = 3200
    formatted_review_count = "3,2K"
    card_theme = "colored"
    accent_color = "#181818"
    free_shipping_threshold = 50.0
    standard_shipping_cost = 4.95
    courier = "DHL"
    country = "IT"
    logo_url = "https://goopfdvnqhdmsoutkldp.supabase.co/storage/v1/object/public/store-logos/puma.png"

    _TOKEN_TTL_SECONDS = 1200  # 20 minutes

    _COMPETITOR_BRANDS = (
        "nike", "adidas", "hoka", "asics", "salomon", "brooks", "saucony",
        "mizuno", "garmin", "polar", "suunto", "coros", "babolat", "wilson",
        "head", "yonex", "new balance", "on running", "under armour",
        "la sportiva", "altra", "oakley", "bullpadel", "nox", "arena",
        "speedo", "atomic", "rossignol", "nordica",
    )

    _GUEST_LOGON_QUERY = """
    mutation GuestLogon {
      guestLogon {
        accessToken
        refreshToken
        customerId
        customerContext {
          hashKey
        }
      }
    }
    """

    _SEARCH_PRODUCTS_QUERY = """
    query searchProducts($location: String!, $limit: Int!, $startIndex: Int!, $sort: String!, $customAttributes: [ProductSearchInputCustom!], $context: ProductSearchInputContext!) {
      searchProducts(input: {location: $location, startIndex: $startIndex, limit: $limit, sort: $sort, customAttributes: $customAttributes, context: $context}) {
        itemsSection {
          results {
            totalItems
            startIndex
            viewSize
          }
          items {
            id
            productSearchHit {
              id
              masterId
              color
              masterProduct {
                id
                name
                header
                brand
                orderable
                primaryCategoryId
                productDivision
              }
              variantProduct {
                id
                masterId
                name
                header
                colorName
                colorValue
                orderable
                styleNumber
                productDiscountPercentage
                preview
                images {
                  href
                }
                productPrice {
                  price
                  salePrice
                  isSalePriceElapsed
                }
              }
            }
          }
        }
      }
    }
    """

    _PRODUCT_DETAIL_QUERY = """
    query Product($id: ID!) {
      product(id: $id) {
        id
        name
        slug
        orderable
        variations {
          id
          masterId
          colorValue
          colorName
          gender
          orderable
          price
          salePrice
          productPrice {
            price
            salePrice
            isSalePriceElapsed
          }
          preview
          images {
            href
          }
          sizeGroups {
            label
            sizes {
              id
              label
              value
              orderable
              maxOrderableQuantity
            }
          }
        }
      }
    }
    """

    def __init__(self, timeout: int = 15):
        super().__init__(timeout=timeout)
        self.headers.update({
            "Accept": "application/graphql-response+json, application/json",
            "Accept-Language": "it-IT,it;q=0.9,en-US;q=0.8,en;q=0.7",
            "Origin": "https://eu.puma.com",
            "Referer": "https://eu.puma.com/it/it",
        })
        self._auth_lock = threading.Lock()
        self._auth_state: Optional[Dict[str, Any]] = None

    def _base_gql_headers(self, operation_name: str) -> Dict[str, str]:
        return {
            "User-Agent": self.headers.get("User-Agent", ""),
            "Accept-Language": self.headers.get("Accept-Language", "it-IT,it;q=0.9"),
            "Content-Type": "application/json",
            "Accept": "application/graphql-response+json, application/json",
            "Origin": "https://eu.puma.com",
            "Referer": "https://eu.puma.com/it/it",
            "locale": "it-IT",
            "puma-request-source": "web",
            "x-operation-name": operation_name,
        }

    def _invalidate_auth(self, expected_token: Optional[str] = None) -> None:
        with self._auth_lock:
            if expected_token is None or (self._auth_state and self._auth_state.get("access_token") == expected_token):
                self._auth_state = None

    def _ensure_guest_auth(self, force_refresh: bool = False) -> Optional[Dict[str, Any]]:
        """Acquire or return a cached thread-safe Puma guest session token."""
        now = time.time()
        with self._auth_lock:
            if not force_refresh and self._auth_state and self._auth_state.get("expires_at", 0) > now:
                return dict(self._auth_state)

            try:
                resp = self.session.post(
                    self.graphql_url,
                    headers=self._base_gql_headers("GuestLogon"),
                    json={"operationName": "GuestLogon", "query": self._GUEST_LOGON_QUERY},
                    impersonate="chrome",
                    timeout=self.timeout,
                )
                if resp.status_code != 200:
                    logger.warning(f"[Puma] GuestLogon HTTP {resp.status_code}")
                    return None
                payload = resp.json() or {}
                gl = (payload.get("data") or {}).get("guestLogon") or {}
                token = gl.get("accessToken")
                if not token:
                    logger.warning(f"[Puma] GuestLogon missing accessToken: {payload.get('errors')}")
                    return None
                state = {
                    "access_token": token,
                    "customer_id": str(gl.get("customerId") or ""),
                    "hash_key": str(((gl.get("customerContext") or {}).get("hashKey")) or ""),
                    "expires_at": now + self._TOKEN_TTL_SECONDS,
                }
                self._auth_state = state
                return dict(state)
            except Exception as e:
                logger.error(f"[Puma] GuestLogon error: {e}")
                return None

    def _gql_post(
        self,
        operation_name: str,
        query: str,
        variables: Optional[Dict[str, Any]] = None,
    ) -> Optional[Dict[str, Any]]:
        """Execute an authenticated GraphQL POST against eu.puma.com/api/graphql, retrying once on auth expiry."""
        for attempt in range(2):
            auth = self._ensure_guest_auth(force_refresh=(attempt == 1))
            if not auth:
                return None

            headers = self._base_gql_headers(operation_name)
            headers["authorization"] = f"Bearer {auth['access_token']}"
            if auth.get("customer_id"):
                headers["customer-id"] = auth["customer_id"]
            if auth.get("hash_key"):
                headers["customer-group"] = auth["hash_key"]

            body: Dict[str, Any] = {"operationName": operation_name, "query": query}
            if variables is not None:
                body["variables"] = variables

            try:
                resp = self.session.post(
                    self.graphql_url,
                    headers=headers,
                    json=body,
                    impersonate="chrome",
                    timeout=self.timeout,
                )
                if resp.status_code == 401 and attempt == 0:
                    self._invalidate_auth(auth.get("access_token"))
                    continue
                if resp.status_code != 200:
                    logger.warning(f"[Puma] GraphQL {operation_name} HTTP {resp.status_code}")
                    return None

                data = resp.json() or {}
                errors = data.get("errors") or []
                if errors:
                    is_unauth = any(
                        str((err.get("extensions") or {}).get("code") or "").upper() == "UNAUTHENTICATED"
                        or "invalid credentials" in str(err.get("message") or "").lower()
                        for err in errors
                        if isinstance(err, dict)
                    )
                    if is_unauth and attempt == 0:
                        self._invalidate_auth(auth.get("access_token"))
                        continue
                    logger.debug(f"[Puma] GraphQL {operation_name} errors: {errors}")
                    if not data.get("data"):
                        return None
                return data.get("data")
            except Exception as e:
                logger.error(f"[Puma] GraphQL {operation_name} error: {e}")
                return None
        return None

    @staticmethod
    def normalize_puma_image_url(url: Optional[str]) -> Optional[str]:
        """Upgrade Puma CDN sizing to 800x800 and percent-encode non-ASCII chars (e.g. ™/®) for iOS URL(string:)."""
        if not url or not isinstance(url, str):
            return None
        u = url.strip()
        if not u:
            return None
        if u.startswith("//"):
            u = f"https:{u}"
        elif u.startswith("/"):
            u = urllib.parse.urljoin("https://eu.puma.com", u)
        u = u.replace("w_2000,h_2000", "w_800,h_800")
        # Decode first so already-encoded sequences aren't double-encoded, then re-encode safely to pure ASCII
        try:
            u_unquoted = urllib.parse.unquote(u)
            u = urllib.parse.quote(u_unquoted, safe=":/?&=,_-%~+.")
        except Exception:
            pass
        return clean_image_url(u)

    @classmethod
    def extract_gallery_from_images(
        cls,
        images: Optional[List[Any]],
        preview: Optional[str] = None,
        limit: int = 8,
    ) -> List[str]:
        """Extract normalized, ASCII-safe, deduplicated product angle URLs."""
        raw_urls: List[str] = []
        if isinstance(images, list):
            for img in images:
                href = img.get("href") if isinstance(img, dict) else (img if isinstance(img, str) else None)
                norm = cls.normalize_puma_image_url(href)
                if norm:
                    raw_urls.append(norm)
        if preview:
            norm_prev = cls.normalize_puma_image_url(preview)
            if norm_prev:
                raw_urls.append(norm_prev)
        return cls.normalize_gallery_urls(raw_urls, base_url=cls.base_url, limit=limit)

    @staticmethod
    def _slugify(text: Optional[str]) -> str:
        if not text:
            return "product"
        normalized = unicodedata.normalize("NFKD", str(text)).encode("ascii", "ignore").decode("ascii")
        slug = re.sub(r"[^a-zA-Z0-9]+", "-", normalized.lower()).strip("-")
        return slug or "product"

    @classmethod
    def build_pdp_url(
        cls,
        master_id: str,
        color_value: Optional[str] = None,
        slug: Optional[str] = None,
        title: Optional[str] = None,
    ) -> str:
        """Build canonical Puma Italy PDP URL with swatch query parameter."""
        clean_slug = cls._slugify(slug or title)
        clean_master = str(master_id).strip()
        base = f"{cls.base_url}/pd/{clean_slug}/{clean_master}"
        if color_value:
            return f"{base}?swatch={urllib.parse.quote(str(color_value).strip())}"
        return base

    @staticmethod
    def parse_master_and_swatch(product_url: str) -> Tuple[Optional[str], Optional[str]]:
        """Extract master_id and swatch code from a Puma Italy PDP URL."""
        if not product_url:
            return None, None
        parsed = urllib.parse.urlparse(product_url.strip())
        m = re.search(r"/pd/[^/]+/([A-Za-z0-9_-]+)", parsed.path)
        if not m:
            m = re.search(r"/([0-9]{5,8})(?:$|[/?#])", parsed.path)
        master_id = m.group(1) if m else None
        qs = urllib.parse.parse_qs(parsed.query)
        swatch_vals = qs.get("swatch") or []
        swatch = swatch_vals[0].strip() if swatch_vals and swatch_vals[0].strip() else None
        return master_id, swatch

    @staticmethod
    def extract_prices(
        product_price: Optional[Dict[str, Any]],
        fallback_price: Any = None,
        fallback_sale: Any = None,
    ) -> Tuple[Optional[float], Optional[float]]:
        """
        Extract (current_price, original_price) safely.
        Never uses productPrice.bestPrice (EU Omnibus 30-day lowest historical price).
        """
        pp = product_price if isinstance(product_price, dict) else {}

        def _to_float(val: Any) -> Optional[float]:
            if val is None or val == "":
                return None
            try:
                f = round(float(val), 2)
                return f if f > 0 else None
            except (TypeError, ValueError):
                return None

        list_price = _to_float(pp.get("price")) or _to_float(fallback_price)
        sale_price = None if pp.get("isSalePriceElapsed") is True else (
            _to_float(pp.get("salePrice")) or _to_float(fallback_sale)
        )

        if sale_price is not None:
            current_price = sale_price
        else:
            current_price = list_price

        if current_price is None:
            return None, None

        original_price = list_price if (list_price is not None and list_price > current_price) else None
        return current_price, original_price

    @staticmethod
    def _resolve_puma_gender(var_gender: Optional[str], title: Optional[str], url: Optional[str]) -> Optional[str]:
        g = str(var_gender or "").strip().lower()
        if g in {"female", "women", "woman", "donna"}:
            return "women"
        if g in {"male", "men", "man", "uomo"}:
            return "men"
        return None

    def extract_verified_sizes_from_variation(
        self,
        variation: Dict[str, Any],
        title: Optional[str] = None,
        url: Optional[str] = None,
    ) -> List[str]:
        """Extract strictly verified in-stock sizes from a Puma GraphQL variation."""
        if not isinstance(variation, dict):
            return []
        raw_sizes: List[str] = []
        for sg in variation.get("sizeGroups") or []:
            if not isinstance(sg, dict):
                continue
            for sz in sg.get("sizes") or []:
                if not isinstance(sz, dict):
                    continue
                if sz.get("orderable") is not True:
                    continue
                max_qty = sz.get("maxOrderableQuantity")
                if max_qty is not None:
                    try:
                        if int(max_qty) <= 0:
                            continue
                    except (TypeError, ValueError):
                        pass
                label = sz.get("label") or sz.get("value")
                if label is not None and str(label).strip():
                    raw_sizes.append(str(label).strip())

        if not raw_sizes:
            return []

        gender = self._resolve_puma_gender(variation.get("gender"), title=title, url=url)
        return self.normalize_sizes_for_product(
            raw_sizes,
            title=title or variation.get("name"),
            url=url,
            gender=gender,
        )

    def fetch_product_details_by_master(self, master_id: str) -> Optional[Dict[str, Any]]:
        """Fetch full product payload (canonical slug + per-color variations with live stock) via GraphQL."""
        clean_id = str(master_id or "").strip()
        if not clean_id:
            return None
        data = self._gql_post(
            "Product",
            self._PRODUCT_DETAIL_QUERY,
            variables={"id": clean_id},
        )
        if not isinstance(data, dict):
            return None
        prod = data.get("product")
        return prod if isinstance(prod, dict) else None

    @staticmethod
    def _match_variation(product: Dict[str, Any], swatch: Optional[str]) -> Optional[Dict[str, Any]]:
        variations = product.get("variations") or []
        if not variations:
            return None
        if swatch:
            sw = swatch.strip().lower()
            for v in variations:
                if isinstance(v, dict) and str(v.get("colorValue") or "").strip().lower() == sw:
                    return v
        for v in variations:
            if isinstance(v, dict) and v.get("orderable") is True:
                return v
        return variations[0] if isinstance(variations[0], dict) else None

    def fetch_pdp_details(self, product_url: str, title: Optional[str] = None) -> Dict[str, Any]:
        """Fetch verified in-stock sizes, multi-angle gallery, and stock status for a Puma PDP URL."""
        master_id, swatch = self.parse_master_and_swatch(product_url)
        if not master_id:
            return {"sizes": [], "gallery_images": [], "in_stock": None}

        prod = self.fetch_product_details_by_master(master_id)
        if not prod:
            return {"sizes": [], "gallery_images": [], "in_stock": None}

        var = self._match_variation(prod, swatch)
        if not var:
            return {"sizes": [], "gallery_images": [], "in_stock": False}

        resolved_title = title or var.get("name") or prod.get("name")
        sizes = self.extract_verified_sizes_from_variation(var, title=resolved_title, url=product_url)
        gallery = self.extract_gallery_from_images(var.get("images"), preview=var.get("preview"), limit=8)
        in_stock = bool(var.get("orderable")) and bool(sizes)
        price, orig_price = self.extract_prices(var.get("productPrice") or prod.get("productPrice"))
        return {
            "sizes": sizes,
            "gallery_images": gallery,
            "in_stock": in_stock,
            "price": price,
            "original_price": orig_price,
        }

    def fetch_sizes(self, product_url: str, title: Optional[str] = None) -> List[str]:
        """Fetch verified EU/apparel in-stock sizes from Puma GraphQL PDP endpoint."""
        return self.fetch_pdp_details(product_url, title=title).get("sizes", [])

    def search_catalog_graphql(
        self,
        location: str,
        limit: int = 24,
        start_index: int = 0,
        view: str = "search",
    ) -> Dict[str, Any]:
        """Run Fredhopper-backed searchProducts GraphQL query for search or category lister."""
        data = self._gql_post(
            "searchProducts",
            self._SEARCH_PRODUCTS_QUERY,
            variables={
                "location": location,
                "limit": int(limit),
                "startIndex": int(start_index),
                "sort": "default",
                "customAttributes": [],
                "context": {"platform": "web", "view": view},
            },
        )
        if not isinstance(data, dict):
            return {"results": {}, "items": []}
        sp = data.get("searchProducts") or {}
        sec = sp.get("itemsSection") or {}
        return {
            "results": sec.get("results") or {},
            "items": sec.get("items") or [],
        }

    @staticmethod
    def _escape_fredhopper_query(query: str) -> str:
        # Remove characters that break Fredhopper location path parsing
        cleaned = re.sub(r"[/;{}\\<>]+", " ", query).strip()
        cleaned = re.sub(r"\s+", " ", cleaned)
        return cleaned.replace(" ", "\\u0020")

    def search(self, query: str, limit: int = 10) -> List[Offer]:
        """Search Puma Italy catalog via official GraphQL API and hydrate verified live sizes."""
        clean_query = (query or "").strip()
        if not clean_query:
            return []

        ql = clean_query.lower()
        if "puma" not in ql and any(b in ql for b in self._COMPETITOR_BRANDS):
            return []

        fh_query = self._escape_fredhopper_query(clean_query)
        if not fh_query:
            return []

        location = f"//catalog01/it_IT/$s={fh_query}"
        sec = self.search_catalog_graphql(
            location=location,
            limit=max(limit, 24),
            start_index=0,
            view="search",
        )
        items = sec.get("items") or []
        if not items:
            return []

        candidates: List[Dict[str, Any]] = []
        seen_variant_ids = set()

        for item in items:
            try:
                hit = item.get("productSearchHit") or {}
                vp = hit.get("variantProduct") or {}
                mp = hit.get("masterProduct") or {}

                master_id = str(vp.get("masterId") or hit.get("masterId") or mp.get("id") or "").strip()
                color_val = str(vp.get("colorValue") or hit.get("color") or "").strip()
                variant_id = str(vp.get("id") or item.get("id") or f"{master_id}_{color_val}").strip()
                if not master_id or not variant_id or variant_id in seen_variant_ids:
                    continue

                title = (vp.get("header") or vp.get("name") or mp.get("header") or mp.get("name") or "").strip()
                if not title:
                    continue

                price, orig_price = self.extract_prices(vp.get("productPrice"))
                if not price or price <= 0:
                    continue

                orderable = vp.get("orderable")
                if orderable is False:
                    continue

                seen_variant_ids.add(variant_id)
                gallery = self.extract_gallery_from_images(vp.get("images"), preview=vp.get("preview"), limit=8)
                candidates.append({
                    "master_id": master_id,
                    "color_value": color_val,
                    "variant_id": variant_id,
                    "title": title,
                    "price": price,
                    "orig_price": orig_price,
                    "gallery": gallery,
                })

                if len(candidates) >= limit:
                    break
            except Exception as e:
                logger.debug(f"[Puma] Candidate parse error: {e}")
                continue

        if not candidates:
            return []

        unique_masters = list(dict.fromkeys(c["master_id"] for c in candidates))
        product_map: Dict[str, Optional[Dict[str, Any]]] = {}
        with ThreadPoolExecutor(max_workers=min(len(unique_masters), 6)) as executor:
            fetched = list(executor.map(self.fetch_product_details_by_master, unique_masters))
        for mid, pdata in zip(unique_masters, fetched):
            product_map[mid] = pdata

        offers: List[Offer] = []
        for c in candidates:
            prod = product_map.get(c["master_id"])
            var = self._match_variation(prod, c["color_value"]) if prod else None
            slug = (var.get("slug") if isinstance(var, dict) else None) or (prod.get("slug") if prod else None)
            pdp_url = self.build_pdp_url(
                master_id=c["master_id"],
                color_value=c["color_value"],
                slug=slug,
                title=c["title"],
            )

            sizes: List[str] = []
            gallery = c["gallery"]
            in_stock = False
            if isinstance(var, dict):
                sizes = self.extract_verified_sizes_from_variation(var, title=c["title"], url=pdp_url)
                var_gallery = self.extract_gallery_from_images(var.get("images"), preview=var.get("preview"), limit=8)
                if var_gallery:
                    gallery = var_gallery
                in_stock = bool(var.get("orderable")) and bool(sizes)

            offers.append(
                Offer(
                    store_id=self.store_id,
                    store_name=self.store_name,
                    product_id=c["variant_id"],
                    title=c["title"],
                    brand="Puma",
                    price=c["price"],
                    original_price=c["orig_price"],
                    url=pdp_url,
                    image_url=gallery[0] if gallery else None,
                    gallery_images=gallery,
                    available_sizes=sizes,
                    in_stock=in_stock,
                )
            )

        return offers
