import re
import json
import time
import urllib.parse
from concurrent.futures import ThreadPoolExecutor
from typing import List, Optional, Dict, Any
from bs4 import BeautifulSoup
from fitmatch.scrapers.base import BaseScraper
from fitmatch.models import Offer, normalize_sizes
from fitmatch.matcher.normalizer import ProductNormalizer


class NenciniSportScraper(BaseScraper):
    store_id = "nencini"
    store_name = "Nencini Sport"
    base_url = "https://www.nencinisport.it"
    rating = 4.8
    review_count = 170000
    formatted_review_count = "170K"
    card_theme = "colored"
    accent_color = "#007A3D"
    free_shipping_threshold = 100.0
    standard_shipping_cost = 5.90
    courier = "BRT / UPS / DHL"
    doofinder_url = "https://eu1-search.doofinder.com/5/search"
    doofinder_hashid = "efae58a0586fb34bd8501982dc946459"

    def _clean_product_url(self, raw_url: str) -> str:
        full = urllib.parse.urljoin(self.base_url, raw_url.strip())
        parsed = urllib.parse.urlsplit(full)
        if parsed.query:
            qs = urllib.parse.parse_qsl(parsed.query, keep_blank_values=False)
            filtered = [(k, v) for k, v in qs if k.lower() != "country_code"]
            query = urllib.parse.urlencode(filtered)
            return urllib.parse.urlunsplit((parsed.scheme, parsed.netloc, parsed.path, query, ""))
        return full

    def _extract_doofinder_sizes(self, item: Dict[str, Any], title: str, url: str) -> List[str]:
        raw_sizes: List[str] = []
        for k, v in item.items():
            kl = str(k).lower()
            if "taglia" in kl or kl in ("misura", "misure"):
                if isinstance(v, list):
                    raw_sizes.extend(str(x).strip() for x in v if x)
                elif isinstance(v, str) and v.strip():
                    raw_sizes.append(v.strip())
        if not raw_sizes and item.get("size"):
            sz = item.get("size")
            if isinstance(sz, list):
                raw_sizes.extend(str(x).strip() for x in sz if x)
            elif isinstance(sz, str) and sz.strip():
                raw_sizes.append(sz.strip())
        if not raw_sizes:
            return []
        raw_gender = str(item.get("gender") or item.get("genere") or "").lower()
        gender = "women" if any(w in raw_gender for w in ("female", "donna", "woman")) else (
            "men" if any(w in raw_gender for w in ("male", "uomo", "man")) else None
        )
        return self.normalize_sizes_for_product(raw_sizes, title=title, url=url, gender=gender)

    def fetch_doofinder_page(self, query: str, rpp: int = 50, page: int = 1) -> List[Offer]:
        """Query Nencini Sport's public Doofinder Cloud Search API (immune to origin datacenter WAF)."""
        headers = {
            **self.headers,
            "Origin": self.base_url,
            "Referer": f"{self.base_url}/",
            "Accept": "application/json",
        }
        params = {
            "hashid": self.doofinder_hashid,
            "query": query.strip(),
            "rpp": max(1, min(int(rpp), 100)),
            "page": max(1, int(page)),
        }
        try:
            resp = self.session.get(
                self.doofinder_url,
                params=params,
                headers=headers,
                impersonate="chrome",
                timeout=self.timeout,
            )
            if resp.status_code != 200:
                return []
            data = resp.json()
        except Exception:
            return []

        results = data.get("results") if isinstance(data, dict) else None
        if not isinstance(results, list):
            return []

        offers: List[Offer] = []
        seen_urls = set()
        for item in results:
            if not isinstance(item, dict):
                continue
            avail = str(item.get("availability") or "in stock").strip().lower()
            if avail and "out" in avail:
                continue
            title = (item.get("title") or "").strip()
            raw_link = (item.get("link") or "").strip()
            if not title or not raw_link or ProductNormalizer.is_non_sport_junk(title):
                continue
            product_url = self._clean_product_url(raw_link)
            if product_url in seen_urls:
                continue
            seen_urls.add(product_url)

            base_price = self.parse_price(item.get("price"))
            sale_price = self.parse_price(item.get("sale_price") or item.get("best_price"))
            price = sale_price if (sale_price and sale_price > 0) else base_price
            if not price or price <= 0:
                continue
            orig_price = base_price if (base_price and base_price > price) else None

            raw_brand = (item.get("brand") or "").strip()
            brand = raw_brand.title() if raw_brand.isupper() else (raw_brand or None)
            img_url = (item.get("image_link") or "").strip() or None
            if img_url:
                img_url = urllib.parse.urljoin(self.base_url, img_url)
            pid = str(item.get("group_id") or item.get("ordinamento") or item.get("id") or "") or None
            sizes = self._extract_doofinder_sizes(item, title=title, url=product_url)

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
                    available_sizes=sizes,
                    in_stock=True,
                )
            )
        return offers

    def _ensure_session(self):
        """Warm up session on homepage to receive the required CSRF / security cookies."""
        if not self.session.cookies.get("__csrfuid"):
            try:
                self.session.get(f"{self.base_url}/it/", headers=self.headers, impersonate="chrome", timeout=self.timeout)
            except Exception:
                pass

    def search(self, query: str, limit: int = 10) -> List[Offer]:
        doofinder_offers = self.fetch_doofinder_page(query, rpp=max(limit, 12), page=1)
        if doofinder_offers:
            return doofinder_offers[:limit]

        self._ensure_session()
        search_url = f"{self.base_url}/it/search.html"
        params = {"searchkey": query}
        html = self._fetch_html(search_url, params=params)
        if not html:
            return []

        soup = BeautifulSoup(html, "html.parser")
        cards = soup.select(".product-card")
        candidates: List[Dict[str, Any]] = []

        for card in cards:
            try:
                link_el = card.select_one("a.card-img-link") or card.select_one(".product-title a")
                if not link_el or not link_el.get("href"):
                    continue

                raw_href = link_el["href"]
                product_url = urllib.parse.urljoin(self.base_url, raw_href)

                # Title & Brand from GTM attributes or DOM
                title = None
                brand = None
                price = None
                orig_price = None

                if link_el.has_attr("data-gtmname"):
                    title = link_el["data-gtmname"].strip()
                if not title:
                    title_el = card.select_one(".product-title a, .product-title")
                    if title_el:
                        title = title_el.get_text(strip=True)

                if link_el.has_attr("data-gtmbrand"):
                    brand = link_el["data-gtmbrand"].strip().capitalize()

                if link_el.has_attr("data-gtmprice"):
                    price = self.parse_price(link_el["data-gtmprice"])
                if not price:
                    price_el = card.select_one(".price, .current-price, .special-price")
                    if price_el:
                        price = self.parse_price(price_el.get_text())

                if not title or not price:
                    continue

                # Original Price
                old_price_el = card.select_one(".old-price, .regular-price, del")
                if old_price_el:
                    orig_price = self.parse_price(old_price_el.get_text())

                # Image
                img_el = card.select_one("img")
                img_url = None
                if img_el:
                    img_url = img_el.get("src") or img_el.get("data-src")
                    if img_url:
                        img_url = urllib.parse.urljoin(self.base_url, img_url)

                # Product ID
                pid = card.get("data-clerk-product-id") or link_el.get("data-gtmid")

                candidates.append({
                    "pid": str(pid) if pid else None,
                    "title": title,
                    "brand": brand,
                    "price": price,
                    "orig_price": orig_price,
                    "product_url": product_url,
                    "img_url": img_url
                })

                if len(candidates) >= limit:
                    break
            except Exception:
                continue

        if not candidates:
            return []

        def _get_details(cand: Dict[str, Any]) -> Dict[str, Any]:
            try:
                time.sleep(0.15)
                return self.fetch_pdp_details(cand["product_url"], title=cand["title"])
            except Exception:
                return {"sizes": [], "gallery_images": [], "in_stock": None}

        with ThreadPoolExecutor(max_workers=min(len(candidates), 2)) as ex:
            details_results = list(ex.map(_get_details, candidates))

        offers: List[Offer] = []
        for cand, det in zip(candidates, details_results):
            gallery = det.get("gallery_images") or ([cand["img_url"]] if cand["img_url"] else [])
            if cand["img_url"] and cand["img_url"] not in gallery:
                gallery.insert(0, cand["img_url"])
            live_price = det.get("price") or cand["price"]
            live_orig = det.get("original_price") if det.get("price") else cand["orig_price"]
            if live_orig and live_orig <= live_price:
                live_orig = None
            offers.append(
                Offer(
                    store_id=self.store_id,
                    store_name=self.store_name,
                    product_id=cand["pid"],
                    title=cand["title"],
                    brand=cand["brand"],
                    price=live_price,
                    original_price=live_orig,
                    url=cand["product_url"],
                    image_url=cand["img_url"] or (gallery[0] if gallery else None),
                    gallery_images=gallery[:8],
                    available_sizes=det.get("sizes") or [],
                    in_stock=True if det.get("in_stock") is None else bool(det["in_stock"]),
                )
            )

        return offers

    def fetch_pdp_details(self, product_url: str, title: Optional[str] = None) -> Dict[str, Any]:
        """Extract verified in-stock sizes and zoom gallery images from Nencini Sport PDP."""
        self._ensure_session()
        html = self._fetch_html(product_url)
        if not html:
            time.sleep(0.45)
            try:
                self.session.get(f"{self.base_url}/it/", headers=self.headers, impersonate="chrome", timeout=self.timeout)
            except Exception:
                pass
            html = self._fetch_html(product_url)
        if not html:
            return {"sizes": [], "gallery_images": [], "in_stock": None, "price": None, "original_price": None}
        soup = BeautifulSoup(html, "html.parser")
        ld_ps = self.extract_jsonld_price_and_stock(soup)
        live_price = ld_ps.get("price")
        if not live_price:
            p_el = soup.select_one(".main-price, [itemprop='price'], .product-price .price")
            if p_el:
                live_price = self.parse_price(p_el.get("content") or p_el.get_text(" ", strip=True))
        orig_price: Optional[float] = None
        old_el = soup.select_one(".regular-price, .old-price, .prezzo_listino, del, s")
        if old_el:
            cand_orig = self.parse_price(old_el.get_text(" ", strip=True))
            if cand_orig and live_price and cand_orig > live_price:
                orig_price = cand_orig

        raw_gallery: List[str] = []
        for a in soup.select("a[data-fancybox]"):
            href = (a.get("href") or "").strip()
            if href and "/images/" in href:
                raw_gallery.append(href)
        if len(raw_gallery) < 2:
            raw_gallery.extend(self.extract_jsonld_images(soup, base_url=self.base_url, limit=8))
        gallery = self.normalize_gallery_urls(raw_gallery, base_url=self.base_url, limit=8)

        # 1. Parse window.tipiTaglia mapping if present
        m = re.search(r"window\.tipiTaglia\s*=\s*(\{.*?\});\s*(?:window|\n|<)", html, re.DOTALL)
        eu_map = {}
        if m:
            try:
                data = json.loads(m.group(1))
                if "EU" in data:
                    for entry in data["EU"]:
                        attr_id = entry.get("attributi_dettaglio_ID")
                        eu_val = entry.get("descr")
                        if attr_id and eu_val:
                            eu_map[str(attr_id)] = eu_val
            except Exception:
                pass

        active_switch = soup.select_one(".detail_switch_size_type_label.active")
        active_system = active_switch.get("data-size-key", "").upper() if active_switch else ""

        all_size_els = soup.select(".gescat_detail_info_size a")
        in_stock_sizes = []
        for a in all_size_els:
            disp_str = a.get("data-disponibilita", "0")
            try:
                disp = int(disp_str)
            except ValueError:
                disp = 0
            if disp <= 0:
                continue

            classes = a.get("class", [])
            if any(c in classes for c in ["disabled", "non_disponibile", "esaurito"]):
                continue

            matched_eu = None
            for c in classes:
                if c.startswith("dettaglio-id-"):
                    attr_id = c.replace("dettaglio-id-", "")
                    if attr_id in eu_map:
                        matched_eu = eu_map[attr_id]
                        break

            if matched_eu:
                in_stock_sizes.append(matched_eu)
            else:
                desc_el = a.select_one(".desc_size")
                if desc_el:
                    txt = desc_el.get_text(strip=True)
                    if active_system == "US" and not txt.upper().startswith("US"):
                        txt = f"US {txt}"
                    in_stock_sizes.append(txt)

        norm_sizes = self.normalize_sizes_for_product(in_stock_sizes, title=title, url=product_url, soup=soup)
        in_stock = (len(in_stock_sizes) > 0) if len(all_size_els) >= 2 else ld_ps.get("in_stock")
        return {
            "sizes": norm_sizes,
            "gallery_images": gallery,
            "in_stock": in_stock,
            "price": live_price,
            "original_price": orig_price,
        }

    def fetch_sizes(self, product_url: str, title: Optional[str] = None) -> List[str]:
        """Extract verified in-stock sizes from Nencini product detail page."""
        return self.fetch_pdp_details(product_url, title=title).get("sizes", [])
