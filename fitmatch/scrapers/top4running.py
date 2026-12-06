import urllib.parse
import logging
from typing import Any, Dict, List, Optional
from bs4 import BeautifulSoup
from fitmatch.scrapers.base import BaseScraper
from fitmatch.models import Offer, normalize_sizes, is_female_context
from fitmatch.matcher.normalizer import ProductNormalizer

logger = logging.getLogger("fitmatch.scraper.top4running")


class Top4RunningScraper(BaseScraper):
    """Scraper for Top4Running (top4running.it), top European running specialist retailer."""

    store_id = "top4running"
    store_name = "Top4Running"
    base_url = "https://top4running.it"
    rating = 4.8
    review_count = 7900
    formatted_review_count = "7,9K"
    card_theme = "grid"
    accent_color = "#00B9F1"
    free_shipping_threshold = 75.00
    standard_shipping_cost = 4.90
    courier = "DPD / BRT"
    tracker_id = "214346-281297"  # Luigi's Box Italian catalog tracker ID
    api_url = "https://live.luigisbox.com/search"

    def __init__(self, timeout: int = 12):
        super().__init__(timeout=timeout)
        self.normalizer = ProductNormalizer()

    @classmethod
    def extract_canonical_url_and_id(cls, hit: Dict[str, Any]) -> tuple[Optional[str], Optional[str]]:
        """Extract live HTTP-200 `/p/...` URL (stripped of per-size query) and stable style-code ID from Luigi's Box hit."""
        attrs = hit.get("attributes") or {}

        # 1. Resolve canonical product URL from attrs["web_url"] (Luigi's Box `hit["url"]` is often a bare style code!)
        product_url: Optional[str] = None
        raw_web_urls = attrs.get("web_url")
        web_url_candidates: List[str] = []
        if isinstance(raw_web_urls, list):
            web_url_candidates.extend(str(u).strip() for u in raw_web_urls if u)
        elif isinstance(raw_web_urls, str) and raw_web_urls.strip():
            web_url_candidates.append(raw_web_urls.strip())

        for cand in web_url_candidates:
            if cand.startswith("http") or cand.startswith("/"):
                full = urllib.parse.urljoin(cls.base_url, cand)
                parsed = urllib.parse.urlparse(full)
                if "/p/" in parsed.path:
                    qs = urllib.parse.parse_qsl(parsed.query, keep_blank_values=False)
                    filtered = [(k, v) for k, v in qs if k.lower() != "size" and not k.lower().startswith("utm_")]
                    product_url = urllib.parse.urlunparse(
                        parsed._replace(query=urllib.parse.urlencode(filtered), fragment="")
                    )
                    break

        raw_url = str(hit.get("url") or "").strip()
        if not product_url and raw_url:
            if raw_url.startswith("http") or raw_url.startswith("/p/"):
                full = urllib.parse.urljoin(cls.base_url, raw_url)
                parsed = urllib.parse.urlparse(full)
                qs = urllib.parse.parse_qsl(parsed.query, keep_blank_values=False)
                filtered = [(k, v) for k, v in qs if k.lower() != "size" and not k.lower().startswith("utm_")]
                product_url = urllib.parse.urlunparse(
                    parsed._replace(query=urllib.parse.urlencode(filtered), fragment="")
                )

        # 2. Resolve stable product ID (style code / item_group_id — never producer_id ['1'] or fluctuating EAN lists)
        pid: Optional[str] = None
        igid = attrs.get("item_group_id")
        if isinstance(igid, list) and igid and str(igid[0]).strip():
            pid = str(igid[0]).strip()
        elif isinstance(igid, (str, int)) and str(igid).strip():
            pid = str(igid).strip()

        if not pid and raw_url and "/" not in raw_url and not raw_url.startswith("["):
            pid = raw_url

        if not pid and hit.get("identity_hash"):
            pid = str(hit["identity_hash"]).strip()

        if not pid and product_url:
            slug = urllib.parse.urlparse(product_url).path.rstrip("/").split("/")[-1]
            pid = slug or None

        return product_url, pid

    def search(self, query: str, limit: int = 10) -> List[Offer]:
        params = {
            "tracker_id": self.tracker_id,
            "q": query,
            "size": min(max(limit * 3, 20), 50)
        }
        data = self._fetch_json(self.api_url, params=params)
        if not data or not isinstance(data, dict):
            return []

        hits = data.get("results", {}).get("hits", [])
        offers: List[Offer] = []
        seen_urls = set()

        for h in hits:
            # Skip query suggestions and facets
            if h.get("type") != "item":
                continue

            attrs = h.get("attributes", {})
            avail = attrs.get("availability")
            if avail is not None and str(avail).strip().lower() in {"0", "false", "out_of_stock"}:
                continue

            title = attrs.get("title")
            price = self.parse_price(attrs.get("price_amount"))
            product_url, pid = self.extract_canonical_url_and_id(h)
            if not title or not price or price <= 0 or not product_url:
                continue
            if product_url in seen_urls:
                continue
            seen_urls.add(product_url)

            brand_raw = attrs.get("brand")
            brand = (
                brand_raw[0]
                if isinstance(brand_raw, list) and brand_raw
                else (brand_raw if isinstance(brand_raw, str) else None)
            )

            # Ensure canonical brand is part of title if not already present
            full_title = (
                f"{brand} {title}"
                if brand and not title.lower().startswith(brand.lower())
                else title
            )

            orig_price = self.parse_price(attrs.get("price_old_amount"))
            if orig_price and orig_price <= price:
                orig_price = None
            img_url = attrs.get("image_link")

            raw_sizes = attrs.get("sizes_eu") or attrs.get("sizes_default") or attrs.get("Size") or []
            gender = "women" if is_female_context(title=full_title) or is_female_context(title=product_url) else self.normalizer.extract_gender(full_title, product_url)
            category = self.normalizer.detect_article_type(full_title)
            sizes = normalize_sizes(raw_sizes, gender=gender, category=category)

            offers.append(
                Offer(
                    store_id=self.store_id,
                    store_name=self.store_name,
                    product_id=pid if pid else None,
                    title=full_title,
                    brand=brand,
                    price=price,
                    original_price=orig_price,
                    url=product_url,
                    image_url=img_url,
                    available_sizes=sizes,
                    in_stock=True
                )
            )

            if len(offers) >= limit:
                break

        return offers

    def fetch_pdp_details(self, product_url: str, title: Optional[str] = None) -> Dict[str, Any]:
        """Extract live price, in-stock sizes and full-resolution JSON-LD gallery from Top4Running PDP."""
        try:
            html = self._fetch_html(product_url)
            if not html:
                return {"sizes": [], "gallery_images": [], "in_stock": None, "price": None, "original_price": None}
            soup = BeautifulSoup(html, "html.parser")
            ld_ps = self.extract_jsonld_price_and_stock(soup)
            live_price = ld_ps.get("price")
            orig_price: Optional[float] = None
            old_el = soup.select_one(".price-info-rec_price, .price-old, .line-through, del, s")
            if old_el:
                cand_orig = self.parse_price(old_el.get_text(" ", strip=True))
                if cand_orig and live_price and cand_orig > live_price:
                    orig_price = cand_orig

            # Full-res product angle photos live cleanly in Product JSON-LD
            gallery = self.extract_jsonld_images(soup, base_url=self.base_url, limit=8)
            if len(gallery) < 2:
                dom_imgs = [
                    (img.get("data-src") or img.get("src") or "").strip()
                    for img in soup.select("[class*='gallery'] img, [class*='slider'] img")
                    if "-120." not in (img.get("data-src") or img.get("src") or "")
                ]
                gallery = self.normalize_gallery_urls(gallery + dom_imgs, base_url=self.base_url, limit=8)

            sel = soup.select_one("select#js-detail-select-size, select[name='detail_size']")
            if not sel:
                return {
                    "sizes": [],
                    "gallery_images": gallery,
                    "in_stock": ld_ps.get("in_stock"),
                    "price": live_price,
                    "original_price": orig_price,
                }

            raw_sizes: List[str] = []
            total_real_opts = 0
            for opt in sel.select("option"):
                val = (opt.get("value") or "").strip()
                if not val:
                    continue
                total_real_opts += 1
                if opt.has_attr("disabled"):
                    continue
                txt = opt.get_text(" ", strip=True)
                if not txt:
                    continue
                primary = txt.split("|")[0].strip()
                if primary:
                    raw_sizes.append(primary)
            pdp_title = title or (soup.find("h1").get_text(strip=True) if soup.find("h1") else "")
            gender = "women" if is_female_context(title=pdp_title) or is_female_context(title=product_url) else self.normalizer.extract_gender(pdp_title, product_url)
            category = self.normalizer.detect_article_type(pdp_title) if pdp_title else None
            sizes = normalize_sizes(raw_sizes, gender=gender, category=category)
            in_stock = (len(raw_sizes) > 0) if total_real_opts >= 1 else ld_ps.get("in_stock")
            return {
                "sizes": sizes,
                "gallery_images": gallery,
                "in_stock": in_stock,
                "price": live_price,
                "original_price": orig_price,
            }
        except Exception as e:
            logger.debug(f"[Top4Running] fetch_pdp_details error on {product_url}: {e}")
            return {"sizes": [], "gallery_images": [], "in_stock": None, "price": None, "original_price": None}

    def fetch_sizes(self, product_url: str, title: Optional[str] = None) -> List[str]:
        """Extract in-stock sizes from Top4Running PDP size selector."""
        return self.fetch_pdp_details(product_url, title=title).get("sizes", [])
