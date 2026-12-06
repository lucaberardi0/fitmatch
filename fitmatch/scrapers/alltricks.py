import re
import urllib.parse
import logging
import time
from typing import List, Optional, Dict, Any
from bs4 import BeautifulSoup
from fitmatch.scrapers.base import BaseScraper
from fitmatch.models import Offer, normalize_sizes

logger = logging.getLogger("fitmatch.scraper.alltricks")


class AlltricksScraper(BaseScraper):
    """Scraper for Alltricks (alltricks.it), European leader in cycling, outdoor, GPS & fitness equipment (Decathlon Group)."""

    store_id = "alltricks"
    store_name = "Alltricks"
    base_url = "https://www.alltricks.it"
    rating = 4.2
    review_count = 1323
    formatted_review_count = "1,3K"
    card_theme = "colored"
    accent_color = "#007AB8"
    free_shipping_threshold = 69.0
    standard_shipping_cost = 4.99
    courier = "Bartolini (BRT)"
    api_key = "key_PQ0WloSnsVtffWIN"
    api_base = "https://ac.cnstrc.com/search"
    MAX_VALID_PRICE = 50000.0  # Reject Alltricks 99999.00 OOS sentinel price

    @staticmethod
    def extract_canonical_product_id(product_url: str, fallback_id: Any = None) -> Optional[str]:
        """Extract canonical Alltricks `P-<id>` product ID from URL to prevent second-life/variation duplicates."""
        if product_url:
            m = re.search(r"/P-(\d+)", product_url)
            if m:
                return m.group(1)
        if fallback_id is not None and str(fallback_id).strip():
            return str(fallback_id).strip()
        return None

    @staticmethod
    def _merge_gallery_dedupe_thumbs(primary_img: Optional[str], pdp_gallery: List[str]) -> List[str]:
        """Prefer full-res `large/` or `merch/` images and skip duplicate `medium/` thumbnails with the same filename."""
        merged: List[str] = []
        seen_names = set()
        # Full-res PDP images first, then Constructor.io search image if distinct
        ordered = list(pdp_gallery or [])
        if primary_img:
            ordered.append(primary_img)
        for u in ordered:
            if not u:
                continue
            fname = urllib.parse.urlparse(u).path.rsplit("/", 1)[-1].lower()
            if fname and fname in seen_names:
                continue
            if u not in merged:
                merged.append(u)
                if fname:
                    seen_names.add(fname)
        return merged[:8]

    @staticmethod
    def _is_discontinued_category_page(soup: BeautifulSoup) -> bool:
        """Detect Alltricks 301 redirect from discontinued `/P-...` URL to `/C-...` category CollectionPage."""
        canon = soup.find("link", rel="canonical")
        if canon and canon.get("href"):
            href = str(canon["href"])
            if "/C-" in href and "/P-" not in href:
                return True
        has_collection_ld = False
        has_product_ld = False
        for sc in soup.find_all("script", type="application/ld+json"):
            raw = sc.string or sc.get_text() or ""
            if "CollectionPage" in raw:
                has_collection_ld = True
            if '"Product"' in raw or '"ProductGroup"' in raw:
                has_product_ld = True
        return has_collection_ld and not has_product_ld

    def __init__(self, timeout: int = 12):
        super().__init__(timeout=timeout)
        self.headers.update({
            "Accept": "text/html,application/xhtml+xml,application/xml;q=0.9,*/*;q=0.8",
            "Referer": "https://www.alltricks.it/",
        })

    def search(self, query: str, limit: int = 10) -> List[Offer]:
        quoted_query = urllib.parse.quote(query.strip())
        url = f"{self.api_base}/{quoted_query}?key={self.api_key}&num_results_per_page={min(max(limit * 2, 10), 30)}"

        data = self._fetch_json(url)
        if not data or not isinstance(data, dict):
            return []

        results = data.get("response", {}).get("results", [])
        candidates: List[Dict[str, Any]] = []

        seen_urls = set()
        for item in results:
            title = item.get("value")
            d = item.get("data") or {}
            raw_url = (d.get("url") or "").split("?")[0].strip()

            raw_price = d.get("sale_price") or d.get("price")
            price = self.parse_price(raw_price)

            if not title or not price or price <= 0 or price >= self.MAX_VALID_PRICE or not raw_url:
                continue
            if raw_url in seen_urls:
                continue
            seen_urls.add(raw_url)

            brand = d.get("brand")
            if not brand or not isinstance(brand, str):
                brand = None

            full_title = (
                f"{brand} {title}"
                if brand and not title.lower().startswith(brand.lower())
                else title
            )

            # Check original vs discounted price
            list_price = self.parse_price(d.get("price"))
            orig_price = list_price if (list_price and list_price < self.MAX_VALID_PRICE and list_price > price) else None

            img_url = d.get("image_url")
            pid = self.extract_canonical_product_id(raw_url, fallback_id=d.get("id") or item.get("variation_id")) or ""

            candidates.append({
                "pid": pid,
                "title": full_title,
                "brand": brand,
                "price": price,
                "orig_price": orig_price,
                "url": raw_url,
                "img_url": img_url
            })

            if len(candidates) >= limit:
                break

        if not candidates:
            return []

        details_results: List[Dict[str, Any]] = []
        for idx, cand in enumerate(candidates):
            if idx > 0:
                time.sleep(0.12)
            try:
                details_results.append(self.fetch_pdp_details(cand["url"], title=cand["title"]))
            except Exception:
                details_results.append({"sizes": [], "gallery_images": [], "in_stock": None})

        offers: List[Offer] = []
        for cand, det in zip(candidates, details_results):
            gallery = self._merge_gallery_dedupe_thumbs(cand["img_url"], det.get("gallery_images") or [])
            live_price = det.get("price")
            final_price = live_price if (live_price and 0 < live_price < self.MAX_VALID_PRICE) else cand["price"]
            live_orig = det.get("original_price")
            final_orig = (
                live_orig
                if (live_orig and final_price < live_orig < self.MAX_VALID_PRICE)
                else (cand["orig_price"] if (cand["orig_price"] and cand["orig_price"] > final_price) else None)
            )
            offers.append(
                Offer(
                    store_id=self.store_id,
                    store_name=self.store_name,
                    product_id=cand["pid"] if cand["pid"] else None,
                    title=cand["title"],
                    brand=cand["brand"],
                    price=final_price,
                    original_price=final_orig,
                    url=cand["url"],
                    image_url=gallery[0] if gallery else cand["img_url"],
                    gallery_images=gallery[:8],
                    available_sizes=det.get("sizes") or [],
                    in_stock=True if det.get("in_stock") is None else bool(det["in_stock"]),
                )
            )

        return offers

    def fetch_pdp_details(self, product_url: str, title: Optional[str] = None) -> Dict[str, Any]:
        """Fetch verified in-stock sizes, live price, large Swiper gallery photos, and stock status from Alltricks PDP."""
        try:
            html = self._fetch_html(product_url)
            if not html:
                return {"sizes": [], "gallery_images": [], "in_stock": None, "price": None, "original_price": None}
            soup = BeautifulSoup(html, "html.parser")
            if self._is_discontinued_category_page(soup):
                return {"sizes": [], "gallery_images": [], "in_stock": False, "price": None, "original_price": None}

            ld_ps = self.extract_jsonld_price_and_stock(soup)
            live_price = ld_ps.get("price")
            if live_price and live_price >= self.MAX_VALID_PRICE:
                live_price = None
            orig_price: Optional[float] = None
            old_el = soup.select_one(
                "#product-header-order-price .alltricks-Price-old, "
                "#form_current_product .alltricks-Price-old, "
                ".alltricks-Price-old, .price-old, del, s"
            )
            if old_el:
                cand_orig = self.parse_price(old_el.get_text(" ", strip=True))
                if cand_orig and live_price and live_price < cand_orig < self.MAX_VALID_PRICE:
                    orig_price = cand_orig

            # Primary product gallery lives cleanly inside .swiper .swiper-zoom-container
            raw_gallery: List[str] = []
            for img in soup.select(".swiper .swiper-zoom-container img, .swiper-slide img"):
                src = (img.get("data-src") or img.get("src") or "").strip()
                if src and "product-cdn.alltricks.com/large/" in src:
                    raw_gallery.append(src)
            if not raw_gallery:
                raw_gallery = self.extract_jsonld_images(soup, base_url=self.base_url, limit=8)
            gallery = self.normalize_gallery_urls(raw_gallery, base_url=self.base_url, limit=8)

            # Strictly scope size selector to main product order form so one-size items NEVER steal cross-sell .productCard sizes!
            sel = soup.select_one(
                '#form_current_product select[name="product_id"], '
                '#product-header-order-size-select select[name="product_id"], '
                '#product-header-order-form select[name="product_id"]'
            )
            if sel is None:
                has_main_order_container = bool(
                    soup.select_one("#form_current_product, #product-header-order-size-select, #product-header-order-form")
                )
                if not has_main_order_container:
                    for cand_sel in soup.select('select[name="product_id"]'):
                        if cand_sel.find_parent(
                            class_=lambda c: c and any(
                                bad in (" ".join(c) if isinstance(c, list) else str(c)).lower()
                                for bad in ("productcard", "upsell", "cross-sell", "crosssell", "recommend", "similar", "carousel", "swiper-slide")
                            )
                        ):
                            continue
                        sel = cand_sel
                        break
            if not sel:
                return {
                    "sizes": [],
                    "gallery_images": gallery,
                    "in_stock": ld_ps.get("in_stock"),
                    "price": live_price,
                    "original_price": orig_price,
                }

            sizes: List[str] = []
            total_real_opts = 0
            for opt in sel.select("option"):
                val = opt.get("value", "").strip()
                if not val:
                    continue
                total_real_opts += 1
                if opt.has_attr("disabled") or "disabled" in (opt.get("class") or []):
                    continue
                stock_label = (opt.get("data-stock-label") or "").lower()
                if any(w in stock_label for w in ["esaurito", "epuis", "out of stock", "non disponib"]):
                    continue
                txt = opt.get("data-label") or opt.get_text(strip=True)
                if txt and not any(w in txt.lower() for w in ["taglia", "select", "seleziona"]):
                    sizes.append(txt)

            norm_sizes = self.normalize_sizes_for_product(sizes, title=title, url=product_url, soup=soup)
            in_stock = (len(sizes) > 0) if total_real_opts >= 2 else ld_ps.get("in_stock")
            return {
                "sizes": norm_sizes,
                "gallery_images": gallery,
                "in_stock": in_stock,
                "price": live_price,
                "original_price": orig_price,
            }
        except Exception as e:
            logger.debug(f"[Alltricks] fetch_pdp_details error on {product_url}: {e}")
            return {"sizes": [], "gallery_images": [], "in_stock": None, "price": None, "original_price": None}

    def fetch_sizes(self, product_url: str, title: Optional[str] = None) -> List[str]:
        """Fetch verified in-stock sizes from Alltricks product detail page."""
        return self.fetch_pdp_details(product_url, title=title).get("sizes", [])
