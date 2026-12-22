import json
import logging
from concurrent.futures import ThreadPoolExecutor
from typing import Any, Dict, List, Optional
from bs4 import BeautifulSoup
from fitmatch.scrapers.base import BaseScraper
from fitmatch.models import Offer, normalize_sizes, is_female_context
from fitmatch.matcher.normalizer import ProductNormalizer

logger = logging.getLogger("fitmatch.scraper.mistertennis")


class MisterTennisScraper(BaseScraper):
    """Scraper for Mister Tennis (mistertennis.com) — #1 Italian specialist for Tennis & Padel."""

    store_id = "mistertennis"
    store_name = "Mister Tennis"
    base_url = "https://www.mistertennis.com"
    rating = 4.9
    review_count = 25000
    formatted_review_count = "25K"
    card_theme = "colored"
    accent_color = "#16803C"
    free_shipping_threshold = 49.0
    standard_shipping_cost = 5.90
    courier = "GLS / Poste Italiane / DHL"
    country = "IT"
    logo_url = "https://goopfdvnqhdmsoutkldp.supabase.co/storage/v1/object/public/store-logos/mistertennis.png"
    clerk_key = "SrsDImSHMHEik4recewFSXY6mh6epbRa"
    api_url = "https://api.clerk.io/v2/search/search"

    def __init__(self, timeout: int = 12):
        super().__init__(timeout=timeout)
        self.normalizer = ProductNormalizer()

    def search(self, query: str, limit: int = 10) -> List[Offer]:
        params = {
            "key": self.clerk_key,
            "query": query,
            "limit": limit,
            "attributes": json.dumps(["name", "price", "list_price", "image", "url", "brand", "id", "sizes"]),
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
                pid = str(p.get("id")) if p.get("id") else None
                raw_sizes = p.get("sizes", [])
                gender = (
                    "women"
                    if is_female_context(title=name) or is_female_context(title=url)
                    else self.normalizer.extract_gender(name, url)
                )
                category = self.normalizer.detect_article_type(name, url=url)
                fallback_sizes = normalize_sizes(raw_sizes, gender=gender, category=category)

                candidates.append({
                    "pid": pid,
                    "name": name,
                    "brand": brand,
                    "price": price,
                    "orig_price": orig_price,
                    "url": url,
                    "image": image,
                    "fallback_sizes": fallback_sizes,
                })
            except Exception:
                continue

        if not candidates:
            return []

        # Hydrate authoritative EU shoe/grip sizes (`.opt.opt_on`), live price, and gallery from PDP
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
            sizes = [] if not in_stock else (det.get("sizes") if det.get("sizes") else c["fallback_sizes"])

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
        """Extract live price, RRP, in-stock EU/grip sizes (`.opt.opt_on`) and active gallery from Mister Tennis PDP."""
        try:
            html = self._fetch_html(product_url)
            if not html:
                return {"sizes": [], "gallery_images": [], "in_stock": None, "price": None, "original_price": None}
            soup = BeautifulSoup(html, "html.parser")
            ld_ps = self.extract_jsonld_price_and_stock(soup)
            live_price = ld_ps.get("price")
            if not live_price:
                price_el = soup.select_one(
                    "[itemprop='price'], .product-price .price.offer, .product-price .price, .price.offer"
                )
                if price_el:
                    live_price = self.parse_price(price_el.get("content") or price_el.get_text(" ", strip=True))
            orig_price: Optional[float] = None
            old_el = soup.select_one(".first_price, .price_listino, .old-price, del, s")
            if old_el:
                cand_orig = self.parse_price(old_el.get_text(" ", strip=True))
                if cand_orig and live_price and cand_orig > live_price:
                    orig_price = cand_orig

            raw_gallery: List[str] = []
            for a_el in soup.select("div.gallery a"):
                href = (a_el.get("href") or "").strip()
                if href and ("/images/" in href or "/media/products/" in href):
                    raw_gallery.append(href)
                img_el = a_el.find("img")
                if img_el:
                    src = (img_el.get("data-src") or img_el.get("src") or "").strip()
                    if src and not (href and ("/images/" in href or "/media/products/" in href)):
                        raw_gallery.append(src)
            if not raw_gallery:
                for img_el in soup.select("div.gallery img"):
                    src = (img_el.get("data-src") or img_el.get("src") or "").strip()
                    if src:
                        raw_gallery.append(src)
            gallery = self.normalize_gallery_urls(raw_gallery, base_url=self.base_url, limit=8)

            all_size_els = soup.select(".opt")
            raw_sizes: List[str] = []
            for el in soup.select(".opt.opt_on"):
                eu_val = el.get("data-eu")
                if eu_val and eu_val.strip():
                    raw_sizes.append(eu_val.strip())
                    continue
                col1 = el.select_one(".col1")
                txt = col1.get_text(strip=True) if col1 else (el.get("data-usa") or "")
                if txt:
                    raw_sizes.append(txt.strip())

            pdp_title = title or (soup.find("h1").get_text(strip=True) if soup.find("h1") else "")
            gender = (
                "women"
                if is_female_context(title=pdp_title) or is_female_context(title=product_url)
                else self.normalizer.extract_gender(pdp_title, product_url)
            )
            category = self.normalizer.detect_article_type(pdp_title, url=product_url) if pdp_title else None
            avail_text = " ".join(
                el.get_text(" ", strip=True).lower()
                for el in soup.select(
                    "[style*='cc0000'], .availability, .stock, .product-availability, #availability, .product-info-stock-sku"
                )
            )
            has_active_cart_btn = bool(
                soup.select_one(
                    "button.btn-cart:not([disabled]), button[id*='addtocart']:not([disabled]), button[id*='add-to-cart']:not([disabled])"
                )
            )
            explicit_oos = (
                ("non disponibile" in avail_text or "out of stock" in avail_text or "esaurit" in avail_text)
                and not has_active_cart_btn
            )
            if (
                explicit_oos
                or (len(all_size_els) >= 1 and len(raw_sizes) == 0)
                or (ld_ps.get("in_stock") is False and len(raw_sizes) == 0)
            ):
                in_stock = False
                sizes = []
            else:
                sizes = normalize_sizes(raw_sizes, gender=gender, category=category)
                in_stock = True if len(raw_sizes) > 0 else ld_ps.get("in_stock")
            return {
                "sizes": sizes,
                "gallery_images": gallery,
                "in_stock": in_stock,
                "price": live_price,
                "original_price": orig_price,
            }
        except Exception as e:
            logger.debug(f"[MisterTennis] fetch_pdp_details error on {product_url}: {e}")
            return {"sizes": [], "gallery_images": [], "in_stock": None, "price": None, "original_price": None}

    def fetch_sizes(self, product_url: str, title: Optional[str] = None) -> List[str]:
        """Extract verified in-stock EU/grip sizes from Mister Tennis PDP (`.opt.opt_on`)."""
        return self.fetch_pdp_details(product_url, title=title).get("sizes", [])
