import json
import logging
import re
import urllib.parse
from typing import Any, Dict, List, Optional

from bs4 import BeautifulSoup

from fitmatch.matcher.normalizer import ProductNormalizer
from fitmatch.models import Offer, normalize_sizes, is_female_context
from fitmatch.scrapers.base import BaseScraper

logger = logging.getLogger("fitmatch.scraper.irun")


class IRunScraper(BaseScraper):
    """Scraper for i-Run Italia (i-run.it) — European Running, Trail & Sports-Tech specialist."""

    store_id = "irun"
    store_name = "i-Run"
    base_url = "https://www.i-run.it"
    rating = 4.3
    review_count = 14000
    formatted_review_count = "14,0K"
    card_theme = "white"
    accent_color = "#E63312"
    free_shipping_threshold = 75.0
    standard_shipping_cost = 6.00
    courier = "BRT / Poste Italiane"
    country = "EU"

    @staticmethod
    def _is_valid_irun_img(url: Optional[str]) -> bool:
        if not url or not isinstance(url, str):
            return False
        u = url.strip()
        if not u.startswith(("http://", "https://")):
            return False
        low = u.lower()
        return "loading.gif" not in low and "blank.gif" not in low

    @classmethod
    def _extract_card_image(cls, card: Any) -> Optional[str]:
        candidates: List[str] = []
        for src_el in card.select("source[srcset]"):
            srcset = src_el.get("srcset") or ""
            for chunk in srcset.split(","):
                parts = chunk.strip().split()
                if parts and cls._is_valid_irun_img(parts[0]):
                    candidates.append(parts[0])
        for img_el in card.select("img"):
            for attr in ("src", "data-src"):
                val = img_el.get(attr)
                if cls._is_valid_irun_img(val):
                    candidates.append(val)
        if not candidates:
            return None
        # Prefer high-res JPG (-g.jpg) over WEBP or small thumbnails (-gm)
        for c in candidates:
            if "-g.jpg" in c.lower():
                return c
        for c in candidates:
            if c.lower().endswith(".jpg") or c.lower().endswith(".jpeg"):
                return c
        return candidates[0]

    def parse_listing_cards(self, html: str, limit: int = 80) -> List[Offer]:
        """Parse i-Run listing/search `article.c-productCard` cards into normalized Offers."""
        if not html:
            return []
        soup = BeautifulSoup(html, "html.parser")
        cards = soup.select("article.c-productCard")
        offers: List[Offer] = []
        seen_urls = set()

        for card in cards:
            if len(offers) >= limit:
                break
            try:
                link_el = card.select_one("a.c-productCard__content[href]") or card.select_one("a[href*='_fiche_']")
                if not link_el or not link_el.get("href"):
                    continue

                raw_href = link_el["href"].split("?")[0].strip()
                product_url = urllib.parse.urljoin(self.base_url, raw_href)
                if not product_url or product_url in seen_urls:
                    continue

                raw_name = (link_el.get("data-name") or "").strip()
                raw_brand = (link_el.get("data-brand") or "").strip() or None
                if not raw_name:
                    img_alt = card.select_one("img[alt]")
                    raw_name = (img_alt.get("alt") or "").strip() if img_alt else ""
                if not raw_name:
                    continue

                title = (
                    f"{raw_brand} {raw_name}"
                    if raw_brand and raw_brand.lower() not in raw_name.lower()
                    else raw_name
                )

                price = self.parse_price(link_el.get("data-price"))
                if not price:
                    cur_el = card.select_one(".c-productCard__currentPrice")
                    price = self.parse_price(cur_el.get_text()) if cur_el else None
                if not price or price <= 0:
                    continue

                orig_price = None
                sug_el = card.select_one(".c-productCard__suggestedPrice")
                if sug_el:
                    cand_orig = self.parse_price(sug_el.get_text())
                    if cand_orig and cand_orig > price:
                        orig_price = cand_orig

                m_pid = re.search(r"_fiche_(\d+)\.html", product_url)
                pid = m_pid.group(1) if m_pid else None
                if not pid and link_el.get("id"):
                    m_id = re.search(r"(\d+)", link_el["id"])
                    pid = m_id.group(1) if m_id else None

                img_url = self._extract_card_image(card)
                brand = ProductNormalizer.extract_brand(title, raw_brand, url=product_url)
                seen_urls.add(product_url)

                offers.append(
                    Offer(
                        store_id=self.store_id,
                        store_name=self.store_name,
                        product_id=pid,
                        title=title,
                        brand=brand,
                        price=price,
                        original_price=orig_price,
                        url=product_url,
                        image_url=img_url,
                        gallery_images=[img_url] if img_url else [],
                        available_sizes=[],
                        in_stock=True,
                    )
                )
            except Exception as exc:
                logger.debug(f"[i-Run] Card parse warning: {exc}")
                continue

        return offers

    def search(self, query: str, limit: int = 10) -> List[Offer]:
        clean_query = (query or "").strip()
        if not clean_query:
            return []
        search_url = f"{self.base_url}/ricerca.html"
        html = self._fetch_html(search_url, params={"search": clean_query})
        if not html:
            return []
        return self.parse_listing_cards(html, limit=limit)

    def fetch_pdp_details(self, product_url: str, title: Optional[str] = None) -> Dict[str, Any]:
        """Extract verified sizes, gallery images, live price, and stock status from i-Run Schema.org JSON-LD."""
        html = self._fetch_html(product_url)
        if not html:
            return {"sizes": [], "gallery_images": [], "in_stock": None, "price": None, "original_price": None}

        soup = BeautifulSoup(html, "html.parser")
        raw_sizes: List[str] = []
        in_stock: Optional[bool] = None
        prices: List[float] = []
        detected_title = title or ""

        for sc in soup.select('script[type="application/ld+json"]'):
            txt = (sc.string or "").strip()
            if not txt:
                continue
            try:
                parsed = json.loads(txt)
            except Exception:
                continue
            nodes = parsed if isinstance(parsed, list) else [parsed]
            for node in nodes:
                if not isinstance(node, dict):
                    continue
                ntype = node.get("@type")
                if ntype not in ("ProductGroup", "Product"):
                    continue
                if not detected_title and node.get("name"):
                    detected_title = str(node["name"]).strip()
                variants = node.get("hasVariant") if isinstance(node.get("hasVariant"), list) else [node]
                saw_offer = False
                any_in_stock = False
                for var in variants:
                    if not isinstance(var, dict):
                        continue
                    offs = var.get("offers")
                    offer_list = offs if isinstance(offs, list) else ([offs] if isinstance(offs, dict) else [])
                    var_in_stock = False
                    for off in offer_list:
                        if not isinstance(off, dict):
                            continue
                        saw_offer = True
                        avail = str(off.get("availability") or "")
                        if "InStock" in avail:
                            var_in_stock = True
                            any_in_stock = True
                            p_val = self.parse_price(off.get("price"))
                            if p_val and p_val > 0:
                                prices.append(p_val)
                    if var_in_stock and var.get("size"):
                        s_val = str(var["size"]).strip()
                        if s_val:
                            raw_sizes.append(s_val)
                if saw_offer:
                    in_stock = any_in_stock
                break

        price = min(prices) if prices else None
        orig_price = None
        sug_el = soup.select_one(".c-productCard__suggestedPrice, .product-suggested-price, del")
        if sug_el and price:
            cand = self.parse_price(sug_el.get_text())
            if cand and cand > price:
                orig_price = cand

        gender = ProductNormalizer.extract_gender(detected_title, product_url)
        gender_norm = "women" if is_female_context(gender=gender, title=detected_title) else None
        category = ProductNormalizer.detect_article_type(detected_title, url=product_url)
        sizes = normalize_sizes(raw_sizes, gender=gender_norm, category=category)

        raw_imgs: List[str] = []
        for el in soup.select("img[src*='photo.i-run.fr'], img[data-src*='photo.i-run.fr'], source[srcset*='photo.i-run.fr']"):
            cand = el.get("src") or el.get("data-src")
            if not cand and el.get("srcset"):
                cand = el["srcset"].split(",")[0].strip().split()[0]
            if self._is_valid_irun_img(cand):
                raw_imgs.append(cand)
        gallery = self.normalize_gallery_urls(raw_imgs, base_url=self.base_url, limit=8)

        return {
            "sizes": sizes,
            "gallery_images": gallery,
            "in_stock": in_stock,
            "price": price,
            "original_price": orig_price,
        }

    def fetch_sizes(self, product_url: str, title: Optional[str] = None) -> List[str]:
        return self.fetch_pdp_details(product_url, title=title).get("sizes", [])
