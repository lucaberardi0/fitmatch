import json
import logging
import re
from concurrent.futures import ThreadPoolExecutor
from typing import Any, Dict, List, Optional, Tuple
from bs4 import BeautifulSoup
from fitmatch.scrapers.base import BaseScraper
from fitmatch.models import Offer, normalize_sizes, is_female_context
from fitmatch.matcher.normalizer import ProductNormalizer

logger = logging.getLogger("fitmatch.scraper.oliunid")

_SIZE_ATTR_RE = re.compile(r"(?i)(?:tagli|size|misur|numer|scarpett|scapett)")
_JSON_CONFIG_KEY_RE = re.compile(r'"(?:jsonConfig|spConfig)"\s*:\s*\{')
_GALLERY_DATA_KEY_RE = re.compile(r'"data"\s*:\s*\[\s*\{[^\]]*?"img"\s*:')


class OliunidScraper(BaseScraper):
    """Scraper for Oliunìd (oliunid.it) — #1 Italian Climbing, Outdoor, Trail Running & Ski specialist."""

    store_id = "oliunid"
    store_name = "Oliunìd"
    base_url = "https://www.oliunid.it"
    rating = 4.6
    review_count = 4200
    formatted_review_count = "4,2K"
    card_theme = "colored"
    accent_color = "#E65100"
    free_shipping_threshold = 39.0
    standard_shipping_cost = 2.40
    courier = "GLS / UPS / InPost"
    country = "IT"
    logo_url = "https://goopfdvnqhdmsoutkldp.supabase.co/storage/v1/object/public/store-logos/oliunid.png"
    clerk_key = "N5tWhVee5FfTlJ706Egvu6I41irriO4S"
    api_url = "https://api.clerk.io/v2/search/search"

    def __init__(self, timeout: int = 12):
        super().__init__(timeout=timeout)
        self.normalizer = ProductNormalizer()

    @staticmethod
    def _extract_magento_sizes(html: str) -> Tuple[List[str], int]:
        """Extract in-stock option labels from Magento 2 jsonConfig/spConfig via json.JSONDecoder.raw_decode.

        Returns (in_stock_raw_labels, total_size_options_found).
        """
        if not html:
            return [], 0
        decoder = json.JSONDecoder()
        for match in _JSON_CONFIG_KEY_RE.finditer(html):
            brace_pos = html.find("{", match.start())
            if brace_pos == -1:
                continue
            try:
                cfg, _ = decoder.raw_decode(html, brace_pos)
            except Exception:
                continue
            if not isinstance(cfg, dict):
                continue
            attrs = cfg.get("attributes")
            if not isinstance(attrs, dict) or not attrs:
                continue
            raw_sizes: List[str] = []
            total_opts = 0
            for attr in attrs.values():
                if not isinstance(attr, dict):
                    continue
                code = str(attr.get("code") or "")
                label = str(attr.get("label") or "")
                if not (_SIZE_ATTR_RE.search(code) or _SIZE_ATTR_RE.search(label)):
                    continue
                for opt in (attr.get("options") or []):
                    if not isinstance(opt, dict):
                        continue
                    opt_label = str(opt.get("label") or "").strip()
                    if not opt_label:
                        continue
                    total_opts += 1
                    prods = opt.get("products") or []
                    if isinstance(prods, list) and len(prods) > 0:
                        raw_sizes.append(opt_label.replace(",", "."))
                if total_opts > 0:
                    return raw_sizes, total_opts
        return [], 0

    @classmethod
    def _extract_magento_gallery(cls, html: str, base_url: str, limit: int = 8) -> List[str]:
        """Extract multi-angle product image URLs from Magento 2 mage/gallery/gallery JSON config."""
        if not html:
            return []
        decoder = json.JSONDecoder()
        urls: List[str] = []
        for match in _GALLERY_DATA_KEY_RE.finditer(html):
            arr_pos = html.find("[", match.start())
            if arr_pos == -1:
                continue
            try:
                items, _ = decoder.raw_decode(html, arr_pos)
            except Exception:
                continue
            if not isinstance(items, list):
                continue
            for item in items:
                if not isinstance(item, dict):
                    continue
                cand = item.get("full") or item.get("img") or item.get("thumb")
                if cand and isinstance(cand, str):
                    urls.append(cand)
            if urls:
                break
        return cls.normalize_gallery_urls(urls, base_url=base_url, limit=limit)

    def search(self, query: str, limit: int = 10) -> List[Offer]:
        params = {
            "key": self.clerk_key,
            "query": query,
            "limit": limit,
            "attributes": json.dumps(["name", "price", "list_price", "image", "url", "id", "sku", "categories"]),
        }
        data = self._fetch_json(self.api_url, params=params)
        if not data or not isinstance(data, dict):
            return []

        products = data.get("product_data", [])
        candidates: List[Dict[str, Any]] = []

        for p in products:
            try:
                name = p.get("name")
                price = self.parse_price(p.get("price"))
                url = p.get("url")
                if not name or not price or price <= 0 or not url:
                    continue

                orig_price = self.parse_price(p.get("list_price"))
                if orig_price and orig_price <= price:
                    orig_price = None
                brand = self.normalizer.extract_brand(name, p.get("brand"), url=url)
                image = p.get("image")
                pid = str(p.get("id") or p.get("sku") or "") or None

                candidates.append({
                    "pid": pid,
                    "name": name,
                    "brand": brand,
                    "price": price,
                    "orig_price": orig_price,
                    "url": url,
                    "image": image,
                })
            except Exception:
                continue

        if not candidates:
            return []

        with ThreadPoolExecutor(max_workers=min(len(candidates), 3)) as ex:
            details_list = list(ex.map(lambda c: self.fetch_pdp_details(c["url"], title=c["name"]), candidates))

        offers: List[Offer] = []
        for c, det in zip(candidates, details_list):
            live_price = det.get("price") or c["price"]
            live_orig = det.get("original_price") if det.get("price") else c["orig_price"]
            if live_orig and live_orig <= live_price:
                live_orig = None
            gallery = det.get("gallery_images") or ([c["image"]] if c["image"] else [])
            if c["image"] and c["image"] not in gallery:
                gallery.append(c["image"])
            in_stock = True if det.get("in_stock") is None else bool(det["in_stock"])
            sizes = [] if not in_stock else (det.get("sizes") or [])

            offers.append(
                Offer(
                    store_id=self.store_id,
                    store_name=self.store_name,
                    product_id=c["pid"],
                    title=c["name"],
                    brand=c["brand"],
                    price=live_price,
                    original_price=live_orig,
                    url=c["url"],
                    image_url=gallery[0] if gallery else c["image"],
                    gallery_images=gallery[:8],
                    available_sizes=sizes,
                    in_stock=in_stock,
                )
            )

        return offers

    def fetch_pdp_details(self, product_url: str, title: Optional[str] = None) -> Dict[str, Any]:
        """Extract live price, RRP, Magento 2 jsonConfig sizes, gallery, and stock status from Oliunìd PDP."""
        try:
            html = self._fetch_html(product_url)
            if not html:
                return {"sizes": [], "gallery_images": [], "in_stock": None, "price": None, "original_price": None}

            soup = BeautifulSoup(html, "html.parser")
            ld_ps = self.extract_jsonld_price_and_stock(soup)

            live_price: Optional[float] = None
            price_el = soup.select_one('[data-price-type="finalPrice"][data-price-amount]')
            if price_el:
                live_price = self.parse_price(price_el.get("data-price-amount"))
            if not live_price:
                live_price = ld_ps.get("price")

            orig_price: Optional[float] = None
            old_el = soup.select_one('[data-price-type="oldPrice"][data-price-amount]')
            if old_el:
                cand_orig = self.parse_price(old_el.get("data-price-amount"))
                if cand_orig and live_price and cand_orig > live_price:
                    orig_price = cand_orig

            raw_sizes, total_opts = self._extract_magento_sizes(html)
            gallery = self._extract_magento_gallery(html, base_url=self.base_url, limit=8)
            if not gallery:
                gallery = self.extract_jsonld_images(soup, base_url=self.base_url, limit=8)

            pdp_title = title or (soup.find("h1").get_text(strip=True) if soup.find("h1") else "")
            gender = (
                "women"
                if is_female_context(title=pdp_title) or is_female_context(title=product_url)
                else self.normalizer.extract_gender(pdp_title, product_url)
            )
            category = self.normalizer.detect_article_type(pdp_title, url=product_url) if pdp_title else None

            if total_opts >= 1:
                sizes = normalize_sizes(raw_sizes, gender=gender, category=category) if raw_sizes else []
                in_stock: Optional[bool] = len(raw_sizes) > 0
            else:
                sizes = []
                unavail_el = soup.select_one(".stock.unavailable, .product-info-stock-sku .unavailable")
                if unavail_el:
                    in_stock = False
                else:
                    in_stock = ld_ps.get("in_stock")
                    if in_stock is None:
                        text_low = " ".join(
                            el.get_text(" ", strip=True).lower()
                            for el in soup.select(".product-info-stock-sku, .stock, .availability")
                        )
                        if "esaurito" in text_low or "non disponibile" in text_low or "out of stock" in text_low:
                            in_stock = False
                        elif "disponibile" in text_low or "in stock" in text_low:
                            in_stock = True

            return {
                "sizes": sizes,
                "gallery_images": gallery,
                "in_stock": in_stock,
                "price": live_price,
                "original_price": orig_price,
            }
        except Exception as e:
            logger.debug(f"[Oliunìd] fetch_pdp_details error on {product_url}: {e}")
            return {"sizes": [], "gallery_images": [], "in_stock": None, "price": None, "original_price": None}

    def fetch_sizes(self, product_url: str, title: Optional[str] = None) -> List[str]:
        """Extract verified in-stock sizes from Oliunìd Magento 2 jsonConfig."""
        return self.fetch_pdp_details(product_url, title=title).get("sizes", [])
