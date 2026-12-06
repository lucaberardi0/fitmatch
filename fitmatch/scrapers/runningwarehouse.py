import re
import time
import urllib.parse
from concurrent.futures import ThreadPoolExecutor
from typing import List, Optional
from bs4 import BeautifulSoup
from fitmatch.scrapers.base import BaseScraper
from fitmatch.models import Offer, normalize_sizes


class RunningWarehouseScraper(BaseScraper):
    """Scraper for Running Warehouse Europe (runningwarehouse.eu), premier running gear specialist."""

    store_id = "runningwarehouse"
    store_name = "Running Warehouse Europe"
    base_url = "https://www.runningwarehouse.eu"
    rating = 3.5
    review_count = 32
    formatted_review_count = "32"
    card_theme = "colored"
    accent_color = "#0A378C"
    free_shipping_threshold = 59.0
    standard_shipping_cost = 10.00
    courier = "UPS / FedEx / DHL"

    def __init__(self, timeout: int = 12):
        super().__init__(timeout=timeout)
        # Setting SMID cookie ensures all displayed prices are in EUR with 22% Italian VAT included
        self.session.cookies.set("SMID", "smc_new:lang=IT:vat=IT", domain="runningwarehouse.eu")
        self.headers["Accept-Language"] = "it-IT,it;q=0.9,en-US;q=0.8,en;q=0.7"

    def search(self, query: str, limit: int = 10) -> List[Offer]:
        search_url = f"{self.base_url}/search-eu.html"
        params = {"searchtext": query}
        html = self._fetch_html(search_url, params=params)
        if not html:
            return []

        soup = BeautifulSoup(html, "html.parser")
        cells = soup.select(".cattable-wrap-cell")
        offers: List[Offer] = []
        candidates = []

        for cell in cells:
            try:
                title = cell.get("data-gtm_impression_name")
                link_el = cell.select_one("a.cattable-wrap-cell-imgwrap-inner, a")
                if not link_el or not link_el.get("href"):
                    continue
                href = link_el["href"]
                product_url = urllib.parse.urljoin(self.base_url, href)

                if not title:
                    title = link_el.get_text(strip=True)
                if not title:
                    continue

                # Brand cleaning (remove category suffixes like " RUNNING Footwear" or " RUNNING")
                raw_brand = cell.get("data-gtm_impression_brand") or ""
                brand = re.sub(r"(?i)\s*(?:running|footwear|padel|tennis|apparel|accessories|equipment|-).*$", "", raw_brand).strip()
                if not brand:
                    brand = None

                # Current Price from GTM attribute or fallback to text
                price = self.parse_price(cell.get("data-gtm_impression_price"))
                if not price:
                    m_p = re.search(r"(\d+[\.,]\d{2})\s*€", cell.text)
                    if m_p:
                        price = self.parse_price(m_p.group(1))

                if not price:
                    continue

                # Original / List Price (SRP)
                orig_price = None
                m_srp = re.search(r"SRP\s*(\d+[\.,]\d{2})", cell.text)
                if m_srp:
                    orig_price = self.parse_price(m_srp.group(1))

                pid = cell.get("data-code")

                # Image URL (upgrade to higher resolution 500px if available)
                img_el = cell.select_one("img")
                raw_img = None
                if img_el:
                    raw_img = img_el.get("src")
                    if not raw_img or "blank.gif" in raw_img:
                        raw_img = img_el.get("data-src") or (img_el.get("data-srcset", "").split(" ")[0] if img_el.get("data-srcset") else None)
                if (not raw_img or not raw_img.startswith("http")) and pid:
                    raw_img = f"https://img.runningwarehouse.eu/watermark/rs.php?path={pid}-1.jpg&nw=500"

                img_url = raw_img if raw_img and raw_img.startswith("http") else None
                if img_url and "nw=210" in img_url:
                    img_url = img_url.replace("nw=210", "nw=500")

                # In-stock sizes from search preview card: only trust explicit EU sizes (>= 32);
                # ambiguous bare US numbers (< 32) trigger PDP fetch_sizes() to read authoritative data-eu.
                sizes = []
                m_sizes = re.search(r"Solo taglia\s*([0-9.,\s]+)", cell.text)
                if m_sizes:
                    raw_s = m_sizes.group(1).split(",")
                    parsed_vals = []
                    for s in raw_s:
                        cleaned = re.sub(r"[^0-9.]", "", s.strip().replace(",", "."))
                        if cleaned:
                            cleaned = re.sub(r"\.0$", "", cleaned)
                            try:
                                parsed_vals.append((cleaned, float(cleaned)))
                            except ValueError:
                                pass
                    if parsed_vals and all(v >= 32.0 for _, v in parsed_vals):
                        sizes = [c for c, _ in parsed_vals]

                # Only keep verified card image here — never fabricate guessing `-2/-3/-4.jpg` 404 URLs!
                gallery_urls = [img_url] if img_url else []

                candidates.append({
                    "pid": pid,
                    "title": title,
                    "brand": brand,
                    "price": price,
                    "orig_price": orig_price,
                    "url": product_url,
                    "img_url": img_url,
                    "gallery_urls": gallery_urls,
                    "sizes": self.normalize_sizes_for_product(sizes, title=title, url=product_url)
                })
                if len(candidates) >= limit:
                    break
            except Exception:
                continue

        if not candidates:
            return []

        # Fetch real PDP details (verified EU sizes, real multi-angle gallery, live price/SRP)
        with ThreadPoolExecutor(max_workers=min(len(candidates), 2)) as executor:
            def _polite_pdp(c: dict) -> dict:
                time.sleep(0.15)
                return self.fetch_pdp_details(c["url"], title=c["title"])
            pdp_list = list(executor.map(_polite_pdp, candidates))

        for c, det in zip(candidates, pdp_list):
            if det.get("sizes"):
                c["sizes"] = det["sizes"]
            if det.get("gallery_images"):
                merged = list(det["gallery_images"])
                if c["img_url"] and c["img_url"] not in merged:
                    merged.insert(0, c["img_url"])
                c["gallery_urls"] = merged[:8]
            live_price = det.get("price") or c["price"]
            live_orig = det.get("original_price") if det.get("price") else c["orig_price"]
            if live_orig and live_orig <= live_price:
                live_orig = None
            in_stock = True if det.get("in_stock") is None else bool(det["in_stock"])
            offers.append(
                Offer(
                    store_id=self.store_id,
                    store_name=self.store_name,
                    product_id=c["pid"],
                    title=c["title"],
                    brand=c["brand"],
                    price=live_price,
                    original_price=live_orig,
                    url=c["url"],
                    image_url=c["gallery_urls"][0] if c["gallery_urls"] else c["img_url"],
                    gallery_images=c["gallery_urls"],
                    available_sizes=c["sizes"],
                    in_stock=in_stock
                )
            )

        return offers

    def fetch_pdp_details(self, product_url: str, title: Optional[str] = None) -> dict:
        """Fetch live price, SRP, in-stock sizes, and stock status from Running Warehouse EU PDP."""
        try:
            html = self._fetch_html(product_url)
            if not html:
                return {"sizes": [], "gallery_images": [], "in_stock": None, "price": None, "original_price": None}

            soup = BeautifulSoup(html, "html.parser")
            ld_ps = self.extract_jsonld_price_and_stock(soup)
            live_price = ld_ps.get("price")
            if not live_price:
                price_el = soup.select_one(".afterpay-price, .product_price, .price, [itemprop='price']")
                if price_el:
                    live_price = self.parse_price(price_el.get("content") or price_el.get_text(" ", strip=True))
            # Scope original_price STRICTLY to the primary product price header so related-product SRPs never leak!
            orig_price: Optional[float] = None
            list_price_el = soup.select_one(
                ".desc_top-head-price .list_price, "
                ".desc_top-head-price .strike, "
                ".desc_top-head-price del, "
                ".desc_top-head-price s"
            )
            if list_price_el:
                cand_orig = self.parse_price(list_price_el.get_text(" ", strip=True))
                if cand_orig and live_price and cand_orig > live_price:
                    orig_price = cand_orig

            # Extract ONLY real gallery paths actually present in the PDP HTML (upgraded to nw=500, zero fabricated 404s)
            real_gallery: List[str] = []
            pid_m = re.search(r"descpage-([A-Z0-9]+?)(?:-IT)?\.html", product_url or "", re.IGNORECASE)
            if pid_m:
                code = pid_m.group(1)
                found_paths = re.findall(
                    r"watermark/rs\.php\?path=(" + re.escape(code) + r"[A-Za-z0-9_-]*\.(?:jpg|jpeg|png|webp))",
                    html,
                    re.IGNORECASE,
                )
                seen_paths = set()
                for p_rel in found_paths:
                    key = p_rel.lower()
                    if key not in seen_paths:
                        seen_paths.add(key)
                        real_gallery.append(f"https://img.runningwarehouse.eu/watermark/rs.php?path={p_rel}&nw=500")
            if not real_gallery:
                real_gallery = self.extract_jsonld_images(soup, base_url=self.base_url, limit=8)
            gallery = self.normalize_gallery_urls(real_gallery, base_url=self.base_url, limit=8)

            rows = soup.select("table.styled_subproduct_list tr.subproduct")
            sizes: List[str] = []
            for row in rows:
                stock_el = row.select_one(".stock .available")
                if stock_el and stock_el.text.strip() == "0":
                    continue

                eu_items = row.select("span.styleitem[data-eu]")
                found_eu = False
                for item in eu_items:
                    eu_val = item.get("data-eu")
                    if eu_val and eu_val.strip():
                        sizes.append(eu_val.strip())
                        found_eu = True

                if not found_eu:
                    for item in row.select("ul.stylelist li"):
                        lbl = item.select_one("span.style")
                        if lbl and any(w in lbl.text.lower() for w in ["tagli", "misur", "size"]):
                            val_el = item.select_one("span.styleitem")
                            if val_el:
                                s_text = val_el.get("data-eu") or val_el.get("data-us") or val_el.text.strip()
                                if s_text:
                                    sizes.append(s_text)
                                    found_eu = True

                if not found_eu:
                    txt = row.text
                    m = re.search(r"((?:US|EU)\s*[0-9]+(?:[-/][0-9]+|\.[0-9]+)?)", txt, re.IGNORECASE)
                    if m:
                        val = re.sub(r"\.0$", "", m.group(1))
                        sizes.append(val)

            norm_sizes = self.normalize_sizes_for_product(sizes, title=title, url=product_url, soup=soup)
            in_stock = (len(norm_sizes) > 0) if rows else ld_ps.get("in_stock")
            return {
                "sizes": norm_sizes,
                "gallery_images": gallery,
                "in_stock": in_stock,
                "price": live_price,
                "original_price": orig_price,
            }
        except Exception:
            return {"sizes": [], "gallery_images": [], "in_stock": None, "price": None, "original_price": None}

    def fetch_sizes(self, product_url: str, title: Optional[str] = None) -> List[str]:
        """Fetch real-time in-stock sizes directly from the product detail page."""
        try:
            html = self._fetch_html(product_url)
            if not html:
                return []

            soup = BeautifulSoup(html, "html.parser")
            rows = soup.select("table.styled_subproduct_list tr.subproduct")
            sizes: List[str] = []

            for row in rows:
                stock_el = row.select_one(".stock .available")
                if stock_el and stock_el.text.strip() == "0":
                    continue

                # 1. Primary: Extract directly from data-eu on styleitem (standard for RunningWarehouse EU)
                eu_items = row.select("span.styleitem[data-eu]")
                found_eu = False
                for item in eu_items:
                    eu_val = item.get("data-eu")
                    if eu_val and eu_val.strip():
                        sizes.append(eu_val.strip())
                        found_eu = True

                if not found_eu:
                    # 2. Apparel or non-EU shoes: check Taglia styleitem
                    for item in row.select("ul.stylelist li"):
                        lbl = item.select_one("span.style")
                        if lbl and any(w in lbl.text.lower() for w in ["tagli", "misur", "size"]):
                            val_el = item.select_one("span.styleitem")
                            if val_el:
                                s_text = val_el.get("data-eu") or val_el.get("data-us") or val_el.text.strip()
                                if s_text:
                                    sizes.append(s_text)
                                    found_eu = True

                if not found_eu:
                    # 3. Fallback regex on row text (preserving unit and EU ranges like 47-50)
                    txt = row.text
                    m = re.search(r"((?:US|EU)\s*[0-9]+(?:[-/][0-9]+|\.[0-9]+)?)", txt, re.IGNORECASE)
                    if m:
                        val = re.sub(r"\.0$", "", m.group(1))
                        sizes.append(val)

            return self.normalize_sizes_for_product(sizes, title=title, url=product_url, soup=soup)
        except Exception:
            return []
