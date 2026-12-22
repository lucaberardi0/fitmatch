import time
import urllib.parse
import logging
from concurrent.futures import ThreadPoolExecutor
from typing import Any, Dict, List, Optional, Tuple
from fitmatch.scrapers.base import BaseScraper
from fitmatch.models import Offer, normalize_sizes, is_female_context
from fitmatch.matcher.normalizer import ProductNormalizer

logger = logging.getLogger("fitmatch.scraper.shopify")

_SIZE_OPTION_KEYS = ("tagli", "size", "misur", "talla", "grip", "impugnatura", "manico", "numer", "shoe size")
_COLOR_OPTION_KEYS = ("color", "colore", "colour", "variante", "variant", "fantasia", "modello")
_GENDER_OPTION_KEYS = ("gender", "genere", "sesso")
_KNOWN_QUERY_BRANDS = (
    "nike", "adidas", "hoka", "asics", "salomon", "brooks", "saucony",
    "mizuno", "puma", "garmin", "polar", "suunto", "coros", "babolat",
    "wilson", "head", "yonex", "jordan", "new balance", "la sportiva",
    "scarpa", "oakley", "enervit", "maurten", "scott", "on running",
    "shokz", "wahoo", "amazfit", "bryton", "magene", "coospo", "igpsport",
    "hammerhead", "compex", "therabody", "hyperice", "stryd", "whoop",
    "favero", "withings", "petzl", "silva", "ledlenser",
    "bullpadel", "nox", "siux", "patagonia", "montura", "salewa",
    "dynafit", "black diamond", "castelli", "shimano", "fox", "poc",
    "specialized", "arena", "speedo",
)


