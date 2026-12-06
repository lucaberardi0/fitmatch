import re
import json
import logging
import urllib.parse
from concurrent.futures import ThreadPoolExecutor
from typing import List, Optional, Dict, Any
from bs4 import BeautifulSoup
from fitmatch.scrapers.base import BaseScraper
from fitmatch.models import Offer, normalize_sizes, is_female_context
from fitmatch.matcher.normalizer import ProductNormalizer

logger = logging.getLogger("fitmatch.scraper.sportler")


class SportlerScraper(BaseScraper):
    """Scraper for Sportler (sportler.com) — Top Italian sporting goods retailer in Northern Italy & Alps."""

    store_id = "sportler"
    store_name = "Sportler"
    base_url = "https://www.sportler.com"
    rating = 3.6
    review_count = 400
    formatted_review_count = "400"
    card_theme = "colored"
    accent_color = "#B81820"
    free_shipping_threshold = 100.0
    standard_shipping_cost = 4.95
    courier = "SDA / Corriere Espresso"
    suggest_url = "https://www.sportler.com/it/FactFinderSuggestRequestProxy/cid-121.html"

    @staticmethod
    def _pick_best_srcset_image(img_el: Any) -> Optional[str]:
        if not img_el:
            return None
        srcset = img_el.get("data-srcset") or img_el.get("srcset") or ""
        best_url = None
        best_width = -1
        for chunk in srcset.split(","):
            parts = chunk.strip().split()
            if not parts:
                continue
            cand_url = parts[0].strip()
            if not cand_url.startswith("http"):
                continue
            width = 0
            if len(parts) > 1 and parts[1].lower().endswith("w"):
                try:
                    width = int(parts[1][:-1])
                except ValueError:
                    width = 0
            if width >= best_width:
                best_width = width
                best_url = cand_url
        if best_url:
            return best_url
        for attr in ("data-src", "src"):
            val = (img_el.get(attr) or "").strip()
            if val.startswith("http"):
                return val
        return None

    def parse_listing_boxes(self, html: str, limit: int = 120) -> List[Offer]:
        """Parse Sportler category listing `.singleProductBox` cards directly without hitting PDPs."""
        if not html or "Client Challenge" in html or "/_fs-ch-" in html:
            return []
        soup = BeautifulSoup(html, "html.parser")
        boxes = soup.select(".singleProductBox[data-gtm-product-click]")
        offers: List[Offer] = []
        seen_urls = set()

        for box in boxes:
            try:
                raw_gtm = box.get("data-gtm-product-click") or ""
                gtm = json.loads(raw_gtm)
                items = (gtm.get("ecommerce") or {}).get("items") or []
                if not items:
                    continue
                it = items[0]

                price = self.parse_price(it.get("price"))
                if not price or price <= 0:
                    continue
                disc = self.parse_price(it.get("discount"))
                orig_price = round(price + disc, 2) if (disc and disc > 0) else None

                link_el = box.select_one("a.activeVariant[href], a[data-gtm-action='click-productbox'][href], a[href*='/it/p/']")
                if not link_el or not link_el.get("href"):
                    continue
                raw_href = link_el["href"].split("?")[0].strip()
                product_url = urllib.parse.urljoin(self.base_url, raw_href)
                if product_url in seen_urls:
                    continue
                seen_urls.add(product_url)

                brand = (it.get("item_brand") or "").strip() or None
                raw_name = (it.get("item_name") or "").strip()
                if not raw_name:
                    continue
                title = f"{brand} {raw_name}" if (brand and not raw_name.lower().startswith(brand.lower())) else raw_name
                brand = self.normalizer.extract_brand(title, brand, url=product_url)

                img_url = self._pick_best_srcset_image(box.select_one("img"))
                pid = str(it.get("item_id") or "").strip() or None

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
                if len(offers) >= limit:
                    break
            except Exception:
                continue
        return offers

    def __init__(self, timeout: int = 12):
        super().__init__(timeout=timeout)
        self.normalizer = ProductNormalizer()
        self.suggest_headers = {
            **self.headers,
            "Accept": "application/json, text/javascript, */*; q=0.01",
            "X-Requested-With": "XMLHttpRequest",
            "Referer": "https://www.sportler.com/it",
        }

    def search(self, query: str, limit: int = 10) -> List[Offer]:
        """Search Sportler catalog via FactFinder API and concurrent detail parsing."""
        params = {
            "searchTerm": query.strip(),
            "channel": "it",
            "format": "json"
        }

        try:
            resp = self.session.get(
                self.suggest_url,
                params=params,
                headers=self.suggest_headers,
                impersonate="chrome",
                timeout=self.timeout,
            )
            data = resp.json() if resp.status_code == 200 else None
        except Exception as e:
            logger.debug(f"[Sportler] Suggest request failed: {e}")
            data = None
        if not data or not isinstance(data, dict):
            logger.debug(f"[Sportler] No suggest response for query: {query}")
            return []

        suggestions = data.get("suggestions", [])
        candidates = []
        for s in suggestions:
            attrs = s.get("attributes", {})
            deeplink = attrs.get("deeplink")
            if deeplink and "/it/p/" in deeplink:
                candidates.append({
                    "url": deeplink.split("?")[0],
                    "raw_name": s.get("name", "").strip(),
                    "image": s.get("image"),
                    "id": attrs.get("id") or attrs.get("articleNr") or attrs.get("masterId")
                })

        if not candidates:
            return []

        target_candidates = candidates[:max(limit, 4)]
        offers: List[Offer] = []

        # Concurrent fetch of candidate product pages to extract precise pricing and sizes
        with ThreadPoolExecutor(max_workers=min(len(target_candidates), 5)) as executor:
            futures = [
                executor.submit(self._fetch_product_details, cand)
                for cand in target_candidates
            ]
            for fut in futures:
                try:
                    offer = fut.result()
                    if offer:
                        offers.append(offer)
                except Exception as e:
                    logger.warning(f"[Sportler] Failed to parse product candidate: {e}")

        return offers[:limit]

    def _fetch_product_details(self, candidate: Dict[str, Any]) -> Optional[Offer]:
        """Fetch product detail page to parse exact price, discount, and in-stock sizes."""
        url = candidate["url"]
        html = self._fetch_html(url)
        if not html:
            return None
        if "Client Challenge" in html or "/_fs-ch-" in html:
            logger.warning(f"[Sportler] Product page gated by anti-bot Client Challenge: {url}")
            return None
        soup = BeautifulSoup(html, "html.parser")

        # 1. Parse GTM dataLayer for price and discount
        price = None
        orig_price = None
        brand = None
        title = candidate.get("raw_name")
        image_url = candidate.get("image")

        matches = re.findall(r"dataLayer\.push\((.*?)\);", html, re.DOTALL)
        for m in matches:
            if "item_name" in m:
                try:
                    d = json.loads(m.strip())
                    items = d.get("ecommerce", {}).get("items", [])
                    if items:
                        it = items[0]
                        p_val = self.parse_price(it.get("price"))
                        if p_val and p_val > 0:
                            price = p_val
                            disc = self.parse_price(it.get("discount"))
                            if disc and disc > 0:
                                orig_price = round(price + disc, 2)
                        if it.get("item_brand"):
                            brand = it["item_brand"].strip()
                        if it.get("item_name") and not title:
                            title = it["item_name"].strip()
                        break
                except Exception:
                    pass

        # Fallback price regex in HTML if dataLayer missed
        if not price:
            p_match = re.search(r"class=[\"']price[\"'][^>]*>[\s\n]*€?\s*([\d\.,]+)", html, re.I)
            if p_match:
                price = self.parse_price(p_match.group(1))

        if not price:
            return None

        # Clean title
        if title:
            # Sportler titles often end with ' - scarpe running neutre - uomo' or similar
            title = re.sub(r"\s*-\s*scarpe.*$", "", title, flags=re.I).strip()
            title = re.sub(r"\s*-\s*sneakers.*$", "", title, flags=re.I).strip()
            title = re.sub(r"\s*-\s*gilet.*$", "", title, flags=re.I).strip()
            title = re.sub(r"\s*-\s*pantaloni.*$", "", title, flags=re.I).strip()
        else:
            title = candidate.get("raw_name") or "Articolo Sportler"

        if not brand:
            brand = self.normalizer.extract_brand(title)
        if brand and not title.lower().startswith(brand.lower()):
            title = f"{brand} {title}"

        # 2. Extract in-stock sizes
        sizes = self.fetch_sizes(url, html=html, title=title)

        # 3. High quality image if available
        og_img = soup.find("meta", property="og:image")
        if og_img and og_img.get("content"):
            image_url = og_img["content"]
        elif image_url and "_micro_" in image_url:
            image_url = image_url.replace("_micro_", "_c600_")

        return Offer(
            store_id=self.store_id,
            store_name=self.store_name,
            product_id=str(candidate.get("id")) if candidate.get("id") else None,
            title=title,
            brand=brand,
            price=price,
            original_price=orig_price,
            url=url,
            image_url=image_url,
            available_sizes=sizes,
            in_stock=True
        )

    def fetch_pdp_details(self, product_url: str, title: Optional[str] = None) -> Dict[str, Any]:
        """Extract live price, discount, gallery, and verified in-stock sizes from Sportler PDP when accessible."""
        try:
            html = self._fetch_html(product_url)
            if not html or "Client Challenge" in html or "/_fs-ch-" in html:
                return {"sizes": [], "gallery_images": [], "in_stock": None, "price": None, "original_price": None}

            soup = BeautifulSoup(html, "html.parser")
            ld_ps = self.extract_jsonld_price_and_stock(soup)
            price: Optional[float] = ld_ps.get("price")
            orig_price: Optional[float] = None
            for m in re.findall(r"dataLayer\.push\((.*?)\);", html, re.DOTALL):
                if "item_name" not in m:
                    continue
                try:
                    d = json.loads(m.strip())
                    items = d.get("ecommerce", {}).get("items", [])
                    if items:
                        it = items[0]
                        p_val = self.parse_price(it.get("price"))
                        if p_val and p_val > 0:
                            price = p_val
                            disc = self.parse_price(it.get("discount"))
                            if disc and disc > 0:
                                orig_price = round(price + disc, 2)
                        break
                except Exception:
                    pass

            if not price:
                p_match = re.search(r"class=[\"']price[\"'][^>]*>[\s\n]*€?\s*([\d\.,]+)", html, re.I)
                if p_match:
                    price = self.parse_price(p_match.group(1))

            raw_gallery = self.extract_jsonld_images(soup, base_url=self.base_url, limit=8)
            og_img = soup.find("meta", property="og:image")
            if og_img and og_img.get("content"):
                raw_gallery = self.normalize_gallery_urls([og_img["content"]] + raw_gallery, base_url=self.base_url, limit=8)

            size_select = soup.find("select", id=re.compile(r"filterorig_size", re.I))
            sizes = self.fetch_sizes(product_url, html=html, title=title)
            in_stock = ld_ps.get("in_stock")
            if size_select is not None:
                real_opts = [
                    o for o in size_select.find_all("option")
                    if o.get_text(strip=True) and not any(w in o.get_text(strip=True).lower() for w in ("seleziona", "scegli", "taglia"))
                ]
                if len(real_opts) >= 1:
                    in_stock = len(sizes) > 0

            return {
                "sizes": sizes,
                "gallery_images": raw_gallery,
                "in_stock": in_stock,
                "price": price,
                "original_price": orig_price if (orig_price and price and orig_price > price) else None,
            }
        except Exception as e:
            logger.debug(f"[Sportler] fetch_pdp_details error on {product_url}: {e}")
            return {"sizes": [], "gallery_images": [], "in_stock": None, "price": None, "original_price": None}

    def fetch_sizes(self, product_url: str, html: Optional[str] = None, title: Optional[str] = None) -> List[str]:
        """Extract verified in-stock sizes from Sportler PDP without stripping unit markers (UK/US/EU)."""
        try:
            if not html:
                html = self._fetch_html(product_url)
            if not html or "Client Challenge" in html or "/_fs-ch-" in html:
                return []
            soup = BeautifulSoup(html, "html.parser")
            sizes: List[str] = []
            size_select = soup.find("select", id=re.compile(r"filterorig_size", re.I))
            if size_select:
                for opt in size_select.find_all("option"):
                    if opt.has_attr("disabled") or "disabled" in opt.get("class", []):
                        continue
                    raw_s = opt.get_text(strip=True)
                    if not raw_s or any(w in raw_s.lower() for w in ["seleziona", "scegli", "taglia", "esaurito", "non disponibile"]):
                        continue
                    clean_s = raw_s.strip().replace(",", ".")
                    if clean_s:
                        sizes.append(clean_s)
            else:
                size_inp = soup.find("input", id=re.compile(r"filterorig_size", re.I))
                if size_inp and size_inp.get("value"):
                    clean_s = size_inp["value"].strip().replace(",", ".")
                    if clean_s and clean_s.lower() not in ["no size", "senza taglia"]:
                        sizes.append(clean_s)
            pdp_title = title or (soup.find("h1").get_text(strip=True) if soup.find("h1") else "")
            gender = "women" if is_female_context(title=pdp_title) or is_female_context(title=product_url) else self.normalizer.extract_gender(pdp_title, product_url)
            category = self.normalizer.detect_article_type(pdp_title) if pdp_title else None
            return normalize_sizes(sizes, gender=gender, category=category)
        except Exception as e:
            logger.debug(f"[Sportler] fetch_sizes error on {product_url}: {e}")
            return []