class ShopifyBaseScraper(BaseScraper):
    """Shared base scraper for Shopify storefronts exposing /search/suggest.json, /collections/*/products.json, and /products/*.js."""

    market_country: str = "IT"

    def __init__(self, timeout: int = 12):
        super().__init__(timeout=timeout)
        # Lock Shopify Markets geo-localization to Italy (EUR + IT VAT) even on US CI runners
        try:
            host = urllib.parse.urlparse(self.base_url).hostname
            if host:
                self.session.cookies.set("localization", self.market_country, domain=host)
                bare = host[4:] if host.startswith("www.") else host
                self.session.cookies.set("localization", self.market_country, domain=bare)
        except Exception:
            pass

    @classmethod
    def _with_market_country(cls, params: Optional[Dict[str, Any]] = None) -> Dict[str, Any]:
        merged = dict(params or {})
        merged.setdefault("country", cls.market_country)
        return merged

    @staticmethod
    def _pick_variant_pricing_cents(
        variants: List[Dict[str, Any]],
        pj: Dict[str, Any],
        target_variant: Optional[Dict[str, Any]] = None,
    ) -> Tuple[Optional[float], Optional[float]]:
        """Resolve (price_eur, original_price_eur) from the SAME winning variant to avoid cross-variant fake discounts."""
        def _to_eur(val: Any) -> Optional[float]:
            if val is None or val == "":
                return None
            try:
                num = float(val)
                return round(num / 100.0, 2) if num > 0 else None
            except (TypeError, ValueError):
                return None

        winning: Optional[Dict[str, Any]] = None
        if target_variant and _to_eur(target_variant.get("price")):
            winning = target_variant
        else:
            avail_priced = [
                (v, _to_eur(v.get("price")))
                for v in variants
                if v.get("available") is True and _to_eur(v.get("price"))
            ]
            if avail_priced:
                winning = min(avail_priced, key=lambda pair: pair[1])[0]
            else:
                all_priced = [
                    (v, _to_eur(v.get("price")))
                    for v in variants
                    if _to_eur(v.get("price"))
                ]
                if all_priced:
                    winning = min(all_priced, key=lambda pair: pair[1])[0]

        if winning is not None:
            price = _to_eur(winning.get("price"))
            orig = _to_eur(winning.get("compare_at_price"))
            if not orig and _to_eur(pj.get("compare_at_price")):
                # Only use product-level compare_at_price if it matches the same price tier
                pj_price = _to_eur(pj.get("price"))
                if pj_price is None or (price and abs(pj_price - price) < 0.02):
                    orig = _to_eur(pj.get("compare_at_price"))
        else:
            price = _to_eur(pj.get("price"))
            orig = _to_eur(pj.get("compare_at_price"))

        if orig and price and orig <= price:
            orig = None
        return price, orig

    @staticmethod
    def _clean_product_url(base_url: str, raw_url: str) -> Optional[str]:
        if not raw_url:
            return None
        path_only = raw_url.split("?")[0].strip()
        if "/products/" not in path_only:
            return None
        if path_only.startswith(("http://", "https://")):
            return path_only
        parsed_base = urllib.parse.urlparse(base_url.strip())
        if path_only.startswith("/") and parsed_base.scheme and parsed_base.netloc:
            origin = f"{parsed_base.scheme}://{parsed_base.netloc}"
            return urllib.parse.urljoin(origin + "/", path_only.lstrip("/"))
        return urllib.parse.urljoin(base_url.rstrip("/") + "/", path_only.lstrip("/"))

    @staticmethod
    def _extract_js_url(product_url: str) -> str:
        clean = product_url.split("?")[0].rstrip("/")
        return clean if clean.endswith(".js") else f"{clean}.js"

    @staticmethod
    def _find_size_option_index(options: List[Dict[str, Any]]) -> Optional[int]:
        if not options:
            return None
        for idx, opt in enumerate(options):
            name = str(opt.get("name") or "").strip().lower()
            if any(k in name for k in _SIZE_OPTION_KEYS):
                return idx
        # Single non-color variant option (Shopify default 'Title' omitted)
        if len(options) == 1:
            name = str(options[0].get("name") or "").strip().lower()
            if name and name != "title" and not any(k in name for k in _COLOR_OPTION_KEYS):
                return 0
        return None

    @staticmethod
    def _extract_gender_from_options(pj: Dict[str, Any]) -> Optional[str]:
        """Resolve unambiguous single gender ('women' or 'men') from Shopify options/variants."""
        options = pj.get("options") or []
        gender_idx: Optional[int] = None
        values: List[str] = []
        for idx, opt in enumerate(options):
            if not isinstance(opt, dict):
                continue
            name = str(opt.get("name") or "").strip().lower()
            if any(k in name for k in _GENDER_OPTION_KEYS):
                gender_idx = idx
                raw_vals = opt.get("values") or []
                values = [str(v).strip().lower() for v in raw_vals if str(v).strip()]
                break
        if gender_idx is None:
            return None
        if not values:
            seen_vals = set()
            for v in (pj.get("variants") or []):
                if not isinstance(v, dict):
                    continue
                v_opts = v.get("options") or []
                val = v_opts[gender_idx] if gender_idx < len(v_opts) else v.get(f"option{gender_idx + 1}")
                if val is not None and str(val).strip():
                    seen_vals.add(str(val).strip().lower())
            values = list(seen_vals)
        is_w = any(v in ("women", "woman", "donna", "female", "femme", "wmns", "w", "f") for v in values)
        is_m = any(v in ("men", "man", "uomo", "male", "homme", "m") for v in values)
        if is_w and not is_m:
            return "women"
        if is_m and not is_w:
            return "men"
        return None

    @staticmethod
    def _append_option_gender_if_missing(title: str, url: str, gender_opt: Optional[str]) -> str:
        """Append 'Donna'/'Uomo' to titles lacking explicit gender cues when Shopify Gender option is unambiguous."""
        if not title or gender_opt not in ("women", "men"):
            return title
        existing = ProductNormalizer.extract_gender(title, url)
        if existing and existing != "Unisex":
            return title
        import re as _re
        if _re.search(r"(?i)\b(?:uomo|donna|men|women|wmns|woman|man|male|female|unisex|junior|kids?|bambin[oa]|ragazz[oa])\b", f"{title} {url}"):
            return title
        return f"{title} {'Donna' if gender_opt == 'women' else 'Uomo'}"

    @classmethod
    def _detect_js_gender_and_category(
        cls,
        pj: Dict[str, Any],
        title: Optional[str],
        product_url: str,
        size_opt_name: str = "",
    ) -> Tuple[Optional[str], str]:
        tags = pj.get("tags") or []
        tags_str = " ".join(str(t) for t in tags) if isinstance(tags, list) else str(tags)
        ptype_raw = str(pj.get("type") or "").strip()
        full_title = title or str(pj.get("title") or "")
        combined = f"{full_title} {ptype_raw} {tags_str} {product_url}".strip()

        gender_opt = cls._extract_gender_from_options(pj)
        if gender_opt:
            gender_norm: Optional[str] = gender_opt
        else:
            gender = ProductNormalizer.extract_gender(full_title or combined, f"{tags_str} {product_url}")
            if is_female_context(gender=gender, title=combined):
                gender_norm = "women"
            elif gender in ("Uomo", "Male"):
                gender_norm = "men"
            else:
                gender_norm = None

        category = ProductNormalizer.detect_article_type(combined)
        if "grip" in size_opt_name.lower() and category in ("gear", "tennis", "racket"):
            category = "tennis"
        return gender_norm, category

    def _extract_sizes_from_js(
        self,
        pj: Dict[str, Any],
        product_url: str,
        title: Optional[str] = None,
    ) -> List[str]:
        options = pj.get("options") or []
        size_idx = self._find_size_option_index(options)
        if size_idx is None:
            return []

        size_opt_name = str((options[size_idx] or {}).get("name") or "")
        variants = pj.get("variants") or []
        raw_sizes: List[str] = []

        # Respect ?variant=<id> if URL targets a single colorway variant group
        target_variant_id = None
        if "?" in product_url:
            qs = urllib.parse.parse_qs(urllib.parse.urlparse(product_url).query)
            if qs.get("variant"):
                target_variant_id = str(qs["variant"][0])

        selected_color = None
        if target_variant_id and size_idx > 0:
            for v in variants:
                if str(v.get("id")) == target_variant_id:
                    v_opts = v.get("options") or []
                    if v_opts:
                        selected_color = v_opts[0]
                    break

        for v in variants:
            if not isinstance(v, dict) or v.get("available") is not True:
                continue
            v_opts = v.get("options") or []
            if selected_color is not None and len(v_opts) > 0 and v_opts[0] != selected_color:
                continue
            val = v_opts[size_idx] if size_idx < len(v_opts) else v.get(f"option{size_idx + 1}")
            if val is not None:
                raw_sizes.append(str(val).strip())

        if not raw_sizes:
            return []

        gender_norm, category = self._detect_js_gender_and_category(
            pj, title=title, product_url=product_url, size_opt_name=size_opt_name
        )
        return normalize_sizes(raw_sizes, gender=gender_norm, category=category)

    def _extract_gallery_from_js(self, pj: Dict[str, Any], primary_img: Optional[str] = None) -> List[str]:
        raw_imgs: List[str] = []
        if primary_img:
            raw_imgs.append(primary_img)
        feat = pj.get("featured_image")
        if isinstance(feat, str):
            raw_imgs.append(feat)
        elif isinstance(feat, dict) and feat.get("url"):
            raw_imgs.append(str(feat["url"]))
        imgs = pj.get("images")
        if isinstance(imgs, list):
            for im in imgs:
                if isinstance(im, str):
                    raw_imgs.append(im)
                elif isinstance(im, dict) and (im.get("src") or im.get("url")):
                    raw_imgs.append(str(im.get("src") or im.get("url")))
        return self.normalize_gallery_urls(raw_imgs, base_url=self.base_url, limit=8)

    def fetch_pdp_details(self, product_url: str, title: Optional[str] = None) -> Dict[str, Any]:
        """Extract verified in-stock sizes, multi-angle gallery, live IT EUR price, and stock state from Shopify /products/<handle>.js."""
        js_url = self._extract_js_url(product_url)
        pj = self._fetch_json(js_url, params=self._with_market_country())
        if not pj or not isinstance(pj, dict):
            return {"sizes": [], "gallery_images": [], "in_stock": None, "price": None, "original_price": None}
        sizes = self._extract_sizes_from_js(pj, product_url=product_url, title=title or pj.get("title"))
        gallery = self._extract_gallery_from_js(pj)
        variants = [v for v in (pj.get("variants") or []) if isinstance(v, dict)]
        in_stock = any(v.get("available") is True for v in variants) if variants else None

        target_variant = None
        if "?" in product_url:
            qs = urllib.parse.parse_qs(urllib.parse.urlparse(product_url).query)
            if qs.get("variant"):
                vid = str(qs["variant"][0])
                target_variant = next((v for v in variants if str(v.get("id")) == vid), None)

        price, orig_price = self._pick_variant_pricing_cents(variants, pj, target_variant=target_variant)

        return {
            "sizes": sizes,
            "gallery_images": gallery,
            "in_stock": in_stock,
            "price": price,
            "original_price": orig_price,
        }

    def fetch_sizes(self, product_url: str, title: Optional[str] = None) -> List[str]:
        """Extract verified in-stock variant sizes from Shopify /products/<handle>.js."""
        return self.fetch_pdp_details(product_url, title=title).get("sizes", [])

    def _hydrate_candidate_from_js(self, cand: Dict[str, Any]) -> Optional[Offer]:
        url = cand["url"]
        pj = self._fetch_json(self._extract_js_url(url), params=self._with_market_country())
        if not pj or not isinstance(pj, dict):
            return None

        raw_title = cand.get("title") or str(pj.get("title") or "").strip()
        if not raw_title:
            return None

        brand = cand.get("brand") or (str(pj.get("vendor") or "").strip() or None)
        if not brand:
            brand = ProductNormalizer.extract_brand(raw_title)
        title = (
            f"{brand} {raw_title}"
            if brand and brand.lower() not in raw_title.lower()
            else raw_title
        )
        gender_opt = self._extract_gender_from_options(pj)
        title = self._append_option_gender_if_missing(title, url, gender_opt)

        variants = [v for v in (pj.get("variants") or []) if isinstance(v, dict)]
        target_variant = None
        if "?" in url:
            qs = urllib.parse.parse_qs(urllib.parse.urlparse(url).query)
            if qs.get("variant"):
                vid = str(qs["variant"][0])
                target_variant = next((v for v in variants if str(v.get("id")) == vid), None)

        price, orig_price = self._pick_variant_pricing_cents(variants, pj, target_variant=target_variant)
        if not price or price <= 0:
            price = cand.get("fallback_price")
        if not price or price <= 0:
            return None

        if not orig_price:
            fb_orig = cand.get("fallback_orig_price")
            if fb_orig and fb_orig > price:
                orig_price = fb_orig

        img_url = cand.get("image_url") or pj.get("featured_image")
        if not img_url and isinstance(pj.get("images"), list) and pj["images"]:
            img_url = pj["images"][0]
        if isinstance(img_url, str) and img_url.startswith("//"):
            img_url = f"https:{img_url}"
        gallery = self._extract_gallery_from_js(pj, primary_img=img_url if isinstance(img_url, str) else None)
        if not img_url and gallery:
            img_url = gallery[0]

        sizes = self._extract_sizes_from_js(pj, product_url=url, title=title)
        any_available = any(v.get("available") is True for v in variants)

        return Offer(
            store_id=self.store_id,
            store_name=self.store_name,
            product_id=str(pj.get("id") or cand.get("product_id") or ""),
            title=title,
            brand=brand,
            price=price,
            original_price=orig_price,
            url=url,
            image_url=img_url,
            gallery_images=gallery,
            available_sizes=sizes,
            in_stock=bool(any_available),
        )

    @staticmethod
    def _matches_brand_constraint(query_lower: str, item: Dict[str, Any]) -> bool:
        """Drop predictive-search fallback noise when the query specifies a brand absent from the candidate."""
        required_brands = [b for b in _KNOWN_QUERY_BRANDS if b in query_lower]
        if not required_brands:
            return True
        tags = item.get("tags") or []
        tags_str = " ".join(str(t) for t in tags) if isinstance(tags, list) else str(tags)
        url_path = str(item.get("url") or "").split("?")[0]
        haystack = f"{item.get('title', '')} {item.get('vendor', '')} {item.get('type', '')} {tags_str} {url_path}".lower()
        return any(b in haystack for b in required_brands)

    def search(self, query: str, limit: int = 10) -> List[Offer]:
        clean_query = (query or "").strip()
        if not clean_query:
            return []

        suggest_url = f"{self.base_url.rstrip('/')}/search/suggest.json"
        params = self._with_market_country({
            "q": clean_query,
            "resources[type]": "product",
            "resources[limit]": min(max(limit * 2, 10), 25),
        })
        data = self._fetch_json(suggest_url, params=params)
        if not data or not isinstance(data, dict):
            return []

        products = data.get("resources", {}).get("results", {}).get("products", [])
        query_lower = clean_query.lower()
        candidates: List[Dict[str, Any]] = []
        seen_urls = set()

        for p in products:
            if not self._matches_brand_constraint(query_lower, p):
                continue
            url = self._clean_product_url(self.base_url, str(p.get("url") or ""))
            if not url or url in seen_urls:
                continue
            seen_urls.add(url)

            fallback_price = self.parse_price(p.get("price"))
            fallback_orig = self.parse_price(p.get("compare_at_price_max") or p.get("compare_at_price_min"))
            if not fallback_orig or fallback_orig <= 0 or (fallback_price and fallback_orig <= fallback_price):
                fallback_orig = None

            img = p.get("image") or (p.get("featured_image") or {}).get("url")
            if isinstance(img, str) and img.startswith("//"):
                img = f"https:{img}"

            candidates.append({
                "product_id": p.get("id"),
                "title": (p.get("title") or "").strip(),
                "brand": (p.get("vendor") or "").strip() or None,
                "url": url,
                "image_url": img,
                "fallback_price": fallback_price,
                "fallback_orig_price": fallback_orig,
            })
            if len(candidates) >= limit:
                break

        if not candidates:
            return []

        with ThreadPoolExecutor(max_workers=min(len(candidates), 3)) as ex:
            results = list(ex.map(self._hydrate_candidate_from_js, candidates))

        return [o for o in results if o is not None and o.in_stock]

    def _build_offer_from_collection_product(self, p: Dict[str, Any], url: str) -> Optional[Offer]:
        """Build a full Offer directly from Shopify /collections/*/products.json without per-item .js calls."""
        raw_title = (p.get("title") or "").strip()
        if not raw_title:
            return None

        variants = [v for v in (p.get("variants") or []) if isinstance(v, dict)]
        if not variants or not any("available" in v for v in variants):
            return None

        any_available = any(v.get("available") is True for v in variants)
        if not any_available:
            return None

        avail_pairs: List[Tuple[float, Optional[float]]] = []
        all_pairs: List[Tuple[float, Optional[float]]] = []
        for v in variants:
            vp = self.parse_price(v.get("price"))
            vc = self.parse_price(v.get("compare_at_price"))
            if vc is not None and vc <= 0:
                vc = None
            if vp and vp > 0:
                all_pairs.append((vp, vc))
                if v.get("available") is True:
                    avail_pairs.append((vp, vc))

        chosen = min(avail_pairs, key=lambda pair: pair[0]) if avail_pairs else (min(all_pairs, key=lambda pair: pair[0]) if all_pairs else None)
        if not chosen or chosen[0] <= 0:
            return None
        price = chosen[0]
        orig_price = chosen[1] if (chosen[1] and chosen[1] > price) else None

        brand = (str(p.get("vendor") or "").strip() or None) or ProductNormalizer.extract_brand(raw_title)
        title = (
            f"{brand} {raw_title}"
            if brand and brand.lower() not in raw_title.lower()
            else raw_title
        )
        gender_opt = self._extract_gender_from_options(p)
        title = self._append_option_gender_if_missing(title, url, gender_opt)

        # Normalize product_type -> type so shared gender/category/size helpers work identically to .js
        pj_compat = {
            "title": raw_title,
            "type": p.get("product_type") or p.get("type") or "",
            "tags": p.get("tags") or [],
            "options": p.get("options") or [],
            "variants": variants,
            "images": p.get("images") or [],
        }
        sizes = self._extract_sizes_from_js(pj_compat, product_url=url, title=title)
        gallery = self._extract_gallery_from_js(pj_compat)
        img_url = gallery[0] if gallery else None

        return Offer(
            store_id=self.store_id,
            store_name=self.store_name,
            product_id=str(p.get("id") or ""),
            title=title,
            brand=brand,
            price=price,
            original_price=orig_price,
            url=url,
            image_url=img_url,
            gallery_images=gallery,
            available_sizes=sizes,
            in_stock=True,
        )

    def fetch_collection_offers(self, collection_handle: str, limit: int = 100) -> List[Offer]:
        """Crawl a Shopify collection directly from /collections/*/products.json, falling back to .js only if needed."""
        clean_handle = collection_handle.strip().strip("/")
        if not clean_handle:
            return []

        direct_offers: List[Offer] = []
        js_fallback_candidates: List[Dict[str, Any]] = []
        seen_urls = set()
        page = 1
        while (len(direct_offers) + len(js_fallback_candidates)) < limit:
            remaining = limit - (len(direct_offers) + len(js_fallback_candidates))
            col_url = f"{self.base_url.rstrip('/')}/collections/{clean_handle}/products.json"
            data = self._fetch_json(col_url, params=self._with_market_country({"limit": min(250, remaining + 30), "page": page}))
            products = (data or {}).get("products") if isinstance(data, dict) else None
            if not products:
                break

            for p in products:
                if (len(direct_offers) + len(js_fallback_candidates)) >= limit:
                    break
                handle = p.get("handle")
                if not handle:
                    continue
                url = f"{self.base_url.rstrip('/')}/products/{handle}"
                if url in seen_urls:
                    continue
                seen_urls.add(url)

                variants = [v for v in (p.get("variants") or []) if isinstance(v, dict)]
                if variants and any("available" in v for v in variants):
                    built = self._build_offer_from_collection_product(p, url)
                    if built is not None:
                        direct_offers.append(built)
                    continue

                first_v = variants[0] if variants else {}
                fallback_price = self.parse_price(first_v.get("price"))
                img = (p.get("images") or [{}])[0].get("src") if p.get("images") else None
                js_fallback_candidates.append({
                    "product_id": p.get("id"),
                    "title": (p.get("title") or "").strip(),
                    "brand": (p.get("vendor") or "").strip() or None,
                    "url": url,
                    "image_url": img,
                    "fallback_price": fallback_price,
                    "fallback_orig_price": self.parse_price(first_v.get("compare_at_price")),
                })

            if len(products) < 50:
                break
            page += 1

        if js_fallback_candidates:
            with ThreadPoolExecutor(max_workers=2) as ex:
                hydrated = list(ex.map(self._hydrate_candidate_from_js, js_fallback_candidates))
            direct_offers.extend(o for o in hydrated if o is not None and o.in_stock)

        return direct_offers[:limit]

    def fetch_bulk_catalog_products(
        self,
        max_pages: int = 50,
        page_delay: float = 0.25,
    ) -> List[Dict[str, Any]]:
        """
        Paginate Shopify `/products.json` (falling back to `/collections/all/products.json`)
        to retrieve full catalog pricing, discounts, sizes, galleries, and availability
        in a small fixed number of requests without triggering per-PDP HTTP 429s.
        """
        base = self.base_url.rstrip("/")
        endpoint = f"{base}/products.json"
        records: List[Dict[str, Any]] = []
        seen_handles = set()

        for page in range(1, max(1, max_pages) + 1):
            data = self._fetch_json(
                endpoint,
                params=self._with_market_country({"limit": 250, "page": page}),
            )
            products = (data or {}).get("products") if isinstance(data, dict) else None
            if page == 1 and not products:
                endpoint = f"{base}/collections/all/products.json"
                data = self._fetch_json(
                    endpoint,
                    params=self._with_market_country({"limit": 250, "page": page}),
                )
                products = (data or {}).get("products") if isinstance(data, dict) else None

            if not isinstance(products, list) or not products:
                break

            for p in products:
                if not isinstance(p, dict):
                    continue
                handle = str(p.get("handle") or "").strip()
                pid = str(p.get("id") or "").strip()
                if not handle and not pid:
                    continue
                dedup_key = handle.lower() if handle else pid
                if dedup_key in seen_handles:
                    continue
                seen_handles.add(dedup_key)

                url = f"{base}/products/{handle}" if handle else ""
                variants = [v for v in (p.get("variants") or []) if isinstance(v, dict)]
                if not variants:
                    continue

                has_avail_flag = any("available" in v for v in variants)
                if has_avail_flag and not any(v.get("available") is True for v in variants):
                    records.append({
                        "product_id": pid,
                        "handle": handle.lower(),
                        "url": url,
                        "in_stock": False,
                        "price": None,
                        "original_price": None,
                        "sizes": [],
                        "gallery_images": [],
                    })
                    continue

                built = self._build_offer_from_collection_product(p, url) if has_avail_flag else None
                if built is not None:
                    records.append({
                        "product_id": pid,
                        "handle": handle.lower(),
                        "url": url,
                        "in_stock": True,
                        "price": built.price,
                        "original_price": built.original_price,
                        "sizes": list(built.available_sizes or []),
                        "gallery_images": list(built.gallery_images or []),
                    })
                elif not has_avail_flag:
                    # Fallback if a storefront omits variant `available` in /products.json
                    pairs = []
                    for v in variants:
                        vp = self.parse_price(v.get("price"))
                        vc = self.parse_price(v.get("compare_at_price"))
                        if vc is not None and vc <= 0:
                            vc = None
                        if vp and vp > 0:
                            pairs.append((vp, vc))
                    if pairs:
                        best_p, best_orig = min(pairs, key=lambda pair: pair[0])
                        orig = best_orig if (best_orig and best_orig > best_p) else None
                        records.append({
                            "product_id": pid,
                            "handle": handle.lower(),
                            "url": url,
                            "in_stock": None,
                            "price": best_p,
                            "original_price": orig,
                            "sizes": [],
                            "gallery_images": [],
                        })

            if len(products) < 250:
                break
            if page_delay > 0:
                time.sleep(page_delay)

        return records
